import AppKit
import ApplicationServices
import DisplayKit
import SwiftUI

/// The Sound module expanded, as Control Center shows an expanded module: the grid fades away and the
/// module's full view stays at the top, sized to its content, with volume, a slider per app, the outputs
/// and Sound Settings.
///
/// Another app can't take Control Center's grid away, so Control Center is closed as this opens (its own
/// close fades the grid out) and the view stays in a window of its own. That window never takes focus, so
/// the app in front keeps it, as with Apple's. A click outside it, or Escape, closes it.
@MainActor
final class ControlCenterDetail {
    static let shared = ControlCenterDetail()

    private var monitors: [Any] = []

    private var panel: NSPanel { window.panel }

    private lazy var window: FreshPanel = {
        let view = DetailHostingView(rootView: DetailView())
        // The app sizes and animates the panel itself; SwiftUI sizing it too loops until AppKit gives up.
        view.sizingOptions = []
        return FreshPanel(content: view, make: Self.makePanel)
    }()

    private static func makePanel() -> NSPanel {
        let panel = DetailPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        return panel
    }

    var isShown: Bool { window.isVisible }

    /// Expands from the module, as Apple's do: it grows out of the module's place and rises to the top of
    /// the grid as the grid fades, a little wider than the module (measured from screen recordings).
    /// - Parameters:
    ///   - module: the module's frame, in AppKit's screen coordinates.
    ///   - gridTop: where Control Center's grid starts, the top of the expanded view.
    func show(from module: CGRect, gridTop: CGFloat) {
        SoundOutputs.shared.start()
        AppVolumeMixer.shared.start()
        DisplayStore.shared.refreshValues()
        let width = module.width + 2 * Self.outset
        // Measured apart from the panel's own view, which doesn't size itself (see `panel`).
        let measure = NSHostingController(rootView: SoundView(outputs: .shared, mixer: .shared, store: .shared, width: nil))
        let height = ceil(measure.sizeThatFits(in: NSSize(width: width, height: 10_000)).height)
        guard height > 0, height < 2_000 else {
            ControlCenterOverlay.log.error("Couldn't size the expanded Sound view: \(height, privacy: .public)")
            return
        }
        // Apple's sits a point and a half left of the module's centre (measured from screen recordings).
        let target = CGRect(x: module.midX - width / 2 - 1.5, y: gridTop - height, width: width, height: height)
        self.target = target
        tile = module
        panel.setFrame(module, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel.animator().alphaValue = 1
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().setFrame(target, display: true)
        }
        closeControlCenter()
        watchForDismissal()
    }

    /// How much wider than the module Apple's expanded view is, each side.
    private static let outset: CGFloat = 8
    /// Apple's expanded modules have smaller corners than the grid's.
    static let cornerRadius: CGFloat = 16
    /// Where the view grew from, which it shrinks back into as it closes.
    private var tile: CGRect?
    /// Where the view sits while open.
    private var target: CGRect?

    /// The content grew or shrank, as when an app's outputs are listed: the view follows, keeping its top.
    fileprivate func fit(height: CGFloat) {
        guard window.isVisible, panel.alphaValue > 0, let target, height > 0, abs(target.height - height) > 0.5 else { return }
        let fitted = CGRect(x: target.minX, y: target.maxY - height, width: target.width, height: height)
        self.target = fitted
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(fitted, display: true)
        }
    }

    func hide() {
        guard window.isVisible else { return }
        target = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.6, 1)
            panel.animator().alphaValue = 0
            if let tile { panel.animator().setFrame(tile, display: true) }
        } completionHandler: {
            MainActor.assumeIsolated {
                guard self.panel.alphaValue == 0 else { return }
                self.window.dismiss()
            }
        }
    }

    /// Closes the view and opens Control Center again, as clicking an expanded module's heading goes back
    /// to the grid. The app's module appears over its tile as Control Center opens.
    func returnToControlCenter() {
        // Control Center opens on the display whose menu bar item is clicked: the one the view was on.
        let screen = tile.flatMap { tile in NSScreen.screens.first { $0.frame.intersects(tile) } } ?? NSScreen.main
        hide()
        let log = ControlCenterOverlay.log
        guard let screen, let item = Self.controlCenterItem(on: screen) else {
            log.error("Back to Control Center: couldn't find its menu bar item")
            return
        }
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        log.debug("Back to Control Center: pressed its menu bar item (\(result.rawValue, privacy: .public))")
    }

    /// Control Center's menu bar item. No app lists it among its menu bar items to Accessibility on this
    /// macOS, so it's found by place: each menu bar item's window, from the window server, and whatever
    /// Accessibility has at its centre. Each display's menu bar has its own; where it was found on each is
    /// remembered and checked first next time.
    private static func controlCenterItem(on screen: NSScreen) -> AXUIElement? {
        let log = ControlCenterOverlay.log
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.1)
        func text(_ element: AXUIElement, _ attribute: String) -> String { AX.attribute(element, attribute) ?? "" }
        func isControlCenter(_ element: AXUIElement) -> Bool {
            // Its identifier, or failing that its name, which is in the user's language but is a fallback only.
            text(element, kAXIdentifierAttribute) == "com.apple.menuextra.controlcenter"
                || text(element, kAXDescriptionAttribute) == "Control Center"
                || text(element, kAXTitleAttribute) == "Control Center"
        }
        func element(at point: CGPoint) -> AXUIElement? {
            var found: AXUIElement?
            guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &found) == .success else { return nil }
            // The hit may be a part of the item; the item is it or one of its parents.
            var current = found
            for _ in 0..<3 {
                guard let element = current else { break }
                if isControlCenter(element) { return element }
                current = AX.attribute(element, kAXParentAttribute)
            }
            return nil
        }
        let key = screen.displayID ?? 0
        if let centre = itemCentres[key], let item = element(at: centre) { return item }

        // The menu bar is one window here, so its items are looked for along it, from the right, where
        // macOS keeps Control Center's. Accessibility measures from the top left of the main display.
        let mainHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let barHeight = screen.frame.maxY - screen.visibleFrame.maxY
        let y = mainHeight - screen.frame.maxY + max(1, barHeight / 2)
        var seen: [String] = []
        var lastSeen = ""
        for x in stride(from: screen.frame.maxX - 5, to: screen.frame.midX, by: -10) {
            let point = CGPoint(x: x, y: y)
            if let item = element(at: point) {
                itemCentres[key] = point
                log.notice("Control Center's menu bar item is at \(point.debugDescription, privacy: .public)")
                return item
            }
            var hit: AXUIElement?
            AXUIElementCopyElementAtPosition(systemWide, Float(x), Float(y), &hit)
            let what = hit.map { "\(text($0, kAXRoleAttribute)) \(text($0, kAXIdentifierAttribute))/\(text($0, kAXDescriptionAttribute))" } ?? "nothing"
            if what != lastSeen { seen.append("\(Int(x)): \(what)") }
            lastSeen = what
        }
        log.error("Menu bar by place: \(seen.joined(separator: "; "), privacy: .public)")
        return nil
    }

    /// Where Control Center's menu bar item was last found, on each display.
    private static var itemCentres: [CGDirectDisplayID: CGPoint] = [:]

    /// Escape, which Control Center takes as closing; it fades its grid out as it goes.
    private func closeControlCenter() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return }
        for isDown in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: isDown)?.postToPid(app.processIdentifier)
        }
    }

    /// A click anywhere outside the view, or Escape, closes it, as either closes Control Center.
    private func watchForDismissal() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window.isVisible, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.hide()
            }
        }) { monitors.append(clicks) }
        if let keys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            MainActor.assumeIsolated {
                if event.keyCode == 53 { self?.hide() }
            }
        }) { monitors.append(keys) }
    }
}

private final class DetailPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class DetailHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct DetailView: View {
    var body: some View {
        SoundView(outputs: .shared, mixer: .shared, store: .shared, width: nil,
                  onTitleTap: { ControlCenterDetail.shared.returnToControlCenter() })
            // Its own height, whatever the window's, so the window can follow it.
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                ControlCenterDetail.shared.fit(height: height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // Apple's expanded modules are a bluish grey over a dark desktop, around rgb(38, 39, 58), with a
            // fainter rim than the grid's modules.
            .modifier(ModuleGlass(cornerRadius: ControlCenterDetail.cornerRadius,
                                  tuning: .init(blurRadius: 40, saturation: 1.6, gain: 0.7, brightness: 0.12),
                                  rim: 0.3))
    }
}

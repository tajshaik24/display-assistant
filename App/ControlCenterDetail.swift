import AppKit
import ApplicationServices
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

    private lazy var panel: NSPanel = {
        let panel = DetailPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        let view = DetailHostingView(rootView: DetailView())
        // The app sizes and animates the panel itself; SwiftUI sizing it too loops until AppKit gives up.
        view.sizingOptions = []
        panel.contentView = view
        return panel
    }()

    var isShown: Bool { panel.isVisible }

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
        guard panel.isVisible, panel.alphaValue > 0, let target, height > 0, abs(target.height - height) > 0.5 else { return }
        let fitted = CGRect(x: target.minX, y: target.maxY - height, width: target.width, height: height)
        self.target = fitted
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(fitted, display: true)
        }
    }

    func hide() {
        guard panel.isVisible else { return }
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
                self.panel.orderOut(nil)
            }
        }
    }

    /// Closes the view and opens Control Center again, as clicking an expanded module's heading goes back
    /// to the grid. The app's module appears over its tile as Control Center opens.
    func returnToControlCenter() {
        hide()
        let log = ControlCenterOverlay.log
        guard let item = Self.controlCenterItem() else {
            log.error("Back to Control Center: couldn't find its menu bar item")
            return
        }
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        log.notice("Back to Control Center: pressed its menu bar item (\(result.rawValue, privacy: .public))")
    }

    /// Control Center's menu bar item. Control Center doesn't list its own menu bar items to Accessibility
    /// on every macOS, so each app's are looked through, Control Center's first, and the owner remembered.
    private static func controlCenterItem() -> AXUIElement? {
        let log = ControlCenterOverlay.log
        let apps = NSWorkspace.shared.runningApplications
        let ordered = apps.filter { $0.processIdentifier == itemOwner }
            + apps.filter { $0.bundleIdentifier == "com.apple.controlcenter" }
            + apps.filter { $0.bundleIdentifier == "com.apple.systemuiserver" }
            + apps.filter { $0.activationPolicy != .regular }
        var looked = Set<pid_t>()
        for app in ordered where looked.insert(app.processIdentifier).inserted {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.1)
            guard let extras: AXUIElement = AX.attribute(element, "AXExtrasMenuBar") else { continue }
            let items: [AXUIElement] = AX.attribute(extras, kAXChildrenAttribute) ?? []
            func text(_ item: AXUIElement, _ attribute: String) -> String { AX.attribute(item, attribute) ?? "" }
            // Its identifier, or failing that its name, which is in the user's language but is a fallback only.
            let item = items.first { text($0, kAXIdentifierAttribute) == "com.apple.menuextra.controlcenter" }
                ?? items.first { text($0, kAXDescriptionAttribute) == "Control Center" || text($0, kAXTitleAttribute) == "Control Center" }
            if let item {
                if itemOwner != app.processIdentifier {
                    itemOwner = app.processIdentifier
                    log.notice("Control Center's menu bar item belongs to \(app.bundleIdentifier ?? "pid \(app.processIdentifier)", privacy: .public)")
                }
                return item
            }
            let seen = items.map { "\(text($0, kAXIdentifierAttribute))/\(text($0, kAXDescriptionAttribute))" }
            log.notice("Menu bar items of \(app.bundleIdentifier ?? "?", privacy: .public): \(seen.joined(separator: ", "), privacy: .public)")
        }
        return nil
    }

    /// The process that last had Control Center's menu bar item.
    private static var itemOwner: pid_t = 0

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
                guard let self, self.panel.isVisible, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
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

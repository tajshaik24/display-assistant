import AppKit
import ApplicationServices
import SwiftUI

/// Puts a working slider over Control Center's Sound and Display sliders when macOS greys them out
/// because the sound output, or the display Control Center is on, is a monitor only the app can adjust.
///
/// Control Center is found through Accessibility, by the identifiers it gives its sliders, so this works
/// in any language. It is checked a few times a second while closed, and followed every frame while
/// open, since its modules animate as they open and expand.
@MainActor
final class ControlCenterOverlay {
    static let shared = ControlCenterOverlay()

    private static let bundleID = "com.apple.controlcenter"
    private static let idleInterval: TimeInterval = 0.1
    private static let trackingInterval: TimeInterval = 1.0 / 60
    /// While open, the tree is searched again this often, to catch a module expanding or the output changing.
    private static let rescanEvery = 15

    private static let sliderIDs: [DisplayModel.Control: String] = [
        .volume: "controlcenter-volume-slider",
        .brightness: "controlcenter-display-brightness-slider",
    ]

    /// A slider found in Control Center, the buttons macOS puts beside it while it is disabled, and the
    /// display the app would drive in its place.
    private struct Tracked {
        let slider: AXUIElement
        let siblings: [AXUIElement]
        let target: DisplayModel?
    }

    private let store = DisplayStore.shared
    private var timer: Timer?
    private var isTracking = false
    private var ticks = 0
    private var tracked: [DisplayModel.Control: Tracked] = [:]
    /// Set when a tracked slider has gone away (a module expanded or collapsed), to find its replacement at once.
    private var needsRescan = false
    private lazy var overlays: [DisplayModel.Control: SliderOverlay] = [
        .volume: SliderOverlay(control: .volume),
        .brightness: SliderOverlay(control: .brightness),
    ]

    func start() {
        schedule(every: Self.idleInterval)
    }

    private func schedule(every interval: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let windows = controlCenterWindows()
        guard !windows.isEmpty else {
            if isTracking { stopTracking() }
            return
        }
        if !isTracking {
            isTracking = true
            ticks = 0
            schedule(every: Self.trackingInterval)
            // The monitor's own buttons may have moved it since the app last looked.
            store.refreshValues()
        }
        if ticks % Self.rescanEvery == 0 || needsRescan { rescan(windows) }
        ticks += 1
        for control in DisplayModel.Control.allCases { update(control) }
    }

    private func stopTracking() {
        isTracking = false
        tracked = [:]
        for overlay in overlays.values { overlay.hide() }
        schedule(every: Self.idleInterval)
    }

    private func controlCenterWindows() -> [AXUIElement] {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first
        else { return [] }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // Never let a busy Control Center hold up the main thread, where the key tap also runs.
        AXUIElementSetMessagingTimeout(element, 0.1)
        return AX.attribute(element, kAXWindowsAttribute) ?? []
    }

    // MARK: - Finding the sliders

    private func rescan(_ windows: [AXUIElement]) {
        var found: [String: (element: AXUIElement, window: AXUIElement)] = [:]
        for window in windows {
            AX.walk(window, maxDepth: 8) { element in
                if let id: String = AX.attribute(element, kAXIdentifierAttribute),
                   Self.sliderIDs.values.contains(id), found[id] == nil {
                    found[id] = (element, window)
                }
                return found.count < Self.sliderIDs.count
            }
        }
        tracked = [:]
        needsRescan = false
        for (control, id) in Self.sliderIDs {
            guard let (slider, window) = found[id] else { continue }
            tracked[control] = Tracked(slider: slider, siblings: rowButtons(beside: slider), target: target(for: control, in: window))
        }
    }

    /// The display the app would drive for `control`: where the sound goes, or the display Control Center is on.
    private func target(for control: DisplayModel.Control, in window: AXUIElement) -> DisplayModel? {
        switch control {
        case .volume:
            return store.soundOutputDisplay()
        case .brightness:
            guard let frame = AX.frame(of: window).map(Self.cocoaRect),
                  let screen = NSScreen.containing(CGPoint(x: frame.midX, y: frame.maxY - 1))
            else { return nil }
            return store.displays.first { $0.screen == screen && $0.controlsDirectly(.brightness) }
        }
    }

    /// The − and + buttons macOS shows on either side of a disabled slider, so the overlay covers them too.
    /// Matched by position rather than by name, which depends on the language.
    private func rowButtons(beside slider: AXUIElement) -> [AXUIElement] {
        guard let sliderFrame = AX.frame(of: slider),
              let parent: AXUIElement = AX.attribute(slider, kAXParentAttribute)
        else { return [] }
        let children: [AXUIElement] = AX.attribute(parent, kAXChildrenAttribute) ?? []
        return children.filter { child in
            guard AX.attribute(child, kAXRoleAttribute) == kAXButtonRole as String,
                  let frame = AX.frame(of: child) else { return false }
            let sameRow = abs(frame.midY - sliderFrame.midY) < sliderFrame.height
            let adjacent = frame.maxX >= sliderFrame.minX - 40 && frame.minX <= sliderFrame.maxX + 40
            return sameRow && adjacent
        }
    }

    // MARK: - Placing the overlays

    private func update(_ control: DisplayModel.Control) {
        guard let overlay = overlays[control] else { return }
        guard let tracked = tracked[control], let display = tracked.target else {
            overlay.hide()
            return
        }
        guard let isEnabled: Bool = AX.attribute(tracked.slider, kAXEnabledAttribute),
              var row = AX.frame(of: tracked.slider)
        else {
            // The slider was replaced, as happens when its module expands or collapses.
            overlay.hide()
            needsRescan = true
            return
        }
        guard !isEnabled else {
            overlay.hide()
            return
        }
        for button in tracked.siblings {
            if let frame = AX.frame(of: button) { row = row.union(frame) }
        }
        overlay.show(display, over: Self.cocoaRect(row))
    }

    /// Accessibility frames are measured from the top of the main screen, AppKit's from its bottom.
    private static func cocoaRect(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}

// MARK: - The overlay window

/// A borderless window over one Control Center slider row. It never takes focus: Control Center closes
/// when another app becomes active.
@MainActor
private final class SliderOverlay {
    /// Room around the row, so the disabled controls beneath are fully covered.
    private static let padding = CGSize(width: 4, height: 6)

    private let state: OverlayState
    private var shownFrame: CGRect?

    private lazy var panel: NSPanel = {
        let panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true

        // Blurring what is behind blends the greyed-out slider into the module, rather than painting a
        // patch that has to match Control Center's glass exactly.
        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerCurve = .continuous

        let hosting = FirstMouseHostingView(rootView: OverlayRow(state: state))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: blur.leadingAnchor, constant: Self.padding.width),
            hosting.trailingAnchor.constraint(equalTo: blur.trailingAnchor, constant: -Self.padding.width),
            hosting.topAnchor.constraint(equalTo: blur.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
        panel.contentView = blur
        return panel
    }()

    init(control: DisplayModel.Control) {
        state = OverlayState(control: control)
    }

    func show(_ display: DisplayModel, over row: CGRect) {
        if state.display !== display { state.display = display }
        let frame = row.insetBy(dx: -Self.padding.width, dy: -Self.padding.height).integral
        if frame != shownFrame {
            shownFrame = frame
            panel.setFrame(frame, display: true)
            panel.contentView?.layer?.cornerRadius = frame.height / 2
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        shownFrame = nil
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click drag the slider, rather than only bringing the window forward.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class OverlayState: ObservableObject {
    let control: DisplayModel.Control
    @Published var display: DisplayModel?

    init(control: DisplayModel.Control) {
        self.control = control
    }
}

private struct OverlayRow: View {
    @ObservedObject var state: OverlayState

    var body: some View {
        if let display = state.display {
            OverlaySlider(display: display, control: state.control)
        }
    }
}

/// Laid out like Control Center's own enabled slider: a small icon, then the track.
private struct OverlaySlider: View {
    @ObservedObject var display: DisplayModel
    let control: DisplayModel.Control

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: control.symbol(for: display.value(control), isMuted: display.isMuted))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .contentShape(Rectangle())
                .onTapGesture { if control == .volume { display.setMuted(!display.isMuted) } }
            Slider(value: Binding(
                get: { control == .volume && display.isMuted ? 0 : display.value(control) },
                set: { display.set(control, to: $0) }
            ))
            .controlSize(.small)
            .tint(.primary)
            .accessibilityLabel(control.title)
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Accessibility helpers

enum AX {
    static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue: AXValue = attribute(element, kAXPositionAttribute),
              let sizeValue: AXValue = attribute(element, kAXSizeAttribute) else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position), AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }

    /// Visits `root` and its descendants depth-first until `visit` returns false.
    static func walk(_ root: AXUIElement, maxDepth: Int, _ visit: (AXUIElement) -> Bool) {
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        while let (element, depth) = stack.popLast() {
            guard visit(element) else { return }
            guard depth < maxDepth else { continue }
            let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) ?? []
            stack.append(contentsOf: children.reversed().map { ($0, depth + 1) })
        }
    }
}

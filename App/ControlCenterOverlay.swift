import AppKit
import ApplicationServices
import OSLog
import SwiftUI

/// Puts a working slider over Control Center's Sound and Display sliders when macOS greys them out
/// because the sound output, or the display Control Center is on, is a monitor only the app can adjust.
///
/// Control Center is found through Accessibility, by the identifiers it gives its sliders, so this works
/// in any language. It is checked a few times a second while closed, and followed every frame while
/// open, since its modules animate as they open and expand. Off unless switched on in the panel's settings.
@MainActor
final class ControlCenterOverlay {
    static let shared = ControlCenterOverlay()
    static let enabledKey = "controlCenterSliders"

    private static let bundleID = "com.apple.controlcenter"
    private static let idleInterval: TimeInterval = 0.1
    private static let trackingInterval: TimeInterval = 1.0 / 60
    /// While open, the tree is searched again this often, to catch a module expanding or the output changing.
    private static let rescanEvery = 15

    private static let sliderIDs: [DisplayModel.Control: String] = [
        .volume: "controlcenter-volume-slider",
        .brightness: "controlcenter-display-brightness-slider",
    ]

    fileprivate static let log = Logger(subsystem: "com.tajshaik.DisplayAssistant", category: "ControlCenter")

    /// A slider found in Control Center, the buttons macOS shows either side of it while it is disabled,
    /// and the display the app would drive in its place.
    private struct Tracked {
        let slider: AXUIElement
        let lower: AXUIElement?
        let higher: AXUIElement?
        let target: DisplayModel?
        /// Whether Control Center lets its disabled slider be moved, so its greyed-out knob can hide under ours.
        let canFollow: Bool
    }

    private let store = DisplayStore.shared
    private var timer: Timer?
    private var isTracking = false
    private var ticks = 0
    private var tracked: [DisplayModel.Control: Tracked] = [:]
    /// Set when a tracked slider has gone away (a module expanded or collapsed), to find its replacement at once.
    private var needsRescan = false
    /// The value last given to each of Control Center's sliders, so it is moved once per change rather
    /// than chased: it animates, and re-setting it every frame makes it loop.
    private var followed: [DisplayModel.Control: (slider: AXUIElement, value: Double)] = [:]
    private var followCount = 0
    private var lastSliderSummary = ""
    /// Where each slider was last seen, when it last moved, and which have been placed since Control Center
    /// opened: the first placement is immediate, later ones wait for the animation.
    private var lastLayout: [DisplayModel.Control: RowLayout] = [:]
    private var settleUntil: [DisplayModel.Control: ContinuousClock.Instant] = [:]
    private var placed: Set<DisplayModel.Control> = []
    /// About as long as Control Center takes to expand or collapse a module.
    private static let settleDelay: Duration = .milliseconds(450)
    private lazy var overlays: [DisplayModel.Control: SliderOverlay] = [
        .volume: SliderOverlay(control: .volume),
        .brightness: SliderOverlay(control: .brightness),
    ]

    private var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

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
        let windows = isEnabled ? controlCenterWindows() : []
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
        Self.log.notice("Control Center closed; its sliders were moved \(self.followCount, privacy: .public) times")
        followed = [:]
        followCount = 0
        lastLayout = [:]
        settleUntil = [:]
        placed = []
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
        var sliders: [String] = []
        for window in windows {
            AX.walk(window, maxDepth: 8) { element in
                let id: String? = AX.attribute(element, kAXIdentifierAttribute)
                if let id, Self.sliderIDs.values.contains(id), found[id] == nil {
                    found[id] = (element, window)
                }
                if AX.attribute(element, kAXRoleAttribute) == kAXSliderRole as String {
                    let enabled: Bool? = AX.attribute(element, kAXEnabledAttribute)
                    let description: String = AX.attribute(element, kAXDescriptionAttribute) ?? ""
                    sliders.append("\(id ?? "no id") (\(description), enabled: \(enabled.map(String.init) ?? "?"))")
                }
                return true
            }
        }
        // Control Center's top-level items, to tell its views apart (Edit mode, an expanded module).
        var items: [String] = []
        for window in windows {
            let roots: [AXUIElement] = AX.attribute(window, kAXChildrenAttribute) ?? []
            for root in roots {
                let children: [AXUIElement] = AX.attribute(root, kAXChildrenAttribute) ?? []
                items += children.map { child in
                    let role: String = AX.attribute(child, kAXRoleAttribute) ?? "?"
                    let id: String? = AX.attribute(child, kAXIdentifierAttribute)
                    let description: String? = AX.attribute(child, kAXDescriptionAttribute)
                    return "\(role) \(id ?? description ?? "")"
                }
            }
        }
        logSliders(sliders + ["items: " + items.joined(separator: ", ")], found: found)
        tracked = [:]
        needsRescan = false
        for (control, id) in Self.sliderIDs {
            guard let (slider, window) = found[id] else { continue }
            let (lower, higher) = rowButtons(beside: slider)
            var settable = DarwinBoolean(false)
            let canFollow = AXUIElementIsAttributeSettable(slider, kAXValueAttribute as CFString, &settable) == .success
                && settable.boolValue
            tracked[control] = Tracked(
                slider: slider, lower: lower, higher: higher,
                target: target(for: control, in: window), canFollow: canFollow
            )
        }
    }

    /// Notes the sliders Control Center shows whenever they change, to see why one isn't covered.
    private func logSliders(_ sliders: [String], found: [String: (element: AXUIElement, window: AXUIElement)]) {
        let targets = Self.sliderIDs.map { control, id in
            "\(control): \(found[id].map { target(for: control, in: $0.window)?.name ?? "no display" } ?? "not found")"
        }
        let summary = (sliders + targets.sorted()).joined(separator: "; ")
        guard summary != lastSliderSummary else { return }
        lastSliderSummary = summary
        Self.log.notice("Control Center sliders: \(summary, privacy: .public)")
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

    /// The buttons macOS shows either side of a disabled slider (a small and a large speaker or sun).
    /// Matched by position rather than by name, which depends on the language.
    private func rowButtons(beside slider: AXUIElement) -> (lower: AXUIElement?, higher: AXUIElement?) {
        guard let sliderFrame = AX.frame(of: slider),
              let parent: AXUIElement = AX.attribute(slider, kAXParentAttribute)
        else { return (nil, nil) }
        let children: [AXUIElement] = AX.attribute(parent, kAXChildrenAttribute) ?? []
        var lower: AXUIElement?
        var higher: AXUIElement?
        for child in children {
            guard AX.attribute(child, kAXRoleAttribute) == kAXButtonRole as String,
                  let frame = AX.frame(of: child),
                  abs(frame.midY - sliderFrame.midY) < sliderFrame.height else { continue }
            if frame.maxX <= sliderFrame.minX + 1, frame.maxX >= sliderFrame.minX - 40 { lower = child }
            if frame.minX >= sliderFrame.maxX - 1, frame.minX <= sliderFrame.maxX + 40 { higher = child }
        }
        return (lower, higher)
    }

    // MARK: - Placing the overlays

    private func update(_ control: DisplayModel.Control) {
        guard let overlay = overlays[control] else { return }
        guard let tracked = tracked[control], let display = tracked.target else {
            overlay.hide()
            return
        }
        guard let isEnabled: Bool = AX.attribute(tracked.slider, kAXEnabledAttribute),
              let slider = AX.frame(of: tracked.slider)
        else {
            // The slider was replaced, as happens when its module expands or collapses.
            overlay.hide()
            needsRescan = true
            lastLayout[control] = nil
            return
        }
        guard !isEnabled else {
            overlay.hide()
            return
        }
        let lower = tracked.lower.flatMap(AX.frame(of:))
        let higher = tracked.higher.flatMap(AX.frame(of:))
        let layout = RowLayout(slider: slider, lower: lower, higher: higher)
        follow(control, tracked, value: control == .volume && display.isMuted ? 0 : display.value(control))

        // Accessibility reports where controls end up, not where Control Center's animation has them, so
        // after a move (a module expanding or collapsing) wait for it to finish rather than jump ahead.
        let now = ContinuousClock.now
        let moved = lastLayout[control].map { !$0.isClose(to: layout) } ?? placed.contains(control)
        if moved { settleUntil[control] = now + Self.settleDelay }
        lastLayout[control] = layout
        placed.insert(control)
        if let until = settleUntil[control], now < until {
            overlay.hide()
            return
        }
        overlay.show(display, layout: layout, toCocoa: Self.cocoaRect)
    }

    /// Moves Control Center's own disabled slider to our value, so its greyed-out knob stays under ours.
    /// Only when our value changes or the slider is new, never to correct what Control Center does with it.
    private func follow(_ control: DisplayModel.Control, _ tracked: Tracked, value: Double) {
        guard tracked.canFollow else { return }
        if let last = followed[control], CFEqual(last.slider, tracked.slider), abs(last.value - value) < 0.005 { return }
        followed[control] = (tracked.slider, value)
        followCount += 1
        let result = AXUIElementSetAttributeValue(tracked.slider, kAXValueAttribute as CFString, NSNumber(value: value))
        if result != .success {
            Self.log.notice("Moving Control Center's slider failed: \(result.rawValue, privacy: .public)")
        }
    }

    /// Accessibility frames are measured from the top of the main screen, AppKit's from its bottom.
    private static func cocoaRect(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}

// MARK: - The overlay window

/// Where Control Center's controls are, in screen points measured from the top-left (as Accessibility gives them).
private struct RowLayout: Equatable {
    var slider: CGRect
    var lower: CGRect?
    var higher: CGRect?

    var bounds: CGRect {
        [lower, higher].compactMap { $0 }.reduce(slider) { $0.union($1) }
    }

    /// Within a point or so: Accessibility frames can wobble by a fraction without anything moving.
    func isClose(to other: RowLayout) -> Bool {
        let a = slider, b = other.slider
        return max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width), abs(a.height - b.height)) < 1.5
    }

    /// The same frames, measured from the top-left of `origin`.
    func relative(to origin: CGPoint) -> RowLayout {
        func shift(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -origin.x, dy: -origin.y) }
        return RowLayout(slider: shift(slider), lower: lower.map(shift), higher: higher.map(shift))
    }
}

/// A transparent window over one Control Center slider row, drawing its controls exactly on Apple's
/// disabled ones. It never takes focus: Control Center closes when another app becomes active.
@MainActor
private final class SliderOverlay {
    /// Room around the row, so the slider's knob isn't clipped at either end.
    private static let padding: CGFloat = 8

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
        panel.contentView = FirstMouseHostingView(rootView: OverlayRow(state: state))
        return panel
    }()

    init(control: DisplayModel.Control) {
        state = OverlayState(control: control)
    }

    func show(_ display: DisplayModel, layout: RowLayout, toCocoa: (CGRect) -> CGRect) {
        let area = layout.bounds.insetBy(dx: -Self.padding, dy: -Self.padding).integral
        let local = layout.relative(to: area.origin)
        if state.display !== display { state.display = display }
        if state.layout != local { state.layout = local }
        let frame = toCocoa(area)
        if frame != shownFrame {
            shownFrame = frame
            panel.setFrame(frame, display: true)
        }
        guard !panel.isVisible else { return }
        // Fades in, as Control Center's own content does when a module finishes expanding.
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeIn
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        shownFrame = nil
    }

    private static let fadeIn: TimeInterval = 0.12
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
    @Published var layout: RowLayout?

    init(control: DisplayModel.Control) {
        self.control = control
    }
}

private struct OverlayRow: View {
    @ObservedObject var state: OverlayState

    var body: some View {
        if let display = state.display, let layout = state.layout {
            OverlayControls(display: display, control: state.control, layout: layout)
        }
    }
}

/// Control Center's enabled row, drawn in place of its disabled one: the small icon, the slider and the
/// large icon, each exactly over Apple's. The icons step the level, like Apple's buttons.
private struct OverlayControls: View {
    @ObservedObject var display: DisplayModel
    let control: DisplayModel.Control
    let layout: RowLayout

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let lower = layout.lower {
                StepIcon(symbol: control.lowerSymbol, frame: lower) { display.step(control, by: -KeyStep.normal) }
            }
            if let higher = layout.higher {
                StepIcon(symbol: control.higherSymbol, frame: higher) { display.step(control, by: KeyStep.normal) }
            }
            Slider(value: Binding(
                get: { control == .volume && display.isMuted ? 0 : display.value(control) },
                set: { display.set(control, to: $0) }
            ))
            .tint(.primary)
            .labelsHidden()
            .accessibilityLabel(control.title)
            .frame(width: layout.slider.width)
            .position(x: layout.slider.midX, y: layout.slider.midY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct StepIcon: View {
    let symbol: String
    let frame: CGRect
    let action: () -> Void

    var body: some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .foregroundStyle(.primary)
            .frame(width: frame.width, height: frame.height)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .position(x: frame.midX, y: frame.midY)
    }
}

private extension DisplayModel.Control {
    var lowerSymbol: String {
        switch self {
        case .brightness: "sun.min"
        case .volume: "speaker.fill"
        }
    }

    var higherSymbol: String {
        switch self {
        case .brightness: "sun.max"
        case .volume: "speaker.wave.3.fill"
        }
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

import AppKit
import ApplicationServices
import OSLog
import SwiftUI

/// Puts a working slider over Control Center's Sound and Display sliders when macOS greys them out
/// because the sound output, or a display, is a monitor only the app can adjust.
///
/// Control Center is found through Accessibility, by the identifiers it gives its sliders, so this works
/// in any language. It is checked a few times a second while closed, and followed every frame while
/// open. Off unless switched on in the panel's settings.
@MainActor
final class ControlCenterOverlay {
    static let shared = ControlCenterOverlay()
    static let enabledKey = "controlCenterSliders"

    private static let bundleID = "com.apple.controlcenter"
    private static let idleInterval: TimeInterval = 0.1
    private static let trackingInterval: TimeInterval = 1.0 / 60
    /// While open, the tree is searched again this often, to catch a module expanding or the output changing.
    private static let rescanEvery = 15
    /// About as long as Control Center takes to expand or collapse a module.
    /// Accessibility only shows a moved slider once Control Center's animation is nearly over, so the
    /// wait after it is short (450 ms left the slider missing for most of a second).
    private static let settleDelay: Duration = .milliseconds(120)

    /// Identifier prefixes: the expanded Display view numbers its sliders, one per display
    /// (`controlcenter-display-brightness-slider-3`).
    private static let sliderPrefixes: [(prefix: String, control: DisplayModel.Control)] = [
        ("controlcenter-volume-slider", .volume),
        ("controlcenter-display-brightness-slider", .brightness),
    ]
    /// The expanded Display view groups each display's controls under `controlcenter-display-<name>`.
    private static let displayGroupPrefix = "controlcenter-display-"
    /// The app's own Display Sound control, which Control Center names `:<app>:<extension>:<kind>:<instance>`.
    private static let soundTileMarker = ":\(Shared.soundModuleKind):"
    /// Edit Controls mode, where modules are dragged around and the overlay must stay out, puts a remove
    /// button on every module, described by its symbol's name in any language. (Its resize grabber is no
    /// sign: it only exists while the pointer is over a module.)
    private static let editModeButton = "minus"

    static let log = Logger(subsystem: "com.tajshaik.DisplayAssistant", category: "ControlCenter")

    /// A slider found in Control Center, the buttons macOS shows either side of it while it is disabled,
    /// and the display the app would drive in its place.
    private struct Tracked {
        let control: DisplayModel.Control
        let slider: AXUIElement
        let lower: AXUIElement?
        let higher: AXUIElement?
        let target: DisplayModel?
        /// Whether Control Center lets its disabled slider be moved, so its greyed-out knob can hide under ours.
        let canFollow: Bool
        /// The app's own Display Sound tile rather than one of Apple's sliders: the row is drawn inside it.
        var isTile = false
    }

    private let store = DisplayStore.shared
    private var timer: Timer?
    private var isTracking = false
    private var ticks = 0
    /// Keyed by the slider's identifier, numbered if Control Center repeats one.
    private var tracked: [String: Tracked] = [:]
    private var overlays: [String: SliderOverlay] = [:]
    /// The app's own modules, drawn over its tiles.
    private var modules: [String: ModuleOverlay] = [:]
    /// Scans still to go before Edit mode counts as over.
    private var editingMisses = 0
    private static let editingScansToLeave = 3
    private var loggedEditTree = false
    /// Set when a tracked slider has gone away (a module expanded or collapsed), to find its replacement at once.
    private var needsRescan = false
    /// The value last given to each of Control Center's sliders, so it is moved once per change rather
    /// than chased: it animates, and re-setting it every frame makes it loop.
    private var followed: [String: (slider: AXUIElement, value: Double)] = [:]
    /// Where each slider was last seen and when it last moved. A control's first placement since Control
    /// Center opened is immediate; later ones (a module expanding) wait for the animation.
    private var lastLayout: [String: RowLayout] = [:]
    private var settleUntil: [String: ContinuousClock.Instant] = [:]
    private var placed: Set<DisplayModel.Control> = []
    private var lastSummary = ""
    /// Tiles whose Accessibility tree has been logged, to learn how Control Center draws them.
    private var loggedTiles: Set<String> = []

    private var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    func start() {
        schedule(every: Self.idleInterval)
        // Built ahead, so the first opening doesn't wait for the window to be made.
        if ControlCenterLayout.isSoundReplaced, modules["sound-tile"] == nil {
            modules["sound-tile"] = ModuleOverlay()
            modules["sound-tile"]?.prepare()
        }
    }

    private func schedule(every interval: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: - Hearing from Control Center

    /// Control Center's Accessibility notifications, so opening and closing are seen the moment they
    /// happen rather than at the next poll. Remade when Control Center restarts.
    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    private static let notifications = [
        kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
        kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification,
    ]

    private func observeControlCenter() {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first,
              app.processIdentifier != observedPID else { return }
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        observedPID = app.processIdentifier
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let overlay = Unmanaged<ControlCenterOverlay>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { overlay.controlCenterChanged() }
        }
        guard AXObserverCreate(app.processIdentifier, callback, &created) == .success, let created else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for notification in Self.notifications {
            AXObserverAddNotification(created, element, notification as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
    }

    private func controlCenterChanged() {
        needsRescan = true
        tick()
    }

    private func tick() {
        observeControlCenter()
        guard let windows = isEnabled || ControlCenterLayout.isSoundReplaced ? controlCenterWindows() : [] else {
            // Control Center didn't answer in time (it's busy animating): nothing has changed that we know of.
            return
        }
        guard !windows.isEmpty else {
            // Closed, once it's said so twice: a single empty answer can come mid-animation.
            emptyAnswers += 1
            if isTracking, emptyAnswers >= 2 { stopTracking() }
            return
        }
        emptyAnswers = 0
        if !isTracking {
            isTracking = true
            ticks = 0
            schedule(every: Self.trackingInterval)
            // The monitor's own buttons may have moved it since the app last looked.
            store.refreshValues()
            watchForClosing()
        }
        // While another module is expanded the tile is out of the tree; look for it often, to be back with the grid.
        let tileMissing = ControlCenterLayout.isSoundReplaced && tracked["sound-tile"] == nil && editingMisses == 0
        if ticks % Self.rescanEvery == 0 || needsRescan || (tileMissing && ticks % 2 == 0) { rescan(windows) }
        ticks += 1
        for (key, overlay) in overlays {
            if let tracked = tracked[key] { update(key, tracked, overlay) } else { overlay.hide() }
        }
        updateModules()
    }

    /// Sees the click or key that closes Control Center as it's made. `NSEvent`'s monitors miss a click
    /// on Control Center's own menu bar item, which closes it too.
    private lazy var closeWatcher = InputWatcher { [weak self] input in
        guard let self, self.isTracking else { return }
        switch input {
        case .click(let point):
            // Accessibility frames and the event's location both have their origin at the top left.
            Self.log.debug("Click at \(point.debugDescription, privacy: .public) while Control Center is open")
            // Control Center's window reaches up under the menu bar, so a click there (its own item
            // included) counts as outside it.
            if self.fadingUntil != nil, Self.isInMenuBar(point) {
                // Its menu bar item clicked again as it goes opens it again.
                self.controlCenterReopening()
                return
            }
            guard let frame = self.controlCenterFrame, !frame.contains(point) || Self.isInMenuBar(point) else { return }
            self.controlCenterClosing()
        case .key(let keyCode):
            if keyCode == 53 { self.controlCenterClosing() }
        }
    }

    /// Control Center closes on a click outside it (its menu bar item included) or on Escape, fading out as
    /// it goes; its window stays in the tree until the fade is done, so the app's parts start their own
    /// fade on the click or key, to keep pace.
    private func watchForClosing() {
        closeWatcher.start()
        if !closeWatcher.isRunning { Self.log.error("Couldn't watch for Control Center closing") }
    }

    private func controlCenterClosing() {
        // Only from the grid: from an expanded module, Escape or a click outside returns to the grid.
        let fromGrid = tracked["sound-tile"] != nil || !overlays.isEmpty && tracked.keys.contains(where: { overlays[$0] != nil })
        Self.log.debug("Control Center closing (from the grid: \(fromGrid, privacy: .public))")
        guard fromGrid else { return }
        fadeOutWithControlCenter()
    }

    /// Fades the app's parts of Control Center out with its own content, and keeps them out while it goes:
    /// its window stays in the tree until its fade is done. If it's still open after that, they return.
    private func fadeOutWithControlCenter() {
        fadingUntil = .now + .milliseconds(600)
        fadeGeneration += 1
        let generation = fadeGeneration
        // Control Center's content holds for a frame after the click before it fades (measured from
        // screen recordings); going at once showed its own tiles behind ours.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeHold) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.fadeGeneration == generation, self.fadingUntil != nil else { return }
                for module in self.modules.values { module.fadeOut() }
                for overlay in self.overlays.values { overlay.fadeOut() }
            }
        }
    }

    /// Control Center reopened (its menu bar item clicked again) while it was going: its parts come back.
    private func controlCenterReopening() {
        guard fadingUntil != nil else { return }
        Self.log.debug("Control Center reopening while it closed")
        // It takes a moment to show again; until then the app's parts stay out, then fade in with it.
        fadingUntil = .now + Self.reopenHold
        fadeGeneration += 1
        shownSinceOpening = []
        for overlay in overlays.values { overlay.cancelFade() }
    }

    private var fadeGeneration = 0
    private static let closeHold: TimeInterval = 0.06
    /// How long Control Center takes to show again when its menu bar item is clicked as it closes.
    fileprivate static let reopenHold: Duration = .milliseconds(150)

    private var fadingUntil: ContinuousClock.Instant?

    // MARK: - The app's modules

    /// Where each module sits in the grid. The grid doesn't move while Control Center is open (outside Edit
    /// mode), so the module stays put there even while Control Center animates the tile around it.
    private var homes: [String: CGRect] = [:]
    /// A different place the tile has kept for a while, which becomes its home (the grid did change).
    private var newHomes: [String: (frame: CGRect, since: ContinuousClock.Instant)] = [:]
    /// Modules shown since Control Center opened; the first showing fades in with Control Center opening,
    /// later ones with the grid returning from an expanded module.
    private var shownSinceOpening: Set<String> = []
    /// Another module is expanded, so the grid, and the module with it, is away.
    private var isAwayFromGrid = false

    /// Shows each module over its tile while Control Center shows its grid, and fades it out as the grid
    /// goes (another module expanding, or Control Center closing).
    private func updateModules() {
        let now = ContinuousClock.now
        let isEditing = editingMisses > 0
        // Control Center's tree is empty for a moment while it moves between the grid and an expanded module.
        let isBetween = tracked.isEmpty && !isEditing
        for (key, module) in modules {
            if isEditing {
                // Modules are moved around in Edit mode: start again from wherever they end up.
                module.hide()
                homes[key] = nil
                continue
            }
            if let until = fadingUntil, now < until { continue }
            if let tile = tracked[key], let tileFrame = AX.frame(of: tile.slider) {
                isAwayFromGrid = false
                show(module, key: key, at: Self.cocoaRect(tileFrame), now: now)
                note(key, "over its tile")
            } else if isBetween {
                // Coming back from an expanded module, the grid fades in; going into one, it fades out.
                if isAwayFromGrid, let home = homes[key] {
                    module.show(over: home, fade: Self.gridReturnFade)
                    note(key, "back with the grid (tree empty)")
                } else {
                    module.fadeWithGrid()
                    note(key, "going with the grid (tree empty, home \(homes[key] == nil ? "unknown" : "known"))")
                }
            } else {
                isAwayFromGrid = true
                module.fadeWithGrid()
                note(key, "away: another module is expanded")
            }
        }
    }

    /// What each module last did and why, logged when it changes.
    private var notes: [String: String] = [:]

    private func note(_ key: String, _ what: String) {
        guard notes[key] != what else { return }
        notes[key] = what
        Self.log.debug("\(key, privacy: .public): \(what, privacy: .public)")
    }

    private func show(_ module: ModuleOverlay, key: String, at frame: CGRect, now: ContinuousClock.Instant) {
        let home = homes[key] ?? frame
        homes[key] = home
        if Self.isClose(frame, home) {
            newHomes[key] = nil
        } else if let candidate = newHomes[key], Self.isClose(candidate.frame, frame) {
            if now - candidate.since > Self.newHomeDelay { homes[key] = frame }
        } else {
            newHomes[key] = (frame, now)
        }
        let isOpening = !shownSinceOpening.contains(key)
        shownSinceOpening.insert(key)
        module.show(over: homes[key] ?? frame, fade: isOpening ? Self.openFade : Self.gridReturnFade)
    }

    private static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    private static let newHomeDelay: Duration = .milliseconds(600)
    /// Control Center fades in over about a tenth of a second when it opens, and its grid over about a
    /// fifth when a module collapses back into it (measured from screen recordings).
    private static let openFade: TimeInterval = 0.08
    private static let gridReturnFade: TimeInterval = 0.25

    /// Control Center's window, the one with the app's tile, from the last scan (top-left coordinates).
    private var controlCenterFrame: CGRect?

    /// Expands the Sound module over Control Center, keeping it open, or, if it isn't showing the tile,
    /// opens the Sound view on its own.
    func expandSound() {
        guard isTracking, let tile = tracked["sound-tile"].flatMap({ AX.frame(of: $0.slider) }) else {
            QuickPanel.shared.show(.sound)
            return
        }
        let module = Self.cocoaRect(tile)
        // Apple's expanded modules start just under the menu bar, where Control Center's grid begins.
        let screen = NSScreen.screens.first { $0.frame.intersects(module) } ?? NSScreen.main
        let gridTop = (screen?.visibleFrame.maxY ?? module.maxY) - Self.expandedTopInset
        ControlCenterDetail.shared.show(from: module, gridTop: gridTop)
        // Control Center's grid fades out as the view expands; the app's parts of it go with it.
        fadeOutWithControlCenter()
    }

    private static let expandedTopInset: CGFloat = 5.5

    private func stopTracking() {
        Self.log.debug("Control Center closed: no windows")
        notes = [:]
        controlCenterFrame = nil
        isTracking = false
        tracked = [:]
        followed = [:]
        lastLayout = [:]
        settleUntil = [:]
        homes = [:]
        newHomes = [:]
        shownSinceOpening = []
        isAwayFromGrid = false
        fadingUntil = nil
        closeWatcher.stop()
        placed = []
        for overlay in overlays.values { overlay.hide() }
        for module in modules.values { module.hide() }
        editingMisses = 0
        schedule(every: Self.idleInterval)
    }

    /// Control Center's windows, or nil if it didn't answer (as opposed to answering that it has none).
    private func controlCenterWindows() -> [AXUIElement]? {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first
        else { return [] }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // Never let a busy Control Center hold up the main thread, where the key tap also runs.
        AXUIElementSetMessagingTimeout(element, 0.1)
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) {
        case .success: return value as? [AXUIElement] ?? []
        case .noValue, .attributeUnsupported: return []
        default:
            Self.log.debug("Control Center didn't answer for its windows")
            return nil
        }
    }

    /// Empty answers in a row about Control Center's windows.
    private var emptyAnswers = 0

    // MARK: - Finding the sliders

    private func rescan(_ windows: [AXUIElement]) {
        needsRescan = false
        var found: [(key: String, control: DisplayModel.Control, slider: AXUIElement, window: AXUIElement)] = []
        var tiles: [(key: String, element: AXUIElement, window: AXUIElement)] = []
        var isEditing = false
        for window in windows {
            AX.walk(window, maxDepth: 8) { element in
                if AX.attribute(element, kAXRoleAttribute) == kAXButtonRole as String,
                   [kAXDescriptionAttribute, kAXIdentifierAttribute].contains(where: { AX.attribute(element, $0) == Self.editModeButton }) {
                    isEditing = true
                    return false
                }
                guard let id: String = AX.attribute(element, kAXIdentifierAttribute) else { return true }
                if id.contains(Self.soundTileMarker) {
                    tiles.append((tiles.isEmpty ? "sound-tile" : "sound-tile#\(tiles.count)", element, window))
                    return true
                }
                if let match = Self.sliderPrefixes.first(where: { id.hasPrefix($0.prefix) }) {
                    let repeats = found.filter { $0.key == id || $0.key.hasPrefix(id + "#") }.count
                    found.append((repeats == 0 ? id : "\(id)#\(repeats)", match.control, element, window))
                }
                return !isEditing
            }
        }
        // A scan can miss Edit mode's buttons (Control Center is slow to answer while animating), so it
        // takes a few scans without them in a row to count as having left it.
        if isEditing {
            if editingMisses < Self.editingScansToLeave { logEditTree(windows) }
            editingMisses = Self.editingScansToLeave
        } else if editingMisses > 0 {
            editingMisses -= 1
            isEditing = true
        }
        if isEditing {
            found = []
            tiles = []
            ControlCenterDetail.shared.hide()
        }
        if !isEnabled { found = [] }
        controlCenterFrame = tiles.first.flatMap { AX.frame(of: $0.window) }

        tracked = [:]
        for item in found {
            let (lower, higher) = rowButtons(beside: item.slider)
            var settable = DarwinBoolean(false)
            let canFollow = AXUIElementIsAttributeSettable(item.slider, kAXValueAttribute as CFString, &settable) == .success
                && settable.boolValue
            tracked[item.key] = Tracked(
                control: item.control, slider: item.slider, lower: lower, higher: higher,
                target: target(for: item.control, slider: item.slider, in: item.window), canFollow: canFollow
            )
            if overlays[item.key] == nil { overlays[item.key] = SliderOverlay(control: item.control) }
        }
        for tile in tiles {
            tracked[tile.key] = Tracked(
                control: .volume, slider: tile.element, lower: nil, higher: nil,
                target: store.soundOutputDisplay(), canFollow: false, isTile: true
            )
            if modules[tile.key] == nil { modules[tile.key] = ModuleOverlay() }
            logTree(of: tile.element, key: tile.key)
        }
        logSummary(isEditing: isEditing)
    }

    /// Notes what was found whenever it changes, to see why a slider isn't covered.
    private func logSummary(isEditing: Bool) {
        let sliders = tracked.keys.sorted().map { "\($0) → \(tracked[$0]?.target?.name ?? "none")" }
        let summary = isEditing ? "editing" : sliders.joined(separator: ", ")
        guard summary != lastSummary else { return }
        lastSummary = summary
        Self.log.debug("Control Center: \(summary, privacy: .public)")
    }

    /// Writes out a tile's Accessibility tree the first time it's seen, to match the overlay to how it's drawn.
    private func logTree(of root: AXUIElement, key: String, title: String = "Display Sound tile", depth: Int = 4) {
        guard loggedTiles.insert(key).inserted else { return }
        var lines: [String] = []
        func visit(_ element: AXUIElement, level: Int) {
            let role: String = AX.attribute(element, kAXRoleAttribute) ?? "?"
            let label: String = AX.attribute(element, kAXDescriptionAttribute) ?? AX.attribute(element, kAXTitleAttribute) ?? ""
            let id: String = AX.attribute(element, kAXIdentifierAttribute) ?? ""
            let frame = AX.frame(of: element).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? ""
            lines.append(String(repeating: "  ", count: level) + "\(role) \"\(label)\" \(id.isEmpty ? "" : "id=\(id) ")\(frame)")
            guard level < depth else { return }
            for child in AX.attribute(element, kAXChildrenAttribute) as [AXUIElement]? ?? [] {
                visit(child, level: level + 1)
            }
        }
        visit(root, level: 0)
        Self.log.debug("\(title, privacy: .public):\n\(lines.joined(separator: "\n"), privacy: .public)")
    }

    /// Writes out Control Center's tree once in Edit mode, to see which of its elements mark that mode.
    private func logEditTree(_ windows: [AXUIElement]) {
        guard !loggedEditTree else { return }
        loggedEditTree = true
        for (index, window) in windows.enumerated() {
            logTree(of: window, key: "edit-\(index)", title: "Edit mode window \(index)", depth: 8)
        }
    }

    /// The display the app would drive: where the sound goes; for brightness, the display the slider's group
    /// is named after in the expanded view, or else the one Control Center is open on.
    private func target(for control: DisplayModel.Control, slider: AXUIElement, in window: AXUIElement) -> DisplayModel? {
        switch control {
        case .volume:
            return store.soundOutputDisplay()
        case .brightness:
            if let name = displayGroupName(above: slider) {
                return store.display(named: name).flatMap { $0.controlsDirectly(.brightness) ? $0 : nil }
            }
            guard let frame = AX.frame(of: window).map(Self.cocoaRect),
                  let screen = NSScreen.containing(CGPoint(x: frame.midX, y: frame.maxY - 1))
            else { return nil }
            return store.displays.first { $0.screen == screen && $0.controlsDirectly(.brightness) }
        }
    }

    private func displayGroupName(above slider: AXUIElement) -> String? {
        var element: AXUIElement? = AX.attribute(slider, kAXParentAttribute)
        for _ in 0..<6 {
            guard let current = element else { return nil }
            if let id: String = AX.attribute(current, kAXIdentifierAttribute), id.hasPrefix(Self.displayGroupPrefix) {
                return String(id.dropFirst(Self.displayGroupPrefix.count))
            }
            element = AX.attribute(current, kAXParentAttribute)
        }
        return nil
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

    private func update(_ key: String, _ tracked: Tracked, _ overlay: SliderOverlay) {
        guard let display = tracked.target else {
            overlay.hide()
            return
        }
        guard let isEnabled: Bool = AX.attribute(tracked.slider, kAXEnabledAttribute),
              let slider = AX.frame(of: tracked.slider)
        else {
            // The slider was replaced, as happens when its module expands or collapses: it fades with the grid.
            overlay.fadeAway()
            needsRescan = true
            lastLayout[key] = nil
            return
        }
        guard !isEnabled || tracked.isTile else {
            overlay.hide()
            return
        }
        let control = tracked.control
        let layout: RowLayout
        if tracked.isTile {
            layout = RowLayout(tile: slider)
        } else {
            let lower = tracked.lower.flatMap(AX.frame(of:))
            let higher = tracked.higher.flatMap(AX.frame(of:))
            layout = RowLayout(slider: slider, lower: lower, higher: higher)
            follow(key, tracked, value: control == .volume && display.isMuted ? 0 : display.value(control))
        }

        // Accessibility reports where controls end up, not where Control Center's animation has them, so
        // after a move (a module expanding or collapsing) wait for it to finish rather than jump ahead.
        let now = ContinuousClock.now
        let moved = lastLayout[key].map { !$0.isClose(to: layout) } ?? placed.contains(control)
        if moved { settleUntil[key] = now + Self.settleDelay }
        lastLayout[key] = layout
        placed.insert(control)
        if let until = settleUntil[key], now < until {
            overlay.fadeAway()
            return
        }
        overlay.show(display, layout: layout, toCocoa: Self.cocoaRect)
    }

    /// Moves Control Center's own disabled slider to our value, so its greyed-out knob stays under ours.
    /// Only when our value changes or the slider is new, never to correct what Control Center does with it.
    private func follow(_ key: String, _ tracked: Tracked, value: Double) {
        guard tracked.canFollow else { return }
        if let last = followed[key], CFEqual(last.slider, tracked.slider), abs(last.value - value) < 0.005 { return }
        followed[key] = (tracked.slider, value)
        let result = AXUIElementSetAttributeValue(tracked.slider, kAXValueAttribute as CFString, NSNumber(value: value))
        if result != .success {
            Self.log.notice("Moving Control Center's slider failed: \(result.rawValue, privacy: .public)")
        }
    }

    /// Whether a point (top-left coordinates) is in a screen's menu bar.
    private static func isInMenuBar(_ point: CGPoint) -> Bool {
        // A pixel's own square, so a click on the very top row (y = 0) still falls inside a screen.
        let cocoa = cocoaRect(CGRect(origin: point, size: CGSize(width: 1, height: 1))).origin
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cocoa) }) else { return false }
        return cocoa.y > screen.visibleFrame.maxY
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

extension RowLayout {
    /// Inside the app's own tile, the row where Apple's Sound module puts it: measured from Apple's
    /// 292 × 64 module, in proportion to the tile's width.
    init(tile: CGRect) {
        let scale = tile.width / 292
        func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: tile.minX + x * scale, y: tile.minY + y, width: width * scale, height: height)
        }
        self.init(slider: rect(34, 35, 180, 14), lower: rect(16, 35, 9, 13), higher: rect(220, 34, 21, 15))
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

    private var panel: NSPanel { window.panel }

    private lazy var window: FreshPanel = {
        let view = FirstMouseHostingView(rootView: OverlayRow(state: state))
        // The app sizes the panel to the row; SwiftUI sizing it too loops until AppKit gives up.
        view.sizingOptions = []
        return FreshPanel(content: view, make: Self.makePanel)
    }()

    private static func makePanel() -> NSPanel {
        let panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        return panel
    }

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
        if let since = fadingSince {
            // Control Center is closing; if it's still here after its fade, it didn't close after all.
            guard ContinuousClock.now - since > Self.closeWait else { return }
            fadingSince = nil
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.fadeIn
                panel.animator().alphaValue = 1
            }
            return
        }
        if isFadingAway {
            // Back before it finished going: fade in again from wherever it got to.
            isFadingAway = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.fadeIn
                panel.animator().alphaValue = 1
            }
            return
        }
        guard !window.isVisible else { return }
        // Fades in, as Control Center's own content does when a module finishes expanding.
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeIn
            panel.animator().alphaValue = 1
        }
    }

    private var fadingSince: ContinuousClock.Instant?

    /// Fades out in place as Control Center closes, as the Sound module does.
    func fadeOut() {
        guard window.isVisible, fadingSince == nil else { return }
        fadingSince = .now
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = 0
        }
    }

    private var isFadingAway = false

    /// Control Center opened again as it closed: back in, rather than waiting out the close.
    func cancelFade() {
        guard fadingSince != nil else { return }
        // Stays out until Control Center shows again, then fades in (see `show`).
        fadingSince = .now - Self.closeWait + ControlCenterOverlay.reopenHold
    }

    /// How long after starting to fade out with Control Center it counts as not having closed after all.
    private static let closeWait: Duration = .milliseconds(500)

    /// Fades out with Control Center's grid, as another module expands or this one moves: the grid stays
    /// a moment, then goes over about a fifth of a second (measured from screen recordings).
    func fadeAway() {
        guard window.isVisible, !isFadingAway, fadingSince == nil else { return }
        isFadingAway = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = ModuleOverlay.gridFade
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                guard self.isFadingAway else { return }
                self.isFadingAway = false
                self.window.dismiss()
                self.shownFrame = nil
            }
        }
    }

    func hide() {
        fadingSince = nil
        isFadingAway = false
        guard window.isVisible else { return }
        window.dismiss()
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
                StepIcon(symbol: control.lowerSymbol, frame: lower) { display.step(control, by: -KeyStep.normal); Donations.step(control, up: false, on: display) }
            }
            if let higher = layout.higher {
                StepIcon(symbol: control.higherSymbol, frame: higher) { display.step(control, by: KeyStep.normal); Donations.step(control, up: true, on: display) }
            }
            ControlCenterSlider(
                value: control == .volume && display.isMuted ? 0 : display.value(control),
                label: control.title
            ) { display.set(control, to: $0); Donations.level(control, $0, on: display) }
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

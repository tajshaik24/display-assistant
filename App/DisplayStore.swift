import AppKit
import DisplayKit
import OSLog
import WidgetKit

/// Tracks controllable displays, routes commands to them and keeps their brightness in sync.
@MainActor
final class DisplayStore: ObservableObject {
    static let shared = DisplayStore()

    /// DDC monitors plus natively controlled displays. Anything that answers neither way is never shown or touched.
    @Published private(set) var displays: [DisplayModel] = []
    /// True while connected displays are still being queried for the first time.
    @Published private(set) var isLoading = false
    /// When on, every display shows the same brightness: a change on any one moves the others to match.
    @Published var isSyncEnabled = UserDefaults.standard.bool(forKey: DisplayStore.syncKey) {
        didSet {
            UserDefaults.standard.set(isSyncEnabled, forKey: Self.syncKey)
            updateNativePolling()
            // The leader isn't polled while sync is off, so read its current brightness before matching to it.
            syncLeader()?.refreshNativeBrightness { [weak self] in self?.alignSync() }
            // Sync may have just taken the monitors over from the time of day, or handed them back.
            timeOfDay.reapply()
        }
    }
    /// When on, monitors move between a day and a night brightness around sunrise and sunset.
    @Published var followsTimeOfDay = UserDefaults.standard.bool(forKey: DisplayStore.timeOfDayKey) {
        didSet {
            UserDefaults.standard.set(followsTimeOfDay, forKey: Self.timeOfDayKey)
            followsTimeOfDay ? timeOfDay.start() : timeOfDay.stop()
        }
    }

    private var candidates: [DisplayModel] = []
    private var refreshTask: Task<Void, Never>?
    private var nativePoll: Timer?
    private var avServiceObserver: AnyObject?
    private lazy var timeOfDay = TimeOfDayBrightness { [weak self] in
        guard let self, self.syncedAppleDisplay == nil else { return [] }
        return self.commandTargets(for: .brightness)
    }

    private static let syncKey = "syncBrightness"
    private static let timeOfDayKey = "timeOfDayBrightness"
    private static let nativePollInterval: TimeInterval = 1.5

    private init() {
        isLoading = true
        refreshTask = Task { await refresh() }

        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        // The time of day may have moved on while the monitors slept, with the Mac itself awake.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.followsTimeOfDay == true { self?.scheduleRefresh() }
            }
        }
        // A monitor can re-link (after it wakes, say) with neither of the above, leaving its DDC channel dead.
        avServiceObserver = DisplayDiscovery.observeAVServices { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        DistributedNotificationCenter.default().addObserver(forName: Shared.commandNotification, object: nil, queue: .main) { [weak self] notification in
            let command = (notification.object as? String).flatMap { DisplayCommand($0) }
            MainActor.assumeIsolated {
                if let command { self?.perform(command) }
            }
        }
        if followsTimeOfDay { timeOfDay.start() }
    }

    /// Sync needs at least two displays with brightness.
    var canSync: Bool { displays.filter { $0.supports(.brightness) }.count > 1 }

    // MARK: - Targeting

    /// The display a key press is meant for: the one under the pointer, if the app drives `control`
    /// on it. Otherwise (a built-in screen, a Studio Display, a monitor's brightness in HDR, ...) the
    /// system should handle the key, so this returns nil and the key passes through.
    func targetDisplay(for control: DisplayModel.Control) -> DisplayModel? {
        let pointer = NSEvent.mouseLocation
        // Off every screen, leave the key to macOS rather than guess.
        guard let screen = NSScreen.containing(pointer) else { return nil }
        let display = displays.first { $0.screen == screen }
        return display?.controlsDirectly(control) == true ? display : nil
    }

    /// The display the Mac's sound is going to, when the app drives its volume. Nil while sound goes to
    /// speakers, headphones or a Studio Display, which macOS handles itself.
    func soundOutputDisplay() -> DisplayModel? {
        guard let deviceName = AudioOutput.displayDeviceName else { return nil }
        if let named = display(named: deviceName), named.supports(.volume) { return named }
        // The names can differ; that is only safe to ignore when a single display has speakers.
        let speakers = commandTargets(for: .volume)
        return speakers.count == 1 ? speakers[0] : nil
    }

    /// Displays that commands without pointer context (Control Center, Siri, Shortcuts) act on:
    /// the ones the app drives over DDC, since macOS already covers the rest. With sync on, one is enough for
    /// brightness — the others follow.
    func commandTargets(for control: DisplayModel.Control) -> [DisplayModel] {
        let targets = displays.filter { $0.controlsDirectly(control) }
        return control == .brightness && isSyncEnabled ? Array(targets.prefix(1)) : targets
    }

    /// Re-reads every display, so changes made with a monitor's own buttons show up.
    func refreshValues() {
        for display in displays { display.refresh() }
    }

    func display(named name: String) -> DisplayModel? {
        displays.first { $0.name == name }
    }

    func perform(_ command: DisplayCommand) {
        let control: DisplayModel.Control
        switch command {
        case .showPanel:
            QuickPanel.shared.show()
            return
        case .showSound:
            QuickPanel.shared.show(.sound)
            return
        case .replaceSound, .restoreSound:
            do {
                try command == .replaceSound ? ControlCenterLayout.replaceSound() : ControlCenterLayout.restoreSound()
            } catch {
                Logger(subsystem: "com.tajshaik.DisplayAssistant", category: "ControlCenterLayout")
                    .error("\(command.string, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
            return
        case .setBrightness: control = .brightness
        case .setVolume, .mute, .unmute: control = .volume
        }
        let targets = commandTargets(for: control)
        for display in targets {
            switch command {
            case .setBrightness(let percent), .setVolume(let percent): display.set(control, to: Double(percent) / 100)
            case .mute: display.setMuted(true)
            case .unmute: display.setMuted(false)
            case .showPanel, .showSound, .replaceSound, .restoreSound: break
            }
        }
        if let display = targets.first { HUD.shared.show(control, for: display) }
        // Control Center records the new mute state up front; put it right if no display took the command.
        if command == .mute || command == .unmute { publishMuteState() }
    }

    // MARK: - Sync

    /// Brings every display to the leader's brightness, when sync is switched on or displays connect.
    private func alignSync() {
        guard isSyncEnabled, let leader = syncLeader() else { return }
        matchOthers(to: leader, leader.value(.brightness))
    }

    /// The Apple display the others follow while sync is on. Its light sensor knows better than the clock,
    /// so the time of day leaves brightness alone meanwhile.
    var syncedAppleDisplay: DisplayModel? {
        guard isSyncEnabled, canSync else { return nil }
        let apple = displays.filter { $0.supports(.brightness) && !$0.controlsDirectly(.brightness) }
        return apple.first(where: \.isBuiltIn) ?? apple.first
    }

    /// The display the others are matched to when sync starts: the Apple display when there is one,
    /// since macOS moves it through auto-brightness and its keys.
    private func syncLeader() -> DisplayModel? {
        let synced = displays.filter { $0.supports(.brightness) }
        return synced.first(where: \.isBuiltIn) ?? synced.first(where: \.isNative) ?? synced.first
    }

    private func brightnessChanged(on display: DisplayModel, to new: Double, source: DisplayModel.ChangeSource) {
        if source == .user, syncedAppleDisplay == nil {
            // Synced displays all move, so they all learn it.
            let changed = isSyncEnabled ? displays : [display]
            timeOfDay.learn(new, on: changed.filter { $0.controlsDirectly(.brightness) })
        }
        matchOthers(to: display, new)
    }

    private func matchOthers(to display: DisplayModel, _ new: Double) {
        guard isSyncEnabled else { return }
        for other in displays where other !== display && other.supports(.brightness) {
            other.set(.brightness, to: new, source: .sync)
        }
    }

    /// macOS has no public notification for brightness, so native displays are polled while sync needs to
    /// follow them. Cheap: one float read each. Otherwise the panel re-reads them when it opens.
    private func updateNativePolling() {
        let needsPolling = isSyncEnabled && displays.contains(where: \.isNative)
        if needsPolling, nativePoll == nil {
            nativePoll = Timer.scheduledTimer(withTimeInterval: Self.nativePollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollNativeDisplays() }
            }
        } else if !needsPolling {
            nativePoll?.invalidate()
            nativePoll = nil
        }
    }

    private func pollNativeDisplays() {
        for display in displays where display.isNative { display.refreshNativeBrightness() }
    }

    /// Called when a brightness key was left to macOS, so synced displays and an open panel catch up
    /// without waiting for the next poll (or, with sync off, without one at all).
    func nativeBrightnessMayHaveChanged() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.pollNativeDisplays()
        }
    }

    // MARK: - Discovery

    /// Displays need a moment after a reconfiguration or wake before DDC answers again.
    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    private func refresh() async {
        let discovered = await DisplayModel.discover()
        // A newer refresh was scheduled meanwhile and will see the newer state.
        guard !Task.isCancelled else { return }
        candidates = discovered.map { discovered in
            let model = DisplayModel(discovered)
            model.onMuteChange = { [weak self] in self?.publishMuteState() }
            model.onLoad = { [weak self] in self?.publishControllable() }
            model.onBrightnessChange = { [weak self] display, new, source in
                self?.brightnessChanged(on: display, to: new, source: source)
            }
            return model
        }
        publishControllable()
    }

    private func publishControllable() {
        displays = candidates.filter(\.isControllable)
        isLoading = candidates.contains { !$0.isLoaded }
        alignSync()
        timeOfDay.reapply()
        updateNativePolling()
        publishMuteState()
    }

    /// Lets actions that may have just launched the app wait for the displays to be queried.
    func waitUntilLoaded() async {
        for _ in 0..<40 where isLoading {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func publishMuteState() {
        let speakers = displays.filter { $0.supports(.volume) }
        let muted = !speakers.isEmpty && speakers.allSatisfy(\.isMuted)
        guard Shared.defaults.object(forKey: Shared.mutedKey) as? Bool != muted else { return }
        Shared.defaults.set(muted, forKey: Shared.mutedKey)
        ControlCenter.shared.reloadControls(ofKind: Shared.muteControlKind)
    }
}

enum KeyStep {
    /// macOS moves brightness and volume in sixteenths; ⌥⇧ gives quarter steps.
    static let normal = 1.0 / 16
    static let fine = 1.0 / 64
}

extension NSScreen {
    /// The screen under `point`, edges included: the pointer can rest on a screen's top edge (the menu bar),
    /// which `frame.contains` leaves out.
    static func containing(_ point: CGPoint) -> NSScreen? {
        screens.first {
            ($0.frame.minX...$0.frame.maxX).contains(point.x) && ($0.frame.minY...$0.frame.maxY).contains(point.y)
        }
    }
}

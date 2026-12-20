import AppKit

/// Connects the keyboard's brightness and volume keys to the displays.
@MainActor
final class KeyboardController: ObservableObject {
    @Published private(set) var isActive = false

    private let store: DisplayStore
    /// Held or quickly repeated keys trust the last value instead of reading the monitor on every press.
    private static let staleAfter: Duration = .seconds(5)
    private let tap = MediaKeyTap()
    private var trustPoll: Timer?

    init(store: DisplayStore) {
        self.store = store
        tap.ownsKey = { [weak self] key in self?.target(for: key) != nil }
        tap.handler = { [weak self] key, fine in self?.handle(key, fine: fine) }
        activate()
    }

    /// Asks for the Accessibility permission, then starts as soon as it is granted.
    func requestAccess() {
        MediaKeyTap.requestTrust()
        activate()
    }

    private func activate() {
        if MediaKeyTap.isTrusted, tap.start() {
            isActive = true
            trustPoll?.invalidate()
            trustPoll = nil
        } else if trustPoll == nil {
            // There is no notification for the permission being granted, so poll until it is.
            trustPoll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.activate() }
            }
        }
    }

    private func target(for key: MediaKey) -> DisplayModel? {
        switch key {
        case .brightnessUp, .brightnessDown:
            let target = store.targetDisplay(for: .brightness)
            // The key goes to macOS instead; if that moves a native display, synced displays should follow promptly.
            if target == nil { store.nativeBrightnessMayHaveChanged() }
            return target
        case .volumeUp, .volumeDown, .mute:
            return store.soundOutputDisplay()
        }
    }

    private func handle(_ key: MediaKey, fine: Bool) {
        guard let display = target(for: key) else { return }
        // The monitor's own buttons may have moved it since we last looked, so step from what it reports now.
        display.refresh(ifOlderThan: Self.staleAfter) { self.apply(key, fine: fine, to: display) }
    }

    private func apply(_ key: MediaKey, fine: Bool, to display: DisplayModel) {
        let step = fine ? KeyStep.fine : KeyStep.normal
        switch key {
        case .brightnessUp: display.step(.brightness, by: step)
        case .brightnessDown: display.step(.brightness, by: -step)
        case .volumeUp: display.step(.volume, by: step)
        case .volumeDown: display.step(.volume, by: -step)
        case .mute: display.setMuted(!display.isMuted)
        }
        switch key {
        case .brightnessUp: Donations.step(.brightness, up: true, on: display)
        case .brightnessDown: Donations.step(.brightness, up: false, on: display)
        case .volumeUp: Donations.step(.volume, up: true, on: display)
        case .volumeDown: Donations.step(.volume, up: false, on: display)
        case .mute: Donations.mute(display.isMuted, on: display)
        }
        switch key {
        case .brightnessUp, .brightnessDown: HUD.shared.show(.brightness, for: display)
        case .volumeUp, .volumeDown, .mute: HUD.shared.show(.volume, for: display)
        }
    }
}

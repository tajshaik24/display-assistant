import AppKit
import DisplayKit
import SwiftUI

/// UI-facing state for one display. Values are normalized to 0...1.
@MainActor
final class DisplayModel: ObservableObject, Identifiable {
    enum Control: CaseIterable {
        case brightness, volume

        var code: VCPCode {
            switch self {
            case .brightness: .brightness
            case .volume: .volume
            }
        }
    }

    /// Where a brightness change came from.
    enum ChangeSource {
        /// Someone, through the app: the panel, the keys, Control Center, Shortcuts.
        case user
        /// Sync, matching this display to another.
        case sync
        case timeOfDay
        /// Read back from the display: its own buttons, or macOS.
        case external
    }

    let id: CGDirectDisplayID
    /// The model name macOS reports. It matches the display to its sound output and to Control Center, so
    /// it never changes; what people see is `displayName`.
    let name: String
    /// The display's UUID, which survives reconnecting and sleep, unlike its CGDirectDisplayID.
    let uuid: String
    let isBuiltIn: Bool
    /// True when macOS controls the brightness itself: built-in, Studio Display, ..., and third-party
    /// monitors while HDR is on. Brightness then goes through macOS; a third-party monitor's volume
    /// still goes over DDC.
    let isNative: Bool
    /// Whether the display is one of macOS's own (built-in, Apple's, an LG UltraFine), whose brightness is left
    /// to macOS. macOS also controls any other monitor's brightness, but only while HDR is on.
    private let isManagedByMacOS: Bool

    @Published private(set) var values: [Control: Double] = [:]
    @Published private(set) var isMuted = false
    @Published private(set) var isLoaded = false
    @Published private(set) var isHDREnabled: Bool
    let supportsHDR: Bool

    /// Called whenever the mute state changes, so it can be mirrored to Control Center.
    var onMuteChange: (() -> Void)?
    /// Called each time the display has been queried, whether or not it answered.
    var onLoad: (() -> Void)?
    /// Called with the new brightness when it changes for any reason other than sync itself: the user,
    /// a command, the time of day, or (for native displays) macOS.
    var onBrightnessChange: ((DisplayModel, Double, ChangeSource) -> Void)?

    /// False for displays that answer neither way; those are left alone.
    var isControllable: Bool { !values.isEmpty }

    /// Nil for displays without DDC (Apple's own).
    private let writer: DDCWriter?
    private var maxima: [Control: UInt16] = [:]
    private var supportsMute = false

    private var isReading = false
    private var isReadingNative = false
    private var nativeReadWaiters: [() -> Void] = []
    private var readWaiters: [() -> Void] = []
    /// Bumped on every local change, so a read that was in flight meanwhile doesn't undo it.
    private var localChanges = 0
    /// When the values were last known to match the monitor: read from it, or written by us.
    private var lastSynced: ContinuousClock.Instant?

    // A display that has just woken or been plugged in can take a few seconds to answer.
    private static let loadAttempts = 4
    private static let loadRetryDelay: Duration = .seconds(3)

    /// DisplayServices calls are synchronous and can stall (around sleep and wake, say). Kept off the main
    /// thread, where the key tap runs: a stall there holds up the brightness keys for macOS too.
    /// Serial, so a read queued after a write sees it.
    private static let nativeQueue = DispatchQueue(label: "DisplayAssistant.native")

    /// Smallest native brightness movement treated as a real change rather than rounding.
    private static let nativeChangeThreshold = 0.015

    // DDC mute values per the MCCS spec.
    private static let muteOn: UInt16 = 1
    private static let muteOff: UInt16 = 2

    /// A display as found, with what macOS reports about it, all read on `nativeQueue`.
    struct Discovered: @unchecked Sendable {
        let display: ControllableDisplay
        let supportsHDR: Bool
        let isHDREnabled: Bool
        let nativeBrightness: Double?
    }

    /// Finds the connected displays. Discovery makes DisplayServices calls, so it runs on `nativeQueue`.
    static func discover() async -> [Discovered] {
        let names = DisplayDiscovery.screenNames()
        return await withCheckedContinuation { continuation in
            nativeQueue.async {
                continuation.resume(returning: DisplayDiscovery.displays(names: names).map { display in
                    Discovered(
                        display: display,
                        supportsHDR: HDRMode.isSupported(display.id),
                        isHDREnabled: HDRMode.isEnabled(display.id),
                        nativeBrightness: display.hasNativeBrightness ? NativeBrightness.get(display.id) : nil
                    )
                })
            }
        }
    }

    init(_ discovered: Discovered) {
        let display = discovered.display
        id = display.id
        name = display.name
        uuid = Self.uuid(of: display.id)
        isBuiltIn = display.isBuiltIn
        isNative = display.hasNativeBrightness
        supportsHDR = discovered.supportsHDR
        isHDREnabled = discovered.isHDREnabled
        isManagedByMacOS = display.hasNativeBrightness && (display.ddc == nil || !discovered.isHDREnabled)
        writer = display.ddc.map { DDCWriter(ddc: $0, label: "DisplayAssistant.ddc.\(display.id)") }
        if isNative { values[.brightness] = discovered.nativeBrightness }
        if writer != nil {
            loadDDC()
        } else {
            isLoaded = true
        }
    }

    /// Whether the app drives `control` itself, rather than leaving it (and its keys) to macOS. macOS
    /// handles brightness keys only for its own displays, so a third-party monitor in HDR still needs the app.
    func controlsDirectly(_ control: Control) -> Bool {
        supports(control) && !(control == .brightness && isManagedByMacOS)
    }

    /// Switching makes macOS reconfigure the display, after which the store rediscovers it.
    /// - Returns: Whether HDR is now in the requested state.
    @discardableResult
    func setHDR(_ enabled: Bool) -> Bool {
        guard supportsHDR else { return false }
        guard enabled != isHDREnabled else { return true }
        guard HDRMode.setEnabled(id, enabled) else { return false }
        isHDREnabled = enabled
        return true
    }

    /// The name given in the panel, or the model name.
    var displayName: String { DisplayNames.shared.name(for: uuid) ?? name }

    static func uuid(of id: CGDirectDisplayID) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let string = CFUUIDCreateString(nil, uuid) as String?
        else { return "display-\(id)" }
        return string
    }

    var screen: NSScreen? {
        NSScreen.screens.first { $0.displayID == id }
    }

    func supports(_ control: Control) -> Bool { values[control] != nil }

    func value(_ control: Control) -> Double { values[control] ?? 0 }

    /// - Parameter source: `.sync` changes aren't reported to `onBrightnessChange`, so they don't echo back.
    func set(_ control: Control, to newValue: Double, source: ChangeSource = .user) {
        guard supports(control) else { return }
        let old = value(control)
        let new = min(1, max(0, newValue))
        values[control] = new
        write(control, old: old, new: new)
        noteLocalChange()

        // Like macOS, touching the volume brings sound back.
        if control == .volume, isMuted, new > 0 { setMuted(false) }
        if control == .brightness, source != .sync, new != old { onBrightnessChange?(self, new, source) }
    }

    func step(_ control: Control, by delta: Double) {
        set(control, to: value(control) + delta)
    }

    func setMuted(_ muted: Bool) {
        guard muted != isMuted, let writer, supportsMute || supports(.volume) else { return }
        isMuted = muted
        noteLocalChange()
        if supportsMute {
            writer.set(.mute, to: muted ? Self.muteOn : Self.muteOff)
        } else if let max = maxima[.volume] {
            // Displays without a mute command get their volume zeroed instead.
            writer.set(.volume, to: muted ? 0 : UInt16((value(.volume) * Double(max)).rounded()))
        }
        onMuteChange?()
    }

    /// Re-reads the display to pick up changes made outside the app (its own buttons, macOS), then calls
    /// `completion` once the values are current. DDC values read or written within `maxAge` are trusted as
    /// they are; native brightness is always re-read.
    func refresh(ifOlderThan maxAge: Duration = .zero, then completion: (() -> Void)? = nil) {
        let isFresh = lastSynced.map { ContinuousClock.now - $0 < maxAge } ?? false
        refreshNativeBrightness { [weak self] in
            guard let self, !isFresh else {
                completion?()
                return
            }
            self.readDDC(then: completion)
        }
    }

    func refresh(ifOlderThan maxAge: Duration = .zero) async {
        await withCheckedContinuation { continuation in
            refresh(ifOlderThan: maxAge) { continuation.resume() }
        }
    }

    /// Picks up brightness changes made outside the app: auto-brightness, the native keys, Control Center.
    /// Then calls `completion`, right away for displays without native brightness. Calls made while a read
    /// is in flight (a stalled one, say) share its result rather than stacking another.
    func refreshNativeBrightness(then completion: (() -> Void)? = nil) {
        guard isNative else {
            completion?()
            return
        }
        if let completion { nativeReadWaiters.append(completion) }
        guard !isReadingNative else { return }
        isReadingNative = true
        let id = id
        let changesAtStart = localChanges
        Self.nativeQueue.async { [weak self] in
            let current = NativeBrightness.get(id)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isReadingNative = false
                // A local change made meanwhile is newer than what was read.
                if let current, self.localChanges == changesAtStart {
                    let old = self.value(.brightness)
                    if abs(current - old) > Self.nativeChangeThreshold {
                        self.values[.brightness] = current
                        self.onBrightnessChange?(self, current, .external)
                    }
                }
                let waiters = self.nativeReadWaiters
                self.nativeReadWaiters = []
                for waiter in waiters { waiter() }
            }
        }
    }

    private func write(_ control: Control, old: Double, new: Double) {
        if let writer, let max = maxima[control] {
            // Only talk to the monitor when its own (coarser) scale actually moves.
            let raw = UInt16((new * Double(max)).rounded())
            if raw != UInt16((old * Double(max)).rounded()) { writer.set(control.code, to: raw) }
        } else if isNative, control == .brightness {
            let id = id
            Self.nativeQueue.async { NativeBrightness.set(id, to: new) }
        }
    }

    /// Controls that go over DDC: all of them, except brightness when macOS has it.
    private var ddcControls: [Control] {
        Control.allCases.filter { !($0 == .brightness && isNative) }
    }

    private func noteLocalChange() {
        localChanges += 1
        lastSynced = .now
    }

    private func loadDDC(attempt: Int = 1) {
        readDDC { [weak self] in
            guard let self else { return }
            self.isLoaded = true
            self.onLoad?()

            if self.maxima.isEmpty, !self.supportsMute, attempt < Self.loadAttempts {
                Task { [weak self] in
                    try? await Task.sleep(for: Self.loadRetryDelay)
                    self?.loadDDC(attempt: attempt + 1)
                }
            }
        }
    }

    /// Reads every control from the monitor. Calls made while a read is in flight share its result.
    private func readDDC(then completion: (() -> Void)?) {
        guard let writer else {
            completion?()
            return
        }
        if let completion { readWaiters.append(completion) }
        guard !isReading else { return }
        isReading = true
        let changesAtStart = localChanges
        writer.read(ddcControls.map(\.code) + [.mute]) { [weak self] results in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isReading = false
                if self.localChanges == changesAtStart, !results.isEmpty {
                    self.apply(results)
                    self.lastSynced = .now
                }
                let waiters = self.readWaiters
                self.readWaiters = []
                for waiter in waiters { waiter() }
            }
        }
    }

    private func apply(_ results: [VCPCode: VCPValue]) {
        if let mute = results[.mute] {
            supportsMute = true
            setMutedFromMonitor(mute.current == Self.muteOn)
        }
        for control in ddcControls {
            guard let result = results[control.code], result.max > 0 else { continue }
            maxima[control] = result.max
            let old = values[control]
            // Keep our finer value while it still maps to what the monitor reports.
            if let old, UInt16((old * Double(result.max)).rounded()) == result.current { continue }
            if control == .volume, isMuted, !supportsMute {
                // Muted by zeroing the volume: keep the level to restore, unless it was turned up on the monitor.
                guard result.current > 0 else { continue }
                setMutedFromMonitor(false)
            }
            let new = Double(result.current) / Double(result.max)
            values[control] = new
            if control == .brightness, old != nil { onBrightnessChange?(self, new, .external) }
        }
    }

    private func setMutedFromMonitor(_ muted: Bool) {
        guard muted != isMuted else { return }
        isMuted = muted
        onMuteChange?()
    }
}

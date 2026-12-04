import AppKit
import CoreAudio
import OSLog

/// Per-app volume: lists the apps playing sound, and plays an app quieter than the rest when asked.
///
/// An app left at full volume is never touched. Turned down (or muted), its sound is captured with a
/// Core Audio process tap, which silences it at the source, and played again at the chosen level on the
/// current output, through a private aggregate device. That adds a few milliseconds of delay, and needs
/// the System Audio Recording permission, asked for the first time an app is turned down.
@MainActor
final class AppVolumeMixer: ObservableObject {
    static let shared = AppVolumeMixer()

    struct App: Identifiable, Equatable {
        /// The app's process ID: the app the user sees, not the helper process that may be playing for it.
        let id: pid_t
        let name: String
        let icon: NSImage?
        /// The audio processes playing for this app (a browser has several).
        var processes: [AudioObjectID]
    }

    @Published private(set) var apps: [App] = []
    /// Chosen levels by bundle ID, so an app keeps its level while it stops and starts playing.
    @Published private(set) var levels: [String: Double] = [:]
    @Published private(set) var muted: Set<String> = []

    fileprivate static let log = Logger(subsystem: "com.tajshaik.DisplayAssistant", category: "AppVolume")

    private var taps: [pid_t: AppTap] = [:]
    private var bundleIDs: [pid_t: String] = [:]
    private var timer: Timer?
    private var listening = false

    /// Starts following which apps play sound; cheap while nothing is turned down.
    func start() {
        guard !listening else { return }
        listening = true
        refresh()
        // Process list and output changes arrive on Core Audio's own queue.
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = CoreAudioProperty.address(selector)
            AudioObjectAddPropertyListenerBlock(system, &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    if selector == kAudioHardwarePropertyDefaultOutputDevice { self?.rebuildTaps() }
                    self?.refresh()
                }
            }
        }
        // Whether a process is playing has no system-wide notification; a slow poll catches it.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func level(of app: App) -> Double {
        guard let bundleID = bundleIDs[app.id] else { return 1 }
        return muted.contains(bundleID) ? 0 : levels[bundleID] ?? 1
    }

    func isMuted(_ app: App) -> Bool {
        bundleIDs[app.id].map(muted.contains) ?? false
    }

    func setLevel(_ level: Double, for app: App) {
        guard let bundleID = bundleIDs[app.id] else { return }
        levels[bundleID] = min(1, max(0, level))
        if level > 0 { muted.remove(bundleID) }
        apply(to: app)
    }

    func setMuted(_ isMuted: Bool, for app: App) {
        guard let bundleID = bundleIDs[app.id] else { return }
        if isMuted { muted.insert(bundleID) } else { muted.remove(bundleID) }
        apply(to: app)
    }

    // MARK: - Following the apps

    private func refresh() {
        var byApp: [pid_t: App] = [:]
        for process in CoreAudioProperty.array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) as [AudioObjectID] {
            let isPlaying: UInt32 = CoreAudioProperty.value(process, kAudioProcessPropertyIsRunningOutput) ?? 0
            // An app already turned down keeps its row while its sound is captured.
            guard let pid: pid_t = CoreAudioProperty.value(process, kAudioProcessPropertyPID),
                  pid != getpid() else { continue }
            let owner = Self.responsibleApp(for: pid)
            guard isPlaying != 0 || taps[owner?.processIdentifier ?? pid] != nil,
                  let owner, owner.activationPolicy == .regular else { continue }
            let id = owner.processIdentifier
            bundleIDs[id] = owner.bundleIdentifier ?? "pid-\(id)"
            byApp[id, default: App(id: id, name: owner.localizedName ?? "App", icon: owner.icon, processes: [])]
                .processes.append(process)
        }
        let updated = byApp.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if updated != apps { apps = updated }
        // Apps that quit, or whose helpers changed, get their taps remade.
        for (pid, tap) in taps {
            guard let app = byApp[pid] else {
                tap.stop()
                taps[pid] = nil
                continue
            }
            if tap.processes != app.processes { apply(to: app, rebuild: true) }
        }
    }

    /// The app a process plays for: a browser's or WebKit's helper processes count as their app.
    private static func responsibleApp(for pid: pid_t) -> NSRunningApplication? {
        let responsible = Responsibility.pid(responsibleFor: pid) ?? pid
        return NSRunningApplication(processIdentifier: responsible) ?? NSRunningApplication(processIdentifier: pid)
    }

    // MARK: - Taps

    private func apply(to app: App, rebuild: Bool = false) {
        let level = Float(self.level(of: app))
        if level >= 0.999 {
            taps[app.id]?.stop()
            taps[app.id] = nil
            return
        }
        if let tap = taps[app.id], !rebuild {
            tap.gain = level
            return
        }
        taps[app.id]?.stop()
        taps[app.id] = nil
        do {
            let tap = try AppTap(processes: app.processes, name: app.name)
            tap.gain = level
            taps[app.id] = tap
        } catch {
            Self.log.error("Couldn't turn down \(app.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The output changed: taps play to the old one, so each is made again for the new one.
    private func rebuildTaps() {
        for app in apps where taps[app.id] != nil { apply(to: app, rebuild: true) }
    }
}

/// One app's captured sound, played back on the default output at `gain`.
private final class AppTap {
    let processes: [AudioObjectID]
    /// Read on the audio thread; a Float store is atomic on Apple silicon and Intel alike.
    var gain: Float {
        get { gainStorage.pointee }
        set { gainStorage.pointee = newValue }
    }

    private let gainStorage = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?

    struct Failure: LocalizedError {
        let step: String
        let status: OSStatus
        var errorDescription: String? { "\(step) failed (\(status))" }
    }

    init(processes: [AudioObjectID], name: String) throws {
        self.processes = processes
        gainStorage.initialize(to: 1)

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Display Assistant: \(name)"
        description.isPrivate = true
        // The app goes silent at the source; only the copy played below is heard.
        description.muteBehavior = .mutedWhenTapped
        try check("Creating the tap", AudioHardwareCreateProcessTap(description, &tapID))

        guard let outputUID = CoreAudioProperty.defaultOutputUID else {
            stop()
            throw Failure(step: "Finding the output", status: kAudioHardwareBadDeviceError)
        }
        let tapUID = description.uuid.uuidString
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Display Assistant: \(name)",
            kAudioAggregateDeviceUIDKey: "com.tajshaik.DisplayAssistant.app-volume.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]],
        ]
        do {
            try check("Creating the playback device", AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID))
            let gain = gainStorage
            try check("Adding the playback", AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, nil) { _, input, _, output, _ in
                AppTap.copy(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)),
                            to: UnsafeMutableAudioBufferListPointer(output), gain: gain.pointee)
            })
            try check("Starting playback", AudioDeviceStart(aggregateID, ioProc))
        } catch {
            stop()
            throw error
        }
    }

    /// Copies the tap's samples (32-bit float, as taps deliver them) into the output, scaled.
    /// Channels are matched by position, repeating the tap's if the output has more.
    /// Runs on the real-time audio thread, so it allocates nothing.
    private static func copy(_ input: UnsafeMutableAudioBufferListPointer, to output: UnsafeMutableAudioBufferListPointer, gain: Float) {
        // Channels are counted across buffers, the same way for interleaved and planar audio.
        var inputCount = 0
        for buffer in input where buffer.mData != nil { inputCount += Int(buffer.mNumberChannels) }

        /// The tap's channel `index`: its samples, the distance between them, and how many there are.
        func inputChannel(_ index: Int) -> (UnsafeMutablePointer<Float>, stride: Int, frames: Int)? {
            var remaining = index
            for buffer in input {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self), buffer.mNumberChannels > 0 else { continue }
                let channels = Int(buffer.mNumberChannels)
                if remaining < channels {
                    return (data + remaining, channels, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels))
                }
                remaining -= channels
            }
            return nil
        }

        var index = 0
        for buffer in output {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self), buffer.mNumberChannels > 0 else { continue }
            let channels = Int(buffer.mNumberChannels)
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            for channel in 0..<channels {
                defer { index += 1 }
                var count = 0
                if inputCount > 0, let source = inputChannel(index % inputCount) {
                    count = min(frames, source.frames)
                    for frame in 0..<count { data[frame * channels + channel] = source.0[frame * source.stride] * gain }
                }
                for frame in count..<frames { data[frame * channels + channel] = 0 }
            }
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProc {
                AudioDeviceStop(aggregateID, ioProc)
                AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        ioProc = nil
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    deinit {
        stop()
        gainStorage.deallocate()
    }

    private func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw Failure(step: step, status: status) }
    }
}

// MARK: - Core Audio helpers

private enum CoreAudioProperty {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.pointee
    }

    static func array<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [T] {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: count)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return [] }
        return Array(UnsafeBufferPointer(start: pointer, count: Int(size) / MemoryLayout<T>.stride))
    }

    static var defaultOutputUID: String? {
        guard let device: AudioDeviceID = value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice),
              device != kAudioObjectUnknown,
              let uid: Unmanaged<CFString> = value(device, kAudioDevicePropertyDeviceUID) else { return nil }
        return uid.takeRetainedValue() as String
    }
}

/// The process macOS holds responsible for another, such as Safari for its WebKit processes. There is
/// no public API for this; the call is looked up at run time, and its absence only loses that grouping.
private enum Responsibility {
    private typealias Function = @convention(c) (pid_t) -> pid_t
    private static let function: Function? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: Function.self)
    }()

    static func pid(responsibleFor pid: pid_t) -> pid_t? {
        guard let function else { return nil }
        let responsible = function(pid)
        return responsible > 0 ? responsible : nil
    }
}

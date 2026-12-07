import AppKit
import CoreAudio
import OSLog

/// Per-app volume and output: lists the apps playing sound, and plays an app quieter than the rest, or
/// on another output, when asked.
///
/// An app left at full volume on the system's output is never touched. Otherwise its sound is captured
/// with a Core Audio process tap, which silences it at the source, and played again at the chosen level
/// on the chosen output, through a private aggregate device. That adds a few milliseconds of delay, and needs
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
    /// Chosen outputs by bundle ID, as device UIDs, which stay the same when a device reconnects.
    /// An app without one follows the system's output. Kept between launches.
    @Published private(set) var routes: [String: String] =
        UserDefaults.standard.dictionary(forKey: AppVolumeMixer.routesKey) as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(routes, forKey: Self.routesKey) }
    }

    private static let routesKey = "appOutputRoutes"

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
        for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDevices] {
            var address = CoreAudioProperty.address(selector)
            AudioObjectAddPropertyListenerBlock(system, &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    // Taps play to a device of their own choosing: the output changing, or a chosen
                    // device leaving or coming back, means remaking them.
                    if selector != kAudioHardwarePropertyProcessObjectList { self?.rebuildTaps() }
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

    /// The output the app was sent to, or nil if it follows the system's. A chosen output that's
    /// disconnected counts as nil until it's back.
    func output(of app: App) -> AudioDeviceID? {
        guard let bundleID = bundleIDs[app.id], let uid = routes[bundleID] else { return nil }
        return CoreAudioProperty.device(uid: uid)
    }

    /// Sends the app to `output`, or back to the system's output with nil.
    func setOutput(_ output: AudioDeviceID?, for app: App) {
        guard let bundleID = bundleIDs[app.id] else { return }
        routes[bundleID] = output.flatMap(CoreAudioProperty.uid(of:))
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
        // An app that starts playing again, or after a relaunch, goes to the output chosen for it.
        let system = CoreAudioProperty.defaultOutputUID
        for app in updated where taps[app.id] == nil
            && output(of: app).flatMap(CoreAudioProperty.uid(of:)).map({ $0 != system }) == true {
            apply(to: app)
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
        let system = CoreAudioProperty.defaultOutputUID
        let output = self.output(of: app).flatMap(CoreAudioProperty.uid(of:)) ?? system
        Self.log.debug("\(app.name, privacy: .public): level \(level), output \(output ?? "none", privacy: .public), system \(system ?? "none", privacy: .public), processes \(app.processes, privacy: .public)")
        if level >= 0.999, output == system {
            taps[app.id]?.stop()
            taps[app.id] = nil
            return
        }
        if let tap = taps[app.id], !rebuild, tap.outputUID == output {
            tap.gain = level
            return
        }
        taps[app.id]?.stop()
        taps[app.id] = nil
        do {
            let tap = try AppTap(processes: app.processes, name: app.name, outputUID: output)
            tap.gain = level
            taps[app.id] = tap
            Self.log.debug("\(app.name, privacy: .public): playing on \(output ?? "none", privacy: .public)")
            // Whether the tap hears the app at all: silence here means the sound isn't being captured.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak tap] in
                guard let tap else { return }
                Self.log.debug("\(app.name, privacy: .public): tap peak after 2 s \(tap.peak)")
            }
        } catch {
            Self.log.error("Couldn't turn down \(app.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The system's output changed, or a device came or went: each app whose sound should now go
    /// somewhere else is moved there.
    private func rebuildTaps() {
        for app in apps { apply(to: app) }
    }
}

/// One app's captured sound, played back on an output (the system's, unless given) at `gain`.
private final class AppTap {
    let processes: [AudioObjectID]
    /// The device played to.
    let outputUID: String
    /// Read on the audio thread; a Float store is atomic on Apple silicon and Intel alike.
    var gain: Float {
        get { gainStorage.pointee }
        set { gainStorage.pointee = newValue }
    }

    private let gainStorage = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    /// The loudest sample the tap has delivered, for diagnostics.
    private let peakStorage = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    var peak: Float { peakStorage.pointee }
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?

    struct Failure: LocalizedError {
        let step: String
        let status: OSStatus
        var errorDescription: String? { "\(step) failed (\(status))" }
    }

    init(processes: [AudioObjectID], name: String, outputUID: String?) throws {
        self.processes = processes
        self.outputUID = outputUID ?? ""

        gainStorage.initialize(to: 1)
        peakStorage.initialize(to: 0)

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Display Assistant: \(name)"
        description.isPrivate = true
        // The app goes silent at the source; only the copy played below is heard.
        description.muteBehavior = .mutedWhenTapped
        try check("Creating the tap", AudioHardwareCreateProcessTap(description, &tapID))

        guard let outputUID, !outputUID.isEmpty else {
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
            let peak = peakStorage
            try check("Adding the playback", AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, nil) { _, input, _, output, _ in
                let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                AppTap.copy(input, to: UnsafeMutableAudioBufferListPointer(output), gain: gain.pointee)
                if peak.pointee == 0, let first = input.first, let data = first.mData?.assumingMemoryBound(to: Float.self) {
                    let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
                    for index in 0..<count where abs(data[index]) > peak.pointee { peak.pointee = abs(data[index]) }
                }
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
        peakStorage.deallocate()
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
              device != kAudioObjectUnknown else { return nil }
        return uid(of: device)
    }

    static func uid(of device: AudioDeviceID) -> String? {
        guard let uid: Unmanaged<CFString> = value(device, kAudioDevicePropertyDeviceUID) else { return nil }
        return uid.takeRetainedValue() as String
    }

    /// The connected device with this UID, if any.
    static func device(uid: String) -> AudioDeviceID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var uid = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &uid) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), pointer, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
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

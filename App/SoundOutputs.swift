import AudioToolbox
import CoreAudio
import Foundation
import IOKit.ps

/// The sound outputs macOS offers, which one is in use, and its volume when macOS can set it itself
/// (a display's volume goes through the display instead).
@MainActor
final class SoundOutputs: ObservableObject {
    static let shared = SoundOutputs()

    struct Output: Identifiable, Equatable {
        let id: AudioDeviceID
        let name: String
        let symbol: String
        /// A monitor over DisplayPort or HDMI, whose volume only the app can set.
        let isDisplay: Bool
        /// Where it goes in the list: built-in first, AirPlay last.
        var order = 1
    }

    @Published private(set) var outputs: [Output] = []
    @Published private(set) var current: AudioDeviceID = kAudioObjectUnknown
    /// The current output's own volume, 0–1, or nil if it has none (a display, say).
    @Published private(set) var systemVolume: Double?
    @Published private(set) var isSystemMuted = false

    private var listening = false
    private var volumeListener: (device: AudioDeviceID, block: AudioObjectPropertyListenerBlock)?

    var currentOutput: Output? { outputs.first { $0.id == current } }

    func start() {
        guard !listening else { return }
        listening = true
        refresh()
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(system, &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func select(_ output: Output) {
        var device = output.id
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &device)
        // A sound effect follows the main output, as choosing it in Sound settings does.
        address = Self.address(kAudioHardwarePropertyDefaultSystemOutputDevice)
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &device)
        refresh()
    }

    func setSystemVolume(_ value: Double) {
        guard current != kAudioObjectUnknown else { return }
        var volume = Float32(min(1, max(0, value)))
        var address = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        AudioObjectSetPropertyData(current, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume)
        if isSystemMuted, volume > 0 { setSystemMuted(false) }
        readVolume()
    }

    func setSystemMuted(_ muted: Bool) {
        guard current != kAudioObjectUnknown else { return }
        var value: UInt32 = muted ? 1 : 0
        var address = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        AudioObjectSetPropertyData(current, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        readVolume()
    }

    // MARK: - Reading

    private func refresh() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let devices: [AudioDeviceID] = Self.array(system, kAudioHardwarePropertyDevices)
        // As Control Center lists them: the Mac's own speakers, then other devices by name, AirPlay last.
        let updated = devices.compactMap(Self.output(for:))
            .sorted { ($0.order, $0.name.lowercased()) < ($1.order, $1.name.lowercased()) }
        if updated != outputs { outputs = updated }
        let device: AudioDeviceID = Self.value(system, kAudioHardwarePropertyDefaultOutputDevice) ?? kAudioObjectUnknown
        if device != current {
            current = device
            followVolume(of: device)
        }
        readVolume()
    }

    private static func output(for device: AudioDeviceID) -> Output? {
        // Only devices that play sound, and not the private ones apps (this one included) make for themselves.
        var address = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        let transport: UInt32 = value(device, kAudioDevicePropertyTransportType) ?? 0
        guard transport != kAudioDeviceTransportTypeAggregate, transport != kAudioDeviceTransportTypeVirtual,
              let name: Unmanaged<CFString> = value(device, kAudioObjectPropertyName) else { return nil }
        let isDisplay = transport == kAudioDeviceTransportTypeDisplayPort || transport == kAudioDeviceTransportTypeHDMI
        var output = Output(id: device, name: name.takeRetainedValue() as String, symbol: symbol(for: transport), isDisplay: isDisplay)
        output.order = transport == kAudioDeviceTransportTypeBuiltIn ? 0 : transport == kAudioDeviceTransportTypeAirPlay ? 2 : 1
        return output
    }

    /// The icon Sound settings shows for each kind of output.
    private static func symbol(for transport: UInt32) -> String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: Host.isPortable ? "laptopcomputer" : "macmini"
        case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI: "display"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "headphones"
        case kAudioDeviceTransportTypeAirPlay: "airplay.audio"
        default: "hifispeaker.fill"
        }
    }

    /// Follows volume and mute changes made elsewhere (the keyboard, Sound settings) on the current output.
    private func followVolume(of device: AudioDeviceID) {
        if let (old, block) = volumeListener {
            for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
                var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput)
                AudioObjectRemovePropertyListenerBlock(old, &address, .main, block)
            }
        }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.readVolume() }
        }
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput)
            AudioObjectAddPropertyListenerBlock(device, &address, .main, block)
        }
        volumeListener = (device, block)
    }

    private func readVolume() {
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        let hasVolume = current != kAudioObjectUnknown
            && AudioObjectHasProperty(current, &address)
            && AudioObjectGetPropertyData(current, &address, 0, nil, &size, &volume) == noErr
        let updated = hasVolume ? Double(volume) : nil
        if updated != systemVolume { systemVolume = updated }
        let muted: UInt32 = Self.value(current, kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput) ?? 0
        if (muted != 0) != isSystemMuted { isSystemMuted = muted != 0 }
    }

    // MARK: - Core Audio

    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var address = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.pointee
    }

    private static func array<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [T] {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: count)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return [] }
        return Array(UnsafeBufferPointer(start: pointer, count: Int(size) / MemoryLayout<T>.stride))
    }
}

private extension Host {
    /// Whether this Mac has a battery, to draw its built-in speakers as a laptop or a desktop.
    static let isPortable: Bool = {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }()
}

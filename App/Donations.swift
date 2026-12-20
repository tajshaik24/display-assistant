import AppIntents

/// Tells the system when someone changes brightness, volume, mute or HDR in the app (the panel, the keys,
/// Control Center), as the intent that would do the same. Siri uses this history to understand what people do
/// with the app and to choose between its actions. Runs from Siri and Shortcuts are recorded by the system.
///
/// Dragging a slider or holding a key makes many changes; each control donates once, after it settles.
@MainActor
enum Donations {
    private static var pending: [String: Task<Void, Never>] = [:]

    /// A level chosen on a slider.
    static func level(_ control: DisplayModel.Control, _ value: Double) {
        let percent = Int((value * 100).rounded())
        settle("\(control)") {
            switch control {
            case .brightness: var i = SetBrightnessIntent(); i.percent = percent; i.donate()
            case .volume: var i = SetVolumeIntent(); i.percent = percent; i.donate()
            }
        }
    }

    /// A step up or down, from a key or a Control Center icon.
    static func step(_ control: DisplayModel.Control, up: Bool) {
        settle("\(control)") {
            switch control {
            case .brightness:
                var i = AdjustBrightnessIntent(); i.direction = up ? .up : .down; i.amount = 10; i.donate()
            case .volume:
                var i = AdjustVolumeIntent(); i.direction = up ? .up : .down; i.amount = 10; i.donate()
            }
        }
    }

    static func mute(_ muted: Bool) {
        settle("mute") { var i = SetMuteIntent(); i.action = muted ? .mute : .unmute; i.donate() }
    }

    static func hdr(_ enabled: Bool) {
        settle("hdr") { var i = SetHDRIntent(); i.action = enabled ? .turnOn : .turnOff; i.donate() }
    }

    private static func settle(_ key: String, donate: @escaping @MainActor () -> Void) {
        pending[key]?.cancel()
        pending[key] = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            pending[key] = nil
            donate()
        }
    }
}

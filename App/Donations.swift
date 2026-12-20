import AppIntents

/// Tells the system when someone changes brightness, volume, mute or HDR in the app (the panel, the keys,
/// Control Center), as the intent that would do the same on that monitor. Siri uses this history to understand what people do
/// with the app and to choose between its actions. Runs from Siri and Shortcuts are recorded by the system.
///
/// Dragging a slider or holding a key makes many changes; each control donates once, after it settles.
@MainActor
enum Donations {
    private static var pending: [String: Task<Void, Never>] = [:]

    /// A level chosen on a slider.
    static func level(_ control: DisplayModel.Control, _ value: Double, on display: DisplayModel) {
        let percent = Int((value * 100).rounded())
        settle("\(control)", display) { monitor in
            switch control {
            case .brightness: var i = SetBrightnessIntent(); i.percent = percent; i.monitor = monitor; i.donate()
            case .volume: var i = SetVolumeIntent(); i.percent = percent; i.monitor = monitor; i.donate()
            }
        }
    }

    /// A step up or down, from a key or a Control Center icon.
    static func step(_ control: DisplayModel.Control, up: Bool, on display: DisplayModel) {
        settle("\(control)", display) { monitor in
            switch control {
            case .brightness:
                var i = AdjustBrightnessIntent(); i.direction = up ? .up : .down; i.amount = 10; i.monitor = monitor; i.donate()
            case .volume:
                var i = AdjustVolumeIntent(); i.direction = up ? .up : .down; i.amount = 10; i.monitor = monitor; i.donate()
            }
        }
    }

    static func mute(_ muted: Bool, on display: DisplayModel) {
        settle("mute", display) { monitor in
            var i = SetMuteIntent(); i.action = muted ? .mute : .unmute; i.monitor = monitor; i.donate()
        }
    }

    static func hdr(_ enabled: Bool, on display: DisplayModel) {
        settle("hdr", display) { monitor in
            var i = SetHDRIntent(); i.action = enabled ? .turnOn : .turnOff; i.monitor = monitor; i.donate()
        }
    }

    /// Donates once `display`'s `kind` of change has settled, naming the monitor it was made on.
    private static func settle(_ kind: String, _ display: DisplayModel,
                               donate: @escaping @MainActor (MonitorEntity?) -> Void) {
        let key = "\(kind)-\(display.id)"
        pending[key]?.cancel()
        pending[key] = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            pending[key] = nil
            donate(Monitors.entity(for: display))
        }
    }
}

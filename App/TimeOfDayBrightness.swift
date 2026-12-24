import AppKit
import DisplayKit

/// Moves monitors between a day and a night brightness around sunrise and sunset, learning both levels
/// from the brightness people set. Displays macOS drives itself are left to it: they have a light sensor.
@MainActor
final class TimeOfDayBrightness {
    private var levels: [String: DayLevels] = TimeOfDayBrightness.storedLevels()
    /// What each display was last set to here. It is only set again once the level moves, so a change made
    /// with the monitor's own buttons isn't undone a minute later.
    private var applied: [String: Double] = [:]
    private var timer: Timer?
    private var place: (zone: String, daylight: Daylight)?

    /// Displays to act on now; empty while something else is in charge of their brightness.
    private let targets: () -> [DisplayModel]

    private static let levelsKey = "timeOfDayLevels"

    init(targets: @escaping () -> [DisplayModel]) {
        self.targets = targets
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        timer.tolerance = 10
        self.timer = timer
        reapply()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Sets every display again, whatever it was last set to: it may have changed while asleep or away.
    func reapply() {
        applied = [:]
        apply()
    }

    /// Brings the displays to the level for this moment.
    func apply() {
        guard timer != nil else { return }
        let now = Date()
        // A monitor that's asleep ignores commands. It gets its level once it wakes.
        for display in targets() where CGDisplayIsAsleep(display.id) == 0 {
            let key = Self.key(for: display)
            if levels[key]?.isEmpty ?? true {
                var new = DayLevels()
                new.start(from: display.value(.brightness), at: now, daylight: daylight)
                levels[key] = new
                save()
            }
            guard let level = levels[key]?.level(at: now, daylight: daylight), level != applied[key] else { continue }
            applied[key] = level
            display.set(.brightness, to: level, source: .timeOfDay)
        }
    }

    /// Remembers a brightness someone set on `displays`.
    func learn(_ level: Double, on displays: [DisplayModel]) {
        guard timer != nil else { return }
        for display in displays {
            let key = Self.key(for: display)
            let now = Date()
            var new = levels[key] ?? DayLevels()
            new.learn(level, at: now, daylight: daylight)
            levels[key] = new
            // Not `level`: one set below the minimum would be raised back within a minute.
            applied[key] = new.level(at: now, daylight: daylight)
        }
        save()
    }

    private var daylight: Daylight {
        let zone = TimeZone.autoupdatingCurrent
        if let place, place.zone == zone.identifier { return place.daylight }
        let daylight = Daylight(timeZone: zone)
        place = (zone.identifier, daylight)
        return daylight
    }

    /// In HDR, macOS drives the monitor on a scale of its own, so the same percentage looks different.
    private static func key(for display: DisplayModel) -> String {
        display.isNative ? display.uuid + "/HDR" : display.uuid
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(levels), forKey: Self.levelsKey)
    }

    private static func storedLevels() -> [String: DayLevels] {
        UserDefaults.standard.data(forKey: levelsKey)
            .flatMap { try? JSONDecoder().decode([String: DayLevels].self, from: $0) } ?? [:]
    }
}

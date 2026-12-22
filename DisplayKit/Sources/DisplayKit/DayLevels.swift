import Foundation

/// One display's day and night brightness, learned from the brightness people set at those times.
public struct DayLevels: Codable, Sendable, Equatable {
    private var day: Double?
    private var night: Double?
    /// A brightness set partway through a fade. It says nothing about day or night, so it only ends that fade.
    private var held: Held?

    private struct Held: Codable, Equatable {
        var level: Double
        var date: Date
    }

    public init() {}

    public var isEmpty: Bool { day == nil && night == nil }

    /// Starts from the display's current brightness. Partway through a fade, that is still the level of
    /// the time being left.
    public mutating func start(from level: Double, at date: Date, daylight: Daylight) {
        guard let fade = daylight.latestFades(at: date).first else { return day = level }
        setLevel(level, isDay: fade.progress(at: date) < 1 ? !fade.isToDay : fade.isToDay)
    }

    /// Takes in a brightness someone chose.
    public mutating func learn(_ level: Double, at date: Date, daylight: Daylight) {
        let fade = daylight.latestFades(at: date).first
        if let fade, fade.progress(at: date) < 1 {
            held = Held(level: level, date: date)
        } else {
            held = nil
            setLevel(level, isDay: fade?.isToDay ?? true)
        }
    }

    /// The brightness for `date`. Call `start` first.
    public func level(at date: Date, daylight: Daylight) -> Double {
        let fades = daylight.latestFades(at: date)
        guard let fade = fades.first else { return level(isDay: true) }
        var from = level(isDay: !fade.isToDay)
        if let held {
            if held.date >= fade.start { return held.level }
            // Held since the fade before, so this one sets off from there.
            if fades.count > 1, held.date >= fades[1].start { from = held.level }
        }
        let to = level(isDay: fade.isToDay)
        return from + (to - from) * fade.progress(at: date)
    }

    private mutating func setLevel(_ level: Double, isDay: Bool) {
        if isDay { day = level } else { night = level }
    }

    /// Until both levels are known, the missing one is guessed from the other.
    private func level(isDay: Bool) -> Double {
        if isDay { return day ?? night.map { min(1, $0 + 0.3) } ?? 1 }
        return night ?? day.map { $0 * 0.6 } ?? 0.6
    }
}

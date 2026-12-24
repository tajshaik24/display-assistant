import Foundation

/// One display's day and night brightness, learned from the brightness people set at those times.
public struct DayLevels: Codable, Sendable, Equatable {
    /// The time of day never dims a display below this. People still can.
    public static let minimum = 0.2

    private var day: Double?
    private var night: Double?
    /// A brightness set partway through a fade. The rest of that fade sets off from it.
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
            // Only a guess gives way to it: a level chosen by full day or night says more than one from in between.
            let isDay = fade.progress(at: date) < 0.5 ? !fade.isToDay : fade.isToDay
            if (isDay ? day : night) == nil { setLevel(level, isDay: isDay) }
        } else {
            held = nil
            setLevel(level, isDay: fade?.isToDay ?? true)
        }
    }

    /// The brightness for `date`, never below `minimum`. Call `start` first.
    public func level(at date: Date, daylight: Daylight) -> Double {
        max(Self.minimum, unlimitedLevel(at: date, daylight: daylight))
    }

    private func unlimitedLevel(at date: Date, daylight: Daylight) -> Double {
        guard let fade = daylight.latestFades(at: date).first else { return level(isDay: true) }
        let progress = fade.progress(at: date)
        let to = level(isDay: fade.isToDay)
        if let held, held.date >= fade.start {
            let start = fade.progress(at: held.date)
            guard start < 1, progress > start else { return progress < 1 ? held.level : to }
            return held.level + (to - held.level) * (progress - start) / (1 - start)
        }
        let from = level(isDay: !fade.isToDay)
        return from + (to - from) * progress
    }

    private mutating func setLevel(_ level: Double, isDay: Bool) {
        if isDay { day = level } else { night = level }
    }

    /// Until both levels are known, the missing one is guessed from the other.
    private func level(isDay: Bool) -> Double {
        if let known = isDay ? day : night { return max(Self.minimum, known) }
        guard let other = isDay ? night : day else { return isDay ? 1 : 0.6 }
        return isDay ? min(1, max(Self.minimum, other) + 0.3) : max(Self.minimum, other * 0.6)
    }
}

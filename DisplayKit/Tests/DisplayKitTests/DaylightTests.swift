import Foundation
import Testing
@testable import DisplayKit

private let newYork = Daylight(latitude: 40.714, longitude: -74.006)

private func date(_ string: String) -> Date { try! Date(string, strategy: .iso8601) }

@Suite("Daylight")
struct DaylightTests {
    /// Published sunrise and sunset times.
    @Test(arguments: [
        (40.714, -74.006, "2026-06-21T05:25:00-04:00", "2026-06-21T20:31:00-04:00"),
        (51.508, -0.125, "2026-12-21T08:04:00Z", "2026-12-21T15:53:00Z"),
        (-33.868, 151.209, "2026-12-21T05:41:00+11:00", "2026-12-21T20:05:00+11:00"),
    ])
    func matchesAlmanac(latitude: Double, longitude: Double, sunrise: String, sunset: String) throws {
        let place = Daylight(latitude: latitude, longitude: longitude)
        let evening = date(sunset).addingTimeInterval(3600)
        let fades = place.latestFades(at: evening)
        #expect(fades.map(\.isToDay) == [false, true])
        let half = Daylight.Fade.duration / 2
        #expect(abs(fades[0].start.addingTimeInterval(half).timeIntervalSince(date(sunset))) < 240)
        #expect(abs(fades[1].start.addingTimeInterval(half).timeIntervalSince(date(sunrise))) < 240)
    }

    @Test func polarSummerAndWinter() {
        let tromso = Daylight(latitude: 69.65, longitude: 18.96)
        #expect(tromso.latestFades(at: date("2026-06-21T00:00:00Z")).first?.isToDay == true)
        // Not one dip anywhere in the midnight sun.
        for hour in 0..<(24 * 40) {
            let time = date("2026-06-01T00:00:00Z").addingTimeInterval(Double(hour) * 3600)
            let fade = tromso.latestFades(at: time).first
            #expect(fade?.isToDay == true && fade?.progress(at: time) == 1)
        }
        #expect(tromso.latestFades(at: date("2026-12-21T12:00:00Z")).first?.isToDay == false)
    }

    @Test func timeZones() throws {
        let zone = Daylight(timeZone: try #require(TimeZone(identifier: "America/New_York")))
        #expect(abs(zone.latitude - 40.714) < 0.01 && abs(zone.longitude + 74.006) < 0.01)
        let old = Daylight(timeZone: try #require(TimeZone(identifier: "US/Pacific")))
        #expect(abs(old.latitude - 34.05) < 0.1 && abs(old.longitude + 118.24) < 0.1)
        let bare = Daylight(timeZone: try #require(TimeZone(secondsFromGMT: 3 * 3600)))
        #expect(bare == Daylight(latitude: 0, longitude: 45))
    }

    @Test func shortCoordinates() throws {
        let place = try #require(Daylight.parse(iso6709: "-3352+15113"))
        #expect(abs(place.latitude + 33.867) < 0.01 && abs(place.longitude - 151.217) < 0.01)
    }
}

@Suite("Day and night levels")
struct DayLevelsTests {
    // Sunset is at 20:31, so its fade runs from about 20:08 to 20:53; sunrise's from about 5:02 to 5:47.
    let noon = date("2026-06-21T12:00:00-04:00")
    let sunset = date("2026-06-21T20:31:00-04:00")
    let night = date("2026-06-21T23:00:00-04:00")
    let sunrise = date("2026-06-22T05:25:00-04:00")
    let nextNoon = date("2026-06-22T12:00:00-04:00")
    let nextNight = date("2026-06-22T23:00:00-04:00")

    private func learned() -> DayLevels {
        var levels = DayLevels()
        levels.start(from: 0.5, at: noon, daylight: newYork)
        levels.learn(0.8, at: noon, daylight: newYork)
        levels.learn(0.2, at: night, daylight: newYork)
        return levels
    }

    private func isClose(_ a: Double, _ b: Double, within tolerance: Double = 0.001) -> Bool { abs(a - b) < tolerance }

    @Test func startingChangesNothingYet() {
        for (time, level) in [(noon, 0.7), (night, 0.3)] {
            var levels = DayLevels()
            levels.start(from: level, at: time, daylight: newYork)
            #expect(isClose(levels.level(at: time, daylight: newYork), level))
            #expect(levels.level(at: nextNoon, daylight: newYork) > levels.level(at: nextNight, daylight: newYork))
        }
    }

    @Test func remembersEachTime() {
        let levels = learned()
        #expect(isClose(levels.level(at: nextNoon, daylight: newYork), 0.8))
        #expect(isClose(levels.level(at: nextNight, daylight: newYork), 0.2))
    }

    @Test func fadesHalfwayAtSunset() {
        #expect(isClose(learned().level(at: sunset, daylight: newYork), 0.5, within: 0.06))
    }

    @Test func fadesInSmallSteps() {
        let levels = learned()
        var last = levels.level(at: noon, daylight: newYork)
        for minute in 1...(24 * 60) {
            let level = levels.level(at: noon.addingTimeInterval(Double(minute) * 60), daylight: newYork)
            #expect(abs(level - last) < 0.02)
            last = level
        }
    }

    @Test func fadeCarriesOnFromChangeDuringIt() {
        var levels = learned()
        levels.learn(0.6, at: sunset, daylight: newYork)
        #expect(isClose(levels.level(at: sunset, daylight: newYork), 0.6))
        let later = levels.level(at: sunset.addingTimeInterval(600), daylight: newYork)
        #expect(later < 0.6 && later > 0.2)
        // It still gets to the night level, and the learned levels are untouched.
        #expect(isClose(levels.level(at: night, daylight: newYork), 0.2))
        #expect(isClose(levels.level(at: nextNoon, daylight: newYork), 0.8))
        #expect(isClose(levels.level(at: nextNight, daylight: newYork), 0.2))
    }

    @Test func changeEarlyInFadeReplacesGuessedDay() {
        var levels = DayLevels()
        levels.start(from: 0.3, at: night.addingTimeInterval(-86400), daylight: newYork)
        levels.learn(0.77, at: sunset.addingTimeInterval(-600), daylight: newYork)
        #expect(isClose(levels.level(at: night, daylight: newYork), 0.3))
        #expect(isClose(levels.level(at: nextNoon, daylight: newYork), 0.77))
    }

    @Test func changeLateInFadeReplacesGuessedNight() {
        var levels = DayLevels()
        levels.start(from: 0.8, at: noon, daylight: newYork)
        levels.learn(0.3, at: sunset.addingTimeInterval(600), daylight: newYork)
        #expect(isClose(levels.level(at: night, daylight: newYork), 0.3))
        #expect(isClose(levels.level(at: nextNoon, daylight: newYork), 0.8))
    }

    @Test func changeAfterFadeIsLearned() {
        var levels = learned()
        levels.learn(0.6, at: sunset, daylight: newYork)
        levels.learn(0.3, at: night, daylight: newYork)
        #expect(isClose(levels.level(at: nextNight, daylight: newYork), 0.3))
    }

    @Test func neverDimsBelowMinimum() {
        var levels = DayLevels()
        levels.learn(0.8, at: noon, daylight: newYork)
        levels.learn(0.1375, at: night, daylight: newYork)
        #expect(levels.level(at: night, daylight: newYork) == DayLevels.minimum)
        #expect(isClose(levels.level(at: nextNoon, daylight: newYork), 0.8))

        // A guessed night level too.
        var dimDay = DayLevels()
        dimDay.learn(0.25, at: noon, daylight: newYork)
        #expect(dimDay.level(at: night, daylight: newYork) == DayLevels.minimum)

        // And the rest of a fade from a change made during it.
        levels.learn(0.05, at: sunset.addingTimeInterval(86400), daylight: newYork)
        for minute in 0...60 {
            let time = sunset.addingTimeInterval(86400 + Double(minute) * 60)
            #expect(levels.level(at: time, daylight: newYork) == DayLevels.minimum)
        }
    }

    @Test func survivesEncoding() throws {
        let levels = learned()
        #expect(try JSONDecoder().decode(DayLevels.self, from: JSONEncoder().encode(levels)) == levels)
    }
}

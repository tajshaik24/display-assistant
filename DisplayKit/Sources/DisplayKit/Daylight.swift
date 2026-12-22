import Foundation

/// When the sun rises and sets at a place, as the fades that brightness makes around each.
public struct Daylight: Sendable, Equatable {
    /// Degrees, north and east positive.
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// A move between the night and the day level, centred on a sunrise or sunset.
    public struct Fade: Sendable, Equatable {
        public static let duration: TimeInterval = 45 * 60

        public let start: Date
        /// True at sunrise, false at sunset.
        public let isToDay: Bool

        /// 0 at the start, 1 once the fade is over.
        public func progress(at date: Date) -> Double {
            min(1, max(0, date.timeIntervalSince(start) / Self.duration))
        }
    }

    /// The fade under way or last finished at `date`, then the one before it. In a polar summer or winter
    /// that can be months ago.
    public func latestFades(at date: Date) -> [Fade] {
        var fades: [Fade] = []
        let today = Int((Self.days(date) + longitude / 360).rounded())
        for day in stride(from: today + 1, through: today - 366, by: -1) {
            let sun = sun(solarDay: day)
            // The midnight sun starts with a sunrise but no sunset, and ends with a sunset but no sunrise.
            let wasUpAllNight = self.sun(solarDay: day - 1).sunrise != nil && self.sun(solarDay: day - 1).sunset == nil
            for case let (time?, isToDay) in [(sun.sunset, false), (wasUpAllNight ? nil : sun.sunrise, true)] {
                let start = time.addingTimeInterval(-Fade.duration / 2)
                if start <= date { fades.append(Fade(start: start, isToDay: isToDay)) }
                if fades.count == 2 { return fades }
            }
        }
        return fades
    }

    /// The standard sunrise equation, good to a couple of minutes. Both are nil on a day the sun
    /// stays down; on one it stays up, the sunrise is at midnight and only the sunset is nil. Solar days are
    /// counted from noon UTC on 1 January 2000.
    func sun(solarDay: Int) -> (sunrise: Date?, sunset: Date?) {
        let meanNoon = Double(solarDay) - longitude / 360
        let anomaly = Self.radians(357.5291 + 0.98560028 * meanNoon)
        let center = 1.9148 * sin(anomaly) + 0.02 * sin(2 * anomaly) + 0.0003 * sin(3 * anomaly)
        let eclipticLongitude = anomaly + Self.radians(center + 180 + 102.9372)
        let noon = meanNoon + 0.0053 * sin(anomaly) - 0.0069 * sin(2 * eclipticLongitude)

        let sinDeclination = sin(eclipticLongitude) * sin(Self.radians(23.44))
        let cosDeclination = (1 - sinDeclination * sinDeclination).squareRoot()
        let latitude = Self.radians(latitude)
        // The sun's upper edge meets the horizon, refraction included, when its centre is 0.833° below.
        let cosHourAngle = (sin(Self.radians(-0.833)) - sin(latitude) * sinDeclination) / (cos(latitude) * cosDeclination)
        if cosHourAngle >= 1 { return (nil, nil) }
        if cosHourAngle <= -1 { return (Self.date(noon - 0.5), nil) }
        let halfDay = acos(cosHourAngle) / (2 * .pi)
        return (Self.date(noon - halfDay), Self.date(noon + halfDay))
    }

    private static let epoch = Date(timeIntervalSince1970: 946_728_000)
    private static func days(_ date: Date) -> Double { date.timeIntervalSince(epoch) / 86400 }
    private static func date(_ days: Double) -> Date { epoch.addingTimeInterval(days * 86400) }
    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
}

// MARK: - Place

extension Daylight {
    /// Daylight at a time zone's main city, which needs no location permission.
    public init(timeZone: TimeZone) {
        if let place = Self.coordinates(ofZone: timeZone.identifier) {
            self.init(latitude: place.latitude, longitude: place.longitude)
        } else {
            // A zone with no city (GMT, say): its offset gives the longitude, and the equator a 6-to-6 day.
            let offset = Double(timeZone.secondsFromGMT()) - timeZone.daylightSavingTimeOffset()
            self.init(latitude: 0, longitude: offset / 240)
        }
    }

    private static func coordinates(ofZone identifier: String) -> (latitude: Double, longitude: Double)? {
        let root = URL(filePath: "/usr/share/zoneinfo")
        guard let table = try? String(contentsOf: root.appending(path: "zone.tab"), encoding: .utf8) else { return nil }
        let rows = table.split(separator: "\n")
            .filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: "\t") }
            .filter { $0.count >= 3 }
        if let row = rows.first(where: { $0[2] == identifier }) { return parse(iso6709: row[1]) }
        // The table lists each zone once; an older name for it (Asia/Calcutta) has the same rules file.
        guard let rules = try? Data(contentsOf: root.appending(path: identifier)) else { return nil }
        let row = rows.first { (try? Data(contentsOf: root.appending(path: String($0[2])))) == rules }
        return row.flatMap { parse(iso6709: $0[1]) }
    }

    /// "+404251-0740023" or "+5130-00007": signed degrees, minutes and perhaps seconds, latitude first.
    static func parse(iso6709 string: Substring) -> (latitude: Double, longitude: Double)? {
        guard let split = string.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }),
              let latitude = degrees(string[..<split], degreeDigits: 2),
              let longitude = degrees(string[split...], degreeDigits: 3)
        else { return nil }
        return (latitude, longitude)
    }

    private static func degrees(_ string: Substring, degreeDigits: Int) -> Double? {
        let digits = string.dropFirst()
        let rest = digits.dropFirst(degreeDigits)
        guard let whole = Double(digits.prefix(degreeDigits)), let minutes = Double(rest.prefix(2)) else { return nil }
        let seconds = Double(rest.dropFirst(2)) ?? 0
        return (string.hasPrefix("-") ? -1 : 1) * (whole + minutes / 60 + seconds / 3600)
    }
}

import Foundation

// The Now screen's rules, from src/components/NowScreen.tsx, kept out of the views so they can be tested.

public enum NowLogic {
    /// Observed line: only a real weather.gov station reading under an hour old and within 10 mi (16 093 m).
    public static func observed(_ o: StationObs?, place: Place?, now: Date) -> StationObs? {
        guard let o, let place, o.provider == .weatherGov, o.tempC != nil,
              now.timeIntervalSince(o.observedAt) < 3600,
              Geo.haversine(place.lngLat, o.lngLat) < 16_093 else { return nil }
        return o
    }

    public enum Summary: Equatable, Sendable {
        case alerts(count: Int)
        case rainingNow(light: Bool, total: Double?)
        case rainLater(light: Bool, from: Date, total: Double?)
        case allClear
    }

    /// "Anything to worry about?": alerts first, else rain now, else rain in the next 24 h, else all clear.
    public static func summary(forecast f: PlaceForecast, alertCount: Int) -> Summary {
        if alertCount > 0 { return .alerts(count: alertCount) }
        let hours = Array(f.hourly.prefix(24))
        let rain24 = hours.reduce(0) { $0 + ($1.precipMm ?? 0) }
        let total = rain24 >= 0.05 ? rain24 : nil
        let first = hours.first
        let rainingNow = (f.current.precipMm ?? 0) > 0 || (first?.precipMm ?? 0) > 0 || WMO.isWet(f.current.code) || WMO.isWet(first?.code)
        if rainingNow { return .rainingNow(light: rain24 < 2.5, total: total) }
        if let wet = hours.first(where: { ($0.precipMm ?? 0) >= 0.1 || ($0.precipProb ?? 0) >= 50 }) {
            return .rainLater(light: rain24 < 2.5, from: wet.time, total: total)
        }
        return .allClear
    }

    /// Today's entry of the daily block, in the place's zone.
    public static func today(_ f: PlaceForecast, now: Date) -> DayPoint? {
        let d = TimeText.localDate(now, in: f.timeZone)
        return f.daily.first { $0.date == d }
    }
}

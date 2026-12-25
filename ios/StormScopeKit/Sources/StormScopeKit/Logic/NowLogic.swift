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
        /// No rain, and the official alerts were checked and there are none.
        case allClear
        /// No rain, but the alerts are not known, so this is not an all-clear.
        case dryUnchecked(AlertsUnknown)
    }

    /// What is known about the official alerts for the place.
    public enum AlertsKnown: Equatable, Sendable {
        case count(Int)
        case unknown(AlertsUnknown)
    }

    /// Why the alerts are not known.
    public enum AlertsUnknown: String, Equatable, Sendable {
        /// The first check has not answered yet.
        case checking
        /// The check failed and there is nothing earlier to show.
        case failed
        /// NWS covers US territory only.
        case outsideUS
    }

    /// The alerts as the summary needs them: a count only when NWS answered for a place it covers.
    public static func known(_ alerts: AlertsData?, loading: Bool) -> AlertsKnown {
        guard let alerts else { return .unknown(loading ? .checking : .failed) }
        return alerts.coverage == .outsideUS ? .unknown(.outsideUS) : .count(alerts.alerts.count)
    }

    /// "Anything to worry about?": alerts first, else rain now, else rain in the next 24 h, else all clear. "All clear"
    /// is said only when the alerts were checked: a failed or impossible check is no all-clear.
    public static func summary(forecast f: PlaceForecast, alertCount: Int) -> Summary {
        summary(forecast: f, alerts: .count(alertCount))
    }

    public static func summary(forecast f: PlaceForecast, alerts: AlertsKnown) -> Summary {
        if case .count(let n) = alerts, n > 0 { return .alerts(count: n) }
        let hours = Array(f.hourly.prefix(24))
        let rain24 = hours.reduce(0) { $0 + ($1.precipMm ?? 0) }
        let total = rain24 >= 0.05 ? rain24 : nil
        let first = hours.first
        let rainingNow = (f.current.precipMm ?? 0) > 0 || (first?.precipMm ?? 0) > 0 || WMO.isWet(f.current.code) || WMO.isWet(first?.code)
        if rainingNow { return .rainingNow(light: rain24 < 2.5, total: total) }
        if let wet = hours.first(where: { ($0.precipMm ?? 0) >= 0.1 || ($0.precipProb ?? 0) >= 50 }) {
            return .rainLater(light: rain24 < 2.5, from: wet.time, total: total)
        }
        if case .unknown(let why) = alerts { return .dryUnchecked(why) }
        return .allClear
    }

    /// Today's entry of the daily block, in the place's zone.
    public static func today(_ f: PlaceForecast, now: Date) -> DayPoint? {
        let d = TimeText.localDate(now, in: f.timeZone)
        return f.daily.first { $0.date == d }
    }
}

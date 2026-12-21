import Foundation

// Port of src/api/openMeteo.ts (place forecast + station-like fallback + the shared per-minute budget).

/// Free-tier budget: every location in a request counts as a call; 600/min allowed. Keeps a rolling 60 s window
/// and waits before a request that would pass ~550; backs off once on a per-minute 429.
public actor OpenMeteoBudget {
    public static let shared = OpenMeteoBudget()
    private let window: TimeInterval = 60
    private let budget = 550
    private var recent: [(t: Date, w: Int)] = []

    public func run<T: Sendable>(weight: Int, _ op: @Sendable () async throws -> T) async throws -> T {
        while true {
            let now = Date()
            recent.removeAll { now.timeIntervalSince($0.t) > window }
            let used = recent.reduce(0) { $0 + $1.w }
            if used + weight <= budget { break }
            let wait = max(0.5, window - now.timeIntervalSince(recent[0].t) + 0.05)
            try await Task.sleep(for: .seconds(wait))
        }
        recent.append((Date(), weight))
        do {
            return try await op()
        } catch where limitTier(error) == .minute {
            try await Task.sleep(for: .seconds(61))
            recent.append((Date(), weight))
            return try await op()
        }
    }

    /// Locations requested in the last minute (for the Sources page).
    public var usedLastMinute: Int {
        let now = Date()
        return recent.filter { now.timeIntervalSince($0.t) <= window }.reduce(0) { $0 + $1.w }
    }
}

public enum OpenMeteo {
    public static let forecastURL = "https://api.open-meteo.com/v1/forecast"
    public static let source = "Open-Meteo"
    public static let sourceURL = URL(string: "https://open-meteo.com/")!

    private struct PlaceResponse: Decodable {
        struct Current: Decodable {
            let time: Double
            let is_day: Int?
            let temperature_2m, apparent_temperature, precipitation, relative_humidity_2m: Double?
            let wind_speed_10m, wind_direction_10m, wind_gusts_10m, cloud_cover: Double?
            let weather_code: Int?
        }
        struct Hourly: Decodable {
            let time: [Double]
            let is_day: [Int?]?
            let temperature_2m, apparent_temperature, precipitation, precipitation_probability: [Double?]
            let wind_speed_10m, wind_direction_10m, wind_gusts_10m, cloud_cover: [Double?]
            let weather_code: [Int?]
        }
        struct Daily: Decodable {
            let time: [Double]
            let weather_code: [Int?]?
            let temperature_2m_max, temperature_2m_min, precipitation_sum, precipitation_probability_max: [Double?]?
            let sunrise, sunset: [Double?]?
            let uv_index_max: [Double?]?
        }
        let latitude: Double
        let longitude: Double
        let timezone: String?
        let utc_offset_seconds: Int?
        let current: Current
        let hourly: Hourly
        let daily: Daily?
    }

    /// Current conditions + 48 h hourly + 7 daily for one place, in one call (one location against the budget).
    public static func placeForecast(_ p: LngLat, http: HTTP = .shared) async throws -> PlaceForecast {
        let url = URL.make(forecastURL, [
            ("latitude", fixed(p.lat, 4)), ("longitude", fixed(p.lng, 4)),
            ("current", "temperature_2m,apparent_temperature,weather_code,precipitation,relative_humidity_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m,cloud_cover,is_day"),
            ("hourly", "temperature_2m,apparent_temperature,weather_code,precipitation,precipitation_probability,wind_speed_10m,wind_direction_10m,wind_gusts_10m,cloud_cover,is_day"),
            ("daily", "weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum,precipitation_probability_max,sunrise,sunset,uv_index_max"),
            ("forecast_days", "7"), ("forecast_hours", "48"), ("past_hours", "1"),
            ("timeformat", "unixtime"), ("timezone", "auto"), ("wind_speed_unit", "ms"), ("models", "best_match"),
        ])
        let j = try await OpenMeteoBudget.shared.run(weight: 1) {
            try await http.json(PlaceResponse.self, from: url, timeout: 20)
        }
        return parse(j)
    }

    private static func parse(_ j: PlaceResponse) -> PlaceForecast {
        let offset = j.utc_offset_seconds ?? 0
        let h = j.hourly
        let at = { (a: [Double?]?, i: Int) -> Double? in
            guard let a, i < a.count else { return nil }
            return a[i]
        }
        let date = { (s: Double) in Date(timeIntervalSince1970: s) }
        var daily: [DayPoint] = []
        if let d = j.daily {
            let iso = DateFormatter()
            iso.dateFormat = "yyyy-MM-dd"
            iso.timeZone = .gmt
            for (i, t) in d.time.enumerated() {
                // 0 is Open-Meteo's "no sunrise" (polar day / night).
                let sr = at(d.sunrise, i).flatMap { $0 == 0 ? nil : date($0) }
                let ss = at(d.sunset, i).flatMap { $0 == 0 ? nil : date($0) }
                daily.append(DayPoint(
                    time: date(t), date: iso.string(from: date(t + Double(offset))),
                    code: d.weather_code.flatMap { i < $0.count ? $0[i] : nil },
                    maxC: at(d.temperature_2m_max, i), minC: at(d.temperature_2m_min, i),
                    precipMm: at(d.precipitation_sum, i), precipProb: at(d.precipitation_probability_max, i),
                    sunrise: sr, sunset: ss, uvMax: at(d.uv_index_max, i)
                ))
            }
        }
        let hourStart = floor(j.current.time / 3600) * 3600
        var hourly: [HourPoint] = []
        for (i, t) in h.time.enumerated() where t >= hourStart {
            hourly.append(HourPoint(
                time: date(t), tempC: at(h.temperature_2m, i), apparentC: at(h.apparent_temperature, i),
                code: i < h.weather_code.count ? h.weather_code[i] : nil,
                precipMm: at(h.precipitation, i), precipProb: at(h.precipitation_probability, i),
                windMs: at(h.wind_speed_10m, i), gustMs: at(h.wind_gusts_10m, i), windDirDeg: at(h.wind_direction_10m, i),
                cloudPct: at(h.cloud_cover, i),
                isDay: h.is_day.map { i < $0.count ? $0[i] != 0 : true } ?? true
            ))
        }
        let c = j.current
        return PlaceForecast(
            lngLat: LngLat(lng: j.longitude, lat: j.latitude),
            current: CurrentConditions(
                time: date(c.time), tempC: c.temperature_2m, apparentC: c.apparent_temperature, code: c.weather_code,
                precipMm: c.precipitation, humidityPct: c.relative_humidity_2m, windMs: c.wind_speed_10m,
                gustMs: c.wind_gusts_10m, windDirDeg: c.wind_direction_10m, cloudPct: c.cloud_cover, isDay: (c.is_day ?? 1) != 0
            ),
            hourly: hourly, timezone: j.timezone ?? "UTC", utcOffsetSec: offset, daily: daily
        )
    }

    /// Test hook: parse a saved response body.
    static func parsePlace(_ data: Data) throws -> PlaceForecast {
        parse(try JSONDecoder().decode(PlaceResponse.self, from: data))
    }
}

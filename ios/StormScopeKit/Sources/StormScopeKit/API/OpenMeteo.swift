import Foundation

// Port of src/api/openMeteo.ts (place forecast + station-like fallback + the shared per-minute budget).

/// Free-tier budget: every location in a request counts as a call; 600/min allowed. Keeps a rolling 60 s window
/// and waits before a request that would pass ~550; backs off once on a per-minute 429.
public actor OpenMeteoBudget {
    public static let shared = OpenMeteoBudget()
    private let window: TimeInterval = 60
    private let budget = 550
    private var recent: [(t: Date, w: Int)] = []
    /// Locations requested today (UTC, the free tier's day) from this device, kept across launches.
    private var today: (day: String, calls: Int) = {
        let d = UserDefaults.standard
        return (d.string(forKey: "stormscope.om.day") ?? "", d.integer(forKey: "stormscope.om.calls"))
    }()

    private func count(_ weight: Int) {
        recent.append((Date(), weight))
        let day = Date().formatted(Date.ISO8601FormatStyle().year().month().day())
        today = (day, (today.day == day ? today.calls : 0) + weight)
        UserDefaults.standard.set(today.day, forKey: "stormscope.om.day")
        UserDefaults.standard.set(today.calls, forKey: "stormscope.om.calls")
    }

    /// Calls counted today (the free tier allows 10,000 a day per IP).
    public var callsToday: Int {
        today.day == Date().formatted(Date.ISO8601FormatStyle().year().month().day()) ? today.calls : 0
    }

    public func run<T: Sendable>(weight: Int, _ op: @Sendable () async throws -> T) async throws -> T {
        while true {
            let now = Date()
            recent.removeAll { now.timeIntervalSince($0.t) > window }
            let used = recent.reduce(0) { $0 + $1.w }
            if used + weight <= budget { break }
            let wait = max(0.5, window - now.timeIntervalSince(recent[0].t) + 0.05)
            try await Task.sleep(for: .seconds(wait))
        }
        count(weight)
        do {
            return try await op()
        } catch where limitTier(error) == .minute {
            try await Task.sleep(for: .seconds(61))
            count(weight)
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
            let isDay: Int?
            let temperature2m: Double?
            let apparentTemperature: Double?
            let precipitation: Double?
            let relativeHumidity2m: Double?
            let windSpeed10m: Double?
            let windDirection10m: Double?
            let windGusts10m: Double?
            let cloudCover: Double?
            let weatherCode: Int?
        }
        struct Hourly: Decodable {
            let time: [Double]
            let isDay: [Int?]?
            let temperature2m: [Double?]
            let apparentTemperature: [Double?]
            let precipitation: [Double?]
            let precipitationProbability: [Double?]
            let windSpeed10m: [Double?]
            let windDirection10m: [Double?]
            let windGusts10m: [Double?]
            let cloudCover: [Double?]
            let weatherCode: [Int?]
        }
        struct Daily: Decodable {
            let time: [Double]
            let weatherCode: [Int?]?
            let temperature2mMax: [Double?]?
            let temperature2mMin: [Double?]?
            let precipitationSum: [Double?]?
            let precipitationProbabilityMax: [Double?]?
            let sunrise: [Double?]?
            let sunset: [Double?]?
            let uvIndexMax: [Double?]?
            let apparentTemperatureMax: [Double?]?
            let apparentTemperatureMin: [Double?]?
            let rainSum: [Double?]?
            let snowfallSum: [Double?]?
            let precipitationHours: [Double?]?
            let windSpeed10mMax: [Double?]?
            let windGusts10mMax: [Double?]?
            let windDirection10mDominant: [Double?]?
        }
        let latitude: Double
        let longitude: Double
        let timezone: String?
        let utcOffsetSeconds: Int?
        let current: Current
        let hourly: Hourly
        let daily: Daily?
    }

    /// Current conditions, hourly to the end of the 7th day and 7 daily for one place, in one call (one location against
    /// the budget). The hourly reaches every day so each day's card has its hours.
    public static func placeForecast(_ p: LngLat, http: HTTP = .shared) async throws -> PlaceForecast {
        let url = URL.make(forecastURL, [
            ("latitude", fixed(p.lat, 4)), ("longitude", fixed(p.lng, 4)),
            ("current", "temperature_2m,apparent_temperature,weather_code,precipitation,relative_humidity_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m,cloud_cover,is_day"),
            ("hourly", "temperature_2m,apparent_temperature,weather_code,precipitation,precipitation_probability,wind_speed_10m,wind_direction_10m,wind_gusts_10m,cloud_cover,is_day"),
            ("daily", "weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum,precipitation_probability_max,sunrise,sunset,uv_index_max,"
                + "apparent_temperature_max,apparent_temperature_min,rain_sum,snowfall_sum,precipitation_hours,wind_speed_10m_max,wind_gusts_10m_max,wind_direction_10m_dominant"),
            ("forecast_days", "7"), ("past_hours", "1"),
            ("timeformat", "unixtime"), ("timezone", "auto"), ("wind_speed_unit", "ms"), ("models", "best_match"),
        ])
        let j = try await OpenMeteoBudget.shared.run(weight: 1) {
            try await http.json(PlaceResponse.self, from: url, timeout: 20, snakeCase: true)
        }
        return parse(j)
    }

    private static func parse(_ j: PlaceResponse) -> PlaceForecast {
        let offset = j.utcOffsetSeconds ?? 0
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
                    code: d.weatherCode.flatMap { i < $0.count ? $0[i] : nil },
                    maxC: at(d.temperature2mMax, i), minC: at(d.temperature2mMin, i),
                    precipMm: at(d.precipitationSum, i), precipProb: at(d.precipitationProbabilityMax, i),
                    sunrise: sr, sunset: ss, uvMax: at(d.uvIndexMax, i),
                    apparentMaxC: at(d.apparentTemperatureMax, i), apparentMinC: at(d.apparentTemperatureMin, i),
                    rainMm: at(d.rainSum, i), snowCm: at(d.snowfallSum, i), precipHours: at(d.precipitationHours, i),
                    windMaxMs: at(d.windSpeed10mMax, i), gustMaxMs: at(d.windGusts10mMax, i), windDirDeg: at(d.windDirection10mDominant, i)
                ))
            }
        }
        // Each hour runs from its time to the next. Open-Meteo gives rain, its chance, gusts and the wet weather codes
        // for the hour before each time, so those come from the next row; the last hour has none.
        let hourStart = floor(j.current.time / 3600) * 3600
        let codeAt = { (i: Int) -> Int? in i < h.weatherCode.count ? h.weatherCode[i] : nil }
        var hourly: [HourPoint] = []
        for (i, t) in h.time.enumerated() where t >= hourStart {
            hourly.append(HourPoint(
                time: date(t), tempC: at(h.temperature2m, i), apparentC: at(h.apparentTemperature, i),
                code: WMO.during(start: codeAt(i), end: codeAt(i + 1)),
                precipMm: at(h.precipitation, i + 1), precipProb: at(h.precipitationProbability, i + 1),
                windMs: at(h.windSpeed10m, i), gustMs: at(h.windGusts10m, i + 1), windDirDeg: at(h.windDirection10m, i),
                cloudPct: at(h.cloudCover, i),
                isDay: h.isDay.map { i < $0.count ? $0[i] != 0 : true } ?? true
            ))
        }
        let c = j.current
        return PlaceForecast(
            lngLat: LngLat(lng: j.longitude, lat: j.latitude),
            current: CurrentConditions(
                time: date(c.time), tempC: c.temperature2m, apparentC: c.apparentTemperature, code: c.weatherCode,
                precipMm: c.precipitation, humidityPct: c.relativeHumidity2m, windMs: c.windSpeed10m,
                gustMs: c.windGusts10m, windDirDeg: c.windDirection10m, cloudPct: c.cloudCover, isDay: (c.isDay ?? 1) != 0
            ),
            hourly: hourly, timezone: j.timezone ?? "UTC", utcOffsetSec: offset, daily: daily
        )
    }

    /// Test hook: parse a saved response body.
    static func parsePlace(_ data: Data) throws -> PlaceForecast {
        parse(try JSONDecoder.api(snakeCase: true).decode(PlaceResponse.self, from: data))
    }
}

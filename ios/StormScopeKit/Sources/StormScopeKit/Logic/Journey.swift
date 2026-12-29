import Foundation

// Port of src/lib/journey.ts: sample a route by travel time, fetch the forecast at every sample in one request, and read
// the values valid at the moment you will be there.

public struct Condition: Sendable, Hashable {
    /// clear · caution · hazardous · severe
    public enum Severity: Int, Sendable, Comparable {
        case clear, caution, hazardous, severe
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }
    /// clear | rain | heavy-rain | snow | heavy-snow | ice | fog | wind | storm | unknown (no forecast)
    public var code: String
    public var label: String
    public var severity: Severity

    /// The forecast has no value here. It counts as caution, so it is never folded away or shown as good weather.
    public static let noForecast = Condition(code: "unknown", label: "No forecast", severity: .caution)
}

public struct JourneySample: Sendable, Hashable, Identifiable {
    public var id: Int { idx }
    /// Route vertex index.
    public var idx: Int
    public var lngLat: LngLat
    /// Seconds from departure.
    public var offsetS: Double
    public var eta: Date
    public var distM: Double
    public var tempC: Double?
    /// mm/h equivalent.
    public var precipMm: Double?
    public var rainMm: Double?
    public var snowCm: Double?
    public var gustKmh: Double?
    public var visibilityM: Double?
    public var cloudPct: Double?
    public var weatherCode: Int?
    /// 15-minutely data was used (native HRRR / ICON-D2 / AROME), else hourly.
    public var minutely: Bool
    public var isDay: Bool
    public var condition: Condition
}

public struct JourneyWeather: Sendable, Hashable {
    public var samples: [JourneySample]
    public var worst: Condition
    public var fetchedAt: Date
    /// The departure the samples' ETAs were built from.
    public var departure: Date
    /// Locations taken from the Open-Meteo budget.
    public var calls: Int
    public var provider: String
}

public enum Journey {
    public static let maxSamples = 120
    /// The first hours of driving are sampled every ~5 min with 15-minutely data; beyond that every ~15 min, hourly.
    public static let fineHours = 6.0
    /// Driving time the forecast covers; longer trips are capped here and the panel says so.
    public static let tripCapS = 24.0 * 3600

    public static func isCapped(_ r: RouteResult) -> Bool { r.durationS > tripCapS }

    /// Vertex indices every `fine` s for the first hours, then every `coarse` s; capped at `maxSamples` and at 24 h of
    /// driving (the last sample of a capped trip is the 24 h mark, not the destination).
    public static func sample(_ r: RouteResult, fine: Double = 300, coarse: Double = 900) -> [Int] {
        var idx = [0]
        var next = fine
        let capped = isCapped(r)
        for i in r.offsetS.indices.dropFirst() {
            let t = r.offsetS[i]
            if capped && t > tripCapS { break }
            if t >= next {
                idx.append(i)
                next = t + (t < fineHours * 3600 ? fine : coarse)
            }
        }
        if !capped && idx.last != r.coords.count - 1 { idx.append(r.coords.count - 1) }
        if idx.count > maxSamples {
            let step = Double(idx.count) / Double(maxSamples)
            var thinned = (0..<maxSamples).map { idx[Int(floor(Double($0) * step))] }
            thinned[thinned.count - 1] = idx.last!
            return thinned
        }
        return idx
    }

    /// Weather code, precipitation, snow, temperature, gusts and visibility → a coarse condition.
    /// Without an amount of rain there is no saying it is dry: that is "no forecast", never "Fair".
    public static func classify(code: Int?, precipMmH: Double?, snowCmH: Double?, tempC: Double?, gustKmh: Double?, visM: Double?) -> Condition {
        let p = precipMmH ?? 0
        let s = snowCmH ?? 0
        let freezing = tempC.map { $0 <= 1 } ?? false
        if let c = code, [95, 96, 99].contains(c) { return Condition(code: "storm", label: "Thunderstorm", severity: .severe) }
        if let c = code, [66, 67].contains(c) { return Condition(code: "ice", label: "Freezing rain — possible ice", severity: .severe) }
        if p > 0.2 && freezing { return Condition(code: "ice", label: "Precipitation near freezing — possible ice", severity: .severe) }
        if s >= 3 || code.map({ [75, 86].contains($0) }) == true { return Condition(code: "heavy-snow", label: "Heavy snow", severity: .severe) }
        if p >= 10 { return Condition(code: "heavy-rain", label: "Very heavy rain", severity: .severe) }
        if let g = gustKmh, g >= 70 { return Condition(code: "wind", label: "Damaging gusts", severity: .hazardous) }
        if let v = visM, v < 1000 { return Condition(code: "fog", label: "Low visibility", severity: .hazardous) }
        if s > 0.5 || code.map({ [71, 73, 77, 85].contains($0) }) == true { return Condition(code: "snow", label: "Snow", severity: .hazardous) }
        if p >= 4 { return Condition(code: "heavy-rain", label: "Heavy rain", severity: .hazardous) }
        if let g = gustKmh, g >= 50 { return Condition(code: "wind", label: "Gusty", severity: .caution) }
        if p > 0.2 || code.map({ $0 >= 51 && $0 <= 65 }) == true { return Condition(code: "rain", label: "Rain", severity: .caution) }
        if let c = code, [45, 48].contains(c) { return Condition(code: "fog", label: "Fog", severity: .caution) }
        if precipMmH == nil { return .noForecast }
        return Condition(code: "clear", label: "Fair", severity: .clear)
    }

    struct Series: Decodable {
        let time: [Double]
        let temperature2m: [Double?]?
        let precipitation: [Double?]?
        let rain: [Double?]?
        let snowfall: [Double?]?
        let windGusts10m: [Double?]?
        let visibility: [Double?]?
        let weatherCode: [Double?]?
        let cloudCover: [Double?]?
        let isDay: [Double?]?

        /// The value at the start of the interval containing `t` (temperature, sky, visibility: values for a moment).
        func at(_ key: KeyPath<Series, [Double?]?>, _ t: Date, step: Double, ahead: Int = 0) -> Double? {
            guard let arr = self[keyPath: key], let first = time.first else { return nil }
            let i = Int(floor((t.timeIntervalSince1970 - first) / step)) + ahead
            guard i >= 0, i < arr.count else { return nil }
            return arr[i]
        }

        /// The value over the interval containing `t`: Open-Meteo gives rain, snow and gusts for the hour (or quarter
        /// hour) before each time, so it is the one at the interval's end.
        func during(_ key: KeyPath<Series, [Double?]?>, _ t: Date, step: Double) -> Double? { at(key, t, step: step, ahead: 1) }
    }

    struct Point: Decodable {
        let hourly: Series
        let minutely15: Series?
    }

    /// The forecast valid at the ETA of every route sample (one multi-location request; budget weight = samples).
    public static func weather(_ r: RouteResult, departure: Date, now: Date = .now, http: HTTP = .shared) async throws -> JourneyWeather {
        let idx = sample(r)
        let pts = idx.map { LngLat(lng: r.coords[$0][0], lat: r.coords[$0][1]) }
        let lastEta = departure.addingTimeInterval(r.durationS)
        let iso: (Date) -> String = { d in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = .gmt
            f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            return f.string(from: d)
        }
        let minEnd = min(lastEta, departure.addingTimeInterval(fineHours * 3600))
        // 15-minutely data is published only ~2 days out.
        let wantMinutely = departure < now.addingTimeInterval(2 * 86400)
        var q: [(String, String)] = [
            ("latitude", pts.map { fixed($0.lat, 4) }.joined(separator: ",")),
            ("longitude", pts.map { fixed($0.lng, 4) }.joined(separator: ",")),
            ("hourly", "temperature_2m,precipitation,rain,snowfall,wind_gusts_10m,visibility,weather_code,cloud_cover,is_day"),
            ("start_hour", iso(departure.addingTimeInterval(-3600))), ("end_hour", iso(lastEta.addingTimeInterval(3600))),
        ]
        if wantMinutely {
            q += [("minutely_15", "temperature_2m,precipitation,rain,snowfall,wind_gusts_10m,visibility,weather_code"),
                  ("start_minutely_15", iso(departure)), ("end_minutely_15", iso(minEnd.addingTimeInterval(15 * 60)))]
        }
        q += [("timeformat", "unixtime"), ("timezone", "GMT")]
        let url = URL.make(OpenMeteo.forecastURL, q)
        let locs = try await OpenMeteoBudget.shared.run(weight: pts.count) {
            try await http.json(Points.self, from: url, timeout: 60, snakeCase: true).list
        }
        guard locs.count == pts.count else { throw URLError(.cannotParseResponse) }
        return evaluate(r, idx: idx, points: pts, locs: locs, departure: departure)
    }

    /// The drive at several departure times, from one request: the same points of the route with the hourly forecast
    /// over the whole span. Alerts already found on the route are checked against each departure too.
    public static func compare(_ r: RouteResult, departures: [Date], hazards: HazardReport?, units: Units, http: HTTP = .shared) async throws -> [DepartureOption] {
        guard let first = departures.min(), let last = departures.max() else { return [] }
        let idx = sample(r)
        let pts = idx.map { LngLat(lng: r.coords[$0][0], lat: r.coords[$0][1]) }
        let hour: (Date) -> String = { String($0.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).prefix(16)) }
        let url = URL.make(OpenMeteo.forecastURL, [
            ("latitude", pts.map { fixed($0.lat, 4) }.joined(separator: ",")),
            ("longitude", pts.map { fixed($0.lng, 4) }.joined(separator: ",")),
            ("hourly", "temperature_2m,precipitation,rain,snowfall,wind_gusts_10m,visibility,weather_code,cloud_cover,is_day"),
            ("start_hour", hour(first.addingTimeInterval(-3600))),
            ("end_hour", hour(last.addingTimeInterval(min(r.durationS, tripCapS) + 3600))),
            ("timeformat", "unixtime"), ("timezone", "GMT"),
        ])
        let locs = try await OpenMeteoBudget.shared.run(weight: pts.count) {
            try await http.json(Points.self, from: url, timeout: 60, snakeCase: true).list
        }
        guard locs.count == pts.count else { throw URLError(.cannotParseResponse) }
        return departures.sorted().map { d in
            Departures.option(evaluate(r, idx: idx, points: pts, locs: locs, departure: d).samples, arrival: d.addingTimeInterval(r.durationS),
                              departure: d, hazards: hazards, units: units)
        }
    }

    /// The hourly forecast along a route over a span of time, kept so that any departure in it can be read without
    /// asking again.
    public static func forecast(_ r: RouteResult, from: Date, to: Date, http: HTTP = .shared) async throws -> DriveForecast {
        // Every 10 minutes of driving is enough for the hourly forecast.
        let idx = sample(r, fine: 600, coarse: 900)
        let pts = idx.map { LngLat(lng: r.coords[$0][0], lat: r.coords[$0][1]) }
        let hour: (Date) -> String = { String($0.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).prefix(16)) }
        let url = URL.make(OpenMeteo.forecastURL, [
            ("latitude", pts.map { fixed($0.lat, 4) }.joined(separator: ",")),
            ("longitude", pts.map { fixed($0.lng, 4) }.joined(separator: ",")),
            ("hourly", "temperature_2m,precipitation,rain,snowfall,wind_gusts_10m,visibility,weather_code,cloud_cover,is_day"),
            ("start_hour", hour(from.addingTimeInterval(-3600))),
            ("end_hour", hour(to.addingTimeInterval(min(r.durationS, tripCapS) + 3600))),
            ("timeformat", "unixtime"), ("timezone", "GMT"),
        ])
        let locs = try await OpenMeteoBudget.shared.run(weight: pts.count) {
            try await http.json(Points.self, from: url, timeout: 60, snakeCase: true).list
        }
        guard locs.count == pts.count else { throw URLError(.cannotParseResponse) }
        return DriveForecast(route: r, idx: idx, points: pts, locs: locs, fetchedAt: .now)
    }

    /// One location answers as an object, several as an array.
    struct Points: Decodable {
        let list: [Point]
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let a = try? c.decode([Point].self) { list = a } else { list = [try c.decode(Point.self)] }
        }
    }

    static func evaluate(_ r: RouteResult, idx: [Int], points: [LngLat], locs: [Point], departure: Date) -> JourneyWeather {
        var samples: [JourneySample] = []
        for (k, vi) in idx.enumerated() {
            let loc = locs[k]
            let eta = departure.addingTimeInterval(r.offsetS[vi])
            let mt = loc.minutely15?.time ?? []
            // The 15-minute series only where it has a value; else the hourly one, which may still know.
            let useMin = mt.count > 1 && loc.minutely15?.during(\.precipitation, eta, step: 900) != nil
            let s = useMin ? loc.minutely15! : loc.hourly
            let step: Double = useMin ? 900 : 3600
            // Precipitation in a 15-min step is mm per 15 min: × 4 for an hourly rate.
            let rate: Double = useMin ? 4 : 1
            let precip = s.during(\.precipitation, eta, step: step).map { $0 * rate }
            let snow = s.during(\.snowfall, eta, step: step).map { $0 * rate }
            let temp = s.at(\.temperature2m, eta, step: step)
            let gust = s.during(\.windGusts10m, eta, step: step)
            let vis = s.at(\.visibility, eta, step: step)
            let code = WMO.during(start: s.at(\.weatherCode, eta, step: step).map { Int($0) }, end: s.during(\.weatherCode, eta, step: step).map { Int($0) })
            samples.append(JourneySample(
                idx: vi, lngLat: points[k], offsetS: r.offsetS[vi], eta: eta, distM: r.cumM[vi], tempC: temp, precipMm: precip,
                rainMm: s.during(\.rain, eta, step: step).map { $0 * rate }, snowCm: snow, gustKmh: gust, visibilityM: vis,
                cloudPct: loc.hourly.at(\.cloudCover, eta, step: 3600), weatherCode: code, minutely: useMin,
                isDay: (loc.hourly.at(\.isDay, eta, step: 3600) ?? 1) != 0,
                condition: classify(code: code, precipMmH: precip, snowCmH: snow, tempC: temp, gustKmh: gust, visM: vis)
            ))
        }
        let worst = samples.dropFirst().reduce(samples[0].condition) { $1.condition.severity > $0.severity ? $1.condition : $0 }
        return JourneyWeather(samples: samples, worst: worst, fetchedAt: .now, departure: departure, calls: idx.count,
                              provider: "Open-Meteo forecast (hourly + 15-minutely)")
    }

    /// `max` evenly spread items, first and last included (the strip's rows).
    public static func thin<T>(_ arr: [T], max: Int) -> [T] {
        guard arr.count > max, max > 1 else { return arr }
        let step = Double(arr.count - 1) / Double(max - 1)
        return (0..<max).map { arr[Int((Double($0) * step).rounded())] }
    }
}

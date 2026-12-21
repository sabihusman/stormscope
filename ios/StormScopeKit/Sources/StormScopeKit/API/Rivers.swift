import Foundation

// River gauges: ports of src/api/nwps.ts and the gauge assembly in src/state/DataController.tsx (the "summary" tier:
// one NOAA NWPS box request for the nearest 20 forecast points, plus one detail request for a gauge that is opened).

public struct RiverGauge: Codable, Sendable, Hashable, Identifiable {
    public enum Risk: String, Codable, Sendable, CaseIterable { case normal, elevated, high, flooding, unknown }
    public struct Reading: Codable, Sendable, Hashable {
        public var value: Double
        public var unit: String
        public var time: Date
        /// The sensor reports the water surface above sea level (Iowa Flood Center), not a stage above the gauge datum.
        public var isElevation = false
        public var source: String?
    }
    public struct Categories: Codable, Sendable, Hashable {
        public var action: Double?
        public var minor: Double?
        public var moderate: Double?
        public var major: Double?
        public var unit: String
    }
    public struct Forecast: Codable, Sendable, Hashable {
        public var value: Double
        public var unit: String
        public var time: Date
        public var floodCategory: String
    }

    public var id: String
    public var name: String
    public var lngLat: LngLat
    public var lid: String?
    public var usgsId: String?
    public var stage: Reading?
    public var flow: Reading?
    public var floodCategory: String
    public var categories: Categories?
    public var forecast: Forecast?
    public var risk: Risk = .unknown
    public var sources: [String]
    /// USGS-only sites: the latest flow over the median of the last 10 daily means (nil without both).
    public var flowRatio: Double?
}

public enum NWPS {
    public static let baseURL = "https://api.water.noaa.gov/nwps/v1"
    public static let source = "NOAA National Water Prediction Service"
    public static let sourceURL = URL(string: "https://water.noaa.gov/")!
    /// The nearest forecast points kept for a place.
    public static let nearest = 20
    /// Gauges within this radius of the place.
    public static let radiusM = 40_000.0

    struct Status: Decodable {
        let primary: Double?
        let primaryUnit: String?
        let secondary: Double?
        let secondaryUnit: String?
        let floodCategory: String?
        let validTime: String?
    }
    struct Summary: Decodable {
        struct StatusPair: Decodable { let observed: Status?; let forecast: Status? }
        let lid: String
        let name: String
        let latitude: Double
        let longitude: Double
        let status: StatusPair?
    }
    private struct ListResponse: Decodable { let gauges: [Summary]? }
    struct Detail: Decodable {
        struct Flood: Decodable {
            struct Level: Decodable { let stage: Double? }
            struct Cats: Decodable { let action: Level?; let minor: Level?; let moderate: Level?; let major: Level? }
            let stageUnits: String?
            let categories: Cats?
        }
        let usgsId: String?
        let flood: Flood?
    }

    /// NWPS writes -999 / -9999 for "not set".
    static func valid(_ v: Double?) -> Double? {
        guard let v, v.isFinite, v > -999 else { return nil }
        return v
    }

    /// The nearest NOAA forecast points to a place, with their observed and forecast flood categories, nearest first.
    public static func gauges(near p: LngLat, http: HTTP = .shared) async throws -> [RiverGauge] {
        try await summaries(near: p, http: http).map { gauge($0) }
    }

    /// The nearest NOAA forecast points as NOAA lists them, nearest first.
    static func summaries(near p: LngLat, http: HTTP = .shared) async throws -> [Summary] {
        let b = Geo.bboxAround(p, radius: radiusM)
        let url = URL(string: "\(baseURL)/gauges?bbox.xmin=\(fixed(b.west, 3))&bbox.ymin=\(fixed(b.south, 3))&bbox.xmax=\(fixed(b.east, 3))&bbox.ymax=\(fixed(b.north, 3))&srid=EPSG_4326")!
        let j = try await http.json(ListResponse.self, from: url, timeout: 25)
        return (j.gauges ?? [])
            .map { (g: $0, d: Geo.haversine(p, LngLat(lng: $0.longitude, lat: $0.latitude))) }
            .sorted { $0.d < $1.d }
            .prefix(nearest)
            .map(\.g)
    }

    /// One gauge's flood stages and linked USGS site (metadata, not readings), merged into the gauge.
    public static func withDetail(_ g: RiverGauge, http: HTTP = .shared) async throws -> RiverGauge {
        guard let lid = g.lid else { return g }
        return apply(try await detail(lid, http: http), to: g)
    }

    /// Gauge details change rarely (flood stages, the linked USGS site): fetched once per gauge per launch.
    private actor DetailCache {
        var byLid: [String: Detail] = [:]
        func get(_ lid: String) -> Detail? { byLid[lid] }
        func set(_ lid: String, _ d: Detail) { byLid[lid] = d }
    }
    private static let detailCache = DetailCache()

    static func detail(_ lid: String, http: HTTP = .shared) async throws -> Detail {
        if let d = await detailCache.get(lid) { return d }
        let d = try await http.json(Detail.self, from: URL(string: "\(baseURL)/gauges/\(lid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? lid)")!, timeout: 20)
        await detailCache.set(lid, d)
        return d
    }

    static func apply(_ d: Detail, to g: RiverGauge) -> RiverGauge {
        var out = g
        if let usgs = d.usgsId, !usgs.isEmpty { out.usgsId = "USGS-\(usgs)" }
        if let c = d.flood?.categories {
            out.categories = RiverGauge.Categories(action: valid(c.action?.stage), minor: valid(c.minor?.stage), moderate: valid(c.moderate?.stage),
                                                   major: valid(c.major?.stage), unit: d.flood?.stageUnits ?? "ft")
        }
        classify(&out)
        return out
    }

    static func gauge(_ g: Summary) -> RiverGauge {
        let obs = g.status?.observed
        let obsTime = isoDate(obs?.validTime)
        var stage: RiverGauge.Reading?
        if let v = valid(obs?.primary), let t = obsTime {
            let unit = obs?.primaryUnit ?? "ft"
            // Iowa Flood Center sensors report the water surface above sea level (hundreds of feet); no stream stage reaches 200 ft.
            stage = RiverGauge.Reading(value: v, unit: unit, time: t, isElevation: unit.lowercased().contains("ft") && v > 200)
        }
        var flow: RiverGauge.Reading?
        if let v = valid(obs?.secondary), let t = obsTime {
            // NOAA's flow in ft³/s by the unit it states (kcfs × 1000); unknown units are not shown.
            switch (obs?.secondaryUnit ?? "").lowercased() {
            case "kcfs": flow = RiverGauge.Reading(value: v * 1000, unit: "ft^3/s", time: t, source: "NOAA NWPS")
            case "cfs", "ft^3/s": flow = RiverGauge.Reading(value: v, unit: "ft^3/s", time: t, source: "NOAA NWPS")
            default: break
            }
        }
        var forecast: RiverGauge.Forecast?
        if let f = g.status?.forecast, let v = valid(f.primary), let t = isoDate(f.validTime) {
            forecast = RiverGauge.Forecast(value: v, unit: f.primaryUnit ?? "ft", time: t, floodCategory: f.floodCategory ?? "unknown")
        }
        var out = RiverGauge(id: g.lid, name: g.name, lngLat: LngLat(lng: g.longitude, lat: g.latitude), lid: g.lid, usgsId: nil,
                             stage: stage, flow: flow, floodCategory: obs?.floodCategory ?? "unknown", categories: nil,
                             forecast: forecast, sources: ["NOAA NWPS"])
        classify(&out)
        return out
    }

    /// Port of classifyRisk: NOAA's category first, then the stage against the minor flood stage; stale readings are not "normal".
    public static func classify(_ g: inout RiverGauge, now: Date = .now) {
        switch g.floodCategory {
        case "major", "moderate", "minor": g.risk = .flooding
        case "action": g.risk = .high
        default:
            if let minor = g.categories?.minor, let s = g.stage, !s.isElevation, s.value >= minor * 0.75 { g.risk = .elevated }
            else if let r = g.flowRatio { g.risk = flowRisk(r) }
            else if g.floodCategory == "no_flooding" { g.risk = .normal }
            else { g.risk = .unknown }
        }
        if let t = g.stage?.time ?? g.flow?.time, now.timeIntervalSince(t) > 12 * 3600, g.risk == .normal { g.risk = .unknown }
    }

    /// Flow against the recent median: 3× or more is high, 1.75× elevated.
    static func flowRisk(_ ratio: Double) -> RiverGauge.Risk {
        if ratio >= 3 { return .high }
        if ratio >= 1.75 { return .elevated }
        return .normal
    }

    /// A gauge counts as reporting with a reading under 24 h old and in service.
    public static func isCurrent(_ g: RiverGauge, now: Date = .now) -> Bool {
        if g.floodCategory == "out_of_service" || g.floodCategory == "obs_not_current" { return false }
        guard let t = [g.stage?.time, g.flow?.time].compactMap({ $0 }).max() else { return false }
        return now.timeIntervalSince(t) <= 24 * 3600
    }

    public static let categoryLabels: [String: String] = [
        "no_flooding": "No flooding", "action": "Action stage", "minor": "Minor flooding", "moderate": "Moderate flooding",
        "major": "Major flooding", "not_defined": "No categories", "obs_not_current": "Obs not current",
        "out_of_service": "Out of service", "low_threshold": "Low water", "unknown": "Unknown",
    ]

    /// The gauge's lines for its chip and sheet (port of describeGauge).
    public static func describe(_ g: RiverGauge, units u: Units, now: Date = .now) -> [String] {
        var lines = ["\(categoryLabels[g.floodCategory] ?? g.floodCategory) · risk: \(g.risk == .unknown ? "no data" : g.risk.rawValue)"]
        if let s = g.stage {
            lines.append(s.isElevation
                ? "Water level \(u.stage(s.value, unit: s.unit)) above sea level · \(TimeText.ago(s.time, now: now)) (elevation-based gauge — not comparable with river stages)"
                : "Stage \(u.stage(s.value, unit: s.unit)) · \(TimeText.ago(s.time, now: now))")
        }
        if let f = g.flow { lines.append("Flow \(u.flow(f.value, unit: f.unit)) · \(TimeText.ago(f.time, now: now))\(f.source.map { " · \($0)" } ?? "")") }
        if let c = g.categories, c.minor != nil {
            let t = { (v: Double?) in v.map { u.stageThreshold($0, unit: c.unit) } ?? "—" }
            lines.append("Flood stages (\(u == .imperial ? "ft" : "m")): action \(t(c.action)) · minor \(t(c.minor)) · moderate \(t(c.moderate)) · major \(t(c.major))")
        }
        if let f = g.forecast { lines.append("Forecast \(u.stage(f.value, unit: f.unit)) (\(categoryLabels[f.floodCategory] ?? f.floodCategory))") }
        if lines.count == 1 { lines.append("No recent readings") }
        return lines
    }
}

extension Units {
    /// River stage: the source unit is usually ft.
    public func stage(_ v: Double, unit: String) -> String {
        let ft = unit.lowercased().contains("ft")
        if self == .imperial { return String(format: "%.2f ft", ft ? v : v * 3.28084) }
        return String(format: "%.2f m", ft ? v * 0.3048 : v)
    }

    public func stageThreshold(_ v: Double, unit: String) -> String {
        let ft = unit.lowercased().contains("ft")
        if self == .imperial { return String(format: "%.1f", ft ? v : v * 3.28084) }
        return String(format: "%.1f", ft ? v * 0.3048 : v)
    }

    /// River discharge: the source unit is usually ft³/s.
    public func flow(_ v: Double, unit: String) -> String {
        let cfs = unit.lowercased().contains("ft")
        if self == .imperial { return "\(Int((cfs ? v : v * 35.3147).rounded()).formatted()) ft³/s" }
        return "\((cfs ? v * 0.0283168 : v).formatted(.number.precision(.fractionLength(0...1)))) m³/s"
    }
}

// MARK: - Air quality monitors

/// EPA AirNow sites via StormScope's own monitor service (the project's Vercel function `api/sites.js`, which holds the
/// AirNow key). Data are preliminary; the UI credits the agencies and EPA AirNow, as the Data Exchange Guidelines ask.
public enum Monitors {
    public static let serviceURL = "https://stormscope-two.vercel.app/api"
    public static let credit = "EPA AirNow and the reporting air quality agencies · preliminary data"
    public static let sourceURL = URL(string: "https://www.airnow.gov/")!
    /// A reading counts while it is under two hours old (from the end of its observation hour).
    public static let freshFor: TimeInterval = 2 * 3600
    /// The radius of a measured-air-quality disc.
    public static let discRadiusM = 25_000.0

    public struct Reading: Sendable, Hashable, Decodable {
        public var parameter: String
        public var value: Double?
        public var unit: String
        public var aqi: Double?
        /// ms epoch, the END of the measurement hour.
        public var time: Double
        public var raw: Double?
        public var date: Date { Date(timeIntervalSince1970: time / 1000) }
        public func isFresh(_ now: Date = .now) -> Bool { now.timeIntervalSince(date) < Monitors.freshFor }
    }

    public struct Site: Sendable, Hashable, Decodable, Identifiable {
        public var id: String
        public var name: String
        public var agency: String
        public var lngLat: LngLat
        public var parameters: [String]
        public var readings: [Reading]
    }

    private struct Response: Decodable { let sites: [Site]? }

    /// Sites with their latest readings in a box (snapped outward to 0.25° so nearby views share the service's cached answer).
    public static func sites(in b: BBox, http: HTTP = .shared) async throws -> [Site] {
        let f = { (v: Double) in floor(v / 0.25) * 0.25 }
        let c = { (v: Double) in ceil(v / 0.25) * 0.25 }
        let s = BBox(west: max(-180, f(b.west)), south: max(-90, f(b.south)), east: min(180, c(b.east)), north: min(90, c(b.north)))
        let url = URL(string: "\(serviceURL)/sites?bbox=\(fixed(s.west, 2)),\(fixed(s.south, 2)),\(fixed(s.east, 2)),\(fixed(s.north, 2))")!
        do {
            return try await http.json(Response.self, from: url, headers: ["Accept": "application/json"], timeout: 20).sites ?? []
        } catch let e as HTTPError where e.status == 503 {
            throw MonitorError.notConfigured
        }
    }

    public enum MonitorError: LocalizedError {
        case notConfigured
        public var errorDescription: String? { "Monitor service not configured" }
    }

    /// The dot: the EPA colour of the site's worst fresh reading, or nil (grey outline) when all are stale or missing.
    public static func worstFresh(_ s: Site, now: Date = .now) -> Reading? {
        s.readings.filter { $0.isFresh(now) && $0.aqi != nil }.max { $0.aqi! < $1.aqi! }
    }

    public static let parameterNames = ["PM2.5": "PM2.5", "OZONE": "ozone", "PM10": "PM10", "NO2": "NO₂", "SO2": "SO₂", "CO": "CO"]
}

/// US AQI categories and EPA standard colours (EPA-403/B-26-003, Tables 1 and 2).
public struct AQICategory: Sendable, Hashable {
    public var name: String
    public var min: Int
    public var max: Int
    public var r: Double
    public var g: Double
    public var b: Double
    public var rank: Int

    public static let all: [AQICategory] = [
        .init(name: "Good", min: 0, max: 50, r: 0, g: 228, b: 0, rank: 0),
        .init(name: "Moderate", min: 51, max: 100, r: 255, g: 255, b: 0, rank: 1),
        .init(name: "Unhealthy for Sensitive Groups", min: 101, max: 150, r: 255, g: 126, b: 0, rank: 2),
        .init(name: "Unhealthy", min: 151, max: 200, r: 255, g: 0, b: 0, rank: 3),
        .init(name: "Very Unhealthy", min: 201, max: 300, r: 143, g: 63, b: 151, rank: 4),
        .init(name: "Hazardous", min: 301, max: Int.max, r: 126, g: 0, b: 35, rank: 5),
    ]

    public static func of(_ aqi: Double?) -> AQICategory? {
        guard let aqi, aqi.isFinite else { return nil }
        let v = Int(aqi.rounded())
        return all.first { v >= $0.min && v <= $0.max } ?? all.last
    }
}

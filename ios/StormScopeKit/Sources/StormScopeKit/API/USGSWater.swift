import Foundation

/// USGS Water Data OGC API (port of src/api/usgsWater.ts): the latest stage and flow, site names and recent daily
/// flows for every site in a box. The legacy waterservices.usgs.gov/nwis/iv endpoint was decommissioned.
public enum USGSWater {
    public static let baseURL = "https://api.waterdata.usgs.gov/ogcapi/v0"
    public static let source = "USGS Water Data"
    public static let sourceURL = URL(string: "https://api.waterdata.usgs.gov/docs/ogcapi/")!
    /// A reading older than this is not shown: USGS keeps the last value of series that ended decades ago.
    public static let readingMaxAge: TimeInterval = 7 * 86_400

    struct Collection<P: Decodable>: Decodable {
        struct Feature: Decodable {
            struct Point: Decodable { let coordinates: [Double] }
            let geometry: Point?
            let properties: P
        }
        let features: [Feature]
    }
    struct LatestProps: Decodable {
        let monitoringLocationId: String
        let parameterCode: String
        let time: String
        let value: String?
        let unitOfMeasure: String?
    }
    struct LocationProps: Decodable {
        let monitoringLocationNumber: String
        let monitoringLocationName: String?
    }
    struct DailyProps: Decodable {
        let monitoringLocationId: String
        let value: String?
    }

    public struct Latest: Sendable, Hashable {
        public var usgsId: String
        public var lngLat: LngLat
        public var stage: RiverGauge.Reading?
        public var flow: RiverGauge.Reading?
    }

    static func bboxParam(_ b: BBox) -> String {
        "\(fixed(b.west, 3)),\(fixed(b.south, 3)),\(fixed(b.east, 3)),\(fixed(b.north, 3))"
    }

    /// The latest gage height (00065) and discharge (00060) for every site in the box.
    public static func latest(_ b: BBox, http: HTTP = .shared) async throws -> [Latest] {
        let url = URL(string: "\(baseURL)/collections/latest-continuous/items?f=json&limit=400&bbox=\(bboxParam(b))&parameter_code=00060,00065")!
        let j = try await http.json(Collection<LatestProps>.self, from: url, timeout: 25, snakeCase: true)
        var byId: [String: Latest] = [:]
        var order: [String] = []
        for f in j.features {
            let p = f.properties
            guard let c = f.geometry?.coordinates, c.count >= 2 else { continue }
            if byId[p.monitoringLocationId] == nil {
                byId[p.monitoringLocationId] = Latest(usgsId: p.monitoringLocationId, lngLat: LngLat(lng: c[0], lat: c[1]))
                order.append(p.monitoringLocationId)
            }
            guard let v = p.value.flatMap(Double.init), v.isFinite, let t = isoDate(p.time) else { continue }
            let unit = p.unitOfMeasure ?? ""
            // The endpoint can return several records for one site and parameter (an old series beside today's);
            // the newest wins, whatever order they arrive in.
            if p.parameterCode == "00065", t > (byId[p.monitoringLocationId]?.stage?.time ?? .distantPast) {
                byId[p.monitoringLocationId]?.stage = RiverGauge.Reading(value: v, unit: unit, time: t,
                                                                         isElevation: unit.lowercased().contains("ft") && v > 200)
            } else if p.parameterCode == "00060", t > (byId[p.monitoringLocationId]?.flow?.time ?? .distantPast) {
                byId[p.monitoringLocationId]?.flow = RiverGauge.Reading(value: v, unit: unit, time: t, source: "USGS")
            }
        }
        return order.compactMap { byId[$0] }
    }

    /// Site names for every monitoring location in the box (no site-type filter: the endpoint answers it with nothing).
    public static func names(_ b: BBox, http: HTTP = .shared) async throws -> [String: String] {
        let url = URL(string: "\(baseURL)/collections/monitoring-locations/items?f=json&limit=400&bbox=\(bboxParam(b))")!
        let j = try await http.json(Collection<LocationProps>.self, from: url, timeout: 25, snakeCase: true)
        var out: [String: String] = [:]
        for f in j.features { if let n = f.properties.monitoringLocationName { out["USGS-\(f.properties.monitoringLocationNumber)"] = n } }
        return out
    }

    /// The median of the last `days` daily-mean discharges for the wanted sites, in one request for the box.
    public static func recentMedianFlow(_ b: BBox, ids: [String], days: Int = 10, now: Date = .now, http: HTTP = .shared) async throws -> [String: Double] {
        guard !ids.isEmpty else { return [:] }
        let day = Date.ISO8601FormatStyle().year().month().day()
        let range = "\(now.addingTimeInterval(-Double(days) * 86_400).formatted(day))/\(now.formatted(day))"
        let url = URL(string: "\(baseURL)/collections/daily/items?f=json&limit=4000&bbox=\(bboxParam(b))&parameter_code=00060&statistic_id=00003&datetime=\(range)")!
        let j = try await http.json(Collection<DailyProps>.self, from: url, timeout: 25, snakeCase: true)
        let wanted = Set(ids)
        var by: [String: [Double]] = [:]
        for f in j.features where wanted.contains(f.properties.monitoringLocationId) {
            guard let v = f.properties.value.flatMap(Double.init), v.isFinite, v >= 0 else { continue }
            by[f.properties.monitoringLocationId, default: []].append(v)
        }
        return by.compactMapValues { vals in
            guard vals.count >= 3 else { return nil }
            return vals.sorted()[vals.count / 2]
        }
    }
}

/// The Rivers page's full gauge list (port of loadRivers' "full" tier in src/state/DataController.tsx): NOAA's
/// nearest forecast points with their flood stages and USGS readings merged in, then the nearest USGS-only sites.
public enum Rivers {
    public struct FullList: Codable, Sendable {
        public var gauges: [RiverGauge]
        /// Which sources answered ("USGS Water Data + NOAA NWPS", or one of them with the other's failure).
        public var source: String
    }

    /// USGS-only sites kept, nearest first.
    static let usgsOnlyMax = 25

    public static func full(near p: LngLat, now: Date = .now, http: HTTP = .shared) async throws -> FullList {
        let box = Geo.bboxAround(p, radius: NWPS.radiusM)
        async let namesTask = Result { try await USGSWater.names(box, http: http) }
        async let nwpsTask = Result { try await NWPS.summaries(near: p, http: http) }
        async let usgsTask = Result { try await USGSWater.latest(box, http: http) }
        let (nwpsRes, usgsRes) = await (nwpsTask, usgsTask)
        if case .failure(let e) = nwpsRes, case .failure = usgsRes { throw e }
        let source: String
        switch (nwpsRes, usgsRes) {
        case (.failure(let e), _): source = "USGS Water Data only (NOAA NWPS unavailable: \(describeError(e)))"
        case (_, .failure(let e)): source = "NOAA NWPS only (USGS Water Data unavailable: \(describeError(e)))"
        default: source = "USGS Water Data + NOAA NWPS"
        }
        let recent = { (r: RiverGauge.Reading?) in r.flatMap { now.timeIntervalSince($0.time) <= USGSWater.readingMaxAge ? $0 : nil } }
        var usgsById: [String: USGSWater.Latest] = [:]
        var usgsOrder: [String] = []
        for var u in (try? usgsRes.get()) ?? [] {
            u.stage = recent(u.stage)
            u.flow = recent(u.flow)
            usgsById[u.usgsId] = u
            usgsOrder.append(u.usgsId)
        }

        // The nearest NOAA points with their details (flood stages and the linked USGS site), five at a time.
        let near = (try? nwpsRes.get()) ?? []
        let details = await withTaskGroup(of: (String, NWPS.Detail?).self) { group in
            var out: [String: NWPS.Detail] = [:]
            var next = 0
            func add(_ g: inout TaskGroup<(String, NWPS.Detail?)>) {
                guard next < near.count else { return }
                let lid = near[next].lid
                next += 1
                g.addTask { (lid, try? await NWPS.detail(lid, http: http)) }
            }
            for _ in 0..<5 { add(&group) }
            for await (lid, d) in group {
                if let d { out[lid] = d }
                add(&group)
            }
            return out
        }
        var gauges: [RiverGauge] = []
        for s in near {
            var g = NWPS.gauge(s)
            if let d = details[s.lid] { g = NWPS.apply(d, to: g) }
            if let id = g.usgsId, let u = usgsById.removeValue(forKey: id) {
                if g.stage == nil { g.stage = u.stage }
                g.flow = newer(u.flow, g.flow)
                g.sources = ["NOAA NWPS", "USGS"]
            }
            NWPS.classify(&g, now: now)
            gauges.append(g)
        }

        // USGS-only sites with a recent reading, nearest first, with their flow against the recent median.
        let usgsOnly = usgsOrder.compactMap { usgsById[$0] }
            .filter { $0.stage != nil || $0.flow != nil }
            .sorted { Geo.haversine(p, $0.lngLat) < Geo.haversine(p, $1.lngLat) }
            .prefix(usgsOnlyMax)
        let medians = (try? await USGSWater.recentMedianFlow(box, ids: usgsOnly.filter { $0.flow != nil }.map(\.usgsId), now: now, http: http)) ?? [:]
        let names = (try? await namesTask.get()) ?? [:]
        for u in usgsOnly {
            var g = RiverGauge(id: u.usgsId, name: names[u.usgsId] ?? u.usgsId, lngLat: u.lngLat, lid: nil, usgsId: u.usgsId,
                               stage: u.stage, flow: u.flow, floodCategory: "not_defined", sources: ["USGS"])
            if let m = medians[u.usgsId], let f = u.flow { g.flowRatio = f.value / max(m, 0.01) }
            NWPS.classify(&g, now: now)
            gauges.append(g)
        }
        gauges.sort { Geo.haversine(p, $0.lngLat) < Geo.haversine(p, $1.lngLat) }
        return FullList(gauges: gauges, source: source)
    }

    /// One flow per gauge: the newer of USGS's and NOAA's readings, so the list, the map and the sheet agree.
    static func newer(_ a: RiverGauge.Reading?, _ b: RiverGauge.Reading?) -> RiverGauge.Reading? {
        guard let a, let b else { return a ?? b }
        return b.time > a.time ? b : a
    }

    /// Current (a reading within 24 h, in service) and stale or out-of-service gauges, for the Rivers page's two sections.
    public static func split(_ gauges: [RiverGauge], now: Date = .now) -> (current: [RiverGauge], stale: [RiverGauge]) {
        var current: [RiverGauge] = []
        var stale: [RiverGauge] = []
        for g in gauges { NWPS.isCurrent(g, now: now) ? current.append(g) : stale.append(g) }
        return (current, stale)
    }
}

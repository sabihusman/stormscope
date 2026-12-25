import Foundation

// Ports of src/lib/hazardEngine.ts and src/api/hazards.ts: official hazards on a route, checked in space AND time. A
// hazard counts only when a sample is inside (or within 5 km of) its polygon and the sample's ETA falls inside the
// polygon's own validity window; spatial overlap alone is reported separately.

/// Polygon / MultiPolygon as polygons → rings → [lng, lat].
public typealias Polygons = [[[[Double]]]]

public struct Hazard: Sendable, Hashable, Identifiable {
    public enum Tier: String, Sendable { case warning, watch, advisory, outlook, statement }
    public var id: String
    public var tier: Tier
    public var event: String
    public var headline: String?
    public var severity: String
    public var validFrom: Date
    public var validTo: Date
    public var geometry: Polygons?
    /// Unresolved zone ids ("county/IAC153") when there is no geometry.
    public var zones: [String] = []
    public var source: String
    public var url: URL?
    public var tags: [String] = []
    /// Zones of its area that could not be loaded (or were past the cap): its area on the map is incomplete.
    public var zonesMissing = 0
}

public struct HazardHit: Sendable, Hashable {
    public var hazard: Hazard
    /// Indices into the samples inside the polygon at their ETA.
    public var samples: [Int]
    public var firstEta: Date
    public var lastEta: Date
    public var firstDistM: Double
    public var lastDistM: Double
}

public struct HazardNearby: Sendable, Hashable {
    public enum Reason: Sendable { case expiredBeforeEta, startsAfterEta }
    public var hazard: Hazard
    public var reason: Reason
    public var samples: [Int]
}

public enum SourceStatus: Sendable, Hashable {
    case ok(count: Int, fetchedAt: Date, note: String?)
    case unavailable(String)
    case notApplicable(String)

    public var isUnavailable: Bool { if case .unavailable = self { true } else { false } }
}

public struct HazardReport: Sendable, Hashable {
    public var hits: [HazardHit]
    public var nearby: [HazardNearby]
    /// Products that could not be placed (no geometry): not checked.
    public var unresolved: [Hazard]
    /// Alerts whose area is only partly known and that did not count: the missing part may be on the route.
    public var incomplete: [Hazard] = []
    public var warnings: SourceStatus
    public var watches: SourceStatus
    public var outlooks: SourceStatus
    public var evaluatedAt: Date
}

public enum HazardEngine {
    /// Even-odd point in ring.
    static func pip(_ pt: [Double], _ ring: [[Double]]) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in ring.indices {
            let xi = ring[i][0]
            let yi = ring[i][1]
            let xj = ring[j][0]
            let yj = ring[j][1]
            if (yi > pt[1]) != (yj > pt[1]) && pt[0] < (xj - xi) * (pt[1] - yi) / (yj - yi) + xi { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Inside the polygon (not in a hole), or within `bufferM` of its outer boundary.
    public static func near(_ p: LngLat, _ g: Polygons, bufferM: Double) -> Bool {
        let pt = [p.lng, p.lat]
        for poly in g {
            guard let outer = poly.first else { continue }
            if pip(pt, outer) && !poly.dropFirst().contains(where: { pip(pt, $0) }) { return true }
            if bufferM > 0 && Geo.distanceToPolyline(p, outer) <= bufferM { return true }
        }
        return false
    }

    public static func evaluate(_ samples: [JourneySample], _ hazards: [Hazard], warnings: SourceStatus, watches: SourceStatus,
                                outlooks: SourceStatus, bufferM: Double = 5000) -> HazardReport {
        var hits: [HazardHit] = []
        var nearby: [HazardNearby] = []
        var unresolved: [Hazard] = []
        for h in hazards {
            guard let g = h.geometry else {
                unresolved.append(h)
                continue
            }
            var inSpace: [Int] = []
            var inBoth: [Int] = []
            for (k, s) in samples.enumerated() where near(s.lngLat, g, bufferM: bufferM) {
                inSpace.append(k)
                if s.eta >= h.validFrom && s.eta <= h.validTo { inBoth.append(k) }
            }
            if let f = inBoth.first, let l = inBoth.last {
                hits.append(HazardHit(hazard: h, samples: inBoth, firstEta: samples[f].eta, lastEta: samples[l].eta,
                                      firstDistM: samples[f].distM, lastDistM: samples[l].distM))
            } else if !inSpace.isEmpty {
                let earliest = inSpace.map { samples[$0].eta }.min()!
                nearby.append(HazardNearby(hazard: h, reason: h.validTo < earliest ? .expiredBeforeEta : .startsAfterEta, samples: inSpace))
            }
        }
        let rank: [Hazard.Tier: Int] = [.warning: 0, .watch: 1, .advisory: 2, .statement: 3, .outlook: 4]
        hits.sort { (rank[$0.hazard.tier]!, $0.firstEta) < (rank[$1.hazard.tier]!, $1.firstEta) }
        return HazardReport(hits: hits, nearby: nearby, unresolved: unresolved, warnings: warnings, watches: watches,
                            outlooks: outlooks, evaluatedAt: .now)
    }

    public enum Tone: Sendable { case severe, caution, info, unknown }

    /// A summary that never claims a clear route.
    public static func summarize(_ r: HazardReport) -> (headline: String, tone: Tone) {
        let anyUnavailable = [r.warnings, r.watches, r.outlooks].contains { $0.isUnavailable }
        let warn = r.hits.filter { $0.hazard.tier == .warning }
        let watch = r.hits.filter { $0.hazard.tier == .watch }
        let outlook = r.hits.filter { $0.hazard.tier == .outlook }
        if !warn.isEmpty {
            return ("\(warn.count) warning\(warn.count > 1 ? "s" : "") in effect where you'll be — \(warn.map(\.hazard.event).joined(separator: ", "))", .severe)
        }
        if !watch.isEmpty { return ("No warnings at your ETAs, but \(watch.map(\.hazard.event).joined(separator: ", ")) covers the route", .caution) }
        if anyUnavailable { return ("Some hazard sources are unavailable — this is not an all-clear", .unknown) }
        if !outlook.isEmpty { return ("No warnings or watches at your ETAs; SPC outlook: \(outlook.map(\.hazard.event).joined(separator: ", "))", .caution) }
        if case .notApplicable = r.warnings { return ("Official hazard alerts are only checked inside the US", .unknown) }
        return ("No warnings, watches or SPC outlook risk at your ETAs right now — conditions can change; re-check before leaving", .info)
    }
}

// MARK: - Sources

public enum HazardSources {
    public static let nwsAlerts = "https://api.weather.gov/alerts/active"
    public static let iemWatches = "https://mesonet.agron.iastate.edu/json/spcwatch.py"
    public static let spcOutlooks = "https://mapservices.weather.noaa.gov/vector/rest/services/outlooks/SPC_wx_outlks/MapServer"

    /// Coarse state boxes, to ask NWS for the right `area=` list (and IEM for the right RWIS networks).
    static let stateBoxes: [String: BBox] = {
        let raw: [String: [Double]] = [
            "AL": [-88.5, 30.1, -84.9, 35.0], "AR": [-94.7, 33.0, -89.6, 36.5], "AZ": [-114.9, 31.3, -109.0, 37.0],
            "CA": [-124.5, 32.5, -114.1, 42.0], "CO": [-109.1, 36.9, -102.0, 41.0], "CT": [-73.8, 40.9, -71.7, 42.1],
            "DC": [-77.2, 38.8, -76.9, 39.0], "DE": [-75.8, 38.4, -74.9, 39.9], "FL": [-87.7, 24.4, -79.9, 31.0],
            "GA": [-85.7, 30.3, -80.8, 35.0], "IA": [-96.7, 40.3, -90.1, 43.6], "ID": [-117.3, 41.9, -111.0, 49.0],
            "IL": [-91.6, 36.9, -87.0, 42.6], "IN": [-88.1, 37.7, -84.7, 41.8], "KS": [-102.1, 36.9, -94.5, 40.1],
            "KY": [-89.6, 36.4, -81.9, 39.2], "LA": [-94.1, 28.8, -88.7, 33.1], "MA": [-73.6, 41.2, -69.8, 42.9],
            "MD": [-79.5, 37.9, -74.9, 39.8], "ME": [-71.1, 42.9, -66.9, 47.5], "MI": [-90.5, 41.6, -82.1, 48.3],
            "MN": [-97.3, 43.4, -89.4, 49.4], "MO": [-95.8, 35.9, -89.0, 40.7], "MS": [-91.7, 30.1, -88.0, 35.0],
            "MT": [-116.1, 44.3, -104.0, 49.1], "NC": [-84.4, 33.8, -75.4, 36.6], "ND": [-104.1, 45.9, -96.5, 49.1],
            "NE": [-104.1, 39.9, -95.3, 43.1], "NH": [-72.6, 42.6, -70.6, 45.4], "NJ": [-75.6, 38.9, -73.8, 41.4],
            "NM": [-109.1, 31.3, -103.0, 37.1], "NV": [-120.1, 35.0, -114.0, 42.1], "NY": [-79.8, 40.4, -71.8, 45.1],
            "OH": [-84.9, 38.4, -80.5, 42.0], "OK": [-103.1, 33.6, -94.4, 37.1], "OR": [-124.7, 41.9, -116.4, 46.3],
            "PA": [-80.6, 39.7, -74.6, 42.3], "RI": [-71.9, 41.1, -71.1, 42.1], "SC": [-83.4, 32.0, -78.5, 35.3],
            "SD": [-104.1, 42.4, -96.4, 46.0], "TN": [-90.4, 34.9, -81.6, 36.7], "TX": [-106.7, 25.8, -93.5, 36.6],
            "UT": [-114.1, 36.9, -109.0, 42.1], "VA": [-83.7, 36.5, -75.2, 39.5], "VT": [-73.5, 42.7, -71.4, 45.1],
            "WA": [-124.8, 45.5, -116.9, 49.1], "WI": [-92.9, 42.4, -86.7, 47.1], "WV": [-82.7, 37.2, -77.7, 40.7],
            "WY": [-111.1, 40.9, -104.0, 45.1],
        ]
        return raw.mapValues { BBox(west: $0[0], south: $0[1], east: $0[2], north: $0[3]) }
    }()

    public static func states(for b: BBox) -> [String] {
        stateBoxes.filter { !($0.value.east < b.west || $0.value.west > b.east || $0.value.north < b.south || $0.value.south > b.north) }
            .keys.sorted()
    }

    /// The route's box, padded.
    public static func bbox(_ coords: [[Double]], pad: Double) -> BBox {
        var b = BBox(west: 180, south: 90, east: -180, north: -90)
        for c in coords {
            b.west = min(b.west, c[0])
            b.east = max(b.east, c[0])
            b.south = min(b.south, c[1])
            b.north = max(b.north, c[1])
        }
        return BBox(west: b.west - pad, south: b.south - pad, east: b.east + pad, north: b.north + pad)
    }

    static func tier(_ event: String) -> Hazard.Tier {
        let e = event.lowercased()
        if e.contains("warning") { return .warning }
        if e.contains("watch") { return .watch }
        if e.contains("advisory") { return .advisory }
        return .statement
    }

    /// Weather- and road-relevant events only (skips marine, air quality, beach hazards…).
    static let relevantTerms = ["tornado", "thunderstorm", "flood", "flash", "winter", "ice", "snow", "blizzard", "freez",
                                "wind", "fog", "dust", "hurricane", "tropical", "storm", "extreme cold", "heat"]
    static func isRelevant(_ event: String) -> Bool {
        let e = event.lowercased()
        return relevantTerms.contains { e.contains($0) }
    }

    /// GeoJSON Polygon / MultiPolygon geometry.
    struct Geometry: Decodable {
        let polygons: Polygons?
        enum Keys: String, CodingKey { case type, coordinates }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            switch try c.decodeIfPresent(String.self, forKey: .type) {
            case "Polygon": polygons = [try c.decode([[[Double]]].self, forKey: .coordinates)]
            case "MultiPolygon": polygons = try c.decode(Polygons.self, forKey: .coordinates)
            default: polygons = nil
            }
        }
    }

    private struct NwsAlerts: Decodable {
        struct Feature: Decodable {
            struct Props: Decodable {
                let id: String
                let event: String
                let headline: String?
                let severity: String?
                let onset: String?
                let effective: String?
                let sent: String?
                let ends: String?
                let expires: String?
                let affectedZones: [String]?
                let parameters: [String: [String]]?
            }
            let geometry: Geometry?
            let properties: Props
        }
        let features: [Feature]
    }

    /// Active NWS alerts for the given states, weather-relevant ones only.
    public static func nws(states: [String], http: HTTP = .shared) async throws -> [Hazard] {
        guard !states.isEmpty else { return [] }
        let url = URL(string: "\(nwsAlerts)?area=\(states.joined(separator: ","))&status=actual&message_type=alert,update")!
        let j = try await http.json(NwsAlerts.self, from: url, headers: ["Accept": "application/geo+json"], timeout: 30)
        var out: [Hazard] = []
        for f in j.features {
            let p = f.properties
            guard isRelevant(p.event) else { continue }
            let from = isoDate(p.onset ?? p.effective ?? p.sent) ?? .now
            let to = isoDate(p.ends ?? p.expires) ?? from.addingTimeInterval(6 * 3600)
            var tags: [String] = []
            if let t = p.parameters?["tornadoDetection"]?.first { tags.append("tornado \(t)") }
            if let d = p.parameters?["tornadoDamageThreat"]?.first ?? p.parameters?["thunderstormDamageThreat"]?.first { tags.append("damage \(d)") }
            if let h = p.parameters?["maxHailSize"]?.first { tags.append("hail \(h)\"") }
            if let w = p.parameters?["maxWindGust"]?.first { tags.append("gusts \(w)") }
            let geometry = f.geometry?.polygons
            out.append(Hazard(
                id: p.id, tier: tier(p.event), event: p.event, headline: p.headline, severity: p.severity ?? "Unknown",
                validFrom: from, validTo: to, geometry: geometry,
                zones: geometry == nil ? (p.affectedZones ?? []).map { $0.split(separator: "/").suffix(2).joined(separator: "/") } : [],
                source: "NWS", url: URL(string: "https://alerts.weather.gov/search?id=\(p.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? p.id)"),
                tags: tags
            ))
        }
        return out
    }

    private static let zoneCache = ZoneCache()
    private actor ZoneCache {
        var map: [String: Polygons?] = [:]
        func get(_ k: String) -> Polygons?? { map[k] }
        func set(_ k: String, _ v: Polygons?) { map[k] = v }
        func missing(_ ks: [String]) -> Int { ks.filter { map[$0] == nil }.count }
    }

    private struct ZoneResponse: Decodable { let geometry: Geometry? }

    /// Merge a zone-based product's zones into one MultiPolygon (capped).
    public static func resolveZones(_ h: Hazard, max: Int = 80, http: HTTP = .shared) async -> Hazard {
        guard h.geometry == nil, !h.zones.isEmpty else { return h }
        // Zones load side by side. A failed lookup is not remembered, so the next check tries it again.
        // nil = the lookup failed (twice); an empty list = NWS has no shape for the zone.
        let parts = await withTaskGroup(of: Polygons?.self) { group in
            for z in h.zones.prefix(max) {
                group.addTask {
                    if let cached = await zoneCache.get(z) { return cached ?? [] }
                    let url = URL(string: "https://api.weather.gov/zones/\(z)")!
                    var got = try? await http.json(ZoneResponse.self, from: url, timeout: 15)
                    if got == nil { got = try? await http.json(ZoneResponse.self, from: url, timeout: 15) }
                    guard let r = got else { return nil }
                    await zoneCache.set(z, r.geometry?.polygons)
                    return r.geometry?.polygons ?? []
                }
            }
            return await group.reduce(into: [Polygons?]()) { $0.append($1) }
        }
        var out = h
        let polys = parts.compactMap { $0 }.flatMap { $0 }
        if !polys.isEmpty { out.geometry = polys }
        // A zone that failed, or one past the cap, leaves a hole: the alert may cover the route there.
        out.zonesMissing = parts.filter { $0 == nil }.count + Swift.max(0, h.zones.count - max)
        return out
    }

    private struct IemWatches: Decodable {
        struct Feature: Decodable {
            struct Props: Decodable {
                let number: Int
                let type: String
                let isPds: Bool?
                let issue: String
                let expire: String
                let spcurl: String?
                let maxHailSize: Double?
                let maxWindGustKnots: Double?
            }
            let geometry: Geometry?
            let properties: Props
        }
        let features: [Feature]?
    }

    /// SPC watch polygons via IEM.
    public static func watches(http: HTTP = .shared) async throws -> [Hazard] {
        let j = try await http.json(IemWatches.self, from: URL(string: iemWatches)!, timeout: 20, snakeCase: true)
        return (j.features ?? []).compactMap { f in
            let p = f.properties
            let pds = p.isPds ?? false
            let kind = p.type == "TOR" ? "Tornado Watch" : "Severe Thunderstorm Watch"
            return Hazard(id: "spc-watch-\(p.number)", tier: .watch, event: "\(kind) \(p.number)\(pds ? " (PDS)" : "")",
                          severity: pds ? "Extreme" : "Severe", validFrom: isoDate(p.issue) ?? .now, validTo: isoDate(p.expire) ?? .now,
                          geometry: f.geometry?.polygons, source: "SPC via IEM", url: p.spcurl.flatMap(URL.init(string:)),
                          tags: [p.maxHailSize.map { "hail to \($0.formatted())\"" }, p.maxWindGustKnots.map { "gusts to \(Int($0)) kt" }].compactMap { $0 })
        }
    }

    /// SPC Day 1–3 outlook layers on the NOAA MapServer: categorical + probabilistic.
    static let outlookLayers: [(id: Int, day: Int, kind: String)] = [(1, 1, "cat"), (3, 1, "torn"), (9, 2, "cat"), (11, 2, "torn"), (17, 3, "cat"), (19, 3, "prob")]
    static let catLabels = ["TSTM": "general thunderstorms", "MRGL": "Marginal risk", "SLGT": "Slight risk", "ENH": "Enhanced risk", "MDT": "Moderate risk", "HIGH": "High risk"]

    struct OutlookResponse: Decodable {
        struct Feature: Decodable {
            let geometry: Geometry?
            let properties: [String: Flex]
        }
        let features: [Feature]?
    }

    /// A number or a string (the MapServer mixes both).
    enum Flex: Decodable {
        case num(Double), str(String), none
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let d = try? c.decode(Double.self) { self = .num(d) } else if let s = try? c.decode(String.self) { self = .str(s) } else { self = .none }
        }
        var string: String? {
            switch self {
            case .str(let s): s
            case .num(let d): String(d)
            case .none: nil
            }
        }
        /// Epoch ms (MapServer) or yyyymmddHHMM (SPC shapefile style) or ISO.
        var date: Date? {
            switch self {
            case .num(let ms): return Date(timeIntervalSince1970: ms / 1000)
            case .str(let s):
                if s.count == 12, s.allSatisfy(\.isNumber) {
                    var c = DateComponents()
                    c.timeZone = .gmt
                    c.year = Int(s.prefix(4)); c.month = Int(s.dropFirst(4).prefix(2)); c.day = Int(s.dropFirst(6).prefix(2))
                    c.hour = Int(s.dropFirst(8).prefix(2)); c.minute = Int(s.dropFirst(10))
                    return Calendar(identifier: .gregorian).date(from: c)
                }
                return isoDate(s)
            case .none: return nil
            }
        }
    }

    static func outlook(_ f: OutlookResponse.Feature, day: Int, kind: String) -> Hazard? {
        let p = f.properties
        let label = (p["label"] ?? p["LABEL"])?.string ?? ""
        guard !label.isEmpty else { return nil }
        let label2 = (p["label2"] ?? p["LABEL2"])?.string
        let valid = (p["valid"] ?? p["VALID"])?.date
        let expire = (p["expire"] ?? p["EXPIRE"])?.date
        let pct = Double(label) ?? 0
        let event: String
        let severity: String
        switch kind {
        case "cat":
            event = "SPC Day \(day) \(catLabels[label] ?? label)"
            switch label {
            case "HIGH": severity = "Extreme"
            case "MDT", "ENH": severity = "Severe"
            case "SLGT": severity = "Moderate"
            default: severity = "Minor"
            }
        case "torn":
            event = "SPC Day \(day) tornado \(label == "SIGN" ? "significant (hatched)" : "\(Int((pct * 100).rounded())) %")"
            if label == "SIGN" || pct >= 0.15 { severity = "Extreme" } else if pct >= 0.05 { severity = "Severe" } else { severity = "Moderate" }
        default:
            event = "SPC Day \(day) severe \(label == "SIGN" ? "significant (hatched)" : "\(Int((pct * 100).rounded())) %")"
            severity = label == "SIGN" || pct >= 0.3 ? "Severe" : "Moderate"
        }
        return Hazard(id: "spc-d\(day)-\(kind)-\(label)", tier: .outlook, event: event, headline: label2?.isEmpty == false ? label2 : nil,
                      severity: severity, validFrom: valid ?? .now, validTo: expire ?? Date().addingTimeInterval(36 * 3600),
                      geometry: f.geometry?.polygons, source: "SPC",
                      url: URL(string: "https://www.spc.noaa.gov/products/outlook/day\(day)otlk.html"))
    }

    /// SPC Day 1–3 outlooks intersecting a box.
    public static func outlooks(_ b: BBox, http: HTTP = .shared) async throws -> [Hazard] {
        try await withThrowingTaskGroup(of: [Hazard].self) { group in
            for layer in outlookLayers {
                group.addTask {
                    let url = URL.make("\(spcOutlooks)/\(layer.id)/query", [
                        ("where", "1=1"), ("geometry", "\(b.west),\(b.south),\(b.east),\(b.north)"), ("geometryType", "esriGeometryEnvelope"),
                        ("inSR", "4326"), ("spatialRel", "esriSpatialRelIntersects"), ("outFields", "dn,valid,expire,issue,label,label2"),
                        ("returnGeometry", "true"), ("outSR", "4326"), ("f", "geojson"),
                    ])
                    let j = try await http.json(OutlookResponse.self, from: url, timeout: 25)
                    return (j.features ?? []).compactMap { outlook($0, day: layer.day, kind: layer.kind) }
                }
            }
            var all: [Hazard] = []
            for try await part in group { all += part }
            return all
        }
    }

    /// Everything the trip checks: NWS warnings/advisories (zones resolved, capped), SPC watches (IEM), SPC outlooks.
    public static func report(route: RouteResult, samples: [JourneySample], http: HTTP = .shared) async -> HazardReport {
        let box = bbox(route.coords, pad: 0.3)
        let st = states(for: box)
        guard !st.isEmpty else {
            let na = SourceStatus.notApplicable("route is outside the US")
            return HazardEngine.evaluate(samples, [], warnings: na, watches: na, outlooks: na)
        }
        async let nwsR = Result { try await nws(states: st, http: http) }
        async let watchR = Result { try await watches(http: http) }
        async let outR = Result { try await outlooks(box, http: http) }
        let (n, w, o) = await (nwsR, watchR, outR)
        let now = Date()
        var hazards: [Hazard] = []
        var watchStatus = SourceStatus.unavailable("")
        switch w {
        case .success(let list):
            hazards += list
            watchStatus = .ok(count: list.count, fetchedAt: now, note: nil)
        case .failure(let e): watchStatus = .unavailable(describeError(e))
        }
        var warnStatus = SourceStatus.unavailable("")
        switch n {
        case .success(let all):
            // IEM already gave the SPC watch polygons; NWS's zone-based copies are dropped unless IEM failed.
            let list = watchStatus.isUnavailable ? all : all.filter { !$0.event.hasPrefix("Tornado Watch") && !$0.event.hasPrefix("Severe Thunderstorm Watch") }
            // A big winter storm covers well over 100 zones. Only zones not already loaded count, so a check that runs
            // out picks up where it stopped the next time.
            var budget = 250
            var unplaced = 0
            for h in list {
                if h.geometry != nil || h.zones.isEmpty || budget <= 0 {
                    hazards.append(h)
                    continue
                }
                let need = await zoneCache.missing(h.zones)
                let r = await resolveZones(h, http: http)
                if r.geometry == nil { unplaced += 1 }
                hazards.append(r)
                budget -= need
            }
            warnStatus = .ok(count: list.count, fetchedAt: now, note: unplaced > 0 ? "\(unplaced) zone lookup\(unplaced > 1 ? "s" : "") failed — listed as unresolved" : nil)
        case .failure(let e): warnStatus = .unavailable(describeError(e))
        }
        var outStatus = SourceStatus.unavailable("")
        switch o {
        case .success(let list):
            hazards += list
            outStatus = .ok(count: list.count, fetchedAt: now, note: nil)
        case .failure(let e): outStatus = .unavailable(describeError(e))
        }
        var report = HazardEngine.evaluate(samples, hazards, warnings: warnStatus, watches: watchStatus, outlooks: outStatus)
        // An alert with part of its area missing that did not count has not been fully checked.
        let hit = Set(report.hits.map(\.hazard.id))
        report.incomplete = hazards.filter { $0.zonesMissing > 0 && $0.geometry != nil && !hit.contains($0.id) }
        return report
    }
}

extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}

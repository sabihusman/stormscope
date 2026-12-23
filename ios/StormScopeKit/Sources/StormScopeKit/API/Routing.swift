import Foundation

// Port of src/api/routing.ts and src/lib/polyline.ts: Valhalla (FOSSGIS demo) first, with alternates; OSRM demo as the
// fallback. Both keyless, fair-use, at most one request a second.

public struct RouteResult: Sendable, Hashable {
    public enum Engine: String, Sendable { case valhalla, osrm }
    public var engine: Engine
    /// [lng, lat] vertices.
    public var coords: [[Double]]
    /// Cumulative geodesic distance to each vertex (m).
    public var cumM: [Double]
    /// Seconds from departure to each vertex.
    public var offsetS: [Double]
    public var distanceM: Double
    public var durationS: Double
    public var summary: String
    /// The roads driven, in order, each with the route vertices it covers (Valhalla only; empty from the backup router).
    public var roads: [RoadSpan] = []
}

/// A road of the route ("I-80") and the vertices it runs between.
public struct RoadSpan: Sendable, Hashable {
    public var name: String
    public var first: Int
    public var last: Int
    public init(name: String, first: Int, last: Int) {
        self.name = name
        self.first = first
        self.last = last
    }
}

extension RouteResult {
    /// The main roads between two vertices, in driving order: "I-80", "I-80, I-88". A road counts when it carries at
    /// least a fifth of that distance; at most two are named. Nil when the router gave no road names.
    public func roads(from a: Int, to b: Int) -> String? {
        guard !cumM.isEmpty, a <= b else { return nil }
        let lo = max(0, a)
        let hi = min(cumM.count - 1, b)
        let whole = cumM[hi] - cumM[lo]
        guard whole > 0 else { return nil }
        var order: [String] = []
        var metres: [String: Double] = [:]
        for r in roads where r.last > lo && r.first < hi {
            let d = cumM[min(hi, r.last)] - cumM[max(lo, r.first)]
            if metres[r.name] == nil { order.append(r.name) }
            metres[r.name, default: 0] += d
        }
        let main = order.filter { (metres[$0] ?? 0) >= whole * 0.2 }.prefix(2)
        return main.isEmpty ? nil : main.joined(separator: ", ")
    }

    /// "I 80 East" and "US 30" as signs write them ("I-80", "US-30"); any other name as it is.
    static func roadName(_ names: [String]) -> String? {
        for n in names {
            if let m = n.firstMatch(of: /^(I|US|[A-Z]{2})[ -](\d+[A-Z]?)\b/) { return "\(m.1)-\(m.2)" }
        }
        return names.first
    }
}

public struct RouteSet: Sendable, Hashable {
    public var routes: [RouteResult]
    public var engine: RouteResult.Engine
    /// A short note when the backup router was used.
    public var fallbackReason: String?
}

public enum Polyline {
    /// Decode a Google-style encoded polyline into [lng, lat] pairs. Valhalla uses precision 6, OSRM 5.
    public static func decode(_ str: String, precision: Int = 6) -> [[Double]] {
        let factor = pow(10, Double(precision))
        let bytes = Array(str.utf8)
        var i = 0
        var lat = 0
        var lng = 0
        var out: [[Double]] = []
        func next() -> Int? {
            var shift = 0
            var result = 0
            var b: Int
            repeat {
                guard i < bytes.count else { return nil }
                b = Int(bytes[i]) - 63
                i += 1
                result |= (b & 0x1F) << shift
                shift += 5
            } while b >= 0x20
            return (result & 1) != 0 ? ~(result >> 1) : result >> 1
        }
        while i < bytes.count {
            guard let dLat = next(), let dLng = next() else { break }
            lat += dLat
            lng += dLng
            out.append([Double(lng) / factor, Double(lat) / factor])
        }
        return out
    }
}

public enum Routing {
    public static let valhallaURL = "https://valhalla1.openstreetmap.de/route"
    public static let osrmURL = "https://router.project-osrm.org/route/v1/driving"
    /// The FOSSGIS Valhalla demo refuses auto routes whose path exceeds 1 500 km; past this straight line it is not asked.
    public static let valhallaSkipAboveM = 1_400_000.0
    public static let longTripNote = "Long trip: routed by OSRM (the Valhalla demo stops at 1,500 km)"
    public static let fallbackNote = "Using backup routing (OSRM)"

    static func cumulative(_ coords: [[Double]]) -> [Double] {
        var cum: [Double] = coords.isEmpty ? [] : [0]
        for i in coords.indices.dropFirst() {
            cum.append(cum[i - 1] + Geo.haversine(LngLat(lng: coords[i - 1][0], lat: coords[i - 1][1]), LngLat(lng: coords[i][0], lat: coords[i][1])))
        }
        return cum
    }

    struct ValhallaResponse: Decodable {
        struct Maneuver: Decodable {
            let time: Double
            let length: Double
            let beginShapeIndex: Int
            let endShapeIndex: Int
            let instruction: String
            let streetNames: [String]?
        }
        struct Summary: Decodable { let length: Double; let time: Double }
        struct Leg: Decodable { let shape: String; let maneuvers: [Maneuver]; let summary: Summary }
        struct Trip: Decodable { let legs: [Leg]; let summary: Summary }
        struct Alternate: Decodable { let trip: Trip }
        let trip: Trip
        let alternates: [Alternate]?
    }

    /// ETA at a vertex = time of the preceding maneuvers + this maneuver's time × its distance fraction (constant speed
    /// within a maneuver).
    static func fromValhalla(_ trip: ValhallaResponse.Trip) -> RouteResult {
        let leg = trip.legs[0]
        let coords = Polyline.decode(leg.shape, precision: 6)
        let cum = cumulative(coords)
        var offset = [Double](repeating: 0, count: coords.count)
        var t = 0.0
        for m in leg.maneuvers {
            let b = min(m.beginShapeIndex, coords.count - 1)
            let e = min(m.endShapeIndex, coords.count - 1)
            let d0 = cum[b]
            let d1 = cum[e]
            if b <= e {
                for i in b...e { offset[i] = t + m.time * (d1 > d0 ? (cum[i] - d0) / (d1 - d0) : 0) }
            }
            t += m.time
        }
        let prefix = #/^(Keep (left|right) to stay on|Continue on|Take the|Merge onto)\s*/#.ignoresCase()
        var seen: [String] = []
        for m in leg.maneuvers where m.length > 20 {
            var s = m.instruction
            s = s.replacing(prefix, with: "", maxReplacements: 1)
            if s.hasSuffix(".") { s.removeLast() }
            if !seen.contains(s) { seen.append(s) }
        }
        let summary = seen.prefix(3).joined(separator: " · ")
        // Consecutive manoeuvres on the same road are one span.
        var roads: [RoadSpan] = []
        for m in leg.maneuvers {
            guard let name = RouteResult.roadName(m.streetNames ?? []), m.endShapeIndex > m.beginShapeIndex else { continue }
            let e = min(m.endShapeIndex, coords.count - 1)
            if let k = roads.indices.last, roads[k].name == name {
                roads[k].last = e
            } else {
                roads.append(RoadSpan(name: name, first: min(m.beginShapeIndex, coords.count - 1), last: e))
            }
        }
        return RouteResult(engine: .valhalla, coords: coords, cumM: cum, offsetS: offset, distanceM: trip.summary.length * 1000,
                           durationS: trip.summary.time, summary: summary.isEmpty ? "Local roads" : summary, roads: roads)
    }

    static func valhalla(_ from: LngLat, _ to: LngLat, alternates: Int = 2, http: HTTP) async throws -> [RouteResult] {
        let body: [String: Any] = [
            "locations": [["lat": from.lat, "lon": from.lng], ["lat": to.lat, "lon": to.lng]],
            "costing": "auto", "alternates": alternates, "units": "kilometers",
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        let j = try await http.json(ValhallaResponse.self, from: URL.make(valhallaURL, [("json", json)]), timeout: 30, snakeCase: true)
        return [fromValhalla(j.trip)] + (j.alternates ?? []).map { fromValhalla($0.trip) }
    }

    struct OsrmResponse: Decodable {
        struct Route: Decodable {
            struct Geometry: Decodable { let coordinates: [[Double]] }
            struct Leg: Decodable {
                struct Annotation: Decodable { let duration: [Double] }
                let annotation: Annotation
            }
            let distance: Double
            let duration: Double
            let geometry: Geometry
            let legs: [Leg]
        }
        let code: String
        let routes: [Route]?
    }

    /// OSRM gives per-segment durations, so ETAs are exact per vertex.
    static func fromOsrm(_ r: OsrmResponse.Route) -> RouteResult {
        let coords = r.geometry.coordinates
        var offset: [Double] = [0]
        for d in r.legs.first?.annotation.duration ?? [] { offset.append(offset.last! + d) }
        while offset.count < coords.count { offset.append(offset.last!) }
        return RouteResult(engine: .osrm, coords: coords, cumM: cumulative(coords), offsetS: Array(offset.prefix(coords.count)),
                           distanceM: r.distance, durationS: r.duration, summary: "OSRM fastest route")
    }

    static func osrm(_ from: LngLat, _ to: LngLat, http: HTTP) async throws -> [RouteResult] {
        let url = URL(string: "\(osrmURL)/\(from.lng),\(from.lat);\(to.lng),\(to.lat)?overview=full&geometries=geojson&annotations=duration&alternatives=true")!
        let j = try await http.json(OsrmResponse.self, from: url, timeout: 30)
        guard j.code == "Ok", let routes = j.routes, !routes.isEmpty else { throw RoutingError.noRoute(j.code) }
        return routes.map(fromOsrm)
    }

    public enum RoutingError: LocalizedError {
        case noRoute(String)
        public var errorDescription: String? {
            switch self { case .noRoute(let c): "No route found (\(c))" }
        }
    }

    private static let gate = RequestGate(interval: 1.1)

    /// Valhalla first; OSRM when it fails or the trip is too long for the demo server.
    public static func route(_ from: LngLat, _ to: LngLat, http: HTTP = .shared) async throws -> RouteSet {
        await gate.wait()
        if Geo.haversine(from, to) > valhallaSkipAboveM {
            return RouteSet(routes: try await osrm(from, to, http: http), engine: .osrm, fallbackReason: longTripNote)
        }
        do {
            return RouteSet(routes: try await valhalla(from, to, http: http), engine: .valhalla, fallbackReason: nil)
        } catch {
            if error is CancellationError { throw error }
            return RouteSet(routes: try await osrm(from, to, http: http), engine: .osrm, fallbackReason: fallbackNote)
        }
    }
}

/// At most one request per `interval` seconds (the demo routers' fair-use rule).
actor RequestGate {
    private let interval: TimeInterval
    private var last = Date.distantPast
    init(interval: TimeInterval) {
        self.interval = interval
    }
    func wait() async {
        let gap = Date().timeIntervalSince(last)
        if gap < interval { try? await Task.sleep(for: .seconds(interval - gap)) }
        last = Date()
    }
}

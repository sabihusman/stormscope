import Foundation

// Ports of src/api/rwis.ts and src/lib/roadIce.ts. A pavement sensor can confirm ice only close to the route (5 km) and
// close to the time you will be there (90 min), with a reading under an hour old. Outside that the forecast can only
// say "possible ice", and a sensor with no reading is "unknown" — never "no ice".

public enum PavementState: String, Sendable { case ice, watch, wet, dry, unknown }

public struct PavementObs: Sendable, Hashable {
    public var time: Date
    public var airF: Double?
    public var sensors: [(tempF: Double?, condition: String?)]

    public static func == (a: Self, b: Self) -> Bool {
        a.time == b.time && a.airF == b.airF && a.sensors.map(\.tempF) == b.sensors.map(\.tempF) && a.sensors.map(\.condition) == b.sensors.map(\.condition)
    }
    public func hash(into h: inout Hasher) { h.combine(time) }
}

public struct RwisStation: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var network: String
    public var lngLat: LngLat
    /// Latest observation, newest last.
    public var obs: [PavementObs]
}

public enum RWIS {
    public static let currents = "https://mesonet.agron.iastate.edu/api/1/currents.json"
    public static let sourceURL = URL(string: "https://mesonet.agron.iastate.edu/RWIS/")!
    public static let stationRadiusM = 5000.0
    public static let obsWindow: TimeInterval = 90 * 60
    public static let stale: TimeInterval = 60 * 60

    /// A DOT surface-status string (the SCAN/ScanWeb vocabulary) → a coarse state. "Ice/Snow Watch" is possible ice
    /// only; warnings, frost and ice/snow statuses confirm; chemical wet is treated, not frozen; blank is unknown.
    public static func state(_ condition: String?) -> PavementState {
        guard let c = condition?.lowercased().trimmingCharacters(in: .whitespaces), !c.isEmpty else { return .unknown }
        func has(_ p: String) -> Bool { c.range(of: p, options: .regularExpression) != nil }
        if has("watch") { return .watch }
        if has(#"warning|frost|slush|\bice\b|\bicy\b|\bsnow\b|snowy"#) { return .ice }
        if has("wet|moist|damp|chemical|dew|absorption") { return .wet }
        if has("dry") { return .dry }
        return .unknown
    }

    /// The station's worst sensor: ice > watch > wet > dry > unknown.
    public static func worstSensor(_ o: PavementObs) -> (state: PavementState, tempF: Double?, condition: String?) {
        let rank: [PavementState: Int] = [.ice: 4, .watch: 3, .wet: 2, .dry: 1, .unknown: 0]
        var best: (state: PavementState, tempF: Double?, condition: String?) = (.unknown, nil, nil)
        for s in o.sensors {
            let st = state(s.condition)
            if rank[st]! > rank[best.state]! || (rank[st] == rank[best.state] && best.tempF == nil && s.tempF != nil) { best = (st, s.tempF, s.condition) }
        }
        if best.tempF == nil { best.tempF = o.sensors.first { $0.tempF != nil }?.tempF }
        return best
    }

    /// Feed placeholders ("NA", "N/A", blank) read as "no reading".
    public static func condText(_ c: String?) -> String {
        guard let c, c.range(of: #"^\s*(n/?a|null|none|-+)?\s*$"#, options: [.regularExpression, .caseInsensitive]) == nil else { return "no reading" }
        return c
    }

    private struct Currents: Decodable {
        struct Row: Decodable {
            let station: String
            let name: String
            let utcValid: String
            let tmpf: Double?
            let lon: Double?
            let lat: Double?
            let scond0: String?
            let scond1: String?
            let scond2: String?
            let scond3: String?
            let tsf0: Double?
            let tsf1: Double?
            let tsf2: Double?
            let tsf3: Double?
        }
        let data: [Row]?
    }

    /// The latest observation of every RWIS station in the given states' networks. A state without sensors answers with
    /// an empty list; a request that fails is reported in `failed`, never as "no sensors".
    public static func current(states: [String], http: HTTP = .shared) async -> (stations: [RwisStation], failed: [String]) {
        await withTaskGroup(of: (String, [RwisStation]?).self) { group in
            for st in states {
                group.addTask {
                    let net = "\(st)_RWIS"
                    guard let j = try? await http.json(Currents.self, from: URL(string: "\(currents)?network=\(net)")!, timeout: 25, snakeCase: true) else { return (st, nil) }
                    return (st, (j.data ?? []).compactMap { station($0, network: net) })
                }
            }
            var all: [RwisStation] = []
            var failed: [String] = []
            for await (st, part) in group {
                if let part { all += part } else { failed.append(st) }
            }
            return (all, failed.sorted())
        }
    }

    /// One row of IEM's currents feed as a station with its latest observation (nil without a position or time).
    private static func station(_ r: Currents.Row, network: String) -> RwisStation? {
        guard let lon = r.lon, let lat = r.lat, let t = isoDate(r.utcValid) else { return nil }
        let pairs = [(r.tsf0, r.scond0), (r.tsf1, r.scond1), (r.tsf2, r.scond2), (r.tsf3, r.scond3)]
        let sensors = pairs.map { (tempF: $0.0, condition: $0.1) }
        return RwisStation(id: r.station, name: r.name, network: network, lngLat: LngLat(lng: lon, lat: lat),
                           obs: [PavementObs(time: t, airF: r.tmpf, sensors: sensors)])
    }
}

public struct RoadSample: Sendable, Hashable {
    public enum Status: Int, Sendable { case unknown = 0, noIceObserved, iceWatch, icyConfirmed }
    public struct Station: Sendable, Hashable {
        public var id: String
        public var name: String
        public var distM: Double
        public var obsTime: Date
        public var pavementF: Double?
        public var condition: String?
        public var state: PavementState
    }
    public var idx: Int
    public var status: Status
    public var station: Station?
}

public struct StationChip: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var lngLat: LngLat
    public var distToRouteM: Double
    public var obsTime: Date?
    public var ageMin: Int?
    public var stale: Bool
    public var pavementF: Double?
    public var condition: String?
    public var state: PavementState
    /// It confirms ice at an ETA on this trip.
    public var confirmsIce: Bool
    /// It reported an Ice/Snow Watch at an ETA on this trip (possible ice, not confirmed).
    public var watchOnTrip: Bool
}

public struct RoadReport: Sendable, Hashable {
    public var samples: [RoadSample]
    public var stations: [StationChip]
    public var evaluatedAt: Date
    /// Set when sensors could not be read for the whole route (e.g. outside the US).
    public var note: String?
    /// States whose sensors could not be read: nothing is known about them.
    public var failed: [String] = []
}

public enum RoadIce {
    public static func evaluate(_ samples: [JourneySample], _ stations: [RwisStation], now: Date) -> RoadReport {
        let near = stations.compactMap { st -> RwisStation? in
            let d = samples.map { Geo.haversine($0.lngLat, st.lngLat) }.min() ?? .infinity
            return d <= RWIS.stationRadiusM ? st : nil
        }
        var out: [RoadSample] = []
        for s in samples {
            var best = RoadSample(idx: s.idx, status: .unknown)
            for st in near {
                let d = Geo.haversine(s.lngLat, st.lngLat)
                guard d <= RWIS.stationRadiusM, let o = st.obs.last else { continue }
                let inWindow = abs(o.time.timeIntervalSince(s.eta)) <= RWIS.obsWindow
                let stale = now.timeIntervalSince(o.time) > RWIS.stale
                let w = RWIS.worstSensor(o)
                guard inWindow && !stale else { continue }
                let status: RoadSample.Status = switch w.state {
                case .ice: .icyConfirmed
                case .watch: .iceWatch
                case .wet, .dry: .noIceObserved
                case .unknown: .unknown
                }
                if status.rawValue > best.status.rawValue {
                    best = RoadSample(idx: s.idx, status: status, station: .init(id: st.id, name: st.name, distM: d.rounded(), obsTime: o.time,
                                                                                pavementF: w.tempF, condition: w.condition, state: w.state))
                }
                if status == .icyConfirmed { break }
            }
            out.append(best)
        }
        var chips: [StationChip] = []
        for st in near {
            let nearest = samples.min { Geo.haversine($0.lngLat, st.lngLat) < Geo.haversine($1.lngLat, st.lngLat) }!
            let dist = Geo.haversine(nearest.lngLat, st.lngLat)
            let o = st.obs.last
            let w = o.map(RWIS.worstSensor) ?? (.unknown, nil, nil)
            chips.append(StationChip(
                id: st.id, name: st.name, lngLat: st.lngLat, distToRouteM: dist.rounded(), obsTime: o?.time,
                ageMin: o.map { Int((now.timeIntervalSince($0.time) / 60).rounded()) },
                stale: o.map { now.timeIntervalSince($0.time) > RWIS.stale } ?? true, pavementF: w.tempF, condition: w.condition,
                state: o == nil ? .unknown : w.state,
                confirmsIce: out.contains { $0.status == .icyConfirmed && $0.station?.id == st.id },
                watchOnTrip: out.contains { $0.status == .iceWatch && $0.station?.id == st.id }
            ))
        }
        return RoadReport(samples: out, stations: chips.sorted { $0.distToRouteM < $1.distToRouteM }, evaluatedAt: .now)
    }

    /// The forecast condition merged with the road report, for the strip and the route colours.
    public static func effective(_ s: JourneySample, _ road: RoadSample?, units: Units) -> Condition {
        let stn = road?.station.map { $0.name.replacingOccurrences(of: #"\s*\(.*\)$"#, with: "", options: .regularExpression) } ?? ""
        let pav = road?.station?.pavementF.map { f in ", pavement \(units == .imperial ? "\(Int(f.rounded())) °F" : "\(Int(((f - 32) * 5 / 9).rounded())) °C")" } ?? ""
        if road?.status == .icyConfirmed, road?.station != nil {
            return Condition(code: "ice", label: "Icy — RWIS confirmed (\(stn)\(pav))", severity: .severe)
        }
        // An Ice/Snow Watch is moisture at or below freezing, not a frozen film: possible ice, whatever the forecast says.
        if road?.status == .iceWatch, let st = road?.station {
            return Condition(code: "ice", label: "Possible ice — \(stn) reports \(RWIS.condText(st.condition ?? "Ice Watch"))\(pav)", severity: .severe)
        }
        if s.condition.code == "ice" {
            if road?.status == .noIceObserved, let st = road?.station {
                return Condition(code: "ice", label: "Possible ice (forecast) — \(stn) reports \(RWIS.condText(st.condition ?? "no ice"))", severity: .severe)
            }
            return Condition(code: "ice", label: "Possible ice (forecast)", severity: .severe)
        }
        return s.condition
    }
}

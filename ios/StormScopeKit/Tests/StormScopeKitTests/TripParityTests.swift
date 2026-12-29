import Foundation
import Testing
@testable import StormScopeKit

/// The trip ports against the web code (src/lib/polyline.ts, src/api/routing.ts fromValhalla, src/lib/journey.ts,
/// src/lib/hazardEngine.ts, src/api/rwis.ts, src/lib/roadIce.ts) run in Node on the same inputs.
@Suite struct TripParityTests {
    static let t = Date(timeIntervalSince1970: 1_797_854_400) // 2026-12-21T12:00:00Z

    @Test func polylineDecodesGoogleExample() {
        #expect(Polyline.decode("_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision: 5) == [[-120.2, 38.5], [-120.95, 40.7], [-126.453, 43.252]])
    }

    @Test func valhallaEtasMatchWeb() throws {
        let shape = "__ajnA~n{oqD_pR_ibE_pR_ibE~`f@_ibE_pR_ibE_pR_ibE~`f@_ibE_pR_ibE_pR_ibE~`f@_ibE_pR_ibE"
        let json = #"""
        {"legs":[{"shape":"\#(shape)","maneuvers":[
          {"time":120,"length":2.5,"begin_shape_index":0,"end_shape_index":3,"instruction":"Take the I-235 East."},
          {"time":600,"length":40,"begin_shape_index":3,"end_shape_index":8,"instruction":"Merge onto I-80 East."},
          {"time":90,"length":30,"begin_shape_index":8,"end_shape_index":10,"instruction":"Continue on I-80 East."}],
          "summary":{"length":85,"time":810}}],"summary":{"length":85,"time":810}}
        """#
        let trip = try JSONDecoder.api(snakeCase: true).decode(Routing.ValhallaResponse.Trip.self, from: Data(json.utf8))
        let r = Routing.fromValhalla(trip)
        let cum = [0, 8388.527, 16775.776, 25381.935, 33770.461, 42157.711, 50763.869, 59152.396, 67539.645, 76145.804, 84534.331]
        let off = [0, 39.659, 79.312, 120, 239.3878, 358.7574, 481.2426, 600.6304, 720, 765.5763, 810]
        #expect(r.cumM.count == 11)
        for i in 0..<11 {
            #expect(abs(r.cumM[i] - cum[i]) < 0.001, "cum \(i)")
            #expect(abs(r.offsetS[i] - off[i]) < 0.0001, "offset \(i)")
        }
        #expect(r.summary == "I-80 East")
        #expect(r.distanceM == 85000 && r.durationS == 810)
    }

    static func route(_ n: Int, _ dt: Double) -> RouteResult {
        RouteResult(engine: .valhalla, coords: (0..<n).map { [Double($0) * 0.001, 0] }, cumM: [], offsetS: (0..<n).map { Double($0) * dt },
                    distanceM: 0, durationS: Double(n - 1) * dt, summary: "")
    }

    @Test func samplingMatchesWeb() {
        let s8 = [0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 65, 70, 75, 80, 85, 90, 95, 100, 105, 110, 115, 120, 125, 130, 135, 140, 145, 150, 155, 160, 165, 170, 175, 180, 185, 190, 195, 200, 205, 210, 215, 220, 225, 230, 235, 240, 245, 250, 255, 260, 265, 270, 275, 280, 285, 290, 295, 300, 305, 310, 315, 320, 325, 330, 335, 340, 345, 350, 355, 360, 375, 390, 405, 420, 435, 450, 465, 480]
        #expect(Journey.sample(Self.route(481, 60)) == s8)
        let s30 = [0, 3, 6, 9, 12, 15, 18, 21, 24, 27, 30, 33, 36, 39, 42, 48, 51, 54, 57, 60, 63, 66, 69, 72, 75, 78, 81, 84, 87, 90, 96, 99, 102, 105, 108, 111, 114, 117, 120, 123, 126, 129, 132, 135, 138, 144, 147, 150, 153, 156, 159, 162, 165, 168, 171, 174, 177, 180, 188, 196, 212, 220, 228, 236, 244, 252, 260, 268, 276, 284, 292, 300, 308, 316, 324, 340, 348, 356, 364, 372, 380, 388, 396, 404, 412, 420, 428, 436, 444, 452, 468, 476, 484, 492, 500, 508, 516, 524, 532, 540, 548, 556, 564, 572, 580, 596, 604, 612, 620, 628, 636, 644, 652, 660, 668, 676, 684, 692, 700, 716]
        #expect(Journey.sample(Self.route(901, 120)) == s30)
        #expect(Journey.isCapped(Self.route(901, 120)))
    }

    @Test func classifierMatchesWeb() {
        let cases: [(Int?, Double?, Double?, Double?, Double?, Double?, String, String, Int)] = [
            (95, 0, 0, 10, 10, 9000, "storm", "Thunderstorm", 3), (66, 0, 0, -2, 0, 9000, "ice", "Freezing rain — possible ice", 3),
            (3, 0.5, 0, 0.5, 0, 9000, "ice", "Precipitation near freezing — possible ice", 3), (3, 0, 3.5, -5, 0, 9000, "heavy-snow", "Heavy snow", 3),
            (3, 12, 0, 15, 0, 9000, "heavy-rain", "Very heavy rain", 3), (3, 0, 0, 15, 75, 9000, "wind", "Damaging gusts", 2),
            (45, 0, 0, 15, 0, 800, "fog", "Low visibility", 2), (73, 0, 0.2, -3, 0, 9000, "snow", "Snow", 2),
            (61, 5, 0, 12, 0, 9000, "heavy-rain", "Heavy rain", 2), (3, 0, 0, 12, 55, 9000, "wind", "Gusty", 1),
            (61, 0.3, 0, 12, 0, 9000, "rain", "Rain", 1), (45, 0, 0, 12, 0, 5000, "fog", "Fog", 1),
            (0, 0, 0, nil, nil, nil, "clear", "Fair", 0), 
            // No forecast at all is not fair weather (it was, until 29 Dec 2026).
            (nil, nil, nil, nil, nil, nil, "unknown", "No forecast", 1), (nil, 0, nil, 5, nil, nil, "clear", "Fair", 0),
        ]
        for c in cases {
            let r = Journey.classify(code: c.0, precipMmH: c.1, snowCmH: c.2, tempC: c.3, gustKmh: c.4, visM: c.5)
            #expect(r.code == c.6 && r.label == c.7 && r.severity.rawValue == c.8, "\(c)")
        }
    }

    static var samples: [JourneySample] {
        (0..<21).map { k in
            JourneySample(idx: k, lngLat: LngLat(lng: -94 + Double(k) * 0.1, lat: 41.6), offsetS: Double(k) * 600, eta: t.addingTimeInterval(Double(k) * 600),
                          distM: Double(k) * 8000, minutely: false, isDay: true, condition: Condition(code: "clear", label: "Fair", severity: .clear))
        }
    }

    static func sq(_ w: Double, _ s: Double, _ e: Double, _ n: Double) -> [[Double]] { [[w, s], [e, s], [e, n], [w, n], [w, s]] }

    @Test func hazardsInSpaceAndTimeMatchWeb() {
        let h = { (id: String, tier: Hazard.Tier, event: String, from: Double, to: Double, g: Polygons?) in
            Hazard(id: id, tier: tier, event: event, severity: "Severe", validFrom: Self.t.addingTimeInterval(from), validTo: Self.t.addingTimeInterval(to), geometry: g, source: "test")
        }
        let hazards = [
            h("A", .warning, "Winter Storm Warning", 0, 3600, [[Self.sq(-93.55, 41.5, -93.25, 41.7)]]),
            h("B", .watch, "Tornado Watch 12", 5 * 3600, 9 * 3600, [[Self.sq(-92.6, 41.5, -92.2, 41.7)]]),
            h("C", .advisory, "Dense Fog Advisory", -7200, -3600, [[Self.sq(-93.95, 41.5, -93.75, 41.7)]]),
            h("D", .outlook, "SPC Day 1 Marginal risk", -3600, 86400, [[Self.sq(-92.15, 41.62, -92.05, 41.7)]]),
            h("E", .warning, "Flood Warning", 0, 86400, [[Self.sq(-93.15, 41.4, -92.85, 41.8), Self.sq(-93.12, 41.55, -92.88, 41.65)]]),
            h("F", .warning, "Zone Warning", 0, 0.001, nil),
        ]
        let ok = SourceStatus.ok(count: 6, fetchedAt: Self.t, note: nil)
        let r = HazardEngine.evaluate(Self.samples, hazards, warnings: ok, watches: ok, outlooks: ok)
        #expect(r.hits.map(\.hazard.id) == ["A", "E", "D"])
        #expect(r.hits.map(\.samples) == [[4, 5, 6], [8, 9, 11, 12], [18, 19, 20]])
        #expect(r.hits.map { $0.firstEta.timeIntervalSince(Self.t) } == [2400, 4800, 10800])
        #expect(r.hits.map { $0.lastEta.timeIntervalSince(Self.t) } == [3600, 7200, 12000])
        #expect(r.nearby.map(\.hazard.id) == ["B", "C"])
        #expect(r.nearby.map(\.reason) == [.startsAfterEta, .expiredBeforeEta])
        #expect(r.nearby.map(\.samples) == [[14, 15, 16, 17, 18], [0, 1, 2, 3]])
        #expect(r.unresolved.map(\.id) == ["F"])
        let s = HazardEngine.summarize(r)
        #expect(s.headline == "2 warnings in effect where you'll be — Winter Storm Warning, Flood Warning" && s.tone == .severe)
    }

    @Test func pavementStatesMatchWeb() {
        let input: [String?] = ["Ice Warning", "Snow Watch", "Chemical Wet", "Frost", "Dry", "Trace Moisture", "Other", "", nil, "Snowy", "Black Ice Warning", "Wet"]
        #expect(input.map { RWIS.state($0).rawValue } == ["ice", "watch", "wet", "ice", "dry", "wet", "unknown", "unknown", "unknown", "ice", "ice", "wet"])
        #expect(RWIS.condText("NA") == "no reading" && RWIS.condText(" n/a ") == "no reading" && RWIS.condText("Dry") == "Dry")
    }

    @Test func roadIceMatchesWeb() {
        let st = { (id: String, lng: Double, lat: Double, mins: Double, conds: [String?], temps: [Double?]) in
            RwisStation(id: id, name: "\(id) (I-80)", network: "IA_RWIS", lngLat: LngLat(lng: lng, lat: lat),
                        obs: [PavementObs(time: Self.t.addingTimeInterval(mins * 60), airF: 30, sensors: zip(temps, conds).map { (tempF: $0.0, condition: $0.1) })])
        }
        let stations = [st("S1", -93.7, 41.61, 25, ["Dry", "Ice Warning"], [29, 28]), st("S2", -93.0, 41.62, 0, ["Ice Watch", nil], [31, nil]),
                        st("S3", -92.5, 41.6, -100, ["Wet"], [35]), st("S4", -94.5, 41.6, 0, ["Ice Warning"], [20])]
        let r = RoadIce.evaluate(Self.samples, stations, now: Self.t.addingTimeInterval(600))
        #expect(r.samples.filter { $0.status != .unknown }.map { [$0.idx, $0.status.rawValue] } == [[3, RoadSample.Status.icyConfirmed.rawValue]])
        #expect(r.samples[3].station?.id == "S1")
        #expect(r.stations.map(\.id) == ["S3", "S1", "S2"])
        #expect(r.stations.map(\.distToRouteM) == [0, 1112, 2224])
        #expect(r.stations.map(\.stale) == [true, false, false])
        #expect(r.stations.map(\.state) == [.wet, .ice, .watch])
        #expect(r.stations.map(\.confirmsIce) == [false, true, false])
        #expect(r.stations.map(\.watchOnTrip) == [false, false, false])
        #expect(r.stations.map(\.ageMin) == [110, -15, 10])
        #expect(RoadIce.effective(Self.samples[3], r.samples[3], temps: TempStyle(.fahrenheit)).label == "Icy — RWIS confirmed (S1, pavement 28 °F)")
        #expect(RoadIce.effective(Self.samples[10], r.samples[10], temps: TempStyle(.fahrenheit)).label == "Fair")
        var ice = Self.samples[3]
        ice.condition = Condition(code: "ice", label: "x", severity: .severe)
        #expect(RoadIce.effective(ice, nil, temps: TempStyle(.fahrenheit)).label == "Possible ice (forecast)")
    }
}

import Foundation
import Testing
@testable import StormScopeKit

/// The forecast ports against the web worker (src/workers/geo.worker.ts) run in Node on the same synthetic grid,
/// with Date.now() pinned to 2026-12-21 03:20 UTC. The web stores fields as Float32, hence the tolerances.
@Suite struct ForecastParityTests {
    static let now = Date(timeIntervalSince1970: 1_797_823_200) // 2026-12-21T03:20:00Z
    static let t0 = Date(timeIntervalSince1970: 1_797_822_000 - 3600) // 02:00Z

    static func grid() -> HourlyGrid {
        let spec = Blocks.gridSpec(BlockID(level: .fine, x: -188, y: 83))
        let times = (0..<49).map { t0 + Double($0) * 3600 }
        func field(_ f: (Int, Int) -> Double) -> [[Double]] { spec.points.indices.map { i in times.indices.map { f(i, $0) } } }
        return HourlyGrid(
            spec: spec, times: times,
            precipitation: field { i, h in Double((i * 7 + h * 3) % 11) * 0.25 },
            cloudCover: field { i, h in Double((i * 13 + h * 5) % 101) },
            windSpeed: field { i, h in 2 + Double(i % 5) + Double(h % 3) * 0.5 },
            windDir: field { i, h in Double((i * 37 + h * 11) % 360) },
            elevation: spec.points.indices.map { 250 + Double($0 % 7) * 3 - Double($0 / 7) * 2 }
        )
    }

    @Test func rainfallCellsMatchWeb() {
        let rc = Rainfall.cells(Self.grid(), now: Self.now)
        let h0 = hourKey(Self.t0)
        #expect(rc.firstHour == 499_394)
        #expect(rc.cells[0].ring[0] == [-94.04166666666667, 41.458333333333336])
        let expected: [(Int, Double, Double, Double, Double)] = [(0, 0, 0.75, 29.75, 1), (24, 0, 1.5, 31.25, 1.75), (48, 0, 2.25, 30, 2.5)]
        for (i, a0, a1, a24, r5) in expected {
            let c = rc.cells[i]
            #expect(c.accumulated[h0] == a0)
            #expect(c.accumulated[h0 + 1] == a1)
            #expect(c.accumulated[h0 + 24] == a24)
            #expect(c.rate[h0 + 5] == r5)
        }
    }

    @Test func floodScoreMatchesWeb() async {
        let lines = [Flowline(name: "A", coords: [[-93.95, 41.55], [-93.8, 41.7], [-93.6, 41.75]]),
                     Flowline(name: "B", coords: [[-93.7, 41.95], [-93.65, 41.6]])]
        let r = await FloodModel.compute(Self.grid(), flowlines: lines, horizonHours: 24, n: 24, now: Self.now) { _ in nil }
        // [index, risk, rain, elevation, relElevation, drainage]
        let expected: [(Int, Double, Double, Double, Double, Double)] = [
            (0, 0.45, 29.8, 250, -0.4, 5498), (1, 0.45, 30, 251, 0, 4670), (100, 0.533, 30, 251, 0, 6),
            (287, 0.45, 30.4, 262, 1.1, 10408), (300, 0.45, 30.7, 253, 0, 4772), (575, 0.45, 29.9, 256, 0.4, 10408),
        ]
        for (i, risk, rain, elev, rel, drain) in expected {
            let c = r.cells[i]
            #expect(c.risk == risk, "cell \(i) risk")
            #expect(c.rain == rain, "cell \(i) rain")
            #expect(c.elevation == elev, "cell \(i) elevation")
            #expect(c.relElevation == rel, "cell \(i) rel")
            #expect(c.drainageDistM == drain, "cell \(i) drainage")
        }
        #expect(abs(r.cells.reduce(0) { $0 + $1.risk } - 263.416) < 0.002)
        #expect(r.drainageAvailable && r.flowlineCount == 2)
        #expect(FloodModel.label(0.533) == "elevated" && FloodModel.label(0.1) == "low" && FloodModel.label(0.9) == "severe")
    }

    @Test func nowcastMatchesWeb() {
        let nc = Nowcast.compute(Self.grid(), t0: Self.now)
        #expect(nc.frames.count == 37)
        // frame → [point index: (cloud, rain, u, v)]
        let expected: [Int: [Int: (Double, Double, Double, Double)]] = [
            0: [0: (6.666666507720947, 1, -0.6749610304832458, -2.5798330307006836), 100: (12.5973539352417, 1.2227473258972168, 4.404114246368408, -3.425922155380249),
                300: (16.057971954345703, 1.470699429512024, -0.5784958004951477, 5.809959888458252), 575: (24.66666603088379, 1.5833333730697632, 0.9194982051849365, -5.5915679931640625)],
            6: [0: (11.484781265258789, 1.581337571144104, -1.154815435409546, -2.4036457538604736), 100: (35.92627716064453, 1.7871403694152832, 4.020888805389404, -3.868542194366455),
                300: (29.54046058654785, 1.5168730020523071, 0.5407254099845886, 5.813596725463867), 575: (29.66666603088379, 0.5, -0.1643170416355133, -5.664283752441406)],
            36: [0: (14.918214797973633, 1.1538403034210205, -2.631326198577881, -0.4327050447463989), 100: (50.20579528808594, 1.162570834159851, -2.750225782394409, -4.854835033416748),
                 300: (39.48405838012695, 1.5804977416992188, 5.072367191314697, 2.891605854034424), 575: (54.66666793823242, 1.5, -4.734158039093018, -3.1142990589141846)],
        ]
        let close = { (a: Double, b: Double) in abs(a - b) <= 1e-4 * max(1, abs(b)) }
        for (k, pts) in expected {
            for (i, e) in pts {
                let f = nc.frames[k]
                #expect(close(f.cloud[i], e.0), "frame \(k) point \(i) cloud \(f.cloud[i]) vs \(e.0)")
                #expect(close(f.rain[i], e.1), "frame \(k) point \(i) rain")
                #expect(close(f.u[i], e.2), "frame \(k) point \(i) u")
                #expect(close(f.v[i], e.3), "frame \(k) point \(i) v")
            }
        }
    }

    @Test func terrariumDecodes() {
        // (R × 256 + G + B / 256) − 32768: 128/0/0 is sea level, 129/4/128 is 260.5 m.
        #expect(Terrain.decode(128, 0, 0) == 0)
        #expect(Terrain.decode(129, 4, 128) == 260.5)
    }

    @Test func pointToSegmentDistance() {
        // Along a meridian (a great circle): a point on the segment is 0 m from it; one beyond its end measures to the
        // endpoint. (Not along a parallel: the geodesic between two points on one latitude bows poleward.)
        let a = LngLat(lng: -93.6, lat: 41.5)
        let b = LngLat(lng: -93.6, lat: 41.7)
        #expect(Geo.distanceToSegment(LngLat(lng: -93.6, lat: 41.6), a, b) < 0.01)
        #expect(abs(Geo.distanceToSegment(LngLat(lng: -93.6, lat: 41.8), a, b) - Geo.haversine(LngLat(lng: -93.6, lat: 41.8), b)) < 0.01)
        #expect(abs(Geo.distanceToSegment(LngLat(lng: -93.5, lat: 41.6), a, b) - Geo.haversine(LngLat(lng: -93.5, lat: 41.6), LngLat(lng: -93.6, lat: 41.6))) < 5)
    }
}

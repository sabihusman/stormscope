import Foundation
import Testing
@testable import StormScopeKit

/// The Rivers page's gauge rules (ports of classifyRisk, oneFlow and splitGauges in the web app).
struct RiversTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func gauge(category: String = "not_defined", stageAgo: TimeInterval? = 600, flowRatio: Double? = nil, lid: String? = nil) -> RiverGauge {
        var g = RiverGauge(id: lid ?? "USGS-1", name: "Test", lngLat: LngLat(lng: -93.6, lat: 41.6), lid: lid, usgsId: "USGS-1",
                           stage: stageAgo.map { RiverGauge.Reading(value: 3, unit: "ft", time: now.addingTimeInterval(-$0)) },
                           flow: nil, floodCategory: category, sources: ["USGS"])
        g.flowRatio = flowRatio
        return g
    }

    @Test func flowRatioSetsRiskForUsgsOnlySites() {
        for (ratio, risk) in [(0.8, RiverGauge.Risk.normal), (1.75, .elevated), (2.9, .elevated), (3, .high), (9, .high)] {
            var g = gauge(flowRatio: ratio)
            NWPS.classify(&g, now: now)
            #expect(g.risk == risk, "ratio \(ratio)")
        }
        var none = gauge()
        NWPS.classify(&none, now: now)
        #expect(none.risk == .unknown)
    }

    @Test func noaaCategoryWinsOverFlowRatio() {
        var g = gauge(category: "minor", flowRatio: 0.5, lid: "DESI4")
        NWPS.classify(&g, now: now)
        #expect(g.risk == .flooding)
    }

    @Test func staleNormalReadingIsUnknown() {
        var g = gauge(stageAgo: 13 * 3600, flowRatio: 1)
        NWPS.classify(&g, now: now)
        #expect(g.risk == .unknown)
    }

    @Test func newerFlowWins() {
        let a = RiverGauge.Reading(value: 1, unit: "ft^3/s", time: now, source: "USGS")
        let b = RiverGauge.Reading(value: 2, unit: "ft^3/s", time: now.addingTimeInterval(60), source: "NOAA NWPS")
        #expect(Rivers.newer(a, b)?.source == "NOAA NWPS")
        #expect(Rivers.newer(b, a)?.source == "NOAA NWPS")
        #expect(Rivers.newer(nil, a)?.source == "USGS")
        #expect(Rivers.newer(a, nil)?.source == "USGS")
    }

    @Test func splitsCurrentFromStaleAndOutOfService() {
        let current = gauge(stageAgo: 3600)
        let old = gauge(stageAgo: 25 * 3600)
        let oos = gauge(category: "out_of_service", stageAgo: 60)
        let none = gauge(stageAgo: nil)
        let (c, s) = Rivers.split([current, old, oos, none], now: now)
        #expect(c.count == 1)
        #expect(s.count == 3)
    }

    @Test func savedDataRoundTrips() throws {
        var g = gauge(flowRatio: 2, lid: "DESI4")
        g.categories = .init(action: 19, minor: 23, moderate: 26, major: 30, unit: "ft")
        let list = Rivers.FullList(gauges: [g], source: "USGS Water Data + NOAA NWPS")
        let back = try JSONDecoder().decode(Rivers.FullList.self, from: JSONEncoder().encode(list))
        #expect(back.gauges == list.gauges)
        #expect(back.source == list.source)
    }
}

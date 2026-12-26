import Foundation
import Testing
@testable import StormScopeKit

/// Hits the real public services to check the decoders. Run with STORMSCOPE_LIVE=1 swift test.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORMSCOPE_LIVE"] == "1"))
struct LiveTests {
    @Test func placeForecastDecodes() async throws {
        let f = try await OpenMeteo.placeForecast(desMoines)
        #expect(f.timezone == "America/Chicago")
        #expect(f.hourly.count >= 47)
        #expect(f.daily.count == 7)
        #expect(f.current.tempC != nil)
        print("LIVE forecast", f.current.tempC ?? .nan, WMO.describe(f.current.code).label, f.daily.first?.date ?? "")
    }

    @Test func alertsDecode() async throws {
        let a = try await NWS.activeAlerts(desMoines)
        #expect(a.coverage == .us)
        let abroad = try await NWS.activeAlerts(LngLat(lng: 2.35, lat: 48.85))
        #expect(abroad.coverage == .outsideUS)
        print("LIVE alerts", a.alerts.map(\.event))
    }

    @Test func observationDecodes() async throws {
        let o = try await NWS.nearestObservation(desMoines)
        #expect(o.provider == .weatherGov)
        print("LIVE obs", o.stationId, o.name, o.tempC ?? .nan, o.observedAt)
    }

    @Test func geocodeWorks() async throws {
        let r = try await Geocode.search("Des Moines")
        #expect(r.first?.name == "Des Moines")
        let rev = await Geocode.reverse(desMoines)
        #expect(rev?.contains("Des Moines") == true)
        print("LIVE geocode", r.prefix(3).map { "\($0.name) — \($0.detail)" }, rev ?? "nil")
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORMSCOPE_LIVE"] == "1"))
struct LiveImageryTests {
    @Test func radarFramesDecode() async throws {
        let r = try await RainViewer.frames()
        #expect(r.frames.count >= 6)
        print("LIVE radar", r.frames.count, r.frames.last!.time)
    }

    @Test func satelliteFramesDecode() async throws {
        let s = try await GIBS.frames(GIBS.layer(.east, .geocolor))
        #expect(s.times.count >= 12)
        print("LIVE sat", s.times.count, s.times.first!, s.times.last!)
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORMSCOPE_LIVE"] == "1"))
struct LivePhase4Tests {
    @Test func blockGridDecodes() async throws {
        let g = try await OpenMeteo.hourlyGrid(Blocks.gridSpec(Blocks.block(at: desMoines, level: .fine)))
        #expect(g.precipitation.count == 49 && g.times.count >= 49)
        print("LIVE grid", g.times.count, "hours, elevation[0]", g.elevation[0])
    }

    @Test func flowlinesDecode() async throws {
        let r = try await NHD.flowlines(Blocks.bbox(Blocks.block(at: desMoines, level: .fine)))
        #expect(r.lines.count > 50)
        print("LIVE nhd", r.lines.count, "lines, truncated", r.truncated, r.lines.compactMap(\.name).prefix(3))
    }

    @Test func terrainElevation() async throws {
        let e = try #require(await Terrain.shared.elevation(desMoines, z: 11))
        #expect(e > 200 && e < 350)
        print("LIVE terrain", e)
    }

    @Test func gaugesDecode() async throws {
        let gs = try await NWPS.gauges(near: desMoines)
        #expect(gs.count == NWPS.nearest)
        let d = try await NWPS.withDetail(gs[0])
        print("LIVE gauges", gs.prefix(3).map { "\($0.lid ?? "") \($0.floodCategory) \($0.risk)" }, "detail", d.usgsId ?? "-", d.categories?.minor ?? -1)
    }

    @Test func monitorsDecode() async throws {
        let s = try await Monitors.sites(in: Geo.bboxAround(desMoines, radius: 40_000))
        #expect(!s.isEmpty)
        print("LIVE monitors", s.map { "\($0.name) \(Monitors.worstFresh($0)?.aqi ?? -1)" })
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORMSCOPE_LIVE"] == "1"), .serialized)
struct LiveTripTests {
    @Test func tripPipeline() async throws {
        let set = try await Routing.route(desMoines, chicago)
        let r = try #require(set.routes.first)
        #expect(r.coords.count > 100 && r.offsetS.last! > 3600 * 4)
        print("LIVE route", set.engine, set.routes.count, "routes", Int(r.distanceM / 1000), "km", Int(r.durationS / 60), "min", r.summary, set.fallbackReason ?? "")
        let w = try await Journey.weather(r, departure: .now)
        #expect(w.samples.count == Journey.sample(r).count)
        #expect(w.samples.contains { $0.minutely })
        print("LIVE weather", w.samples.count, "stops; first", w.samples[0].tempC ?? .nan, "°C", w.samples[0].condition.label, "; worst", w.worst.label)
        let h = await HazardSources.report(route: r, samples: w.samples)
        print("LIVE hazards", HazardEngine.summarize(h).headline, "| hits", h.hits.map(\.hazard.event), "| nearby", h.nearby.count, "| sources", h.warnings, h.watches, h.outlooks)
        let states = HazardSources.states(for: HazardSources.bbox(r.coords, pad: 0.1))
        let (stations, failed) = await RWIS.current(states: states)
        #expect(failed.isEmpty)
        let road = RoadIce.evaluate(w.samples, stations, now: .now)
        print("LIVE rwis", states, stations.count, "stations;", road.stations.count, "near route;", road.stations.prefix(3).map { "\($0.name) \($0.state) \($0.ageMin ?? -1) min" })
        #expect(!stations.isEmpty)
        let st = TripStory.stretches(w.samples, conditions: w.samples.map { RoadIce.effective($0, nil, temps: TempStyle(.fahrenheit)) })
        print("LIVE story", TripStory.headline(st) ?? "-", st.map(\.title), "via", r.via ?? "-")
        let o = try await Journey.compare(r, departures: Departures.candidates(now: .now, chosen: nil), hazards: h, units: .imperial)
        for x in o { print("LIVE leave", x.departure.formatted(), TripStory.headline(x.stretches) ?? "-", x.alerts.map(\.event), x.stretches.map(\.name)) }
        print("LIVE advice", Departures.advice(o, chosen: .now) { $0.formatted(.dateTime.weekday().hour()) } ?? "-")
        #expect(o.count >= 5 && o.allSatisfy { !$0.stretches.isEmpty })
        #expect(await Geocode.nearestTown(LngLat(lng: -92.0, lat: 41.69)) == "Williamsburg")
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORMSCOPE_LIVE"] == "1"))
struct LivePhase6Tests {
    @Test func fullGaugeList() async throws {
        let dsm = LngLat(lng: -93.6091, lat: 41.6005)
        let list = try await Rivers.full(near: dsm)
        let (current, stale) = Rivers.split(list.gauges)
        let usgsOnly = list.gauges.filter { $0.lid == nil }
        print("LIVE rivers", list.source, "·", list.gauges.count, "gauges,", current.count, "current,", stale.count, "stale,", usgsOnly.count, "USGS-only,",
              list.gauges.filter { $0.sources.count == 2 }.count, "merged")
        for g in list.gauges.prefix(6) { print("  ", g.name, g.sources, g.risk, NWPS.describe(g, units: .imperial).joined(separator: " | ")) }
        #expect(!list.gauges.isEmpty)
        #expect(usgsOnly.allSatisfy { $0.name != $0.id } || usgsOnly.isEmpty)
    }
}

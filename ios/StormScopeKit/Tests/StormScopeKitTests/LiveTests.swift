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

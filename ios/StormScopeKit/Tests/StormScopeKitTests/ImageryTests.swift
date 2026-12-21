import Foundation
import Testing
@testable import StormScopeKit

@Suite struct ImageryTests {
    let t0 = Date(timeIntervalSince1970: 1_797_813_000)

    func radar(_ n: Int, nowcast: Int = 0) -> RadarData {
        let past = (0..<n).map { RadarFrame(time: t0 + Double($0) * 600, path: "/v2/radar/\($0)", kind: .past) }
        let nc = (0..<nowcast).map { RadarFrame(time: t0 + Double(n + $0) * 600, path: "/nc/\($0)", kind: .nowcast) }
        return RadarData(host: "https://tilecache.rainviewer.com", generated: t0, frames: past + nc)
    }

    @Test func radarTileTemplateMatchesWeb() {
        let r = radar(1)
        #expect(r.tileTemplate(r.frames[0]) == "https://tilecache.rainviewer.com/v2/radar/0/512/{z}/{x}/{y}/2/1_1.png")
    }

    @Test func liveRadarIsNewestPastFrame() {
        #expect(Playback.radarFrame(radar(13, nowcast: 3), clock: nil) == 12)
    }

    @Test func radarHiddenPastTolerance() {
        let r = radar(13)
        #expect(Playback.radarFrame(r, clock: t0 + 5 * 600 + 120) == 5)
        #expect(Playback.radarFrame(r, clock: t0 + 12 * 600 + 13 * 60) == nil)
    }

    @Test func satelliteFallsBackToNewest() {
        let s = SatFrames(layer: GIBS.layer(.east, .geocolor), times: (0..<18).map { t0 + Double($0) * 600 })
        #expect(Playback.satFrame(s, clock: t0 + 600) == 1)
        #expect(Playback.satFrame(s, clock: t0 + 30 * 3600) == 17)
        #expect(s.tileTemplate(t0) == "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/GOES-East_ABI_GeoColor/default/2026-12-21T00:30:00Z/GoogleMapsCompatible_Level7/{z}/{y}/{x}.png")
    }

    @Test func playbackWrapsAndLabels() {
        let ticks = (0..<3).map { t0 + Double($0) * 600 }
        #expect(Playback.next(ticks, after: ticks[2]) == ticks[0])
        let now = t0 + 3600
        #expect(Playback.label(t0, now: now) == "1 h ago")
        #expect(Playback.label(now + 60, now: now) == "Now")
        #expect(Playback.label(now + 1200, now: now) == "+20 min")
        #expect(Playback.label(now - 7980, now: now) == "2 h 13 min ago")
    }

    @Test func gibsDomainParses() {
        let xml = "<Domains><DimensionDomain><Domain>2026-12-20T20:00:00Z/2026-12-20T20:30:00Z/PT10M,2026-12-20T21:00:00Z</Domain></DimensionDomain></Domains>"
        let t = GIBS.parseDomain(xml)
        #expect(t.count == 5)
        #expect(GIBS.isoSeconds(t.last!) == "2026-12-20T21:00:00Z")
    }

    @Test func satelliteSideByLongitude() {
        #expect(GIBS.satellite(for: -93.6) == .east)
        #expect(GIBS.satellite(for: -122.4) == .west)
    }

    @Test func bearingLabels() {
        #expect(Geo.bearingLabel(from: desMoines, to: chicago) == "E")
        #expect(Geo.bearingLabel(from: desMoines, to: LngLat(lng: -93.5, lat: 41.7)) == "NE")
    }
}

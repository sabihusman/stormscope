import Foundation
import Testing
@testable import StormScopeKit

// Expected values come from running the web app's own src/lib/*.ts on the same inputs.

let desMoines = LngLat(lng: -93.6091, lat: 41.6005)
let chicago = LngLat(lng: -87.6298, lat: 41.8781)

@Suite struct GeoTests {
    @Test func haversineMatchesWeb() {
        #expect(abs(Geo.haversine(desMoines, chicago) - 496_970.9741226021) < 1e-6)
        #expect(abs(Geo.haversine(LngLat(lng: 179.5, lat: 0), LngLat(lng: -179.5, lat: 0)) - 111_195.0802335329) < 1e-6)
    }

    @Test func bearingAndDestinationMatchWeb() {
        #expect(abs(Geo.bearing(desMoines, chicago) - 84.45156963791192) < 1e-9)
        let d = Geo.destination(desMoines, bearing: 45, distance: 100_000)
        #expect(abs(d.lng - -92.75023922098023) < 1e-9)
        #expect(abs(d.lat - 42.23323793147082) < 1e-9)
    }

    @Test func bboxAroundMatchesWeb() {
        let b = Geo.bboxAround(desMoines, radius: 50_000)
        #expect(abs(b.west - -94.21041694842833) < 1e-9)
        #expect(abs(b.east - -93.00778305157166) < 1e-9)
        #expect(abs(b.south - 41.150839818137726) < 1e-9)
        #expect(abs(b.north - 42.05016018186227) < 1e-9)
    }

    @Test func compassPoints() {
        #expect([0, 11, 12, 200, 349, 355].map { compass(Double($0)) } == ["N", "N", "NNE", "SSW", "N", "N"])
    }
}

@Suite struct BlockTests {
    @Test func blockKeysMatchWebScheme() {
        let b = Blocks.block(at: desMoines, level: .fine)
        #expect(b.key == "0/-188/83")
        #expect(Blocks.level(forZoom: 11) == .fine)
        #expect(Blocks.level(forZoom: 9) == .medium)
        #expect(Blocks.level(forZoom: 6) == .coarse)
    }

    @Test func gridSpecSpansBlockInclusive() {
        let g = Blocks.gridSpec(BlockID(level: .fine, x: -188, y: 83))
        #expect(g.points.count == 49)
        #expect(g.points.first == LngLat(lng: -94, lat: 41.5))
        #expect(g.points.last == LngLat(lng: -93.5, lat: 42))
    }
}

@Suite struct TextTests {
    @Test func timeAgoMatchesWeb() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let got = [5, 42, 89, 3599, 5400, 200_000].map { TimeText.ago(t0, now: t0 + Double($0)) }
        #expect(got == ["just now", "42s ago", "1 min ago", "1 h ago", "2 h ago", "2 d ago"])
    }

    @Test func withinRoundsUp() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        #expect(TimeText.within(t0, now: t0 + 61) == "within the last 2 min")
        #expect(TimeText.within(t0, now: t0 + 260) == "within the last 5 min")
        #expect(TimeText.within(nil, now: t0) == nil)
    }

    @Test func unitsFormat() {
        #expect(Units.metric.speed(10) == "36 km/h")
        #expect(Units.imperial.precip(25.4) == "1.00 in")
        #expect(Units.imperial.distance(20_000) == "12 mi" && Units.imperial.distance(16_093) == "10.0 mi")
        #expect(Units.metric.distance(950) == "950 m")
    }

    @Test func wmoAndUV() {
        #expect(WMO.describe(63).label == "Rain")
        #expect(WMO.describe(0, isDay: false).symbol == "moon.stars.fill")
        #expect(WMO.describe(nil).label == "—")
        #expect(WMO.isWet(61) && !WMO.isWet(3))
        // Falling is read from the end of the hour, the sky from its start.
        #expect(WMO.during(start: 1, end: 63) == 63 && WMO.during(start: 63, end: 3) == 3 && WMO.during(start: 1, end: 3) == 1)
        #expect(WMO.during(start: 45, end: nil) == 45 && WMO.during(start: 63, end: nil) == nil)
        #expect(uvLabel(5.4) == "moderate" && uvLabel(11) == "extreme")
    }
}

@Suite struct NowLogicTests {
    func forecast(precip: [Double], prob: [Double] = [], code: Int = 1) -> PlaceForecast {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let hours = precip.enumerated().map { i, p in
            HourPoint(time: t0 + Double(i) * 3600, tempC: 10, apparentC: 9, code: code, precipMm: p,
                      precipProb: i < prob.count ? prob[i] : 0, windMs: 2, gustMs: 4, windDirDeg: 180, cloudPct: 50, isDay: true)
        }
        let cur = CurrentConditions(time: t0, tempC: 10, apparentC: 9, code: code, precipMm: 0, humidityPct: 60, windMs: 2,
                                    gustMs: 4, windDirDeg: 180, cloudPct: 50, isDay: true)
        return PlaceForecast(lngLat: desMoines, current: cur, hourly: hours, timezone: "America/Chicago", utcOffsetSec: -21600, daily: [])
    }

    @Test func alertsComeFirst() {
        #expect(NowLogic.summary(forecast: forecast(precip: [1, 1]), alertCount: 2) == .alerts(count: 2))
    }

    @Test func rainLaterFromFirstWetHour() {
        let f = forecast(precip: [0, 0, 0.3, 0])
        #expect(NowLogic.summary(forecast: f, alertCount: 0) == .rainLater(light: true, from: f.hourly[2].time, total: 0.3))
    }

    @Test func probabilityAloneCountsAsWet() {
        let f = forecast(precip: [0, 0, 0], prob: [0, 60, 0])
        #expect(NowLogic.summary(forecast: f, alertCount: 0) == .rainLater(light: true, from: f.hourly[1].time, total: nil))
    }

    @Test func clearWhenDry() {
        #expect(NowLogic.summary(forecast: forecast(precip: Array(repeating: 0, count: 24)), alertCount: 0) == .allClear)
    }

    /// Audit, 23 Dec 2026: with NWS down, or for a place outside the US, the line said "All clear for now." in green.
    @Test func noAllClearWhenAlertsWereNotChecked() {
        let dry = forecast(precip: Array(repeating: 0, count: 24))
        func line(_ r: Resource<AlertsData>) -> NowLogic.Summary { NowLogic.summary(forecast: dry, alerts: NowLogic.known(r, now: checkedAt)) }
        var r = Resource<AlertsData>()
        #expect(line(r) == .dryUnchecked(.checking))
        r.startLoading()
        #expect(line(r) == .dryUnchecked(.checking))
        r.fail("down")
        #expect(line(r) == .dryUnchecked(.failed))
        #expect(line(answered(AlertsData(alerts: [], coverage: .outsideUS))) == .dryUnchecked(.outsideUS))
        #expect(line(answered(AlertsData(alerts: [], coverage: .us))) == .allClear)
        // Rain is still said when the alerts are unknown; it claims nothing about them.
        let wet = forecast(precip: [0, 0, 0.3, 0])
        #expect(NowLogic.summary(forecast: wet, alerts: .unknown(.failed)) == .rainLater(light: true, from: wet.hourly[2].time, total: 0.3))
        // Each reason is its own line to close: closing "checking" does not hide "couldn't be checked".
        #expect(NowDismissals.summaryKey(.dryUnchecked(.failed), place: "Ames", alerts: [], day: "d") != NowDismissals.summaryKey(.dryUnchecked(.checking), place: "Ames", alerts: [], day: "d"))
        #expect(NowDismissals.summaryKey(.dryUnchecked(.failed), place: "Ames", alerts: [], day: "d") != NowDismissals.summaryKey(.allClear, place: "Ames", alerts: [], day: "d"))
    }

    private let checkedAt = Date(timeIntervalSince1970: 1_700_000_000)
    private var nws: Freshness { Freshness(fetchedAt: checkedAt, source: NWS.source, sourceURL: NWS.sourceURL) }
    private func answered(_ a: AlertsData) -> Resource<AlertsData> {
        var r = Resource<AlertsData>()
        r.succeed(a, freshness: nws)
        return r
    }

    /// 24 Dec 2026: with one good check of "none", a later failed check still read "All clear for now." in green.
    @Test func anEarlierNoneStopsCountingWhenItNoLongerHolds() {
        var r = answered(AlertsData(alerts: [], coverage: .us))
        #expect(NowLogic.known(r, now: checkedAt) == .count(0))
        // It holds for two checks (6 min), then a new answer is awaited.
        #expect(NowLogic.known(r, now: checkedAt.addingTimeInterval(360)) == .count(0))
        #expect(NowLogic.known(r, now: checkedAt.addingTimeInterval(361)) == .unknown(.checking))
        // A refresh on its way does not take back an answer that still holds.
        r.startLoading()
        #expect(NowLogic.known(r, now: checkedAt) == .count(0))
        // A later check fails, and the failure stays said while the next one runs.
        r.fail("down")
        #expect(NowLogic.known(r, now: checkedAt) == .unknown(.failed))
        r.startLoading()
        #expect(NowLogic.known(r, now: checkedAt) == .unknown(.failed))
        // The next good answer clears it.
        r.succeed(AlertsData(alerts: [], coverage: .us), freshness: nws)
        #expect(NowLogic.known(r, now: checkedAt) == .count(0))
    }

    /// A warning already found stays, however old it is and whatever later checks did.
    @Test func aKnownAlertOutlivesAFailedCheck() {
        let warning = NwsAlert(id: "w", event: "Winter Storm Warning", severity: .severe, urgency: "Expected", certainty: "Likely", headline: nil,
                               description: nil, instruction: nil, onset: nil, ends: nil, expires: nil, senderName: nil, areaDesc: nil, messageType: nil)
        var r = answered(AlertsData(alerts: [warning], coverage: .us))
        r.fail("down")
        #expect(NowLogic.known(r, now: checkedAt.addingTimeInterval(3600)) == .count(1))
    }

    /// Data saved on an earlier run is shown, but its "none" is not today's answer.
    @Test func savedNoneIsNotAnAllClear() {
        var r = Resource<AlertsData>()
        r.restore(AlertsData(alerts: [], coverage: .us), freshness: nws)
        #expect(NowLogic.known(r, now: checkedAt) == .unknown(.checking))
    }

    @Test func observedOnlyWhenFreshAndClose() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let place = Place(name: "Des Moines", lngLat: desMoines, source: .search)
        var o = StationObs(stationId: "KDSM", name: "Des Moines Intl", lngLat: LngLat(lng: -93.65, lat: 41.53), distanceM: 0,
                           observedAt: now - 1200, tempC: 5, precip: .init(), provider: .weatherGov)
        #expect(NowLogic.observed(o, place: place, now: now) != nil)
        o.observedAt = now - 3700
        #expect(NowLogic.observed(o, place: place, now: now) == nil)
        o.observedAt = now - 60
        o.lngLat = chicago
        #expect(NowLogic.observed(o, place: place, now: now) == nil)
    }
}

@Suite struct DecodingTests {
    @Test func snakeKeysKeepDigitParts() {
        #expect(camelCase("temperature_2m") == "temperature2m")
        #expect(camelCase("temperature_2m_max") == "temperature2mMax")
        #expect(camelCase("utc_offset_seconds") == "utcOffsetSeconds")
        #expect(camelCase("time") == "time")
    }

    @Test func openMeteoBodyDecodes() throws {
        let body = #"""
        {"latitude":41.6,"longitude":-93.6,"timezone":"America/Chicago","utc_offset_seconds":-21600,
         "current":{"time":1797822000,"is_day":0,"temperature_2m":2.5,"apparent_temperature":-1,"weather_code":0,
                    "precipitation":0,"relative_humidity_2m":75,"wind_speed_10m":2.2,"wind_direction_10m":315,
                    "wind_gusts_10m":5,"cloud_cover":0},
         "hourly":{"time":[1797822000,1797825600],"is_day":[0,0],"temperature_2m":[2.5,2],"apparent_temperature":[-1,-1],"weather_code":[63,3],
                   "precipitation":[4,0],"precipitation_probability":[90,3],"wind_speed_10m":[2.2,2],"wind_direction_10m":[315,315],
                   "wind_gusts_10m":[5,6],"cloud_cover":[0,0]},
         "daily":{"time":[1797746400],"weather_code":[1],"temperature_2m_max":[10],"temperature_2m_min":[-1],
                  "precipitation_sum":[0],"precipitation_probability_max":[1],"sunrise":[1797787020],"sunset":[1797820020],
                  "uv_index_max":[2.1]}}
        """#
        let f = try OpenMeteo.parsePlace(Data(body.utf8))
        #expect(f.current.tempC == 2.5)
        #expect(f.utcOffsetSec == -21600)
        // Open-Meteo's rain at a time fell in the hour before it: the 4 mm is over, and the hour ahead is dry.
        #expect(f.hourly.first?.precipProb == 3 && f.hourly.first?.precipMm == 0 && f.hourly.first?.gustMs == 6)
        #expect(f.hourly.first?.code == 3 && f.hourly.first?.tempC == 2.5)
        // Nothing is known about the hour after the last row.
        #expect(f.hourly.last?.precipMm == nil && f.hourly.last?.precipProb == nil)
        #expect(f.daily.first?.maxC == 10)
        #expect(f.daily.first?.uvMax == 2.1)
        #expect(f.daily.first?.date == "2026-12-20")
    }
}

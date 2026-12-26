import Foundation
import Testing
@testable import StormScopeKit

/// The on-phone alert rules: the web push service's lists, each alert once, nothing cancelled or expired.
struct AlertNotifierTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func alert(_ id: String, _ event: String, endsIn: TimeInterval? = 3600, type: String = "Alert") -> NwsAlert {
        NwsAlert(id: id, event: event, severity: .severe, urgency: "Immediate", certainty: "Observed", headline: nil, description: nil,
                 instruction: nil, onset: now, ends: endsIn.map { now.addingTimeInterval($0) }, expires: nil, senderName: nil,
                 areaDesc: nil, messageType: type)
    }

    @Test func warningsAlwaysAndMoreOnlyWhenAskedFor() {
        let list = [alert("1", "Tornado Warning"), alert("2", "Flood Watch"), alert("3", "Wind Advisory")]
        #expect(AlertNotifier.toNotify(list, notified: [], includeMore: false, now: now).map(\.id) == ["1"])
        #expect(AlertNotifier.toNotify(list, notified: [], includeMore: true, now: now).map(\.id) == ["1", "2"])
    }

    @Test func eachAlertOnceAndNothingCancelledOrExpired() {
        let list = [alert("1", "Tornado Warning"), alert("2", "Flash Flood Warning", endsIn: -60),
                    alert("3", "Severe Thunderstorm Warning", type: "Cancel"), alert("4", "Severe Thunderstorm Warning", endsIn: nil)]
        #expect(AlertNotifier.toNotify(list, notified: ["1"], includeMore: false, now: now).map(\.id) == ["4"])
    }

    @Test func warningsComeBeforeWatches() {
        let list = [alert("w", "Tornado Watch"), alert("x", "Tornado Warning")]
        #expect(AlertNotifier.toNotify(list, notified: [], includeMore: true, now: now).map(\.id) == ["x", "w"])
    }

    @Test func wordingMatchesTheWeb() {
        let t = AlertNotifier.text(alert("1", "Tornado Warning", endsIn: 1800), placeName: "Des Moines, Iowa", timeZone: TimeZone(identifier: "America/Chicago")!, now: now)
        #expect(t.title == "Tornado Warning")
        #expect(t.body.hasPrefix("For Des Moines until "))
        #expect(t.body.hasSuffix(". Open StormScope for the details."))
    }

    /// The Des Moines Winter Storm Warning of Dec 2026 read "until 6:00 AM" two days before it even began.
    @Test func timesNameTheDay() {
        let tz = TimeZone(identifier: "America/Chicago")!
        func at(_ s: String) -> Date { isoDate(s)! }
        func when(_ onset: String?, _ ends: String?, now: String) -> String? {
            var a = alert("1", "Winter Storm Warning")
            a.onset = onset.map(at)
            a.ends = ends.map(at)
            return a.when(now: at(now), in: tz, locale: Locale(identifier: "en_US"))?.replacingOccurrences(of: "\u{202F}", with: " ")
        }
        let onset = "2026-12-23T00:00:00-06:00"
        let ends = "2026-12-24T06:00:00-06:00"
        #expect(when(onset, ends, now: "2026-12-21T19:00:00-06:00") == "from Wed 12:00 AM until Thu 6:00 AM")
        #expect(when(onset, ends, now: "2026-12-23T09:00:00-06:00") == "until Thu 6:00 AM")
        #expect(when(onset, ends, now: "2026-12-24T01:00:00-06:00") == "until 6:00 AM")
        #expect(when("2026-12-21T22:00:00-06:00", ends, now: "2026-12-21T19:00:00-06:00") == "from 10:00 PM until Thu 6:00 AM")
        #expect(when(nil, "2027-01-02T06:00:00-06:00", now: "2026-12-21T19:00:00-06:00")?.hasPrefix("until Jan 2") == true)
        #expect(when(nil, nil, now: "2026-12-21T19:00:00-06:00") == nil)
    }

    @Test func rememberedIdsAreCapped() {
        let old = (0..<AlertNotifier.rememberMax).map(String.init)
        let out = AlertNotifier.remember(["new", "5"], in: old)
        #expect(out.count == AlertNotifier.rememberMax)
        #expect(out.suffix(2) == ["new", "5"])
        #expect(!out.contains("0"))
    }

    @Test func sharedStoreKeepsTheWidgetData() throws {
        let suite = "stormscope.tests.\(UUID().uuidString)"
        let s = SharedStore(group: suite)
        #expect(s.place == nil)
        s.place = Place(name: "Des Moines, Iowa", lngLat: LngLat(lng: -93.6, lat: 41.6), source: .search)
        s.alerts = .init(data: AlertsData(alerts: [alert("1", "Tornado Warning")], coverage: .us), fetchedAt: now)
        s.notified = ["1"]
        #expect(s.place?.name == "Des Moines, Iowa")
        #expect(s.alerts?.data.alerts.first?.event == "Tornado Warning")
        s.forget()
        #expect(s.place == nil && s.alerts == nil && s.notified.isEmpty)
        UserDefaults().removePersistentDomain(forName: suite)
    }
}

/// A value that rounds to zero shows no minus sign (the Now strip showed "-0°" at -0.3 °C).
struct NegativeZeroTests {
    @Test func noMinusOnZero() {
        #expect(TempStyle(.celsius).short(-0.3) == "0°")
        #expect(TempStyle(.celsius).short(-0.6) == "-1°")
        #expect(TempStyle(.fahrenheit, both: true).text(-0.04) == "32 °F (0 °C)")
        #expect(TempStyle(.fahrenheit).short(-17.9) == "0°")
        #expect(TempStyle(.celsius).short(0) == "0°")
    }
}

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
        let t = AlertNotifier.text(alert("1", "Tornado Warning", endsIn: 1800), placeName: "Des Moines, Iowa", timeZone: TimeZone(identifier: "America/Chicago")!)
        #expect(t.title == "Tornado Warning")
        #expect(t.body.hasPrefix("For Des Moines until "))
        #expect(t.body.hasSuffix(". Open StormScope for the details."))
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
        #expect(Units.metric.tempShort(-0.3) == "0°")
        #expect(Units.metric.tempShort(-0.6) == "-1°")
        #expect(Units.metric.temp(-0.04, digits: 1) == "0.0 °C")
        #expect(Units.imperial.tempShort(-17.9) == "0°")
        #expect(Units.metric.tempShort(0) == "0°")
    }
}

import Foundation
import Testing
@testable import StormScopeKit

/// Closed cards on Now stay closed only while what they said still holds.
struct NowDismissalsTests {
    func alert(_ id: String) -> NwsAlert {
        NwsAlert(id: id, event: "Winter Storm Warning", severity: .severe, urgency: "Expected", certainty: "Likely", headline: nil,
                 description: nil, instruction: nil, onset: nil, ends: nil, expires: nil, senderName: nil, areaDesc: nil,
                 messageType: "Alert")
    }

    @Test func aHiddenAlertStaysHiddenUntilItEnds() {
        var d = NowDismissals()
        d.hiddenAlerts.insert("a")
        let list = [alert("a"), alert("b")]
        #expect(d.visible(list).map(\.id) == ["b"])
        #expect(d.hiddenCount(list) == 1)
        d.prune(active: [alert("b")])
        #expect(d.hiddenAlerts.isEmpty)
    }

    @Test func anUpdatedAlertShowsAgain() {
        var d = NowDismissals()
        d.hiddenAlerts.insert("a-v1")
        #expect(d.visible([alert("a-v2")]).count == 1)
    }

    @Test func theStatusCardComesBackWhenTheAlertsChange() {
        let one = NowDismissals.statusKey(place: "Johnston, Iowa", alerts: [alert("a")])
        #expect(one == NowDismissals.statusKey(place: "Johnston, Iowa", alerts: [alert("a")]))
        #expect(one != NowDismissals.statusKey(place: "Johnston, Iowa", alerts: [alert("a"), alert("b")]))
        #expect(one != NowDismissals.statusKey(place: "Johnston, Iowa", alerts: []))
        // Order from NWS doesn't matter.
        #expect(NowDismissals.statusKey(place: "", alerts: [alert("a"), alert("b")])
                == NowDismissals.statusKey(place: "", alerts: [alert("b"), alert("a")]))
    }

    @Test func theSummaryLineComesBackOnANewDayOrPlace() {
        let k = NowDismissals.summaryKey(.allClear, place: "Johnston, Iowa", alerts: [], day: "2026-12-21")
        #expect(k != NowDismissals.summaryKey(.allClear, place: "Johnston, Iowa", alerts: [], day: "2026-12-22"))
        #expect(k != NowDismissals.summaryKey(.allClear, place: "Ames, Iowa", alerts: [], day: "2026-12-21"))
        #expect(k != NowDismissals.summaryKey(.rainingNow(light: true, total: 1), place: "Johnston, Iowa", alerts: [], day: "2026-12-21"))
    }

    @Test func itSurvivesBeingSaved() throws {
        var d = NowDismissals()
        d.hiddenAlerts = ["a"]
        d.statusKey = "alerts|a"
        d.summaryKey = "alerts|a"
        #expect(try JSONDecoder().decode(NowDismissals.self, from: JSONEncoder().encode(d)) == d)
    }
}

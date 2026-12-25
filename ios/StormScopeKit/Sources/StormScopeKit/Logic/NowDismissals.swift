import Foundation

/// What the user closed on the Now screen. Each piece stays closed only while what it said still holds:
/// - an alert, until NWS ends it or issues an update (an update gets a new id, so it shows again);
/// - the alert status card and the summary line, until what they would say changes (a new alert, an alert
///   ending, a new place, a different summary or a new day).
public struct NowDismissals: Codable, Sendable, Equatable {
    public var hiddenAlerts: Set<String> = []
    public var statusKey: String?
    public var summaryKey: String?

    public init() {}

    /// Alerts still on screen.
    public func visible(_ alerts: [NwsAlert]) -> [NwsAlert] { alerts.filter { !hiddenAlerts.contains($0.id) } }

    /// How many of these alerts the user hid.
    public func hiddenCount(_ alerts: [NwsAlert]) -> Int { alerts.count(where: { hiddenAlerts.contains($0.id) }) }

    /// Forget hidden ids that are no longer active, so the stored list never grows.
    public mutating func prune(active alerts: [NwsAlert]) {
        let ids = Set(alerts.map(\.id))
        hiddenAlerts.formIntersection(ids)
    }

    /// The status card's identity: "none" (with the place) when there are no alerts, else the set of alert ids.
    public static func statusKey(place: String, alerts: [NwsAlert]) -> String {
        alerts.isEmpty ? "none|\(place)" : "alerts|" + alerts.map(\.id).sorted().joined(separator: ",")
    }

    /// The summary line's identity: the alert set when it is about alerts, else its kind for this place today.
    public static func summaryKey(_ s: NowLogic.Summary, place: String, alerts: [NwsAlert], day: String) -> String {
        switch s {
        case .alerts: statusKey(place: place, alerts: alerts)
        case .rainingNow: "rainingNow|\(place)|\(day)"
        case .rainLater: "rainLater|\(place)|\(day)"
        case .allClear: "allClear|\(place)|\(day)"
        case .dryUnchecked(let why): "dry-\(why.rawValue)|\(place)|\(day)"
        }
    }
}

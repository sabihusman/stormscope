import Foundation
import UserNotifications

/// The on-phone alert check, run by the app's background refresh and by the widget's timeline: fetch the NWS alerts
/// for the place, keep them for the widget, and notify each wanted alert once. Without a push service this is as
/// timely as iOS lets it run.
public enum AlertCheck {
    /// Alerts fetched this recently are reused rather than asked for again.
    public static let reuseFor: TimeInterval = 5 * 60

    /// Returns the alerts now in effect (fetched or reused), or nil with no place or no answer.
    @discardableResult
    public static func run(_ store: SharedStore = .shared, now: Date = .now, http: HTTP = .shared) async -> AlertsData? {
        guard let place = store.place else { return nil }
        var data = store.alerts.flatMap { now.timeIntervalSince($0.fetchedAt) < reuseFor ? $0.data : nil }
        if data == nil, let fresh = try? await NWS.activeAlerts(place.lngLat, http: http) {
            store.alerts = .init(data: fresh, fetchedAt: now)
            data = fresh
        }
        guard let data else { return nil }
        await notify(data.alerts, place: place, store: store, now: now)
        return data
    }

    /// Post a notification for each new wanted alert, if alert notifications are on and allowed.
    public static func notify(_ alerts: [NwsAlert], place: Place, store: SharedStore = .shared, now: Date = .now) async {
        guard store.notify else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let new = AlertNotifier.toNotify(alerts, notified: Set(store.notified), includeMore: store.notifyMore, now: now)
        guard !new.isEmpty else { return }
        let tz = store.forecast?.data.timeZone ?? .current
        for a in new {
            let t = AlertNotifier.text(a, placeName: place.name, timeZone: tz)
            let content = UNMutableNotificationContent()
            content.title = t.title
            content.body = t.body
            content.sound = .default
            content.threadIdentifier = "stormscope.alerts"
            // The alert id as the request id: a repeat of the same alert replaces rather than adds.
            try? await center.add(UNNotificationRequest(identifier: a.id, content: content, trigger: nil))
        }
        store.notified = AlertNotifier.remember(new.map(\.id), in: store.notified)
    }
}

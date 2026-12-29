import UserNotifications

/// Shows alert notifications while the app is open. Without this iOS delivers them silently to Notification Centre
/// when the app is in front, so a Tornado Warning found by the 3-minute check made no sound and showed no banner,
/// and was then remembered as already notified.
final class AlertPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = AlertPresenter()

    /// Call once at launch, before any notification can arrive.
    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// A tapped notification about a plan opens My day on that plan's day.
    @MainActor static var openPlan: @MainActor (Date) -> Void = { _ in /* Set when the app starts. */ }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        guard let t = r.notification.request.content.userInfo["plan"] as? Double else { return }
        await Self.openPlan(Date(timeIntervalSince1970: t))
    }

    func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

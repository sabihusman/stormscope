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

    func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

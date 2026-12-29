import BackgroundTasks
import Foundation
import StormScopeKit

/// The background check of the alerts and of the day's plans: iOS runs it when it chooses (often every 15 min to a few hours, more for an app used
/// often, never while Background App Refresh is off), so a notification can come late. There is no push server.
enum BackgroundAlerts {
    static var identifier: String { (Bundle.main.bundleIdentifier ?? "com.sabihusman.StormScope") + ".alerts" }

    /// Ask for the next run, no sooner than 15 minutes from now (only while there is something to check for: notifications, or plans for the widget).
    static func schedule() {
        let s = SharedStore.shared
        guard s.place != nil, s.notify || s.notifyPlans || s.day?.lines.isEmpty == false else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let r = BGAppRefreshTaskRequest(identifier: identifier)
        r.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    /// One run: the next one is asked for first, so a run cut short still leaves one queued.
    /// The official alerts come first.
    @MainActor static func run(_ app: AppModel) async {
        schedule()
        await AlertCheck.run()
        await DayModel.checkInBackground(app)
    }
}

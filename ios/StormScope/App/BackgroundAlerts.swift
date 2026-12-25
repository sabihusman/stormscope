import BackgroundTasks
import Foundation
import StormScopeKit

/// The background alert check: iOS runs it when it chooses (often every 15 min to a few hours, more for an app used
/// often, never while Background App Refresh is off), so a notification can come late. There is no push server.
enum BackgroundAlerts {
    static var identifier: String { (Bundle.main.bundleIdentifier ?? "com.sabihusman.StormScope") + ".alerts" }

    /// Ask for the next run, no sooner than 15 minutes from now (only while notifications are on).
    static func schedule() {
        guard SharedStore.shared.notify, SharedStore.shared.place != nil else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let r = BGAppRefreshTaskRequest(identifier: identifier)
        r.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    /// One run: the next one is asked for first, so a run cut short still leaves one queued.
    static func run() async {
        schedule()
        await AlertCheck.run()
    }
}

import Foundation

/// Which NWS alerts become a notification on this phone (the same lists as the web app's push service,
/// api/_lib/push.js): the three warnings always, the watches and the flood and winter warnings when asked for.
/// Only actual, not cancelled, not expired alerts, each once.
public enum AlertNotifier {
    public static let warnings = ["Tornado Warning", "Severe Thunderstorm Warning", "Flash Flood Warning"]
    public static let more = ["Tornado Watch", "Severe Thunderstorm Watch", "Flood Watch", "Flood Warning",
                              "Winter Storm Warning", "Blizzard Warning", "Ice Storm Warning"]

    /// Alert ids remembered as already notified (enough for weeks of alerts; old ones drop off first).
    public static let rememberMax = 300

    public static func wanted(_ a: NwsAlert, includeMore: Bool) -> Bool {
        warnings.contains(a.event) || (includeMore && more.contains(a.event))
    }

    /// The alerts to notify about now: wanted, still in effect and not notified before, most severe first.
    public static func toNotify(_ alerts: [NwsAlert], notified: Set<String>, includeMore: Bool, now: Date = .now) -> [NwsAlert] {
        alerts
            .filter { wanted($0, includeMore: includeMore) && !notified.contains($0.id) && $0.messageType != "Cancel" }
            .filter { a in (a.ends ?? a.expires).map { $0 > now } ?? true }
            .sorted { warnings.contains($0.event) && !warnings.contains($1.event) }
    }

    /// The notification's title and body (as the web's service worker words it).
    public static func text(_ a: NwsAlert, placeName: String, timeZone: TimeZone = .current) -> (title: String, body: String) {
        let short = placeName.components(separatedBy: ",")[0].trimmingCharacters(in: .whitespaces)
        var until = ""
        if let end = a.ends ?? a.expires {
            until = " until \(end.formatted(Date.FormatStyle(timeZone: timeZone).hour().minute()))"
        }
        return (a.event, "For \(short)\(until). Open StormScope for the details.")
    }

    /// The remembered ids after notifying `new`: newest last, capped.
    public static func remember(_ new: [String], in old: [String]) -> [String] {
        let merged = old.filter { !new.contains($0) } + new
        return Array(merged.suffix(rememberMax))
    }
}

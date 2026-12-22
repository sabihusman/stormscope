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
    public static func text(_ a: NwsAlert, placeName: String, timeZone: TimeZone = .current, now: Date = .now) -> (title: String, body: String) {
        let short = placeName.components(separatedBy: ",")[0].trimmingCharacters(in: .whitespaces)
        let when = a.when(now: now, in: timeZone).map { " " + $0 } ?? ""
        return (a.event, "For \(short)\(when). Open StormScope for the details.")
    }

    /// The remembered ids after notifying `new`: newest last, capped.
    public static func remember(_ new: [String], in old: [String]) -> [String] {
        let merged = old.filter { !new.contains($0) } + new
        return Array(merged.suffix(rememberMax))
    }
}

extension NwsAlert {
    /// When it applies, in the place's time: "until 6:00 PM", "until Thu 6:00 AM", or, before it starts,
    /// "from Wed 12:00 AM until Thu 6:00 AM". The day is left out only for today.
    public func when(now: Date = .now, in timeZone: TimeZone, locale: Locale = .current) -> String? {
        let point = { (d: Date) -> String in
            let time = Date.FormatStyle(locale: locale, timeZone: timeZone).hour().minute()
            if TimeText.localDate(d, in: timeZone) == TimeText.localDate(now, in: timeZone) { return d.formatted(time) }
            // A weekday alone is ambiguous from a week away.
            return d.formatted(abs(d.timeIntervalSince(now)) < 6 * 86400 ? time.weekday(.abbreviated) : time.month(.abbreviated).day())
        }
        let from = onset.flatMap { $0 > now ? "from \(point($0))" : nil }
        let until = (ends ?? expires).map { "until \(point($0))" }
        let parts = [from, until].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

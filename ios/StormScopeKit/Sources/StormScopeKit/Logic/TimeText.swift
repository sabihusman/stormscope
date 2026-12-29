import Foundation

// Port of src/lib/time.ts and src/lib/freshness.ts.

public enum TimeText {
    /// "just now", "42s ago", "5 min ago", "3 h ago", "2 d ago".
    public static func ago(_ ts: Date?, now: Date = .now) -> String {
        guard let ts else { return "never" }
        let s = max(0, Int(now.timeIntervalSince(ts).rounded()))
        if s < 10 { return "just now" }
        if s < 60 { return "\(s)s ago" }
        let m = Int((Double(s) / 60).rounded())
        if m < 60 { return "\(m) min ago" }
        let h = Int((Double(m) / 60).rounded())
        if h < 48 { return "\(h) h ago" }
        return "\(Int((Double(h) / 24).rounded())) d ago"
    }

    /// Minutes up to two hours ("65 min ago"), then like `ago`.
    public static func readingAge(_ ts: Date?, now: Date = .now) -> String {
        guard let ts else { return "never" }
        let m = Int((max(0, now.timeIntervalSince(ts)) / 60).rounded())
        if m < 1 { return "just now" }
        if m < 120 { return "\(m) min ago" }
        return ago(ts, now: now)
    }

    /// "within the last 5 min" for the oldest check, rounded UP so it is a true bound.
    public static func within(_ oldest: Date?, now: Date) -> String? {
        guard let oldest else { return nil }
        let s = max(0, Int(now.timeIntervalSince(oldest).rounded()))
        if s < 10 { return ago(oldest, now: now) }
        let m = Int((Double(s) / 60).rounded(.up))
        if m <= 1 { return "within the last minute" }
        if m < 60 { return "within the last \(m) min" }
        let h = Int((Double(m) / 60).rounded(.up))
        return h < 48 ? "within the last \(h) h" : "within the last \(Int((Double(h) / 24).rounded(.up))) d"
    }

    /// The local calendar date (YYYY-MM-DD) of a moment in a zone.
    public static func localDate(_ d: Date, in tz: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}

/// One source on the Now screen, for the "Everything on Now checked within…" line.
public struct CheckedSource: Sendable {
    public var name: String
    public var hasData: Bool
    public var fetchedAt: Date?
    public var failed: Bool
    public init<T>(_ name: String, _ r: Resource<T>) {
        self.name = name
        hasData = r.data != nil
        fetchedAt = r.freshness?.fetchedAt
        failed = r.error != nil
    }
}

/// "Everything on Now checked within the last 4 min" (+ "· gauges: last refresh failed"), or nil before any data.
/// `on`: the page's name (the web calls it Now).
public func nowCheckedLine(_ sources: [CheckedSource], on page: String = "on Now", now: Date) -> String? {
    let withData = sources.filter { $0.hasData && $0.fetchedAt != nil }
    guard let within = TimeText.within(withData.compactMap(\.fetchedAt).min(), now: now) else { return nil }
    let failing = withData.filter(\.failed).map(\.name)
    return "Everything \(page) checked \(within)" + (failing.isEmpty ? "" : " · \(failing.joined(separator: ", ")): last refresh failed")
}

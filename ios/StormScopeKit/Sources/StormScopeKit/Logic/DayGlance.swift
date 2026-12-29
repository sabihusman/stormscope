import Foundation

// The day away from the app: what the widget says about the next plan, and which plans are worth a notification.

/// The day's plans as the widget shows them, worked out by the app and kept in the App Group.
public struct DayGlance: Codable, Sendable, Hashable {
    /// What to show from a time on: the next plan and the one thing to know about it.
    public struct Line: Codable, Sendable, Hashable {
        public var from: Date
        /// "6 PM"; empty when nothing more is planned.
        public var when: String
        public var title: String
        public var head: String
        /// Why: "Fog, 32°."
        public var why: String
        /// "Leave at 5:23 PM"
        public var note: String
        public var bad: Bool

        public init(from: Date, when: String, title: String, head: String, why: String, note: String, bad: Bool) {
            self.from = from
            self.when = when
            self.title = title
            self.head = head
            self.why = why
            self.note = note
            self.bad = bad
        }
    }

    public var lines: [Line]
    /// When the oldest forecast behind it was read.
    public var checkedAt: Date
    /// Midnight: after it these are yesterday's plans.
    public var ends: Date

    /// After this long the advice is no longer shown; the plan and when to leave still are.
    public static let holds: TimeInterval = 3 * 3600

    public init(lines: [Line], checkedAt: Date, ends: Date) {
        self.lines = lines
        self.checkedAt = checkedAt
        self.ends = ends
    }

    public func line(at t: Date) -> Line? { t < ends ? lines.last { $0.from <= t } ?? lines.first : nil }
    /// The plan after the one shown.
    public func next(at t: Date) -> Line? {
        guard let l = line(at: t), let i = lines.firstIndex(of: l), i + 1 < lines.count, !lines[i + 1].when.isEmpty else { return nil }
        return lines[i + 1]
    }
    /// The plans alone, for while their weather is still being read: they say nothing of it, nor when to leave.
    public init(unread lines: [Line], ends: Date) {
        self.init(lines: lines.map { Line(from: $0.from, when: $0.when, title: $0.title, head: "", why: "", note: "", bad: false) }, checkedAt: .distantPast, ends: ends)
    }

    /// Whether a forecast is behind it.
    public var isRead: Bool { checkedAt > .distantPast }

    /// Whether the plans still to come at `t` are the ones `other` has.
    public func samePlans(as other: DayGlance, at t: Date) -> Bool {
        ends == other.ends && plans(from: t) == other.plans(from: t)
    }

    private func plans(from t: Date) -> [[String]] {
        guard let l = line(at: t), let i = lines.firstIndex(of: l) else { return [] }
        return lines[i...].map { [$0.when, $0.title] }
    }

    public func isOld(at t: Date) -> Bool { t.timeIntervalSince(checkedAt) >= Self.holds }

    /// The times at which what the widget shows changes, from `t` on.
    public func changes(from t: Date) -> [Date] {
        ([t] + (lines.map(\.from) + [checkedAt.addingTimeInterval(Self.holds), ends]).filter { $0 > t }).sorted()
    }
}

extension Day {
    /// A better time for each plan the weather gets in the way of, where there is one worth putting forward.
    public var offers: [String: BetterTime] {
        let troubled = Set(issues.compactMap(\.planID))
        var out: [String: BetterTime] = [:]
        for p in timeline.plans where troubled.contains(p.id) {
            if let b = better(for: p), b.isWorthOffering { out[p.id] = b }
        }
        return out
    }

    /// One line per plan still to come, each shown until that plan starts, and one for after the last.
    public func glance() -> [DayGlance.Line] {
        var out: [DayGlance.Line] = []
        // The first line holds from the start, so the same day read again is the same glance.
        var from = Date.distantPast
        for p in timeline.plans where p.start > now {
            let l = timeline.leg(to: p)
            let there = advice(at: p.start)
            let way = l.map { advice(at: max($0.depart, now)) }
            // The worse of the way there and the plan itself; the way there when they are alike.
            let a = way.map { Self.rank($0.tone) >= Self.rank(there.tone) ? $0 : there } ?? there
            out.append(.init(from: from, when: clock(p.start), title: p.title, head: a.head, why: a.body, note: l.map { "Leave at \(clock($0.depart))" } ?? "", bad: a.tone == .bad))
            from = p.start
        }
        guard !timeline.plans.isEmpty else { return [] }
        out.append(.init(from: from, when: "", title: "Nothing more planned", head: "", why: "", note: "", bad: false))
        return out
    }

    /// Something unread ranks above a caution: it must not hide behind good news.
    private static func rank(_ t: Advice.Tone) -> Int {
        switch t {
        case .good: 0
        case .caution: 1
        case .unknown: 2
        case .bad: 3
        }
    }
}

/// A notification about a plan the weather gets in the way of.
public struct PlanNotice: Sendable, Hashable {
    public var id: String
    public var title: String
    public var body: String
    public var start: Date
}

public enum PlanNotifier {
    /// Only plans this close: a forecast further out changes too much to act on.
    public static let ahead: TimeInterval = 18 * 3600
    /// Not at night. Official warnings have their own notifications, at any hour.
    public static let hours = 7..<21

    /// The plans to say something about now: bad weather, or a lesser trouble that moving would solve. Each once, and
    /// once more if it becomes severe.
    public static func toNotify(_ d: Day, notified: Set<String>) -> [PlanNotice] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = d.forecast(d.timeline.home)?.timeZone ?? .current
        guard hours.contains(cal.component(.hour, from: d.now)) else { return [] }
        let offers = d.offers
        var seen = Set<String>()
        return d.issues.compactMap { i in
            guard i.at > d.now, i.at.timeIntervalSince(d.now) <= ahead else { return nil }
            let plan = d.timeline.plans.first { $0.id == i.planID }
            let offer = plan.flatMap { offers[$0.id] }
            guard i.severity >= .hazardous || offer != nil else { return nil }
            // The way back in the same weather as the way there is one thing to know, not two.
            if plan == nil, d.issues.contains(where: { $0.planID != nil && $0.head == i.head }) { return nil }
            let at = plan?.start ?? i.at
            let subject = "\(plan?.id ?? "back")|\(Int(at.timeIntervalSince1970))"
            let id = subject + (i.severity == .severe ? "|severe" : "")
            // The worst thing about a plan comes first; the rest of it is in the app.
            guard seen.insert(subject).inserted, !notified.contains(id), !notified.contains(subject + "|severe") else { return nil }
            let day = cal.isDate(at, inSameDayAs: d.now) ? "" : " tomorrow"
            let better = offer.map { " \(d.clock($0.start)) looks better." } ?? ""
            return PlanNotice(id: id, title: "\(plan?.title ?? "The way back"), \(d.clock(at))\(day)", body: "\(i.head) \(i.body)\(better)", start: at)
        }
    }
}

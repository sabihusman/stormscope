import Foundation

/// What the app reads from a calendar event, free of EventKit so the rules can be tested.
public struct CalendarEventFacts: Sendable, Hashable {
    public var id: String
    public var title: String?
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var isCancelled: Bool
    /// The person said no to the invitation.
    public var isDeclined: Bool
    /// The location as written, and its position when the calendar has one.
    public var location: String?
    public var position: LngLat?
    public var hasGuests: Bool
    /// Someone else made it.
    public var isInvitation: Bool
    public var calendarIsWritable: Bool

    public init(id: String, title: String?, start: Date, end: Date, isAllDay: Bool = false, isCancelled: Bool = false, isDeclined: Bool = false, location: String? = nil,
                position: LngLat? = nil, hasGuests: Bool = false, isInvitation: Bool = false, calendarIsWritable: Bool = true) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.isCancelled = isCancelled
        self.isDeclined = isDeclined
        self.location = location
        self.position = position
        self.hasGuests = hasGuests
        self.isInvitation = isInvitation
        self.calendarIsWritable = calendarIsWritable
    }
}

/// What the person corrected about a calendar event, kept on the phone; the calendar itself is not touched.
public struct PlanCorrection: Codable, Sendable, Hashable {
    public var travel: DayPlan.Travel?
    public var outdoors: Bool?
    /// Left out of the day.
    public var hidden: Bool
    public init(travel: DayPlan.Travel? = nil, outdoors: Bool? = nil, hidden: Bool = false) {
        self.travel = travel
        self.outdoors = outdoors
        self.hidden = hidden
    }
}

public enum CalendarRules {
    /// Only the person's own events, without guests, on a calendar that allows changes may be moved from the app: moving
    /// anything else could notify other people, or fail.
    public static func canMove(_ e: CalendarEventFacts) -> Bool { !e.hasGuests && !e.isInvitation && e.calendarIsWritable }

    /// Words for the person's own room or an online meeting are not a place on the map.
    public static func isAddress(_ s: String?) -> Bool {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), t.count >= 4 else { return false }
        let online = ["http", "zoom", "teams", "meet.google", "google meet", "webex", "facetime", "skype", "online", "virtual", "phone", "remote", "tbd", "conference room", "conf room"]
        return !online.contains { t.contains($0) }
    }

    /// The event as a plan of the day; nil for one that is not something to be at (all day, cancelled, declined, hidden).
    /// - Parameter found: the position looked up for an address the calendar has no position for.
    public static func plan(_ e: CalendarEventFacts, found: LngLat?, correction: PlanCorrection?) -> DayPlan? {
        guard !e.isAllDay, !e.isCancelled, !e.isDeclined, correction?.hidden != true, e.end > e.start else { return nil }
        // An address is written over several lines, the name of the place first.
        let written = e.location?.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) }
        let at = e.position ?? (isAddress(e.location) ? found : nil)
        let title = e.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return DayPlan(id: e.id, title: title.isEmpty ? "Event" : title, start: e.start, end: e.end,
                       place: at.map { Place(name: written ?? "the event", lngLat: $0, source: .search) },
                       unknownPlace: at == nil && isAddress(e.location) ? written : nil,
                       travel: correction?.travel, outdoors: correction?.outdoors, source: .calendar, movable: canMove(e))
    }
}

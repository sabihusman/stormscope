import Foundation

// The day: plans (typed, or read from the calendar), where each one is, and how the person gets from one to the next.
// Everything here is worked out from the plans alone; the weather is added in DayAdvice.swift.

/// Something the person means to do, at a time and maybe a place.
public struct DayPlan: Codable, Sendable, Hashable, Identifiable {
    public enum Source: String, Codable, Sendable { case typed, calendar }
    public enum Travel: String, Codable, Sendable, CaseIterable { case drive, walk }

    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    /// Where it is, when known.
    public var place: Place?
    /// The place as written, when it could not be found on the map.
    public var unknownPlace: String?
    /// How the person gets there, when they said so; otherwise it is guessed from the distance.
    public var travel: Travel?
    /// Whether it happens outdoors, when they said so; otherwise it is guessed from the title.
    public var outdoors: Bool?
    public var source: Source
    /// False for a calendar event the app may not or should not move (guests, someone else's, a read-only calendar).
    public var movable: Bool

    public init(id: String = UUID().uuidString, title: String, start: Date, end: Date, place: Place? = nil, unknownPlace: String? = nil,
                travel: Travel? = nil, outdoors: Bool? = nil, source: Source = .typed, movable: Bool = true) {
        self.id = id
        self.title = title
        self.start = start
        self.end = max(start, end)
        self.place = place
        self.unknownPlace = unknownPlace
        self.travel = travel
        self.outdoors = outdoors
        self.source = source
        self.movable = movable
    }

    public var duration: TimeInterval { end.timeIntervalSince(start) }

    public var isOutdoors: Bool { outdoors ?? Self.soundsOutdoors(title) }

    private static let outdoorWords: Set<String> = [
        "walk", "walking", "run", "running", "jog", "jogging", "hike", "hiking", "bike", "biking", "cycling", "dog", "picnic", "garden", "gardening", "yardwork",
        "mow", "mowing", "soccer", "football", "baseball", "softball", "golf", "tennis", "pickleball", "park", "playground", "bbq", "barbecue", "cookout", "beach", "fishing",
        "camping", "zoo", "parade", "ski", "skiing", "sledding", "kayak", "kayaking", "stargazing", "outside", "outdoors",
    ]

    /// A guess from the title's words; the person can correct it.
    public static func soundsOutdoors(_ title: String) -> Bool {
        title.lowercased().split { !$0.isLetter }.contains { outdoorWords.contains(String($0)) }
    }

    /// The same plan at another time, as long as it was.
    public func moved(to t: Date) -> DayPlan {
        var p = self
        p.start = t
        p.end = t.addingTimeInterval(duration)
        return p
    }
}

/// One trip between two places of the day.
public struct DayLeg: Sendable, Hashable, Identifiable {
    public var id: String { "\(planID ?? "home")|\(RouteKey(from.lngLat, to.lngLat).text)" }
    public var from: Place
    public var to: Place
    public var mode: DayPlan.Travel
    public var depart: Date
    public var arrive: Date
    /// The plan it leads to; nil on the way home.
    public var planID: String?
    /// The travel time is a guess from the distance; the route has not been asked for, or could not be found.
    public var estimated: Bool
    /// It has to start before the plan before it ends.
    public var tight: Bool

    public var isHome: Bool { planID == nil }
    public var duration: TimeInterval { arrive.timeIntervalSince(depart) }
}

/// Two ends of a drive, rounded to about 100 m, so a route is asked for once.
public struct RouteKey: Hashable, Sendable {
    public var text: String
    public init(_ a: LngLat, _ b: LngLat) { text = [a.lat, a.lng, b.lat, b.lng].map { fixed($0, 3) }.joined(separator: ",") }
}

/// One day's plans and the trips between them.
public struct DayTimeline: Sendable, Hashable {
    /// Closer than this is "there already".
    static let sameM = 150.0
    /// Up to about 15 minutes on foot is guessed to be a walk.
    static let walkM = 1200.0
    /// A gap this much longer than the way there and back is spent at home.
    static let homeGap: TimeInterval = 2 * 3600

    public var home: Place
    /// In order of start.
    public var plans: [DayPlan]
    public var legs: [DayLeg]
    /// The driving times it was built with.
    private var drives: [RouteKey: TimeInterval]

    /// - Parameter drives: driving times by route, where the router has answered.
    public init(home: Place, plans: [DayPlan], drives: [RouteKey: TimeInterval] = [:]) {
        self.home = home
        self.plans = plans.sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }
        self.drives = drives
        legs = []
        var at = home
        var free: Date?
        for p in self.plans {
            let to = p.place ?? home
            if let f = free, !Self.same(at, home) {
                let back = Self.travel(at, home, nil, drives)
                let there = Self.same(home, to) ? 0 : Self.travel(home, to, p.travel, drives).s
                if p.start.timeIntervalSince(f) >= back.s + there + Self.homeGap {
                    legs.append(DayLeg(from: at, to: home, mode: back.mode, depart: f, arrive: f.addingTimeInterval(back.s), planID: nil, estimated: back.estimated, tight: false))
                    at = home
                    free = f.addingTimeInterval(back.s)
                }
            }
            if !Self.same(at, to) {
                let t = Self.travel(at, to, p.travel, drives)
                let depart = p.start.addingTimeInterval(-t.s)
                legs.append(DayLeg(from: at, to: to, mode: t.mode, depart: depart, arrive: p.start, planID: p.id, estimated: t.estimated,
                                   tight: free.map { depart < $0.addingTimeInterval(-60) } ?? false))
            }
            at = to
            free = max(free ?? p.end, p.end)
        }
        if let f = free, !Self.same(at, home) {
            let back = Self.travel(at, home, self.plans.last?.travel, drives)
            legs.append(DayLeg(from: at, to: home, mode: back.mode, depart: f, arrive: f.addingTimeInterval(back.s), planID: nil, estimated: back.estimated, tight: false))
        }
    }

    static func same(_ a: Place, _ b: Place) -> Bool { Geo.haversine(a.lngLat, b.lngLat) < sameM }

    /// Walking at 4.7 km/h or driving, by a path a third longer than the straight line. A drive the router has answered
    /// for takes the router's time.
    static func travel(_ a: Place, _ b: Place, _ chosen: DayPlan.Travel?, _ drives: [RouteKey: TimeInterval]) -> (mode: DayPlan.Travel, s: TimeInterval, estimated: Bool) {
        let d = Geo.haversine(a.lngLat, b.lngLat)
        let mode = chosen ?? (d <= walkM ? .walk : .drive)
        if mode == .walk { return (.walk, max(60, d * 1.33 / 1.3), true) }
        if let s = drives[RouteKey(a.lngLat, b.lngLat)] { return (.drive, s, false) }
        // Slower in town, faster over distance.
        let speed = d < 10_000 ? 9.0 : d < 50_000 ? 16.0 : 25.0
        return (.drive, 120 + d * 1.33 / speed, true)
    }

    /// What is going on at a time.
    public struct Moment: Sendable, Hashable {
        public var leg: DayLeg?
        public var plan: DayPlan?
        /// Where the person is (on a trip: where it leads).
        public var place: Place
        public var next: DayPlan?
        /// When they have to leave for the next plan, or when it starts if it needs no trip.
        public var nextAt: Date?
    }

    public func moment(_ t: Date) -> Moment {
        let leg = legs.last { $0.depart <= t && t < $0.arrive }
        // Of two plans at once, the one that began later.
        let plan = plans.last { $0.start <= t && t < $0.end }
        let next = plans.first { $0.start > t && $0.id != leg?.planID }
        let nextAt = next.map { n in legs.first { $0.planID == n.id }?.depart ?? n.start }
        let place = leg?.to ?? plan.map { $0.place ?? home } ?? place(after: t)
        return Moment(leg: leg, plan: leg == nil ? plan : nil, place: place, next: next, nextAt: nextAt.map { max($0, t) })
    }

    /// Where the last thing before `t` left them; home before anything.
    private func place(after t: Date) -> Place {
        legs.last { $0.arrive <= t }?.to ?? home
    }

    public func leg(to plan: DayPlan) -> DayLeg? { legs.first { $0.planID == plan.id } }

    /// Whether plan `p` would fit at `start` without touching another plan or the way to it.
    public func fits(_ p: DayPlan, at start: Date) -> Bool {
        let q = p.moved(to: start)
        if plans.contains(where: { $0.id != p.id && $0.start < q.end && q.start < $0.end }) { return false }
        // The day built again around it: no trip may now have to start before the plan before it ends.
        let was = Set(legs.filter(\.tight).compactMap(\.planID))
        return moving(p, to: start).legs.allSatisfy { !$0.tight || ($0.planID != p.id && was.contains($0.planID ?? "")) }
    }

    /// The same day with one plan at another time.
    public func moving(_ p: DayPlan, to start: Date) -> DayTimeline {
        DayTimeline(home: home, plans: plans.map { $0.id == p.id ? $0.moved(to: start) : $0 }, drives: drives)
    }

    /// Busy with a plan or a trip at any point between two times.
    public func busy(from a: Date, to b: Date) -> Bool {
        plans.contains { $0.start < b && a < $0.end } || legs.contains { $0.depart < b && a < $0.arrive }
    }
}

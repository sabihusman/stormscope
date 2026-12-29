import Foundation

// Finding a better time: for a plan the weather gets in the way of, and for something the person would like to do.

/// A better time for a plan, and why.
public struct BetterTime: Sendable, Hashable {
    public var plan: DayPlan
    public var start: Date
    /// When to leave, for a plan with a drive before it.
    public var depart: Date?
    /// "Fair all the way", "Partly cloudy, 48°."
    public var why: String

    /// Whether to put it forward unasked. Moving the calendar's entry does not move a dentist or a class, so an event
    /// somewhere indoors is left alone; and a dinner is not moved to breakfast.
    public var isWorthOffering: Bool {
        abs(start.timeIntervalSince(plan.start)) <= 4 * 3600 && (plan.source == .typed || plan.isOutdoors || (plan.place == nil && plan.unknownPlace == nil))
    }
}

extension Departures {
    /// The mildest of the options when it is a clear step better than `mine`, and among equals the one nearest to it.
    /// A drive with part of its forecast missing is never offered.
    public static func better(than mine: DepartureOption, in o: [DepartureOption]) -> DepartureOption? {
        let known = o.filter(\.hasWholeForecast)
        guard let least = known.map({ level($0) }).min(), least < level(mine) else { return nil }
        return known.filter { level($0) == least }.min {
            abs($0.departure.timeIntervalSince(mine.departure)) < abs($1.departure.timeIntervalSince(mine.departure))
        }
    }

    /// How bad; a few minutes of rain or gusts does not count.
    static func level(_ o: DepartureOption) -> Int {
        if !o.hasWholeForecast { return Condition.Severity.severe.rawValue + 1 }
        return o.severity == .caution && o.worstS < 900 ? 0 : o.severity.rawValue
    }
}

extension Day {
    /// The hours of the day a plan may be moved to: whole and half hours from now (at the earliest 6 AM) until it would
    /// end after 10 PM, where it fits between the other plans.
    public func candidateStarts(for p: DayPlan, step: TimeInterval = 1800) -> [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = forecast(timeline.home)?.timeZone ?? .current
        let day = cal.startOfDay(for: p.start)
        guard let six = cal.date(bySettingHour: 6, minute: 0, second: 0, of: day), let ten = cal.date(bySettingHour: 22, minute: 0, second: 0, of: day) else { return [] }
        let lead = timeline.leg(to: p)?.duration ?? 0
        var out: [Date] = []
        var t = six
        while t.addingTimeInterval(p.duration) <= ten {
            // Ten minutes to get ready.
            if t.addingTimeInterval(-lead) >= now.addingTimeInterval(600), abs(t.timeIntervalSince(p.start)) >= 60, timeline.fits(p, at: t) { out.append(t) }
            t += step
        }
        return out
    }

    /// The departures to compare a drive at: leaving for each time the plan could start, hour by hour.
    public func candidateDepartures(for l: DayLeg) -> [Date] {
        guard let p = timeline.plans.first(where: { $0.id == l.planID }) else { return [] }
        return candidateStarts(for: p, step: 3600).map { $0.addingTimeInterval(-l.duration) }
    }

    /// A time at which the weather is clearly better for a plan, or nil when there is none, or not enough is known.
    public func better(for p: DayPlan) -> BetterTime? {
        if let l = timeline.leg(to: p), l.mode == .drive, case .ready(let c)? = drives[l.id], Departures.level(c.option) > 0,
           let o = Departures.better(than: c.option, in: c.others) {
            let start = o.departure.addingTimeInterval(l.duration)
            // Outdoors, the plan itself must not end up in worse weather.
            guard timeline.fits(p, at: start), !p.isOutdoors || worst(p, at: start).map({ $0.severity <= (worst(p, at: p.start)?.severity ?? .severe) }) == true else { return nil }
            var why = (TripStory.headline(o.stretches) ?? "Better weather") + "."
            if let a = o.alerts.first { why += " \(a.event) still in effect." }
            return BetterTime(plan: p, start: start, depart: o.departure, why: why)
        }
        guard p.isOutdoors || timeline.leg(to: p)?.mode == .walk, let mine = worst(p, at: p.start), mine.severity >= .caution else { return nil }
        let place = p.place ?? timeline.home
        let light = Sun.isLight(p.start, at: place.lngLat)
        let good = candidateStarts(for: p).compactMap { t -> (Date, Outside)? in
            guard let o = worst(p, at: t), o.severity == .clear, o.kind != .maybeRain,
                  // A time under an official alert is not a better one, whatever the forecast for the hour says.
                  alert(at: place, from: t, to: t.addingTimeInterval(p.duration)) == nil,
                  !light || (Sun.isLight(t, at: place.lngLat) && Sun.isLight(t.addingTimeInterval(p.duration), at: place.lngLat)) else { return nil }
            return (t, o)
        }
        guard let best = good.min(by: { abs($0.0.timeIntervalSince(p.start)) < abs($1.0.timeIntervalSince(p.start)) }) else { return nil }
        return BetterTime(plan: p, start: best.0, depart: timeline.leg(to: p).map { best.0.addingTimeInterval(-$0.duration) }, why: best.1.detail(temps, units))
    }

    /// The worst hour outside for a plan started at `t`, the walk there included; nil when any of it has no forecast.
    func worst(_ p: DayPlan, at t: Date) -> Outside? {
        let l = timeline.leg(to: p)
        let from = l?.mode == .walk ? t.addingTimeInterval(-(l?.duration ?? 0)) : t
        let to = p.isOutdoors ? t.addingTimeInterval(p.duration) : t.addingTimeInterval(60)
        guard let hours = forecast(p.place ?? timeline.home)?.hours(from: from, to: to) else { return nil }
        let o = hours.map { Outside($0) }
        return o.contains { $0.kind == .unknown } ? nil : o.min { $0.kind < $1.kind }
    }
}

/// Things to find a good time for.
public enum Activity: String, Sendable, CaseIterable, Identifiable {
    case walk, eat, wash, stars
    public var id: String { rawValue }

    /// What makes a time good for it.
    var whyGood: String {
        if self == .stars { return "The sky is dark and the forecast has little cloud" }
        return needsYou ? "You are free and the forecast stays good" : "The forecast stays dry"
    }

    public var title: String {
        switch self {
        case .walk: "A walk"
        case .eat: "Eating outside"
        case .wash: "Drying washing"
        case .stars: "Seeing stars"
        }
    }

    /// What it is called as a plan.
    public var planTitle: String {
        switch self {
        case .walk: "Walk"
        case .eat: "Eat outside"
        case .wash: "Dry washing"
        case .stars: "Stargazing"
        }
    }

    public var length: TimeInterval {
        switch self {
        case .walk: 45 * 60
        case .eat, .stars: 60 * 60
        case .wash: 3 * 3600
        }
    }

    /// Washing dries by itself, whatever else is planned.
    var needsYou: Bool { self != .wash }

    /// Whether an hour suits it, and if not, the main reason.
    func suits(_ h: HourPoint, sun: Double) -> Reason? {
        let o = Outside(h)
        guard o.kind != .unknown, let t = h.apparentC ?? h.tempC else { return .unknown }
        if self == .stars {
            if sun > -12 { return .light }
            guard let cloud = h.cloudPct else { return .unknown }
            if o.isWet || o.kind == .maybeRain || cloud >= 30 { return .cloud }
            return nil
        }
        if sun <= (self == .walk ? -4 : 3) { return .dark }
        if o.isWet || o.kind == .maybeRain { return .rain }
        let (low, high, gust): (Double, Double, Double) = switch self {
        // Dressed for it: a cold day is not a reason to stay in, a biting one is.
        case .walk: (-7, 30, 11.2)
        case .eat: (15.5, 28, 8)
        default: (7, 40, 13.4)
        }
        if o.kind == .fog && self != .wash { return .fog }
        if t < low { return .cold }
        if t > high { return .hot }
        if (h.gustMs ?? 0) >= gust { return .windy }
        return nil
    }

    public enum Reason: Sendable, Hashable { case unknown, light, dark, rain, cloud, fog, cold, hot, windy, busy, alert }
}

/// The answer to "Find a time": the stretches that suit, the best of them, and why the rest do not.
public struct FoundTime: Sendable, Hashable {
    public var activity: Activity
    /// The best stretch, and how much of it to use.
    public var start: Date?
    public var goodUntil: Date?
    /// The same day's half hours, and whether each suits.
    public var cells: [Bool]
    public var head: String
    public var body: String
}

extension Day {
    /// The best stretch for an activity between two times, at home.
    public func find(_ a: Activity, from: Date, to: Date) -> FoundTime {
        let f = forecast(timeline.home)
        let p = timeline.home.lngLat
        let step: TimeInterval = 1800
        var cells: [Bool] = []
        var reasons: [Activity.Reason: Int] = [:]
        var best: (at: Date, n: Int)?
        var run: (at: Date, n: Int)?
        func close() {
            if let r = run, Double(r.n) * step >= a.length, r.n > (best?.n ?? 0) { best = r }
            run = nil
        }
        var t = from
        while t < to {
            var why: Activity.Reason?
            if t < now {
                why = .busy
            } else {
                why = f?.hour(at: t).map { a.suits($0, sun: Sun.altitude(t.addingTimeInterval(step / 2), at: p)) } ?? .unknown
                if why == nil, let w = alert(at: timeline.home, from: t, to: t.addingTimeInterval(step)), w.severity >= .hazardous { why = .alert }
                if why == nil, a.needsYou, timeline.busy(from: t, to: t.addingTimeInterval(step)) { why = .busy }
                if let why { reasons[why, default: 0] += 1 }
            }
            cells.append(why == nil)
            if why == nil { run = (run?.at ?? t, (run?.n ?? 0) + 1) } else { close() }
            t += step
        }
        close()
        if let b = best, let h = f?.hour(at: b.at) {
            let until = b.at.addingTimeInterval(Double(b.n) * step)
            let o = Outside(h)
            var body = "\(o.detail(temps, units)) \(a.whyGood) until \(clock(until))."
            if let w = alert(at: timeline.home, from: b.at, to: until) { body += " " + line(w, at: b.at) }
            switch alertState(timeline.home) {
            case .known: break
            case .checking, .failed, .outsideUS: body += " Official alerts were not checked."
            }
            return FoundTime(activity: a, start: b.at, goodUntil: until, cells: cells, head: clock(b.at) + ".", body: body)
        }
        return FoundTime(activity: a, start: nil, goodUntil: nil, cells: cells, head: "No good time.", body: Self.reason(a, reasons))
    }

    private static func reason(_ a: Activity, _ r: [Activity.Reason: Int]) -> String {
        // Darkness is not news, except when it is all there is.
        let main = r.filter { $0.key != .dark && $0.key != .light }.max { ($0.value, "\($0.key)") < ($1.value, "\($1.key)") }?.key
        switch main {
        case .unknown: return "The forecast for these hours could not be read."
        case .rain: return "Rain or snow is likely in most of the hours that would suit."
        case .cloud: return "Cloud covers the sky while it is dark."
        case .fog: return "Fog is forecast in most of the hours that would suit."
        case .alert: return "An official watch or warning covers the hours that would suit."
        case .cold: return "It is too cold in the daylight hours."
        case .hot: return "It is too hot in the daylight hours."
        case .windy: return "It is too windy in the daylight hours."
        case .busy: return "The hours that would suit are taken by your plans."
        default: return a == .stars ? "It is not dark enough in these hours." : "There is not enough daylight left."
        }
    }
}

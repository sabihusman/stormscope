import Foundation

// What to say about each moment of the day: one short thing to do, and why. Rules that hold throughout:
// - Nothing is called safe or clear. The best that is said is what the forecast shows, and only when it was read.
// - A missing forecast, alert check or drive check is said, never passed over.
// - A later hour is a forecast, and its sentence carries the chance of rain.

extension PlaceForecast {
    /// The hour that contains `t`, or nil outside the forecast.
    public func hour(at t: Date) -> HourPoint? {
        guard let h = hourly.last(where: { $0.time <= t }), t.timeIntervalSince(h.time) < 3600 else { return nil }
        return h
    }

    /// The hours that overlap a stretch of time, or nil when the forecast does not cover all of it.
    public func hours(from a: Date, to b: Date) -> [HourPoint]? {
        guard hour(at: a) != nil, hour(at: max(a, b.addingTimeInterval(-1))) != nil else { return nil }
        return hourly.filter { $0.time < max(b, a.addingTimeInterval(1)) && $0.time.addingTimeInterval(3600) > a }
    }
}

/// What it is like outside in one hour.
public struct Outside: Sendable, Hashable {
    /// From worst to best for a person on foot.
    public enum Kind: Int, Sendable, Comparable {
        case unknown = 0, storm, ice, snow, rain, maybeRain, fog, wind, heat, cold, dry
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    public var kind: Kind
    /// "Light rain", "Clear".
    public var word: String
    public var tempC: Double?
    public var feelsC: Double?
    public var chance: Double?
    public var gustMs: Double?

    public init(_ h: HourPoint?) {
        guard let h, h.precipMm != nil || h.precipProb != nil, let temp = h.tempC else {
            kind = .unknown
            word = "No forecast"
            tempC = h?.tempC
            return
        }
        tempC = temp
        feelsC = h.apparentC
        chance = h.precipProb
        gustMs = h.gustMs
        let feels = h.apparentC ?? temp
        let snowCode = h.code.map { (71...77).contains($0) || $0 == 85 || $0 == 86 } ?? false
        let wet = DaySummary.isWet(h) || WMO.isFalling(h.code)
        // A code for something falling with next to no chance of it is not worth an umbrella.
        let falling = wet && !((h.precipProb ?? 100) < 25 && (h.precipMm ?? 0) < 0.2)
        if falling, let c = h.code, c >= 95 {
            kind = .storm
        } else if falling, snowCode || (!WMO.isFalling(h.code) && temp <= 0) {
            kind = .snow
        } else if falling, temp <= 1 || h.code.map({ [56, 57, 66, 67].contains($0) }) == true {
            kind = .ice
        } else if falling {
            kind = .rain
        } else if (h.precipProb ?? 0) >= 25 {
            kind = .maybeRain
        } else if h.code == 45 || h.code == 48 {
            kind = .fog
        } else if (h.gustMs ?? 0) >= 13.4 { // 30 mph
            kind = .wind
        } else if feels >= 32 {
            kind = .heat
        } else if feels <= -9 {
            kind = .cold
        } else {
            kind = .dry
        }
        switch kind {
        case .ice where !(h.code.map { [56, 57, 66, 67].contains($0) } ?? false): word = "Rain near freezing"
        case .rain, .storm, .snow, .ice:
            let likely = kind == .snow ? "Snow likely" : "Rain likely"
            word = WMO.isFalling(h.code) ? WMO.describe(h.code, isDay: h.isDay).label : likely
        default: word = h.code.map { WMO.isFalling($0) ? "Cloudy" : WMO.describe($0, isDay: h.isDay).label } ?? "Dry"
        }
    }

    public var isWet: Bool { [.storm, .ice, .snow, .rain].contains(kind) }

    /// How much it matters to someone on foot.
    public var severity: Condition.Severity {
        switch kind {
        case .storm, .ice: .severe
        case .snow: .hazardous
        case .heat: (feelsC ?? 0) >= 38 ? .hazardous : .caution
        case .cold: (feelsC ?? 0) <= -25 ? .hazardous : .caution
        case .rain, .fog, .wind, .unknown: .caution
        case .maybeRain, .dry: .clear
        }
    }

    /// One thing to do about it, for someone who will be out in it.
    public var action: String {
        switch kind {
        case .unknown: "No forecast for this"
        case .storm: "Stay inside"
        case .ice: "Wear grips"
        case .snow: "Wear boots"
        case .rain: "Take an umbrella"
        case .maybeRain: "Maybe an umbrella"
        case .fog: "Be easy to see"
        case .wind: "Hold on to your hat"
        case .heat: "Take water"
        case .cold: "Wrap up warm"
        case .dry:
            switch feelsC ?? tempC ?? 15 {
            case ..<3: "Wear a warm coat"
            case ..<12: "Take a jacket"
            default: "No coat needed"
            }
        }
    }

    /// "Light rain, 34°, 60% chance." with what makes it hard: the feel, the gusts.
    public func detail(_ temps: TempStyle, _ units: Units) -> String {
        guard kind != .unknown else { return "The forecast has no value for this hour." }
        var s = "\(word), \(temps.shortText(tempC))"
        if let c = chance, c >= 10, kind != .fog { s += ", \(Int(c.rounded()))% chance of \(kind == .snow ? "snow" : "rain")" }
        s += "."
        if kind == .ice { s += " Steps and paths may be icy." }
        if let f = feelsC, let t = tempC, abs(f - t) >= 4, kind == .cold || kind == .heat || kind == .dry { s += " Feels like \(temps.shortText(f))." }
        if let g = gustMs, g >= 13.4 { s += " Gusts to \(units.speed(g))." }
        return s
    }
}

/// What is known about a drive: its weather at the planned time and at others, and what could not be checked.
public struct DriveCheck: Sendable, Hashable {
    public var option: DepartureOption
    /// The same drive at other times of the day.
    public var others: [DepartureOption]
    /// "weather warnings", "road sensors in IA": what could not be read.
    public var unchecked: [String]
    /// A road sensor near the route reports ice now, close enough to the time of the drive to count.
    public var sensorIce: String?
    public var checkedAt: Date

    public init(option: DepartureOption, others: [DepartureOption] = [], unchecked: [String] = [], sensorIce: String? = nil, checkedAt: Date = .now) {
        self.option = option
        self.others = others
        self.unchecked = unchecked
        self.sensorIce = sensorIce
        self.checkedAt = checkedAt
    }
}

public enum LegState: Sendable, Hashable {
    case checking
    case failed(String)
    case ready(DriveCheck)
}

/// An alert at a place, with the time it covers.
public struct DayAlert: Sendable, Hashable {
    public var event: String
    public var from: Date?
    public var to: Date?

    public init(event: String, from: Date?, to: Date?) {
        self.event = event
        self.from = from
        self.to = to
    }

    public init(_ a: NwsAlert) { self.init(event: a.event, from: a.onset, to: a.ends ?? a.expires) }

    public var severity: Condition.Severity {
        if event.hasSuffix("Warning") { return .severe }
        if event.hasSuffix("Watch") { return .hazardous }
        return event.hasSuffix("Advisory") ? .caution : .clear
    }

    public func covers(_ a: Date, _ b: Date) -> Bool { (from ?? .distantPast) < b && a < (to ?? .distantFuture) }

    /// What to do about the few warnings that leave no time to read on.
    var action: String? {
        switch event {
        case "Tornado Warning": "Take shelter now"
        case "Flash Flood Warning": "Keep off flooded roads"
        case "Severe Thunderstorm Warning": "Get inside"
        default: nil
        }
    }
}

/// Everything known about one day, and what it says.
public struct Day: Sendable {
    /// The alerts at a place: found, or why they are not known.
    public enum AlertState: Sendable, Hashable { case known([DayAlert]), checking, failed, outsideUS }

    public struct Advice: Sendable, Hashable {
        public enum Tone: Sendable, Hashable { case good, caution, bad, unknown }
        /// "10:15 AM, drive to Iowa City"
        public var kicker: String
        /// The one thing to do or know.
        public var head: String
        public var body: String
        public var tone: Tone
        /// The plan this is about, when moving it would help.
        public var planID: String?
        public var severity: Condition.Severity

        public init(kicker: String, head: String, body: String, tone: Tone, planID: String? = nil, severity: Condition.Severity = .clear) {
            self.kicker = kicker
            self.head = head
            self.body = body
            self.tone = tone
            self.planID = planID
            self.severity = severity
        }
    }

    /// How the person reads numbers and times.
    public struct Style: Sendable {
        public var units: Units
        public var temps: TempStyle
        public var clock: @Sendable (Date) -> String

        public init(units: Units, temps: TempStyle, clock: @escaping @Sendable (Date) -> String) {
            self.units = units
            self.temps = temps
            self.clock = clock
        }
    }

    public var timeline: DayTimeline
    public var forecasts: [String: PlaceForecast]
    public var alerts: [String: AlertState]
    public var drives: [String: LegState]
    public var now: Date
    /// Where the day shown begins to matter: now, or the morning of a later day.
    public var from: Date
    public var units: Units
    public var temps: TempStyle
    public var clock: @Sendable (Date) -> String

    public init(timeline: DayTimeline, forecasts: [String: PlaceForecast], alerts: [String: AlertState], drives: [String: LegState], now: Date, from: Date? = nil,
                style: Style) {
        self.timeline = timeline
        self.forecasts = forecasts
        self.alerts = alerts
        self.drives = drives
        self.now = now
        self.from = max(now, from ?? now)
        units = style.units
        temps = style.temps
        clock = style.clock
    }

    /// Places within about a kilometre share one forecast (its grid is coarser than that).
    public static func key(_ p: LngLat) -> String { "\(fixed(p.lat, 2)),\(fixed(p.lng, 2))" }

    public func forecast(_ p: Place) -> PlaceForecast? { forecasts[Self.key(p.lngLat)] }
    public func outside(_ t: Date, at p: Place) -> Outside { Outside(forecast(p)?.hour(at: t)) }
    func alertState(_ p: Place) -> AlertState { alerts[Self.key(p.lngLat)] ?? .checking }

    /// The worst alert at a place over a stretch of time.
    func alert(at p: Place, from a: Date, to b: Date) -> DayAlert? {
        guard case .known(let l) = alertState(p) else { return nil }
        return l.filter { $0.severity > .clear && $0.covers(a, b) }.max { $0.severity < $1.severity }
    }

    /// "Winter Storm Warning until 6 PM."
    func line(_ a: DayAlert, at t: Date) -> String {
        if let f = a.from, f > t { return "\(a.event) from \(when(f))." }
        return a.to.map { "\(a.event) until \(when($0))." } ?? "\(a.event)."
    }

    /// The time, with the weekday when it is not the day shown.
    public func when(_ t: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = forecast(timeline.home)?.timeZone ?? .current
        let day = timeline.plans.first?.start ?? from
        guard !cal.isDate(t, inSameDayAs: day) else { return clock(t) }
        if cal.isDate(day, inSameDayAs: now), let next = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(t, inSameDayAs: next) { return "\(clock(t)) tomorrow" }
        cal.locale = Locale(identifier: "en_US")
        return "\(cal.shortWeekdaySymbols[cal.component(.weekday, from: t) - 1]) \(clock(t))"
    }

    // MARK: One moment

    public func advice(at t: Date) -> Advice {
        let m = timeline.moment(t)
        if let leg = m.leg { return leg.mode == .drive ? drive(leg, at: t) : walk(leg, at: t) }
        if let p = m.plan { return self.plan(p, at: t) }
        return free(m, at: t)
    }

    private func at(_ t: Date, _ what: String) -> String { "\(clock(t)), \(what)" }
    private func name(_ p: Place) -> String { p.name.components(separatedBy: ",")[0] }
    private func isHome(_ p: Place) -> Bool { DayTimeline.same(p, timeline.home) }

    private func walk(_ l: DayLeg, at t: Date) -> Advice {
        let kicker = at(t, l.isHome ? "walk back" : "walk to \(planTitle(l.planID) ?? name(l.to))")
        return onFoot(kicker, t, l.to, l.depart, l.arrive, planID: l.planID)
    }

    private func planTitle(_ id: String?) -> String? { id.flatMap { i in timeline.plans.first { $0.id == i }?.title } }

    /// Out in it: what to take or wear, by the worst hour of the stretch.
    private func onFoot(_ kicker: String, _ t: Date, _ p: Place, _ a: Date, _ b: Date, planID: String?) -> Advice {
        guard let hours = forecast(p)?.hours(from: a, to: b) else { return missing(kicker, p) }
        let o = hours.map { Outside($0) }.min { $0.kind < $1.kind } ?? Outside(nil)
        guard o.kind != .unknown else { return missing(kicker, p) }
        let w = alert(at: p, from: a, to: b)
        if let w, w.severity >= o.severity, w.severity >= .hazardous {
            return Advice(kicker: kicker, head: (w.action ?? (o.severity > .clear ? o.action : w.event)) + ".", body: "\(line(w, at: t)) \(o.detail(temps, units))", tone: .bad, planID: planID, severity: w.severity)
        }
        // A lesser alert does not change what to do, but it is said.
        let also = w.map { " \(line($0, at: t))" } ?? ""
        return Advice(kicker: kicker, head: o.action + ".", body: o.detail(temps, units) + also, tone: tone(o.severity), planID: o.severity >= .caution ? planID : nil, severity: o.severity)
    }

    private func missing(_ kicker: String, _ p: Place) -> Advice {
        Advice(kicker: kicker, head: "No forecast for this.", body: "The weather in \(name(p)) for this time could not be read.", tone: .unknown, planID: nil)
    }

    private func tone(_ s: Condition.Severity) -> Advice.Tone {
        if s >= .hazardous { return .bad }
        return s == .caution ? .caution : .good
    }

    private func plan(_ p: DayPlan, at t: Date) -> Advice {
        let place = p.place ?? timeline.home
        let kicker = at(t, p.title)
        var a: Advice
        if p.isOutdoors {
            a = onFoot(kicker, t, place, p.start, p.end, planID: p.id)
            if a.tone == .good, a.head == "No coat needed." { a.head = "Good for this." }
        } else {
            let o = outside(t, at: place)
            guard o.kind != .unknown else { return missing(kicker, place) }
            // Indoors: what matters is leaving again.
            let leave = p.end
            let after = forecast(place)?.hour(at: leave).map { Outside($0) }
            if let w = alert(at: place, from: t, to: p.end), w.severity == .severe {
                a = Advice(kicker: kicker, head: (w.action ?? w.event) + ".", body: "\(line(w, at: t)) Outside: \(lower(o.detail(temps, units)))", tone: .bad, planID: nil)
            } else if let after, after.isWet {
                a = Advice(kicker: kicker, head: "\(after.word) when you leave.", body: "At \(clock(leave)): \(lower(after.detail(temps, units)))", tone: tone(after.severity), planID: nil)
            } else {
                let head = switch after?.kind {
                case nil, .unknown: "Outside: \(lower(o.word))."
                case .maybeRain: "Maybe rain when you leave."
                case .fog: "Fog when you leave."
                case .wind: "Windy when you leave."
                case .cold: "Very cold when you leave."
                case .heat: "Hot when you leave."
                default: "Dry when you leave."
                }
                a = Advice(kicker: kicker, head: head, body: "Outside: \(lower(o.detail(temps, units)))", tone: .good, planID: nil)
            }
        }
        if let u = p.unknownPlace { a.body += " There is no map position for \(u), so this is the weather in \(name(timeline.home))." }
        return a
    }

    private func lower(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }

    private func free(_ m: DayTimeline.Moment, at t: Date) -> Advice {
        let kicker = at(t, isHome(m.place) ? "in \(name(m.place))" : "near \(name(m.place))")
        let o = outside(t, at: m.place)
        let outsideText = o.kind == .unknown ? "The weather for this time could not be read." : "Outside: \(lower(o.detail(temps, units)))"
        let w = alert(at: m.place, from: t, to: t.addingTimeInterval(60))
        let head: String
        if let w, w.severity == .severe {
            head = (w.action ?? w.event) + "."
        } else if let n = m.next, let nextAt = m.nextAt {
            let trip = timeline.leg(to: n)
            head = trip != nil && nextAt.timeIntervalSince(t) <= 3600 ? "Leave at \(clock(nextAt))." : "Free until \(clock(nextAt))."
        } else if timeline.plans.isEmpty {
            head = o.kind == .unknown ? "No forecast for this." : o.word + "."
        } else if t < (timeline.plans.first?.start ?? t) {
            head = "Nothing planned yet."
        } else {
            head = "Nothing more planned."
        }
        return Advice(kicker: kicker, head: head, body: (w.map { line($0, at: t) + " " } ?? "") + outsideText,
                      tone: o.kind == .unknown ? .unknown : w.map { tone($0.severity) } ?? .good, planID: nil)
    }

    private func drive(_ l: DayLeg, at t: Date) -> Advice {
        let kicker = at(t, l.isHome ? "drive back" : "drive to \(name(l.to))")
        let (head, body, tone) = driveSays(l)
        return Advice(kicker: kicker, head: head, body: body, tone: tone, planID: tone == .good ? nil : l.planID)
    }

    /// What a drive says: the headline of its weather, the alerts, and what was not checked.
    func driveSays(_ l: DayLeg) -> (String, String, Advice.Tone) {
        guard case .ready(let c)? = drives[l.id] else {
            if case .failed(let why)? = drives[l.id] { return ("This drive could not be checked.", why, .unknown) }
            return ("Checking this drive.", "Reading the weather along the way.", .unknown)
        }
        var notes: [String] = []
        let gap = c.unchecked.isEmpty ? nil : "Not checked: \(c.unchecked.joined(separator: ", "))."
        let weather = TripStory.headline(c.option.stretches) ?? "No forecast for this drive"
        if let s = c.sensorIce { notes.append(s) }
        for a in c.option.alerts.prefix(2) { notes.append("\(a.event) until \(when(a.validTo)).") }
        if let gap { notes.append(gap) }
        if c.option.severity == .clear && c.option.hasWholeForecast {
            // The forecast says fair; nothing is said about the road itself.
            if l.depart > now { notes.append("This is a forecast; road sensors only report now.") }
            return (weather + ".", notes.joined(separator: " "), gap == nil ? .good : .unknown)
        }
        return (weather + ".", notes.joined(separator: " "), c.option.hasWholeForecast ? self.tone(c.option.severity) : .unknown)
    }

    // MARK: The whole day

    /// Something in the day the weather gets in the way of.
    public struct Issue: Sendable, Hashable {
        public var severity: Condition.Severity
        public var at: Date
        public var head: String
        public var body: String
        /// The plan that would have to move; nil when it cannot help.
        public var planID: String?
    }

    /// What the weather gets in the way of, from now on, worst first.
    public var issues: [Issue] {
        var out: [Issue] = []
        for l in timeline.legs where l.arrive > from {
            if l.mode == .walk {
                add(&out, onFoot("", l.depart, l.to, l.depart, l.arrive, planID: l.planID), at: l.depart, title: l.isHome ? "Walk back" : "Walk to \(planTitle(l.planID) ?? name(l.to))")
            } else if case .ready(let c)? = drives[l.id], c.option.severity > .clear, !(c.option.severity == .caution && c.option.worstS < 900) || !c.option.hasWholeForecast {
                let (head, body, _) = driveSays(l)
                let whom = l.isHome ? "\(clock(l.depart)) drive back" : "\(clock(l.depart)) drive to \(name(l.to))"
                out.append(Issue(severity: c.option.severity, at: l.depart, head: head, body: body.isEmpty ? "\(whom)." : "\(whom). \(body)", planID: l.planID))
            }
        }
        for p in timeline.plans where p.end > from && p.isOutdoors {
            add(&out, onFoot("", p.start, p.place ?? timeline.home, p.start, p.end, planID: p.id), at: p.start, title: p.title)
        }
        return out.sorted { ($1.severity, $0.at) < ($0.severity, $1.at) }
    }

    private func add(_ out: inout [Issue], _ a: Advice, at t: Date, title: String? = nil) {
        guard a.tone == .caution || a.tone == .bad else { return }
        let head = a.head.hasSuffix(".") ? String(a.head.dropLast()) : a.head
        out.append(Issue(severity: a.severity, at: t, head: "\(head) at \(clock(t)).", body: title.map { "\($0): \(lower(a.body))" } ?? a.body, planID: a.planID))
    }

    /// What was not read, in plain words: the day's best line depends on it being empty.
    public var gaps: [String] {
        var out: [String] = []
        var places: [Place] = [timeline.home]
        for p in timeline.plans.compactMap(\.place) where !places.contains(where: { Self.key($0.lngLat) == Self.key(p.lngLat) }) { places.append(p) }
        let missing = places.filter { forecast($0) == nil }
        if !missing.isEmpty { out.append("the forecast for " + missing.map(name).joined(separator: " and ")) }
        let states = places.map(alertState)
        if states.contains(.failed) { out.append("official alerts") }
        if states.contains(.outsideUS) { out.append("official alerts outside the US") }
        for l in timeline.legs where l.mode == .drive && l.arrive > now {
            switch drives[l.id] {
            case .ready(let c): for u in c.unchecked where !out.contains(u) { out.append(u) }
            case .failed: out.append(l.isHome ? "the drive back" : "the drive to \(name(l.to))")
            case .checking, nil: break
            }
        }
        return out
    }

    /// What is being read right now: not an all-clear, and not a failure either.
    public var checking: [String] {
        var places: [Place] = [timeline.home]
        places += timeline.plans.compactMap(\.place)
        var out = places.map(alertState).contains(.checking) ? ["official alerts"] : []
        for l in timeline.legs where l.mode == .drive && l.arrive > now {
            switch drives[l.id] {
            case .checking, nil: out.append(l.isHome ? "the drive back" : "the drive to \(name(l.to))")
            default: break
            }
        }
        return out
    }

    private func list(_ s: [String]) -> String { s.count < 2 ? s.first ?? "" : s.dropLast().joined(separator: ", ") + " and " + s.last! }

    /// What the forecast shows for the place until `end`; nil when any of it is missing.
    private func dayLine(to end: Date) -> String? {
        let hours = (forecast(timeline.home)?.hourly ?? []).filter { $0.time.addingTimeInterval(3600) > from && $0.time < end }
        // Hours the forecast has no rain for are not dry hours.
        guard !hours.isEmpty, hours.allSatisfy({ Outside($0).kind != .unknown }) else { return nil }
        return DaySummary.sentence(hours: hours, isToday: from == now, hourText: clock)
    }

    /// The day in one line: the worst thing in it, or what the forecast shows when there is nothing.
    public func overview(kicker: String, end: Date) -> Advice {
        let issue = issues.first
        // What the drive's own line already says was not checked is not said twice.
        let rest = gaps.filter { g in issue?.body.contains(g) != true }
        let gapText = [rest.isEmpty ? "" : "Not checked: \(rest.joined(separator: ", ")).", checking.isEmpty ? "" : "Still checking \(checking.count > 2 ? "\(checking.count) more things" : list(checking))."].filter { !$0.isEmpty }.joined(separator: " ")
        let unread = !gaps.isEmpty || !checking.isEmpty
        let start = from
        let local = alert(at: timeline.home, from: start, to: max(end, start))
        if let w = local, w.severity >= (issue?.severity ?? .caution), w.severity >= .hazardous || issue == nil {
            let more = (issue.map { " \($0.head) \($0.body)" } ?? dayLine(to: end).map { " \($0)" } ?? "") + (gapText.isEmpty ? "" : " " + gapText)
            return Advice(kicker: kicker, head: (w.covers(now, now.addingTimeInterval(1)) && from == now ? w.action : nil).map { $0 + "." } ?? line(w, at: from),
                          body: ((w.action == nil ? "In \(name(timeline.home))." : line(w, at: from)) + more).trimmingCharacters(in: .whitespaces), tone: tone(w.severity), planID: issue?.planID)
        }
        if let i = issue {
            return Advice(kicker: kicker, head: i.head, body: [i.body, gapText].filter { !$0.isEmpty }.joined(separator: " "), tone: tone(i.severity), planID: i.planID)
        }
        guard let f = forecast(timeline.home) else {
            return Advice(kicker: kicker, head: "The forecast could not be read.", body: gapText, tone: .unknown, planID: nil)
        }
        let hours = f.hourly.filter { $0.time.addingTimeInterval(3600) > start && $0.time < end }
        let sentence = DaySummary.sentence(hours: hours, isToday: from == now, hourText: clock)
        // Hours the forecast has no rain for are not dry hours.
        let whole = !hours.isEmpty && hours.allSatisfy { Outside($0).kind != .unknown }
        let hasPlans = timeline.plans.contains { $0.end > from }
        if !whole { return Advice(kicker: kicker, head: "Part of the forecast is missing.", body: gapText, tone: .unknown, planID: nil) }
        if hasPlans && !unread {
            return Advice(kicker: kicker, head: "No bad weather forecast for your plans.", body: sentence.map { "In \(name(timeline.home)): \(lower($0))" } ?? "", tone: .good, planID: nil)
        }
        return Advice(kicker: kicker, head: sentence ?? "No forecast for the rest of the day.", body: gapText, tone: unread ? .unknown : .good, planID: nil)
    }
}

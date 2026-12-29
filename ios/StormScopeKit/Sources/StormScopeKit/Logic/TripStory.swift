import Foundation

// What a drive is like, in a few plain words: the forecast at up to 120 points of the route becomes a handful of
// stretches ("Fair", "Rain", "Snow"), and the stretches become one headline. Nothing worse than what is shown is ever
// folded away: a short stretch only joins a neighbour that is at least as bad.

/// A part of the drive with one kind of weather.
public struct TripStretch: Sendable, Hashable, Identifiable {
    public var id: Int { first }
    /// "Fair", "Rain", "Snow and possible ice"…
    public var name: String
    public var condition: Condition
    /// The samples it covers (indices, both included).
    public var first: Int
    public var last: Int
    public var start: Date
    public var end: Date
    public var startDistM: Double
    public var endDistM: Double
    /// Short breaks of better weather were folded in.
    public var onAndOff = false
    /// Other bad weather folded in ("Low visibility"), so it is still named.
    public var also: [String] = []

    public var severity: Condition.Severity { condition.severity }
    public var duration: TimeInterval { end.timeIntervalSince(start) }
    /// "Rain, on and off".
    public var title: String { onAndOff ? "\(name), on and off" : name }
}

public enum TripStory {
    /// More stretches than this and the short ones are folded in harder.
    static let maxStretches = 4

    /// A condition in one or two plain words. Snow near freezing is classed as possible ice; it is still named as snow.
    public static func name(_ c: Condition, _ s: JourneySample) -> String {
        switch c.code {
        case "clear": return "Fair"
        case "rain": return "Rain"
        case "heavy-rain": return c.severity == .severe ? "Very heavy rain" : "Heavy rain"
        case "snow": return "Snow"
        case "heavy-snow": return "Heavy snow"
        case "ice":
            if c.label.hasPrefix("Icy") { return "Icy road" }
            let snowing = (s.snowCm ?? 0) > 0 || s.weatherCode.map { [71, 73, 75, 77, 85, 86].contains($0) } == true
            return snowing ? "Snow and possible ice" : "Possible ice"
        case "fog": return c.severity == .hazardous ? "Low visibility" : "Fog"
        case "wind": return c.severity == .hazardous ? "Damaging gusts" : "Strong gusts"
        case "storm": return "Thunderstorms"
        default: return c.label
        }
    }

    /// - Parameter conditions: the condition at each sample (the forecast merged with the road sensors).
    public static func stretches(_ samples: [JourneySample], conditions: [Condition]) -> [TripStretch] {
        guard !samples.isEmpty, samples.count == conditions.count else { return [] }
        var out: [TripStretch] = []
        for (i, s) in samples.enumerated() {
            let next = i + 1 < samples.count ? samples[i + 1] : s
            let n = name(conditions[i], s)
            if let p = out.last, p.name == n {
                out[out.count - 1].last = i
                out[out.count - 1].end = next.eta
                out[out.count - 1].endDistM = next.distM
            } else {
                out.append(TripStretch(name: n, condition: conditions[i], first: i, last: i, start: s.eta, end: next.eta,
                                       startDistM: s.distM, endDistM: next.distM))
            }
        }
        // Under a quarter of an hour always folds; up to half an hour when the list would still be long. Never more: a
        // longer break is real.
        for limit in [900.0, 1200, 1800] {
            if limit > 900 && out.count <= maxStretches { break }
            fold(&out, shorterThan: limit)
        }
        return out
    }

    /// Joins every stretch shorter than `limit` to a neighbour at least as bad (the worse one, then the longer one).
    private static func fold(_ s: inout [TripStretch], shorterThan limit: TimeInterval) {
        while true {
            var pick: (from: Int, to: Int)?
            for i in s.indices where s[i].duration < limit && (pick == nil || s[i].duration < s[pick!.from].duration) {
                let near = [i - 1, i + 1].filter { s.indices.contains($0) && s[$0].severity >= s[i].severity }
                if let to = near.max(by: { (s[$0].severity, s[$0].duration) < (s[$1].severity, s[$1].duration) }) { pick = (i, to) }
            }
            guard let (from, to) = pick else { return }
            let gone = s[from]
            s[to] = joined(s[min(from, to)], s[max(from, to)], keeping: s[to])
            for n in (gone.severity > .clear ? [gone.name] : []) + gone.also where n != s[to].name && !s[to].also.contains(n) { s[to].also.append(n) }
            s.remove(at: from)
            // The stretches either side may now be the same weather: one stretch, with a break in it.
            var k = 0
            while k + 1 < s.count {
                if s[k].name == s[k + 1].name {
                    var j = joined(s[k], s[k + 1], keeping: s[k])
                    j.onAndOff = s[k].onAndOff || s[k + 1].onAndOff || gone.severity < j.severity
                    j.also = s[k].also + s[k + 1].also.filter { !s[k].also.contains($0) }
                    s[k] = j
                    s.remove(at: k + 1)
                } else {
                    k += 1
                }
            }
        }
    }

    private static func joined(_ a: TripStretch, _ b: TripStretch, keeping k: TripStretch) -> TripStretch {
        var out = k
        out.first = a.first
        out.last = b.last
        out.start = a.start
        out.end = b.end
        out.startDistM = a.startDistM
        out.endDistM = b.endDistM
        return out
    }

    /// The drive in one line, from its worst weather: "Snow for the last 1 h 30 min", "Fair all the way", "Ice for the
    /// first 1 h 30 min, very heavy rain for the last 1 h 35 min". Stretches of the worst weather that touch are one
    /// run, and the kinds of ice are one thing here ("Ice"): the list below still tells them apart.
    /// A part with no forecast is always said, whatever the rest is like.
    public static func headline(_ s: [TripStretch]) -> String? {
        let gaps = s.filter { $0.condition == .noForecast }
        guard !gaps.isEmpty else { return knownHeadline(s) }
        let known = s.filter { $0.condition != .noForecast }
        guard !known.isEmpty else { return "No forecast for this drive" }
        let missing = duration(gaps.reduce(0) { $0 + $1.duration })
        if known.allSatisfy({ $0.severity == .clear }) { return "Fair where there is a forecast; none for \(missing) of the drive" }
        return (knownHeadline(s.map { x in
            var y = x
            if x.condition == .noForecast { y.condition.severity = .clear }
            return y
        }) ?? "") + "; no forecast for \(missing) of the drive"
    }

    private static func knownHeadline(_ s: [TripStretch]) -> String? {
        guard let worst = s.map(\.severity).max(), let begin = s.first?.start, let end = s.last?.end else { return nil }
        if worst == .clear { return "Fair all the way" }
        let bad = s.indices.filter { s[$0].severity == worst }
        var runs: [[Int]] = []
        for i in bad {
            if let l = runs.last?.last, l == i - 1 { runs[runs.count - 1].append(i) } else { runs.append([i]) }
        }
        let name = { (r: [Int]) in family(r.map { s[$0].name }) }
        let length = { (r: [Int]) in r.reduce(0) { $0 + s[$1].duration } }
        let total = length(bad)
        /// One run with where it falls: "Snow for the last 1 h 30 min".
        let phrase = { (r: [Int]) -> String in
            let what = name(r)
            let t = length(r)
            let what2 = r.count == 1 && s[r[0]].onAndOff ? "\(what) on and off" : what
            if t >= end.timeIntervalSince(begin) * 0.95 { return "\(what2) the whole way" }
            if r.first == 0 { return "\(what2) for the first \(duration(t))" }
            if r.last == s.count - 1 { return t < 60 ? "\(what) as you arrive" : "\(what2) for the last \(duration(t))" }
            return "\(what2) for \(duration(t)) on the way"
        }
        if runs.count == 1 { return phrase(runs[0]) }
        let names = runs.map(name)
        if Set(names).count == 1 { return "\(names[0]) on and off, about \(duration(total)) in all" }
        // Ice in one place and snow with possible ice in another is still ice coming and going.
        if runs.allSatisfy({ r in r.allSatisfy { iceNames.contains(s[$0].name) } }) { return "Ice on and off, about \(duration(total)) in all" }
        if runs.count == 2 {
            let second = phrase(runs[1])
            return "\(phrase(runs[0])), \(second.prefix(1).lowercased() + second.dropFirst())"
        }
        return "\(list(names, most: 2)) in \(runs.count) stretches, about \(duration(total)) in all"
    }

    static let iceNames: Set<String> = ["Possible ice", "Icy road", "Snow and possible ice"]

    /// One name for stretches that touch: their own when they share it, "Ice" for any mix of the kinds of ice, else a list.
    static func family(_ names: [String]) -> String {
        let d = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if d.count == 1 { return d[0] }
        if d.allSatisfy(iceNames.contains) { return "Ice" }
        return list(d, most: 2)
    }

    /// The same drive in order: "Fair to Iowa City, rain to Davenport, then snow to Chicago." Only for 2 to 4 stretches;
    /// one needs no story, and more is what the list is for.
    /// - Parameter town: the town where stretch `i` ends, if known; otherwise its clock time is used.
    public static func story(_ s: [TripStretch], town: (Int) -> String?, clock: (Date) -> String) -> String? {
        guard (2...4).contains(s.count) else { return nil }
        let parts = s.indices.map { i -> String in
            let what = i == 0 ? s[i].name : s[i].name.prefix(1).lowercased() + s[i].name.dropFirst()
            return what + (town(i).map { " to \($0)" } ?? " until \(clock(s[i].end))")
        }
        return parts.dropLast().joined(separator: ", ") + ", then " + parts.last! + "."
    }

    /// "Rain", "Rain and strong gusts", "Rain, fog and strong gusts"; with `most`, "Rain, fog and more".
    static func list(_ names: [String], most: Int = .max) -> String {
        var d: [String] = []
        for n in names where !d.contains(n) { d.append(n) }
        if d.count > most { d = Array(d.prefix(most)) + ["more"] }
        d = d.enumerated().map { $0.offset == 0 ? $0.element : $0.element.prefix(1).lowercased() + $0.element.dropFirst() }
        guard d.count > 1 else { return d.first ?? "" }
        // "Snow and possible ice" already has its "and".
        if d.contains(where: { $0.contains(" and ") }) { return d.joined(separator: ", ") }
        return d.dropLast().joined(separator: ", ") + " and " + d.last!
    }

    /// To the nearest 5 minutes (the forecast is no finer): "40 min", "1 h 30 min", "2 h".
    public static func duration(_ t: TimeInterval) -> String {
        let m = max(5, Int((t / 300).rounded()) * 5)
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }
}

// MARK: - When to leave

/// The same drive at another departure time.
public struct DepartureOption: Sendable, Hashable, Identifiable {
    public var id: Date { departure }
    public var departure: Date
    public var arrival: Date
    public var stretches: [TripStretch]
    /// NWS / SPC warnings, watches and advisories you would be inside.
    public var alerts: [Hazard]
    /// The worse of the weather and the alerts.
    public var severity: Condition.Severity
    /// Seconds spent in the worst of it.
    public var worstS: Double
    /// Seconds inside the worst of the alerts.
    var alertS: Double = 0

    /// False when some of the drive has no forecast.
    public var hasWholeForecast: Bool {
        !stretches.contains { $0.condition == .noForecast || $0.also.contains(Condition.noForecast.label) }
    }

    /// The score again, after `stretches` changed.
    public func rescored() -> DepartureOption {
        var o = self
        let alert = alerts.map(Departures.severity).max() ?? .clear
        o.severity = max(stretches.map(\.severity).max() ?? .clear, alert)
        let weather = stretches.filter { $0.severity == o.severity }.reduce(0) { $0 + $1.duration }
        o.worstS = o.severity == .clear ? 0 : max(weather, alert == o.severity ? alertS : 0)
        return o
    }
}

public enum Departures {
    /// Now, then 6 AM, 9 AM… 9 PM over the next 24 hours. For a departure on a later day, that day's times instead.
    /// The chosen departure is always among them.
    public static func candidates(now: Date, chosen: Date?, calendar: Calendar = .current) -> [Date] {
        let later = chosen.map { $0.timeIntervalSince(now) > 86400 } ?? false
        let from = later ? calendar.startOfDay(for: chosen!) : now
        var out: [Date] = later ? [] : [now]
        let day = calendar.startOfDay(for: from)
        for d in 0...1 {
            for h in stride(from: 6, through: 21, by: 3) {
                guard let base = calendar.date(byAdding: .day, value: d, to: day),
                      let t = calendar.date(bySettingHour: h, minute: 0, second: 0, of: base) else { continue }
                let ahead = t.timeIntervalSince(from)
                if later ? d == 0 : (ahead > 45 * 60 && ahead <= 86400) { out.append(t) }
            }
        }
        if let c = chosen, !out.contains(where: { abs($0.timeIntervalSince(c)) < 60 }) { out.append(c) }
        return out.sorted()
    }

    /// How an alert compares with the weather itself.
    public static func severity(_ h: Hazard) -> Condition.Severity {
        switch h.tier {
        case .warning: .severe
        case .watch: .hazardous
        case .advisory: .caution
        case .outlook, .statement: .clear
        }
    }

    public static func option(_ samples: [JourneySample], arrival: Date, departure: Date, hazards: HazardReport?, units: Units) -> DepartureOption {
        let st = TripStory.stretches(samples, conditions: samples.map { RoadIce.effective($0, nil, temps: TempStyle(TempScale(units))) })
        let hits = (hazards?.reevaluated(samples).hits ?? []).filter { severity($0.hazard) > .clear }
        let worst = hits.map { severity($0.hazard) }.max()
        let alertS = hits.filter { severity($0.hazard) == worst }.map { $0.lastEta.timeIntervalSince($0.firstEta) }.max() ?? 0
        return DepartureOption(departure: departure, arrival: arrival, stretches: st, alerts: hits.map(\.hazard), severity: .clear, worstS: 0, alertS: alertS).rescored()
    }

    /// The mildest option, the earliest among equals (within a quarter of an hour of the worst weather). Only a time with
    /// a forecast for the whole drive can be the best.
    public static func best(_ o: [DepartureOption]) -> DepartureOption? {
        o.filter(\.hasWholeForecast).min { a, b in
            (rank(a).0, rank(a).1, a.departure) < (rank(b).0, rank(b).1, b.departure)
        }
    }

    /// How bad, then for how many quarter hours. A few minutes of rain or gusts is no reason to leave later.
    private static func rank(_ o: DepartureOption) -> (Int, Double) {
        // Part of it is not known: neither fair nor comparable with the others.
        if !o.hasWholeForecast { return (Condition.Severity.severe.rawValue + 1, 0) }
        if o.severity == .caution && o.worstS < 900 { return (0, 0) }
        return (o.severity.rawValue, (o.worstS / 900).rounded())
    }

    private static func alike(_ a: DepartureOption, _ b: DepartureOption) -> Bool { rank(a) == rank(b) }

    /// What the comparison says about the chosen departure: "Leaving Tue 1 PM avoids the snow".
    public static func advice(_ o: [DepartureOption], chosen: Date, clock: (Date) -> String) -> String? {
        guard o.count > 1, let mine = o.min(by: { abs($0.departure.timeIntervalSince(chosen)) < abs($1.departure.timeIntervalSince(chosen)) })
        else { return nil }
        guard mine.hasWholeForecast else { return "Part of your drive has no forecast" }
        guard let best = best(o) else { return nil }
        if alike(best, mine) {
            if rank(mine).0 == 0 { return o.allSatisfy { rank($0).0 == 0 } ? "Fair at every one of these times" : "Your departure time looks fair" }
            return o.allSatisfy { alike($0, mine) } ? "About the same whenever you leave" : "None of these times is better than yours"
        }
        let when = clock(best.departure)
        let names = Set(best.stretches.flatMap { [$0.name] + $0.also })
        if let w = mine.stretches.filter({ $0.severity == mine.severity }).max(by: { $0.duration < $1.duration }), best.severity < mine.severity, !names.contains(w.name) {
            return "Leaving \(when) avoids the \(w.name.prefix(1).lowercased() + w.name.dropFirst())"
        }
        if let a = mine.alerts.first(where: { severity($0) == mine.severity }), !best.alerts.contains(where: { $0.event == a.event }) {
            return "Leaving \(when) avoids the \(a.event)"
        }
        return "Leaving \(when) means less bad weather"
    }
}

extension Hazard {
    /// The name in plain words. Alerts keep their official name; "SPC Day 2 general thunderstorms" becomes
    /// "Thunderstorms possible", and the risk levels say where they stand on SPC's scale of five.
    public var plainName: String {
        guard tier == .outlook, let m = event.wholeMatch(of: /SPC Day \d (.+)/) else { return event }
        let what = String(m.1)
        let levels = ["Marginal risk", "Slight risk", "Enhanced risk", "Moderate risk", "High risk"]
        if what == "general thunderstorms" { return "Thunderstorms possible" }
        if let i = levels.firstIndex(of: what) { return "Severe storm risk: \(what.dropLast(5).lowercased()) (\(i + 1) of 5)" }
        if what == "tornado significant (hatched)" { return "Strong tornadoes possible" }
        if what == "severe significant (hatched)" { return "Very severe storms possible" }
        if let t = what.wholeMatch(of: /tornado (\d+) %/) { return "Tornado chance nearby: \(t.1)%" }
        if let t = what.wholeMatch(of: /severe (\d+) %/) { return "Severe storm chance nearby: \(t.1)%" }
        return event
    }
}

/// Alerts of one kind on the route (each NWS office issues its own for the same storm), with the part of the drive
/// they cover between them.
public struct AlertGroup: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var tier: Hazard.Tier
    public var hits: [HazardHit]
    /// The samples inside any of them, in order.
    public var samples: [Int]
    public var firstEta: Date
    public var lastEta: Date
    public var firstDistM: Double
    public var lastDistM: Double

    init(name: String, hits: [HazardHit]) {
        self.name = name
        self.hits = hits.sorted { $0.firstEta < $1.firstEta }
        tier = hits[0].hazard.tier
        samples = Set(hits.flatMap(\.samples)).sorted()
        firstEta = hits.map(\.firstEta).min()!
        lastEta = hits.map(\.lastEta).max()!
        firstDistM = hits.map(\.firstDistM).min()!
        lastDistM = hits.map(\.lastDistM).max()!
    }

    /// Whether any of it falls on a stretch of the drive.
    public func covers(_ s: TripStretch) -> Bool { samples.contains { $0 >= s.first && $0 <= s.last } }
}

/// The storm outlooks along a drive as one line. SPC's areas are nested (inside "slight" you are also inside
/// "marginal" and "thunderstorms possible"), so only the highest of each kind is said.
public struct OutlookSummary: Sendable, Hashable {
    /// "Storm outlook: slight risk (2 of 5)", "Storm outlook: thunderstorms possible".
    public var title: String
    /// "Tornado chance up to 5%", when SPC gives one.
    public var detail: String?
    /// SPC's risk level, 1 (marginal) to 5 (high); 0 when the route is only inside "thunderstorms possible".
    public var level: Int
    /// Where the highest level applies.
    public var top: AlertGroup
    /// Every outlook on the route, one group per kind and level.
    public var all: [AlertGroup]
}

extension HazardReport {
    /// Warnings, watches and advisories; an outlook is a forecast, not an alert.
    public var alertHits: [HazardHit] { hits.filter { $0.hazard.tier != .outlook } }

    /// The alerts on the route, one group per kind, worst first.
    public var alertGroups: [AlertGroup] { Self.groups(alertHits) }

    static func groups(_ hits: [HazardHit]) -> [AlertGroup] {
        var order: [String] = []
        var by: [String: [HazardHit]] = [:]
        for h in hits {
            let n = h.hazard.plainName
            if by[n] == nil { order.append(n) }
            by[n, default: []].append(h)
        }
        return order.map { AlertGroup(name: $0, hits: by[$0]!) }
    }

    /// The storm outlooks on the route as one line, or nil when there are none.
    public var outlookSummary: OutlookSummary? {
        let out = hits.filter { $0.hazard.tier == .outlook }
        guard !out.isEmpty else { return nil }
        let levels = ["Marginal risk", "Slight risk", "Enhanced risk", "Moderate risk", "High risk"]
        var level = -1
        var thunder = false
        var tornado = 0
        var severe = 0
        var strong: [String] = []
        var topHits: [HazardHit] = []
        for h in out {
            guard let m = h.hazard.event.wholeMatch(of: /SPC Day \d (.+)/) else { continue }
            let what = String(m.1)
            if let i = levels.firstIndex(of: what) {
                if i > level { level = i; topHits = [h] } else if i == level { topHits.append(h) }
            } else if what == "general thunderstorms" {
                thunder = true
            } else if what == "tornado significant (hatched)" {
                strong.append("strong tornadoes possible")
            } else if what == "severe significant (hatched)" {
                strong.append("very severe storms possible")
            } else if let t = what.wholeMatch(of: /tornado (\d+) %/) {
                tornado = max(tornado, Int(t.1) ?? 0)
            } else if let t = what.wholeMatch(of: /severe (\d+) %/) {
                severe = max(severe, Int(t.1) ?? 0)
            }
        }
        let title: String
        if level >= 0 {
            title = "Storm outlook: \(levels[level].dropLast(5).lowercased()) risk (\(level + 1) of 5)"
        } else if thunder {
            title = "Storm outlook: thunderstorms possible"
        } else {
            title = "Storm outlook"
        }
        var parts: [String] = []
        if tornado > 0 { parts.append("tornado chance up to \(tornado)%") }
        if severe > 0 { parts.append("severe storm chance up to \(severe)%") }
        for x in strong where !parts.contains(x) { parts.append(x) }
        let detail = parts.joined(separator: ", ")
        return OutlookSummary(title: title, detail: detail.isEmpty ? nil : detail.prefix(1).uppercased() + detail.dropFirst(), level: level + 1,
                              top: AlertGroup(name: title, hits: topHits.isEmpty ? out : topHits), all: Self.groups(out))
    }

    /// The same alerts checked against other times on the same route, without fetching them again.
    public func reevaluated(_ samples: [JourneySample]) -> HazardReport {
        var r = HazardEngine.evaluate(samples, hits.map(\.hazard) + nearby.map(\.hazard) + unresolved, warnings: warnings, watches: watches, outlooks: outlooks)
        r.evaluatedAt = evaluatedAt
        // What could not be fully checked still could not, at any departure.
        let hit = Set(r.hits.map(\.hazard.id))
        var seen = Set<String>()
        r.incomplete = (incomplete + hits.map(\.hazard) + nearby.map(\.hazard)).filter {
            $0.zonesMissing > 0 && $0.geometry != nil && !hit.contains($0.id) && seen.insert($0.id).inserted
        }
        return r
    }
}

extension RouteResult {
    /// "I-80 and I-88", from the main roads named in the directions.
    public var via: String? {
        var roads: [String] = []
        for m in summary.matches(of: #/\b(I|US)[ -]?(\d+)\b/#) {
            let r = "\(m.1)-\(m.2)"
            if !roads.contains(r) { roads.append(r) }
        }
        return roads.isEmpty ? nil : roads.prefix(2).joined(separator: " and ")
    }
}

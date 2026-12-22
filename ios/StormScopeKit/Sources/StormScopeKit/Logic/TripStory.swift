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

    /// The drive in one line, from its worst weather: "Snow for the last 1 h 30 min", "Fair all the way".
    public static func headline(_ s: [TripStretch]) -> String? {
        guard let worst = s.map(\.severity).max(), let begin = s.first?.start, let end = s.last?.end else { return nil }
        if worst == .clear { return "Fair all the way" }
        let bad = s.indices.filter { s[$0].severity == worst }
        let what = list(bad.map { s[$0].name })
        let total = bad.reduce(0) { $0 + s[$1].duration }
        guard bad.last! - bad.first! == bad.count - 1 else { return "\(what) on and off, about \(duration(total)) in all" }
        let broken = bad.contains { s[$0].onAndOff }
        let what2 = broken ? "\(what) on and off" : what
        if total >= end.timeIntervalSince(begin) * 0.95 { return "\(what2) the whole way" }
        if bad.first == 0 { return "\(what2) for the first \(duration(total))" }
        if bad.last == s.count - 1 { return total < 60 ? "\(what) as you arrive" : "\(what2) for the last \(duration(total))" }
        return "\(what2) for \(duration(total)) on the way"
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

    /// "Rain", "Rain and strong gusts", "Rain, fog and strong gusts".
    static func list(_ names: [String]) -> String {
        var d: [String] = []
        for n in names where !d.contains(n) { d.append(n) }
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
        let st = TripStory.stretches(samples, conditions: samples.map { RoadIce.effective($0, nil, units: units) })
        let hits = (hazards?.reevaluated(samples).hits ?? []).filter { severity($0.hazard) > .clear }
        let worst = hits.map { severity($0.hazard) }.max()
        let alertS = hits.filter { severity($0.hazard) == worst }.map { $0.lastEta.timeIntervalSince($0.firstEta) }.max() ?? 0
        return DepartureOption(departure: departure, arrival: arrival, stretches: st, alerts: hits.map(\.hazard), severity: .clear, worstS: 0, alertS: alertS).rescored()
    }

    /// The mildest option, the earliest among equals (within a quarter of an hour of the worst weather).
    public static func best(_ o: [DepartureOption]) -> DepartureOption? {
        o.min { a, b in
            (rank(a).0, rank(a).1, a.departure) < (rank(b).0, rank(b).1, b.departure)
        }
    }

    /// How bad, then for how many quarter hours. A few minutes of rain or gusts is no reason to leave later.
    private static func rank(_ o: DepartureOption) -> (Int, Double) {
        if o.severity == .caution && o.worstS < 900 { return (0, 0) }
        return (o.severity.rawValue, (o.worstS / 900).rounded())
    }

    private static func alike(_ a: DepartureOption, _ b: DepartureOption) -> Bool { rank(a) == rank(b) }

    /// What the comparison says about the chosen departure: "Leaving Tue 1 PM avoids the snow".
    public static func advice(_ o: [DepartureOption], chosen: Date, clock: (Date) -> String) -> String? {
        guard o.count > 1, let best = best(o), let mine = o.min(by: { abs($0.departure.timeIntervalSince(chosen)) < abs($1.departure.timeIntervalSince(chosen)) })
        else { return nil }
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

extension HazardReport {
    /// Warnings, watches and advisories; an outlook is a forecast, not an alert.
    public var alertHits: [HazardHit] { hits.filter { $0.hazard.tier != .outlook } }

    /// The same alerts checked against other times on the same route, without fetching them again.
    public func reevaluated(_ samples: [JourneySample]) -> HazardReport {
        var r = HazardEngine.evaluate(samples, hits.map(\.hazard) + nearby.map(\.hazard) + unresolved, warnings: warnings, watches: watches, outlooks: outlooks)
        r.evaluatedAt = evaluatedAt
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

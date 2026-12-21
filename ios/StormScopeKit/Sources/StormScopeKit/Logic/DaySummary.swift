import Foundation

/// The one-line story of a day on its day card ("Dry until about 10 PM, then rain turning to snow."), worked out from
/// the day's hourly forecast alone, so it always agrees with the chart and the numbers below it.
public enum DaySummary {
    /// An hour counts as wet when the model gives it a 50 % chance or more, or at least 0.2 mm.
    public static func isWet(_ h: HourPoint) -> Bool {
        (h.precipProb ?? 0) >= 50 || (h.precipMm ?? 0) >= 0.2
    }

    /// What falls in a wet hour, from its weather code; without a wet code, from the temperature.
    public static func kind(_ h: HourPoint) -> String {
        switch h.code ?? -1 {
        case 71...77, 85, 86: return "snow"
        case 56, 57, 66, 67: return "freezing rain"
        case 95...: return "thunderstorms"
        case 51...55: return "drizzle"
        case 61...65, 80...82: return "rain"
        default: return (h.tempC ?? 5) <= 0 ? "snow" : "rain"
        }
    }

    /// - Parameters:
    ///   - hours: the day's hours in order (for today, from the current hour on).
    ///   - isToday: today says "the rest of the day" where another day says "all day".
    ///   - hourText: how an hour is written, such as "10 PM" (in the place's time zone).
    public static func sentence(hours: [HourPoint], isToday: Bool, hourText: (Date) -> String) -> String? {
        guard !hours.isEmpty else { return nil }
        let wet = hours.indices.filter { isWet(hours[$0]) }
        guard let first = wet.first, let last = wet.last else {
            let span = isToday ? "for the rest of the day" : "all day"
            if let peak = hours.max(by: { ($0.precipProb ?? 0) < ($1.precipProb ?? 0) }),
               let p = peak.precipProb, p >= 20 {
                return "Mostly dry \(span); the best chance is \(Int(p.rounded())) % around \(hourText(peak.time))."
            }
            return "Dry \(span)."
        }
        let what = phrase(wet.map { kind(hours[$0]) })
        let fromStart = first == 0
        let toEnd = last >= hours.count - 1
        let endTime = last + 1 < hours.count ? hours[last + 1].time : hours[last].time.addingTimeInterval(3600)
        switch (fromStart, toEnd) {
        case (true, true):
            if Double(wet.count) / Double(hours.count) >= 0.75 {
                return "\(cap(what)) \(isToday ? "for the rest of the day" : "most of the day")."
            }
            return "\(cap(what)) on and off \(isToday ? "for the rest of the day" : "all day")."
        case (true, false):
            return "\(cap(what)) until about \(hourText(endTime)), then dry."
        case (false, true):
            return "Dry until about \(hourText(hours[first].time)), then \(what)."
        case (false, false):
            return "\(cap(what)) from about \(hourText(hours[first].time)) until about \(hourText(endTime))."
        }
    }

    /// "rain", "rain turning to snow", "rain and snow" (more than one change).
    static func phrase(_ kinds: [String]) -> String {
        var order: [String] = []
        for k in kinds where order.last != k { order.append(k) }
        let distinct = order.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        switch (order.count, distinct.count) {
        case (1, _): return order[0]
        case (2, _): return "\(order[0]) turning to \(order[1])"
        default: return distinct.dropLast().joined(separator: ", ") + " and " + distinct.last!
        }
    }

    private static func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
}

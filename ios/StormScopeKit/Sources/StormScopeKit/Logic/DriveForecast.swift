import Foundation

/// The hourly forecast along one drive for a whole day, read at any departure.
public struct DriveForecast: Sendable {
    public let route: RouteResult
    let idx: [Int]
    let points: [LngLat]
    let locs: [Journey.Point]
    public let fetchedAt: Date

    public func samples(departing d: Date) -> [JourneySample] {
        Journey.evaluate(route, idx: idx, points: points, locs: locs, departure: d).samples
    }

    /// A road sensor speaks for now only: it counts for a drive that has begun, or begins within 90 minutes.
    public static func sensorsCount(for departure: Date, now: Date) -> Bool { departure.timeIntervalSince(now) <= RWIS.obsWindow }

    /// The drive at its departure and at the others, with the alerts at each of those times. A nil report was not read.
    public func check(departing d: Date, others: [Date], hazards: HazardReport?, road: RoadReport?, now: Date, units: Units,
                      clock: (Date) -> String) -> DriveCheck {
        let mine = samples(departing: d)
        var o = Departures.option(mine, arrival: d.addingTimeInterval(route.durationS), departure: d, hazards: hazards, units: units)
        var unchecked: [String] = []
        var ice: String?
        if let h = hazards {
            if h.warnings.isUnavailable { unchecked.append("weather warnings") }
            if h.watches.isUnavailable { unchecked.append("storm watches") }
            if h.outlooks.isUnavailable { unchecked.append("storm outlooks") }
            let part = h.unresolved.count + h.incomplete.count
            if part > 0 { unchecked.append(part == 1 ? "the area of 1 alert" : "the areas of \(part) alerts") }
        } else {
            unchecked.append("weather warnings")
        }
        if Self.sensorsCount(for: d, now: now) {
            if let r = road {
                let by = Dictionary(r.samples.map { ($0.idx, $0) }, uniquingKeysWith: { a, _ in a })
                let temps = TempStyle(TempScale(units))
                o.stretches = TripStory.stretches(mine, conditions: mine.map { RoadIce.effective($0, by[$0.idx], temps: temps) })
                o = o.rescored()
                if let s = r.samples.first(where: { $0.status == .icyConfirmed })?.station {
                    ice = "The road sensor at \(s.name) reported ice at \(clock(s.obsTime))."
                }
                if !r.failed.isEmpty { unchecked.append("road sensors in \(r.failed.joined(separator: ", "))") }
            } else {
                unchecked.append("road sensors")
            }
        }
        let rest = others.map { t in
            Departures.option(samples(departing: t), arrival: t.addingTimeInterval(route.durationS), departure: t, hazards: hazards, units: units)
        }
        return DriveCheck(option: o, others: rest, unchecked: unchecked, sensorIce: ice, checkedAt: fetchedAt)
    }
}

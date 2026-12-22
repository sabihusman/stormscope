import Foundation
import Testing
@testable import StormScopeKit

@Suite struct TripStoryTests {
    static let t = Date(timeIntervalSince1970: 1_797_854_400)
    static let fair = Condition(code: "clear", label: "Fair", severity: .clear)
    static let rain = Condition(code: "rain", label: "Rain", severity: .caution)
    static let gusty = Condition(code: "wind", label: "Gusty", severity: .caution)
    static let snow = Condition(code: "snow", label: "Snow", severity: .hazardous)
    static let fog = Condition(code: "fog", label: "Low visibility", severity: .hazardous)
    static let ice = Condition(code: "ice", label: "Possible ice (forecast)", severity: .severe)

    /// One sample every 5 min.
    static func drive(_ parts: [(Condition, Int)]) -> [JourneySample] {
        parts.flatMap { Array(repeating: $0.0, count: $0.1) }.enumerated().map { k, c in
            JourneySample(idx: k, lngLat: LngLat(lng: -94 + Double(k) * 0.05, lat: 41.6), offsetS: Double(k) * 300, eta: t.addingTimeInterval(Double(k) * 300),
                          distM: Double(k) * 8000, minutely: false, isDay: true, condition: c)
        }
    }

    static func stretches(_ parts: [(Condition, Int)]) -> [TripStretch] {
        let s = drive(parts)
        return TripStory.stretches(s, conditions: s.map(\.condition))
    }

    @Test func groupsAndHeadline() {
        let s = Self.stretches([(Self.fair, 24), (Self.rain, 12), (Self.snow, 19)])
        #expect(s.map(\.name) == ["Fair", "Rain", "Snow"])
        #expect(s[0].end == s[1].start && s[2].end == Self.t.addingTimeInterval(54 * 300))
        #expect(TripStory.headline(s) == "Snow for the last 1 h 30 min")
        #expect(TripStory.story(s, town: { ["Iowa City", "Davenport", "Chicago"][$0] }, clock: { _ in "" }) == "Fair to Iowa City, rain to Davenport, then snow to Chicago.")
        #expect(TripStory.story(s, town: { $0 == 2 ? "Chicago" : nil }, clock: { "+\(Int($0.timeIntervalSince(Self.t) / 60))" }) == "Fair until +120, rain until +180, then snow to Chicago.")
    }

    @Test func headlines() {
        #expect(TripStory.headline(Self.stretches([(Self.fair, 30)])) == "Fair all the way")
        #expect(TripStory.headline(Self.stretches([(Self.snow, 30)])) == "Snow the whole way")
        #expect(TripStory.headline(Self.stretches([(Self.rain, 12), (Self.fair, 20)])) == "Rain for the first 1 h")
        #expect(TripStory.headline(Self.stretches([(Self.fair, 12), (Self.rain, 8), (Self.fair, 20)])) == "Rain for 40 min on the way")
        #expect(TripStory.headline(Self.stretches([(Self.fair, 12), (Self.rain, 8), (Self.fair, 20), (Self.rain, 8), (Self.fair, 9)])) == "Rain on and off, about 1 h 20 min in all")
        #expect(TripStory.headline(Self.stretches([(Self.fair, 12), (Self.rain, 6), (Self.gusty, 6), (Self.fair, 9)])) == "Rain and strong gusts for 1 h on the way")
        #expect(TripStory.headline(Self.stretches([(Self.fair, 30), (Self.snow, 1)])) == "Snow as you arrive")
        #expect(TripStory.headline([]) == nil)
    }

    @Test func shortBreaksFoldButNothingWorseIsHidden() {
        // A 5-minute gap in the rain is rain, on and off.
        let a = Self.stretches([(Self.fair, 12), (Self.rain, 6), (Self.fair, 1), (Self.rain, 6), (Self.fair, 12)])
        #expect(a.map(\.title) == ["Fair", "Rain, on and off", "Fair"])
        #expect(TripStory.headline(a) == "Rain on and off for 1 h 5 min on the way")
        // Five minutes of ice in the rain stays its own stretch.
        let b = Self.stretches([(Self.rain, 12), (Self.ice, 1), (Self.rain, 12)])
        #expect(b.map(\.name) == ["Rain", "Possible ice", "Rain"])
        // Equally bad weather that folds in is still named.
        let c = Self.stretches([(Self.snow, 12), (Self.fog, 1), (Self.snow, 12)])
        #expect(c.map(\.title) == ["Snow"] && c[0].also == ["Low visibility"])
    }

    @Test func manyStretchesAreCutDown() {
        // 20 minutes on, 20 off, for five hours: every wet part is still inside a wet stretch.
        let parts = (0..<16).map { ($0 % 2 == 0 ? Self.fair : Self.rain, 4) }
        let s = Self.stretches(parts)
        #expect(s.count <= TripStory.maxStretches)
        // Breaks of over half an hour are kept, however many there are.
        #expect(Self.stretches((0..<8).map { ($0 % 2 == 0 ? Self.fair : Self.rain, 8) }).count == 8)
        for (i, x) in Self.drive(parts).enumerated() where x.condition == Self.rain {
            #expect(s.contains { $0.first <= i && i <= $0.last && $0.severity >= .caution })
        }
    }

    @Test func snowNearFreezingIsStillSnow() {
        var s = Self.drive([(Self.ice, 1)])[0]
        #expect(TripStory.name(Self.ice, s) == "Possible ice")
        s.snowCm = 0.4
        #expect(TripStory.name(Self.ice, s) == "Snow and possible ice")
        #expect(TripStory.name(Condition(code: "ice", label: "Icy — RWIS confirmed (X)", severity: .severe), s) == "Icy road")
    }

    // MARK: When to leave

    static func option(_ hoursAhead: Double, _ parts: [(Condition, Int)], hazards: HazardReport? = nil) -> DepartureOption {
        let d = t.addingTimeInterval(hoursAhead * 3600)
        let s = drive(parts).map { x in var y = x; y.eta += hoursAhead * 3600; return y }
        return Departures.option(s, arrival: s.last!.eta, departure: d, hazards: hazards, units: .imperial)
    }

    @Test func adviceNamesWhatIsAvoided() {
        let clock: (Date) -> String = { "+\(Int($0.timeIntervalSince(Self.t) / 3600)) h" }
        let snowy = Self.option(0, [(Self.fair, 12), (Self.snow, 24)])
        let wet = Self.option(3, [(Self.fair, 30), (Self.rain, 6)])
        let fair = Self.option(6, [(Self.fair, 36)])
        #expect(Departures.advice([snowy, wet], chosen: Self.t, clock: clock) == "Leaving +3 h avoids the snow")
        #expect(Departures.advice([snowy, wet, fair], chosen: Self.t, clock: clock) == "Leaving +6 h avoids the snow")
        #expect(Departures.advice([snowy, Self.option(3, [(Self.fair, 30), (Self.snow, 6)])], chosen: Self.t, clock: clock) == "Leaving +3 h means less bad weather")
        #expect(Departures.advice([fair, Self.option(9, [(Self.fair, 36)])], chosen: fair.departure, clock: clock) == "Fair at every one of these times")
        #expect(Departures.advice([Self.option(0, [(Self.fair, 30), (Self.gusty, 1), (Self.fair, 5)]), fair], chosen: Self.t, clock: clock) == "Fair at every one of these times")
        #expect(Departures.advice([snowy, fair], chosen: fair.departure, clock: clock) == "Your departure time looks fair")
        #expect(Departures.advice([wet, snowy], chosen: wet.departure, clock: clock) == "None of these times is better than yours")
    }

    @Test func alertsCountPerDeparture() {
        let h = Hazard(id: "w", tier: .warning, event: "Winter Storm Warning", severity: "Severe", validFrom: Self.t, validTo: Self.t.addingTimeInterval(3 * 3600),
                       geometry: [[TripParityTests.sq(-95, 41, -90, 42)]], source: "NWS")
        let ok = SourceStatus.ok(count: 0, fetchedAt: Self.t, note: nil)
        let rep = HazardEngine.evaluate(Self.drive([(Self.fair, 12)]), [h], warnings: ok, watches: ok, outlooks: ok)
        let now = Self.option(0, [(Self.fair, 12)], hazards: rep)
        let later = Self.option(6, [(Self.fair, 12)], hazards: rep)
        #expect(now.severity == .severe && now.alerts.map(\.event) == ["Winter Storm Warning"])
        #expect(later.severity == .clear && later.alerts.isEmpty)
        #expect(Departures.advice([now, later], chosen: Self.t) { _ in "later" } == "Leaving later avoids the Winter Storm Warning")
    }

    @Test func candidateTimes() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        // 12:00: the 12:00 mark is now itself.
        let hours = { (d: [Date]) in d.map { Int($0.timeIntervalSince(Self.t) / 3600) } }
        #expect(hours(Departures.candidates(now: Self.t, chosen: nil, calendar: cal)) == [0, 3, 6, 9, 18, 21, 24])
        let picked = Self.t.addingTimeInterval(5 * 3600)
        #expect(hours(Departures.candidates(now: Self.t, chosen: picked, calendar: cal)) == [0, 3, 5, 6, 9, 18, 21, 24])
        // Three days on: that day's times, without "now".
        let far = Self.t.addingTimeInterval(72 * 3600)
        #expect(hours(Departures.candidates(now: Self.t, chosen: far, calendar: cal)) == [66, 69, 72, 75, 78, 81])
    }

    @Test func routeNames() {
        var r = TripParityTests.route(2, 60)
        r.summary = "Keep right to take exit 137A onto I 80 East toward Davenport · Take exit 4B onto I 88 East toward Sterling · Keep left to take I 88 East/IL 110"
        #expect(r.via == "I-80 and I-88")
        r.summary = "Local roads"
        #expect(r.via == nil)
    }

    @Test func outlooksReadInPlainWords() {
        func name(_ event: String, _ tier: Hazard.Tier = .outlook) -> String {
            Hazard(id: "x", tier: tier, event: event, severity: "", validFrom: .now, validTo: .now, source: "").plainName
        }
        #expect(name("SPC Day 2 general thunderstorms") == "Thunderstorms possible")
        #expect(name("SPC Day 1 Enhanced risk") == "Severe storm risk: enhanced (3 of 5)")
        #expect(name("SPC Day 1 tornado 10 %") == "Tornado chance nearby: 10%")
        #expect(name("SPC Day 3 severe significant (hatched)") == "Very severe storms possible")
        #expect(name("Winter Storm Warning", .warning) == "Winter Storm Warning")
    }
}

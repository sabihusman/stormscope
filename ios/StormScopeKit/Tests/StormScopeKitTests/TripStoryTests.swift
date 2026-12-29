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

    /// A stretch without a forecast is never fair, never folded away, and never the better time to leave.
    @Test func missingForecastIsSaid() {
        let none = Condition.noForecast
        #expect(TripStory.headline(Self.stretches([(none, 30)])) == "No forecast for this drive")
        #expect(TripStory.headline(Self.stretches([(Self.fair, 24), (none, 12)])) == "Fair where there is a forecast; none for 55 min of the drive")
        #expect(TripStory.headline(Self.stretches([(Self.snow, 12), (none, 12), (Self.fair, 13)])) == "Snow for the first 1 h; no forecast for 1 h of the drive")
        #expect(Self.stretches([(Self.fair, 12), (none, 1), (Self.fair, 12)]).map(\.name) == ["Fair", "No forecast", "Fair"])
        let snowy = Self.option(0, [(Self.snow, 24)])
        let gap = Self.option(3, [(Self.fair, 20), (none, 4)])
        let rainy = Self.option(6, [(Self.rain, 24)])
        #expect(Departures.advice([snowy, gap, rainy], chosen: snowy.departure) { _ in "later" } == "Leaving later avoids the snow")
        #expect(Departures.best([snowy, gap, rainy])?.departure == rainy.departure)
        #expect(Departures.advice([snowy, gap], chosen: gap.departure) { _ in "" } == "Part of your drive has no forecast")
        #expect(Departures.advice([Self.option(0, [(Self.fair, 24)]), gap], chosen: Self.t) { _ in "" } == "Your departure time looks fair")
    }

    /// Rain between 1 and 2 PM is the value at 2 PM: a car there at 1:30 is in it, and one there at 2:30 is not.
    @Test func rainFallsInTheHourBeforeItsTime() {
        let h = Self.t.timeIntervalSince1970
        let hours = (0..<4).map { h + Double($0) * 3600 }
        let series = Journey.Series(time: hours, temperature2m: [10, 11, 12, 13], precipitation: [0, 0, 5, 0], rain: nil, snowfall: nil, windGusts10m: nil,
                                    visibility: nil, weatherCode: [3, 3, 63, 3], cloudCover: nil, isDay: nil)
        func at(_ hoursAhead: Double) -> JourneySample {
            let r = RouteResult(engine: .osrm, coords: [[-94, 41]], cumM: [0], offsetS: [0], distanceM: 0, durationS: 0, summary: "")
            return Journey.evaluate(r, idx: [0], points: [LngLat(lng: -94, lat: 41)], locs: [.init(hourly: series, minutely15: nil)], departure: Self.t.addingTimeInterval(hoursAhead * 3600)).samples[0]
        }
        #expect(at(0.5).condition == Self.fair && at(1.5).condition.label == "Heavy rain" && at(2.5).condition == Self.fair)
        #expect(at(1.5).tempC == 11)
        #expect(at(3.5).condition == .noForecast)
        // The 15-minute series is used where it has a value, and the hourly one where it does not.
        let quarters = Journey.Series(time: (0..<5).map { h + Double($0) * 900 }, temperature2m: [10, 10, 10, 10, 11], precipitation: [0, 0, 2, nil, nil], rain: nil,
                                      snowfall: nil, windGusts10m: nil, visibility: nil, weatherCode: [3, 3, 63, nil, nil], cloudCover: nil, isDay: nil)
        let r = RouteResult(engine: .osrm, coords: [[-94, 41], [-93.9, 41], [-93.8, 41]], cumM: [0, 1, 2], offsetS: [0, 1000, 2000], distanceM: 2, durationS: 2000, summary: "")
        let pts = r.coords.map { LngLat(lng: $0[0], lat: $0[1]) }
        let q = Journey.evaluate(r, idx: [0, 1, 2], points: pts, locs: pts.map { _ in .init(hourly: series, minutely15: quarters) }, departure: Self.t).samples
        #expect(q.map(\.minutely) == [true, true, false])
        #expect(q[0].condition == Self.fair && q[1].precipMm == 8 && q[2].condition == Self.fair)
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

    static let heavyRain = Condition(code: "heavy-rain", label: "Very heavy rain", severity: .severe)
    static let icy = Condition(code: "ice", label: "Icy — RWIS confirmed (S1, pavement 28 °F)", severity: .severe)

    /// Des Moines to Chicago, Dec 23 2026: the headline read "Possible ice, icy road and very heavy rain on and off,
    /// about 2 h 15 min in all" for ice at the start and rain at the end.
    @Test func headlineSaysWhereEachHazardFalls() {
        let s = Self.stretches([(Self.ice, 6), (Self.icy, 12), (Self.fair, 22), (Self.heavyRain, 20)])
        #expect(s.map(\.name) == ["Possible ice", "Icy road", "Fair", "Very heavy rain"])
        #expect(TripStory.headline(s) == "Ice for the first 1 h 30 min, very heavy rain for the last 1 h 35 min")
        // The same weather coming and going is still "on and off".
        let gusts = Self.stretches([(Self.gusty, 6), (Self.fair, 12), (Self.gusty, 6), (Self.fair, 12)])
        #expect(TripStory.headline(gusts) == "Strong gusts on and off, about 1 h in all")
        // Two kinds of ice in two places are one hazard coming and going.
        let snowIce = JourneySample(idx: 0, lngLat: LngLat(lng: 0, lat: 0), offsetS: 0, eta: Self.t, distM: 0, snowCm: 1, minutely: false, isDay: true, condition: Self.ice)
        #expect(TripStory.name(Self.ice, snowIce) == "Snow and possible ice")
        let d = Self.drive([(Self.ice, 12), (Self.fair, 12), (Self.ice, 6), (Self.fair, 12)]).enumerated().map { k, x -> JourneySample in
            var y = x
            if k >= 24 && k < 30 { y.snowCm = 1 }
            return y
        }
        let ices = TripStory.stretches(d, conditions: d.map(\.condition))
        #expect(ices.map(\.name) == ["Possible ice", "Fair", "Snow and possible ice", "Fair"])
        #expect(TripStory.headline(ices) == "Ice on and off, about 1 h 30 min in all")
        // Three different hazards in three places: named (two at most) and counted, not "on and off".
        let three = Self.stretches([(Self.ice, 6), (Self.fair, 8), (Self.heavyRain, 6), (Self.fair, 8), (Self.snowHeavy, 6), (Self.fair, 8)])
        #expect(TripStory.headline(three) == "Possible ice, very heavy rain and more in 3 stretches, about 1 h 30 min in all")
    }

    static let snowHeavy = Condition(code: "heavy-snow", label: "Heavy snow", severity: .severe)

    static func outlook(_ id: String, _ event: String, _ samples: [Int]) -> HazardHit {
        let h = Hazard(id: id, tier: .outlook, event: event, severity: "", validFrom: t, validTo: t.addingTimeInterval(86400), source: "SPC")
        return HazardHit(hazard: h, samples: samples, firstEta: t.addingTimeInterval(Double(samples.first!) * 300), lastEta: t.addingTimeInterval(Double(samples.last!) * 300),
                         firstDistM: Double(samples.first!) * 8000, lastDistM: Double(samples.last!) * 8000)
    }

    /// SPC's areas are nested: five rows ("Thunderstorms possible", marginal, 2 %, slight, 5 %) are one line.
    @Test func outlooksAreOneLine() {
        let hits = [Self.outlook("a", "SPC Day 1 general thunderstorms", Array(10...40)), Self.outlook("b", "SPC Day 1 Marginal risk", Array(30...36)),
                    Self.outlook("c", "SPC Day 1 tornado 2 %", Array(30...38)), Self.outlook("d", "SPC Day 1 Slight risk", Array(37...50)),
                    Self.outlook("e", "SPC Day 1 tornado 5 %", Array(38...50))]
        let warning = HazardHit(hazard: Hazard(id: "w", tier: .warning, event: "Blizzard Warning", severity: "", validFrom: Self.t, validTo: Self.t, source: "NWS"),
                                samples: [0, 1, 2], firstEta: Self.t, lastEta: Self.t.addingTimeInterval(600), firstDistM: 0, lastDistM: 16000)
        let r = HazardReport(hits: [warning] + hits, nearby: [], unresolved: [], warnings: .ok(count: 1, fetchedAt: Self.t, note: nil),
                             watches: .ok(count: 0, fetchedAt: Self.t, note: nil), outlooks: .ok(count: 5, fetchedAt: Self.t, note: nil), evaluatedAt: Self.t)
        let o = r.outlookSummary
        #expect(o?.title == "Storm outlook: slight risk (2 of 5)")
        #expect(o?.detail == "Tornado chance up to 5%" && o?.level == 2)
        // The line says where the highest level applies, not where the outermost area begins.
        #expect(o?.top.samples.first == 37 && o?.top.samples.last == 50)
        #expect(o?.all.count == 5)
        #expect(r.alertGroups.map(\.name) == ["Blizzard Warning"])
        let only = HazardReport(hits: [hits[0]], nearby: [], unresolved: [], warnings: r.warnings, watches: r.watches, outlooks: r.outlooks, evaluatedAt: Self.t)
        #expect(only.outlookSummary?.title == "Storm outlook: thunderstorms possible" && only.outlookSummary?.detail == nil && only.outlookSummary?.level == 0)
        // An alert marks the stretches it falls on.
        let s = Self.stretches([(Self.ice, 6), (Self.fair, 48)])
        #expect(r.alertGroups[0].covers(s[0]) && !r.alertGroups[0].covers(s[1]))
    }

    @Test func roadsOfAPartOfTheRoute() {
        let coords = (0...100).map { [-94 + Double($0) * 0.01, 41.6] }
        let cum = (0...100).map { Double($0) * 800 }
        let r = RouteResult(engine: .valhalla, coords: coords, cumM: cum, offsetS: cum.map { $0 / 30 }, distanceM: 80_000, durationS: 2700, summary: "",
                            roads: [RoadSpan(name: "Grand Avenue", first: 0, last: 2), RoadSpan(name: "I-235", first: 2, last: 20), RoadSpan(name: "I-80", first: 20, last: 90),
                                    RoadSpan(name: "I-88", first: 90, last: 100)])
        #expect(r.roads(from: 0, to: 100) == "I-80")
        #expect(r.roads(from: 0, to: 30) == "I-235, I-80")
        #expect(r.roads(from: 70, to: 100) == "I-80, I-88")
        #expect(r.roads(from: 40, to: 40) == nil)
        #expect(RouteResult(engine: .osrm, coords: coords, cumM: cum, offsetS: cum, distanceM: 1, durationS: 1, summary: "").roads(from: 0, to: 100) == nil)
        #expect(RouteResult.roadName(["I 80 East", "US 6"]) == "I-80")
        #expect(RouteResult.roadName(["US 30"]) == "US-30")
        #expect(RouteResult.roadName(["IA 141"]) == "IA-141")
        #expect(RouteResult.roadName(["Grand Avenue"]) == "Grand Avenue")
        #expect(RouteResult.roadName([]) == nil)
    }
}

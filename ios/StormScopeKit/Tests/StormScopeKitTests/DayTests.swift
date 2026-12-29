import Foundation
import Testing
@testable import StormScopeKit

/// The day's logic, with made-up forecasts (none of it asks a server).
@Suite struct DayTests {
    static let zone = TimeZone(identifier: "America/Chicago")!
    static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }
    /// An hour of Tuesday 29 December 2026 in Des Moines.
    static func h(_ hour: Double, day: Int = 29) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day))!.addingTimeInterval(hour * 3600)
    }
    static let clock: @Sendable (Date) -> String = { d in
        let c = cal.dateComponents([.hour, .minute], from: d)
        let m = c.minute! == 0 ? "" : ":" + String(format: "%02d", c.minute!)
        return "\((c.hour! + 11) % 12 + 1)\(m) \(c.hour! < 12 ? "AM" : "PM")"
    }
    static let home = Place(name: "Des Moines, Iowa", lngLat: desMoines, source: .search)
    static let near = Place(name: "Cafe", lngLat: LngLat(lng: -93.6091, lat: 41.6080), source: .search)
    static let city = Place(name: "Iowa City, Iowa", lngLat: LngLat(lng: -91.5302, lat: 41.6611), source: .search)

    static func hour(_ t: Date, mm: Double? = 0, prob: Double? = 5, temp: Double? = 12, code: Int? = 2, gust: Double = 4, cloud: Double = 40) -> HourPoint {
        HourPoint(time: t, tempC: temp, apparentC: temp, code: code, precipMm: mm, precipProb: prob, windMs: 2, gustMs: gust, windDirDeg: 0, cloudPct: cloud, isDay: true)
    }

    static func forecast(_ edit: (Int, inout HourPoint) -> Void = { _, _ in /* As it is. */ }) -> PlaceForecast {
        let hours = (0..<48).map { i -> HourPoint in
            var p = hour(h(Double(i)))
            edit(i, &p)
            return p
        }
        let c = CurrentConditions(time: h(0), isDay: true)
        return PlaceForecast(lngLat: desMoines, current: c, hourly: hours, timezone: "America/Chicago", utcOffsetSec: -21600, daily: [])
    }

    static func day(_ plans: [DayPlan], _ f: PlaceForecast? = forecast(), alerts: Day.AlertState = .known([]), drives: [String: LegState] = [:], now: Double = 6) -> Day {
        let tl = DayTimeline(home: home, plans: plans)
        let places = [home] + plans.compactMap(\.place)
        let keys = Set(places.map { Day.key($0.lngLat) })
        return Day(timeline: tl, forecasts: f.map { x in Dictionary(uniqueKeysWithValues: keys.map { ($0, x) }) } ?? [:],
                   alerts: Dictionary(uniqueKeysWithValues: keys.map { ($0, alerts) }), drives: drives, now: h(now), style: Day.Style(units: .imperial, temps: TempStyle(.fahrenheit), clock: clock))
    }

    // MARK: Sun

    /// NOAA's solar calculator: Des Moines, 21 Dec 2026, solar noon 12:13 PM CST at about 25.0°; 20 June about 71.8°.
    @Test func sunAltitude() {
        let noon = Self.cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12, minute: 13))!
        #expect(abs(Sun.altitude(noon, at: desMoines) - 24.96) < 0.1)
        let june = Self.cal.date(from: DateComponents(year: 2026, month: 6, day: 20, hour: 13, minute: 16))!
        #expect(abs(Sun.altitude(june, at: desMoines) - 71.84) < 0.1)
        #expect(!Sun.isLight(Self.h(23), at: desMoines) && Sun.isLight(Self.h(12), at: desMoines))
    }

    // MARK: Timeline

    @Test func legsBetweenPlans() {
        let coffee = DayPlan(id: "c", title: "Coffee", start: Self.h(9), end: Self.h(10), place: Self.near)
        let ana = DayPlan(id: "a", title: "Ana", start: Self.h(16), end: Self.h(17), place: Self.city)
        let t = DayTimeline(home: Self.home, plans: [ana, coffee])
        // A walk to the cafe and home again (six hours free), then the drive out and back.
        #expect(t.legs.map(\.mode) == [.walk, .walk, .drive, .drive])
        #expect(t.legs.map(\.planID) == ["c", nil, "a", nil])
        #expect(t.legs[0].arrive == Self.h(9) && t.legs[1].depart == Self.h(10) && t.legs[3].depart == Self.h(17))
        #expect(t.legs.allSatisfy { !$0.tight })
        // The router's time replaces the guess.
        let r = DayTimeline(home: Self.home, plans: [ana], drives: [RouteKey(desMoines, Self.city.lngLat): 6600])
        #expect(r.legs[0].duration == 6600 && !r.legs[0].estimated && r.legs[1].estimated)
        // The person's own choice wins over the guess.
        var c = coffee
        c.travel = .drive
        #expect(DayTimeline(home: Self.home, plans: [c]).legs[0].mode == .drive)
    }

    @Test func momentsOfTheDay() {
        let ana = DayPlan(id: "a", title: "Ana", start: Self.h(11), end: Self.h(15), place: Self.city)
        let t = DayTimeline(home: Self.home, plans: [ana], drives: [RouteKey(desMoines, Self.city.lngLat): 7200])
        #expect(t.moment(Self.h(8)).place == Self.home && t.moment(Self.h(8)).nextAt == Self.h(9))
        #expect(t.moment(Self.h(10)).leg?.planID == "a" && t.moment(Self.h(10)).plan == nil)
        #expect(t.moment(Self.h(12)).plan == ana && t.moment(Self.h(12)).place == Self.city)
        #expect(t.moment(Self.h(21)).place == Self.home && t.moment(Self.h(21)).next == nil)
        // Leaving before the last plan ends is marked.
        let early = DayPlan(id: "e", title: "Work", start: Self.h(8), end: Self.h(10))
        #expect(DayTimeline(home: Self.home, plans: [early, ana], drives: [RouteKey(desMoines, Self.city.lngLat): 7200]).legs[0].tight)
    }

    @Test func outdoorTitles() {
        #expect(DayPlan.soundsOutdoors("Walk the dog") && DayPlan.soundsOutdoors("Kids' soccer") && !DayPlan.soundsOutdoors("Dentist") && !DayPlan.soundsOutdoors("Prune review"))
    }

    // MARK: Advice

    @Test func whatToTake() {
        func o(_ mm: Double?, _ prob: Double?, _ t: Double?, _ code: Int?, gust: Double = 4) -> Outside { Outside(Self.hour(Self.h(9), mm: mm, prob: prob, temp: t, code: code, gust: gust)) }
        #expect(o(1, 80, 10, 61).action == "Take an umbrella")
        #expect(o(1, 80, 0, 61).kind == .ice && o(1, 80, 0, 61).word == "Rain near freezing")
        #expect(o(1, 80, 0, 73).kind == .snow && o(0.1, 60, 3, 66).kind == .ice && o(2, 80, 20, 95).kind == .storm)
        #expect(o(0, 40, 10, 3).kind == .maybeRain && o(0, 5, 10, 3).kind == .dry && o(0, 5, 10, 2, gust: 15).kind == .wind)
        // A wet code that the model itself gives 5 % is dry; no numbers at all is not known.
        #expect(o(0, 5, 10, 51).kind == .dry)
        #expect(o(nil, nil, 10, 1).kind == .unknown && Outside(nil).kind == .unknown && Outside(nil).severity == .caution)
        #expect(o(1, 80, 1, 61).detail(TempStyle(.fahrenheit), .imperial) == "Rain near freezing, 34°, 80% chance of rain. Steps and paths may be icy.")
    }

    @Test func momentAdvice() {
        let walk = DayPlan(id: "w", title: "Walk the dog", start: Self.h(7), end: Self.h(7.5))
        let wet = Self.forecast { i, p in if i == 7 { p.precipMm = 1; p.precipProb = 80; p.code = 61 } }
        let d = Self.day([walk], wet)
        #expect(d.advice(at: Self.h(7.2)).head == "Take an umbrella." && d.advice(at: Self.h(7.2)).tone == .caution)
        #expect(d.advice(at: Self.h(7.2)).kicker == "7:12 AM, Walk the dog")
        #expect(d.advice(at: Self.h(6.1)).head == "Free until 7 AM.")
        #expect(d.advice(at: Self.h(9)).head == "Nothing more planned.")
        #expect(d.overview(kicker: "", end: Self.h(22)).head == "Take an umbrella at 7 AM.")
        // Dry: nothing to do, said as a forecast.
        #expect(Self.day([walk]).overview(kicker: "", end: Self.h(22)).head == "No bad weather forecast for your plans.")
    }

    /// Nothing that was not checked may read as good.
    @Test func gapsAreNeverGood() {
        let walk = DayPlan(id: "w", title: "Walk", start: Self.h(7), end: Self.h(8))
        for a in [Day.AlertState.failed, .checking, .outsideUS] {
            let o = Self.day([walk], alerts: a).overview(kicker: "", end: Self.h(22))
            #expect(o.tone == .unknown && o.body.contains(a == .checking ? "Still checking official alerts." : "Not checked: official alerts") && !o.head.contains("No bad weather"))
        }
        let none = Self.day([walk], nil)
        #expect(none.overview(kicker: "", end: Self.h(22)).tone == .unknown && none.advice(at: Self.h(7.5)).head == "No forecast for this.")
        #expect(none.advice(at: Self.h(12)).tone == .unknown)
        // One hour without a value is enough.
        let hole = Self.forecast { i, p in if i == 15 { p.precipMm = nil; p.precipProb = nil } }
        #expect(Self.day([walk], hole).overview(kicker: "", end: Self.h(22)).tone == .unknown)
        // A drive that is still being checked, or could not be, is not good either.
        let ana = DayPlan(id: "a", title: "Ana", start: Self.h(11), end: Self.h(15), place: Self.city)
        let d = Self.day([ana])
        #expect(d.overview(kicker: "", end: Self.h(22)).tone == .unknown && d.advice(at: Self.h(10.5)).tone == .unknown)
        let legs = d.timeline.legs.map(\.id)
        let failed = Self.day([ana], drives: Dictionary(uniqueKeysWithValues: legs.map { ($0, .failed("No route")) }))
        #expect(failed.gaps.contains("the drive to Iowa City") && failed.advice(at: Self.h(10.5)).head == "This drive could not be checked.")
    }

    @Test func alertsAtThePlace() {
        let walk = DayPlan(id: "w", title: "Walk", start: Self.h(16), end: Self.h(17))
        let storm = DayAlert(event: "Winter Storm Warning", from: Self.h(3), to: Self.h(18))
        let d = Self.day([walk], alerts: .known([storm]))
        #expect(d.advice(at: Self.h(16.5)).head == "Winter Storm Warning." && d.advice(at: Self.h(16.5)).body.hasPrefix("Winter Storm Warning until 6 PM."))
        #expect(d.advice(at: Self.h(20)).tone == .good)
        #expect(d.overview(kicker: "", end: Self.h(22)).tone == .bad)
        let tornado = Self.day([], alerts: .known([DayAlert(event: "Tornado Warning", from: Self.h(5), to: Self.h(6.5))]))
        #expect(tornado.overview(kicker: "", end: Self.h(22)).head == "Take shelter now.")
        // One for tomorrow names the day.
        let later = Self.day([walk], alerts: .known([DayAlert(event: "Blizzard Warning", from: Self.h(15), to: Self.h(9, day: 30))]))
        #expect(later.advice(at: Self.h(16.5)).body.contains("until 9 AM tomorrow"))
    }

    @Test func aPlaceThatWasNotFoundIsSaid() {
        let d = Self.day([DayPlan(id: "x", title: "Dentist", start: Self.h(9), end: Self.h(10), unknownPlace: "Suite 4")])
        #expect(d.advice(at: Self.h(9.5)).body.contains("There is no map position for Suite 4, so this is the weather in Des Moines."))
    }

    // MARK: Better times

    static func option(_ depart: Date, _ c: Condition) -> DepartureOption {
        let s = TripStoryTests.drive([(c, 22)]).map { x in var y = x; y.eta = depart.addingTimeInterval(x.offsetS); return y }
        return Departures.option(s, arrival: s.last!.eta, departure: depart, hazards: nil, units: .imperial)
    }

    @Test func movesADrive() {
        let ana = DayPlan(id: "a", title: "Ana", start: Self.h(11), end: Self.h(15), place: Self.city)
        let call = DayPlan(id: "l", title: "Call", start: Self.h(20), end: Self.h(20.5))
        let base = Self.day([ana, call])
        let leg = base.timeline.leg(to: ana)!
        let opts = base.candidateDepartures(for: leg)
        // It cannot leave in the past, and it must be over, and home again, before the call.
        #expect(opts.allSatisfy { $0 >= Self.h(6) } && !opts.isEmpty)
        #expect(base.candidateStarts(for: ana).allSatisfy { $0.addingTimeInterval(ana.duration + leg.duration) <= Self.h(20) })
        let ice = TripStoryTests.ice
        func check(_ c: (Date) -> Condition) -> Day {
            Self.day([ana, call], drives: [leg.id: .ready(DriveCheck(option: Self.option(leg.depart, ice), others: opts.map { Self.option($0, c($0)) }))])
        }
        let good = check { $0 > leg.depart ? TripStoryTests.fair : ice }
        let b = good.better(for: ana)
        #expect(b != nil && b!.depart! > leg.depart && b!.why == "Fair all the way.")
        #expect(good.issues.first?.planID == "a" && good.issues.first?.severity == .severe)
        // Nothing better, or only times with no forecast: no offer.
        #expect(check { _ in ice }.better(for: ana) == nil)
        #expect(check { _ in .noForecast }.better(for: ana) == nil)
    }

    @Test func aDriveIsCheckedAtEveryTimeFromOneForecast() {
        let t0 = Self.h(6)
        let hours = (0..<14).map { t0.timeIntervalSince1970 + Double($0) * 3600 }
        // Rain until 10 AM.
        let s = Journey.Series(time: hours, temperature2m: hours.map { _ in 12 }, precipitation: (0..<14).map { $0 <= 4 ? 2 : 0 }, rain: nil, snowfall: nil,
                               windGusts10m: nil, visibility: nil, weatherCode: (0..<14).map { $0 <= 4 ? 61 : 3 }, cloudCover: nil, isDay: nil)
        let r = RouteResult(engine: .osrm, coords: [[-93.6, 41.6], [-93, 41.6], [-92.4, 41.6]], cumM: [0, 50_000, 100_000], offsetS: [0, 1800, 3600], distanceM: 100_000, durationS: 3600, summary: "")
        let f = DriveForecast(route: r, idx: [0, 1, 2], points: r.coords.map { LngLat(lng: $0[0], lat: $0[1]) }, locs: r.coords.map { _ in .init(hourly: s, minutely15: nil) }, fetchedAt: t0)
        let c = f.check(departing: Self.h(8), others: [Self.h(11), Self.h(19)], hazards: nil, road: nil, now: Self.h(6), units: .imperial, clock: Self.clock)
        #expect(c.option.severity == .caution && c.others[0].severity == .clear && c.unchecked == ["weather warnings"])
        #expect(!c.others[1].hasWholeForecast)
        #expect(Departures.better(than: c.option, in: c.others)?.departure == Self.h(11))
        // About to leave: the road sensors matter, and not having them is said. Ice on one outranks the forecast.
        #expect(f.check(departing: Self.h(8), others: [], hazards: nil, road: nil, now: Self.h(7), units: .imperial, clock: Self.clock).unchecked == ["weather warnings", "road sensors"])
        let station = RwisStation(id: "S", name: "Tiffin", network: "IA_RWIS", lngLat: LngLat(lng: -93, lat: 41.6), obs: [PavementObs(time: Self.h(7.5), airF: 30, sensors: [(31, "Ice Warning")])])
        let road = RoadIce.evaluate(f.samples(departing: Self.h(8)), [station], now: Self.h(7.6))
        let icy = f.check(departing: Self.h(8), others: [], hazards: nil, road: road, now: Self.h(7.6), units: .imperial, clock: Self.clock)
        #expect(icy.option.severity == .severe && icy.sensorIce == "The road sensor at Tiffin reported ice at 7:30 AM.")
    }

    @Test func movesAWalkToTheNearestDryHour() {
        let walk = DayPlan(id: "w", title: "Walk", start: Self.h(12), end: Self.h(13))
        let f = Self.forecast { i, p in if (10..<14).contains(i) { p.precipMm = 1; p.precipProb = 90; p.code = 61 } }
        #expect(Self.day([walk], f).better(for: walk)?.start == Self.h(14))
        // Nor into the hours of an official alert, even a lesser one.
        let fog = DayAlert(event: "Dense Fog Advisory", from: Self.h(13), to: Self.h(16))
        #expect(Self.day([walk], f, alerts: .known([fog])).better(for: walk)?.start != Self.h(14))
        // Four o'clock is taken, and it is never moved into the dark.
        let busy = DayPlan(id: "b", title: "Work", start: Self.h(14), end: Self.h(22))
        #expect(Self.day([walk, busy], f).better(for: walk)?.start == Self.h(9))
        #expect(Self.day([walk]).better(for: walk) == nil)
        #expect(Self.day([walk], Self.forecast { _, p in p.precipMm = nil; p.precipProb = nil }).better(for: walk) == nil)
    }

    @Test func anAlertWithNoPlansStillSaysTheWeather() {
        let fog = DayAlert(event: "Dense Fog Advisory", from: Self.h(6), to: Self.h(12))
        let a = Self.day([], alerts: .known([fog])).overview(kicker: "", end: Self.h(22))
        #expect(a.head == "Dense Fog Advisory until 12 PM." && a.body.hasPrefix("In Des Moines. ") && a.body.count > 16)
        // Missing hours are not described.
        let gap = Self.forecast { i, p in if i == 15 { p.precipMm = nil; p.precipProb = nil } }
        #expect(Self.day([], gap, alerts: .known([fog])).overview(kicker: "", end: Self.h(22)).body == "In Des Moines.")
    }

    @Test func aGapIsSaidOnce() {
        let ana = DayPlan(id: "a", title: "Ana", start: Self.h(11), end: Self.h(15), place: Self.city)
        let base = Self.day([ana])
        let leg = base.timeline.leg(to: ana)!
        let o = Self.option(leg.depart, TripStoryTests.ice)
        let d = Self.day([ana], drives: Dictionary(uniqueKeysWithValues: base.timeline.legs.map { ($0.id, .ready(DriveCheck(option: o, unchecked: ["storm outlooks"]))) }))
        let body = d.overview(kicker: "", end: Self.h(22)).body
        #expect(body.components(separatedBy: "storm outlooks").count == 2)
    }

    // MARK: Away from the app

    /// A plan added just before leaving the app reaches the widget before its weather is read, and says nothing of it.
    @Test func theWidgetLearnsOfAPlanBeforeItsWeather() throws {
        let walk = DayPlan(id: "w", title: "Walk", start: Self.h(12), end: Self.h(13))
        let ana = DayPlan(id: "a", title: "Ana", start: Self.h(16), end: Self.h(17), place: Self.city)
        let read = DayGlance(lines: Self.day([walk]).glance(), checkedAt: Self.h(6), ends: Self.h(24))
        let more = DayGlance(unread: Self.day([walk, ana]).glance(), ends: Self.h(24))
        #expect(!read.samePlans(as: more, at: Self.h(6)))
        #expect(more.lines.map(\.title) == ["Walk", "Ana", "Nothing more planned"])
        #expect(more.lines.allSatisfy { $0.head.isEmpty && $0.why.isEmpty && $0.note.isEmpty && !$0.bad })
        #expect(!more.isRead && more.isOld(at: Self.h(6)) && read.isRead)
        // The same plans keep the advice already there, also once one of them is over.
        #expect(read.samePlans(as: DayGlance(unread: Self.day([walk]).glance(), ends: Self.h(24)), at: Self.h(6)))
        let both = DayGlance(lines: Self.day([walk, ana]).glance(), checkedAt: Self.h(6), ends: Self.h(24))
        #expect(both.samePlans(as: DayGlance(unread: Self.day([walk, ana], now: 14).glance(), ends: Self.h(24)), at: Self.h(14)))
        // Yesterday's are never today's, and a removed last plan is a change.
        #expect(!read.samePlans(as: DayGlance(unread: read.lines, ends: Self.h(48)), at: Self.h(6)))
        #expect(!read.samePlans(as: DayGlance(unread: [], ends: Self.h(24)), at: Self.h(6)))
        #expect(try JSONDecoder().decode(DayGlance.self, from: JSONEncoder().encode(more)) == more)
    }

    @Test func theWidgetShowsTheNextPlan() {
        let walk = DayPlan(id: "w", title: "Walk", start: Self.h(12), end: Self.h(13))
        let ana = DayPlan(id: "a", title: "Ana", start: Self.h(16), end: Self.h(17), place: Self.city)
        let wet = Self.forecast { i, p in if (10..<14).contains(i) { p.precipMm = 1; p.precipProb = 90; p.code = 61 } }
        let l = Self.day([walk, ana], wet).glance()
        #expect(l.map(\.title) == ["Walk", "Ana", "Nothing more planned"])
        #expect(l.map(\.from) == [.distantPast, Self.h(12), Self.h(16)])
        #expect(l[0].head == "Take an umbrella." && l[0].when == "12 PM" && l[0].note == "")
        // A drive that was not checked is said, not passed over for the fair weather there.
        #expect(l[1].head == "Checking this drive." && l[1].note.hasPrefix("Leave at "))
        #expect(Self.day([]).glance().isEmpty)

        let g = DayGlance(lines: l, checkedAt: Self.h(6), ends: Self.h(24))
        #expect(g.line(at: Self.h(11))?.title == "Walk" && g.line(at: Self.h(12))?.title == "Ana")
        #expect(l[0].why.hasPrefix("Light rain") && g.next(at: Self.h(11))?.title == "Ana" && g.next(at: Self.h(12)) == nil)
        // Old advice is not shown as if it were new, and yesterday's plans are gone.
        #expect(!g.isOld(at: Self.h(8)) && g.isOld(at: Self.h(9)) && g.line(at: Self.h(25)) == nil)
        #expect(g.changes(from: Self.h(10)) == [Self.h(10), Self.h(12), Self.h(16), Self.h(24)])
    }

    @Test func notifiesOnceAndOnlyWhatMatters() {
        let walk = DayPlan(id: "w", title: "Walk", start: Self.h(12), end: Self.h(13))
        func notices(_ code: Int, _ mm: Double, hours: Range<Int> = 10..<14, now: Double = 8, seen: Set<String> = []) -> [PlanNotice] {
            let f = Self.forecast { i, p in if hours.contains(i) { p.precipMm = mm; p.precipProb = 90; p.code = code } }
            return PlanNotifier.toNotify(Self.day([walk], f, now: now), notified: seen)
        }
        let rain = notices(61, 1)
        #expect(rain.count == 1 && rain[0].title == "Walk, 12 PM" && rain[0].body.hasSuffix("2 PM looks better."))
        #expect(notices(61, 1, seen: [rain[0].id]).isEmpty)
        // It turned into a thunderstorm: said once more, and then no more, even if it eases.
        let storm = notices(95, 5, seen: [rain[0].id])
        #expect(storm.count == 1)
        #expect(notices(61, 1, seen: [storm[0].id]).isEmpty)
        // Rain all day with nowhere to move it to is not news; nothing at night; nothing already begun.
        #expect(notices(61, 1, hours: 0..<48).isEmpty)
        #expect(notices(95, 5, now: 6).isEmpty && notices(95, 5, now: 12.5).isEmpty)
        // A drive in ice both ways is said once; a way back that turns bad is said.
        let ana = DayPlan(id: "a", title: "Ana", start: Self.h(11), end: Self.h(15), place: Self.city)
        let legs = Self.day([ana]).timeline.legs
        func drive(_ there: Condition) -> [PlanNotice] {
            let s = legs.map { ($0.id, LegState.ready(DriveCheck(option: Self.option($0.depart, $0.isHome ? TripStoryTests.ice : there)))) }
            return PlanNotifier.toNotify(Self.day([ana], drives: Dictionary(uniqueKeysWithValues: s), now: 7), notified: [])
        }
        #expect(drive(TripStoryTests.ice).map(\.title) == ["Ana, 11 AM"])
        #expect(drive(TripStoryTests.fair).map(\.title) == ["The way back, 3 PM"])
        // The evening before, it says which day.
        let morning = DayPlan(id: "m", title: "Run", start: Self.h(8, day: 30), end: Self.h(9, day: 30))
        let f = Self.forecast { i, p in if (30..<36).contains(i) { p.precipMm = 5; p.precipProb = 90; p.code = 95 } }
        #expect(PlanNotifier.toNotify(Self.day([morning], f, now: 18), notified: []).first?.title == "Run, 8 AM tomorrow")
    }

    @Test func onlyOffersWhatIsYoursToMove() {
        func offer(_ hours: Double, _ edit: (inout DayPlan) -> Void) -> Bool {
            var p = DayPlan(id: "p", title: "Dentist", start: Self.h(10), end: Self.h(11), place: Self.city)
            edit(&p)
            return BetterTime(plan: p, start: Self.h(10 + hours), depart: nil, why: "").isWorthOffering
        }
        #expect(!offer(2) { $0.source = .calendar })
        #expect(offer(2) { $0.source = .calendar; $0.title = "Walk" })
        #expect(offer(2) { $0.source = .calendar; $0.place = nil })
        #expect(offer(2) { $0.source = .typed } && !offer(6) { $0.source = .typed })
    }

    @Test func findsATime() {
        let work = DayPlan(id: "b", title: "Work", start: Self.h(8), end: Self.h(14))
        let d = Self.day([work])
        let w = d.find(.walk, from: Self.h(6), to: Self.h(22))
        #expect(w.start == Self.h(14) && w.goodUntil == Self.h(17) && w.cells.count == 32)
        #expect(d.find(.wash, from: Self.h(6), to: Self.h(22)).start == Self.h(8))
        #expect(d.find(.eat, from: Self.h(6), to: Self.h(22)).body == "It is too cold in the daylight hours.")
        #expect(d.find(.stars, from: Self.h(6), to: Self.h(22)).body == "Cloud covers the sky while it is dark.")
        let clear = Self.day([work], Self.forecast { _, p in p.cloudPct = 5 })
        #expect(clear.find(.stars, from: Self.h(6), to: Self.h(22)).start == Self.h(18))
        #expect(Self.day([work], nil).find(.walk, from: Self.h(6), to: Self.h(22)).body == "The forecast for these hours could not be read.")
        // Never offered under a warning, and an alert check that failed is said.
        let storm = DayAlert(event: "Winter Storm Warning", from: Self.h(6), to: Self.h(22))
        #expect(Self.day([work], alerts: .known([storm])).find(.walk, from: Self.h(6), to: Self.h(22)).start == nil)
        #expect(Self.day([work], alerts: .failed).find(.walk, from: Self.h(6), to: Self.h(22)).body.hasSuffix("Official alerts were not checked."))
        // A cold day still has room for a walk; fog does not.
        #expect(Self.day([work], Self.forecast { _, p in p.tempC = -2; p.apparentC = -5 }).find(.walk, from: Self.h(6), to: Self.h(22)).start != nil)
        #expect(Self.day([work], Self.forecast { _, p in p.code = 45 }).find(.walk, from: Self.h(6), to: Self.h(22)).body.hasPrefix("Fog is forecast"))
    }
}

@Suite struct SkyToneTests {
    static func tone(known: Bool = true, storm: Bool = false, snow: Bool = false, rain: Bool = false, fog: Bool = false, light: Bool = true, cloud: Double = 0.2) -> SkyTone {
        SkyTone(known: known, storm: storm, snowOrIce: snow, rain: rain, fog: fog, light: light, cloud: cloud)
    }

    @Test func theWorstOutsideGivesTheColour() {
        #expect(Self.tone() == .sun && Self.tone(cloud: 0.9) == .cloud && Self.tone(light: false) == .night)
        #expect(Self.tone(rain: true, fog: true, light: false) == .rain && Self.tone(fog: true, light: false) == .fog)
        #expect(Self.tone(storm: true, snow: true, rain: true) == .storm && Self.tone(snow: true, rain: true) == .snow)
        // A forecast that was not read is never a sunny button.
        #expect(Self.tone(known: false) == .unknown)
    }

    /// The words on every colour can be read: a contrast of at least 4.5 to 1.
    @Test func theWordsCanBeRead() {
        func light(_ c: UInt) -> Double {
            let p = [16, 8, 0].map { s -> Double in
                let v = Double((c >> UInt(s)) & 0xFF) / 255
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]
        }
        for t in SkyTone.allCases {
            let (a, b) = (light(t.fill), light(t.ink))
            #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 4.5, "\(t)")
        }
        #expect(Set(SkyTone.allCases.map(\.fill)).count == SkyTone.allCases.count)
    }
}

@Suite struct CalendarRulesTests {
    static func event(_ edit: (inout CalendarEventFacts) -> Void = { _ in /* As it is. */ }) -> CalendarEventFacts {
        var e = CalendarEventFacts(id: "1", title: "Lunch", start: DayTests.h(12), end: DayTests.h(13))
        edit(&e)
        return e
    }

    @Test func onlyOnesOwnEventsMove() {
        #expect(CalendarRules.canMove(Self.event()))
        #expect(!CalendarRules.canMove(Self.event { $0.hasGuests = true }))
        #expect(!CalendarRules.canMove(Self.event { $0.isInvitation = true }))
        #expect(!CalendarRules.canMove(Self.event { $0.calendarIsWritable = false }))
        #expect(CalendarRules.plan(Self.event { $0.hasGuests = true }, found: nil, correction: nil)?.movable == false)
    }

    @Test func eventsThatAreNotPlans() {
        let none: [(inout CalendarEventFacts) -> Void] = [{ $0.isAllDay = true }, { $0.isCancelled = true }, { $0.isDeclined = true }, { $0.end = $0.start }]
        for f in none { #expect(CalendarRules.plan(Self.event(f), found: nil, correction: nil) == nil) }
        #expect(CalendarRules.plan(Self.event(), found: nil, correction: PlanCorrection(hidden: true)) == nil)
        #expect(CalendarRules.plan(Self.event { $0.title = " " }, found: nil, correction: nil)?.title == "Event")
    }

    @Test func placesOfEvents() {
        let cafe = Self.event { $0.location = "Cafe Diem\n229 Main St, Ames, IA" }
        #expect(CalendarRules.plan(cafe, found: desMoines, correction: nil)?.place?.name == "Cafe Diem")
        // Not found on the map: said, not guessed.
        let lost = CalendarRules.plan(cafe, found: nil, correction: nil)
        #expect(lost?.place == nil && lost?.unknownPlace == "Cafe Diem")
        // An online meeting is wherever the person is.
        let call = CalendarRules.plan(Self.event { $0.location = "https://zoom.us/j/1" }, found: desMoines, correction: nil)
        #expect(call?.place == nil && call?.unknownPlace == nil)
        #expect(!CalendarRules.isAddress("Microsoft Teams Meeting") && CalendarRules.isAddress("Lincoln Elementary"))
        #expect(CalendarRules.plan(cafe, found: desMoines, correction: PlanCorrection(travel: .walk, outdoors: true))?.isOutdoors == true)
    }
}

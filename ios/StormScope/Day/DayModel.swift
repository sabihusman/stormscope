import Foundation
import Observation
import StormScopeKit
import UIKit
import UserNotifications
import WidgetKit

/// "My day": the plans of the day shown, the weather where each one is, and the drives between them. The rules and the
/// words are in StormScopeKit (DayPlan, DayAdvice, DayMoves); this asks the sources and keeps the answers.
@MainActor @Observable
final class DayModel {
    /// Everything the screen shows, worked out once per change, so dragging through the day stays light.
    struct Shown {
        var day: Day
        var start: Date
        var end: Date
        var overview: Day.Advice
        /// A better time for each plan the weather gets in the way of, where there is one.
        var fixes: [String: BetterTime]
        /// The one offered for the whole day: for the plan its line is about, or else the first that has one.
        var fix: BetterTime?
        /// Plans the weather gets in the way of.
        var troubled: Set<String>
        /// The drawing's path, and the strip's half hours.
        var path: ScenePath
        var cells: [Cell]
    }

    /// One half hour on the strip.
    enum Cell { case unknown, bad, wet, night, grey, sun }

    /// One drive's forecast for the day, and what is known about its alerts and road sensors.
    private struct Study {
        var forecast: DriveForecast?
        var error: String?
        var hazards: HazardReport?
        var hazardsAt: Date?
        var road: RoadReport?
    }

    private(set) var shown: Shown?
    /// 0 is today, 6 the last day the forecast covers.
    private(set) var offset = 0
    private(set) var typed: [DayPlan]
    let calendar = CalendarStore()
    /// The last move, so it can be taken back.
    private(set) var undo: (plan: DayPlan, movedTo: Date)?
    var moveError: String?

    unowned var app: AppModel!
    private var forecasts: [String: Resource<PlaceForecast>] = [:]
    private var alerts: [String: Resource<AlertsData>] = [:]
    private var routes: [RouteKey: RouteResult] = [:]
    private var studies: [String: Study] = [:]
    private var task: Task<Void, Never>?
    /// What the widget was last given.
    @ObservationIgnored private var shared: DayGlance?

    private static let key = "stormscope.day.plans"
    private static let forecastHolds: TimeInterval = 1800
    /// Drives checked per day at most: each one asks the forecast for every 10 minutes of its route.
    private static let maxDrives = 6

    init() {
        let saved = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([DayPlan].self, from: $0) } ?? []
        // Yesterday's plans are done.
        typed = saved.filter { $0.end > Date.now.addingTimeInterval(-86400) }
        calendar.onChange = { [weak self] in self?.reload() }
    }

    // MARK: The day shown

    var zone: TimeZone { app.conditions.data?.timeZone ?? .current }
    var cal: Calendar {
        var c = Calendar.current
        c.timeZone = zone
        return c
    }

    func dayStart(_ offset: Int) -> Date {
        let c = cal
        return c.date(byAdding: .day, value: offset, to: c.startOfDay(for: .now)) ?? .now
    }

    /// The person's own 12- or 24-hour clock, in the place's time zone; whole hours without ":00".
    var clock: @Sendable (Date) -> String {
        var short = Date.FormatStyle(timeZone: zone).hour()
        short.locale = .current
        var long = Date.FormatStyle(timeZone: zone).hour().minute()
        long.locale = .current
        let c = cal
        return { [short, long, c] d in
            // To the nearest minute, so 8:59:59 reads 9.
            let r = Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 60).rounded() * 60)
            return r.formatted(c.component(.minute, from: r) == 0 ? short : long)
        }
    }

    func title(_ offset: Int) -> String {
        switch offset {
        case 0: "Today"
        case 1: "Tomorrow"
        default: dayStart(offset).formatted(Date.FormatStyle(timeZone: zone).weekday(.wide))
        }
    }

    func show(_ o: Int) {
        offset = min(max(0, o), 6)
        reload()
    }

    /// Typed plans and calendar events of the day shown.
    private func plans(on o: Int) -> [DayPlan] {
        let a = dayStart(o)
        let b = dayStart(o + 1)
        return (typed + calendar.plans(from: a, to: b, looking: o == offset)).filter { $0.start < b && $0.end > a && $0.start >= a }
    }

    // MARK: Typed plans

    func save(_ p: DayPlan) {
        typed.removeAll { $0.id == p.id }
        typed.append(p)
        store()
        reload()
    }

    func delete(_ p: DayPlan) {
        typed.removeAll { $0.id == p.id }
        store()
        reload()
    }

    /// "Forget my location and recent places": the typed plans hold places too.
    func forget() {
        typed = []
        UserDefaults.standard.removeObject(forKey: Self.key)
        calendar.forget()
        placeChanged()
        shown = nil
        shared = nil
    }

    private func store() {
        if let d = try? JSONEncoder().encode(typed) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    // MARK: Moving a plan

    /// Moves a plan, after the person confirmed it. A calendar event is changed in the calendar, this one occurrence only.
    func move(_ b: BetterTime) {
        moveError = nil
        var before = b.plan
        if b.plan.source == .calendar {
            do {
                before.id = try calendar.move(b.plan, to: b.start)
            } catch {
                moveError = "The event could not be moved: \(error.localizedDescription)"
                return
            }
        } else if let i = typed.firstIndex(where: { $0.id == b.plan.id }) {
            typed[i] = typed[i].moved(to: b.start)
            store()
        }
        undo = (before, b.start)
        reload()
    }

    /// Puts the last moved plan back where it was.
    func undoMove() {
        guard let u = undo else { return }
        moveError = nil
        undo = nil
        if u.plan.source == .calendar {
            do {
                _ = try calendar.move(u.plan.moved(to: u.movedTo), to: u.plan.start)
            } catch {
                moveError = "The event could not be moved back: \(error.localizedDescription)"
                return
            }
        } else if let i = typed.firstIndex(where: { $0.id == u.plan.id }) {
            typed[i] = typed[i].moved(to: u.plan.start)
            store()
        }
        reload()
    }

    func forgetUndo() { undo = nil }

    // MARK: Asking the sources

    /// The place changed: its drives and forecasts are no longer the day's.
    func placeChanged() {
        task?.cancel()
        forecasts = [:]
        alerts = [:]
        studies = [:]
        reload()
    }

    /// Shows what is known at once, then asks for what is missing or old.
    func reload() {
        rebuild()
        task?.cancel()
        guard app.place != nil else { return }
        task = Task { await load() }
    }

    private func load() async {
        await calendar.findPlaces(near: app.place?.lngLat)
        guard !Task.isCancelled else { return }
        rebuild()
        guard let tl = shown?.day.timeline else { return }
        let home = Day.key(tl.home.lngLat)
        // One spot per kilometre or so: the weather services get a rough position, not the address.
        let keys = Set(tl.plans.compactMap { $0.place.map { Day.key($0.lngLat) } }).subtracting([home])
        await withTaskGroup(of: Void.self) { g in
            for k in keys {
                g.addTask { await self.loadForecast(k) }
                g.addTask { await self.loadAlerts(k) }
            }
            g.addTask { await self.loadDrives() }
        }
    }

    private static func spot(_ key: String) -> LngLat? {
        let p = key.split(separator: ",").compactMap { Double($0) }
        return p.count == 2 ? LngLat(lng: p[1], lat: p[0]) : nil
    }

    private func loadForecast(_ k: String) async {
        guard let p = Self.spot(k) else { return }
        if let r = forecasts[k], r.error == nil, let t = r.freshness?.fetchedAt, Date.now.timeIntervalSince(t) < Self.forecastHolds { return }
        forecasts[k, default: Resource()].startLoading()
        do {
            let f = try await OpenMeteo.placeForecast(p)
            forecasts[k, default: Resource()].succeed(f, freshness: Freshness(fetchedAt: .now, dataTime: f.current.time, source: OpenMeteo.source, sourceURL: OpenMeteo.sourceURL))
        } catch {
            guard !Task.isCancelled else { return }
            forecasts[k, default: Resource()].fail(describeError(error))
        }
        rebuild()
    }

    private func loadAlerts(_ k: String) async {
        guard let p = Self.spot(k) else { return }
        if let r = alerts[k], r.error == nil, let t = r.freshness?.fetchedAt, Date.now.timeIntervalSince(t) < NowLogic.alertsEvery { return }
        alerts[k, default: Resource()].startLoading()
        do {
            let a = try await NWS.activeAlerts(p)
            alerts[k, default: Resource()].succeed(a, freshness: Freshness(fetchedAt: .now, source: NWS.source, sourceURL: NWS.sourceURL))
        } catch {
            guard !Task.isCancelled else { return }
            alerts[k, default: Resource()].fail(describeError(error))
        }
        rebuild()
    }

    /// The study of a drive is kept per route and day, so moving a plan re-reads it without asking again.
    private func studyKey(_ l: DayLeg) -> String { "\(offset)|\(RouteKey(l.from.lngLat, l.to.lngLat).text)" }

    private func loadDrives() async {
        let day = offset
        var done = Set<String>()
        // Routes first, one at a time: they change when each trip starts.
        for l in driveLegs() where routes[RouteKey(l.from.lngLat, l.to.lngLat)] == nil {
            let k = studyKey(l)
            do {
                let set = try await Routing.route(l.from.lngLat, l.to.lngLat)
                routes[RouteKey(l.from.lngLat, l.to.lngLat)] = set.routes.first
                studies[k]?.error = nil
            } catch {
                guard !Task.isCancelled else { return }
                studies[k, default: Study()].error = "No route was found: \(describeError(error))."
            }
            guard !Task.isCancelled else { return }
            rebuild()
        }
        for l in driveLegs() where l.arrive > .now {
            let k = studyKey(l)
            guard done.insert(k).inserted, let r = routes[RouteKey(l.from.lngLat, l.to.lngLat)] else { continue }
            var s = studies[k] ?? Study()
            if s.forecast == nil || Date.now.timeIntervalSince(s.forecast!.fetchedAt) > Self.forecastHolds {
                do {
                    s.forecast = try await Journey.forecast(r, from: max(.now, dayStart(day)), to: dayStart(day + 1))
                    s.error = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    // An older forecast of the same drive stays, with its time.
                    if s.forecast == nil { s.error = "The weather along the way could not be read: \(describeError(error))." }
                }
                guard !Task.isCancelled else { return }
                studies[k] = s
                rebuild()
            }
            guard let f = s.forecast else { continue }
            let samples = f.samples(departing: l.depart)
            if s.hazardsAt.map({ Date.now.timeIntervalSince($0) > NowLogic.alertsHold }) ?? true {
                let h = await HazardSources.report(route: r, samples: samples)
                guard !Task.isCancelled else { return }
                s.hazards = h
                s.hazardsAt = .now
            }
            if DriveForecast.sensorsCount(for: l.depart, now: .now) {
                let (stations, failed) = await RWIS.current(states: HazardSources.states(for: HazardSources.bbox(r.coords, pad: 0.1)))
                guard !Task.isCancelled else { return }
                var rep = RoadIce.evaluate(samples, stations, now: .now)
                rep.failed = failed
                s.road = rep
            }
            studies[k] = s
            rebuild()
        }
    }

    private func driveLegs() -> [DayLeg] { Array((shown?.day.timeline.legs ?? []).filter { $0.mode == .drive }.prefix(Self.maxDrives)) }

    // MARK: Putting it together

    /// Works the day out again from what is known.
    func rebuild() {
        guard let home = app.place else { shown = nil; return }
        let now = Date.now
        let tl = DayTimeline(home: home, plans: plans(on: offset), drives: routes.mapValues(\.durationS))
        let homeKey = Day.key(home.lngLat)
        var f = forecasts.compactMapValues(\.data)
        f[homeKey] = app.conditions.data
        var a: [String: Day.AlertState] = [:]
        for (k, r) in alerts { a[k] = Self.state(r, now) }
        a[homeKey] = Self.state(app.alerts, now)
        let first = dayStart(offset)
        let from = offset == 0 ? now : first.addingTimeInterval(5 * 3600)
        var day = Day(timeline: tl, forecasts: f, alerts: a, drives: [:], now: now, from: from, style: Day.Style(units: app.units, temps: app.temps, clock: clock))
        for (i, l) in tl.legs.filter({ $0.mode == .drive }).enumerated() {
            let s = studies[studyKey(l)]
            if let fc = s?.forecast {
                // Until the first alert check lands, the drive is still being checked.
                if s?.hazardsAt == nil { day.drives[l.id] = .checking; continue }
                let held = s?.hazardsAt.map { now.timeIntervalSince($0) <= 2 * NowLogic.alertsHold } ?? false
                day.drives[l.id] = .ready(fc.check(departing: l.depart, others: day.candidateDepartures(for: l), hazards: held ? s?.hazards : nil, road: s?.road, now: now,
                                                   units: app.units, clock: clock))
            } else if let e = s?.error {
                day.drives[l.id] = .failed(e)
            } else if i >= Self.maxDrives {
                day.drives[l.id] = .failed("Only the first \(Self.maxDrives) drives of a day are checked.")
            } else {
                day.drives[l.id] = .checking
            }
        }
        let start = offset == 0 ? cal.dateInterval(of: .hour, for: now)?.start ?? now : min(first.addingTimeInterval(6 * 3600), tl.legs.first?.depart ?? .distantFuture, tl.plans.first?.start ?? .distantFuture)
        let last = max(tl.plans.last?.end ?? first, tl.legs.last?.arrive ?? first)
        // Until 10 PM, or an hour after the last thing; late in the evening, at least the next three hours.
        let end = max(first.addingTimeInterval(22 * 3600), last.addingTimeInterval(3600), start.addingTimeInterval(3 * 3600))
        let issues = day.issues
        let kicker = offset == 0 ? nowLine ?? "\(title(0)), \(clock(now))" : first.formatted(Date.FormatStyle(timeZone: zone).weekday(.wide).month().day())
        let overview = day.overview(kicker: kicker, end: end)
        let troubled = Set(issues.compactMap(\.planID))
        let fixes = day.offers
        let fix = overview.planID.flatMap { fixes[$0] } ?? tl.plans.lazy.compactMap { fixes[$0.id] }.first
        shown = Shown(day: day, start: start, end: end, overview: overview, fixes: fixes, fix: fix, troubled: troubled,
                      path: ScenePath(day), cells: Self.cells(day, start, end))
        share(day)
    }

    /// "Now 33°, fog": the place's current reading, while it is current.
    private var nowLine: String? {
        guard let c = app.conditions.data?.current, let t = c.tempC, let at = app.conditions.freshness?.fetchedAt, Date.now.timeIntervalSince(at) < 3600 else { return nil }
        return "Now \(app.temps.shortText(t)), \(WMO.describe(c.code, isDay: c.isDay).label.lowercased())"
    }

    // MARK: Away from the app

    /// Keeps today for the widget, once everything in it has been read or has failed. Until then only a change of plans
    /// is kept, without their weather: the widget must not go on saying "Nothing more planned" after one was added.
    private func share(_ day: Day) {
        guard offset == 0, let read = oldestForecast else { return }
        guard day.checking.isEmpty else {
            let g = DayGlance(unread: day.glance(), ends: dayStart(1))
            if let held = shared ?? app.shared.day, held.samePlans(as: g, at: day.now) { return }
            keep(g)
            return
        }
        if app.tab == .day, UIApplication.shared.applicationState == .active {
            // Seen on the screen: not announced afterwards as if new.
            let seen = PlanNotifier.toNotify(day, notified: Set(app.shared.notifiedPlans))
            if !seen.isEmpty { app.shared.notifiedPlans = AlertNotifier.remember(seen.map(\.id), in: app.shared.notifiedPlans) }
        }
        keep(DayGlance(lines: day.glance(), checkedAt: read, ends: dayStart(1)))
    }

    private func keep(_ g: DayGlance) {
        guard g != shared else { return }
        shared = g
        app.shared.day = g
        WidgetCenter.shared.reloadTimelines(ofKind: "StormScopeDay")
    }

    /// Reads the day again while the app is closed: for the widget, and to say when the weather gets in the way of a
    /// plan. From 5 PM it also looks at tomorrow. It has its own model, so the day on screen is left alone.
    static func checkInBackground(_ app: AppModel) async {
        let m = DayModel()
        m.app = app
        guard app.place != nil, !(m.typed.isEmpty && m.calendar.access != .on) else { return }
        await app.refresh()
        for o in m.cal.component(.hour, from: .now) >= 17 ? [0, 1] : [0] {
            guard !Task.isCancelled else { return }
            m.offset = o
            m.rebuild()
            await m.load()
            await m.notify()
        }
    }

    private func notify() async {
        guard let day = shown?.day, day.checking.isEmpty, app.shared.notifyPlans else { return }
        let center = UNUserNotificationCenter.current()
        let s = await center.notificationSettings().authorizationStatus
        guard s == .authorized || s == .provisional else { return }
        for n in PlanNotifier.toNotify(day, notified: Set(app.shared.notifiedPlans)).prefix(2) {
            let c = UNMutableNotificationContent()
            c.title = n.title
            c.body = n.body
            c.sound = .default
            c.threadIdentifier = "stormscope.plans"
            c.userInfo = ["plan": n.start.timeIntervalSince1970]
            guard (try? await center.add(UNNotificationRequest(identifier: n.id, content: c, trigger: nil))) != nil else { continue }
            app.shared.notifiedPlans = AlertNotifier.remember([n.id], in: app.shared.notifiedPlans)
        }
    }

    /// The first later day with a good time for something, when the day shown has none.
    func later(_ a: Activity) -> (offset: Int, time: FoundTime)? {
        guard let home = app.place, app.conditions.data != nil, offset < 6 else { return nil }
        let key = Day.key(home.lngLat)
        for o in (offset + 1)...6 {
            let start = dayStart(o)
            let day = Day(timeline: DayTimeline(home: home, plans: plans(on: o), drives: routes.mapValues(\.durationS)), forecasts: [key: app.conditions.data!],
                          alerts: [key: Self.state(app.alerts, .now)], drives: [:], now: .now, from: start.addingTimeInterval(5 * 3600), style: Day.Style(units: app.units, temps: app.temps, clock: clock))
            let f = day.find(a, from: start.addingTimeInterval(6 * 3600), to: start.addingTimeInterval(22 * 3600))
            if f.start != nil { return (o, f) }
        }
        return nil
    }

    private static func cells(_ day: Day, _ start: Date, _ end: Date) -> [Cell] {
        stride(from: start.timeIntervalSince1970, to: end.timeIntervalSince1970, by: 1800).map { s in
            let t = max(day.from, Date(timeIntervalSince1970: s + 900))
            let m = day.timeline.moment(t)
            if let l = m.leg, l.mode == .drive {
                guard case .ready(let c)? = day.drives[l.id], let x = c.option.stretches.last(where: { $0.start <= t }) ?? c.option.stretches.first, x.condition != .noForecast else { return .unknown }
                if x.severity >= .hazardous { return .bad }
                if x.severity == .caution { return .wet }
            }
            let o = day.outside(t, at: m.place)
            switch o.kind {
            case .unknown: return .unknown
            case .storm, .ice, .snow: return .bad
            case .rain: return .wet
            default:
                if !Sun.isLight(t, at: m.place.lngLat) { return .night }
                return (day.forecast(m.place)?.hour(at: t)?.cloudPct ?? 0) >= 80 ? .grey : .sun
            }
        }
    }

    private static func state(_ r: Resource<AlertsData>, _ now: Date) -> Day.AlertState {
        switch NowLogic.known(r, now: now) {
        case .count: .known((r.data?.alerts ?? []).map(DayAlert.init))
        case .unknown(.checking): .checking
        case .unknown(.failed): .failed
        case .unknown(.outsideUS): .outsideUS
        }
    }

    private var oldestForecast: Date? {
        ([app.conditions.freshness?.fetchedAt] + forecasts.values.map { $0.freshness?.fetchedAt } + studies.values.map { $0.forecast?.fetchedAt }).compactMap { $0 }.min()
    }

    /// "Open-Meteo · 4 min ago, NWS alerts · 1 min ago": the oldest reading of each source behind the day.
    func sourceLine(now: Date) -> String {
        let f = oldestForecast
        let a = ([app.alerts.freshness?.fetchedAt] + alerts.values.map { $0.freshness?.fetchedAt }).compactMap { $0 }.min()
        var out: [String] = []
        if let f { out.append("Forecast: Open-Meteo, \(TimeText.ago(f, now: now))") }
        if let a { out.append("Alerts: NWS, \(TimeText.ago(a, now: now))") }
        return out.joined(separator: " · ")
    }
}

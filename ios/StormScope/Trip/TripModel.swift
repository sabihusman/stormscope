import Foundation
import Observation
import StormScopeKit

/// The trip: from the place to a destination, leaving now or later. The iOS counterpart of the journey slice of
/// src/state/store.ts and its pipeline in DataController.tsx: route (Valhalla → OSRM), then the forecast at every
/// stop's ETA, then official hazards and pavement sensors along the way. Every step carries the trip's generation, so a
/// result for a trip that has since changed is dropped.
@MainActor @Observable
final class TripModel {
    private(set) var to: Place?
    /// nil = leave now (resolved when the forecast is asked for).
    private(set) var departure: Date?
    var routes = Resource<RouteSet>()
    private(set) var selected = 0
    var weather = Resource<JourneyWeather>()
    var hazards = Resource<HazardReport>()
    var road = Resource<RoadReport>()
    /// The drive at other departure times (loaded when the "When to leave" sheet opens).
    var options = Resource<[DepartureOption]>()
    /// The town each stretch ends by, by route vertex.
    private(set) var towns: [Int: String] = [:]
    private(set) var recentDests: [Place]
    /// Draw the route on the map (a switch, remembered).
    var routeOnMap: Bool {
        didSet { UserDefaults.standard.set(routeOnMap, forKey: Keys.onMap) }
    }
    /// Bumped when a new route lands, so the map fits it once.
    private(set) var routeVersion = 0

    private var gen = 0
    private var from: LngLat?
    private var weatherTask: Task<Void, Never>?
    private var townTask: Task<Void, Never>?
    /// Whether `options` were checked against the route's alerts (they can load before the alerts do).
    private var optionsHadAlerts = false

    private enum Keys {
        static let dests = "stormscope.dests"
        static let onMap = "stormscope.routeOnMap"
    }

    init() {
        recentDests = UserDefaults.standard.data(forKey: Keys.dests).flatMap { try? JSONDecoder().decode([Place].self, from: $0) } ?? []
        routeOnMap = UserDefaults.standard.object(forKey: Keys.onMap) as? Bool ?? true
    }

    var route: RouteResult? {
        guard let r = routes.data?.routes, r.indices.contains(selected) else { return nil }
        return r[selected]
    }

    // MARK: - Choosing

    func setDestination(_ p: Place, from place: LngLat?) {
        to = p
        recentDests = Array(([p] + recentDests.filter { $0.name != p.name }).prefix(5))
        if let d = try? JSONEncoder().encode(recentDests) { UserDefaults.standard.set(d, forKey: Keys.dests) }
        plan(from: place)
    }

    func removeRecent(_ name: String) {
        recentDests.removeAll { $0.name == name }
        if let d = try? JSONEncoder().encode(recentDests) { UserDefaults.standard.set(d, forKey: Keys.dests) }
    }

    /// "Forget my location": the recent destinations go too.
    func forgetRecentDests() {
        recentDests = []
        UserDefaults.standard.removeObject(forKey: Keys.dests)
    }

    func clear() {
        gen += 1
        to = nil
        routes = Resource()
        resetDownstream()
        selected = 0
    }

    func setDeparture(_ d: Date?) {
        departure = d
        loadWeather()
    }

    /// Draw the route on the map and frame it.
    func showOnMap() {
        routeOnMap = true
        routeVersion += 1
    }

    func select(_ i: Int) {
        guard i != selected, routes.data?.routes.indices.contains(i) == true else { return }
        selected = i
        gen += 1
        resetDownstream()
        routeVersion += 1
        loadWeather()
    }

    /// The place moved: the trip starts from the new place.
    func placeChanged(_ p: LngLat?) {
        guard p != from else { return }
        if to != nil { plan(from: p) } else { from = p }
    }

    private func resetDownstream() {
        weather = Resource()
        hazards = Resource()
        road = Resource()
        options = Resource()
        townTask?.cancel()
        towns = [:]
    }

    // MARK: - Pipeline

    func retryRoute() { plan(from: from) }
    func retryWeather() { loadWeather() }

    /// Ask again for the alerts and the road sensors (after one of them could not be read).
    func retryChecks() async {
        guard let r = route, let w = weather.data else { return }
        let g = gen
        async let h: Void = checkHazards(r, w, g)
        async let rd: Void = readRoad(r, w, g)
        _ = await (h, rd)
    }

    private func plan(from place: LngLat?) {
        from = place
        gen += 1
        let g = gen
        resetDownstream()
        selected = 0
        guard let a = place, let b = to?.lngLat else { return }
        routes = Resource()
        routes.startLoading()
        Task {
            do {
                let set = try await Routing.route(a, b)
                guard g == gen else { return }
                let src = set.engine == .valhalla ? "Valhalla (FOSSGIS)" : "OSRM"
                routes.succeed(set, freshness: Freshness(fetchedAt: .now, source: src, sourceURL: URL(string: set.engine == .valhalla ? "https://valhalla1.openstreetmap.de" : "https://router.project-osrm.org")!))
                routeVersion += 1
                loadWeather()
            } catch {
                guard g == gen else { return }
                routes.fail(describeError(error))
            }
        }
    }

    private func loadWeather() {
        weatherTask?.cancel()
        guard let r = route else { return }
        let g = gen
        weatherTask = Task {
            weather.startLoading()
            do {
                let w = try await Journey.weather(r, departure: departure ?? .now)
                guard !Task.isCancelled, g == gen else { return }
                weather.succeed(w, freshness: Freshness(fetchedAt: .now, source: w.provider, sourceURL: OpenMeteo.sourceURL))
                // The alerts already found, at the new times, until the fresh check lands.
                if let known = hazards.data { hazards.data = known.reevaluated(w.samples) }
                nameTowns()
                async let h: Void = checkHazards(r, w, g)
                async let rd: Void = readRoad(r, w, g)
                _ = await (h, rd)
            } catch {
                guard !Task.isCancelled, g == gen else { return }
                weather.fail(describeError(error))
            }
        }
    }

    private func checkHazards(_ r: RouteResult, _ w: JourneyWeather, _ g: Int) async {
        hazards.startLoading()
        let report = await HazardSources.report(route: r, samples: w.samples)
        guard g == gen else { return }
        // Cut short (the tab was left, or a new time picked): its "cancelled" sources must not replace a good check.
        guard !Task.isCancelled else {
            if hazards.data != nil { hazards.state = .ready }
            return
        }
        hazards.succeed(report, freshness: Freshness(fetchedAt: .now, source: "NWS alerts + SPC watches (IEM) + SPC outlooks", sourceURL: URL(string: "https://api.weather.gov/alerts")!))
        nameTowns()
    }

    /// Alerts change quickly: re-checked every 2 min while the Trip screen is open. "Leave now" also moves on: after
    /// 10 min the forecast is read again for the new now.
    func refresh() async {
        guard let r = route, let w = weather.data else { return }
        if departure == nil && shift > 600 { return loadWeather() }
        await checkHazards(r, w, gen)
    }

    /// Names the towns where the weather changes, one request at a time; the clock times stand in until they land.
    private func nameTowns() {
        guard let r = route else { return }
        guard let w = weather.data else { return }
        var ends = stretches.dropLast().map { w.samples[min($0.last + 1, w.samples.count - 1)].idx }
        // Where each alert on the route begins and ends, and the storm outlook's highest level.
        let groups = (hazards.data?.alertGroups ?? []) + (hazards.data?.outlookSummary.map { [$0.top] } ?? [])
        for k in groups.flatMap({ [$0.samples.first, $0.samples.last].compactMap { $0 } }) where k > 0 && k < w.samples.count - 1 {
            if !ends.contains(w.samples[k].idx) { ends.append(w.samples[k].idx) }
        }
        townTask?.cancel()
        townTask = Task {
            for v in ends where towns[v] == nil {
                let name = await Geocode.nearestTown(LngLat(lng: r.coords[v][0], lat: r.coords[v][1]))
                guard !Task.isCancelled else { return }
                if let name { towns[v] = name }
            }
        }
    }

    /// The drive at other times of the day. Kept for 10 min, unless the chosen departure is not among them.
    func loadOptions(units: Units) async {
        guard let r = route else { return }
        let times = Departures.candidates(now: .now, chosen: departure)
        if let have = options.data, options.state == .ready, let f = options.freshness, optionsHadAlerts == (hazards.data != nil), Date.now.timeIntervalSince(f.fetchedAt) < 600,
           have.contains(where: { abs($0.departure.timeIntervalSince(departureTime)) < 600 }) { return }
        let g = gen
        let known = hazards.data
        options.startLoading()
        do {
            let o = try await Journey.compare(r, departures: times, hazards: known, units: units)
            guard g == gen, !Task.isCancelled else { return }
            optionsHadAlerts = known != nil
            options.succeed(o, freshness: Freshness(fetchedAt: .now, source: "Open-Meteo forecast (hourly)", sourceURL: OpenMeteo.sourceURL))
        } catch {
            guard g == gen, !Task.isCancelled else { return }
            options.fail(describeError(error))
        }
    }

    private func readRoad(_ r: RouteResult, _ w: JourneyWeather, _ g: Int) async {
        road.startLoading()
        let states = HazardSources.states(for: HazardSources.bbox(r.coords, pad: 0.1))
        guard !states.isEmpty else {
            var rep = RoadIce.evaluate(w.samples, [], now: .now)
            rep.note = "RWIS pavement sensors are US-only"
            road.succeed(rep, freshness: Freshness(fetchedAt: .now, source: "IEM RWIS", sourceURL: RWIS.sourceURL))
            return
        }
        let (stations, failed) = await RWIS.current(states: states)
        guard g == gen else { return }
        guard !Task.isCancelled else {
            if road.data != nil { road.state = .ready }
            return
        }
        var rep = RoadIce.evaluate(w.samples, stations, now: .now)
        rep.failed = failed
        road.succeed(rep,
                     freshness: Freshness(fetchedAt: .now, source: "IEM RWIS (\(states.map { "\($0)_RWIS" }.joined(separator: ", ")))", sourceURL: RWIS.sourceURL))
    }

    // MARK: - Reading

    /// The departure the screen shows; while a new forecast loads, the stops keep their places but read the new times.
    var departureTime: Date { departure ?? .now }

    /// Seconds to add to a sample's ETA for the departure now chosen (0 once the forecast for it has landed).
    var shift: TimeInterval {
        guard let w = weather.data else { return 0 }
        return departureTime.timeIntervalSince(w.departure)
    }

    /// The chosen departure's forecast is still loading; what shows is the last one's, moved to the new times.
    var updating: Bool { weather.data != nil && weather.state == .loading }

    /// What was loaded is for another departure (a new time was picked, and its forecast is loading or failed): neither
    /// that weather nor its "no alerts" may be shown as the answer. "Leave now" drifting by a few minutes is fine.
    var outdated: Bool { weather.data != nil && weather.state != .ready && abs(shift) > 900 }

    /// The drive as a few stretches of one kind of weather each.
    var stretches: [TripStretch] {
        guard let w = weather.data else { return [] }
        return TripStory.stretches(w.samples, conditions: w.samples.map { condition($0, temps: TempStyle(.fahrenheit)) })
    }

    /// The town where stretch `s` ends: the destination for the last one.
    func townAtEnd(of s: TripStretch) -> String? {
        guard let w = weather.data else { return nil }
        if s.last >= w.samples.count - 1 { return route.map(Journey.isCapped) == true ? nil : to?.shortName }
        return towns[w.samples[s.last + 1].idx]
    }

    /// What could not be checked, in plain words. Empty while the checks still run, so it never reads as an all-clear.
    var unchecked: [String] {
        var out: [String] = []
        if let h = hazards.data {
            if h.warnings.isUnavailable { out.append("weather warnings") }
            if h.watches.isUnavailable { out.append("storm watches") }
            if h.outlooks.isUnavailable { out.append("storm outlooks") }
            if !h.unresolved.isEmpty { out.append(h.unresolved.count == 1 ? "1 alert with no mapped area" : "\(h.unresolved.count) alerts with no mapped area") }
            if !h.incomplete.isEmpty { out.append(h.incomplete.count == 1 ? "part of 1 alert's area" : "part of \(h.incomplete.count) alerts' areas") }
        }
        if let r = road.data, !r.failed.isEmpty { out.append("road sensors in \(r.failed.joined(separator: ", "))") }
        return out
    }

    /// The town by a sample of the drive: the start and the destination at the two ends, a looked-up town between.
    func town(atSample k: Int, start: String?) -> String? {
        guard let w = weather.data, w.samples.indices.contains(k) else { return nil }
        if k == 0 { return start }
        if k == w.samples.count - 1 { return route.map(Journey.isCapped) == true ? nil : to?.shortName }
        return towns[w.samples[k].idx]
    }

    /// Where on the drive a run of samples is: "Des Moines to Colfax · I-80", "Around Newton · I-80", or how far into
    /// the trip until the towns are known. The road is named when the router gave road names.
    func whereText(_ samples: [Int], start: String?, units: Units) -> String {
        guard let w = weather.data, let f = samples.first, let l = samples.last, w.samples.indices.contains(f), w.samples.indices.contains(l) else { return "" }
        let road = route?.roads(from: w.samples[f].idx, to: w.samples[max(l, min(f + 1, w.samples.count - 1))].idx).map { " · \($0)" } ?? ""
        if let a = town(atSample: f, start: start), let b = town(atSample: l, start: start) {
            return (a == b ? "Around \(a)" : "\(a) to \(b)") + road
        }
        let a = units.distance(w.samples[f].distM)
        let b = units.distance(w.samples[l].distM)
        return (a == b ? "\(a) into the trip" : "\(a) to \(b) into the trip") + road
    }

    func roadSample(_ idx: Int) -> RoadSample? { road.data?.samples.first { $0.idx == idx } }

    func condition(_ s: JourneySample, temps: TempStyle) -> Condition { RoadIce.effective(s, roadSample(s.idx), temps: temps) }
}

extension Place {
    /// "Chicago" from "Chicago, Illinois".
    var shortName: String { name.components(separatedBy: ",")[0] }
}

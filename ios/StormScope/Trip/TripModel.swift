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
        // Debounced: a departure being picked fires many changes.
        loadWeather(after: 0.6)
    }

    func select(_ i: Int) {
        guard i != selected, routes.data?.routes.indices.contains(i) == true else { return }
        selected = i
        gen += 1
        resetDownstream()
        routeVersion += 1
        loadWeather(after: 0)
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
    }

    // MARK: - Pipeline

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
                loadWeather(after: 0)
            } catch {
                guard g == gen else { return }
                routes.fail(describeError(error))
            }
        }
    }

    private func loadWeather(after delay: Double) {
        weatherTask?.cancel()
        guard let r = route else { return }
        let g = gen
        weatherTask = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, g == gen else { return }
            weather.startLoading()
            do {
                let w = try await Journey.weather(r, departure: departure ?? .now)
                guard !Task.isCancelled, g == gen else { return }
                weather.succeed(w, freshness: Freshness(fetchedAt: .now, source: w.provider, sourceURL: OpenMeteo.sourceURL))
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
        hazards.succeed(report, freshness: Freshness(fetchedAt: .now, source: "NWS alerts + SPC watches (IEM) + SPC outlooks", sourceURL: URL(string: "https://api.weather.gov/alerts")!))
    }

    /// Alerts change quickly: re-checked every 2 min while the Trip screen is open.
    func recheckHazards() async {
        guard let r = route, let w = weather.data else { return }
        await checkHazards(r, w, gen)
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
        let stations = await RWIS.current(states: states)
        guard g == gen else { return }
        road.succeed(RoadIce.evaluate(w.samples, stations, now: .now),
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

    func roadSample(_ idx: Int) -> RoadSample? { road.data?.samples.first { $0.idx == idx } }

    func condition(_ s: JourneySample, units: Units) -> Condition { RoadIce.effective(s, roadSample(s.idx), units: units) }
}

import Foundation
import Observation
import StormScopeKit

/// App state and data loading: the iOS counterpart of src/state/store.ts + DataController.tsx (Now-screen slice).
@MainActor @Observable
final class AppModel {
    enum Tab: Hashable { case now, map, trip, more }

    var tab: Tab = .now
    var place: Place? { didSet { placeChanged(from: oldValue) } }
    var units: Units { didSet { defaults.set(units.rawValue, forKey: Keys.units) } }
    var recentPlaces: [Place]
    var pickerOpen = false
    /// "Pick a point on the map": the Map tab shows a crosshair and "Use this point".
    var pickingOnMap = false
    /// What the crosshair picks: the place, or the trip's destination.
    enum PickTarget { case place, destination }
    private(set) var pickTarget = PickTarget.place
    /// The trip from the place (the Trip tab).
    let trip = TripModel()

    var conditions = Resource<PlaceForecast>()
    var alerts = Resource<AlertsData>()
    var station = Resource<StationObs>()
    /// Why there is no station reading when that is expected (outside the US), shown neutrally.
    var stationNote: String?

    /// Ticks every 15 s so "updated X ago" labels stay true.
    var now = Date()

    let location = LocationService()

    private let defaults = UserDefaults.standard
    private enum Keys {
        static let place = "stormscope.place"
        static let recent = "stormscope.recent"
        static let units = "stormscope.units"
    }
    private var loadTask: Task<Void, Never>?
    /// The place the in-flight load is for, so a second request for the same place does not restart it.
    private var loadingFor: LngLat?
    private var alertTimer: Task<Void, Never>?
    private var clockTimer: Task<Void, Never>?

    init() {
        units = (UserDefaults.standard.string(forKey: Keys.units)).flatMap(Units.init(rawValue:)) ?? .deviceDefault()
        recentPlaces = Self.read([Place].self, Keys.recent) ?? []
        place = Self.read(Place.self, Keys.place)
        // First run: no place yet, so the picker is the first screen.
        pickerOpen = place == nil
        trip.placeChanged(place?.lngLat)
        if place != nil { reload() }
        startTimers()
    }

    // MARK: - Place

    /// Set the place from any picker path; search and map picks are remembered as recents.
    func setPlace(_ p: Place) {
        if p.source != .geolocation {
            recentPlaces = Array(([p] + recentPlaces.filter { $0.name != p.name }).prefix(5))
            write(recentPlaces, Keys.recent)
        }
        place = p
        pickerOpen = false
    }

    func useMyLocation() async throws {
        let ll = try await location.currentLocation()
        let name = await Geocode.reverse(ll) ?? String(format: "%.3f, %.3f", ll.lat, ll.lng)
        setPlace(Place(name: name, lngLat: ll, source: .geolocation))
    }

    /// From the place picker: close it and pick on the map.
    func startMapPick() {
        pickerOpen = false
        tab = .map
        pickTarget = .place
        pickingOnMap = true
    }

    /// From the Trip tab: pick the destination on the map.
    func startDestinationPick() {
        tab = .map
        pickTarget = .destination
        pickingOnMap = true
    }

    /// "Use this point": the place, or the trip's destination.
    func confirmPick(_ ll: LngLat) async {
        guard pickTarget == .destination else { return await confirmMapPick(ll) }
        let name = await Geocode.reverse(ll) ?? String(format: "%.3f, %.3f", ll.lat, ll.lng)
        trip.setDestination(Place(name: name, lngLat: ll, source: .map), from: place?.lngLat)
        pickingOnMap = false
        pickTarget = .place
        tab = .trip
    }

    func cancelMapPick() {
        pickingOnMap = false
        if pickTarget == .destination {
            pickTarget = .place
            tab = .trip
            return
        }
        // Every path ends with a place: with none yet, back to the picker.
        if place == nil { pickerOpen = true }
    }

    /// A point chosen on the map (the crosshair, or a tapped point's "Make this my place").
    func confirmMapPick(_ ll: LngLat) async {
        let name = await Geocode.reverse(ll) ?? String(format: "%.3f, %.3f", ll.lat, ll.lng)
        setPlace(Place(name: name, lngLat: ll, source: .map))
        pickingOnMap = false
        tab = .now
    }

    /// "Forget my location and recent places" (units stay).
    func forgetPlaces() {
        defaults.removeObject(forKey: Keys.place)
        defaults.removeObject(forKey: Keys.recent)
        recentPlaces = []
        trip.clear()
        place = nil
        conditions = Resource()
        alerts = Resource()
        station = Resource()
        pickerOpen = true
    }

    private func placeChanged(from old: Place?) {
        guard place != old else { return }
        if let place { write(place, Keys.place) }
        trip.placeChanged(place?.lngLat)
        // A different place: drop the old place's data so no card shows another place's numbers.
        conditions = Resource()
        alerts = Resource()
        station = Resource()
        reload()
    }

    // MARK: - Loading

    /// One Open-Meteo location + one NWS alerts request (+ the nearest station) per place change or refresh.
    func reload() {
        guard let p = place?.lngLat, loadingFor != p else { return }
        loadTask?.cancel()
        loadingFor = p
        loadTask = Task {
            async let c: Void = loadConditions(p)
            async let a: Void = loadAlerts(p)
            async let s: Void = loadStation(p)
            _ = await (c, a, s)
            if loadingFor == p { loadingFor = nil }
        }
    }

    func refresh() async {
        guard let p = place?.lngLat else { return }
        async let c: Void = loadConditions(p)
        async let a: Void = loadAlerts(p)
        async let s: Void = loadStation(p)
        _ = await (c, a, s)
    }

    private func loadConditions(_ p: LngLat) async {
        conditions.startLoading()
        do {
            let f = try await OpenMeteo.placeForecast(p)
            guard place?.lngLat == p, !Task.isCancelled else { return }
            conditions.succeed(f, freshness: Freshness(fetchedAt: .now, dataTime: f.current.time, source: OpenMeteo.source, sourceURL: OpenMeteo.sourceURL))
        } catch {
            guard place?.lngLat == p, !Task.isCancelled else { return }
            conditions.fail(describeError(error))
        }
    }

    private func loadAlerts(_ p: LngLat) async {
        alerts.startLoading()
        do {
            let a = try await NWS.activeAlerts(p)
            guard place?.lngLat == p, !Task.isCancelled else { return }
            alerts.succeed(a, freshness: Freshness(fetchedAt: .now, source: NWS.source, sourceURL: NWS.sourceURL))
        } catch {
            guard place?.lngLat == p, !Task.isCancelled else { return }
            alerts.fail(describeError(error))
        }
    }

    private func loadStation(_ p: LngLat) async {
        station.startLoading()
        stationNote = nil
        do {
            let o = try await NWS.nearestObservation(p)
            guard place?.lngLat == p, !Task.isCancelled else { return }
            station.succeed(o, freshness: Freshness(fetchedAt: .now, dataTime: o.observedAt, source: NWS.source, sourceURL: NWS.sourceURL))
        } catch {
            guard place?.lngLat == p, !Task.isCancelled else { return }
            // Outside the US there is no station line, an expected state rather than a failure; the headline stays the model's.
            if error is NWS.OutsideCoverage {
                station = Resource()
                station.state = .ready
                stationNote = "No NWS stations outside the US"
            } else {
                station.fail(describeError(error))
            }
        }
    }

    /// Alerts refresh every 3 min while the app is open; the clock ticks for the "ago" labels.
    private func startTimers() {
        alertTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(180))
                guard let self, let p = self.place?.lngLat else { continue }
                await self.loadAlerts(p)
            }
        }
        clockTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                self?.now = .now
            }
        }
    }

    /// Back in the foreground: refresh anything older than 10 minutes.
    func becameActive() {
        now = .now
        if let t = conditions.freshness?.fetchedAt, now.timeIntervalSince(t) > 600 { reload() }
    }

    var checkedLine: String? {
        nowCheckedLine([CheckedSource("forecast", conditions), CheckedSource("alerts", alerts)], now: now)
    }

    // MARK: - Persistence

    private static func read<T: Decodable>(_: T.Type, _ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func write<T: Encodable>(_ v: T, _ key: String) {
        if let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: key) }
    }
}

import Foundation
import Observation
import StormScopeKit
import UserNotifications
import WidgetKit

/// App state and data loading: the iOS counterpart of src/state/store.ts + DataController.tsx (Now-screen slice).
@MainActor @Observable
final class AppModel {
    enum Tab: Hashable { case day, map, trip, more }

    var tab: Tab = .day
    var place: Place? { didSet { placeChanged(from: oldValue) } }
    var units: Units {
        didSet {
            defaults.set(units.rawValue, forKey: Keys.units)
            shared.units = units
            // The units bring their own temperature scale; it can then be changed on its own.
            temps.main = TempScale(units)
            day.rebuild()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
    /// The main temperature scale, and whether the other one is shown smaller beside it.
    var temps: TempStyle {
        didSet {
            guard temps != oldValue else { return }
            shared.temps = temps
            day.rebuild()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
    /// What the widget and the background alert check read (the App Group).
    let shared = SharedStore.shared
    /// Alert notifications: on only after the person turns them on and iOS allows them.
    var notifyAlerts: Bool { didSet { shared.notify = notifyAlerts } }
    /// Also the watches and the flood and winter warnings.
    var notifyMore: Bool { didSet { shared.notifyMore = notifyMore } }
    /// Notifications about plans the weather gets in the way of.
    var notifyPlans: Bool { didSet { shared.notifyPlans = notifyPlans } }
    /// iOS's answer for notifications (denied: the switch can only point to Settings).
    var notificationStatus: UNAuthorizationStatus = .notDetermined
    var recentPlaces: [Place]
    /// What the user closed on the forecast page (alerts, the alert status card, the summary line); see NowDismissals.
    var dismissals: NowDismissals { didSet { write(dismissals, Keys.dismissals) } }
    /// Places kept on purpose (More › Saved places), at most `maxSaved`; one tap switches to one.
    private(set) var savedPlaces: [Place]
    static let maxSaved = 8
    /// "Remember this place on this device": off, the place is forgotten when the app is closed.
    var rememberPlace: Bool {
        didSet {
            defaults.set(rememberPlace, forKey: Keys.remember)
            if rememberPlace, let place { write(place, Keys.place) } else { defaults.removeObject(forKey: Keys.place) }
        }
    }
    var pickerOpen = false
    /// "Pick a point on the map": the Map tab shows a crosshair and "Use this point".
    var pickingOnMap = false
    /// What the crosshair picks: the place, or the trip's destination.
    enum PickTarget { case place, destination }
    private(set) var pickTarget = PickTarget.place
    /// The trip from the place (the Trip tab).
    let trip = TripModel()
    /// "My day": the plans, their weather and the drives between them.
    let day = DayModel()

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
        static let saved = "stormscope.saved"
        static let remember = "stormscope.rememberPlace"
        static let dismissals = "stormscope.nowDismissals"
    }
    /// The last Now data per place, for an instant (stale-marked) start and for offline use.
    private let offline = OfflineStore()
    private var loadTask: Task<Void, Never>?
    /// The place the in-flight load is for, so a second request for the same place does not restart it.
    private var loadingFor: LngLat?
    private var alertTimer: Task<Void, Never>?
    private var clockTimer: Task<Void, Never>?

    init() {
        let savedUnits = UserDefaults.standard.string(forKey: Keys.units).flatMap(Units.init(rawValue:)) ?? .deviceDefault()
        units = savedUnits
        SharedStore.shared.units = savedUnits
        temps = SharedStore.shared.temps
        recentPlaces = Self.read([Place].self, Keys.recent) ?? []
        savedPlaces = Self.read([Place].self, Keys.saved) ?? []
        dismissals = Self.read(NowDismissals.self, Keys.dismissals) ?? NowDismissals()
        notifyAlerts = SharedStore.shared.notify
        notifyMore = SharedStore.shared.notifyMore
        notifyPlans = SharedStore.shared.notifyPlans
        rememberPlace = UserDefaults.standard.object(forKey: Keys.remember) as? Bool ?? true
        // Before the place: setting it asks for the day.
        day.app = self
        place = Self.read(Place.self, Keys.place)
        if shared.place?.lngLat != place?.lngLat { shared.place = place }
        restoreOffline()
        // First run: no place yet, so the picker is the first screen.
        pickerOpen = place == nil
        trip.placeChanged(place?.lngLat)
        if place != nil { reload(); day.reload() }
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

    // MARK: - Alert notifications

    func refreshNotificationStatus() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        // Turned off in the phone's Settings: the app's switch says so too.
        if notificationStatus == .denied { notifyAlerts = false; notifyPlans = false }
    }

    /// Turn alert notifications on (asking iOS the first time) or off.
    func setNotifyAlerts(_ on: Bool) async {
        guard on else { notifyAlerts = false; return }
        notifyAlerts = await mayNotify()
        if notifyAlerts {
            // Alerts already in effect when notifications are turned on are not announced afterwards as if new.
            if let a = alerts.data?.alerts { shared.notified = AlertNotifier.remember(a.map(\.id), in: shared.notified) }
            BackgroundAlerts.schedule()
        }
    }

    /// My day, on the day of a plan.
    func openPlan(at t: Date) {
        tab = .day
        if let o = day.cal.dateComponents([.day], from: day.dayStart(0), to: day.cal.startOfDay(for: t)).day { day.show(o) }
    }

    /// Turn notifications about plans on (asking iOS the first time) or off.
    func setNotifyPlans(_ on: Bool) async {
        guard on else { notifyPlans = false; return }
        notifyPlans = await mayNotify()
        if notifyPlans { BackgroundAlerts.schedule() }
    }

    /// iOS's permission for notifications, asked for the first time it is needed.
    private func mayNotify() async -> Bool {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
        await refreshNotificationStatus()
        return notificationStatus == .authorized || notificationStatus == .provisional
    }

    /// Keep or stop keeping a place (by name, as on the web).
    func toggleSaved(_ p: Place) {
        if savedPlaces.contains(where: { $0.name == p.name }) {
            savedPlaces.removeAll { $0.name == p.name }
        } else {
            guard savedPlaces.count < Self.maxSaved else { return }
            savedPlaces.append(p)
        }
        write(savedPlaces, Keys.saved)
    }

    func isSaved(_ p: Place) -> Bool { savedPlaces.contains { $0.name == p.name } }

    func removeRecent(_ name: String) {
        recentPlaces.removeAll { $0.name == name }
        write(recentPlaces, Keys.recent)
    }

    func clearRecents() {
        recentPlaces = []
        defaults.removeObject(forKey: Keys.recent)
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
        tab = .day
    }

    /// "Forget my location and recent places": the place, the saved and recent places, recent trip destinations and
    /// the saved offline data (units and other settings stay).
    func forgetPlaces() {
        defaults.removeObject(forKey: Keys.place)
        defaults.removeObject(forKey: Keys.recent)
        defaults.removeObject(forKey: Keys.saved)
        offline.clear()
        shared.forget()
        WidgetCenter.shared.reloadAllTimelines()
        recentPlaces = []
        savedPlaces = []
        trip.clear()
        trip.forgetRecentDests()
        place = nil
        day.forget()
        conditions = Resource()
        alerts = Resource()
        station = Resource()
        pickerOpen = true
    }

    private func placeChanged(from old: Place?) {
        guard place != old else { return }
        // The widget and the background check follow the place (a new place's old data is not theirs).
        if shared.place?.lngLat != place?.lngLat {
            shared.forecast = nil
            shared.alerts = nil
        }
        shared.place = place
        WidgetCenter.shared.reloadAllTimelines()
        if let place, rememberPlace { write(place, Keys.place) }
        trip.placeChanged(place?.lngLat)
        // A different place: drop the old place's data so no card shows another place's numbers.
        conditions = Resource()
        alerts = Resource()
        station = Resource()
        stationNote = nil
        restoreOffline()
        reload()
        day.placeChanged()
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
            let fr = Freshness(fetchedAt: .now, dataTime: f.current.time, source: OpenMeteo.source, sourceURL: OpenMeteo.sourceURL)
            conditions.succeed(f, freshness: fr)
            offline.update(p) { $0.conditions = .init(data: f, freshness: fr) }
            shared.forecast = .init(data: f, fetchedAt: fr.fetchedAt)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            guard place?.lngLat == p, !Task.isCancelled else { return }
            conditions.fail(describeError(error))
        }
        day.rebuild()
    }

    private func loadAlerts(_ p: LngLat) async {
        alerts.startLoading()
        do {
            let a = try await NWS.activeAlerts(p)
            guard place?.lngLat == p, !Task.isCancelled else { return }
            let fr = Freshness(fetchedAt: .now, source: NWS.source, sourceURL: NWS.sourceURL)
            alerts.succeed(a, freshness: fr)
            var d = dismissals
            d.prune(active: a.alerts)
            if d != dismissals { dismissals = d }
            offline.update(p) { $0.alerts = .init(data: a, freshness: fr) }
            shared.alerts = .init(data: a, fetchedAt: fr.fetchedAt)
            if let place { await AlertCheck.notify(a.alerts, place: place, store: shared) }
        } catch {
            guard place?.lngLat == p, !Task.isCancelled else { return }
            alerts.fail(describeError(error))
        }
        day.rebuild()
    }

    private func loadStation(_ p: LngLat) async {
        station.startLoading()
        stationNote = nil
        do {
            let o = try await NWS.nearestObservation(p)
            guard place?.lngLat == p, !Task.isCancelled else { return }
            let fr = Freshness(fetchedAt: .now, dataTime: o.observedAt, source: NWS.source, sourceURL: NWS.sourceURL)
            station.succeed(o, freshness: fr)
            offline.update(p) { $0.station = .init(data: o, freshness: fr) }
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
                try? await Task.sleep(for: .seconds(NowLogic.alertsEvery))
                guard let self, let p = self.place?.lngLat else { continue }
                await self.loadAlerts(p)
                self.day.reload()
            }
        }
        clockTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                self?.now = .now
            }
        }
    }

    /// Back in the foreground: refresh everything when the forecast is older than 10 minutes, else just the alerts
    /// when they have missed a check.
    func becameActive() {
        now = .now
        if let t = conditions.freshness?.fetchedAt, now.timeIntervalSince(t) > 600 {
            reload()
        } else if let p = place?.lngLat, alerts.state != .loading,
                  let t = alerts.freshness?.fetchedAt, now.timeIntervalSince(t) > NowLogic.alertsEvery {
            Task { await loadAlerts(p) }
        }
        day.calendar.refreshStatus()
        day.reload()
        Task { await refreshNotificationStatus() }
    }

    /// The place's last saved data, shown marked stale until the refresh lands (or with no connection).
    private func restoreOffline() {
        guard let p = place?.lngLat, let s = offline.load(p) else { return }
        if let c = s.conditions { conditions.restore(c.data, freshness: c.freshness) }
        if let a = s.alerts { alerts.restore(a.data, freshness: a.freshness) }
        if let o = s.station { station.restore(o.data, freshness: o.freshness) }
    }

    /// The Rivers page's saved list for the place, if any.
    func savedGauges(_ p: LngLat) -> OfflineStore.Saved<Rivers.FullList>? { offline.load(p)?.gauges }
    func saveGauges(_ list: Rivers.FullList, freshness: Freshness, at p: LngLat) {
        offline.update(p) { $0.gauges = .init(data: list, freshness: freshness) }
    }

    var checkedLine: String? {
        nowCheckedLine([CheckedSource("forecast", conditions), CheckedSource("alerts", alerts)], on: "here", now: now)
    }

    // MARK: - Persistence

    private static func read<T: Decodable>(_: T.Type, _ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func write<T: Encodable>(_ v: T, _ key: String) {
        if let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: key) }
    }
}

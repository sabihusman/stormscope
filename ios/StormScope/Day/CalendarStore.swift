import CoreLocation
import EventKit
import Foundation
import MapKit
import Observation
import StormScopeKit

/// The phone's calendars, read only after the person turns this on. Events stay on the phone; an address that has no
/// position of its own is looked up with Apple, once.
@MainActor @Observable
final class CalendarStore {
    enum Access { case notAsked, off, on, denied }

    /// The person's choice in the app; iOS's permission is on top of it.
    private(set) var wanted: Bool
    private(set) var status = EKEventStore.authorizationStatus(for: .event)
    private(set) var corrections: [String: PlanCorrection]
    @ObservationIgnored var onChange: () -> Void = { /* Set by the day's model. */ }

    @ObservationIgnored private let store = EKEventStore()
    /// Address → position; nil inside for one that was looked up and not found.
    @ObservationIgnored private var found: [String: LngLat?]
    @ObservationIgnored private var asked: (from: Date, to: Date)?
    @ObservationIgnored private var watcher: Task<Void, Never>?

    private enum Keys {
        static let wanted = "stormscope.day.calendar"
        static let corrections = "stormscope.day.corrections"
        static let found = "stormscope.day.addresses"
    }

    init() {
        let d = UserDefaults.standard
        wanted = d.bool(forKey: Keys.wanted)
        corrections = d.data(forKey: Keys.corrections).flatMap { try? JSONDecoder().decode([String: PlanCorrection].self, from: $0) } ?? [:]
        found = d.data(forKey: Keys.found).flatMap { try? JSONDecoder().decode([String: LngLat].self, from: $0) } ?? [:]
        watcher = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .EKEventStoreChanged).map({ _ in () }) {
                self?.changed()
            }
        }
    }

    var access: Access {
        switch status {
        case .fullAccess: wanted ? .on : .off
        case .notDetermined: .notAsked
        // Write-only access cannot read events.
        default: .denied
        }
    }

    /// Turns the calendar on, asking iOS the first time.
    func turnOn() async {
        if status != .fullAccess { _ = try? await store.requestFullAccessToEvents() }
        status = EKEventStore.authorizationStatus(for: .event)
        setWanted(status == .fullAccess)
        onChange()
    }

    func turnOff() {
        setWanted(false)
        onChange()
    }

    private func setWanted(_ on: Bool) {
        wanted = on
        UserDefaults.standard.set(on, forKey: Keys.wanted)
    }

    /// The permission may have changed in Settings while the app was away.
    func refreshStatus() {
        let s = EKEventStore.authorizationStatus(for: .event)
        if s != status { status = s; onChange() }
    }

    private func changed() {
        if access == .on { onChange() }
    }

    func forget() {
        corrections = [:]
        found = [:]
        for k in [Keys.corrections, Keys.found] { UserDefaults.standard.removeObject(forKey: k) }
    }

    // MARK: Reading

    private func events(from: Date, to: Date) -> [EKEvent] {
        guard access == .on else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
    }

    /// Repeats of one event share its identifier, so the occurrence's own date is part of it. A single event keeps the
    /// same id when it is moved.
    private static func id(_ e: EKEvent) -> String {
        let one = e.eventIdentifier ?? e.calendarItemIdentifier
        return e.hasRecurrenceRules || e.isDetached ? "\(one)|\(Int((e.occurrenceDate ?? e.startDate).timeIntervalSince1970))" : one
    }

    private static func facts(_ e: EKEvent) -> CalendarEventFacts {
        let me = e.attendees?.first { $0.isCurrentUser }
        var f = CalendarEventFacts(id: id(e), title: e.title, start: e.startDate, end: e.endDate)
        f.isAllDay = e.isAllDay
        f.isCancelled = e.status == .canceled
        f.isDeclined = me?.participantStatus == .declined
        f.location = e.location
        f.position = e.structuredLocation?.geoLocation.map { LngLat(lng: $0.coordinate.longitude, lat: $0.coordinate.latitude) }
        f.hasGuests = e.hasAttendees
        f.isInvitation = e.organizer.map { !$0.isCurrentUser } ?? false
        f.calendarIsWritable = e.calendar?.allowsContentModifications ?? false
        return f
    }

    /// The events between two times as plans. `looking` is the day on screen, whose addresses get looked up.
    func plans(from: Date, to: Date, looking: Bool = true) -> [DayPlan] {
        if looking { asked = (from, to) }
        return events(from: from, to: to).map(Self.facts).compactMap { f in
            CalendarRules.plan(f, found: f.location.flatMap { found[$0] ?? nil }, correction: corrections[f.id])
        }
    }

    /// Looks up the addresses of the day's events that have no position yet, one at a time.
    func findPlaces(near: LngLat?) async {
        guard let asked else { return }
        let missing = events(from: asked.from, to: asked.to).map(Self.facts).filter { !$0.isAllDay && $0.position == nil && CalendarRules.isAddress($0.location) }.compactMap(\.location)
        for text in Set(missing).sorted() where found[text] == nil {
            let r = await AddressFinder.find(text, near: near)
            guard !Task.isCancelled else { return }
            switch r {
            case .found(let p): found[text] = .some(p)
            case .none: found[text] = .some(nil)
            // Not answered: asked again next time.
            case .failed: continue
            }
        }
        if let d = try? JSONEncoder().encode(found.compactMapValues { $0 }) { UserDefaults.standard.set(d, forKey: Keys.found) }
    }

    func correct(_ p: DayPlan, _ change: (inout PlanCorrection) -> Void) {
        var c = corrections[p.id] ?? PlanCorrection()
        change(&c)
        corrections[p.id] = c
        storeCorrections()
        onChange()
    }

    private func storeCorrections() {
        if let d = try? JSONEncoder().encode(corrections) { UserDefaults.standard.set(d, forKey: Keys.corrections) }
    }

    // MARK: Changing (only after the person confirmed it)

    enum MoveError: LocalizedError {
        case gone, notYours
        var errorDescription: String? {
            switch self {
            case .gone: "it is no longer in the calendar."
            case .notYours: "it has guests or belongs to someone else."
            }
        }
    }

    /// The event behind a plan, for Apple's own event editor.
    func event(for p: DayPlan) -> (event: EKEvent, store: EKEventStore)? {
        events(from: p.start.addingTimeInterval(-60), to: p.end.addingTimeInterval(60)).first { Self.id($0) == p.id }.map { ($0, store) }
    }

    /// Moves the event and returns its id from now on: iOS gives one repeat a new one when it leaves its series.
    func move(_ p: DayPlan, to start: Date) throws -> String {
        guard let e = events(from: p.start.addingTimeInterval(-60), to: p.end.addingTimeInterval(60)).first(where: { Self.id($0) == p.id }) else { throw MoveError.gone }
        // Checked again at the moment of the change: a guest may have been added since.
        guard CalendarRules.canMove(Self.facts(e)) else { throw MoveError.notYours }
        let length = e.endDate.timeIntervalSince(e.startDate)
        e.startDate = start
        e.endDate = start.addingTimeInterval(length)
        do {
            try store.save(e, span: .thisEvent, commit: true)
        } catch {
            e.refresh()
            throw error
        }
        let new = Self.id(e)
        if new != p.id, let c = corrections.removeValue(forKey: p.id) {
            corrections[new] = c
            storeCorrections()
        }
        return new
    }
}

/// Addresses and places by name, from Apple's maps.
@MainActor
enum AddressFinder {
    enum Answer { case found(LngLat), none, failed }

    static func find(_ text: String, near: LngLat?) async -> Answer {
        let q = text.replacingOccurrences(of: "\n", with: ", ")
        do {
            if #available(iOS 26, *) {
                guard let r = MKGeocodingRequest(addressString: q) else { return .none }
                if let near { r.region = region(near) }
                guard let c = try await r.mapItems.first?.location.coordinate else { return .none }
                return .found(LngLat(lng: c.longitude, lat: c.latitude))
            }
            guard let c = try await CLGeocoder().geocodeAddressString(q).first?.location?.coordinate else { return .none }
            return .found(LngLat(lng: c.longitude, lat: c.latitude))
        } catch let e as CLError where e.code == .geocodeFoundNoResult {
            return .none
        } catch let e as MKError where e.code == .placemarkNotFound {
            return .none
        } catch {
            return .failed
        }
    }

    /// Places matching what was typed: shops, schools, streets and towns, the near ones first.
    static func search(_ text: String, near: LngLat?) async throws -> [GeoResult] {
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = text
        if let near { r.region = region(near) }
        do {
            return try await MKLocalSearch(request: r).start().mapItems.prefix(12).map { m in
                let c = m.placemark.coordinate
                return GeoResult(name: m.name ?? text, detail: m.placemark.title ?? "", lngLat: LngLat(lng: c.longitude, lat: c.latitude))
            }
        } catch let e as MKError where e.code == .placemarkNotFound {
            return []
        }
    }

    private static func region(_ p: LngLat) -> MKCoordinateRegion {
        MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng), latitudinalMeters: 60_000, longitudinalMeters: 60_000)
    }
}

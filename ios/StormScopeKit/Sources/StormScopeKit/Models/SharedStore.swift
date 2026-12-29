import Foundation

/// What the app shares with its widget and its background alert check, in the App Group's defaults: the place, the
/// units, the last forecast and alerts (with their fetch times), and the alert-notification choices. Everything
/// stays on the phone.
public struct SharedStore: @unchecked Sendable {
    public struct Snapshot<T: Codable & Sendable>: Codable, Sendable {
        public var data: T
        public var fetchedAt: Date
        public init(data: T, fetchedAt: Date) {
            self.data = data
            self.fetchedAt = fetchedAt
        }
    }

    private enum Key {
        static let place = "shared.place"
        static let units = "shared.units"
        static let tempScale = "shared.tempScale"
        static let tempBoth = "shared.tempBoth"
        static let forecast = "shared.forecast"
        static let alerts = "shared.alerts"
        static let notify = "shared.notify"
        static let notifyMore = "shared.notifyMore"
        static let notified = "shared.notified"
        static let day = "shared.day"
        static let notifyPlans = "shared.notifyPlans"
        static let notifiedPlans = "shared.notifiedPlans"
    }

    private let defaults: UserDefaults

    /// `group` is the App Group id; without one (or before it is provisioned) the app's own defaults are used, so the
    /// app still works and only the widget goes without.
    public init(group: String?) {
        defaults = group.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    /// The App Group id the build put in the Info.plist (`AppGroup`).
    public static var bundleGroup: String? {
        (Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String).flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 }
    }

    public static var shared: SharedStore { SharedStore(group: bundleGroup) }

    public var place: Place? {
        get { read(Place.self, Key.place) }
        nonmutating set { write(newValue, Key.place) }
    }
    public var units: Units {
        get { defaults.string(forKey: Key.units).flatMap(Units.init(rawValue:)) ?? .deviceDefault() }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.units) }
    }
    /// The main temperature scale (the units' own until one is chosen) and whether the other is shown too.
    public var temps: TempStyle {
        get {
            TempStyle(defaults.string(forKey: Key.tempScale).flatMap(TempScale.init(rawValue:)) ?? TempScale(units),
                      both: defaults.bool(forKey: Key.tempBoth))
        }
        nonmutating set {
            defaults.set(newValue.main.rawValue, forKey: Key.tempScale)
            defaults.set(newValue.both, forKey: Key.tempBoth)
        }
    }
    public var forecast: Snapshot<PlaceForecast>? {
        get { read(Snapshot<PlaceForecast>.self, Key.forecast) }
        nonmutating set { write(newValue, Key.forecast) }
    }
    public var alerts: Snapshot<AlertsData>? {
        get { read(Snapshot<AlertsData>.self, Key.alerts) }
        nonmutating set { write(newValue, Key.alerts) }
    }
    /// Alert notifications on (the person turned them on and allowed them).
    public var notify: Bool {
        get { defaults.bool(forKey: Key.notify) }
        nonmutating set { defaults.set(newValue, forKey: Key.notify) }
    }
    /// Also the watches and the flood and winter warnings.
    public var notifyMore: Bool {
        get { defaults.bool(forKey: Key.notifyMore) }
        nonmutating set { defaults.set(newValue, forKey: Key.notifyMore) }
    }
    /// Alert ids already notified, so each alert is notified once.
    public var notified: [String] {
        get { defaults.stringArray(forKey: Key.notified) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Key.notified) }
    }

    /// The day's plans for the widget; nil until the app has worked them out.
    public var day: DayGlance? {
        get { read(DayGlance.self, Key.day) }
        nonmutating set { write(newValue, Key.day) }
    }
    /// Notifications about plans the weather gets in the way of.
    public var notifyPlans: Bool {
        get { defaults.bool(forKey: Key.notifyPlans) }
        nonmutating set { defaults.set(newValue, forKey: Key.notifyPlans) }
    }
    /// Notices already given, or already seen in the app.
    public var notifiedPlans: [String] {
        get { defaults.stringArray(forKey: Key.notifiedPlans) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Key.notifiedPlans) }
    }

    /// "Forget my location": the place and its data go; the notification choices stay off until turned on again.
    public func forget() {
        for k in [Key.place, Key.forecast, Key.alerts, Key.notified, Key.day, Key.notifiedPlans] { defaults.removeObject(forKey: k) }
    }

    private func read<T: Decodable>(_: T.Type, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func write<T: Encodable>(_ v: T?, _ key: String) {
        guard let v else { return defaults.removeObject(forKey: key) }
        if let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: key) }
    }
}

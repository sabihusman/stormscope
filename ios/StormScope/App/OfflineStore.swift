import Foundation
import StormScopeKit

/// The last Now data for the three most recent places, kept in Caches so the app opens on them (marked stale, with
/// their real fetch times) while it refreshes, or when there is no connection. Nothing leaves the device.
struct OfflineStore {
    struct Saved<T: Codable>: Codable {
        var data: T
        var freshness: Freshness
    }
    struct Snapshot: Codable {
        var key: String
        var conditions: Saved<PlaceForecast>?
        var alerts: Saved<AlertsData>?
        var station: Saved<StationObs>?
        var gauges: Saved<Rivers.FullList>?
    }

    /// How old saved data may be and still be shown. Alerts change fastest: an hour-old "no alerts" is the limit.
    static let maxAge: TimeInterval = 24 * 3600
    static let alertsMaxAge: TimeInterval = 3600
    static let keep = 3

    private let url: URL

    init(fileName: String = "stormscope-offline.json") {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        url = dir.appendingPathComponent(fileName)
    }

    /// Places within about 100 m share a snapshot.
    static func key(_ p: LngLat) -> String { String(format: "%.3f,%.3f", p.lat, p.lng) }

    func load(_ p: LngLat, now: Date = .now) -> Snapshot? {
        guard var s = all().first(where: { $0.key == Self.key(p) }) else { return nil }
        if let c = s.conditions, now.timeIntervalSince(c.freshness.fetchedAt) > Self.maxAge { s.conditions = nil }
        if let a = s.alerts, now.timeIntervalSince(a.freshness.fetchedAt) > Self.alertsMaxAge { s.alerts = nil }
        if let o = s.station, now.timeIntervalSince(o.freshness.fetchedAt) > Self.maxAge { s.station = nil }
        if let g = s.gauges, now.timeIntervalSince(g.freshness.fetchedAt) > Self.maxAge { s.gauges = nil }
        return s
    }

    /// Update one place's snapshot (moving it to the front) and keep the newest three.
    func update(_ p: LngLat, _ change: (inout Snapshot) -> Void) {
        let k = Self.key(p)
        var list = all()
        var s = list.first(where: { $0.key == k }) ?? Snapshot(key: k)
        change(&s)
        list.removeAll { $0.key == k }
        list.insert(s, at: 0)
        if let d = try? JSONEncoder().encode(Array(list.prefix(Self.keep))) { try? d.write(to: url, options: .atomic) }
    }

    func clear() { try? FileManager.default.removeItem(at: url) }

    private func all() -> [Snapshot] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Snapshot].self, from: d)) ?? []
    }
}

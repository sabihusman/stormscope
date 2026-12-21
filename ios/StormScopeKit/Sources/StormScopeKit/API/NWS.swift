import Foundation

// Port of src/api/nws.ts: active alerts for a point and the nearest fresh station observation.

public enum NWS {
    public static let baseURL = "https://api.weather.gov"
    public static let source = "NOAA / National Weather Service"
    public static let sourceURL = URL(string: "https://www.weather.gov/")!
    static let headers = ["Accept": "application/geo+json"]

    public struct OutsideCoverage: Error {}

    private struct AlertsResponse: Decodable {
        struct Feature: Decodable { let properties: Props }
        struct Props: Decodable {
            let id: String
            let event: String
            let severity: String?
            let urgency: String?
            let certainty: String?
            let headline: String?
            let description: String?
            let instruction: String?
            let onset: String?
            let ends: String?
            let expires: String?
            let senderName: String?
            let areaDesc: String?
            let messageType: String?
        }
        let features: [Feature]?
    }

    /// Active NWS alerts whose polygon/zone contains the point. 404/400 means outside api.weather.gov coverage.
    public static func activeAlerts(_ p: LngLat, http: HTTP = .shared) async throws -> AlertsData {
        let url = URL(string: "\(baseURL)/alerts/active?point=\(fixed(p.lat, 4)),\(fixed(p.lng, 4))")!
        let data: Data
        do {
            data = try await http.data(url, headers: headers, timeout: 15)
        } catch let e as HTTPError where e.status == 404 || e.status == 400 {
            return AlertsData(alerts: [], coverage: .outsideUS)
        }
        return try parseAlerts(data)
    }

    static func parseAlerts(_ data: Data) throws -> AlertsData {
        let j = try JSONDecoder().decode(AlertsResponse.self, from: data)
        var alerts: [NwsAlert] = []
        for f in j.features ?? [] {
            let a = f.properties
            if a.messageType == "Cancel" { continue }
            let severity = NwsAlert.Severity(rawValue: a.severity ?? "") ?? .unknown
            alerts.append(NwsAlert(
                id: a.id, event: a.event, severity: severity,
                urgency: a.urgency ?? "", certainty: a.certainty ?? "", headline: a.headline,
                description: a.description, instruction: a.instruction,
                onset: isoDate(a.onset), ends: isoDate(a.ends), expires: isoDate(a.expires),
                senderName: a.senderName, areaDesc: a.areaDesc, messageType: a.messageType
            ))
        }
        alerts.sort { x, y in
            if x.severity.rank != y.severity.rank { return x.severity.rank < y.severity.rank }
            return (x.onset ?? .distantPast) > (y.onset ?? .distantPast)
        }
        return AlertsData(alerts: alerts, coverage: .us)
    }

    // MARK: - Nearest observation

    private struct PointsResponse: Decodable {
        struct Props: Decodable { let observationStations: String }
        let properties: Props
    }
    private struct StationsResponse: Decodable {
        struct Feature: Decodable {
            struct Props: Decodable { let stationIdentifier: String; let name: String }
            struct Geometry: Decodable { let coordinates: [Double] }
            let properties: Props
            let geometry: Geometry
        }
        let features: [Feature]
    }
    private struct QV: Decodable { let value: Double?; let unitCode: String? }
    private struct ObsResponse: Decodable {
        struct Props: Decodable {
            let timestamp: String
            let textDescription: String?
            let temperature: QV?
            let windDirection: QV?
            let windSpeed: QV?
            let windGust: QV?
            let barometricPressure: QV?
            let seaLevelPressure: QV?
            let relativeHumidity: QV?
            let precipitationLastHour: QV?
            let precipitationLast3Hours: QV?
            let precipitationLast6Hours: QV?
        }
        let properties: Props
    }

    private static let pointsCache = PointsCache()
    private actor PointsCache {
        var map: [String: String] = [:]
        func get(_ k: String) -> String? { map[k] }
        func set(_ k: String, _ v: String) { map[k] = v }
    }

    /// The nearest station with an observation under 6 h old; throws `OutsideCoverage` outside the US.
    public static func nearestObservation(_ p: LngLat, http: HTTP = .shared) async throws -> StationObs {
        let key = "\(fixed(p.lat, 2)),\(fixed(p.lng, 2))"
        var stationsURL = await pointsCache.get(key)
        if stationsURL == nil {
            do {
                let pts = try await http.json(PointsResponse.self, from: URL(string: "\(baseURL)/points/\(fixed(p.lat, 4)),\(fixed(p.lng, 4))")!, headers: headers)
                stationsURL = pts.properties.observationStations
                await pointsCache.set(key, stationsURL!)
            } catch let e as HTTPError where e.status == 404 || e.status == 400 {
                throw OutsideCoverage()
            }
        }
        let st = try await http.json(StationsResponse.self, from: URL(string: "\(stationsURL!)?limit=6")!, headers: headers)
        guard !st.features.isEmpty else { throw OutsideCoverage() }
        var lastError: Error?
        for f in st.features.prefix(4) {
            let id = f.properties.stationIdentifier
            do {
                let obs = try await http.json(ObsResponse.self, from: URL(string: "\(baseURL)/stations/\(id)/observations/latest")!, headers: headers)
                let pr = obs.properties
                guard let ts = isoDate(pr.timestamp), Date().timeIntervalSince(ts) <= 6 * 3600 else { continue }
                let lngLat = LngLat(lng: f.geometry.coordinates[0], lat: f.geometry.coordinates[1])
                let ms = { (q: QV?) -> Double? in
                    guard let v = q?.value else { return nil }
                    return (q?.unitCode ?? "").contains("km_h") ? v / 3.6 : v
                }
                let hpa = { (q: QV?) -> Double? in
                    guard let v = q?.value else { return nil }
                    let u = q?.unitCode ?? ""
                    return u.contains("Pa") && !u.contains("hPa") ? v / 100 : v
                }
                return StationObs(
                    stationId: id, name: f.properties.name, lngLat: lngLat, distanceM: Geo.haversine(p, lngLat), observedAt: ts,
                    pressureHpa: hpa(pr.seaLevelPressure) ?? hpa(pr.barometricPressure), pressureTrendHpa3h: nil,
                    humidityPct: pr.relativeHumidity?.value, windSpeedMs: ms(pr.windSpeed), windGustMs: ms(pr.windGust),
                    windDirDeg: pr.windDirection?.value, tempC: pr.temperature?.value,
                    precip: .init(lastHourMm: pr.precipitationLastHour?.value, last3hMm: pr.precipitationLast3Hours?.value,
                                  last6hMm: pr.precipitationLast6Hours?.value, last24hMm: nil),
                    textDescription: pr.textDescription, provider: .weatherGov
                )
            } catch {
                lastError = error
            }
        }
        throw lastError ?? URLError(.resourceUnavailable)
    }
}

/// ISO-8601 with or without fractional seconds, as api.weather.gov sends.
func isoDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    if let d = try? Date(s, strategy: .iso8601) { return d }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: s)
}

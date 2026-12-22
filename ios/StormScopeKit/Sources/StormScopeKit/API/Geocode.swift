import Foundation

// Port of src/api/geocode.ts: place search (Photon; Nominatim for postcodes) and reverse geocoding.

public enum Geocode {
    public static let photonURL = "https://photon.komoot.io/api/"
    public static let nominatimURL = "https://nominatim.openstreetmap.org"

    /// Case- and accent-insensitive comparison for "the same name as the query".
    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
    }

    /// Cities and towns only, biggest first; a short query with digits is a postcode.
    public static func search(_ q: String, http: HTTP = .shared) async throws -> [GeoResult] {
        let query = q.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        let postcode = query.contains(where: \.isNumber) && query.count <= 12
        return postcode ? await searchPostcode(query, http: http) : try await searchPhoton(query, http: http)
    }

    private struct PhotonResponse: Decodable {
        struct Feature: Decodable {
            struct Geometry: Decodable { let coordinates: [Double] }
            struct Props: Decodable {
                let name: String?
                let osmValue: String?
                let state: String?
                let county: String?
                let country: String?
            }
            let geometry: Geometry?
            let properties: Props
        }
        let features: [Feature]?
    }

    private static func searchPhoton(_ query: String, http: HTTP) async throws -> [GeoResult] {
        let url = URL.make(photonURL, [("q", query), ("limit", "10"), ("lang", "en"),
                                       ("osm_tag", "place:city"), ("osm_tag", "place:town"), ("osm_tag", "place:village")])
        let j = try await http.json(PhotonResponse.self, from: url, timeout: 8, snakeCase: true)
        let rank = ["city": 0, "town": 1, "village": 2]
        let wanted = fold(query)
        var out: [(GeoResult, Int, Bool)] = []
        for f in j.features ?? [] {
            guard let name = f.properties.name, let c = f.geometry?.coordinates, c.count == 2 else { continue }
            let ll = LngLat(lng: c[0], lat: c[1])
            if out.contains(where: { $0.0.name == name && abs($0.0.lngLat.lat - ll.lat) < 0.02 && abs($0.0.lngLat.lng - ll.lng) < 0.02 }) { continue }
            let detail = [f.properties.state ?? f.properties.county, f.properties.country].compactMap { $0 }.joined(separator: ", ")
            out.append((GeoResult(name: name, detail: detail, lngLat: ll), rank[f.properties.osmValue ?? ""] ?? 3, fold(name) == wanted))
        }
        return out.sorted { $0.2 != $1.2 ? $0.2 : $0.1 < $1.1 }.prefix(8).map(\.0)
    }

    private struct NomResult: Decodable {
        let displayName: String
        let lat: String
        let lon: String
        let name: String?
        let category: String?
    }

    private static func searchPostcode(_ query: String, http: HTTP) async -> [GeoResult] {
        let url = URL.make("\(nominatimURL)/search", [("q", query), ("format", "jsonv2"), ("limit", "6"), ("addressdetails", "0")])
        let j = (try? await http.json([NomResult].self, from: url, headers: ["Accept": "application/json"], timeout: 10, snakeCase: true)) ?? []
        var out: [GeoResult] = []
        for r in j {
            if let cat = r.category, !["place", "boundary"].contains(cat) { continue }
            guard let lat = Double(r.lat), let lng = Double(r.lon) else { continue }
            let parts = r.displayName.components(separatedBy: ", ")
            let ll = LngLat(lng: lng, lat: lat)
            if out.contains(where: { abs($0.lngLat.lat - lat) < 0.01 && abs($0.lngLat.lng - lng) < 0.01 }) { continue }
            out.append(GeoResult(name: (r.name?.isEmpty == false ? r.name! : parts[0]), detail: parts.dropFirst().prefix(3).joined(separator: ", "), lngLat: ll))
        }
        return Array(out.prefix(8))
    }

    private struct ReverseResponse: Decodable {
        let name: String?
        let displayName: String?
        let address: [String: String]?
    }

    /// "Town, State" for a point, or nil when the service has nothing.
    public static func reverse(_ p: LngLat, http: HTTP = .shared) async -> String? {
        let url = URL.make("\(nominatimURL)/reverse", [("lat", fixed(p.lat, 5)), ("lon", fixed(p.lng, 5)), ("format", "jsonv2"), ("zoom", "14")])
        guard let j = try? await http.json(ReverseResponse.self, from: url, timeout: 8, snakeCase: true) else { return nil }
        let a = j.address ?? [:]
        let town = a["city"] ?? a["town"] ?? a["village"] ?? a["suburb"] ?? a["county"] ?? j.name
        let region = a["state"] ?? a["country"]
        if let town { return region.map { "\(town), \($0)" } ?? town }
        return j.displayName?.components(separatedBy: ", ").prefix(2).joined(separator: ", ")
    }

    /// The town a point on the road is by: a city within 12 km, else the nearest town within 30 km.
    public static func nearestTown(_ p: LngLat, http: HTTP = .shared) async -> String? {
        let url = URL.make("https://photon.komoot.io/reverse", [("lat", fixed(p.lat, 4)), ("lon", fixed(p.lng, 4)), ("radius", "30"), ("limit", "8"), ("lang", "en"),
                                                               ("osm_tag", "place:city"), ("osm_tag", "place:town")])
        guard let j = try? await http.json(PhotonResponse.self, from: url, timeout: 8, snakeCase: true) else { return nil }
        let near = (j.features ?? []).compactMap { f -> (name: String, city: Bool, d: Double)? in
            guard let n = f.properties.name, let c = f.geometry?.coordinates, c.count == 2 else { return nil }
            return (n, f.properties.osmValue == "city", Geo.haversine(p, LngLat(lng: c[0], lat: c[1])))
        }.sorted { $0.d < $1.d }
        return (near.first { $0.city && $0.d <= 12_000 } ?? near.first)?.name
    }
}

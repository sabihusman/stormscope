import Foundation

// Ports of src/api/rainviewer.ts and src/api/gibs.ts: the frame lists for radar and satellite imagery.

public struct RadarFrame: Sendable, Hashable {
    public enum Kind: String, Sendable { case past, nowcast }
    public var time: Date
    public var path: String
    public var kind: Kind
}

public struct RadarData: Sendable, Hashable {
    public var host: String
    public var generated: Date
    public var frames: [RadarFrame]

    /// Tile URL template for a frame: 512 px tiles, colour scheme 2 (universal blue), smooth=1, snow=1.
    public func tileTemplate(_ f: RadarFrame, scheme: Int = 2) -> String {
        "\(host)\(f.path)/\(RainViewer.tileSize)/{z}/{x}/{y}/\(scheme)/1_1.png"
    }
}

public enum RainViewer {
    public static let url = URL(string: "https://api.rainviewer.com/public/weather-maps.json")!
    public static let source = "RainViewer"
    public static let sourceURL = URL(string: "https://www.rainviewer.com/")!
    /// Public tiles are served only up to zoom 7; MapLibre overzooms beyond it.
    public static let maxZoom = 7
    public static let tileSize = 512

    private struct Response: Decodable {
        struct Frame: Decodable { let time: Double; let path: String }
        struct Radar: Decodable { let past: [Frame]; let nowcast: [Frame]? }
        let generated: Double
        let host: String
        let radar: Radar
    }

    public static func frames(http: HTTP = .shared) async throws -> RadarData {
        let j = try await http.json(Response.self, from: url)
        let past = j.radar.past.map { RadarFrame(time: Date(timeIntervalSince1970: $0.time), path: $0.path, kind: .past) }
        let now = (j.radar.nowcast ?? []).map { RadarFrame(time: Date(timeIntervalSince1970: $0.time), path: $0.path, kind: .nowcast) }
        return RadarData(host: j.host, generated: Date(timeIntervalSince1970: j.generated), frames: past + now)
    }
}

public struct SatLayer: Sendable, Hashable {
    public var id: String
    public var tileMatrixSet: String
    public var maxZoom: Int
    public var label: String
}

public struct SatFrames: Sendable, Hashable {
    public var layer: SatLayer
    /// Frame times, oldest → newest, 10-min steps.
    public var times: [Date]

    /// Tile URL template for one frame.
    public func tileTemplate(_ t: Date) -> String {
        "\(GIBS.wmts)/\(layer.id)/default/\(GIBS.isoSeconds(t))/\(layer.tileMatrixSet)/{z}/{y}/{x}.png"
    }
}

public enum GIBS {
    public static let wmts = "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best"
    public static let source = "NASA GIBS / NOAA GOES"
    public static let sourceURL = URL(string: "https://earthdata.nasa.gov/gibs")!

    public enum Product: String, Sendable, CaseIterable { case geocolor, ir }
    public enum Satellite: Sendable { case east, west }

    /// GOES-East covers the Americas east of ~-105°; GOES-West the Pacific side. Picked by longitude.
    public static func satellite(for lng: Double) -> Satellite { lng < -105 ? .west : .east }

    public static func layer(_ sat: Satellite, _ product: Product) -> SatLayer {
        let side = sat == .east ? "East" : "West"
        switch product {
        case .geocolor:
            return SatLayer(id: "GOES-\(side)_ABI_GeoColor", tileMatrixSet: "GoogleMapsCompatible_Level7", maxZoom: 7, label: "GOES-\(side) GeoColor")
        case .ir:
            return SatLayer(id: "GOES-\(side)_ABI_Band13_Clean_Infrared", tileMatrixSet: "GoogleMapsCompatible_Level6", maxZoom: 6, label: "GOES-\(side) IR (band 13)")
        }
    }

    static func isoSeconds(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    /// The layer's frame times over the last `hoursBack` hours, from GIBS's DescribeDomains for that layer
    /// (a few hundred bytes, where the full WMTS capabilities document the web app reads is ~6.5 MB).
    public static func frames(_ layer: SatLayer, hoursBack: Double = 3, now: Date = .now, http: HTTP = .shared) async throws -> SatFrames {
        // A little extra history: GOES frames land 20–50 min behind real time.
        let start = now.addingTimeInterval(-(hoursBack + 1.5) * 3600)
        let url = URL(string: "\(wmts)/1.0.0/\(layer.id)/default/\(layer.tileMatrixSet)/all/\(isoSeconds(start))--\(isoSeconds(now)).xml")!
        let xml = String(decoding: try await http.data(url, timeout: 15), as: UTF8.self)
        let times = parseDomain(xml)
        guard let latest = times.last else { throw URLError(.cannotParseResponse) }
        let cutoff = latest.addingTimeInterval(-hoursBack * 3600)
        return SatFrames(layer: layer, times: times.filter { $0 >= cutoff })
    }

    /// `<Domain>start/end/PT10M,single,…</Domain>` → sorted times.
    static func parseDomain(_ xml: String) -> [Date] {
        guard let a = xml.range(of: "<Domain>"), let b = xml.range(of: "</Domain>", range: a.upperBound..<xml.endIndex) else { return [] }
        let iso = ISO8601DateFormatter()
        var out: [Date] = []
        for part in xml[a.upperBound..<b.lowerBound].split(separator: ",") {
            let bits = part.trimmingCharacters(in: .whitespaces).split(separator: "/").map(String.init)
            guard let s = iso.date(from: bits[0]) else { continue }
            guard bits.count >= 2, let e = iso.date(from: bits[1]) else {
                out.append(s)
                continue
            }
            let step = bits.count >= 3 ? (Double(bits[2].filter(\.isNumber)) ?? 10) * 60 : 600
            var t = s
            while t <= e {
                out.append(t)
                t.addTimeInterval(step)
            }
        }
        return out.sorted()
    }
}

import CoreGraphics
import Foundation
import ImageIO

// The block grid (src/api/openMeteo.ts fetchHourlyGrid), NHD flowlines (src/api/nhd.ts) and the AWS Terrarium
// elevation tiles (decoded here with ImageIO, where the web worker uses an OffscreenCanvas).

extension OpenMeteo {
    private struct GridLocation: Decodable {
        struct Hourly: Decodable {
            let time: [Double]
            let precipitation: [Double?]
            let cloudCover: [Double?]
            let windSpeed10m: [Double?]
            let windDirection10m: [Double?]
        }
        let elevation: Double?
        let hourly: Hourly
    }

    /// Hourly precipitation, cloud and wind for every point of a block in one request (weight = points).
    public static func hourlyGrid(_ spec: GridSpec, forecastHours: Int = 49, http: HTTP = .shared) async throws -> HourlyGrid {
        let url = URL.make(forecastURL, [
            ("latitude", spec.points.map { fixed($0.lat, 4) }.joined(separator: ",")),
            ("longitude", spec.points.map { fixed($0.lng, 4) }.joined(separator: ",")),
            ("hourly", "precipitation,cloud_cover,wind_speed_10m,wind_direction_10m"),
            ("forecast_hours", "\(forecastHours + 1)"), ("past_hours", "1"),
            ("timeformat", "unixtime"), ("timezone", "GMT"), ("wind_speed_unit", "ms"), ("models", "best_match"),
        ])
        let locs = try await OpenMeteoBudget.shared.run(weight: spec.points.count) {
            try await http.json([GridLocation].self, from: url, timeout: 25, snakeCase: true)
        }
        guard locs.count == spec.points.count, let first = locs.first else { throw URLError(.cannotParseResponse) }
        let fill = { (a: [Double?]) in a.dropLast().map { $0 ?? 0 } }
        // Rain is given for the hour before each time: one step on, it is the rain that falls in the hour from each time.
        let ahead = { (a: [Double?]) in a.dropFirst().map { $0 ?? 0 } }
        return HourlyGrid(
            spec: spec, times: first.hourly.time.dropLast().map { Date(timeIntervalSince1970: $0) },
            precipitation: locs.map { ahead($0.hourly.precipitation) }, cloudCover: locs.map { fill($0.hourly.cloudCover) },
            windSpeed: locs.map { fill($0.hourly.windSpeed10m) }, windDir: locs.map { fill($0.hourly.windDirection10m) },
            elevation: locs.map { $0.elevation ?? 0 }
        )
    }
}

public enum NHD {
    public static let queryURL = "https://hydro.nationalmap.gov/arcgis/rest/services/nhd/MapServer/6/query"
    public static let source = "USGS National Hydrography Dataset"
    public static let sourceURL = URL(string: "https://hydro.nationalmap.gov/arcgis/rest/services/nhd/MapServer")!

    private struct Response: Decodable {
        struct Feature: Decodable {
            struct Geometry: Decodable {
                let type: String
                let coordinates: AnyCoordinates
            }
            struct Props: Decodable { let gnisName: String? }
            let geometry: Geometry?
            let properties: Props
        }
        let features: [Feature]?
        let exceededTransferLimit: Bool?
    }

    /// LineString ([[x,y]]) or MultiLineString ([[[x,y]]]) coordinates.
    enum AnyCoordinates: Decodable {
        case line([[Double]])
        case multi([[[Double]]])
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let l = try? c.decode([[Double]].self) { self = .line(l) } else { self = .multi(try c.decode([[[Double]]].self)) }
        }
    }

    /// Streams, river centrelines through waterbodies and canals in a box (US only). The query is capped at 1500 features.
    public static func flowlines(_ b: BBox, http: HTTP = .shared) async throws -> (lines: [Flowline], truncated: Bool) {
        let url = URL.make(queryURL, [
            ("geometry", "\(b.west),\(b.south),\(b.east),\(b.north)"), ("geometryType", "esriGeometryEnvelope"), ("inSR", "4326"),
            ("spatialRel", "esriSpatialRelIntersects"), ("outFields", "gnis_name,ftype"), ("returnGeometry", "true"), ("outSR", "4326"),
            ("geometryPrecision", "4"), ("resultRecordCount", "1500"), ("where", "ftype IN (460,558,336)"), ("f", "geojson"),
        ])
        let j = try await http.json(Response.self, from: url, timeout: 30, snakeCase: true)
        var lines: [Flowline] = []
        for f in j.features ?? [] {
            switch f.geometry?.coordinates {
            case .line(let l): lines.append(Flowline(name: f.properties.gnisName, coords: l))
            case .multi(let m): lines += m.map { Flowline(name: f.properties.gnisName, coords: $0) }
            case nil: break
            }
        }
        return (lines, j.exceededTransferLimit ?? false)
    }
}

/// AWS Terrarium elevation tiles, fetched once and kept (bounded) for the session.
public actor Terrain {
    public static let shared = Terrain()
    static let template = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/%d/%d/%d.png"

    private var tiles: [String: Task<[UInt8]?, Never>] = [:]
    private var order: [String] = []

    /// Elevation in metres at a point, or nil when the tile is missing.
    public func elevation(_ p: LngLat, z: Int) async -> Double? {
        let t = Geo.tile(p.lng, p.lat, z: z)
        guard let rgb = await tile(x: t.x, y: t.y, z: z) else { return nil }
        let w = Geo.worldPixel(p.lng, p.lat, z: z)
        let ix = min(255, max(0, Int(floor(w.px - Double(t.x * 256)))))
        let iy = min(255, max(0, Int(floor(w.py - Double(t.y * 256)))))
        let o = (iy * 256 + ix) * 3
        return Terrain.decode(rgb[o], rgb[o + 1], rgb[o + 2])
    }

    /// Terrarium encoding: (R × 256 + G + B / 256) − 32768.
    public static func decode(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Double {
        Double(r) * 256 + Double(g) + Double(b) / 256 - 32768
    }

    private func tile(x: Int, y: Int, z: Int) async -> [UInt8]? {
        let key = "\(z)/\(x)/\(y)"
        if let t = tiles[key] { return await t.value }
        let task = Task<[UInt8]?, Never> {
            guard let url = URL(string: String(format: Terrain.template, z, x, y)),
                  let data = try? await HTTP.shared.data(url, timeout: 15) else { return nil }
            return Terrain.rgb(data)
        }
        tiles[key] = task
        order.append(key)
        if order.count > 400 { tiles[order.removeFirst()] = nil }
        return await task.value
    }

    /// The tile's pixels as RGB bytes (256 × 256 × 3), read without colour management so the values stay exact.
    static func rgb(_ png: Data) -> [UInt8]? {
        guard let src = CGImageSourceCreateWithData(png as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              img.width == 256, img.height == 256, img.bitsPerComponent == 8,
              let data = img.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        let bpp = img.bitsPerPixel / 8
        guard bpp == 3 || bpp == 4 else { return nil }
        // Alpha first (ARGB / XRGB) shifts the colour bytes by one.
        let alphaFirst = [.first, .premultipliedFirst, .noneSkipFirst].contains(img.alphaInfo)
        let off = bpp == 4 && alphaFirst ? 1 : 0
        var out = [UInt8](repeating: 0, count: 256 * 256 * 3)
        for y in 0..<256 {
            for x in 0..<256 {
                let s = y * img.bytesPerRow + x * bpp + off
                let d = (y * 256 + x) * 3
                out[d] = bytes[s]
                out[d + 1] = bytes[s + 1]
                out[d + 2] = bytes[s + 2]
            }
        }
        return out
    }
}

/// Colour ramps shared by the map layers and the legends (src/lib/colors.ts), as RGBA 0…255 / alpha 0…1.
public struct ColorStop: Sendable {
    public var value: Double
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double
    public var label: String
}

public enum Ramps {
    private static func s(_ v: Double, _ r: Double, _ g: Double, _ b: Double, _ a: Double, _ l: String) -> ColorStop {
        ColorStop(value: v, r: r, g: g, b: b, a: a, label: l)
    }

    /// Rainfall accumulation (mm).
    public static let rain: [ColorStop] = [
        s(0.2, 147, 197, 253, 0.35, "trace"), s(1, 96, 165, 250, 0.5, "1"), s(3, 59, 130, 246, 0.6, "3"), s(8, 34, 197, 94, 0.65, "8"),
        s(15, 250, 204, 21, 0.7, "15"), s(30, 249, 115, 22, 0.75, "30"), s(60, 239, 68, 68, 0.8, "60+"),
    ]
    /// Flood-risk score 0…1.
    public static let flood: [ColorStop] = [
        s(0.15, 56, 189, 248, 0, "low"), s(0.3, 250, 204, 21, 0.45, "elevated"), s(0.55, 249, 115, 22, 0.6, "high"), s(0.8, 220, 38, 38, 0.75, "severe"),
    ]
    /// Cloud cover (%).
    public static let cloud: [ColorStop] = [
        s(20, 255, 255, 255, 0, "clear"), s(50, 226, 232, 240, 0.25, "partly"), s(80, 203, 213, 225, 0.45, "mostly"), s(100, 148, 163, 184, 0.6, "overcast"),
    ]
}

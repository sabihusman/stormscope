import Foundation

// Port of src/lib/blocks.ts: fixed geographic blocks for the forecast grid, like map tiles.

public struct BlockID: Hashable, Sendable {
    public enum Level: Int, Sendable { case fine = 0, medium = 1, coarse = 2 }
    public var level: Level
    public var x: Int
    public var y: Int
    public init(level: Level, x: Int, y: Int) {
        self.level = level
        self.x = x
        self.y = y
    }

    /// "level/x/y", the same key the web app uses.
    public var key: String { "\(level.rawValue)/\(x)/\(y)" }
}

public struct GridSpec: Sendable, Hashable {
    public var key: String
    public var bbox: BBox
    public var n: Int
    /// Row-major, south→north, west→east, spanning the bbox inclusive.
    public var points: [LngLat]
}

public enum Blocks {
    /// Block edge in degrees per level.
    public static func degrees(_ l: BlockID.Level) -> Double { [0.5, 1, 2][l.rawValue] }
    /// Open-Meteo sample points per block side (49 calls per block at every level).
    public static let gridN = 7
    public static let maxVisibleBlocks = 16
    public static let minBlockZoom = 5.5

    public static func level(forZoom z: Double) -> BlockID.Level {
        if z >= 10.5 { return .fine }
        if z >= 8.5 { return .medium }
        return .coarse
    }

    public static func bbox(_ b: BlockID) -> BBox {
        let d = degrees(b.level)
        return BBox(west: Double(b.x) * d, south: Double(b.y) * d, east: Double(b.x + 1) * d, north: Double(b.y + 1) * d)
    }

    public static func block(at p: LngLat, level: BlockID.Level) -> BlockID {
        let d = degrees(level)
        return BlockID(level: level, x: Int(floor(p.lng / d)), y: Int(floor(p.lat / d)))
    }

    public static func center(_ b: BlockID) -> LngLat {
        let bb = bbox(b)
        return LngLat(lng: (bb.west + bb.east) / 2, lat: (bb.south + bb.north) / 2)
    }

    /// Blocks intersecting `bounds`, nearest-to-centre first, capped at `max`; latitude clamped to ±80°.
    public static func blocks(for bounds: BBox, level: BlockID.Level, center c: LngLat, max: Int = maxVisibleBlocks) -> [BlockID] {
        let d = degrees(level)
        let x0 = Int(floor(bounds.west / d))
        let x1 = Int(floor(bounds.east / d))
        let y0 = Int(floor(Swift.max(-80, bounds.south) / d))
        let y1 = Int(floor(Swift.min(80, bounds.north) / d))
        guard x0 <= x1, y0 <= y1 else { return [] }
        var out: [(BlockID, Double)] = []
        for x in x0...x1 {
            for y in y0...y1 {
                let b = BlockID(level: level, x: x, y: y)
                out.append((b, Geo.haversine(c, center(b))))
            }
        }
        return out.sorted { $0.1 < $1.1 }.prefix(max).map(\.0)
    }

    /// n×n sample points spanning the block inclusive of its edges.
    public static func gridSpec(_ b: BlockID) -> GridSpec {
        let bb = bbox(b)
        let n = gridN
        let round4 = { (v: Double) in (v * 10_000).rounded() / 10_000 }
        var points: [LngLat] = []
        for r in 0..<n {
            for c in 0..<n {
                points.append(LngLat(
                    lng: round4(bb.west + (bb.east - bb.west) * Double(c) / Double(n - 1)),
                    lat: round4(bb.south + (bb.north - bb.south) * Double(r) / Double(n - 1))
                ))
            }
        }
        return GridSpec(key: b.key, bbox: bb, n: n, points: points)
    }
}

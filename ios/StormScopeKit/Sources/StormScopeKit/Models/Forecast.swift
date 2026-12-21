import Foundation

// Ports of the forecast-block types in src/types.ts and src/workers/client.ts.

/// Hourly fields for every sample point of one block (one Open-Meteo request of 49 locations).
public struct HourlyGrid: Sendable {
    public var spec: GridSpec
    /// Hour timestamps, UTC-aligned.
    public var times: [Date]
    /// [pointIndex][hourIndex] mm
    public var precipitation: [[Double]]
    /// [pointIndex][hourIndex] %
    public var cloudCover: [[Double]]
    /// [pointIndex][hourIndex] m/s
    public var windSpeed: [[Double]]
    /// [pointIndex][hourIndex] degrees the wind blows FROM
    public var windDir: [[Double]]
    /// Model elevation per point (m).
    public var elevation: [Double]

    public init(spec: GridSpec, times: [Date], precipitation: [[Double]], cloudCover: [[Double]], windSpeed: [[Double]],
                windDir: [[Double]], elevation: [Double]) {
        self.spec = spec
        self.times = times
        self.precipitation = precipitation
        self.cloudCover = cloudCover
        self.windSpeed = windSpeed
        self.windDir = windDir
        self.elevation = elevation
    }

    /// Index of the hour that contains `now` (the last hour starting at or before it), 0 when all are later.
    public func nowIndex(_ now: Date) -> Int {
        max(0, (times.firstIndex { $0 > now } ?? times.count) - 1)
    }
}

/// Whole hours since the epoch: the key that keeps blocks fetched at different times in step.
public func hourKey(_ d: Date) -> Int { Int(floor(d.timeIntervalSince1970 / 3600)) }

/// A polygon ring as [lng, lat] pairs, closed.
public typealias Ring = [[Double]]

/// One rainfall cell: centred on a grid point, with the accumulation from "now" to each absolute hour.
public struct RainCell: Sendable {
    public var ring: Ring
    /// hourKey → mm accumulated from the current hour through that hour.
    public var accumulated: [Int: Double]
    /// hourKey → mm falling in that hour.
    public var rate: [Int: Double]
}

public struct RainCells: Sendable {
    public var cells: [RainCell]
    public var firstHour: Int
    public var lastHour: Int
}

public struct NowcastFrame: Sendable {
    public var time: Date
    /// n×n, row-major south→north.
    public var cloud: [Double]
    public var rain: [Double]
    /// Wind towards east / north (m/s).
    public var u: [Double]
    public var v: [Double]
}

public struct NowcastResult: Sendable {
    public var n: Int
    public var bbox: BBox
    public var points: [LngLat]
    public var frames: [NowcastFrame]
    /// Shared frame origin so neighbouring blocks animate in lockstep.
    public var t0: Date
}

public struct Flowline: Sendable, Codable, Hashable {
    public var name: String?
    /// [lng, lat] pairs.
    public var coords: [[Double]]
    public init(name: String?, coords: [[Double]]) {
        self.name = name
        self.coords = coords
    }
}

public struct FloodCell: Sendable, Hashable {
    public var ring: Ring
    public var center: LngLat
    /// 0…1
    public var risk: Double
    /// Forecast rain over the horizon (mm).
    public var rain: Double
    public var elevation: Double
    /// Cell minus the mean of its 7×7 neighbourhood (m).
    public var relElevation: Double
    public var drainageDistM: Double?
}

public struct FloodResult: Sendable {
    public var cells: [FloodCell]
    public var drainageAvailable: Bool
    public var flowlineCount: Int
    public var computedAt: Date
    public var horizonHours: Int
    /// The quick rain-only pass shown while the drainage loads ("refining…").
    public var preliminary = false
}

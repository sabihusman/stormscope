import Foundation

// Ports of src/types.ts and src/lib/geo.ts types. Times are `Date`; the web app's ms epochs map 1:1.

public struct LngLat: Codable, Hashable, Sendable {
    public var lng: Double
    public var lat: Double
    public init(lng: Double, lat: Double) {
        self.lng = lng
        self.lat = lat
    }
}

public struct BBox: Codable, Hashable, Sendable {
    public var west: Double
    public var south: Double
    public var east: Double
    public var north: Double
    public init(west: Double, south: Double, east: Double, north: Double) {
        self.west = west
        self.south = south
        self.east = east
        self.north = north
    }
}

/// Freshness metadata every dataset carries.
public struct Freshness: Codable, Sendable, Hashable {
    /// When we fetched it.
    public var fetchedAt: Date
    /// When the provider says the data is valid/generated, if known.
    public var dataTime: Date?
    public var source: String
    public var sourceURL: URL
    public init(fetchedAt: Date, dataTime: Date? = nil, source: String, sourceURL: URL) {
        self.fetchedAt = fetchedAt
        self.dataTime = dataTime
        self.source = source
        self.sourceURL = sourceURL
    }
}

public enum LoadState: Sendable, Hashable { case idle, loading, ready, error }

/// A loaded dataset with its state, last good data, last error and freshness (the web's `Resource<T>`).
public struct Resource<T: Sendable>: Sendable {
    public var state: LoadState = .idle
    public var data: T?
    public var error: String?
    public var freshness: Freshness?
    /// True when the data came from an offline cache or is older than its refresh interval.
    public var stale = false
    public init() {}

    public mutating func startLoading() {
        state = .loading
    }
    public mutating func succeed(_ value: T, freshness: Freshness) {
        data = value
        self.freshness = freshness
        error = nil
        stale = false
        state = .ready
    }
    /// Data saved on an earlier run, shown marked stale (with its real fetch time) until a refresh replaces it.
    public mutating func restore(_ value: T, freshness: Freshness) {
        data = value
        self.freshness = freshness
        stale = true
    }
    /// A failed refresh keeps the last good data (cards say "last refresh failed").
    public mutating func fail(_ message: String) {
        error = message
        state = .error
    }
}

// MARK: - Place forecast (the Now screen)

public struct HourPoint: Codable, Sendable, Hashable, Identifiable {
    public var id: Date { time }
    public var time: Date
    public var tempC: Double?
    public var apparentC: Double?
    public var code: Int?
    public var precipMm: Double?
    public var precipProb: Double?
    public var windMs: Double?
    public var gustMs: Double?
    public var windDirDeg: Double?
    public var cloudPct: Double?
    public var isDay: Bool
}

public struct CurrentConditions: Codable, Sendable, Hashable {
    public var time: Date
    public var tempC: Double?
    public var apparentC: Double?
    public var code: Int?
    public var precipMm: Double?
    public var humidityPct: Double?
    public var windMs: Double?
    public var gustMs: Double?
    public var windDirDeg: Double?
    public var cloudPct: Double?
    public var isDay: Bool
}

public struct DayPoint: Codable, Sendable, Hashable, Identifiable {
    public var id: String { date }
    /// Local midnight of the day.
    public var time: Date
    /// The local calendar date, YYYY-MM-DD.
    public var date: String
    public var code: Int?
    public var maxC: Double?
    public var minC: Double?
    public var precipMm: Double?
    public var precipProb: Double?
    public var sunrise: Date?
    public var sunset: Date?
    public var uvMax: Double?
    /// Feels-like high and low.
    public var apparentMaxC: Double?
    public var apparentMinC: Double?
    /// Rain (mm) and snowfall (cm, as snow) within `precipMm`, the water total.
    public var rainMm: Double?
    public var snowCm: Double?
    /// Hours with precipitation.
    public var precipHours: Double?
    public var windMaxMs: Double?
    public var gustMaxMs: Double?
    /// The day's dominant wind direction (degrees, from).
    public var windDirDeg: Double?
}

public struct PlaceForecast: Codable, Sendable, Hashable {
    public var lngLat: LngLat
    public var current: CurrentConditions
    /// Hourly from the current hour, 48 h.
    public var hourly: [HourPoint]
    /// The place's IANA timezone and the UTC offset Open-Meteo resolved.
    public var timezone: String
    public var utcOffsetSec: Int
    /// Daily, 7 days from today in the place's timezone; empty when the response carried none.
    public var daily: [DayPoint]

    public var timeZone: TimeZone { TimeZone(identifier: timezone) ?? TimeZone(secondsFromGMT: utcOffsetSec) ?? .gmt }
}

// MARK: - Station

public struct StationObs: Codable, Sendable, Hashable {
    public enum Provider: String, Codable, Sendable { case weatherGov = "weather.gov", openMeteo = "open-meteo" }
    public struct Precip: Codable, Sendable, Hashable {
        public var lastHourMm: Double?
        public var last3hMm: Double?
        public var last6hMm: Double?
        public var last24hMm: Double?
    }
    public var stationId: String
    public var name: String
    public var lngLat: LngLat
    public var distanceM: Double
    public var observedAt: Date
    public var pressureHpa: Double?
    public var pressureTrendHpa3h: Double?
    public var humidityPct: Double?
    public var windSpeedMs: Double?
    public var windGustMs: Double?
    public var windDirDeg: Double?
    public var tempC: Double?
    public var precip: Precip
    public var textDescription: String?
    public var provider: Provider
}

// MARK: - NWS alerts for a point

public struct NwsAlert: Codable, Sendable, Hashable, Identifiable {
    public enum Severity: String, Codable, Sendable, CaseIterable {
        case extreme = "Extreme", severe = "Severe", moderate = "Moderate", minor = "Minor", unknown = "Unknown"
        var rank: Int { Self.allCases.firstIndex(of: self)! }
    }
    public var id: String
    public var event: String
    public var severity: Severity
    public var urgency: String
    public var certainty: String
    public var headline: String?
    public var description: String?
    public var instruction: String?
    public var onset: Date?
    public var ends: Date?
    public var expires: Date?
    public var senderName: String?
    public var areaDesc: String?
    public var messageType: String?
}

public struct AlertsData: Codable, Sendable, Hashable {
    public enum Coverage: String, Codable, Sendable { case us, outsideUS }
    public var alerts: [NwsAlert]
    /// `.us` when api.weather.gov covers the place; `.outsideUS` when it answered 404/400 for the point.
    public var coverage: Coverage
}

// MARK: - Location

public struct Place: Codable, Sendable, Hashable {
    public enum Source: String, Codable, Sendable { case geolocation, search, map }
    public var name: String
    public var lngLat: LngLat
    public var source: Source
    public init(name: String, lngLat: LngLat, source: Source) {
        self.name = name
        self.lngLat = lngLat
        self.source = source
    }
}

public struct GeoResult: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(name)|\(String(format: "%.3f,%.3f", lngLat.lat, lngLat.lng))" }
    public var name: String
    public var detail: String
    public var lngLat: LngLat
    public init(name: String, detail: String, lngLat: LngLat) {
        self.name = name
        self.detail = detail
        self.lngLat = lngLat
    }
}

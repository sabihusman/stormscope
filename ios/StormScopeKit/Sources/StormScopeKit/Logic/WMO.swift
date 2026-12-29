import Foundation

// Port of src/lib/wmo.ts: WMO weather codes (as used by Open-Meteo) → label + icon.
// The iOS app uses SF Symbols where the web uses emoji; the labels are identical.

public struct WeatherCode: Sendable, Hashable {
    public var label: String
    /// SF Symbol name (multicolor-friendly).
    public var symbol: String
}

public enum WMO {
    private static let table: [([Int], String, String, String)] = [
        ([0], "Clear", "sun.max.fill", "moon.stars.fill"),
        ([1], "Mostly clear", "sun.min.fill", "moon.fill"),
        ([2], "Partly cloudy", "cloud.sun.fill", "cloud.moon.fill"),
        ([3], "Overcast", "cloud.fill", "cloud.fill"),
        ([45, 48], "Fog", "cloud.fog.fill", "cloud.fog.fill"),
        ([51, 53, 55], "Drizzle", "cloud.drizzle.fill", "cloud.drizzle.fill"),
        ([56, 57], "Freezing drizzle", "cloud.sleet.fill", "cloud.sleet.fill"),
        ([61], "Light rain", "cloud.rain.fill", "cloud.rain.fill"),
        ([63], "Rain", "cloud.rain.fill", "cloud.rain.fill"),
        ([65], "Heavy rain", "cloud.heavyrain.fill", "cloud.heavyrain.fill"),
        ([66, 67], "Freezing rain", "cloud.sleet.fill", "cloud.sleet.fill"),
        ([71], "Light snow", "cloud.snow.fill", "cloud.snow.fill"),
        ([73], "Snow", "cloud.snow.fill", "cloud.snow.fill"),
        ([75], "Heavy snow", "snowflake", "snowflake"),
        ([77], "Snow grains", "cloud.snow.fill", "cloud.snow.fill"),
        ([80], "Light showers", "cloud.sun.rain.fill", "cloud.moon.rain.fill"),
        ([81], "Showers", "cloud.rain.fill", "cloud.rain.fill"),
        ([82], "Violent showers", "cloud.bolt.rain.fill", "cloud.bolt.rain.fill"),
        ([85], "Snow showers", "cloud.snow.fill", "cloud.snow.fill"),
        ([86], "Heavy snow showers", "snowflake", "snowflake"),
        ([95], "Thunderstorm", "cloud.bolt.rain.fill", "cloud.bolt.rain.fill"),
        ([96, 99], "Thunderstorm with hail", "cloud.bolt.rain.fill", "cloud.bolt.rain.fill"),
    ]

    public static func describe(_ code: Int?, isDay: Bool = true) -> WeatherCode {
        guard let code else { return WeatherCode(label: "—", symbol: "questionmark") }
        guard let row = table.first(where: { $0.0.contains(code) }) else { return WeatherCode(label: "Code \(code)", symbol: "questionmark") }
        return WeatherCode(label: row.1, symbol: isDay ? row.2 : row.3)
    }

    /// "Wet" codes: drizzle 51–57, rain 61–67, rain showers 80–82, thunderstorm 95–99.
    public static func isWet(_ c: Int?) -> Bool {
        guard let c else { return false }
        return (51...67).contains(c) || (80...82).contains(c) || c >= 95
    }

    /// Codes for something falling, rain or snow: 51 and up.
    public static func isFalling(_ c: Int?) -> Bool { (c ?? 0) >= 51 }

    /// The code for the hour (or quarter hour) that starts at `start`. Open-Meteo's code at a time says what fell
    /// before it, and what the sky looks like at it; so anything falling is read from the code at the end, and the sky
    /// from the code at the start.
    public static func during(start: Int?, end: Int?) -> Int? {
        if isFalling(end) { return end }
        return isFalling(start) ? end : start
    }
}

/// The WHO / EPA UV index bands, by the rounded index.
public func uvLabel(_ uv: Double) -> String {
    let v = Int(uv.rounded())
    switch v {
    case ...2: return "low"
    case 3...5: return "moderate"
    case 6...7: return "high"
    case 8...10: return "very high"
    default: return "extreme"
    }
}

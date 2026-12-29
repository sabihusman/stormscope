import Foundation

/// Where the sun is, from the date and the place alone (the low-precision formula of the Astronomical Almanac, good to
/// about 0.01° before refraction). It draws the sky and says when it is dark; it is not a weather source.
public enum Sun {
    /// Degrees above the horizon; negative is below it.
    public static func altitude(_ t: Date, at p: LngLat) -> Double {
        let r = Double.pi / 180
        let n = t.timeIntervalSince1970 / 86400 - 10957.5 // days from J2000.0
        let g = (357.528 + 0.9856003 * n) * r
        let lon = (280.460 + 0.9856474 * n + 1.915 * sin(g) + 0.020 * sin(2 * g)) * r
        let tilt = (23.439 - 0.0000004 * n) * r
        let ra = atan2(cos(tilt) * sin(lon), cos(lon))
        let dec = asin(sin(tilt) * sin(lon))
        let sidereal = ((18.697374558 + 24.06570982441908 * n).truncatingRemainder(dividingBy: 24) * 15 + p.lng) * r
        return asin(sin(p.lat * r) * sin(dec) + cos(p.lat * r) * cos(dec) * cos(sidereal - ra)) / r
    }

    /// The sun is up, or it is still light enough to see outdoors (to 4° below the horizon).
    public static func isLight(_ t: Date, at p: LngLat) -> Bool { altitude(t, at: p) > -4 }
}

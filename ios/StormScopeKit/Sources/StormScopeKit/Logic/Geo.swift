import Foundation

// Port of src/lib/geo.ts. Distances are metres on the WGS84 sphere.

public enum Geo {
    public static let earthRadiusM = 6_371_008.8

    static func rad(_ d: Double) -> Double { d * .pi / 180 }
    static func deg(_ r: Double) -> Double { r * 180 / .pi }

    /// Wrap a longitude difference into [-180, 180].
    public static func wrapDeltaLng(_ d: Double) -> Double {
        let m = (d + 180).truncatingRemainder(dividingBy: 360)
        return (m + 360).truncatingRemainder(dividingBy: 360) - 180
    }

    /// Great-circle distance (haversine).
    public static func haversine(_ a: LngLat, _ b: LngLat) -> Double {
        let p1 = rad(a.lat)
        let p2 = rad(b.lat)
        let dp = rad(b.lat - a.lat)
        let dl = rad(wrapDeltaLng(b.lng - a.lng))
        let s = pow(sin(dp / 2), 2) + cos(p1) * cos(p2) * pow(sin(dl / 2), 2)
        return 2 * earthRadiusM * asin(min(1, sqrt(s)))
    }

    /// Initial bearing from a to b, degrees clockwise from north.
    public static func bearing(_ a: LngLat, _ b: LngLat) -> Double {
        let p1 = rad(a.lat)
        let p2 = rad(b.lat)
        let dl = rad(wrapDeltaLng(b.lng - a.lng))
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (deg(atan2(y, x)) + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Destination point given start, bearing (deg) and distance (m).
    public static func destination(_ start: LngLat, bearing b: Double, distance d: Double) -> LngLat {
        let delta = d / earthRadiusM
        let theta = rad(b)
        let p1 = rad(start.lat)
        let l1 = rad(start.lng)
        let sinp2 = sin(p1) * cos(delta) + cos(p1) * sin(delta) * cos(theta)
        let p2 = asin(sinp2)
        let y = sin(theta) * sin(delta) * cos(p1)
        let x = cos(delta) - sin(p1) * sinp2
        return LngLat(lng: wrapDeltaLng(deg(l1 + atan2(y, x))), lat: deg(p2))
    }

    /// Bounding box of a circle of `radius` metres around `c`, clamped at the poles.
    public static func bboxAround(_ c: LngLat, radius: Double) -> BBox {
        let dLat = deg(radius / earthRadiusM)
        let cosLat = max(cos(rad(c.lat)), 1e-6)
        let dLng = deg(radius / (earthRadiusM * cosLat))
        return BBox(west: max(-180, c.lng - dLng), south: max(-89.9, c.lat - dLat), east: min(180, c.lng + dLng), north: min(89.9, c.lat + dLat))
    }

    public static func inBBox(_ p: LngLat, _ b: BBox) -> Bool {
        p.lng >= b.west && p.lng <= b.east && p.lat >= b.south && p.lat <= b.north
    }
}

/// 16-point compass name for a direction in degrees (port of `compass` in src/lib/wind.ts).
public func compass(_ deg: Double) -> String {
    let d = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
    return d[Int((deg / 22.5).rounded()) % 16]
}

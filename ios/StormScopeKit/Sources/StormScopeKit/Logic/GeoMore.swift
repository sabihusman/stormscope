import Foundation

// The rest of src/lib/geo.ts: point-to-segment distance on the sphere, slippy tiles, metres per degree.

extension Geo {
    /// Metres per degree of longitude/latitude at a latitude.
    public static func metresPerDegree(_ lat: Double) -> (lng: Double, lat: Double) {
        let perLat = Double.pi / 180 * earthRadiusM
        return (perLat * max(cos(rad(lat)), 1e-6), perLat)
    }

    private typealias Vec3 = (Double, Double, Double)

    private static func vec(_ p: LngLat) -> Vec3 {
        let phi = rad(p.lat)
        let lam = rad(p.lng)
        return (cos(phi) * cos(lam), cos(phi) * sin(lam), sin(phi))
    }

    private static func dot(_ a: Vec3, _ b: Vec3) -> Double { a.0 * b.0 + a.1 * b.1 + a.2 * b.2 }

    private static func cross(_ a: Vec3, _ b: Vec3) -> Vec3 {
        (a.1 * b.2 - a.2 * b.1, a.2 * b.0 - a.0 * b.2, a.0 * b.1 - a.1 * b.0)
    }

    private static func norm(_ a: Vec3) -> Vec3 {
        let l = sqrt(a.0 * a.0 + a.1 * a.1 + a.2 * a.2)
        let d = l == 0 ? 1 : l
        return (a.0 / d, a.1 / d, a.2 / d)
    }

    private static func angle(_ a: Vec3, _ b: Vec3) -> Double {
        let c = cross(a, b)
        return atan2(sqrt(c.0 * c.0 + c.1 * c.1 + c.2 * c.2), dot(a, b))
    }

    /// Geodesic distance (m) from `p` to the great-circle segment a–b (exact on the sphere).
    public static func distanceToSegment(_ p: LngLat, _ a: LngLat, _ b: LngLat) -> Double {
        let pv = vec(p)
        let av = vec(a)
        let bv = vec(b)
        let n = cross(av, bv)
        if sqrt(n.0 * n.0 + n.1 * n.1 + n.2 * n.2) < 1e-12 { return angle(pv, av) * earthRadiusM }
        let nn = norm(n)
        let d = dot(pv, nn)
        let f = norm((pv.0 - d * nn.0, pv.1 - d * nn.1, pv.2 - d * nn.2))
        if angle(av, f) + angle(f, bv) <= angle(av, bv) + 1e-9 { return angle(pv, f) * earthRadiusM }
        return min(angle(pv, av), angle(pv, bv)) * earthRadiusM
    }

    /// Minimum geodesic distance (m) from `p` to any segment of a polyline of [lng, lat] pairs.
    public static func distanceToPolyline(_ p: LngLat, _ line: [[Double]]) -> Double {
        if line.count == 1 { return haversine(p, LngLat(lng: line[0][0], lat: line[0][1])) }
        var best = Double.infinity
        for i in 1..<max(1, line.count) {
            let d = distanceToSegment(p, LngLat(lng: line[i - 1][0], lat: line[i - 1][1]), LngLat(lng: line[i][0], lat: line[i][1]))
            best = min(best, d)
        }
        return best
    }

    /// Slippy tile x/y for a point at zoom z.
    public static func tile(_ lng: Double, _ lat: Double, z: Int) -> (x: Int, y: Int) {
        let n = pow(2, Double(z))
        let x = Int(floor((lng + 180) / 360 * n))
        let latR = rad(lat)
        let y = Int(floor((1 - log(tan(latR) + 1 / cos(latR)) / .pi) / 2 * n))
        let maxI = Int(n) - 1
        return (min(maxI, max(0, x)), min(maxI, max(0, y)))
    }

    /// Fractional pixel position in the world at zoom z (256 px tiles).
    public static func worldPixel(_ lng: Double, _ lat: Double, z: Int) -> (px: Double, py: Double) {
        let n = pow(2, Double(z)) * 256
        let latR = rad(lat)
        return ((lng + 180) / 360 * n, (1 - log(tan(latR) + 1 / cos(latR)) / .pi) / 2 * n)
    }
}

import Foundation

// Ports of src/workers/geo.worker.ts: rainfall cells, the nowcast and the flood-risk score. They run off the main
// actor (the app calls them from detached tasks), as the web runs them in a Web Worker.

/// Bilinear sampling of the coarse grid in degree space over the block's bbox.
struct GridSampler: Sendable {
    let n: Int
    let bbox: BBox

    init(_ grid: HourlyGrid) {
        n = grid.spec.n
        bbox = grid.spec.bbox
    }

    func sample(_ p: LngLat, _ field: [[Double]], _ hour: Int) -> Double {
        let gx = (p.lng - bbox.west) / (bbox.east - bbox.west) * Double(n - 1)
        let gy = (p.lat - bbox.south) / (bbox.north - bbox.south) * Double(n - 1)
        let x0 = max(0, min(n - 2, Int(floor(gx))))
        let y0 = max(0, min(n - 2, Int(floor(gy))))
        let fx = max(0, min(1, gx - Double(x0)))
        let fy = max(0, min(1, gy - Double(y0)))
        let v = { (r: Int, c: Int) -> Double in
            let row = field[r * n + c]
            return hour < row.count ? row[hour] : 0
        }
        return v(y0, x0) * (1 - fx) * (1 - fy) + v(y0, x0 + 1) * fx * (1 - fy) + v(y0 + 1, x0) * (1 - fx) * fy + v(y0 + 1, x0 + 1) * fx * fy
    }
}

public enum Rainfall {
    /// One cell per grid point, centred on it, with the accumulation from the current hour to every absolute hour.
    public static func cells(_ grid: HourlyGrid, now: Date = .now) -> RainCells {
        let n = grid.spec.n
        let bb = grid.spec.bbox
        let nowIdx = grid.nowIndex(now)
        let dw = (bb.east - bb.west) / Double(n - 1)
        let dh = (bb.north - bb.south) / Double(n - 1)
        var cells: [RainCell] = []
        for i in grid.spec.points.indices {
            let r = i / n
            let c = i % n
            var acc = 0.0
            var accumulated: [Int: Double] = [:]
            var rate: [Int: Double] = [:]
            for h in grid.times.indices {
                let hk = hourKey(grid.times[h])
                if h >= nowIdx { acc += grid.precipitation[i][h] }
                accumulated[hk] = round2(acc)
                rate[hk] = round2(grid.precipitation[i][h])
            }
            let w = bb.west + (Double(c) - 0.5) * dw
            let s = bb.south + (Double(r) - 0.5) * dh
            cells.append(RainCell(ring: [[w, s], [w + dw, s], [w + dw, s + dh], [w, s + dh], [w, s]], accumulated: accumulated, rate: rate))
        }
        return RainCells(cells: cells, firstHour: hourKey(grid.times.first ?? now), lastHour: hourKey(grid.times.last ?? now))
    }

    private static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}

public enum Nowcast {
    public static let frameMinutes = 10
    public static let hours = 6
    public static let frameCount = hours * 60 / frameMinutes + 1
    /// Render cells per block side.
    public static let n = 24

    /// Advect the cloud and rain fields by the hourly wind (semi-Lagrangian), frames from the shared `t0`.
    public static func compute(_ grid: HourlyGrid, t0: Date, n: Int = Nowcast.n) -> NowcastResult {
        let sampler = GridSampler(grid)
        let bb = grid.spec.bbox
        let mpd = Geo.metresPerDegree((bb.south + bb.north) / 2)
        let times = grid.times.map(\.timeIntervalSince1970)
        var pts: [LngLat] = []
        for r in 0..<n {
            for c in 0..<n {
                pts.append(LngLat(lng: bb.west + (bb.east - bb.west) * Double(c) / Double(n - 1),
                                  lat: bb.south + (bb.north - bb.south) * Double(r) / Double(n - 1)))
            }
        }
        func hourAt(_ t: Double) -> (Int, Double) {
            let idx = (times.firstIndex { $0 > t } ?? -1) - 1
            let i0 = max(0, min(times.count - 2, idx))
            let f = max(0, min(1, (t - times[i0]) / (times[i0 + 1] - times[i0])))
            return (i0, f)
        }
        func at(_ p: LngLat, _ field: [[Double]], _ t: Double) -> Double {
            let (i0, f) = hourAt(t)
            return sampler.sample(p, field, i0) * (1 - f) + sampler.sample(p, field, i0 + 1) * f
        }
        func wind(_ p: LngLat, _ t: Double) -> (u: Double, v: Double) {
            let s = at(p, grid.windSpeed, t)
            let (i0, f) = hourAt(t)
            let d0 = sampler.sample(p, grid.windDir, i0) * .pi / 180
            let d1 = sampler.sample(p, grid.windDir, i0 + 1) * .pi / 180
            let ux = -(sin(d0) * (1 - f) + sin(d1) * f)
            let vy = -(cos(d0) * (1 - f) + cos(d1) * f)
            let len = hypot(ux, vy)
            let l = len == 0 ? 1 : len
            return (ux / l * s, vy / l * s)
        }
        let start = t0.timeIntervalSince1970
        var frames: [NowcastFrame] = []
        for k in 0..<frameCount {
            let t = start + Double(k * frameMinutes * 60)
            let dt = t - start
            var cloud = [Double](repeating: 0, count: n * n)
            var rain = cloud
            var u = cloud
            var v = cloud
            for (i, p) in pts.enumerated() {
                let w = wind(p, t)
                u[i] = w.u
                v[i] = w.v
                let steer = 1.6
                let back = min(dt, 3 * 3600)
                let src = LngLat(lng: p.lng - w.u * steer * back / mpd.lng, lat: p.lat - w.v * steer * back / mpd.lat)
                let a = min(0.7, dt / (3 * 3600))
                cloud[i] = at(p, grid.cloudCover, t) * (1 - a) + at(src, grid.cloudCover, t) * a
                rain[i] = at(p, grid.precipitation, t) * (1 - a) + at(src, grid.precipitation, t) * a
            }
            frames.append(NowcastFrame(time: Date(timeIntervalSince1970: t), cloud: cloud, rain: rain, u: u, v: v))
        }
        return NowcastResult(n: n, bbox: bb, points: pts, frames: frames, t0: t0)
    }
}

public enum FloodModel {
    /// Flood-risk cells per block side, and terrain tile zoom, by block level (lib/blocks.ts FLOOD_N, TERRAIN_Z).
    public static func cellsPerSide(_ l: BlockID.Level) -> Int { [24, 28, 32][l.rawValue] }
    public static func terrainZoom(_ l: BlockID.Level) -> Int { [11, 10, 9][l.rawValue] }

    /// The legend stops (lib/colors.ts FLOOD_STOPS): the score at which each label starts.
    public static let stops: [(value: Double, label: String)] = [(0.15, "low"), (0.3, "elevated"), (0.55, "high"), (0.8, "severe")]

    /// "low" | "elevated" | "high" | "severe" for a score.
    public static func label(_ risk: Double) -> String { stops.last { risk >= $0.value }?.label ?? "low" }

    /// Rain gates everything; terrain (lower than the surroundings) and drainage (near a mapped stream) modulate it.
    /// `elevation` returns metres for a point, or nil to fall back to the model's elevation (the quick pass passes nil for all).
    public static func compute(_ grid: HourlyGrid, flowlines: [Flowline]?, horizonHours: Int, n: Int, now: Date = .now,
                               elevation: (LngLat) async -> Double?) async -> FloodResult {
        let sampler = GridSampler(grid)
        let bb = grid.spec.bbox
        let nowIdx = grid.nowIndex(now)
        let endIdx = min(nowIdx + horizonHours, grid.times.count)
        let count = n * n
        var centers: [LngLat] = []
        var rain: [Double] = []
        centers.reserveCapacity(count)
        for r in 0..<n {
            for c in 0..<n {
                let p = LngLat(lng: bb.west + (Double(c) + 0.5) * (bb.east - bb.west) / Double(n),
                               lat: bb.south + (Double(r) + 0.5) * (bb.north - bb.south) / Double(n))
                centers.append(p)
                var acc = 0.0
                if nowIdx < endIdx { for h in nowIdx..<endIdx { acc += sampler.sample(p, grid.precipitation, h) } }
                rain.append(acc)
            }
        }
        // Elevation from terrain tiles; the model's elevation where a tile is missing.
        var elev = [Double](repeating: .nan, count: count)
        for i in 0..<count { elev[i] = await elevation(centers[i]) ?? .nan }
        let modelElev = grid.elevation.map { [$0] }
        for i in 0..<count where !elev[i].isFinite { elev[i] = sampler.sample(centers[i], modelElev, 0) }

        // Relative elevation: the cell minus the mean of its 7×7 neighbourhood.
        var rel = [Double](repeating: 0, count: count)
        for r in 0..<n {
            for c in 0..<n {
                var sum = 0.0
                var cnt = 0.0
                for dr in -3...3 {
                    for dc in -3...3 {
                        let rr = r + dr
                        let cc = c + dc
                        guard rr >= 0, cc >= 0, rr < n, cc < n else { continue }
                        sum += elev[rr * n + cc]
                        cnt += 1
                    }
                }
                rel[r * n + c] = elev[r * n + c] - sum / cnt
            }
        }

        // Geodesic distance to the nearest drainage flowline (US only, when available).
        let lines = flowlines ?? []
        let drainage = !lines.isEmpty
        var dist = [Double](repeating: .nan, count: count)
        if drainage {
            let boxes = lines.map { l -> BBox in
                var b = BBox(west: .infinity, south: .infinity, east: -.infinity, north: -.infinity)
                for pt in l.coords {
                    b.west = min(b.west, pt[0])
                    b.east = max(b.east, pt[0])
                    b.south = min(b.south, pt[1])
                    b.north = max(b.north, pt[1])
                }
                return b
            }
            let cellM = Geo.haversine(centers[0], centers[1])
            let searchM = max(cellM * 3, 3000)
            for i in 0..<count {
                let q = Geo.bboxAround(centers[i], radius: searchM)
                var best = Double.infinity
                for (k, b) in boxes.enumerated() {
                    if b.east < q.west || b.west > q.east || b.north < q.south || b.south > q.north { continue }
                    best = min(best, Geo.distanceToPolyline(centers[i], lines[k].coords))
                }
                dist[i] = best == .infinity ? searchM * 2 : best
            }
        }

        var raw = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let fRain = min(1, rain[i] / 25)
            let fLow = min(1, max(0, (-rel[i] - 2) / 20))
            let fDrain = drainage && dist[i].isFinite ? max(0, 1 - dist[i] / 600) : 0
            let terrainW = drainage ? 0.3 : 0.45
            let drainW = drainage ? 0.25 : 0
            let risk = fRain * (0.45 + (drainage ? 0 : 0.1)) + fLow * terrainW + fDrain * drainW
            raw[i] = risk * min(1, rain[i] / 4)
        }
        // 3×3 mean so flat terrain doesn't produce a checkerboard.
        var cells: [FloodCell] = []
        let dw = (bb.east - bb.west) / Double(n)
        let dh = (bb.north - bb.south) / Double(n)
        for r in 0..<n {
            for c in 0..<n {
                var sum = 0.0
                var cnt = 0.0
                for dr in -1...1 {
                    for dc in -1...1 {
                        let rr = r + dr
                        let cc = c + dc
                        guard rr >= 0, cc >= 0, rr < n, cc < n else { continue }
                        sum += raw[rr * n + cc]
                        cnt += 1
                    }
                }
                let i = r * n + c
                let w = bb.west + Double(c) * dw
                let s = bb.south + Double(r) * dh
                cells.append(FloodCell(
                    ring: [[w, s], [w + dw, s], [w + dw, s + dh], [w, s + dh], [w, s]], center: centers[i],
                    risk: (sum / cnt * 1000).rounded() / 1000, rain: (rain[i] * 10).rounded() / 10,
                    elevation: elev[i].rounded(), relElevation: (rel[i] * 10).rounded() / 10,
                    drainageDistM: dist[i].isFinite ? dist[i].rounded() : nil
                ))
            }
        }
        return FloodResult(cells: cells, drainageAvailable: drainage, flowlineCount: lines.count, computedAt: .now, horizonHours: horizonHours)
    }

    /// The screened cell nearest a point.
    public static func cell(_ r: FloodResult?, at p: LngLat) -> FloodCell? {
        r?.cells.min { Geo.haversine($0.center, p) < Geo.haversine($1.center, p) }
    }
}

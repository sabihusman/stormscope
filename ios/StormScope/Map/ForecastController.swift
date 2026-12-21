import Foundation
import Observation
import StormScopeKit

/// The forecast blocks behind the map's rainfall, flood and nowcast overlays (port of the block reconciler in
/// src/state/DataController.tsx). Blocks are fixed tiles: every visible block gets a fresh grid (30 min) and the
/// products the overlay on needs, fetching only what is missing. Heavy work runs in detached tasks, as the web runs it
/// in a Web Worker.
@MainActor @Observable
final class ForecastController {
    struct Block {
        var id: BlockID
        var grid = Resource<HourlyGrid>()
        var rain: RainCells?
        var rainFrom: Date?
        var nowcast: NowcastResult?
        var nowcastFrom: Date?
        /// nil = not asked; [] = none (outside the US or none mapped).
        var flowlines: [Flowline]?
        var flowlinesLoading = false
        var flood: FloodResult?
        var floodFrom: Date?
        var lastSeen = Date()
    }

    static let gridRefresh: TimeInterval = 30 * 60
    static let maxBlocks = 30
    static let gridConcurrency = 4
    static let nhdConcurrency = 2

    private(set) var blocks: [String: Block] = [:]
    /// The blocks the map shows (nearest first); empty below forecast zoom.
    private(set) var visibleKeys: [String] = []
    /// Bumped whenever block data changes, so the map rebuilds its sources once per change.
    private(set) var version = 0
    /// The shared nowcast origin, renewed every 30 min so neighbouring blocks stay aligned.
    private(set) var nowcastT0: Date?
    /// The last error from a grid request (shown in the layer menu).
    private(set) var lastError: String?

    /// Below this zoom the blocks would be meaninglessly coarse; nothing is loaded.
    var belowForecastZoom = true

    private var inflight = Set<String>()
    private let gridSlots = Slots(limit: ForecastController.gridConcurrency)
    private let nhdSlots = Slots(limit: ForecastController.nhdConcurrency)
    private var quotaBackoffUntil = Date.distantPast

    // MARK: - View

    /// From the map's camera: which blocks intersect the view (padded 15 %), at the zoom's level.
    func updateView(bounds: BBox, zoom: Double, center: LngLat) {
        guard zoom >= Blocks.minBlockZoom else {
            belowForecastZoom = true
            if !visibleKeys.isEmpty {
                visibleKeys = []
                version += 1
            }
            return
        }
        belowForecastZoom = false
        let padX = (bounds.east - bounds.west) * 0.15
        let padY = (bounds.north - bounds.south) * 0.15
        let padded = BBox(west: bounds.west - padX, south: bounds.south - padY, east: bounds.east + padX, north: bounds.north + padY)
        let ids = Blocks.blocks(for: padded, level: Blocks.level(forZoom: zoom), center: center)
        for id in ids where blocks[id.key] == nil { blocks[id.key] = Block(id: id) }
        let keys = ids.map(\.key)
        // A different set of blocks on screen: the overlay's sources are rebuilt from the blocks already in hand.
        if keys != visibleKeys {
            visibleKeys = keys
            version += 1
        }
    }

    // MARK: - Reconcile

    struct Need: Equatable {
        var rain = false
        var nowcast = false
        var flood = false
        var horizon = 24
        /// The place's own block: always loaded with the rain overlay (the playback reaches its horizon at any zoom),
        /// and for the Now screen's flood screening.
        var placeBlock: BlockID?
        /// Flood-screen the place's block only (the Now screen's tile), whatever the map shows.
        var placeFlood = false
    }

    /// Make sure every wanted block has a fresh grid and the products the overlay needs. Idempotent.
    func reconcile(_ need: Need, now: Date = .now) async {
        var want = (need.rain || need.nowcast || need.flood) ? visibleKeys : []
        if let pb = need.placeBlock {
            if blocks[pb.key] == nil { blocks[pb.key] = Block(id: pb) }
            if !want.contains(pb.key) { want.append(pb.key) }
        }
        guard !want.isEmpty, now >= quotaBackoffUntil else { return }
        for k in want { blocks[k]?.lastSeen = now }
        evict(keeping: Set(want))
        if need.nowcast, nowcastT0 == nil || now.timeIntervalSince(nowcastT0!) > Self.gridRefresh {
            nowcastT0 = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 60) * 60)
        }
        await withTaskGroup(of: Void.self) { group in
            for k in want {
                let isPlace = k == need.placeBlock?.key
                let placeOnly = isPlace && !visibleKeys.contains(k)
                group.addTask { await self.ensure(k, need, placeOnly: placeOnly, isPlace: isPlace) }
            }
        }
    }

    private func ensure(_ key: String, _ need: Need, placeOnly: Bool, isPlace: Bool) async {
        await ensureGrid(key)
        guard let b = blocks[key], let grid = b.grid.data, let gridAt = b.grid.freshness?.fetchedAt else { return }
        // The place's block off screen serves the rain playback and the flood screening only.
        if need.rain, b.rainFrom.map({ $0 < gridAt }) ?? true { await deriveRain(key, grid, gridAt) }
        if need.nowcast, !placeOnly, let t0 = nowcastT0, b.nowcast?.t0 != t0 || (b.nowcastFrom.map { $0 < gridAt } ?? true) {
            await deriveNowcast(key, grid, t0, gridAt)
        }
        if need.flood || (need.placeFlood && isPlace) { await deriveFlood(key, grid, horizon: min(need.horizon, 48), gridAt: gridAt) }
    }

    private func ensureGrid(_ key: String) async {
        guard let b = blocks[key] else { return }
        if let t = b.grid.freshness?.fetchedAt, Date().timeIntervalSince(t) < Self.gridRefresh { return }
        let tag = "\(key):grid"
        guard !inflight.contains(tag) else { return }
        inflight.insert(tag)
        defer { inflight.remove(tag) }
        blocks[key]?.grid.startLoading()
        await gridSlots.acquire()
        defer { gridSlots.release() }
        do {
            let g = try await OpenMeteo.hourlyGrid(Blocks.gridSpec(b.id))
            blocks[key]?.grid.succeed(g, freshness: Freshness(fetchedAt: .now, dataTime: g.times.first, source: OpenMeteo.source, sourceURL: OpenMeteo.sourceURL))
            lastError = nil
        } catch {
            if let t = limitTier(error), t != .minute { quotaBackoffUntil = Date().addingTimeInterval(600) }
            blocks[key]?.grid.fail(describeError(error))
            lastError = describeError(error)
        }
    }

    private func deriveRain(_ key: String, _ grid: HourlyGrid, _ gridAt: Date) async {
        let tag = "\(key):rain"
        guard !inflight.contains(tag) else { return }
        inflight.insert(tag)
        defer { inflight.remove(tag) }
        let cells = await Task.detached(priority: .userInitiated) { Rainfall.cells(grid) }.value
        blocks[key]?.rain = cells
        blocks[key]?.rainFrom = gridAt
        version += 1
    }

    private func deriveNowcast(_ key: String, _ grid: HourlyGrid, _ t0: Date, _ gridAt: Date) async {
        let tag = "\(key):nowcast"
        guard !inflight.contains(tag) else { return }
        inflight.insert(tag)
        defer { inflight.remove(tag) }
        let nc = await Task.detached(priority: .userInitiated) { Nowcast.compute(grid, t0: t0) }.value
        blocks[key]?.nowcast = nc
        blocks[key]?.nowcastFrom = gridAt
        version += 1
    }

    /// While the drainage loads (a live NHD query takes 10–30 s), a quick rain-only pass (model elevation, no
    /// terrain, no drainage) shows the level at once, marked preliminary; the full pass replaces it.
    private func deriveFlood(_ key: String, _ grid: HourlyGrid, horizon: Int, gridAt: Date) async {
        guard let b = blocks[key] else { return }
        let fresh = b.flood.map { $0.horizonHours == horizon && !$0.preliminary } ?? false
        if fresh, b.floodFrom.map({ $0 >= gridAt }) ?? false { return }
        let tag = "\(key):flood"
        guard !inflight.contains(tag) else { return }
        inflight.insert(tag)
        defer { inflight.remove(tag) }
        let n = FloodModel.cellsPerSide(b.id.level)
        let z = FloodModel.terrainZoom(b.id.level)
        async let lines = ensureFlowlines(key)
        if blocks[key]?.flowlines == nil {
            var quick = await Task.detached(priority: .userInitiated) {
                await FloodModel.compute(grid, flowlines: nil, horizonHours: horizon, n: n) { _ in nil }
            }.value
            quick.preliminary = true
            if blocks[key]?.flowlinesLoading == true {
                blocks[key]?.flood = quick
                blocks[key]?.floodFrom = gridAt
                version += 1
            }
        }
        let fl = await lines
        let full = await Task.detached(priority: .userInitiated) {
            await FloodModel.compute(grid, flowlines: fl, horizonHours: horizon, n: n) { await Terrain.shared.elevation($0, z: z) }
        }.value
        blocks[key]?.flood = full
        blocks[key]?.floodFrom = gridAt
        version += 1
    }

    /// NHD streams for a block: saved on the device for 30 days; none outside the US.
    private func ensureFlowlines(_ key: String) async -> [Flowline] {
        guard let b = blocks[key] else { return [] }
        if let l = b.flowlines { return l }
        guard Self.likelyUS(Blocks.center(b.id)) else {
            blocks[key]?.flowlines = []
            return []
        }
        if let saved = DrainageStore.load(key) {
            blocks[key]?.flowlines = saved
            return saved
        }
        blocks[key]?.flowlinesLoading = true
        defer { blocks[key]?.flowlinesLoading = false }
        await nhdSlots.acquire()
        defer { nhdSlots.release() }
        do {
            let r = try await NHD.flowlines(b.bbox)
            DrainageStore.save(key, r.lines)
            blocks[key]?.flowlines = r.lines
            return r.lines
        } catch {
            // Scored without drainage this time; asked again on the next pass.
            return []
        }
    }

    private func evict(keeping want: Set<String>) {
        guard blocks.count > Self.maxBlocks else { return }
        let hidden = blocks.values.filter { !want.contains($0.id.key) }.sorted { $0.lastSeen < $1.lastSeen }
        for b in hidden.prefix(blocks.count - Self.maxBlocks) { blocks[b.id.key] = nil }
    }

    /// Rough continental-US envelope (plus AK, HI), used to skip NHD calls elsewhere.
    static func likelyUS(_ p: LngLat) -> Bool {
        [BBox(west: -125, south: 24, east: -66, north: 50), BBox(west: -170, south: 51, east: -129, north: 72),
         BBox(west: -161, south: 18, east: -154, north: 23)].contains { Geo.inBBox(p, $0) }
    }

    // MARK: - Reading

    var visibleBlocks: [Block] { visibleKeys.compactMap { blocks[$0] } }

    func block(_ id: BlockID) -> Block? { blocks[id.key] }

    /// The newest grid time among the visible blocks (for "updated X ago").
    var newestGridFetch: Date? { visibleBlocks.compactMap(\.grid.freshness?.fetchedAt).max() }

    var loadingCount: Int { visibleBlocks.filter { $0.grid.state == .loading }.count }
}

private extension ForecastController.Block {
    var bbox: BBox { Blocks.bbox(id) }
}

/// A tiny async semaphore for the request gates (at most `limit` requests in flight; the rest wait their turn).
@MainActor
final class Slots {
    let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire() async {
        if running < limit {
            running += 1
            return
        }
        // The slot is handed over by `release`, so `running` stays as it is.
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}

/// Drainage (NHD flowlines) per block, kept in Caches for 30 days so later loads skip the slow query.
enum DrainageStore {
    static let maxAge: TimeInterval = 30 * 24 * 3600

    private struct Row: Codable {
        var at: Date
        var lines: [Flowline]
    }

    private static func url(_ key: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("drainage", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(key.replacingOccurrences(of: "/", with: "_") + ".json")
    }

    static func load(_ key: String) -> [Flowline]? {
        guard let d = try? Data(contentsOf: url(key)), let row = try? JSONDecoder().decode(Row.self, from: d),
              Date().timeIntervalSince(row.at) < maxAge else { return nil }
        return row.lines
    }

    static func save(_ key: String, _ lines: [Flowline]) {
        if let d = try? JSONEncoder().encode(Row(at: .now, lines: lines)) { try? d.write(to: url(key), options: .atomic) }
    }
}

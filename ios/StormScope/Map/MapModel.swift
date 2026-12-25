import Foundation
import Observation
import StormScopeKit

/// The Map tab's state: background imagery, the forecast overlay, point layers, the one playback clock, the tapped
/// point or feature, and camera requests.
@MainActor @Observable
final class MapModel {
    enum Background: String, CaseIterable, Identifiable {
        case radar, satellite, none
        var id: String { rawValue }
        var title: String { ["radar": "Radar", "satellite": "Satellite", "none": "Off"][rawValue]! }
        /// What it shows, in a line.
        var summary: String {
            switch self {
            case .radar: "Where rain or snow is falling right now."
            case .satellite: "Clouds seen from space. The newest picture is 20 to 50 minutes old."
            case .none: "No live picture. The map shows only what you turn on below."
            }
        }
    }

    /// One forecast overlay at a time, as on the web.
    enum Overlay: String, CaseIterable, Identifiable {
        case none, rainfall, flood, nowcast
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "Off"
            case .rainfall: "Rain total"
            case .flood: "Flood risk"
            case .nowcast: "Next 6 hours"
            }
        }
        /// What it shows, in a line (`hours` is the horizon picked for rain and flood).
        func summary(hours: Int) -> String? {
            switch self {
            case .none: nil
            case .rainfall: "How much rain adds up over the next \(hours) h"
            case .flood: "Where heavy rain could pool or flood over the next \(min(hours, 48)) h"
            case .nowcast: "Cloud, rain and wind on the move, every 10 minutes"
            }
        }
    }

    enum PointLayer: String, CaseIterable, Identifiable {
        case rivers, station, monitors, airDiscs
        var id: String { rawValue }
        var title: String {
            switch self {
            case .rivers: "River gauges"
            case .station: "Weather station"
            case .monitors: "Air quality monitors"
            case .airDiscs: "Air quality discs"
            }
        }
    }

    // Layer choices are kept between launches, like the web app's (units and layers survive "Forget my location").
    var background: Background = Background(rawValue: UserDefaults.standard.string(forKey: Keys.background) ?? "") ?? .radar {
        didSet {
            UserDefaults.standard.set(background.rawValue, forKey: Keys.background)
            if background != oldValue { backgroundChanged() }
        }
    }
    var satProduct: GIBS.Product = GIBS.Product(rawValue: UserDefaults.standard.string(forKey: Keys.satProduct) ?? "") ?? .geocolor {
        didSet {
            UserDefaults.standard.set(satProduct.rawValue, forKey: Keys.satProduct)
            if satProduct != oldValue { satLayerKey = nil; Task { await loadSatellite() } }
        }
    }
    /// Shaded relief + tilted camera (MapLibre Native has no 3D terrain mesh).
    var terrain = UserDefaults.standard.bool(forKey: Keys.terrain) {
        didSet { UserDefaults.standard.set(terrain, forKey: Keys.terrain) }
    }
    var overlay: Overlay = Overlay(rawValue: UserDefaults.standard.string(forKey: Keys.overlay) ?? "") ?? .none {
        didSet {
            UserDefaults.standard.set(overlay.rawValue, forKey: Keys.overlay)
            if overlay != oldValue {
                playing = false
                playTime = nil
                if case .cell = selection?.kind { clearSelection() }
            }
        }
    }
    /// How far ahead the rain overlay plays (and the flood screening's horizon).
    var rainHorizon: Int = {
        let v = UserDefaults.standard.integer(forKey: Keys.horizon)
        return [6, 12, 24, 48].contains(v) ? v : 24
    }() {
        didSet { UserDefaults.standard.set(rainHorizon, forKey: Keys.horizon) }
    }
    var points: Set<PointLayer> = Set((UserDefaults.standard.stringArray(forKey: Keys.points) ?? []).compactMap(PointLayer.init(rawValue:))) {
        didSet { UserDefaults.standard.set(points.map(\.rawValue), forKey: Keys.points) }
    }
    /// The pollutant the measured-air-quality discs show.
    var aqPollutant: String = UserDefaults.standard.string(forKey: Keys.pollutant) ?? "PM2.5" {
        didSet { UserDefaults.standard.set(aqPollutant, forKey: Keys.pollutant) }
    }
    private enum Keys {
        static let background = "stormscope.map.background"
        static let satProduct = "stormscope.map.satProduct"
        static let terrain = "stormscope.map.terrain"
        static let overlay = "stormscope.map.overlay"
        static let horizon = "stormscope.map.rainHorizon"
        static let points = "stormscope.map.points"
        static let pollutant = "stormscope.map.aqPollutant"
    }

    var radar = Resource<RadarData>()
    var satellite = Resource<SatFrames>()
    let forecast = ForecastController()
    let pointData = PointsController()

    /// nil = live (newest observed frame); otherwise the time the clock shows.
    var playTime: Date?
    var playing = false { didSet { playing ? startPlaying() : stopPlaying() } }
    /// Phone: the pill expanded into the full bar.
    var barExpanded = false
    var reduceMotion = false
    /// Ticks every 30 s so "now", the hour grid and "X ago" stay true.
    var clock = Date()

    /// What a tap selected: a point (conditions there), a gauge, a monitor, the station, or a forecast cell.
    struct Selection: Equatable {
        enum Kind: Equatable {
            case point
            case gauge(String)
            case monitor(String)
            case station
            case cell(title: String, lines: [String], source: String)
        }
        var at: LngLat
        var kind: Kind
    }
    var selection: Selection?
    var detailsOpen = false
    var pointForecast = Resource<PlaceForecast>()

    struct CameraRequest: Equatable {
        var center: LngLat
        var zoom: Double
        var nonce: Int
    }
    private(set) var camera: CameraRequest?

    struct BoundsRequest: Equatable {
        var bounds: BBox
        var nonce: Int
    }
    /// Fit a box into view (a new trip route).
    private(set) var fit: BoundsRequest?

    func fit(_ b: BBox) {
        fit = BoundsRequest(bounds: b, nonce: (fit?.nonce ?? 0) + 1)
    }

    /// The trip route version last fitted into view: a route that lands while the Map tab is hidden is fitted when
    /// the map appears.
    var fittedRoute = 0
    /// The map's current centre, provided by the map view (for "pick a point on the map").
    var centerProvider: (() -> LngLat?)?
    /// Longitude the satellite side (GOES East/West) was chosen for.
    var focusLng: Double = -93.6
    /// The map's zoom (for "zoom in to see the forecast").
    var zoom: Double = 3

    private var satLayerKey: String?
    private var playTask: Task<Void, Never>?
    private var pointTask: Task<Void, Never>?
    private var pointCache: [String: PlaceForecast] = [:]

    // MARK: - Camera

    func fly(to p: LngLat, zoom: Double) {
        camera = CameraRequest(center: p, zoom: zoom, nonce: (camera?.nonce ?? 0) + 1)
    }

    // MARK: - The clock

    /// The current hour's start: rain frames step hourly from it.
    var hourStart: Date { Date(timeIntervalSince1970: floor(clock.timeIntervalSince1970 / 3600) * 3600) }

    private var rainReady: Bool { forecast.visibleBlocks.contains { $0.rain != nil } || forecast.blocks.values.contains { $0.rain != nil } }
    private var nowcastReady: Bool { forecast.visibleBlocks.contains { $0.nowcast != nil } }

    /// The time axis: every imagery frame plus every forecast frame of the overlay on, sorted.
    var ticks: [Date] {
        var t = Set<Date>()
        switch background {
        case .radar: radar.data?.frames.forEach { t.insert($0.time) }
        case .satellite: satellite.data?.times.forEach { t.insert($0) }
        case .none: break
        }
        if overlay == .rainfall, rainReady {
            for i in 0...rainHorizon { t.insert(hourStart.addingTimeInterval(Double(i) * 3600)) }
        }
        if overlay == .nowcast, nowcastReady, let t0 = forecast.nowcastT0 {
            for k in 0..<Nowcast.frameCount { t.insert(t0.addingTimeInterval(Double(k * Nowcast.frameMinutes * 60))) }
        }
        return t.sorted()
    }

    var animates: Bool { background != .none || overlay == .rainfall || overlay == .nowcast }

    var radarIndex: Int? { radar.data.flatMap { Playback.radarFrame($0, clock: playTime) } }
    var satIndex: Int? { satellite.data.flatMap { Playback.satFrame($0, clock: playTime) } }

    /// The rain overlay's hour (its accumulation "by" this hour): the clock's hour, 0…horizon ahead; live = this hour.
    var rainHour: Int {
        let start = hourStart
        guard let t = playTime else { return hourKey(start) }
        let ahead = Int((t.timeIntervalSince(start) / 3600).rounded())
        return hourKey(start) + max(0, min(rainHorizon, ahead))
    }

    /// The nowcast frame for the clock; live = the first.
    var nowcastFrame: Int {
        guard let t = playTime, let t0 = forecast.nowcastT0 else { return 0 }
        let k = Int((t.timeIntervalSince(t0) / Double(Nowcast.frameMinutes * 60)).rounded())
        return max(0, min(Nowcast.frameCount - 1, k))
    }

    /// The time the screen shows: the clock when scrubbed, else the imagery's newest frame, else now.
    var shownTime: Date? {
        if let playTime { return playTime }
        switch background {
        case .radar: return radarIndex.flatMap { radar.data?.frames[$0].time } ?? clock
        case .satellite: return satIndex.flatMap { satellite.data?.times[$0] } ?? clock
        case .none: return animates ? clock : nil
        }
    }

    /// Refresh loop while the map is on screen: radar every 5 min, satellite every 10 min, the clock every 30 s.
    func runRefreshLoop() async {
        while !Task.isCancelled {
            clock = .now
            if background == .radar, needsRefresh(radar, every: 300) { await loadRadar() }
            if background == .satellite, needsRefresh(satellite, every: 600) || satLayerKey != wantedSatLayer.id { await loadSatellite() }
            try? await Task.sleep(for: .seconds(30))
        }
    }

    private func needsRefresh<T>(_ r: Resource<T>, every s: TimeInterval) -> Bool {
        guard r.state != .loading else { return false }
        guard let t = r.freshness?.fetchedAt else { return true }
        return Date().timeIntervalSince(t) > s
    }

    func loadRadar() async {
        radar.startLoading()
        do {
            let r = try await RainViewer.frames()
            radar.succeed(r, freshness: Freshness(fetchedAt: .now, dataTime: r.frames.last { $0.kind == .past }?.time, source: RainViewer.source, sourceURL: RainViewer.sourceURL))
        } catch {
            radar.fail(describeError(error))
        }
    }

    private var wantedSatLayer: SatLayer { GIBS.layer(GIBS.satellite(for: focusLng), satProduct) }

    func loadSatellite() async {
        let layer = wantedSatLayer
        satellite.startLoading()
        do {
            let s = try await GIBS.frames(layer)
            guard layer == wantedSatLayer else { return }
            satLayerKey = layer.id
            satellite.succeed(s, freshness: Freshness(fetchedAt: .now, dataTime: s.times.last, source: GIBS.source, sourceURL: GIBS.sourceURL))
        } catch {
            satellite.fail(describeError(error))
        }
    }

    private func backgroundChanged() {
        playing = false
        playTime = nil
        Task {
            if background == .radar, radar.data == nil { await loadRadar() }
            if background == .satellite, satellite.data == nil || satLayerKey != wantedSatLayer.id { await loadSatellite() }
        }
    }

    // MARK: - Forecast blocks

    /// What the forecast overlay on needs from the blocks.
    func forecastNeed(place: Place?) -> ForecastController.Need {
        var n = ForecastController.Need()
        n.rain = overlay == .rainfall
        n.nowcast = overlay == .nowcast
        n.flood = overlay == .flood
        n.horizon = rainHorizon
        if overlay == .rainfall, let p = place { n.placeBlock = Blocks.block(at: p.lngLat, level: .fine) }
        return n
    }

    // MARK: - Playback

    func scrub(to index: Int) {
        let t = ticks
        guard t.indices.contains(index) else { return }
        playing = false
        playTime = t[index]
    }

    /// Back to live: the newest observed frame.
    func goLive() {
        playing = false
        playTime = nil
    }

    /// Open the map on the rain overlay, playing (the Now screen's "play on map").
    func playRain(hours: Int) {
        overlay = .rainfall
        rainHorizon = hours
        playTime = nil
        playing = true
    }

    private func startPlaying() {
        playTask?.cancel()
        playTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(for: .seconds(Playback.step * (self.reduceMotion ? 2 : 1)))
                guard !Task.isCancelled, self.playing else { return }
                let t = self.ticks
                guard t.count >= 2 else { continue }
                self.playTime = Playback.next(t, after: self.playTime ?? t.last!)
            }
        }
    }

    private func stopPlaying() {
        playTask?.cancel()
        playTask = nil
    }

    // MARK: - Taps

    /// A tap on empty map: a chip with the conditions there (one cached Open-Meteo location). A tap with a chip open closes it.
    func tapPoint(_ p: LngLat) {
        if selection != nil {
            clearSelection()
            return
        }
        select(p)
    }

    /// A tap on a feature (gauge, monitor, station, forecast cell).
    func selectFeature(_ s: Selection) {
        pointTask?.cancel()
        pointForecast = Resource()
        selection = s
        if case .gauge(let id) = s.kind { Task { await pointData.loadDetail(id) } }
    }

    func select(_ p: LngLat) {
        selection = Selection(at: p, kind: .point)
        pointTask?.cancel()
        let key = String(format: "%.3f,%.3f", p.lat, p.lng)
        if let hit = pointCache[key] {
            pointForecast = Resource()
            pointForecast.succeed(hit, freshness: Freshness(fetchedAt: .now, source: OpenMeteo.source, sourceURL: OpenMeteo.sourceURL))
            return
        }
        pointForecast = Resource()
        pointForecast.startLoading()
        pointTask = Task {
            do {
                let f = try await OpenMeteo.placeForecast(p)
                guard !Task.isCancelled, selection?.at == p else { return }
                pointCache[key] = f
                pointForecast.succeed(f, freshness: Freshness(fetchedAt: .now, source: OpenMeteo.source, sourceURL: OpenMeteo.sourceURL))
            } catch {
                guard !Task.isCancelled, selection?.at == p else { return }
                pointForecast.fail(describeError(error))
            }
        }
    }

    func clearSelection() {
        pointTask?.cancel()
        selection = nil
        detailsOpen = false
        pointForecast = Resource()
    }
}

/// River gauges and air monitors around the place (port of the rivers "summary" tier and the monitors in
/// src/state/DataController.tsx): gauges every 15 min, monitors every 10 min, only while a layer or tile wants them.
@MainActor @Observable
final class PointsController {
    var gauges = Resource<[RiverGauge]>()
    var monitors = Resource<[Monitors.Site]>()
    /// Gauges with their flood stages (one detail request when a gauge is opened).
    private(set) var detailed: [String: RiverGauge] = [:]
    private var gaugesFor: LngLat?
    private var monitorsFor: LngLat?

    func gauge(_ id: String) -> RiverGauge? { detailed[id] ?? gauges.data?.first { $0.id == id } }

    /// The gauge list with any opened gauge's details (its flood stages can change its risk), so the dot and the chip agree.
    var gaugeList: [RiverGauge] { (gauges.data ?? []).map { detailed[$0.id] ?? $0 } }

    func site(_ id: String) -> Monitors.Site? { monitors.data?.first { $0.id == id } }

    func loadGauges(near p: LngLat, force: Bool = false) async {
        if !force, gaugesFor == p, let t = gauges.freshness?.fetchedAt, Date().timeIntervalSince(t) < 900 { return }
        if gaugesFor != p {
            gauges = Resource()
            detailed = [:]
        }
        gaugesFor = p
        gauges.startLoading()
        do {
            let g = try await NWPS.gauges(near: p)
            guard gaugesFor == p else { return }
            gauges.succeed(g, freshness: Freshness(fetchedAt: .now, source: NWPS.source, sourceURL: NWPS.sourceURL))
        } catch {
            guard gaugesFor == p else { return }
            gauges.fail(describeError(error))
        }
    }

    /// The Rivers page's list: NOAA's points with their flood stages and USGS readings, plus USGS-only sites.
    var full = Resource<Rivers.FullList>()
    private var fullFor: LngLat?

    /// Loads the full list (every 15 min at most). `saved` is shown, marked stale, while it loads; `save` keeps the result.
    func loadFull(near p: LngLat, saved: OfflineStore.Saved<Rivers.FullList>?, save: (Rivers.FullList, Freshness) -> Void, force: Bool = false) async {
        if !force, fullFor == p, let t = full.freshness?.fetchedAt, !full.stale, Date().timeIntervalSince(t) < 900 { return }
        if fullFor != p {
            full = Resource()
            if let saved { full.restore(saved.data, freshness: saved.freshness) }
        }
        fullFor = p
        full.startLoading()
        do {
            let list = try await Rivers.full(near: p)
            guard fullFor == p else { return }
            let fr = Freshness(fetchedAt: .now, source: list.source, sourceURL: NWPS.sourceURL)
            full.succeed(list, freshness: fr)
            save(list, fr)
        } catch {
            guard fullFor == p else { return }
            full.fail(describeError(error))
        }
    }

    func loadDetail(_ id: String) async {
        guard detailed[id] == nil, let g = gauges.data?.first(where: { $0.id == id }) else { return }
        if let d = try? await NWPS.withDetail(g) { detailed[id] = d }
    }

    func loadMonitors(near p: LngLat, force: Bool = false) async {
        if !force, monitorsFor == p, let t = monitors.freshness?.fetchedAt, Date().timeIntervalSince(t) < 600 { return }
        if monitorsFor != p { monitors = Resource() }
        monitorsFor = p
        monitors.startLoading()
        do {
            let s = try await Monitors.sites(in: Geo.bboxAround(p, radius: 60_000))
            guard monitorsFor == p else { return }
            monitors.succeed(s, freshness: Freshness(fetchedAt: .now, source: Monitors.credit, sourceURL: Monitors.sourceURL))
        } catch {
            guard monitorsFor == p else { return }
            monitors.fail(error.localizedDescription == "Monitor service not configured" ? "Monitor service not configured" : describeError(error))
        }
    }
}

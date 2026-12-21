import Foundation
import Observation
import StormScopeKit

/// The Map tab's state: imagery layers, the one playback clock, the tapped point and camera requests.
@MainActor @Observable
final class MapModel {
    enum Background: String, CaseIterable, Identifiable {
        case radar, satellite, none
        var id: String { rawValue }
        var title: String { ["radar": "Radar", "satellite": "Satellite", "none": "None"][rawValue]! }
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
    private enum Keys {
        static let background = "stormscope.map.background"
        static let satProduct = "stormscope.map.satProduct"
        static let terrain = "stormscope.map.terrain"
    }

    var radar = Resource<RadarData>()
    var satellite = Resource<SatFrames>()

    /// nil = live (newest observed frame); otherwise the time the clock shows.
    var playTime: Date?
    var playing = false { didSet { playing ? startPlaying() : stopPlaying() } }
    /// Phone: the pill expanded into the full bar.
    var barExpanded = false
    var reduceMotion = false

    /// The tapped point (its chip), and whether its details sheet is open.
    var selection: LngLat?
    var detailsOpen = false
    var pointForecast = Resource<PlaceForecast>()

    struct CameraRequest: Equatable {
        var center: LngLat
        var zoom: Double
        var nonce: Int
    }
    private(set) var camera: CameraRequest?
    /// The map's current centre, provided by the map view (for "pick a point on the map").
    var centerProvider: (() -> LngLat?)?
    /// Longitude the satellite side (GOES East/West) was chosen for.
    var focusLng: Double = -93.6

    private var satLayerKey: String?
    private var playTask: Task<Void, Never>?
    private var pointTask: Task<Void, Never>?
    private var pointCache: [String: PlaceForecast] = [:]

    // MARK: - Camera

    func fly(to p: LngLat, zoom: Double) {
        camera = CameraRequest(center: p, zoom: zoom, nonce: (camera?.nonce ?? 0) + 1)
    }

    // MARK: - Imagery

    /// The time axis: every frame of the imagery that is on.
    var ticks: [Date] {
        switch background {
        case .radar: radar.data?.frames.map(\.time) ?? []
        case .satellite: satellite.data?.times ?? []
        case .none: []
        }
    }

    var radarIndex: Int? { radar.data.flatMap { Playback.radarFrame($0, clock: playTime) } }
    var satIndex: Int? { satellite.data.flatMap { Playback.satFrame($0, clock: playTime) } }

    /// The time of the frame on screen.
    var shownTime: Date? {
        switch background {
        case .radar: radarIndex.flatMap { radar.data?.frames[$0].time }
        case .satellite: satIndex.flatMap { satellite.data?.times[$0] }
        case .none: nil
        }
    }

    /// Refresh loop while the map is on screen: radar every 5 min, satellite every 10 min.
    func runRefreshLoop() async {
        while !Task.isCancelled {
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

    // MARK: - Tapped point

    /// A tap on the map: a chip with the conditions there (one cached Open-Meteo location). A second tap closes it.
    func tap(_ p: LngLat) {
        if selection != nil {
            clearSelection()
            return
        }
        select(p)
    }

    func select(_ p: LngLat) {
        selection = p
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
                guard !Task.isCancelled, selection == p else { return }
                pointCache[key] = f
                pointForecast.succeed(f, freshness: Freshness(fetchedAt: .now, source: OpenMeteo.source, sourceURL: OpenMeteo.sourceURL))
            } catch {
                guard !Task.isCancelled, selection == p else { return }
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

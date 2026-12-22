@preconcurrency import MapLibre
import StormScopeKit
import UIKit

/// The forecast overlays (rain ahead, flood risk, the nowcast with wind) and the point layers (river gauges, air
/// monitors and their measured-air-quality discs, the station) on the map. Ports of src/map/RainfallLayer.tsx,
/// FloodLayer.tsx, NowcastLayer.tsx, RiversLayer.tsx, MonitorSitesLayer.tsx, AqCirclesLayer.tsx and StationLayer.tsx.
///
/// Every frame's value is an attribute of the feature ("a<hour>" for rain, "c<k>"/"r<k>"/"d<k>" for the nowcast), so
/// playback only switches which attribute the style reads: no source is rebuilt per frame.
@MainActor
final class MapOverlays {
    nonisolated static let rainLayer = "ov-rain"
    nonisolated static let floodLayer = "ov-flood"
    nonisolated static let flowLayer = "ov-flowlines"
    nonisolated static let cloudLayer = "ov-nowcast-cloud"
    nonisolated static let nowRainLayer = "ov-nowcast-rain"
    nonisolated static let windLayer = "ov-nowcast-wind"
    nonisolated static let gaugeLayer = "pt-gauges"
    nonisolated static let monitorLayer = "pt-monitors"
    nonisolated static let stationLayer = "pt-station"
    nonisolated static let discLayer = "pt-air-discs"

    /// Layers a tap can pick, most specific first.
    static let pointLayers: Set<String> = [gaugeLayer, monitorLayer, stationLayer]
    static let cellLayers: Set<String> = [rainLayer, floodLayer, nowRainLayer]

    private let style: MLNStyle
    private let overlayAnchor: MLNStyleLayer
    private let discAnchor: MLNStyleLayer
    private let pointAnchor: MLNStyleLayer

    private var builtOverlay: MapModel.Overlay = .none
    private var builtVersion = -1
    private var builtHourBase = 0
    private var buildTask: Task<Void, Never>?
    private var frameKey = ""
    /// The frame last asked for, applied again when a rebuilt overlay is installed.
    private var lastRainHour = 0
    private var lastNowcastFrame = 0

    init(style: MLNStyle, overlayAnchor: MLNStyleLayer, discAnchor: MLNStyleLayer, pointAnchor: MLNStyleLayer) {
        self.style = style
        self.overlayAnchor = overlayAnchor
        self.discAnchor = discAnchor
        self.pointAnchor = pointAnchor
        style.setImage(Self.windArrow(), forName: "wind-arrow")
    }

    // MARK: - Forecast overlays

    /// Rebuild the overlay's sources when its data changed; otherwise just point the style at the frame's attribute.
    func syncForecast(_ overlay: MapModel.Overlay, version: Int, forecast: ForecastController, rainHour: Int, nowcastFrame: Int) {
        let hourBase = Int(floor(Date().timeIntervalSince1970 / 3600))
        if overlay != builtOverlay || version != builtVersion || (overlay == .rainfall && hourBase != builtHourBase) {
            builtOverlay = overlay
            builtVersion = version
            builtHourBase = hourBase
            frameKey = ""
            rebuild(overlay, forecast: forecast, hourBase: hourBase)
        }
        lastRainHour = rainHour
        lastNowcastFrame = nowcastFrame
        applyFrame(overlay, rainHour: rainHour, nowcastFrame: nowcastFrame)
    }

    private func applyFrame(_ overlay: MapModel.Overlay, rainHour: Int, nowcastFrame: Int) {
        let key = "\(overlay.rawValue)/\(rainHour)/\(nowcastFrame)"
        guard key != frameKey else { return }
        switch overlay {
        case .rainfall:
            guard let l = style.layer(withIdentifier: Self.rainLayer) as? MLNFillStyleLayer else { return }
            l.fillColor = Self.step("a\(rainHour)", Ramps.rain)
        case .nowcast:
            guard let c = style.layer(withIdentifier: Self.cloudLayer) as? MLNFillStyleLayer,
                  let r = style.layer(withIdentifier: Self.nowRainLayer) as? MLNFillStyleLayer,
                  let w = style.layer(withIdentifier: Self.windLayer) as? MLNSymbolStyleLayer else { return }
            c.fillColor = Self.step("c\(nowcastFrame)", Ramps.cloud)
            r.fillColor = Self.step("r\(nowcastFrame)", Ramps.rain)
            w.iconRotation = NSExpression(forKeyPath: "d\(nowcastFrame)")
            w.iconScale = NSExpression(forMLNStepping: NSExpression(forKeyPath: "s\(nowcastFrame)"),
                                       from: NSExpression(forConstantValue: 0.45),
                                       stops: NSExpression(forConstantValue: [2: 0.6, 6: 0.75, 11: 0.9]))
        default:
            return
        }
        frameKey = key
    }

    private func removeOverlayLayers() {
        let ids = [Self.rainLayer, Self.floodLayer, Self.flowLayer, Self.cloudLayer, Self.nowRainLayer, Self.windLayer]
        for id in ids { if let l = style.layer(withIdentifier: id) { style.removeLayer(l) } }
        for id in ids { if let s = style.source(withIdentifier: id) { style.removeSource(s) } }
    }

    private func rebuild(_ overlay: MapModel.Overlay, forecast: ForecastController, hourBase: Int) {
        buildTask?.cancel()
        let blocks = forecast.visibleBlocks
        guard overlay != .none, !blocks.isEmpty else {
            removeOverlayLayers()
            return
        }
        // Shapes are built off the main thread (a nowcast view is ~10k cells × 74 values), then swapped in.
        buildTask = Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) { Self.build(overlay, blocks: blocks, hourBase: hourBase) }.value
            guard let self, !Task.isCancelled, self.builtOverlay == overlay else { return }
            self.install(overlay, built)
        }
    }

    /// Off-main shape building; the result crosses back as an unchecked box (MapLibre shapes are not Sendable).
    final class Built: @unchecked Sendable {
        var shapes: [String: MLNShape] = [:]
    }

    nonisolated private static func build(_ overlay: MapModel.Overlay, blocks: [ForecastController.Block], hourBase: Int) -> Built {
        let out = Built()
        switch overlay {
        case .rainfall:
            var features: [MLNPolygonFeature] = []
            for b in blocks {
                guard let rc = b.rain else { continue }
                for cell in rc.cells {
                    var attrs: [String: Any] = [:]
                    let last = cell.accumulated[rc.lastHour] ?? 0
                    for h in hourBase...(hourBase + 48) {
                        // Before the block's first hour nothing has fallen yet; after its last, the total stays.
                        let acc: Double
                        if h < rc.firstHour { acc = 0 } else if h > rc.lastHour { acc = last } else { acc = cell.accumulated[h] ?? 0 }
                        attrs["a\(h)"] = acc
                        attrs["r\(h)"] = cell.rate[h] ?? 0
                    }
                    features.append(polygon(cell.ring, attrs))
                }
            }
            out.shapes[rainLayer] = MLNShapeCollectionFeature(shapes: features)
        case .flood:
            var cells: [MLNPolygonFeature] = []
            var lines: [MLNPolylineFeature] = []
            for b in blocks {
                guard let f = b.flood else { continue }
                for c in f.cells where c.risk >= FloodModel.stops[0].value {
                    cells.append(polygon(c.ring, [
                        "risk": c.risk, "rain": c.rain, "elev": c.elevation, "rel": c.relElevation,
                        "drain": c.drainageDistM ?? -1, "horizon": f.horizonHours, "prelim": f.preliminary ? 1 : 0,
                    ]))
                }
                for l in b.flowlines ?? [] {
                    var coords = l.coords.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) }
                    lines.append(MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count)))
                }
            }
            out.shapes[floodLayer] = MLNShapeCollectionFeature(shapes: cells)
            out.shapes[flowLayer] = MLNShapeCollectionFeature(shapes: lines)
        case .nowcast:
            var cells: [MLNPolygonFeature] = []
            var arrows: [MLNPointFeature] = []
            for b in blocks {
                guard let nc = b.nowcast else { continue }
                let n = nc.n
                let dw = (nc.bbox.east - nc.bbox.west) / Double(n - 1)
                let dh = (nc.bbox.north - nc.bbox.south) / Double(n - 1)
                for (i, p) in nc.points.enumerated() {
                    var attrs: [String: Any] = [:]
                    for (k, f) in nc.frames.enumerated() {
                        attrs["c\(k)"] = (f.cloud[i] * 10).rounded() / 10
                        attrs["r\(k)"] = (f.rain[i] * 100).rounded() / 100
                    }
                    let w = p.lng - dw / 2
                    let s = p.lat - dh / 2
                    cells.append(polygon([[w, s], [w + dw, s], [w + dw, s + dh], [w, s + dh], [w, s]], attrs))
                    // Wind arrows on a coarse lattice: every 4th point.
                    let r = i / n
                    let c = i % n
                    if r % 4 == 2, c % 4 == 2 {
                        var a: [String: Any] = [:]
                        for (k, f) in nc.frames.enumerated() {
                            // The direction the wind blows towards, clockwise from north.
                            a["d\(k)"] = (atan2(f.u[i], f.v[i]) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360).rounded()
                            a["s\(k)"] = (hypot(f.u[i], f.v[i]) * 10).rounded() / 10
                        }
                        let pt = MLNPointFeature()
                        pt.coordinate = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng)
                        pt.attributes = a
                        arrows.append(pt)
                    }
                }
            }
            out.shapes[nowRainLayer] = MLNShapeCollectionFeature(shapes: cells)
            out.shapes[windLayer] = MLNShapeCollectionFeature(shapes: arrows)
        case .none:
            break
        }
        return out
    }

    nonisolated private static func polygon(_ ring: Ring, _ attrs: [String: Any]) -> MLNPolygonFeature {
        var coords = ring.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) }
        let f = MLNPolygonFeature(coordinates: &coords, count: UInt(coords.count))
        f.attributes = attrs
        return f
    }

    private func install(_ overlay: MapModel.Overlay, _ built: Built) {
        removeOverlayLayers()
        switch overlay {
        case .rainfall:
            guard let shape = built.shapes[Self.rainLayer] else { return }
            let src = MLNShapeSource(identifier: Self.rainLayer, shape: shape, options: nil)
            style.addSource(src)
            let l = MLNFillStyleLayer(identifier: Self.rainLayer, source: src)
            l.fillColor = NSExpression(forConstantValue: UIColor.clear)
            l.fillOutlineColor = NSExpression(forConstantValue: UIColor(white: 1, alpha: 0.08))
            style.insertLayer(l, below: overlayAnchor)
        case .flood:
            guard let cells = built.shapes[Self.floodLayer], let lines = built.shapes[Self.flowLayer] else { return }
            let ls = MLNShapeSource(identifier: Self.flowLayer, shape: lines, options: nil)
            style.addSource(ls)
            let line = MLNLineStyleLayer(identifier: Self.flowLayer, source: ls)
            line.lineColor = NSExpression(forConstantValue: UIColor(red: 0.055, green: 0.647, blue: 0.914, alpha: 1))
            line.lineOpacity = NSExpression(forConstantValue: 0.7)
            line.lineWidth = NSExpression(forMLNInterpolating: .zoomLevelVariable, curveType: .linear, parameters: nil,
                                          stops: NSExpression(forConstantValue: [8: 0.6, 13: 1.8]))
            style.insertLayer(line, below: overlayAnchor)
            let cs = MLNShapeSource(identifier: Self.floodLayer, shape: cells, options: nil)
            style.addSource(cs)
            let fill = MLNFillStyleLayer(identifier: Self.floodLayer, source: cs)
            fill.fillColor = Self.step("risk", Ramps.flood)
            fill.fillOutlineColor = NSExpression(forConstantValue: UIColor(white: 0, alpha: 0.12))
            style.insertLayer(fill, below: line)
        case .nowcast:
            guard let cells = built.shapes[Self.nowRainLayer], let arrows = built.shapes[Self.windLayer] else { return }
            let cs = MLNShapeSource(identifier: Self.nowRainLayer, shape: cells, options: nil)
            style.addSource(cs)
            let cloud = MLNFillStyleLayer(identifier: Self.cloudLayer, source: cs)
            let rain = MLNFillStyleLayer(identifier: Self.nowRainLayer, source: cs)
            for l in [cloud, rain] {
                l.fillColor = NSExpression(forConstantValue: UIColor.clear)
                l.fillAntialiased = NSExpression(forConstantValue: false)
            }
            style.insertLayer(cloud, below: overlayAnchor)
            style.insertLayer(rain, below: overlayAnchor)
            let ws = MLNShapeSource(identifier: Self.windLayer, shape: arrows, options: nil)
            style.addSource(ws)
            let wind = MLNSymbolStyleLayer(identifier: Self.windLayer, source: ws)
            wind.iconImageName = NSExpression(forConstantValue: "wind-arrow")
            wind.iconRotationAlignment = NSExpression(forConstantValue: "map")
            wind.iconAllowsOverlap = NSExpression(forConstantValue: true)
            wind.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            wind.iconOpacity = NSExpression(forConstantValue: 0.75)
            style.insertLayer(wind, below: overlayAnchor)
        case .none:
            return
        }
        // Colour the new layers for the frame on screen now (not on the next frame change).
        frameKey = ""
        applyFrame(overlay, rainHour: lastRainHour, nowcastFrame: lastNowcastFrame)
    }

    // MARK: - Point layers

    struct Points: Equatable {
        var gauges: [RiverGauge] = []
        var monitors: [Monitors.Site] = []
        var showMonitors = false
        var discs = false
        var pollutant = "PM2.5"
        var station: StationObs?
        var stationLabel: String?
    }

    private var builtPoints = Points()
    private var pointsBuilt = false

    func syncPoints(_ p: Points) {
        guard !pointsBuilt || p != builtPoints else { return }
        pointsBuilt = true
        builtPoints = p
        syncGauges(p.gauges)
        syncMonitors(p.showMonitors ? p.monitors : [])
        syncDiscs(p.discs ? p.monitors : [], pollutant: p.pollutant)
        syncStation(p.station, label: p.stationLabel)
    }

    /// Remove a source and every layer drawing from it (MapLibre keeps a source while any layer still uses it,
    /// and adding it again would then throw).
    private func replace(source id: String, layers: [String]) {
        for l in layers { if let layer = style.layer(withIdentifier: l) { style.removeLayer(layer) } }
        if let s = style.source(withIdentifier: id) { style.removeSource(s) }
    }

    private func syncGauges(_ gauges: [RiverGauge]) {
        replace(source: Self.gaugeLayer, layers: [Self.gaugeLayer, Self.gaugeLayer + "-halo"])
        guard !gauges.isEmpty else { return }
        let rank: [RiverGauge.Risk: Int] = [.normal: 0, .elevated: 1, .high: 2, .flooding: 3, .unknown: 4]
        let features = gauges.map { g -> MLNPointFeature in
            let f = MLNPointFeature()
            f.coordinate = CLLocationCoordinate2D(latitude: g.lngLat.lat, longitude: g.lngLat.lng)
            f.attributes = ["id": g.id, "rank": rank[g.risk] ?? 4]
            return f
        }
        let src = MLNShapeSource(identifier: Self.gaugeLayer, shape: MLNShapeCollectionFeature(shapes: features), options: nil)
        style.addSource(src)
        let color = NSExpression(forMLNStepping: NSExpression(forKeyPath: "rank"), from: NSExpression(forConstantValue: Self.hex(0x22C55E)),
                                 stops: NSExpression(forConstantValue: [1: Self.hex(0xFACC15), 2: Self.hex(0xF97316), 3: Self.hex(0xEF4444), 4: Self.hex(0x94A3B8)]))
        let halo = MLNCircleStyleLayer(identifier: Self.gaugeLayer + "-halo", source: src)
        halo.circleRadius = NSExpression(forConstantValue: 14)
        halo.circleColor = color
        halo.circleOpacity = NSExpression(forConstantValue: 0.25)
        style.insertLayer(halo, below: pointAnchor)
        let dot = MLNCircleStyleLayer(identifier: Self.gaugeLayer, source: src)
        dot.circleRadius = NSExpression(forMLNInterpolating: .zoomLevelVariable, curveType: .linear, parameters: nil,
                                        stops: NSExpression(forConstantValue: [6: 5, 12: 9]))
        dot.circleColor = color
        dot.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
        dot.circleStrokeWidth = NSExpression(forConstantValue: 2)
        style.insertLayer(dot, below: pointAnchor)
    }

    private func syncMonitors(_ sites: [Monitors.Site]) {
        replace(source: Self.monitorLayer, layers: [Self.monitorLayer])
        guard !sites.isEmpty else { return }
        let features = sites.map { s -> MLNPointFeature in
            let f = MLNPointFeature()
            f.coordinate = CLLocationCoordinate2D(latitude: s.lngLat.lat, longitude: s.lngLat.lng)
            f.attributes = ["id": s.id, "cat": AQICategory.of(Monitors.worstFresh(s)?.aqi)?.rank ?? -1]
            return f
        }
        let src = MLNShapeSource(identifier: Self.monitorLayer, shape: MLNShapeCollectionFeature(shapes: features), options: nil)
        style.addSource(src)
        let colors = Dictionary(uniqueKeysWithValues: AQICategory.all.map { ($0.rank, UIColor(red: $0.r / 255, green: $0.g / 255, blue: $0.b / 255, alpha: 1)) })
        let dot = MLNCircleStyleLayer(identifier: Self.monitorLayer, source: src)
        dot.circleRadius = NSExpression(forConstantValue: 7)
        // A stale or silent monitor is a grey ring, so a broken monitor is visible.
        dot.circleColor = NSExpression(forMLNStepping: NSExpression(forKeyPath: "cat"), from: NSExpression(forConstantValue: UIColor.clear), stops: NSExpression(forConstantValue: colors))
        dot.circleStrokeColor = NSExpression(forMLNStepping: NSExpression(forKeyPath: "cat"), from: NSExpression(forConstantValue: Self.hex(0x94A3B8)),
                                             stops: NSExpression(forConstantValue: [0: UIColor(white: 0.1, alpha: 0.8)]))
        dot.circleStrokeWidth = NSExpression(forConstantValue: 2)
        style.insertLayer(dot, below: pointAnchor)
    }

    /// Measured air quality: a 25 km disc in the EPA colour of every fresh reading of the pollutant. Where discs overlap,
    /// the overlap shows the worse category: discs are painted in ascending category at full alpha into one image, and
    /// the image is shown at one opacity (an overlap looks exactly like the worse disc alone).
    private func syncDiscs(_ sites: [Monitors.Site], pollutant: String) {
        replace(source: Self.discLayer, layers: [Self.discLayer])
        let now = Date()
        let list = sites.compactMap { s -> (Monitors.Site, AQICategory)? in
            guard let r = s.readings.first(where: { $0.parameter == pollutant && $0.aqi != nil && $0.isFresh(now) }), let c = AQICategory.of(r.aqi) else { return nil }
            return (s, c)
        }.sorted { $0.1.rank < $1.1.rank }
        guard !list.isEmpty, let rendered = Self.discImage(list) else { return }
        let src = MLNImageSource(identifier: Self.discLayer, coordinateQuad: rendered.quad, image: rendered.image)
        style.addSource(src)
        let l = MLNRasterStyleLayer(identifier: Self.discLayer, source: src)
        // 0.3 keeps streets and labels readable under a widespread category.
        l.rasterOpacity = NSExpression(forConstantValue: 0.3)
        l.rasterFadeDuration = NSExpression(forConstantValue: 0)
        style.insertLayer(l, below: discAnchor)
    }

    private static func discImage(_ list: [(Monitors.Site, AQICategory)]) -> (image: UIImage, quad: MLNCoordinateQuad)? {
        // Web Mercator metres.
        let earthRadius = 6_378_137.0
        func mx(_ lng: Double) -> Double { earthRadius * lng * .pi / 180 }
        func my(_ lat: Double) -> Double { earthRadius * log(tan(.pi / 4 + lat * .pi / 360)) }
        let rings = list.map { site, cat -> ([CGPoint], AQICategory) in
            let pts = (0..<64).map { k -> CGPoint in
                let p = Geo.destination(site.lngLat, bearing: Double(k) * 360 / 64, distance: Monitors.discRadiusM)
                return CGPoint(x: mx(p.lng), y: my(p.lat))
            }
            return (pts, cat)
        }
        let all = rings.flatMap(\.0)
        guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(), let minY = all.map(\.y).min(), let maxY = all.map(\.y).max() else { return nil }
        let span = max(maxX - minX, maxY - minY)
        let scale = min(2048, max(256, span / 100)) / span
        let size = CGSize(width: ceil((maxX - minX) * scale), height: ceil((maxY - minY) * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            for (pts, cat) in rings {
                let path = UIBezierPath()
                for (i, p) in pts.enumerated() {
                    let q = CGPoint(x: (p.x - minX) * scale, y: (maxY - p.y) * scale)
                    if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
                }
                path.close()
                UIColor(red: cat.r / 255, green: cat.g / 255, blue: cat.b / 255, alpha: 1).setFill()
                path.fill()
            }
            _ = ctx
        }
        func lng(_ x: Double) -> Double { x / earthRadius * 180 / .pi }
        func lat(_ y: Double) -> Double { (2 * atan(exp(y / earthRadius)) - .pi / 2) * 180 / .pi }
        let quad = MLNCoordinateQuad(
            topLeft: CLLocationCoordinate2D(latitude: lat(maxY), longitude: lng(minX)),
            bottomLeft: CLLocationCoordinate2D(latitude: lat(minY), longitude: lng(minX)),
            bottomRight: CLLocationCoordinate2D(latitude: lat(minY), longitude: lng(maxX)),
            topRight: CLLocationCoordinate2D(latitude: lat(maxY), longitude: lng(maxX))
        )
        return (image, quad)
    }

    private func syncStation(_ s: StationObs?, label: String?) {
        replace(source: Self.stationLayer, layers: [Self.stationLayer, Self.stationLayer + "-label"])
        guard let s else { return }
        let f = MLNPointFeature()
        f.coordinate = CLLocationCoordinate2D(latitude: s.lngLat.lat, longitude: s.lngLat.lng)
        f.attributes = ["id": s.stationId, "label": label ?? ""]
        let src = MLNShapeSource(identifier: Self.stationLayer, shape: f, options: nil)
        style.addSource(src)
        let dot = MLNCircleStyleLayer(identifier: Self.stationLayer, source: src)
        dot.circleRadius = NSExpression(forConstantValue: 7)
        dot.circleColor = NSExpression(forConstantValue: Self.hex(0xE2E8F0))
        dot.circleStrokeColor = NSExpression(forConstantValue: Self.hex(0x0EA5E9))
        dot.circleStrokeWidth = NSExpression(forConstantValue: 3)
        style.insertLayer(dot, below: pointAnchor)
        let text = MLNSymbolStyleLayer(identifier: Self.stationLayer + "-label", source: src)
        text.text = NSExpression(forKeyPath: "label")
        text.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
        text.textFontSize = NSExpression(forConstantValue: 12)
        text.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.3)))
        text.textAnchor = NSExpression(forConstantValue: "top")
        text.textHaloColor = NSExpression(forConstantValue: UIColor.white)
        text.textHaloWidth = NSExpression(forConstantValue: 1.5)
        text.textAllowsOverlap = NSExpression(forConstantValue: true)
        style.insertLayer(text, below: pointAnchor)
    }

    // MARK: - Helpers

    /// A `step` colour expression on an attribute over a ramp (transparent below the first stop).
    static func step(_ key: String, _ stops: [ColorStop]) -> NSExpression {
        var dict: [NSNumber: UIColor] = [:]
        for s in stops { dict[NSNumber(value: s.value)] = UIColor(red: s.r / 255, green: s.g / 255, blue: s.b / 255, alpha: s.a) }
        return NSExpression(forMLNStepping: NSExpression(forKeyPath: key), from: NSExpression(forConstantValue: UIColor.clear),
                            stops: NSExpression(forConstantValue: dict))
    }

    static func hex(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    private static func windArrow() -> UIImage {
        let cfg = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        let img = UIImage(systemName: "arrow.up", withConfiguration: cfg) ?? UIImage()
        return img.withTintColor(UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1), renderingMode: .alwaysOriginal)
    }
}

// MARK: - The trip

extension MapOverlays {
    nonisolated static let tripLine = "trip-line"
    nonisolated static let tripAlt = "trip-alt"
    nonisolated static let tripStops = "trip-stops"
    nonisolated static let tripDest = "trip-dest"
    nonisolated static let tripHazards = "trip-hazards"
    nonisolated static let tripNearby = "trip-nearby"

    private static let tierRank: [Hazard.Tier: Int] = [.warning: 0, .watch: 1, .advisory: 2, .statement: 3, .outlook: 4]

    /// The route coloured by the condition at the ETA (one segment per pair of stops, the worse of the two), alternates
    /// dashed, the stops, the destination; hazards at your ETA filled in their tier colour, the ones that only overlap
    /// in space dashed (ports of RouteLayer.tsx and HazardLayer.tsx).
    func syncTrip(_ trip: TripModel?, show: Bool, units: Units) {
        for id in [Self.tripLine + "-casing", Self.tripLine, Self.tripAlt, Self.tripStops, Self.tripDest, Self.tripHazards + "-fill", Self.tripHazards, Self.tripNearby] {
            if let l = style.layer(withIdentifier: id) { style.removeLayer(l) }
        }
        for id in [Self.tripLine, Self.tripAlt, Self.tripStops, Self.tripDest, Self.tripHazards, Self.tripNearby] {
            if let s = style.source(withIdentifier: id) { style.removeSource(s) }
        }
        guard show, let trip, let route = trip.route, let set = trip.routes.data else { return }
        let line = { (coords: ArraySlice<[Double]>) -> MLNPolylineFeature in
            var c = coords.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) }
            return MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
        }
        // Hazards first (under the route).
        if let report = trip.hazards.data, !trip.outdated {
            var hits: [MLNPolygonFeature] = []
            for h in report.hits {
                for poly in h.hazard.geometry ?? [] {
                    let f = Self.polygonFeature(poly)
                    f.attributes = ["tier": Self.tierRank[h.hazard.tier] ?? 3, "id": h.hazard.id]
                    hits.append(f)
                }
            }
            let nearby = report.nearby.flatMap { n in (n.hazard.geometry ?? []).compactMap { $0.first }.map { line($0[...]) } }
            let hs = MLNShapeSource(identifier: Self.tripHazards, shape: MLNShapeCollectionFeature(shapes: hits), options: nil)
            style.addSource(hs)
            let tierColor = NSExpression(forMLNStepping: NSExpression(forKeyPath: "tier"), from: NSExpression(forConstantValue: Self.hex(0xEF4444)),
                                         stops: NSExpression(forConstantValue: [1: Self.hex(0xF97316), 2: Self.hex(0xFACC15), 3: Self.hex(0x94A3B8), 4: Self.hex(0xA855F7)]))
            let fill = MLNFillStyleLayer(identifier: Self.tripHazards + "-fill", source: hs)
            fill.fillColor = tierColor
            fill.fillOpacity = NSExpression(forMLNStepping: NSExpression(forKeyPath: "tier"), from: NSExpression(forConstantValue: 0.2),
                                            stops: NSExpression(forConstantValue: [4: 0.08]))
            style.insertLayer(fill, below: pointAnchor)
            let edge = MLNLineStyleLayer(identifier: Self.tripHazards, source: hs)
            edge.lineColor = tierColor
            edge.lineWidth = NSExpression(forMLNStepping: NSExpression(forKeyPath: "tier"), from: NSExpression(forConstantValue: 3),
                                          stops: NSExpression(forConstantValue: [4: 1.5]))
            style.insertLayer(edge, below: pointAnchor)
            let ns = MLNShapeSource(identifier: Self.tripNearby, shape: MLNShapeCollectionFeature(shapes: nearby), options: nil)
            style.addSource(ns)
            let near = MLNLineStyleLayer(identifier: Self.tripNearby, source: ns)
            near.lineColor = NSExpression(forConstantValue: Self.hex(0x94A3B8))
            near.lineWidth = NSExpression(forConstantValue: 1.5)
            near.lineDashPattern = NSExpression(forConstantValue: [2, 2])
            near.lineOpacity = NSExpression(forConstantValue: 0.8)
            style.insertLayer(near, below: pointAnchor)
        }
        // Alternates, dashed.
        let alts = set.routes.indices.filter { $0 != trip.selected }.map { line(set.routes[$0].coords[...]) }
        let altSrc = MLNShapeSource(identifier: Self.tripAlt, shape: MLNShapeCollectionFeature(shapes: alts), options: nil)
        style.addSource(altSrc)
        let alt = MLNLineStyleLayer(identifier: Self.tripAlt, source: altSrc)
        alt.lineColor = NSExpression(forConstantValue: Self.hex(0x64748B))
        alt.lineWidth = NSExpression(forConstantValue: 3)
        alt.lineDashPattern = NSExpression(forConstantValue: [2, 2])
        alt.lineOpacity = NSExpression(forConstantValue: 0.8)
        style.insertLayer(alt, below: pointAnchor)
        // The route: grey until the forecast lands, then one segment per pair of stops in the worse stop's colour.
        var segments: [MLNPolylineFeature] = []
        var stops: [MLNPointFeature] = []
        if let w = trip.weather.data, !trip.outdated, w.samples.count > 1 {
            let sev = w.samples.map { trip.condition($0, units: units).severity.rawValue }
            for k in 1..<w.samples.count {
                let a = w.samples[k - 1].idx
                let b = w.samples[k].idx
                guard b > a, b < route.coords.count else { continue }
                let f = line(route.coords[a...b])
                f.attributes = ["sev": max(sev[k - 1], sev[k])]
                segments.append(f)
            }
            for (k, s) in w.samples.enumerated() {
                let p = MLNPointFeature()
                p.coordinate = CLLocationCoordinate2D(latitude: s.lngLat.lat, longitude: s.lngLat.lng)
                p.attributes = ["stop": s.idx, "sev": sev[k]]
                stops.append(p)
            }
        } else {
            let f = line(route.coords[...])
            f.attributes = ["sev": -1]
            segments.append(f)
        }
        let ls = MLNShapeSource(identifier: Self.tripLine, shape: MLNShapeCollectionFeature(shapes: segments), options: nil)
        style.addSource(ls)
        let casing = MLNLineStyleLayer(identifier: Self.tripLine + "-casing", source: ls)
        casing.lineColor = NSExpression(forConstantValue: Self.hex(0x0B1220))
        casing.lineWidth = NSExpression(forConstantValue: 8)
        casing.lineOpacity = NSExpression(forConstantValue: 0.6)
        casing.lineCap = NSExpression(forConstantValue: "round")
        casing.lineJoin = NSExpression(forConstantValue: "round")
        style.insertLayer(casing, below: pointAnchor)
        let sevColor = NSExpression(forMLNStepping: NSExpression(forKeyPath: "sev"), from: NSExpression(forConstantValue: Self.hex(0x94A3B8)),
                                    stops: NSExpression(forConstantValue: [0: Self.hex(0x22C55E), 1: Self.hex(0xEAB308), 2: Self.hex(0xF97316), 3: Self.hex(0xEF4444)]))
        let main = MLNLineStyleLayer(identifier: Self.tripLine, source: ls)
        main.lineColor = sevColor
        main.lineWidth = NSExpression(forConstantValue: 5)
        main.lineCap = NSExpression(forConstantValue: "round")
        main.lineJoin = NSExpression(forConstantValue: "round")
        style.insertLayer(main, below: pointAnchor)
        if !stops.isEmpty {
            let ss = MLNShapeSource(identifier: Self.tripStops, shape: MLNShapeCollectionFeature(shapes: stops), options: nil)
            style.addSource(ss)
            let dots = MLNCircleStyleLayer(identifier: Self.tripStops, source: ss)
            dots.circleRadius = NSExpression(forMLNInterpolating: .zoomLevelVariable, curveType: .linear, parameters: nil,
                                             stops: NSExpression(forConstantValue: [5: 2.5, 10: 5]))
            dots.circleColor = sevColor
            dots.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
            dots.circleStrokeWidth = NSExpression(forConstantValue: 1.5)
            style.insertLayer(dots, below: pointAnchor)
        }
        if let to = trip.to {
            let p = MLNPointFeature()
            p.coordinate = CLLocationCoordinate2D(latitude: to.lngLat.lat, longitude: to.lngLat.lng)
            let ds = MLNShapeSource(identifier: Self.tripDest, shape: p, options: nil)
            style.addSource(ds)
            let pin = MLNCircleStyleLayer(identifier: Self.tripDest, source: ds)
            pin.circleRadius = NSExpression(forConstantValue: 9)
            pin.circleColor = NSExpression(forConstantValue: Self.hex(0x0B1220))
            pin.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
            pin.circleStrokeWidth = NSExpression(forConstantValue: 3)
            style.insertLayer(pin, below: pointAnchor)
        }
    }

    private static func polygonFeature(_ rings: [[[Double]]]) -> MLNPolygonFeature {
        let coords = { (ring: [[Double]]) in ring.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) } }
        var outer = coords(rings.first ?? [])
        let holes = rings.dropFirst().map { ring -> MLNPolygon in
            var c = coords(ring)
            return MLNPolygon(coordinates: &c, count: UInt(c.count))
        }
        return MLNPolygonFeature(coordinates: &outer, count: UInt(outer.count), interiorPolygons: holes)
    }
}

@preconcurrency import MapLibre
import StormScopeKit
import SwiftUI

/// What the map draws, as plain values; SwiftUI calls `updateUIView` whenever any of it changes.
struct MapContent: Equatable {
    struct Frame: Equatable {
        var key: String
        var template: String
    }
    var radarFrames: [Frame] = []
    var radarShown: Int?
    var satFrames: [Frame] = []
    var satShown: Int?
    var satMaxZoom = 7
    var playing = false
    var terrain = false
    var place: LngLat?
    var placeName: String?
    var selection: LngLat?
    var camera: MapModel.CameraRequest?
    var overlay: MapModel.Overlay = .none
    /// The forecast blocks' data version: the overlay's sources are rebuilt when it changes.
    var forecastVersion = 0
    var rainHour = 0
    var nowcastFrame = 0
    var points = MapOverlays.Points()
    /// Changes whenever the trip's drawing changes (route, forecast, road report, hazards, selection, switch).
    var tripKey = ""
    var showTrip = false
    var units = Units.imperial
    /// A new route to fit into view (its bounds), with a nonce.
    var fitRoute: MapModel.BoundsRequest?
}

/// What a tap hit: a point layer's feature, a forecast cell (with its attributes), or empty map.
enum MapTap {
    case gauge(String, LngLat)
    case monitor(String, LngLat)
    case station(LngLat)
    case cell(layer: String, attributes: [String: Any], at: LngLat)
    case tripStop(Int, LngLat)
    case tripHazard(String, LngLat)
    case point(LngLat)
}

/// MLNMapView with the OpenFreeMap basemap (the web app's style), shaded relief, radar and satellite frames.
struct WeatherMapView: UIViewRepresentable {
    static let styleURL = URL(string: "https://tiles.openfreemap.org/styles/positron")!
    static let terrainTiles = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"

    var content: MapContent
    var forecast: ForecastController
    var trip: TripModel
    var reduceMotion: Bool
    var onTap: (MapTap) -> Void
    /// The camera settled: visible bounds, zoom, centre.
    var onRegion: (BBox, Double, LngLat) -> Void
    var onReady: (@escaping () -> LngLat?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: Self.styleURL)
        map.delegate = context.coordinator
        map.logoView.isHidden = true
        // Credits (i) top-left, clear of the chip and the playback bar along the bottom; the compass (shown only
        // when the map is rotated) top-left beneath it, clear of the layer buttons on the right.
        map.attributionButtonPosition = .topLeft
        map.attributionButtonMargins = CGPoint(x: 12, y: 8)
        map.compassViewPosition = .topLeft
        map.compassViewMargins = CGPoint(x: 12, y: 60)
        map.minimumZoomLevel = 2
        map.maximumZoomLevel = 15
        map.setCenter(CLLocationCoordinate2D(latitude: 39, longitude: -98), zoomLevel: 3, animated: false)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        // A double tap zooms; a single tap waits for it to fail.
        for g in map.gestureRecognizers ?? [] where (g as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 {
            tap.require(toFail: g)
        }
        map.addGestureRecognizer(tap)
        context.coordinator.map = map
        context.coordinator.attachWind(to: map)
        onReady { [weak map] in
            guard let c = map?.centerCoordinate else { return nil }
            return LngLat(lng: c.longitude, lat: c.latitude)
        }
        return map
    }

    func updateUIView(_: MLNMapView, context: Context) {
        let c = context.coordinator
        c.onTap = onTap
        c.onRegion = onRegion
        c.forecast = forecast
        c.trip = trip
        c.reduceMotion = reduceMotion
        c.windView?.reduceMotion = reduceMotion
        c.apply(content)
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var map: MLNMapView?
        var onTap: ((MapTap) -> Void)?
        var onRegion: ((BBox, Double, LngLat) -> Void)?
        weak var forecast: ForecastController?
        weak var trip: TripModel?
        private var overlays: MapOverlays?
        /// The wind as drifting streaks, over the map (shown with the cloud, rain and wind overlay).
        private(set) var windView: WindStreaksView?
        var reduceMotion = false
        private var style: MLNStyle?
        private var pending: MapContent?
        private var applied = MapContent()
        private var radarLayers: [String: MLNRasterStyleLayer] = [:]
        private var satLayers: [String: MLNRasterStyleLayer] = [:]
        private var placeMark: PlaceAnnotation?
        private var selectionMark: SelectionAnnotation?

        private static let satAnchor = "sat-anchor"
        private static let radarAnchor = "radar-anchor"
        private static let hillshade = "hillshade"
        private static let placeClear = "place-clear"
        private var placeClearSource: MLNShapeSource?

        func attachWind(to map: MLNMapView) {
            let v = WindStreaksView(frame: map.bounds)
            v.map = map
            v.wind = { [weak self] p in
                guard let self else { return nil }
                return self.forecast?.wind(at: p, frame: self.applied.nowcastFrame)
            }
            // Under the map's own controls (the credits button, the compass).
            map.insertSubview(v, at: min(1, map.subviews.count))
            windView = v
        }

        /// A tap picks a point feature within a fingertip (44 pt square), else a forecast cell under the finger, else the map.
        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let map else { return }
            let pt = g.location(in: map)
            let c = map.convert(pt, toCoordinateFrom: map)
            let at = LngLat(lng: c.longitude, lat: c.latitude)
            let box = CGRect(x: pt.x - 22, y: pt.y - 22, width: 44, height: 44)
            for f in map.visibleFeatures(in: box, styleLayerIdentifiers: MapOverlays.pointLayers) {
                let ll = LngLat(lng: f.coordinate.longitude, lat: f.coordinate.latitude)
                let id = f.attribute(forKey: "id") as? String ?? ""
                if f.attribute(forKey: "rank") != nil { return onTap?(.gauge(id, ll)) ?? () }
                if f.attribute(forKey: "cat") != nil { return onTap?(.monitor(id, ll)) ?? () }
                if f.attribute(forKey: "label") != nil { return onTap?(.station(ll)) ?? () }
            }
            for f in map.visibleFeatures(in: box, styleLayerIdentifiers: [MapOverlays.tripStops]) {
                if let idx = (f.attribute(forKey: "stop") as? NSNumber)?.intValue {
                    return onTap?(.tripStop(idx, LngLat(lng: f.coordinate.longitude, lat: f.coordinate.latitude))) ?? ()
                }
            }
            if let f = map.visibleFeatures(at: pt, styleLayerIdentifiers: [MapOverlays.tripHazards + "-fill"]).first, let id = f.attribute(forKey: "id") as? String {
                return onTap?(.tripHazard(id, at)) ?? ()
            }
            for id in [MapOverlays.floodLayer, MapOverlays.rainLayer, MapOverlays.nowRainLayer] {
                if let f = map.visibleFeatures(at: pt, styleLayerIdentifiers: [id]).first {
                    return onTap?(.cell(layer: id, attributes: f.attributes, at: at)) ?? ()
                }
            }
            onTap?(.point(at))
        }

        func regionChanged() {
            guard let map else { return }
            let b = map.visibleCoordinateBounds
            let c = map.centerCoordinate
            onRegion?(BBox(west: b.sw.longitude, south: b.sw.latitude, east: b.ne.longitude, north: b.ne.latitude),
                      map.zoomLevel, LngLat(lng: c.longitude, lat: c.latitude))
        }

        func styleLoaded(_ style: MLNStyle) {
            self.style = style
            // Bottom → top under the labels: shaded relief, satellite frames, radar frames.
            let firstSymbol = style.layers.first { $0 is MLNSymbolStyleLayer }
            let dem = MLNRasterDEMSource(identifier: "terrain-dem", tileURLTemplates: [WeatherMapView.terrainTiles], options: [
                .tileSize: 256, .maximumZoomLevel: 14, .demEncoding: MLNDEMEncoding.terrarium.rawValue,
                .attributionHTMLString: "<a href=\"https://registry.opendata.aws/terrain-tiles/\">Terrain Tiles (AWS)</a>",
            ])
            style.addSource(dem)
            let hill = MLNHillshadeStyleLayer(identifier: Self.hillshade, source: dem)
            hill.hillshadeExaggeration = NSExpression(forConstantValue: 0.35)
            hill.isVisible = false
            let satA = MLNBackgroundStyleLayer(identifier: Self.satAnchor)
            satA.backgroundOpacity = NSExpression(forConstantValue: 0)
            let radarA = MLNBackgroundStyleLayer(identifier: Self.radarAnchor)
            radarA.backgroundOpacity = NSExpression(forConstantValue: 0)
            // Then the forecast overlay, the air-quality discs and the point layers, still under the labels.
            let anchors = ["overlay-anchor", "disc-anchor", "point-anchor"].map { id -> MLNBackgroundStyleLayer in
                let a = MLNBackgroundStyleLayer(identifier: id)
                a.backgroundOpacity = NSExpression(forConstantValue: 0)
                return a
            }
            for layer in [hill, satA, radarA] + anchors as [MLNStyleLayer] {
                if let firstSymbol { style.insertLayer(layer, below: firstSymbol) } else { style.addLayer(layer) }
            }
            overlays = MapOverlays(style: style, overlayAnchor: anchors[0], discAnchor: anchors[1], pointAnchor: anchors[2])
            // Keep basemap labels out from under the place dot (port of clearLabelsUnder): an invisible icon at the place,
            // on top of the style, that label placement treats as taken. A town's own label otherwise sits on its dot.
            let w = 150.0
            let h = 48.0
            style.setImage(UIGraphicsImageRenderer(size: CGSize(width: w, height: h)).image { _ in
                // Draws nothing: the image is a fully transparent box that only reserves space for label placement.
            }, forName: Self.placeClear)
            let clearSrc = MLNShapeSource(identifier: Self.placeClear, shape: nil, options: nil)
            style.addSource(clearSrc)
            let clear = MLNSymbolStyleLayer(identifier: Self.placeClear, source: clearSrc)
            clear.iconImageName = NSExpression(forConstantValue: Self.placeClear)
            clear.iconAllowsOverlap = NSExpression(forConstantValue: true)
            clear.iconIgnoresPlacement = NSExpression(forConstantValue: false)
            clear.iconAnchor = NSExpression(forConstantValue: "top")
            clear.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -14)))
            style.addLayer(clear)
            placeClearSource = clearSrc
            if let p = pending {
                pending = nil
                apply(p)
            }
        }

        func apply(_ c: MapContent) {
            guard let map, let style else {
                pending = c
                return
            }
            let old = applied
            applied = c
            syncFrames(style, &radarLayers, c.radarFrames, shown: c.radarShown, playing: c.playing, opacity: 0.75,
                       tileSize: RainViewer.tileSize, maxZoom: RainViewer.maxZoom, anchor: Self.radarAnchor,
                       attribution: "<a href=\"https://www.rainviewer.com/\">RainViewer</a>")
            syncFrames(style, &satLayers, c.satFrames, shown: c.satShown, playing: c.playing, opacity: 0.85,
                       tileSize: 256, maxZoom: c.satMaxZoom, anchor: Self.satAnchor,
                       attribution: "<a href=\"https://earthdata.nasa.gov/gibs\">NASA GIBS / NOAA GOES</a>")

            if c.terrain != old.terrain {
                style.layer(withIdentifier: Self.hillshade)?.isVisible = c.terrain
                let cam = map.camera
                cam.pitch = c.terrain ? 60 : 0
                map.setCamera(cam, withDuration: reduceMotion ? 0 : 0.8, animationTimingFunction: nil)
            }
            if let forecast { overlays?.syncForecast(c.overlay, version: c.forecastVersion, forecast: forecast, rainHour: c.rainHour, nowcastFrame: c.nowcastFrame) }
            overlays?.syncPoints(c.points)
            windView?.active = c.overlay == .nowcast
            windView?.refresh()
            if c.tripKey != old.tripKey || c.showTrip != old.showTrip { overlays?.syncTrip(trip, show: c.showTrip, units: c.units) }
            // A route to fit wins over a plain camera move arriving in the same update (the map's first appearance
            // asks for both: centre on the place, and fit the trip that was planned while the map was hidden).
            let fitting = c.fitRoute != nil && c.fitRoute != old.fitRoute
            if let fit = c.fitRoute, fitting {
                let b = fit.bounds
                let bounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: b.south, longitude: b.west),
                                                 ne: CLLocationCoordinate2D(latitude: b.north, longitude: b.east))
                map.setVisibleCoordinateBounds(bounds, edgePadding: UIEdgeInsets(top: 90, left: 40, bottom: 170, right: 80), animated: !reduceMotion, completionHandler: nil)
            }
            if c.place != old.place || c.placeName != old.placeName { syncPlace(map, c) }
            if c.selection != old.selection { syncSelection(map, c.selection) }
            if let cam = c.camera, cam != old.camera, !fitting {
                let zoom = max(map.zoomLevel, cam.zoom)
                map.setCenter(CLLocationCoordinate2D(latitude: cam.center.lat, longitude: cam.center.lng), zoomLevel: zoom, animated: !reduceMotion)
            }
        }

        /// One raster source + layer per frame, keyed by its time, so a refresh that adds one frame touches only that one
        /// and the others keep their cached tiles. Only the shown frame (plus the next two while playing, to preload)
        /// is a visible layer; hidden layers fetch nothing.
        private func syncFrames(_ style: MLNStyle, _ layers: inout [String: MLNRasterStyleLayer], _ frames: [MapContent.Frame],
                                shown: Int?, playing: Bool, opacity: Double, tileSize: Int, maxZoom: Int, anchor: String, attribution: String) {
            let wanted = Set(frames.map(\.key))
            for (key, layer) in layers where !wanted.contains(key) {
                style.removeLayer(layer)
                if let src = style.source(withIdentifier: key) { style.removeSource(src) }
                layers[key] = nil
            }
            guard let anchorLayer = style.layer(withIdentifier: anchor) else { return }
            for f in frames where layers[f.key] == nil {
                let src = MLNRasterTileSource(identifier: f.key, tileURLTemplates: [f.template], options: [
                    .tileSize: tileSize, .maximumZoomLevel: maxZoom, .attributionHTMLString: attribution,
                ])
                style.addSource(src)
                let layer = MLNRasterStyleLayer(identifier: f.key, source: src)
                layer.isVisible = false
                layer.rasterOpacity = NSExpression(forConstantValue: 0)
                layer.rasterFadeDuration = NSExpression(forConstantValue: 0)
                layer.rasterOpacityTransition = MLNTransition(duration: 0, delay: 0)
                style.insertLayer(layer, below: anchorLayer)
                layers[f.key] = layer
            }
            var keep = Set<Int>()
            if let shown {
                keep.insert(shown)
                if playing, !frames.isEmpty { for k in 1...2 { keep.insert((shown + k) % frames.count) } }
            }
            for (i, f) in frames.enumerated() {
                guard let layer = layers[f.key] else { continue }
                let vis = keep.contains(i)
                if layer.isVisible != vis { layer.isVisible = vis }
                layer.rasterOpacity = NSExpression(forConstantValue: i == shown ? opacity : 0)
            }
        }

        private func syncPlace(_ map: MLNMapView, _ c: MapContent) {
            placeClearSource?.shape = c.place.map {
                let f = MLNPointFeature()
                f.coordinate = CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng)
                return f
            }
            if let m = placeMark { map.removeAnnotation(m) }
            placeMark = nil
            guard let p = c.place else { return }
            let m = PlaceAnnotation()
            m.coordinate = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng)
            m.title = c.placeName
            map.addAnnotation(m)
            placeMark = m
        }

        private func syncSelection(_ map: MLNMapView, _ p: LngLat?) {
            if let m = selectionMark { map.removeAnnotation(m) }
            selectionMark = nil
            guard let p else { return }
            let m = SelectionAnnotation()
            m.coordinate = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng)
            map.addAnnotation(m)
            selectionMark = m
        }
    }
}

/// Marker type: tells the place pin apart from the tapped point in `mapView(_:viewFor:)`.
final class PlaceAnnotation: MLNPointAnnotation {}

/// The place's dot with its short name beneath (the basemap's own label for it is held off by the place-clear box).
final class PlaceMarkerView: MLNAnnotationView {
    init(name: String?) {
        super.init(reuseIdentifier: nil)
        // Symmetric about the dot, which sits at the view's centre (the coordinate).
        frame = CGRect(x: 0, y: 0, width: 150, height: 58)
        let dot = UIView(frame: CGRect(x: 66, y: 20, width: 18, height: 18))
        dot.backgroundColor = .systemBlue
        dot.layer.cornerRadius = 9
        dot.layer.borderWidth = 3
        dot.layer.borderColor = UIColor.white.cgColor
        dot.layer.shadowColor = UIColor.black.cgColor
        dot.layer.shadowOpacity = 0.3
        dot.layer.shadowRadius = 2
        dot.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(dot)
        let label = UILabel(frame: CGRect(x: 0, y: 40, width: 150, height: 18))
        label.text = name
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .label
        label.shadowColor = UIColor.systemBackground
        label.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(label)
        isEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Selected location: \(name ?? "")"
    }

    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
/// Marker type for the tapped point.
final class SelectionAnnotation: MLNPointAnnotation {}

extension WeatherMapView.Coordinator: @preconcurrency MLNMapViewDelegate {
    func mapView(_: MLNMapView, didFinishLoading style: MLNStyle) {
        styleLoaded(style)
        regionChanged()
    }

    func mapView(_: MLNMapView, regionDidChangeAnimated _: Bool) {
        windView?.refresh()
        regionChanged()
    }

    func mapView(_ mapView: MLNMapView, viewFor annotation: MLNAnnotation) -> MLNAnnotationView? {
        // The place gets a fresh view each time (its name changes); the tapped-point ring is reused.
        if annotation is PlaceAnnotation { return PlaceMarkerView(name: annotation.title ?? nil) }
        let id = "selection"
        if let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) { return v }
        let v = MLNAnnotationView(reuseIdentifier: id)
        let size: CGFloat = 22
        v.frame = CGRect(x: 0, y: 0, width: size, height: size)
        v.layer.cornerRadius = size / 2
        v.layer.borderWidth = 3
        v.layer.borderColor = UIColor.systemOrange.cgColor
        v.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.35)
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.3
        v.layer.shadowRadius = 2
        v.layer.shadowOffset = CGSize(width: 0, height: 1)
        v.isEnabled = false
        v.isAccessibilityElement = true
        v.accessibilityLabel = "Tapped point"
        return v
    }

    func mapView(_: MLNMapView, annotationCanShowCallout _: MLNAnnotation) -> Bool { false }
}

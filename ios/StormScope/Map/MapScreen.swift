import StormScopeKit
import SwiftUI

/// The Map tab (port of src/map/FullMap.tsx): imagery, forecast overlays, point layers, playback, taps, pick mode.
struct MapScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var hSize
    @State private var layersOpen = false
    @State private var confirming = false
    @State private var reconcileTask: Task<Void, Never>?
    /// The "zoom in" hint was closed; it comes back when the user picks another forecast overlay.
    @State private var zoomHintClosed = false

    var body: some View {
        @Bindable var map = map
        ZStack {
            WeatherMapView(
                content: content,
                forecast: map.forecast,
                trip: app.trip,
                reduceMotion: reduceMotion,
                onTap: { hit in if !app.pickingOnMap { handle(hit) } },
                onRegion: { bounds, zoom, center in regionChanged(bounds, zoom, center) },
                onReady: { provider in map.centerProvider = provider }
            )
            // The cross sits on the map view itself, so it marks exactly the coordinate the map reports as its centre
            // (the map runs under the status bar; an overlay in the safe area would sit ~70 pt lower).
            .overlay {
                if app.pickingOnMap {
                    Image(systemName: "plus")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.primary)
                        .shadow(color: .white, radius: 2)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea(edges: .top)
            .accessibilityLabel("Weather map")

            if app.pickingOnMap { pickOverlay } else { controls }
        }
        .task { await map.runRefreshLoop() }
        .task { await pointsLoop() }
        .task {
            // The forecast blocks' periodic freshness pass (the 30-min grid refresh counts on-screen time only).
            while !Task.isCancelled {
                await map.forecast.reconcile(map.forecastNeed(place: app.place))
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .onAppear {
            fitTripIfNew()
            map.reduceMotion = reduceMotion
            if let p = app.place { map.focusLng = p.lngLat.lng }
            if map.camera == nil, let p = app.place { map.fly(to: p.lngLat, zoom: 7) }
        }
        .onChange(of: app.place) { _, p in
            guard let p else { return }
            map.focusLng = p.lngLat.lng
            map.clearSelection()
            map.fly(to: p.lngLat, zoom: 7)
            scheduleReconcile()
            Task { await loadPoints(force: true) }
        }
        .onChange(of: map.overlay) {
            zoomHintClosed = false
            scheduleReconcile(after: 0)
        }
        // A new trip route: fit it into view once (now, or when the map next appears).
        .onChange(of: app.trip.routeVersion) { fitTripIfNew() }
        .onChange(of: map.rainHorizon) { scheduleReconcile(after: 0) }
        .onChange(of: map.points) { Task { await loadPoints() } }
        .sheet(isPresented: $layersOpen) {
            LayerMenu()
                .followsEclipse()
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .sheet(isPresented: $map.detailsOpen) {
            SelectionDetails()
                .followsEclipse()
                .presentationDetents([.medium, .large])
        }
    }

    private var content: MapContent {
        var c = MapContent()
        if map.background == .radar, let r = map.radar.data {
            c.radarFrames = r.frames.map { .init(key: "rv-\(Int($0.time.timeIntervalSince1970))-\($0.kind.rawValue)", template: r.tileTemplate($0)) }
            c.radarShown = map.radarIndex
        }
        if map.background == .satellite, let s = map.satellite.data {
            c.satFrames = s.times.map { .init(key: "gibs-\(s.layer.id)-\(Int($0.timeIntervalSince1970))", template: s.tileTemplate($0)) }
            c.satShown = map.satIndex
            c.satMaxZoom = s.layer.maxZoom
        }
        c.playing = map.playing
        c.terrain = map.terrain
        c.place = app.place?.lngLat
        c.placeName = app.place?.name.components(separatedBy: ",").first
        if let s = map.selection, s.kind == .point || { if case .cell = s.kind { return true } else { return false } }() { c.selection = s.at }
        c.camera = map.camera
        c.overlay = map.overlay
        c.forecastVersion = map.forecast.version
        c.rainHour = map.rainHour
        c.nowcastFrame = map.nowcastFrame
        var pts = MapOverlays.Points()
        if map.points.contains(.rivers) { pts.gauges = map.pointData.gaugeList }
        pts.monitors = map.pointData.monitors.data ?? []
        pts.showMonitors = map.points.contains(.monitors)
        pts.discs = map.points.contains(.airDiscs)
        pts.pollutant = map.aqPollutant
        if map.points.contains(.station), let o = app.station.data, o.provider == .weatherGov {
            pts.station = o
            pts.stationLabel = app.temps.shortText(o.tempC)
        }
        c.points = pts
        let trip = app.trip
        c.showTrip = trip.routeOnMap && trip.route != nil
        c.tripKey = [
            "\(trip.routeVersion)", "\(trip.selected)", trip.to?.name ?? "",
            "\(trip.weather.data?.fetchedAt.timeIntervalSince1970 ?? 0)", "\(trip.road.data?.evaluatedAt.timeIntervalSince1970 ?? 0)",
            "\(trip.hazards.data?.evaluatedAt.timeIntervalSince1970 ?? 0)", "\(trip.outdated)", app.units.rawValue,
        ].joined(separator: "|")
        c.units = app.units
        c.fitRoute = map.fit
        return c
    }

    // MARK: - Data

    private func fitTripIfNew() {
        let t = app.trip
        guard t.routeOnMap, t.routeVersion != map.fittedRoute, let r = t.route else { return }
        map.fittedRoute = t.routeVersion
        map.fit(HazardSources.bbox(r.coords, pad: 0.05))
    }

    private func regionChanged(_ bounds: BBox, _ zoom: Double, _ center: LngLat) {
        map.zoom = zoom
        map.forecast.updateView(bounds: bounds, zoom: zoom, center: center)
        scheduleReconcile()
    }

    /// Camera moves settle for half a second before the blocks are reconciled.
    private func scheduleReconcile(after delay: Double = 0.5) {
        reconcileTask?.cancel()
        reconcileTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await map.forecast.reconcile(map.forecastNeed(place: app.place))
        }
    }

    private func pointsLoop() async {
        while !Task.isCancelled {
            await loadPoints()
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func loadPoints(force: Bool = false) async {
        guard let p = app.place?.lngLat else { return }
        let wantGauges = map.points.contains(.rivers)
        let wantMonitors = !map.points.isDisjoint(with: [.monitors, .airDiscs])
        async let g: Void = wantGauges ? map.pointData.loadGauges(near: p, force: force) : ()
        async let m: Void = wantMonitors ? map.pointData.loadMonitors(near: p, force: force) : ()
        _ = await (g, m)
    }

    private func handle(_ hit: MapTap) {
        // With a chip open, a tap anywhere closes it first.
        if map.selection != nil {
            map.clearSelection()
            return
        }
        switch hit {
        case .gauge(let id, let at): map.selectFeature(.init(at: at, kind: .gauge(id)))
        case .monitor(let id, let at): map.selectFeature(.init(at: at, kind: .monitor(id)))
        case .station(let at): map.selectFeature(.init(at: at, kind: .station))
        case .cell(let layer, let attrs, let at):
            map.selectFeature(.init(at: at, kind: CellText.describe(layer: layer, attributes: attrs, map: map, units: app.units)))
        case .tripStop(let idx, let at):
            guard let s = app.trip.weather.data?.samples.first(where: { $0.idx == idx }) else { return }
            map.selectFeature(.init(at: at, kind: TripMapText.stop(s, trip: app.trip, units: app.units, temps: app.temps)))
        case .tripHazard(let id, let at):
            guard let h = app.trip.hazards.data?.hits.first(where: { $0.hazard.id == id }) else { return }
            map.selectFeature(.init(at: at, kind: TripMapText.hazard(h, units: app.units)))
        case .point(let at): map.select(at)
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top) {
                Spacer()
                VStack(spacing: 10) {
                    RoundButton(systemImage: "square.3.layers.3d", label: "Map layers") { layersOpen = true }
                    if let p = app.place {
                        RoundButton(systemImage: "location.fill", label: "Back to \(p.name.components(separatedBy: ",")[0])") {
                            map.fly(to: p.lngLat, zoom: 9)
                        }
                    }
                }
            }
            .padding(.trailing, 12)
            .padding(.top, 8)
            Spacer()
            // The forecast status sits low, just above the bottom controls, so it never covers the map's middle.
            if app.trip.routeOnMap && app.trip.route != nil { TripPill() }
            if map.overlay == .nowcast { windChip }
            if map.overlay != .none { forecastStatus }
            if map.selection != nil { SelectionChip() }
            // The key for what is drawn, while the timeline (which carries the scale) is folded away.
            if hSize != .regular, !map.barExpanded {
                HStack {
                    MapLegendChip { layersOpen = true }
                    Spacer()
                }
                .padding(.horizontal, 12)
            }
            if map.animates {
                PlaybackControl(alwaysExpanded: hSize == .regular)
            }
        }
        .padding(.bottom, 8)
    }

    /// Below forecast zoom: a small one-line pill (tap it to zoom to the place, or close it); or the blocks loading.
    @ViewBuilder private var forecastStatus: some View {
        if map.forecast.belowForecastZoom {
            // The trip is what the map is for while its route shows.
            if !zoomHintClosed && !(app.trip.routeOnMap && app.trip.route != nil) { zoomHint }
        } else if map.forecast.loadingCount > 0 {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading the forecast…").font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
        } else if let e = map.forecast.lastError {
            Text("Forecast unavailable — \(e)").font(.caption).padding(.horizontal, 12).padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
        }
    }

    /// The wind for the place, in words, while the streaks show: they give the flow, not a number.
    @ViewBuilder private var windChip: some View {
        if let c = app.conditions.data?.current, let speed = c.windMs, let dir = c.windDirDeg {
            let gusts = c.gustMs.flatMap { $0 > speed + 2 ? " · gusts \(app.units.speed($0))" : nil } ?? ""
            HStack(spacing: 6) {
                // The arrow points where the wind is going.
                Image(systemName: "arrow.up").font(.caption.weight(.bold)).rotationEffect(.degrees(dir + 180))
                Text("Wind \(compass(dir)) \(app.units.speed(speed))\(gusts)").font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Wind at your place: from the \(compass(dir)), \(app.units.speed(speed))\(gusts)")
        }
    }

    private var zoomHint: some View {
        HStack(spacing: 0) {
            Button {
                if let p = app.place { map.fly(to: p.lngLat, zoom: 9) }
            } label: {
                Label(zoomHintText, systemImage: "plus.magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(app.place == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                    .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 7)
            }
            .disabled(app.place == nil)
            .accessibilityHint(app.place == nil ? "" : "Zooms the map in so the forecast shows")
            Button {
                zoomHintClosed = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4).padding(.trailing, 10).padding(.vertical, 7)
                    .frame(minWidth: 36, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Close")
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: Capsule())
    }

    private var zoomHintText: String {
        guard let p = app.place else { return "Zoom in to see the forecast" }
        return "Zoom to \(p.name.components(separatedBy: ",")[0]) for the forecast"
    }

    private var pickOverlay: some View {
        ZStack {
            VStack {
                Text(app.pickTarget == .destination ? "Move the map so the cross is on your destination" : "Move the map so the cross is on your place")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 12)
                Spacer()
                HStack(spacing: 12) {
                    Button("Cancel") { app.cancelMapPick() }
                        .buttonStyle(.bordered)
                    Button {
                        guard let p = map.centerProvider?() else { return }
                        confirming = true
                        Task {
                            await app.confirmPick(p)
                            confirming = false
                        }
                    } label: {
                        if confirming { ProgressView() } else { Text("Use this point") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(confirming)
                }
                .controlSize(.large)
                .padding(.bottom, 24)
            }
        }
    }
}

struct RoundButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 46, height: 46)
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: Circle())
        .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
        .accessibilityLabel(label)
    }
}

/// What a forecast cell says when tapped (ports of the click handlers in RainfallLayer, FloodLayer and NowcastLayer).
@MainActor
enum CellText {
    static func describe(layer: String, attributes a: [String: Any], map: MapModel, units u: Units) -> MapModel.Selection.Kind {
        let num = { (k: String) in (a[k] as? NSNumber)?.doubleValue ?? 0 }
        switch layer {
        case MapOverlays.floodLayer:
            let risk = num("risk")
            let rel = num("rel")
            let drain = num("drain")
            var lines = [
                "Score \(Int((risk * 100).rounded())) / 100",
                "\(u.precip(num("rain"))) of rain forecast over \(Int(num("horizon"))) h",
                "Elevation \(u.height(num("elev"))) (\(rel >= 0 ? "+" : "−")\(u.height(abs(rel))) vs surroundings)",
                drain >= 0 ? "\(u.distance(drain)) to the nearest mapped stream" : "Drainage distance unavailable here",
            ]
            if num("prelim") == 1 { lines.append("Quick rain-only estimate · refining with terrain and streams…") }
            return .cell(title: "Flood risk: \(FloodModel.label(risk))", lines: lines, source: "Open-Meteo rain + AWS terrain + USGS NHD streams")
        case MapOverlays.rainLayer:
            let h = map.rainHour
            let start = hourKey(map.hourStart)
            let at = Date(timeIntervalSince1970: Double(h) * 3600)
            return .cell(title: "Expected rainfall · \(map.rainHorizon) h", lines: [
                "\(u.precip(num("a\(h)"))) accumulated by \(at.formatted(.dateTime.weekday(.abbreviated).hour().minute()))",
                "\(u.precip(num("r\(h)")))/h falling at that hour",
                "\(u.precip(num("a\(start + map.rainHorizon)"))) total over \(map.rainHorizon) h",
            ], source: "Open-Meteo hourly precipitation")
        default:
            let k = map.nowcastFrame
            let t = map.forecast.nowcastT0.map { $0.addingTimeInterval(Double(k * Nowcast.frameMinutes * 60)) }
            return .cell(title: "Nowcast · \(t.map { $0.formatted(date: .omitted, time: .shortened) } ?? "")", lines: [
                "Cloud cover \(Int(num("c\(k)").rounded())) %",
                "Rain \(u.precip(num("r\(k)")))/h",
                "The model's hourly cloud and rain, moved along by its wind between hours (in-app estimate)",
            ], source: "Open-Meteo hourly wind, cloud and precipitation, advected in-app")
        }
    }
}

/// What a trip stop or a hazard on the route says when tapped on the map.
@MainActor
enum TripMapText {
    static func stop(_ s: JourneySample, trip: TripModel, units u: Units, temps: TempStyle) -> MapModel.Selection.Kind {
        let eta = s.eta.addingTimeInterval(trip.shift)
        let c = trip.condition(s, temps: temps)
        var lines = [c.label]
        if let st = trip.roadSample(s.idx)?.station {
            lines.append("RWIS \(st.name): \(RWIS.condText(st.condition))\(st.pavementF.map { ", pavement \(temps.text(($0 - 32) * 5 / 9))" } ?? "") at \(TripText.clock(st.obsTime))")
        }
        lines.append("\(u.distance(s.distM)) into the trip · ETA \(TripText.dayClock(eta))")
        lines.append("\(temps.text(s.tempC)) · precipitation \(s.precipMm.map { "\(u.precip($0))/h" } ?? "—") · gusts \(u.speed(s.gustKmh.map { $0 / 3.6 }))")
        return .cell(title: "Trip · \(TripText.clock(eta))", lines: lines, source: "Open-Meteo at ETA")
    }

    static func hazard(_ h: HazardHit, units u: Units) -> MapModel.Selection.Kind {
        var lines = ["\(h.hazard.tier.rawValue.capitalized) · valid \(TripText.dayClock(h.hazard.validFrom)) → \(TripText.dayClock(h.hazard.validTo))"]
        lines.append("You'd be inside it \(TripText.clock(h.firstEta))–\(TripText.clock(h.lastEta)) (\(u.distance(h.firstDistM))–\(u.distance(h.lastDistM)) into the trip)")
        if !h.hazard.tags.isEmpty { lines.append(h.hazard.tags.joined(separator: " · ")) }
        return .cell(title: h.hazard.plainName, lines: lines, source: h.hazard.source)
    }
}

/// The trip while its route is on the map: tap it to go back to the trip, or close it to take the route off.
private struct TripPill: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let trip = app.trip
        HStack(spacing: 0) {
            Button { app.tab = .trip } label: {
                HStack(spacing: 10) {
                    Image(systemName: "car.fill").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Trip to \(trip.to?.shortName ?? "")").font(.subheadline.weight(.semibold))
                        if let h = trip.outdated ? "Not updated for the new time yet" : TripStory.headline(trip.stretches) {
                            Text(h).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Goes back to the trip")
            Button { trip.routeOnMap = false } label: {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                    .frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Take the route off the map")
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

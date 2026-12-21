import StormScopeKit
import SwiftUI

/// The Map tab (port of src/map/FullMap.tsx's phase-3 slice): imagery, playback, tap chip, layers, pick mode.
struct MapScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var hSize
    @State private var layersOpen = false
    @State private var confirming = false

    var body: some View {
        @Bindable var map = map
        ZStack {
            WeatherMapView(
                content: content,
                reduceMotion: reduceMotion,
                onTap: { p in if !app.pickingOnMap { map.tap(p) } },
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
        .onAppear {
            map.reduceMotion = reduceMotion
            if let p = app.place { map.focusLng = p.lngLat.lng }
            if map.camera == nil, let p = app.place { map.fly(to: p.lngLat, zoom: 7) }
        }
        .onChange(of: app.place) { _, p in
            guard let p else { return }
            map.focusLng = p.lngLat.lng
            map.clearSelection()
            map.fly(to: p.lngLat, zoom: 7)
        }
        .sheet(isPresented: $layersOpen) {
            LayerMenu()
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .sheet(isPresented: $map.detailsOpen) {
            PointDetails()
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
        c.selection = map.selection
        c.camera = map.camera
        return c
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 10) {
            HStack {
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
            if map.selection != nil { PointChip() }
            if map.background != .none {
                PlaybackControl(alwaysExpanded: hSize == .regular)
            }
        }
        .padding(.bottom, 8)
    }

    private var pickOverlay: some View {
        ZStack {
            VStack {
                Text("Move the map so the cross is on your place")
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
                            await app.confirmMapPick(p)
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

// MARK: - Playback

/// One clock for the imagery. Phone: a pill (▶/❚❚ + time) that expands into the bar; iPad: always the bar.
struct PlaybackControl: View {
    @Environment(MapModel.self) private var map
    let alwaysExpanded: Bool
    @State private var now = Date()

    var body: some View {
        let ticks = map.ticks
        let expanded = alwaysExpanded || map.barExpanded
        Group {
            if ticks.isEmpty {
                pill { Text(map.background == .radar ? loadingText(map.radar) : loadingText(map.satellite)).font(.subheadline) }
            } else if expanded {
                bar(ticks)
            } else {
                pill {
                    playButton
                    Button { map.barExpanded = true } label: {
                        Text(label).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows the timeline")
                }
            }
        }
        .padding(.horizontal, 12)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = .now
            }
        }
    }

    private func loadingText<T>(_ r: Resource<T>) -> String {
        r.state == .error ? "\(map.background.title) unavailable — \(r.error ?? "")" : "Loading \(map.background.title.lowercased())…"
    }

    private var label: String {
        guard let t = map.shownTime else { return map.background == .radar ? "No radar at this time" : "—" }
        return Playback.label(t, now: now)
    }

    private var playButton: some View {
        Button { map.playing.toggle() } label: {
            Image(systemName: map.playing ? "pause.fill" : "play.fill").frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(map.playing ? "Pause" : "Play")
    }

    private func pill<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 8) { c() }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bar(_ ticks: [Date]) -> some View {
        let idx = Double(Playback.nearest(ticks, to: map.shownTime ?? map.playTime ?? ticks.last!) ?? 0)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                playButton
                Text(label).font(.subheadline.weight(.semibold)).monospacedDigit()
                if let t = map.shownTime {
                    Text(t.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if map.playTime != nil {
                    Button("Live") { map.goLive() }.font(.caption.weight(.semibold))
                }
                if !alwaysExpanded {
                    Button { map.barExpanded = false } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close timeline")
                }
            }
            Slider(value: Binding(get: { idx }, set: { map.scrub(to: Int($0.rounded())) }),
                   in: 0...Double(max(1, ticks.count - 1)), step: 1)
                .accessibilityLabel("Time")
                .accessibilityValue(label)
                .disabled(ticks.count < 2)
            ImageryScale(background: map.background, product: map.satProduct, compact: true)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
    }
}

/// The colour scale for the imagery that is on (radar: the RainViewer "universal blue" ramp).
struct ImageryScale: View {
    let background: MapModel.Background
    let product: GIBS.Product
    var compact = false

    static let radarStops: [Color] = ["#88ddff", "#0099ff", "#00ff00", "#ffff00", "#ff9900", "#ff0000", "#ff00ff"].map(Color.init(hex:))

    var body: some View {
        switch background {
        case .radar:
            HStack(spacing: 6) {
                Text("Radar · light").font(.caption2).foregroundStyle(.secondary)
                LinearGradient(colors: Self.radarStops, startPoint: .leading, endPoint: .trailing)
                    .frame(height: compact ? 6 : 10).clipShape(Capsule())
                Text("heavy / hail").font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Radar scale: light blue is light rain, red and magenta are heavy rain or hail")
        case .satellite:
            Text(product == .geocolor ? "Satellite · GeoColor: true colour by day, IR-tinted clouds at night" : "Satellite · Band 13 IR: brighter = colder, higher cloud tops")
                .font(.caption2).foregroundStyle(.secondary)
        case .none:
            EmptyView()
        }
    }
}

extension Color {
    init(hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

// MARK: - Tap chip and details

/// The chip for a tapped point: where it is relative to the place, the conditions there, and Details.
struct PointChip: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map

    var body: some View {
        if let p = map.selection {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "mappin.circle.fill").font(.title2).foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(PointText.location(p, place: app.place, units: app.units)).font(.caption).foregroundStyle(.secondary)
                    Text(PointText.headline(map.pointForecast, units: app.units)).font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                Spacer(minLength: 4)
                Button("Details") { map.detailsOpen = true }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(map.pointForecast.data == nil)
                Button { map.clearSelection() } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
            .padding(.horizontal, 12)
        }
    }
}

enum PointText {
    /// "12 mi NE of Des Moines", "at Des Moines", or the coordinates when no place is set.
    static func location(_ p: LngLat, place: Place?, units: Units) -> String {
        guard let place else { return String(format: "%.3f, %.3f", p.lat, p.lng) }
        let name = place.name.components(separatedBy: ",")[0]
        let d = Geo.haversine(place.lngLat, p)
        if d < 100 { return "at \(name)" }
        return "\(units.distance(d)) \(Geo.bearingLabel(from: place.lngLat, to: p)) of \(name)"
    }

    static func headline(_ r: Resource<PlaceForecast>, units u: Units) -> String {
        if let c = r.data?.current {
            let w = WMO.describe(c.code, isDay: c.isDay)
            return "\(u.temp(c.tempC)) · \(w.label) · wind \(c.windDirDeg.map { compass($0) + " " } ?? "")\(u.speed(c.windMs))"
        }
        if let e = r.error { return "Conditions unavailable — \(e)" }
        return "Loading conditions…"
    }
}

/// The details sheet for a tapped point: the next 24 hours there, and "Make this my place".
struct PointDetails: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let p = map.selection, let f = map.pointForecast.data {
                        Text(PointText.location(p, place: app.place, units: app.units)).foregroundStyle(.secondary)
                        Text(PointText.headline(map.pointForecast, units: app.units)).font(.title3.weight(.semibold))
                        let rain = f.hourly.prefix(24).reduce(0) { $0 + ($1.precipMm ?? 0) }
                        Text("Rain next 24 h: \(app.units.precip(rain))").font(.subheadline)
                        HourStrip(forecast: f, hours: 24, units: app.units)
                        Text(String(format: "%.4f, %.4f", p.lat, p.lng)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Text("Forecast model (Open-Meteo) · updated \(TimeText.ago(map.pointForecast.freshness?.fetchedAt))")
                            .font(.caption2).foregroundStyle(.secondary)
                        Button {
                            saving = true
                            Task {
                                await app.confirmMapPick(p)
                                saving = false
                                map.clearSelection()
                            }
                        } label: {
                            Label(saving ? "Setting…" : "Make this my place", systemImage: "mappin.and.ellipse")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(saving)
                    }
                }
                .padding()
            }
            .navigationTitle("This point")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { map.detailsOpen = false } } }
        }
    }
}

/// A compact hour strip (shared by the point details sheet).
struct HourStrip: View {
    let forecast: PlaceForecast
    let hours: Int
    let units: Units

    var body: some View {
        let tz = forecast.timeZone
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(Array(forecast.hourly.prefix(hours).enumerated()), id: \.element.time) { i, h in
                    // The "Now" card is the headline's own reading, as on the Now screen.
                    let cur = i == 0 ? forecast.current : nil
                    let w = cur.map { WMO.describe($0.code, isDay: $0.isDay) } ?? WMO.describe(h.code, isDay: h.isDay)
                    VStack(spacing: 6) {
                        Text(i == 0 ? "Now" : h.time.formatted(Date.FormatStyle(timeZone: tz).hour())).font(.caption).foregroundStyle(.secondary)
                        WeatherIcon(code: w).font(.title3).frame(height: 24)
                        Text(units.tempShort(cur?.tempC ?? h.tempC)).font(.subheadline.weight(.semibold))
                        Text(h.precipProb.map { "\(Int($0.rounded())) %" } ?? " ").font(.caption2).foregroundStyle(.blue)
                    }
                    .frame(minWidth: 44)
                }
            }
        }
    }
}

// MARK: - Layer menu

/// Background imagery (one at a time), satellite product, shaded relief, the legend for what is on, and credits.
struct LayerMenu: View {
    @Environment(MapModel.self) private var map
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var map = map
        NavigationStack {
            Form {
                Section("Background") {
                    Picker("Background", selection: $map.background) {
                        ForEach(MapModel.Background.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if map.background == .satellite {
                        Picker("Satellite image", selection: $map.satProduct) {
                            Text("GeoColor").tag(GIBS.Product.geocolor)
                            Text("Infrared").tag(GIBS.Product.ir)
                        }
                    }
                    if map.background != .none {
                        ImageryScale(background: map.background, product: map.satProduct)
                        freshness
                    }
                }
                Section {
                    Toggle("Terrain (shaded relief, tilted view)", isOn: $map.terrain)
                } footer: {
                    Text("Relief from AWS Terrain Tiles. The iOS map engine shades the terrain and tilts the view; it does not raise it in 3D.")
                }
                Section {
                    Text("Rainfall forecast, flood risk, wind & cloud, river gauges and station observations come to the map in the next phase.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Map credits") {
                    Link("Basemap: OpenFreeMap · © OpenMapTiles · © OpenStreetMap contributors", destination: URL(string: "https://openfreemap.org")!)
                    Link("Radar: RainViewer", destination: RainViewer.sourceURL)
                    Link("Satellite: NASA GIBS / NOAA GOES", destination: GIBS.sourceURL)
                    Link("Terrain: AWS Terrain Tiles", destination: URL(string: "https://registry.opendata.aws/terrain-tiles/")!)
                }
                .font(.footnote)
            }
            .navigationTitle("Map layers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder private var freshness: some View {
        switch map.background {
        case .radar:
            sourceLine(map.radar, "RainViewer", newest: map.radar.data?.frames.last { $0.kind == .past }?.time)
        case .satellite:
            sourceLine(map.satellite, map.satellite.data?.layer.label ?? "NASA GIBS", newest: map.satellite.data?.times.last)
        case .none:
            EmptyView()
        }
    }

    private func sourceLine<T>(_ r: Resource<T>, _ name: String, newest: Date?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(name) · newest frame \(newest.map { TimeText.ago($0) } ?? "—") · checked \(TimeText.ago(r.freshness?.fetchedAt))")
            if let e = r.error { Text("Last refresh failed: \(e)").foregroundStyle(.red) }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

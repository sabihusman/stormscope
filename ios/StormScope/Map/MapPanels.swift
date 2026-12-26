import StormScopeKit
import SwiftUI

// The map's panels: the playback control, the chip and details sheet for whatever was tapped, and the layer menu
// with its legends (ports of PlaybackBar.tsx, PointChip.tsx, LayerFab.tsx and Legend.tsx).

// MARK: - Playback

/// One clock for the imagery and the forecast overlay. Phone: a pill (▶/❚❚ + time) that expands into the bar; iPad: always the bar.
struct PlaybackControl: View {
    @Environment(MapModel.self) private var map
    @Environment(AppModel.self) private var app
    let alwaysExpanded: Bool

    var body: some View {
        let ticks = map.ticks
        let expanded = alwaysExpanded || map.barExpanded
        Group {
            if ticks.isEmpty {
                pill { Text(loadingText).font(.subheadline) }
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
    }

    private var loadingText: String {
        if map.background == .radar, map.radar.state == .error { return "Radar unavailable — \(map.radar.error ?? "")" }
        if map.background == .satellite, map.satellite.state == .error { return "Satellite unavailable — \(map.satellite.error ?? "")" }
        if map.background == .none, map.forecast.belowForecastZoom { return "Zoom in to play the forecast" }
        return "Loading…"
    }

    private var label: String {
        guard let t = map.shownTime else { return map.background == .radar ? "No radar at this time" : "—" }
        let l = Playback.label(t, now: map.clock)
        // Past the newest radar frame the radar has nothing to show; say so instead of a stale frame.
        if map.background == .radar, map.playTime != nil, map.radarIndex == nil { return "\(l) · no radar" }
        return l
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
        @Bindable var map = map
        let idx = Double(Playback.nearest(ticks, to: map.shownTime ?? ticks.last!) ?? 0)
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
                        .accessibilityLabel("Collapse the playback bar")
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close timeline")
                }
            }
            Slider(value: Binding(get: { idx }, set: { map.scrub(to: Int($0.rounded())) }),
                   in: 0...Double(max(1, ticks.count - 1)), step: 1)
                .accessibilityLabel("Time")
                .accessibilityValue(label)
                .disabled(ticks.count < 2)
            if map.overlay == .rainfall {
                Picker("Hours ahead", selection: $map.rainHorizon) {
                    ForEach([6, 12, 24, 48], id: \.self) { Text("\($0) h ahead").tag($0) }
                }
                .pickerStyle(.segmented)
                RampScale(title: "Rain by then", stops: Ramps.rain, units: app.units, rain: true)
            } else if map.overlay == .nowcast {
                RampScale(title: "Rain", stops: Ramps.rain, units: app.units, rain: true)
            } else {
                ImageryScale(background: map.background, product: map.satProduct, compact: true)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
    }
}

/// The key that stays on the map: what the colours of the layer on top mean, in one small line. The forecast that is on
/// comes first (it is drawn over the live picture); with none, the radar. A tap opens Map layers, where the full
/// scales are.
struct MapLegendChip: View {
    @Environment(MapModel.self) private var map
    let open: () -> Void

    private var key: (name: String, colors: [Color], low: String, high: String)? {
        let ramp = { (stops: [ColorStop]) in stops.map { $0.color.opacity(max($0.a, 0.35)) } }
        switch map.overlay {
        case .rainfall: return ("Rain total", ramp(Ramps.rain), "less", "more")
        case .flood: return ("Flood risk", ramp(Array(Ramps.flood.dropFirst())), "elevated", "severe")
        case .nowcast: return ("Rain rate", ramp(Ramps.rain), "light", "heavy")
        case .none: return map.background == .radar ? ("Radar", ImageryScale.radarStops, "light", "heavy") : nil
        }
    }

    var body: some View {
        if let k = key {
            Button(action: open) {
                HStack(spacing: 6) {
                    Text(k.name).font(.caption.weight(.semibold))
                    Text(k.low).font(.caption2).foregroundStyle(.secondary)
                    HStack(spacing: 0) {
                        ForEach(k.colors.indices, id: \.self) { Rectangle().fill(k.colors[$0]) }
                    }
                    .frame(width: 64, height: 8).clipShape(Capsule())
                    Text(k.high).font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(.regularMaterial, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Map key: \(k.name), from \(k.low) to \(k.high)")
            .accessibilityHint("Opens Map layers")
        }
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

/// A stepped colour ramp with its stop labels (rain in the user's units).
struct RampScale: View {
    let title: String
    let stops: [ColorStop]
    let units: Units
    var rain = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(rain ? "\(title) (\(units == .imperial ? "in" : "mm"))" : title).font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 2) {
                ForEach(stops.indices, id: \.self) { i in
                    let s = stops[i]
                    VStack(spacing: 2) {
                        Rectangle().fill(s.color.opacity(max(s.a, 0.08))).frame(height: 8)
                        Text(rain ? rainLabel(s) : s.label).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func rainLabel(_ s: ColorStop) -> String {
        if s.label == "trace" { return "trace" }
        guard units == .imperial else { return s.label }
        let inch = s.value / 25.4
        return inch < 0.1 ? String(format: "%.2f", inch) : String(format: "%.1f", inch) + (s.label.hasSuffix("+") ? "+" : "")
    }
}

extension ColorStop {
    var color: Color { Color(red: r / 255, green: g / 255, blue: b / 255) }
}

extension Color {
    init(hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

// MARK: - Chip and details

/// The chip for what was tapped: a point (the conditions there), a gauge, a monitor, the station or a forecast cell.
struct SelectionChip: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map

    var body: some View {
        if let s = map.selection {
            let c = SelectionText.content(s, app: app, map: map)
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: c.icon).font(.title2).foregroundStyle(c.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(c.headline).font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                Spacer(minLength: 4)
                Button("Details") { map.detailsOpen = true }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(s.kind == .point && map.pointForecast.data == nil)
                Button { map.clearSelection() } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                    .accessibilityLabel("Close")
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

@MainActor
enum SelectionText {
    struct Content {
        var icon: String
        var tint: Color
        var caption: String
        var headline: String
        var lines: [String]
        var source: String
        var updated: Date?
    }

    static func content(_ s: MapModel.Selection, app: AppModel, map: MapModel) -> Content {
        let u = app.units
        let whereText = PointText.location(s.at, place: app.place, units: u)
        switch s.kind {
        case .point:
            return Content(icon: "mappin.circle.fill", tint: .orange, caption: whereText, headline: PointText.headline(map.pointForecast, units: u, temps: app.temps),
                           lines: [], source: "Forecast model (Open-Meteo)", updated: map.pointForecast.freshness?.fetchedAt)
        case .gauge(let id):
            guard let g = map.pointData.gauge(id) else { break }
            let lines = NWPS.describe(g, units: u)
            return Content(icon: "water.waves", tint: .blue, caption: g.name, headline: lines[0], lines: Array(lines.dropFirst()),
                           source: g.sources.joined(separator: " + "), updated: map.pointData.gauges.freshness?.fetchedAt)
        case .monitor(let id):
            guard let site = map.pointData.site(id) else { break }
            let lines = monitorLines(site, place: app.place, units: u)
            let worst = Monitors.worstFresh(site)
            let cat = AQICategory.of(worst?.aqi)
            let head = worst.map { "AQI \(Int(($0.aqi ?? 0).rounded())) · \(cat?.name ?? "") (\(Monitors.parameterNames[$0.parameter] ?? $0.parameter))" } ?? "No reading in the last 2 h"
            return Content(icon: "aqi.medium", tint: .green, caption: "\(site.name) · air monitor", headline: head, lines: lines,
                           source: Monitors.credit, updated: map.pointData.monitors.freshness?.fetchedAt)
        case .station:
            guard let o = app.station.data else { break }
            var lines = ["\(app.temps.text(o.tempC)) · \(o.textDescription ?? "")"]
            if let w = o.windSpeedMs { lines.append("Wind \(o.windDirDeg.map { compass($0) + " " } ?? "")\(u.speed(w))\(o.windGustMs.map { ", gusts \(u.speed($0))" } ?? "")") }
            if let h = o.humidityPct { lines.append("Humidity \(Int(h.rounded())) %") }
            if let p = o.pressureHpa { lines.append("Pressure \(u.pressure(p))") }
            if let r = o.precip.lastHourMm { lines.append("Rain last hour \(u.precip(r))") }
            lines.append("Observed \(TimeText.readingAge(o.observedAt)) · \(u.distance(o.distanceM)) from your place")
            return Content(icon: "thermometer.medium", tint: .teal, caption: "\(o.name) (\(o.stationId))", headline: lines[0],
                           lines: Array(lines.dropFirst()), source: NWS.source, updated: app.station.freshness?.fetchedAt)
        case .cell(let title, let lines, let source):
            return Content(icon: "square.grid.3x3.fill", tint: .indigo, caption: "\(title) · \(whereText)", headline: lines.first ?? "",
                           lines: Array(lines.dropFirst()), source: source, updated: map.forecast.newestGridFetch)
        }
        return Content(icon: "questionmark.circle", tint: .gray, caption: whereText, headline: "No longer available", lines: [], source: "", updated: nil)
    }

    /// Port of describeSite: every reading with its AQI, category, raw value, time and age; stale past 2 h.
    static func monitorLines(_ s: Monitors.Site, place: Place?, units: Units) -> [String] {
        var lines = ["Measures: \(s.parameters.map { Monitors.parameterNames[$0] ?? $0 }.joined(separator: ", "))"]
        for r in s.readings {
            let cat = AQICategory.of(r.aqi)
            let name = Monitors.parameterNames[r.parameter] ?? r.parameter
            let value = (r.raw ?? 0) < 0 ? "below detection" : r.value.map { "\($0.formatted()) \(r.unit)" } ?? ""
            lines.append("\(name): \(r.aqi.map { "AQI \(Int($0.rounded())) \(cat?.name ?? "")" } ?? "no AQI")\(value.isEmpty ? "" : " · \(value)") · \(r.date.formatted(date: .omitted, time: .shortened)) · \(TimeText.readingAge(r.date))\(r.isFresh() ? "" : " (stale)")")
        }
        if s.readings.isEmpty { lines.append("No readings in the last report (offline)") }
        if let p = place { lines.append("\(units.distance(Geo.haversine(p.lngLat, s.lngLat))) from your place") }
        lines.append(s.agency)
        lines.append("Preliminary data, not fully verified (EPA AirNow)")
        return lines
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

    static func headline(_ r: Resource<PlaceForecast>, units u: Units, temps: TempStyle) -> String {
        if let c = r.data?.current {
            let w = WMO.describe(c.code, isDay: c.isDay)
            return "\(temps.text(c.tempC)) · \(w.label) · wind \(c.windDirDeg.map { compass($0) + " " } ?? "")\(u.speed(c.windMs))"
        }
        if let e = r.error { return "Conditions unavailable — \(e)" }
        return "Loading conditions…"
    }
}

/// The details sheet: for a point the next 24 hours there and "Make this my place"; for anything else its full lines.
struct SelectionDetails: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let s = map.selection {
                        let c = SelectionText.content(s, app: app, map: map)
                        Text(c.caption).foregroundStyle(.secondary)
                        Text(c.headline).font(.title3.weight(.semibold))
                        if s.kind == .point, let f = map.pointForecast.data {
                            let rain = f.hourly.prefix(24).reduce(0) { $0 + ($1.precipMm ?? 0) }
                            Text("Rain next 24 h: \(app.units.precip(rain))").font(.subheadline)
                            HourStrip(forecast: f, hours: 24, temps: app.temps)
                        }
                        ForEach(c.lines, id: \.self) { Text($0).font(.subheadline) }
                        Text(String(format: "%.4f, %.4f", s.at.lat, s.at.lng)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Text("\(c.source)\(c.updated.map { " · updated \(TimeText.ago($0))" } ?? "")").font(.caption2).foregroundStyle(.secondary)
                        Button {
                            saving = true
                            Task {
                                await app.confirmMapPick(s.at)
                                saving = false
                                map.clearSelection()
                            }
                        } label: {
                            Label(saving ? "Setting…" : "Make this my place", systemImage: "mappin.and.ellipse").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(saving)
                    }
                }
                .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { map.detailsOpen = false } } }
        }
    }

    private var title: String {
        switch map.selection?.kind {
        case .gauge: "River gauge"
        case .monitor: "Air monitor"
        case .station: "Station observation"
        case .cell: "Forecast"
        default: "This point"
        }
    }
}

/// A compact hour strip (shared by the details sheet).
struct HourStrip: View {
    let forecast: PlaceForecast
    let hours: Int
    let temps: TempStyle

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
                        StripTemp(temps: temps, c: cur?.tempC ?? h.tempC)
                        Text(h.precipProb.map { "\(Int($0.rounded())) %" } ?? " ").font(.caption2).foregroundStyle(.blue)
                    }
                    .frame(minWidth: 44)
                }
            }
        }
    }
}

// MARK: - Layer menu

/// Background imagery, one forecast overlay, the point layers, terrain, the legend for what is on, and credits.
struct LayerMenu: View {
    @Environment(MapModel.self) private var map
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var map = map
        NavigationStack {
            Form {
                Section {
                    Picker("Live picture", selection: $map.background) {
                        ForEach(MapModel.Background.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(map.background.summary).font(.subheadline).foregroundStyle(.secondary)
                    if map.background == .satellite {
                        Picker("Satellite picture", selection: $map.satProduct) {
                            Text("True colour").tag(GIBS.Product.geocolor)
                            Text("Infrared").tag(GIBS.Product.ir)
                        }
                    }
                    if map.background != .none {
                        ImageryScale(background: map.background, product: map.satProduct)
                        imageryFreshness
                    }
                } header: {
                    Text("Happening now")
                }
                Section {
                    ForEach(MapModel.Overlay.allCases) { o in overlayRow(o) }
                } header: {
                    Text("Forecast · one at a time")
                } footer: {
                    if let note = overlayNote { Text(note) }
                }
                Section {
                    pointToggle("River gauges", "Water levels within \(app.units.distance(40_000)) of your place",
                                isOn: pointBinding([.rivers]))
                    if map.points.contains(.rivers) { gaugeLegend }
                    pointToggle("Weather station", "The nearest station's latest reading", isOn: pointBinding([.station]))
                    if map.points.contains(.station), app.station.data != nil, app.station.data?.provider != .weatherGov {
                        Text("No NWS station near this place.").font(.caption).foregroundStyle(.secondary)
                    }
                    // One switch for air quality: the monitors' dots and the 25 km discs around them go together.
                    pointToggle("Air quality", "Monitor readings within \(app.units.distance(60_000)): smoke or ozone", isOn: pointBinding([.monitors, .airDiscs]))
                    if airOn {
                        Picker("Show", selection: $map.aqPollutant) {
                            Text("Smoke (PM2.5)").tag("PM2.5")
                            Text("Ozone").tag("OZONE")
                        }
                        airLegend
                    }
                } header: {
                    Text("Measured near \(app.place?.shortName ?? "your place")")
                } footer: {
                    if airOn {
                        Text("Air quality: EPA AirNow and the reporting agencies; preliminary data, not fully verified. A disc is the picked pollutant within 25 km of a monitor with a reading under two hours old; a dot is that monitor's worst reading of any pollutant. No estimate anywhere else.")
                    }
                }
                Section {
                    pointToggle("Hill shading", "Shade and tilt the map to show the terrain", isOn: $map.terrain)
                } footer: {
                    Text("Relief from AWS Terrain Tiles. The map is shaded and tilted; the ground is not raised in 3D.")
                }
                Section("Map credits") {
                    Link("Basemap: OpenFreeMap · © OpenMapTiles · © OpenStreetMap contributors", destination: URL(string: "https://openfreemap.org")!)
                    Link("Radar: RainViewer", destination: RainViewer.sourceURL)
                    Link("Satellite: NASA GIBS / NOAA GOES", destination: GIBS.sourceURL)
                    Link("Forecast: Open-Meteo", destination: OpenMeteo.sourceURL)
                    Link("Streams: USGS National Hydrography Dataset", destination: NHD.sourceURL)
                    Link("River gauges: NOAA NWPS", destination: NWPS.sourceURL)
                    Link("Air quality: EPA AirNow", destination: Monitors.sourceURL)
                    Link("Terrain: AWS Terrain Tiles", destination: URL(string: "https://registry.opendata.aws/terrain-tiles/")!)
                }
                .font(.footnote)
            }
            .navigationTitle("Map layers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var airOn: Bool { !map.points.isDisjoint(with: [.monitors, .airDiscs]) }

    /// A switch for one or more point layers that go together.
    private func pointBinding(_ layers: Set<MapModel.PointLayer>) -> Binding<Bool> {
        Binding(get: { !map.points.isDisjoint(with: layers) },
                set: { on in if on { map.points.formUnion(layers) } else { map.points.subtract(layers) } })
    }

    private func pointToggle(_ title: String, _ summary: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    /// One forecast choice: what it is called, what it shows, why it may show nothing yet, and its colours when it is on.
    private func overlayRow(_ o: MapModel.Overlay) -> some View {
        let on = map.overlay == o
        return Button { map.overlay = o } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .font(.title3).foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary)).frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(o.title).foregroundStyle(Color.primary)
                    if let d = o.summary(hours: map.rainHorizon) { Text(d).font(.subheadline).foregroundStyle(.secondary) }
                    // Forecasts are drawn only once the map is zoomed in far enough: said here, where the choice is made.
                    if o != .none, map.forecast.belowForecastZoom {
                        Text("Zoom in to see this").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                    if on { overlayLegend }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The small print for the forecast that is on.
    private var overlayNote: String? {
        switch map.overlay {
        case .none: return "Forecasts load for the map area only while one is on."
        case .rainfall: return "Open-Meteo hourly precipitation, added up from this hour. Play the timeline to see it build; the timeline also sets how many hours ahead."
        case .flood: return "A screening, not a forecast of flooding: forecast rain, ground lower than its surroundings (AWS terrain) and nearness to a mapped stream (USGS NHD, US only)."
        case .nowcast: return "Open-Meteo's hourly cloud and rain, moved along by its wind between hours (an in-app estimate). The streaks drift the way the wind is blowing."
        }
    }

    @ViewBuilder private var overlayLegend: some View {
        switch map.overlay {
        case .rainfall: RampScale(title: "Rain by the time shown", stops: Ramps.rain, units: app.units, rain: true)
        case .flood: RampScale(title: "Flood screening", stops: Array(Ramps.flood.dropFirst()), units: app.units)
        case .nowcast:
            RampScale(title: "Cloud", stops: Array(Ramps.cloud.dropFirst()), units: app.units)
            RampScale(title: "Rain rate", stops: Ramps.rain, units: app.units, rain: true)
        case .none: EmptyView()
        }
        if map.overlay != .none, let t = map.forecast.newestGridFetch {
            Text("Open-Meteo · checked \(TimeText.ago(t))\(map.forecast.lastError.map { " · last refresh failed: \($0)" } ?? "")")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var gaugeLegend: some View {
        HStack(spacing: 10) {
            ForEach([("normal", 0x22C55E), ("elevated", 0xFACC15), ("high", 0xF97316), ("flooding", 0xEF4444), ("no data", 0x94A3B8)], id: \.0) { name, c in
                HStack(spacing: 3) {
                    Circle().fill(Color(hex: String(format: "#%06x", c))).frame(width: 9, height: 9)
                    Text(name).font(.caption2)
                }
            }
        }
        sourceLine("NOAA gauges", map.pointData.gauges)
    }

    @ViewBuilder private var airLegend: some View {
        HStack(spacing: 6) {
            ForEach(AQICategory.all, id: \.rank) { c in
                RoundedRectangle(cornerRadius: 2).fill(Color(red: c.r / 255, green: c.g / 255, blue: c.b / 255)).frame(height: 8)
            }
        }
        .accessibilityLabel("AQI colours: good, moderate, unhealthy for sensitive groups, unhealthy, very unhealthy, hazardous")
        Text("Good · Moderate · Unhealthy for sensitive groups · Unhealthy · Very unhealthy · Hazardous; grey ring = no reading in 2 h").font(.caption2).foregroundStyle(.secondary)
        sourceLine("EPA AirNow monitors", map.pointData.monitors)
    }

    private func sourceLine<T>(_ name: String, _ r: Resource<T>) -> some View {
        let status: String
        if r.data != nil {
            status = "checked \(TimeText.ago(r.freshness?.fetchedAt))" + (r.error.map { " · last refresh failed: \($0)" } ?? "")
        } else if r.state == .loading {
            status = "loading…"
        } else {
            status = r.error ?? "—"
        }
        return Text("\(name) · \(status)").font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var imageryFreshness: some View {
        switch map.background {
        case .radar:
            Text("RainViewer · newest frame \(map.radar.data?.frames.last { $0.kind == .past }.map { TimeText.ago($0.time) } ?? "—") · checked \(TimeText.ago(map.radar.freshness?.fetchedAt))")
                .font(.caption).foregroundStyle(.secondary)
        case .satellite:
            Text("\(map.satellite.data?.layer.label ?? "NASA GIBS") · newest frame \(map.satellite.data?.times.last.map { TimeText.ago($0) } ?? "—") · checked \(TimeText.ago(map.satellite.freshness?.fetchedAt))")
                .font(.caption).foregroundStyle(.secondary)
        case .none:
            EmptyView()
        }
    }
}

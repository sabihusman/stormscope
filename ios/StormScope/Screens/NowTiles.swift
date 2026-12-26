import StormScopeKit
import SwiftUI

/// The Now screen's tiles (port of Tiles in src/components/NowScreen.tsx): river gauges, flood risk at the place and
/// the station. Each loads only once it is on screen, and each opens the map with its layer on.
struct NowTiles: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @State private var screenedFor: LngLat?

    var body: some View {
        VStack(spacing: 10) {
            tile(icon: "water.waves", tint: .blue, title: "River gauges", text: riversText) {
                map.points.insert(.rivers)
                app.tab = .map
            }
            .task(id: app.place?.lngLat) {
                if let p = app.place?.lngLat { await map.pointData.loadGauges(near: p) }
            }
            tile(icon: "drop.triangle", tint: .orange, title: "Flood risk", text: floodText) {
                if floodResult != nil {
                    map.overlay = .flood
                    if let p = app.place { map.fly(to: p.lngLat, zoom: 10) }
                    app.tab = .map
                } else {
                    screen()
                }
            }
            // Screened once the tile is scrolled into view (one 49-location block, terrain tiles and one stream query),
            // not on every visit to Now, as on the web.
            .onScrollVisibilityChange(threshold: 0.6) { visible in
                if visible { screen() }
            }
            tile(icon: "thermometer.medium", tint: .teal, title: "Station observation", text: stationText) {
                map.points.insert(.station)
                app.tab = .map
            }
        }
    }

    private func tile(icon: String, tint: Color, title: String, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: icon).font(.title3).foregroundStyle(tint).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the map")
    }

    /// "N NOAA gauges reporting, none high" (only gauges with a reading under 24 h, in service).
    private var riversText: String {
        let r = map.pointData.gauges
        guard r.data != nil else { return r.error.map { "Unavailable — \($0)" } ?? (r.state == .loading ? "Loading NOAA gauges…" : "NOAA river gauges near you") }
        let gs = map.pointData.gaugeList
        let reporting = gs.filter { NWPS.isCurrent($0) }
        if gs.isEmpty { return "No NOAA forecast gauges within 25 mi" }
        let flooding = reporting.filter { $0.risk == .flooding }.count
        let high = reporting.filter { $0.risk == .high || $0.risk == .elevated }.count
        let state: String
        if flooding > 0 { state = "\(flooding) flooding" } else if high > 0 { state = "\(high) high or elevated" } else { state = "none high" }
        return "\(reporting.count) NOAA gauge\(reporting.count == 1 ? "" : "s") reporting, \(state) · \(TimeText.ago(r.freshness?.fetchedAt))"
    }

    private func screen() {
        guard let p = app.place, screenedFor != p.lngLat else { return }
        screenedFor = p.lngLat
        var need = ForecastController.Need()
        need.placeFlood = true
        // One horizon for the tile, the Flood page and the map's flood layer, so they show the same screening.
        need.horizon = map.rainHorizon
        need.placeBlock = Blocks.block(at: p.lngLat, level: .fine)
        Task { await map.forecast.reconcile(need) }
    }

    private var floodResult: FloodResult? {
        guard let p = app.place else { return nil }
        return map.forecast.block(Blocks.block(at: p.lngLat, level: .fine))?.flood
    }

    /// "Low at Des Moines" once screened ("refining…" while the drainage loads).
    private var floodText: String {
        guard let p = app.place else { return "" }
        let name = p.name.components(separatedBy: ",")[0]
        let block = map.forecast.block(Blocks.block(at: p.lngLat, level: .fine))
        guard let result = block?.flood, let cell = FloodModel.cell(result, at: p.lngLat) else {
            if let e = block?.grid.error { return "Unavailable — \(e)" }
            return screenedFor == p.lngLat ? "Screening \(name)…" : "Check flood risk ›"
        }
        let label = FloodModel.label(cell.risk)
        return "\(label.prefix(1).uppercased() + label.dropFirst()) at \(name) · next \(result.horizonHours) h\(result.preliminary ? " · refining…" : "")"
    }

    private var stationText: String {
        let r = app.station
        if let o = r.data, o.provider == .weatherGov {
            return "\(app.temps.text(o.tempC)) at \(o.name), \(TimeText.readingAge(o.observedAt))"
        }
        if let n = app.stationNote { return n }
        return r.error.map { "Unavailable — \($0)" } ?? "Loading…"
    }
}

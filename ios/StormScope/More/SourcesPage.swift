import StormScopeKit
import SwiftUI

/// More › Data sources & freshness (port of SourcesPanel): when each source was last fetched, with Refresh all.
struct SourcesPage: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @State private var callsToday = 0
    @State private var lastMinute = 0
    @State private var refreshing = false

    private struct Row: Identifiable {
        var id: String { name }
        var name: String
        var state: LoadState
        var stale: Bool
        var freshness: Freshness?
        var error: String?
        var cadence: String?
        var off: String = "off / not loaded"
    }

    var body: some View {
        List {
            Section {
                Button {
                    Task { await refreshAll() }
                } label: {
                    HStack {
                        Label("Refresh all now", systemImage: "arrow.clockwise")
                        if refreshing { Spacer(); ProgressView() }
                    }
                }
                .disabled(refreshing || app.place == nil)
            } footer: {
                Text("\"Fetched\" is when the app asked; \"observed\" or \"reading\" is when the measurement itself was taken. The first never stands in for the second.")
            }
            Section {
                ForEach(rows) { r in
                    HStack(alignment: .top, spacing: 10) {
                        Circle().fill(dot(r)).frame(width: 10, height: 10).padding(.top, 5).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name)
                            if let f = r.freshness {
                                Link(f.source, destination: f.sourceURL).font(.caption)
                                Text(detail(r, f)).font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text(r.state == .loading ? "loading…" : r.error ?? r.off).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Section {
                Text("Open-Meteo budget (free tier, per IP): \(callsToday.formatted()) / 10,000 calls today from this phone · \(lastMinute) in the last minute (limit 600). Every forecast location counts as one call.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Basemap © OpenFreeMap / OpenStreetMap contributors. Terrain: AWS Terrain Tiles (Mapzen). Place search: Photon & Nominatim.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task {
            while !Task.isCancelled {
                callsToday = await OpenMeteoBudget.shared.callsToday
                lastMinute = await OpenMeteoBudget.shared.usedLastMinute
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var rows: [Row] {
        var out: [Row] = []
        func add<T>(_ name: String, _ r: Resource<T>, cadence: String? = nil, off: String = "off / not loaded") {
            out.append(Row(name: name, state: r.state, stale: r.stale, freshness: r.freshness, error: r.error, cadence: cadence, off: off))
        }
        add("Radar", map.radar, cadence: "every 5 min while shown", off: "loads while the map shows radar")
        add("Satellite (GOES)", map.satellite, cadence: "every 10 min while shown", off: "loads while the map shows satellite")
        let blocks = Array(map.forecast.blocks.values)
        let ready = blocks.filter { $0.grid.data != nil }
        let newest = ready.compactMap(\.grid.freshness?.fetchedAt).max()
        let blocksState: LoadState
        if blocks.contains(where: { $0.grid.state == .loading }) { blocksState = .loading } else if ready.isEmpty { blocksState = .idle } else { blocksState = .ready }
        out.append(Row(name: "Forecast blocks (rain / cloud / wind / flood)", state: blocksState,
                       stale: false,
                       freshness: newest.map { Freshness(fetchedAt: $0, source: "Open-Meteo (\(ready.count)/\(blocks.count) blocks)", sourceURL: OpenMeteo.sourceURL) },
                       error: blocks.compactMap(\.grid.error).first, cadence: "every 30 min while shown",
                       off: "loads with a forecast overlay or the flood screening"))
        add("River gauges (Now and the map)", map.pointData.gauges, cadence: "every 15 min while shown")
        add("River gauges (Rivers page, NOAA + USGS)", map.pointData.full, off: "loads on the Rivers page")
        add("Station", app.station)
        add("NWS alerts", app.alerts, cadence: "every 3 min")
        add("Forecast for the place (Now)", app.conditions, cadence: "on open and after 10 min away")
        add("Air monitors", map.pointData.monitors, cadence: "every 10 min while shown", off: "loads with the air-quality layers")
        if let h = app.trip.hazards.freshness {
            out.append(Row(name: "Trip hazards", state: app.trip.hazards.state, stale: false, freshness: h, error: app.trip.hazards.error, cadence: "every 2 min while Trip is open"))
        }
        return out
    }

    private func detail(_ r: Row, _ f: Freshness) -> String {
        var s = "fetched \(TimeText.ago(f.fetchedAt, now: app.now))"
        if let t = f.dataTime { s += " · data time \(TimeText.ago(t, now: app.now))" }
        if r.stale { s += " · saved from an earlier visit" }
        if let c = r.cadence { s += " · \(c)" }
        if let e = r.error { s += " · \(e)" }
        return s
    }

    private func dot(_ r: Row) -> Color {
        if r.state == .error { return .red }
        if r.stale { return .orange }
        switch r.state {
        case .ready: return .green
        case .loading: return .blue
        default: return Color(.tertiaryLabel)
        }
    }

    private func refreshAll() async {
        refreshing = true
        defer { refreshing = false }
        async let now: Void = app.refresh()
        async let radar: Void = map.background == .radar ? map.loadRadar() : ()
        async let sat: Void = map.background == .satellite ? map.loadSatellite() : ()
        if let p = app.place?.lngLat {
            async let g: Void = map.pointData.loadGauges(near: p, force: true)
            _ = await g
        }
        _ = await (now, radar, sat)
    }
}

import StormScopeKit
import SwiftUI

/// More › Rivers & gauges (port of RiversPanel): every gauge within 25 mi, NOAA's forecast points with their flood
/// stages and USGS's sites, current ones first and the stale or out-of-service ones below.
struct RiversPage: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @State private var open: RiverGauge?

    var body: some View {
        if let place = app.place {
            list(place)
                .task(id: place.lngLat) { await load(place.lngLat, force: false) }
                .refreshable { await load(place.lngLat, force: true) }
                .sheet(item: $open) { g in GaugeSheet(gauge: g, place: place) }
        } else {
            NeedsPlace(text: "Pick a place to see the river gauges near it.")
        }
    }

    private func load(_ p: LngLat, force: Bool) async {
        await map.pointData.loadFull(near: p, saved: app.savedGauges(p), save: { app.saveGauges($0, freshness: $1, at: p) }, force: force)
    }

    @ViewBuilder
    private func list(_ place: Place) -> some View {
        let r = map.pointData.full
        List {
            if let data = r.data {
                let (current, stale) = Rivers.split(data.gauges, now: app.now)
                let high = current.filter { $0.risk == .high || $0.risk == .flooding }.count
                Section {
                    if data.gauges.isEmpty {
                        Text("No stream gauges within \(app.units.distance(NWPS.radiusM)).").foregroundStyle(.secondary)
                    }
                    ForEach(current) { row($0, place) }
                } header: {
                    Text("\(current.count) current gauge\(current.count == 1 ? "" : "s") · \(high > 0 ? "\(high) high" : "none high")")
                } footer: {
                    freshness(r)
                }
                if !stale.isEmpty {
                    Section {
                        ForEach(stale) { row($0, place) }
                    } header: {
                        Text("Stale or out of service (\(stale.count))")
                    } footer: {
                        Text("No reading in the last 24 hours, or marked out of service — not in the count above.")
                    }
                }
            } else {
                Section {
                    HStack(spacing: 10) {
                        if r.error == nil { ProgressView() }
                        Text(r.error.map { "Unavailable — \($0)" } ?? "Loading gauges (NOAA and USGS)…").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func row(_ g: RiverGauge, _ place: Place) -> some View {
        Button { open = g } label: {
            HStack(alignment: .top, spacing: 10) {
                Circle().fill(g.risk.color).frame(width: 12, height: 12).padding(.top, 4)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.name).foregroundStyle(.primary)
                    Text("\(app.units.distance(Geo.haversine(place.lngLat, g.lngLat))) · \(g.sources.joined(separator: " + ")) · \(NWPS.categoryLabels[g.floodCategory] ?? g.floodCategory)")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(NWPS.describe(g, units: app.units, now: app.now).dropFirst().first ?? "No recent readings")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        // A list row, not a link: plain text colours, the whole row tappable.
        .tint(.primary)
        .accessibilityLabel("\(g.name), risk \(g.risk == .unknown ? "no data" : g.risk.rawValue)")
        .accessibilityHint("Shows the gauge's readings and flood stages")
    }

    private func freshness(_ r: Resource<Rivers.FullList>) -> some View {
        let parts = [
            r.freshness.map { "\($0.source) · updated \(TimeText.ago($0.fetchedAt, now: app.now))" },
            r.stale ? "saved from an earlier visit" : nil,
            r.state == .loading ? "refreshing…" : nil,
            r.error.map { "last refresh failed: \($0)" },
        ].compactMap { $0 }
        return Text(parts.joined(separator: " · "))
    }
}

/// One gauge's readings, flood stages and forecast, with a way to see it on the map (NOAA gauges, which the map draws).
struct GaugeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @Environment(\.dismiss) private var dismiss
    var gauge: RiverGauge
    var place: Place

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(NWPS.describe(gauge, units: app.units, now: app.now).enumerated()), id: \.offset) { _, line in
                        Text(line)
                    }
                } footer: {
                    Text("\(app.units.distance(Geo.haversine(place.lngLat, gauge.lngLat))) from \(place.name.components(separatedBy: ",")[0]) · \(gauge.sources.joined(separator: " + "))")
                }
                if gauge.lid != nil {
                    Section {
                        Button("Show on the map") {
                            map.points.insert(.rivers)
                            map.fly(to: gauge.lngLat, zoom: 11)
                            map.selectFeature(.init(at: gauge.lngLat, kind: .gauge(gauge.id)))
                            app.tab = .map
                            dismiss()
                        }
                    }
                }
                Section {
                    if let lid = gauge.lid, let url = URL(string: "https://water.noaa.gov/gauges/\(lid.lowercased())") {
                        Link("NOAA gauge page", destination: url)
                    }
                    if let id = gauge.usgsId, let url = URL(string: "https://waterdata.usgs.gov/monitoring-location/\(id)/") {
                        Link("USGS site page", destination: url)
                    }
                }
            }
            .navigationTitle(gauge.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .followsEclipse()
    }
}

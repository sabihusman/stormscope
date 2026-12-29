import StormScopeKit
import SwiftUI

/// More (port of src/components/MoreScreen.tsx): reference pages for the place, settings and credits, each with a
/// one-line summary, and "Forget my location" at the foot.
struct MoreScreen: View {
    enum Page: String, CaseIterable, Identifiable, Hashable {
        case flood, rivers, station, places, settings, sources, help, about
        var id: String { rawValue }
        var title: String {
            switch self {
            case .flood: "Flood risk"
            case .rivers: "Rivers & gauges"
            case .station: "Station observations"
            case .places: "Saved places"
            case .settings: "Settings"
            case .sources: "Data sources & freshness"
            case .help: "What am I looking at?"
            case .about: "About / Credits"
            }
        }
        var icon: String {
            switch self {
            case .flood: "drop.triangle"
            case .rivers: "water.waves"
            case .station: "thermometer.medium"
            case .places: "star"
            case .settings: "gearshape"
            case .sources: "info.circle"
            case .help: "questionmark.circle"
            case .about: "c.circle"
            }
        }
    }

    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @State private var path: [Page] = []
    @State private var confirmForget = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(Page.allCases) { p in
                        NavigationLink(value: p) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.title)
                                    Text(subtitle(p)).font(.footnote).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: p.icon).foregroundStyle(.tint)
                            }
                        }
                    }
                }
                if hasAnyPlace {
                    Section {
                        Button("Forget my location and recent places", role: .destructive) { confirmForget = true }
                    } footer: {
                        Text("Clears the place, the saved and recent places, recent trip destinations and the plans you typed on this device. Units and other settings stay.")
                    }
                }
            }
            .navigationTitle("More")
            .navigationDestination(for: Page.self) { page in
                Group {
                    switch page {
                    case .flood: FloodPage()
                    case .rivers: RiversPage()
                    case .station: StationPage()
                    case .places: SavedPlacesPage()
                    case .settings: SettingsPage { path.append(.sources) }
                    case .sources: SourcesPage()
                    case .help: HelpPage()
                    case .about: AboutPage()
                    }
                }
                .navigationTitle(page.title)
                .navigationBarTitleDisplayMode(.inline)
            }
            .confirmationDialog("Forget your location and recent places?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { app.forgetPlaces() }
            } message: {
                Text("The place, the saved and recent places, recent trip destinations and the plans you typed on this device are cleared. Your calendar is not changed. Units and other settings stay. The phone's own location permission is not changed.")
            }
        }
    }

    private var hasAnyPlace: Bool {
        app.place != nil || !app.recentPlaces.isEmpty || !app.savedPlaces.isEmpty || !app.trip.recentDests.isEmpty
    }

    private func subtitle(_ p: Page) -> String {
        switch p {
        case .flood: return "Screening for a place: rain + terrain + drainage"
        case .rivers:
            let r = map.pointData.gauges
            guard r.data != nil else { return r.state == .loading ? "Loading gauges…" : "Gauges and flood stages nearby" }
            let noaa = map.pointData.gaugeList.filter { NWPS.isCurrent($0, now: app.now) }
            let high = noaa.filter { $0.risk == .high || $0.risk == .flooding }.count
            return high > 0 ? "\(high) of \(noaa.count) reporting NOAA gauges high" : "\(noaa.count) NOAA gauges reporting"
        case .station:
            if let o = app.station.data { return "\(o.name) · \(TimeText.ago(o.observedAt, now: app.now))" }
            if let n = app.stationNote { return n }
            return app.station.state == .loading ? "Loading station…" : "not loaded"
        case .places:
            return app.savedPlaces.isEmpty ? "Keep places and switch between them in one tap" : "\(app.savedPlaces.count) saved · switch, share or remove"
        case .settings:
            return "\(app.units == .imperial ? "Imperial" : "Metric") · \(app.temps.name) · \(app.rememberPlace ? "place remembered" : "place not remembered")"
        case .sources: return "\(app.checkedLine.map { "\($0) · " } ?? "")when each source was last fetched"
        case .help: return "River gauge colours, wind streaks, air-quality discs"
        case .about: return "Map and data sources, with credits"
        }
    }
}

/// A short "Pick a place" state for pages that need one.
struct NeedsPlace: View {
    @Environment(AppModel.self) private var app
    var text: String
    var body: some View {
        ContentUnavailableView {
            Label("No place yet", systemImage: "mappin.slash")
        } description: {
            Text(text)
        } actions: {
            Button("Pick a place") { app.pickerOpen = true }.buttonStyle(.borderedProminent)
        }
    }
}

extension RiverGauge.Risk {
    /// The gauge colours of the map and the legend.
    var color: Color {
        switch self {
        case .normal: Color(hex: "#22c55e")
        case .elevated: Color(hex: "#facc15")
        case .high: Color(hex: "#f97316")
        case .flooding: Color(hex: "#ef4444")
        case .unknown: Color(hex: "#94a3b8")
        }
    }
}

import StormScopeKit
import SwiftUI

/// More › Flood risk (port of FloodPanel in src/components/Panels.tsx): the screening at the place, why, the horizon,
/// the cells around it by band, the map layer switch and how it is scored.
struct FloodPage: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map

    var body: some View {
        if let place = app.place {
            content(place)
                .task(id: "\(place.lngLat.lat),\(place.lngLat.lng),\(map.rainHorizon)") { await screen(place) }
        } else {
            NeedsPlace(text: "Pick a place to screen it for flood risk.")
        }
    }

    private func screen(_ place: Place) async {
        var need = ForecastController.Need()
        need.placeFlood = true
        need.horizon = map.rainHorizon
        need.placeBlock = Blocks.block(at: place.lngLat, level: .fine)
        await map.forecast.reconcile(need)
    }

    @ViewBuilder
    private func content(_ place: Place) -> some View {
        let block = map.forecast.block(Blocks.block(at: place.lngLat, level: .fine))
        let result = block?.flood
        let here = FloodModel.cell(result, at: place.lngLat)
        let name = place.name.components(separatedBy: ",")[0]
        let u = app.units
        List {
            if let result, let here {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(word(here.risk)).font(.largeTitle.weight(.semibold)).foregroundStyle(riskColor(here.risk))
                            Text("at \(name)").font(.headline)
                        }
                        Text(summaryLine(here, result, u)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    LabeledContent("Rain", value: "\(u.precip(here.rain)) in the next \(result.horizonHours) h")
                    LabeledContent("Ground height", value: groundText(here, u))
                    LabeledContent("Nearest mapped stream", value: streamText(here, result, u))
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(why(here, name: name, u))
                        Text("Indicative screening, not an official flood warning · computed \(TimeText.ago(result.computedAt, now: app.now))\(note(result))")
                    }
                }
                Section("Rain horizon") {
                    Picker("Rain horizon", selection: Binding(get: { map.rainHorizon }, set: { map.rainHorizon = $0 })) {
                        ForEach([6, 12, 24, 48], id: \.self) { Text("next \($0) h").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Section {
                    HStack {
                        ForEach(counts(result), id: \.label) { c in
                            VStack(spacing: 2) {
                                HStack(spacing: 4) {
                                    Circle().fill(c.color).frame(width: 8, height: 8)
                                    Text(c.label.capitalized).font(.caption)
                                }
                                Text("\(c.n)").font(.title3.weight(.semibold))
                                Text("cells").font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityElement(children: .combine)
                        }
                    }
                } header: {
                    Text("Around \(name) (≈\(u.distance(55_000)) box)")
                }
                Section {
                    Toggle("Flood layer on map", isOn: Binding(get: { map.overlay == .flood }, set: { map.overlay = $0 ? .flood : .none }))
                    if map.overlay == .flood {
                        Button("Open the map") {
                            map.fly(to: place.lngLat, zoom: 10)
                            app.tab = .map
                        }
                    }
                }
                Section("How this is scored") {
                    Text(method(result, u)).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section {
                    HStack(spacing: 10) {
                        if block?.grid.error == nil { ProgressView() }
                        Text(block?.grid.error.map { "Unavailable — \($0)" } ?? "Computing terrain, drainage and rainfall for this place…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func word(_ risk: Double) -> String {
        let l = FloodModel.label(risk)
        return l.prefix(1).uppercased() + l.dropFirst()
    }

    private func riskColor(_ risk: Double) -> Color {
        switch FloodModel.label(risk) {
        case "severe": Color(hex: "#dc2626")
        case "high": Color(hex: "#f97316")
        case "elevated": Color(hex: "#ca8a04")
        default: .primary
        }
    }

    private func summaryLine(_ c: FloodCell, _ r: FloodResult, _ u: Units) -> String {
        let ground = abs(c.relElevation) < 2
            ? "level with the surrounding \(u.distance(16_100))"
            : "\(c.relElevation < 0 ? "low ground" : "high ground"): \(u.height(abs(c.relElevation))) \(c.relElevation < 0 ? "below" : "above") the average of the surrounding \(u.distance(16_100))"
        return "\(u.precip(c.rain)) rain next \(r.horizonHours) h · \(ground)\(c.drainageDistM.map { " · \(u.distance($0)) to a mapped stream" } ?? "")"
    }

    private func groundText(_ c: FloodCell, _ u: Units) -> String {
        abs(c.relElevation) < 2 ? "level with nearby ground" : "about \(u.height(abs(c.relElevation))) \(c.relElevation < 0 ? "lower" : "higher") than the average nearby ground"
    }

    private func streamText(_ c: FloodCell, _ r: FloodResult, _ u: Units) -> String {
        if let d = c.drainageDistM { return "\(u.distance(d)) away" }
        return r.drainageAvailable ? "none within the screened area" : "drainage data not available here"
    }

    private func why(_ c: FloodCell, name: String, _ u: Units) -> String {
        let area = u.distance(16_100)
        if abs(c.relElevation) < 2 {
            return "\(name) sits level with the land around it: \"surroundings\" means the average elevation of the \(area) around the place. Level ground neither sheds nor collects water, so the figure neither raises nor lowers the risk."
        }
        if c.relElevation < 0 {
            return "\"Surroundings\" means the average elevation of the \(area) around the place; \(name) sits \(u.height(abs(c.relElevation))) below it. Rain runs downhill and collects on low ground, so a place this far below its surroundings floods more easily — that is why the figure raises the risk."
        }
        return "\"Surroundings\" means the average elevation of the \(area) around the place; \(name) sits \(u.height(c.relElevation)) above it. Rain runs off high ground rather than collecting on it, so the figure lowers the risk."
    }

    /// The note after "computed …": still refining, or drainage not available (terrain + rain only).
    private func note(_ r: FloodResult) -> String {
        if r.preliminary { return " · refining… (rain only while the terrain and drainage data load)" }
        if r.drainageAvailable { return "" }
        return " · drainage not available here — terrain + rain only"
    }

    private struct Count { var label: String; var color: Color; var n: Int }

    /// Cells per band above "low", as in the web's three tiles.
    private func counts(_ r: FloodResult) -> [Count] {
        let stops = Array(Ramps.flood.dropFirst())
        return stops.enumerated().map { i, s in
            let upper = i + 1 < stops.count ? stops[i + 1].value : .infinity
            return Count(label: s.label, color: s.color, n: r.cells.filter { $0.risk >= s.value && $0.risk < upper }.count)
        }
    }

    private func method(_ r: FloodResult, _ u: Units) -> String {
        "Cells of ≈\(u.distance(2300)) from: forecast rainfall over the horizon (Open-Meteo), elevation relative to the surroundings (AWS terrain tiles) and geodesic distance to mapped drainage (\(r.drainageAvailable ? "\(r.flowlineCount) USGS NHD flowlines" : "not available here — terrain + rain only")). Rain gates everything; terrain and drainage modulate it. The horizon is the same as the map's rain timeline. Drainage for a place is saved on this device for 30 days."
    }
}

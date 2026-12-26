import StormScopeKit
import SwiftUI

/// More › Station observations (port of StationPanel): the nearest NWS station's latest reading, its age first.
struct StationPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let r = app.station
        if app.place == nil {
            NeedsPlace(text: "Pick a place to see the nearest station's observations.")
        } else if let o = r.data {
            content(o, r)
                .refreshable { await app.refresh() }
        } else {
            ContentUnavailableView {
                Label(app.stationNote ?? (r.state == .loading ? "Finding the nearest station…" : "No observation"), systemImage: "thermometer.medium")
            } description: {
                if let e = r.error { Text(e) }
            }
        }
    }

    private func content(_ o: StationObs, _ r: Resource<StationObs>) -> some View {
        let u = app.units
        let measured = o.provider == .weatherGov ? "measured" : "model"
        return List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Observed \(TimeText.ago(o.observedAt, now: app.now)) (\(o.observedAt.formatted(date: .omitted, time: .shortened)))\(o.provider == .weatherGov ? " at \(o.stationId)" : " (model analysis)")")
                        .font(.headline)
                    Text("\(o.name)\(o.provider == .weatherGov ? " · \(u.distance(o.distanceM)) from your place" : " · no station nearby")")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let t = o.textDescription, !t.isEmpty { Text(t).font(.subheadline) }
                }
                .accessibilityElement(children: .combine)
            } footer: {
                Text(fetchedLine(r))
            }
            Section {
                LabeledContent("Temperature · \(measured)", value: app.temps.text(o.tempC))
                LabeledContent("Wind · \(measured)") {
                    VStack(alignment: .trailing) {
                        Text(wind(o, u))
                        if let d = o.windDirDeg, let s = o.windSpeedMs, s >= 0.3 {
                            Text("\(Int(d.rounded()))° (\(compass(d)))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Humidity", value: o.humidityPct.map { "\(Int($0.rounded())) %" } ?? "—")
                LabeledContent("Pressure") {
                    VStack(alignment: .trailing) {
                        Text(u.pressure(o.pressureHpa))
                        if let t = o.pressureTrendHpa3h {
                            Text("\(trend(t)) over 3 h").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                let p = o.precip
                if p.lastHourMm == nil && p.last3hMm == nil && p.last6hMm == nil && p.last24hMm == nil {
                    Text("Not reported by this station (usually means none fell)").foregroundStyle(.secondary)
                }
                LabeledContent("Last hour", value: u.precip(p.lastHourMm))
                LabeledContent("Last 3 h", value: u.precip(p.last3hMm))
                LabeledContent("Last 6 h", value: u.precip(p.last6hMm))
                if p.last24hMm != nil { LabeledContent("Last 24 h", value: u.precip(p.last24hMm)) }
            } header: {
                Text("Precipitation totals")
            } footer: {
                Text("The app fetches when it opens, on a place change and when you pull to refresh; the station itself reports about once an hour, so the observation can be older than the last fetch.")
            }
        }
    }

    private func trend(_ hpa: Double) -> String {
        if hpa > 0.5 { return "↑ rising" }
        if hpa < -0.5 { return "↓ falling" }
        return "→ steady"
    }

    private func fetchedLine(_ r: Resource<StationObs>) -> String {
        var s = "Data fetched \(TimeText.ago(r.freshness?.fetchedAt, now: app.now))"
        if let src = r.freshness?.source { s += " from \(src)" }
        if r.stale { s += " · saved from an earlier visit" }
        if let e = r.error { s += " · last fetch failed: \(e)" }
        return s
    }

    /// "12 mph, gusts 20 mph from NW", or "Calm" (port of windLabel in src/lib/wind.ts).
    private func wind(_ o: StationObs, _ u: Units) -> String {
        guard let s = o.windSpeedMs else { return "—" }
        if s < 0.3 && (o.windGustMs ?? 0) <= 1 { return "Calm" }
        let gust = o.windGustMs.flatMap { $0 > s ? ", gusts \(u.speed($0))" : nil } ?? ""
        return "\(u.speed(s))\(gust)\(o.windDirDeg.map { " from \(compass($0))" } ?? "")"
    }
}

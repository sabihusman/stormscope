import StormScopeKit
import SwiftUI

/// Behind the one sentence: the numbers for that hour, the drive part by part, the alerts, and what was not checked.
struct MomentSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(MapModel.self) private var map
    @Environment(\.dismiss) private var dismiss
    let t: Date

    var body: some View {
        NavigationStack {
            List {
                if let day = app.day.shown?.day {
                    let m = day.timeline.moment(t)
                    let a = day.advice(at: t)
                    Section(a.kicker) {
                        Text(a.head).font(.headline)
                        if !a.body.isEmpty { Text(a.body).font(.subheadline) }
                    }
                    if let l = m.leg, l.mode == .drive { drive(l, day) }
                    outside(m.place, day)
                    if !day.gaps.isEmpty {
                        Section("Not checked") { ForEach(day.gaps, id: \.self) { Text($0.prefix(1).uppercased() + $0.dropFirst()) } }
                    }
                    if !day.checking.isEmpty {
                        Section("Still checking") { ForEach(day.checking, id: \.self) { Text($0.prefix(1).uppercased() + $0.dropFirst()) } }
                    }
                    Section {
                        Button { openMap(m.place) } label: { Label("Radar near \(m.place.name.components(separatedBy: ",")[0])", systemImage: "map") }
                        if Day.key(m.place.lngLat) == Day.key(day.timeline.home.lngLat) {
                            NavigationLink { NowScreen() } label: { Label("Hourly, 7 days and alerts", systemImage: "cloud.sun") }
                        }
                    } footer: {
                        Text("\(app.day.sourceLine(now: app.now)). Hours after now are a forecast.")
                    }
                }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func openMap(_ p: Place) {
        app.tab = .map
        map.fly(to: p.lngLat, zoom: 9)
        dismiss()
    }

    @ViewBuilder private func outside(_ p: Place, _ day: Day) -> some View {
        let u = app.units
        Section("Outside in \(p.name.components(separatedBy: ",")[0]), \(app.day.clock(t))") {
            if let h = day.forecast(p)?.hour(at: t) {
                let w = WMO.describe(h.code, isDay: h.isDay)
                LabeledContent("Sky") { HStack(spacing: 6) { WeatherIcon(code: w).accessibilityHidden(true); Text(w.label) } }
                LabeledContent("Temperature", value: app.temps.text(h.tempC))
                LabeledContent("Feels like", value: app.temps.text(h.apparentC))
                LabeledContent("Chance of rain or snow", value: h.precipProb.map { "\(Int($0.rounded())) %" } ?? "No forecast")
                LabeledContent("Amount in the hour", value: h.precipMm.map { u.precip($0) } ?? "No forecast")
                LabeledContent("Wind", value: "\(u.speed(h.windMs)), gusts \(u.speed(h.gustMs))")
                if let f = day.forecast(p) { HourStrip(forecast: f, hours: 24, temps: app.temps) }
            } else {
                Text("The forecast for this time could not be read.").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func drive(_ l: DayLeg, _ day: Day) -> some View {
        if case .ready(let c)? = day.drives[l.id] {
            Section {
                ForEach(c.option.stretches) { s in
                    HStack {
                        Image(systemName: TripText.symbol(s.condition, isDay: true)).frame(width: 26).foregroundStyle(s.severity >= .hazardous ? DayColors.bad : .secondary)
                        Text(s.title)
                        Spacer()
                        Text("\(app.day.clock(s.start)) to \(app.day.clock(s.end))").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                ForEach(c.option.alerts) { h in Label("\(h.event), until \(day.when(h.validTo))", systemImage: "exclamationmark.triangle.fill").foregroundStyle(DayColors.bad) }
            } header: {
                Text("Along the drive")
            } footer: {
                Text("The forecast for where you would be at each time, read \(TimeText.ago(c.checkedAt, now: app.now)). \(l.estimated ? "The travel time is an estimate." : "Travel time without traffic.") \(DriveForecast.sensorsCount(for: l.depart, now: .now) ? "" : "Road sensors only report now, so they are not used for this drive yet.")")
            }
        }
    }
}

/// The weather page for the place, opened from the day.
struct PlaceWeather: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            NowScreen().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

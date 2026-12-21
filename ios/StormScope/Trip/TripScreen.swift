import StormScopeKit
import SwiftUI

/// Trip (port of src/components/TripScreen.tsx and JourneyPanel.tsx): from the place to a destination, leaving now or
/// later — hazards first, then the arrival, the conditions along the way at the time you will be there, and the road
/// sensors.
struct TripScreen: View {
    @Environment(AppModel.self) private var app
    @State private var detail: JourneySample?

    var body: some View {
        let trip = app.trip
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if app.place == nil {
                        Card {
                            Text("The trip starts from your place.")
                            Button("Pick a place") { app.pickerOpen = true }.buttonStyle(.borderedProminent)
                        }
                    } else {
                        if let r = trip.route, Journey.isCapped(r) {
                            Card(tint: .orange) {
                                (Text("Over 24 h of driving (\(TripText.duration(r.durationS))). ").bold()
                                    + Text("The forecast covers the first 24 h; the arrival card shows the 24 h mark. Plan one driving day at a time."))
                                    .font(.subheadline)
                            }
                        }
                        Endpoints()
                        if trip.to != nil {
                            DepartureCard()
                            RouteCard()
                            WeatherSections(detail: $detail)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if trip.routes.data != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        @Bindable var trip = trip
                        Toggle("Route on map", isOn: $trip.routeOnMap).toggleStyle(.button).controlSize(.small)
                    }
                    if trip.routeOnMap {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Map") { app.tab = .map }
                        }
                    }
                }
            }
            .sheet(item: $detail) { s in
                SampleDetails(sample: s).presentationDetents([.medium]).followsEclipse()
            }
            // Alerts change quickly: re-checked every 2 min while the Trip screen is open.
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(120))
                    await trip.recheckHazards()
                }
            }
        }
    }
}

// MARK: - From / To

private struct Endpoints: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var results: [GeoResult] = []
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        let trip = app.trip
        Card {
            LabeledContent("From") { Text(app.place?.name ?? "").bold().lineLimit(1) }
            Divider()
            if let to = trip.to {
                HStack {
                    Text("To").foregroundStyle(.secondary)
                    Text(to.name).bold().lineLimit(1)
                    Spacer()
                    Button("Change") {
                        trip.clear()
                        query = ""
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            } else {
                Text("To").font(.caption).foregroundStyle(.secondary)
                TextField("Destination: town, city or ZIP", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    if searching && results.isEmpty {
                        HStack { ProgressView(); Text("Searching…").foregroundStyle(.secondary) }
                    } else if let error {
                        Text("Search unavailable — \(error)").font(.footnote).foregroundStyle(.secondary)
                    } else if results.isEmpty {
                        Text("No towns or cities match “\(query)”").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(results) { r in
                        Button {
                            trip.setDestination(Place(name: "\(r.name), \(r.detail.components(separatedBy: ", ").first ?? "")", lngLat: r.lngLat, source: .search),
                                                from: app.place?.lngLat)
                            query = ""
                        } label: {
                            VStack(alignment: .leading) {
                                Text(r.name)
                                Text(r.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 2)
                    }
                }
                Button {
                    app.startDestinationPick()
                } label: {
                    Label("Pick the destination on the map", systemImage: "map")
                }
                .buttonStyle(.bordered).controlSize(.small)
                if !trip.recentDests.isEmpty && query.isEmpty {
                    Text("Recent destinations").font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(trip.recentDests, id: \.name) { d in
                                HStack(spacing: 4) {
                                    Button(d.name.components(separatedBy: ",")[0]) { trip.setDestination(d, from: app.place?.lngLat) }
                                    Button { trip.removeRecent(d.name) } label: { Image(systemName: "xmark").font(.caption2) }
                                        .accessibilityLabel("Remove \(d.name) from recent destinations")
                                        .accessibilityLabel("Remove \(d.name) from recent destinations")
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
        .task(id: query) { await search() }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            results = []
            return
        }
        searching = true
        error = nil
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        defer { searching = false }
        do {
            let r = try await Geocode.search(q)
            if !Task.isCancelled { results = r }
        } catch {
            if !Task.isCancelled { self.error = describeError(error) }
        }
    }
}

// MARK: - Departure

private struct DepartureCard: View {
    @Environment(AppModel.self) private var app
    @State private var custom = false
    @State private var picked = Date()

    private static let chips: [(String, TimeInterval?)] = [("Now", nil), ("+30 min", 1800), ("+1 h", 3600), ("+2 h", 7200)]

    var body: some View {
        let trip = app.trip
        Card {
            Text("Leave").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(Self.chips, id: \.0) { label, offset in
                    chip(label, on: !custom && active == label) {
                        custom = false
                        trip.setDeparture(offset.map { Date().addingTimeInterval($0) })
                    }
                }
                chip("Pick…", on: custom) {
                    custom = true
                    picked = trip.departureTime
                }
            }
            if custom {
                DatePicker("Departure", selection: $picked, in: Date().addingTimeInterval(-3600)...Date().addingTimeInterval(6 * 86400))
                    .onChange(of: picked) { _, d in trip.setDeparture(d) }
                Text("Multi-day trips: plan one journey per driving day — overnight stops aren't modelled.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            (Text("Leave · \(leaveLabel) · ") + Text(TripText.dayClock(trip.departureTime)).bold())
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// How the summary line names the departure: the matching chip, or "picked" for any other time.
    private var leaveLabel: String {
        if custom { return "picked" }
        guard let label = active else { return "picked" }
        return label == "Now" ? "now" : label
    }

    /// The chip the departure matches (within 90 s), if any.
    private var active: String? {
        guard let d = app.trip.departure else { return "Now" }
        return Self.chips.first { $0.1.map { abs(Date().addingTimeInterval($0).timeIntervalSince(d)) < 90 } ?? false }?.0
    }

    private func chip(_ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(.bordered)
            .tint(on ? .accentColor : .secondary)
            .controlSize(.small)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Route

private struct RouteCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let trip = app.trip
        if let r = trip.route, let set = trip.routes.data {
            Card {
                Text("\(app.units.distance(r.distanceM)) · \(TripText.duration(r.durationS))").font(.headline)
                Text("\(r.summary) · via \(set.engine == .valhalla ? "Valhalla" : "OSRM")\(set.fallbackReason.map { " · \($0)" } ?? "") · ETAs are estimates without traffic (±5–10 min)")
                    .font(.caption).foregroundStyle(.secondary)
                if set.routes.count > 1 {
                    Picker("Route", selection: Binding(get: { trip.selected }, set: { trip.select($0) })) {
                        ForEach(set.routes.indices, id: \.self) { i in
                            Text("\(i == 0 ? "Fastest" : "Alt \(i)") · \(TripText.duration(set.routes[i].durationS))").tag(i)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
        } else if trip.routes.state == .loading {
            Card { HStack { ProgressView(); Text("Routing…").foregroundStyle(.secondary) } }
        } else if let e = trip.routes.error {
            Card { Text("Route unavailable: \(e)").foregroundStyle(.red) }
        }
    }
}

// MARK: - Weather, hazards, road

private struct WeatherSections: View {
    @Environment(AppModel.self) private var app
    @Binding var detail: JourneySample?

    var body: some View {
        let trip = app.trip
        let u = app.units
        if trip.route != nil, trip.weather.data == nil {
            Card {
                if let e = trip.weather.error {
                    Text("Forecast unavailable: \(e)").foregroundStyle(.red)
                } else {
                    HStack { ProgressView(); Text("Fetching the forecast at every point of the route…").foregroundStyle(.secondary) }
                }
            }
        }
        if let w = trip.weather.data, let r = trip.route, let to = trip.to, let last = w.samples.last {
            HazardsCard()
            let lastCond = trip.condition(last, units: u)
            let arrival = trip.departureTime.addingTimeInterval(r.durationS)
            Card(tint: TripText.color(lastCond.severity)) {
                Text(Journey.isCapped(r) ? "At the 24 h mark (arrive \(to.name.components(separatedBy: ",")[0]) \(TripText.dayClock(arrival)))" : "Arrive \(to.name.components(separatedBy: ",")[0])")
                    .font(.caption).foregroundStyle(.secondary)
                Text(TripText.dayClock(Journey.isCapped(r) ? last.eta.addingTimeInterval(trip.shift) : arrival)).font(.title2.bold())
                Label("\(lastCond.label) · \(u.temp(last.tempC))\(last.precipMm.map { $0 > 0 ? " · \(u.precip($0))/h" : "" } ?? "")",
                      systemImage: TripText.symbol(lastCond, isDay: last.isDay))
                    .font(.subheadline)
            }
            let worst = w.samples.dropFirst().reduce(trip.condition(w.samples[0], units: u)) { acc, s in
                let c = trip.condition(s, units: u)
                return c.severity > acc.severity ? c : acc
            }
            Label("Worst along the way: \(worst.label)", systemImage: TripText.symbol(worst, isDay: true))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TripText.color(worst.severity))
            if trip.shift != 0 && trip.weather.state == .loading {
                Text("Updating the forecast for the new departure… times below already follow it.").font(.caption).foregroundStyle(.secondary)
            }
            Card {
                Text("Along the way").font(.headline)
                ForEach(Journey.thin(w.samples, max: 14)) { s in
                    let c = trip.condition(s, units: u)
                    Button { detail = shifted(s) } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(TripText.color(c.severity)).frame(width: 4, height: 30)
                            Text(s.eta.addingTimeInterval(trip.shift).formatted(date: .omitted, time: .shortened))
                                .font(.subheadline.monospacedDigit()).frame(width: 74, alignment: .leading)
                            Image(systemName: TripText.symbol(c, isDay: s.isDay)).foregroundStyle(TripText.color(c.severity)).frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.label).font(.subheadline).lineLimit(2)
                                Text(stripDetail(s, u)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Text(u.distance(s.distM)).font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Details at \(s.eta.addingTimeInterval(trip.shift).formatted(date: .omitted, time: .shortened)): \(c.label)")
                }
                Text("\(w.samples.count > 14 ? "14 sampled stops from \(w.samples.count) forecast points" : "\(w.samples.count) stops, one forecast point each") · \(w.provider) · fetched \(TimeText.ago(w.fetchedAt)) · 15-minutely where HRRR / ICON-D2 / AROME cover")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            RoadCard()
        }
    }

    private func shifted(_ s: JourneySample) -> JourneySample {
        var x = s
        x.eta = s.eta.addingTimeInterval(app.trip.shift)
        return x
    }

    private func stripDetail(_ s: JourneySample, _ u: Units) -> String {
        var t = u.temp(s.tempC)
        if let p = s.precipMm, p > 0 { t += " · \(u.precip(p))/h" }
        if let g = s.gustKmh, g >= 40 { t += " · gusts \(u.speed(g / 3.6))" }
        if s.minutely { t += " · 15-min" }
        return t
    }
}

/// Never says "clear": every source reports its own status, and anything unavailable is said so.
private struct HazardsCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let r = app.trip.hazards
        Card {
            Text("Hazards on this route").font(.headline)
            if let d = r.data {
                let sum = HazardEngine.summarize(d)
                Text(sum.headline).font(.subheadline.weight(.semibold)).foregroundStyle(tone(sum.tone))
                ForEach(d.hits, id: \.hazard.id) { hitRow($0) }
                if !d.nearby.isEmpty {
                    DisclosureGroup(d.nearby.count == 1 ? "1 product overlaps the corridor but not at your ETA" : "\(d.nearby.count) products overlap the corridor but not at your ETA") {
                        ForEach(d.nearby, id: \.hazard.id) { n in
                            Text("\(n.hazard.event) — \(n.reason == .expiredBeforeEta ? "expired before you would get there" : "starts after you would have passed") (valid \(TripText.clock(n.hazard.validFrom))–\(TripText.clock(n.hazard.validTo)))")
                                .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(.footnote)
                }
                if !d.unresolved.isEmpty {
                    Text("\(d.unresolved.count) zone-based product(s) could not be placed on the map and were not checked.").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    sourceLine("NWS warnings / advisories", d.warnings)
                    sourceLine("SPC watches", d.watches)
                    sourceLine("SPC outlooks (Day 1–3)", d.outlooks)
                }
                Text("Checked \(TimeText.ago(d.evaluatedAt)) · a stop counts when it is inside a polygon (or within \(app.units.distance(5000)) of its edge) and its ETA is inside that polygon's own validity window.")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if r.state == .loading {
                HStack { ProgressView(); Text("Checking warnings, watches and SPC outlooks along the route…").font(.subheadline).foregroundStyle(.secondary) }
            } else {
                Text(r.error.map { "Hazard check failed: \($0) — this is not an all-clear." } ?? "Waiting for the route forecast…")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func hitRow(_ h: HazardHit) -> some View {
        let color: Color = switch h.hazard.tier {
        case .warning: .red
        case .watch: .orange
        case .advisory: .yellow
        case .outlook: .purple
        case .statement: .gray
        }
        return HStack(alignment: .top, spacing: 8) {
            Text(h.hazard.tier.rawValue.capitalized).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                .background(color.opacity(0.2), in: Capsule()).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                (Text(h.hazard.event).bold() + Text(h.hazard.tags.isEmpty ? "" : " · \(h.hazard.tags.joined(separator: " · "))")).font(.subheadline)
                Text("You'd be inside it \(TripText.clock(h.firstEta))–\(TripText.clock(h.lastEta)) (\(app.units.distance(h.firstDistM))–\(app.units.distance(h.lastDistM)) into the trip) · valid until \(TripText.dayClock(h.hazard.validTo)) · \(h.hazard.source)")
                    .font(.caption).foregroundStyle(.secondary)
                if let url = h.hazard.url { Link("Details", destination: url).font(.caption) }
            }
        }
    }

    private func sourceLine(_ name: String, _ s: SourceStatus) -> some View {
        let (icon, color, text): (String, Color, String) = switch s {
        case .ok(let n, _, let note): ("checkmark.circle.fill", .green, "checked (\(n) product\(n == 1 ? "" : "s") in the area)\(note.map { " — \($0)" } ?? "")")
        case .unavailable(let r): ("exclamationmark.triangle.fill", .orange, "unavailable — \(r)")
        case .notApplicable(let r): ("minus.circle", .secondary, "not applicable — \(r)")
        }
        return Label { Text("\(name): \(text)").font(.caption) } icon: { Image(systemName: icon).foregroundStyle(color).font(.caption) }
    }

    private func tone(_ t: HazardEngine.Tone) -> Color {
        switch t {
        case .severe: .red
        case .caution: .orange
        case .info: .green
        case .unknown: .secondary
        }
    }
}

/// Pavement sensors near the route. A stale or empty sensor is "unknown", never "no ice".
private struct RoadCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let r = app.trip.road
        let u = app.units
        Card {
            Text("Road conditions (pavement sensors within \(u.distance(5000)) of the route)").font(.headline)
            if let d = r.data {
                if let n = d.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                if d.stations.isEmpty {
                    Text("No pavement sensor within \(u.distance(5000)) of this route — ice can only be \"possible\" (forecast), never confirmed.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(d.stations.filter { $0.obsTime != nil }) { st in
                        HStack(alignment: .top, spacing: 8) {
                            Circle().fill(color(st)).frame(width: 10, height: 10).padding(.top, 5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(st.name).font(.subheadline.weight(.semibold))
                                Text(chipText(st, u)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    let silent = d.stations.filter { $0.obsTime == nil }
                    if !silent.isEmpty {
                        Text("\(silent.count) sensor\(silent.count == 1 ? "" : "s") without a reading: \(silent.map(\.name).joined(separator: ", ")) — no observation, so neither ice nor its absence is confirmed")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("A sensor confirms \"icy\" only within \(u.distance(5000)) of the route and when your ETA is within 90 min of its observation; readings older than 60 min are stale. Only \"Warning\", \"Frost\" and ice/snow statuses confirm; \"Ice Watch\" / \"Snow Watch\" count as possible ice. Otherwise the forecast can only say \"possible ice\". Iowa Environmental Mesonet (state DOT networks) · checked \(TimeText.ago(d.evaluatedAt)).")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if r.state == .loading {
                HStack { ProgressView(); Text("Reading pavement sensors near the route…").font(.subheadline).foregroundStyle(.secondary) }
            } else {
                Text(r.error.map { "Unavailable: \($0)" } ?? "Waiting for the route forecast…").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func color(_ st: StationChip) -> Color {
        if st.stale { return .gray }
        switch st.state {
        case .ice: return .red
        case .watch: return .orange
        case .wet: return .blue
        case .dry: return .green
        case .unknown: return .gray
        }
    }

    private func chipText(_ st: StationChip, _ u: Units) -> String {
        var t = "pavement \(st.pavementF.map { u.temp(($0 - 32) * 5 / 9) } ?? "—"), \(RWIS.condText(st.condition)) — \((st.ageMin ?? 0) < 1 ? "just now" : "\(st.ageMin!) min ago")"
        if st.stale { t += " · stale/unknown" }
        if st.confirmsIce { t += " · confirms ICY on this trip" }
        else if st.watchOnTrip { t += " · Watch at your ETA — possible ice, not confirmed" }
        else if st.state == .ice && !st.stale { t += " · ice reported" }
        else if st.state == .watch && !st.stale { t += " · Watch reported (moisture at/below freezing)" }
        return t
    }
}

/// One stop's details (port of sampleSelection).
private struct SampleDetails: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let sample: JourneySample

    var body: some View {
        let u = app.units
        let road = app.trip.roadSample(sample.idx)
        let c = RoadIce.effective(sample, road, units: u)
        NavigationStack {
            List {
                Label(c.label, systemImage: TripText.symbol(c, isDay: sample.isDay)).foregroundStyle(TripText.color(c.severity))
                if let st = road?.station {
                    Text("RWIS \(st.name): \(RWIS.condText(st.condition))\(st.pavementF.map { ", pavement \(u.temp(($0 - 32) * 5 / 9))" } ?? "") at \(TripText.clock(st.obsTime)) (\(u.distance(st.distM)) from the route)")
                }
                Text("\(u.distance(sample.distM)) into the trip · ETA \(TripText.dayClock(sample.eta))")
                Text("\(u.temp(sample.tempC)) · precipitation \(sample.precipMm.map { "\(u.precip($0))/h" } ?? "—")\(sample.snowCm.map { $0 > 0 ? " · snow \(String(format: "%.1f", $0)) cm/h" : "" } ?? "")")
                Text("Gusts \(u.speed(sample.gustKmh.map { $0 / 3.6 })) · visibility \(u.distance(sample.visibilityM)) · cloud \(sample.cloudPct.map { "\(Int($0))" } ?? "—") %")
                Text("Resolution: \(sample.minutely ? "15-minutely (native)" : "hourly") · Open-Meteo at ETA").foregroundStyle(.secondary)
            }
            .navigationTitle(TripText.clock(sample.eta))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

enum TripText {
    static func duration(_ s: Double) -> String {
        let h = Int(s) / 3600
        let m = Int((s.truncatingRemainder(dividingBy: 3600) / 60).rounded())
        return h > 0 ? "\(h) h \(m) min" : "\(m) min"
    }

    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    static func dayClock(_ d: Date) -> String { d.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }

    /// The web's SEVERITY_COLORS: green, yellow, orange, red.
    static func color(_ s: Condition.Severity) -> Color {
        switch s {
        case .clear: Color(hex: "#22c55e")
        case .caution: Color(hex: "#eab308")
        case .hazardous: Color(hex: "#f97316")
        case .severe: Color(hex: "#ef4444")
        }
    }

    static func symbol(_ c: Condition, isDay: Bool) -> String {
        switch c.code {
        case "clear": isDay ? "sun.max.fill" : "moon.stars.fill"
        case "rain": "cloud.rain.fill"
        case "heavy-rain": "cloud.heavyrain.fill"
        case "snow": "cloud.snow.fill"
        case "heavy-snow": "snowflake"
        case "ice": "thermometer.snowflake"
        case "fog": "cloud.fog.fill"
        case "wind": "wind"
        case "storm": "cloud.bolt.rain.fill"
        default: "questionmark.circle"
        }
    }
}

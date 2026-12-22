import StormScopeKit
import SwiftUI

// The Trip screen's sheets: where to, when to leave, one stretch of the drive, and how it was all checked.

// MARK: - Destination

/// Edits the trip's destination. Nothing changes until a place is chosen, so it can always be closed.
struct DestinationSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Binding var changeStart: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Card {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("From").font(.caption).foregroundStyle(.secondary)
                                Text(app.place?.name ?? "").font(.body.weight(.semibold))
                            }
                            Spacer()
                            Button("Change start") {
                                changeStart = true
                                dismiss()
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    Card { DestinationSearch(current: app.trip.to?.name) { dismiss() } }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Edit trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) {
                    Button("End trip", role: .destructive) {
                        app.trip.clear()
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Search, recent destinations, or a point on the map.
struct DestinationSearch: View {
    @Environment(AppModel.self) private var app
    /// The destination now set, when there is one.
    var current: String?
    var done: () -> Void = {}
    @State private var query = ""
    @State private var results: [GeoResult] = []
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        let trip = app.trip
        let typed = !query.trimmingCharacters(in: .whitespaces).isEmpty
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(current.map { "To \($0)" } ?? "Town, city or ZIP", text: $query)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityLabel("Destination")
            if typed {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        .task(id: query) { await search() }

        if typed {
            if searching && results.isEmpty {
                Waiting(text: "Searching…")
            } else if let error {
                Text("Search unavailable: \(error)").font(.subheadline).foregroundStyle(.secondary)
            } else if results.isEmpty {
                Text("No towns or cities match “\(query)”").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(results) { r in
                row("mappin", r.name, r.detail) {
                    choose(Place(name: "\(r.name), \(r.detail.components(separatedBy: ", ").first ?? "")", lngLat: r.lngLat, source: .search))
                }
            }
        } else {
            row("map", "Pick on the map", nil) {
                done()
                app.startDestinationPick()
            }
            ForEach(trip.recentDests.filter { $0.name != current }, id: \.name) { d in
                Divider()
                HStack {
                    row("clock.arrow.circlepath", d.name, nil) { choose(d) }
                    Button { trip.removeRecent(d.name) } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(.secondary).frame(width: 36, height: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(d.name) from recent destinations")
                }
            }
        }
    }

    private func choose(_ p: Place) {
        app.trip.setDestination(p, from: app.place?.lngLat)
        query = ""
        done()
    }

    private func row(_ icon: String, _ title: String, _ detail: String?, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(.tint).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

/// The same drive at other times, side by side. Tapping a time leaves then.
struct DepartureSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var picked = Date()
    @State private var picking = false

    var body: some View {
        let trip = app.trip
        let options = shown
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if options.isEmpty {
                        Card {
                            if let e = trip.options.error, trip.options.state == .error {
                                RetryLine(text: "Couldn't compare times: \(e)") { Task { await trip.loadOptions(units: app.units) } }
                            } else {
                                Waiting(text: "Checking other departure times…")
                            }
                        }
                    } else {
                        if let a = Departures.advice(options, chosen: trip.departureTime, clock: { TripText.dayClock($0) }) {
                            Text(a).font(.title3.bold()).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
                        }
                        ForEach(options) { row($0) }
                    }
                    Card {
                        if picking {
                            DatePicker("Leave at", selection: $picked, in: Date()...Date().addingTimeInterval(6 * 86400))
                            Button("Leave at this time") {
                                trip.setDeparture(picked)
                                dismiss()
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button("Pick another time") {
                                picked = max(trip.departureTime, .now)
                                picking = true
                            }
                        }
                    }
                    Text("Compared with the hourly forecast\(trip.hazards.data == nil ? ". Official alerts aren't included yet" : " and the alerts in effect now"). New alerts can still be issued.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 2)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("When to leave")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        // Asked again once the alerts are in, so they count too.
        .task(id: trip.hazards.data == nil) { await trip.loadOptions(units: app.units) }
    }

    /// The loaded options, with the chosen departure shown exactly as on the Trip screen (15-minute forecast, sensors).
    private var shown: [DepartureOption] {
        let trip = app.trip
        return (trip.options.data ?? []).map { o in
            guard isChosen(o), let w = trip.weather.data, abs(w.departure.timeIntervalSince(o.departure)) < 900 else { return o }
            var x = o
            x.stretches = trip.stretches
            return x.rescored()
        }
    }

    private func isChosen(_ o: DepartureOption) -> Bool {
        let chosen = app.trip.departureTime
        guard let near = app.trip.options.data?.min(by: { abs($0.departure.timeIntervalSince(chosen)) < abs($1.departure.timeIntervalSince(chosen)) }) else { return false }
        return near.id == o.id && abs(o.departure.timeIntervalSince(chosen)) < 900
    }

    private func row(_ o: DepartureOption) -> some View {
        let chosen = isChosen(o)
        let now = abs(o.departure.timeIntervalSinceNow) < 900 && o.id == app.trip.options.data?.first?.id
        return Button {
            app.trip.setDeparture(now ? nil : o.departure)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(now ? "Now" : TripText.dayClock(o.departure)).font(.headline)
                    if chosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).accessibilityLabel("Chosen") }
                    Spacer()
                    Text("Arrive \(TripText.clock(o.arrival))").font(.subheadline).foregroundStyle(.secondary)
                }
                DriveBar(stretches: o.stretches, height: 8)
                Text(TripStory.headline(o.stretches) ?? "").font(.subheadline)
                ForEach(Array(Set(o.alerts.map(\.plainName))).sorted(), id: \.self) { e in
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { if chosen { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.tint, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - One stretch

/// The numbers inside one stretch, point by point.
struct StretchSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let stretch: TripStretch

    var body: some View {
        let trip = app.trip
        let all = trip.weather.data?.samples ?? []
        let mine = all.indices.contains(stretch.last) ? Array(all[stretch.first...stretch.last]) : []
        let u = app.units
        NavigationStack {
            List {
                Section {
                    line("Temperature", range(mine.compactMap(\.tempC)) { u.temp($0) })
                    if let p = mine.compactMap(\.precipMm).max(), p > 0 { line("Heaviest rain or snow", "\(u.precip(p)) an hour") }
                    if let s = mine.compactMap(\.snowCm).max(), s > 0 { line("Heaviest snowfall", "\(u.snow(s)) an hour") }
                    line("Strongest gust", u.speed(mine.compactMap(\.gustKmh).max().map { $0 / 3.6 }))
                    line("Lowest visibility", u.distance(mine.compactMap(\.visibilityM).min()))
                }
                Section("Along this stretch") {
                    ForEach(Journey.thin(mine, max: 12)) { s in
                        let c = trip.condition(s, units: u)
                        HStack(spacing: 10) {
                            Image(systemName: TripText.symbol(c, isDay: s.isDay)).foregroundStyle(TripText.color(c.severity)).frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(TripText.clock(s.eta.addingTimeInterval(trip.shift)))
                                if c.code == "ice" || c.severity != stretch.severity { Text(c.label).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(u.temp(s.tempC))
                                Text("at \(u.distance(s.distM))").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .navigationTitle(stretch.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func line(_ name: String, _ value: String) -> some View { LabeledContent(name, value: value) }

    private func range(_ v: [Double], _ text: (Double) -> String) -> String {
        guard let lo = v.min(), let hi = v.max() else { return "—" }
        return text(lo) == text(hi) ? text(lo) : "\(text(lo)) to \(text(hi))"
    }
}

// MARK: - How this was checked

/// Every source with its own status, the road sensors, and what the checks can and can't tell. A stale or empty sensor
/// is "unknown", never "no ice".
struct ChecksSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                forecast
                alerts
                road
            }
            .navigationTitle("How this was checked")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var forecast: some View {
        Section {
            if let w = app.trip.weather.data {
                LabeledContent("Forecast points", value: "\(w.samples.count)")
                LabeledContent("Updated", value: TimeText.ago(w.fetchedAt))
            }
            if let s = app.trip.routes.data {
                LabeledContent("Route", value: s.engine == .valhalla ? "Valhalla" : "OSRM")
                if let f = s.fallbackReason { Text(f).font(.footnote).foregroundStyle(.secondary) }
            }
        } header: {
            Text("Weather and route")
        } footer: {
            Text("Each point uses the Open-Meteo forecast for the time you'd be there: every 15 minutes where available, otherwise hourly. Drive times don't include traffic and can be 5 to 10 minutes off. Short breaks in bad weather are shown as part of it.")
        }
    }

    private var alerts: some View {
        Section {
            if let d = app.trip.hazards.data {
                source("NWS warnings and advisories", d.warnings)
                source("SPC storm watches", d.watches)
                source("SPC outlooks, next 3 days", d.outlooks)
                if !d.nearby.isEmpty {
                    DisclosureGroup("\(d.nearby.count) on the route at other times") {
                        ForEach(d.nearby, id: \.hazard.id) { n in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(n.hazard.plainName).font(.subheadline)
                                Text("\(n.reason == .expiredBeforeEta ? "Ends before you'd get there" : "Not in effect as you'd pass"): \(TripText.dayClock(n.hazard.validFrom)) to \(TripText.dayClock(n.hazard.validTo))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !d.unresolved.isEmpty {
                    DisclosureGroup("\(d.unresolved.count) couldn't be placed on the map") {
                        ForEach(d.unresolved) { Text($0.event).font(.subheadline) }
                    }
                }
                LabeledContent("Checked", value: TimeText.ago(d.evaluatedAt))
            } else {
                Waiting(text: "Checking…")
            }
        } header: {
            Text("Official alerts")
        } footer: {
            Text("An alert counts when you'd be inside its area, or within \(app.units.distance(5000)) of it, while it's in effect. Alerts are checked again every 2 minutes while Trip is open.")
        }
    }

    private var road: some View {
        Section {
            if let d = app.trip.road.data {
                if let n = d.note { Text(n).foregroundStyle(.secondary) }
                if !d.failed.isEmpty {
                    Label("Couldn't read the sensors in \(d.failed.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if d.stations.isEmpty && d.note == nil {
                    Text("No road sensors within \(app.units.distance(5000)) of this route").foregroundStyle(.secondary)
                }
                ForEach(d.stations) { station($0) }
            } else {
                Waiting(text: "Reading road sensors…")
            }
        } header: {
            Text("Road sensors")
        } footer: {
            Text("A sensor confirms ice only near the route, with a reading under an hour old, and within 90 minutes of when you'd pass. Without one, ice is only ever \"possible\". Data: Iowa Environmental Mesonet, from state road departments.")
        }
    }

    private func source(_ name: String, _ s: SourceStatus) -> some View {
        let (icon, color, text): (String, Color, String) = switch s {
        case .ok(let n, _, let note): ("checkmark.circle.fill", .green, (n == 0 ? "Checked, none in the area" : "Checked, \(n) in the area") + (note.map { ". \($0)" } ?? ""))
        case .unavailable(let r): ("exclamationmark.triangle.fill", .orange, "Couldn't be checked: \(r)")
        case .notApplicable(let r): ("minus.circle", .secondary, "Not applicable: \(r)")
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func station(_ st: StationChip) -> some View {
        let (state, color): (String, Color) = if st.obsTime == nil { ("No reading", .gray) } else if st.stale { ("Too old to use", .gray) } else {
            switch st.state {
            case .ice: (st.confirmsIce ? "Ice, as you'd pass" : "Ice reported", .red)
            case .watch: ("Possible ice", .orange)
            case .wet: ("Wet", .blue)
            case .dry: ("Dry", .green)
            case .unknown: ("No reading", .gray)
            }
        }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(color).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(st.name)
                Text([st.pavementF.map { "Road \(app.units.temp(($0 - 32) * 5 / 9))" }, st.ageMin.map { $0 < 1 ? "just now" : "\($0) min ago" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(state).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

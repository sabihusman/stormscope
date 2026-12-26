import StormScopeKit
import SwiftUI

/// Trip: from the place to a destination, leaving now or later. One sentence says what the drive is like; below it are
/// the few stretches that make it up and any official alerts. The numbers, sensors and methods behind it are one tap
/// away ("How this was checked"), but whatever could not be checked is always said here.
struct TripScreen: View {
    enum Sheet: Identifiable, Hashable {
        case destination, departure, checks
        case stretch(TripStretch)
        var id: Self { self }
    }

    @Environment(AppModel.self) private var app
    @State private var sheet: Sheet?
    /// "Change" for the start was tapped in the destination sheet: the place picker opens once that sheet is gone.
    @State private var changeStart = false

    var body: some View {
        let trip = app.trip
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if app.place == nil {
                    Card {
                        Text("The trip starts from your place.")
                        Button("Pick a place") { app.pickerOpen = true }.buttonStyle(.borderedProminent)
                    }
                } else if trip.to == nil {
                    Text("Where are you driving?").font(.title2.bold()).padding(.top, 4)
                    Card { DestinationSearch() }
                } else {
                    TripCard(sheet: $sheet)
                    drive
                }
            }
            .padding()
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground))
        .sheet(item: $sheet, onDismiss: {
            if changeStart { app.pickerOpen = true }
            changeStart = false
        }, content: { s in
            Group {
                switch s {
                case .destination: DestinationSheet(changeStart: $changeStart)
                case .departure: DepartureSheet()
                case .checks: ChecksSheet()
                case .stretch(let x): StretchSheet(stretch: x).presentationDetents([.medium, .large])
                }
            }
            .followsEclipse()
        })
        // Alerts change quickly: re-checked every 2 min while the Trip screen is open.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled else { return }
                await trip.refresh()
            }
        }
    }

    @ViewBuilder private var drive: some View {
        let trip = app.trip
        if let e = trip.routes.error, trip.route == nil {
            Card { RetryLine(text: "Couldn't find a route: \(e)") { trip.retryRoute() } }
        } else if trip.route == nil {
            Card { Waiting(text: "Finding the route…") }
        } else if trip.weather.data == nil || trip.outdated {
            if let e = trip.weather.error, trip.weather.state != .loading {
                Card { RetryLine(text: "Forecast unavailable: \(e)") { trip.retryWeather() } }
            } else {
                Card { Waiting(text: "Checking the weather along the way…") }
            }
        } else {
            let stretches = trip.stretches
            // Alerts you'd drive into come right under the answer; otherwise the drive does.
            let alerted = trip.hazards.data?.alertHits.isEmpty == false
            VerdictCard(stretches: stretches)
            if alerted { AlertsOnRouteCard() }
            StretchesCard(stretches: stretches, sheet: $sheet)
            if !alerted { AlertsOnRouteCard() }
            // Outlooks are forecasts, not alerts: one line, under the drive.
            if let o = trip.hazards.data?.outlookSummary { OutlookCard(outlook: o) }
            RouteCard()
            Button { sheet = .checks } label: {
                HStack {
                    Text("How this was checked")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

struct Waiting: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

// MARK: - The trip

/// Where to and when: each line opens its own sheet, and closing a sheet changes nothing.
private struct TripCard: View {
    @Environment(AppModel.self) private var app
    @Binding var sheet: TripScreen.Sheet?

    var body: some View {
        let trip = app.trip
        VStack(spacing: 0) {
            row("mappin.and.ellipse", "\(app.place?.shortName ?? "") to \(trip.to?.shortName ?? "")", action: "Edit", hint: "Changes where the trip goes") { sheet = .destination }
            Divider().padding(.leading, 48)
            row("clock", trip.departure == nil ? "Leaving now" : "Leaving \(TripText.dayClock(trip.departureTime))", action: "Compare times",
                hint: "Compares the weather at other departure times") { sheet = .departure }
                .disabled(trip.route == nil)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func row(_ icon: String, _ text: String, action: String, hint: String, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(.tint).frame(width: 22)
                Text(text).font(.body.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text(action).font(.subheadline).foregroundStyle(.tint).fixedSize()
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(hint)
    }
}

// MARK: - The answer

private struct VerdictCard: View {
    @Environment(AppModel.self) private var app
    let stretches: [TripStretch]

    var body: some View {
        let trip = app.trip
        if let r = trip.route, let head = TripStory.headline(stretches) {
            let capped = Journey.isCapped(r)
            let arrival = trip.departureTime.addingTimeInterval(r.durationS)
            let alert = trip.hazards.data?.hits.map { Departures.severity($0.hazard) }.max() ?? .clear
            Card(tint: TripText.color(max(alert, stretches.map(\.severity).max() ?? .clear))) {
                Text(head).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let story = TripStory.story(stretches, town: { trip.townAtEnd(of: stretches[$0]) }, clock: { TripText.clock($0.addingTimeInterval(trip.shift)) }) {
                    Text(story).fixedSize(horizontal: false, vertical: true)
                }
                Text("Arrive \(TripText.dayClock(arrival)) · \(TripText.duration(r.durationS)) · \(app.units.distance(r.distanceM))")
                    .font(.subheadline).foregroundStyle(.secondary)
                if capped {
                    Label("This covers the first 24 h of driving only. Plan one driving day at a time.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }
                if trip.weather.state == .error {
                    RetryLine(text: "Couldn't update the forecast.") { trip.retryWeather() }
                } else if trip.updating {
                    Waiting(text: "Updating for the new time…")
                }
            }
        }
    }
}

/// The drive as one coloured bar: each part as wide as the time it takes.
struct DriveBar: View {
    let stretches: [TripStretch]
    var height: CGFloat = 10

    var body: some View {
        let total = max(1, stretches.reduce(0) { $0 + $1.duration })
        GeometryReader { g in
            let room = g.size.width - CGFloat(max(0, stretches.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(stretches) { s in
                    RoundedRectangle(cornerRadius: 3).fill(TripText.color(s.severity))
                        .frame(width: max(3, room * s.duration / total))
                }
            }
        }
        .frame(height: height)
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct StretchesCard: View {
    @Environment(AppModel.self) private var app
    let stretches: [TripStretch]
    @Binding var sheet: TripScreen.Sheet?

    var body: some View {
        let trip = app.trip
        Card {
            DriveBar(stretches: stretches)
            if let d = trip.hazards.data, !trip.updating, !d.hits.isEmpty {
                AlertBand(stretches: stretches, groups: (d.outlookSummary.map { [$0.top] } ?? []) + d.alertGroups.reversed())
            }
            ForEach(Array(stretches.enumerated()), id: \.element.id) { i, s in
                if i > 0 { Divider() }
                Button { sheet = .stretch(s) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: TripText.symbol(s.condition, isDay: trip.weather.data?.samples[s.first].isDay ?? true))
                            .foregroundStyle(TripText.color(s.severity)).frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.body.weight(.semibold))
                            Text(place(i)).font(.subheadline).foregroundStyle(.secondary)
                            if let also = also(s) { Text(also).font(.footnote).foregroundStyle(.secondary) }
                            marks(s)
                        }
                        Spacer(minLength: 6)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(TripText.clock(s.start.addingTimeInterval(trip.shift))).font(.subheadline)
                            temps(s)
                        }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// "Iowa City to Davenport · I-80", or the length of the stretch until the towns are known.
    private func place(_ i: Int) -> String {
        let trip = app.trip
        let s = stretches[i]
        let from = i == 0 ? app.place?.shortName : trip.townAtEnd(of: stretches[i - 1])
        let to = trip.townAtEnd(of: s)
        let w = trip.weather.data
        let road = w.flatMap { w in trip.route?.roads(from: w.samples[s.first].idx, to: w.samples[min(s.last + 1, w.samples.count - 1)].idx) }.map { " · \($0)" } ?? ""
        if let from, let to { return (from == to ? "Around \(to)" : "\(from) to \(to)") + road }
        return app.units.distance(s.endDistM - s.startDistM) + road
    }

    /// The milder weather folded into a stretch: "Strong gusts at times". A weaker form of what the stretch is already
    /// called says nothing new ("rain" under "Very heavy rain") and is left out.
    private func also(_ s: TripStretch) -> String? {
        let name = s.name.lowercased()
        var extra = s.also.map { $0.lowercased() }.filter { !name.contains($0) }
        if extra.contains("damaging gusts") { extra.removeAll { $0 == "strong gusts" } }
        extra = extra.filter { e in !extra.contains { $0 != e && $0.contains(e) } }
        guard let first = extra.first else { return nil }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + extra.dropFirst()).joined(separator: ", ") + " at times"
    }

    /// The alerts that cover a stretch, named on it.
    @ViewBuilder private func marks(_ s: TripStretch) -> some View {
        if let d = app.trip.hazards.data, !app.trip.updating {
            let names = d.alertGroups.filter { $0.covers(s) }.map { ($0.name, TripText.color($0.tier)) }
                // Only a real risk level marks a stretch: "thunderstorms possible" covers half a state and would mark every row.
                + (d.outlookSummary.map { $0.level > 0 && $0.top.covers(s) } == true ? [("Storm outlook", TripText.color(Hazard.Tier.outlook))] : [])
            if !names.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(names, id: \.0) { name, color in
                        Text(name).font(.caption.weight(.semibold)).foregroundStyle(color)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(color.opacity(0.14), in: Capsule())
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    /// The stretch's coldest to warmest, with the other scale on a small line of its own: the row has no room beside it.
    @ViewBuilder private func temps(_ s: TripStretch) -> some View {
        let t = (app.trip.weather.data?.samples[s.first...s.last] ?? []).compactMap(\.tempC)
        let (lo, hi) = (t.min(), t.max())
        Text(lo.flatMap { l in hi.map { app.temps.shortRange(l, $0) } } ?? "—").font(.subheadline).foregroundStyle(.secondary)
        if let second = app.temps.secondPair(lo, hi, by: " to ") { Text(second).font(.caption).foregroundStyle(.secondary) }
    }
}

// MARK: - Alerts

/// Official alerts you would be inside, at the time you would be there. Never says "clear" when a source is missing.
private struct AlertsOnRouteCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var retrying = false

    var body: some View {
        let trip = app.trip
        let missing = trip.unchecked
        Card {
            if let d = trip.hazards.data {
                // One row per kind of alert: each NWS office issues its own for the same storm.
                let groups = d.alertGroups
                if !groups.isEmpty {
                    Text(groups.count == 1 ? "1 alert on your route" : "\(groups.count) alerts on your route")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
                ForEach(groups) { g in
                    if g.id != groups.first?.id { Divider() }
                    RouteAlertRow(group: g)
                }
                if d.alertHits.isEmpty {
                    if case .notApplicable = d.warnings {
                        Label("Official alerts are only checked inside the US.", systemImage: "info.circle").foregroundStyle(.secondary)
                    } else if missing.isEmpty {
                        Label {
                            Text("No official alerts at the times you'd pass")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(TripText.color(.clear))
                        }
                    }
                }
                if !missing.isEmpty {
                    if !d.alertHits.isEmpty { Divider() }
                    HStack(alignment: .top) {
                        Label {
                            Text("Couldn't check \(missing.formatted(.list(type: .and))). This is not an all-clear.")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Spacer(minLength: 8)
                        Button("Retry") {
                            retrying = true
                            Task {
                                await trip.retryChecks()
                                retrying = false
                            }
                        }
                        .buttonStyle(.bordered).controlSize(.small).disabled(retrying)
                    }
                    .font(.subheadline)
                }
            } else {
                Waiting(text: "Checking official alerts…")
            }
        }
    }
}

/// One kind of alert, or one outlook: its name, where on the drive it applies and when you would be in it. A tap opens
/// the full alert (a menu when several offices issued their own).
private struct RouteAlertRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    let group: AlertGroup
    var title: String?

    var body: some View {
        let links = group.hits.filter { $0.hazard.url != nil }
        if links.count > 1 {
            Menu {
                ForEach(links, id: \.hazard.id) { h in
                    Button("Alert for \(TripText.span(h.firstEta, h.lastEta, shift: app.trip.shift))") { h.hazard.url.map { openURL($0) } }
                }
            } label: { label(icon: "chevron.up.chevron.down") }
                .buttonStyle(.plain)
                .accessibilityHint("Lists the full alerts, which open in the browser")
        } else if let u = links.first?.hazard.url {
            Button { openURL(u) } label: { label(icon: "arrow.up.right") }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the full text in the browser")
        } else {
            label(icon: nil)
        }
    }

    private func label(icon: String?) -> some View {
        let trip = app.trip
        let outlook = group.tier == .outlook
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: outlook ? "cloud.bolt" : "exclamationmark.triangle.fill").foregroundStyle(TripText.color(group.tier)).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title ?? group.name).font(.body.weight(.semibold))
                Group {
                    Text(trip.whereText(group.samples, start: app.place?.shortName, units: app.units))
                    Text(TripText.span(group.firstEta, group.lastEta, shift: trip.shift).prefix(1).uppercased() + TripText.span(group.firstEta, group.lastEta, shift: trip.shift).dropFirst())
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let icon { Image(systemName: icon).font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .foregroundStyle(Color.primary)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The storm outlooks along the drive as one line: the highest level, where it applies, and the tornado chance. It
/// opens to each outlook area on the route.
private struct OutlookCard: View {
    @Environment(AppModel.self) private var app
    let outlook: OutlookSummary
    @State private var open = false

    var body: some View {
        let trip = app.trip
        Card {
            Button { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "cloud.bolt").foregroundStyle(TripText.color(Hazard.Tier.outlook)).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(outlook.title).font(.body.weight(.semibold))
                        Group {
                            if let d = outlook.detail { Text(d) }
                            Text("\(trip.whereText(outlook.top.samples, start: app.place?.shortName, units: app.units)) · \(TripText.span(outlook.top.firstEta, outlook.top.lastEta, shift: trip.shift))")
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(open ? "Hides the outlook areas" : "Shows each outlook area on the route")
            if open {
                Text("A forecast from the Storm Prediction Center of where storms could form, not an alert. Each line is an area the route crosses.")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(outlook.all) { g in
                    Divider()
                    RouteAlertRow(group: g)
                }
            }
        }
    }
}

/// Under the drive's bar, on the same time scale: when you would be inside an alert (its colour) or the storm outlook.
private struct AlertBand: View {
    let stretches: [TripStretch]
    /// Drawn in order, so the last (the worst) is on top.
    let groups: [AlertGroup]

    var body: some View {
        GeometryReader { g in
            if let begin = stretches.first?.start, let end = stretches.last?.end, end > begin {
                let total = end.timeIntervalSince(begin)
                ForEach(groups) { a in
                    let x0 = max(0, a.firstEta.timeIntervalSince(begin) / total) * g.size.width
                    let x1 = min(1, a.lastEta.timeIntervalSince(begin) / total) * g.size.width
                    RoundedRectangle(cornerRadius: 2).fill(TripText.color(a.tier))
                        .frame(width: max(4, x1 - x0), height: 4)
                        .offset(x: min(x0, g.size.width - 4))
                }
            }
        }
        .frame(height: 4)
        .padding(.bottom, 2)
        .accessibilityHidden(true)
    }
}

// MARK: - Route

private struct RouteCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let trip = app.trip
        Card {
            Button {
                trip.showOnMap()
                app.tab = .map
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "map").foregroundStyle(.tint).frame(width: 26)
                    Text("See it on the map")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let set = trip.routes.data, set.routes.count > 1 {
                Divider()
                Menu {
                    Picker("Route", selection: Binding(get: { trip.selected }, set: { trip.select($0) })) {
                        ForEach(set.routes.indices, id: \.self) { i in
                            Text(name(set.routes[i], i)).tag(i)
                        }
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.triangle.branch").foregroundStyle(.tint).frame(width: 26)
                        Text(trip.route.map { name($0, trip.selected) } ?? "").foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Route: \(trip.route.map { name($0, trip.selected) } ?? "")")
            }
        }
    }

    private func name(_ r: RouteResult, _ i: Int) -> String {
        let t = TripText.duration(r.durationS)
        let road = r.via.map { " via \($0)" } ?? ""
        return i == 0 ? "Fastest\(road) · \(t)" : "Route \(i + 1)\(road) · \(t)"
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
    /// "6:53 PM to 10:37 PM", or "at 6:53 PM" for a moment; the times follow the departure now chosen.
    static func span(_ from: Date, _ to: Date, shift: TimeInterval) -> String {
        let a = clock(from.addingTimeInterval(shift))
        let b = clock(to.addingTimeInterval(shift))
        return a == b ? "at \(a)" : "\(a) to \(b)"
    }

    /// The web's SEVERITY_COLORS: green, yellow, orange, red.
    static func color(_ s: Condition.Severity) -> Color {
        switch s {
        case .clear: Color(hex: "#22c55e")
        case .caution: Color(hex: "#eab308")
        case .hazardous: Color(hex: "#f97316")
        case .severe: Color(hex: "#ef4444")
        }
    }

    static func color(_ t: Hazard.Tier) -> Color {
        switch t {
        case .warning: .red
        case .watch: .orange
        case .advisory: .yellow
        case .outlook: .purple
        case .statement: .gray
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

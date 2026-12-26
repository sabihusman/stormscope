import SwiftUI
import StormScopeKit

/// Home: "what's the weather here, now and in the next few hours" (port of src/components/NowScreen.tsx).
struct NowScreen: View {
    @Environment(AppModel.self) private var model

    private var hasActiveAlerts: Bool { !(model.alerts.data?.alerts.isEmpty ?? true) }

    var body: some View {
        NavigationStack {
            ScrollView {
                // Lazy: only the cards on screen are built, so the light/dark swap at the eclipse's totality re-draws
                // those alone (the rest are built in the new theme when scrolled to).
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.place != nil {
                        // Active alerts stay first; the calm status lines ("No active NWS alerts", "All clear")
                        // sit below the forecast cards.
                        if hasActiveAlerts {
                            AlertsCard()
                            SummaryLine()
                        }
                        ConditionsCard()
                        HourlyCard()
                        DailyCard()
                        if !hasActiveAlerts {
                            AlertsCard()
                            SummaryLine()
                        }
                        NowTiles()
                        if let line = model.checkedLine {
                            Text(line).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await model.refresh() }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Now")
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

// MARK: - Shared pieces

struct Card<Content: View>: View {
    var tint: Color? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(tint.map { $0.opacity(0.14) } ?? Color(.secondarySystemGroupedBackground))
            )
    }
}

struct RetryLine: View {
    let text: String
    let retry: () -> Void
    var body: some View {
        HStack {
            Text(text).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button("Retry", action: retry).buttonStyle(.bordered).controlSize(.small)
        }
    }
}

/// The app's header, above every tab: the place with Change right beside it on the left, the light/dark switch on the
/// right. Only its background dims during the eclipse; a veil over the whole header would draw a darker box around
/// the text. The switch draws over it, lit.
struct AppHeader: View {
    @Environment(AppModel.self) private var model
    let eclipse: Eclipse
    let colors: AppColors

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.place?.source == .geolocation ? "location.fill" : "mappin.and.ellipse")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(model.place?.name ?? "No place chosen")
                .font(.title3.bold())
                .foregroundStyle(colors.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            // Change sits right after the name, and the spacer keeps a wide gap before the switch so a tap meant
            // for one doesn't land on the other.
            Button("Change") { model.pickerOpen = true }
                .buttonStyle(.bordered).controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Change place")
            Spacer(minLength: 28)
            EclipseSwitch(eclipse: eclipse)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 2)
        .background(colors.surface.overlay(EclipseVeil(eclipse: eclipse)).ignoresSafeArea(edges: .top))
    }
}

// MARK: - Alerts

struct AlertsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let r = model.alerts
        if r.data == nil && (r.state == .loading || r.state == .idle) {
            status("ellipsis", "Checking NWS alerts…", .secondary)
        } else if let d = r.data {
            if d.coverage == .outsideUS {
                status("info.circle", "Alerts unavailable outside the US (NWS covers US territory only)", .secondary)
            } else {
                let shown = model.dismissals.visible(d.alerts)
                let hidden = model.dismissals.hiddenCount(d.alerts)
                let key = NowDismissals.statusKey(place: model.place?.name ?? "", alerts: d.alerts)
                VStack(spacing: 8) {
                    ForEach(shown.prefix(3)) { a in
                        AlertRow(alert: a) { change { $0.hiddenAlerts.insert(a.id) } }
                    }
                    if shown.count > 3 {
                        Text("+\(shown.count - 3) more active products").font(.caption).foregroundStyle(.secondary)
                    }
                    if model.dismissals.statusKey != key {
                        if d.alerts.isEmpty {
                            // The green tick only while that check still holds.
                            let holds = NowLogic.known(r, now: model.now) == .count(0)
                            status(holds ? "checkmark.circle.fill" : "info.circle", "No active NWS alerts · \(checked)", holds ? .green : .secondary) {
                                change { $0.statusKey = key }
                            }
                        } else {
                            status("exclamationmark.triangle.fill", "\(d.alerts.count) active NWS alert\(d.alerts.count == 1 ? "" : "s") · \(checked)", .orange) {
                                change { $0.statusKey = key }
                            }
                        }
                    }
                    // A closed alert is still active: say so, and offer it back, in one small line.
                    if hidden > 0 {
                        Button("\(hidden) hidden alert\(hidden == 1 ? "" : "s") still active · Show") {
                            change { $0.hiddenAlerts.subtract(d.alerts.map(\.id)) }
                        }
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                    }
                }
            }
        } else {
            Card { RetryLine(text: "Alerts unavailable — \(r.error ?? "not loaded")") { model.reload() } }
        }
    }

    private func change(_ edit: (inout NowDismissals) -> Void) {
        withAnimation(.easeOut(duration: 0.2)) { edit(&model.dismissals) }
    }

    private var checked: String {
        let r = model.alerts
        return "checked \(TimeText.ago(r.freshness?.fetchedAt, now: model.now))" + (r.error.map { " · last refresh failed: \($0)" } ?? "")
    }

    private func status(_ icon: String, _ title: String, _ tone: Color, close: (() -> Void)? = nil) -> some View {
        Card {
            HStack(alignment: .top, spacing: 4) {
                Label {
                    Text(title).font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: icon).foregroundStyle(tone)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if let close { CloseButton(label: "Close this line", action: close) }
            }
        }
    }
}

/// A small × for closing a card or line on Now.
struct CloseButton: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -6)
        .padding(.trailing, -6)
        .accessibilityLabel(label)
    }
}

struct AlertRow: View {
    @Environment(AppModel.self) private var model
    let alert: NwsAlert
    var onHide: (() -> Void)? = nil
    @State private var open = false

    private var tint: Color {
        switch alert.severity {
        case .extreme: .purple
        case .severe: .red
        case .moderate: .orange
        default: .yellow
        }
    }

    var body: some View {
        Card(tint: tint) {
            HStack(alignment: .top, spacing: 4) {
                DisclosureGroup(isExpanded: $open) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let h = alert.headline { Text(h).font(.subheadline) }
                        if let d = alert.description {
                            Text(d.count > 900 ? String(d.prefix(900)) + "…" : d).font(.footnote).foregroundStyle(.secondary)
                        }
                        if let i = alert.instruction {
                            (Text("What to do: ").bold() + Text(i)).font(.footnote)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(alert.event).font(.headline).foregroundStyle(.primary)
                            // `Color.secondary`: the plain style would take the disclosure label's tint.
                            Group {
                                if let when { Text(when.prefix(1).uppercased() + when.dropFirst()) }
                                if let sender = alert.senderName { Text(sender) }
                            }
                            .font(.caption).foregroundStyle(Color.secondary).multilineTextAlignment(.leading)
                        }
                    }
                }
                if let onHide { CloseButton(label: "Hide this alert", action: onHide) }
            }
        }
    }

    private var when: String? {
        alert.when(now: model.now, in: model.conditions.data?.timeZone ?? .current)
    }
}

// MARK: - Summary line

struct SummaryLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let f = model.conditions.data {
            let alerts = model.alerts.data?.alerts ?? []
            let summary = NowLogic.summary(forecast: f, alerts: NowLogic.known(model.alerts, now: model.now))
            let key = NowDismissals.summaryKey(summary, place: model.place?.name ?? "", alerts: alerts, day: day(f))
            if model.dismissals.summaryKey != key {
                let (icon, title, rest, tint) = content(f, summary)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: icon).foregroundStyle(tint)
                    (Text(title).bold() + Text(rest)).font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CloseButton(label: "Close this line") {
                        withAnimation(.easeOut(duration: 0.2)) { model.dismissals.summaryKey = key }
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    /// The place's local date, so a closed "All clear" or "Rain on the way" comes back the next day.
    private func day(_ f: PlaceForecast) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = f.timeZone
        let d = c.dateComponents([.year, .month, .day], from: model.now)
        return "\(d.year ?? 0)-\(d.month ?? 0)-\(d.day ?? 0)"
    }

    private func content(_ f: PlaceForecast, _ summary: NowLogic.Summary) -> (String, String, String, Color) {
        let u = model.units
        let totalText = { (t: Double?) in t.map { " · about \(u.precip($0)) over the next 24 h" } ?? "" }
        switch summary {
        case .alerts(let n):
            return ("exclamationmark.triangle.fill", "\(n) active NWS alert\(n == 1 ? "" : "s")", " for this place — details above", .orange)
        case .rainingNow(let light, let total):
            return ("cloud.rain.fill", light ? "Light rain now." : "Raining now.", totalText(total), .orange)
        case .rainLater(let light, let from, let total):
            let hour = from.formatted(Date.FormatStyle(timeZone: f.timeZone).hour())
            return ("cloud.sun.rain.fill", light ? "Light rain likely" : "Rain on the way", " from about \(hour)\(totalText(total))", .orange)
        case .allClear:
            return ("checkmark.circle.fill", "All clear for now.", " No rain now and none expected in the next 24 h", .green)
        // Dry, but not an all-clear: the alerts are not known, and the line says why.
        case .dryUnchecked(.checking):
            return ("cloud.sun.fill", "No rain expected.", " None now or in the next 24 h. Checking official alerts…", .secondary)
        case .dryUnchecked(.failed):
            return ("exclamationmark.triangle.fill", "No rain expected,", " but official alerts couldn't be checked. This is not an all-clear.", .orange)
        case .dryUnchecked(.outsideUS):
            return ("info.circle.fill", "No rain expected.", " None now or in the next 24 h. Official alerts aren't available outside the US.", .secondary)
        }
    }
}

// MARK: - Conditions

struct ConditionsCard: View {
    /// The big temperature grows and shrinks with the phone's text size, from 52 pt at the default.
    @ScaledMetric(relativeTo: .largeTitle) private var tempSize = 52.0
    @Environment(AppModel.self) private var model

    var body: some View {
        let r = model.conditions
        Card {
            if let f = r.data {
                loaded(f, r)
            } else if r.state == .error {
                RetryLine(text: "Conditions unavailable — \(r.error ?? "")") { model.reload() }
            } else {
                Text("Loading current conditions…").font(.caption).foregroundStyle(.secondary)
                RoundedRectangle(cornerRadius: 6).fill(.quaternary).frame(width: 120, height: 44)
                RoundedRectangle(cornerRadius: 6).fill(.quaternary).frame(height: 14)
            }
        }
        .opacity(r.stale ? 0.7 : 1)
    }

    @ViewBuilder
    private func loaded(_ f: PlaceForecast, _ r: Resource<PlaceForecast>) -> some View {
        let c = f.current
        let u = model.units
        let w = WMO.describe(c.code, isDay: c.isDay)
        let stamp = model.now.formatted(Date.FormatStyle(timeZone: f.timeZone).weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        Text("Now · \(stamp)").font(.caption).foregroundStyle(.secondary)
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(model.temps.big(c.tempC)).font(.system(size: tempSize, weight: .semibold, design: .rounded)).minimumScaleFactor(0.6)
                if let s = model.temps.second(c.tempC) {
                    Text(s).font(.system(.title3, design: .rounded).weight(.medium)).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 4) {
                Label { Text(w.label) } icon: { WeatherIcon(code: w).accessibilityHidden(true) }.font(.headline)
                Text(detailLine(c, u)).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        if let o = NowLogic.observed(model.station.data, place: model.place, now: model.now) {
            Text("Measured \(model.temps.text(o.tempC))\(measuredWind(o, u)) · \(TimeText.ago(o.observedAt, now: model.now)) at \(o.name)")
                .font(.footnote).lineLimit(model.temps.both ? 2 : 1).truncationMode(.tail)
        }
        if let d = NowLogic.today(f, now: model.now), d.sunrise != nil || d.sunset != nil || d.uvMax != nil {
            let clock = Date.FormatStyle(timeZone: f.timeZone).hour().minute()
            HStack(spacing: 14) {
                if let s = d.sunrise { Label(s.formatted(clock), systemImage: "sunrise.fill") }
                if let s = d.sunset { Label(s.formatted(clock), systemImage: "sunset.fill") }
                if let uv = d.uvMax { Text("UV \(Int(uv.rounded())) · \(uvLabel(uv))") }
            }
            .font(.caption).foregroundStyle(.secondary).symbolRenderingMode(.multicolor)
        }
        Text("Headline: forecast model (Open-Meteo) · updated \(TimeText.ago(r.freshness?.fetchedAt, now: model.now))"
             + (r.stale ? " · stale" : "") + (r.error.map { " · last refresh failed: \($0)" } ?? ""))
            .font(.caption2).foregroundStyle(.secondary)
    }

    private func detailLine(_ c: CurrentConditions, _ u: Units) -> String {
        var s = "Feels like \(model.temps.text(c.apparentC)) · wind \(c.windDirDeg.map { compass($0) + " " } ?? "")\(u.speed(c.windMs))"
        if let g = c.gustMs, g >= 11 { s += ", gusts \(u.speed(g))" }
        if let p = c.precipMm, p > 0 { s += " · rain \(u.precip(p))/h" }
        if let h = c.humidityPct { s += " · humidity \(Int(h.rounded())) %" }
        return s
    }

    private func measuredWind(_ o: StationObs, _ u: Units) -> String {
        guard let ms = o.windSpeedMs else { return "" }
        if ms < 0.5 { return ", calm" }
        return ", wind \(o.windDirDeg.map { compass($0) + " " } ?? "")\(u.speed(ms))"
    }
}

// MARK: - Hourly

struct HourlyCard: View {
    @Environment(AppModel.self) private var model
    @Environment(MapModel.self) private var map
    @AppStorage("stormscope.hourlySpan") private var span = 12

    var body: some View {
        Card {
            HStack {
                Text("Next \(span) hours").font(.headline)
                Spacer()
                Picker("Hours ahead", selection: $span) {
                    ForEach([12, 24, 48], id: \.self) { Text("\($0) h").tag($0) }
                }
                .pickerStyle(.segmented).frame(width: 170)
            }
            if let f = model.conditions.data {
                strip(f)
                let rain = f.hourly.prefix(span).reduce(0) { $0 + ($1.precipMm ?? 0) }
                // Plays the rain over the same span on the Map's timeline.
                Button {
                    map.playRain(hours: span)
                    model.tab = .map
                } label: {
                    HStack {
                        (Text("Rain next \(span) h: ") + Text(model.units.precip(rain)).bold()).foregroundStyle(.secondary)
                        Spacer()
                        Text("Play on map").foregroundStyle(.tint)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tint)
                    }
                    .font(.subheadline)
                }
                .buttonStyle(.plain)
            } else {
                Text("Loading the hourly forecast…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func strip(_ f: PlaceForecast) -> some View {
        let tz = f.timeZone
        let u = model.units
        let hours = f.hourly.prefix(span).filter { $0.tempC != nil || $0.code != nil }
        let firstDay = hours.first.map { TimeText.localDate($0.time, in: tz) } ?? ""
        return ScrollView(.horizontal, showsIndicators: false) {
            // Lazy: up to 48 columns of icons and text, of which only the visible ones are built.
            LazyHStack(spacing: 14) {
                ForEach(Array(hours.enumerated()), id: \.element.time) { i, h in
                    // The "Now" card is the headline's own reading, not the top of the hour.
                    let cur = i == 0 ? f.current : nil
                    let w = cur?.code != nil ? WMO.describe(cur!.code, isDay: cur!.isDay) : WMO.describe(h.code, isDay: h.isDay)
                    let crossed = TimeText.localDate(h.time, in: tz) != firstDay
                    VStack(spacing: 6) {
                        Text(i == 0 ? "Now" : label(h.time, tz: tz, withDay: crossed)).font(.caption).foregroundStyle(.secondary)
                        WeatherIcon(code: w).font(.title3).frame(height: 24)
                        StripTemp(temps: model.temps, c: cur?.tempC ?? h.tempC)
                        Text(h.precipProb.map { "\(Int($0.rounded())) %" } ?? " ").font(.caption2).foregroundStyle(.blue)
                        Text((h.precipMm ?? 0) >= 0.1 ? u.precip(h.precipMm, digits: u == .imperial ? 2 : 1) : " ")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(minWidth: 44)
                }
            }
        }
    }

    private func label(_ d: Date, tz: TimeZone, withDay: Bool) -> String {
        withDay ? d.formatted(Date.FormatStyle(timeZone: tz).weekday(.abbreviated).hour()) : d.formatted(Date.FormatStyle(timeZone: tz).hour())
    }
}

/// An hour's temperature in a strip: the main scale, with the other one small under it when both are wanted.
struct StripTemp: View {
    let temps: TempStyle
    let c: Double?

    var body: some View {
        VStack(spacing: 1) {
            Text(temps.short(c)).font(.subheadline.weight(.semibold))
            // A missing hour keeps its row, so the columns stay level.
            if temps.both { Text(temps.second(c) ?? " ").font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Daily

struct DailyCard: View {
    @Environment(AppModel.self) private var model
    /// The day whose card is open (its index in the 7 days), or nil.
    @State private var openDay: Int?

    var body: some View {
        let r = model.conditions
        Card {
            Text("Next 7 days").font(.headline)
            if let f = r.data {
                if f.daily.isEmpty {
                    RetryLine(text: "7-day forecast unavailable — no daily data in the response") { model.reload() }
                } else {
                    let today = TimeText.localDate(model.now, in: f.timeZone)
                    let days = Array(f.daily.prefix(7))
                    ForEach(Array(days.enumerated()), id: \.element.date) { i, d in
                        Button { openDay = i } label: { row(d, today: today) }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens this day's forecast")
                    }
                    Text("Open-Meteo daily · days in \(f.timezone.replacingOccurrences(of: "_", with: " ")) time")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else if r.state == .error {
                RetryLine(text: "7-day forecast unavailable — \(r.error ?? "")") { model.reload() }
            } else {
                Text("Loading the 7-day forecast…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(item: Binding(get: { openDay.map(DayIndex.init) }, set: { openDay = $0?.id })) { start in
            DayCardsSheet(start: start.id)
        }
    }

    private struct DayIndex: Identifiable { let id: Int }

    private func row(_ d: DayPoint, today: String) -> some View {
        let t = model.temps
        let w = WMO.describe(d.code)
        return HStack {
            Text(Self.dayLabel(d, today: today)).frame(width: 84, alignment: .leading)
            WeatherIcon(code: w).frame(width: 28)
            Text(d.precipProb.map { "\(Int($0.rounded())) %" } ?? "").font(.caption).foregroundStyle(.blue).frame(width: 40, alignment: .trailing)
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                HStack {
                    Text(t.short(d.minC)).foregroundStyle(.secondary)
                    Text(t.short(d.maxC)).bold().frame(width: 40, alignment: .trailing)
                }
                if let s = t.secondPair(d.minC, d.maxC) { Text(s).font(.caption2).foregroundStyle(.secondary) }
            }
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
        }
        .font(.subheadline)
        .contentShape(Rectangle())
    }

    /// "Today", "Tomorrow" or the weekday ("Wed").
    static func dayLabel(_ d: DayPoint, today: String) -> String {
        if d.date == today { return "Today" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .gmt
        guard let day = f.date(from: d.date), let t = f.date(from: today) else { return d.date }
        if day.timeIntervalSince(t) == 86_400 { return "Tomorrow" }
        return day.formatted(Date.FormatStyle(timeZone: .gmt).weekday(.abbreviated))
    }
}

import Charts
import StormScopeKit
import SwiftUI

/// The 7 days as cards: opened from a row of "Next 7 days", swiped sideways to the other days. Every value is the
/// day's Open-Meteo forecast for the place, in the place's own time zone.
struct DayCardsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int

    init(start: Int) { _index = State(initialValue: start) }

    var body: some View {
        NavigationStack {
            Group {
                if let f = model.conditions.data, !f.daily.isEmpty {
                    let days = Array(f.daily.prefix(7))
                    let today = TimeText.localDate(model.now, in: f.timeZone)
                    VStack(spacing: 0) {
                        TabView(selection: $index) {
                            ForEach(Array(days.enumerated()), id: \.element.date) { i, d in
                                ScrollView {
                                    DayCard(day: d, forecast: f, title: DailyCard.dayLabel(d, today: today))
                                        .padding(.horizontal)
                                        .padding(.bottom, 12)
                                }
                                .tag(i)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        // The page dots in their own row, so they never cover a card; a tap goes to that day.
                        HStack(spacing: 10) {
                            ForEach(days.indices, id: \.self) { i in
                                Circle()
                                    .fill(i == index ? Color.primary : Color.secondary.opacity(0.4))
                                    .frame(width: 8, height: 8)
                                    .onTapGesture { withAnimation { index = i } }
                            }
                        }
                        .padding(.vertical, 10)
                        .accessibilityElement()
                        .accessibilityLabel("Day \(index + 1) of \(days.count)")
                        .accessibilityAdjustableAction { dir in
                            switch dir {
                            case .increment: index = min(index + 1, days.count - 1)
                            case .decrement: index = max(index - 1, 0)
                            default: break
                            }
                        }
                    }
                    .navigationTitle(title(days, today: today))
                } else {
                    ContentUnavailableView("No forecast loaded", systemImage: "calendar")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .background(Color(.systemGroupedBackground))
        }
        .followsEclipse()
    }

    private func title(_ days: [DayPoint], today: String) -> String {
        guard days.indices.contains(index) else { return "" }
        return "\(DailyCard.dayLabel(days[index], today: today)) · \(index + 1) of \(days.count)"
    }
}

/// One day (option A): a header tinted by the day's weather with a one-line story of the day, a 24-hour chart of
/// temperature and the chance of rain or snow that can be scrubbed hour by hour, and six tiles with the day's numbers.
struct DayCard: View {
    @Environment(AppModel.self) private var model
    let day: DayPoint
    let forecast: PlaceForecast
    let title: String
    /// The hour picked by dragging across the chart; nil shows the day's key hour.
    @State private var picked: Date?

    var body: some View {
        let u = model.units
        let tz = forecast.timeZone
        let hours = forecast.hourly.filter { TimeText.localDate($0.time, in: tz) == day.date }
        VStack(spacing: 12) {
            hero(u, tz, hours)
            if hours.count > 1 { chartCard(u, tz, hours) }
            tiles(u, tz)
            Text("Open-Meteo forecast · \(TimeText.ago(model.conditions.freshness?.fetchedAt, now: model.now)) · times in \(forecast.timezone.replacingOccurrences(of: "_", with: " "))")
                .font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
    }

    // MARK: Header

    private func hero(_ u: Units, _ tz: TimeZone, _ hours: [HourPoint]) -> some View {
        let t = model.temps
        let w = WMO.describe(day.code)
        let isToday = title == "Today"
        let story = DaySummary.sentence(hours: hours, isToday: isToday) { hourText($0, tz) }
        return Card(tint: heroTint) {
            Text(longDate).font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .center, spacing: 14) {
                WeatherIcon(code: w).font(.system(size: 48))
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(t.short(day.maxC)).font(.system(size: 46, weight: .semibold, design: .rounded))
                        Text("/ \(t.short(day.minC))").font(.title2).foregroundStyle(.secondary)
                    }
                    if let s = t.secondPair(day.maxC, day.minC) { Text(s).font(.subheadline).foregroundStyle(.secondary) }
                    Text(w.label).font(.headline)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(w.label), high \(t.shortText(day.maxC)), low \(t.shortText(day.minC))")
            if let story {
                Text(story).font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
    }

    /// The header's colour follows the day's weather: snow cyan, rain blue, storms purple, sun orange, cloud grey.
    private var heroTint: Color {
        switch day.code ?? 3 {
        case 71...77, 85, 86: .cyan
        case 51...67, 80...82: .blue
        case 95...: .purple
        case 0, 1: .orange
        case 2: .yellow
        default: .gray
        }
    }

    // MARK: Chart

    private func chartCard(_ u: Units, _ tz: TimeZone, _ hours: [HourPoint]) -> some View {
        let temps = hours.compactMap(\.tempC).map(model.temps.main.value)
        let hi = temps.max() ?? 0
        let lo = temps.min() ?? 0
        let span = max(hi - lo, 6)
        // The chance-of-rain bars fill the band below the temperature line (0 % at the bottom, 100 % at band top).
        let top = hi + span * 0.15
        let base = lo - span * 0.75
        let band = span * 0.6
        let focus = focusHour(hours)
        // Every 6 hours on a whole day; every 3 when only a few hours are left (today, late on).
        let step = hours.count <= 12 ? 3 : 6
        return Card {
            HStack {
                Text("Through the day").font(.headline)
                Spacer()
            }
            if let f = focus { readout(f, u, tz) }
            Chart {
                // Hours under 5 % draw nothing rather than a stray sliver.
                ForEach(hours.filter { ($0.precipProb ?? 0) >= 5 }) { h in
                    BarMark(x: .value("Hour", h.time), yStart: .value("Base", base),
                            yEnd: .value("Chance", base + (h.precipProb ?? 0) / 100 * band), width: .fixed(5))
                        .foregroundStyle(DaySummary.kind(h) == "snow" ? Color.cyan.opacity(0.7) : Color.blue.opacity(0.6))
                        .clipShape(Capsule())
                }
                ForEach(hours) { h in
                    if let t = h.tempC {
                        LineMark(x: .value("Hour", h.time), y: .value("Temperature", model.temps.main.value(t)))
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
                            .foregroundStyle(.orange)
                    }
                }
                if let f = focus {
                    RuleMark(x: .value("Hour", f.time)).foregroundStyle(Color.secondary.opacity(0.4))
                    if let t = f.tempC {
                        PointMark(x: .value("Hour", f.time), y: .value("Temperature", model.temps.main.value(t)))
                            .foregroundStyle(.orange).symbolSize(70)
                    }
                }
            }
            .chartYScale(domain: base...top)
            .chartXScale(domain: hours[0].time...hours[hours.count - 1].time)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [lo, (lo + hi) / 2, hi].map { $0.rounded() }) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d))°") } }
                }
            }
            .chartXAxis {
                AxisMarks(values: hours.map(\.time).filter { hourOfDay($0, tz) % step == 0 }) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    AxisValueLabel { if let d = v.as(Date.self) { Text(hourText(d, tz)) } }
                }
            }
            .chartXSelection(value: $picked)
            .frame(height: 170)
            .accessibilityLabel("Temperature and chance of rain or snow, hour by hour")
            HStack(spacing: 14) {
                legend(.orange, "Temperature")
                legend(.blue.opacity(0.6), "Chance of rain or snow")
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// The hour the readout and marker show: the one dragged to, else the first wet hour, else the warmest.
    private func focusHour(_ hours: [HourPoint]) -> HourPoint? {
        if let p = picked { return hours.min { abs($0.time.timeIntervalSince(p)) < abs($1.time.timeIntervalSince(p)) } }
        return hours.first(where: DaySummary.isWet) ?? hours.max { ($0.tempC ?? -99) < ($1.tempC ?? -99) }
    }

    private func readout(_ h: HourPoint, _ u: Units, _ tz: TimeZone) -> some View {
        let w = WMO.describe(h.code, isDay: h.isDay)
        return HStack(spacing: 8) {
            WeatherIcon(code: w).font(.title3)
            Text(hourText(h.time, tz)).font(.subheadline.weight(.semibold))
            Text("\(w.label) · \(model.temps.shortText(h.tempC)) · \(h.precipProb.map { "\(Int($0.rounded())) %" } ?? "—")")
                .font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func legend(_ c: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(c).frame(width: 12, height: 4)
            Text(label)
        }
    }

    // MARK: Tiles

    private func tiles(_ u: Units, _ tz: TimeZone) -> some View {
        let snow = day.snowCm ?? 0
        let wind = [day.windDirDeg.map { "from \(compass($0))" }, day.gustMaxMs.map { "gusts \(u.speed($0))" }]
            .compactMap { $0 }.joined(separator: " · ")
        var sun = "—"
        var sunTimes = "no sunrise or sunset"
        if let r = day.sunrise, let s = day.sunset, s > r {
            let mins = Int(s.timeIntervalSince(r) / 60)
            sun = "\(mins / 60) h \(mins % 60) min"
            sunTimes = "\(clock(r, tz)) – \(clock(s, tz))"
        }
        let precipTile = snow > 0
            ? DayTile(icon: "snowflake", title: "Snow", value: u.snow(snow), detail: "\(u.precip(day.precipMm)) as water")
            : DayTile(icon: "drop.fill", title: "Rain", value: u.precip(day.precipMm),
                      detail: (day.precipMm ?? 0) > 0 ? "total for the day" : "none expected")
        // A Grid, so the two tiles in a row are always the same height.
        return Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                precipTile
                DayTile(icon: "umbrella.fill", title: "Chance", value: day.precipProb.map { "\(Int($0.rounded())) %" } ?? "—",
                        detail: day.precipHours.map { $0.rounded() > 0 ? "\(Int($0.rounded())) h with rain or snow" : "none expected" } ?? "")
            }
            GridRow {
                DayTile(icon: "wind", title: "Wind", value: u.speed(day.windMaxMs), detail: wind)
                DayTile(icon: "thermometer.medium", title: "Feels like",
                        value: "\(model.temps.short(day.apparentMaxC)) / \(model.temps.short(day.apparentMinC))",
                        detail: (model.temps.secondPair(day.apparentMaxC, day.apparentMinC).map { "\($0) · " } ?? "") + "high / low")
            }
            GridRow {
                DayTile(icon: "sun.horizon.fill", title: "Daylight", value: sun, detail: sunTimes)
                DayTile(icon: "sun.max.fill", title: "UV index", value: day.uvMax.map { "\(Int($0.rounded()))" } ?? "—",
                        detail: day.uvMax.map { uvLabel($0) } ?? "")
            }
        }
    }

    // MARK: Text

    private var longDate: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .gmt
        guard let d = f.date(from: day.date) else { return title }
        let pretty = d.formatted(Date.FormatStyle(timeZone: .gmt).weekday(.wide).month(.wide).day())
        // "Today · Monday, December 21"; a weekday title adds nothing to the date, so it is left out.
        return title == "Today" || title == "Tomorrow" ? "\(title) · \(pretty)" : pretty
    }

    private func clock(_ d: Date, _ tz: TimeZone) -> String { d.formatted(Date.FormatStyle(timeZone: tz).hour().minute()) }
    private func hourText(_ d: Date, _ tz: TimeZone) -> String { d.formatted(Date.FormatStyle(timeZone: tz).hour()) }
    private func hourOfDay(_ d: Date, _ tz: TimeZone) -> Int {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c.component(.hour, from: d)
    }
}

/// One of the day card's six number tiles.
private struct DayTile: View {
    let icon: String
    let title: String
    let value: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .accessibilityElement(children: .combine)
    }
}

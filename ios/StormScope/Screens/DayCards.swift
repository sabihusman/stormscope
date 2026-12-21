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

/// One day: conditions, high and low, rain and snow, wind, UV, sun times and the day's hours.
struct DayCard: View {
    @Environment(AppModel.self) private var model
    let day: DayPoint
    let forecast: PlaceForecast
    let title: String

    var body: some View {
        let u = model.units
        let tz = forecast.timeZone
        let w = WMO.describe(day.code)
        VStack(spacing: 12) {
            Card {
                Text(longDate).font(.subheadline).foregroundStyle(.secondary)
                HStack(alignment: .center, spacing: 14) {
                    WeatherIcon(code: w).font(.system(size: 44))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(w.label).font(.title3.weight(.semibold))
                        Text("High \(u.tempShort(day.maxC)) · Low \(u.tempShort(day.minC))").font(.headline)
                        if day.apparentMaxC != nil || day.apparentMinC != nil {
                            Text("Feels like \(u.tempShort(day.apparentMaxC)) / \(u.tempShort(day.apparentMinC))")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Card {
                Text("Rain and snow").font(.headline)
                row("Chance", day.precipProb.map { "\(Int($0.rounded())) %" } ?? "—")
                row("Total (as water)", u.precip(day.precipMm))
                if let r = day.rainMm, r > 0 { row("Rain", u.precip(r)) }
                if let s = day.snowCm, s > 0 { row("Snowfall", u.snow(s)) }
                if let h = day.precipHours { row("Hours with precipitation", "\(Int(h.rounded())) h") }
            }
            Card {
                Text("Wind").font(.headline)
                row("Strongest", "\(u.speed(day.windMaxMs))\(day.windDirDeg.map { " from \(compass($0))" } ?? "")")
                row("Gusts up to", u.speed(day.gustMaxMs))
            }
            Card {
                Text("Sun").font(.headline)
                row("Sunrise", day.sunrise.map { clock($0, tz) } ?? "none")
                row("Sunset", day.sunset.map { clock($0, tz) } ?? "none")
                if let r = day.sunrise, let s = day.sunset, s > r {
                    let mins = Int(s.timeIntervalSince(r) / 60)
                    row("Daylight", "\(mins / 60) h \(mins % 60) min")
                }
                if let uv = day.uvMax { row("UV index (max)", "\(Int(uv.rounded())) · \(uvLabel(uv))") }
            }
            hoursCard(u, tz)
            Text("Open-Meteo forecast · \(TimeText.ago(model.conditions.freshness?.fetchedAt, now: model.now)) · times in \(forecast.timezone.replacingOccurrences(of: "_", with: " "))")
                .font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
    }

    /// The day's hours (from now, for today).
    @ViewBuilder
    private func hoursCard(_ u: Units, _ tz: TimeZone) -> some View {
        let hours = forecast.hourly.filter { TimeText.localDate($0.time, in: tz) == day.date }
        if !hours.isEmpty {
            Card {
                Text("Hour by hour").font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(hours) { h in
                            VStack(spacing: 6) {
                                Text(h.time.formatted(Date.FormatStyle(timeZone: tz).hour())).font(.caption).foregroundStyle(.secondary)
                                WeatherIcon(code: WMO.describe(h.code, isDay: h.isDay)).font(.title3)
                                Text(u.tempShort(h.tempC)).font(.subheadline.weight(.semibold))
                                Text(h.precipProb.map { "\(Int($0.rounded())) %" } ?? "").font(.caption2).foregroundStyle(.blue)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
    }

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

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

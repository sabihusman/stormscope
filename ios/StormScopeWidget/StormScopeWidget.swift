import StormScopeKit
import SwiftUI
import WidgetKit

@main
struct StormScopeWidgets: WidgetBundle {
    var body: some Widget {
        DayWidget()
        NowWidget()
    }
}

/// The "Now" widget: the place's current conditions, today's high and low, the next hours and any active NWS alert,
/// each with when it was fetched. Home Screen (small, medium) and Lock Screen (inline, rectangular, circular).
struct NowWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StormScopeNow", provider: NowProvider()) { entry in
            NowWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Now")
        .description("Conditions, today's high and low and active alerts for your StormScope place.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryInline, .accessoryRectangular, .accessoryCircular])
    }
}

struct NowEntry: TimelineEntry {
    let date: Date
    var place: Place?
    var temps = TempStyle(.fahrenheit)
    var forecast: SharedStore.Snapshot<PlaceForecast>?
    var alerts: SharedStore.Snapshot<AlertsData>?
    /// True for the gallery's placeholder (drawn redacted).
    var placeholder = false
}

struct NowProvider: TimelineProvider {
    /// Refresh about this often; iOS may stretch it to save battery.
    static let refresh: TimeInterval = 30 * 60

    func placeholder(in _: Context) -> NowEntry { NowEntry(date: .now, placeholder: true) }

    func getSnapshot(in _: Context, completion: @escaping (NowEntry) -> Void) {
        let s = SharedStore.shared
        completion(NowEntry(date: .now, place: s.place, temps: s.temps, forecast: s.forecast, alerts: s.alerts))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<NowEntry>) -> Void) {
        // WidgetKit calls this once and waits for exactly one completion; handing it to the task is safe.
        nonisolated(unsafe) let completion = completion
        Task {
            let entry = await Self.load()
            let next = Date().addingTimeInterval(entry.place == nil ? 6 * 3600 : Self.refresh)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    /// The saved data, refreshed when older than the refresh interval; a failed refresh keeps the saved data, shown
    /// with its real age.
    static func load(now: Date = .now) async -> NowEntry {
        let s = SharedStore.shared
        guard let place = s.place else { return NowEntry(date: now) }
        if s.forecast.map({ now.timeIntervalSince($0.fetchedAt) > refresh - 120 || $0.data.lngLat != place.lngLat }) ?? true,
           let f = try? await OpenMeteo.placeForecast(place.lngLat) {
            s.forecast = .init(data: f, fetchedAt: now)
        }
        // The same check the app's background refresh runs: it also notifies new warnings, if that is on.
        await AlertCheck.run(s, now: now)
        return NowEntry(date: now, place: place, temps: s.temps, forecast: s.forecast, alerts: s.alerts)
    }
}

struct NowWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NowEntry

    var body: some View {
        if entry.placeholder {
            small(name: "Des Moines", temp: "—", code: WMO.describe(nil), hiLo: "—", fetched: nil).redacted(reason: .placeholder)
        } else if let place = entry.place, let f = entry.forecast {
            content(place, f)
        } else {
            empty
        }
    }

    @ViewBuilder
    private var empty: some View {
        switch family {
        case .accessoryInline: Text("StormScope: choose a place")
        case .accessoryCircular: Image(systemName: "cloud.sun")
        default:
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "cloud.sun").font(.title2)
                Text(entry.place == nil ? "Open StormScope to choose a place." : "Open StormScope to load the forecast.")
                    .font(.footnote)
            }
        }
    }

    @ViewBuilder
    private func content(_ place: Place, _ snap: SharedStore.Snapshot<PlaceForecast>) -> some View {
        let f = snap.data
        let t = entry.temps
        let c = f.current
        let code = WMO.describe(c.code, isDay: c.isDay)
        let name = place.name.components(separatedBy: ",")[0]
        let today = NowLogic.today(f, now: entry.date)
        let hiLo = today.map { d in "H \(t.short(d.maxC))  L \(t.short(d.minC))" + (t.secondPair(d.maxC, d.minC).map { " (\($0))" } ?? "") } ?? ""
        switch family {
        case .accessoryInline:
            Label("\(t.shortText(c.tempC)) \(code.label) · \(name)", systemImage: code.symbol)
        case .accessoryCircular:
            VStack(spacing: 0) {
                Image(systemName: code.symbol).font(.caption)
                Text(t.short(c.tempC)).font(.headline)
                if let s = t.second(c.tempC) { Text(s).font(.system(size: 10)) }
            }
            .widgetAccentable()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.headline).widgetAccentable()
                Label("\(t.shortText(c.tempC)) \(code.label)", systemImage: code.symbol)
                if let a = topAlert { Text(a).font(.caption).bold() } else { Text(hiLo).font(.caption) }
            }
        case .systemMedium:
            HStack(alignment: .top, spacing: 12) {
                small(name: name, temp: t.big(c.tempC), second: t.second(c.tempC), code: code, hiLo: hiLo, fetched: snap.fetchedAt)
                hours(f, t)
            }
        default:
            small(name: name, temp: t.big(c.tempC), second: t.second(c.tempC), code: code, hiLo: hiLo, fetched: snap.fetchedAt)
        }
    }

    private func small(name: String, temp: String, second: String? = nil, code: WeatherCode, hiLo: String, fetched: Date?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
            HStack(spacing: 6) {
                Text(temp).font(.system(.largeTitle, design: .rounded).weight(.semibold)).minimumScaleFactor(0.6)
                WeatherIcon(code: code).font(.title2)
            }
            Text((second.map { "\($0) · " } ?? "") + code.label).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            if let a = topAlert {
                Label(a, systemImage: "exclamationmark.triangle.fill").font(.caption2.bold()).foregroundStyle(.red).lineLimit(2)
            } else {
                Text(hiLo).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
            if let fetched {
                // Every value carries its time: when Open-Meteo's forecast was fetched.
                Text("Updated \(fetched.formatted(date: .omitted, time: .shortened))").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hours(_ f: PlaceForecast, _ t: TempStyle) -> some View {
        let next = f.hourly.filter { $0.time > entry.date.addingTimeInterval(-3600) }.prefix(5)
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(next), id: \.time) { h in
                HStack(spacing: 6) {
                    Text(h.time.formatted(Date.FormatStyle(timeZone: f.timeZone).hour())).font(.caption2).frame(width: 34, alignment: .leading)
                    WeatherIcon(code: WMO.describe(h.code, isDay: h.isDay)).font(.caption).frame(width: 18)
                    Text(t.short(h.tempC)).font(.caption.weight(.medium)).frame(width: 30, alignment: .trailing)
                    if t.both { Text(t.second(h.tempC) ?? "").font(.caption2).foregroundStyle(.secondary).frame(width: 34, alignment: .trailing) }
                    if let p = h.precipProb, p >= 10 {
                        Text("\(Int(p))%").font(.caption2).foregroundStyle(.blue)
                    }
                }
            }
            Spacer(minLength: 0)
            Text("Forecast · Open-Meteo").font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// The most severe active alert's event, or nil (outside the US, NWS has none to give).
    private var topAlert: String? {
        guard let a = entry.alerts?.data.alerts, !a.isEmpty else { return nil }
        let rank: [NwsAlert.Severity] = [.extreme, .severe, .moderate, .minor, .unknown]
        let top = a.min { (rank.firstIndex(of: $0.severity) ?? 9) < (rank.firstIndex(of: $1.severity) ?? 9) }!
        return a.count > 1 ? "\(top.event) +\(a.count - 1)" : top.event
    }
}

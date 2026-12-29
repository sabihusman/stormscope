import StormScopeKit
import SwiftUI
import WidgetKit

/// The "My day" widget: the next plan, when to leave and the one thing to know about it. The app works it out (while it
/// is open and in the background) and keeps it in the App Group; the widget reads no calendar and asks no server.
struct DayWidget: Widget {
    static let kind = "StormScopeDay"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: DayProvider()) { entry in
            DayWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("My day")
        .description("Your next plan, when to leave and what the weather asks of you.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryInline, .accessoryRectangular])
    }
}

struct DayEntry: TimelineEntry {
    let date: Date
    var glance: DayGlance?
    var placeholder = false
}

struct DayProvider: TimelineProvider {
    func placeholder(in _: Context) -> DayEntry { DayEntry(date: .now, placeholder: true) }

    func getSnapshot(in _: Context, completion: @escaping (DayEntry) -> Void) {
        completion(DayEntry(date: .now, glance: SharedStore.shared.day))
    }

    /// Everything it will show until midnight is known now; the app asks for a new timeline when the day changes.
    func getTimeline(in _: Context, completion: @escaping (Timeline<DayEntry>) -> Void) {
        let g = SharedStore.shared.day
        completion(Timeline(entries: (g?.changes(from: .now) ?? [.now]).map { DayEntry(date: $0, glance: g) }, policy: .never))
    }
}

struct DayWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DayEntry

    var body: some View {
        if entry.placeholder {
            card(.init(from: .now, when: "6 PM", title: "Dinner", head: "Take an umbrella.", why: "", note: "Leave at 5:30 PM", bad: false), checked: nil, old: false).redacted(reason: .placeholder)
        } else if let g = entry.glance, let l = g.line(at: entry.date) {
            let old = g.isOld(at: entry.date)
            switch family {
            case .accessoryInline:
                Label(l.when.isEmpty ? l.title : "\(l.when) \(old || l.head.isEmpty ? l.title : l.head)", systemImage: "calendar.day.timeline.left")
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text(l.when.isEmpty ? l.title : "\(l.when) \(l.title)").font(.headline).widgetAccentable().lineLimit(1)
                    Text(old && !l.when.isEmpty ? "Open to check the weather" : l.head).font(.caption.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                    if !l.note.isEmpty { Text(l.note).font(.caption).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                card(l, checked: g.isRead ? g.checkedAt : nil, old: old)
            }
        } else {
            nothing
        }
    }

    private var nothing: some View {
        VStack(alignment: .leading, spacing: 6) {
            if family != .accessoryInline { Image(systemName: "calendar.day.timeline.left").font(.title2) }
            Text(family == .accessoryInline ? "StormScope: my day" : "Open StormScope to see your day.").font(.footnote)
        }
    }

    private var headFont: Font { (family == .systemMedium ? Font.title2 : .headline).weight(.heavy) }

    private func card(_ l: DayGlance.Line, checked: Date?, old: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(l.when.isEmpty ? l.title : "\(l.when), \(l.title)").font(.subheadline.weight(.semibold)).lineLimit(2)
            if !l.when.isEmpty {
                Text(old ? "Open StormScope to check the weather." : l.head)
                    .font(old ? .footnote : headFont)
                    .foregroundStyle(l.bad && !old ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                    .lineLimit(3).minimumScaleFactor(0.75)
            }
            if !l.note.isEmpty { Text(l.note).font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8) }
            // The small one has room for the reason or for when to leave.
            if !old, !l.why.isEmpty, l.note.isEmpty || family == .systemMedium { Text(l.why).font(.footnote).lineLimit(family == .systemMedium ? 1 : 2) }
            Spacer(minLength: 0)
            if family == .systemMedium, let n = entry.glance?.next(at: entry.date) {
                Text("Then \(n.when), \(n.title)\(old ? "" : ": \(n.head)")").font(.footnote.weight(.medium)).lineLimit(1)
            }
            if let checked, !l.when.isEmpty {
                Text("Forecast read \(checked.formatted(date: .omitted, time: .shortened))").font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

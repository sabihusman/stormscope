import EventKit
import EventKitUI
import StormScopeKit
import SwiftUI

/// Add or change a typed plan.
struct PlanEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let editing: DayPlan?
    let day: Date

    @State private var title = ""
    @State private var start = Date.now
    @State private var minutes = 60
    @State private var place: Place?
    @State private var travel: DayPlan.Travel?
    @State private var outdoors: Bool?
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What", text: $title, prompt: Text("Walk the dog, dinner, work…"))
                    DatePicker("Starts", selection: $start, displayedComponents: [.date, .hourAndMinute])
                    Picker("Lasts", selection: $minutes) {
                        ForEach(lengths, id: \.self) { Text(Self.length($0)).tag($0) }
                    }
                }
                Section {
                    NavigationLink { PlaceSearch(near: app.place?.lngLat) { place = $0 } } label: {
                        LabeledContent("Where", value: place?.name ?? app.place.map { "\($0.name.components(separatedBy: ",")[0]) (your place)" } ?? "")
                    }
                    if place != nil {
                        Button("Use my place instead", role: .destructive) { place = nil }
                        TravelPicker(travel: $travel)
                    }
                    Toggle("Outdoors", isOn: Binding(get: { outdoors ?? DayPlan.soundsOutdoors(title) }, set: { outdoors = $0 }))
                } footer: {
                    Text("Outdoors, the advice is about being out in the weather; indoors, about getting there and leaving again.")
                }
                if editing != nil {
                    Section { Button("Delete this plan", role: .destructive) { if let editing { app.day.delete(editing) }; dismiss() } }
                }
            }
            .environment(\.timeZone, app.day.zone)
            .navigationTitle(editing == nil ? "Add a plan" : "Change the plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(title.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            .onAppear(perform: load)
        }
    }

    private var lengths: [Int] { Set([15, 30, 45, 60, 90, 120, 180, 240, 360, 480, 600, minutes]).sorted() }

    static func length(_ m: Int) -> String {
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let p = editing {
            title = p.title
            start = p.start
            minutes = max(1, Int(p.duration / 60))
            place = p.place
            travel = p.travel
            outdoors = p.outdoors
        } else {
            // The next whole hour today, or 9 AM on another day.
            let c = app.day.cal
            let next = c.nextDate(after: .now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? .now
            start = c.isDateInToday(day) ? next : c.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        }
    }

    private func save() {
        var p = DayPlan(id: editing?.id ?? UUID().uuidString, title: title.trimmingCharacters(in: .whitespaces), start: start, end: start.addingTimeInterval(Double(minutes) * 60),
                        place: place, outdoors: outdoors)
        p.travel = place == nil ? nil : travel
        app.day.save(p)
        app.day.forgetUndo()
        // Show the day the plan is on.
        let c = app.day.cal
        if let d = c.dateComponents([.day], from: app.day.dayStart(0), to: c.startOfDay(for: start)).day, (0...6).contains(d), d != app.day.offset { app.day.show(d) }
        dismiss()
    }
}

struct TravelPicker: View {
    @Binding var travel: DayPlan.Travel?
    var body: some View {
        Picker("Getting there", selection: $travel) {
            Text("By distance").tag(DayPlan.Travel?.none)
            Text("Drive").tag(DayPlan.Travel?.some(.drive))
            Text("Walk").tag(DayPlan.Travel?.some(.walk))
        }
    }
}

/// Any place or address, from Apple's maps.
private struct PlaceSearch: View {
    @Environment(\.dismiss) private var dismiss
    let near: LngLat?
    let pick: (Place) -> Void
    @State private var text = ""
    @State private var results: [GeoResult] = []
    @State private var state = SearchState.idle

    enum SearchState: Equatable { case idle, searching, done, failed(String) }

    var body: some View {
        List {
            switch state {
            case .searching where results.isEmpty: HStack { ProgressView(); Text("Searching…").foregroundStyle(.secondary) }
            case .failed(let why): Text("Search unavailable — \(why)").foregroundStyle(.secondary)
            case .done where results.isEmpty: Text("Nothing found for “\(text)”").foregroundStyle(.secondary)
            default: EmptyView()
            }
            ForEach(results) { r in
                Button {
                    pick(Place(name: r.name, lngLat: r.lngLat, source: .search))
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).foregroundStyle(.primary)
                        if !r.detail.isEmpty { Text(r.detail).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .buttonStyle(.plain)
            }
            if state == .idle { Text("What you type goes to Apple's map search.").font(.footnote).foregroundStyle(.secondary) }
        }
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "A place, street or town")
        .navigationTitle("Where")
        .task(id: text) { await search() }
    }

    private func search() async {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { results = []; state = .idle; return }
        state = .searching
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        do {
            let r = try await AddressFinder.search(q, near: near)
            guard !Task.isCancelled else { return }
            results = r
            state = .done
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            state = .failed(describeError(error))
        }
    }
}

/// One plan: what the forecast says about it, a better time if there is one, and what the person can correct.
struct PlanDetails: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let plan: DayPlan
    let edit: () -> Void
    @State private var editingEvent = false
    @State private var confirming = false

    /// The plan as it is now (a correction changes it while the sheet is open).
    private var p: DayPlan { app.day.shown?.day.timeline.plans.first { $0.id == plan.id } ?? plan }

    var body: some View {
        let m = app.day
        NavigationStack {
            List {
                if let day = m.shown?.day {
                    let leg = day.timeline.leg(to: p)
                    Section {
                        LabeledContent("When", value: "\(m.clock(p.start)) to \(m.clock(p.end))")
                        LabeledContent("Where", value: p.place?.name ?? p.unknownPlace ?? "\(day.timeline.home.name) (your place)")
                        if let u = p.unknownPlace { Text("There is no map position for \(u), so the weather shown is for your place.").font(.footnote).foregroundStyle(.secondary) }
                        if let leg {
                            LabeledContent("Leave at", value: "\(m.clock(leg.depart)) · \(PlanEditor.length(max(1, Int((leg.duration / 60).rounded())))) \(leg.mode == .drive ? "drive" : "walk")")
                            if leg.estimated { Text("The travel time is an estimate from the distance.").font(.footnote).foregroundStyle(.secondary) }
                            if leg.tight { Text("You would have to leave before your last plan is over.").font(.footnote).foregroundStyle(DayColors.bad) }
                        }
                    }
                    if let leg { adviceSection(leg.mode == .drive ? "The drive" : "The walk", day.advice(at: max(leg.depart, day.from))) }
                    adviceSection("There", day.advice(at: max(p.start, day.from)))
                    if let b = day.better(for: p), b.isWorthOffering { betterSection(b) }
                }
                Section {
                    if p.place != nil { TravelPicker(travel: Binding(get: { p.travel }, set: { v in change({ $0.travel = v }, { $0.travel = v }) })) }
                    Toggle("Outdoors", isOn: Binding(get: { p.isOutdoors }, set: { v in change({ $0.outdoors = v }, { $0.outdoors = v }) }))
                }
                Section {
                    if p.source == .typed {
                        Button("Change or delete") { edit() }
                    } else {
                        Button("Open in the calendar editor") { editingEvent = true }
                        Button("Leave out of my day") { m.calendar.correct(p) { $0.hidden = true }; dismiss() }
                    }
                } footer: {
                    if p.source == .calendar { Text("What you set above is kept in StormScope only. “Leave out of my day” does not touch the calendar.") }
                }
            }
            .navigationTitle(p.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $editingEvent) {
                if let e = m.calendar.event(for: p) {
                    EventEditor(event: e.event, store: e.store) { editingEvent = false; m.reload(); dismiss() }.ignoresSafeArea()
                } else {
                    ContentUnavailableView("The event is no longer in the calendar", systemImage: "calendar.badge.exclamationmark")
                }
            }
        }
    }

    private func adviceSection(_ title: String, _ a: Day.Advice) -> some View {
        Section(title) {
            VStack(alignment: .leading, spacing: 4) {
                Text(a.head).font(.headline)
                if !a.body.isEmpty { Text(a.body).font(.subheadline).foregroundStyle(.secondary) }
            }
        }
    }

    private func betterSection(_ b: BetterTime) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(app.day.clock(b.start)) looks better").font(.headline)
                Text("Forecast: \(b.why)\(b.depart.map { " Leave at \(app.day.clock($0))." } ?? "")").font(.subheadline).foregroundStyle(.secondary)
            }
            if b.plan.movable {
                Button("Move to \(app.day.clock(b.start))") { confirming = true }
                    .confirmationDialog(b.plan.source == .calendar ? "This changes the event in your calendar, on this day only." : "Move it to \(app.day.clock(b.start))?", isPresented: $confirming, titleVisibility: .visible) {
                        Button("Move to \(app.day.clock(b.start))") { app.day.move(b); dismiss() }
                        Button("Leave it", role: .cancel) { /* Closing is all it does. */ }
                    }
            }
        } header: {
            Text("A better time")
        } footer: {
            if !b.plan.movable { Text("This event has guests, or is on a calendar you can't change here, so StormScope won't move it.") }
        }
    }

    private func change(_ typed: (inout DayPlan) -> Void, _ event: (inout PlanCorrection) -> Void) {
        if p.source == .calendar {
            app.day.calendar.correct(p, event)
        } else {
            var q = p
            typed(&q)
            app.day.save(q)
        }
    }
}

/// Apple's own event editor: the person makes and saves the change there.
private struct EventEditor: UIViewControllerRepresentable {
    let event: EKEvent
    let store: EKEventStore
    let done: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let c = EKEventEditViewController()
        c.eventStore = store
        c.event = event
        c.editViewDelegate = context.coordinator
        return c
    }
    func updateUIViewController(_: EKEventEditViewController, context _: Context) { /* The editor keeps itself up to date. */ }

    final class Coordinator: NSObject, @preconcurrency EKEventEditViewDelegate {
        let done: () -> Void
        init(_ done: @escaping () -> Void) { self.done = done }
        @MainActor func eventEditViewController(_: EKEventEditViewController, didCompleteWith _: EKEventEditViewAction) { done() }
    }
}

/// What turning the calendar on means, before iOS asks.
struct CalendarSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        let c = app.day.calendar
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Your day, from your calendar").font(.largeTitle.bold())
                    point("calendar", "It reads the time, title and place of your events, and shows the weather where each one is.")
                    point("iphone", "Titles, guests and notes stay on this phone.")
                    point("mappin.and.ellipse", "The weather services get a rough position for each event, within about a kilometre. For a drive, the routing service gets the start and end points, and the weather service points along the way.")
                    point("magnifyingglass", "An address without a map position is looked up with Apple.")
                    point("hand.raised", "Nothing in your calendar changes unless you tap Move and confirm. Events with guests are never moved.")
                    if c.access == .denied {
                        Text("Calendar access is off for StormScope. Turn on Full Access in Settings to use it.").font(.subheadline).foregroundStyle(.secondary)
                        Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }.buttonStyle(BigButton(.main))
                    } else if c.access == .on {
                        Button("Stop using my calendar") { c.turnOff(); dismiss() }.buttonStyle(BigButton(.outline))
                    } else {
                        Button("Use my calendar") { Task { await c.turnOn(); if c.access == .on { dismiss() } } }.buttonStyle(BigButton(.main))
                        Text("iOS will ask for full access, because that is the only kind that can read events.").font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Type plans instead") { dismiss() }.frame(maxWidth: .infinity).padding(.top, 4)
                }
                .padding(20)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    private func point(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).frame(width: 28).foregroundStyle(.tint).accessibilityHidden(true)
            Text(text)
        }
    }
}

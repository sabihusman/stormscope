import StormScopeKit
import SwiftUI

/// The first screen: the person's day as one drawn scene. Drag sideways to move through it; each moment says where they
/// are and one thing to do.
struct DayScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.scenePhase) private var scenePhase

    /// The time looked at; nil shows the whole day in one line.
    @State private var t: Date?
    @State private var dragFrom: Date?
    @State private var gliding: Task<Void, Never>?
    @State private var finding = false
    @State private var activity: Activity?
    /// The next day that suits it, when this one does not, and the activity carried over to it.
    @State private var later: (offset: Int, time: FoundTime)?
    @State private var keeping: Activity?
    @State private var sheet: DaySheet?
    @State private var confirming: BetterTime?

    enum DaySheet: Identifiable {
        case plan(DayPlan), newPlan(DayPlan?), moment(Date), calendar, weather
        var id: String {
            switch self {
            case .plan(let p): "plan \(p.id)"
            case .newPlan(let p): "new \(p?.id ?? "")"
            case .moment(let t): "moment \(t)"
            case .calendar: "calendar"
            case .weather: "weather"
            }
        }
    }

    private var model: DayModel { app.day }

    var body: some View {
        Group {
            if let s = model.shown {
                if typeSize.isAccessibilitySize {
                    large(s)
                } else if heightClass == .compact {
                    HStack(spacing: 0) {
                        picture(s)
                        ScrollView { panel(s).padding(.top, 12) }.frame(maxWidth: 420)
                    }
                } else {
                    VStack(spacing: 0) {
                        picture(s)
                        panel(s)
                    }
                }
            } else {
                ContentUnavailableView("Choose a place", systemImage: "mappin.and.ellipse", description: Text("Your day starts from it."))
            }
        }
        .background(Color(.systemBackground))
        .environment(\.skyTone, tone)
        .sheet(item: $sheet) { which in
            Group {
                switch which {
                case .plan(let p): PlanDetails(plan: p) { sheet = .newPlan(p) }
                case .newPlan(let p): PlanEditor(editing: p, day: model.dayStart(model.offset))
                case .moment(let t): MomentSheet(t: t)
                case .calendar: CalendarSheet()
                case .weather: PlaceWeather()
                }
            }
            .followsEclipse()
        }
        .alert(confirming.map { "Move \($0.plan.title) to \(clock($0.start))?" } ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { b in
            Button("Move to \(clock(b.start))") {
                model.move(b)
                t = nil
            }
            Button("Leave it", role: .cancel) { /* Closing is all it does. */ }
        } message: { b in Text(moveMessage(b)) }
        .alert("Not moved", isPresented: Binding(get: { model.moveError != nil }, set: { if !$0 { model.moveError = nil } })) {
            Button("OK", role: .cancel) { /* Closing is all it does. */ }
        } message: { Text(model.moveError ?? "") }
        .onChange(of: model.offset) {
            leave()
            // Followed "Find a time" to a later day: show the time there.
            if let a = keeping, let s = model.shown {
                (keeping, finding, activity) = (nil, true, a)
                if let d = found(s, a).start { look(d, s) }
            }
        }
        // A link in a sheet that opens the map or another tab.
        .onChange(of: app.tab) { sheet = nil }
        .onChange(of: app.now) { keepInDay() }
        .sensoryFeedback(.selection, trigger: t.flatMap { model.shown?.day.timeline.moment($0).plan?.id })
    }

    private func clock(_ d: Date) -> String { model.clock(d) }

    private func moveMessage(_ b: BetterTime) -> String {
        let leave = b.depart.map { " You would leave at \(clock($0))." } ?? ""
        let what = b.plan.source == .calendar ? " This changes the event in your calendar, on this day only." : ""
        return "It is at \(clock(b.plan.start)) now.\(leave) Forecast: \(b.why)\(what)"
    }

    // MARK: What it says

    private func says(_ s: DayModel.Shown) -> Day.Advice {
        if finding {
            guard let activity else { return .init(kicker: "Find a time", head: "What for?", body: "Pick something below. It looks for a stretch that suits it between your plans.", tone: .good, planID: nil) }
            let f = found(s, activity)
            let next = f.start != nil ? "" : later.map { " The next good time is \(dayName($0.offset)) at \(clock($0.time.start!))." } ?? " Nor in the days ahead."
            return .init(kicker: f.start == nil ? "\(activity.title), \(dayName(model.offset))" : "Best for \(activity.title.lowercased())", head: f.head, body: f.body + next, tone: f.start == nil ? .caution : .good, planID: nil)
        }
        if let t { return s.day.advice(at: t) }
        return s.overview
    }

    private func found(_ s: DayModel.Shown, _ a: Activity) -> FoundTime { s.day.find(a, from: s.start, to: s.end) }

    /// The weather in the picture, which the buttons take their colour from.
    private var tone: SkyTone { model.shown.map { $0.path.state(at: at($0)).tone } ?? .unknown }

    private func at(_ s: DayModel.Shown) -> Date { min(max(t ?? s.day.from, s.start), s.end) }

    // MARK: The picture

    private func picture(_ s: DayModel.Shown) -> some View {
        let now = at(s)
        return SceneView(state: s.path.state(at: now), moving: app.tab == .day && scenePhase == .active && sheet == nil)
            .overlay(alignment: .topLeading) { words(says(s), s) }
            .contentShape(Rectangle())
            .gesture(drag(s))
            .clipped()
            // Rows of text over a drawing: one thing to VoiceOver, moved through like a slider.
            .accessibilityElement(children: .contain)
    }

    private func words(_ a: Day.Advice, _ s: DayModel.Shown) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text(a.kicker).font(.headline)
                Spacer(minLength: 8)
                dayMenu
            }
            Text(a.head)
                .font(.system(.largeTitle, weight: .heavy))
                .lineLimit(4)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
            if !a.body.isEmpty {
                Text(a.body).font(.body.weight(.semibold)).lineLimit(6).minimumScaleFactor(0.8)
            }
            if !finding {
                HStack(spacing: 8) {
                    Button { sheet = .moment(at(s)) } label: { Label("Details", systemImage: "chevron.right").labelStyle(TrailingIcon()) }
                    if t == nil { Button { sheet = .weather } label: { Label("7 days", systemImage: "chevron.right").labelStyle(TrailingIcon()) }.accessibilityLabel("Forecast for 7 days") }
                }
                .buttonStyle(SceneButton())
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .frame(maxWidth: 560, alignment: .leading)
    }

    private var dayMenu: some View {
        Menu {
            ForEach(0..<7, id: \.self) { o in
                Button { model.show(o) } label: {
                    if o == model.offset { Label(model.title(o), systemImage: "checkmark") } else { Text(model.title(o)) }
                }
            }
            Divider()
            Button(model.calendar.access == .on ? "My calendar" : "Use my calendar", systemImage: "calendar") { sheet = .calendar }
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await app.refresh(); model.reload() } }
        } label: {
            Label(model.title(model.offset), systemImage: "chevron.down").labelStyle(TrailingIcon())
        }
        .buttonStyle(SceneButton())
        .accessibilityLabel("Day: \(model.title(model.offset))")
    }

    private func drag(_ s: DayModel.Shown) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { g in
                gliding?.cancel()
                if dragFrom == nil {
                    dragFrom = at(s)
                    leaveFinding()
                }
                // A thumb's width is about an hour.
                look(dragFrom!.addingTimeInterval(-g.translation.width / 62 * 3600), s)
            }
            .onEnded { _ in dragFrom = nil }
    }

    private func look(_ d: Date, _ s: DayModel.Shown) { t = min(max(d, s.day.from), s.end.addingTimeInterval(-60)) }

    /// Moves through the day to a time.
    private func glide(to d: Date, _ s: DayModel.Shown) {
        gliding?.cancel()
        let from = at(s)
        guard !reduceMotion else { return look(d, s) }
        gliding = Task {
            let begun = Date.now
            while !Task.isCancelled {
                let k = min(1, Date.now.timeIntervalSince(begun) / 0.7)
                look(from.addingTimeInterval(d.timeIntervalSince(from) * (1 - pow(1 - k, 3))), s)
                if k >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func leaveFinding() { finding = false; activity = nil; later = nil }

    /// "today", "tomorrow", "Friday": inside a sentence.
    private func dayName(_ o: Int) -> String { o < 2 ? model.title(o).lowercased() : model.title(o) }

    /// Back to the day in one line.
    private func leave() {
        gliding?.cancel()
        leaveFinding()
        t = nil
    }

    /// Time passes: a moment left behind moves up to now, and after midnight "today" is another day.
    private func keepInDay() {
        guard let s = model.shown else { return }
        if app.now.timeIntervalSince(s.day.now) > 50 { model.rebuild() }
        if let x = t, x < app.now { t = app.now }
    }

    // MARK: The panel

    private func panel(_ s: DayModel.Shown) -> some View {
        VStack(spacing: 10) {
            DayStrip(shown: s, cells: finding ? activity.map { found(s, $0).cells } : nil, t: at(s), spoken: { d in let a = s.day.advice(at: d); return "\(a.kicker). \(a.head)" }) { d in
                gliding?.cancel()
                leaveFinding()
                look(d, s)
            }
            if finding { activities(s) } else { chips(s) }
            buttons(s)
            Text(model.sourceLine(now: app.now)).font(.caption2).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }

    private func chips(_ s: DayModel.Shown) -> some View {
        // What is over is no longer something to do.
        let plans = s.day.timeline.plans.filter { $0.end > s.day.now }
        let here = t.map { s.day.timeline.moment($0) }
        let current = here?.leg?.planID ?? here?.plan?.id
        return ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if plans.isEmpty { calendarChip }
                    ForEach(plans) { p in
                        Button {
                            if current == p.id { sheet = .plan(p) } else { leaveFinding(); glide(to: p.start.addingTimeInterval(min(720, p.duration / 3)), s) }
                        } label: {
                            VStack(spacing: 1) {
                                Text(clock(p.start)).font(.footnote.weight(.semibold))
                                Text(p.title).font(.subheadline.weight(.heavy)).lineLimit(1).frame(maxWidth: typeSize.isAccessibilitySize ? 260 : 130)
                            }
                        }
                        .buttonStyle(ChipStyle(on: current == p.id, bad: s.troubled.contains(p.id)))
                        .contextMenu { Button("Details", systemImage: "info.circle") { sheet = .plan(p) } }
                        .accessibilityLabel("\(p.title), \(clock(p.start))\(s.troubled.contains(p.id) ? ", weather in the way" : "")")
                        .accessibilityAction(named: "Details") { sheet = .plan(p) }
                        .id(p.id)
                    }
                    Button { sheet = .newPlan(nil) } label: { Label(plans.isEmpty ? "Add a plan" : "Add", systemImage: "plus") }
                        .buttonStyle(ChipStyle(on: false, bad: false))
                    if !plans.isEmpty { calendarChip }
                }
                .padding(.horizontal, 2)
                .frame(minHeight: 56)
            }
            .onChange(of: current) { if let current { withAnimation(reduceMotion ? nil : .default) { reader.scrollTo(current, anchor: .center) } } }
        }
    }

    /// Offered until the calendar is on; after that it is in Settings.
    @ViewBuilder private var calendarChip: some View {
        if model.calendar.access != .on {
            Button { sheet = .calendar } label: { Label("Use my calendar", systemImage: "calendar") }.buttonStyle(ChipStyle(on: false, bad: false))
        }
    }

    private func activities(_ s: DayModel.Shown) -> some View {
        HStack(spacing: 8) {
            ForEach(Activity.allCases) { a in
                Button {
                    activity = a
                    later = found(s, a).start == nil ? model.later(a) : nil
                    if let d = found(s, a).start { glide(to: d, s) }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: Self.symbol(a)).font(.headline)
                        Text(Self.short(a)).font(.caption.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(ChipStyle(on: activity == a, bad: false))
                .accessibilityLabel(a.title)
            }
        }
        .frame(minHeight: 56)
    }

    private static func short(_ a: Activity) -> String {
        switch a {
        case .walk: "Walk"
        case .eat: "Eat outside"
        case .wash: "Dry washing"
        case .stars: "See stars"
        }
    }

    private static func symbol(_ a: Activity) -> String {
        switch a {
        case .walk: "figure.walk"
        case .eat: "fork.knife"
        case .wash: "tshirt"
        case .stars: "sparkles"
        }
    }

    @ViewBuilder private func buttons(_ s: DayModel.Shown) -> some View {
        HStack(spacing: 8) {
            if finding {
                if let a = activity, let d = found(s, a).start {
                    Button("Add to my day") {
                        model.save(DayPlan(title: a.planTitle, start: d, end: d.addingTimeInterval(a.length), outdoors: true))
                        leaveFinding()
                        look(d, s)
                    }
                    .buttonStyle(BigButton(.main))
                }
                if let a = activity, found(s, a).start == nil, let l = later {
                    Button("\(model.title(l.offset)), \(clock(l.time.start!))") {
                        keeping = a
                        model.show(l.offset)
                    }
                    .buttonStyle(BigButton(.main))
                }
                Button("Back to my day") { leave() }.buttonStyle(BigButton(.outline))
            } else {
                let current = t.flatMap { d in let m = s.day.timeline.moment(d); return m.leg?.planID ?? m.plan?.id }
                let fix = t == nil ? s.fix : current.flatMap { s.fixes[$0] }
                if let f = fix {
                    Button(f.plan.movable ? "Move \(f.plan.title) to \(clock(f.start))" : "\(f.plan.title): better at \(clock(f.start))") {
                        if f.plan.movable { confirming = f } else { sheet = .plan(f.plan) }
                    }
                    .buttonStyle(BigButton(.red))
                } else if model.undo != nil && t == nil {
                    Button("Undo the move") { model.undoMove() }.buttonStyle(BigButton(.outline))
                }
                if t != nil {
                    Button("Whole day") { leave() }.buttonStyle(BigButton(fix == nil ? .main : .outline))
                }
                if t == nil || fix == nil {
                    Button("Find a time") { gliding?.cancel(); t = nil; finding = true }.buttonStyle(BigButton(fix == nil && t == nil && model.undo == nil ? .main : .outline))
                }
            }
        }
    }

    // MARK: Very large text

    /// At the accessibility text sizes the words leave the picture and everything scrolls.
    private func large(_ s: DayModel.Shown) -> some View {
        let a = says(s)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SceneView(state: s.path.state(at: at(s)), moving: app.tab == .day && scenePhase == .active && sheet == nil).frame(height: 220).clipped()
                VStack(alignment: .leading, spacing: 10) {
                    Text(a.kicker).font(.headline)
                    Text(a.head).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(a.body)
                    Button("Details") { sheet = .moment(at(s)) }.buttonStyle(.bordered)
                    Button("Forecast for 7 days") { sheet = .weather }.buttonStyle(.bordered)
                    Picker("Day", selection: Binding(get: { model.offset }, set: { model.show($0) })) { ForEach(0..<7, id: \.self) { Text(model.title($0)).tag($0) } }
                }
                .padding(.horizontal)
                panel(s)
            }
        }
    }
}

// MARK: - The strip

/// The day as two rows: what the forecast shows, half hour by half hour, and the plans. A handle moves through it.
struct DayStrip: View {
    let shown: DayModel.Shown
    /// While finding a time: whether each half hour suits.
    let cells: [Bool]?
    let t: Date
    let spoken: (Date) -> String
    let move: (Date) -> Void
    @Environment(\.colorScheme) private var scheme

    private var span: TimeInterval { shown.end.timeIntervalSince(shown.start) }
    private func x(_ d: Date, _ w: CGFloat) -> CGFloat { w * min(1, max(0, d.timeIntervalSince(shown.start) / span)) }

    /// Every third hour, by name.
    private var labels: some View {
        GeometryReader { g in
            let w = g.size.width - 14
            ForEach(hours, id: \.self) { h in
                Text(shown.day.clock(h)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).fixedSize()
                    .position(x: 7 + x(h, w), y: g.size.height - 7)
            }
        }
    }

    private var hours: [Date] {
        stride(from: shown.start.timeIntervalSince1970, to: shown.end.timeIntervalSince1970, by: 3600).map { Date(timeIntervalSince1970: ($0 / 3600).rounded(.up) * 3600) }
            // Room for the label at both ends.
            .filter { $0.timeIntervalSince(shown.start) > span * 0.05 && shown.end.timeIntervalSince($0) > span * 0.05 }
            .enumerated().filter { $0.offset % 3 == 1 }.map(\.element)
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 14
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let colours: [Color] = cells.map { $0.map { $0 ? DayColors.wet : DayColors.none } } ?? shown.cells.map(\.color)
                    let one = size.width / Double(max(1, colours.count))
                    for (i, c) in colours.enumerated() { ctx.fill(Path(CGRect(x: Double(i) * one, y: 0, width: one + 0.5, height: size.height)), with: .color(c)) }
                }
                .frame(width: w, height: 16).clipShape(RoundedRectangle(cornerRadius: 5)).offset(x: 7, y: 6)
                ForEach(shown.day.timeline.plans) { p in
                    let a = x(p.start, w)
                    RoundedRectangle(cornerRadius: 4).fill(shown.troubled.contains(p.id) ? DayColors.bad : Color.primary)
                        .frame(width: max(5, x(p.end, w) - a), height: 14).offset(x: 7 + a, y: 27)
                }
                ForEach(shown.day.timeline.legs) { l in
                    let a = x(l.depart, w)
                    Rectangle().fill(Color.secondary).frame(width: max(2, x(l.arrive, w) - a), height: 3).offset(x: 7 + a, y: 32.5)
                }
                RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary, lineWidth: 3).background(RoundedRectangle(cornerRadius: 7).fill(Color(.systemBackground).opacity(0.35)))
                    .frame(width: 14, height: 48).overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.systemBackground), lineWidth: 2).padding(-1))
                    .offset(x: x(t, w))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in move(shown.start.addingTimeInterval(span * (v.location.x - 7) / w)) })
        }
        .frame(height: 48)
        .overlay(alignment: .bottom) { labels.offset(y: 15).allowsHitTesting(false) }
        .padding(.bottom, 15)
        .accessibilityElement()
        .accessibilityLabel("Time of day")
        .accessibilityValue(spoken(t))
        .accessibilityAdjustableAction { d in
            switch d {
            case .increment: move(t.addingTimeInterval(1800))
            case .decrement: move(t.addingTimeInterval(-1800))
            default: break
            }
        }
    }
}

extension EnvironmentValues {
    /// The weather outside at the moment shown on My day.
    @Entry var skyTone = SkyTone.cloud
}

enum DayColors {
    static let wet = Color(hex: 0x0B6470)
    static let bad = Color(hex: 0xC2330B)
    static let sun = Color(hex: 0xF3D58A)
    static let grey = Color(hex: 0xB9C4CC)
    static let night = Color(hex: 0x9AA6B8)
    static let none = Color(.systemGray4)
}

// MARK: - Buttons

private struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.title; configuration.icon.font(.caption.bold()) }
    }
}

/// Outlined in white, over the picture.
private struct SceneButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.bold()).foregroundStyle(.white)
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 11).fill(.black.opacity(configuration.isPressed ? 0.35 : 0.14)))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white, lineWidth: 1.5))
            // 44 points to touch.
            .padding(.vertical, 4).contentShape(Rectangle())
    }
}

/// The colour the weather gives a button: full, or as a light wash with an edge.
private struct Tinted: ViewModifier {
    enum Look { case full, wash, bad }
    let look: Look
    let corner: CGFloat
    /// The chosen one among red ones.
    var ringed = false
    @Environment(\.skyTone) private var tone

    private var fill: Color {
        switch look {
        case .full: Color(hex: tone.fill)
        case .wash: Color(hex: tone.fill).opacity(0.2)
        case .bad: DayColors.bad
        }
    }

    private var ink: Color {
        switch look {
        case .full: Color(hex: tone.ink)
        case .wash: .primary
        case .bad: .white
        }
    }

    private var edge: Color {
        if ringed { return .primary }
        // Darker on white and lighter on black, so the edge shows on both.
        return look == .wash ? Color(hex: tone.fill).mix(with: .primary, by: 0.35) : .clear
    }

    func body(content: Content) -> some View {
        content.foregroundStyle(ink)
            .background(RoundedRectangle(cornerRadius: corner).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(edge, lineWidth: ringed ? 3 : 1.5))
            .animation(.easeInOut(duration: 0.35), value: tone)
    }
}

private struct ChipStyle: ButtonStyle {
    let on: Bool
    let bad: Bool

    private var look: Tinted.Look {
        if bad { return .bad }
        return on ? .full : .wash
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.bold())
            .padding(.horizontal, 12).frame(minHeight: 52)
            .modifier(Tinted(look: look, corner: 11, ringed: bad && on))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

struct BigButton: ButtonStyle {
    enum Kind { case main, red, outline }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    func makeBody(configuration: Configuration) -> some View {
        let look: Tinted.Look = switch kind {
        case .main: .full
        case .red: .bad
        case .outline: .wash
        }
        configuration.label.font(.headline).lineLimit(2).minimumScaleFactor(0.75).multilineTextAlignment(.center)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 50)
            .modifier(Tinted(look: look, corner: 13))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

extension DayModel.Cell {
    var color: Color {
        switch self {
        case .unknown: DayColors.none
        case .bad: DayColors.bad
        case .wet: DayColors.wet
        case .night: DayColors.night
        case .grey: DayColors.grey
        case .sun: DayColors.sun
        }
    }
}

import Foundation
import StormScopeKit

/// What the drawing shows at one moment. All of it comes from the plans, the forecast and the sun's position.
struct SceneState: Equatable {
    enum Mode: Equatable { case rest, sit, walk, run, dog, drive }
    enum Building: Equatable { case home, house, office, school, diner, park }
    struct Spot: Equatable {
        var x: Double
        var kind: Building
    }
    struct Sign: Equatable {
        var x: Double
        var title: String
        var word: String
        var severity: Condition.Severity
    }

    /// Degrees the sun is above the horizon.
    var alt = 20.0
    /// 0 to 1.
    var cloud = 0.3
    /// mm an hour.
    var rain = 0.0
    var snows = false
    var fog = false
    /// Thunder in the forecast.
    var storm = false
    /// 0 to 1: how frozen the ground looks.
    var ice = 0.0
    var gustMph = 5.0
    var tempF = 60.0
    /// −1 (rising) to 1 (setting).
    var sunX = 0.0
    /// How far along the day's path, in points.
    var x = 0.0
    var mode = Mode.rest
    var winter = false
    var spots: [Spot] = [Spot(x: 0, kind: .home)]
    var signs: [Sign] = []
    /// Whether there is a forecast behind it.
    var known = true

    /// The weather drawn, as the buttons' colour. Frozen ground alone, up to half, is only cold.
    var tone: SkyTone {
        SkyTone(known: known, storm: storm, snowOrIce: snows || ice > 0.6, rain: rain > 0, fog: fog, light: alt > -4, cloud: cloud)
    }
}

/// The day laid out as one path, so any time can be drawn.
struct ScenePath {
    private struct Move {
        var from: Date
        var to: Date
        var length: Double
        var start: Double
        var mode: SceneState.Mode
    }

    private var moves: [Move] = []
    private var spots: [SceneState.Spot] = []
    private var signs: [SceneState.Sign] = []
    private let day: Day
    private let winter: Bool

    init(_ day: Day) {
        self.day = day
        var x = 0.0
        spots = [.init(x: 0, kind: .home)]
        let tl = day.timeline
        // Trips, and plans that are themselves a walk or a run, move the scene along.
        for l in tl.legs {
            let length = l.mode == .walk ? min(1200, max(800, l.duration * 0.6)) : min(5200, max(1200, l.duration * 0.6))
            moves.append(Move(from: l.depart, to: l.arrive, length: length, start: 0, mode: l.mode == .walk ? .walk : .drive))
        }
        for p in tl.plans { if let m = Self.motion(p) { moves.append(Move(from: p.start, to: p.end, length: m == .run ? 1400 : 1000, start: 0, mode: m)) } }
        moves.sort { $0.from < $1.from }
        for i in moves.indices {
            moves[i].start = x
            let m = moves[i]
            if m.mode == .drive, let l = tl.legs.first(where: { $0.depart == m.from }), case .ready(let c)? = day.drives[l.id] {
                for s in c.option.stretches {
                    let f = l.duration > 0 ? s.start.timeIntervalSince(l.depart) / l.duration : 0
                    // Clear of the buildings at the two ends.
                    let at = min(max(f * m.length, 220), m.length - 200)
                    if let last = signs.last, x + at - last.x < 150 { continue }
                    signs.append(.init(x: x + at, title: day.clock(s.start), word: s.name, severity: s.severity))
                }
            }
            x += m.length
            let leg = tl.legs.first { $0.depart == m.from }
            let plan = tl.plans.first { $0.id == leg?.planID } ?? (leg == nil ? tl.plans.first { $0.start == m.from } : nil)
            spots.append(.init(x: x, kind: leg == nil || leg?.isHome == true ? .home : Self.building(plan)))
        }
        let month = Calendar.current.component(.month, from: day.from)
        let north = tl.home.lngLat.lat >= 0
        winter = north ? [11, 12, 1, 2, 3].contains(month) : [5, 6, 7, 8, 9].contains(month)
    }

    private static func motion(_ p: DayPlan) -> SceneState.Mode? {
        let w = Set(p.title.lowercased().split { !$0.isLetter }.map(String.init))
        guard p.isOutdoors else { return nil }
        if w.contains("dog") { return .dog }
        if !w.isDisjoint(with: ["run", "running", "jog", "jogging"]) { return .run }
        if !w.isDisjoint(with: ["walk", "walking", "hike", "hiking"]) { return .walk }
        return nil
    }

    private static func building(_ p: DayPlan?) -> SceneState.Building {
        guard let p else { return .house }
        let w = Set("\(p.title) \(p.place?.name ?? "")".lowercased().split { !$0.isLetter }.map(String.init))
        if !w.isDisjoint(with: ["school", "elementary", "class", "college", "university", "daycare", "library"]) { return .school }
        if !w.isDisjoint(with: ["dinner", "lunch", "breakfast", "brunch", "coffee", "cafe", "restaurant", "diner", "bar", "grill", "shop", "store", "market", "groceries"]) { return .diner }
        if p.isOutdoors { return .park }
        if !w.isDisjoint(with: ["work", "office", "meeting", "dentist", "doctor", "clinic", "hospital", "appointment", "bank", "gym", "hotel", "airport"]) { return .office }
        return .house
    }

    func state(at t: Date) -> SceneState {
        var s = SceneState()
        let m = day.timeline.moment(t)
        let here = m.leg.map { l in
            // On the way the light changes from one end to the other.
            let k = l.duration > 0 ? t.timeIntervalSince(l.depart) / l.duration : 1
            return LngLat(lng: l.from.lngLat.lng + (l.to.lngLat.lng - l.from.lngLat.lng) * k, lat: l.from.lngLat.lat + (l.to.lngLat.lat - l.from.lngLat.lat) * k)
        } ?? m.place.lngLat
        s.alt = Sun.altitude(t, at: here)
        // Before or after the sun's highest point, by which way it is going.
        let rising = Sun.altitude(t.addingTimeInterval(300), at: here) > s.alt
        let noon = Self.noonAltitude(near: t, at: here)
        let down = min(1, max(0, (noon - s.alt) / max(1, noon + 6)))
        s.sunX = (rising ? -1 : 1) * down.squareRoot()
        for mv in moves { s.x = mv.start + mv.length * min(1, max(0, t.timeIntervalSince(mv.from) / max(1, mv.to.timeIntervalSince(mv.from)))); if t < mv.to { break } }
        if let mv = moves.last(where: { $0.from <= t && t < $0.to }) {
            s.mode = mv.mode
        } else if let p = m.plan, p.isOutdoors {
            s.mode = .sit
        }
        s.winter = winter
        s.spots = spots
        s.signs = signs
        weather(&s, t, m)
        return s
    }

    /// Now is what is read now, as the line above the picture says; later is the hour's forecast.
    private func read(_ h: HourPoint, _ f: PlaceForecast, _ t: Date) -> HourPoint {
        guard abs(t.timeIntervalSince(day.now)) < 600, abs(day.now.timeIntervalSince(f.current.time)) < 3600, let code = f.current.code else { return h }
        var h = h
        h.code = code
        if WMO.isFalling(code) { h.precipProb = 100 }
        return h
    }

    private func weather(_ s: inout SceneState, _ t: Date, _ m: DayTimeline.Moment) {
        guard let f = day.forecast(m.place), let hour = f.hour(at: t) else {
            s.cloud = 0.95
            s.known = false
            return
        }
        let h = read(hour, f, t)
        let k = t.timeIntervalSince(h.time) / 3600
        let next = f.hour(at: t.addingTimeInterval(3600))
        let mix = { (a: Double?, b: Double?, d: Double) -> Double in
            guard let a else { return d }
            return a + ((b ?? a) - a) * k
        }
        let o = Outside(h)
        s.known = o.kind != .unknown
        s.cloud = mix(h.cloudPct, next?.cloudPct, 50) / 100
        s.gustMph = mix(h.windMs.map { max($0, (h.gustMs ?? 0) * 0.8) }, next?.windMs.map { max($0, (next?.gustMs ?? 0) * 0.8) }, 3) * 2.237
        let c = mix(h.tempC, next?.tempC, 12)
        s.tempF = c * 9 / 5 + 32
        s.rain = o.isWet ? max(0.25, h.precipMm ?? 0.25) : 0
        s.snows = o.kind == .snow
        s.ice = o.kind == .ice || o.kind == .snow ? 1 : min(1, max(0, -c / 6)) * (s.winter ? 0.5 : 0)
        s.fog = o.kind == .fog
        s.storm = o.kind == .storm
        // On a drive, what the forecast shows at that point of the route.
        if let l = m.leg, case .ready(let c)? = day.drives[l.id], let x = c.option.stretches.last(where: { $0.start <= t }) {
            s.rain = 0
            s.snows = false
            s.fog = false
            s.storm = x.condition.code == "storm"
            s.known = x.condition != .noForecast
            s.ice = 0
            switch x.condition.code {
            case "rain": s.rain = 0.8
            case "heavy-rain", "storm": s.rain = 5
            case "snow", "heavy-snow":
                s.rain = x.condition.code == "snow" ? 1 : 4
                s.snows = true
                s.ice = 0.8
            case "ice":
                s.rain = x.name.hasPrefix("Snow") ? 1 : 0.4
                s.snows = x.name.hasPrefix("Snow")
                s.ice = 1
            case "wind": s.gustMph = max(s.gustMph, 35)
            case "fog": s.fog = true
            default: break
            }
        }
        if s.rain > 0 || s.fog { s.cloud = max(s.cloud, 0.85) }
    }

    private static func noonAltitude(near t: Date, at p: LngLat) -> Double {
        // Solar noon from the longitude is within 16 minutes, close enough to place the drawn sun.
        let day = (t.timeIntervalSince1970 + p.lng * 240) / 86400
        let noon = (day.rounded(.down) + 0.5) * 86400 - p.lng * 240
        return Sun.altitude(Date(timeIntervalSince1970: noon), at: p)
    }
}

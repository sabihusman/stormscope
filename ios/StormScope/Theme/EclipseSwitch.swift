import Observation
import QuartzCore
import SwiftUI

/// The eclipse light / dark switch (from Sabih's Birdbrain): a glass pill whose sun is covered by a dark disc, shows a corona at the half-way point, and comes out as a crescent
/// moon. Everything drawn follows from one number, `p`: 0 light, 0.5 totality, 1 dark. A tap glides `p` over 1.8 s at
/// a steady speed; a drag sets it from the finger; letting go settles on the nearer side. The page dims to black by
/// totality, where the theme is swapped unseen, then lifts.
nonisolated struct EclipseLook: Equatable {
    static let duration: TimeInterval = 1.8
    private static let ramp = 0.2

    let p, d, lo, t, tc, rays, occ, ox, oy, mg, gm, gs: Double
    /// RGB 0–255 of the sun / moon body and of the rays.
    let body: [Int]
    let ray: [Int]
    let veil: Double


    private static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func sstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = clamp01((x - a) / (b - a))
        return t * t * (3 - 2 * t)
    }
    /// Rounds each channel, halves up.
    private static func mix(_ a: [Double], _ b: [Double], _ t: Double) -> [Int] {
        (0..<3).map { Int((a[$0] + (b[$0] - a[$0]) * t + 0.5).rounded(.down)) }
    }

    /// `style` gives the sun's colour in light mode, the amber of its last sliver, and the moon's colour.
    init(_ position: Double, style: EclipseStyle = .standard) {
        let sun = style.sun.map(Double.init), amber = style.amber.map(Double.init), moon = style.moon.map(Double.init)
        let p = Self.clamp01(position)
        let off = abs(p - 0.5)
        let d = Self.sstep(0.08, 0.62, p)
        let heat = Self.sstep(0.2, 0.44, p) // the sun's last sliver glows amber as it is covered
        var ox: Double, oy: Double
        if p <= 0.5 {
            let s = p / 0.5 // the disc comes in from the lower right, from behind the rim of the glass…
            ox = 84 * (1 - s)
            oy = 36 * (1 - s)
        } else {
            let s = (p - 0.5) / 0.5 // …covers the sun, then moves on a little and leaves a crescent
            let e = 1 - (1 - s) * (1 - s)
            ox = -8.5 * e
            oy = -3.7 * e
        }
        self.p = p
        self.d = d
        lo = 1 - d * d
        t = 1 - Self.sstep(0, 0.34, off)
        tc = 1 - Self.sstep(0.02, 0.13, off)
        rays = 1 - Self.sstep(0.26, 0.46, p)
        occ = Self.sstep(0, 0.08, p) * (1 - Self.sstep(0.58, 0.88, p))
        self.ox = ox
        self.oy = oy
        mg = Self.sstep(0.62, 1, p)
        gm = 1 - Self.sstep(0, 0.4, p)
        gs = Self.sstep(0.6, 1, p)
        body = p <= 0.5 ? Self.mix(sun, amber, heat) : Self.mix(amber, moon, Self.sstep(0.5, 0.7, p))
        ray = Self.mix(sun, amber, heat)
        veil = p <= 0.5 ? Self.sstep(0, 0.5, p) : 1 - Self.sstep(0.5, 0.9, p)
    }

    /// A tap's timing: eases in over the first fifth, constant speed through the eclipse, eases out.
    static func ease(_ u: Double) -> Double {
        let x = clamp01(u)
        let vmax = 1 / (1 - ramp)
        if x < ramp { return vmax * x * x / (2 * ramp) }
        if x > 1 - ramp { return 1 - vmax * (1 - x) * (1 - x) / (2 * ramp) }
        return vmax * (x - ramp / 2)
    }

    /// After a drag is let go: decelerate onto the side.
    static func settle(_ u: Double) -> Double {
        let a = 1 - u
        return 1 - a * a * a
    }
}

/// The switch's state, shared by the header (the switch) and the app (the veil and which theme shows).
@MainActor
@Observable
final class Eclipse {
    private(set) var p: Double
    /// The theme on screen: flips at p = 0.5, under the veil.
    private(set) var showsDark: Bool
    private(set) var target: Double
    @ObservationIgnored private var animation: Glide?
    @ObservationIgnored private var dragStart: Double?
    /// The person's choice, to remember.
    @ObservationIgnored var onChoose: (Bool) -> Void = { _ in }

    init(dark: Bool) {
        p = dark ? 1 : 0
        target = dark ? 1 : 0
        showsDark = dark
    }

    /// The switch's colours (set once, from the app's palette).
    @ObservationIgnored var style: EclipseStyle = .standard

    var look: EclipseLook { EclipseLook(p, style: style) }

    /// The phone's setting changed while no choice is stored: glide there, storing nothing.
    func follow(dark: Bool) {
        guard (dark ? 1.0 : 0) != target else { return }
        target = dark ? 1 : 0
        animate(to: target, reduceMotion: false)
    }

    func toggle(reduceMotion: Bool) { choose(dark: target != 1, reduceMotion: reduceMotion) }

    func choose(dark: Bool, reduceMotion: Bool) {
        target = dark ? 1 : 0
        onChoose(dark)
        animate(to: target, reduceMotion: reduceMotion)
    }

    /// A drag along the track: `along` points, `travel` the thumb's whole run.
    func drag(along: Double, travel: Double) {
        if dragStart == nil {
            animation?.stop()
            animation = nil
            dragStart = p
        }
        set(dragStart! + along / travel)
    }

    func endDrag(reduceMotion: Bool, along: Double) {
        dragStart = nil
        choose(dark: reduceMotion ? along > 0 : p >= 0.5, reduceMotion: reduceMotion)
    }

    private func set(_ next: Double) {
        p = min(1, max(0, next))
        let dark = p >= 0.5
        if dark != showsDark { showsDark = dark }
    }

    private func animate(to: Double, reduceMotion: Bool) {
        animation?.stop()
        animation = nil
        let from = p
        let dist = abs(to - from)
        if reduceMotion || dist < 0.002 {
            set(to)
            return
        }
        let full = dist > 0.97
        let duration = full ? EclipseLook.duration : max(0.32, EclipseLook.duration * 0.8 * dist)
        var elapsed: Double = 0
        // On every screen refresh: smooth at 60 or 120 Hz, where a 16 ms timer gave uneven steps.
        animation = Glide { [weak self] dt in
            elapsed += Eclipse.step(dt)
            let u = min(1, elapsed / duration)
            self?.set(from + (to - from) * (full ? EclipseLook.ease(u) : EclipseLook.settle(u)))
            return u < 1
        }
    }

    /// How far the glide moves for a frame that took `dt` seconds: at most two 60 Hz frames' worth, so when the app
    /// stalls (the theme swap at totality re-draws every screen, 65 ms in the simulator) the glide waits at totality
    /// and carries on smoothly, instead of jumping on.
    nonisolated static func step(_ dt: Double) -> Double { min(max(0, dt), 2.0 / 60) }
}

/// Calls `tick` with each frame's duration on every screen refresh, until it returns false or `stop()` is called.
@MainActor
final class Glide {
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private let tick: (Double) -> Bool

    init(tick: @escaping (Double) -> Bool) {
        self.tick = tick
        let link = CADisplayLink(target: Target(self), selector: #selector(Target.fire(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    fileprivate func fire(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = last.map { now - $0 } ?? 0
        last = now
        if !tick(dt) { stop() }
    }

    /// The display link holds its target strongly; this keeps that from holding the glide.
    @MainActor private final class Target: NSObject {
        weak var glide: Glide?
        init(_ glide: Glide) { self.glide = glide }
        @objc func fire(_ link: CADisplayLink) {
            if let glide { glide.fire(link) } else { link.invalidate() }
        }
    }
}

/// The switch as drawn in the header: 60 pt wide, in a 44 pt tall target.
struct EclipseSwitch: View {
    let eclipse: Eclipse
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragAlong: Double?

    private let ew: CGFloat = 60
    private var eh: CGFloat { ew * 0.46 }
    private var pad: CGFloat { ew * 0.035 }
    private var tw: CGFloat { ew * 0.5 }
    private var th: CGFloat { eh - 2 * pad }
    private var travel: CGFloat { ew - 2 * pad - tw }

    var body: some View {
        let L = eclipse.look
        ZStack {
            // The warm glow that blooms behind the switch at totality.
            Circle()
                .fill(RadialGradient(colors: [Color(red: 1, green: 0.65, blue: 0.25).opacity(0.5),
                                              Color(red: 1, green: 0.52, blue: 0.16).opacity(0.2), .clear],
                                     center: .center, startRadius: 0, endRadius: ew * 1.15 * 0.72))
                .frame(width: ew * 2.3, height: ew * 2.3)
                .scaleEffect(0.62 + 0.38 * L.t)
                .opacity(L.t)
                .allowsHitTesting(false)
            track(L)
        }
        .frame(width: ew, height: 44)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                let along = g.translation.width
                if dragAlong == nil && abs(along) < 4 { return } // still a tap
                dragAlong = along
                if !reduceMotion { eclipse.drag(along: along, travel: travel) }
            }
            .onEnded { _ in
                if let along = dragAlong { eclipse.endDrag(reduceMotion: reduceMotion, along: along) } else { eclipse.toggle(reduceMotion: reduceMotion) }
                dragAlong = nil
            })
        .accessibilityElement()
        .accessibilityLabel("Dark mode")
        .accessibilityValue(eclipse.target == 1 ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { eclipse.toggle(reduceMotion: reduceMotion) }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if eclipse.target != 1 { eclipse.choose(dark: true, reduceMotion: reduceMotion) }
            case .decrement: if eclipse.target != 0 { eclipse.choose(dark: false, reduceMotion: reduceMotion) }
            @unknown default: break
            }
        }
    }

    private var S: EclipseStyle { eclipse.style }

    private func track(_ L: EclipseLook) -> some View {
        ZStack(alignment: .leading) {
            // The glass: the light track, the dark track on top as it darkens.
            Capsule().fill(LinearGradient(colors: S.lightTrack, startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().stroke(S.lightRim, lineWidth: 1))
                .opacity(L.lo)
            Capsule().fill(LinearGradient(colors: S.darkTrack, startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().stroke(S.darkRim, lineWidth: 1))
                .opacity(L.d)
            // Ghost moon on the right while light, ghost sun on the left while dark.
            Image(systemName: "moon.fill").font(.system(size: eh * 0.36))
                .foregroundStyle(S.ghostMoon).opacity(L.gm * 0.36)
                .position(x: ew - pad - tw / 2, y: eh / 2)
            Image(systemName: "sun.max.fill").font(.system(size: eh * 0.36))
                .foregroundStyle(S.ghostSun).opacity(L.gs * 0.26)
                .position(x: pad + tw / 2, y: eh / 2)
            thumb(L).offset(x: pad + L.p * travel)
        }
        .frame(width: ew, height: eh)
    }

    private func thumb(_ L: EclipseLook) -> some View {
        ZStack {
            Capsule().fill(LinearGradient(colors: S.lightThumb, startPoint: .top, endPoint: .bottom))
                .opacity(L.lo)
            Capsule().fill(LinearGradient(colors: S.darkThumb, startPoint: .top, endPoint: .bottom))
                .opacity(L.d)
            // The glass's shine.
            Capsule().fill(LinearGradient(colors: [.white.opacity(0.8 * L.lo + 0.2 * L.d), .clear], startPoint: .top, endPoint: .bottom))
                .frame(width: tw * 0.74, height: th * 0.36)
                .offset(y: -th * 0.26)
            // What sits inside the glass is clipped to it, so the disc slides in from behind the rim.
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(red: 1, green: 0.69, blue: 0.27).opacity(0.6), Color(red: 1, green: 0.59, blue: 0.16).opacity(0.2), .clear],
                                             center: .center, startRadius: 0, endRadius: th * 0.75 * 0.7))
                    .frame(width: th * 1.5, height: th * 1.5)
                    .opacity(L.tc)
                icon(L)
                    .frame(width: th * 1.06, height: th * 1.06)
                    .shadow(color: Color(red: 1, green: 0.84, blue: 0.59).opacity(L.mg * 0.8), radius: ew * 0.022)
            }
            .frame(width: tw, height: th) // the glow is larger than the glass: it must not size the thumb
            .clipShape(Capsule())
        }
        .frame(width: tw, height: th)
    }

    /// The sun, rays, corona and the dark disc, in the icon's units (-50…50, the sun 15 units in radius).
    private func icon(_ L: EclipseLook) -> some View {
        Canvas { ctx, size in
            let k = size.width / 100
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.scaleBy(x: k, y: k)
            let rgb = { (c: [Int]) in Color(red: Double(c[0]) / 255, green: Double(c[1]) / 255, blue: Double(c[2]) / 255) }
            var rays = Path()
            for i in 0..<8 {
                let a = Double(i) * .pi / 4
                rays.move(to: CGPoint(x: cos(a) * 21.5, y: sin(a) * 21.5))
                rays.addLine(to: CGPoint(x: cos(a) * 28, y: sin(a) * 28))
            }
            ctx.stroke(rays, with: .color(rgb(L.ray).opacity(L.rays)), style: StrokeStyle(lineWidth: 4.6, lineCap: .round))
            let disc = { (r: Double, x: Double, y: Double) in Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
            // The body with the disc's bite taken out (the web app's SVG mask).
            ctx.drawLayer { layer in
                layer.fill(disc(15, 0, 0), with: .color(rgb(L.body)))
                layer.blendMode = .destinationOut
                layer.fill(disc(16.5, L.ox, L.oy), with: .color(.black))
            }
            // The corona at totality.
            ctx.drawLayer { layer in
                layer.opacity = L.tc
                layer.addFilter(.blur(radius: 2.4))
                layer.stroke(disc(18, 0, 0), with: .color(Color(eclipseHex: 0xFF9A2E)), lineWidth: 5)
            }
            ctx.stroke(disc(17.3, 0, 0), with: .color(Color(eclipseHex: 0xFFC266).opacity(L.tc)), lineWidth: 1.5)
            ctx.stroke(disc(17.1, 0, 0), with: .color(Color(eclipseHex: 0xFFF1D0).opacity(L.tc)), lineWidth: 0.55)
            // The dark disc itself.
            ctx.fill(disc(16.5, L.ox, L.oy), with: .color(Color(eclipseHex: 0x090504).opacity(L.occ)))
        }
    }
}

/// The switch's colours. `.standard` is Birdbrain's champagne and bronze glass; make your own from the app's palette
/// (see ECLIPSE_SWITCH.md, "Matching your app's colours"). The eclipse itself (corona, glow, the dark disc) keeps its
/// own colours in every app: that is the effect.
nonisolated struct EclipseStyle: Sendable {
    /// The track's gradient, top to bottom (3–4 colours), and its rim, in light and in dark.
    var lightTrack: [Color]
    var lightRim: Color
    var darkTrack: [Color]
    var darkRim: Color
    /// The thumb's gradient, top to bottom (3 colours), in light and in dark.
    var lightThumb: [Color]
    var darkThumb: [Color]
    /// The faint moon on the light track and the faint sun on the dark track.
    var ghostMoon: Color
    var ghostSun: Color
    /// RGB 0–255: the sun's ink on the light thumb, the amber of its last sliver, and the moon on the dark thumb.
    var sun: [Int]
    var amber: [Int]
    var moon: [Int]
    /// What the page dims to at totality (near-black).
    var veil: Color

    static let standard = EclipseStyle(
        lightTrack: [Color(eclipseHex: 0xC7A164), Color(eclipseHex: 0xDBBE87), Color(eclipseHex: 0xECD9AE), Color(eclipseHex: 0xF6E9CB)],
        lightRim: Color(red: 150 / 255, green: 108 / 255, blue: 48 / 255, opacity: 0.36),
        darkTrack: [Color(eclipseHex: 0x110C08), Color(eclipseHex: 0x1E1610), Color(eclipseHex: 0x2D231A), Color(eclipseHex: 0x3A2E22)],
        darkRim: Color(red: 196 / 255, green: 148 / 255, blue: 84 / 255, opacity: 0.3),
        lightThumb: [Color(eclipseHex: 0xFFFAF0), Color(eclipseHex: 0xF6E9CF), Color(eclipseHex: 0xE5CD9D)],
        darkThumb: [Color(eclipseHex: 0x6B5745), Color(eclipseHex: 0x46382B), Color(eclipseHex: 0x291F18)],
        ghostMoon: Color(eclipseHex: 0x6E4C1B),
        ghostSun: Color(eclipseHex: 0xFFE2B4),
        sun: [58, 42, 23], amber: [255, 179, 71], moon: [248, 234, 208],
        veil: Color(eclipseHex: 0x070403))
}

/// The page's dimming during the eclipse, in a view of its own: it changes on every frame of the glide, and read in
/// the root view it would make the whole app's body run again each time (a stutter).
struct EclipseVeil: View {
    let eclipse: Eclipse

    var body: some View {
        eclipse.style.veil.opacity(eclipse.look.veil).allowsHitTesting(false)
    }
}

/// The stored choice: "light", "dark", or "" (none yet: follow the phone's setting).
nonisolated enum EclipseChoice {
    static let key = "eclipse.theme"

    static func resolve(stored: String, system: ColorScheme) -> ColorScheme {
        switch stored {
        case "dark": .dark
        case "light": .light
        default: system
        }
    }
}

nonisolated extension Color {
    /// 0xRRGGBB in sRGB.
    init(eclipseHex hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

import MetalKit
import StormScopeKit
import SwiftUI

/// The view from the day: sky, weather, and where the person is, drawn from the forecast. With Reduce Motion it is a
/// still picture that changes only when the time does.
struct SceneView: View {
    let state: SceneState
    var moving: Bool
    /// Darker behind the words.
    var words = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // Seen for a moment, until the drawing is ready.
            LinearGradient(colors: state.alt > 0 ? [Color(hex: 0x3F6F9E), Color(hex: 0xC9D8DE)] : [Color(hex: 0x0D1530), Color(hex: 0x2A355C)], startPoint: .top, endPoint: .bottom)
            SceneCanvas(state: state, moving: moving, still: reduceMotion)
            if words {
                LinearGradient(stops: [.init(color: .black.opacity(0.40), location: 0), .init(color: .black.opacity(0.27), location: 0.38), .init(color: .clear, location: 0.68)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            GeometryReader { g in
                ForEach(state.signs.filter { abs($0.x - state.x) < g.size.width / 2 + 90 }, id: \.x) { s in
                    SignCard(sign: s).position(x: g.size.width / 2 + s.x - state.x, y: g.size.height - 168)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// On a drive: the time, and the forecast for where the car would be.
private struct SignCard: View {
    let sign: SceneState.Sign

    var body: some View {
        let (back, ink): (UInt, Color) = switch sign.severity {
        case .clear: (0xFFFFFF, Color(hex: 0x14181C))
        case .caution: (0x0B6470, .white)
        case .hazardous: (0xF7A583, Color(hex: 0x14181C))
        case .severe: (0xC2330B, .white)
        }
        VStack(spacing: 1) {
            Text(sign.title).font(.caption.weight(.semibold)).opacity(0.85)
            Text(sign.word).font(.subheadline.weight(.heavy)).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.7)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 11).padding(.vertical, 6)
        .frame(maxWidth: 142)
        .background(Color(hex: back), in: RoundedRectangle(cornerRadius: 11))
        .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

extension Color {
    init(hex: UInt) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

private struct SceneCanvas: UIViewRepresentable {
    let state: SceneState
    let moving: Bool
    let still: Bool

    func makeCoordinator() -> SceneRenderer { SceneRenderer(state) }

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: ScenePipeline.device)
        v.colorPixelFormat = .bgra8Unorm
        v.isOpaque = false
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        v.autoResizeDrawable = false
        v.isUserInteractionEnabled = false
        v.delegate = context.coordinator
        context.coordinator.view = v
        return v
    }

    func updateUIView(_ v: MTKView, context: Context) {
        let r = context.coordinator
        r.show(state, still: still)
        // Asleep off screen; with Reduce Motion, one picture per change.
        v.enableSetNeedsDisplay = still
        v.isPaused = still || !moving
        if still { v.setNeedsDisplay() }
    }

    static func dismantleUIView(_ v: MTKView, coordinator _: SceneRenderer) {
        v.isPaused = true
        v.delegate = nil
    }
}

/// The compiled drawing, made once and kept.
@MainActor
private enum ScenePipeline {
    static let device = MTLCreateSystemDefaultDevice()
    static let queue = device?.makeCommandQueue()
    private static var made: Task<MTLRenderPipelineState?, Never>?

    static func state() async -> MTLRenderPipelineState? {
        if let made { return await made.value }
        guard let device else { return nil }
        let t = Task.detached(priority: .userInitiated) { () -> MTLRenderPipelineState? in
            guard let lib = try? await device.makeLibrary(source: SceneShader.source, options: nil) else { return nil }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "sceneVertex")
            d.fragmentFunction = lib.makeFunction(name: "sceneFragment")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try? await device.makeRenderPipelineState(descriptor: d)
        }
        made = t
        return await t.value
    }
}

/// Moves the picture towards what the forecast says, a little each frame: the weather eases from one state to the
/// next, and the car or the walker keeps travelling while a moment is looked at.
@MainActor
private final class SceneRenderer: NSObject, MTKViewDelegate {
    weak var view: MTKView?
    private var pipeline: MTLRenderPipelineState?
    private var goal: SceneState
    private var still = false

    // What is drawn now.
    private var now: SceneState
    private var snow = 0.0
    private var fog = 0.0
    private var road = 0.0
    private var mode: SceneState.Mode
    private var shows = 1.0
    private var speed = 0.0
    private var pitch = 0.0
    private var phase = 0.0
    /// How far the ground has gone by since the scene opened, beyond the day's own path.
    private var travelled = 0.0
    /// How far the place just left has been carried behind.
    private var trail = 0.0
    private var last: CFTimeInterval?
    private var clock = 0.0
    private var flash = 0.0
    private var nextFlash = 5.0
    private var settledFor = 0.0

    init(_ s: SceneState) {
        goal = s
        now = s
        mode = s.mode
        super.init()
        snow = s.snows ? 1 : 0
        fog = s.fog ? 1 : 0
        road = s.mode == .drive ? 1 : 0
        Task {
            pipeline = await ScenePipeline.state()
            if still { view?.setNeedsDisplay() }
        }
    }

    func show(_ s: SceneState, still: Bool) {
        if s != goal { settledFor = 0 }
        goal = s
        self.still = still
    }

    // MARK: Each frame

    private static func ease(_ a: inout Double, _ b: Double, _ dt: Double, _ tau: Double) { a += (b - a) * (1 - exp(-dt / tau)) }

    private func jump() {
        now = goal
        mode = goal.mode
        (snow, fog, road) = (goal.snows ? 1 : 0, goal.fog ? 1 : 0, goal.mode == .drive ? 1 : 0)
        (shows, speed, pitch, trail, flash) = (1, 0, 0, 0, 0)
        // A step held mid-stride.
        phase = 0.9
        if goal.mode == .walk || goal.mode == .run || goal.mode == .dog { speed = 1 }
    }

    private func step(_ dt: Double, width: Double) {
        clock += dt
        settledFor += dt
        let before = now.x
        // The day's place follows the finger closely; a jump to another day does not fly there.
        if abs(goal.x - now.x) > 4000 { now.x = goal.x } else { Self.ease(&now.x, goal.x, dt, 0.06) }
        Self.ease(&now.alt, goal.alt, dt, 0.15)
        Self.ease(&now.sunX, goal.sunX, dt, 0.15)
        Self.ease(&now.cloud, goal.cloud, dt, 0.35)
        Self.ease(&now.ice, goal.ice, dt, 0.35)
        Self.ease(&now.gustMph, goal.gustMph, dt, 0.6)
        Self.ease(&now.tempF, goal.tempF, dt, 0.2)
        Self.ease(&fog, goal.fog ? 1 : 0, dt, 0.35)
        // Rain turns to snow only while little is falling.
        let same = (goal.snows ? 1.0 : 0) == snow
        Self.ease(&now.rain, same ? goal.rain : 0, dt, same ? 0.4 : 0.12)
        if !same && now.rain < 0.03 { snow = goal.snows ? 1 : 0 }
        now.winter = goal.winter
        now.spots = goal.spots

        // One figure fades before the next appears.
        if mode != goal.mode {
            shows -= dt / 0.14
            if shows <= 0 { mode = goal.mode; shows = 0; speed = 0 }
        } else {
            shows = min(1, shows + dt / 0.18)
        }
        Self.ease(&road, mode == .drive ? 1 : 0, dt, 0.12)

        // Travelling on its own, unless the place ahead is already in view.
        let ahead = now.spots.map { $0.x - now.x }.filter { $0 > 1 }.min() ?? .infinity
        let pace: Double = switch mode {
        case .walk: 62
        case .dog: 56
        case .run: 150
        case .drive: 270
        case .rest, .sit: 0
        }
        let dragged = (now.x - before) / max(dt, 0.001)
        let own = ahead > width / 2 + 130 && abs(dragged) < 30 ? pace : 0
        let v = own + dragged
        let held = speed
        Self.ease(&speed, min(1, abs(v) / max(40, pace * 0.8)), dt, mode == .drive ? 0.7 : 0.25)
        let mine = own * speed
        travelled += mine * dt
        if pace > 0 && own > 0 { trail += mine * dt } else if pace == 0 || abs(dragged) > 30 { Self.ease(&trail, 0, dt, 0.18) }
        // The nose lifts pulling away and dips when slowing.
        Self.ease(&pitch, max(-0.022, min(0.022, -(speed - held) / max(dt, 0.001) * 0.02)), dt, 0.18)
        let going = mine + max(-900, min(900, dragged))
        phase += going * dt * turnPerPoint
        phase = phase.truncatingRemainder(dividingBy: 2 * .pi * 10)

        // Far lightning: a soft glow in the clouds, seconds apart.
        flash *= exp(-dt / 0.22)
        if goal.storm, clock > nextFlash {
            flash = 0.55
            nextFlash = clock + .random(in: 7...16)
        }
    }

    private static func kind(_ b: SceneState.Building) -> Float {
        switch b {
        case .home: 0
        case .house: 1
        case .office: 2
        case .school: 3
        case .diner: 4
        case .park: 5
        }
    }

    /// How far a wheel or a stride turns for each point of ground.
    private var turnPerPoint: Double {
        switch mode {
        case .drive: 1 / 12.4
        case .run: 2 * .pi / 150
        case .rest, .sit, .walk, .dog: 2 * .pi / 76
        }
    }

    private var frameRate: Int {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return 24 }
        return settledFor < 1.2 || pace60 ? 60 : 30
    }

    private var modeNumber: Float {
        switch mode {
        case .rest: 0
        case .sit: 1
        case .walk: 2
        case .run: 3
        case .dog: 4
        case .drive: 5
        }
    }

    func mtkView(_: MTKView, drawableSizeWillChange _: CGSize) { /* draw(in:) sets the size itself. */ }

    func draw(in view: MTKView) {
        guard let pipeline, view.bounds.width > 1, view.bounds.height > 1 else { return }
        // Two pixels per point are enough for a painting, and half the work of three.
        let scale = min(2, view.contentScaleFactor)
        let px = CGSize(width: (view.bounds.width * scale).rounded(), height: (view.bounds.height * scale).rounded())
        if view.drawableSize != px { view.drawableSize = px }
        let t = CACurrentMediaTime()
        let dt = min(0.05, max(0, t - (last ?? t)))
        last = t
        if still { jump() } else { step(dt, width: view.bounds.width) }
        // Smooth under the finger, slower when only the weather moves.
        let rate = frameRate
        if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable, let buffer = ScenePipeline.queue?.makeCommandBuffer(),
              let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var u = [SIMD4<Float>](repeating: .zero, count: 6 + SceneShader.maxSpots)
        // The ground repeats; keeping the numbers small keeps them exact.
        let ground = travelled + now.x
        let near = now.spots.map { s -> (Double, SceneState.Building) in (s.x - now.x - (s.x <= now.x + 1 ? trail : 0), s.kind) }
            .filter { abs($0.0) < view.bounds.width / 2 + 170 }.prefix(SceneShader.maxSpots)
        u[0] = SIMD4(Float(view.bounds.width), Float(view.bounds.height), Float(scale), Float(clock.truncatingRemainder(dividingBy: 3600)))
        u[1] = SIMD4(Float(now.alt), Float(now.sunX), Float(now.cloud), Float(now.rain))
        u[2] = SIMD4(Float(snow), Float(now.ice), Float(fog), Float(now.gustMph))
        u[3] = SIMD4(0, Float(ground), modeNumber, Float(max(0, min(1, shows))))
        u[4] = SIMD4(now.winter ? 1 : 0, Float(now.tempF), Float(flash), Float(road))
        u[5] = SIMD4(Float(phase), Float(pitch), Float(near.count), Float(speed))
        for (i, s) in near.enumerated() { u[6 + i] = SIMD4(Float(s.0), Self.kind(s.1), 0, 0) }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: u.count * MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    /// A moving car or runner needs the smoother rate.
    private var pace60: Bool { (mode == .drive || mode == .run) && speed > 0.2 }
}

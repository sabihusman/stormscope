import MapLibre
import StormScopeKit
import UIKit

/// The wind on the map as a light drift: a few short, faint streaks that move the way the wind is blowing, faster in
/// stronger wind, and look the same at every zoom (the web app's wind particles). It replaced a lattice of arrows,
/// which hid the radar under it and said nothing about speed. With Reduce Motion on, the streaks stand still.
@MainActor
final class WindStreaksView: UIView {
    /// The wind (m/s towards east and north) at a point, or nil where there is no data.
    var wind: ((LngLat) -> (u: Double, v: Double)?)?
    weak var map: MLNMapView?
    var reduceMotion = false {
        didSet { if reduceMotion != oldValue { sync() } }
    }
    /// Shown only with the cloud, rain and wind overlay.
    var active = false {
        didSet { if active != oldValue { sync() } }
    }

    private struct Particle {
        var p: CGPoint
        /// Seconds lived, and the life it was given.
        var age: Double
        var life: Double
    }

    private static let buckets = 4
    private var particles: [Particle] = []
    private var layers: [CAShapeLayer] = []
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        for b in 0..<Self.buckets {
            let l = CAShapeLayer()
            l.fillColor = nil
            l.lineWidth = 1.6
            l.lineCap = .round
            l.opacity = Float(0.16 + Double(b) / Double(Self.buckets - 1) * 0.34)
            layer.addSublayer(l)
            layers.append(l)
        }
        applyColor()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: WindStreaksView, _) in v.applyColor() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applyColor() {
        let c = UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1).cgColor
        for l in layers { l.strokeColor = c }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sync()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for l in layers { l.frame = bounds }
        if reduceMotion { drawStill() }
    }

    /// The map moved or the frame changed: the still drawing (Reduce Motion) follows.
    func refresh() {
        if active, reduceMotion { drawStill() }
    }

    private func sync() {
        let run = active && window != nil && !reduceMotion
        isHidden = !active
        if run, link == nil {
            last = 0
            let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            l.add(to: .main, forMode: .common)
            link = l
        } else if !run {
            link?.invalidate()
            link = nil
        }
        if !active {
            for l in layers { l.path = nil }
        } else if reduceMotion {
            drawStill()
        }
    }

    /// About one streak per 5 500 square points: 60 on a phone, up to 160 on an iPad.
    private var count: Int { min(160, max(40, Int(bounds.width * bounds.height / 5500))) }

    private func spawn() -> Particle {
        Particle(p: CGPoint(x: .random(in: 0...max(1, bounds.width)), y: .random(in: 0...max(1, bounds.height))), age: 0, life: .random(in: 2.5...5))
    }

    /// The wind at a point of the screen as a direction on screen (unit vector) and a speed (m/s).
    private func flow(at p: CGPoint) -> (dx: Double, dy: Double, speed: Double)? {
        guard let map, let wind else { return nil }
        let c = map.convert(p, toCoordinateFrom: self)
        guard let w = wind(LngLat(lng: c.longitude, lat: c.latitude)) else { return nil }
        let sp = hypot(w.u, w.v)
        guard sp >= 0.3 else { return nil }
        // East/north to screen right/up, turned with the map.
        let b = map.direction * .pi / 180
        let ex = w.u / sp
        let ny = -w.v / sp
        return (ex * cos(b) + ny * sin(b), -ex * sin(b) + ny * cos(b), sp)
    }

    /// On-screen speed follows the wind's speed only: 16 pt/s in a light air, up to 72 pt/s in a gale.
    private static func pointsPerSecond(_ speed: Double) -> Double { min(72, 16 + speed * 4) }

    @objc private func tick(_ l: CADisplayLink) {
        let dt = last == 0 ? 0 : min(0.1, l.timestamp - last)
        last = l.timestamp
        guard bounds.width > 0, map != nil else { return }
        if particles.count != count { particles = (0..<count).map { _ in spawn() } }
        let paths = (0..<Self.buckets).map { _ in CGMutablePath() }
        for i in particles.indices {
            var q = particles[i]
            q.age += dt
            guard q.age < q.life, bounds.insetBy(dx: -20, dy: -20).contains(q.p), let f = flow(at: q.p) else {
                particles[i] = spawn()
                continue
            }
            let v = Self.pointsPerSecond(f.speed)
            q.p.x += f.dx * v * dt
            q.p.y += f.dy * v * dt
            particles[i] = q
            // A streak is what its particle covered in about the last third of a second; it fades in and out.
            let tail = v * min(0.33, q.age)
            let fade = min(1, q.age / 0.4, (q.life - q.age) / 0.6)
            let strength = min(1, 0.35 + f.speed / 14) * fade
            let b = min(Self.buckets - 1, max(0, Int(strength * Double(Self.buckets))))
            paths[b].move(to: CGPoint(x: q.p.x - f.dx * tail, y: q.p.y - f.dy * tail))
            paths[b].addLine(to: q.p)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (b, p) in paths.enumerated() { layers[b].path = p }
        CATransaction.commit()
    }

    /// Reduce Motion: the same few streaks, standing still, on an even lattice.
    private func drawStill() {
        guard bounds.width > 0 else { return }
        let cols = bounds.width < 600 ? 5 : 9
        let rows = max(4, Int((Double(cols) * bounds.height / bounds.width).rounded()))
        let paths = (0..<Self.buckets).map { _ in CGMutablePath() }
        for r in 0..<rows {
            for c in 0..<cols {
                let p = CGPoint(x: (Double(c) + 0.5) / Double(cols) * bounds.width, y: (Double(r) + 0.5) / Double(rows) * bounds.height)
                guard let f = flow(at: p) else { continue }
                let len = Self.pointsPerSecond(f.speed) * 0.33
                let b = min(Self.buckets - 1, Int(min(1, 0.35 + f.speed / 14) * Double(Self.buckets)))
                let head = CGPoint(x: p.x + f.dx * len / 2, y: p.y + f.dy * len / 2)
                paths[b].move(to: CGPoint(x: p.x - f.dx * len / 2, y: p.y - f.dy * len / 2))
                paths[b].addLine(to: head)
                // A small head, since nothing moves to show which way.
                for turn in [2.6, -2.6] {
                    let a = atan2(f.dy, f.dx) + turn
                    paths[b].move(to: head)
                    paths[b].addLine(to: CGPoint(x: head.x + cos(a) * 5, y: head.y + sin(a) * 5))
                }
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (b, p) in paths.enumerated() { layers[b].path = p }
        CATransaction.commit()
    }
}

extension ForecastController {
    /// The nowcast wind at a point for a frame: the nearest grid point of the block that holds it.
    func wind(at p: LngLat, frame: Int) -> (u: Double, v: Double)? {
        for b in visibleBlocks {
            guard let nc = b.nowcast, nc.n > 1, !nc.frames.isEmpty,
                  p.lng >= nc.bbox.west, p.lng <= nc.bbox.east, p.lat >= nc.bbox.south, p.lat <= nc.bbox.north else { continue }
            let f = nc.frames[min(max(0, frame), nc.frames.count - 1)]
            let c = Int(((p.lng - nc.bbox.west) / (nc.bbox.east - nc.bbox.west) * Double(nc.n - 1)).rounded())
            let r = Int(((p.lat - nc.bbox.south) / (nc.bbox.north - nc.bbox.south) * Double(nc.n - 1)).rounded())
            let i = r * nc.n + c
            guard f.u.indices.contains(i), f.v.indices.contains(i) else { continue }
            return (f.u[i], f.v[i])
        }
        return nil
    }
}

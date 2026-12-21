import Foundation

// The map's one playback clock (from src/components/PlaybackBar.tsx): a time axis built from the imagery frames,
// and the frame each layer shows for a clock time.

public enum Playback {
    /// Seconds per step while playing (radar frames are 10 min apart).
    public static let step: TimeInterval = 0.45
    /// Radar frames further than this from the clock are hidden.
    public static let radarTolerance: TimeInterval = 12 * 60

    /// Index of the time nearest `t`, or nil for an empty list.
    public static func nearest(_ times: [Date], to t: Date) -> Int? {
        guard !times.isEmpty else { return nil }
        var best = 0
        for i in times.indices where abs(times[i].timeIntervalSince(t)) < abs(times[best].timeIntervalSince(t)) { best = i }
        return best
    }

    /// The radar frame for a clock time; nil when no frame is within the tolerance. Live (nil clock) = newest past frame.
    public static func radarFrame(_ r: RadarData, clock: Date?) -> Int? {
        guard !r.frames.isEmpty else { return nil }
        guard let clock else { return r.frames.lastIndex { $0.kind == .past } ?? r.frames.count - 1 }
        let times = r.frames.map(\.time)
        let i = nearest(times, to: clock)!
        return abs(times[i].timeIntervalSince(clock)) <= radarTolerance ? i : nil
    }

    /// The satellite frame for a clock time: the nearest within 10 min, else the newest (GOES runs ~1 h behind; never hidden).
    public static func satFrame(_ s: SatFrames, clock: Date?) -> Int? {
        guard !s.times.isEmpty else { return nil }
        guard let clock else { return s.times.count - 1 }
        let i = nearest(s.times, to: clock)!
        return abs(s.times[i].timeIntervalSince(clock)) <= 600 ? i : s.times.count - 1
    }

    /// The next tick after the one nearest `current`, wrapping to the first.
    public static func next(_ ticks: [Date], after current: Date) -> Date? {
        guard let i = nearest(ticks, to: current) else { return nil }
        return ticks[(i + 1) % ticks.count]
    }

    /// "Now", "25 min ago", "2 h 10 min ago", "+20 min": the playback label for a frame.
    public static func label(_ t: Date, now: Date) -> String {
        let d = t.timeIntervalSince(now)
        if abs(d) < 5 * 60 { return "Now" }
        if d < 0 { return TimeText.agoLabel(t, now: now) }
        return TimeText.relOffset(from: now, to: t)
    }
}

extension TimeText {
    /// Playback label for a past frame: "25 min ago", "2 h 58 min ago", "3 h ago".
    public static func agoLabel(_ t: Date, now: Date) -> String {
        let m = max(0, Int((now.timeIntervalSince(t) / 60).rounded()))
        if m < 60 { return "\(m) min ago" }
        let h = m / 60
        let r = m % 60
        return r > 0 ? "\(h) h \(r) min ago" : "\(h) h ago"
    }

    /// Relative offset such as "+2 h 30 min" or "−10 min".
    public static func relOffset(from: Date, to: Date) -> String {
        let min = Int((to.timeIntervalSince(from) / 60).rounded())
        let sign = min < 0 ? "−" : "+"
        let a = abs(min)
        if a < 60 { return "\(sign)\(a) min" }
        let h = a / 60
        let m = a % 60
        return m > 0 ? "\(sign)\(h) h \(m) min" : "\(sign)\(h) h"
    }
}

extension Geo {
    /// 8-point direction from one point to another, for "12 mi NE of Des Moines" (port of `bearingLabel`).
    public static func bearingLabel(from a: LngLat, to b: LngLat) -> String {
        let dLng = (b.lng - a.lng) * cos((a.lat + b.lat) / 2 * .pi / 180)
        let dLat = b.lat - a.lat
        let deg = (atan2(dLng, dLat) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return ["N", "NE", "E", "SE", "S", "SW", "W", "NW"][Int((deg / 45).rounded()) % 8]
    }
}

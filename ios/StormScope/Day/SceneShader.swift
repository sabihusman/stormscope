/// The scene, drawn by the graphics chip: every pixel is worked out from the forecast's numbers. It is compiled when
/// the app first shows it, so building the app needs no separate shader compiler.
///
/// Coordinates are points, x from the middle of the picture and y downwards, with the ground at a fixed distance from
/// the bottom of a 604-point picture; a taller view has more sky.
enum SceneShader {
    static let maxSpots = 24

    static let source = #"""
#include <metal_stdlib>
using namespace metal;

struct U {
    float4 view;    // width, height, pixels per point, seconds
    float4 sky;     // sun's altitude in degrees, sun's x (-1...1), cloud 0...1, rain mm/h
    float4 air;     // snow 0/1, ice 0...1, fog 0...1, wind mph
    float4 path;    // x along the day, extra travel, mode, how much of the figure shows
    float4 more;    // winter 0/1, temperature F, lightning 0...1, road (1) or path (0)
    float4 body;    // step or wheel phase, pitch, number of spots, how fast 0...1
    float4 spots[24]; // x, kind
};

// Modes: 0 rest, 1 sit, 2 walk, 3 run, 4 dog, 5 drive. Kinds: 0 home, 1 house, 2 office, 3 school, 4 diner, 5 park.

struct V { float4 pos [[position]]; };
vertex V sceneVertex(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    return { float4(p * 2 - 1, 0, 1) };
}

// ---- Tools

static float h1(float n) { return fract(sin(n * 127.1) * 43758.5453); }
static float h2(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * f * (f * (f * 6 - 15) + 10);
    return mix(mix(h2(i), h2(i + float2(1, 0)), f.x), mix(h2(i + float2(0, 1)), h2(i + 1), f.x), f.y);
}
static float noise1(float x) { float i = floor(x), f = fract(x); f = f * f * (3 - 2 * f); return mix(h1(i), h1(i + 1), f); }
static float fbm(float2 p, int n) {
    float a = 0.5, s = 0, t = 0;
    for (int i = 0; i < n; i++) { s += a * noise(p); t += a; p = float2(1.6 * p.x + 1.2 * p.y, -1.2 * p.x + 1.6 * p.y) + 7.3; a *= 0.5; }
    return s / t;
}
static float3 hex(uint h) { return float3((h >> 16) & 255, (h >> 8) & 255, h & 255) / 255.0; }
static float2 rot(float2 p, float a) { float c = cos(a), s = sin(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }
static float box(float2 p, float2 c, float2 h, float r) { float2 d = abs(p - c) - h + r; return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r; }
static float seg(float2 p, float2 a, float2 b, float ra, float rb) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0);
    return length(pa - ba * h) - mix(ra, rb, h);
}
static float smin(float a, float b, float k) { float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0); return mix(b, a, h) - k * h * (1 - h); }
template <int N> static float poly(float2 p, thread const float2 (&v)[N]) {
    float d = dot(p - v[0], p - v[0]), s = 1;
    for (int i = 0, j = N - 1; i < N; j = i, i++) {
        float2 e = v[j] - v[i], w = p - v[i];
        float2 b = w - e * clamp(dot(w, e) / dot(e, e), 0.0, 1.0);
        d = min(d, dot(b, b));
        bool3 c = bool3(p.y >= v[i].y, p.y < v[j].y, e.x * w.y > e.y * w.x);
        if (all(c) || all(!c)) s = -s;
    }
    return s * sqrt(d);
}

/// The light of the moment, worked out once per pixel.
struct Light {
    float px, t, day, dark, warm, cloud, wet, ice, fog, wind, winter, X;
    float3 top, mid, low, sun, amb;
    float2 sunAt;
    float cov(float d) const { return clamp(0.5 - d * px, 0.0, 1.0); }
    float soft(float d, float w) const { return smoothstep(w, -w, d); }
    float3 lit(float3 c) const { return c * amb + c * sun * warm * 0.3; }
};
static void over(thread float3 &c, float3 s, float a) { c = mix(c, s, clamp(a, 0.0, 1.0)); }

static void palette(float alt, float cloud, float day, thread float3 &top, thread float3 &mid, thread float3 &low) {
    const float a[6] = { -14, -6, 0, 8, 25, 60 };
    const uint z[6] = { 0x060A1C, 0x14214F, 0x27498A, 0x2C68B0, 0x1C60B2, 0x1257AA };
    const uint m[6] = { 0x0D1736, 0x3C4583, 0x8583AE, 0x78A9D6, 0x5299D8, 0x4390D6 };
    const uint l[6] = { 0x1E2D58, 0xC57C74, 0xFFAA6B, 0xFFE2B8, 0xD0E8F4, 0xC4E3F5 };
    int i = 0;
    while (i < 4 && alt > a[i + 1]) i++;
    float k = smoothstep(0.0, 1.0, clamp((alt - a[i]) / (a[i + 1] - a[i]), 0.0, 1.0));
    top = mix(hex(z[i]), hex(z[i + 1]), k);
    mid = mix(hex(m[i]), hex(m[i + 1]), k);
    low = mix(hex(l[i]), hex(l[i + 1]), k);
    float g = cloud * cloud;
    top = mix(top, mix(hex(0x0E131E), hex(0x4C5D70), day), g * 0.93);
    mid = mix(mid, mix(hex(0x1A2130), hex(0x8796A4), day), g * 0.93);
    low = mix(low, mix(hex(0x2B3344), hex(0xCBD3D6), day), g * 0.86);
}

// ---- Sky

static float cloudAt(float2 q) {
    float2 w = float2(noise(q * 1.7 + 3.1), noise(q * 1.7 + 11.7)) - 0.5;
    float big = fbm(q * 0.85 + w * 0.35, 3), puff = 0, a = 0.5;
    float2 r = q * 2.3 + w * 0.5;
    // Rounded heads: folded noise, finer and finer.
    for (int i = 0; i < 4; i++) { puff += a * (1 - abs(noise(r) * 2 - 1)); r = float2(1.6 * r.x + 1.2 * r.y, -1.2 * r.x + 1.6 * r.y) + 5.1; a *= 0.52; }
    return big * 0.68 + puff * 0.36;
}

static float3 skyColour(float2 p, thread const Light &L, float flash) {
    float e = (468 - p.y) / 430;
    float3 c = e < 0.38 ? mix(L.low, L.mid, smoothstep(0.0, 0.38, e)) : mix(L.mid, L.top, smoothstep(0.38, 1.15, e));
    float clear = 1 - L.cloud * L.cloud;

    // Stars.
    float night = smoothstep(0.55, 1.0, L.dark) * clear;
    if (night > 0.01 && e > 0) {
        for (int k = 0; k < 2; k++) {
            float s = k == 0 ? 27.0 : 15.0;
            float2 g = p / s + k * 17.0, id = floor(g);
            float r = h2(id);
            if (r > 0.62) {
                float2 o = float2(h2(id + 3.7), h2(id + 9.1)) * 0.7 + 0.15;
                float d = length(fract(g) - o) * s;
                float tw = 0.7 + 0.3 * sin(L.t * (1.0 + r * 2.5) + r * 60);
                float b = exp(-d * d * (k == 0 ? 1.3 : 3.2)) * (k == 0 ? 1.0 : 0.55) * (r - 0.62) * 2.6;
                c += mix(float3(0.75, 0.85, 1), float3(1, 0.88, 0.75), h2(id + 5.0)) * b * tw * night * smoothstep(0.02, 0.35, e);
            }
        }
        c += float3(0.10, 0.12, 0.20) * night * smoothstep(0.42, 0.75, fbm(float2(p.x * 0.004 + p.y * 0.006, p.y * 0.008 - p.x * 0.003) + 4.0, 4)) * smoothstep(0.1, 0.6, e) * 0.5;
    }

    // The sun and the light around it.
    float2 d2 = p - L.sunAt;
    float d = length(d2);
    float up = smoothstep(-5.0, 0.5, L.day * 24 - 12);
    float vis = up * mix(1.0, 0.10, L.cloud * L.cloud);
    c += L.sun * (exp(-d / 150) * 0.32 + exp(-d / 46) * 0.42) * vis;
    c += L.sun * exp(-abs(p.y - 462) / 70) * exp(-abs(d2.x) / 260) * L.warm * 0.45 * clear;
    over(c, mix(float3(1, 0.98, 0.92), float3(1, 0.86, 0.6), L.warm), smoothstep(17.0, 15.0, d) * up * (1 - smoothstep(0.55, 0.9, L.cloud)));

    // Clouds on a flat ceiling, so they shrink towards the horizon.
    if (L.cloud > 0.03 && e > 0) {
        float per = 1 / (e + 0.24);
        float2 q = float2((p.x + L.X * 0.03) * 0.0040 * per, per * 1.25);
        q.x -= L.t * (0.004 + L.wind * 0.0007);
        float n = cloudAt(q);
        float thr = mix(0.70, 0.20, pow(L.cloud, 0.8));
        float a = smoothstep(thr, thr + 0.22, n);
        if (a > 0.003) {
            float2 to = normalize(L.sunAt - p + float2(0, 1e-3));
            float n1 = cloudAt(q + to * 0.10), n2 = fbm(q + to * 0.26, 3);
            float thick = max(0.0, (n1 - thr) * 1.6 + (n2 - thr) * 0.9);
            float s = exp(-thick * 3.4);
            float3 hi = mix(mix(float3(0.17, 0.20, 0.30), float3(0.99, 0.99, 1.0), L.day), L.sun * 1.05, L.warm * 0.65);
            float3 lo = mix(mix(L.mid, L.top, 0.35), mix(float3(0.07, 0.09, 0.14), float3(0.55, 0.61, 0.69), L.day), 0.72);
            lo = mix(lo, float3(0.46, 0.33, 0.42), L.warm * 0.45 * (1 - L.cloud));
            float heavy = smoothstep(0.7, 1.0, L.cloud);
            hi = mix(hi, L.low * 0.96, heavy * 0.72);
            lo = mix(lo, mix(L.top, L.mid, 0.35), heavy * 0.6);
            float3 cc = mix(lo, hi, s);
            // Light through the thin edge towards the sun.
            cc += L.sun * exp(-d / 120) * (1 - a) * a * 1.6 * vis;
            cc += flash * float3(0.75, 0.8, 1) * smoothstep(0.35, 0.75, n) * 0.55;
            over(c, cc, a * smoothstep(0.0, 0.16, e) * mix(0.94, 0.85, heavy));
        }
    }
    return c + flash * float3(0.18, 0.2, 0.28);
}

// ---- Land

static float ridge(float x, float base, float amp, float wave, float seed) {
    return base - (noise1(x / wave + seed) - 0.5) * 2 * amp - (noise1(x / (wave * 0.31) + seed * 2.7) - 0.5) * amp * 0.5;
}
/// Woods along a ridge: uneven crowns, with gaps.
static float woods(float x, float h, float seed) {
    float m = smoothstep(0.42, 0.62, noise1(x / 130 + seed));
    float crowns = 0.55 + 0.45 * abs(sin(x / 5.3 + noise1(x / 7 + seed) * 5)) * noise1(x / 11 + seed * 3);
    return m * h * crowns;
}

static void turbine(thread float3 &c, float2 p, float s, float phase, float3 col, float dark, thread const Light &L) {
    float2 q = p / s;
    if (abs(q.x) > 46 || q.y > 8 || q.y < -150) return;
    float2 hub = float2(0, -100);
    float d = seg(q, float2(0, 6), hub, 2.1, 1.1);
    float2 r = q - hub;
    for (int i = 0; i < 3; i++) {
        float2 b = rot(r, -(phase + i * 2.0944));
        // A wide root, thinning to the tip, a little swept back.
        float k = clamp(b.x / 43, 0.0, 1.0);
        d = min(d, max(length(float2(b.x - clamp(b.x, 0.0, 43.0), b.y - k * k * 1.6)) - mix(1.7, 0.25, k), -b.x));
    }
    d = min(d, box(r, float2(1.2, 0), float2(3.0, 1.7), 1.2));
    float side = smoothstep(-1.6, 1.6, q.x) * 0.16;
    over(c, col * (1 - side), L.soft(d * s, 0.6));
    // The red lamp on top.
    float blink = smoothstep(0.86, 1.0, sin(L.t * 2.1)) * dark;
    c += float3(1, 0.12, 0.08) * exp(-length(r * s) / 3.2) * blink;
}

static float bareTree(float2 q, float seed, float sway) {
    float d = 1e9, len = 17, w = 1.9;
    float2 p = q;
    for (int i = 0; i < 6; i++) {
        d = min(d, seg(p, float2(0), float2(0, -len), w, w * 0.62));
        p.y += len * 0.94;
        p = rot(p, (h1(seed + i * 3.1) - 0.5) * 0.55 + sway * (0.3 + i * 0.2));
        p.x = abs(p.x);
        p = rot(p, -(0.40 + h1(seed + i) * 0.22));
        len *= 0.76;
        w *= 0.60;
    }
    return d;
}

static void tree(thread float3 &c, float2 q, float seed, float s, thread const Light &L, float haze, float front) {
    q /= s;
    if (abs(q.x) > 48 || q.y > 6 || q.y < -98) return;
    float sway = sin(L.t * (0.9 + h1(seed) * 0.5) + seed) * min(L.wind, 45.0) * 0.0011;
    q.x -= sway * q.y * q.y * 0.05 * 0.35;
    // Its shadow on the grass.
    over(c, c * 0.72, smoothstep(1.0, 0.0, length((q - float2(0, 1)) / float2(26, 3.2))) * 0.6);
    if (L.winter > 0.5) {
        float d = bareTree(q, seed, sway);
        float3 bark = L.lit(mix(hex(0x4B4038), hex(0x6B5B4C), smoothstep(2.0, -2.0, q.x)));
        over(c, mix(bark, L.low, haze), L.soft(d * s, 0.45) * front);
        // Snow or ice lies along the top of the branches.
        if (L.ice > 0.3) over(c, L.lit(float3(0.95, 0.97, 1)), L.soft(max(bareTree(q + float2(0, 1.1), seed, sway) * -1, d) * s, 0.4) * L.ice * front);
        return;
    }
    float tr = seg(q, float2(0, 2), float2(0, -34), 2.6, 1.6);
    over(c, mix(L.lit(hex(0x4F3F31)), L.low, haze), L.soft(tr * s, 0.5) * front);
    float d = 1e9, up = 0;
    for (int i = 0; i < 7; i++) {
        float a = i * 0.9 + h1(seed + i) * 0.7;
        float2 o = float2(cos(a) * 16 * h1(seed + i * 2.0), -52 + sin(a) * 14);
        float r = 13 + 6 * h1(seed + i * 5.0);
        float e = length(q - o) - r;
        if (e < d) up = (q.y - o.y) / r - (q.x - o.x) / r * sign(L.sunAt.x) * 0.5;
        d = smin(d, e, 5);
    }
    d += (noise(q * 0.42 + seed + sway * 40) - 0.5) * 6 + (noise(q * 0.95 + seed) - 0.5) * 1.8;
    float leaf = noise(q * 0.75 + seed * 3);
    float3 g = mix(hex(0x6FA84E), hex(0x24562F), clamp(up * 0.5 + 0.5 + (leaf - 0.5) * 0.55, 0.0, 1.0));
    over(c, mix(L.lit(g), L.low, haze), L.soft(d * s, 0.7) * front);
}

// ---- Buildings (q is measured from the middle of the building's foot)

static void window(thread float3 &c, float2 q, float2 at, float2 h, float lamp, thread const Light &L, float seed) {
    float d = box(q, at, h + 1.8, 0.8);
    over(c, L.lit(float3(0.95, 0.94, 0.90)), L.cov(d));
    float in = L.cov(box(q, at, h, 0.3));
    float2 r = (q - at) / h;
    float3 glass = mix(L.mid, L.low, clamp(r.y * 0.5 + 0.5, 0.0, 1.0)) * 0.72;
    glass += smoothstep(0.12, 0.0, abs(r.x * 0.6 + r.y * 0.5 - 0.15)) * 0.10 * L.day;
    float3 room = mix(float3(1.0, 0.78, 0.42), float3(1.0, 0.62, 0.28), clamp(length(r) * 0.6, 0.0, 1.0)) * (0.9 + 0.1 * h1(seed));
    // Curtains at both sides.
    room *= 1 - 0.28 * smoothstep(0.55, 0.72, abs(r.x));
    float3 g = mix(glass, room, lamp);
    over(c, g, in);
    float bars = min(abs(q.x - at.x), abs(q.y - at.y + h.y * 0.15)) - 0.6;
    over(c, L.lit(float3(0.93, 0.92, 0.88)), L.cov(max(bars, box(q, at, h, 0.3))));
    // A sill, with what lies on it.
    over(c, mix(L.lit(float3(0.85, 0.84, 0.80)), L.lit(float3(1)), L.ice), L.cov(box(q, at + float2(0, h.y + 2.6), float2(h.x + 3, 1.2), 0.5)));
    c += float3(1, 0.66, 0.3) * exp(-max(box(q, at, h, 0.3), 0.0) / 13) * lamp * L.dark * 0.38;
}

static float roofLine(float2 q, float halfW, float eave, float top, float inset) {
    const float2 v[4] = { float2(-halfW, eave), float2(-halfW + inset, top), float2(halfW - inset, top), float2(halfW, eave) };
    return poly(q, v);
}

static void snowTop(thread float3 &c, float2 q, float d, float dUp, thread const Light &L) {
    if (L.ice < 0.15) return;
    over(c, L.lit(float3(0.96, 0.98, 1.0)), L.cov(max(d, -dUp)) * smoothstep(0.15, 0.5, L.ice));
}

static void house(thread float3 &c, float2 q, float lamp, bool home, bool person, thread const Light &L) {
    float3 wall = home ? hex(0xEFE4D2) : hex(0xA5584A), roof = home ? hex(0x55504F) : hex(0x43484F), trim = float3(0.96, 0.95, 0.91);
    float side = 1 - 0.13 * smoothstep(-60.0, 64.0, q.x * (L.sunAt.x > 0 ? -1 : 1));
    // The chimney, and smoke when it is cold.
    float ch = box(q, float2(38, -118), float2(6.5, 16), 0.6);
    over(c, L.lit(hex(0x8C5548) * (0.86 + 0.14 * step(0.18, fract((q.y) / 4.2)))), L.cov(ch));
    over(c, L.lit(hex(0x6E423A)), L.cov(box(q, float2(38, -134), float2(8, 2), 0.5)));
    // Walls.
    float w = box(q, float2(0, -34), float2(66, 34), 0.5);
    float board = smoothstep(0.0, 0.16, fract(q.y / 5.2));
    float brick = min(smoothstep(0.0, 0.12, fract(q.y / 4.4)), smoothstep(0.0, 0.08, fract(q.x / 10 + 0.5 * step(0.5, fract(q.y / 8.8)))));
    float3 wc = wall * (home ? 0.93 + 0.07 * board : 0.86 + 0.14 * brick) * side;
    wc *= 1 - 0.34 * smoothstep(-54.0, -68.0, q.y);
    over(c, L.lit(wc), L.cov(w));
    over(c, L.lit(hex(0x8B857C) * side), L.cov(box(q, float2(0, -2.5), float2(67, 2.8), 0.4)));
    over(c, L.lit(trim * side), L.cov(min(box(q, float2(-64.5, -34), float2(1.8, 34), 0.2), box(q, float2(64.5, -34), float2(1.8, 34), 0.2))));
    // The roof, with rows of shingles.
    float r = roofLine(q, 80, -65, -116, 20);
    float row = fract(q.y / 6.0), tab = fract(q.x / 9 + 0.5 * floor(q.y / 6.0));
    float3 rc = roof * (0.9 + 0.18 * smoothstep(-66.0, -116.0, q.y)) * (0.86 + 0.14 * smoothstep(0.0, 0.25, row)) * (0.96 + 0.04 * step(0.08, tab)) * (0.95 + 0.1 * h2(floor(float2(q.x / 9 + 0.5 * floor(q.y / 6.0), q.y / 6.0))));
    over(c, L.lit(rc * side), L.cov(r));
    float drift = noise1(q.x / 9.0) * 4;
    snowTop(c, q, r, roofLine(q, 80, -72 + drift, -112, 23), L);
    if (L.ice > 0.15) over(c, L.lit(float3(0.95, 0.97, 1) * (0.93 + 0.07 * noise(q * 0.2))), L.cov(max(r, q.y + 74 + drift - L.ice * 5)) * smoothstep(0.3, 0.8, L.ice));
    over(c, L.lit(trim * 0.97 * side), L.cov(box(q, float2(0, -65), float2(81, 1.9), 0.6)));
    // The gable over the door.
    const float2 g[3] = { float2(-31, -62), float2(0, -98), float2(31, -62) };
    const float2 gi[3] = { float2(-25, -63), float2(0, -92), float2(25, -63) };
    float gd = poly(q, g) - 1;
    over(c, L.lit(roof * 0.92), L.cov(gd));
    over(c, L.lit(wall * 0.98 * side * (home ? 0.94 + 0.06 * board : 0.9)), L.cov(poly(q, gi)));
    if (L.ice > 0.15) over(c, L.lit(float3(0.97, 0.98, 1)), L.cov(max(gd, -(poly(q - float2(0, 3.5), g) - 1))) * L.ice);
    float rw = length(q - float2(0, -74)) - 6;
    over(c, L.lit(trim), L.cov(rw - 1.6));
    over(c, mix(L.mid * 0.75, float3(1, 0.76, 0.42), lamp), L.cov(rw));
    // Icicles.
    if (L.ice > 0.5) {
        float k = floor(q.x / 6), hgt = 4 + 9 * h1(k + 3);
        float ic = abs(fract(q.x / 6) - 0.5) * 6 - 1.5 * (1 - (q.y + 63) / hgt);
        over(c, mix(L.low, float3(1), 0.55), L.cov(max(ic, max(-(q.y + 63), abs(q.x) - 78))) * 0.85);
    }
    window(c, q, float2(-43, -37), float2(12, 13), lamp, L, 1);
    window(c, q, float2(43, -37), float2(12, 13), lamp, L, 2);
    if (person) {
        // Someone at the window, breathing.
        float b = sin(L.t * 1.3) * 0.35;
        float clip = box(q, float2(43, -37), float2(12, 13), 0.3);
        float s = min(length(q - float2(46, -40 + b)) - 4.4, seg(q, float2(46, -31 + b), float2(46, -20), 6, 8));
        over(c, mix(hex(0x33272A), hex(0x5A3A2C), 0.4) * mix(0.75, 1.0, lamp), L.cov(max(s, clip)) * 0.92);
    }
    // Door, porch lamp and step.
    over(c, L.lit(trim), L.cov(box(q, float2(0, -23), float2(13.5, 23.5), 0.6)));
    float3 door = home ? hex(0x2F6A6B) : hex(0x2E3B4B);
    float panel = min(abs(box(q, float2(0, -33), float2(6.5, 7), 0.6)), abs(box(q, float2(0, -13.5), float2(6.5, 8), 0.6))) - 0.5;
    over(c, L.lit(door * (1 - 0.25 * L.cov(panel))), L.cov(box(q, float2(0, -22), float2(10.5, 22), 0.4)));
    over(c, L.lit(hex(0xE4C46A)), L.cov(length(q - float2(7, -21)) - 1.1));
    over(c, L.lit(hex(0xA7A199)), L.cov(box(q, float2(0, 0), float2(19, 2.6), 0.6)));
    float3 lampC = mix(float3(0.8), float3(1, 0.9, 0.62), lamp);
    over(c, lampC, L.cov(length(q - float2(18, -40)) - 2.1));
    c += float3(1, 0.72, 0.36) * exp(-length(q - float2(18, -40)) / 17) * lamp * L.dark * 0.8;
    // Bushes.
    for (int i = 0; i < 4; i++) {
        float2 o = float2(i < 2 ? -52 + i * 17 : 34 + (i - 2) * 18, -3);
        float b = length((q - o) / float2(1, 0.85)) - 9 - (noise(q * 0.5 + i) - 0.5) * 5;
        float3 bc = mix(L.winter > 0.5 ? hex(0x596247) : hex(0x5B9646), hex(0x26402B), clamp((q.y - o.y + 9) / 15, 0.0, 1.0));
        over(c, mix(L.lit(bc), L.lit(float3(0.96, 0.98, 1)), L.ice * smoothstep(-2.0, -9.0, q.y - o.y)), L.soft(max(b, q.y - 2), 0.6));
    }
}

static void office(thread float3 &c, float2 q, float lamp, thread const Light &L) {
    float d = box(q, float2(0, -76), float2(64, 76), 1);
    float3 f = hex(0xAEB8BD) * (1 - 0.14 * smoothstep(-60.0, 64.0, q.x));
    over(c, L.lit(f), L.cov(d));
    float2 cell = float2(21, 21);
    float2 g = float2(q.x + 52.5, -(q.y + 26)), id = floor(g / cell);
    if (id.x >= 0 && id.x < 5 && id.y >= 0 && id.y < 6 && g.x > 0 && g.y > 0) {
        float2 r = (fract(g / cell) - 0.5) * cell;
        float w = box(r, float2(0), float2(9.0, 7.6), 0.6);
        float3 sky = mix(L.low, L.mid, clamp(-(q.y + 26) / 130 + q.x / 300, 0.0, 1.0)) * 0.8;
        sky += (noise(float2(q.x + L.X * 0.1, q.y) / 26) - 0.5) * 0.16 * L.day;
        float on = step(0.42, h2(id + 3)) * lamp;
        over(c, mix(sky, float3(1, 0.86, 0.60) * (0.8 + 0.2 * smoothstep(7.0, -7.0, r.y)), on), L.cov(w));
        over(c, L.lit(f * 0.8), L.cov(max(abs(r.x) - 0.5, w)));
    }
    over(c, L.lit(hex(0x59636A)), L.cov(box(q, float2(0, -152), float2(67, 3), 0.8)));
    if (L.ice > 0.2) over(c, L.lit(float3(0.97, 0.98, 1)), L.cov(box(q, float2(0, -156), float2(66, 2.2), 1.6)) * L.ice);
    over(c, L.lit(hex(0x79848A)), L.cov(box(q, float2(30, -160), float2(12, 6), 0.8)));
    // The lobby.
    over(c, mix(L.mid * 0.7, float3(1, 0.84, 0.56), lamp * 0.95), L.cov(box(q, float2(0, -11), float2(54, 10.5), 0.5)));
    float mul = abs(fract(q.x / 13.5 + 0.5) - 0.5) * 13.5 - 0.7;
    over(c, L.lit(hex(0x59636A)), L.cov(max(mul, box(q, float2(0, -11), float2(54, 10.5), 0.5))));
    over(c, L.lit(hex(0x59636A)), L.cov(box(q, float2(0, -24), float2(24, 1.8), 0.8)));
    c += float3(1, 0.75, 0.42) * exp(-max(box(q, float2(0, -11), float2(54, 10.5), 0.5), 0.0) / 18) * lamp * L.dark * 0.35;
}

static void school(thread float3 &c, float2 q, float lamp, thread const Light &L) {
    float side = 1 - 0.12 * smoothstep(-90.0, 90.0, q.x);
    float brick = min(smoothstep(0.0, 0.14, fract(q.y / 4.4)), smoothstep(0.0, 0.09, fract(q.x / 10 + 0.5 * step(0.5, fract(q.y / 8.8)))));
    float3 b = hex(0xB26A47) * (0.87 + 0.13 * brick) * side;
    // The flag, moving with the wind.
    float2 fq = q - float2(-66, 0);
    over(c, L.lit(float3(0.78)), L.cov(seg(fq, float2(0, 0), float2(0, -134), 1.1, 0.8)));
    float blow = clamp(L.wind / 18, 0.12, 1.0);
    float fx = fq.x, wave = sin(fx * 0.22 - L.t * (2 + L.wind * 0.12)) * fx * 0.07 + fx * (1 - blow) * 0.9;
    float fl = max(max(-fx, fx - 32 * mix(0.55, 1.0, blow)), abs(fq.y + 122 - wave) - 9);
    over(c, L.lit(mix(hex(0x1F6CB0), hex(0xF2F2EE), step(0.0, fq.y + 122 - wave)) * (0.9 + 0.14 * cos(fx * 0.22 - L.t * (2 + L.wind * 0.12)))), L.cov(fl));
    over(c, L.lit(b), L.cov(box(q, float2(0, -32), float2(88, 32), 0.5)));
    over(c, L.lit(hex(0xE6DDCC) * side), L.cov(box(q, float2(0, -65), float2(90, 2.6), 0.4)));
    over(c, L.lit(b * 1.03), L.cov(box(q, float2(0, -40), float2(25, 40), 0.4)));
    const float2 g[3] = { float2(-30, -79), float2(0, -99), float2(30, -79) };
    float gd = poly(q, g);
    over(c, L.lit(hex(0xE6DDCC)), L.cov(gd - 1));
    over(c, L.lit(float3(0.99)), L.cov(length(q - float2(0, -87)) - 5));
    if (L.ice > 0.2) {
        over(c, L.lit(float3(0.97, 0.98, 1)), L.cov(max(gd - 2, -(poly(q - float2(0, 3.4), g)))) * L.ice);
        over(c, L.lit(float3(0.97, 0.98, 1)), L.cov(max(box(q, float2(0, -69), float2(89, 2), 1.6), 26 - abs(q.x))) * L.ice);
    }
    for (int i = 0; i < 4; i++) window(c, q, float2(i < 2 ? -72 + i * 29 : 43 + (i - 2) * 29, -36), float2(9.5, 14), lamp, L, i);
    over(c, L.lit(hex(0x3E5E57)), L.cov(box(q, float2(0, -20), float2(13, 20), 0.6)));
    over(c, mix(L.mid * 0.8, float3(1, 0.8, 0.48), lamp), L.cov(min(box(q, float2(-6, -23), float2(4, 13), 0.4), box(q, float2(6, -23), float2(4, 13), 0.4))));
    over(c, L.lit(hex(0xA7A199)), L.cov(box(q, float2(0, 0), float2(24, 2.6), 0.6)));
}

static void diner(thread float3 &c, float2 q, float lamp, thread const Light &L) {
    float side = 1 - 0.1 * smoothstep(-70.0, 70.0, q.x);
    over(c, L.lit(hex(0xE9E6DD) * side), L.cov(box(q, float2(0, -30), float2(72, 30), 3)));
    over(c, L.lit(hex(0x24868A)), L.cov(box(q, float2(0, -8), float2(72, 8), 0.6)));
    over(c, L.lit(hex(0xD6DBDC)), L.cov(box(q, float2(0, -62), float2(75, 3.4), 1.4)));
    float win = box(q, float2(-14, -30), float2(48, 13), 1);
    over(c, L.lit(hex(0x6B7479)), L.cov(win - 1.6));
    float3 room = float3(1, 0.80, 0.47) * (0.86 + 0.14 * noise(q * 0.12));
    over(c, mix(mix(L.low, L.mid, clamp(-q.y / 60, 0.0, 1.0)) * 0.75, room, max(lamp, 0.25)), L.cov(win));
    // People and lamps inside.
    for (int i = 0; i < 3; i++) {
        float2 o = float2(-46 + i * 31, -28);
        float s = min(length(q - o) - 3.7, seg(q, o + float2(0, 8), o + float2(0, 14), 5.5, 7));
        over(c, hex(0x3A2B2C), L.cov(max(s, win)) * 0.75);
        over(c, float3(1, 0.95, 0.78), L.cov(max(box(q, o + float2(9, -9), float2(4, 1.6), 1.2), win)));
    }
    float mul = abs(fract((q.x + 14) / 32 + 0.5) - 0.5) * 32 - 0.8;
    over(c, L.lit(hex(0x6B7479)), L.cov(max(mul, win)));
    over(c, L.lit(hex(0x8C3027)), L.cov(box(q, float2(52, -22), float2(10, 22), 0.6)));
    over(c, mix(L.mid * 0.8, room, max(lamp, 0.25)), L.cov(box(q, float2(52, -29), float2(6.5, 10), 0.6)));
    // The striped awning.
    float sc = -44 + 2.2 * abs(sin(q.x * 0.3142));
    float aw = max(max(abs(q.x + 14 + (q.y + 57) * 0.0) - 53 - (q.y + 57) * 0.35, -(q.y + 57)), q.y - sc);
    over(c, L.lit(mix(hex(0xC2330B), hex(0xF7F1E4), step(0.5, fract((q.x + 14) / 20))) * (1 - 0.18 * smoothstep(-57.0, -44.0, q.y))), L.cov(aw));
    // The sign on the roof: a cup.
    over(c, L.lit(hex(0x3B4348)), L.cov(min(box(q, float2(-26, -72), float2(1, 8), 0.2), box(q, float2(-2, -72), float2(1, 8), 0.2))));
    float sg = box(q, float2(-14, -86), float2(30, 11), 5);
    over(c, L.lit(hex(0x1C3E45)), L.cov(sg));
    float neon = min(abs(sg + 2.4) - 0.55, min(abs(box(q, float2(-15, -85), float2(6, 5), 2)) - 0.7, abs(length(q - float2(-7, -86)) - 2.8) - 0.6));
    float3 nc = float3(1, 0.42, 0.30);
    over(c, mix(L.lit(float3(1, 0.75, 0.68)), mix(nc, float3(1), 0.45), lamp), L.cov(neon));
    c += nc * exp(-max(neon, 0.0) / 5) * lamp * 0.38;
    if (L.ice > 0.2) over(c, L.lit(float3(0.97, 0.98, 1)), L.cov(box(q, float2(0, -67), float2(73, 2.4), 2)) * L.ice);
    c += float3(1, 0.72, 0.4) * exp(-max(win, 0.0) / 15) * lamp * L.dark * 0.35;
}

static void bench(thread float3 &c, float2 q, thread const Light &L) {
    over(c, c * 0.68, smoothstep(1.0, 0.0, length((q - float2(0, 1)) / float2(38, 4))) * 0.8);
    over(c, L.lit(hex(0x363B3F)), L.cov(min(min(seg(q, float2(-24, 0), float2(-22, -17), 1.4, 1.4), seg(q, float2(24, 0), float2(22, -17), 1.4, 1.4)),
                                             min(seg(q, float2(-24, -16), float2(-27, -36), 1.3, 1.3), seg(q, float2(20, -16), float2(17, -36), 1.3, 1.3)))));
    for (int i = 0; i < 4; i++) {
        float y = i == 0 ? -17.5 : -22 - i * 4.8, x = i == 0 ? 0.0 : -3.0 - i * 0.8;
        float d = box(q, float2(x, y), float2(29, i == 0 ? 2.2 : 1.7), 0.8);
        over(c, L.lit(hex(0x94623A) * (0.86 + 0.2 * noise(float2(q.x * 0.12, y)))), L.cov(d));
        if (L.ice > 0.3) over(c, L.lit(float3(0.97, 0.98, 1)), L.cov(max(d - 0.6, q.y - y + 1.0)) * L.ice);
    }
}

static void park(thread float3 &c, float2 q, float lamp, thread const Light &L, bool seat) {
    tree(c, q - float2(68, 2), 5.7, 1.55, L, 0, 1);
    over(c, L.lit(hex(0x2C3336)), L.cov(min(seg(q, float2(-58, 0), float2(-58, -86), 1.8, 1.1), box(q, float2(-58, -88), float2(4.4, 1.4), 0.6))));
    over(c, mix(L.lit(float3(0.92)), float3(1, 0.93, 0.72), lamp), L.cov(box(q, float2(-58, -94), float2(3.6, 5), 1.6)));
    c += float3(1, 0.78, 0.44) * exp(-length(q - float2(-58, -94)) / 26) * lamp * L.dark * 0.9;
    if (seat) bench(c, q, L);
}

// ---- The person, the dog and the car

struct Leg { float2 knee, ankle, toe; };
static Leg leg(float2 hip, float ph, float g, bool run) {
    float A = (run ? 0.72 : 0.44) * g;
    float a = A * sin(ph) + (run ? 0.12 * g : 0.0);
    float k = 0.06 + (run ? 1.75 : 0.95) * g * pow(0.5 + 0.5 * cos(ph + 0.25), 2.0) + (run ? 0.25 * g : 0.0);
    Leg l;
    l.knee = hip + 22 * float2(sin(a), cos(a));
    float s = a - k;
    l.ankle = l.knee + 21 * float2(sin(s), cos(s));
    float f = s * 0.75 + 0.05 + 0.25 * g * sin(ph);
    l.toe = l.ankle + float2(cos(f), -sin(f)) * 8.5 + float2(0, 1.6);
    return l;
}

static void person(thread float3 &c, float2 q, float ph, float g, bool run, bool sit, float hold, float tempF, float rain, float fa, thread const Light &L) {
    if (abs(q.x) > 74 || q.y > 12 || q.y < -150) return;
    bool cold = tempF < 45, wet = rain > 0.15 && !run;
    over(c, c * 0.62, smoothstep(1.0, 0.0, length((q - float2(1, 1)) / float2(21, 3.4))) * 0.75 * fa);
    float lean = run ? 0.16 * g : clamp((L.wind - 18) * 0.004, 0.0, 0.09) + 0.03 * g;
    float2 hip = float2(0, -46);
    Leg a = leg(hip, ph, g, run), b = leg(hip, ph + M_PI_F, g, run);
    // The body rides on whichever foot is down; a run leaves the ground a little.
    float drop = max(max(a.ankle.y, a.toe.y - 1), max(b.ankle.y, b.toe.y - 1)) + 2.6;
    float hop = run ? 5 * g * abs(sin(ph + 0.6)) : 0;
    if (sit) { drop = 0; hop = 0; }
    q.y += drop + hop;
    float breath = sin(L.t * 1.7) * 0.4 * (1 - g);
    float3 trousers = L.lit(run && !cold ? hex(0x20242C) : hex(0x2B3850)), boot = L.lit(cold || rain > 0.15 ? hex(0x4A3324) : hex(0xEDEBE6));
    float3 skin = L.lit(hex(0xB57A55)), dkskin = L.lit(hex(0x9A6343));
    float3 coat = run ? hex(0xF26A3D) : cold ? hex(0xBE3512) : wet ? hex(0xE3A81F) : hex(0x2572B4);
    if (sit) {
        hip = float2(0, -19);
        a.knee = float2(20, -20); b.knee = float2(18, -19); a.ankle = float2(21, -3); b.ankle = float2(15, -3); a.toe = float2(30, -1.6); b.toe = float2(24, -1.6);
    }
    float up = sit ? 27.0 : 0.0;      // how far the seat lowers the upper body
    float2 u = q - float2(0, up);
    // The upper body leans about the hip.
    float2 piv = float2(0, -46);
    u = rot(u - piv, -lean) + piv;
    u.y += breath;
    float sw = sin(ph) * g;
    float2 sh = float2(0.5, -75);
    float el = run ? 1.5 : 0.35 + 0.15 * g;
    // Far arm and leg first, darker.
    float fa1 = 0.62 * sw * (run ? 1.3 : 1.0);
    float2 fe = sh + 15 * float2(sin(fa1), cos(fa1)), fh = fe + 14 * float2(sin(fa1 + el), cos(fa1 + el));
    over(c, L.lit(coat * 0.60), L.cov(min(seg(u, sh, fe, 4.6, 4.0), seg(u, fe, fh, 4.0, 3.2))) * fa);
    over(c, dkskin, L.cov(length(u - fh - normalize(fh - fe) * 2) - 2.9) * fa);
    over(c, trousers * 0.66, L.cov(min(seg(q, hip, b.knee, 6.4, 4.7), seg(q, b.knee, b.ankle, 4.7, 3.4))) * fa);
    over(c, boot * 0.66, L.cov(smin(seg(q, b.ankle, b.toe, 3.5, 2.5), seg(q, b.ankle - float2(0, 3), b.ankle, 3.6, 3.6), 2)) * fa);
    float ld = min(seg(q, hip, a.knee, 6.8, 5.0), seg(q, a.knee, a.ankle, 5.0, 3.6));
    over(c, trousers * (1.0 + 0.16 * smoothstep(3.0, -4.0, q.x - mix(hip.x, a.ankle.x, 0.5))), L.cov(ld) * fa);
    over(c, boot, L.cov(smin(seg(q, a.ankle, a.toe, 3.7, 2.7), seg(q, a.ankle - float2(0, cold ? 6 : 2), a.ankle, 3.9, 3.9), 2)) * fa);
    // The scarf's tail streams with the wind and the walk.
    float2 nk = float2(1, -80);
    if (cold) {
        float blow = clamp(L.wind / 25 + g * (run ? 0.8 : 0.35), 0.1, 1.0);
        float2 o = nk + float2(-4, 1);
        float d = 1e9;
        float2 prev = o;
        for (int i = 1; i <= 4; i++) {
            float2 n = o + float2(-5.5 * i * blow, 5.2 * i * (1 - blow * 0.75) + sin(L.t * (3 + 5 * blow) - i * 1.1) * 1.5 * i * blow * 0.8);
            d = min(d, seg(u, prev, n, 2.6, 2.6));
            prev = n;
        }
        over(c, L.lit(hex(0xF0B089)), L.cov(d) * fa);
    }
    // The coat.
    float hem = cold ? -37.0 : -43.0;
    float td = smin(seg(u, float2(0.8, -73), float2(0, -58), 8.4, 9.0), seg(u, float2(0, -58), float2(0.2, hem - 4), 9.0, cold ? 10.8 : 9.4), 4);
    td = max(td, u.y - hem - 0.6 * sin(u.x * 0.9 + ph));
    float lx = L.sunAt.x > 0 ? 1.0 : -1.0;
    float3 cc = coat * (1.0 + 0.16 * smoothstep(-6.0, 9.0, u.x * lx) - 0.24 * smoothstep(2.0, -10.0, u.x * lx) - 0.10 * smoothstep(-70.0, -40.0, u.y));
    cc *= 1 - 0.18 * L.cov(abs(u.x - 4.5) - 0.35) * step(-74.0, u.y);
    if (cold) cc *= 1 - 0.10 * smoothstep(0.35, 0.5, abs(fract(u.y / 8.5) - 0.5));
    if (run) cc = mix(cc, float3(0.98, 0.98, 0.9), L.cov(abs(u.y + 62) - 1.2) * 0.85);
    over(c, L.lit(cc), L.cov(td) * fa);
    // Head: face, ear, hair or hat.
    float2 hd = u - float2(3.4 + (run ? 1 : 0), -91);
    over(c, dkskin, L.cov(seg(u, nk + float2(0.5, 1), nk + float2(1.2, -5), 3.6, 3.4)) * fa);
    float face = smin(length(hd / float2(0.96, 1.08)) - 7.9, min(length(hd - float2(7.6, 1.8)) - 1.5, length((hd - float2(4.0, 6.2)) / float2(1.1, 0.8)) - 3.0), 1.8);
    over(c, skin * (1.03 - 0.16 * smoothstep(0.0, 8.0, hd.y)), L.cov(face) * fa);
    over(c, hex(0x2A1C18), L.cov(length((hd - float2(4.7, -0.4)) / float2(0.8, 1.15)) - 0.9) * fa);
    float3 hair = L.lit(hex(0x33231D));
    if (cold) {
        over(c, hair, L.cov(max(length(hd - float2(-2.6, 0.6)) - 7.4, hd.x + 1.8 - hd.y * 0.1)) * fa);
        float hat = max(length((hd - float2(-0.4, -1.4)) / float2(1.0, 1.08)) - 8.9, hd.y + 2.2 + hd.x * 0.10);
        float rib = 0.9 + 0.1 * cos(hd.x * 3.0);
        over(c, L.lit(hex(0x14717B) * rib * (1.05 - 0.2 * smoothstep(3.0, -9.0, hd.x * lx))), L.cov(hat) * fa);
        over(c, L.lit(hex(0x0D5560) * rib), L.cov(seg(hd, float2(-8.6, -1.6), float2(8.0, -3.4), 1.9, 1.9)) * fa);
        over(c, L.lit(hex(0xF4ECDF)), L.cov(length(hd - float2(-1.6, -12.4)) - 3.1 - (noise(hd * 1.6) - 0.5) * 1.2) * fa);
        over(c, L.lit(hex(0xF0B089) * (0.92 + 0.08 * cos(u.y * 3))), L.cov(seg(u, float2(-5, -80.5), float2(7, -80), 3.3, 3.1)) * fa);
    } else {
        float bob = sin(ph * 2) * g;
        float h = max(length((hd - float2(-1.2, -1.4)) / float2(1.0, 1.02)) - 9.0, -(length(hd - float2(6.6, 3.4)) - 8.2));
        h = smin(h, seg(hd, float2(-7.4, -1.0), float2(-12 - 2 * g, 5 + 2.5 * bob), 3.2, 1.7), 2.5);
        over(c, hair, L.cov(h) * fa);
    }
    // Breath in the cold.
    if (tempF < 38) {
        float cyc = fract(L.t * 0.33);
        float2 bq = hd - float2(11 + cyc * 13, 4 - cyc * 7);
        c += (0.10 + 0.10 * L.day) * exp(-dot(bq, bq) / (10 + cyc * 90)) * sin(cyc * M_PI_F) * fa;
    }
    // The near arm: swinging, or holding the umbrella or the lead.
    float na = -0.62 * sw * (run ? 1.3 : 1.0);
    float2 e2 = sh + 15.5 * float2(sin(na), cos(na)), h2_ = e2 + 14.5 * float2(sin(na + el), cos(na + el));
    if (wet) { e2 = sh + float2(5.5, 13.5); h2_ = float2(15, -72); }
    else if (hold > 0.5) { e2 = sh + float2(3.5 + sw, 15); h2_ = e2 + float2(11.5, 7 + sw); }
    else if (sit) { e2 = sh + float2(4, 14.5); h2_ = e2 + float2(12, 7); }
    float ad = min(seg(u, sh, e2, 5.0, 4.4), seg(u, e2, h2_, 4.4, 3.5));
    over(c, L.lit(coat * 0.62), L.cov(ad - 0.8) * 0.5 * fa);
    over(c, cold ? L.lit(hex(0x14717B)) : skin, L.cov(length(u - h2_ - normalize(h2_ - e2) * 2) - 3.2) * fa);
    over(c, L.lit(coat * (1.06 - 0.16 * smoothstep(-3.0, 4.0, (u.x - e2.x) * -lx))), L.cov(ad) * fa);
    if (wet) {
        float2 o = u - float2(15, -72);
        o = rot(o, 0.10 + 0.03 * sin(L.t * 1.3) + clamp(L.wind * 0.004, 0.0, 0.18));
        over(c, L.lit(hex(0x3A3F44)), L.cov(min(seg(o, float2(0, 5), float2(0, -53), 0.95, 0.95), seg(o, float2(0, -50), float2(0, -57), 0.9, 0.5))) * fa);
        float r = length((o - float2(-4, -10)) / float2(1.12, 1)) - 42;
        float edge = -24 + 3.4 * abs(sin((o.x + 4) * 0.2)) - 3.4;
        float um = max(r, o.y - edge);
        float pan = (o.x + 4) / sqrt(max(1.0, 42 * 42 - pow(o.y + 10, 2.0)));
        float3 uc = hex(0x14717B) * (1.12 - 0.34 * smoothstep(-0.2, 1.0, pan * -lx)) * (0.93 + 0.07 * step(0.5, fract(pan * 2.0)));
        uc += 0.12 * smoothstep(0.5, 0.0, abs(pan + 0.35 * lx)) * smoothstep(-30.0, -50.0, o.y);
        over(c, L.lit(uc), L.cov(um) * fa);
        // Drops leaving the edge.
        for (int i = -2; i <= 2; i++) {
            float k = fract(L.t * 1.7 + h1(i + 9));
            over(c, mix(L.low, float3(1), 0.4), L.cov(length((o - float2(-4 + i * 18.5, -23 + k * k * 60)) / float2(1, 1.7)) - 0.9) * (1 - k) * fa);
        }
    }
}

static void dog(thread float3 &c, float2 q, float ph, float g, float2 hand, float fa, thread const Light &L) {
    float2 col = float2(19, -35);
    // The lead hangs in a curve.
    float d = 1e9;
    float2 prev = hand;
    for (int i = 1; i <= 7; i++) {
        float k = i / 7.0;
        float2 n = mix(hand, col, k) + float2(0, 5 * 4 * k * (1 - k) * (0.8 + 0.2 * sin(ph)));
        d = min(d, seg(q, prev, n, 0.75, 0.75));
        prev = n;
    }
    float lead = L.cov(d) * fa;
    if (abs(q.x) > 52 || q.y > 8 || q.y < -58) { over(c, L.lit(hex(0xB23016)), lead); return; }
    over(c, c * 0.62, smoothstep(1.0, 0.0, length((q - float2(1, 1)) / float2(28, 3))) * 0.75 * fa);
    float3 fur = hex(0xA9713F), dk = hex(0x7C4D28);
    q.y += abs(sin(ph)) * 1.3 * g;
    for (int i = 0; i < 4; i++) {
        bool front = i % 2 == 1, near = i >= 2;
        float a = sin(ph + (front == near ? 0.0 : M_PI_F)) * 0.55 * g;
        float2 h = float2(front ? 15 : -14, -19), k = h + 9.5 * float2(sin(a + (front ? 0.0 : -0.25)), cos(a)), f = k + 9.5 * float2(sin(a - 0.35 * g * (0.5 + 0.5 * cos(ph)) + (front ? 0.0 : 0.3)), 1.0);
        over(c, L.lit(near ? fur * 0.96 : dk * 0.8), L.cov(min(min(seg(q, h, k, front ? 3.8 : 5.0, 2.6), seg(q, k, f, 2.5, 2.0)), seg(q, f, f + float2(2.6, 0), 2.0, 1.7))) * fa);
    }
    float wag = sin(L.t * 9) * 0.35;
    float2 t1 = float2(-20, -28), t2 = t1 + rot(float2(-9, -8), wag * 0.5), t3 = t2 + rot(float2(-2, -9), wag);
    over(c, L.lit(fur), L.cov(min(seg(q, t1, t2, 2.9, 2.3), seg(q, t2, t3, 2.3, 1.2))) * fa);
    float b = smin(seg(q, float2(-14, -25), float2(13, -26), 7.2, 8.4), seg(q, float2(15, -28), float2(23, -39), 6.2, 4.8), 6);
    over(c, L.lit(mix(fur * 1.1, dk, smoothstep(-34.0, -18.0, q.y))), L.cov(b) * fa);
    float nod = sin(ph * 2) * 0.8 * g;
    float2 hq = q - float2(26, -43 + nod);
    float hd = smin(length(hq) - 6.6, seg(hq, float2(4, 1.6), float2(12, 3.2), 3.8, 2.7), 3);
    over(c, L.lit(fur * (1.12 - 0.02 * hq.y)), L.cov(hd) * fa);
    over(c, hex(0x1E1512), L.cov(min(length(hq - float2(14, 1.6)) - 1.7, length(hq - float2(3.8, -1.6)) - 1.0)) * fa);
    over(c, L.lit(dk), L.cov(seg(hq, float2(-2.6, -4), float2(-5.4 - 1.5 * g, 4 + nod * 2), 3.0, 2.6)) * fa);
    over(c, L.lit(hex(0xB23016)), L.cov(seg(q, float2(17, -36), float2(24, -32), 1.5, 1.5)) * fa);
    over(c, L.lit(hex(0xB23016)), lead);
}

static void car(thread float3 &c, float2 q, float ph, float pitch, float speed, float rain, float fa, bool mirror, thread const Light &L) {
    float beamOn = clamp(max(L.dark * 1.4, max(L.fog, step(0.1, rain) * 0.75)), 0.0, 1.0);
    if (!mirror) {
        // Headlights: a cone that the fog and the rain make visible.
        float2 bq = q - float2(71, -25);
        if (bq.x > 0) {
            float spread = abs(bq.y - bq.x * 0.06) / (3 + bq.x * 0.17);
            float air = 0.22 + 0.62 * L.fog + 0.28 * min(1.0, rain);
            float sm = 0.75 + 0.5 * fbm(float2(q.x * 0.03 - L.t * 0.5, q.y * 0.05), 3);
            c += float3(1, 0.93, 0.74) * exp(-spread * spread * 1.6) * exp(-bq.x / 105) * smoothstep(0.0, 9.0, bq.x) * air * sm * beamOn * (0.8 + 0.5 * L.dark) * fa;
        }
        float2 pool = (q - float2(165, 3)) / float2(70, 9);
        c += float3(1, 0.9, 0.66) * exp(-dot(pool, pool) * 1.4) * smoothstep(60.0, 110.0, q.x) * beamOn * max(L.dark, 0.25) * 0.34 * fa;
        c += float3(1, 0.10, 0.06) * exp(-length(q - float2(-75, -32)) / 11) * beamOn * 0.65 * fa;
        c += float3(1, 0.12, 0.08) * exp(-dot((q - float2(-96, 3)) / float2(26, 6), (q - float2(-96, 3)) / float2(26, 6))) * beamOn * (0.12 + 0.3 * L.wet) * fa;
        over(c, float3(0.02), smoothstep(1.0, 0.25, length((q - float2(0, 0.5)) / float2(84, 6.5))) * 0.62 * fa);
    }
    if (abs(q.x) > 100 || q.y > 6 || q.y < -72) return;
    // Spray off the back wheels.
    if (rain > 0.1 || L.wet > 0.4) {
        float2 s = q - float2(-58, -4);
        float a = smoothstep(4.0, -36.0, s.x) * smoothstep(-44.0, 2.0, s.x) * smoothstep(-20.0, 0.0, s.y - s.x * 0.12);
        c += float3(0.7, 0.76, 0.8) * (0.25 + 0.75 * L.day) * a * noise(float2(q.x * 0.16 + L.t * 14, q.y * 0.2 - L.t * 3)) * speed * 0.42 * fa;
    }
    float road = (noise1(L.t * 5) - 0.5) * 1.0 * speed;
    float2 p = rot(q - float2(0, -20 + road), pitch) + float2(0, -20);
    const float2 w1 = float2(-45, -12.5), w2 = float2(46, -12.5);
    const float2 v[15] = { float2(-73, -13), float2(-75, -27), float2(-71, -37), float2(-62, -41), float2(-47, -56), float2(-37, -60), float2(4, -60.5), float2(17, -57),
        float2(37, -41), float2(57, -36), float2(70, -30), float2(74, -20), float2(73, -11), float2(66, -8.5), float2(-68, -8.5) };
    float d = poly(p, v) - 1.8;
    float arch = min(length(p - w1), length(p - w2)) - 14.6;
    // Dark behind the wheels.
    over(c, float3(0.03, 0.035, 0.04), L.cov(max(d, arch - 1)) * fa);
    float3 paint = hex(0x1C66AE);
    float top = smoothstep(-34.0, -40.0, p.y);
    float3 pc = paint * mix(0.62, 1.10, smoothstep(-8.0, -33.0, p.y));
    pc = mix(pc, mix(paint, L.mid / max(L.amb, 0.25), 0.35) * 1.08, top);
    // The crease along the side catches the sky.
    pc += (L.low * 0.5 + 0.12) * exp(-pow((p.y + 33.5 + p.x * 0.012) / 1.5, 2.0)) * 0.55;
    pc *= 1 - 0.22 * exp(-pow((p.y + 27) / 3.5, 2.0));
    over(c, L.lit(pc), L.cov(max(d, -arch)) * fa);
    // Snow or frost on the roof, a wet shine in the rain.
    float lid = poly(p + float2(0, -1.6), v) - 1.8;
    over(c, L.lit(float3(1)), L.cov(max(d, -lid)) * step(p.y, -36.0) * (0.28 + 0.4 * min(1.0, rain)) * (1 - L.ice) * fa);
    if (L.ice > 0.25) over(c, L.lit(float3(0.97, 0.98, 1)), L.cov(max(max(d - 0.8, -(lid - 0.6)), max(abs(p.x + 16) - 25, p.y + 54))) * L.ice * fa);
    // Glass.
    const float2 g[6] = { float2(-57, -41), float2(-45, -54), float2(-36, -57), float2(3, -57.5), float2(14, -54.5), float2(31, -41) };
    float gd = poly(p, g);
    over(c, float3(0.05, 0.06, 0.07), L.cov(gd - 0.4) * fa);
    float pane = max(gd + 1.0, -(abs(p.x + 9 - (p.y + 49) * 0.08) - 1.5));
    pane = max(pane, -(abs(p.x + 43 + (p.y + 49) * 0.55) - 1.2));
    float3 gl = mix(L.low, L.mid, smoothstep(-41.0, -57.0, p.y)) * 0.62;
    gl += 0.16 * L.day * smoothstep(2.2, 0.0, abs(fract((p.x + p.y * 0.8) / 34 + 0.2) * 34 - 9));
    gl = mix(gl, gl * 0.45 + float3(0.02), 0.45);
    over(c, gl, L.cov(pane) * fa);
    // The driver.
    float2 dr = p - float2(5, -47);
    float dd = min(length(dr) - 4.7, seg(p, float2(2.5, -40), float2(2, -36), 6, 7));
    over(c, mix(hex(0x5A3A2B), hex(0x2E211F), 0.35) * (0.35 + 0.65 * L.day), L.cov(max(dd, pane)) * 0.92 * fa);
    over(c, hex(0x241916) * (0.4 + 0.6 * L.day), L.cov(max(max(length(dr - float2(-1, -1.2)) - 5.0, dr.x - 1.2 + dr.y * 0.6), pane)) * fa);
    // Door lines, handles, sill, mirror.
    float seam = min(abs(p.x + 9 - (p.y + 25) * 0.02) - 0.35, min(abs(p.x - 29 + (p.y + 25) * 0.05) - 0.35, abs(p.x + 40 - (p.y + 25) * 0.05) - 0.35));
    over(c, L.lit(paint * 0.42), L.cov(max(seam, max(-(p.y + 41), p.y + 13))) * 0.8 * fa);
    over(c, L.lit(paint * 1.35 + 0.1), L.cov(min(box(p, float2(-15.5, -31), float2(3.6, 0.8), 0.7), box(p, float2(22, -31), float2(3.6, 0.8), 0.7))) * fa);
    over(c, L.lit(hex(0x24292D)), L.cov(max(box(p, float2(0, -9.6), float2(30, 1.8), 0.6), d)) * fa);
    over(c, L.lit(paint * 0.82), L.cov(box(p, float2(29, -43), float2(3, 2.3), 1.4)) * fa);
    // Lamps.
    float hl = max(box(p, float2(68, -27), float2(5.5, 2.5), 1.4), d + 0.4);
    over(c, mix(L.lit(float3(0.90, 0.94, 0.97)), float3(1, 0.97, 0.86), beamOn), L.cov(hl) * fa);
    float tl = max(box(p, float2(-71.5, -32), float2(3.6, 3.2), 1.0), d + 0.4);
    over(c, mix(L.lit(hex(0xA8180F)), float3(1, 0.16, 0.10), beamOn), L.cov(tl) * fa);
    if (!mirror) {
        c += float3(1, 0.93, 0.76) * exp(-length(p - float2(72, -27)) / 7) * beamOn * 0.75 * fa;
    }
    // Wheels: spokes when still, a blur when moving.
    for (int i = 0; i < 2; i++) {
        float2 w = q - (i == 0 ? w1 : w2);
        float r = length(w);
        over(c, hex(0x15171A) * (0.45 + 0.55 * L.day), L.cov(r - 12.4) * fa);
        over(c, hex(0x2A2D31) * (0.4 + 0.6 * L.day), L.cov(abs(r - 11.2) - 0.35) * fa);
        float a = atan2(w.y, w.x) - ph;
        float spoke = smoothstep(0.30, 0.52, abs(fract(a * 5 / (2 * M_PI_F)) - 0.5) * 2 * 0.62 + (r - 4) * 0.012);
        float blur = smoothstep(0.35, 0.9, speed);
        float3 rim = L.lit(hex(0xC9D0D4)) * (1.05 - 0.035 * (w.y + 8));
        over(c, L.lit(hex(0x3A4046)), L.cov(r - 8.8) * fa);
        over(c, rim, L.cov(r - 8.8) * mix(1 - spoke, 0.55, blur) * fa);
        over(c, rim, L.cov(abs(r - 8.3) - 0.7) * fa);
        over(c, L.lit(hex(0x7D868C)), L.cov(r - 2.2) * fa);
    }
}

// ---- Falling water

static float rainLayer(float2 p, float z, float t, float slant, float amount, float px, float seed) {
    p.x -= p.y * slant;
    float2 cell = float2(19, 150) * z;
    float col = floor(p.x / cell.x);
    float y = p.y / cell.y - t * (5.6 + h1(col + seed) * 1.2) / z * (0.55 + 0.45 * z) + h1(col * 1.7 + seed) * 9;
    float row = floor(y), r = h2(float2(col, row) + seed);
    if (r > amount) return 0;
    float fx = (fract(p.x / cell.x) - 0.2 - 0.6 * h2(float2(col, row) + 7.7)) * cell.x, fy = fract(y);
    float w = 0.36 + 0.34 * z;
    return smoothstep(w + 0.7 / px, w * 0.3, abs(fx)) * smoothstep(0.0, 0.26, fy) * smoothstep(0.32, 0.27, fy);
}
static float snowLayer(float2 p, float s, float t, float wind, float amount, float seed) {
    p.y -= t * (24 + 20 * s);
    p.x -= t * wind * (0.9 + s) * 1.1 + sin(p.y * 0.013 + t * 0.4 + seed) * 12;
    float cell = 21 + 21 * s;
    float2 g = p / cell, id = floor(g);
    float r = h2(id + seed);
    if (r > amount) return 0;
    float2 o = float2(h2(id + 2.3), h2(id + 6.1)) * 0.6 + 0.2 + float2(sin(t * 1.2 + r * 40), cos(t * 0.9 + r * 30)) * 0.08;
    float rad = (0.8 + 1.15 * s) * (0.7 + 0.6 * h2(id + 4.4));
    return smoothstep(rad * 1.45, rad * 0.35, length(fract(g) - o) * cell);
}

fragment float4 sceneFragment(V in [[stage_in]], constant U &u [[buffer(0)]]) {
    float px = u.view.z;
    float2 p = float2(in.pos.x / px - u.view.x * 0.5, in.pos.y / px - (u.view.y - 604));
    float alt = u.sky.x, rain = u.sky.w, snow = u.air.x;
    int mode = int(u.path.z + 0.5);

    Light L;
    L.px = px; L.t = u.view.w; L.cloud = clamp(u.sky.z, 0.0, 1.0);
    L.day = smoothstep(-9.0, 13.0, alt);
    L.dark = 1 - smoothstep(-7.0, 7.0, alt);
    L.warm = exp(-pow((alt - 1.5) / 7, 2.0)) * (1 - L.cloud * 0.85);
    L.ice = u.air.y; L.fog = u.air.z; L.wind = u.air.w; L.winter = u.more.x;
    L.wet = (1 - snow) * smoothstep(0.0, 0.5, rain);
    L.X = u.path.x + u.path.y;
    palette(alt, L.cloud, L.day, L.top, L.mid, L.low);
    L.sun = mix(float3(1, 0.95, 0.84), float3(1, 0.56, 0.27), exp(-pow(max(alt, 0.0) / 8, 2.0)));
    L.sunAt = float2(u.sky.y * u.view.x * 0.42, max(-(u.view.y - 604) + 70, 452 - alt * 5.2));
    L.amb = mix(float3(0.17, 0.21, 0.36) * (1 + 0.45 * smoothstep(0.35, 0.95, u.air.y)), mix(float3(1.0, 0.99, 0.97), float3(0.80, 0.84, 0.88), L.cloud), L.day);
    L.amb = mix(L.amb, float3(0.86, 0.68, 0.66), L.warm * 0.45) + u.more.z * float3(0.28, 0.3, 0.4);
    float lamp = smoothstep(0.25, 0.55, max(L.dark, max(L.cloud - 0.55, L.fog * 0.6)));
    float3 white = L.lit(float3(0.93, 0.96, 1.0));
    float cover = smoothstep(0.35, 0.95, L.ice);
    float rail = u.view.x * 0.5;

    float3 c = p.y < 520 ? skyColour(p, L, u.more.z) : L.low;
    float haze = 0.22 + 0.45 * L.fog + 0.18 * min(1.0, rain / 3) + 0.10 * L.cloud;
    float3 mist = mix(L.low, L.mid, 0.15);

    // Far hills, one behind the other in the haze.
    const uint sum[4] = { 0x7F9E8B, 0x7EA062, 0x6E9A4B, 0x5C8C3E }, win[4] = { 0x8A8D8E, 0x978B75, 0x94835F, 0x857450 };
    for (int i = 0; i < 3; i++) {
        float par = i == 0 ? 0.05 : i == 1 ? 0.13 : 0.30;
        float x = p.x + L.X * par;
        float base = i == 0 ? 452 : i == 1 ? 470 : 493;
        float y0 = ridge(x, base, i == 0 ? 15 : i == 1 ? 11 : 9, i == 0 ? 210 : i == 1 ? 170 : 230, 3.0 + i * 5);
        float hz = clamp(haze * (i == 0 ? 1.9 : i == 1 ? 1.25 : 0.72), 0.0, i == 2 ? 0.86 : 0.965);
        float3 g = mix(hex(sum[i]), hex(win[i]), L.winter);
        // Woods stand on the ridge.
        float wy = y0 - woods(x, i == 0 ? 5 : i == 1 ? 10 : 14, 1.7 + i);
        float3 wc = mix(L.winter > 0.5 ? hex(0x5A5049) : hex(0x35573A), hex(0xDDE6EC), cover * 0.45);
        over(c, mix(L.lit(wc), mist, hz), L.soft(wy - p.y < 0 ? wy - p.y : (wy - p.y), 0.8) * step(p.y, y0 + 3));
        float in1 = L.soft(y0 - p.y, 0.7);
        if (in1 > 0) {
            float dep = clamp((p.y - y0) / 34, 0.0, 1.0);
            // Fields: strips in different shades, with rows that close up with distance.
            float2 f = float2(x * 0.016 + (p.y - y0) * 0.02, (p.y - y0) * 0.075);
            float patch = noise(floor(float2(f.x + 0.35 * floor(f.y), f.y)) + i * 9.0);
            g *= 0.86 + 0.26 * patch;
            g *= 0.95 + 0.07 * sin((x + (p.y - y0) * 1.7) * mix(1.3, 0.5, dep)) * dep;
            g *= 0.93 + 0.16 * noise(float2(x * 0.03, p.y * 0.12));
            // Cloud shadows drift over the land.
            g *= 1 - 0.20 * L.day * (1 - L.cloud) * L.cloud * 4 * smoothstep(0.45, 0.65, noise(float2(x * 0.006 - L.t * 0.02, p.y * 0.02 + i)));
            g = mix(g, float3(0.92, 0.95, 0.99) * (0.93 + 0.09 * patch), cover);
            float edge = exp(-(p.y - y0) / 3.0);
            float3 gg = L.lit(g) + L.sun * edge * 0.10 * L.day * (1 - L.cloud);
            over(c, mix(gg, mist, hz * (1 - 0.35 * dep)), in1);
        }
        if (i == 1) {
            for (int k = -2; k <= 2; k++) {
                float sp = 176, id = floor((p.x + L.X * 0.19) / sp) + k;
                float tx = id * sp + h1(id) * 80 - L.X * 0.19;
                float s = 0.72 + 0.26 * h1(id + 4);
                turbine(c, p - float2(tx, 480 + 8 * h1(id + 9)), s, L.t * clamp(L.wind, 0.0, 40.0) * 0.075 + id * 1.9, mix(L.lit(float3(0.97, 0.98, 1)), mist, clamp(haze * 1.0, 0.0, 0.9)), L.dark, L);
            }
        }
    }
    if (L.fog > 0.01) over(c, mist, L.fog * (0.25 + 0.6 * smoothstep(300.0, 470.0, p.y)) * (0.6 + 0.6 * fbm(float2(p.x * 0.006 + L.X * 0.002 - L.t * 0.02, p.y * 0.014), 4)));

    // The near field.
    float gx = p.x + L.X * 0.62;
    float gy = ridge(gx, 522, 4, 190, 41);
    float gin = L.soft(gy - p.y, 0.6);
    // Trees along it.
    for (int k = -1; k <= 1; k++) {
        float sp = 142, id = floor(gx / sp) + k;
        if (h1(id + 2) < 0.22) continue;
        float tx = (id + 0.25 + 0.5 * h1(id + 7)) * sp;
        float2 q = float2(gx - tx, p.y - ridge(tx, 522, 4, 190, 41) - 1);
        tree(c, q, id * 3.7 + 1, 0.86 + 0.42 * h1(id + 5), L, clamp(haze * 0.5, 0.0, 0.62), 1);
    }
    if (gin > 0) {
        float x1 = p.x + L.X * mix(0.62, 1.0, smoothstep(522.0, 556.0, p.y));
        float3 g = mix(hex(0x548539), hex(0x7C6C48), L.winter);
        g *= 0.80 + 0.30 * noise(float2(x1 * 0.09, p.y * 0.3)) + 0.12 * noise(float2(x1 * 0.8, p.y * 0.55));
        g *= 1.08 - 0.24 * smoothstep(524.0, 556.0, p.y);
        // Blades, bending together in the wind.
        float gust = sin(x1 * 0.02 - L.t * (0.7 + L.wind * 0.06)) * min(L.wind, 40.0) * 0.012;
        g *= 0.93 + 0.14 * noise(float2((x1 + (556 - p.y) * gust) * 0.9, p.y * 0.12)) + gust * 0.10;
        float sn = smoothstep(0.15, 0.55, cover + (noise(float2(x1 * 0.05, p.y * 0.14)) - 0.5) * 0.7);
        g = mix(g, float3(0.93, 0.96, 1.0) * (0.92 + 0.10 * noise(float2(x1 * 0.05, p.y * 0.2))), sn * step(0.01, cover));
        float3 gg = L.lit(g);
        // Frost glints.
        if (L.ice > 0.2) gg += step(0.985, h2(floor(float2(x1, p.y) * 0.9))) * L.ice * (0.5 + 0.5 * sin(L.t * 2 + x1)) * 0.3 * L.day;
        over(c, mix(gg, mist, haze * 0.30 * (1 - smoothstep(522.0, 556.0, p.y))), gin);
    }

    // The road or the footpath.
    float rk = u.more.w;
    float ytop = 556, ybot = 598;
    float ro = L.soft(max(ytop - p.y, p.y - ybot), 0.6);
    float rx = p.x + L.X;
    if (ro > 0) {
        float v = (p.y - ytop) / (ybot - ytop);
        float grain = noise(float2(rx * 1.4, p.y * 2.0));
        float3 asphalt = hex(0x4A4E54) * (0.84 + 0.22 * grain) * (1.0 + 0.10 * v);
        // Tyre tracks, a little polished.
        asphalt *= 1 + 0.10 * (exp(-pow((v - 0.30) / 0.09, 2.0)) + exp(-pow((v - 0.74) / 0.09, 2.0)));
        asphalt = mix(asphalt, hex(0xE9E6DA), L.cov(max(abs(p.y - (ytop + 4)) - 0.8, 0.0) - 0.2) * 0.75);
        float dash = max(abs(p.y - 577.5) - 1.3, abs(fract(rx / 64) * 64 - 16) - 15);
        asphalt = mix(asphalt, hex(0xF1C24B), L.cov(dash) * 0.92);
        float slab = L.cov(abs(fract(rx / 46) * 46 - 23 + (v - 0.5) * 5) - 0.6);
        float3 path = hex(0xC4B9A4) * (0.88 + 0.16 * grain) * (1 - 0.24 * slab) * (1.03 - 0.08 * v);
        float3 r = L.lit(mix(path, asphalt, rk));
        // Standing water mirrors the sky, more in the hollows.
        float pud = L.wet * smoothstep(0.30, 0.60, fbm(float2(rx * 0.024, v * 1.9 + 3), 4) + 0.06);
        r = mix(r, r * 0.62, L.wet * 0.75);
        float ripple = (noise(float2(rx * 0.35 + L.t * 1.5, p.y * 1.2 - L.t * 3)) - 0.5) * 0.12;
        r = mix(r, mix(L.low, L.mid, clamp(v + ripple, 0.0, 1.0)) * (0.92 + ripple), clamp(pud * (0.50 + 0.18 * v) + L.wet * 0.13, 0.0, 0.8));
        // Snow, thinner in the tracks; clear ice shines.
        float tr = rk * (exp(-pow((v - 0.30) / 0.10, 2.0)) + exp(-pow((v - 0.74) / 0.10, 2.0))) * 0.75;
        float sn = cover * snow * clamp(1.0 - tr + (grain - 0.5) * 0.4, 0.0, 1.0);
        r = mix(r, white * (0.94 + 0.08 * grain), sn * 0.92);
        float glaze = L.ice * (1 - snow) * smoothstep(0.42, 0.62, fbm(float2(rx * 0.022, v * 1.6 + 9), 4));
        r = mix(r, mix(L.low, float3(1), 0.35), glaze * 0.55);
        r += glaze * smoothstep(0.92, 1.0, noise(float2(rx * 0.25, p.y * 3.0))) * 0.35 * L.day;
        over(c, r, ro);
        over(c, L.lit(hex(0x8F8A80)), L.cov(abs(p.y - ytop) - 0.9) * (0.55 - 0.3 * cover));
    }
    if (p.y > ybot - 1) {
        float3 g = mix(hex(0x3E6A2C), hex(0x5D5034), L.winter) * (0.75 + 0.4 * noise(float2(rx * 0.5, p.y * 0.4)));
        over(c, mix(L.lit(g), white * 0.95, cover), L.soft(ybot - p.y, 0.6));
    }

    // Buildings.
    int n = int(u.body.z + 0.5);
    for (int i = 0; i < n; i++) {
        float bx = u.spots[i].x - u.path.x;
        if (abs(bx) > rail + 160 || abs(p.x - bx) > 170) continue;
        int k = int(u.spots[i].y + 0.5);
        float2 q = p - float2(bx, 557);
        // The ground in front takes the shadow, and the light from the windows.
        over(c, c * 0.62, smoothstep(1.0, 0.0, length((q - float2(0, 1)) / float2(100, 6))) * (k == 5 ? 0.0 : 0.65));
        if (lamp > 0 && k != 5) c += float3(1, 0.66, 0.32) * exp(-dot(q / float2(78, 16) - float2(0, 0.9), q / float2(78, 16) - float2(0, 0.9))) * lamp * L.dark * 0.30;
        if (k <= 1) {
            house(c, q, lamp, k == 0, mode == 0 && abs(bx) < 4, L);
            if (u.more.y < 48) {
                // Smoke from the chimney, bent by the wind.
                float2 s = q - float2(38, -136);
                float hgt = -s.y;
                if (hgt > 0 && hgt < 120) {
                    float bend = L.wind * 0.0012 * hgt * hgt + sin(hgt * 0.06 - L.t * 0.8) * hgt * 0.05;
                    float w = 3.5 + hgt * 0.15;
                    float a = exp(-pow((s.x - bend) / w, 2.0)) * smoothstep(0.0, 8.0, hgt) * smoothstep(110.0, 25.0, hgt);
                    a *= 0.35 + 0.9 * fbm(float2((s.x - bend) * 0.09, hgt * 0.045 - L.t * 0.45), 3);
                    over(c, mix(L.mid, L.lit(float3(0.93)), 0.6), a * 0.42);
                }
            }
        }
        else if (k == 2) office(c, q, lamp, L);
        else if (k == 3) school(c, q, lamp, L);
        else if (k == 4) diner(c, q, lamp, L);
        else park(c, q, lamp, L, !(mode == 1 && abs(bx) < 60));
    }

    // Who is on the way.
    float fa = u.path.w, ph = u.body.x, speed = u.body.w;
    if (fa > 0.01) {
        if (mode == 5) {
            float2 q = p - float2(0, 585);
            if (L.wet > 0.05 && p.y > 583) car(c, float2(q.x + sin(p.y * 1.7 + L.t * 5) * 0.9, -q.y * 1.35), ph, u.body.y, speed, rain, fa * L.wet * 0.34 * smoothstep(26.0, 2.0, q.y), true, L);
            car(c, q, ph, u.body.y, speed, rain, fa, false, L);
        } else if (mode == 1) {
            float2 q = p - float2(-4, 566);
            bench(c, q, L);
            person(c, q - float2(-2, 0), 0, 0, false, true, 0, u.more.y, rain, fa, L);
        } else if (mode >= 2) {
            float2 q = p - float2(mode == 4 ? -26 : 0, 584);
            if (mode == 4) dog(c, q - float2(56, 1), ph * 1.7, speed, float2(-41, -48 + sin(ph * 2) * speed), fa, L);
            person(c, q, ph, speed, mode == 3, false, mode == 4 ? 1 : 0, u.more.y, rain, fa, L);
        }
    }

    // Fog in front, thinner.
    if (L.fog > 0.01) {
        float f = fbm(float2(p.x * 0.007 + L.X * 0.006 - L.t * 0.035, p.y * 0.020 + 5), 4);
        over(c, mist, L.fog * smoothstep(430.0, 560.0, p.y) * smoothstep(0.30, 0.75, f) * 0.62);
    }

    // Rain or snow, near and far.
    if (rain > 0.02) {
        float I = clamp(sqrt(rain / 6), 0.0, 1.0);
        if (snow > 0.5) {
            float a = 0;
            for (int k = 0; k < 5; k++) a = max(a, snowLayer(p + L.X * float2(0.2 + 0.2 * k, 0), k * 0.55, L.t, L.wind, 0.25 + 0.65 * I, k * 13.0) * (0.55 + 0.1 * k));
            over(c, mix(L.lit(float3(1)), float3(0.9, 0.94, 1), 0.25), a);
            over(c, mix(L.low, L.mid, 0.3), I * 0.16);
        } else {
            float slant = L.wind * 0.011, a = 0;
            for (int k = 0; k < 4; k++) a += rainLayer(p + float2(L.X * (0.3 + 0.2 * k), 0), 0.55 + k * 0.42, L.t, slant, 0.12 + 0.72 * I, px, k * 31.0) * (0.17 + 0.07 * k);
            c = mix(c, mix(L.low, float3(1), 0.35) * (0.5 + 0.5 * L.day) + 0.12 * L.dark, min(a, 0.6));
            // Splashes on the road.
            if (p.y > ytop && p.y < 604) {
                float2 g = float2(rx / 17, (p.y - ytop) / 8.5), id = floor(g);
                float r = h2(id), k = fract(L.t * (1.6 + r) + r * 9);
                float2 o = (fract(g) - 0.5 - (float2(h2(id + 1.3), h2(id + 5.1)) - 0.5) * 0.4) * float2(17, 8.5);
                float ring = abs(length(o * float2(1, 2.3)) - k * 5.5) - 0.35;
                if (r < 0.25 + 0.6 * I) over(c, mix(L.low, float3(1), 0.5), L.soft(ring, 0.6) * (1 - k) * 0.55);
            }
            over(c, mix(L.low, L.mid, 0.4), I * 0.13);
        }
    }

    // A little grain hides the steps in a smooth sky.
    c += (h2(in.pos.xy + fract(L.t) * 61.0) - 0.5) / 130;
    return float4(clamp(c, 0.0, 1.0), 1);
}
"""#
}

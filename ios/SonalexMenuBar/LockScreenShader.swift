import Foundation

// The lock screen visualizer, drawn on the GPU (Metal, compiled at run time from this source).
//
// One full-screen pass, in the colors of the cover:
//   1. an aurora: domain-warped noise that flows faster with the music and swirls around the mouse;
//   2. soft bokeh drifting up, pushed away by the mouse, brighter with the highs;
//   3. the live spectrum as bars rising from the edges of the cover (bass at the bottom);
//   4. a halo around the cover and ripples on the beats;
//   5. a spectrum "horizon" along the bottom, mirrored from the middle;
//   6. a light under the mouse; vignette, soft tone curve, grain.
// The cover, the text and the lyrics are Core Animation layers on top (crisp at full resolution).
//
// Uniforms: a flat float array (no struct layout to keep in sync between Swift and Metal):
//   0,1 drawable size (px) · 2 time (s) · 3 energy · 4…7 bands (bass…treble) · 8 beat (decays)
//   9 playing (eased 0…1) · 10,11 mouse (px, top-left) · 12 mouse activity · 13 px per point
//   14…17 cover rect (px: x, y, w, h, top-left) · 18 cover corner radius (px) · 19 login reveal
//   20 flow phase · 21 mouse swirl · 22,23 login area center (px) · 24…43 palette (5 × rgba)
//   44…47 ripple ages (0…1, < 0 = none) · 48…51 ripple strengths · 52,53 login area radii (px)
// Spectrum: 48 floats, 0…1, low → high.

enum LockStageUniform {
    static let count = 56
    static let resolution = 0, time = 2, energy = 3, bands = 4, beat = 8, playing = 9, mouse = 10
    static let mouseActive = 12, pointScale = 13, cover = 14, coverRadius = 18, reveal = 19, phase = 20
    static let swirl = 21, loginCenter = 22, palette = 24, rippleAges = 44, rippleStrengths = 48
    static let loginRadii = 52
}

let lockStageShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; };

vertex VOut stage_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 w = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

float fbm(float2 p) {
    float v = 0.0;
    float a = 0.5;
    float2x2 m = float2x2(float2(1.6, 1.2), float2(-1.2, 1.6));
    for (int i = 0; i < 4; i++) {
        v += a * vnoise(p);
        p = m * p;
        a *= 0.5;
    }
    return v;
}

float3 colorAt(constant float *u, int i) {
    int k = 24 + (i % 5) * 4;
    return float3(u[k], u[k + 1], u[k + 2]);
}

float3 paletteAt(constant float *u, float t) {
    float x = fract(t) * 5.0;
    int i = int(floor(x));
    float f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    return mix(colorAt(u, i), colorAt(u, i + 1), f);
}

float specAt(constant float *spec, float x) {
    float fi = clamp(x, 0.0, 1.0) * 47.0;
    int i = int(floor(fi));
    int j = min(i + 1, 47);
    return mix(spec[i], spec[j], fract(fi));
}

float sdRoundRect(float2 p, float2 halfSize, float r) {
    float2 q = abs(p) - halfSize + r;
    return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

float2 rotateAround(float2 p, float2 c, float a) {
    float s = sin(a);
    float co = cos(a);
    float2 d = p - c;
    return c + float2(d.x * co - d.y * s, d.x * s + d.y * co);
}

fragment float4 stage_fragment(VOut in [[stage_in]],
                               constant float *u [[buffer(0)]],
                               constant float *spec [[buffer(1)]]) {
    float2 res = float2(u[0], u[1]);
    float2 frag = in.pos.xy;
    float t = u[2];
    float energy = u[3];
    float4 bands = float4(u[4], u[5], u[6], u[7]);
    float beat = u[8];
    float playing = u[9];
    float2 mouse = float2(u[10], u[11]);
    float mouseActive = u[12];
    float ps = u[13];
    float4 cover = float4(u[14], u[15], u[16], u[17]);
    float coverRadius = u[18];
    float reveal = u[19];
    float phase = u[20];
    float swirl = u[21];
    float2 loginC = float2(u[22], u[23]);
    float2 loginR = float2(u[52], u[53]);

    float2 p = frag / res.y;
    float2 m = mouse / res.y;
    float2 aspect = float2(res.x / res.y, 1.0);
    float2 par = (m - 0.5 * aspect) * 0.05 * mouseActive;

    // 1. Aurora.
    float md = length(p - m);
    float2 q0 = rotateAround(p, m, swirl * exp(-md * md * 7.0));
    float2 pp = q0 * 1.25 + par;
    float slow = phase * 0.12;
    float2 q = float2(fbm(pp + float2(0.0, slow)), fbm(pp + float2(5.2, -slow * 0.8)));
    float2 r = float2(fbm(pp * 1.4 + 3.2 * q + float2(1.7, 9.2) + slow * (1.0 + bands.y)),
                      fbm(pp * 1.4 + 3.2 * q + float2(8.3, 2.8) - slow * 0.9));
    float f = fbm(pp + (2.0 + bands.x * 1.8) * r);
    float3 col = mix(paletteAt(u, f * 1.3 + q.x * 0.5 + t * 0.012),
                     paletteAt(u, r.y * 1.1 + 0.4),
                     clamp(length(q) * 0.9 - 0.2, 0.0, 1.0));
    float lum = clamp(f * f * 2.1 + 0.05, 0.0, 1.0);
    col *= lum * (0.40 + energy * 0.75 + beat * 0.30);
    col += float3(0.012, 0.010, 0.022);

    // 2. Bokeh.
    float3 dots = float3(0.0);
    for (int li = 0; li < 2; li++) {
        float scale = li == 0 ? 7.0 : 13.0;
        float speed = li == 0 ? 0.018 : 0.032;
        float depth = li == 0 ? 1.5 : 2.5;
        float2 drift = float2(t * speed * 0.35, t * speed) * scale;
        float2 gp = (p + par * depth) * scale + drift;
        float2 mg = (m + par * depth) * scale + drift;
        float2 cell = floor(gp);
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                float2 c = cell + float2(float(dx), float(dy));
                float h1 = hash21(c + float(li) * 17.0);
                if (h1 > 0.55) { continue; }
                float h2 = hash21(c + 31.7 + float(li) * 5.0);
                float2 center = c + 0.5 + 0.35 * float2(sin(t * (0.3 + h2 * 0.4) + h1 * 40.0),
                                                        cos(t * (0.25 + h1 * 0.4) + h2 * 30.0));
                float2 away = center - mg;
                float ad = length(away) + 0.0001;
                center += away / ad * mouseActive * 0.9 * exp(-ad * ad * 0.6);
                float d = length(gp - center);
                float size = (0.05 + h2 * 0.09) * (1.0 + bands.w * 0.9 + beat * 0.4);
                float a = 1.0 - smoothstep(size * 0.25, size, d);
                float tw = 0.55 + 0.45 * sin(t * (0.8 + h2 * 2.0) + h1 * 60.0);
                dots += paletteAt(u, h1 * 1.7 + 0.15) * a * tw * (li == 0 ? 0.9 : 0.5);
            }
        }
    }
    col += dots * (0.18 + energy * 0.55);

    // 3. The spectrum around the cover.
    float2 cc = cover.xy + cover.zw * 0.5;
    float2 hs = cover.zw * 0.5;
    float d = sdRoundRect(frag - cc, hs, coverRadius);
    float2 rel = frag - cc;
    float theta = atan2(rel.x, -rel.y);
    float k = abs(theta) / M_PI_F;
    float binPos = (1.0 - k) * 48.0;
    float seg = fract(binPos);
    float v = spec[int(clamp(floor(binPos), 0.0, 47.0))];
    float barMask = smoothstep(0.10, 0.24, seg) * (1.0 - smoothstep(0.76, 0.90, seg));
    float gap = 12.0 * ps;
    float len = 3.0 * ps + v * cover.w * 0.36;
    float inner = smoothstep(gap - 1.5 * ps, gap, d);
    float outer = 1.0 - smoothstep(gap + len - 1.5 * ps, gap + len, d);
    float bar = barMask * inner * outer;
    float3 barColor = paletteAt(u, k * 0.9 + t * 0.02) * (0.75 + v * 0.9);
    float tip = exp(-abs(d - gap - len) / (2.5 * ps)) * barMask * inner;
    float barGlow = barMask * step(gap, d) * exp(-max(d - gap - len, 0.0) / (22.0 * ps)) * (0.25 + v * 0.6);
    col = mix(col, barColor, bar * 0.92);
    col += barColor * barGlow * 0.55 + float3(1.0) * tip * v * 0.35;

    // 4. Halo and ripples.
    float halo = exp(-max(d, 0.0) / (110.0 * ps)) * (0.22 + energy * 0.5 + beat * 0.45);
    col += paletteAt(u, 0.1 + t * 0.01) * halo * 0.6;
    for (int i = 0; i < 4; i++) {
        float age = u[44 + i];
        if (age < 0.0) { continue; }
        float radius = gap + age * cover.w * 0.85;
        float ring = exp(-abs(d - radius) / ((3.0 + age * 10.0) * ps)) * (1.0 - age) * (1.0 - age) * u[48 + i];
        col += paletteAt(u, age * 0.6 + 0.3 + float(i) * 0.2) * ring * 0.8;
    }

    // 5. Spectrum horizon.
    float mx = abs(frag.x / res.x - 0.5) * 2.0;
    float hv = specAt(spec, mx * 0.85);
    float height = (0.03 + hv * 0.20 * (0.5 + playing * 0.5)) * res.y;
    float yb = res.y - frag.y;
    float inside = 1.0 - smoothstep(height - 2.0 * ps, height + 2.0 * ps, yb);
    float edge = exp(-abs(yb - height) / (5.0 * ps));
    float3 hc = paletteAt(u, mx * 0.5 + 0.55 + t * 0.01);
    col += hc * (inside * 0.16 * clamp(yb / max(height, 1.0), 0.0, 1.0) + edge * 0.55) * (0.5 + 0.5 * playing);

    // 6. Light under the mouse; vignette, tone, grain.
    col += paletteAt(u, 0.05 + t * 0.02) * exp(-md * md * 22.0) * 0.28 * mouseActive;
    float2 vv = frag / res - 0.5;
    col *= 1.0 - dot(vv, vv) * 1.2;
    col *= 1.0 + beat * 0.18;
    col = 1.0 - exp(-max(col, float3(0.0)) * 1.35);
    col += (hash21(frag + fract(t * 7.0) * 100.0) - 0.5) * (2.0 / 255.0);

    // The login area (avatar, password) shows through while you type.
    float2 lz = (frag - loginC) / max(loginR, float2(1.0));
    float zone = 1.0 - smoothstep(0.55, 1.0, length(lz));
    float alpha = 1.0 - reveal * zone * 0.94;
    return float4(clamp(col, float3(0.0), float3(1.0)) * alpha, alpha);
}
"""

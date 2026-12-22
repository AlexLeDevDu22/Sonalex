import Foundation

// The lock screen visualizer, drawn on the GPU (Metal, compiled at run time from this source).
//
// Calm by design, louder only when the song is: one full-screen pass made of the cover itself —
//   1. the background: three slowly turning, gently warped copies of the blurred cover (like a
//      living version of the artwork), breathing with the bass in proportion to the song's drive;
//   2. a halo around the cover in the colors of its own edges (an ambilight), pulsing on beats
//      for songs that hit;
//   3. on strong beats of energetic songs only, one thin ring leaving the cover;
//   4. a few slow motes of dust, a soft light under the mouse, vignette, tone curve, grain.
// The bottom of the screen fades out so macOS's login (avatar, password) always shows through,
// fully while typing. The cover, the text and the lyrics are Core Animation layers on top.
//
// Uniforms: a flat float array (no struct layout to keep in sync between Swift and Metal):
//   0,1 drawable size (px) · 2 time (s) · 3 energy · 4…7 bands (bass…treble) · 8 beat (decays)
//   9 playing (eased 0…1) · 10,11 mouse (px, top-left) · 12 mouse activity · 13 px per point
//   14…17 cover rect (px: x, y, w, h, top-left) · 18 cover corner radius (px) · 19 login reveal
//   20 flow phase · 21 drive (0 calm … 1 energetic) · 22 has cover (0/1) · 23 login fade start
//   (px from the top) · 24…43 palette (5 × rgba) · 44…47 ripple ages (0…1, < 0 = none)
//   48…51 ripple strengths · 52 login fade end (px from the top)
// Texture 0: the blurred cover.

enum LockStageUniform {
    static let count = 56
    static let resolution = 0, time = 2, energy = 3, bands = 4, beat = 8, playing = 9, mouse = 10
    static let mouseActive = 12, pointScale = 13, cover = 14, coverRadius = 18, reveal = 19, phase = 20
    static let drive = 21, hasCover = 22, fadeStart = 23, palette = 24, rippleAges = 44
    static let rippleStrengths = 48, fadeEnd = 52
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
    for (int i = 0; i < 3; i++) {
        v += a * vnoise(p);
        p = m * p;
        a *= 0.5;
    }
    return v;
}

float2 rotate2(float2 p, float a) {
    float s = sin(a);
    float c = cos(a);
    return float2(p.x * c - p.y * s, p.x * s + p.y * c);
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

float sdRoundRect(float2 p, float2 halfSize, float r) {
    float2 q = abs(p) - halfSize + r;
    return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

float3 artAt(texture2d<float> art, sampler smp, constant float *u, float2 uv, float hasCover) {
    float3 fromArt = art.sample(smp, uv).rgb;
    float3 fromPalette = paletteAt(u, uv.x * 0.6 + uv.y * 0.4);
    return mix(fromPalette, fromArt, hasCover);
}

fragment float4 stage_fragment(VOut in [[stage_in]],
                               constant float *u [[buffer(0)]],
                               texture2d<float> art [[texture(0)]]) {
    constexpr sampler smp(address::mirrored_repeat, filter::linear);
    float2 res = float2(u[0], u[1]);
    float2 frag = in.pos.xy;
    float t = u[2];
    float energy = u[3];
    float bass = u[4];
    float beat = u[8];
    float2 mouse = float2(u[10], u[11]);
    float mouseActive = u[12];
    float ps = u[13];
    float4 cover = float4(u[14], u[15], u[16], u[17]);
    float coverRadius = u[18];
    float reveal = u[19];
    float phase = u[20];
    float drive = u[21];
    float hasCover = u[22];
    float fadeStart = u[23];
    float fadeEnd = u[52];

    float2 c = (frag - res * 0.5) / res.y;
    float2 m = (mouse - res * 0.5) / res.y;
    c += m * 0.025 * mouseActive;   // a hint of parallax

    // 1. The living cover.
    float flow = phase * 0.05;
    float zoom = 1.0 - bass * 0.035 * (0.3 + drive);
    float2 w = float2(fbm(c * 1.3 + flow * 0.6), fbm(c * 1.3 - flow * 0.5 + 7.3)) - 0.5;
    float2 a1 = rotate2(c, flow * 0.55) * 0.55 * zoom + 0.5 + 0.07 * float2(sin(flow * 0.7), cos(flow * 0.5)) + w * 0.10;
    float2 a2 = rotate2(c + float2(0.30, -0.20), -flow * 0.40 + 1.7) * 0.85 * zoom + 0.5 + w * 0.16;
    float2 a3 = rotate2(c - float2(0.25, 0.15), flow * 0.28 + 3.1) * 1.15 * zoom + 0.5 - w * 0.10;
    float3 col = artAt(art, smp, u, a1, hasCover) * 0.48
               + artAt(art, smp, u, a2, hasCover) * 0.32
               + artAt(art, smp, u, a3, hasCover) * 0.26;
    float l = dot(col, float3(0.299, 0.587, 0.114));
    col = max(mix(float3(l), col, 1.3), float3(0.0));
    col *= 0.42 + energy * 0.10 + bass * 0.10 * drive + beat * 0.06 * drive;

    // 2. Halo around the cover, in the colors of its edges.
    float2 cc = cover.xy + cover.zw * 0.5;
    float2 rel = frag - cc;
    float d = sdRoundRect(rel, cover.zw * 0.5, coverRadius);
    float2 edgeUV = clamp(0.5 + rel / max(cover.zw, float2(1.0)), float2(0.02), float2(0.98));
    float3 edge = artAt(art, smp, u, edgeUV, hasCover);
    float glowSize = (120.0 + bass * 60.0 * drive) * ps;
    float halo = exp(-max(d, 0.0) / glowSize) * (0.30 + bass * 0.25 * (0.2 + drive) + beat * 0.25 * drive);
    col += edge * halo * 0.55;

    // 3. A thin ring on strong beats, for songs that hit.
    for (int i = 0; i < 4; i++) {
        float age = u[44 + i];
        if (age < 0.0) { continue; }
        float radius = 10.0 * ps + age * cover.w * 0.55;
        float ring = exp(-abs(d - radius) / ((1.5 + age * 5.0) * ps)) * (1.0 - age) * (1.0 - age) * u[48 + i];
        col += edge * ring * 0.35 * drive;
    }

    // 4. Dust, the light under the mouse, vignette, tone, grain.
    float2 p = frag / res.y;
    float2 gp = p * 9.0 + float2(t * 0.02, t * 0.05);
    float2 cell = floor(gp);
    float dust = 0.0;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            float2 k = cell + float2(float(dx), float(dy));
            float h1 = hash21(k);
            if (h1 > 0.22) { continue; }
            float h2 = hash21(k + 31.7);
            float2 center = k + 0.5 + 0.35 * float2(sin(t * 0.2 + h1 * 40.0), cos(t * 0.17 + h2 * 30.0));
            float size = 0.04 + h2 * 0.05;
            float a = 1.0 - smoothstep(size * 0.2, size, length(gp - center));
            dust += a * (0.55 + 0.45 * sin(t * (0.5 + h2) + h1 * 60.0));
        }
    }
    col += float3(1.0) * dust * 0.05 * (0.6 + energy * 0.6);
    float md = length(frag - mouse) / res.y;
    col += mix(float3(1.0), edge, 0.5) * exp(-md * md * 28.0) * 0.07 * mouseActive;
    float2 vv = frag / res - 0.5;
    col *= 1.0 - dot(vv, vv) * 1.1;
    col = 1.0 - exp(-max(col, float3(0.0)) * 1.4);
    col += (hash21(frag + fract(t * 7.0) * 100.0) - 0.5) * (2.0 / 255.0);

    // The login area at the bottom always shows through (all of it while typing).
    float fade = smoothstep(fadeStart, fadeEnd, frag.y);
    float alpha = 1.0 - fade * (0.82 + 0.16 * reveal);
    return float4(clamp(col, float3(0.0), float3(1.0)) * alpha, alpha);
}
"""

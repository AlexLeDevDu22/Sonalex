import Foundation

// The lock screen backdrop, drawn on the GPU (Metal, compiled at run time from this source).
//
// Quiet and rich, like Apple Music's full-screen player — one full-screen pass:
//   1. a deep base in the cover's own average color;
//   2. the cover itself, enormous and dissolved into fields of color, slowly drifting and turning;
//   3. four large soft pools of light in the cover's colors, wandering, each one breathing with its
//      own part of the sound (bass, low mids, mids, treble);
//   4. a dark veil for the text (a bit more under the lyrics), the cover lighting the backdrop
//      under it, a quiet pool of light behind the login, a vignette, a hint of the beat, grain
//      (no banding in the gradients);
//   5. three waves of light along the bottom edge, in the colors of the cover's bottom edge, drawn
//      by the real spectrum (the same as the app's Now Playing, `SoundWaves`), lower around the
//      login. Everything follows the sound, more or less strongly with the song's drive;
//   6. the cover bursting out of its frame (the app's `LivingCover`, outline by `CoverPulse`): its
//      edge pixels stretched outwards, less towards the title and the lyrics. A new song's cover
//      opens in the middle of the old one.
// It covers the whole screen but for holes in the exact shape of macOS's login: the profile picture
// (always), the password field and the line under it (as soon as a key is pressed or the mouse
// comes near). The cover, the text and the lyrics are Core Animation layers on top.
//
// Uniforms: a flat float array (no struct layout to keep in sync between Swift and Metal):
//   0,1 drawable size (px) · 2 time (s) · 3 energy · 4…7 bands (bass…treble) · 8 beat (decays)
//   9 playing (eased 0…1) · 10,11 mouse (px, top-left) · 12 mouse activity · 13 px per point
//   14…17 cover rect (px: x, y, w, h, top-left) · 18 cover corner radius (px) · 19 login reveal
//   20 flow phase · 21 drive (0 calm … 1 energetic) · 22 has cover (0/1) · 23 burst (the beat on a loose spring) · 24…43 palette (5 × rgba) · 44 how whole the
//   cover is (0 pulled in by a silence … 1) · 45 how much of the new song (0…1) · 46 how far its
//   cover has opened · 47 its waves · 48, 49 the same for the old cover · 50…52 how square each
//   ring is · 54 the pulse's own phase · 53 lyrics column x (px, 0 = none) · login holes (px): 56…58 picture
//   (center, radius) · 59…62 field (center, half size) · 63…65 unused · 66…69 the
//   line under the field (center, half size) · 72…119 spectrum, eased and blended with its neighbours
//   (48 bars, bass to treble)
// Buffer 1: how far each of the 3 rings around the cover goes out, in 120 directions (`CoverPulse`).
// Texture 0: the blurred cover. Texture 1: the cover, small and sharp (its edges). Textures 2 and 3:
// the same for the song before, while its cover is still there.

enum LockStageUniform {
    static let count = 120
    static let resolution = 0, time = 2, energy = 3, bands = 4, beat = 8, playing = 9, mouse = 10
    static let mouseActive = 12, pointScale = 13, cover = 14, coverRadius = 18, reveal = 19, phase = 20
    static let drive = 21, hasCover = 22, burst = 23, palette = 24, open = 44
    static let arrived = 45, opening = 46, before = 48, squareness = 50, lyricsX = 53, pulsePhase = 54
    static let avatar = 56, field = 59, hint = 66, spectrum = 72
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

float spectrumAt(constant float *u, float x) {
    float p = clamp(x, 0.0, 1.0) * 46.99;
    int i = int(floor(p));
    return mix(u[72 + i], u[73 + i], fract(p));
}

/// Height (0…1 of the screen) of one of the three waves at `x`: the bass makes the big swell, which
/// wanders along the edge, the highs the ripples on its sides. Same formula as the app's SoundWaves.
float waveAt(constant float *u, float x, int r, float phase) {
    float fr = float(r);
    float turn = x * (0.85 + 0.22 * fr) + 0.31 * fr + phase * (0.018 + 0.007 * fr) * (r == 1 ? -1.0 : 1.0);
    float place = 0.5 - 0.5 * cos(turn * 6.2831853);
    float level = spectrumAt(u, place * 0.86);
    float sway = 0.5 + 0.5 * sin(x * (4.0 + 1.5 * fr) + phase * (0.45 + 0.12 * fr) + fr * 2.1);
    return 0.030 + 0.018 * sway + (level * (0.68 - 0.10 * fr) + max(u[23], 0.0) * 0.10) * (0.72 + 0.28 * sway);
}

/// How far (0…1) a ring goes out of the cover in a direction.
float pushAt(constant float *pushes, float angle, int r) {
    float p = fract(angle / 6.2831853) * 120.0;
    int i = int(floor(p)) % 120;
    return mix(pushes[r * 120 + i], pushes[r * 120 + (i + 1) % 120], fract(p));
}

/// The cover's edge pixels stretched outwards. `at`: the place, in parts of the cover.
float3 stretchedAt(texture2d<float> sharp, sampler smp, float2 at, float3 avg) {
    float2 on = clamp(at, float2(0.012), float2(0.988));
    float2 off = abs(at - on);
    float far = length(off) * 2.0;
    // The further out, the softer along the edge: no streaks.
    float3 alongX = float3(0.0);
    float3 alongY = float3(0.0);
    for (int k = -3; k <= 3; k++) {
        float shift = float(k) / 3.0 * far * 0.175;
        alongX += sharp.sample(smp, clamp(on + float2(shift, 0.0), float2(0.012), float2(0.988))).rgb / 7.0;
        alongY += sharp.sample(smp, clamp(on + float2(0.0, shift), float2(0.012), float2(0.988))).rgb / 7.0;
    }
    float3 edge = mix(alongX, alongY, off.x / max(off.x + off.y, 0.0001));
    // A black edge would vanish on the backdrop: it lights up as it goes out.
    float lit = 0.42 * smoothstep(0.0, 1.0, far) - max(edge.r, max(edge.g, edge.b));
    return edge + avg / max(max(avg.r, max(avg.g, avg.b)), 0.02) * max(lit, 0.0);
}

float sdRoundRect(float2 p, float2 halfSize, float r) {
    float2 q = abs(p) - halfSize + r;
    return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

float3 artAt(texture2d<float> art, texture2d<float> past, sampler smp, constant float *u, float2 uv, float hasCover) {
    float3 fromArt = art.sample(smp, uv).rgb;
    if (u[45] < 1.0) { fromArt = mix(past.sample(smp, uv).rgb, fromArt, u[45]); }
    float3 fromPalette = paletteAt(u, uv.x * 0.6 + uv.y * 0.4);
    return mix(fromPalette, fromArt, hasCover);
}

fragment float4 stage_fragment(VOut in [[stage_in]],
                               constant float *u [[buffer(0)]],
                               constant float *pushes [[buffer(1)]],
                               texture2d<float> art [[texture(0)]],
                               texture2d<float> sharp [[texture(1)]],
                               texture2d<float> past [[texture(2)]],
                               texture2d<float> pastSharp [[texture(3)]]) {
    constexpr sampler smp(address::mirrored_repeat, filter::linear);
    float2 res = float2(u[0], u[1]);
    float2 frag = in.pos.xy;
    float t = u[2];
    float energy = u[3];
    float bass = u[4];
    float beat = u[8];
    float ps = u[13];
    float4 cover = float4(u[14], u[15], u[16], u[17]);
    float reveal = u[19];
    float phase = u[20];
    float drive = u[21];
    float hasCover = u[22];
    float lyricsX = u[53];
    float flow = phase * 0.06;
    // How much the light follows the sound: never nothing, all of it for songs that hit.
    float react = 0.45 + 0.55 * drive;

    // 1. A deep base: the cover's average color, darkened.
    float3 avg = (artAt(art, past, smp, u, float2(0.25, 0.25), hasCover) + artAt(art, past, smp, u, float2(0.75, 0.25), hasCover)
                + artAt(art, past, smp, u, float2(0.25, 0.75), hasCover) + artAt(art, past, smp, u, float2(0.75, 0.75), hasCover)
                + artAt(art, past, smp, u, float2(0.5, 0.5), hasCover)) / 5.0;
    float3 col = avg * 0.22;

    // 2. The cover, enormous and dissolved into color fields, drifting and turning slowly.
    float big = max(res.x, res.y) * 1.35 * (1.0 - bass * 0.05 * react);
    float2 center = res * float2(0.45 + 0.04 * sin(flow * 0.7), 0.42 + 0.04 * cos(flow * 0.5));
    float2 q = rotate2(frag - center, 0.35 + 0.10 * sin(flow * 0.35)) / big;
    float2 warp = float2(fbm(q * 3.0 + flow * 0.5), fbm(q * 3.0 - flow * 0.4 + 5.2)) - 0.5;
    float3 field = artAt(art, past, smp, u, q + 0.5 + warp * 0.05, hasCover);
    float lum = dot(field, float3(0.299, 0.587, 0.114));
    field = max(mix(float3(lum), field, 1.7), float3(0.0));
    col = col * 0.15 + field * 0.85;

    // 3. Four soft pools of light in the cover's colors, wandering (screen blend).
    float2 spots[4] = { float2(0.22, 0.30), float2(0.78, 0.22), float2(0.70, 0.80), float2(0.15, 0.85) };
    float radii[4] = { 0.55, 0.50, 0.60, 0.45 };
    for (int i = 0; i < 4; i++) {
        float fi = float(i);
        float2 p = spots[i] + 0.06 * float2(sin(flow * (0.6 + fi * 0.13) + fi * 1.7), cos(flow * (0.5 + fi * 0.11) + fi * 2.3));
        float level = u[4 + i] * react;
        float radius = radii[i] * res.y * (0.94 + level * 0.30);
        float a = clamp(1.0 - length(frag - p * res) / radius, 0.0, 1.0) * (0.34 + level * 0.42);
        col = 1.0 - (1.0 - col) * (1.0 - colorAt(u, i) * a);
    }

    // 4. A dark veil for the text, a little more under the lyrics.
    col *= 0.60;
    if (lyricsX > 0.0) {
        float from = lyricsX - 200.0 * ps;
        float side = clamp((frag.x - from) / max(res.x - from, 1.0), 0.0, 1.0);
        col *= 1.0 - side * 0.18;
    }

    // The cover lights the backdrop under it.
    float2 under = float2(cover.x + cover.z * 0.5, cover.y + cover.w * 0.62);
    float glow = clamp(1.0 - (length(frag - under) - cover.z * 0.2) / (cover.z * 0.85), 0.0, 1.0);
    float3 lift = colorAt(u, 0) * glow * (0.18 + (bass * 0.24 + beat * 0.08) * react);
    col = 1.0 - (1.0 - col) * (1.0 - lift);

    // A quiet pool of light behind the login.
    float2 avatar = float2(u[56], u[57]);
    float2 toLogin = (frag - avatar - float2(0.0, 25.0 * ps)) / float2(1.5, 1.0);
    float halo = smoothstep(0.0, 1.0, 1.0 - length(toLogin) / (150.0 * ps)) * 0.16;
    col = 1.0 - (1.0 - col) * (1.0 - colorAt(u, 0) * halo);

    // The sound itself: three waves of light along the bottom, one behind the other.
    float px = frag.x / res.x;
    float up = (res.y - frag.y) / res.y;
    float nearLogin = exp(-pow((frag.x - avatar.x) / (190.0 * ps), 2.0));
    float2 under2 = float2(0.03 + px * 0.94, 0.97);
    float3 edgeColor = mix(pastSharp.sample(smp, under2).rgb, sharp.sample(smp, under2).rgb, u[45]);
    float3 rim = mix(colorAt(u, 0), edgeColor, hasCover);
    rim = rim * max(1.0, 0.72 / max(max(rim.r, max(rim.g, rim.b)), 0.05));
    rim += max(0.45 - max(rim.r, max(rim.g, rim.b)), 0.0);
    for (int r = 0; r < 3; r++) {
        float fr = float(r);
        float crest = waveAt(u, px, r, phase) * (0.80 + 0.20 * drive) * (1.0 - 0.62 * nearLogin);
        float d = crest - up;
        float3 tint = mix(rim, float3(1.0), 0.04 * fr);
        float edge = smoothstep(0.0, 1.5 / res.y, d);
        float body = edge * (0.04 + 0.30 * exp(-max(d, 0.0) * 13.0));
        float line = exp(-abs(d) * res.y / (1.3 * ps)) * 0.42;
        float mist = exp(-abs(d) * res.y / (20.0 * ps)) * 0.16;
        float a = (body + line + mist) * smoothstep(0.0, 0.05, crest) * (0.75 + 0.25 * fr / 2.0);
        col = 1.0 - (1.0 - col) * (1.0 - tint * clamp(a, 0.0, 0.85));
    }

    // Vignette, a hint of the beat, grain.
    float vd = length(frag - res * 0.5);
    float reach = max(res.x, res.y) * 0.8;
    col *= 1.0 - clamp((vd - res.y * 0.3) / max(reach - res.y * 0.3, 1.0), 0.0, 1.0) * 0.45;
    col *= 1.0 + (beat * 0.08 + energy * 0.12) * react;
    col += (hash21(frag + fract(t * 7.0) * 100.0) - 0.5) * (1.5 / 255.0);

    // The cover bursts out of its frame: its own edge pixels, stretched outwards. The old song's
    // first, the new one's opening over it.
    float side = cover.z;
    float2 rel = frag - cover.xy - cover.zw * 0.5;
    float len = max(length(rel), 0.001);
    if (hasCover > 0.5 && len < side * 1.3) {
        float2 dir = rel / len;
        float right = lyricsX > 0.0 ? min(side * 0.48, (lyricsX - cover.x - side) * 0.85) : side * 0.48;
        float room = (dir.x > 0.0 ? right : side * 0.48) * dir.x * dir.x
                   + (dir.y > 0.0 ? 30.0 * ps : side * 0.34) * dir.y * dir.y;
        float angle = atan2(rel.y, rel.x);
        float2 at = rel / side + 0.5;
        float whole = clamp(u[44], 0.0, 1.0);
        for (int c = u[45] < 1.0 ? 0 : 1; c < 2; c++) {
            float scale = c == 0 ? u[48] : u[46];
            float waves = c == 0 ? u[49] : u[47];
            float3 edge = c == 0 ? stretchedAt(pastSharp, smp, at, avg) : stretchedAt(sharp, smp, at, avg);
            for (int r = 2; r >= 0; r--) {
                float n = u[50 + r];
                float corner = pow(pow(abs(dir.x), n) + pow(abs(dir.y), n), 1.0 / n);
                float calm = 1.0 + (1.0 - whole) * 0.035 * sin(3.0 * angle + u[54] * 1.3 + float(r));
                float frame = (0.66 + 0.34 * whole) * calm / corner * side * 0.5;
                float reachR = (frame + min(pushAt(pushes, angle, r) * waves, 1.03) * room) * scale;
                float veil = r == 0 ? 1.0 : (r == 1 ? 0.55 : 0.28);
                col = mix(col, edge, smoothstep(-1.0, 1.0, reachR - len) * veil);
            }
        }
    }

    // The login shows through, in its own shape.
    float picture = clamp(0.5 - (length(frag - avatar) - u[58]), 0.0, 1.0);
    float2 fieldHalf = float2(u[61], u[62]);
    float fieldHole = clamp(0.5 - sdRoundRect(frag - float2(u[59], u[60]), fieldHalf, fieldHalf.y), 0.0, 1.0);
    float2 hintHalf = float2(u[68], u[69]);
    float hintD = sdRoundRect(frag - float2(u[66], u[67]), hintHalf, hintHalf.y);
    float hint = (1.0 - smoothstep(-4.0 * ps, 4.0 * ps, hintD)) * 0.65;
    float hole = max(picture, max(fieldHole, hint) * reveal);
    float alpha = 1.0 - hole;
    return float4(clamp(col, float3(0.0), float3(1.0)) * alpha, alpha);
}
"""

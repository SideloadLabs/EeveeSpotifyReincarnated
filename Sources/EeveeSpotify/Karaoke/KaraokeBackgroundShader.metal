// Flowing album-art background, as in Spicy Lyrics.
//
// A Metal port of Kawarp (https://github.com/better-lyrics/kawarp), MIT License,
// Copyright (c) 2026 Better Lyrics: the art is Kawase-blurred once at 128 px, then
// every frame it is sampled through a simplex-noise domain warp, cross-faded between
// songs, vignetted and saturated. On top sits Spicy Lyrics' own CSS filter for its
// background, saturate(2.5) brightness(0.65).
//
// Compiled into KaraokeBackgroundShader.metallib by the Makefile, as before.

#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

// Full-screen triangle strip; positions come from vertex_id, no vertex buffer.
vertex VertexOut karaoke_bg_vertex(uint vertexID [[vertex_id]]) {
    float2 positions[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
    VertexOut out;
    float2 p = positions[vertexID];
    out.position = float4(p, 0, 1);
    out.uv = float2((p.x + 1) * 0.5, 1.0 - (p.y + 1) * 0.5);
    return out;
}

// MARK: Kawase blur (one pass; the offset grows by one each pass)

struct KawarpBlurParams {
    float2 resolution;
    float offset;
};

fragment float4 kawarp_blur(VertexOut in [[stage_in]],
                            texture2d<float> source [[texture(0)]],
                            constant KawarpBlurParams &p [[buffer(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texel = 1.0 / p.resolution;
    float4 color = source.sample(s, in.uv + float2(-p.offset, -p.offset) * texel);
    color += source.sample(s, in.uv + float2(p.offset, -p.offset) * texel);
    color += source.sample(s, in.uv + float2(-p.offset, p.offset) * texel);
    color += source.sample(s, in.uv + float2(p.offset, p.offset) * texel);
    return color * 0.25;
}

// MARK: Simplex noise (Ashima Arts / Ian McEwan, as used by Kawarp)

static float3 mod289(float3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
static float2 mod289(float2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
static float3 permute(float3 x) { return mod289(((x * 34.0) + 1.0) * x); }

static float snoise(float2 v) {
    const float4 C = float4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
    float2 i = floor(v + dot(v, C.yy));
    float2 x0 = v - i + dot(i, C.xx);
    float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
    float4 x12 = x0.xyxy + C.xxzz;
    x12.xy -= i1;
    i = mod289(i);
    float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0)) + i.x + float3(0.0, i1.x, 1.0));
    float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
    m = m * m;
    m = m * m;
    float3 x = 2.0 * fract(p * C.www) - 1.0;
    float3 h = abs(x) - 0.5;
    float3 ox = floor(x + 0.5);
    float3 a0 = x - ox;
    m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
    float3 g;
    g.x = a0.x * x0.x + h.x * x0.y;
    g.yz = a0.yz * x12.xz + h.yz * x12.yw;
    return 130.0 * dot(m, g);
}

static float hash13(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

// MARK: Frame: warp + cross-fade + output

struct KawarpFrameParams {
    float time;          // Kawarp's accumulated time
    float blend;         // 0 = previous art, 1 = current art (already eased)
    float intensity;     // warpIntensity
    float saturation;    // Kawarp's saturation
    float cssSaturate;   // Spicy Lyrics' saturate()
    float cssBrightness; // Spicy Lyrics' brightness()
    float dithering;
    float pad;
    float2 resolution;
};

fragment float4 karaoke_bg_fragment(VertexOut in [[stage_in]],
                                    texture2d<float> previous [[texture(0)]],
                                    texture2d<float> current [[texture(1)]],
                                    constant KawarpFrameParams &p [[buffer(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    float t = p.time * 0.05;

    float2 center = uv - 0.5;
    float centerWeight = 1.0 - smoothstep(0.0, 0.7, length(center));

    // Large-scale movement (slow, big blobs) and medium-scale detail.
    float n1 = snoise(uv * 0.35 + float2(t, t * 0.7));
    float n2 = snoise(uv * 0.35 + float2(-t * 0.8, t * 0.5) + float2(50.0, 50.0));
    float n3 = snoise(uv * 0.9 + float2(t * 1.2, -t) + float2(100.0, 0.0));
    float n4 = snoise(uv * 0.9 + float2(-t, t * 1.1) + float2(0.0, 100.0));
    float2 warp = float2(n1 * 0.65 + n3 * 0.35, n2 * 0.65 + n4 * 0.35) * centerWeight;
    float2 warped = clamp(uv + warp * p.intensity, 0.0, 1.0);

    float3 color = current.sample(s, warped).rgb;
    if (p.blend < 1.0) {
        color = mix(previous.sample(s, warped).rgb, color, p.blend);
    }

    // Kawarp's output pass.
    float vignette = 1.0 - dot(center, center) * 0.3;
    color *= vignette;
    float gray = dot(color, float3(0.299, 0.587, 0.114));
    color = clamp(mix(float3(gray), color, p.saturation), 0.0, 1.0);

    // CSS saturate() (Filter Effects matrix), then brightness().
    float k = p.cssSaturate;
    float3x3 cssMatrix = float3x3(
        float3(0.213 + 0.787 * k, 0.213 - 0.213 * k, 0.213 - 0.213 * k),
        float3(0.715 - 0.715 * k, 0.715 + 0.285 * k, 0.715 - 0.715 * k),
        float3(0.072 - 0.072 * k, 0.072 - 0.072 * k, 0.072 + 0.928 * k));
    color = clamp(cssMatrix * color, 0.0, 1.0) * p.cssBrightness;

    float noise = hash13(float3(floor(uv * p.resolution), floor(p.time * 60.0)));
    color += (noise - 0.5) * p.dithering;
    return float4(color, 1.0);
}

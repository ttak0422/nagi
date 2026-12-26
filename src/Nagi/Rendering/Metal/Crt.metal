#include <metal_stdlib>
using namespace metal;

struct Screen {
    float4 tint;
    float4 glass;
    float4 normal;
    float bloom, burnIn;
    float2 warp;
    float scanlines, noise, flickering, jitter, decay, vignette, rgbShift, diffuse;
    uint frame;
};

float randomSigned(uint x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return float(x) * (2.0f / 4294967296.0f) - 1.0f;
}

// Measure contrast against Neovim's Normal independently of the CRT glass.
// Keep saturated syntax colors legible in monochrome.
float ink(texture2d<float> src, float2 xy, float3 bg) {
    constexpr sampler linear(coord::pixel, address::clamp_to_edge, filter::linear);
    float3 delta = abs(src.sample(linear, xy).rgb - bg);
    return mix(dot(delta, float3(0.2126f, 0.7152f, 0.0722f)), max3(delta.r, delta.g, delta.b), 0.55f);
}

// A cubic B-spline gives the beam the same variance (1/3 pixel squared)
// at every subpixel position, including the unwarped center of the screen.
// Pair adjacent weights on each axis to cover 4x4 texels in four samples.
float beam(texture2d<float> src, float2 xy, float3 bg) {
    float2 f = fract(xy - 0.5f);
    float2 base = xy - f;
    float2 g = 1 - f;
    float2 left = g * g * g / 6;
    float2 right = f * f * f / 6;
    float2 weight = f + left - right;
    float2 lo = base - left / (1 - weight);
    float2 hi = base + 1 + right / weight;
    return mix(mix(ink(src, lo, bg), ink(src, float2(hi.x, lo.y), bg), weight.x),
               mix(ink(src, float2(lo.x, hi.y), bg), ink(src, hi, bg), weight.x), weight.y);
}

// Each bilinear sample covers a 2x2 patch. Suppress dim backgrounds before
// blurring so a subtle line highlight doesn't illuminate the entire row.
kernel void highlights(texture2d<float> src [[texture(0)]],
                       texture2d<float, access::write> dst [[texture(1)]],
                       constant float4 &background [[buffer(0)]],
                       uint2 pixel [[thread_position_in_grid]]) {
    float2 center = float2(pixel) * 4 + 2;
    float sum = 0;
    for (int i = 0; i < 4; i++) {
        float2 d = float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1);
        float value = ink(src, center + d, background.rgb);
        sum += value * smoothstep(0.04f, 0.4f, value);
    }
    dst.write(float4(sum * 0.25f), pixel);
}

kernel void crt(texture2d<float> src [[texture(0)]],
                texture2d<float, access::write> dst [[texture(1)]],
                texture2d<float> glow [[texture(2)]],
                constant Screen &s [[buffer(0)]], device half *history [[buffer(1)]],
                uint2 pixel [[thread_position_in_grid]]) {
    uint index = pixel.y * dst.get_width() + pixel.x;
    float2 size(dst.get_width(), dst.get_height());
    float2 xy = float2(pixel) + 0.5f;
    float2 q = xy * 2 / size - 1;
    if (any(s.warp > 0)) {
        // Output to input, also used by gridPointForSurface. The corners
        // contract into the drawable so all four edge cells remain visible.
        xy += (xy - size * 0.5f) * s.warp * q.yx * q.yx;
    }
    if (s.jitter > 0) xy.x += 2 * s.jitter * randomSigned(pixel.y + s.frame);
    float3 color = 0;
    if (all(xy >= 0) && all(xy < size)) {
        float3 bg = s.normal.rgb;
        float3 light = float3(beam(src, xy, bg));
        if (s.rgbShift > 0) {
            float2 dx = float2(3 * s.rgbShift, 0);
            light.r = beam(src, xy + dx, bg);
            light.b = beam(src, xy - dx, bg);
        }
        if (s.bloom > 0) {
            // Add a tight fringe and a wider halo around the beam.
            constexpr sampler linear(coord::pixel, address::clamp_to_edge, filter::linear);
            float halo = 0;
            for (int i = 0; i < 4; i++) {
                float2 d = float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1);
                halo += ink(src, xy + 1.25f * d, bg) * 0.25f;
            }
            if (s.diffuse > 0) halo += 1.65f * glow.sample(linear, xy * 0.25f).r;
            light += (1 - light) * (1 - exp(-s.bloom * halo));
        }
        if (s.burnIn > 0) {
            // Each thread owns exactly one pixel. Keep the peak separately
            // from its visible contribution to avoid frame-rate dependent decay.
            float old = s.decay > 0 ? float(history[index]) * s.decay : 0;
            history[index] = half(max(light.g, old));
            light += max(0.f, old * s.burnIn * 0.65f - light.g);
        }
        if (s.scanlines > 0) light *= 1 - s.scanlines * (0.5f + 0.5f * cospi(float(pixel.y & 3) * 0.5f));
        if (s.flickering > 0) light *= 1 + 0.15f * s.flickering * randomSigned(s.frame);
        if (s.noise > 0) light += 0.12f * s.noise * randomSigned(index + s.frame);
        // The glass has a color of its own but emits no glow or afterimage.
        color = mix(s.glass.rgb, s.tint.rgb, saturate(light));
        if (s.vignette > 0) color *= 1 - 0.85f * s.vignette * smoothstep(0.08f, 1.f, dot(q,q) * 0.5f);
    } else if (s.burnIn > 0) {
        history[index] = 0;
    }
    dst.write(float4(color, 1), pixel);
}

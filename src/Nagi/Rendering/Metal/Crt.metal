#include <metal_stdlib>
using namespace metal;

constant bool colored [[function_constant(0)]];

struct Screen {
    float4 tint;
    float4 glass;
    float4 normal;
    float bloom, burnIn;
    float2 warp;
    float scanlines, noise, flickering, jitter, decay, vignette, rgbShift, diffuse;
    uint frame;
    float chroma;
};

float randomSigned(uint x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return float(x) * (2.0f / 4294967296.0f) - 1.0f;
}

// Pack contrast first so monochrome only needs R16. The three remaining
// channels carry the original hues through the same beam, blur and decay.
float4 ink(texture2d<float> src, float2 xy, float3 bg) {
    constexpr sampler linear(coord::pixel, address::clamp_to_edge, filter::linear);
    float3 diff = src.sample(linear, xy).rgb - bg;
    float3 delta = abs(diff);
    float mono = mix(dot(delta, float3(0.2126f, 0.7152f, 0.0722f)), max3(delta.r, delta.g, delta.b), 0.55f);
    if (!colored) return float4(mono);
    // For dark ink on a light Normal, lift all channels together so the
    // strongest contrast still lights the tube without reversing the hue.
    float3 rgb = diff / max(bg, 1 - bg);
    rgb += max(0.f, -min3(rgb.r, rgb.g, rgb.b) - max3(rgb.r, rgb.g, rgb.b));
    return float4(mono, saturate(rgb));
}

// A cubic B-spline gives the beam the same variance (1/3 pixel squared)
// at every subpixel position, including the unwarped center of the screen.
// Pair adjacent weights on each axis to cover 4x4 texels in four samples.
float4 beam(texture2d<float> src, float2 xy, float3 bg) {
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
    float4 sum = 0;
    for (int i = 0; i < 4; i++) {
        float2 d = float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1);
        float4 value = ink(src, center + d, background.rgb);
        sum += value * smoothstep(0.04f, 0.4f, value.x);
    }
    dst.write(sum * 0.25f, pixel);
}

kernel void crt(texture2d<float> src [[texture(0)]],
                texture2d<float, access::write> dst [[texture(1)]],
                texture2d<float> glow [[texture(2)]],
                texture2d<half, access::read_write> history [[texture(3)]],
                constant Screen &s [[buffer(0)]],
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
        float4 light = beam(src, xy, bg);
        float3 mono = light.xxx;
        if (s.rgbShift > 0) {
            float2 dx = float2(3 * s.rgbShift, 0);
            float4 red = beam(src, xy + dx, bg), blue = beam(src, xy - dx, bg);
            mono.rb = float2(red.x, blue.x);
            light.yw = float2(red.y, blue.w);
        }
        if (s.bloom > 0) {
            // Add a tight fringe and a wider halo around the beam.
            constexpr sampler linear(coord::pixel, address::clamp_to_edge, filter::linear);
            float4 halo = 0;
            for (int i = 0; i < 4; i++) {
                float2 d = float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1);
                halo += ink(src, xy + 1.25f * d, bg) * 0.25f;
            }
            if (s.diffuse > 0) halo += 1.65f * glow.sample(linear, xy * 0.25f);
            float4 spill = 1 - exp(-s.bloom * halo);
            light += (1 - light) * spill;
            mono += (1 - mono) * spill.x;
        }
        if (s.burnIn > 0) {
            // Each thread owns exactly one pixel. Keep the peak separately
            // from its visible contribution to avoid frame-rate dependent decay.
            float4 old = s.decay > 0 ? float4(history.read(pixel)) * s.decay : 0;
            float4 peak = max(light, old);
            history.write(half4(colored ? peak : peak.xxxx), pixel);
            float4 trail = max(0.f, old * s.burnIn * 0.65f - light);
            light += trail;
            mono += trail.x;
        }
        float gain = 1;
        if (s.scanlines > 0) gain *= 1 - s.scanlines * (0.5f + 0.5f * cospi(float(pixel.y & 3) * 0.5f));
        if (s.flickering > 0) gain *= 1 + 0.15f * s.flickering * randomSigned(s.frame);
        float noise = s.noise > 0 ? 0.12f * s.noise * randomSigned(index + s.frame) : 0;
        // The glass has a color of its own but emits no glow or afterimage.
        color = mix(s.glass.rgb, s.tint.rgb, saturate(mono * gain + noise));
        if (colored) {
            float3 rgb = mix(s.glass.rgb, float3(1), saturate(light.yzw * gain + noise));
            color = mix(color, rgb, s.chroma);
        }
        if (s.vignette > 0) color *= 1 - 0.85f * s.vignette * smoothstep(0.08f, 1.f, dot(q,q) * 0.5f);
    } else if (s.burnIn > 0) {
        history.write(half4(0), pixel);
    }
    dst.write(float4(color, 1), pixel);
}

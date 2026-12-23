#include <metal_stdlib>
using namespace metal;

struct RibbonVertex {
    float4 position [[position]];
    float distance;
    float opacity;
};

// Each instance is a smooth antialiased strip sampled in panel points.
// Uniforms store elapsed seconds, pixels per point, ink and opacity.
vertex RibbonVertex ribbonVertex(uint index [[vertex_id]], uint line [[instance_id]],
                                 constant float4 &params [[buffer(0)]],
                                 constant float4 &dims [[buffer(1)]]) {
    const float t = params.x;
    // Span the window's actual point width so the wave keeps a constant per-point
    // frequency (more cycles on a wider window) instead of stretching each cycle.
    const float W = max(1.0f, dims.x);
    // Work in points vertically too, so lines keep their weight and waves their
    // height in a tall window. The band stays on the ring as the window grows.
    const float H = max(1.0f, dims.y);
    const float top = 103.0f + (H - 300.0f) * 0.5f;
    const float x = float(index / 2) * (W / 512.0f);
    const float f = float(line) / 34.0f;
    const float phase = x * 0.014f + f * 3.6f;
    const float a = phase - 1.65f * t;
    const float b = phase * 1.9f + t;
    const float y = top + 73.0f*f + 33.0f*sin(a) + 12.0f*sin(b);
    const float slope = 0.014f * (33.0f*cos(a) + 22.8f*cos(b));
    const float side = (index & 1) ? 1.0f : -1.0f;
    const float d = side * (0.55f + 1.0f/params.y);
    const float dy = d * sqrt(1.0f + slope*slope);
    RibbonVertex out;
    out.position = float4(x * 2.0f / W - 1.0f, 1.0f - (y+dy) * 2.0f / H, 0, 1);
    out.distance = d;
    out.opacity = params.w * (0.92f - 0.76f*f);
    return out;
}

fragment float4 ribbonFragment(RibbonVertex in [[stage_in]], constant float4 &params [[buffer(0)]]) {
    const float edge = 0.65f / params.y;
    const float coverage = 1.0f - smoothstep(0.55f-edge, 0.55f+edge, abs(in.distance));
    return float4(float3(params.z), coverage * in.opacity);
}

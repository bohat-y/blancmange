#include <metal_stdlib>
using namespace metal;

// A slow cloth drawn in bold lines that follow the folds and swell with the light. The black window prints the lit side in white,
// the white window prints the shade in black. `Engraving` in Panel.swift is the
// same picture for the AppKit fallback.
struct Thread {
    float4 position [[position]];
    float line;    // counts lines down the cloth, whole numbers between two lines
    float width;   // of a line, in points
    float slope;   // how much closer together the folds push the lines
};

// Finer lines look good on the desk but smear to gray in a compressed recording.
constant float pitch = 16.0f, rise = 28.0f, hairline = 1.4f;

// Height, then its slope in x and y.
static float3 cloth(float2 p, float t) {
    // Bend the plane first, so the folds never line up with the frame.
    const float a = p.y * 0.011f + 0.21f * t, b = p.x * 0.009f - 0.17f * t;
    const float2 q = p + 34.0f * float2(sin(a), sin(b));
    const float2 waves[3] = { float2(0.0125f, 0.0075f), float2(-0.0070f, 0.0190f), float2(0.0230f, -0.0105f) };
    const float3 speed = float3(-0.42f, 0.33f, -0.55f), offset = float3(0.0f, 1.9f, 0.7f), size = float3(1.0f, 0.52f, 0.26f);
    float height = 0;
    float2 slope = 0;
    for (int i = 0; i < 3; i++) {
        const float phase = dot(q, waves[i]) + speed[i] * t + offset[i];
        height += size[i] * sin(phase);
        slope += size[i] * cos(phase) * waves[i];
    }
    return float3(height, slope.x + slope.y * 0.306f * cos(b), slope.y + slope.x * 0.374f * cos(a));
}

// The folds are hundreds of points wide, so shade them on a grid and leave only
// the lines to the pixels. Each instance is one row of `dims.z` point cells.
// params: seconds, pixels per point, 1 for the black window, line opacity
vertex Thread clothVertex(uint index [[vertex_id]], uint row [[instance_id]],
                          constant float4 &params [[buffer(0)]],
                          constant float4 &dims [[buffer(1)]]) {
    const bool black = params.z > 0.5f;
    const float2 p = float2(index / 2, row + (index & 1)) * dims.z;
    // The two windows show different moments of the same cloth.
    const float3 c = cloth(p, params.x + (black ? 0.0f : 11.0f));
    const float2 normal = -c.yz * 44.0f / sqrt(1.0f + 1936.0f * dot(c.yz, c.yz));
    // Light falls from the upper left.
    const float lit = 0.5f + (black ? 0.5f : -0.5f) * dot(normal, float2(-0.78f, -0.63f));
    float tone = 0.82f * pow(smoothstep(0.30f, 0.92f, lit), 1.5f);
    // Keep the corner around the window buttons quiet.
    tone *= smoothstep(26.0f, 120.0f, length((p - float2(44, 24)) * float2(0.8f, 1.35f)));
    Thread out;
    out.position = float4(p.x * 2.0f / dims.x - 1.0f, 1.0f - p.y * 2.0f / dims.y, 0, 1);
    out.line = (p.y + rise * c.x) / pitch;
    // End a line early instead of drawing it out into a hairline. The 0.82 above
    // does the same for the gaps.
    out.width = max(0.0f, tone * (pitch + hairline) - hairline);
    out.slope = length(float2(rise * c.y, 1.0f + rise * c.z));
    return out;
}

fragment float4 clothFragment(Thread in [[stage_in]], constant float4 &params [[buffer(0)]]) {
    const float pixel = 1.0f / params.y;
    const float edge = (abs(fract(in.line) - 0.5f) * pitch - 0.5f * in.width) / in.slope;
    // Lines thinner than a pixel fade out instead of breaking up.
    const float ink = saturate(0.5f - edge / pixel) * saturate(in.width / (0.45f * pixel)) * params.w;
    const bool black = params.z > 0.5f;
    return float4(float3(mix(black ? 0.045f : 0.975f, black ? 0.97f : 0.05f, ink)), 1);
}

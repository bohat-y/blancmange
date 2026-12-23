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
    const float x = float(index / 2) * (W / 512.0f);
    const float f = float(line) / 34.0f;
    const float phase = x * 0.014f + f * 3.6f;
    const float a = phase - 1.65f * t;
    const float b = phase * 1.9f + t;
    const float y = 103.0f + 73.0f*f + 33.0f*sin(a) + 12.0f*sin(b);
    const float slope = 0.014f * (33.0f*cos(a) + 22.8f*cos(b));
    const float side = (index & 1) ? 1.0f : -1.0f;
    const float d = side * (0.55f + 1.0f/params.y);
    const float dy = d * sqrt(1.0f + slope*slope);
    RibbonVertex out;
    out.position = float4(x * 2.0f / W - 1.0f, 1.0f - (y+dy) / 150.0f, 0, 1);
    out.distance = d;
    out.opacity = params.w * (0.92f - 0.76f*f);
    return out;
}

fragment float4 ribbonFragment(RibbonVertex in [[stage_in]], constant float4 &params [[buffer(0)]]) {
    const float edge = 0.65f / params.y;
    const float coverage = 1.0f - smoothstep(0.55f-edge, 0.55f+edge, abs(in.distance));
    return float4(float3(params.z), coverage * in.opacity);
}

// --- Burn-away effect: a fractal-noise dissolve that eats the window from the
// bottom up in irregular bites, with a charred contour and fire along the front.

static inline float burnHash(float2 p) {
    p = fract(p * float2(123.34, 345.45));
    p += dot(p, p + 34.345);
    return fract(p.x * p.y);
}
static inline float burnValueNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float a = burnHash(i), b = burnHash(i + float2(1, 0));
    float c = burnHash(i + float2(0, 1)), d = burnHash(i + float2(1, 1));
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}
static inline float burnFbm(float2 p) {
    float v = 0.0, amp = 0.5;
    for (int i = 0; i < 5; i++) { v += amp * burnValueNoise(p); p *= 2.0; amp *= 0.5; }
    return v;
}

struct BurnVertex { float4 position [[position]]; float2 uv; };

vertex BurnVertex burnVertex(uint vid [[vertex_id]]) {
    float2 pos[4] = { float2(-1,-1), float2(1,-1), float2(-1,1), float2(1,1) };
    float2 p = pos[vid];
    BurnVertex out;
    out.position = float4(p, 0, 1);
    out.uv = float2((p.x + 1) * 0.5, (1.0 - p.y) * 0.5);   // 0,0 = top-left (texture space)
    return out;
}

// Burns the ACTUAL window content: `content` holds the rendered wave on paper,
// `chrome` the snapshot of the AppKit controls. p0 = (progress, time, widthPt,
// heightPt); p1 unused; hasChrome gates the chrome composite.
fragment float4 burnFragment(BurnVertex in [[stage_in]],
                             texture2d<float> content [[texture(0)]],
                             texture2d<float> chrome [[texture(1)]],
                             constant float4 &p0 [[buffer(0)]],
                             constant float4 &p1 [[buffer(1)]],
                             constant int &hasChrome [[buffer(2)]]) {
    constexpr sampler smp(address::clamp_to_edge, filter::linear);
    const float progress = p0.x;
    const float t = p0.y;
    const float2 size = float2(max(1.0, p0.z), max(1.0, p0.w));
    const float2 uv = in.uv;

    // The real window content: wave on paper, with the chrome composited over it.
    float3 col = content.sample(smp, uv).rgb;
    if (hasChrome != 0) {
        float4 c = chrome.sample(smp, uv);
        col = mix(col, c.rgb, c.a);
    }

    // Noise in aspect-correct points: ~110pt cells give big, uneven bites.
    const float2 nc = float2(uv.x * size.x, uv.y * size.y) / 110.0;
    const float n = burnFbm(nc);
    const float yb = uv.y;                            // 0 at top, 1 at bottom
    const float front = progress * 1.3;              // sweeps past 1 so the top burns
    // Signed distance (height fractions) from the ragged front; >0 is burned.
    float d = yb - (1.0 - front) + (n - 0.5) * 0.42;

    float alpha = 1.0;
    const float gone = 0.05;
    if (d > gone) {
        alpha = 0.0;                                 // burned away -> desktop shows
    } else {
        // Scorch: the real content darkens approaching the front.
        float scorch = smoothstep(-0.085, -0.02, d);
        col = mix(col, col * 0.35 + float3(0.10, 0.05, 0.02), scorch);
        // Char: a dark band just inside the front.
        float charBand = smoothstep(-0.03, 0.006, d) * (1.0 - smoothstep(0.02, 0.04, d));
        col = mix(col, float3(0.05, 0.03, 0.018), clamp(charBand * 1.1, 0.0, 1.0));
        // Fire: bright along the very edge, flickering, hotter (whiter) at the lip.
        float fire = smoothstep(0.0, 0.02, d) * (1.0 - smoothstep(0.035, gone, d));
        float flick = 0.7 + 0.6 * burnFbm(nc * 2.2 + float2(t * 2.5, t * -3.0));
        float3 hot = mix(float3(1.0, 0.35, 0.05), float3(1.0, 0.92, 0.55), smoothstep(0.02, 0.045, d));
        col = mix(col, hot * flick, clamp(fire, 0.0, 1.0));
        alpha = 1.0 - smoothstep(0.038, gone, d);
    }
    return float4(col, alpha);                        // straight alpha
}

#include <metal_stdlib>
using namespace metal;

// A sheet of paper burning away. One pass at the start works out when the fire
// reaches every point. After that a frame only compares that map with the clock,
// so the edge, char, embers, flames, sparks and ash all agree on where the fire is.

struct Burn {
    float4 paper;   // width, height, left margin, top margin (points)
    float4 view;    // width, height (points), pixels per point, feature scale
    float4 clock;   // seconds, front (points), front speed (points per second), corner radius
};

static float2 burnGradient(int2 i) {
    uint2 q = uint2(i) * uint2(1597334673u, 3812015801u);
    uint n = (q.x ^ q.y) * 1597334673u;
    float a = float(n) * (6.2831853f / 4294967296.0f);
    return float2(cos(a), sin(a));
}

// Gradient noise, about -0.7 to 0.7. Unlike value noise it has no visible grid.
static float noise(float2 p) {
    const float2 f = fract(p);
    const int2 i = int2(floor(p));
    const float2 u = f*f*f*(f*(f*6.0f - 15.0f) + 10.0f);
    const float a = dot(burnGradient(i), f);
    const float b = dot(burnGradient(i + int2(1,0)), f - float2(1,0));
    const float c = dot(burnGradient(i + int2(0,1)), f - float2(0,1));
    const float d = dot(burnGradient(i + int2(1,1)), f - float2(1,1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float fbm(float2 p, int octaves) {
    float sum = 0, amp = 1;
    for (int i = 0; i < octaves; ++i) {
        sum += amp * noise(p);
        p = float2(1.6f*p.x + 1.2f*p.y, -1.2f*p.x + 1.6f*p.y) + 7.3f;
        amp *= 0.5f;
    }
    return sum;
}

static float hash(uint n) {
    n = (n ^ 61u) ^ (n >> 16); n *= 9u; n ^= n >> 4; n *= 668265261u; n ^= n >> 15;
    return float(n) * (1.0f / 4294967296.0f);
}

struct BurnVertex { float4 position [[position]]; float2 uv; };

vertex BurnVertex burnVertex(uint vid [[vertex_id]]) {
    const float2 p = float2(vid & 1, vid >> 1) * 2.0f - 1.0f;
    BurnVertex out;
    out.position = float4(p, 0, 1);
    out.uv = float2(p.x * 0.5f + 0.5f, 0.5f - p.y * 0.5f);   // 0,0 = top-left
    return out;
}

// When the fire arrives, as a distance in points. It starts below the bottom
// edge, off center, and climbs faster than it spreads. Slow bends carry small
// bites, so parts run ahead and leave tongues and islands of paper behind.
fragment float burnArrival(BurnVertex in [[stage_in]], constant Burn &burn [[buffer(0)]]) {
    const float2 size = burn.paper.xy, p = in.uv * size;
    const float s = burn.view.w;
    const float2 from = p - float2(0.34f * size.x, 1.10f * size.y);
    const float base = length(float2(from.x * 0.55f, from.y));
    const float2 bend = float2(noise(p / (95*s)), noise(p / (95*s) + 31.7f)) * 46*s;
    const float2 q = p + bend;
    return base + fbm(q / (125*s), 2) * 74*s + fbm(q / (38*s) + 11.0f, 2) * 21*s;
}

constexpr sampler clampLinear(address::clamp_to_edge, filter::linear);

static float arrival(texture2d<float> map, float2 p, float2 size) {
    return map.sample(clampLinear, p / size, level(0)).r;
}

static float roundedBox(float2 p, float2 size, float radius) {
    const float2 q = abs(p - size * 0.5f) - size * 0.5f + radius;
    return length(max(q, 0.0f)) + min(max(q.x, q.y), 0.0f) - radius;
}

static float flicker(float t) {
    return 0.82f + 0.18f * noise(float2(t * 7.0f, 3.1f)) + 0.12f * noise(float2(t * 17.0f, 9.2f));
}

// Where one pixel stands relative to the fire.
struct Edge {
    float past;    // map distance past the front: negative is still paper
    float d;       // the same in points, with the ragged fibers of the edge
    float2 away;   // the way the fire is moving
    bool scorched; // close enough to the fire to change
    bool lit;      // a flame could stand here
    bool gone;     // everything in reach burned long ago
};

static Edge edgeAt(float2 p, texture2d<float> map, texture2d<float> reach, constant Burn &burn) {
    const float2 size = burn.paper.xy;
    const float s = burn.view.w, front = burn.clock.y;
    // The earliest and latest arrival in the stretch of paper that can touch
    // this pixel. Most pixels are far from the fire, and this lets them stop early.
    const uint2 cells = uint2(reach.get_width(), reach.get_height());
    const float2 span = reach.read(min(uint2(saturate(p / size) * float2(cells)), cells - 1)).rg;
    Edge out;
    out.gone = front > span.y + 50*s;
    out.lit = front > span.x && !out.gone;
    out.scorched = front > span.x - 90*s;
    out.past = front - arrival(map, p, size);
    out.away = 0;
    out.d = -1e3f;
    if (out.gone || !out.scorched) { return out; }
    const float2 e = float2(1.5f * max(1.0f, size.x / float(map.get_width())), 0);
    const float2 slope = float2(arrival(map, p + e.xy, size) - arrival(map, p - e.xy, size),
                                arrival(map, p + e.yx, size) - arrival(map, p - e.yx, size)) / (2 * e.x);
    const float steep = length(slope);
    out.away = slope / max(steep, 1e-3f);
    out.d = out.past / clamp(steep, 0.45f, 2.5f) + noise(p / (5.5f*s)) * 3.0f*s + noise(p / (2.1f*s)) * 1.4f*s;
    return out;
}

fragment float4 burnFragment(BurnVertex in [[stage_in]],
                             texture2d<float> content [[texture(0)]],
                             texture2d<float> chrome [[texture(1)]],
                             texture2d<float> map [[texture(2)]],
                             texture2d<float> reach [[texture(3)]],
                             texture2d<float> flames [[texture(4)]],
                             constant Burn &burn [[buffer(0)]]) {
    const float2 size = burn.paper.xy;
    const float2 p = in.uv * burn.view.xy - burn.paper.zw;
    const float s = burn.view.w, scale = burn.view.z;
    const float t = burn.clock.x, front = burn.clock.y;
    const Edge edge = edgeAt(p, map, reach, burn);
    if (edge.gone) { return 0; }
    const float d = edge.d;
    const float2 away = edge.away;

    const float box = roundedBox(p, size, burn.clock.w);
    const float inside = saturate(0.5f - box * scale);
    const float breath = flicker(t);

    float3 rgb = 0;
    float alpha = 0;

    // Paper.
    const float whole = inside * (1.0f - smoothstep(-0.6f / scale, 0.6f / scale, d));
    if (whole > 0) {
        // The last few points shrink and lift as they dry out.
        const float curl = pow(saturate(1.0f + d / (20*s)), 2.0f);
        const float2 uv = (p + away * curl * 7.0f*s) / size;
        float3 paper = content.sample(clampLinear, uv).rgb;
        const float4 ink = chrome.sample(clampLinear, uv);
        paper = paper * (1.0f - ink.a) + ink.rgb;   // AppKit premultiplies
        if (!edge.scorched && whole == 1) { return float4(paper, 1); }
        const float white = dot(paper, float3(0.3f, 0.6f, 0.1f));

        // Heat browns it in patches well ahead of the edge, then chars it.
        // `d` runs short where the map is steep. Take the longer reading here, or
        // those places brown as thin veins.
        const float ahead = min(d, edge.past * 0.9f);
        const float patch = ahead + noise(p / (19*s)) * 13*s;
        paper = mix(paper, paper * float3(0.86f, 0.66f, 0.38f), smoothstep(-46*s, -20*s, patch));
        paper = mix(paper, paper * float3(0.42f, 0.24f, 0.12f) + float3(0.045f, 0.022f, 0.008f),
                    smoothstep(-27*s, -11*s, patch));
        const float crackle = abs(noise(p / (3.6f*s))) + 0.5f * abs(noise(p / (1.7f*s)));
        const float3 black = float3(0.021f, 0.017f, 0.015f) + 0.055f * smoothstep(0.25f, 0.6f, crackle);
        paper = mix(paper, black, smoothstep(-17*s, -7*s, d + noise(p / (9*s)) * 9*s));

        // The lifted lip catches the fire's light on one side and shades the other.
        const float lit = dot(away, normalize(float2(-0.35f, -0.94f)));
        paper *= 1.0f - 0.45f * curl * saturate(lit);
        const float glow = exp(min(0.0f, ahead) / (26*s)) * breath * smoothstep(0.0f, 0.18f, t);
        paper += float3(1.0f, 0.40f, 0.10f) * glow * (0.055f + 0.20f * white);

        // Embers: a hot line broken into beads, with sparks still alive in the char.
        const float beads = smoothstep(-0.22f, 0.34f, noise(float2(p.x, p.y) / (8.5f*s) + float2(0, t * 0.9f))
                                       + 0.4f * noise(p / (3.0f*s) - t * 1.3f));
        const float line = exp(-pow((d + 0.8f*s) / (1.7f*s), 2.0f)) * (0.25f + 1.05f * beads);
        const float specks = smoothstep(0.34f, 0.52f, noise(p / (2.6f*s) + t * 0.5f))
                           * smoothstep(-11*s, -2*s, d) * beads * 0.75f;
        const float heat = (line + specks) * breath;
        paper += float3(1.25f, 0.36f, 0.05f) * heat + float3(0.35f, 0.50f, 0.22f) * heat * heat;

        rgb = paper * whole;
        alpha = whole;
    }

    // Ash: brittle black lace that hangs on for a moment behind the edge.
    if (inside > 0 && d > -1.0f && d < 17*s) {
        const float age = saturate(d / (17*s));
        const float lace = fbm(p / (4.5f*s) + 3.0f, 3) * 0.75f + 0.5f;
        const float keep = smoothstep(age * 0.75f + 0.18f, age * 0.75f + 0.32f, lace) * (1.0f - age * age);
        const float ember = smoothstep(0.12f, 0.45f, noise(p / (3.2f*s) + t * 0.8f)) * pow(1.0f - age, 3.0f) * breath;
        const float a = keep * inside * (1.0f - alpha) * 0.85f;
        const float3 ash = mix(float3(0.030f, 0.026f, 0.024f), float3(0.17f, 0.16f, 0.155f), age * saturate(lace));
        rgb += (ash + float3(1.1f, 0.30f, 0.04f) * ember) * a;
        alpha += a;
    }

    // The system shadow cannot follow holes, so the paper brings its own.
    if (alpha < 1) {
        const float2 under = p - float2(0, 9);
        float solid = 0;
        for (int i = 0; i < 4; ++i) {
            const float2 q = under + float2(i & 1 ? 11 : -11, i & 2 ? 9 : -9);
            solid += 0.25f * (front - arrival(map, clamp(q, float2(0), size), size));
        }
        const float shade = (1.0f - smoothstep(-16.0f, 24.0f, roundedBox(under, size, 24)))
                          * (1.0f - smoothstep(-20.0f*s, 8.0f*s, solid)) * 0.42f;
        alpha += (1.0f - alpha) * shade;
    }
    if (edge.lit) {
        const float4 fire = flames.sample(clampLinear, in.uv);
        rgb = rgb * (1.0f - fire.a) + fire.rgb;
        alpha += (1.0f - alpha) * fire.a;
    }
    return float4(min(rgb, 1.0f), alpha);   // premultiplied, light may exceed alpha
}

// Flames and smoke alone, premultiplied. They are soft and grow with the window,
// so they have their own pass with fewer pixels than the paper needs.
fragment float4 burnFlames(BurnVertex in [[stage_in]],
                           texture2d<float> map [[texture(2)]],
                           texture2d<float> reach [[texture(3)]],
                           constant Burn &burn [[buffer(0)]]) {
    const float2 size = burn.paper.xy;
    const float2 p = in.uv * burn.view.xy - burn.paper.zw;
    const float s = burn.view.w, t = burn.clock.x, front = burn.clock.y;
    const Edge edge = edgeAt(p, map, reach, burn);
    if (!edge.lit) { return 0; }

    // Walk down to the fire feeding this pixel. Gas leaves the paper right
    // at the edge, so tongues stand on the real, ragged front. Some stretches
    // flare up while others only smolder, and that keeps wandering along the edge.
    const float2 rise = float2(p.x / (34*s), p.y / (60*s) + t * 3.6f);
    const float sway = noise(rise) * 24*s + noise(rise * 2.3f + 5.0f) * 7*s;
    const float tall = 140.0f * s;
    // Look at the pixel itself, then at rows fixed to the paper. Rows that moved
    // with the pixel would catch and miss steep edges in turn, which draws barbs.
    const int steps = 16;
    const float row = tall / float(steps), base = floor(max(p.y, 0.0f) / row);
    float fuel = 0, haze = 0, before = -1, last = 0, flame = 0, wisps = 0;
    for (int i = 0; i <= steps; ++i) {
        const float u = i == 0 ? max(0.0f, -p.y / tall) : ((base + float(i)) * row - p.y) / tall;
        const float2 q = p + float2(sway * u, u * tall);
        if (u >= 1.0f || q.y > size.y) { break; }
        const float past = front - arrival(map, clamp(q, float2(0), size), size);
        if (past > 0 && before <= 0) {
            // The edge lies between the two rows.
            const float root = i == 0 ? u : mix(last, u, before / (before - past));
            const float x = p.x + sway * root;
            const float flare = smoothstep(-0.36f, 0.40f, noise(float2(x / (64*s) + t * 0.35f, t * 0.9f))
                                           + 0.45f * noise(float2(x / (23*s), t * 2.1f)));
            const float height = 0.14f + 0.86f * flare;
            // Paper that burned a while ago feeds nothing, nor does empty air beside it.
            const float fresh = (i == 0 ? 1.0f - smoothstep(0.0f, 12*s, past) : 1.0f)
                              * (1.0f - smoothstep(0.0f, 7*s, max(-x, x - size.x)));
            flame = fresh * (0.45f + 0.55f * flare) * saturate(1.0f - root / height);
            wisps = fresh * flare * smoothstep(0.1f, 0.7f, root) * (1.0f - smoothstep(0.7f, 1.0f, root));
        }
        // A burnt sliver thinner than a row would flicker. Let depth bring it in.
        const float depth = smoothstep(0.0f, 7*s, past);
        fuel = max(fuel, flame * depth);
        haze = max(haze, wisps * depth);
        before = past;
        last = u;
    }
    float4 out = 0;
    if (fuel > 0) {
        // Hot gas stretches as it climbs, which draws the noise out into tongues.
        const float lick = fbm(float2((p.x + sway * 0.7f) / (15*s), p.y / (48*s) + t * 4.9f), 3);
        const float fine = noise(float2((p.x + sway) / (6*s), p.y / (22*s) + t * 7.5f));
        const float body = fuel * 1.50f - 0.33f + lick * (1.10f - 0.55f * fuel) + fine * 0.13f;
        // The root of a flame is clear, so the char and embers show through.
        const float hot = saturate(body) * flicker(t) * mix(0.32f, 1.0f, smoothstep(-2*s, 12*s, -edge.d));
        const float3 fire = mix(mix(float3(1.0f, 0.27f, 0.03f), float3(1.0f, 0.60f, 0.12f), smoothstep(0.10f, 0.50f, hot)),
                                float3(1.0f, 0.90f, 0.56f), smoothstep(0.48f, 0.98f, hot));
        const float cover = smoothstep(0.0f, 0.46f, hot);
        out = float4(fire, 0.88f) * cover;
    }

    // Thin smoke above the flames.
    if (haze > 0) {
        const float wisp = smoothstep(-0.10f, 0.55f, fbm(float2((p.x + sway * 2) / (44*s), p.y / (70*s) + t * 1.7f), 3));
        const float smoke = haze * wisp * 0.15f;
        out = out * (1.0f - smoke) + float4(0.30f, 0.28f, 0.27f, 1) * smoke;
    }
    return out;
}

// Sparks and flakes. Each belongs to one spot of paper and leaves it the moment
// the fire gets there, so they stream off the edge wherever it is.
struct Mote { float4 position [[position]]; float2 corner; float heat; float fade; float flake; float turn; };

vertex Mote moteVertex(uint vid [[vertex_id]], uint id [[instance_id]],
                       texture2d<float> map [[texture(2)]], constant Burn &burn [[buffer(0)]]) {
    const float s = burn.view.w, t = burn.clock.x;
    const uint n = id * 11u + 17u;
    const float2 home = float2(hash(n), hash(n + 1)) * burn.paper.xy;
    const bool flake = id % 9 == 0;
    const float age = (burn.clock.y - arrival(map, home, burn.paper.xy)) / burn.clock.z - 0.08f * hash(n + 2);
    const float life = (flake ? 0.8f : 0.35f) + 0.75f * hash(n + 3) * hash(n + 4);
    Mote out;
    out.position = float4(2, 2, 0, 1);
    out.corner = 0; out.heat = 0; out.fade = 0; out.flake = 0; out.turn = 0;
    if (age <= 0 || age >= life) { return out; }
    const float k = age / life, lift = (flake ? 55.0f : 95.0f) + 170.0f * hash(n + 5) * hash(n + 6);
    const float phase = 6.28f * hash(n + 7);
    const float2 drift = float2((hash(n + 8) - 0.45f) * 90*age + sin(age * 8.0f + phase) * 9*k + sin(age * 19.0f + phase * 3) * 3*k,
                                -lift * age - 60*age*age) * s;
    const float radius = (flake ? 1.2f + 2.3f * hash(n + 9) * hash(n + 9) : 0.65f + 1.0f * hash(n + 9)) * s * (1.0f - 0.45f * k);
    const float reach = flake ? 1.3f : 3.2f;
    const float2 corner = (float2(vid & 1, vid >> 1) * 2.0f - 1.0f) * reach;
    const float2 at = (home + drift + corner * radius + burn.paper.zw) / burn.view.xy;
    out.position = float4(at.x * 2.0f - 1.0f, 1.0f - at.y * 2.0f, 0, 1);
    out.corner = corner;
    out.heat = (1.0f - k) * (0.7f + 0.3f * sin(t * 31.0f + phase));
    out.fade = smoothstep(0.0f, 0.06f, age) * (1.0f - smoothstep(0.6f, 1.0f, k));
    out.flake = flake ? 1 : 0;
    out.turn = phase + age * (hash(n + 10) - 0.5f) * 14.0f;
    return out;
}

fragment float4 moteFragment(Mote in [[stage_in]]) {
    if (in.flake > 0.5f) {
        const float c = cos(in.turn), n = sin(in.turn);
        const float2 q = float2(c*in.corner.x + n*in.corner.y, (c*in.corner.y - n*in.corner.x) * (1.9f + 1.0f*sin(in.turn * 1.7f)));
        const float edge = length(q) + 0.35f * noise(q * 2.3f + in.turn * 0.05f);
        const float a = (1.0f - smoothstep(0.75f, 0.95f, edge)) * in.fade * 0.9f;
        const float rim = smoothstep(0.45f, 0.85f, edge) * in.heat * in.heat;
        return float4((float3(0.05f, 0.045f, 0.042f) + float3(1.0f, 0.28f, 0.04f) * rim) * a, a);
    }
    const float r = length(in.corner);
    const float core = exp(-r*r * 1.9f), halo = exp(-r * 1.7f) * 0.22f * smoothstep(3.2f, 2.0f, r);
    const float3 tint = float3(1.0f, 0.22f + 0.62f * in.heat, 0.03f + 0.42f * in.heat * in.heat);
    const float light = (core + halo) * in.fade * (0.35f + 0.65f * in.heat);
    return float4(min(tint * light * 1.25f, 1.0f), light * 0.55f);
}

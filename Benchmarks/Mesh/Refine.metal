#include <metal_stdlib>
using namespace metal;

// Same separable displacement interpolation as WarpGrid.swift. Each
// thread owns one segment. Neighboring segments share no output writes.
inline float4 slope(float4 a, float4 b, uint axis) {
    float4 delta = b - a;
    return float4(0, 0, delta.zw - delta.xy) / max(0.0001f, delta[axis]);
}

template<typename Destination>
inline void expand(float4 previous, float4 a, float4 b, float4 next,
                   uint axis, uint segment, Destination dest, uint stride) {
    float4 delta = b - a;
    float4 shift = float4(0, 0, delta.zw - delta.xy);
    float4 left = slope(previous, b, axis) * delta[axis] - shift;
    float4 right = slope(a, next, axis) * delta[axis] - shift;
    dest[0] = a;
    for (uint j = 1; j < 4; ++j) {
        float t = float(j) * 0.25f;
        dest[j * stride] = a + delta * t + (left * (1-t) - right * t) * (t * (1-t));
    }
    if (segment == 3) dest[4 * stride] = b;
}

kernel void refineMesh(constant float4 *input [[buffer(0)]],
                       device float4 *output [[buffer(1)]],
                       uint lane [[thread_index_in_threadgroup]]) {
    threadgroup float4 rows[5 * 17];
    uint line = lane / 4, i = lane % 4;
    uint before = i == 0 ? 0 : i - 1;
    uint after = min(i + 2, 4u);
    if (line < 5) {
        constant float4 *row = input + 5 * line;
        expand(row[before], row[i], row[i+1], row[after], 0, i,
               rows + line * 17 + 4 * i, 1);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (line < 17) {
        threadgroup float4 *column = rows + line;
        expand(column[before*17], column[i*17], column[(i+1)*17], column[after*17], 1, i,
               output + line + i * 4 * 17, 17);
    }
}

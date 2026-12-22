// SPDX-License-Identifier: AGPL-3.0-only
// Motion-compensated frame interpolation (MetalMotionInterpolator).
//
// 1. mc_reduce: luma pyramid (1/2 .. 1/16) of both real frames.
// 2. mc_search: per level, bilateral block matching for the frame half-way between them: a block
//    centred at p in the mid frame takes the vector v (previous -> current) that minimises
//    |prev(p - v/2) - cur(p + v/2)|, so every mid pixel gets a vector (no holes). Coarsest level:
//    exhaustive search; finer levels: candidates from the coarser field, the last pair's field
//    (motion continuity) and zero, then a local integer and half-pixel refinement.
// 3. mc_median: 3x3 vector median, removes isolated outliers.
// 4. mc_compose: per 2x2 luma quad, picks the best of: the smoothly interpolated vector, the 3x3
//    neighbouring block vectors (object edges get the right side's motion) and zero (static HUD,
//    text and crosshairs stay sharp), then averages both motion-compensated samples. Where no
//    vector matches (occlusion or a non-rigid change) it leans to the frame whose own neighbours
//    agree, instead of a cross-fade that would draw a double edge.
#include <metal_stdlib>
using namespace metal;

constexpr sampler mcLinear(coord::pixel, filter::linear, address::clamp_to_edge);

kernel void mc_reduce(texture2d<float, access::sample> src [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    // Separable [1 3 3 1]/8 low-pass (four bilinear taps at ±0.75 around the shared corner):
    // a 2x2 mean lets fine periodic detail alias into the coarse levels, where the exhaustive
    // search then locks onto a false, period-shifted vector.
    float2 c = float2(gid) * 2.0 + 1.0;
    float v = 0.25 * (src.sample(mcLinear, c + float2(-0.75, -0.75)).r + src.sample(mcLinear, c + float2(0.75, -0.75)).r
                      + src.sample(mcLinear, c + float2(-0.75, 0.75)).r + src.sample(mcLinear, c + float2(0.75, 0.75)).r);
    dst.write(float4(v, 0, 0, 0), gid);
}

struct MCSearchParams {
    uint2 fieldSize;       // blocks at this level
    uint2 coarseSize;      // blocks of the coarser field (0,0 at the coarsest level)
    uint2 temporalSize;    // blocks of the last pair's final field (0,0 when there is none)
    float temporalScale;   // temporal vector -> this level's pixels
    float temporalMap;     // this level's block index -> temporal block index
    float block;           // block size, level pixels
    float lambda;          // cost per level pixel of distance from the predicted vector
    int exhaustive;        // radius of a full search around the best candidate, 0 for none
    int refine;            // integer refinement passes
    int subpixel;          // 1: half-pixel refinement after the integer one
};

static float mcBlockCost(texture2d<float, access::sample> a, texture2d<float, access::sample> b,
                         float2 origin, float2 v, int block) {
    float2 h = v * 0.5;
    float s = 0;
    for (int y = -1; y <= block; y++) {
        for (int x = -1; x <= block; x++) {
            float2 p = origin + float2(x, y) + 0.5;
            s += fabs(a.sample(mcLinear, p - h).r - b.sample(mcLinear, p + h).r);
        }
    }
    return s / float((block + 2) * (block + 2));
}

struct MCBest {
    float2 v;
    float cost;
};

static void mcConsider(thread MCBest& best, texture2d<float, access::sample> a, texture2d<float, access::sample> b,
                       float2 origin, float2 v, int block, float2 pred, float lambda) {
    float cost = mcBlockCost(a, b, origin, v, block) + lambda * (fabs(v.x - pred.x) + fabs(v.y - pred.y));
    if (cost < best.cost) { best.cost = cost; best.v = v; }
}

kernel void mc_search(texture2d<float, access::sample> a [[texture(0)]],
                      texture2d<float, access::sample> b [[texture(1)]],
                      texture2d<float, access::read> coarse [[texture(2)]],
                      texture2d<float, access::read> temporal [[texture(3)]],
                      texture2d<float, access::write> field [[texture(4)]],
                      constant MCSearchParams& p [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.fieldSize.x || gid.y >= p.fieldSize.y) return;
    int block = int(p.block);
    float2 origin = float2(gid) * p.block;
    float2 pred = float2(0);
    bool hasCoarse = p.coarseSize.x > 0;
    if (hasCoarse) {
        uint2 c = min(gid / 2, p.coarseSize - 1);
        pred = coarse.read(c).xy * 2.0;
    }
    MCBest best = { float2(0), 1e9 };
#define consider(V) mcConsider(best, a, b, origin, (V), block, pred, p.lambda)
    consider(float2(0));
    if (p.temporalSize.x > 0) {
        uint2 t = min(uint2(float2(gid) * p.temporalMap), p.temporalSize - 1);
        consider(temporal.read(t).xy * p.temporalScale);
    }
    if (hasCoarse) {
        int2 c = int2(gid / 2);
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                int2 q = clamp(c + int2(dx, dy), int2(0), int2(p.coarseSize) - 1);
                consider(coarse.read(uint2(q)).xy * 2.0);
            }
        }
    }
    if (p.exhaustive > 0) {
        float2 centre = best.v;
        for (int dy = -p.exhaustive; dy <= p.exhaustive; dy++) {
            for (int dx = -p.exhaustive; dx <= p.exhaustive; dx++) {
                consider(centre + float2(dx, dy));
            }
        }
    }
    for (int i = 0; i < p.refine; i++) {
        float2 centre = best.v;
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                if (dx != 0 || dy != 0) consider(centre + float2(dx, dy));
            }
        }
        if (all(best.v == centre)) break;
    }
    if (p.subpixel > 0) {
        float2 centre = best.v;
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                if (dx != 0 || dy != 0) consider(centre + float2(dx, dy) * 0.5);
            }
        }
    }
#undef consider
    field.write(float4(best.v, best.cost, 0), gid);
}

// Coarsest level: one threadgroup (16x16) per block, one thread per candidate. Threads 0..224
// cover the ±7 window around zero, the rest a ±2 window around the last pair's vector.
[[max_total_threads_per_threadgroup(256)]]
kernel void mc_search_coarse(texture2d<float, access::sample> a [[texture(0)]],
                             texture2d<float, access::sample> b [[texture(1)]],
                             texture2d<float, access::read> temporal [[texture(3)]],
                             texture2d<float, access::write> field [[texture(4)]],
                             constant MCSearchParams& p [[buffer(0)]],
                             uint2 blockId [[threadgroup_position_in_grid]],
                             uint index [[thread_index_in_threadgroup]]) {
    threadgroup float costs[256];
    threadgroup float2 vectors[256];
    int block = int(p.block);
    float2 origin = float2(blockId) * p.block;
    float2 tv = float2(0);
    if (p.temporalSize.x > 0) {
        uint2 t = min(uint2(float2(blockId) * p.temporalMap), p.temporalSize - 1);
        tv = round(temporal.read(t).xy * p.temporalScale);
    }
    float2 v;
    if (index < 225) {
        v = float2(int(index % 15) - 7, int(index / 15) - 7);
    } else if (index < 250) {
        uint k = index - 225;
        v = tv + float2(int(k % 5) - 2, int(k / 5) - 2);
    } else {
        v = float2(0);
    }
    bool valid = all(blockId < p.fieldSize);
    // Slight preference for small vectors keeps flat areas still.
    float cost = valid ? mcBlockCost(a, b, origin, v, block) + p.lambda * 0.25 * (fabs(v.x) + fabs(v.y)) : 1e9;
    costs[index] = cost;
    vectors[index] = v;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 128; stride > 0; stride >>= 1) {
        if (index < stride && costs[index + stride] < costs[index]) {
            costs[index] = costs[index + stride];
            vectors[index] = vectors[index + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (index == 0 && valid) field.write(float4(vectors[0], costs[0], 0), blockId);
}

static float mcMedian9(thread float* v) {
    for (int i = 0; i < 5; i++) {
        for (int j = i + 1; j < 9; j++) {
            if (v[j] < v[i]) { float t = v[i]; v[i] = v[j]; v[j] = t; }
        }
    }
    return v[4];
}

kernel void mc_median(texture2d<float, access::read> src [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      uint2 gid [[thread_position_in_grid]]) {
    uint w = src.get_width(), h = src.get_height();
    if (gid.x >= w || gid.y >= h) return;
    float xs[9], ys[9];
    int n = 0;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int2 q = clamp(int2(gid) + int2(dx, dy), int2(0), int2(w, h) - 1);
            float2 v = src.read(uint2(q)).xy;
            xs[n] = v.x; ys[n] = v.y; n++;
        }
    }
    float cost = src.read(gid).z;
    dst.write(float4(mcMedian9(xs), mcMedian9(ys), cost, 0), gid);
}

struct MCComposeParams {
    uint2 fieldSize;
    float fieldBlock;     // luma pixels per field block
    float fieldScale;     // field vector -> luma pixels
    float occlusion;      // mean abs luma error above which a quad is treated as occluded
    float distancePenalty; // cost per luma pixel of distance from the smooth field
    int cross;             // 1: only the 4 edge neighbours and the own block (5 instead of 9)
};

// Matching error of a 2x2 luma quad (one half-resolution pixel `c`) along v (full-res pixels),
// over the 3x3 half-resolution neighbourhood: 6x6 luma pixels of support at a quarter of the cost.
static float mcQuadCost(texture2d<float, access::sample> a, texture2d<float, access::sample> b, float2 c, float2 v) {
    float2 h = v * 0.25;
    float s = 0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float2 p = c + float2(x, y);
            s += fabs(a.sample(mcLinear, p - h).r - b.sample(mcLinear, p + h).r);
        }
    }
    return s / 9.0;
}

kernel void mc_compose(texture2d<float, access::sample> aY [[texture(0)]],
                       texture2d<float, access::sample> bY [[texture(1)]],
                       texture2d<float, access::sample> aH [[texture(7)]],
                       texture2d<float, access::sample> bH [[texture(8)]],
                       texture2d<float, access::sample> aC [[texture(2)]],
                       texture2d<float, access::sample> bC [[texture(3)]],
                       texture2d<float, access::read> field [[texture(4)]],
                       texture2d<float, access::write> oY [[texture(5)]],
                       texture2d<float, access::write> oC [[texture(6)]],
                       constant MCComposeParams& p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= oC.get_width() || gid.y >= oC.get_height()) return;
    // Centre of this chroma sample's 2x2 luma quad (a corner shared by four luma pixels).
    float2 q = float2(gid) * 2.0 + 1.0;
    float2 f = q / p.fieldBlock - 0.5;
    int2 maxCell = int2(p.fieldSize) - 1;
    int2 c0 = clamp(int2(floor(f)), int2(0), maxCell);
    int2 c1 = clamp(c0 + 1, int2(0), maxCell);
    float2 t = clamp(f - floor(f), 0.0, 1.0);
    float2 v00 = field.read(uint2(c0)).xy, v10 = field.read(uint2(c1.x, c0.y)).xy;
    float2 v01 = field.read(uint2(c0.x, c1.y)).xy, v11 = field.read(uint2(c1)).xy;
    float2 smooth = mix(mix(v00, v10, t.x), mix(v01, v11, t.x), t.y) * p.fieldScale;

    float2 hc = float2(gid) + 0.5;  // the quad as one half-resolution pixel
    // A candidate must beat the smooth field by more than its distance from it: on flat areas
    // every vector matches, and a free choice there erases thin moving lines (the zero vector
    // "matches" the empty background where a grid line should pass through).
    float2 best = smooth;
    float bestCost = mcQuadCost(aH, bH, hc, smooth);
    int2 own = clamp(int2(floor(q / p.fieldBlock)), int2(0), maxCell);
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            if (p.cross != 0 && dx != 0 && dy != 0) continue;
            int2 cell = clamp(own + int2(dx, dy), int2(0), maxCell);
            float2 v = field.read(uint2(cell)).xy * p.fieldScale;
            float cost = mcQuadCost(aH, bH, hc, v) + p.distancePenalty * (fabs(v.x - smooth.x) + fabs(v.y - smooth.y));
            if (cost < bestCost) { bestCost = cost; best = v; }
        }
    }
    float zeroCost = mcQuadCost(aH, bH, hc, float2(0)) + p.distancePenalty * (fabs(smooth.x) + fabs(smooth.y));
    if (zeroCost < bestCost) { bestCost = zeroCost; best = float2(0); }

    float2 h = best * 0.5;
    // Occlusion: one frame shows something the other does not. Each side is checked against
    // the other frame along the neighbour-average motion; the side that agrees with its
    // surroundings is the uncovered background and gets the weight.
    float wA = 0.5;
    if (bestCost > p.occlusion) {
        float2 hs = smooth * 0.5;
        float ea = 0, eb = 0;
        for (int y = 0; y < 2; y++) {
            for (int x = 0; x < 2; x++) {
                float2 pp = q + float2(x, y) - 0.5;
                float sa = aY.sample(mcLinear, pp - h).r, sb = bY.sample(mcLinear, pp + h).r;
                ea += fabs(sa - bY.sample(mcLinear, pp + hs).r);
                eb += fabs(sb - aY.sample(mcLinear, pp - hs).r);
            }
        }
        float total = ea + eb + 1e-4;
        wA = clamp(eb / total, 0.15, 0.85);
    }
    // Content entering or leaving the frame exists on one side only: take that side.
    float2 size = float2(aY.get_width(), aY.get_height());
    bool aOut = any(q - h < float2(0)) || any(q - h > size);
    bool bOut = any(q + h < float2(0)) || any(q + h > size);
    if (aOut && !bOut) wA = 0;
    else if (bOut && !aOut) wA = 1;
    for (int y = 0; y < 2; y++) {
        for (int x = 0; x < 2; x++) {
            float2 pp = q + float2(x, y) - 0.5;
            float v = mix(bY.sample(mcLinear, pp + h).r, aY.sample(mcLinear, pp - h).r, wA);
            oY.write(float4(v, 0, 0, 0), uint2(gid) * 2 + uint2(x, y));
        }
    }
    float2 cc = float2(gid) + 0.5;
    float2 ch = best * 0.25;  // chroma is half resolution
    float2 uv = mix(bC.sample(mcLinear, cc + ch).rg, aC.sample(mcLinear, cc - ch).rg, wA);
    oC.write(float4(uv, 0, 0), gid);
}

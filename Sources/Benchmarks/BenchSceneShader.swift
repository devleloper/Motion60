// SPDX-License-Identifier: AGPL-3.0-only
// Procedural benchmark scenes. Compiled only in benchmark mode, so normal app start-up does not pay for it.
// Every scene is an analytic function of time: the frame at any t (including the exact midpoint of
// two source frames) can be rendered, which gives a ground truth for generated frames.
enum BenchSceneShader {
    static let source = #"""
        #include <metal_stdlib>
        using namespace metal;

        struct SceneParams {
            uint scene;
            float t;
            float2 size;
        };

        static float hash21(float2 p) {
            p = fract(p * float2(123.34, 456.21));
            p += dot(p, p + 45.32);
            return fract(p.x * p.y);
        }

        static float vnoise(float2 p) {
            float2 i = floor(p), f = fract(p);
            float a = hash21(i), b = hash21(i + float2(1, 0)), c = hash21(i + float2(0, 1)), d = hash21(i + float2(1, 1));
            float2 u = f * f * (3 - 2 * f);
            return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
        }

        static float fbm(float2 p) {
            float v = 0, a = 0.5;
            for (int k = 0; k < 5; k++) { v += a * vnoise(p); p = p * 2.03 + 17.0; a *= 0.5; }
            return v;
        }

        // Seven-segment digit coverage in a 1 x 2 box (uv in 0...1 x 0...2).
        static float digit(float2 uv, int d) {
            const int masks[10] = {0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07, 0x7F, 0x6F};
            if (uv.x < 0 || uv.x > 1 || uv.y < 0 || uv.y > 2) return 0;
            int m = masks[clamp(d, 0, 9)];
            const float w = 0.16;
            float c = 0;
            // a (top), b, c, d (bottom), e, f, g (middle); y grows downwards.
            if ((m & 0x01) && abs(uv.y - 0.08) < w * 0.5 && uv.x > 0.12 && uv.x < 0.88) c = 1;
            if ((m & 0x02) && abs(uv.x - 0.92) < w * 0.5 && uv.y > 0.12 && uv.y < 0.95) c = 1;
            if ((m & 0x04) && abs(uv.x - 0.92) < w * 0.5 && uv.y > 1.05 && uv.y < 1.88) c = 1;
            if ((m & 0x08) && abs(uv.y - 1.92) < w * 0.5 && uv.x > 0.12 && uv.x < 0.88) c = 1;
            if ((m & 0x10) && abs(uv.x - 0.08) < w * 0.5 && uv.y > 1.05 && uv.y < 1.88) c = 1;
            if ((m & 0x20) && abs(uv.x - 0.08) < w * 0.5 && uv.y > 0.12 && uv.y < 0.95) c = 1;
            if ((m & 0x40) && abs(uv.y - 1.0) < w * 0.5 && uv.x > 0.12 && uv.x < 0.88) c = 1;
            return c;
        }

        // A number right-aligned at `origin` (pixels), digit height `h`.
        static float number(float2 p, float2 origin, float h, int value, int count) {
            float w = h * 0.5, gap = h * 0.18;
            float2 q = p - origin;
            if (q.y < 0 || q.y > h) return 0;
            int slot = int(floor(q.x / (w + gap)));
            if (slot < 0 || slot >= count) return 0;
            int div = 1;
            for (int k = 0; k < count - 1 - slot; k++) div *= 10;
            int d = (value / div) % 10;
            float2 uv = float2((q.x - float(slot) * (w + gap)) / w, q.y / h * 2.0);
            return digit(uv, d);
        }

        // Detailed, colourful world: terrain noise, water, grid lines, text-like glyph rows,
        // circles and rings (round shapes show warping), thin wires (aliasing).
        static float3 world(float2 p) {
            float3 col = mix(float3(0.16, 0.30, 0.11), float3(0.58, 0.50, 0.31), fbm(p / 300.0));
            float n = fbm(p / 95.0 + 7.0);
            col = mix(col, float3(0.20, 0.33, 0.62), smoothstep(0.62, 0.66, n));
            float2 g = abs(fract(p / 128.0 + 0.5) - 0.5) * 128.0;
            col = mix(col, float3(0.93), (1.0 - smoothstep(0.6, 1.6, min(g.x, g.y))) * 0.75);
            float2 cell = floor(p / 128.0), q = fract(p / 128.0) * 128.0;
            if (hash21(cell) > 0.55 && q.x > 18 && q.x < 110 && q.y > 26 && q.y < 102) {
                float row = floor((q.y - 26) / 11.0), colI = floor((q.x - 18) / 5.0);
                float on = step(0.42, hash21(cell * 17.0 + float2(row, colI)));
                float inRow = step(fract((q.y - 26) / 11.0), 0.55) * step(fract((q.x - 18) / 5.0), 0.7);
                col = mix(col, float3(0.04), on * inRow * 0.9);
            }
            float2 cc = fract(p / 512.0) * 512.0 - 256.0;
            float r = length(cc);
            col = mix(col, float3(0.86, 0.19, 0.14), 1.0 - smoothstep(58.0, 60.0, r));
            col = mix(col, float3(1.0), 1.0 - smoothstep(0.8, 1.8, abs(r - 92.0)));
            float wire = abs(fract((p.x + p.y * 0.37) / 211.0) - 0.5) * 211.0;
            col = mix(col, float3(0.1, 0.1, 0.1), (1.0 - smoothstep(0.3, 0.9, wire)) * 0.8);
            return col;
        }

        static float2 rotate(float2 p, float a) {
            float c = cos(a), s = sin(a);
            return float2(c * p.x - s * p.y, s * p.x + c * p.y);
        }

        // Camera flicks: still most of the time, then a fast eased turn (peak ~2700 px/s).
        static float flickOffset(float t) {
            float k = floor(t / 2.0), ph = clamp(fract(t / 2.0) * 2.0, 0.0, 1.0);
            return (k + ph * ph * (3 - 2 * ph)) * 1800.0;
        }

        static float3 scenePan(float2 px, float t) { return world(px + float2(900.0 * t, 160.0 * sin(t * 0.7))); }

        static float3 sceneSpin(float2 px, float2 size, float t) {
            float2 c = size * 0.5;
            float2 p = rotate(px - c, 0.35 * sin(t * 1.3)) + c;
            return world(p + float2(flickOffset(t), 40.0 * t));
        }

        static float3 sceneParticles(float2 px, float2 size, float t) {
            float3 col = world(px * 0.5 + float2(300.0 * t, 0)) * 0.6;
            // A dark pillar sweeping across reveals and hides background (disocclusion).
            float pillarX = fract(t * 0.18) * (size.x + 400.0) - 200.0;
            if (abs(px.x - pillarX) < 80.0) col = float3(0.05, 0.05, 0.07) + 0.04 * vnoise(px / 9.0);
            for (int i = 0; i < 90; i++) {
                float fi = float(i);
                float2 seed = float2(hash21(float2(fi, 1.0)), hash21(float2(fi, 2.0)));
                float2 vel = (float2(hash21(float2(fi, 3.0)), hash21(float2(fi, 4.0))) - 0.5) * float2(2400.0, 1400.0);
                float2 pos = fract(seed + vel * t / size) * size;
                float radius = 4.0 + 16.0 * hash21(float2(fi, 5.0));
                float d = length(px - pos);
                if (d < radius) {
                    float3 c = float3(hash21(float2(fi, 6.0)), hash21(float2(fi, 7.0)), hash21(float2(fi, 8.0)));
                    col = mix(c, float3(1.0), smoothstep(radius - 1.5, radius, d) * 0.6);
                }
            }
            return col;
        }

        static float3 hudOverlay(float3 col, float2 px, float2 size, float t) {
            float2 c = floor(size * 0.5);
            float2 d = abs(px - c);
            // Crosshair: four 2 px arms with a dark outline, and a centre dot.
            bool arm = (d.x < 1.0 && d.y > 6.0 && d.y < 22.0) || (d.y < 1.0 && d.x > 6.0 && d.x < 22.0);
            bool outline = (d.x < 2.5 && d.y > 4.5 && d.y < 23.5) || (d.y < 2.5 && d.x > 4.5 && d.x < 23.5);
            if (outline) col = float3(0.0);
            if (arm || length(px - c) < 1.6) col = float3(1.0);
            // Score (static) and ammo (changes every second).
            float h = size.y * 0.045;
            float score = number(px, float2(size.x * 0.03, size.y * 0.04), h, 48210, 5);
            float ammo = number(px, float2(size.x * 0.86, size.y * 0.90), h, 30 - int(t) % 30, 2);
            if (score > 0 || ammo > 0) col = float3(1.0, 0.95, 0.6);
            // Health bar.
            float2 hb = px - float2(size.x * 0.03, size.y * 0.92);
            if (hb.x >= 0 && hb.y >= 0 && hb.y < size.y * 0.018) {
                if (hb.x < size.x * 0.18) col = float3(0.1, 0.8, 0.25);
                else if (hb.x < size.x * 0.25) col = float3(0.2);
            }
            // Minimap: a circle whose content scrolls slowly, with a fixed player arrow.
            float2 mm = px - float2(size.x * 0.10, size.y * 0.72);
            float mr = size.y * 0.10;
            if (length(mm) < mr) {
                col = mix(world(mm * 3.0 + float2(90.0 * t, 0)) * 0.7, float3(0.0), 0.35);
                if (abs(mm.x) < 3.0 && mm.y > -10.0 && mm.y < 10.0) col = float3(1.0, 0.3, 0.2);
            }
            if (abs(length(mm) - mr) < 1.5) col = float3(0.9);
            return col;
        }

        static float3 sceneHUD(float2 px, float2 size, float t) {
            float3 col = world(px + float2(1400.0 * t + flickOffset(t) * 0.5, 0));
            return hudOverlay(col, px, size, t);
        }

        static float3 sceneDark(float2 px, float2 size, float t) {
            float3 col = world(px + float2(700.0 * t, 0)) * 0.08 + 0.008;
            float2 torch = size * float2(0.5 + 0.3 * sin(t * 1.7), 0.5 + 0.2 * cos(t * 1.1));
            col *= 1.0 + 3.5 * exp(-dot(px - torch, px - torch) / (size.y * size.y * 0.02));
            col += (vnoise(px * 0.9 + t * 300.0) - 0.5) * 0.006;
            return col;
        }

        static float3 sceneRace(float2 px, float2 size, float t) {
            float horizon = size.y * 0.42;
            float steer = 2.5 * sin(t * 0.6);
            float3 col;
            if (px.y <= horizon) {
                col = mix(float3(0.45, 0.62, 0.90), float3(0.85, 0.88, 0.95), px.y / horizon);
                float m = horizon - size.y * 0.08 * fbm(float2((px.x + steer * 220.0) / 180.0, 3.0));
                if (px.y > m) col = float3(0.32, 0.38, 0.48);
            } else {
                float z = size.y * 1.2 / (px.y - horizon + 1.0);
                float wz = z + 55.0 * t;
                float wx = (px.x - size.x * 0.5) * z / (size.y * 0.9) + steer;
                float stripe = step(fract(wz / 8.0), 0.5);
                if (abs(wx) < 5.0) {
                    col = float3(0.27) + 0.05 * vnoise(float2(wx * 9.0, wz * 3.0));
                    if (abs(wx) < 0.12 && stripe > 0) col = float3(0.95);
                    if (abs(abs(wx) - 4.8) < 0.2) col = mix(float3(0.9, 0.1, 0.1), float3(0.95), step(fract(wz / 2.0), 0.5));
                } else {
                    col = mix(float3(0.12, 0.40, 0.10), float3(0.25, 0.50, 0.15), fbm(float2(wx * 1.5, wz * 0.7)));
                    float post = abs(fract(wz / 10.0) - 0.5);
                    if (abs(abs(wx) - 8.0) < 0.35 && post < 0.05) col = float3(0.95, 0.95, 0.2);
                }
                col *= mix(0.75, 1.0, smoothstep(horizon, size.y, px.y));
            }
            // The player's car: static over the moving road.
            float2 car = (px - float2(size.x * 0.5, size.y * 0.86)) / (size.y * 0.1);
            if (abs(car.x) < 1.3 && abs(car.y) < 0.55) col = float3(0.75, 0.08, 0.06);
            if (abs(car.x) < 0.8 && car.y > -0.5 && car.y < -0.1) col = float3(0.08, 0.1, 0.15);
            float speed = number(px, float2(size.x * 0.85, size.y * 0.05), size.y * 0.05, 180 + int(20.0 * sin(t)), 3);
            if (speed > 0) col = float3(1.0);
            return col;
        }

        static float3 renderBase(uint scene, float2 px, float2 size, float t) {
            switch (scene) {
            case 0: return scenePan(px, t);
            case 1: return sceneSpin(px, size, t);
            case 2: return sceneParticles(px, size, t);
            case 3: return sceneHUD(px, size, t);
            case 4: return sceneDark(px, size, t);
            default: return sceneRace(px, size, t);
            }
        }

        // Scene 6: hard cuts every 1.5 s. Scene 7: 6 s of each base scene in turn.
        static uint resolveScene(uint scene, float t) {
            if (scene == 6) {
                const uint order[4] = {0, 5, 4, 1};
                return order[uint(floor(t / 1.5)) % 4];
            }
            if (scene >= 7) return uint(floor(t / 6.0)) % 6;
            return scene;
        }

        static float3 render(uint scene, float2 px, float2 size, float t) {
            return renderBase(resolveScene(scene, t), px, size, t);
        }

        kernel void bench_scene(texture2d<float, access::write> out [[texture(0)]],
                                constant SceneParams& params [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]])
        {
            if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
            // Content is defined on a 1920x1080 canvas; other sizes sample it proportionally.
            float2 canvas = float2(1920.0, 1080.0);
            float2 px = (float2(gid) + 0.5) * canvas / params.size;
            float3 c = saturate(render(params.scene, px, canvas, params.t));
            out.write(float4(c, 1.0), gid);
        }
        """#
}

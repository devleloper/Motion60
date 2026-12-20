# Motion60 1.3.0 — technical report

Mac mini M4 Pro (16 GPU), macOS 27.2.1, Xcode 27.3. Samsung Odyssey G50SF 2560×1440 monitor,
120 Hz mode (the app switches 144 → 120 by itself). All numbers below were measured in this
session. No PS5 was connected: on-screen measurements used the built-in benchmark, which feeds
a synthetic 1080p HEVC stream into the app's real pipeline (VideoDecoder → PresentationEngine →
MetalPresenterView in a full-screen window). Present time is taken from the drawable's `presentedTime`,
not from the submit moment.

## 1. Root causes (confirmed by measurements)

| Symptom (Motion60.csv 1.2.0) | Cause | How it was confirmed |
|---|---|---|
| gap_p95 ≈ 25 ms, "micro-freezes" | `present(atTime: target − ½·callback period)`. Together with a persisted "60 Hz pacing" (`motion60.lockCallback60 = 1`, silently enabled by the "2K" buttons) the period was 16.7 ms, and the present time landed exactly on the previous vsync of the 120 Hz panel. ~15% of frames reached the screen one vsync early, producing 8.3/25 ms pairs. | Per-present analysis: glass − target = −1 vsync for 15% of frames. Share 0.5 → p95 25 ms, 1375 hitches/min; share 0.1 → p95 16.7 ms, 20 hitches/min. |
| Same after the atTime fix | Frame readiness "jumped" between target and target + 1 vsync (92% / 8%). Early frames again produced 8.3/25 pairs. | Per-frame distribution of glass − target |
| mac_video ≈ 55 ms | Sum of: 60 Hz pin (+8–14 ms), interpolation 13 ms (VT LLFI while GPU/ANE clocks drop between pairs), unavoidable holding of the real frame behind the generated one (16.7 ms), compositor (2 vsyncs from commit to glass). | Separate runs: lock60 61.1 ms vs 46.9 ms; Native 15.9 ms. |
| "No real 2K" | The source is always 1080p. VT Super Resolution does not accept 1920×1080 (max 1280 px), LLFI is limited to 1920 px. "2K" fixed the drawable size, not the pixels on glass. MetalFX worked, but without sharpening, so the image looked softer than Sharp. | SDK probes, `drawable`/`glass` in the benchmark report |
| FPS counter | Honest: counted from `presentedTime`. It does not show unevenness, hence the need for interval p95. | Matches the benchmark |

## 2. What changed

1. **Present timing** (`MetalPresenterView.presentTime`). Time is computed from the *panel* period:
   target − min(2 ms, 0.2·period). Added a hold for the learned latency
   (`FramePacer.presentHold`): all frames go out with the same offset, no more early frames.
2. **"60 Hz pacing" is off by default.** The key was renamed to `…lockCallback60.v2`, and the 2K buttons
   no longer enable it. The option remains (60 Hz pacing), but measurements showed +14 ms of latency.
3. **Metal Motion** — our own Metal frame generator (`MetalMotionInterpolator`,
   `Shaders/Motion.metal`). Luma pyramid with a [1 3 3 1] filter. Bilateral
   hierarchical block search: on the coarse level, exhaustive ±7 search with one threadgroup per block;
   candidates from the coarse field, the previous pair's field and zero; refinement, half-pixel precision,
   median filter. Frame synthesis: for each 2×2 quad it picks the smooth vector, a neighboring
   block's vector or 0, with a penalty for deviating from the smooth field, otherwise thin lines
   disappear. Occlusions and frame edges are handled. Static HUD/text is preserved (zero
   vector), and the existing subtitle and crosshair protection runs on top. Supports 10-bit and any
   size (LLFI is limited to 1920 px).
4. **Generator selection**: Settings › Sharpness › "Frame generator" (Metal Motion / Apple ML),
   switchable on the fly.
5. **MetalFX + sharpening**: a contrast-adaptive sharpening pass was added after MetalFX.
   It is clamped to local min/max: no halos and no amplification of compression artifacts. The
   "Sharpness" slider now also works with MetalFX.
6. **Output size**: the drawable is never larger than the window's pixels on glass. 4K on a 1440p monitor
   is no longer rendered in vain. A smaller choice remains a performance cap.
7. **One-button modes** (main panel): Auto · Low latency · Balanced 1440p60 · Quality
   4K60 · Native. Balanced is enabled on first launch.
8. **Before/After**: ⇧⌘B in game shows the source stream (no frame generation or sharpening), pressing it
   again restores the image. Not persisted.
9. **Benchmarks without a PS5**: `--bench` (on-screen, 8 scenes, jitter/loss/bursts, cadences
   30 / 60 / 60 with repeats) and `--quality` (generated frame quality against a reference;
   the scenes are analytic, so the true frame t + 1/60 is known exactly).

## 3. On-screen measurements: before and after (mixed scene, 30 s, 1080p30 → 60, MetalFX → 2560×1440)

| Metric | Before (1.2.0: 60 Hz pacing + atTime ½) | After (1.3.0, Apple ML) | Native (reference) |
|---|---|---|---|
| Displayed FPS (worst 1 s) | 59.8 (59) | 59.9 (59) | 30.0 |
| Real + generated | 30.0 + 29.8 | 30.0 + 29.9 | 30 + 0 |
| Interval p50 / p95 / p99, ms | 16.7 / **25.0** / 25.0 | 16.7 / **16.7** / 16.7 | 33.3 |
| Hitches (> 1.5 interval), per minute | **380** | **16** (these are scene cuts in mixed) | 3 |
| Slot repeats | 191 | 8 | 1 |
| Arrival → glass, real frame p50, ms | **53.5** | **46.9** | 15.9 |
| Arrival → glass, generated p50, ms | 36.9 | 30.3 | — |
| Added frame generation latency | 37.6 ms | **31.0 ms** (target ≤ 35) | — |
| Interpolation p50, ms | 13.3 | 13.1 | — |
| CPU (% of one core) / memory / GPU | 39.5% / 531 MB / 32% | 36.5% / 528 MB / 33% | 6.7% / 344 MB / 11% |
| Drawable resolution = glass | 2560×1440 | 2560×1440 | 2560×1440 |

Other cadences (1.3.0, Apple ML):
- **True 60 FPS** (native60): frame generation turns itself off. 60.0 FPS, p95 16.7 ms,
  16.0 ms from arrival to glass.
- **60 FPS with repeats** (a 30 FPS game in a 60 stream): repeats are detected, 59.9 FPS
  (30 + 29.9), p95 16.7, p99 25 ms, 42 hitches/min, latency 50 ms.

Hypotheses tested and rejected (by measurement):

| Hypothesis | Result |
|---|---|
| Remove the "warm-up" second LLFI session | Worse: interpolation 16.9 ms instead of 13.1, latency 50.8 ms. Session kept. |
| Subtitle OCR interferes with LLFI | Practically no effect (13.7 ms). |
| An 8-bit drawable will give direct output | commit → glass unchanged (16.1 ms). 10-bit kept. |
| 2 drawables instead of 3 | Breaks presentation: 10 FPS, frames are dropped. 3 kept. |
| 60 Hz callback pacing | Same p95, +14 ms latency. Off by default. |
| Local ±3 search on Metal Motion's middle levels | No quality gain, +1.1 ms. Not enabled. |

## 4. Generated frame quality against a reference (`--quality`, 1920×1080, luma PSNR, dB)

Uncompressed, 20 pairs per scene:

| Scene | Frame repeat | Blending | Apple ML (VT LLFI) | **Metal Motion** |
|---|---|---|---|---|
| pan (fast pan) | 19.2 | 20.8 | 30.7 | **36.3** |
| spin (sharp camera turn) | 22.8 | 25.3 | 31.0 | **33.4** |
| particles (small objects, occlusions) | 23.2 | 24.9 | **32.4** | 28.8 |
| hud (pan + crosshair, score, map) | 19.6 | 20.9 | 29.0 | **30.6** |
| dark (dark scene) | 39.7 | 41.0 | **48.3** | 47.3 |
| race (road perspective) | 22.6 | 23.4 | 23.5 | 23.0 |
| **Average** | 24.8 | 26.4 | 32.5 | **33.2** |

With real 15 Mbps HEVC (encoded and decoded on the hardware codec): Apple ML 31.34,
Metal Motion 31.38 dB. That is parity.

Time per 1080p pair: Metal Motion — **2.9 ms GPU** with a warm GPU (vs ~11 ms for VT LLFI).
If the GPU was idle, time grows to ~11 ms: clocks drop. LLFI shows the same pattern.

Conclusion: Metal Motion is no worse than Apple ML on average, noticeably better on pans, turns and HUD,
worse on small fast objects (particles). Therefore Balanced and Auto use Metal Motion,
Quality uses Apple ML.

The race scene is not interpolated by any method (both ≈ frame repeat): the road markings
are periodic, so motion in them is ambiguous. This is a limitation, not a regression.

## 5. Apple SDK capabilities on this Mac (probes)

- VT Low Latency Frame Interpolation: max 1920 px / 2,073,600 px, 420v only. 1080p —
  10.6 ms, 720p — 3.3 ms. It creates a 1440p configuration, but processing fails (−19730).
  Spatial 2x mode does not work.
- VT Low Latency Super Resolution: max 1280 px wide, does not accept 1080p.
  VT Super Resolution: 4x only, requires a model download.
- VT Frame Rate Conversion: 16.8 ms per 1080p frame, ~10 s startup. Unsuitable for latency.
- MetalFX Spatial: 1080 → 1440 in 0.48 ms, 1080 → 2160 in 1.05 ms. Temporal Scaler and Frame
  Interpolator need depth, motion vectors and the game camera, which a video stream lacks.
  Not applicable.

## 6. Not verified, requires specific conditions

- **On-screen run with Metal Motion, stress matrix (8 ms jitter, 1% loss + bursts) and
  30-minute stability.** During the work the Mac screen was locked and the display was asleep, and
  presenting to the screen while locked is impossible. Offline checks and Metal Motion unit tests
  passed. To run the matrix:
  `zsh scripts/bench_matrix.sh` (≈12 min) or `zsh scripts/bench_matrix.sh --long` (+30 min).
- **4K monitor.** The "Quality 4K60" mode was only tested capped to 2560×1440 (this monitor's
  glass size).
- **Real PS5:** network, Wi‑Fi jitter, HDR/10-bit, behavior of 30 and 60 FPS games, input
  latency "button → screen" (there is a built-in ⇧⌘L probe in debug mode).

## 7. Build and run

```
xcrun swift build -c release --arch arm64 --product Framelift
zsh scripts/bundle_app.sh                     # dist/Motion60.app
xcrun swift test --no-parallel                # 212 tests
dist/Motion60.app/Contents/MacOS/Framelift --quality --out /tmp/q          # quality, ~15 s
open -W -n dist/Motion60.app --args --bench --mode balanced --scene mixed --out /tmp/b
zsh scripts/bench_matrix.sh                   # full on-screen matrix
```

## 8. After 1.3.0: sharpness (branch `stable/1.3.0` is the version before these changes)

Real PS5 session (6 min, built-in MacBook display 3024×1964, 120 Hz ProMotion, Apple ML):
60 FPS on screen, frame generation 30/s, real frame from arrival to glass p50 61.8 ms, p95 81.5 ms.

**Cause of softness.** In Balanced/Quality modes the drawable was fixed (2560×1440 or
3022×1700), while the image on glass was 3024×1700, and the macOS compositor stretched the frame
bilinearly the rest of the way. Now drawable = window pixels (on-screen measurement: 3024×1898 → 3024×1898).

`--upscale`, 1080p HEVC 15 Mbps stream → 3024×1701, 6 scenes × 6 frames:

| Path | PSNR, dB | Detail (1.00 = reference) |
|---|---|---|
| Catmull‑Rom (Sharp, sharpness 0) | 37.77 | 0.50 |
| MetalFX → 1440p → compositor stretch (old Balanced) | 37.02 | 0.63 |
| MetalFX pixel-exact, sharpness 0.35 | 36.96 | 0.84 |
| MetalFX pixel-exact, sharpness 0.75 (new default) | 36.86 | 0.90 |
| MetalFX, sharpness 1.5 | 36.50 | 1.04 |
| 720p + Apple ML SR (VT Low Latency SR) + MetalFX | 31.02 | 1.50 (artifacts) |

PSNR on its own rewards blur, so detail (gradient energy relative to the reference) is
shown alongside it.

**Smoothness on ProMotion.** On the built-in MacBook display a full-size drawable gives an interval
p95 of 20.8 ms instead of 16.7: macOS presents some frames on a 4.17 ms grid. The same was true in 1.3.0 in
Low latency and Native modes. Hitches > 25 ms are as frequent as before (26–32/min). On the external 120 Hz monitor
(G50SF) Balanced was already pixel-exact and gave p95 16.7 ms.

**Analysis of on-screen matrix failures** (bench-results/matrix-builtin-20261220, verified by
an independent review):
- jitter‑8ms and hud‑race: the benchmark window left the screen (a trackpad Space-switch gesture, visible
  in the system log). The pipeline kept running at 60 FPS the whole time. This is not a product bug; the benchmark
  should record window visibility and mark such runs invalid.
- loss‑1pct: the synthetic stream has a single keyframe, and the benchmark does not serve IDR requests.
  In a real stream chiaki recovers (in the session: 1 IDR in 6 min, freeze ≈ 0.3 s).
- **Product bug: the present hold (`FramePacer.presentHold`) learned from latencies that
  already included the hold itself, and could only grow, up to 2 refreshes (+16.7 ms).** Fixed.
  The hold base is learned only from unheld frames (90th percentile). The extra hold grows only
  if held frames still land unevenly: > 5% later than typical by ¾ of a refresh.
  Constant latency does not raise it. Tests catch the old behavior (verified by substituting the old formula).

MacBook display (ProMotion 120 Hz), pixel-exact, mixed scene, 30 s:

| Variant | Interval p95 / p99 | Hitches/min | Real frame p50 |
|---|---|---|---|
| Balanced, old hold | 20.8 / 25.0 | 26–32 | 54–61 ms |
| Balanced, base only (no extra) | 25.0 / 29.2 | 160 | 52.5 ms |
| **Balanced, new hold** | **16.7 / 16.7** | 24 | 56.2 ms |
| Quality, base only | 20.8 / 25.0 | 36 | 44.9 ms |
| **Quality, new hold** | **16.7 / 25.0** | 24 | 56.2 ms |

On ProMotion only a 2-refresh hold gives even pacing: without it the GPU delivers some frames
late, and intervals break into 12.5/20.8 ms. The controller picks it by measurement, not by accumulation. On monitors where frames land
evenly (G50SF: refresh exactly 1 vsync), the hold stays smaller and latency is lower. This has not
been re-verified yet: the G50SF is not connected right now.

# Changelog

## Unreleased

- Present hold: extra hold is given back after ~20 s of even presents (it stayed +8.3 ms for a whole real session), with a doubling back-off if it has to come straight back; the raise now also catches a ProMotion panel splitting presents between its 0/4.17 ms grid points (12.5/20.8 ms intervals). Bench, built-in 120 Hz, 30 s: Apple ML interval p95/p99 16.7/16.7, 22 hitches/min; Metal Motion 16.7/25.0, 18 hitches/min (was 24–30).
- Frame-generation budget uses p98 of readiness over 240 pairs (was p95 over 90): replaying the real PS5 sessions, 31–46% fewer missed generated frames for ~2 ms.
- Apple ML generator: pairs it cannot finish in time (busy, or decoded ≥6 ms late) go to Metal Motion instead of being skipped; replay of a real session: ~37% fewer lost generated frames.
- Modes enable full screen (windowed measured +12.5 ms); the render log shows the actual present hold in ms.

- Changed: картинка выводится пиксель в пиксель с экраном во всех режимах. Баланс и Качество больше не рендерят фиксированные 1440p/2160p, которые macOS затем растягивала (на MacBook 3024×1701 это давало на 25% меньше деталей). Фиксированный размер, который не помещается в окно, становится точным размером окна (раньше получалось 3022×1700 для окна 3024×1700).
- Changed: резкость после MetalFX в режимах по умолчанию 0,75 вместо 0,35: +7% деталей при −0,1 дБ PSNR.
- Fixed: удержание показа (`FramePacer.presentHold`) училось на задержках, в которые уже входило само удержание, и могло только расти (до +16,7 мс). Теперь база берётся только из кадров без удержания (90‑й перцентиль), а добавка растёт, лишь если удержанные кадры всё ещё ложатся неровно (> 5% позже на ¾ обновления). На ProMotion MacBook: интервал p95/p99 20,8/25 → 16,7/16,7 мс в Балансе при той же задержке.
- Added: `--upscale` — офлайн‑бенчмарк апскейла против эталона (PSNR и «детальность» для Catmull‑Rom, MetalFX с разной резкостью, растяжения компоновщиком и 720p + Apple ML SR).

## Motion60 1.3.0 - 2026-12-20

Ровные 60 FPS из 30 и собственный генератор кадров. Подробности и замеры: docs/MOTION60_1.3_REPORT.md.

- Fixed: интервал p95 25 → 16,7 мс (рывки 380 → 16/мин). Время показа считается от периода панели и удерживается на выученной задержке.
- Changed: «Ритм 60» по умолчанию выключен (+14 мс задержки), кнопки 2K его больше не включают. Задержка реального кадра 53,5 → 46,9 мс.
- Added: Metal Motion — генератор кадров с компенсацией движения на Metal: 2,9 мс на пару 1080p, PSNR 33,2 дБ против 32,5 у Apple ML. Выбор генератора в настройках.
- Added: режимы Авто / Мин. задержка / Баланс 1440p60 / Качество 4K60 / Native; сравнение До/После по ⇧⌘B.
- Added: адаптивная резкость после MetalFX (ползунок работает с MetalFX); drawable не больше пикселей на стекле.
- Added: бенчмарки без PS5 (--bench, --quality, scripts/bench_matrix.sh) и 13 тестов.

## Motion60 1.2.0 - 2026-12-20

Independent QHD and UHD drawable targets, aspect-fit layout, two QHD shortcuts and labeled last visible reading. Native Mac testing pending.

## Motion60 1.1.2 - 2026-12-20

Declare the missing display-link rate flag in MetalPresenterView to fix the arm64 Swift compilation error in 1.1.1.

## Motion60 1.1.1 - 2026-12-20

Optional 60 Hz callback pacing, actual input and drawable dimensions, window visibility and submission counters in reports. Pending Mac testing.

## Motion60 1.1.0 - 2026-12-19

Personal source build based on Framelift 1.0.5. Native validation on an Apple Silicon Mac is pending.

- Added Russian main controls, pairing, presets, settings and a two-resolution interpolation check.
- Added a 60-sample display report, CSV export, stale sample handling, and requested vs. selected scaler reporting.
- Added in-session controls for frame generation and scaling. Discard late interpolation slots without consuming the real frame.
- Changed adaptive Sharp filtering to bound local contrast and fade sharpening near 1:1 scale.
- Added delayed retries for failed Apple ML initialization and retained original direct playback when generation is disabled.
- Isolated app identity, preferences, pairing files and logs. Removed the original update service.
- Added local build, staging, backup and install scripts plus portable test coverage. Experimental minimum macOS version is 26.

## 1.0.5 - 2026-12-07

### Added

- Optional controller button remapping, including trigger mappings and a Cross/Circle swap.
- Optional microphone uplink for PS5 voice chat.
- Experimental crosshair protection before frame generation, off by default.
- Presentation interval and submitted-frame diagnostics, with clearer frame-generation status.

### Fixed

- Prevent accumulated presentation delay on displays such as 144 Hz.
- Temporarily match fixed external displays to a multiple of 60 Hz at the same resolution, then restore their previous mode. Built-in, mirrored and variable-refresh displays stay unchanged, and later user mode changes take precedence.
- Keep larger keyframe bursts in the packet reorder queue and stop dropping valid packets when their sequence numbers wrap.
- Preserve microphone capture bursts and safely stop voice-chat transport during teardown.
- Release PSN notification locks on failure and cancellation; interrupt HTTP/STUN waits and clean up transferred sockets.
- Preserve stream colour tags on generated frames.

Thanks to @sullivanmatt for the larger video queue and display refresh matching in [#9](https://github.com/talha90a1/framelift/pull/9).

## 1.0.4 - 2026-12-01

### Changed

- Framelift requires macOS 27 or later. [Version 1.0.3](https://github.com/talha90a1/framelift/releases/tag/v1.0.3) is available for macOS 26.

### Added

- Check 1080p frame generation with a built-in clip or a recording in **Settings › Picture › Frame Generation Check**.
- Draw manual HUD protection regions and compare raw and protected generated frames.
- Optional Apple ML upscaling from 720p to 1080p on supported Macs.

### Improved

- Align chroma samples with the stream and render in 10-bit SDR to reduce colour fringing and banding.
- Reduce shimmer when playing in a smaller window with Lanczos downscaling.

### Fixed

- Show a real frame promptly when frame interpolation fails.

Thanks to @sullivanmatt for investigating the macOS 26 interpolation failure and contributing the colour fixes in [#7](https://github.com/talha90a1/framelift/pull/7).

## 1.0.3 - 2026-11-26

### Added

- PS5 Internet Play and Ethernet, Wi-Fi and internet connection profiles.
- Encrypted, device-bound storage for PlayStation sign-in.

### Improved

- Video recovery, audio buffering, DualSense feedback and console wake.
- SDR frame generation with subtitle, crosshair and HUD protection.
- Direct display of real 60 fps Internet Play frames to reduce delay.

### Removed

- HDR streaming and frame generation. Saved HDR preferences now use SDR HEVC.

## 1.0.2 - 2026-11-24

### Added

- Download and install updates from **Framelift › Check for Updates…**.
- 1080p and 720p presets at 30 or 60 fps.
- 10-bit HDR on compatible displays.
- Apple MetalFX upscaling.
- Press a button to select the controller when several are connected.
- In-app DualSense pairing, disconnect, and unpair, with an animated button guide.
- Separate stream video recording and a Delete Logs button.

Install this version from GitHub to enable in-app updates for future releases.

### Fixed

- Framelift stays open if the connection breaks during a write.
- Prevented a VideoToolbox crash when leaving a stream during frame generation.
- Prevented a crash on Connect when the packaged app loaded its shaders.
- Fullscreen opens once the first PS5 video frame arrives.
- Native 60 fps streams stay at 60 fps on 120 Hz displays.
- HDR recordings use the HEVC format.
- Turned off frame blending and the HUD guard by default to reduce ghosting in motion.

### Removed

- Keyboard and mouse gameplay input.

## 1.0.1 - 2026-11-24

### Added

- Sharpness control for upscaled video.
- Optional update checks at launch and **Framelift › Check for Updates…**.

### Changed

- Raised the maximum bitrate to 100 Mbps.
- Reconnect waits for the PS5 to close the previous session and retries up to three times.
- Increased the requested receive buffer to 4 MiB, with a 1 MiB fallback.

## 1.0.0 - 2026-11-23

First public version.

### Added

- Native macOS PS5 Remote Play client for Apple Silicon.
- Console discovery on the local network, wake from rest mode, and pairing with a PIN and Sign in with PlayStation. Remote Play keys are stored in an owner-only file on the Mac.
- Hardware H.264 and HEVC decoding with VideoToolbox. The stream keeps decoding through packet loss instead of freezing until the next keyframe.
- 1080p at 30 fps, interpolated to 60 fps with Apple’s VideoToolbox.
- A static-overlay guard that keeps subtitles and HUD sharp in generated frames.
- A 50/50 blend of the two real frames when a generated frame is late.
- Optional interpolation warm-up between frames.
- A shot-change test that avoids generating frames across scene cuts.
- Metal presentation paced per display, with a choice of 3 (default) or 2 display buffers, and color handling taken from the stream's tags.
- Fullscreen play on a chosen display, including a TV over HDMI.
- DualSense support through GameController and raw HID: buttons, touchpad (click only or touch and click), motion, rumble, haptics and the PS5's exact adaptive trigger effects.
- Controller press and release edges are kept in order, and L2/R2 jitter is filtered.
- chiaki-ng patches for Takion v20, socket QoS and a larger receive buffer, FEC early skip, and user-interactive thread priority.
- A compact performance overlay (⇧⌘O) and a latency probe (⇧⌘L).
- Optional debug logs per stream in `~/Library/Logs/Framelift/`, off by default, with redaction of chiaki-ng log lines that could contain keys.
- Settings for display, bitrate (30 Mbps default, 50 suggested on a cable), frame generation, touchpad and debugging.
- A short "Weak connection" notice when more than 3% of packets drop for a few seconds.
- A tip and a guide for the best setup: a direct Ethernet cable to the Mac, with Internet Sharing for the PS5.

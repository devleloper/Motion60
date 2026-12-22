# Changelog

## Slipstream 2.0.1 - 2026-12-22

- Changed: the app file is now `Slipstream.app`, and downloads and release tags are named after Slipstream too. The bundle identifier and the data folders stay, so consoles, settings and sign-in carry over. `scripts/install.sh` keeps an installed `Motion60.app` as a backup. If you install from the download, delete the old `Motion60.app` yourself.
- Added: a disk image. Open it and drag Slipstream onto Applications.
- Added: the controller works the app itself outside a game. The D-pad or the left stick moves the selection, ✕ selects, ○ goes back, L1 and R1 switch screens.
- Fixed: Esc closes the button layout, paired controllers and HUD areas windows.
- Changed: the interface sits on one grid. Cards line up with the page, values and switches end at the same place, and a page leaves at once when another opens.
- Added: the size of the incoming stream on the Performance screen.

## Slipstream 2.0.0 - 2026-12-22

Motion60 is now Slipstream, with a new interface. Paired consoles, settings, sign-in and data folders carry over, and the app file is still `Motion60.app`.

### Added

- A Home screen with the console, its state and one Play button, and screens for Graphics, Performance, Controller, PS profile and Settings (⌘1 – ⌘5, ⌘,).
- Controls over the game on Esc: frame generation, graphics, display, performance, controller, sound, microphone, screenshot, recording and window mode.
- A step-by-step setup for the first console.
- Light and dark appearance, and Russian next to English. Both can follow macOS.
- 3D models of the console and the controller. The controller follows the buttons, sticks and motion of your DualSense. The models stop with Reduce Motion, in a hidden window and during a game.
- Help with shortcuts and common problems (⌘?).

### Changed

- Esc shows or hides the controls. It used to end the stream. Disconnect is now ⇧⌘D. ⇧⌘Q still ends the stream while the game window is in front.
- A new DualSense setup starts with the PS5's own behaviour: every effect over USB and Bluetooth, touches and swipes. Saved settings stay. **Same as on the PS5** on the Controller screen applies the new defaults.
- **Find best mode** is now **Optimize for My Mac** on the Performance screen, and looks at the display too.
- The Graphics screen has five picture profiles. The other modes are under **Advanced settings › More settings › More modes**.
- Pairing keys are sealed with this Mac's Secure Enclave, and keys an earlier version left unencrypted are sealed at the first launch. Sealed keys can be read only on the Mac that saved them: after Migration Assistant or a restore to another Mac, remove the console and pair it again. Pairing needs a usable Secure Enclave, which virtual machines don't have.
- Logs name the kind of audio output instead of the device, and exported logs leave out your full name.

### Fixed

- The controller's motion axes. The PS5 got the axis out of the controller's face in place of the one towards the player.
- A failure to save a refreshed PlayStation sign-in no longer stops the action that needed it.
- When a stream ends with an error, the main window opens to show it.

## Motion60 1.4.1 - 2026-12-21

- Changed: new Motion60 app icon (replaces the Framelift icon).

## Motion60 1.4.0 - 2026-12-20

- Present hold: extra hold is given back after ~20 s of even presents (it stayed +8.3 ms for a whole real session), with a doubling back-off if it has to come straight back; the raise now also catches a ProMotion panel splitting presents between its 0/4.17 ms grid points (12.5/20.8 ms intervals). Bench, built-in 120 Hz, 30 s: Apple ML interval p95/p99 16.7/16.7, 22 hitches/min; Metal Motion 16.7/25.0, 18 hitches/min (was 24–30).
- Frame-generation budget uses p98 of readiness over 240 pairs (was p95 over 90): replaying the real PS5 sessions, 31–46% fewer missed generated frames for ~2 ms.
- Apple ML generator: pairs it cannot finish in time (busy, or decoded ≥6 ms late) go to Metal Motion instead of being skipped; replay of a real session: ~37% fewer lost generated frames.
- Modes enable full screen (windowed measured +12.5 ms); the render log shows the actual present hold in ms.

- Changed: the picture is rendered pixel-exact to the screen in every mode. Balanced and Quality no longer render a fixed 1440p/2160p that macOS then stretched (on a 3024×1701 MacBook that meant 25% less detail). A fixed size that does not fit the window now becomes the exact window size (previously a 3024×1700 window got 3022×1700).
- Changed: post-MetalFX sharpening defaults to 0.75 instead of 0.35 in the default modes: +7% detail at −0.1 dB PSNR.
- Fixed: the present hold (`FramePacer.presentHold`) learned from latencies that already included the hold itself, so it could only grow (up to +16.7 ms). The baseline now comes only from frames presented without a hold (90th percentile), and the extra hold grows only if held frames still land unevenly (> 5% later than ¾ of a refresh). On a ProMotion MacBook: interval p95/p99 20.8/25 → 16.7/16.7 ms in Balanced at the same latency.
- Added: `--upscale` — offline upscaling benchmark against a reference (PSNR and "detail" for Catmull-Rom, MetalFX at several sharpness levels, compositor stretching and 720p + Apple ML SR).

## Motion60 1.3.0 - 2026-12-20

Even 60 FPS from 30 and an in-house frame generator. Details and measurements: docs/MOTION60_1.3_REPORT.md.

- Fixed: interval p95 25 → 16.7 ms (hitches 380 → 16/min). Present time is derived from the panel period and held at the learned latency.
- Changed: "60 Hz pacing" is now off by default (+14 ms latency), and the 2K buttons no longer turn it on. Real-frame latency 53.5 → 46.9 ms.
- Added: Metal Motion — a motion-compensated frame generator on Metal: 2.9 ms per 1080p pair, PSNR 33.2 dB vs 32.5 for Apple ML. The generator can be chosen in Settings.
- Added: Auto / Low latency / Balanced 1440p60 / Quality 4K60 / Native modes; Before/After comparison with ⇧⌘B.
- Added: adaptive sharpening after MetalFX (the slider works with MetalFX); the drawable is never larger than the physical screen pixels.
- Added: benchmarks without a PS5 (--bench, --quality, scripts/bench_matrix.sh) and 13 tests.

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

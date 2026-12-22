# Motion60 · 1.4.1

> **Motion60** is a fork of [Framelift](https://github.com/talha90a1/framelift) by talha90a1: a PS5 Remote Play client for Apple Silicon Macs that turns a 1080p30 stream into even 60 FPS (Metal Motion or Apple ML frame generation, MetalFX up to the screen's pixels). Same license, GNU AGPL-3.0; see [LICENSE](LICENSE). Changes from Framelift are listed in [CHANGELOG.md](CHANGELOG.md) and [docs/MOTION60_1.3_REPORT.md](docs/MOTION60_1.3_REPORT.md). PlayStation and PS5 are trademarks of Sony Interactive Entertainment; this project is not affiliated with Sony.

**2K and 4K output.** End the stream with ⇧⌘Q. In **Settings → Display** choose the 2K or 4K output size, full screen and "60 Hz sync", and pick MetalFX in **Graphics**. Connect again. Expect 1920×1080 → 2560×1440 on screen. The presets below change only stream and processing settings. A separate "Stream → Mac output" choice offers a 4K option. The resolution sets the size of the Metal texture. The monitor's physical display mode is chosen in macOS. On smaller displays the picture is scaled down. If smoothness drops, go back to "Screen · pixel-exact". When the game is hidden, the main panel marks the last visible reading, and the CSV keeps the hidden intervals too.

**On 120 Hz monitors.** Turn on "60 Hz sync" before connecting. It is an experimental request for 60 present calls per second. If things get worse, clear the checkbox and connect again. The ⇧⌘O stats show the input frame size and the output Metal texture size. The texture size can differ from the signal resolution on the cable. To compare, record two 30-second sessions with the game window open. Export a report after each session. In the CSV, window_visible reflects window visibility as reported by macOS, submitted_fps the frames submitted for display, displayed_fps the confirmed presents, panel_hz the monitor's mode refresh rate, and refresh_hz the scheduler period converted to Hz.

A PS5 Remote Play client for Apple Silicon Macs. For games running at 30 FPS it is designed to show up to 60 frames per second using Apple VideoToolbox interpolation. The picture is output through Metal to the chosen screen. The starting profile for a Mac mini M4 Pro requests 1080p at 30 FPS and turns on MetalFX when interpolation is available.

**Build status:** prebuilt app on the Releases page, plus source code and an installer for local builds. Tested with a real PS5 on a MacBook Pro M4 Pro, on the built-in 120 Hz ProMotion display and on an external 120/144 Hz monitor. There are no GTA VI performance measurements.

## Download

1. Download `Motion60-1.4.1-macOS-arm64.zip` from the [GitHub Releases page](https://github.com/devleloper/Motion60/releases).
2. Unzip it and move `Motion60.app` to Applications.
3. Open Motion60. The app is signed ad hoc and not notarized, so macOS blocks the first launch: approve it under **System Settings › Privacy & Security › Open Anyway**.

Requires an Apple Silicon Mac with macOS 26 or later (macOS 27 recommended).

## Building from source

1. You need an Apple Silicon Mac. macOS 27 is recommended; on macOS 26 the build is experimental. The original Framelift 1.0.5 requires macOS 27. On macOS 26 there may be problems with VideoToolbox models, SDK compatibility and frame generation.
2. Install [Xcode](https://developer.apple.com/xcode/) with the macOS 26 SDK or later and open it once to finish setup. You will need [Homebrew](https://brew.sh/). The first build needs an internet connection. Quit Framelift and Motion60 if they are running.
3. Unzip the whole archive. Open Terminal, type `zsh` followed by a space, drag the `Install.command` file from the unzipped folder into the window and press Enter. The installer copies the sources and Git to `~/Development/Github/Framelift`. If a project is already there, the copy goes to a separate `Motion60-1.4.1.XXXXXX` folder in the same directory.
4. Wait for it to finish. The script checks the tools, installs missing dependencies with Homebrew, creates a local Python environment, downloads the chiaki-ng and Veyra sources at pinned revisions, builds the client and opens `~/Applications/Motion60.app`. A previous Motion60 version with the same identifier is kept alongside. The app is signed locally and not notarized by Apple.

The client links static libraries from these Homebrew versions: json-c 0.19, libevent 2.1.13_1, miniupnpc 2.3.5, openssl@3 3.5.9 and opus 1.6.1. If Homebrew has linked a different version, the build stops and names it. Install the listed version, or, after a deliberate upgrade, update `BREW_LIBRARIES` in `scripts/build_chiaki.sh`.

To rebuild after an error, use the path the installer printed on the "Rebuild" line. For the default folder, the command is:

```zsh
zsh "$HOME/Development/Github/Framelift/scripts/install.sh"
```

If the project is already open in Terminal, `zsh scripts/install.sh` is enough. The `--build-only` option leaves the app in `dist/Motion60.app` without installing it. The outer `Install.command --copy-only` only copies the project. Do not edit files in the automatically rebuilt `third_party` and `build` folders.

## First game

1. Connect a monitor to the Mac and select 60 or 120 Hz in macOS settings if that mode is available. For the first test, it is best to connect the PS5 and the Mac to the same router over Ethernet.
2. In Motion60, open **Performance** and click **Optimize for Mac**. After the tests, choose **Apply**. Pick the monitor and full screen in **Settings → Display**.
3. On the PS5, turn on **Settings → System → Remote Play → Enable Remote Play**. Pair on the same local network. If the Mac asks for local network access, allow it so the console can be found.
4. Follow the setup on the first launch, or choose **Stream → Add Console…** later. The setup finds the PS5 and also accepts an IP address. Sign in to the same PlayStation account or enter a known account ID. On the PS5, open **Link Device** and enter the eight-digit code in Motion60. Never share the code, the sign-in completion link or your account details with anyone.
5. Connect a DualSense to the Mac over USB or Bluetooth. Click **Play** on Home. There is no need to launch the official PS Remote Play app.

## Which mode to choose

| Mode | Input stream | When to choose it |
| --- | --- | --- |
| 1080p · 30 → 60 | 1080p30 | First choice for games capped at 30 FPS. Generated frames, plus MetalFX when upscaling. |
| 720p · 30 → 60 | 720p30 | If the Mac cannot keep up with 1080p. Less detail, lower load. Turns on Sharp. |
| 1080p · Auto | 1080p60 | For games with a variable frame rate on a local network. The client looks for a steady pattern of repeated and new frames. Over the internet, a 60 FPS stream is shown directly. |
| 1080p · Native | 1080p60 | Games with their own 60 FPS and latency comparisons. The console may send repeated images. |

Reconnect after changing the input stream resolution, bitrate or frame rate. The picture settings offer subtitle and HUD protection, manual protection regions, experimental crosshair protection and, on compatible systems, Apple ML for 720p. Network settings are saved separately for Wi-Fi, Ethernet and the internet.

## Checking smoothness

- **⇧⌘O** shows or hides the in-game stats. With even interpolation, expect about `30 real + 30 gen`. The **real** count reflects frames from the stream that were shown. It includes repeats from the console and does not measure the game engine's frame rate.
- **⇧⌘G** toggles frame generation without changing the input stream. In the same scene, compare a steady camera pan and motion around small objects with and without frame generation. Turning it off in 30 FPS mode keeps the 30 FPS input.
- **⇧⌘U** toggles Sharp and MetalFX. Check thin lines, text and foliage on the monitor. The stats show the last algorithm selected when encoding the output. When the sizes match, it shows `1:1`. If MetalFX is unavailable, it may fall back to Sharp.
- **Esc** shows or hides the stream controls; **⇧⌘Q** ends the stream. In the main window, open **Performance → Report → Save CSV…**. The report holds up to the last 60 samples, taken about one second apart. "Mac video" time is measured from when the source frame arrives on the Mac until it is shown. The full latency from a controller press to the game's response is longer.
- **Interval p95** shows the time within which 95% of intervals between presents fall. At an even 60 FPS on 60 Hz, the target is about 16.7 ms. If the average is close to 60 but p95 is regularly above 25 ms, check 60 or 120 Hz, then Sharp and 720p. With packet loss, check Ethernet and lower the bitrate in the "Stream" section.

The synthetic check before connecting evaluates only the generator. At each resolution it processes 60 pairs with a 33.3 ms period. A recommendation requires at least 97% on-time results and a p95 generation time of up to 26 ms. The network, game decoding, monitor output and controller response are evaluated separately. If both checks fail, Native mode is available.

## Limitations and data

- The goal is up to 60 displayed frames per second. The PS5's simulation and input polling rates stay the same. Interpolation can add latency, and trails and artifacts are possible in motion. When a generated frame is late, the real frame takes priority.
- The maximum this client requests from the console is 1080p SDR. On a 1440p or 4K monitor, spatial upscaling is applied. There is no NVIDIA DLSS and no access to the game engine's depth buffer or motion vectors. HDR is not supported.
- In full screen, the client can temporarily select a refresh rate that is a multiple of 60 Hz on a separate monitor, keeping the resolution. Built-in, mirrored and VRR screens follow the original Framelift logic.
- Pairing data is stored in `~/Library/Application Support/Motion60`. Logs are in `~/Library/Logs/Motion60`. The CSV report contains metrics and modes, with no video, PIN or user identifiers. Settings and records are kept separate from Framelift.

## Source code and testing

The `main` branch is based on [Framelift v1.0.5](https://github.com/talha90a1/framelift/tree/v1.0.5), commit `365013083b3b65240fd9b9a1245aeeff281e4b58`. The archive includes a local Git repository with history up to that commit and an `upstream` remote. To compare: `git diff v1.0.5..HEAD`. The original README is available via `git show v1.0.5:README.md`. The app's SwiftPM target and the executable are still named `Framelift`. Auto-update from the original project is disabled.

On Linux with Swift 6.2, 64 tests of the portable logic passed. A C++ video delivery test also passed under AddressSanitizer and UndefinedBehaviorSanitizer. Reproducing the checks from the project root requires Swift 6, Python 3 and a C++20 compiler.

```sh
python3 scripts/test_portable.py
sh Tests/video_delivery_test.sh asan
```

On a Mac, after building, you can run `xcrun swift test --no-parallel`. The separate GPU filter tests run with `xcrun swift test --filter SharpUpscalingTests`. Harnesses that need a PS5 or a recorded clip show as skipped unless their `FRAMELIFT_*` variables are set. The C and C++ core checks are scripts in `Tests/` (for example `sh Tests/video_delivery_test.sh tsan` or `sh Tests/core_sanitize.sh asan 20 5`); `core_sanitize.sh` and `core_smoke.sh` send a discovery broadcast on the local network. GitHub Actions builds the app and runs the Swift and C core tests on every push to `main` and every pull request. Publishing or uploading the project to GitHub is not required for a local build.

Changes are listed in [CHANGELOG.md](CHANGELOG.md). License: [AGPL-3.0-only](LICENSE). Third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Motion60 is an independent modification. PlayStation, PS5 and DualSense are trademarks of Sony Interactive Entertainment.

# Slipstream · 2.0.1

Slipstream is a PS5 Remote Play client for Apple Silicon Macs. It brings games that run at 30 FPS up to 60 with frame generation, scales the picture to the pixels of your display with MetalFX, and has DualSense support with vibration, adaptive triggers and motion.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/images/home-light.png">
  <img src="docs/images/home-dark.png" alt="The Home screen with a console, a controller and the Play button" width="780">
</picture>

Slipstream was called Motion60 up to version 1.4.1. It is a fork of [Framelift](https://github.com/talha90a1/framelift) by talha90a1, under the same license, the GNU AGPL-3.0. Its data folders keep the earlier name, so an update keeps your consoles, settings and sign-in.

## Features

- **Frame generation.** 30 FPS becomes 60 with Metal Motion, a generator written in Metal, or with Apple ML. Subtitles and the game's interface can be protected.
- **Upscaling.** MetalFX or Sharp, drawn pixel for pixel on 1440p, 4K and built-in displays.
- **Optimization for your Mac.** A check without the PS5 measures frame generation on your Mac and recommends a mode.
- **DualSense.** Vibration, adaptive triggers, touchpad, motion, microphone and button mapping, over USB or Bluetooth. Xbox and other controllers work without the DualSense effects.
- **During a game.** Controls on Esc, a before and after comparison, measured performance, video recording and screenshots.
- **Away from home.** Wake the console and play over the internet with your PlayStation account.
- **English and Russian**, light and dark appearance.

## Install

You need a Mac with Apple Silicon and macOS 26 or later. macOS 27 is recommended.

1. Download `Slipstream-2.0.1-macOS-arm64.dmg` from the [Releases page](https://github.com/devleloper/Slipstream/releases).
2. Open it and drag Slipstream onto Applications. If you have an earlier version there, delete its `Motion60.app`: your data stays.
3. Open it. The app is signed ad hoc and not notarized, so macOS blocks the first launch. Allow it under **System Settings › Privacy & Security › Open Anyway**.

## First game

1. On the PS5, turn on **Settings › System › Remote Play › Enable Remote Play**.
2. Open Slipstream. The setup finds the console on your network. If macOS asks about the local network, allow it.
3. Sign in with the PlayStation account you use on the PS5.
4. On the PS5, open **Remote Play › Link Device** and enter its eight-digit code in Slipstream. Don't share the code with anyone.
5. Connect the DualSense to the Mac over USB or Bluetooth and choose **Play**.

A wired connection for the PS5 helps the most. To add another console later, choose **Stream › Add Console…**.

## Picture profiles

Choose a profile in **Graphics**. **Performance › Optimize for My Mac** measures frame generation and recommends a mode.

| Profile | Stream | Picture on the Mac |
| --- | --- | --- |
| Auto | 1080p60 | MetalFX. Frame generation turns on when the game repeats frames, as 30 FPS games do. On the home network only: over the internet choose Smooth or Quality for these games. |
| Smooth | 1080p30 | 60 FPS with Metal Motion, and MetalFX. |
| Quality | 1080p30 | 60 FPS with Apple ML where the Mac supports it, and MetalFX. Better on small fast objects, with a longer processing time. |
| Low latency | 1080p60 | MetalFX without frame generation. |
| Custom | Your choice | Everything set by hand under **Advanced settings**. |

**Advanced settings › More settings › More modes** has the rest, such as the PS5 picture as is, a 720p stream for a busy Mac and a fixed 2560 × 1440 output. A new stream resolution, frame rate or bitrate applies after reconnecting.

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| Esc | Show or hide the controls during a game |
| ⇧⌘D | Disconnect |
| ⇧⌘O | Performance overlay |
| ⇧⌘G | Frame generation |
| ⇧⌘U | Switch Sharp and MetalFX |
| ⇧⌘B | Compare before and after |
| ⇧⌘R, ⇧⌘S | Record video, save a screenshot |
| ⇧⌘M | Mute the sound |
| ⌘1 – ⌘5, ⌘, | Switch screens, open Settings |

## Controller in the app

Outside a game, the controller also works the app itself. During a game every button goes to the PS5.

| Button | Action |
| --- | --- |
| D-pad or left stick | Move the selection, change a slider |
| ✕ | Select |
| ○ | Back, close |
| L1, R1 | Previous or next screen |

## Measurements

The **Performance** screen shows what was measured during the session, never a target. **Report** has the last 60 seconds and saves them as CSV.

- **Frames per second** counts the frames that reached the display, with source and generated frames apart. Repeats sent by the console count as source frames.
- **Frame pacing** is the time that 95% of the intervals between frames stay within. An even 60 FPS on a 60 Hz display gives about 16.7 ms.
- **Video delay** runs from a frame's arrival at the Mac to the display. The controller, the network and the game's own response come on top.

How the pacing and the generator were tuned, with numbers, is in the [technical report](docs/MOTION60_1.3_REPORT.md).

## Limits

- The PS5 sends at most 1080p at 60 FPS, in SDR. 1440p and 4K are upscaled on the Mac. HDR isn't supported.
- Generated frames make motion smoother. The game still runs and reads the controller at its own rate, and generation can add delay and artifacts around fast objects.
- Pairing keys need the Mac's Secure Enclave, which virtual machines don't have.

## Your data

Slipstream talks to your PS5 and, when you sign in or play over the internet, to PlayStation Network. Play over the internet also asks public STUN servers, among them Google's and Moonlight's, for the address of your network, downloads a list of such servers from GitHub, and may ask your router to open a port. Slipstream has no analytics.

| Data | Place |
| --- | --- |
| Pairing keys and PlayStation sign-in | `~/Library/Application Support/Motion60` |
| Preferences, the list of consoles and the PlayStation account ID | `~/Library/Preferences/local.motion60.ps5.plist` |
| Logs | `~/Library/Logs/Motion60` |
| Recordings and screenshots | `~/Movies/Motion60` |

Pairing keys are sealed with the Secure Enclave and can be read only on the Mac that saved them. After moving to another Mac, remove the console and pair it again. Exported logs leave out keys, account details, names and addresses. Look through them before you share them.

## Build from source

You need [Xcode](https://developer.apple.com/xcode/) with the macOS 26 SDK or later and [Homebrew](https://brew.sh/).

```sh
git clone https://github.com/devleloper/Slipstream.git
cd Slipstream
zsh scripts/install.sh
```

The script installs the missing Homebrew packages, builds the pinned chiaki-ng and Veyra sources and the app, and puts `Slipstream.app` in `~/Applications`. An earlier version is kept beside it. With `--build-only` the app stays in `dist/`.

The versions of the linked Homebrew libraries are pinned in `BREW_LIBRARIES` in `scripts/build_chiaki.sh`. The build stops and names the library if yours differs.

[CONTRIBUTING.md](CONTRIBUTING.md) describes the code layout, the tests and the release steps. To compare with the original project:

```sh
git remote add upstream https://github.com/talha90a1/framelift.git
git fetch upstream --tags
git diff v1.0.5..HEAD
```

## License

[AGPL-3.0-only](LICENSE). Third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), changes in [CHANGELOG.md](CHANGELOG.md). Report security problems as described in [SECURITY.md](SECURITY.md).

PlayStation, PS5 and DualSense are trademarks of Sony Interactive Entertainment. This project isn't affiliated with Sony.

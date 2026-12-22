# Contributing to Slipstream

Slipstream, called Motion60 up to 1.4.1, is a fork of [Framelift 1.0.5](https://github.com/talha90a1/framelift/tree/v1.0.5). The bundle identifier and the data folders keep the name Motion60, and the Swift target and the executable keep the name Framelift: changing them would break updates.

Report problems here, not to Framelift, unless they also happen in the unmodified release.

## Development setup

Build on an Apple Silicon Mac with Xcode and Homebrew. macOS 27 is recommended. The deployment target of 26 is experimental. An actual PS5 is needed to test streaming.

```bash
zsh scripts/install.sh --build-only  # build library dependencies and dist/Slipstream.app
zsh scripts/bundle_app.sh --debug    # rebuild with a debug binary
zsh scripts/bundle_app.sh --install  # rebuild and install in ~/Applications
zsh scripts/bundle_app.sh --name=Slipstream-Test  # build dist/Slipstream-Test.app beside the others
```

The installer detects Xcode. If you need to specify a developer directory for direct Swift commands, use the path of the same Xcode installation.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

## Code layout

Each folder in `Sources/` is a SwiftPM target. A target can only use the targets listed after "uses":

- `FrameliftCore`: the C and C++ Remote Play core on chiaki-ng.
- `RemotePlay`: stream settings, the contracts between modules, diagnostics, the session, video decoding and audio. No AppKit. Uses FrameliftCore.
- `Presentation`: Metal presentation, frame generation, frame pacing, the stream window and the shaders. Uses RemotePlay.
- `Controllers`: game controllers, DualSense feedback and Bluetooth pairing. Uses RemotePlay.
- `Benchmarks`: the `--bench`, `--quality` and `--upscale` modes. Uses RemotePlay and Presentation.
- `Framelift`: the app: windows, settings and the stream coordinator. Uses all of the above. In `Slipstream/`, `Foundation` has the shared controls, colours and text formats, `Hardware` the 3D models, and `Screens` one folder for each screen.

What one target uses from another is declared `package`, not `public`.

## Tests

```bash
xcrun swift build
xcrun swift test --no-parallel
python3 scripts/test_portable.py
```

`--no-parallel` matters: several tests measure time or use the GPU. Tests that need a PS5 or a recorded clip are skipped unless their `FRAMELIFT_*` variables are set.

To look at the screens without a console, set `SLIP_SHOTS` to a folder and run a `Slip…Shots` suite. It saves the screens as PNG files, in both languages. `SLIP_SHOTS_LIGHT=1` draws the light appearance.

The C and C++ core has extra test scripts in `Tests/`:

- `Tests/core_smoke.sh`: builds the core from source and runs a smoke test.
- `Tests/core_sanitize.sh asan|tsan`: runs the loopback session test and the inbox stress test under a sanitizer.
- `Tests/core_fuzz.sh [seconds]`: libFuzzer target for the core. Needs Homebrew LLVM.

## Texts

The interface is written with `L("English text")`. Every text needs a line in both `Sources/Framelift/SlipstreamAssets/en.lproj/Localizable.strings` and `ru.lproj/Localizable.strings`. Status and error messages stay English in the code and in the logs and are translated where they are shown (`SlipMessages`).

## Shaders

The Metal shaders live in `Sources/Presentation/Shaders/*.metal` and are compiled at run time. `Sources/Presentation/ShaderSources.swift` holds an inline copy that the app uses when the shader folder is missing. After you edit a `.metal` file, regenerate it:

```bash
scripts/gen_inline_shaders.sh
```

Commit the `.metal` change and the regenerated `ShaderSources.swift` together. Do not edit `ShaderSources.swift` by hand.

## CI and releases

Open pull requests against `main`. The `build` job in `.github/workflows/build.yml` runs for every pull request and every push to `main`. It builds the app, runs the Swift and C core tests, and keeps the app as a disk image and a ZIP, their checksums and the debug symbols as an artifact for 14 days.

`scripts/make_dmg.sh` packs `dist/Slipstream.app` into the disk image. Its window is `Resources/InstallerTemplate.dmg`. To change the design, edit `Tests/FrameliftTests/SlipInstallerShots.swift`, which draws it with the app's own views, and run `scripts/gen_dmg_layout.py`.

To make a release:

1. Set the version and the build number in `Resources/Info.plist`, the only place the scripts read them from. Update the heading and the download name in `README.md` and date the section in `CHANGELOG.md`. A test compares them.
2. Merge to `main` and wait for the `build` job.
3. Tag the commit as `slipstream-MAJOR.MINOR.PATCH`. Tags up to 2.0.0 start with `motion60-`.
4. Create the GitHub release by hand from the files in the job's artifact, with the text of `.github/RELEASE_NOTES.md` and the changelog section.

## Coding style

- Swift: follow the [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/). Four spaces, no tabs.
- C and C++: match the surrounding file. Four spaces, no tabs, C++20.
- `.editorconfig` sets indentation and line endings. Use an editor that reads it.
- Start new source files with an SPDX line:

  ```swift
  // SPDX-License-Identifier: AGPL-3.0-only
  ```

  New files use `AGPL-3.0-only`. Files ported from another project keep their original SPDX line and copyright notice, and name the source and commit.
- Keep comments short. Write them only for constraints that the code cannot show, such as a hardware quirk, a protocol detail or a measured threshold. Do not narrate history in comments; that belongs in the commit message.
- Do not add new environment variables or hidden flags to change behavior. Add a setting if users need the choice, or pick one behavior.
- Never log keys, PINs, account IDs, tokens or other personal data. Keep log redaction working.

## Proposing changes

- For a large change (a new feature, a new dependency, a change to the frame generation or pacing design), open an issue first so we can agree on the approach.
- Keep pull requests small and focused on one change. Separate refactors from behavior changes.
- Add or update tests in `Tests/FrameliftTests` for changes to logic such as pacing, settings, report building or parsing.
- For performance changes, include before and after numbers. Turn on **Settings › Diagnostics › Debug log**, run the same scene for at least a minute with and without the change, and report the lag and timing lines from `events.log`. Name the Mac, the display and its refresh rate, and the network (Wi-Fi or Ethernet).
- Describe how you tested: which tests you ran and whether you streamed from a real PS5.
- Write commit messages in the imperative mood, with a short summary line.

## Patches to chiaki-ng

Changes to chiaki-ng go in `scripts/patches/` as numbered patch files against the pinned commit. Start each patch with a short header that says what it changes and why, and where it came from if it is ported. If a change is useful upstream, consider sending it to [chiaki-ng](https://github.com/streetpea/chiaki-ng) too.

## License of contributions

Slipstream is licensed under AGPL-3.0-only. By submitting a contribution, you agree that it is licensed under AGPL-3.0-only, or under the license in the SPDX header of the file you change if that file has a different one. You must have the right to submit the code. Do not submit code copied from projects with incompatible licenses.

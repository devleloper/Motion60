## Install

Apple Silicon (M1 or newer). macOS 26 or later.

1. Download `Slipstream-<version>-macOS-arm64.dmg`, open it, and drag Slipstream onto Applications. The ZIP holds the same app. If you have an earlier version there, delete its `Motion60.app`: your consoles, settings and sign-in stay.
2. Open it. The app is signed ad hoc and not notarized, so macOS blocks the first launch: approve it under **System Settings › Privacy & Security › Open Anyway**.
3. Turn on **Settings › System › Remote Play** on the PS5. Slipstream then finds the console on the same network and guides you through pairing.

## Verify or build from source

Run `shasum -a 256 -c Slipstream-<version>-macOS-arm64.dmg.sha256` with the disk image and checksum in the same directory. The ZIP has its own checksum file. The checksum only shows that the download is complete. It does not show who built it: the app has no Developer ID signature and no build attestation. To run code you have checked yourself, build the tagged source with `scripts/install.sh` as described in README.md.

`Slipstream-<version>-macOS-arm64.dSYM.zip` holds the debug symbols for this build, for reading crash reports.

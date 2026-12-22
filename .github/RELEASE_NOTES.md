## Install

Apple Silicon (M1 or newer). macOS 26 or later.

1. Download `Motion60-<version>-macOS-arm64.zip`, unzip it, and move `Motion60.app` to Applications. macOS shows it as Slipstream.
2. Open it. The app is signed ad hoc and not notarized, so macOS blocks the first launch: approve it under **System Settings › Privacy & Security › Open Anyway**.
3. Turn on **Settings › System › Remote Play** on the PS5. Slipstream then finds the console on the same network and guides you through pairing.

## Verify or build from source

Run `shasum -a 256 -c Motion60-<version>-macOS-arm64.zip.sha256` with the ZIP and checksum in the same directory. The checksum only shows that the download is complete. It does not show who built it: the app has no Developer ID signature and no build attestation. To run code you have checked yourself, build the tagged source with `scripts/install.sh` as described in README.md.

`Motion60-<version>-macOS-arm64.dSYM.zip` holds the debug symbols for this build, for reading crash reports.

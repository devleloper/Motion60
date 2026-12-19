#!/bin/zsh
# SPDX-License-Identifier: AGPL-3.0-only
# Build the local Motion60 fork. The SwiftPM executable keeps its upstream name.
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"
CONFIG=release
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --install) INSTALL=1 ;;
    *) print -u2 -- "Usage: scripts/bundle_app.sh [--debug] [--install]"; exit 2 ;;
  esac
done
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { print -u2 -- "Motion60 must be built on an Apple Silicon Mac."; exit 1; }
[[ -d build/chiaki-dist/lib && -d build/chiaki-dist/include/openssl ]] || { print -u2 -- "Dependencies are missing. Run scripts/install.sh --build-only."; exit 1; }
[[ -s Resources/AppIcon.icns ]] || { print -u2 -- "Resources/AppIcon.icns is missing."; exit 1; }
SWIFT_FLAGS=()
[[ "$CONFIG" == release ]] && SWIFT_FLAGS+=(-Xswiftc -gnone)
xcrun swift build -c "$CONFIG" --arch arm64 --product Framelift "${SWIFT_FLAGS[@]}"
BIN_DIR="$(xcrun swift build -c "$CONFIG" --arch arm64 --show-bin-path)"
[[ -x "$BIN_DIR/Framelift" ]] || { print -u2 -- "Built executable not found: $BIN_DIR/Framelift"; exit 1; }
mkdir -p "$ROOT/dist"
STAGE="$(mktemp -d "$ROOT/dist/.motion60-bundle.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Motion60.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Framelift" "$APP/Contents/MacOS/Framelift"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
cp -R licenses "$APP/Contents/Resources/"
cp -R Sources/Framelift/Render/Shaders "$APP/Contents/Resources/"
cp Sources/Framelift/App/DualSensePairing.usdz "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/Framelift")"
[[ "$ARCHS" == arm64 ]] || { print -u2 -- "Expected arm64, got $ARCHS."; exit 1; }
NON_SYSTEM_LIBS=$(otool -L "$APP/Contents/MacOS/Framelift" | awk 'NR>1 {print $1}' | grep -vE '^(/System/|/usr/lib/|@rpath/libswift)' || true)
if [[ -n "$NON_SYSTEM_LIBS" ]]; then
  print -u2 -- "The app has unbundled runtime dependencies:"
  print -u2 -r -- "$NON_SYSTEM_LIBS"
  exit 1
fi
plutil -lint "$APP/Contents/Info.plist" >/dev/null
# Ad-hoc signing supports a local build; it is not Apple notarization.
codesign --force --sign "${MOTION60_SIGN_IDENTITY:--}" --entitlements Resources/Framelift.entitlements "$APP"
codesign --verify --deep --strict "$APP"
FINAL="$ROOT/dist/Motion60.app"
[[ ! -L "$FINAL" ]] || { print -u2 -- "Refusing to replace a symbolic link: $FINAL"; exit 1; }
rm -rf "$FINAL"
mv "$APP" "$FINAL"
print -- "Built $FINAL ($CONFIG)."
if (( INSTALL )); then
  /bin/zsh "$ROOT/scripts/install_app.sh" "$FINAL"
fi

#!/bin/zsh
# SPDX-License-Identifier: AGPL-3.0-only
# Build Slipstream, a fork of Framelift. The SwiftPM executable keeps its upstream name.
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"
CONFIG=release
INSTALL=0
# The file name only: the installer and the release workflow expect Slipstream.app.
NAME=Slipstream
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --install) INSTALL=1 ;;
    --name=*) NAME="${arg#--name=}" ;;
    *) print -u2 -- "Usage: scripts/bundle_app.sh [--debug] [--install] [--name=Slipstream]"; exit 2 ;;
  esac
done
[[ "$NAME" =~ '^[A-Za-z0-9-]+$' ]] || { print -u2 -- "The name may contain letters, digits and hyphens only."; exit 2; }
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { print -u2 -- "Slipstream must be built on an Apple Silicon Mac."; exit 1; }
[[ -d build/chiaki-dist/lib && -d build/chiaki-dist/include/openssl ]] || { print -u2 -- "Dependencies are missing. Run scripts/install.sh --build-only."; exit 1; }
for icon in Resources/AppIcon.icon/icon.json Resources/AppIcon.icns; do
  [[ -s "$icon" ]] || { print -u2 -- "$icon is missing."; exit 1; }
done
xcrun swift build -c "$CONFIG" --arch arm64 --product Framelift
BIN_DIR="$(xcrun swift build -c "$CONFIG" --arch arm64 --show-bin-path)"
[[ -x "$BIN_DIR/Framelift" ]] || { print -u2 -- "Built executable not found: $BIN_DIR/Framelift"; exit 1; }
mkdir -p "$ROOT/dist"
STAGE="$(mktemp -d "$ROOT/dist/.slipstream-bundle.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Slipstream.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Framelift" "$APP/Contents/MacOS/Framelift"
if [[ "$CONFIG" == release ]]; then
  # Crash reports are symbolicated from the dSYM; the shipped binary drops the debug map and its build paths.
  dsymutil "$APP/Contents/MacOS/Framelift" -o "$STAGE/Slipstream.app.dSYM"
  strip -S "$APP/Contents/MacOS/Framelift"
fi
cp Resources/Info.plist "$APP/Contents/Info.plist"
if xcrun --find actool >/dev/null 2>&1; then
  # The Icon Composer document becomes Assets.car (Liquid Glass, dark, tinted, clear) and a flat AppIcon.icns.
  # The path is absolute because actool may resolve a relative one against another folder.
  xcrun actool "$ROOT/Resources/AppIcon.icon" --compile "$APP/Contents/Resources" --app-icon AppIcon \
    --platform macosx --target-device mac --minimum-deployment-target 26.0 \
    --output-partial-info-plist "$STAGE/icon.plist" --output-format human-readable-text --errors --warnings >&2
  # actool also succeeds when it finds no icon of that name.
  for icon in Assets.car AppIcon.icns; do
    [[ -s "$APP/Contents/Resources/$icon" ]] || { print -u2 -- "actool did not make $icon."; exit 1; }
  done
else
  # The Command Line Tools have no actool: use the flat icon exported from the same document.
  print -u2 -- "actool needs the full Xcode; the app gets the flat icon without Liquid Glass."
  cp Resources/AppIcon.icns "$APP/Contents/Resources/"
fi
cp -R Resources/ru.lproj Resources/en.lproj "$APP/Contents/Resources/"
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
cp -R licenses "$APP/Contents/Resources/"
# One SwiftPM resource bundle per target that has resources; the app looks them up in Contents/Resources.
cp -R "$BIN_DIR"/Framelift_*.bundle "$APP/Contents/Resources/"
SLIPSTREAM=Framelift_Framelift.bundle/Contents/Resources/SlipstreamAssets
for resource in Framelift_Presentation.bundle/Contents/Resources/Shaders \
  $SLIPSTREAM/Models/Console.usdz $SLIPSTREAM/Models/Gamepad.usdz $SLIPSTREAM/Models/Console.jpg $SLIPSTREAM/Icons/Brand.svg $SLIPSTREAM/Images/pad.jpg $SLIPSTREAM/Images/phase_light.png $SLIPSTREAM/Images/phase_dark.png $SLIPSTREAM/Images/pad_light.png $SLIPSTREAM/Models/Console_light.png \
  $SLIPSTREAM/ru.lproj/Localizable.strings $SLIPSTREAM/en.lproj/Localizable.strings; do
  [[ -e "$APP/Contents/Resources/$resource" ]] || { print -u2 -- "Resource missing from the app: $resource"; exit 1; }
done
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
# Ad-hoc signing supports a local build. Notarization would also need a Developer ID identity, the hardened
# runtime and its entitlements (microphone, Apple Events), none of which this script sets up.
codesign --force --sign "${SLIPSTREAM_SIGN_IDENTITY:-${MOTION60_SIGN_IDENTITY:--}}" --entitlements Resources/Framelift.entitlements "$APP"
codesign --verify --deep --strict "$APP"
FINAL="$ROOT/dist/$NAME.app"
[[ ! -L "$FINAL" ]] || { print -u2 -- "Refusing to replace a symbolic link: $FINAL"; exit 1; }
rm -rf "$FINAL"
mv "$APP" "$FINAL"
# A dSYM left from an earlier build would not match this binary, so it is removed even when this build makes none.
[[ ! -L "$FINAL.dSYM" ]] || { print -u2 -- "Refusing to replace a symbolic link: $FINAL.dSYM"; exit 1; }
rm -rf "$FINAL.dSYM"
[[ ! -d "$STAGE/Slipstream.app.dSYM" ]] || mv "$STAGE/Slipstream.app.dSYM" "$FINAL.dSYM"
print -- "Built $FINAL ($CONFIG)."
if (( INSTALL )); then
  /bin/zsh "$ROOT/scripts/install_app.sh" "$FINAL"
fi

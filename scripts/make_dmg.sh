#!/bin/zsh
# SPDX-License-Identifier: AGPL-3.0-only
# Pack a built app into a disk image: drag the app onto Applications to install it.
# The window comes from Resources/InstallerTemplate.dmg (scripts/gen_dmg_layout.py).
set -euo pipefail
ROOT="${0:A:h:h}"
(( $# <= 1 )) || { print -u2 -- "Usage: scripts/make_dmg.sh [/path/to/Slipstream.app]"; exit 2; }
APP="${1:-$ROOT/dist/Slipstream.app}"
APP="${APP:A}"
TEMPLATE="$ROOT/Resources/InstallerTemplate.dmg"
[[ -d "$APP/Contents/MacOS" ]] || { print -u2 -- "App bundle not found: $APP. Run scripts/bundle_app.sh first."; exit 1; }
codesign --verify --deep --strict "$APP"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
FINAL="$ROOT/dist/Slipstream-$VERSION-macOS-arm64.dmg"
mkdir -p "$ROOT/dist"
STAGE="$(mktemp -d "$ROOT/dist/.slipstream-dmg.XXXXXX")"
MOUNT="$STAGE/mount"
cleanup() {
  [[ ! -d "$MOUNT" ]] || hdiutil detach -quiet -force "$MOUNT" 2>/dev/null || true
  rm -rf "$STAGE"
}
trap cleanup EXIT
mkdir "$MOUNT"
hdiutil convert -quiet "$TEMPLATE" -format UDRW -o "$STAGE/draft.dmg"
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$MOUNT" "$STAGE/draft.dmg"
ditto "$APP" "$MOUNT/Slipstream.app"
codesign --verify --deep --strict "$MOUNT/Slipstream.app"
hdiutil detach -quiet "$MOUNT" || { sleep 2; hdiutil detach -quiet -force "$MOUNT"; }
hdiutil convert -quiet "$STAGE/draft.dmg" -format ULFO -o "$STAGE/final.dmg"
hdiutil verify -quiet "$STAGE/final.dmg"
mv -f "$STAGE/final.dmg" "$FINAL"
print -- "Built $FINAL."

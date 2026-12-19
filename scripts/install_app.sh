#!/bin/zsh
# SPDX-License-Identifier: AGPL-3.0-only
# Install only after a complete bundle exists; preserve the previous installed build.
set -euo pipefail
[[ $# == 1 ]] || { print -u2 -- "Usage: scripts/install_app.sh /path/to/Motion60.app"; exit 2; }
[[ -d "$1/Contents/MacOS" ]] || { print -u2 -- "App bundle not found: $1"; exit 2; }
SOURCE="${1:A}"
APPS="$HOME/Applications"
DEST="$APPS/Motion60.app"
ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$SOURCE/Contents/Info.plist")
[[ "$ID" == local.motion60.ps5 ]] || { print -u2 -- "This bundle is not Motion60."; exit 1; }
codesign --verify --deep --strict "$SOURCE"
if pgrep -x Framelift >/dev/null 2>&1; then
  print -u2 -- "Quit Motion60 (and Framelift, if open), then run the installer again. Your completed build is in $SOURCE."
  exit 1
fi
mkdir -p "$APPS"
[[ ! -L "$DEST" ]] || { print -u2 -- "Refusing to replace a symbolic link: $DEST"; exit 1; }
if [[ -e "$DEST" ]]; then
  OLD_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null || true)
  [[ "$OLD_ID" == local.motion60.ps5 ]] || { print -u2 -- "An unrelated app already occupies $DEST. Nothing was replaced."; exit 1; }
fi
STAGE="$(mktemp -d "$APPS/.motion60-install.XXXXXX")"
BACKUP=""
cleanup() {
  if [[ -n "$BACKUP" && -d "$BACKUP" && ! -e "$DEST" ]]; then
    mv "$BACKUP" "$DEST" || print -u2 -- "Restore the previous app manually from $BACKUP."
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT
ditto "$SOURCE" "$STAGE/Motion60.app"
codesign --verify --deep --strict "$STAGE/Motion60.app"
if [[ -d "$DEST" ]]; then
  BACKUP="$APPS/Motion60-previous-$(date +%Y%m%d-%H%M%S)-$$.app"
  mv "$DEST" "$BACKUP"
fi
mv "$STAGE/Motion60.app" "$DEST"
print -- "Installed $DEST."
[[ -z "$BACKUP" ]] || print -- "Previous build retained at $BACKUP."
open "$DEST"

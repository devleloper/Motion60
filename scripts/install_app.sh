#!/bin/zsh
# SPDX-License-Identifier: AGPL-3.0-only
# Install only after a complete bundle exists; preserve the previous installed build.
set -euo pipefail
[[ $# == 1 ]] || { print -u2 -- "Usage: scripts/install_app.sh /path/to/Slipstream.app"; exit 2; }
[[ -d "$1/Contents/MacOS" ]] || { print -u2 -- "App bundle not found: $1"; exit 2; }
SOURCE="${1:A}"
APPS="$HOME/Applications"
DEST="$APPS/Slipstream.app"
# Versions up to 2.0.0 were installed under this name. Left in place, it would be a second copy of the same app.
EARLIER="$APPS/Motion60.app"
BUNDLE_ID=local.motion60.ps5
bundle_id() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true }
[[ "$(bundle_id "$SOURCE")" == "$BUNDLE_ID" ]] || { print -u2 -- "This bundle is not Slipstream."; exit 1; }
codesign --verify --deep --strict "$SOURCE"
if pgrep -x Framelift >/dev/null 2>&1; then
  print -u2 -- "Quit Slipstream (and Framelift, if open), then run the installer again. Your completed build is in $SOURCE."
  exit 1
fi
mkdir -p "$APPS"
[[ ! -L "$DEST" ]] || { print -u2 -- "Refusing to replace a symbolic link: $DEST"; exit 1; }
if [[ -e "$DEST" && "$(bundle_id "$DEST")" != "$BUNDLE_ID" ]]; then
  print -u2 -- "An unrelated app already occupies $DEST. Nothing was replaced."
  exit 1
fi
STAGE="$(mktemp -d "$APPS/.slipstream-install.XXXXXX")"
typeset -A BACKUPS  # installed path -> where it was moved
INSTALLED=0
cleanup() {
  local app
  if (( ! INSTALLED )); then
    for app in "${(@k)BACKUPS}"; do
      [[ -d "${BACKUPS[$app]}" && ! -e "$app" ]] || continue
      mv "${BACKUPS[$app]}" "$app" || print -u2 -- "Restore the previous app manually from ${BACKUPS[$app]}."
    done
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT
ditto "$SOURCE" "$STAGE/Slipstream.app"
codesign --verify --deep --strict "$STAGE/Slipstream.app"
for app in "$DEST" "$EARLIER"; do
  # A link or another app under the earlier name isn't ours to move.
  [[ -d "$app" && ! -L "$app" && "$(bundle_id "$app")" == "$BUNDLE_ID" ]] || continue
  backup="${app:r}-previous-$(date +%Y%m%d-%H%M%S)-$$.app"
  BACKUPS[$app]="$backup"
  mv "$app" "$backup"
done
mv "$STAGE/Slipstream.app" "$DEST"
INSTALLED=1
print -- "Installed $DEST."
for backup in "${(@v)BACKUPS}"; do print -- "Previous build retained at $backup."; done
open "$DEST"

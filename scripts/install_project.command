#!/bin/zsh
# SPDX-License-Identifier: AGPL-3.0-only
# This script is also shipped as Install.command alongside the Development folder.
set -euo pipefail
here="${0:A:h}"
source_dir="$here/Development/Github/Framelift"
if [[ ! -d "$source_dir" && -f "$here/install.sh" ]]; then
  source_dir="${here:h}"
fi
case "${1:-}" in
  --help|-h)
    print -r -- "zsh Install.command [--copy-only | --build-only]"
    print -r -- "By default, copies the project to ~/Development/Github, builds it and opens ~/Applications/Slipstream.app."
    exit 0 ;;
  --copy-only|--build-only|'') ;;
  *) print -u2 -- "Unknown option. Use --help."; exit 2 ;;
esac
(( $# <= 1 )) || exit 2
if [[ "${1:-}" != --copy-only ]]; then
  [[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || {
    print -u2 -- "To build, open this file on an Apple Silicon Mac. Terminal must not run under Rosetta."
    exit 1
  }
fi
[[ -s "$source_dir/Package.swift" && -s "$source_dir/scripts/install.sh" && -s "$source_dir/Resources/Info.plist" \
  && -s "$source_dir/Sources/Framelift/FrameliftApp.swift" ]] || {
  print -u2 -- "Slipstream project not found. Unzip the whole archive and keep Install.command next to the Development folder."
  exit 1
}
parent="$HOME/Development/Github"
mkdir -p "$parent"
destination="$parent/Framelift"
if [[ "${source_dir:A}" != "${destination:A}" ]]; then
  if ! mkdir "$destination" 2>/dev/null; then
    [[ -e "$destination" || -L "$destination" ]] || { print -u2 -- "Could not create $destination"; exit 1; }
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$source_dir/Resources/Info.plist")"
    destination="$(mktemp -d "$parent/Slipstream-$version.XXXXXX")"
    print -r -- "The Framelift folder already exists. Saving the project to a separate folder."
  fi
  # Existing directories are never merged or removed. Only project sources are in the ZIP.
  cp -R "$source_dir/." "$destination/"
fi
cd "$destination"
print -r -- "Project: $destination"
print -r -- "Rebuild in this folder: zsh \"$destination/scripts/install.sh\""
[[ "${1:-}" != --copy-only ]] || exit 0
print -r -- "The first build needs the Xcode tools, Homebrew and an internet connection."
exec /bin/zsh "$destination/scripts/install.sh" "$@"

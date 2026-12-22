#!/bin/zsh
# SPDX-License-Identifier: AGPL-3.0-only
# Build on the user's Mac, without administrator changes or publishing source.
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"
BUILD_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --build-only) BUILD_ONLY=1 ;;
    --help|-h) print -- "Usage: scripts/install.sh [--build-only]\nBuild Slipstream; by default install in ~/Applications and open it."; exit 0 ;;
    *) print -u2 -- "Unknown option: $arg"; exit 2 ;;
  esac
done
fail() { print -u2 -r -- "$*"; exit 1; }
[[ "$(uname -s)" == Darwin ]] || fail "Run this installer on your Apple Silicon Mac. This computer is not running macOS."
[[ "$(uname -m)" == arm64 ]] || fail "Open Terminal natively on Apple Silicon, with Run using Rosetta turned off."
OS_VERSION="$(sw_vers -productVersion)"
(( ${OS_VERSION%%.*} >= 26 )) || fail "Slipstream needs macOS 26 or later. This Mac runs $OS_VERSION."
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
print -- "Slipstream $VERSION — native Apple Silicon build. macOS 26 support is experimental."
sdk_usable() {
  local version
  version=$(DEVELOPER_DIR="$1" xcrun --sdk macosx --show-sdk-version 2>/dev/null) || return 1
  [[ -n "$version" ]] && (( ${version%%.*} >= 26 ))
}
if [[ -n "${DEVELOPER_DIR:-}" ]]; then
  sdk_usable "$DEVELOPER_DIR" || fail "DEVELOPER_DIR does not provide a macOS 26+ SDK. Open Xcode once to finish its setup, then try again."
else
  selected=$(xcode-select -p 2>/dev/null || true)
  candidates=()
  if [[ -n "$selected" && "$selected" != */CommandLineTools* ]]; then
    candidates+=("$selected")
  fi
  # Prefer a full Xcode install before falling back to standalone command-line tools.
  candidates+=(/Applications/Xcode.app/Contents/Developer /Applications/Xcode*.app/Contents/Developer(N) "$selected")
  for candidate in "${candidates[@]}"; do
    if [[ -d "$candidate" ]] && sdk_usable "$candidate"; then
      export DEVELOPER_DIR="$candidate"
      break
    fi
  done
  [[ -n "${DEVELOPER_DIR:-}" ]] || fail "Install Xcode 26 or later, open it once to finish setup, and rerun this installer. No system settings were changed."
fi
xcrun --find swift >/dev/null || fail "Swift is missing from the selected developer tools."
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
export MACOSX_DEPLOYMENT_TARGET=26.0
print -- "Developer tools: $DEVELOPER_DIR (macOS SDK $SDK_VERSION)"
if ! command -v brew >/dev/null 2>&1 && [[ -x /opt/homebrew/bin/brew ]]; then
  export PATH="/opt/homebrew/bin:$PATH"
fi
command -v brew >/dev/null 2>&1 || fail "Homebrew is required. Install it from https://brew.sh, then rerun this installer. Homebrew was not installed automatically."
export HOMEBREW_NO_AUTO_UPDATE=1
dependencies=(cmake pkgconf protobuf miniupnpc libevent json-c opus openssl@3)
find_python_formula() {
  brew list --formula --versions | awk '
    $1 ~ /^python(@[0-9.]+)?$/ {
      split($2, version, "."); score = version[1] * 100 + version[2]
      if (name == "" || score > best) { name = $1; best = score }
    }
    END { print name }'
}
python_formula="$(find_python_formula)"
missing=()
for dependency in "${dependencies[@]}"; do
  installed="$(brew list --versions "$dependency" 2>/dev/null || true)"
  [[ -n "$installed" ]] || missing+=("$dependency")
done
[[ -n "$python_formula" ]] || missing+=(python)
if (( ${#missing} )); then
  print -- "Installing missing build dependencies: ${missing[*]}"
  brew install "${missing[@]}"
fi
python_formula="$(find_python_formula)"
[[ -n "$python_formula" ]] || fail "Homebrew Python could not be found after installation."
PYTHON_PREFIX="$(brew --prefix "$python_formula")"
export PATH="$PYTHON_PREFIX/libexec/bin:$PYTHON_PREFIX/bin:$(brew --prefix)/bin:$PATH"
command -v python3 >/dev/null || fail "The installed Homebrew Python is unavailable."
command -v git >/dev/null || fail "Git is unavailable. Complete Xcode setup first."
command -v cmake >/dev/null || fail "CMake was not installed successfully."
patches=(scripts/patches/*.patch(N) scripts/patches/curl/*.patch(N))
fingerprint=$({
  print -r -- "arm64 SDK=$SDK_VERSION deployment=26.0"
  shasum -a 256 scripts/build_chiaki.sh scripts/requirements-build.txt "${patches[@]}"
  brew list --versions "${dependencies[@]}"
  brew list --versions "$python_formula"
  python3 --version
} | shasum -a 256 | awk '{print $1}')
stamp=build/chiaki-dist/.motion60-build-inputs.sha256
rebuild=0
[[ -f "$stamp" && "$(cat "$stamp")" == "$fingerprint" ]] || rebuild=1
for library in chiaki curl protobuf-nanopb jerasure gf_complete opus json-c miniupnpc event event_pthreads ssl crypto; do
  [[ -s "build/chiaki-dist/lib/lib${library}.a" ]] || rebuild=1
done
[[ -s build/chiaki-dist/include/openssl/ssl.h ]] || rebuild=1
if (( rebuild )); then
  print -- "Building pinned Remote Play dependencies. The first build needs an internet connection."
  /bin/zsh "$ROOT/scripts/build_chiaki.sh"
  print -r -- "$fingerprint" > "$stamp"
else
  print -- "Using verified cached Remote Play build inputs."
fi
/bin/zsh "$ROOT/scripts/bundle_app.sh"
if (( BUILD_ONLY )); then
  print -- "Build only: $ROOT/dist/Slipstream.app"
else
  /bin/zsh "$ROOT/scripts/install_app.sh" "$ROOT/dist/Slipstream.app"
fi

#!/bin/zsh
# Builds chiaki-ng's libchiaki (+ bundled deps) for macOS arm64 with Veyra's video-metadata patch.
set -euo pipefail
ROOT="${0:A:h:h}"
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { print -u2 -- "Build Remote Play dependencies on an Apple Silicon Mac."; exit 1; }
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  export DEVELOPER_DIR="$(xcode-select -p)"
fi
CHIAKI="$ROOT/third_party/chiaki-ng"
VEYRA="$ROOT/third_party/veyra"
PIN_CHIAKI="43728af2e639fecb8a7af1cd68c29820a40de973"
PIN_VEYRA="0dac67a0153a0a9881b8b022200d8888dd782107"
# Check out exactly the tested commits; a moving upstream must never change the build silently.
# pin <dir> <url> <sha> [submodules]: fetches only <sha> (shallow) when it is not already there,
# checks it out detached (-f: the patches are re-applied below), and with "submodules" puts every
# submodule at the commit that <sha> records. A checkout already at <sha> keeps its applied patches.
pin() {
  local dir=$1 url=$2 sha=$3 subs=${4:-}
  if [[ ! -d "$dir/.git" ]]; then
    mkdir -p "$dir"; git -C "$dir" init -q; git -C "$dir" remote add origin "$url"
  fi
  if [[ "$(git -C "$dir" rev-parse -q --verify HEAD 2>/dev/null || true)" != "$sha" ]]; then
    git -C "$dir" cat-file -e "$sha^{commit}" 2>/dev/null || git -C "$dir" fetch -q --depth 1 origin "$sha"
    git -C "$dir" checkout -q -f --detach "$sha"
  fi
  if [[ "$subs" == submodules ]]; then
    git -C "$dir" submodule sync -q --recursive
    git -C "$dir" submodule update -q --init --recursive --force --depth 1
    if git -C "$dir" submodule status --recursive | grep -q '^[-+U]'; then
      echo "${dir:t}: submodules do not match $sha" >&2; exit 1
    fi
  fi
  [[ "$(git -C "$dir" rev-parse HEAD)" == "$sha" ]] || { echo "${dir:t}: HEAD is not the pin $sha" >&2; exit 1; }
  echo "${dir:t} at $sha"
}
if [[ -f "$ROOT/SOURCE_REVISIONS.txt" ]]; then
  export GIT_CEILING_DIRECTORIES="$ROOT"
else
  pin "$CHIAKI" https://github.com/streetpea/chiaki-ng.git "$PIN_CHIAKI" submodules
  pin "$VEYRA" https://github.com/Likely7/Veyra-NRVideo.git "$PIN_VEYRA"
fi
apply_patch_to() {
  local dir=$1 patch=$2
  if git -C "$dir" apply -R --check "$patch" 2>/dev/null; then
    echo "${patch:t} already applied"
  else
    git -C "$dir" apply "$patch"
    echo "applied ${patch:t}"
  fi
}
apply_patch_to "$CHIAKI" "$VEYRA/scripts/remoteplay/patches/0002-chiaki-video-metadata.patch"
for P in "$ROOT"/scripts/patches/*.patch(N); do
  apply_patch_to "$CHIAKI" "$P"
done
apply_patch_to "$CHIAKI/third-party/curl" "$ROOT/scripts/patches/curl/0001-initialize-empty-upload-buffer.patch"
[[ -x "$ROOT/.venv/bin/python3" ]] || python3 -m venv "$ROOT/.venv"
"$ROOT/.venv/bin/python3" -m pip --disable-pip-version-check install -q --only-binary :all: --require-hashes \
  -r "$ROOT/scripts/requirements-build.txt"
export PATH="$ROOT/.venv/bin:$PATH"
# Static archives from these kegs are linked into the app, so a Homebrew upgrade must not change them
# silently. After a deliberate upgrade, update the versions here.
typeset -A BREW_LIBRARIES=(
  json-c 0.19
  libevent 2.1.13_1
  miniupnpc 2.3.5
  openssl@3 3.5.9
  opus 1.6.1
)
brew list "${(@k)BREW_LIBRARIES}" >/dev/null 2>&1 || brew install "${(@k)BREW_LIBRARIES}"
for formula expected in "${(@kv)BREW_LIBRARIES}"; do
  # The opt link names the keg whose files are copied below.
  linked="$(brew --prefix "$formula")"
  [[ "${linked:A:t}" == "$expected" ]] || {
    print -u2 -- "Homebrew $formula is ${linked:A:t}, expected $expected. Install $expected or update BREW_LIBRARIES in ${0:t}."
    exit 1
  }
done
SSL="$(brew --prefix openssl@3)"
BREW_PREFIX="$(brew --prefix)"
OPUS="$(brew --prefix opus)"
BUILD="$ROOT/build/chiaki"
rm -rf "$BUILD"
# Pinned C dependencies still use the deprecated OpenSSL EC and macOS Gestalt APIs.
cmake -S "$CHIAKI" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_C_FLAGS="-I$SSL/include -Wno-deprecated-declarations" -DCMAKE_CXX_FLAGS="-I$SSL/include" \
  -DCHIAKI_ENABLE_GUI=OFF -DCHIAKI_ENABLE_CLI=OFF -DCHIAKI_ENABLE_TESTS=OFF -DCHIAKI_ENABLE_FFMPEG_DECODER=OFF \
  -DCHIAKI_ENABLE_PI_DECODER=OFF -DCHIAKI_ENABLE_SETSU=OFF -DCHIAKI_ENABLE_STEAMDECK_NATIVE=OFF \
  -DCHIAKI_ENABLE_STEAM_SHORTCUT=OFF -DCHIAKI_ENABLE_SPEEX=OFF -DCHIAKI_LIB_ENABLE_OPUS=ON \
  -DOpus_INCLUDE_DIRS="$OPUS/include" -DOpus_LIBRARIES="$OPUS/lib/libopus.a" \
  -DCURL_USE_LIBSSH2=OFF -DCURL_USE_LIBPSL=OFF -DUSE_NGHTTP2=OFF -DUSE_LIBIDN2=OFF -DCURL_ZSTD=OFF -DCURL_BROTLI=OFF \
  -DOPENSSL_ROOT_DIR="$SSL" -DCMAKE_PREFIX_PATH="$SSL;$BREW_PREFIX" -DPython_EXECUTABLE="$ROOT/.venv/bin/python3" >/dev/null
cmake --build "$BUILD" --parallel "$(sysctl -n hw.ncpu)" --target chiaki-lib >/dev/null
# Stage headers + static libs where Package.swift expects them.
OUT="$ROOT/build/chiaki-dist"; rm -rf "$OUT"; mkdir -p "$OUT/lib" "$OUT/include" "$OUT/src"
cp -R "$CHIAKI/lib/include/chiaki" "$OUT/include/"
cp -R "$SSL/include/openssl" "$OUT/include/"
# Keep the tested source with cached archives so sanitizer checks also run on CI cache hits.
cp "$CHIAKI/lib/src/reorderqueue.c" "$OUT/src/"
cp "$BUILD/lib/include/chiaki/"*.h "$OUT/include/chiaki/" 2>/dev/null || true
find "$BUILD" -name "*.a" -exec cp {} "$OUT/lib/" \;
for l in opus json-c event miniupnpc; do
  LIB_PREFIX="$(brew --prefix "${l/event/libevent}")"
  archives=("$LIB_PREFIX/lib/lib${l}"*.a(N))
  (( ${#archives} )) || { print -u2 -- "Missing static libraries for $l in $LIB_PREFIX."; exit 1; }
  cp "${archives[@]}" "$OUT/lib/"
done
cp "$SSL/lib/libcrypto.a" "$SSL/lib/libssl.a" "$OUT/lib/"
ls "$OUT/lib"
# Every object must have been compiled against OpenSSL 3 headers (the app links libcrypto 3).
if [[ -n "$(find "$BUILD" -name '*.o.d' -exec grep -l 'Cellar/openssl@4' {} +)" ]]; then
  print -u2 -- "ERROR: OpenSSL 4 headers leaked into build"
  exit 1
fi
echo "chiaki build OK"

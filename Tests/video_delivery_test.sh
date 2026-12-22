#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
MODE=${1:-plain}
case "$MODE" in
    plain) SAN="" ;;
    asan) SAN="-fsanitize=address,undefined -fno-sanitize-recover=undefined" ;;
    tsan) SAN="-fsanitize=thread" ;;
    *) echo "usage: $0 [plain|asan|tsan]" >&2; exit 2 ;;
esac
OUT="build/video_delivery_$MODE"
mkdir -p "$OUT"
if [ "$(uname -s)" = Darwin ]; then
    # clang++ called by path finds the C++ headers only through an explicit SDK.
    CXX="$(xcrun --find clang++)"
    SYSROOT="-isysroot $(xcrun --show-sdk-path)"
else
    CXX="${CXX:-c++}"
    SYSROOT=""
fi
"$CXX" -std=c++20 -pthread -g -O1 -fno-omit-frame-pointer $SAN $SYSROOT \
    -ISources/FrameliftCore -ISources/FrameliftCore/RemotePlay/include \
    Tests/video_delivery_test.cpp Sources/FrameliftCore/RemotePlay/SessionInbox.cpp \
    Sources/FrameliftCore/RemotePlay/VideoIngress.cpp Sources/FrameliftCore/RemotePlay/AnnexB.cpp \
    Sources/FrameliftCore/RemotePlay/Timeline.cpp Sources/FrameliftCore/RemotePlay/Validation.cpp \
    -o "$OUT/video_delivery_test"
export ASAN_OPTIONS=${ASAN_OPTIONS:-detect_leaks=0:halt_on_error=1}
export UBSAN_OPTIONS=${UBSAN_OPTIONS:-print_stacktrace=1:halt_on_error=1}
export TSAN_OPTIONS=${TSAN_OPTIONS:-halt_on_error=1:second_deadlock_stack=1}
"$OUT/video_delivery_test"

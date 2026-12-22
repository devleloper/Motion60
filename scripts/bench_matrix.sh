#!/bin/zsh
# Slipstream on-screen benchmark matrix (no PS5 needed). Run with the Mac unlocked and the target
# display awake; it keeps the display on while it runs. ~12 min (add --long for the 30-min run).
# Exits 1 when any run misses its targets or does not finish.
#   zsh scripts/bench_matrix.sh [--long] [OUT_DIR]
set -euo pipefail
ROOT=${0:A:h:h}
APP=$ROOT/dist/Slipstream.app
BIN=$APP/Contents/MacOS/Framelift
LONG=0
[[ ${1:-} == --long ]] && { LONG=1; shift }
# Two steps: zsh turns the '-' of a literal inside a nested ${${1:-...}:A} into its internal dash token.
OUT=${1:-$ROOT/bench-results/$(date +%Y%m%d-%H%M%S)}
OUT=${OUT:A}
mkdir -p $OUT
# Always rebuild: a bundle left over from an older checkout would otherwise be measured silently.
zsh $ROOT/scripts/bundle_app.sh
plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" $APP/Contents/Info.plist }
{
  print -r -- "commit   $(git -C $ROOT describe --always --dirty 2>/dev/null || print unknown)"
  print -r -- "version  $(plist_value CFBundleShortVersionString) ($(plist_value CFBundleVersion))"
  print -r -- "binary   sha256 $(shasum -a 256 $BIN | cut -d' ' -f1)"
  print -r -- "macOS    $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
  pmset -g therm
} | tee $OUT/build.txt
caffeinate -d -i -w $$ &
failed=()
# `open` returns its own status, so run the executable itself to get 0 (pass) or 3 (missed targets).
run() {
  local name=$1; shift
  print "== $name"
  $BIN --bench --seconds 30 --out $OUT/$name "$@" || failed+=($name)
}
run balanced-metal     --mode balanced --scene mixed --interp metal
run balanced-apple     --mode balanced --scene mixed --interp apple
run quality-4k         --mode quality  --scene mixed
run lowlatency-60      --mode lowLatency --scene mixed --cadence native60
run auto-repeated60    --mode auto --scene mixed --cadence repeated60
run native-direct      --mode native --scene mixed --cadence native60
run direct-30          --mode balanced --scene mixed --generate 0
run jitter-8ms         --mode balanced --scene mixed --jitter-ms 8
run loss-1pct          --mode balanced --scene mixed --loss 0.01 --burst 0.02
run hud-race           --mode balanced --scene hud
run lock60-compare     --mode balanced --scene mixed --lock60 1
if (( LONG )); then
  run stability-30min  --mode balanced --scene mixed --seconds 1800
fi
print "Results: $OUT"
if (( ${#failed} )); then
  print -u2 -- "Missed targets or did not finish: ${failed[*]}"
  exit 1
fi

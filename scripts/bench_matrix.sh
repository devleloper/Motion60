#!/bin/zsh
# Motion60 on-screen benchmark matrix (no PS5 needed). Run with the Mac unlocked and the target
# display awake; it keeps the display on while it runs. ~12 min (add --long for the 30-min run).
#   zsh scripts/bench_matrix.sh [--long] [OUT_DIR]
set -euo pipefail
ROOT=${0:A:h}/..
APP=$ROOT/dist/Motion60.app
LONG=0
[[ ${1:-} == --long ]] && { LONG=1; shift }
OUT=${${1:-$ROOT/bench-results/$(date +%Y%m%d-%H%M%S)}:A}
mkdir -p $OUT
[[ -d $APP ]] || zsh $ROOT/scripts/bundle_app.sh
caffeinate -d -i -w $$ &
run() {
  local name=$1; shift
  print "== $name"
  open -W -n $APP --args --bench --seconds 30 --out $OUT/$name "$@"
  sed -n 5,9p $OUT/$name/summary.txt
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
  print "== stability-30min"
  open -W -n $APP --args --bench --mode balanced --scene mixed --seconds 1800 --out $OUT/stability-30min
  sed -n 5,9p $OUT/stability-30min/summary.txt
fi
print "Results: $OUT"

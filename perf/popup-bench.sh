#!/bin/bash
# popup-bench.sh <Stats.app> [seconds] [modules...]
# Launches the given Stats build with --perf-hooks, then measures idle cost and the cost of
# each module's popup while it is open. Quits any running Stats first.
set -euo pipefail
APP="$1"; SECS="${2:-30}"; shift 2 || true
MODULES=("${@:-CPU RAM GPU Disk Network}")
MODULES=(${MODULES[@]})
DIR="$(cd "$(dirname "$0")" && pwd)"
cputime() { # seconds of CPU used by the given pids (0 when none)
  [ $# -eq 0 ] && { echo 0; return; }
  { ps -o time= -p "$@" 2>/dev/null || true; } | awk -F'[:.]' '{t+=$1*60+$2+$3/100} END{printf "%.2f", t+0}'
}
[ -x "$DIR/cpumeter" ] || cc -O2 -o "$DIR/cpumeter" "$DIR/cpumeter.c"
[ -x "$DIR/postnote" ] || cc -O2 -framework CoreFoundation -o "$DIR/postnote" "$DIR/postnote.c"

osascript -e 'quit app "Stats"' >/dev/null 2>&1 || true
pkill -x Stats >/dev/null 2>&1 || true
sleep 2
open -n "$APP" --args --perf-hooks
sleep 25
PID=$(pgrep -nx Stats)
echo "pid $PID  app $APP"
printf "%-8s " idle; "$DIR/cpumeter" "$PID" "$SECS"
for m in "${MODULES[@]}"; do
  "$DIR/postnote" eu.exelban.Stats.perf.togglePopup "$m=1"
  sleep 4
  # a streaming `top` is setuid root and only charged to Stats when it exits, so read its CPU time through ps
  LIVE=$(pgrep -P "$PID" -x top || true)
  T0=$(cputime $LIVE)
  printf "%-8s " "$m"; "$DIR/cpumeter" "$PID" "$SECS" | tr -d '\n'
  T1=$(cputime $LIVE)
  awk -v a="$T0" -v b="$T1" -v s="$SECS" 'BEGIN{printf " live_top_ms/s=%.2f\n", (b-a)*1000/s}' 
  "$DIR/postnote" eu.exelban.Stats.perf.togglePopup "$m=0"
  sleep 4
done
printf "%-8s " idle2; "$DIR/cpumeter" "$PID" "$SECS"

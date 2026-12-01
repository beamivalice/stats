#!/bin/bash
# popup-bench.sh <Stats.app> [seconds] [modules...]
# Launches the given Stats build with --perf-hooks, then measures idle cost and the cost of
# each module's popup while it is open (including live persistent `nettop` via cpumeter and
# live setuid `top` via ps). Quits any running Stats first.
set -euo pipefail
APP="$1"; SECS="${2:-30}"; shift 2 || true
if [ $# -gt 0 ]; then
  MODULES=("$@")
else
  MODULES=(CPU RAM GPU Disk Network Sensors)
fi
SETTLE="${SETTLE:-25}"
DIR="$(cd "$(dirname "$0")" && pwd)"

descendants_named() { # <root-pid> <exec-name> -> newline-separated descendant PIDs
  local root="$1" name="$2"
  ps -axo pid=,ppid=,comm= 2>/dev/null | awk -v root="$root" -v name="$name" '
    {
      pid=$1; ppid=$2;
      sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "");
      cmd=$0; sub(/^.*\//, "", cmd); sub(/[[:space:]]+$/, "", cmd);
      parent[pid]=ppid; comm[pid]=cmd; pids[NR]=pid;
    }
    END {
      for (i=1; i<=NR; i++) {
        p=pids[i];
        if (comm[p] != name) continue;
        cur=parent[p];
        while (cur > 1) {
          if (cur == root) { print p; break; }
          cur=parent[cur];
        }
      }
    }'
}

pid_cputimes() { # <pid...> -> lines of "<pid> <seconds>"
  [ $# -eq 0 ] && return 0
  { ps -o pid=,time= -p "$@" 2>/dev/null || true; } | awk '
    {
      n=split($2, a, ":");
      if (n == 3) s = a[1]*3600 + a[2]*60 + a[3];
      else s = a[1]*60 + a[2];
      printf "%s %.4f\n", $1, s;
    }'
}

measure() { # <label>
  local label="$1"
  local live_nettop=() live_top=() p
  while IFS= read -r p; do if [ -n "$p" ]; then live_nettop+=("$p"); fi; done < <(descendants_named "$PID" nettop)
  while IFS= read -r p; do if [ -n "$p" ]; then live_top+=("$p"); fi; done < <(descendants_named "$PID" top)

  local t0="" t1="" line live_top_ms
  if [ ${#live_top[@]} -gt 0 ]; then
    t0=$(pid_cputimes "${live_top[@]}")
  fi
  if [ ${#live_nettop[@]} -gt 0 ]; then
    line=$("$DIR/cpumeter" "$PID" "$SECS" "${live_nettop[@]}")
  else
    line=$("$DIR/cpumeter" "$PID" "$SECS")
  fi
  if [ ${#live_top[@]} -gt 0 ]; then
    t1=$(pid_cputimes "${live_top[@]}")
  fi

  live_top_ms=$(awk -v s="$SECS" 'BEGIN {
    t0 = ARGV[1]; t1 = ARGV[2]; ARGC = 1;
    n0 = split(t0, a0, "\n");
    for (i=1; i<=n0; i++) { if (split(a0[i], f, " ") == 2) m0[f[1]] = f[2]+0; }
    n1 = split(t1, a1, "\n");
    dt = 0;
    for (i=1; i<=n1; i++) {
      if (split(a1[i], f, " ") == 2 && (f[1] in m0)) {
        d = (f[2]+0) - m0[f[1]];
        if (d > 0) dt += d;
      }
    }
    printf "%.2f", dt * 1000.0 / s;
  }' "$t0" "$t1")

  # Rewrite line so live_top_ms/s is included right after live_ms/s and folded into total_ms/s
  awk -v label="$label" -v ltop="$live_top_ms" 'BEGIN {
    line = ARGV[1]; ARGC = 1;
    n = split(line, tok, /[[:space:]]+/);
    for (i=1; i<=n; i++) {
      if (split(tok[i], kv, "=") == 2) vals[kv[1]] = kv[2];
    }
    tot = (vals["self_ms/s"]+0) + (vals["child_ms/s"]+0) + (vals["live_ms/s"]+0) + (ltop+0);
    printf "%-8s self_ms/s=%s child_ms/s=%s live_ms/s=%s live_top_ms/s=%.2f total_ms/s=%.2f wakeups/s=%s energy_mJ/s=%s footprint_MB=%s peak_MB=%s\n", \
      label, vals["self_ms/s"], vals["child_ms/s"], vals["live_ms/s"], ltop+0, tot, \
      vals["wakeups/s"], vals["energy_mJ/s"], vals["footprint_MB"], vals["peak_MB"];
  }' "$line"
}

[ -x "$DIR/cpumeter" ] || cc -O2 -o "$DIR/cpumeter" "$DIR/cpumeter.c"
[ -x "$DIR/postnote" ] || cc -O2 -framework CoreFoundation -o "$DIR/postnote" "$DIR/postnote.c"

osascript -e 'quit app "Stats"' >/dev/null 2>&1 || true
sleep 1
pkill -x Stats >/dev/null 2>&1 || true
sleep 1
open -n "$APP" --args --perf-hooks
sleep "$SETTLE"
PID=$(pgrep -nx Stats)
echo "pid $PID  app $APP"
measure idle
for m in "${MODULES[@]}"; do
  "$DIR/postnote" eu.exelban.Stats.perf.togglePopup "$m=1"
  sleep 4
  measure "$m"
  "$DIR/postnote" eu.exelban.Stats.perf.togglePopup "$m=0"
  sleep 4
done
measure idle2

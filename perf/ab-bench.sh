#!/bin/bash
# ab-bench.sh <A.app> <B.app> [rounds] [seconds] [modules...]: alternate popup-bench runs of two builds
# and print median total CPU (self + reaped children + live nettop + live top), wakeups/s, and footprint/peak MB
# per state, so machine-load noise affects both builds equally.
set -uo pipefail
A="$1"; B="$2"; ROUNDS="${3:-3}"; SECS="${4:-15}"
shift 4 || true
EXTRA_MODS=("$@")
DIR="$(cd "$(dirname "$0")" && pwd)"; OUT="${TMPDIR:-/tmp}/stats-ab-$$"; mkdir -p "$OUT"
for r in $(seq "$ROUNDS"); do
  if [ ${#EXTRA_MODS[@]} -gt 0 ]; then
    "$DIR/popup-bench.sh" "$A" "$SECS" "${EXTRA_MODS[@]}" > "$OUT/A-$r.txt" 2>&1
    "$DIR/popup-bench.sh" "$B" "$SECS" "${EXTRA_MODS[@]}" > "$OUT/B-$r.txt" 2>&1
  else
    "$DIR/popup-bench.sh" "$A" "$SECS" > "$OUT/A-$r.txt" 2>&1
    "$DIR/popup-bench.sh" "$B" "$SECS" > "$OUT/B-$r.txt" 2>&1
  fi
done
python3 - "$OUT" "$ROUNDS" <<'PY'
import re, sys, statistics, glob

out, rounds = sys.argv[1], int(sys.argv[2])

def load(tag):
    data = {}
    for f in sorted(glob.glob(f"{out}/{tag}-*.txt")):
        for line in open(f):
            m = re.match(r'^(\w+)\s+(.*self_ms/s=.*)', line)
            if not m:
                continue
            state = m.group(1)
            kv = {k: float(v) for k, v in re.findall(r'(\S+?)=([\d.]+)', m.group(2))}
            if 'self_ms/s' not in kv:
                continue
            total = kv['self_ms/s'] + kv.get('child_ms/s', 0.0) + kv.get('live_ms/s', 0.0) + kv.get('live_top_ms/s', 0.0)
            data.setdefault(state, []).append({
                'total': total,
                'self': kv['self_ms/s'],
                'wakeups': kv.get('wakeups/s', 0.0),
                'footprint': kv.get('footprint_MB', 0.0),
                'peak': kv.get('peak_MB', 0.0),
            })
    return data

def pct(a, b):
    return f"{100*(b-a)/a:+6.1f}%" if a > 0 else "    n/a"

a, b = load("A"), load("B")
print(f"Median over {rounds} round(s):")
print(f"{'state':8} | {'A tot':>6} {'B tot':>6} {'chg':>7} | {'A self':>6} {'B self':>6} | {'A wk/s':>6} {'B wk/s':>6} {'chg':>7} | {'A MB':>5} {'B MB':>5} {'chg':>7} | {'A pk':>5} {'B pk':>5}")
print("-" * 105)
for k in a:
    if k not in b:
        continue
    med = lambda rows, f: statistics.median(x[f] for x in rows)
    at, bt = med(a[k], 'total'), med(b[k], 'total')
    asf, bsf = med(a[k], 'self'), med(b[k], 'self')
    aw, bw = med(a[k], 'wakeups'), med(b[k], 'wakeups')
    af, bf = med(a[k], 'footprint'), med(b[k], 'footprint')
    ap, bp = med(a[k], 'peak'), med(b[k], 'peak')
    print(f"{k:8} | {at:6.1f} {bt:6.1f} {pct(at,bt)} | {asf:6.1f} {bsf:6.1f} | {aw:6.1f} {bw:6.1f} {pct(aw,bw)} | {af:5.1f} {bf:5.1f} {pct(af,bf)} | {ap:5.1f} {bp:5.1f}")
print("raw runs:", out)
PY

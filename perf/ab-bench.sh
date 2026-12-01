#!/bin/bash
# ab-bench.sh <A.app> <B.app> [rounds] [seconds]: alternate popup-bench runs of two builds and print the median
# total CPU (self + reaped children + streaming top) per state, so machine-load noise affects both builds equally.
set -uo pipefail
A="$1"; B="$2"; ROUNDS="${3:-3}"; SECS="${4:-15}"
DIR="$(cd "$(dirname "$0")" && pwd)"; OUT="${TMPDIR:-/tmp}/stats-ab-$$"; mkdir -p "$OUT"
for r in $(seq "$ROUNDS"); do
  "$DIR/popup-bench.sh" "$A" "$SECS" > "$OUT/A-$r.txt" 2>&1
  "$DIR/popup-bench.sh" "$B" "$SECS" > "$OUT/B-$r.txt" 2>&1
done
python3 - "$OUT" "$ROUNDS" <<'PY'
import re,sys,statistics,glob
out,rounds=sys.argv[1],int(sys.argv[2])
def load(tag):
    data={}
    for f in sorted(glob.glob(f"{out}/{tag}-*.txt")):
        for line in open(f):
            m=re.match(r'^(\w+)\s+self_ms/s=([\d.]+) child_ms/s=([\d.]+).*?footprint_MB=([\d.]+)(?:.*live_top_ms/s=([\d.]+))?',line)
            if not m: continue
            total=float(m[2])+float(m[3])+float(m[5] or 0)
            data.setdefault(m[1],[]).append((total,float(m[2]),float(m[4])))
    return data
a,b=load("A"),load("B")
print(f"{'state':8} {'A total':>9} {'B total':>9} {'change':>8}   {'A self':>7} {'B self':>7}   (median ms CPU/s over {rounds} rounds)")
for k in a:
    if k not in b: continue
    at=statistics.median(x[0] for x in a[k]); bt=statistics.median(x[0] for x in b[k])
    asf=statistics.median(x[1] for x in a[k]); bsf=statistics.median(x[1] for x in b[k])
    print(f"{k:8} {at:9.1f} {bt:9.1f} {100*(bt-at)/at:7.0f}%   {asf:7.1f} {bsf:7.1f}")
print("raw runs:", out)
PY

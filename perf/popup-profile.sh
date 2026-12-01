#!/bin/bash
# popup-profile.sh <module> [seconds]: open a popup on the running --perf-hooks Stats, sample it, close it,
# and print the hottest Stats-owned frames (inclusive sample counts).
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"; M="$1"; S="${2:-8}"
PID=$(pgrep -nx Stats); OUT="${TMPDIR:-/tmp}/stats-profile-$M.txt"
"$DIR/postnote" eu.exelban.Stats.perf.togglePopup "$M=1"; sleep 3
sample "$PID" "$S" -file "$OUT" >/dev/null 2>&1
"$DIR/postnote" eu.exelban.Stats.perf.togglePopup "$M=0"
python3 - "$OUT" <<'PY'
import re,sys,collections
c=collections.Counter()
for l in open(sys.argv[1]):
    m=re.search(r'[+!:| ]\s*(\d+) (.+?)  \(in (Kit|Stats|CPU|RAM|GPU|Disk|Net|Sensors|Battery|Clock|Bluetooth|Remote)\)',l)
    if m:
        n=re.sub(r'\s+\+\s*\d+.*','',m.group(2)).strip()[:100]
        if n in ('main','specialized static AppDelegate.main()','<deduplicated_symbol>'): continue
        c[(n,m.group(3))]+=int(m.group(1))
for (n,b),v in c.most_common(22): print(f'{v:6} [{b}] {n}')
PY

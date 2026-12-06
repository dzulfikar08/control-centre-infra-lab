#!/usr/bin/env bash
# Main -> backup control centre failover. "Site loss" = freeze the MAIN worker node
# (docker pause: no clean shutdown, TCP peers just go silent, like a power or WAN loss).
# Measures: time until the backup front-end leads, and the gap in fresh SCADA data on the HMI.
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
OUT=${OUT:-/tmp/ccl-failover.log}; : > "$OUT"
probe() { python3 scripts/probe.py; }
NODE=$(kubectl get nodes -l ccl/site=main -o name | cut -d/ -f2)
echo "before: $(probe)"
read -r _ site _ _ <<< "$(probe)"
[ "$site" = main ] || { echo "leader is not on main site ($site); run 'make failback' first"; exit 1; }
T0=$(date +%s.%N)
echo "# $(date +%T) SITE LOSS: docker pause $NODE (main control centre)" | tee -a "$OUT"
docker pause "$NODE" >/dev/null
took="" fresh=""
for i in $(seq 1 240); do
  line=$(probe); read -r ts site age hb <<< "$line"
  rel=$(python3 -c "print(f'{$ts-$T0:6.1f}')" 2>/dev/null || echo "?")
  echo "t+${rel}s leader=$site data_age=${age}s" >> "$OUT"
  if [ "$site" = backup ] && [ -z "$took" ]; then took=$rel; echo "# backup became leader at t+$rel s" | tee -a "$OUT"; fi
  if [ -n "$took" ] && [ "$age" != "-" ] && python3 -c "import sys; sys.exit(0 if $age < 3 else 1)"; then fresh=$rel
     echo "# fresh data on HMI again at t+$rel s" | tee -a "$OUT"; break; fi
  sleep 0.5
done
sleep 2; echo "after: $(probe)" | tee -a "$OUT"
kubectl get pods -n ccl-control -o wide --no-headers | awk '{print "  ", $1, $3, $7}' | tee -a "$OUT"
record failover leader_takeover_s "$took" s "main site frozen (docker pause)"
record failover data_gap_s "$fresh" s "time from site loss until HMI data age < 3 s"
echo "RESULT: backup leader after ${took}s, fresh data after ${fresh}s"

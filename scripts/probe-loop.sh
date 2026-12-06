#!/usr/bin/env bash
# probe the HMI every second for N seconds -> file (each probe = HMI -> FE -> NEW mTLS connection to the historian)
cd "$(dirname "$0")/.."
end=$(( $(date +%s) + ${1:-600} )); out=${2:-/tmp/ccl-probe.log}
while [ "$(date +%s)" -lt $end ]; do python3 scripts/probe.py >> "$out"; sleep 1; done

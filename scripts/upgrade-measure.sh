#!/usr/bin/env bash
# Upgrade the site to TAG via GitOps while probing the HMI every 0.25 s. LABEL names the run.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
TAG=$1 LABEL=$2 OUT=/tmp/ccl-upgrade-$2.jsonl
python3 tools/upgrade_probe.py 400 $OUT & P=$!
sleep 5
TAG=$TAG scripts/upgrade-gitops.sh | grep -E 'GITOPS|all workloads|HMI live'
sleep 20; kill $P 2>/dev/null; wait $P 2>/dev/null || true
python3 tools/upgrade_probe.py --summary $OUT | tee docs/screenshots/07-upgrade-$LABEL.txt

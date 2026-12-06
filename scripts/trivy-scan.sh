#!/usr/bin/env bash
# Offline (air-gapped) vulnerability scan of an image with the lab's own Trivy DB (.cache/trivy).
#   scripts/trivy-scan.sh <image> [label]
set -euo pipefail
cd "$(dirname "$0")/.."
IMG=$1 LABEL=${2:-scan}
# the vulnerability DB is fetched on the CONNECTED side and carried in, like images (lab: .cache/trivy)
[ -f .cache/trivy/db/trivy.db ] || trivy image --cache-dir .cache/trivy --download-db-only --quiet
trivy image --cache-dir .cache/trivy --skip-db-update --offline-scan --quiet --scanners vuln \
  --format json -o /tmp/trivy-$LABEL.json "$IMG"
python3 tools/trivy_summary.py /tmp/trivy-$LABEL.json | tee /tmp/trivy-$LABEL.txt
source scripts/lib.sh
s=$(grep '^SUMMARY' /tmp/trivy-$LABEL.txt)
for kv in ${s#SUMMARY }; do record trivy "$LABEL-${kv%%=*}" "${kv#*=}" count "$IMG"; done

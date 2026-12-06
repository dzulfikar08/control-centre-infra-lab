#!/usr/bin/env bash
# Certificate inventory + expiry check for the whole cluster. Exit 1 if anything needs attention.
cd "$(dirname "$0")/.."
kubectl get certificates -A -o json | python3 tools/cert_report.py "${WARN_PCT:-20}"

#!/usr/bin/env bash
# Bring the MAIN site back and hand leadership back to it (planned switchover: restart the backup FE).
set -euo pipefail
NODE=$(kubectl get nodes -l ccl/site=main -o name | cut -d/ -f2)
docker unpause "$NODE" 2>/dev/null || true
kubectl wait --for=condition=Ready node/"$NODE" --timeout=180s
kubectl -n ccl-control rollout status deploy/scada-fe-main --timeout=180s
kubectl -n ccl-control rollout restart deploy/scada-fe-backup
kubectl -n ccl-control rollout status deploy/scada-fe-backup --timeout=180s
echo "main site back; leadership returns to the first FE that grabs the lock (normally main)"

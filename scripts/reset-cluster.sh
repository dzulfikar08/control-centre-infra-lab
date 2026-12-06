#!/usr/bin/env bash
# Fresh, empty site for fair measurements: new kind cluster, EMPTY registry, EMPTY site Git.
# Keeps pulled base images and the bundle on disk.
set -euo pipefail
cd "$(dirname "$0")/.."
kind delete cluster --name ccl 2>/dev/null || true
docker rm -f ccl-registry ccl-git >/dev/null 2>&1 || true
docker volume rm ccl-registry-data ccl-git-data >/dev/null 2>&1 || true
scripts/cluster-up.sh >/dev/null 2>&1
scripts/gitserver-up.sh >/dev/null
echo "fresh site ready: $(kubectl get nodes --no-headers | wc -l) nodes, registry catalog: $(curl -s localhost:5001/v2/_catalog)"

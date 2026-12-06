#!/usr/bin/env bash
# dev only: rebuild the app image under the same tag, drop node caches, restart workloads.
set -euo pipefail
cd "$(dirname "$0")/.."
TAG=${TAG:-v1}
docker build -q -t localhost:5001/ccl/app:$TAG --build-arg APP_VERSION=$TAG app >/dev/null
docker push -q localhost:5001/ccl/app:$TAG >/dev/null
for n in $(kind get nodes --name ccl); do docker exec "$n" crictl rmi ccl-registry:5000/ccl/app:$TAG >/dev/null 2>&1 || true; done
for ns in ccl-field ccl-control ccl-dmz; do kubectl -n $ns rollout restart deploy >/dev/null 2>&1 || true; done
for ns in ccl-field ccl-control ccl-dmz; do for d in $(kubectl -n $ns get deploy -o name); do kubectl -n $ns rollout status $d --timeout=180s >/dev/null; done; done
echo "reloaded $TAG"

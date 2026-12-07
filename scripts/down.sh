#!/usr/bin/env bash
# Remove everything the lab created. Only touches resources named/labelled ccl-*.
#   KEEP_BASE_IMAGES=1 make down   keeps the pulled base images (kind node, registry, KVM) for a faster next `make up`
set -uo pipefail
cd "$(dirname "$0")/.."
kind delete cluster --name ccl 2>/dev/null
for c in $(docker ps -aq --filter label=ccl-lab=1); do docker rm -f "$c" >/dev/null; done
for v in $(docker volume ls -q --filter name='^ccl-'); do docker volume rm "$v" >/dev/null; done
for n in $(docker network ls -q --filter label=ccl-lab=1); do docker network rm "$n" >/dev/null; done
docker network rm ccl-net >/dev/null 2>&1
rm -rf /tmp/ccl-headlamp
docker images --format '{{.Repository}}:{{.Tag}}' | grep -E '^(localhost:5001/|ccl/|ccl-)' | xargs -r docker rmi >/dev/null 2>&1
if [ -z "${KEEP_BASE_IMAGES:-}" ]; then
  source versions.env
  docker rmi "$REGISTRY_IMAGE" >/dev/null 2>&1
  docker images --format '{{.Repository}}:{{.Tag}}@{{.ID}}' | grep '^kindest/node' | sed 's/.*@//' | xargs -r docker rmi >/dev/null 2>&1
fi
echo "lab removed. Remaining ccl resources:"; docker ps -a --filter label=ccl-lab=1 --format '  {{.Names}}'; docker volume ls -q --filter name='^ccl-' | sed 's/^/  /'

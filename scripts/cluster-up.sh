#!/usr/bin/env bash
# M0: local registry + kind cluster wired to it as a pull-through mirror. Idempotent.
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
NET=ccl-net REG=ccl-registry

docker network inspect $NET >/dev/null 2>&1 || docker network create --label ccl-lab=1 $NET >/dev/null
if ! docker inspect $REG >/dev/null 2>&1; then
  docker run -d --name $REG --label ccl-lab=1 --restart unless-stopped --network $NET \
    -p 127.0.0.1:5001:5000 -v ccl-registry-data:/var/lib/registry "$REGISTRY_IMAGE" >/dev/null
fi
docker start $REG >/dev/null

if ! kind get clusters 2>/dev/null | grep -qx ccl; then
  KIND_EXPERIMENTAL_DOCKER_NETWORK=$NET kind create cluster --config kind/cluster.yaml --wait 120s
fi

# Mirror every upstream registry to ccl-registry:5000/<upstream>/... (like OpenShift's ImageDigestMirrorSet).
for node in $(kind get nodes --name ccl); do
  for up in docker.io quay.io registry.k8s.io ghcr.io public.ecr.aws; do
    d=/etc/containerd/certs.d/$up
    docker exec "$node" mkdir -p "$d"
    printf '[host."http://%s:5000/v2/%s"]\n  capabilities = ["pull", "resolve"]\n  override_path = true\n' $REG $up \
      | docker exec -i "$node" tee "$d/hosts.toml" >/dev/null
  done
  docker exec "$node" mkdir -p /etc/containerd/certs.d/$REG:5000
  printf '[host."http://%s:5000"]\n  capabilities = ["pull", "resolve"]\n' $REG \
    | docker exec -i "$node" tee /etc/containerd/certs.d/$REG:5000/hosts.toml >/dev/null
done
kubectl config use-context kind-ccl >/dev/null
echo "cluster ccl up; registry at localhost:5001 (in-cluster: $REG:5000)"

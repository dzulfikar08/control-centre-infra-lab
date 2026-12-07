#!/usr/bin/env bash
# Kubernetes web UI (Headlamp) for the lab, on http://127.0.0.1:28466/. Runs next to the cluster, not in it:
# it's the operator's viewing tool, not part of the site. Uses the lab's admin kubeconfig, so it only listens
# on localhost (Headlamp listens on every interface unless told otherwise). `make down` removes it.
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
LISTEN=${LISTEN:-127.0.0.1}
D=/tmp/ccl-headlamp; mkdir -p $D
kind get kubeconfig --name ccl > $D/config; chmod 644 $D/config
docker rm -f ccl-headlamp >/dev/null 2>&1 || true
docker run -d --name ccl-headlamp --label ccl-lab=1 --network host -v $D/config:/kube/config:ro \
  "$HEADLAMP_IMAGE" -kubeconfig /kube/config -port 28466 -listen-addr "$LISTEN" >/dev/null
echo "Kubernetes UI (Headlamp): http://$LISTEN:28466/   VMs: Custom Resources -> kubevirt.io -> VirtualMachine"

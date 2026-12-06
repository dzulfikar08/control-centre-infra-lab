#!/usr/bin/env bash
# `make up`: site Git, offline bundle (built once, on the connected side), egress blocked,
# then the one-command air-gapped GitOps install.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/gitserver-up.sh
scripts/harden-platform.sh
if [ ! -f bundle/SHA256SUMS ]; then
  for img in $(scripts/images.sh | grep '^ccl-registry:5000/ccl/app:'); do   # tags from site Git
    t=${img##*:}
    docker image inspect localhost:5001/ccl/app:$t >/dev/null 2>&1 || docker build -q -t localhost:5001/ccl/app:$t --build-arg APP_VERSION=$t app >/dev/null
    docker push -q localhost:5001/ccl/app:$t >/dev/null
  done
  scripts/bundle.sh
fi
scripts/egress.sh block
scripts/install-airgapped.sh
echo "HMI: http://127.0.0.1:28080/   Argo CD: https://127.0.0.1:28443/ (admin / \$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d))"

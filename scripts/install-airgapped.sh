#!/usr/bin/env bash
# SITE side: install the grid control centre from the offline bundle, with internet egress blocked.
# One command for the engineer. Records timing to measurements/install-gitops.csv.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
B=${BUNDLE:-bundle}
step "Verify bundle integrity (SHA256SUMS)"   bash -c "cd $B && sha256sum -c --quiet SHA256SUMS && echo bundle OK"
step "Load images into the site registry"     bash -c "while read -r img; do f=$B/images/\$(echo \$img | tr '/:' '__').tar; case \$img in ccl-registry:5000/*) dst=localhost:5001/\${img#ccl-registry:5000/};; *) dst=localhost:5001/\$img;; esac; crane push \$f \$dst >/dev/null 2>&1 && echo \"  \$dst\"; done < $B/images.txt"
step "Import the config repo into site Git"   bash -c "rm -rf /tmp/ccl-import && git clone -q -b main $B/gridcc.gitbundle /tmp/ccl-import && git -C /tmp/ccl-import push -q --force http://127.0.0.1:28418/gridcc.git main:main && rm -rf /tmp/ccl-import && echo imported"
step "Install Argo CD"                        bash -c "kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f - >/dev/null && kubectl apply --server-side --force-conflicts -n argocd -f $B/argocd.yaml >/dev/null && kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=300s && kubectl -n argocd rollout status deploy/argocd-server --timeout=300s && kubectl -n argocd rollout status sts/argocd-application-controller --timeout=300s"
if [ -f $B/cert-manager.yaml ]; then
step "Install cert-manager"                   bash -c "kubectl apply --server-side -f $B/cert-manager.yaml >/dev/null && for d in cert-manager cert-manager-webhook cert-manager-cainjector; do kubectl -n cert-manager rollout status deploy/\$d --timeout=300s; done"
fi
if ! grep -A1 "^tls:" deploy/gitops/site-lab.yaml | grep -q "enabled: true"; then
step "Bootstrap secret (historian)"           bash -c "kubectl create ns ccl-control --dry-run=client -o yaml | kubectl apply -f - >/dev/null; kubectl -n ccl-control get secret historian-auth >/dev/null 2>&1 || kubectl -n ccl-control create secret generic historian-auth --from-literal=password=\$(openssl rand -hex 16)"
fi
step "Create the Argo CD Applications"        kubectl apply -f $B/application.yaml -f $B/application-pki.yaml
step "Wait: Argo CD syncs, HMI shows live data" wait_hmi_data 600
T=$(elapsed)
echo; echo "AIR-GAPPED GITOPS INSTALL DONE: 1 operator command ($STEP_N automated steps), $T s"
record install-gitops seconds "$T" s "offline bundle, egress blocked, includes image load + Argo CD install + sync"
record install-gitops operator_commands 1 count "make install-airgapped ($STEP_N automated steps)"

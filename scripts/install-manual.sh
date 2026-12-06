#!/usr/bin/env bash
# M1 baseline: install the grid control centre the "manual" way, step by step, like a runbook.
# Each `step` is one thing an engineer types and checks. Timing goes to measurements/install-manual.csv.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
TAG=${TAG:-v1}
M=deploy/manual

step "Build the application image"            docker build -q -t localhost:5001/ccl/app:$TAG --build-arg APP_VERSION=$TAG app
step "Push it to the site registry"           docker push -q localhost:5001/ccl/app:$TAG
step "Create the zone namespaces"             kubectl apply -f $M/00-namespaces.yaml
step "Create the historian password secret"   bash -c "kubectl -n ccl-control get secret historian-auth >/dev/null 2>&1 || kubectl -n ccl-control create secret generic historian-auth --from-literal=password=\$(openssl rand -hex 16)"
bash -c "kubectl -n ccl-control get secret historian-auth -o yaml | sed -n '/^data:/,/^kind:/p' | grep password | sed 's/:.*/: <redacted>/'"
step "Install the historian"                  kubectl apply -f $M/10-historian.yaml
step "Wait until the historian is ready"      kubectl -n ccl-control rollout status sts/historian --timeout=300s
step "Install the field simulator + RTUs"     kubectl apply -f $M/20-gridsim.yaml
step "Wait until the RTUs listen"             kubectl -n ccl-field rollout status deploy/gridsim --timeout=300s
step "Install SCADA front-ends (main+backup)" kubectl apply -f $M/30-scada-fe.yaml
step "Wait for both front-ends"               bash -c "kubectl -n ccl-control rollout status deploy/scada-fe-main --timeout=300s && kubectl -n ccl-control rollout status deploy/scada-fe-backup --timeout=300s"
step "Install EMS/ADMS applications"          kubectl apply -f $M/40-gridapps.yaml
step "Install the web HMI"                    kubectl apply -f $M/50-hmi.yaml
step "Wait for the HMI"                       kubectl -n ccl-dmz rollout status deploy/hmi --timeout=300s
step "Verify: HMI shows live data"            wait_hmi_data 300
T=$(elapsed)
echo; echo "MANUAL INSTALL DONE: $STEP_N steps, $T s"
record install-manual steps "$STEP_N" count "manual runbook, tag $TAG"
record install-manual seconds "$T" s "manual runbook, tag $TAG (operator typing time not included)"

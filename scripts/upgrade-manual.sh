#!/usr/bin/env bash
# Manual upgrade runbook (baseline): one workload at a time, by hand.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
TAG=${TAG:-v2}
I=ccl-registry:5000/ccl/app:$TAG
step "Build the new image"                   docker build -q -t localhost:5001/ccl/app:$TAG --build-arg APP_VERSION=$TAG app
step "Push it to the site registry"          docker push -q localhost:5001/ccl/app:$TAG
step "Upgrade the field simulator"           kubectl -n ccl-field set image deploy/gridsim gridsim=$I
step "Wait for it"                           kubectl -n ccl-field rollout status deploy/gridsim --timeout=300s
step "Upgrade the BACKUP front-end first"    kubectl -n ccl-control set image deploy/scada-fe-backup fe=$I
step "Wait for it"                           kubectl -n ccl-control rollout status deploy/scada-fe-backup --timeout=300s
step "Upgrade the MAIN front-end"            kubectl -n ccl-control set image deploy/scada-fe-main fe=$I
step "Wait for it"                           kubectl -n ccl-control rollout status deploy/scada-fe-main --timeout=300s
step "Upgrade EMS/ADMS applications"         kubectl -n ccl-control set image deploy/gridapps gridapps=$I
step "Wait for it"                           kubectl -n ccl-control rollout status deploy/gridapps --timeout=300s
step "Upgrade the HMI"                       kubectl -n ccl-dmz set image deploy/hmi hmi=$I
step "Wait for it"                           kubectl -n ccl-dmz rollout status deploy/hmi --timeout=300s
step "Update the manifests on disk so the next engineer knows" bash -c "sed -i 's#ccl/app:[a-z0-9.]*#ccl/app:$TAG#' deploy/manual/*.yaml && git diff --stat deploy/manual | tail -1; git checkout -q deploy/manual"
step "Verify: HMI shows live data"           wait_hmi_data 120
T=$(elapsed)
echo; echo "MANUAL UPGRADE DONE: $STEP_N steps, $T s"
record upgrade-manual steps "$STEP_N" count "manual runbook ($TAG)"
record upgrade-manual seconds "$T" s "manual runbook ($TAG), machine time"

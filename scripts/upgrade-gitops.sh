#!/usr/bin/env bash
# GitOps upgrade: import the new image, change ONE value in the site config repo, Argo CD does the rest.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
TAG=${TAG:-v2}
# build once, promote the same artefact: only build if no image with this tag exists yet
step "Import the new image into the site registry" bash -c "docker image inspect localhost:5001/ccl/app:$TAG >/dev/null 2>&1 || docker build -q -t localhost:5001/ccl/app:$TAG --build-arg APP_VERSION=$TAG app >/dev/null; docker push -q localhost:5001/ccl/app:$TAG"
step "Change the image tag in the site config repo (commit + push)" bash -c "rm -rf /tmp/ccl-site && git clone -q http://127.0.0.1:28418/gridcc.git /tmp/ccl-site && sed -i 's/^  tag: .*/  tag: $TAG/' /tmp/ccl-site/deploy/gitops/site-lab.yaml && git -C /tmp/ccl-site -c user.name=site-engineer -c user.email=site@lab.invalid commit -qam 'site-lab: upgrade to $TAG' && git -C /tmp/ccl-site push -q && git -C /tmp/ccl-site log --oneline -1"
T_START=$(date +%s.%N)
step "Wait: Argo CD detects the commit and rolls out" wait_version $TAG 900
T=$(elapsed)
step "Verify: HMI shows live data" wait_hmi_data 120
echo; echo "GITOPS UPGRADE DONE: 2 operator actions, commit-to-running $T s"
record upgrade-gitops operator_actions 2 count "import image + one-line commit"
record upgrade-gitops commit_to_running_s "$T" s "Argo CD poll 30 s + rolling update ($TAG)"

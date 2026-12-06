#!/usr/bin/env bash
# CVE -> patched in production, timed. Starts when the scan of the running image reports fixable
# HIGH/CRITICAL findings; ends when the site runs an image whose scan shows none.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
FROM=${FROM:-v4} TAG=${TAG:-v5} LEVEL=${LEVEL:-$(date -u +%Y-%m-%d)}
running() { kubectl -n ccl-control get deploy scada-fe-main -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's#ccl-registry:5000#localhost:5001#'; }
step "CVE known: scan the image running at the site" bash -c "scripts/trivy-scan.sh $(running) $FROM-running | grep -E 'fixable|SUMMARY'"
step "Patch: rebuild with OS security updates (OS_PATCH_LEVEL=$LEVEL)" docker build -q -t localhost:5001/ccl/app:$TAG --build-arg APP_VERSION=$TAG --build-arg OS_PATCH_LEVEL=$LEVEL app
step "Gate: scan the candidate, no fixable HIGH/CRITICAL allowed" bash -c "scripts/trivy-scan.sh localhost:5001/ccl/app:$TAG $TAG-candidate | grep -E 'fixable|SUMMARY'; grep -q 'critical_high_fixable=0 ' /tmp/trivy-$TAG-candidate.txt"
docker push -q localhost:5001/ccl/app:$TAG >/dev/null
GATED=$(docker image inspect localhost:5001/ccl/app:$TAG -f '{{range .RepoDigests}}{{.}}{{end}}' | sed 's/.*@//')
echo "  gated digest: $GATED"
step "Release: promote the SAME image via GitOps (ordered, zero-downtime)" bash -c "TAG=$TAG scripts/upgrade-gitops.sh | grep -E 'GITOPS|site-lab'"
step "Verify: pods run the gated digest, and its scan is clean" bash -c "
  for p in \$(kubectl -n ccl-control get pods -l app=scada-fe -o name); do kubectl -n ccl-control get \$p -o jsonpath='{.metadata.name} {.status.containerStatuses[0].imageID}{\"\\n\"}'; done | sed 's/ .*@/ running /'
  kubectl -n ccl-control get pods -l app=scada-fe -o jsonpath='{range .items[*]}{.status.containerStatuses[0].imageID}{\"\\n\"}{end}' | grep -v $GATED && { echo 'DIGEST MISMATCH'; exit 1; } || echo '  all front-ends run the gated digest'
  scripts/trivy-scan.sh localhost:5001/ccl/app:$TAG $TAG-running | grep -E 'fixable|SUMMARY'"
T=$(elapsed)
record patch cve_known_to_patched_s "$T" s "scan -> rebuild -> gate -> GitOps rollout -> verify ($FROM -> $TAG)"
echo; echo "CVE KNOWN -> PATCHED AT THE SITE: $T s"

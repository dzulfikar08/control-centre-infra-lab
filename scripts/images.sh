#!/usr/bin/env bash
# The list of every image the site needs (one per line). Single source of truth for the bundle.
cd "$(dirname "$0")/.."
source versions.env
# app tags come from the site config in Git (what the site is supposed to run)
SITE=deploy/gitops/site-lab.yaml
TAG=${TAG:-$(awk '/^image:/{f=1} f && /^  tag:/{print $2; exit}' $SITE)}
FIELD=$(awk '/^field:/{f=1} f && /^  imageTag:/{print $2; exit}' $SITE)
{
  echo "ccl-registry:5000/ccl/app:$TAG"
  [ -n "$FIELD" ] && echo "ccl-registry:5000/ccl/app:$FIELD"
  echo "$POSTGRES_IMAGE"
  kubectl kustomize deploy/platform/argocd | awk '/^ +image:/{print $2}'
  [ -f deploy/platform/cert-manager/cert-manager.yaml ] && awk '/^ +image:/{gsub(/"/,"",$2); print $2}' deploy/platform/cert-manager/cert-manager.yaml
  echo "docker.io/aquasec/kube-bench:$KUBE_BENCH_VERSION"   # audit tool, also needed offline
  # kind's storage helper runs only when a volume is created: "unused" until the day you need it
  echo "docker.io/kindest/local-path-helper:v20260131-7181c60a"
  # KubeVirt + CDI (M2), including images the operators deploy on their own (found the hard way)
  [ "${WITH_KUBEVIRT:-1}" = 1 ] && [ -f deploy/platform/kubevirt/images.txt ] && cat deploy/platform/kubevirt/images.txt
  for t in ${EXTRA_TAGS:-}; do echo "ccl-registry:5000/ccl/app:$t"; done
} | awk -F/ '{ if (NF==1) print "docker.io/library/" $0; else if ($1 !~ /[.:]/) print "docker.io/" $0; else print $0 }' | sort -u

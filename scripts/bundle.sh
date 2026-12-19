#!/usr/bin/env bash
# CONNECTED side: build the offline bundle (images + chart + platform manifests + config repo).
# Output: bundle/ (images/*.tar, manifests, gridcc.gitbundle, SHA256SUMS)
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
TAG=${TAG:-v1}
B=bundle; mkdir -p $B/images
t0=$(date +%s)
scripts/images.sh > $B/images.txt
while read -r img; do
  # OCI image layout per image: keeps layer media types (a docker-archive tarball does not; an
  # uncompressed upstream layer then gets labelled gzip and fails to unpack on the node)
  d=$B/images/$(echo "$img" | tr '/:' '__')
  [ -f "$d/index.json" ] && continue
  case $img in
    ccl-registry:5000/*) src=localhost:5001/${img#ccl-registry:5000/} ;;   # built here
    *) src=$img ;;                                                        # upstream, fully qualified
  esac
  echo "  pull $src"
  crane pull --format oci --platform "${BUNDLE_PLATFORM:-linux/amd64}" "$src" "$d"
done < $B/images.txt
kubectl kustomize deploy/platform/argocd > $B/argocd.yaml
[ -d deploy/platform/cert-manager ] && cp deploy/platform/cert-manager/*.yaml $B/ 2>/dev/null || true
helm package -d $B deploy/chart/gridcc >/dev/null
git bundle create $B/gridcc.gitbundle main 2>/dev/null
cp deploy/gitops/application*.yaml versions.env $B/
(cd $B && find . -type f ! -name SHA256SUMS | sort | xargs sha256sum > SHA256SUMS)
echo "bundle: $(du -sh $B | cut -f1), $(wc -l < $B/images.txt) images, built in $(( $(date +%s) - t0 )) s"

#!/usr/bin/env bash
# M2: KubeVirt + CDI from the site registry (server-side apply: the CRDs are too big for client-side apply).
set -euo pipefail
cd "$(dirname "$0")/.."
D=deploy/platform/kubevirt
kubectl apply --server-side --force-conflicts -f $D/kubevirt-operator.yaml >/dev/null
kubectl -n kubevirt rollout status deploy/virt-operator --timeout=300s >/dev/null
kubectl apply --server-side --force-conflicts -f $D/kubevirt-cr.yaml >/dev/null
kubectl apply --server-side --force-conflicts -f $D/cdi-operator.yaml >/dev/null
kubectl -n cdi rollout status deploy/cdi-operator --timeout=300s >/dev/null
kubectl apply --server-side --force-conflicts -f $D/cdi-cr.yaml >/dev/null
kubectl -n kubevirt wait kv kubevirt --for condition=Available --timeout=900s
kubectl wait cdi cdi --for condition=Available --timeout=600s

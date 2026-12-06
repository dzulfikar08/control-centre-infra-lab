#!/usr/bin/env bash
# Run the CIS Kubernetes Benchmark (kube-bench) on the control plane and on one worker.
#   scripts/kube-bench.sh <label>     -> measurements/kube-bench-<label>-<node>.txt + summary csv
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
LABEL=${1:-run}
kubectl create ns ccl-audit --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl label ns ccl-audit pod-security.kubernetes.io/enforce=privileged --overwrite >/dev/null   # hostPID tool, audited exception
for node in ccl-control-plane ccl-worker; do
  name=kube-bench-$node
  kubectl -n ccl-audit delete job "$name" --ignore-not-found >/dev/null
  python3 - "$node" "$name" <<'PY' | kubectl -n ccl-audit apply -f - >/dev/null
import sys, yaml
node, name = sys.argv[1], sys.argv[2]
job = yaml.safe_load(open("deploy/platform/kube-bench/job.upstream.yaml"))
job["metadata"]["name"] = name
spec = job["spec"]["template"]["spec"]
spec["nodeName"] = node
spec["tolerations"] = [{"operator": "Exists"}]
spec["automountServiceAccountToken"] = False
targets = "master,controlplane,etcd,node,policies" if node == "ccl-control-plane" else "node"
spec["containers"][0]["command"] = ["kube-bench", "run", "--benchmark", "cis-2.0", "--targets", targets]
print(yaml.safe_dump(job))
PY
done
for node in ccl-control-plane ccl-worker; do
  kubectl -n ccl-audit wait --for=condition=complete job/kube-bench-$node --timeout=180s >/dev/null
  f=measurements/kube-bench-$LABEL-$node.txt
  kubectl -n ccl-audit logs job/kube-bench-$node > "$f"
  tot=$(grep -A4 '== Summary total ==' "$f" | tr '\n' ' ')
  p=$(echo "$tot" | grep -oE '[0-9]+ checks PASS' | grep -oE '[0-9]+'); fl=$(echo "$tot" | grep -oE '[0-9]+ checks FAIL' | grep -oE '[0-9]+')
  w=$(echo "$tot" | grep -oE '[0-9]+ checks WARN' | grep -oE '[0-9]+')
  echo "$LABEL $node: PASS $p  FAIL $fl  WARN $w"
  record kube-bench "$LABEL-$node-FAIL" "$fl" count "kube-bench $node ($LABEL)"
  record kube-bench "$LABEL-$node-WARN" "$w" count "kube-bench $node ($LABEL)"
  record kube-bench "$LABEL-$node-PASS" "$p" count "kube-bench $node ($LABEL)"
done

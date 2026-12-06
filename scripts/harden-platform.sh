#!/usr/bin/env bash
# CIS Kubernetes Benchmark remediation on the kind nodes (what a platform team would bake into its
# node image / installer). Idempotent. Accepted exceptions are listed in docs/04.
set -euo pipefail
cd "$(dirname "$0")/.."
CP=ccl-control-plane
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
docker exec $CP mkdir -p /etc/kubernetes/audit /var/log/kubernetes/audit
POLICY_CHANGED=0
if ! docker exec $CP cmp -s /etc/kubernetes/audit/policy.yaml - < deploy/platform/hardening/audit-policy.yaml; then
  docker cp deploy/platform/hardening/audit-policy.yaml $CP:/etc/kubernetes/audit/policy.yaml; POLICY_CHANGED=1
fi
patch_manifest() {  # patch_manifest <component> <flag=value>...
  local comp=$1; shift
  docker cp $CP:/etc/kubernetes/manifests/$comp.yaml "$T/$comp.yaml"
  python3 - "$T/$comp.yaml" "$comp" "$@" <<'PY'
import sys, yaml
path, comp, flags = sys.argv[1], sys.argv[2], sys.argv[3:]
m = yaml.safe_load(open(path))
c = m["spec"]["containers"][0]
cmd = [a for a in c["command"] if not any(a.startswith(f.split("=")[0] + "=") for f in flags)]
c["command"] = cmd + flags
if comp == "kube-apiserver" and not any(v["name"] == "audit" for v in m["spec"]["volumes"]):
    m["spec"]["volumes"] += [{"name": "audit", "hostPath": {"path": "/etc/kubernetes/audit", "type": "DirectoryOrCreate"}},
                             {"name": "audit-log", "hostPath": {"path": "/var/log/kubernetes/audit", "type": "DirectoryOrCreate"}}]
    c["volumeMounts"] += [{"name": "audit", "mountPath": "/etc/kubernetes/audit", "readOnly": True},
                          {"name": "audit-log", "mountPath": "/var/log/kubernetes/audit"}]
open(path, "w").write(yaml.safe_dump(m, sort_keys=False))
PY
  if ! docker exec $CP cmp -s /etc/kubernetes/manifests/$comp.yaml - < "$T/$comp.yaml"; then
    docker cp "$T/$comp.yaml" $CP:/etc/kubernetes/manifests/$comp.yaml
    docker exec $CP sh -c "chown root:root /etc/kubernetes/manifests/$comp.yaml && chmod 600 /etc/kubernetes/manifests/$comp.yaml"
    echo "  patched $comp: $*"
  fi
}
docker exec $CP sh -c "chown root:root /etc/kubernetes/manifests/*.yaml /etc/kubernetes/audit/policy.yaml && chmod 600 /etc/kubernetes/manifests/*.yaml /etc/kubernetes/audit/policy.yaml"   # docker cp keeps the host uid
echo "control plane:"
patch_manifest kube-apiserver --profiling=false --audit-log-path=/var/log/kubernetes/audit/audit.log \
  --audit-log-maxage=30 --audit-log-maxbackup=10 --audit-log-maxsize=100 \
  --audit-policy-file=/etc/kubernetes/audit/policy.yaml --service-account-extend-token-expiration=false
patch_manifest kube-controller-manager --profiling=false
patch_manifest kube-scheduler --profiling=false
for n in $(kind get nodes --name ccl); do
  docker exec "$n" sh -c 'chmod 600 /etc/systemd/system/kubelet.service.d/*.conf /etc/systemd/system/kubelet.service /usr/lib/systemd/system/kubelet.service /var/lib/kubelet/config.yaml 2>/dev/null; true'
  echo "  $n: kubelet unit + config.yaml -> 600"
done
if [ $POLICY_CHANGED = 1 ] && docker exec $CP grep -q audit-policy-file /etc/kubernetes/manifests/kube-apiserver.yaml; then
  echo "  audit policy changed: restarting kube-apiserver"   # the policy file is only read at start
  docker exec $CP sh -c 'mv /etc/kubernetes/manifests/kube-apiserver.yaml /tmp/ && sleep 15 && mv /tmp/kube-apiserver.yaml /etc/kubernetes/manifests/'
fi
echo "waiting for the API server to come back..."
until kubectl get --raw=/readyz >/dev/null 2>&1; do sleep 2; done
kubectl -n kube-system wait --for=condition=Ready pod -l tier=control-plane --timeout=180s >/dev/null
echo "platform hardened"

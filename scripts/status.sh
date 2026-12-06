#!/usr/bin/env bash
# One-screen status of the lab.
cd "$(dirname "$0")/.."
if ! kind get clusters 2>/dev/null | grep -qx ccl; then echo "lab is DOWN (no kind cluster 'ccl')"; exit 0; fi
kubectl get nodes -L ccl/site
for ns in ccl-field ccl-control ccl-dmz ccl-enterprise ccl-vms argocd cert-manager kubevirt cdi; do
  kubectl get ns $ns >/dev/null 2>&1 || continue
  echo; echo "== $ns"; kubectl -n $ns get pods -o wide --no-headers 2>/dev/null | awk '{printf "  %-48s %-10s %s\n", $1, $3, $7}'
done
echo; python3 scripts/probe.py | awk '{print "HMI: leader site=" $2 ", data age " $3 " s  -> http://127.0.0.1:28080/"}'
echo; docker stats --no-stream --format '{{.Name}} {{.MemUsage}}' $(docker ps -q --filter name='^ccl-') 2>/dev/null | awk '{print "  " $0}'
echo; df -h ~ | tail -1 | awk '{print "disk free on /home: " $4}'

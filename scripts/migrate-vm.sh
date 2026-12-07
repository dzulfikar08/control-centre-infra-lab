#!/usr/bin/env bash
# M2: cold-migrate legacy-app-01 from the KVM host into KubeVirt. Times every phase.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
export KEY=secrets/kvm/id_ed25519
vssh() { virtctl ssh -n ccl-vms -i $KEY -l cirros --known-hosts=/tmp/ccl-kubevirt-known-hosts \
           -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -t "-o LogLevel=ERROR" \
           vmi/legacy-app-01 -c "$1"; }
KVM_IP=$(docker inspect -f '{{(index .NetworkSettings.Networks "ccl-net").IPAddress}}' ccl-kvm)
T_DOWN=$(date +%s.%N)   # the service is down from the guest shutdown on
step "Source: shut down and export the disks (Ansible)" bash -c "cd ansible && ansible-playbook kvm-export.yml | grep -E 'msg|SHA|qcow2|iso|RECAP' -A0 | tail -6"
step "Target: create namespace, export endpoint, DataVolumes, VirtualMachine" bash -c "sed 's/__KVM_IP__/$KVM_IP/' deploy/vms/legacy-app-01.yaml | kubectl apply -f - && kubectl apply -f deploy/vms/managed/legacy-app-01.yaml"
step "Wait: CDI imports both disks" bash -c "kubectl -n ccl-vms wait dv/legacy-app-01-root dv/legacy-app-01-seed --for=condition=Ready --timeout=600s"
step "Wait: the VM is running under KubeVirt" kubectl -n ccl-vms wait vmi/legacy-app-01 --for=condition=Ready --timeout=300s
step "Wait: SSH answers inside the migrated VM" bash -c "for i in \$(seq 1 90); do $(declare -f vssh); vssh true >/dev/null 2>&1 && exit 0; sleep 2; done; exit 1"
DOWNTIME=$(python3 -c "import sys,time; print(f'{time.time()-float(sys.argv[1]):.1f}')" "$T_DOWN")
step "Verify: the data commissioned on KVM is there" vssh 'echo "$(hostname): $(cat commissioned.txt)"'
record kvm-migration cold_migration_downtime_s "$DOWNTIME" s "guest off on KVM -> SSH answering under KubeVirt (cold migration: shutdown, export, import, boot)"
record kvm-migration total_s "$(elapsed)" s "shutdown + export + import + boot + verify"
echo; echo "MIGRATED: total $(elapsed) s, service downtime $DOWNTIME s"
# From now on the VM is owned by GitOps: its definition lives in the site Git repo (deploy/vms/managed)
step "Hand the VM over to GitOps (Argo CD app legacy-vms)" bash -c "kubectl apply -f deploy/gitops/application-vms.yaml && for i in \$(seq 1 60); do [ \"\$(kubectl -n argocd get app legacy-vms -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null)\" = Synced/Healthy ] && exit 0; sleep 2; done; kubectl -n argocd get app legacy-vms; exit 1"

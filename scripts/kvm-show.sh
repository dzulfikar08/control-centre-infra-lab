#!/usr/bin/env bash
# Show the legacy VM as an operator of the KVM host sees it.
K="ssh -q -i secrets/kvm/id_ed25519 -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1"
cd "$(dirname "$0")/.."
$K 'echo "KVM host: $(hostname)"; virsh list --all; virsh dominfo legacy-app-01 | grep -E "^(Name|State|CPU\(s\)|Max memory)"; virsh domblklist legacy-app-01; virsh domifaddr legacy-app-01 --source lease; qemu-img info -U /var/lib/libvirt/images/legacy-app-01.qcow2 | grep -E "file format|virtual size|disk size"'
IP=$($K "virsh domifaddr legacy-app-01 --source lease" | awk '/ipv4/{split($4,a,"/"); print a[1]}')
echo "--- inside the VM ($IP):"
$K "sshpass -p gocubsgo ssh -q -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null cirros@$IP 'echo \$(hostname), kernel \$(uname -r); cat commissioned.txt'"

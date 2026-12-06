#!/usr/bin/env bash
# Start the "legacy KVM host" container (libvirt + QEMU/KVM + sshd). Privileged: libvirt manages a
# bridge, iptables and cgroups for its VMs, like on a real hypervisor host.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f secrets/kvm/id_ed25519 ] || { mkdir -p secrets/kvm; ssh-keygen -q -t ed25519 -N '' -C ccl-ansible -f secrets/kvm/id_ed25519; }
docker image inspect ccl-kvm:1 >/dev/null 2>&1 || docker build -q -t ccl-kvm:1 tools/kvm >/dev/null
if ! docker inspect ccl-kvm >/dev/null 2>&1; then
  docker run -d --init --name ccl-kvm --hostname kvm-host-01 --label ccl-lab=1 --privileged --device /dev/kvm \
    --network ccl-net -p 127.0.0.1:2222:22 \
    -v "$PWD/secrets/kvm/id_ed25519.pub:/run/secrets/authorized_keys:ro" \
    -v ccl-kvm-images:/var/lib/libvirt/images ccl-kvm:1 >/dev/null
fi
docker start ccl-kvm >/dev/null
until ssh -q -i secrets/kvm/id_ed25519 -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1 virsh -c qemu:///system version >/dev/null 2>&1; do sleep 1; done
echo "KVM host up: ssh -i secrets/kvm/id_ed25519 -p 2222 root@127.0.0.1  (ccl-net IP $(docker inspect -f '{{(index .NetworkSettings.Networks "ccl-net").IPAddress}}' ccl-kvm))"

#!/bin/sh
# start the hypervisor stack: virtlogd, libvirtd, sshd, and a read-only HTTP export directory
cat /run/secrets/authorized_keys > /root/.ssh/authorized_keys 2>/dev/null; chmod 600 /root/.ssh/authorized_keys
mkdir -p /run/libvirt
virtlogd -d
libvirtd -d
/usr/sbin/sshd
cd /srv/export && python3 -m http.server 8088 >/var/log/export-http.log 2>&1 &
echo "kvm host ready: $(virsh -c qemu:///system version 2>/dev/null | head -2 | tr '\n' ' ')"
exec tail -f /dev/null

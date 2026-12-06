# A "legacy KVM host" in a container: libvirt + QEMU/KVM + sshd (managed by Ansible over SSH).
FROM docker.io/library/alpine:3.22
RUN apk add --no-cache libvirt-daemon libvirt-client qemu-system-x86_64 qemu-img qemu-modules \
      openssh-server openssh-client python3 xorriso dnsmasq iptables ip6tables ebtables bridge-utils sshpass curl \
 && ssh-keygen -A && mkdir -p /root/.ssh /var/lib/libvirt/images /srv/export \
 && sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin prohibit-password/' /etc/ssh/sshd_config
COPY entrypoint.sh /entrypoint.sh
EXPOSE 22 8088
ENTRYPOINT ["/bin/sh", "/entrypoint.sh"]

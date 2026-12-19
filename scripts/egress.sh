#!/usr/bin/env bash
# Simulate an air-gapped site: drop all traffic from the kind nodes (and their pods) to anything
# outside private address space. `egress.sh block|allow|test`
set -uo pipefail
NODES=$(kind get nodes --name ccl)
case ${1:-test} in
  block)
    for n in $NODES; do docker exec -i "$n" sh -s <<'SH'
iptables -N CCL-EGRESS 2>/dev/null || iptables -F CCL-EGRESS
for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 127.0.0.0/8; do iptables -A CCL-EGRESS -d $net -j RETURN; done
# the node's own DNS resolver (Docker uses 127.0.0.11; Docker on macOS VMs, e.g. Kiri, a host address outside private space)
for ns in $(awk '/^nameserver/{print $2}' /etc/resolv.conf); do iptables -A CCL-EGRESS -d "$ns" -p udp --dport 53 -j RETURN; iptables -A CCL-EGRESS -d "$ns" -p tcp --dport 53 -j RETURN; done
iptables -A CCL-EGRESS -j REJECT
iptables -C OUTPUT -j CCL-EGRESS 2>/dev/null || iptables -I OUTPUT 1 -j CCL-EGRESS
iptables -C FORWARD -j CCL-EGRESS 2>/dev/null || iptables -I FORWARD 1 -j CCL-EGRESS
SH
    done; echo "egress BLOCKED on: $NODES" ;;
  allow)
    for n in $NODES; do docker exec "$n" sh -c 'iptables -D OUTPUT -j CCL-EGRESS 2>/dev/null; iptables -D FORWARD -j CCL-EGRESS 2>/dev/null; iptables -F CCL-EGRESS 2>/dev/null; iptables -X CCL-EGRESS 2>/dev/null; true'; done
    echo "egress allowed" ;;
  test)
    n=$(echo "$NODES" | head -1)
    echo "# from node $n: pull from a registry with no site mirror (gcr.io), i.e. straight from the internet"
    docker exec "$n" timeout 20 crictl pull gcr.io/google-containers/pause:3.2 2>&1 | tail -1 | grep -oE "(dial tcp[^\"]*|connect: [a-z ]*|i/o timeout)" | head -1
    echo "# from node $n: HTTPS to the internet"
    docker exec "$n" timeout 8 curl -sS -o /dev/null -w '%{http_code}\n' https://quay.io 2>&1 | tail -1; true ;;
esac

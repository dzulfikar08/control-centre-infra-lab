#!/usr/bin/env bash
# M2 legacy baseline: provision the VM on the KVM host with Ansible (timed).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
scripts/kvm-up.sh >/dev/null
cd ansible
step "ansible-playbook kvm-provision.yml" ansible-playbook kvm-provision.yml
cd ..
record kvm-legacy provision_s "$(elapsed)" s "ansible: copy image, disk, seed, network, define, start, wait SSH, commission"

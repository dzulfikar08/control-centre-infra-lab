#!/usr/bin/env bash
# Install lab CLIs as static binaries into ~/.local/bin (no sudo). Idempotent.
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
BIN="${HOME}/.local/bin"; mkdir -p "$BIN"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

have() { [ -x "$BIN/$1" ] && "$BIN/$1" "${@:3}" 2>/dev/null | grep -q "$2"; }

have kind "${KIND_VERSION#v}" version || { curl -fsSL -o "$BIN/kind" "https://kind.sigs.k8s.io/dl/${KIND_VERSION}/kind-linux-amd64"; chmod +x "$BIN/kind"; }
have kubectl "${KUBECTL_VERSION}" version --client || { curl -fsSL -o "$BIN/kubectl" "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"; chmod +x "$BIN/kubectl"; }
have helm "${HELM_VERSION}" version || { curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" | tar -xz -C "$T" && install "$T/linux-amd64/helm" "$BIN/helm"; }
have virtctl "${VIRTCTL_VERSION}" version --client || { curl -fsSL -o "$BIN/virtctl" "https://github.com/kubevirt/kubevirt/releases/download/${VIRTCTL_VERSION}/virtctl-${VIRTCTL_VERSION}-linux-amd64"; chmod +x "$BIN/virtctl"; }
have cmctl "${CMCTL_VERSION}" version --client || { curl -fsSL "https://github.com/cert-manager/cmctl/releases/download/${CMCTL_VERSION}/cmctl_linux_amd64" -o "$BIN/cmctl" && chmod +x "$BIN/cmctl"; }
have trivy "${TRIVY_VERSION#v}" --version || { curl -fsSL "https://github.com/aquasecurity/trivy/releases/download/${TRIVY_VERSION}/trivy_${TRIVY_VERSION#v}_Linux-64bit.tar.gz" | tar -xz -C "$T" trivy && install "$T/trivy" "$BIN/trivy"; }
have crane "${CRANE_VERSION#v}" version || { curl -fsSL "https://github.com/google/go-containerregistry/releases/download/${CRANE_VERSION}/go-containerregistry_Linux_x86_64.tar.gz" | tar -xz -C "$T" crane && install "$T/crane" "$BIN/crane"; }
command -v ansible-playbook >/dev/null || uv tool install ansible-core
# kube-bench runs as a Job in the cluster (image pulled at run time), no binary needed.
echo "--- installed ---"
for t in kubectl virtctl cmctl; do echo -n "$t: "; "$BIN/$t" version --client 2>&1 | head -1; done
echo -n "crane: "; crane version; kind version; helm version --short; trivy --version | head -1; ansible --version 2>/dev/null | head -1

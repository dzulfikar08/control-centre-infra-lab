# 00 · Bootstrap: tools, cluster, site registry

> Personal learning lab. Simulated grid, no real equipment, no vendor product.

## What you build

| Piece | What it is | Why it is here |
|---|---|---|
| CLIs in `~/.local/bin` | kind, kubectl, helm, virtctl, cmctl, crane, trivy (static binaries), ansible-core (`uv tool install`) | No root, nothing installed system-wide. Same idea as an offline installer: the tools themselves are artefacts you carry in. |
| `ccl-registry` | A plain OCI registry (`registry:2`) on `127.0.0.1:5001`, Docker network `ccl-net` | The **site registry**. In an air-gapped control centre, every image comes from a registry inside the security perimeter. |
| kind cluster `ccl` | 1 control plane + 2 workers, labelled `ccl/site=core|main|backup` | `main` and `backup` play the two control-centre sites; `core` holds the historian and the field simulator so a site loss doesn't take them down. |
| CNI | kindnet (kind's default) | kindnet enforces NetworkPolicy since kind v0.24 (it embeds `kube-network-policies`). That saves ~400 MB compared with Calico. Milestone 6 proves enforcement with real blocked flows. |

Versions are pinned in [`versions.env`](../versions.env).

## How

```bash
make tools      # scripts/install-tools.sh: idempotent, checks versions before downloading
make cluster    # scripts/cluster-up.sh: registry + kind + mirror config
```

`cluster-up.sh` does one non-obvious thing. It writes a containerd mirror rule on every node:

```toml
# /etc/containerd/certs.d/quay.io/hosts.toml
[host."http://ccl-registry:5000/v2/quay.io"]
  capabilities = ["pull", "resolve"]
  override_path = true
```

A pod that asks for `quay.io/jetstack/cert-manager-controller:v1.21.3` is served from
`ccl-registry:5000/quay.io/jetstack/cert-manager-controller:v1.21.3`. Vendor manifests stay
**unchanged**, and only the node's pull path changes. OpenShift does the same in disconnected installs
with `ImageDigestMirrorSet` / `ImageTagMirrorSet` (formerly `ImageContentSourcePolicy`).
Images get into the registry with `crane copy`, which copies registry to registry without unpacking
anything into the local Docker storage. That is the disk-cheap way, and the same
tool family that `oc-mirror` uses.

## What to observe

![tools](screenshots/00-tools.png)
*Every tool is a single static binary, with the version pinned in `versions.env`.*

![cluster](screenshots/00-cluster.png)
*Three nodes with site labels; the registry is published only on 127.0.0.1; the mirror rule for quay.io.*

![mirror](screenshots/00-registry-mirror.png)
*The pod asked for `busybox:1.37` (docker.io). The registry log shows that containerd fetched it from `ccl-registry`.*

## Disk and RAM

Measured after M1: the lab uses ~1.8 GB RAM (three kind nodes plus the app). Disk: the kind node image
(1.3 GB), the registry volume and each node's containerd store. `make status` prints both.

## How a PM would talk about this

- "Before automating installs, I fix the **inputs**: pinned versions, one registry inside the
  perimeter, tools as artefacts. Air-gapped sites fail on the first image pulled from the
  internet, so that is designed out from day one."
- "The mirror trick means we never re-write vendor YAML for a customer's registry. That is one less
  per-project modification and one less audit question."

## Interview questions

**Q: How do you install Kubernetes software at a site with no internet?**
A: Mirror every image into a registry inside the perimeter (oc-mirror / crane / skopeo), point the
nodes at it (ImageDigestMirrorSet on OpenShift, containerd `hosts.toml` here), carry the tools and charts
as files, and verify by installing with egress blocked. Milestone 3 does exactly that.

**Q: Why mirror by digest rather than by tag?**
A: A tag can be moved and a digest cannot. Auditors and change boards want proof that what was tested is
what runs. OpenShift's ImageDigestMirrorSet only redirects digest pulls for that reason. The lab
uses tags for readability and records digests in the bundle manifest (M3).

**Q: Why kind and not minikube or k3s?**
A: Multi-node on one laptop with Docker only, no root. Nodes are containers, so "losing a site"
is `docker pause ccl-worker`. It is a test bed, not a production distribution.

## A web UI for the cluster

`make ui` starts [Headlamp](https://headlamp.dev/) (the Kubernetes SIG UI project) next to the cluster on
http://127.0.0.1:28466/, using the lab's admin kubeconfig. It listens on localhost only. Argo CD shows what
it deploys from Git; Headlamp shows everything in the cluster: nodes, pods (including KubeVirt's `virt-launcher`
pods), and the VMs under Custom Resources → kubevirt.io.

![headlamp](screenshots/00-headlamp-pods.png)
*Headlamp's pod list: the migrated VM's `virt-launcher` pod in `ccl-vms`, the KubeVirt and CDI components, and the HMI.*

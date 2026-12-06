# 03 · Automated, air-gapped deployment (Helm + GitOps + offline bundle)

> Personal learning lab. All numbers below are measured on one laptop; they show *shape*, not product figures.

## What and why

Control centres are installed at sites with **no internet** and changed under strict change
control. Milestone 1 installed the system with a 14-step runbook. Here the same system becomes:

| Layer | Tool | What it replaces |
|---|---|---|
| Package | Helm chart [`deploy/chart/gridcc`](../deploy/chart/gridcc) | 6 hand-edited YAML files |
| Site configuration | [`deploy/gitops/site-lab.yaml`](../deploy/gitops/site-lab.yaml) in the **site Git server** | "the engineer's notes" |
| Reconciler | Argo CD (pinned, vendored [`install.yaml`](../deploy/platform/argocd/) + 4 patches) | the engineer typing `kubectl apply` |
| Transport across the air gap | offline bundle: image tarballs, chart, Argo manifests, `git bundle` of the config repo, `SHA256SUMS` | ad-hoc downloads at the site |

```mermaid
flowchart LR
  subgraph connected["Connected side (vendor / project office)"]
    b["scripts/bundle.sh<br/>crane pull x images<br/>helm package, git bundle<br/>SHA256SUMS"]
  end
  subgraph site["Site (egress blocked)"]
    reg[("site registry")]
    git[("site Git")]
    argo["Argo CD"]
    k8s["cluster: zones / workloads"]
  end
  b -- "bundle/ (USB, data diode,<br/>approved transfer)" --> inst["make install-airgapped"]
  inst --> reg & git & argo
  git -- "poll 30 s" --> argo -- "apply + prune + self-heal" --> k8s
  reg -- "mirror rule" --> k8s
```

## How

```bash
scripts/bundle.sh            # connected side: 4 images -> bundle/ (502 MB), 104 s first time
scripts/reset-cluster.sh     # fresh site: new cluster, EMPTY registry, EMPTY site Git
scripts/egress.sh block      # air gap: nodes may only talk to private addresses
scripts/egress.sh test       # prove it
scripts/install-airgapped.sh # the one command at the site
# or simply: make up
```

What `install-airgapped.sh` does (7 automated steps): verify checksums → push image tarballs
into the site registry (`crane push`) → import the config repo into site Git → install Argo CD
→ create the bootstrap secret → create the `Application` → wait until the HMI shows live data.

![egress](screenshots/03-egress-blocked.png)
*The site before the install: a pull from a registry with no mirror is refused, HTTPS to the internet fails (`000`), and the registry and site Git are empty.*

![argo apps](screenshots/03-argocd-apps.png)
*One Application, `gridcc`, Synced and Healthy, sourced from the site Git server.*

![argo tree](screenshots/03-argocd-app-tree.png)
*Everything Argo CD manages: 4 zone namespaces, services, front-ends per site, historian StatefulSet and PVC, PodDisruptionBudget for the HMI.*

### Upgrading = changing one line in Git

```bash
TAG=v3 scripts/upgrade-gitops.sh
#  1. import the new image into the site registry
#  2. clone site Git, set image.tag: v3 in site-lab.yaml, commit "site-lab: upgrade to v3", push
#  3. (Argo CD notices within 30 s and rolls out)
```

## Measured

![before after](screenshots/03-before-after.png)
*Real values from `measurements/*.csv`.*

| | Before: manual runbook | After: GitOps from offline bundle |
|---|---|---|
| Install, operator commands | 14 | **1** |
| Install, machine time, fresh site | 81.4 s, 83.9 s (internet available) | 70.6 s, 84.5 s (**egress blocked**, includes installing Argo CD) |
| Upgrade, operator steps | 14 | **2** |
| Upgrade, machine time | 26.1 s | 95.8 s commit → all running |

**The honest reading:**
- GitOps does **not** make the machine faster. The upgrade is slower, because Argo CD polls Git every 30 s
  (no webhooks can cross the perimeter) and then rolls out everything at once. The gain is
  **14 → 2 operator steps**: there is no ordering to remember (the runbook says "backup front-end first"),
  no "update the docs" step to forget, and an audit trail (Git commit + Argo history) for free.
- Machine time is not engineer time. The manual numbers exclude typing, reading output and
  deciding whether a step worked. I did not measure that and don't invent it.
- Dockerfile layer order turned out to be a patch-speed KPI: with `ARG APP_VERSION` before
  `pip install`, every version bump rebuilt the whole Python stack (65–190 s). Moving it after the
  dependency layer cut a version-only rebuild to **1.9 s**.

Bugs hit and fixed on the way (all real): kustomize's strategic merge silently dropped the
Argo CD `nodePort` (switched to a JSON patch); `git bundle` has no `HEAD`, so the import must clone
`-b main`; pods can't resolve Docker container names, so site Git is reached through a
selector-less `Service` + `EndpointSlice`, the standard way to give an external system a cluster
name.

### Later findings (clean runs at the end of the lab)

- **Bundle format matters.** The first bundle stored images as docker-archive tarballs (`crane pull`). An
  upstream image (`cdi-operator`) has an *uncompressed* layer; the docker-archive format doesn't keep media
  types, the layer was re-labelled gzip on push, and the node failed with `archive/tar: invalid tar header`. The
  bundle now stores **OCI image layouts** (`crane pull --format oci`), which keep media types. Same idea as
  oc-mirror's OCI archives.
- **Final configuration install:** with TLS, hardening, zones, ordered upgrade waves and 22 images (incl. KubeVirt) the
  one-command install took **160.5 s and 211.0 s** on two clean runs (image load 35 s; Argo sync with certificate
  issuance and waves up to 139 s). Still 1 command.

## What differs on real OpenShift

- **oc-mirror** builds the bundle (`ImageSetConfiguration`: release payload, operator catalogs,
  additional images) and generates `ImageDigestMirrorSet`/`ImageTagMirrorSet` + `CatalogSource`.
- **OpenShift GitOps** is the supported Argo CD operator. Same model, installed from the mirrored
  OperatorHub catalog instead of a vendored YAML.
- The site registry would be **Quay / mirror-registry** or the customer's Harbor/Artifactory with
  TLS and signatures (sigstore/cosign policies), not a plain HTTP `registry:2`.
- Secrets: the one imperative step left here (the historian password) would be a **Sealed Secret** or
  an External Secrets source inside the site. Milestone 5 removes this password entirely by using
  certificate authentication.

## How a PM would talk about this

- "My KPI for deployment automation is **operator steps and failure points**, not seconds. Our
  install went from 14 steps to 1 and the upgrade from 14 to 2. The machine time stayed about the same, and I'd
  say that openly."
- "Air-gapped is a *design input*, not an afterthought. The bundle has a checksum list, a
  complete image list generated from the manifests, and we prove completeness by installing with egress blocked in CI."
- "Every site gets a small values file in Git. A tender question like 'how do you ensure configuration
  consistency across sites?' then has a one-sentence answer with evidence behind it."

## Interview questions

**Q: What is GitOps, in one breath?**
A: The desired state of the system lives in Git; an agent in the cluster continuously pulls
it and makes the cluster match (and reports drift). Changes = commits, rollback = revert.

**Q: How does GitOps work if the site has no internet?**
A: Git and the registry are *inside* the site. The vendor ships a signed bundle (images +
config); the site imports it; Argo CD only ever talks to the site's own Git and registry.

**Q: What is still manual?**
A: Moving the bundle across the air gap (by design: a human, approved transfer), and the
bootstrap secret, which disappears with certificate auth (M5) or a sealed-secret workflow.

**Q: Why is automated upgrade slower than manual here, and does it matter?**
A: Poll interval + parallel rollout. It doesn't matter for upgrades in a maintenance window; it
matters for emergency patches. Then you trigger a sync explicitly (`argocd app sync`), shorten the
interval, or use a webhook from site Git.

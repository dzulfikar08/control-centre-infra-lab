# Grid control centre infra lab

A hands-on, **personal learning lab**: a small **EMS/ADMS-style grid control centre** (simulated
substations over IEC 60870-5-104, SCADA main/backup, historian, state estimation, N-1, FLISR, web HMI)
used as a realistic workload for **infrastructure and system-administration work**: automated and
air-gapped deployment, hardening, certificates, KVM → KubeVirt, IEC 62443 zones and conduits, patching.
Every claim has a script that reproduces it and a measurement behind it, failed attempts included.

Runs on one Linux laptop with Docker and kind, **no root**. Simulated grid only; not affiliated with
or based on any vendor's product, data or UI.

**Read about it:** [how the lab works, step by step with screenshots](https://dzulfikar.com/articles/how-the-grid-control-centre-lab-works/)
(no need to run anything) · [what broke when I measured it](https://dzulfikar.com/articles/grid-control-centre-infra-lab/)

![HMI](docs/screenshots/01-hmi-flisr-restored.png)
*The web HMI after a feeder fault: the protection trip, fault-indicator path and FLISR switching sequence, all driven over IEC 104 from a pandapower simulation.*

## New to Kubernetes? The ideas in two minutes

**Docker, Kubernetes, KVM, KubeVirt.**
- **Docker** runs containers on one machine.
- **Kubernetes** runs containers across many machines. You declare "2 HMIs, never on the same node" and it
  places them, restarts them, moves them when a node dies and rolls out upgrades.
- **KVM** is Linux's hypervisor. It runs full virtual machines, each with its own OS and kernel. A
  containerised app has no kernel of its own.
- **KubeVirt** lets Kubernetes run a KVM VM inside a pod. The VM and the app in it stay the same; only who
  manages it changes. Red Hat sells it as OpenShift Virtualization.

**What's a laptop shortcut and what's real.**

| Layer | This lab | A real control centre |
|---|---|---|
| Machines | one laptop | physical servers |
| Kubernetes nodes | 3 Docker containers (kind) ← the shortcut | VMs on a hypervisor, or the servers themselves |
| Apps | containers in pods | containers in pods (the same) |
| Legacy software that can't be containerised | a VM in a pod (KubeVirt) | a VM in a pod (OpenShift Virtualization) |

That's why Argo CD shows the same kernel (the laptop's) on every node. Only the VM, which you reach by logging
into it, has its own kernel (`5.15.0-117-generic`).

**Helm and charts.** Helm is a package manager, but for running applications in a cluster rather than
libraries in your code. A **chart** is the package: YAML templates with blanks, plus a values file that fills
them. The grid system is the chart [`deploy/chart/gridcc`](deploy/chart/gridcc). The relationship is the same
as npm and an npm package.

**GitOps compared with a CI pipeline.**
- A GitHub Actions deploy **pushes**: a runner with credentials to the servers runs `helm upgrade` against them.
- GitOps **pulls**: an agent inside the cluster (Argo CD) watches a Git repo and keeps changing the cluster until
  it matches. A manual change gets reverted. CI still builds, tests and scans the images; GitOps deploys them.

An upgrade here, step by step:
1. Change `tag: v6` to `tag: v8` in the site repo and push.
2. Argo CD notices within 30 s and renders the chart with the new value.
3. It sees the cluster still runs v6 and replaces the pods in order, so the HMI stays up.

**Argo CD is not a Git server.** It only reads one. In an air-gapped site, Git can't be GitHub, because nothing
inside reaches the internet. The site runs its own Git server and image registry, filled from the offline
bundle. The lab's Git server is [56 lines](tools/gitserver/server.py) around Git's own `git http-backend`,
enough for clone, push and pull. Pull requests are a GitHub/GitLab feature, not Git. A real site would run GitLab
or a lighter forge such as Gitea or Forgejo.

**What to look at while it runs.**

| UI | URL | What it shows |
|---|---|---|
| Web HMI | http://127.0.0.1:28080/ | the grid, alarms, state estimation, N-1, FLISR |
| Argo CD | https://127.0.0.1:28443/ | what's deployed from Git: apps `gridcc`, `platform-pki` and `legacy-vms` (after milestone 2) |
| Headlamp (`make ui`) | http://127.0.0.1:28466/ | the whole cluster: nodes, pods, VMs (Custom Resources → kubevirt.io) |

Kubernetes isn't only a CLI. Headlamp, Lens, k9s (a terminal UI), Rancher and the OpenShift console are all
user interfaces for it. Argo CD only shows what it deploys.

The [walkthrough post](https://dzulfikar.com/articles/how-the-grid-control-centre-lab-works/) explains every
part with screenshots.

## Architecture

```mermaid
flowchart TB
  subgraph site["kind cluster = one 'site' (egress blocked)"]
    direction TB
    subgraph FLD["zone FIELD · ccl-field"]
      sim["gridsim: pandapower CIGRE MV<br/>3 RTUs, IEC 104 :2404"]
    end
    subgraph CTL["zone CONTROL · ccl-control"]
      feM["scada-fe (site MAIN)"]
      feB["scada-fe (site BACKUP)"]
      hist[("historian<br/>PostgreSQL, mTLS")]
      apps["gridapps<br/>SE · N-1 · FLISR"]
    end
    subgraph DMZ["zone DMZ · ccl-dmz"]
      hmi["web HMI x2 (read-only)"]
    end
    subgraph ENT["zone ENTERPRISE · ccl-enterprise"]
      cli["office client"]
    end
    subgraph VMS["ccl-vms"]
      vm["legacy-app-01<br/>(VM migrated from KVM)"]
    end
    plat["platform: Argo CD · cert-manager + site PKI · KubeVirt/CDI · PSA restricted · CIS-hardened control plane"]
  end
  feM & feB -- "C1 IEC 104" --> sim
  feM & feB & apps -- "TLS 1.3, client certs" --> hist
  apps -- commands --> feM
  hmi -- "C2 read API" --> feB
  cli -- "C3 HTTP" --> hmi
  git[("site Git")] --> plat
  reg[("site registry")] --> site
  kvm["legacy KVM host<br/>(libvirt container, Ansible)"] -. "cold migration" .-> vm
  bundle["offline bundle<br/>images · chart · Git bundle · SHA256SUMS"] --> git & reg
```

## Results (measured, `measurements/*.csv`)

| Topic | Before | After |
|---|---|---|
| Install (fresh site) | 14 manual steps, 81–84 s, internet needed | **1 command**, 71–85 s, **egress blocked** (211 s for the final config: 22 images, TLS, ordered waves) |
| Upgrade | 14 manual steps | **2 actions** (import images, one-line Git commit) |
| Upgrade downtime (HMI probed every 0.25 s) | 10 failed requests, 6.0 s outage | **0 failed, 0 s** |
| Main → backup failover (site frozen) | never failed over (TCP keepalive fooled by a hung node) | **8.2–9.7 s** (lease + fencing); EMS/FLISR 62 s |
| Certificate rotation (1 h certs, 2,031 probes) | – | **0 failed connections** |
| Switch to a customer CA | naive: 12 failed connections in 26.4 s | two-phase: **0** |
| Passwords between services | 1 shared | **0** (client certificates) |
| CIS benchmark FAILs (control plane / worker) | 12 / 2 | **2 / 0** (2 documented exceptions) |
| Pods violating Pod Security "restricted" | 8 / 8 | **0** |
| Forbidden inter-zone flows that connect | 8 / 8 | **0** (13/13 tests) |
| Fixable HIGH CVEs in the running image | 7 | **0**, CVE → patched in **67.3 s**, digest-verified |
| KVM VM → KubeVirt (cold migration) | – | **40.4–51.1 s** downtime, data verified |
| Memory cost of the pod around a VM | – | +66.5 MiB helpers per VM (plain KVM: 19.9 MiB shared); scheduler reserves 521 MiB for a 256 MiB guest; KubeVirt + CDI ≈ 1 GiB once per cluster |

The PM view of these numbers: [KPI sheet](docs/pm/kpi-sheet.md) · [12-month roadmap](docs/pm/roadmap-12-months.md) ·
[IEC 62443-3-3 compliance matrix](docs/pm/tender-compliance-matrix.md) · [first 90 days](docs/pm/first-90-days.md)

## Milestones

| # | Topic | Doc |
|---|---|---|
| 0 | Tools, kind cluster with site labels, local registry as an upstream mirror | [docs/00](docs/00-bootstrap.md) |
| 1 | The grid control centre: IEC 104 RTUs, SCADA main/backup, SE, N-1, FLISR, HMI, failover | [docs/01](docs/01-grid-system.md) |
| 2 | Legacy KVM + Ansible → KubeVirt + CDI (MTV explained) | [docs/02](docs/02-kvm-to-kubevirt.md) |
| 3 | Helm, site Git, Argo CD, offline bundle, install/upgrade measurements | [docs/03](docs/03-automated-airgapped-deployment.md) |
| 4 | Hardening: kube-bench CIS, audit logging, Pod Security "restricted" | [docs/04](docs/04-hardening.md) |
| 5 | PKI, customer CA, mTLS, 1 h rotation, CA change, expiry monitoring | [docs/05](docs/05-certificates.md) |
| 6 | IEC 62443 zones & conduits with automated flow tests | [docs/06](docs/06-iec62443-zones-conduits.md) |
| 7 | Zero-downtime upgrades, CVE → patch with gate and digest verification | [docs/07](docs/07-patch-and-upgrade.md) |
| 8 | PM pack | [docs/pm](docs/pm/) |

Study path: [docs/STUDY-PLAN.md](docs/STUDY-PLAN.md) (5 evenings, with a self-quiz after each).

## Quick start

Requirements: Linux, Docker (your user in the `docker` group), `/dev/kvm` for milestone 2, ~16 GB free
disk while running, ~3 GB RAM (more with KubeVirt). No root.

```bash
make up            # tools -> kind -> site Git -> CIS hardening -> offline bundle -> egress blocked -> GitOps install
make status        # what runs where, RAM, disk
open http://127.0.0.1:28080/      # HMI;  Argo CD: https://127.0.0.1:28443/
make ui            # Kubernetes web UI (Headlamp): http://127.0.0.1:28466/

make fault LINE=9  # feeder fault -> watch FLISR;  make reset-grid / make repair
make failover      # freeze the MAIN site, measure the takeover;  make failback
make test-zones    # 13 inter-zone flow tests
make cert-report   # certificate inventory;  make cert-rotate
make kube-bench    # CIS scan
make kvm-up kvm-provision kubevirt migrate-vm    # milestone 2
make patch FROM=v6 TAG=v7                         # CVE -> patched pipeline
make stop / make start                            # free RAM, keep state
make down          # remove EVERYTHING the lab created (cluster, registry, volumes, images, KVM host)
make clean         # also delete the offline bundle and the Trivy DB in .cache/
```

`make help` lists every target. Scripts are the runbooks: each `step` in them is one operator action,
which is how the step counts above are measured.

**Other hosts.** Linux x86_64 is the measured setup. On an ARM64 host, build the bundle with arm64 images:
`BUNDLE_PLATFORM=linux/arm64 make up` (the default stays `linux/amd64`). The egress block lets each node
reach its own DNS resolver, so the air gap also works where Docker's resolver isn't a private address
(Docker in a VM on macOS, for example). A Mac also needs GNU coreutils, sed and grep first on `PATH`, bash 5,
and PyYAML. It can't run milestone 2, which needs KVM.

## Footprint (honest)

Measured with everything running (incl. KubeVirt, the migrated VM and the KVM host): **4.5 GB RAM**.
Disk while running: **≈ 19 GB**, well over the 8 GB I aimed for. The three kind nodes' image stores are 9.7 GB
(each node keeps its own copy, plus ~0.9 GB of kind preloads per node); then the site registry 2.3 GB, the
offline bundle 2.4 GB (half of it KubeVirt), local images 2.5 GB and the Trivy DB 1.8 GB.
At rest after `make down` only the bundle remains (2.4 GB); `make clean` removes that too. Ways to shrink it:
two nodes instead of three, bundle without KubeVirt (`WITH_KUBEVIRT=0`), a slimmer KVM host image.

## Verified from clean

On 2026-12-07: `make down && make up` (base images kept), then the checks of every milestone, all on the
fresh site with egress blocked: Argo CD Synced/Healthy, 13/13 zone flows, 0 certificates needing attention,
kube-bench 2/0 FAIL, FLISR restore 21.6 s, failover 8.2 s, KubeVirt + CDI from the bundle, migration with data
verified (51.0 s downtime). `make up` took 5 min 40 s (the GitOps install 211 s, of which 139 s Argo syncing
the ordered waves and issuing certificates).

![status](docs/screenshots/08-status-clean-run.png)
*`make status` on the fresh site.*

## Versions

| Component | Version |
|---|---|
| kind / Kubernetes | v0.33.0 / v1.37.0 |
| kubectl / Helm | v1.37.3 / v4.3.2 |
| Argo CD | v3.6.4 |
| cert-manager / cmctl | v1.21.3 / v2.6.2 |
| KubeVirt / virtctl / CDI | v1.10.0 / v1.10.0 / v1.67.0 |
| kube-bench (benchmark) | v0.17.0 (`cis-2.0`) |
| Trivy / crane | v0.77.0 / v0.22.1 |
| PostgreSQL | 17.6-alpine |
| pandapower | 3.5.6 |
| ansible-core | 2.22 |

Pinned in [`versions.env`](versions.env); upstream manifests are vendored under [`deploy/platform`](deploy/platform).

## Repo map

```
app/ccl/          grid system: gridsim (pandapower + IEC 104 RTUs), fe (SCADA), gridapps (SE/N-1/FLISR), hmi
deploy/chart/     Helm chart (zones, hardening, TLS, upgrade waves as values)
deploy/gitops/    site values + Argo CD Applications (what a project team edits)
deploy/platform/  vendored Argo CD, cert-manager, KubeVirt/CDI, site PKI, audit policy, alert rules
deploy/manual/    the "before" manifests for the manual runbook
deploy/vms/       KubeVirt target of the migration
ansible/          legacy KVM provisioning + export
scripts/          every runbook (install, upgrade, failover, zones, certs, patch, migration, measurement)
tools/            screenshot renderer, site Git server, KVM host image, probes, report helpers
measurements/     every measured value (CSV), failed runs included and labelled
docs/             one doc per milestone + PM pack + screenshots (real output only)
```

## Licence and disclaimer

Personal learning project. Code under the MIT licence. Grid data from the CIGRE MV benchmark as shipped with
pandapower (BSD-3-Clause). Nothing here is production-ready or connected to real equipment.

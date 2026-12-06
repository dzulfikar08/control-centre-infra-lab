# KPI sheet: infrastructure & system-administration efficiency

> Personal learning lab. **Lab values are measured on one laptop** (kind, simulated grid) and are in
> [`measurements/`](../../measurements). They show how each KPI is *measured* and which design choices move
> it. They are not product or customer figures. The "real-world target" column is my own working
> assumption for a discussion, not a vendor or customer number.

## The KPIs a PM for deployment/administration efficiency would own

| # | KPI | Definition (how I'd measure it) | Lab: before | Lab: after | What moved it | Real-world target (assumption) |
|---|---|---|---|---|---|---|
| 1 | **Install effort** | operator commands/decisions for a standard system install, fresh site | 14 manual steps (runbook) | **1 command** | Helm + GitOps + offline bundle (M3) | from weeks of project work to days; count steps per install type |
| 2 | **Install time** | wall clock, fresh site, from bundle on site to "HMI shows live data" | 81.4 / 83.9 s (internet available) | 70.6 / 84.5 s (**egress blocked**) | same; machine time barely moves | track per reference architecture; dominated by human checks in reality |
| 3 | **Air-gap completeness** | images/artefacts missing when installing with egress blocked | 4 missing (3 KubeVirt operator images, 1 storage helper) | **0** | single image list + install test with egress blocked (M2, M3) | 0, proven in CI on every release |
| 4 | **Manual steps per upgrade** | operator actions for a version upgrade | 14 | **2** (import images, one-line commit) | GitOps (M3) | 1–3 regardless of system size |
| 5 | **Upgrade downtime** | HMI failed requests / longest outage during a full upgrade, probed every 0.25 s | 10 failed, **6.0 s** outage, data 7.4 s old | **0 failed, 0 s**, data ≤ 2.3 s | sync waves per site, leader hand-over on SIGTERM, shutdown grace, field not in the release (M7) | 0 s operator-visible outage for planned upgrades |
| 6 | **Upgrade machine time** | commit → all workloads on the new version | 26.1 s (manual), 33.5 s (GitOps, unordered) | 96.3 s (ordered) | *slower on purpose*: ordered waves | fits the maintenance window; safety over speed |
| 7 | **CVE → patched** | fixable HIGH/CRITICAL known → verified fixed in production | 7 fixable HIGH running | **0**, in **67.3 s** (lab), digest-verified | offline scanner + gate + build-once/promote + verify running (M7) | vendor part: days for critical; site part: next maintenance window |
| 8 | **Bad patch releases caught** | releases where "tested" ≠ "running" | 1 (v5: release step rebuilt without the fix) | caught by post-deploy scan; impossible after build-once + digest check | M7 | 0 shipped; 100 % caught before sign-off |
| 9 | **Certificate incidents** | failed connections caused by certificate renewal/rotation | – | **0 in 2,031 probes** across 3 rotations of all certs | 1 h certs, reload-not-restart (M5) | 0 per year |
| 10 | **CA change impact** | failed connections while switching to a customer CA | naive: **12 failed, 26.4 s** | two-phase: **0 of 201** | trust bundle with both roots first (M5) | 0; documented procedure in every project |
| 11 | **Shared secrets** | passwords used between components | 1 shared DB password | **0** (client-certificate auth) | mTLS (M5) | 0 static passwords between services |
| 12 | **Platform audit findings** | CIS benchmark FAILs (pinned benchmark version) | control plane 12, worker 2 | **2 / 0** (2 documented exceptions) | remediation as code (M4) | 0 unexplained; every exception has owner + date |
| 13 | **Workload hardening** | pods violating Pod Security "restricted" | 8 of 8 | **0** | chart hardening (M4) | 0 |
| 14 | **Segmentation evidence** | forbidden inter-zone flows that connect | 8 of 8 | **0**, 13/13 tests pass | default-deny + conduits (M6) | 0, tested every release |
| 15 | **Failover (site loss)** | time until the backup site leads with fresh data | never failed over (first test: frozen leader still held the lock after 170 s) | **9.7 s** | lease + fencing (M1) | seconds, stated in the tender |
| 16 | **Network apps after site loss** | EMS/FLISR results fresh again | – | **62 s** | *not yet improved*: single instance, node-failure detection | roadmap: active/standby apps |
| 17 | **VM migration downtime** | KVM → KubeVirt cold migration, per VM | – | **40.4 s** (51 MB disk) | Ansible export + CDI import (M2) | by VM class; warm migration for large disks |

## The three I would put on the first dashboard

1. **Manual steps per upgrade** (and per install). Easy to count and hard to argue with, and it predicts errors.
2. **Upgrade downtime as seen by the operator.** Measured with a probe, not claimed.
3. **CVE → patched, split into vendor time and site time.** The vendor part is what the product team owns.

## How these were measured (so the method can be reused)

- Step counts: every operator action is a `step` in [`scripts/lib.sh`](../../scripts/lib.sh); the scripts
  *are* the runbooks, so the count can't drift from reality.
- Availability: a probe (1/s or 4/s) against the HMI that also reports SCADA data age, so "up" means "showing
  fresh data", not "returns HTTP 200".
- Security posture: tools with pinned versions (kube-bench `cis-2.0`, Trivy offline DB), JSON output, kept per run.
- Every failed or invalid run is kept and labelled (e.g. `cve_known_to_patched_s_INVALID`), not deleted.

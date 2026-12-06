# 04 · Hardening: platform (CIS) and workloads (Pod Security "restricted")

> Personal learning lab. kube-bench on kind is a teaching tool; real platforms (OpenShift) ship
> their own compliance profiles (the Compliance Operator with CIS / NIST / STIG content).

## Two layers

| Layer | Standard | Tool | Lab change |
|---|---|---|---|
| Platform (control plane, kubelets) | CIS Kubernetes Benchmark v2.0 | kube-bench `--benchmark cis-2.0` | [`scripts/harden-platform.sh`](../scripts/harden-platform.sh) |
| Workloads (our pods) | Pod Security Standards "restricted" | Pod Security Admission (built into Kubernetes) | `hardening.enabled: true` in site Git |

## Workloads: from 8 violating pods to 0

What "restricted" requires, and what the chart now sets ([`_helpers.tpl`](../deploy/chart/gridcc/templates/_helpers.tpl)):
`runAsNonRoot`, a fixed UID/GID, `seccompProfile: RuntimeDefault`, `allowPrivilegeEscalation: false`,
`capabilities: drop [ALL]`; plus, beyond the standard: `readOnlyRootFilesystem: true` (writable
`emptyDir` only where needed: `/tmp`, Postgres' socket dir) and `automountServiceAccountToken: false`
(no pod in the four zones needs the Kubernetes API).

It was turned on like every other change: one block in [`site-lab.yaml`](../deploy/gitops/site-lab.yaml), commit, Argo CD.

![psa before](screenshots/04-psa-before.png)
*Before: a server-side dry run of `enforce=restricted` lists every running pod as a violation (8 pods), and inside the historian, root can write to `/usr/bin`.*

![psa after](screenshots/04-psa-after.png)
*After: the zones enforce `restricted`; Postgres runs as UID 70 on a read-only root FS; there is no service-account token; a privileged pod is rejected at admission.*

## Platform: CIS findings 12 → 2 on the control plane, 2 → 0 on workers

| Check | Fix |
|---|---|
| 1.2.15, 1.3.2, 1.4.1 profiling enabled | `--profiling=false` on apiserver, controller-manager, scheduler |
| 1.2.16–19 no API audit log | `--audit-log-*` + an [audit policy](../deploy/platform/hardening/audit-policy.yaml) |
| 1.2.30 SA token expiry extension | `--service-account-extend-token-expiration=false` |
| 4.1.1, 4.1.9 kubelet file permissions | `chmod 600` on the kubelet unit and `config.yaml`, all nodes |
| **1.2.5** `--kubelet-certificate-authority` | **accepted exception**: needs CA-signed kubelet *serving* certificates (`serverTLSBootstrap` + CSR approval). kind uses self-signed ones, and setting the flag breaks `kubectl logs/exec`. Roadmap item. |
| **1.1.12** etcd data dir owned by `etcd:etcd` | **accepted exception**: kubeadm runs etcd as root in a static pod; there is no etcd user. Mitigated by 700 permissions (1.1.11 passes). |

![kube-bench](screenshots/04-kube-bench.png)
*Measured (`measurements/kube-bench.csv`): control plane FAIL 12 → 2, worker FAIL 2 → 0. WARN barely moves (56 → 55), because WARNs are "Manual" checks a scanner can't decide (RBAC reviews, secret handling, policy reviews).*

Audit logging in practice: the first policy logged every health probe and controller read, 1.2 MB
in two minutes, which would fill the disk within CIS rotation limits (100 MB × 10). The
tightened policy logs **writes at full detail and secret access at metadata level only** (who
read `historian-auth`, never its value). That's what an auditor asks for.

## Four things that went wrong (and are now handled)

1. **kube-bench silently used the Kubernetes 1.18 benchmark.** Without API access it couldn't
   detect the version, fell back to 1.18 and reported findings for features removed years ago
   (PodSecurityPolicy, `--insecure-port`). Fixed by pinning `--benchmark cis-2.0`. Its newest mapping
   is for 1.35; this cluster is 1.37. *Ask "which benchmark version was this scanned against?"*
2. **Forcing the benchmark ran control-plane checks on workers** (54 bogus FAILs) until targets
   were set per node role.
3. **The remediation created three new FAILs:** `docker cp` wrote the patched manifests with the
   host UID instead of `root:root`. A re-scan caught it. *Always re-scan after remediating.*
4. **Live control-plane changes paused scheduling for ~1 minute.** Restarting the scheduler means
   waiting for its leader lease, so the hardened pods sat in `Pending`. The **grid was not affected**:
   during the control-plane restart, 90 HMI probes had 0 failures and a maximum data age of 1.0 s. The data plane
   doesn't need the Kubernetes API. Still: platform hardening belongs in a maintenance window.

## How to run

```bash
make kube-bench LABEL=check      # scan (job per node, results in measurements/)
make harden                      # CIS remediation (idempotent; part of `make up`)
make test-zones                  # still 13/13 with hardening on
```

## How a PM would talk about this

- "Hardening by default means the **product ships** `restricted`-compatible workloads and a
  documented list of platform exceptions with reasons. Customers' auditors start from that
  list instead of from a raw scanner report."
- "The KPI I'd track is *open findings per release* on a pinned benchmark, plus *accepted exceptions with an owner and
  a date*. 12 → 2 here; the 2 are on the roadmap, not hidden."
- "Scanner output is not the truth. It ran an outdated benchmark without telling anyone. Part of
  the PM job is making sure the evidence we hand to auditors is the right evidence."

## Interview questions

**Q: What's the difference between CIS Benchmarks and DISA STIGs?**
A: Both are configuration baselines. CIS is consensus-based and widely used commercially; STIGs are
the US DoD's mandatory baselines, usually stricter and more prescriptive. OpenShift's Compliance
Operator can scan against both.

**Q: What does Pod Security "restricted" actually prevent?**
A: Privileged containers, host namespaces and paths, privilege escalation, running as root, extra
Linux capabilities and unconfined seccomp. It does *not* cover network access (NetworkPolicy) or
image provenance (signatures, admission policy).

**Q: Why read-only root filesystem?**
A: An attacker who gets code execution can't drop tools or modify binaries, and drift is impossible:
the container is exactly the scanned image. The price is declaring every writable path explicitly.

**Q: OpenShift does this differently. How?**
A: SecurityContextConstraints (SCCs) existed before PSA. `restricted-v2` is the default, pods get a
random UID from the namespace range, and the Compliance Operator runs CIS/STIG scans as Kubernetes
objects with remediations you can apply.

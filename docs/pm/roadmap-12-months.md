# Sample 12-month roadmap: infrastructure & system-administration efficiency

> Personal learning lab: a *sample* roadmap built from what the lab taught me, written the way I would
> present it. Not based on any vendor's actual plans or backlog.

## Outcome goals (the "why")

1. **Fewer manual steps** to install and upgrade a control-centre system, so fewer project-team hours and fewer errors.
2. **Upgrades and patches without operator-visible downtime**, provable with measurements.
3. **Security that's audit-ready by default:** hardening, certificates and segmentation shipped as product features with evidence.
4. **A path from KVM to OpenShift Virtualization** that customers can take at their own pace.

## Quarter by quarter

| Quarter | Theme | Deliverables | Measured by |
|---|---|---|---|
| **Q1** Foundations: measure first | Baseline and quick wins | Instrument 2–3 real installs/upgrades with project teams (steps, hours, failure points); a **single image/artefact list** per release; offline bundle with checksums; "install with egress blocked" in CI; layer-order and build-once fixes in the release pipeline | baseline KPI sheet; air-gap completeness = 0 missing |
| **Q2** Automated deployment | GitOps for the containerised parts | Helm charts + per-site values in Git; Argo CD (OpenShift GitOps) reference setup; ordered, per-site upgrade waves with graceful hand-over; upgrade probe in release acceptance | manual steps per upgrade; operator-visible upgrade downtime |
| **Q2–Q3** Security by default | Hardening + certificates | Restricted pod security everywhere; CIS/STIG profile with documented exceptions (Compliance Operator on OpenShift); cert-manager-based PKI, short-lived certs, **customer-CA procedure (two-phase)**, expiry dashboards and alerts; remove static passwords between services | audit findings per project; certificate incidents; shared secrets = 0 |
| **Q3** Segmentation | IEC 62443 zones & conduits as code | Zone model shipped with the product (namespaces/node pools, default-deny, conduit catalogue); automated conduit tests; evidence pack for SR 5.1/5.2; design for 62351 on telecontrol with R&D | forbidden flows connecting = 0; tender evidence ready |
| **Q3–Q4** Virtualisation move | KVM → OpenShift Virtualization | Reference architecture (storage for live migration, Multus networks); VM templates as code; **MTV migration runbooks per VM class** (cold vs warm); pilot with one customer's reference system | downtime per VM class; manual steps per VM |
| **Q4** Operate & prove | Patch flow + tender kit | CVE → patch pipeline with gate and digest verification; vendor vs site patch-time reporting; compliance matrix template for 62443-3-3 SRs; HA for network applications (lesson: 62 s vs 10 s) | CVE→patched (vendor part); network apps failover time |

## Prioritisation logic

1. **Customer and project-team pain**, measured in hours and incidents (Q1 tells us which).
2. **Security/compliance must-haves** that block tenders or audits.
3. **Effort and risk.** Quick wins first when they unblock measurements (e.g. image list, build-once).

## Risks I'd name early

- **Air-gapped reality:** operators deploy images that aren't in their manifests (seen in the lab). Mitigation: CI install with egress blocked.
- **Mixed estates for years:** KVM and OpenShift side by side. Mitigation: one operating model (Git, same monitoring) for both.
- **Customer change boards** dominate patch time. Mitigation: smaller, pre-tested, digest-verified patches; report vendor vs site time separately.
- **Platform skills at customers.** Mitigation: runbooks as code, plus training material generated from the same scripts.

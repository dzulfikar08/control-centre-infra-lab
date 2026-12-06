# Sample tender compliance matrix: IEC 62443-3-3 (selected SRs)

> **Personal learning lab, self-assessment.** This is what a technical compliance answer *looks like*,
> filled honestly for the lab system. It is not an assessment by a certification body, and it says nothing
> about any vendor product. "Target SL" is the SL a utility might request for the control zone.
>
> Status: **Met** = the requirement (at the stated SL) is implemented and there is evidence in this repo ·
> **Partial** = implemented for part of the system or at a lower SL · **Not covered** = not implemented.

| SR | Requirement (short) | Target SL | Status | What the lab does | Evidence | Gap / roadmap |
|---|---|---|---|---|---|---|
| **SR 1.1** | Human user identification and authentication | 2 | **Partial** | Kubernetes API: client-certificate authentication (one admin identity in the lab); Argo CD: local admin account; API audit log records who changed what | `docs/04` (audit log); `deploy/platform/hardening/audit-policy.yaml` | The **HMI has no user login** (read-only DMZ view, anonymous). No central IdP (LDAP/AD/OIDC), no MFA (RE2 for untrusted networks at SL3). Roadmap: OIDC for HMI and Argo CD, role-based HMI views. |
| **SR 1.2** | Software process and device identification and authentication | 2 (RE1 at SL3) | **Partial** | Front-end and network applications authenticate to the historian with **X.509 client certificates** (CN = service identity, no passwords); 1 h certificates | `docs/05` (negative tests: wrong CN, no cert, password all rejected) | The **IEC 104 link is not authenticated** (no IEC 62351-3/-5). Pod-to-pod HTTP (HMI → front-end) has no mTLS. Roadmap: 62351 on telecontrol, service mesh or mTLS on all conduits. |
| **SR 3.1** | Communication integrity | 2 (cryptographic integrity: RE1, SL3) | **Partial** | TLS 1.3 on front-end/apps ↔ historian; integrity of deployments through Git history + Argo drift detection; image digests verified at release | `docs/05`, `docs/07` (digest verification) | IEC 104 and HMI HTTP carry no cryptographic integrity. Roadmap: as SR 1.2; HTTPS on the HMI with the site CA. |
| **SR 4.1** | Information confidentiality | 2 | **Partial** | Historian traffic encrypted (TLS 1.3, AES-256-GCM); secrets never logged (audit policy at Metadata level for secrets); no static passwords | `docs/05`, `docs/04` | Field and DMZ traffic in clear; data at rest (PVC) not encrypted. Roadmap: 62351, HMI TLS, encrypted storage class. |
| **SR 5.1** | Network segmentation | 2 (RE1 physical separation at SL3) | **Met at SL 2** / Partial at SL 3 | 4 zones as namespaces; default-deny per zone; conduits as explicit allow-pairs; 13 automated flow tests (8 forbidden flows blocked) | `docs/06`, `make test-zones` | SL3 expects physical/strong separation of the control network: one cluster spans all zones here. Roadmap: separate node pools/VLANs per zone (Multus), AdminNetworkPolicy guardrails. |
| **SR 5.2** | Zone boundary protection | 2 | **Partial** | Deny by default, allow by exception at each zone boundary (RE1 behaviour); command port not reachable from the DMZ; DMZ HMI is read-only by design | `docs/06` | No protocol-aware boundary device (L3/L4 only), no boundary monitoring/alerting, no "island mode" (RE2) or fail-close tests (RE3). Roadmap: protocol-aware conduits / DPI for 104, boundary flow logging. |
| **SR 7.6** | Network and security configuration settings | 2 (RE1 machine-readable reporting, SL3) | **Met** | All configuration as code in Git (chart + site values); Argo CD continuously compares and **self-heals drift**; platform settings checked with kube-bench (JSON); PSA "restricted" enforced | `docs/03`, `docs/04`, Argo CD history | Settings are reported machine-readably (Git, kube-bench JSON, Argo status). Missing: a signed baseline document per release for the customer. |

## How I would use this in a tender

- Answer **per SR, per zone**, not "the system is SL3". Tenders that ask for SL3 everywhere usually mean
  SL3 for the control zone and less for the DMZ/enterprise.
- Every "Met" needs **evidence a reviewer can rerun** (here: a make target or a screenshot of real output).
- "Partial" with a dated roadmap item scores better than an unverifiable "Met". The gaps above are
  real, and the first two (HMI authentication, 104 security) would be my first roadmap discussion with R&D.

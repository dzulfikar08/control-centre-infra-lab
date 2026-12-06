# 06 · IEC 62443 zones and conduits

> Personal learning lab. This shows the *idea* of 62443 segmentation with Kubernetes tools; it is
> not a 62443 assessment or certification of anything.

## IEC 62443 in plain words

IEC 62443 is the security standard series for industrial automation and control systems (IACS).
The parts that matter to a product vendor:

| Part | Who it is for | In one line |
|---|---|---|
| **62443-2-4** | service providers / integrators | how the project team installs and maintains securely |
| **62443-3-2** | the asset owner + integrator | do a risk assessment, split the system into **zones** and **conduits**, give each a **target security level** |
| **62443-3-3** | the *system* | the technical **system requirements (SRs)** a system must meet for SL 1–4 (e.g. SR 5.1 network segmentation) |
| **62443-4-1** | the product *supplier* | secure development lifecycle: threat modelling, secure coding, vulnerability handling, patching |
| **62443-4-2** | each *component* | technical requirements per component (embedded device, host, network device, software app) |

**Security levels (SL)** describe the attacker the zone must resist:
- **SL 1**: casual or accidental violation.
- **SL 2**: intentional, simple means, low resources, generic skills (a typical insider or opportunist).
- **SL 3**: intentional, sophisticated means, moderate resources, IACS-specific skills (organised crime, hacktivists).
- **SL 4**: intentional, sophisticated means, extended resources (nation-state).

A **zone** is a group of assets with the same security requirements. A **conduit** is the
controlled communication path between zones: you list every allowed flow, and everything else is denied.

## The lab's zones and conduits

```mermaid
flowchart TB
  subgraph ENT["Zone: ENTERPRISE (ccl-enterprise) · target SL 1"]
    ec["office / reporting client"]
  end
  subgraph DMZ["Zone: DMZ (ccl-dmz) · target SL 2"]
    hmi["web HMI (read-only)"]
  end
  subgraph CTL["Zone: CONTROL (ccl-control) · target SL 3"]
    fe["SCADA front-ends<br/>main + backup"]
    apps["EMS / ADMS apps"]
    hist[("historian")]
  end
  subgraph FLD["Zone: FIELD (ccl-field) · target SL 3"]
    rtu["substation RTUs"]
  end
  ec -- "C3: HTTP :8080 → HMI only" --> hmi
  hmi -- "C2: HTTP GET :8080 read API only" --> fe
  fe -- "C1: IEC 104 :2404 (control initiates)" --> rtu
  apps -- ":8081 commands" --> fe
  fe & apps -- ":5432" --> hist
  classDef z fill:#f6f8fa,stroke:#555
```

| Conduit | From → To | Port | Initiator | Why |
|---|---|---|---|---|
| C1 | control → field | TCP 2404 (104) | control only | telecontrol; the field never opens connections inward |
| C2 | DMZ → control | TCP 8080 | DMZ | HMI reads the snapshot API. The **command port 8081 is not in the conduit** |
| C3 | enterprise / operator LAN → DMZ | TCP 8080 | enterprise | people look at the HMI; nobody from the office reaches control or field |
| internal | inside control | 5432, 8081 | control | historian access; commands from the apps to the SCADA leader |

Implementation in [`networkpolicies.yaml`](../deploy/chart/gridcc/templates/networkpolicies.yaml):
- **every zone namespace gets `zone-default-deny`**: ingress and egress denied, except DNS;
- **each conduit is two policies**: egress on the source side and ingress on the destination side,
  matched by namespace label (`ccl/zone`) plus pod label, on an exact port.

It is switched on by one line in the site config (`zones.enforce: true`) and rolled out by Argo CD.
The enforcing component is kindnet's built-in network policy engine. No extra CNI was needed, which
the "before" run proves: the same tests all pass through before the policies exist.

## How to see it

```bash
make test-zones     # 13 real TCP connections from inside the zones, compared with the expectation
```

![before](screenshots/06-zones-before.png)
*Before: a flat cluster network. 13 of 13 flows connect, including DMZ → command port, field → historian and DMZ → Kubernetes API. 8 of the 13 are violations of the zone model.*

![after](screenshots/06-zones-after.png)
*After: the 5 conduit flows still work, and the 8 forbidden flows time out (packets dropped by policy; DNS still resolves, so these are real TCP-level blocks). FLISR still restores the grid through the command path (21.6 s, same as before).*

## Honest limits

- **Layer 3/4 only.** A NetworkPolicy allows "TCP 8080 from the HMI". It can't say "GET only" or
  "valid IEC 104 only". Real conduits add a firewall or protocol-aware gateway (deep packet inspection
  for 104, a unidirectional gateway / data diode for the enterprise side).
- **The 104 link is plaintext.** IEC 62351-3 (TLS for 104) is not implemented in the lab codec.
  The conduit restricts *who* can talk, not *what* is readable on the wire.
- **One cluster spans the zones.** In a real control centre, zones are often separate networks or
  hardware. On OpenShift you would add **AdminNetworkPolicy** (cluster-admin guardrails that app
  teams can't override), **EgressFirewall**, and Multus secondary networks to put the field-facing
  interfaces on a physically separate VLAN.
- Kubernetes API access from inside the zones is also blocked (last test). Service accounts are not
  mounted when hardening is on (milestone 4).

## How a PM would talk about this

- "Zones and conduits are mostly a **documentation and evidence** problem in tenders. The
  product should ship the zone model *as code*, with a test that proves it, so each project starts
  from a known-good segmentation instead of drawing it again."
- "I'd put 'conduit tests pass' in the release acceptance criteria. Here 13 checks run in seconds and
  caught 8 violations in the default, flat configuration."
- "For the roadmap, the layering is: policy as code in the platform (now), protocol-aware conduits
  and 62351 TLS (next), certification support for 62443-4-2 components (later)."

## Interview questions

**Q: What is a zone and what is a conduit?**
A: A zone is a group of assets with the same security requirements; a conduit is the controlled
path between two zones. 62443-3-2 says how to derive them from a risk assessment and give each a target SL.

**Q: SL 2 vs SL 3, what changes in practice?**
A: SL 3 assumes a skilled attacker with IACS knowledge. In 62443-3-3 that brings requirement
enhancements: e.g. multifactor authentication for untrusted networks, unique identification of
all software processes and devices, stronger segmentation and integrity protection on communications.

**Q: Which 62443 part is the vendor responsible for?**
A: 4-1 for how the product is developed (secure development lifecycle, patching) and 4-2 for each
component's capabilities; the *system* built from them is assessed against 3-3, and the integrator
works under 2-4.

**Q: Does a Kubernetes NetworkPolicy satisfy SR 5.1 (network segmentation)?**
A: It provides *logical* segmentation with default-deny and explicit flows, which is good evidence for
SL 1–2. For higher SLs auditors expect enforced boundary devices (SR 5.2 zone boundary protection),
monitoring of the boundaries, and often physical separation of the field network. The test output is
the kind of evidence that goes into the compliance matrix (see [`docs/pm`](pm/)).

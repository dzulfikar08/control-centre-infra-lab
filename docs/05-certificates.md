# 05 · Certificates: internal PKI, customer CA, mTLS, automatic rotation, expiry monitoring

> Personal learning lab. All numbers are measured in the lab; certificates are short-lived on purpose.

## Why this matters in a control centre

A control centre has hundreds of TLS endpoints: databases, message buses, HMIs, inter-site links,
ICCP/TASE.2 gateways. The classic failure is not cryptography, it is **operations**: a certificate
nobody remembered expires on a Sunday night, or a CA change breaks half the connections. The goals:
1. every certificate is issued and renewed **automatically**;
2. a renewal is a **non-event** (no restart, no failed connection);
3. a **customer-owned CA** is a configuration value, not a project;
4. **expiry is visible** before it bites.

## What the lab builds

```mermaid
flowchart LR
  subgraph offline["Offline (never in the cluster)"]
    croot["Customer root CA<br/>(scripts/customer-ca.sh)"]
  end
  subgraph cm["cert-manager (platform-pki Argo app)"]
    root["Lab root CA · 10 y"] --> inter["Site intermediate · 90 d"]
    cinter["Customer site intermediate<br/>(imported: cert + key, root CERT only)"]
  end
  croot -. signs .-> cinter
  inter -- "ClusterIssuer ccl-site-ca" --> leaves
  cinter -- "ClusterIssuer customer-site-ca" --> leaves
  subgraph leaves["Leaf certs in ccl-control · 1 h, renew at 30 min, new key each time"]
    h["historian-tls (server)"]
    f["scada-fe-db-tls (client, CN=scada)"]
    g["gridapps-db-tls (client, CN=gridapps)"]
  end
```

- **mTLS front-end/apps ↔ historian.** `pg_hba.conf` allows exactly one network method: `hostssl … cert`
  (TLS 1.3 minimum). The client certificate's CN **is** the database user. There are no passwords
  anywhere, so the last manual secret from milestone 3 is gone.
- **Least privilege:** `gridapps` can read SCADA data and write only its results and events.
- **Rotation without restarts:** Postgres re-reads its certificate and CA files on `pg_reload_conf()`.
  A 15-line wrapper ([`historian-pgconf.yaml`](../deploy/chart/gridcc/templates/historian-pgconf.yaml)) reloads when
  the mounted files change. Clients read the files on every new connection.
- Switched on by `tls.enabled: true` in site Git; PKI as code in [`deploy/platform/pki`](../deploy/platform/pki/pki.yaml).

![before](screenshots/05-tls-before.png)
*Before: three plaintext sessions authenticated by one shared password.*

![negative](screenshots/05-mtls-negative.png)
*After: no TLS → rejected; TLS without a client cert → rejected; a password → rejected; a valid certificate claiming another user → rejected. Even a legitimate `gridapps` session cannot write measurements.*

## Rotation: 1-hour certificates, measured

![rotation](screenshots/05-cert-rotation.png)
*`cmctl renew --all`: all three certificates re-issued in 1 s; the kubelet delivers the new files to the pod after ~45 s; Postgres reloads (no restart); the serial the historian **presents on the wire** (`openssl s_client -starttls postgres`) changes.*

| Measured (`measurements/certs.csv`) | Value |
|---|---|
| Probes during 2 forced + 1 natural renewal of all certificates (34 min, 1/s, each a *new* mTLS session) | **2,031 probes, 0 failures** |
| Time from issuance to new certificate in the pod | 45–47 s (kubelet secret sync) |
| Passwords left for historian access | **0** |

## Changing the CA under a running system

This is where real outages come from, so both procedures were measured with the same probe.

![ca switch](screenshots/05-ca-switch-compare.png)
*Naive (switch the issuer in one commit): **12 failed probes in a 26.4 s window**. The server already trusted only the new root while the clients still held the old chain (`tlsv1 alert unknown ca` / `certificate verify failed`). Two-phase: **0 failures in 201 probes**.*

![two phase](screenshots/05-ca-switch-two-phase.png)
*[`scripts/ca-switch.sh`](../scripts/ca-switch.sh): phase 1 trusts both roots and waits until every pod has them (68 s); phase 2 switches the issuer; phase 3 (later) drops the old root.*

Why the naive switch fails: cert-manager re-issues all certificates in a second, but each pod sees
its new files at a different moment (kubelet sync). For ~30 s, some endpoints trust only the new root and
some only the old one. The fix is a **trust bundle** (a ConfigMap swapped in as `ca.crt` via a projected volume)
that holds both roots during the change. Lesson learned: the trust-bundle *mechanism* must exist
before you need it. Switching it on is a pod-template change (restart), so do that in a quiet
maintenance window, not during the CA change. (Upstream's tool for this is **trust-manager**.)

The committed site config uses the vendor CA without a pinned bundle, so `make up` works on a fresh
cluster (each fresh cluster generates its own lab root). A production site would keep the bundle permanently and
generate its roots **offline**, like the customer root here. That root key never enters the cluster;
only the intermediate's key and the root *certificate* are imported.

## Expiry monitoring

![report](screenshots/05-cert-report.png)
*`make cert-report`: every certificate in the cluster with issuer, revision, expiry and % lifetime left (exit 1 if anything needs attention). Below it, the same data as cert-manager's Prometheus metric. Alert rules as code: [`deploy/platform/monitoring/cert-alerts.yaml`](../deploy/platform/monitoring/cert-alerts.yaml) (not deployed: no Prometheus in the lab, to save RAM).*

## What differs on real OpenShift

- OpenShift has its own platform PKI (service-serving certificates via `service.beta.openshift.io/serving-cert-secret-name`,
  automatic rotation of control-plane certificates). cert-manager is offered as the **cert-manager Operator for Red Hat OpenShift**.
- Ingress/route certificates from a customer CA: `IngressController.spec.defaultCertificate`, and a
  cluster-wide trust bundle via `proxy/cluster` `trustedCA`, which is OpenShift's built-in version of the trust-bundle idea.

## How a PM would talk about this

- "My certificate KPI is **certificate-related incidents per year**, and the design goal is zero. The
  way to get there is short-lived certificates that renew all the time, because a renewal that happens every
  30 minutes is tested every 30 minutes. A renewal that happens once a year fails once a year."
- "'Customer brings own CA' should be a value in the site config plus a documented two-phase
  procedure. Here it is: same change, 12 failed connections the naive way, 0 the right way."
- "In tenders the question is usually SR 1.8 (PKI) and SR 4.1/3.1 (confidentiality, integrity). Evidence:
  the negative tests and the rotation log, not a slide."

## Interview questions

**Q: Why short-lived certificates?**
A: Less damage if a key leaks, no revocation infrastructure needed in practice, and renewal is exercised so often
that it can't silently rot. It requires automation, which is the point.

**Q: Root, intermediate, leaf: why the intermediate?**
A: The root's key is the crown jewel and should stay offline. The intermediate does the daily signing and can be
replaced or revoked without re-distributing trust to every device.

**Q: How do you rotate a certificate without downtime?**
A: Issue the new one before the old expires, deliver it to the endpoint, make the server re-read it (reload, not
restart), and let new connections use it. Existing TLS sessions keep their negotiated keys.

**Q: How do you change the CA without downtime?**
A: Trust both roots everywhere first, wait until that's true on every endpoint, then switch the issuer, and
remove the old root later. Measured here: 0 vs 12 failed connections.

**Q: What's mTLS and why for a database?**
A: Both sides present certificates. The server knows which *service* is calling (CN = DB user), there are no
shared passwords to leak or rotate, and the CA becomes the single place to grant or revoke access.

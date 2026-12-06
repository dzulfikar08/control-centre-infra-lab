# Grid control centre infra lab

A hands-on, personal learning lab: a small **EMS/ADMS-style grid control centre** (simulated
substations over IEC 60870-5-104, SCADA main/backup, historian, state estimation, N-1, FLISR, web
HMI) used as a realistic workload for **infrastructure and system-administration topics**: automated
and air-gapped deployment, hardening, certificates, KVM → KubeVirt, IEC 62443 zones and conduits,
patching, plus product-management KPIs.

Everything runs on one laptop with Docker and kind, without root. Simulated grid only; no vendor
product, data or UI.

> Work in progress: the README gets the full results table at the end. Docs per milestone are in [`docs/`](docs/).

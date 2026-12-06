# Study plan: five evenings

> Personal learning lab. Each evening: ~2–3 hours. Run the commands yourself, read the matching doc,
> then answer the self-quiz without looking. Answers are in the docs (look for the section in brackets).

## Evening 1: the grid system and why redundancy is hard (docs 00, 01)

- `make up` (≈5 min the first time), open the HMI, read the one-line diagram.
- `make fault LINE=9`, then `make fault LINE=4` after `make reset-grid && make repair`: compare the two FLISR results.
- `make baddata` and watch J in the state estimation panel; `make baddata FACTOR=1.0` to clear.
- `make failover`, read the timeline, `make failback`.

Self-quiz:
1. What do EMS and ADMS each do? Name two functions of each. *(01, interview questions)*
2. Why did FLISR leave B4–B6 dark for a fault on L5-6, but restore everything for L3-8? *(01, "A fault, and FLISR")*
3. Why does a 30 % error on one line flow pass the χ² test? What would fix it in the field? *(01, "Bad data")*
4. Why did the first failover test never fail over? What are a lease and fencing? *(01, "Three real lessons")*
5. Why do EMS results come back 50 s after SCADA does? What would you put on the roadmap? *(01, measured table)*

## Evening 2: automated, air-gapped deployment (doc 03)

- `scripts/egress.sh test`, then read [`scripts/install-airgapped.sh`](../scripts/install-airgapped.sh) line by line.
- Open Argo CD (https://127.0.0.1:28443), find the `gridcc` app, look at History.
- Do an upgrade: `make upgrade TAG=v7 LABEL=study`, and read the probe summary.
- Run `scripts/report-m3.sh`.

Self-quiz:
1. Explain GitOps in two sentences. What replaces "kubectl apply"? *(03)*
2. How does the cluster get `quay.io/...` images without internet, and what's the OpenShift equivalent? *(00, 03)*
3. Why is the GitOps upgrade *slower* in machine time, and why is that fine? *(03, "honest reading")*
4. What's still manual in the air-gapped flow, and why is that on purpose? *(03, interview questions)*
5. Which KPI would you put on the first dashboard for deployment automation? *(pm/kpi-sheet)*

## Evening 3: hardening and segmentation (docs 04, 06)

- `make kube-bench LABEL=study`, then read the remaining FAILs and the exceptions table.
- Try to start a privileged pod in `ccl-dmz` and read the PSA error.
- `make test-zones`, then read [`networkpolicies.yaml`](../deploy/chart/gridcc/templates/networkpolicies.yaml) and map each policy to a conduit.

Self-quiz:
1. CIS vs STIG: what's the difference? *(04)*
2. Name three things Pod Security "restricted" forbids, and one thing it does not cover. *(04)*
3. Why did kube-bench report PodSecurityPolicy findings at first? What does that teach about audit evidence? *(04)*
4. Zone vs conduit; SL1 to SL4 in one line each. *(06)*
5. Which 62443 parts apply to the product vendor, and which to the system? *(06)*
6. Why isn't a NetworkPolicy enough for SR 5.2 at SL3? *(06, honest limits; pm/tender-compliance-matrix)*

## Evening 4: certificates (doc 05)

- `make cert-report`, `make cert-rotate`; compare the serials in the Secret and on the wire.
- Run the negative tests: `kubectl -n ccl-control exec -i deploy/scada-fe-main -- env ME=scada python - < tools/tests/mtls_negative.py`.
- Read [`scripts/ca-switch.sh`](../scripts/ca-switch.sh) and explain each phase out loud.

Self-quiz:
1. Why 1-hour certificates? What has to be true for that to be safe? *(05)*
2. How does the historian pick up a new certificate without a restart? *(05)*
3. Why did the naive CA switch break 12 connections? What does the two-phase procedure change? *(05)*
4. What does "customer brings own CA" mean in practice, and where does the root key live? *(05)*
5. Which 62443-3-3 SRs does this provide evidence for? *(05, PM section)*

## Evening 5: virtualisation, patching and the PM story (docs 02, 07, pm/)

- `make kvm-up kvm-provision`, `make kubevirt`, `make migrate-vm`; then `virtctl ssh` into the migrated VM.
- `make patch FROM=v6 TAG=v7`, then read the gate and the digest check.
- Read the whole PM pack and rehearse a 2-minute answer to: "How would you reduce the effort to install and
  patch our systems?" using three lab numbers.

Self-quiz:
1. What does KubeVirt run inside a pod? What does CDI do? *(02)*
2. Cold vs warm migration; what does MTV add on top of what the lab script does? *(02)*
3. What differs on real OpenShift (storage, networking, operators)? *(02, table)*
4. How did the first patch release ship an unpatched image, and which two rules prevent it? *(07)*
5. Split "CVE → patched" into the part the vendor owns and the part the site owns. *(07, pm/kpi-sheet)*
6. Your first 90 days in three sentences. *(pm/first-90-days)*

When done: `make stop` (keeps state) or `make down` (removes everything).

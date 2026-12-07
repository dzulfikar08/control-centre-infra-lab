# 07 · Patch and upgrade: zero-downtime rollouts and CVE → patched

> Personal learning lab. "Seconds" here are lab seconds; the real-world KPI is days (see the PM notes).

## Part A: rolling upgrade of the whole control centre, with the HMI watched

[`tools/upgrade_probe.py`](../tools/upgrade_probe.py) calls the HMI every **0.25 s** during an upgrade.
It records whether the HMI answered, how old the SCADA data was, and which versions served the request.
[`scripts/upgrade-measure.sh`](../scripts/upgrade-measure.sh) runs a GitOps upgrade (one-line commit in
site Git) under that probe.

![upgrade](screenshots/07-upgrade-compare.png)
*Measured (`measurements/upgrade-downtime.csv`). Naive: 10 failed HMI requests, a 6.0 s outage, SCADA data 7.4 s old. Improved: 0 failed requests in 496 probes, data never older than 2.3 s (normal with a 2 s simulation step).*

What the naive run showed (failure timeline from the probe log):

| t | What the HMI got | Cause |
|---|---|---|
| +30.5 s | HTTP 502 ×3 | Argo applied **both** front-end Deployments at once (`Recreate`), so for a moment there was no front-end at all |
| +31.3 … 36.3 s | timeouts ×6 | new front-ends starting; Service still routing to dying endpoints |
| +38.0 s | connection reset | an HMI pod exited mid-request on SIGTERM |
| data 7.4 s old | – | leadership moved, and the field simulator was restarted by the same release, so the 104 sessions dropped |

The fixes, all in the chart or the code, switched on in [`site-lab.yaml`](../deploy/gitops/site-lab.yaml):
1. **Argo CD sync waves:** backup front-end (wave 1) → main front-end (2) → apps (3) → HMI (4). Argo waits for
   each wave to be healthy, so one site always runs.
2. **Leader hand-over on SIGTERM** ([`fe.py`](../app/ccl/fe.py) `hand_over()`): the terminating leader closes
   the session that holds the lock, and the other site takes over within ~1 s instead of waiting for the 6 s lease.
3. **Shutdown grace** (5 s) on the front-end and HMI: keep answering while the Service removes the endpoint.
4. **The field is not part of the control-centre release** (`field.imageTag`). Substation RTUs don't
   restart because the control centre is upgraded.

The "transition" run (new chart, but the *old* pods still had the old shutdown code) sits in between:
3 failed requests, 0.8 s. A graceful-shutdown fix only helps from the release *after* it ships. Worth
knowing when planning which release carries which fix.

**Trade-off:** commit-to-running went from 33.5 s to 96.3 s, because ordered waves are slower. For a
control centre that is the right trade.

**A later real change, same path (2026-12-07):** HMI v8 (header no longer shifts between main and backup,
colour legend, fixed panel heights, one column on phones, reloads itself after an HMI upgrade). One-line
commit `tag: v8`; commit-to-running 64.8 s; 0 failed HMI requests in 362 probes; data never older than 2.3 s
([output](screenshots/07-upgrade-hmi-v8.txt)). The open page was still the v6 one and needed one manual
refresh; v8 pages reload by themselves after the next HMI upgrade.

![hmi v8](screenshots/01-hmi-v8.png)
*HMI v8 after the GitOps upgrade.*

## Part B: CVE known → patched at the site

[`scripts/patch-cve.sh`](../scripts/patch-cve.sh), timed end to end, fully offline (Trivy with the lab's own DB in `.cache/trivy`, `--offline-scan`):

1. **Scan the image running at the site.** Real findings: 7 fixable HIGH (2 OpenSSL CVEs, 1 zstd CVE in the Debian base layer), 0 CRITICAL.
2. **Patch:** rebuild with an OS-update layer keyed by `OS_PATCH_LEVEL` (1.7 s, thanks to layer ordering from M3).
3. **Gate:** scan the candidate; the pipeline stops if any fixable HIGH/CRITICAL remains. It recorded the image **digest**.
4. **Promote the same image** via GitOps (ordered, zero-downtime upgrade from part A).
5. **Verify:** the pods run *exactly* the gated digest, and a scan of what runs is clean.

![cve](screenshots/07-cve-to-patch.png)
*CVE known → patched and verified at the site: **67.3 s**. Fixable HIGH 7 → 0 (all findings 242 → 200; the remaining 47 HIGH have no fix released yet).*

![trivy](screenshots/07-trivy-before-after.png)
*Before (v4), after (v6), and the failed first attempt (v5).*

### The failed first attempt

The first run "passed" the gate and then deployed an **unpatched** image. The release step
(`upgrade-gitops.sh`) rebuilt the image from source without the patch argument, overwriting the gated
artefact under the same tag. Only step 5, scanning what actually runs, caught it: 7 fixable HIGH still
in production. Fixes: **build once, promote the same artefact** (the release step never rebuilds), and
verify by **digest**, not by tag. The measurement for that run is kept in `measurements/patch.csv`, marked invalid.

## How a PM would talk about this

- "**Upgrade downtime** isn't a property of Kubernetes, it's a property of the *product*: ordering
  across sites, graceful hand-over and shutdown behaviour. Measured here: 6 s of HMI outage became 0."
- "**CVE-to-patch** in the lab is 67 s of machine time. On a real site it's days, dominated by
  *process*: vendor assessment, test on a reference system, the customer's change board, the maintenance window. My KPI would
  split it: vendor time (CVE published → patched release available) vs site time (release → deployed). The
  vendor part is what the product team owns and can shrink with automation like this."
- "A release pipeline that rebuilds instead of promoting will eventually ship something nobody tested.
  We caught it because the last step scans what is *running*. That check belongs in every release."
- "In tenders, 62443-4-1 (practice SUM, security update management, plus DM for defect handling) asks how we track and deliver security
  updates. Evidence: scan reports per release, the gate rule, and the digest verification."

## Interview questions

**Q: How do you upgrade a redundant control centre without downtime?**
A: One site at a time (the standby first), a deliberate hand-over of the active role, health gates between steps,
graceful shutdown so in-flight requests finish, and a probe that proves it. Rollback = revert the commit.

**Q: Why scan in an air-gapped site, and how?**
A: New CVEs are published against software you already run. Ship the scanner and its vulnerability DB
into the site on a schedule (Trivy `--offline-scan` with a mirrored DB, or an internal Clair/Quay), scan what
runs, and track fixable findings.

**Q: Tag vs digest?**
A: A tag is a movable name; a digest identifies exact content. Gate and deploy by digest, otherwise "tested"
and "running" can silently differ, as happened here.

**Q: What's a reasonable patch SLA?**
A: Typical targets: critical in days, high in weeks, with compensating controls (segmentation, M6) when a
fix can't go in yet. In OT, maintenance windows and change boards dominate, so the product must make each patch
*small, tested and boring*.

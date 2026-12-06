# First 90 days (as I would approach the role)

> Personal learning lab note: my own plan, based on the lab and general product-management practice.

## Days 1–30: learn and measure

- Learn the product and the installed base: reference architectures, typical site sizes, main/backup
  set-ups, which customers are on KVM and which already run containers.
- **Sit with a project team on a real install or upgrade.** Count the steps, hours and the places where
  people wait or improvise (the lab's `step` counter, done by hand).
- Meet the stakeholders where requirements come from: project execution, customer administrators, R&D
  platform team, product security (62443-4-1 owner), tender/bid team, auditors.
- Collect the last tenders' security questions and audit findings: which SRs come up, which answers are weak.

## Days 31–60: baseline and backlog

- Publish a **baseline KPI sheet** (install steps/hours, manual steps per upgrade, upgrade downtime,
  CVE → patched split vendor/site, certificate incidents, audit findings per project).
- Build the backlog with R&D: rank by customer/project pain × compliance need × effort.
- Pick **two quick wins** that are visible to project teams (candidates from the lab: single artefact list
  + install with egress blocked; documented customer-CA procedure).
- Agree the 62443 zone model and the evidence format with product security.

## Days 61–90: commit and show

- A 12-month roadmap with outcome metrics (see [`roadmap-12-months.md`](roadmap-12-months.md)).
- The first quick win delivered and measured against the baseline.
- A KVM → OpenShift Virtualization plan per VM class (cold vs warm, network and storage mappings),
  with one reference system agreed for a pilot.
- A short, repeatable "upgrade without downtime" acceptance test proposed for every release.

## What I'd bring from my background

- Building a SCADA system (Rust) and an on-premises industrial product: I know what field data,
  redundancy and site installs feel like from the inside.
- The habit of **measuring instead of claiming**: this lab's numbers, including the failed attempts, are the example.

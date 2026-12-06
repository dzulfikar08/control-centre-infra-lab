#!/usr/bin/env bash
# Print the M3 before/after table from measurements/*.csv (real values only).
cd "$(dirname "$0")/.."
v() { awk -F, -v n="$2" '$2==n{x=$3} END{gsub(/ /,"",x); print x}' measurements/$1.csv 2>/dev/null; }
printf '%-34s %-22s %-22s\n' "" "BEFORE (manual runbook)" "AFTER (GitOps, offline)"
printf '%-34s %-22s %-22s\n' "Install: operator commands" "$(v install-manual steps)" "$(v install-gitops operator_commands)"
printf '%-34s %-22s %-22s\n' "Install: machine time (fresh site)" "$(v install-manual seconds) s (connected)" "$(v install-gitops seconds) s (air-gapped)"
printf '%-34s %-22s %-22s\n' "Upgrade: operator steps" "$(v upgrade-manual steps)" "$(v upgrade-gitops operator_actions)"
printf '%-34s %-22s %-22s\n' "Upgrade: machine time" "$(v upgrade-manual seconds) s" "$(v upgrade-gitops commit_to_running_s) s (commit->running)"
printf '%-34s %-22s %-22s\n' "Internet needed at site" "yes (image pulls)" "no (egress blocked)"
printf '%-34s %-22s %-22s\n' "Record of what changed" "engineer's notes" "Git commit + Argo history"

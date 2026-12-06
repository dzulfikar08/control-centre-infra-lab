#!/usr/bin/env bash
# Zero-downtime CA change for the control zone, through site Git:
#   phase 1: trust bundle = old root + new root   (ConfigMap content only, no restarts) -> wait for every pod
#   phase 2: switch the issuer                     (cert-manager re-issues, Postgres reloads)
# usage: scripts/ca-switch.sh <new-issuer> <old-root.pem> <new-root.pem>
set -euo pipefail
cd "$(dirname "$0")/.."
NEW_ISSUER=$1 OLD_ROOT=$2 NEW_ROOT=$3
SITE=deploy/gitops/site-lab.yaml
push() { git add -A && git commit -qm "$1" && git push -qf site main && kubectl -n argocd annotate app gridcc argocd.argoproj.io/refresh=hard --overwrite >/dev/null; }
set_tls() {  # set_tls <issuer> <comment> <pem files...>
  python3 - "$SITE" "$@" <<'PY'
import re, sys
path, issuer, comment, pems = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
s = open(path).read()
bundle = "\n".join(open(p).read().strip() for p in pems)
tls = f"tls:\n  enabled: true\n  issuer: {issuer}\n  trustBundle: |   # {comment}\n" + "\n".join("    " + l for l in bundle.splitlines()) + "\n"
s = re.sub(r"tls:\n(?:  .*\n|    .*\n)*", tls, s)
open(path, "w").write(s)
PY
}
roots_in_pods() { for p in historian-0 $(kubectl -n ccl-control get pods -l 'app in (scada-fe,gridapps)' -o name); do
  kubectl -n ccl-control exec $p -- sh -c 'cat /etc/ccl/tls/ca.crt 2>/dev/null || cat /etc/ccl/db-tls/ca.crt' | grep -c BEGIN; done | sort -u | tr '\n' ' '; }
OLD_ISSUER=$(awk '/^  issuer:/{print $2}' $SITE)
t0=$(date +%s)
echo "# phase 1 (t=0): trust BOTH roots"
set_tls "$OLD_ISSUER" "phase 1: old + new root" "$OLD_ROOT" "$NEW_ROOT"; push "lab site: CA change phase 1 - trust old and new root"
until [ "$(roots_in_pods)" = "2 " ]; do sleep 3; done
echo "  every pod trusts both roots after $(( $(date +%s) - t0 )) s"
since=$(date -u +%FT%TZ)
until kubectl -n ccl-control logs historian-0 --since-time="$since" 2>/dev/null | grep -q reloaded || kubectl -n ccl-control logs historian-0 | grep reloaded | tail -1 | grep -q "$(date -u +%H:%M)"; do sleep 2; done
echo "  historian reloaded its CA file"
t1=$(date +%s); rev=$(kubectl -n ccl-control get certificate historian-tls -o jsonpath='{.status.revision}')
echo "# phase 2 (t=$(( t1 - t0 ))s): issuer $OLD_ISSUER -> $NEW_ISSUER"
set_tls "$NEW_ISSUER" "phase 2: new issuer, still trusting both roots" "$OLD_ROOT" "$NEW_ROOT"; push "lab site: CA change phase 2 - issue from $NEW_ISSUER"
until [ "$(kubectl -n ccl-control get certificate historian-tls -o jsonpath='{.status.revision}')" -gt "$rev" ]; do sleep 2; done
since=$(date -u +%FT%TZ)
until kubectl -n ccl-control logs historian-0 --since-time="$since" | grep -q reloaded; do sleep 2; done
echo "  certificates re-issued by $NEW_ISSUER, historian reloaded after $(( $(date +%s) - t1 )) s"
for s in historian-tls scada-fe-db-tls gridapps-db-tls; do
  printf '  %-16s issuer: %s\n' $s "$(kubectl -n ccl-control get secret $s -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -issuer -nameopt compat | sed 's/issuer=//')"
done
echo "# done in $(( $(date +%s) - t0 )) s. Phase 3 (later, after every endpoint uses the new chain): drop the old root from the bundle."

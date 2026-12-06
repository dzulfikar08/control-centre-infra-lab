#!/usr/bin/env bash
# Force-renew every TLS certificate of the control zone and show that nothing breaks.
set -uo pipefail
cd "$(dirname "$0")/.."
NS=ccl-control
serials() {
  for s in historian-tls scada-fe-db-tls gridapps-db-tls; do
    kubectl -n $NS get secret $s -o jsonpath='{.data.tls\.crt}' | base64 -d \
      | openssl x509 -noout -serial -enddate -subject -nameopt compat \
      | awk -v n=$s -F= '/^serial/{sr=substr($2,1,12)} /^notAfter/{ex=$2} /^subject/{sub_=$0; sub(/^subject=/,"",sub_)} END{printf "  %-16s %-12s serial=%s..  expires %s\n", n, sub_, sr, ex}'
  done
}
on_wire() {  # serial of the certificate the historian presents on the wire right now
  kubectl -n $NS port-forward pod/historian-0 25432:5432 >/dev/null 2>&1 & local pf=$!; sleep 2
  echo | timeout 5 openssl s_client -starttls postgres -connect 127.0.0.1:25432 2>/dev/null | openssl x509 -noout -serial | cut -c1-19 | sed 's/^/  historian presents on the wire: /;s/$/../'
  kill $pf 2>/dev/null; wait $pf 2>/dev/null
}
echo "# before"; serials; on_wire
t0=$(date +%s); since=$(date -u +%FT%TZ)
rev0=$(kubectl -n $NS get certificate historian-tls -o jsonpath='{.status.revision}')
echo "# cmctl renew --all (t=0)"; cmctl renew -n $NS --all
until [ "$(kubectl -n $NS get certificate historian-tls -o jsonpath='{.status.revision}')" -gt "$rev0" ] && \
      [ -z "$(kubectl -n $NS get certificate -o jsonpath='{.items[*].status.conditions[?(@.type=="Ready")].status}' | tr ' ' '\n' | grep -v True)" ]; do sleep 1; done
echo "# all certificates re-issued after $(( $(date +%s) - t0 )) s"
until kubectl -n $NS logs historian-0 --since-time="$since" | grep -q 'reloaded'; do sleep 2; done
echo "# historian: $(kubectl -n $NS logs historian-0 --since-time="$since" | grep reloaded | tail -1 | cut -d: -f2-) ($(( $(date +%s) - t0 )) s)"
echo "# after"; serials; on_wire
kubectl -n $NS get certificate -o custom-columns=CERT:.metadata.name,READY:.status.conditions[0].status,REVISION:.status.revision,RENEWAL:.status.renewalTime

"""Certificate inventory + expiry check from `kubectl get certificates -A -o json` on stdin."""
import datetime as dt
import json
import sys

warn = float(sys.argv[1]) if len(sys.argv) > 1 else 20
now = dt.datetime.now(dt.timezone.utc)
p = lambda s: dt.datetime.fromisoformat(s.replace("Z", "+00:00"))  # noqa: E731
bad = 0
print(f"{'NAMESPACE/CERTIFICATE':<36} {'ISSUER':<16} {'READY':<5} {'REV':>3}  {'EXPIRES (UTC)':<16} {'LEFT':>8} {'LIFE':>5}  STATUS")
for c in sorted(json.load(sys.stdin)["items"], key=lambda c: c["status"].get("notAfter", "")):
    st = c.get("status", {})
    ready = any(x["type"] == "Ready" and x["status"] == "True" for x in st.get("conditions", []))
    na, nb = p(st["notAfter"]), p(st["notBefore"])
    left = (na - now).total_seconds()
    pct = 100 * left / (na - nb).total_seconds()
    flag = "OK" if ready and pct >= warn else "WARN" if ready else "NOT READY"
    bad += flag != "OK"
    h = f"{left / 86400:.0f} d" if left > 172800 else f"{left / 3600:.1f} h" if left > 7200 else f"{left / 60:.0f} min"
    name = f"{c['metadata']['namespace']}/{c['metadata']['name']}"
    print(f"{name:<36} {c['spec']['issuerRef']['name']:<16} {str(ready):<5} {st.get('revision', 0):>3}  "
          f"{na:%Y-%m-%d %H:%M} {h:>8} {pct:>4.0f}%  {flag}")
print(f"\n{bad} certificate(s) need attention (threshold: less than {warn:.0f} % of lifetime left, or not Ready)")
sys.exit(1 if bad else 0)

"""Print '<epoch> <leader-site> <max-analog-age-s> <leader-heartbeat-age-s>' from the HMI, or dashes."""
import json, sys, time, urllib.request
url = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:28080/api/snapshot"
try:
    with urllib.request.urlopen(url, timeout=1) as r:
        s = json.load(r)
    L = s.get("leader") or {}
    a = [float(p["age"]) for p in s["points"] if p["kind"] not in ("switch", "fault_ind", "trip")]
    print(f"{time.time():.1f} {L.get('site', '-')} {max(a):.1f} {float(L.get('hb_age', 99)):.1f}")
except Exception:  # noqa: BLE001
    print(f"{time.time():.1f} - - -")

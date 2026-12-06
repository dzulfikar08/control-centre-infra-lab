"""Probe the HMI every 0.25 s during an upgrade: is it answering, and how fresh is the SCADA data?
usage: upgrade_probe.py <seconds> <out.jsonl>    summary: upgrade_probe.py --summary <out.jsonl>"""
import json, sys, time, urllib.request

URL = "http://127.0.0.1:28080/api/snapshot"


def run(seconds, out):
    end = time.time() + seconds
    with open(out, "w") as f:
        while time.time() < end:
            t0 = time.time(); rec = {"t": t0}
            try:
                with urllib.request.urlopen(URL, timeout=1) as r:
                    s = json.load(r)
                a = [float(p["age"]) for p in s["points"] if p["kind"] not in ("switch", "fault_ind", "trip")]
                rec.update(ok=True, age=max(a) if a else None, hmi=r.headers.get("X-HMI-Version"),
                           fe=s["served_by"]["version"], leader=(s.get("leader") or {}).get("site"))
            except Exception as e:  # noqa: BLE001
                rec.update(ok=False, err=type(e).__name__)
            f.write(json.dumps(rec) + "\n"); f.flush()
            time.sleep(max(0, 0.25 - (time.time() - t0)))


def summary(path):
    recs = [json.loads(l) for l in open(path)]
    fails = [r for r in recs if not r["ok"]]
    # longest run of consecutive failures (HMI unavailable)
    longest, cur, start = 0.0, None, None
    for r in recs:
        if not r["ok"]:
            start = start or r["t"]; longest = max(longest, r["t"] - start + 0.25)
        else:
            start = None
    ages = [r["age"] for r in recs if r["ok"] and r.get("age") is not None]
    versions = []
    for r in recs:
        v = (r.get("hmi"), r.get("fe"))
        if r["ok"] and (not versions or versions[-1] != v):
            versions.append(v)
    stale = sum(1 for a in ages if a > 3)
    print(f"probes: {len(recs)} over {recs[-1]['t'] - recs[0]['t']:.0f} s (every 0.25 s)")
    print(f"HMI request failures: {len(fails)} ({100 * len(fails) / len(recs):.1f} %), longest unavailable window: {longest:.1f} s")
    print(f"SCADA data age: max {max(ages):.1f} s; probes with data older than 3 s: {stale}")
    print("versions seen (hmi, front-end): " + " -> ".join(f"{h}/{f}" for h, f in versions[:8]))
    return dict(probes=len(recs), failures=len(fails), longest_gap_s=round(longest, 1), max_data_age_s=round(max(ages), 1), stale=stale)


if __name__ == "__main__":
    if sys.argv[1] == "--summary":
        summary(sys.argv[2])
    else:
        run(float(sys.argv[1]), sys.argv[2])

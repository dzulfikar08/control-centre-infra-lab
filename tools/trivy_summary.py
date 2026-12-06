"""Summarise a Trivy JSON report: totals per target and the fixable HIGH/CRITICAL list."""
import collections, json, sys
d = json.load(open(sys.argv[1]))
tot, fix = collections.Counter(), collections.Counter()
rows = []
for r in d.get("Results", []):
    for x in r.get("Vulnerabilities") or []:
        tot[x["Severity"]] += 1
        if x.get("FixedVersion"):
            fix[x["Severity"]] += 1
            if x["Severity"] in ("CRITICAL", "HIGH"):
                rows.append((x["Severity"], x["VulnerabilityID"], x["PkgName"], x["InstalledVersion"], x["FixedVersion"], r["Type"]))
order = ["CRITICAL", "HIGH", "MEDIUM", "LOW", "UNKNOWN"]
print(f"image: {d.get('ArtifactName')}   os: {d.get('Metadata', {}).get('OS', {}).get('Name', '?')}")
print("all findings      " + "  ".join(f"{s}:{tot[s]}" for s in order))
print("fixable findings  " + "  ".join(f"{s}:{fix[s]}" for s in order))
for row in sorted(set(rows))[:20]:
    print("  {:<8} {:<20} {:<22} {} -> {}  ({})".format(*row))
if len(set(rows)) > 20:
    print(f"  ... {len(set(rows)) - 20} more")
print(f"SUMMARY critical_high_fixable={fix['CRITICAL'] + fix['HIGH']} critical_high_total={tot['CRITICAL'] + tot['HIGH']} total={sum(tot.values())}")

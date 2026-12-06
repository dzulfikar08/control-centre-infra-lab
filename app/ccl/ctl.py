"""Lab operator CLI for the field simulator. Runs inside the gridsim pod (kubectl exec):
    python -m ccl.ctl state | fault <line> | repair | reset | baddata <ioa> [factor]
"""
import json
import sys
import urllib.request

BASE = "http://127.0.0.1:8090"


def call(path: str, post: bool):
    req = urllib.request.Request(BASE + path, method="POST" if post else "GET")
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def main(argv):
    cmd = argv[0] if argv else "state"
    if cmd == "state":
        out = call("/", False)
    elif cmd == "fault":
        out = call(f"/fault?line={int(argv[1])}", True)
    elif cmd in ("repair", "reset"):
        out = call("/" + cmd, True)
    elif cmd == "baddata":
        out = call(f"/baddata?ioa={int(argv[1])}&factor={float(argv[2]) if len(argv) > 2 else 1.3}", True)
    else:
        print(__doc__)
        return 2
    print(json.dumps(out, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

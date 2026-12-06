"""SCADA front-end (control zone).

* Main/backup: every replica tries to take a PostgreSQL advisory lock. The holder is the
  LEADER: it opens the IEC 104 sessions to all RTUs, writes the historian and evaluates alarms.
  The other replica is a hot standby that serves read requests. If the leader's site dies, its
  database session dies with it (TCP keepalive), the lock is released and the standby takes over.
* :8080 read API (HMI, conduit DMZ -> control):  /api/snapshot /api/topology /api/role /healthz
* :8081 command API (control zone only):        POST /api/cmd {"switch": "S1", "action": "close"}
  A standby forwards commands to the leader.
"""
from __future__ import annotations

import json
import os
import socket
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import iec104 as p
from . import model
from .common import exit_on_sigterm, VERSION, connect

POD = os.environ.get("HOSTNAME", "fe")
POD_IP = os.environ.get("POD_IP") or socket.gethostbyname(socket.gethostname())
SITE = os.environ.get("SITE", "?")
LOCK_ID = 104
RTU_HOST_FMT = os.environ.get("RTU_HOST_FMT", "{name}.ccl-field.svc")
HIST_EVERY = float(os.environ.get("HIST_EVERY_S", "10"))

PTS = model.points_by_addr()
SW_BY_NAME = {pt["name"].removesuffix(".Pos"): pt for pt in PTS.values() if pt["kind"] == "switch"}

SCHEMA = """
CREATE TABLE IF NOT EXISTS points_latest(ca int, ioa int, name text, kind text, value double precision,
  ts timestamptz, PRIMARY KEY(ca, ioa));
CREATE TABLE IF NOT EXISTS measurements(ts timestamptz NOT NULL, name text, value double precision, writer text);
CREATE INDEX IF NOT EXISTS measurements_name_ts ON measurements(name, ts DESC);
CREATE TABLE IF NOT EXISTS alarms(id bigserial PRIMARY KEY, key text, ts timestamptz DEFAULT now(), severity text,
  text text, active bool DEFAULT true, cleared timestamptz);
CREATE UNIQUE INDEX IF NOT EXISTS alarms_active_key ON alarms(key) WHERE active;
CREATE TABLE IF NOT EXISTS events(id bigserial PRIMARY KEY, ts timestamptz DEFAULT now(), source text, text text);
CREATE TABLE IF NOT EXISTS ems_results(kind text PRIMARY KEY, ts timestamptz, result jsonb);
CREATE TABLE IF NOT EXISTS leader(id int PRIMARY KEY, pod text, ip text, site text, version text,
  since timestamptz, heartbeat timestamptz, rtus jsonb);
"""

state = {"leader": False, "since": None, "rtus": {}, "writes": 0, "db_errors": 0, "stopping": False}
lock_db = {"conn": None}
latest: dict[tuple[int, int], tuple[object, float]] = {}
latest_lock = threading.Lock()
clients: dict[int, "RtuClient"] = {}


def log(*a):
    print(f"fe[{POD}]:", *a, flush=True)


def ensure_schema():
    while True:
        try:
            with connect() as c:
                c.execute("SELECT pg_advisory_lock(1)")  # serialise DDL between replicas
                c.execute(SCHEMA)
                c.execute("SELECT pg_advisory_unlock(1)")
            return
        except Exception as e:  # noqa: BLE001
            log("waiting for historian:", e)
            time.sleep(2)


# --- leader election (lease + fencing) --------------------------------------------------------
# The leader holds advisory lock 104 on ONE historian session and does all its writes on that same
# session. A frozen or hung leader still has a "healthy" TCP connection (the kernel keeps ACKing),
# so the standby also watches the leader's heartbeat: if it is older than LEASE_S, the standby
# terminates the stale session (fencing). That releases the lock and kills any write the old leader
# might still try after waking up.
LEASE_S = float(os.environ.get("LEASE_S", "6"))


def leader_loop():
    while True:
        try:
            db = connect()
            lock_db["conn"] = db
            w = {"last_hist": 0.0, "last_sw": {}}
            while not state["stopping"]:
                t0 = time.time()
                if not state["leader"]:
                    if db.execute("SELECT pg_try_advisory_lock(%s)", (LOCK_ID,)).fetchone()[0]:
                        become_leader(db)
                    else:
                        fence_stale_leader(db)
                if state["leader"]:
                    db.execute("""INSERT INTO leader VALUES(1,%s,%s,%s,%s,to_timestamp(%s),now(),%s)
                        ON CONFLICT(id) DO UPDATE SET pod=excluded.pod, ip=excluded.ip, site=excluded.site,
                        version=excluded.version, since=excluded.since, heartbeat=now(), rtus=excluded.rtus""",
                               (POD, POD_IP, SITE, VERSION, state["since"], json.dumps(state["rtus"])))
                    write_cycle(db, w)
                time.sleep(max(0.05, 1 - (time.time() - t0)))
        except Exception as e:  # noqa: BLE001
            if state["stopping"]:
                return
            if state["leader"]:
                log("lost historian session, stepping down:", e)
                state["leader"] = False
            state["db_errors"] += 1
            time.sleep(1)
        if state["stopping"]:
            return


def hand_over():
    """SIGTERM (upgrade, drain): give up leadership NOW by closing the session that holds the lock,
    so the other site takes over within ~1 s instead of waiting for the lease to expire."""
    state["stopping"] = True
    was_leader, state["leader"] = state["leader"], False
    try:
        if lock_db["conn"] is not None:
            lock_db["conn"].close()
    except Exception:  # noqa: BLE001
        pass
    if was_leader:
        log("SIGTERM: leadership handed over (lock released), still serving reads during shutdown grace")


def become_leader(db):
    state["leader"], state["since"] = True, time.time()
    log(f"became LEADER (site={SITE})")
    db.execute("INSERT INTO events(source,text) VALUES('scada', %s)", (f"{POD} (site {SITE}) became SCADA leader",))
    for ca, r in model.RTUS.items():
        clients[ca] = RtuClient(ca, r)
        clients[ca].start()


def fence_stale_leader(db):
    row = db.execute("SELECT pod, extract(epoch from now()-heartbeat) FROM leader WHERE id=1").fetchone()
    if not row or row[1] < LEASE_S:
        return
    pids = [r[0] for r in db.execute(
        "SELECT pid FROM pg_locks WHERE locktype='advisory' AND objid=%s AND granted", (LOCK_ID,)).fetchall()]
    for pid in pids:
        db.execute("SELECT pg_terminate_backend(%s)", (pid,))
    if pids:
        msg = f"lease of {row[0]} expired ({row[1]:.1f} s > {LEASE_S:.0f} s): fenced its historian session"
        log(msg)
        db.execute("INSERT INTO events(source,text) VALUES('scada', %s)", (f"{POD}: {msg}",))


# --- IEC 104 master ---------------------------------------------------------------------------
class RtuClient(threading.Thread):
    def __init__(self, ca: int, rtu: dict):
        super().__init__(daemon=True)
        self.ca, self.rtu = ca, rtu
        self.sock = None
        self.vs = self.vr = 0
        self.wlock = threading.Lock()
        self.pending: dict[int, tuple[threading.Event, list]] = {}

    def send_raw(self, frame: bytes):
        with self.wlock:  # the receive thread and command callers share one socket
            self.sock.sendall(frame)

    def send_asdu(self, a: bytes):
        with self.wlock:
            self.sock.sendall(p.i_frame(self.vs, self.vr, a))
            self.vs = (self.vs + 1) & 0x7FFF

    def command(self, ioa: int, close: bool, timeout=5.0) -> str:
        ev, box = threading.Event(), []
        self.pending[ioa] = (ev, box)
        try:
            self.send_asdu(p.asdu(p.C_DC_NA_1, p.COT_ACT, self.ca, [(ioa, bytes([p.DP_ON if close else p.DP_OFF]))]))
        except OSError as e:
            self.pending.pop(ioa, None)
            return f"send failed: {e}"
        if not ev.wait(timeout):
            return "timeout"
        return box[0]

    def run(self):
        host = RTU_HOST_FMT.format(name=self.rtu["name"])
        while state["leader"]:
            try:
                self.sock = socket.create_connection((host, int(os.environ.get("RTU_PORT", self.rtu["port"]))), timeout=5)
                self.sock.settimeout(15)
                self.vs = self.vr = 0
                self.send_raw(p.u_frame(p.U_STARTDT_ACT))
                unacked = 0
                while state["leader"]:
                    kind, data, _ = p.read_frame(self.sock)
                    if kind == "U" and data == p.U_STARTDT_CON:
                        state["rtus"][self.rtu["name"]] = "connected"
                        log(f"104 session up: {self.rtu['name']} CA={self.ca}")
                        self.send_asdu(p.asdu(p.C_IC_NA_1, p.COT_ACT, self.ca, [(0, bytes([20]))]))
                    elif kind == "U" and data == p.U_TESTFR_ACT:
                        self.send_raw(p.u_frame(p.U_TESTFR_CON))
                    elif kind == "I":
                        self.vr = (self.vr + 1) & 0x7FFF
                        unacked += 1
                        if unacked >= 8:
                            self.send_raw(p.s_frame(self.vr))
                            unacked = 0
                        self.handle(p.parse_asdu(data))
            except Exception as e:  # noqa: BLE001
                state["rtus"][self.rtu["name"]] = f"down: {e}"
                time.sleep(2)
            finally:
                if self.sock:
                    self.sock.close()
        state["rtus"][self.rtu["name"]] = "standby"

    def handle(self, a: dict):
        if a["type"] == p.C_DC_NA_1:
            for ioa, _ in a["objects"]:
                if ioa in self.pending and a["cot"] in (p.COT_ACTCON, p.COT_UNKNOWN_IOA):
                    ev, box = self.pending.pop(ioa)
                    box.append("rejected" if a["neg"] else "confirmed")
                    ev.set()
            return
        now = time.time()
        with latest_lock:
            for ioa, val in a["objects"]:
                if (self.ca, ioa) in PTS:
                    if a["type"] == p.M_DP_NA_1:
                        val = val == p.DP_ON
                    latest[(self.ca, ioa)] = (val, now)


# --- historian writer + alarms -----------------------------------------------------------------
def alarm_set(vals: dict) -> dict[str, tuple[str, str]]:
    """Evaluate alarm conditions on the current values -> {key: (severity, text)}."""
    out = {}
    for (ca, ioa), (v, _) in vals.items():
        pt = PTS[(ca, ioa)]
        k, name = pt["kind"], pt["name"]
        if k == "bus_kv":
            pu = v / pt["nominal"]
            if v < 0.01 * pt["nominal"]:
                out[f"{name}.dead"] = ("high", f"{name.split('.')[0]} de-energised")
            elif pu < 0.95 or pu > 1.05:
                out[f"{name}.lim"] = ("high" if pu < 0.92 or pu > 1.08 else "medium",
                                      f"{name.split('.')[0]} voltage {v:.2f} kV ({pu:.3f} pu) outside 0.95-1.05 pu")
        elif k in ("line_load", "trafo_load") and v > 90:
            out[f"{name}.lim"] = ("high" if v > 100 else "medium", f"{name.split('.')[0]} loading {v:.0f} %")
        elif k == "fault_ind" and v:
            out[name] = ("high", f"Fault indicator picked up on {name.split('.')[0]}")
        elif k == "trip" and v:
            out[name] = ("urgent", f"{name.split('.')[0]} protection TRIP")
        elif k == "freq" and abs(v - 50) > 0.2:
            out[name] = ("high", f"Frequency {v:.3f} Hz")
    return out


def write_cycle(db, w: dict):
    """One historian write cycle on the leader's locked session."""
    with latest_lock:
        vals = dict(latest)
    if not vals:
        return
    # A value stays valid while its RTU session is up (status points only arrive on change),
    # so points of connected RTUs are stamped "now"; points of a lost RTU keep aging.
    now = time.time()
    up = {ca for ca, r in model.RTUS.items() if state["rtus"].get(r["name"]) == "connected"}
    rows = [(ca, ioa, PTS[(ca, ioa)]["name"], PTS[(ca, ioa)]["kind"], float(v), now if ca in up else ts)
            for (ca, ioa), (v, ts) in vals.items()]
    with db.transaction():
        with db.cursor() as cur:
            cur.executemany("""INSERT INTO points_latest VALUES(%s,%s,%s,%s,%s,to_timestamp(%s))
                ON CONFLICT(ca,ioa) DO UPDATE SET value=excluded.value, ts=excluded.ts""", rows)
            if now - w["last_hist"] > HIST_EVERY:
                cur.executemany("INSERT INTO measurements VALUES(now(),%s,%s,%s)",
                                [(r[2], r[4], POD) for r in rows if r[3] != "switch"])
                w["last_hist"] = now
            for (ca, ioa), (v, _) in vals.items():
                pt = PTS[(ca, ioa)]
                if pt["kind"] == "switch":
                    if (ca, ioa) in w["last_sw"] and w["last_sw"][(ca, ioa)] != v:
                        cur.execute("INSERT INTO events(source,text) VALUES('scada',%s)",
                                    (f"{pt['name'][:-4]} {'CLOSED' if v else 'OPENED'}",))
                    w["last_sw"][(ca, ioa)] = v
            want = alarm_set(vals)
            cur.execute("SELECT key FROM alarms WHERE active")
            have = {r[0] for r in cur.fetchall()}
            for key in have - want.keys():
                cur.execute("UPDATE alarms SET active=false, cleared=now() WHERE key=%s AND active", (key,))
            for key in want.keys() - have:
                sev, text = want[key]
                cur.execute("INSERT INTO alarms(key,severity,text) VALUES(%s,%s,%s)", (key, sev, text))
    state["writes"] += len(rows)


# --- APIs ----------------------------------------------------------------------------------------
def query(sql, args=()):
    with connect() as c:
        cur = c.execute(sql, args)
        return [dict(zip([d.name for d in cur.description], r)) for r in cur.fetchall()]


def snapshot() -> dict:
    with connect() as c:
        def q(sql):
            cur = c.execute(sql)
            return [dict(zip([d.name for d in cur.description], r)) for r in cur.fetchall()]
        return {
            "served_by": {"pod": POD, "site": SITE, "version": VERSION, "leader": state["leader"]},
            "leader": (q("SELECT pod, site, version, since, heartbeat, rtus, "
                         "extract(epoch from now()-heartbeat) AS hb_age FROM leader") or [None])[0],
            "points": q("SELECT name, kind, value, ts, extract(epoch from now()-ts) AS age FROM points_latest"),
            "alarms": q("SELECT id, ts, severity, text, active, cleared FROM alarms "
                        "ORDER BY active DESC, ts DESC LIMIT 40"),
            "events": q("SELECT ts, source, text FROM events ORDER BY id DESC LIMIT 25"),
            "ems": {r["kind"]: r for r in q("SELECT kind, ts, result FROM ems_results")},
        }


def forward_cmd(body: bytes) -> tuple[int, dict]:
    ld = query("SELECT ip, pod FROM leader")
    if not ld or ld[0]["pod"] == POD:
        return 503, {"error": "no leader"}
    req = urllib.request.Request(f"http://{ld[0]['ip']}:8081/api/cmd", data=body, method="POST",
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return r.status, json.load(r)


def execute_cmd(req: dict) -> tuple[int, dict]:
    pt = SW_BY_NAME.get(str(req.get("switch")))
    action = req.get("action")
    if not pt or action not in ("open", "close"):
        return 400, {"error": "need switch name and action open|close"}
    cl = clients.get(pt["ca"])
    if not cl or state["rtus"].get(cl.rtu["name"]) != "connected":
        return 503, {"error": f"RTU CA={pt['ca']} not connected"}
    t0 = time.time()
    res = cl.command(pt["ioa"], action == "close")
    by = req.get("by", "operator")
    with connect() as c:
        c.execute("INSERT INTO events(source,text) VALUES(%s,%s)",
                  (by, f"command {action.upper()} {pt['name'][:-4]} -> {res}"))
    return (200 if res == "confirmed" else 502), {"switch": pt["name"][:-4], "action": action, "result": res,
                                                  "ms": round((time.time() - t0) * 1000), "by_pod": POD}


class ReadApi(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, obj):
        b = json.dumps(obj, default=str).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        try:
            if self.path == "/healthz":
                return self.reply(200, {"ok": True})
            if self.path == "/api/role":
                return self.reply(200, {"pod": POD, "site": SITE, "version": VERSION, **state})
            if self.path == "/api/topology":
                return self.reply(200, model.topology_json())
            if self.path == "/api/snapshot":
                return self.reply(200, snapshot())
            self.reply(404, {"error": "not found"})
        except Exception as e:  # noqa: BLE001
            self.reply(503, {"error": str(e)})


class CmdApi(ReadApi):
    def do_GET(self):
        self.reply(404, {"error": "POST /api/cmd"})

    def do_POST(self):
        try:
            body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            if self.path != "/api/cmd":
                return self.reply(404, {"error": "not found"})
            if not state["leader"]:
                return self.reply(*forward_cmd(body))
            self.reply(*execute_cmd(json.loads(body)))
        except Exception as e:  # noqa: BLE001
            self.reply(500, {"error": str(e)})


def main():
    exit_on_sigterm(float(os.environ.get("SHUTDOWN_GRACE_S", "0")), on_term=hand_over)
    ensure_schema()
    threading.Thread(target=leader_loop, daemon=True).start()
    threading.Thread(target=lambda: ThreadingHTTPServer(("0.0.0.0", 8081), CmdApi).serve_forever(),
                     daemon=True).start()
    log(f"{VERSION} site={SITE}: read API :8080, command API :8081")
    ThreadingHTTPServer(("0.0.0.0", 8080), ReadApi).serve_forever()


if __name__ == "__main__":
    main()

"""Field zone: grid simulation + substation RTUs.

* pandapower runs a power flow of the lab grid every STEP seconds with a daily load profile.
* A line fault (injected with `python -m ccl.ctl fault <line>`) is solved with an IEC 60909
  short-circuit calculation: lines that carry fault current raise their fault indicator (FI),
  then protection trips the most selective closed circuit breaker that de-energises the fault.
* Three IEC 104 outstations (one per RTU, see model.RTUS) publish the values and accept
  C_DC_NA_1 switch commands from the control centre.
* An admin API for the lab operator (faults, bad data) listens on 127.0.0.1 only, so it is
  reachable through `kubectl exec` but not over the network.
"""
from __future__ import annotations

import copy
import json
import math
import os
import random
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

import pandapower as pp
import pandapower.shortcircuit as sc
import pandapower.topology as top

from . import iec104 as p
from . import model
from .common import exit_on_sigterm

STEP = float(os.environ.get("SIM_STEP_S", "2"))
DAY_S = float(os.environ.get("SIM_DAY_S", "900"))  # one simulated "day" of load profile
log_lock = threading.Lock()


def log(*a):
    with log_lock:
        print("gridsim:", *a, flush=True)


class Grid:
    def __init__(self):
        self.net = model.build_net()
        eg = self.net.ext_grid
        for col, val in (("s_sc_max_mva", 3000.0), ("rx_max", 0.1)):
            if col not in eg or eg[col].isna().any():
                eg[col] = val
        self.lock = threading.RLock()
        self.points = model.point_list()
        self.values: dict[tuple[int, int], object] = {}
        self.fault_line: int | None = None
        self.fi: set[int] = set()        # lines with a raised fault indicator
        self.trips: set[int] = set()     # breakers opened by protection
        self.bias: dict[int, float] = {}  # ioa -> multiplicative bad-data bias
        self.listeners: list = []
        self.step_no = 0
        self.step()

    # --- topology helpers --------------------------------------------------------------
    def supplied_buses(self, net=None) -> set[int]:
        net = net or self.net
        g = top.create_nxgraph(net, respect_switches=True)
        src = set(net.ext_grid.bus)
        out = set()
        for comp in top.connected_components(g):
            if comp & src:
                out |= comp
        return out

    def line_energized(self, li: int, net=None) -> bool:
        net = net or self.net
        sw = net.switch[(net.switch.et == "l") & (net.switch.element == li)]
        if not sw.closed.all():
            return False
        sup = self.supplied_buses(net)
        return int(net.line.from_bus[li]) in sup or int(net.line.to_bus[li]) in sup

    # --- protection ---------------------------------------------------------------------
    def fault_currents(self, li: int) -> dict[int, float]:
        """Insert a bus at the middle of line li, short-circuit it, return line -> Ikss (kA)."""
        n = copy.deepcopy(self.net)
        ln = n.line.loc[li]
        mid = pp.create_bus(n, vn_kv=float(n.bus.vn_kv[ln.to_bus]))
        half = float(ln.length_km) / 2
        new = pp.create_line_from_parameters(
            n, mid, int(ln.to_bus), half, ln.r_ohm_per_km, ln.x_ohm_per_km, ln.c_nf_per_km, ln.max_i_ka)
        n.line.at[li, "to_bus"], n.line.at[li, "length_km"] = mid, half
        at_to = (n.switch.et == "l") & (n.switch.element == li) & (n.switch.bus == int(ln.to_bus))
        n.switch.loc[at_to, "element"] = new
        sc.calc_sc(n, bus=mid, branch_results=True, case="max")
        res = n.res_line_sc.ikss_ka.to_dict()
        res[li] = max(res.get(li, 0.0), res.get(new, 0.0))
        return {k: v for k, v in res.items() if k in self.net.line.index}

    def protection(self):
        li = self.fault_line
        if li is None or not self.line_energized(li):
            return
        ik = self.fault_currents(li)
        newly = {l for l, i in ik.items() if i and i > 0.6}   # FI pickup 600 A
        self.fi |= newly
        cbs = self.net.switch[(self.net.switch.type == "CB") & self.net.switch.closed]
        order = sorted(cbs.index, key=lambda s: self.net.switch.et[s] == "t")  # feeder CBs first (selectivity)
        for s in order:
            self.net.switch.at[s, "closed"] = False
            if not self.line_energized(li):
                self.trips.add(s)
                log(f"PROTECTION: fault on line {li} ({max(ik.values()):.2f} kA), tripped {self.net.switch.name[s]}, "
                    f"FI raised on lines {sorted(newly)}")
                return
            self.net.switch.at[s, "closed"] = True

    # --- simulation step ---------------------------------------------------------------
    def step(self):
        with self.lock:
            t = time.time()
            day = LOAD_SCALE(t)
            n = self.net
            n.load["p_mw"] = n.load.p_base * day * (1 + 0.02 * random.random())
            n.load["q_mvar"] = n.load.q_base * day * (1 + 0.02 * random.random())
            self.protection()
            try:
                pp.runpp(n, numba=False)
            except Exception:  # noqa: BLE001
                try:
                    pp.runpp(n, numba=False, init="flat", max_iteration=30)
                except Exception as e:  # noqa: BLE001
                    log("power flow failed:", e)
            self.step_no += 1
            self.values = self._measure(t)
        for cb in list(self.listeners):
            cb()

    def _measure(self, t: float) -> dict:
        n, v = self.net, {}
        noise = lambda x: x * (1 + random.gauss(0, 0.002))  # noqa: E731
        for pt in self.points:
            k, i = pt["kind"], pt["idx"]
            if k == "bus_kv":
                vm = n.res_bus.vm_pu[i]
                val = 0.0 if math.isnan(vm) else noise(vm * n.bus.vn_kv[i])
            elif k == "line_p":
                val = _nz(n.res_line.p_from_mw[i])
            elif k == "line_q":
                val = _nz(n.res_line.q_from_mvar[i])
            elif k == "line_i":
                val = _nz(n.res_line.i_from_ka[i]) * 1000
            elif k == "line_load":
                val = _nz(n.res_line.loading_percent[i])
            elif k == "trafo_p":
                val = _nz(n.res_trafo.p_hv_mw[i])
            elif k == "trafo_load":
                val = _nz(n.res_trafo.loading_percent[i])
            elif k == "grid_p":
                val = _nz(n.res_ext_grid.p_mw.sum())
            elif k == "grid_q":
                val = _nz(n.res_ext_grid.q_mvar.sum())
            elif k == "freq":
                val = 50 + 0.015 * math.sin(t / 37) + random.gauss(0, 0.003)
            elif k == "switch":
                val = bool(n.switch.closed[i])
            elif k == "fault_ind":
                val = i in self.fi
            elif k == "trip":
                val = i in self.trips
            else:
                continue
            if pt["type"] == "float":
                val = float(val) * self.bias.get(pt["ioa"], 1.0)
                if k in ("line_p", "line_q", "line_i", "trafo_p", "grid_p", "grid_q"):
                    val = noise(val)
            v[(pt["ca"], pt["ioa"])] = val
        return v

    # --- operations ----------------------------------------------------------------------
    def command(self, si: int, close: bool) -> bool:
        with self.lock:
            if si not in self.net.switch.index:
                return False
            self.net.switch.at[si, "closed"] = close
            if close:
                self.trips.discard(si)
            log(f"COMMAND: {self.net.switch.name[si]} -> {'CLOSE' if close else 'OPEN'}")
        self.step()
        return True

    def inject_fault(self, li: int):
        with self.lock:
            self.fault_line = li
            log(f"FAULT injected on line {li} ({self.net.line.name[li]})")
        self.step()

    def repair(self):
        """Crew repaired the line; FIs reset. Switching back to normal is left to the operator."""
        with self.lock:
            self.fault_line, self.fi = None, set()
            log("fault repaired, fault indicators reset")
        self.step()

    def reset(self):
        """Back to the normal switching state of the benchmark network."""
        with self.lock:
            base = model.build_net()
            self.net.switch["closed"] = base.switch.closed.values
            self.fault_line, self.fi, self.trips, self.bias = None, set(), set(), {}
            log("reset to normal state")
        self.step()


def LOAD_SCALE(t: float) -> float:  # noqa: N802
    phase = 2 * math.pi * (t % DAY_S) / DAY_S
    return model.LOAD_SCALE_BASE + 0.10 * math.sin(phase) + 0.04 * math.sin(3 * phase)


def _nz(x) -> float:
    return 0.0 if x is None or (isinstance(x, float) and math.isnan(x)) else float(x)


# --- IEC 104 outstation ---------------------------------------------------------------------
class Outstation(threading.Thread):
    def __init__(self, grid: Grid, ca: int, port: int):
        super().__init__(daemon=True)
        self.grid, self.ca, self.port = grid, ca, port
        self.pts = [pt for pt in grid.points if pt["ca"] == ca]

    def run(self):
        srv = socket.socket()
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("0.0.0.0", self.port))
        srv.listen(4)
        log(f"RTU CA={self.ca} ({model.RTUS[self.ca]['name']}) listening on :{self.port}, {len(self.pts)} points")
        while True:
            conn, addr = srv.accept()
            log(f"RTU CA={self.ca}: master connected from {addr[0]}")
            Session(self, conn, addr).start()


class Session(threading.Thread):
    def __init__(self, os_: Outstation, conn, addr):
        super().__init__(daemon=True)
        self.os, self.conn, self.addr = os_, conn, addr
        self.vs = self.vr = self.ack = 0
        self.active = False
        self.wlock = threading.Lock()
        self.last_digital: dict[int, object] = {}
        self.blocked_since = 0.0

    def send(self, data: bytes):
        with self.wlock:
            self.conn.sendall(data)

    def send_asdu(self, a: bytes):
        with self.wlock:
            self.conn.sendall(p.i_frame(self.vs, self.vr, a))
            self.vs = (self.vs + 1) & 0x7FFF

    def objects(self, typ: str, only_changed=False):
        vals, objs = self.os.grid.values, []
        for pt in self.os.pts:
            if pt["type"] != typ:
                continue
            v = vals.get((pt["ca"], pt["ioa"]))
            if v is None:
                continue
            if only_changed and self.last_digital.get(pt["ioa"]) == v:
                continue
            if typ != "float":
                self.last_digital[pt["ioa"]] = v
            objs.append(p.float_obj(pt["ioa"], v) if typ == "float" else
                        p.double_obj(pt["ioa"], v) if typ == "dp" else p.single_obj(pt["ioa"], v))
        return objs

    def push(self, cot, only_changed=False):
        for typ, tid in (("dp", p.M_DP_NA_1), ("sp", p.M_SP_NA_1), ("float", p.M_ME_NC_1)):
            objs = self.objects(typ, only_changed=bool(only_changed) and typ != "float")
            per = 240 // (3 + len(objs[0][1])) if objs else 1   # APDU max 253 bytes (ASDU <= 249)
            for i in range(0, len(objs), per):
                self.send_asdu(p.asdu(tid, cot, self.os.ca, objs[i:i + per]))

    def outstanding(self) -> int:
        return (self.vs - self.ack) & 0x7FFF

    def on_step(self):
        if not self.active:
            return
        if self.outstanding() >= p.K_WINDOW:      # k window full: master is not confirming
            self.blocked_since = self.blocked_since or time.time()
            if time.time() - self.blocked_since > p.T1_S:
                log(f"RTU CA={self.os.ca}: t1 expired, {self.outstanding()} I-frames unconfirmed, "
                    f"closing session {self.addr[0]}")
                self.active = False
                try:
                    self.conn.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
            return
        self.blocked_since = 0.0
        try:
            self.push(p.COT_SPONT, only_changed=True)
        except OSError:
            pass

    def run(self):
        self.os.grid.listeners.append(self.on_step)
        try:
            while True:
                kind, data, ack = p.read_frame(self.conn)
                if kind in ("S", "I"):
                    self.ack = ack
                if kind == "U":
                    if data == p.U_STARTDT_ACT:
                        self.active = True
                        self.send(p.u_frame(p.U_STARTDT_CON))
                    elif data == p.U_STOPDT_ACT:
                        self.active = False
                        self.send(p.u_frame(p.U_STOPDT_CON))
                    elif data == p.U_TESTFR_ACT:
                        self.send(p.u_frame(p.U_TESTFR_CON))
                elif kind == "I":
                    self.vr = (self.vr + 1) & 0x7FFF
                    a = p.parse_asdu(data)
                    if a["type"] == p.C_IC_NA_1:
                        self.send_asdu(p.asdu(p.C_IC_NA_1, p.COT_ACTCON, self.os.ca, [(0, bytes([20]))]))
                        self.last_digital.clear()
                        self.push(p.COT_INTERROGATED)
                        self.send_asdu(p.asdu(p.C_IC_NA_1, p.COT_ACTTERM, self.os.ca, [(0, bytes([20]))]))
                    elif a["type"] == p.C_DC_NA_1 and a["objects"]:
                        ioa, dco = a["objects"][0]
                        si = ioa - 1000
                        known = any(pt["ioa"] == ioa and pt["kind"] == "switch" for pt in self.os.pts)
                        raw = [(ioa, bytes([dco]))]
                        if not known or dco not in (1, 2):
                            self.send_asdu(p.asdu(p.C_DC_NA_1, p.COT_UNKNOWN_IOA if not known else p.COT_ACTCON,
                                                  self.os.ca, raw, negative=True))
                            continue
                        self.send_asdu(p.asdu(p.C_DC_NA_1, p.COT_ACTCON, self.os.ca, raw))
                        self.os.grid.command(si, dco == p.DP_ON)
                        self.send_asdu(p.asdu(p.C_DC_NA_1, p.COT_ACTTERM, self.os.ca, raw))
        except (ConnectionError, OSError, ValueError) as e:
            log(f"RTU CA={self.os.ca}: session {self.addr[0]} closed ({e})")
        finally:
            if self.on_step in self.os.grid.listeners:
                self.os.grid.listeners.remove(self.on_step)
            self.conn.close()


# --- admin API (localhost only) ---------------------------------------------------------------
def admin_server(grid: Grid):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def _reply(self, obj, code=200):
            b = json.dumps(obj, default=str).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)

        def do_GET(self):
            n = grid.net
            self._reply({"fault_line": grid.fault_line, "fi": sorted(grid.fi),
                         "trips": [n.switch.name[s] for s in grid.trips],
                         "open_switches": n.switch[~n.switch.closed].name.tolist(),
                         "supplied_buses": sorted(int(b) for b in grid.supplied_buses()), "bias": grid.bias,
                         "load_scale": round(LOAD_SCALE(time.time()), 3)})

        def do_POST(self):
            u = urlparse(self.path)
            q = {k: v[0] for k, v in parse_qs(u.query).items()}
            if u.path == "/fault":
                grid.inject_fault(int(q["line"]))
            elif u.path == "/repair":
                grid.repair()
            elif u.path == "/reset":
                grid.reset()
            elif u.path == "/baddata":
                ioa, f = int(q["ioa"]), float(q.get("factor", "1.3"))
                with grid.lock:
                    if f == 1.0:
                        grid.bias.pop(ioa, None)
                    else:
                        grid.bias[ioa] = f
            else:
                return self._reply({"error": "unknown"}, 404)
            self.do_GET()

    ThreadingHTTPServer(("127.0.0.1", 8090), H).serve_forever()


def main():
    exit_on_sigterm()
    grid = Grid()
    log(f"model: {len(grid.net.bus)} buses, {len(grid.net.line)} lines, {len(grid.net.switch)} switches, "
        f"{len(grid.points)} telemetry points")
    for ca, r in model.RTUS.items():
        Outstation(grid, ca, r["port"]).start()
    threading.Thread(target=admin_server, args=(grid,), daemon=True).start()
    # health endpoint for probes
    threading.Thread(target=lambda: ThreadingHTTPServer(("0.0.0.0", 8080), _Health).serve_forever(),
                     daemon=True).start()
    while True:
        time.sleep(STEP)
        grid.step()


class _Health(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")


if __name__ == "__main__":
    main()

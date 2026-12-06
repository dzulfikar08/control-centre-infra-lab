"""Control-centre network applications (control zone). Inputs: SCADA data from the historian only.

EMS-style
  * State estimation (WLS): best estimate of bus voltages and flows from noisy telemetry,
    chi-square test + largest normalised residual to flag bad data.
  * N-1 contingency analysis: take out each line/transformer, run a power flow, report overloads,
    voltage violations and lost load, and whether a tie switch can restore it.
ADMS-style
  * FLISR: on a protection trip, locate the faulted section from fault indicators, isolate it,
    restore the healthy upstream part (re-close the feeder breaker) and the downstream part
    (close the best tie switch, chosen by power flow). Commands go through the SCADA front-end.

Real EMS run on transmission models and real ADMS use unbalanced models; the lab runs both on
the same balanced 20 kV benchmark to keep the infra lab small. The algorithms are the real ones.
"""
from __future__ import annotations

import copy
import json
import math
import os
import time
import traceback
import urllib.request

import networkx as nx
import pandapower as pp
import pandapower.topology as top
from pandapower.estimation import estimate
from scipy.stats import chi2

from . import model
from .common import exit_on_sigterm, VERSION, connect

CMD_URL = os.environ.get("CMD_URL", "http://scada-fe-cmd.ccl-control.svc:8081/api/cmd")
CYCLE = float(os.environ.get("APPS_CYCLE_S", "5"))
N1_EVERY = int(os.environ.get("N1_EVERY", "3"))
FLISR_MODE = os.environ.get("FLISR_MODE", "auto")   # auto | advisory
POD = os.environ.get("HOSTNAME", "gridapps")
V_MIN, V_MAX, LOAD_MAX = 0.93, 1.07, 100.0           # post-contingency limits


def log(*a):
    print("gridapps:", *a, flush=True)


# --- SCADA input ---------------------------------------------------------------------------------
def read_scada() -> dict[str, float]:
    with connect() as c:
        rows = c.execute("SELECT name, value, extract(epoch from now()-ts) FROM points_latest").fetchall()
    return {n: v for n, v, age in rows if age is not None and age < 30}


def scada_net(vals: dict) -> "pp.pandapowerNet":
    """Model with the switch states SCADA reports, loads scaled to the measured intake."""
    net = model.build_net()
    for si in net.switch.index:
        key = f"{net.switch.name[si]}.Pos"
        if key in vals:
            net.switch.at[si, "closed"] = vals[key] >= 0.5
    scale = model.LOAD_SCALE_BASE
    if vals.get("GRID.P", 0) > 1:
        base = net.load.p_base.sum()
        scale = vals["GRID.P"] / base / 1.02  # ~2 % losses
    net.load["p_mw"] = net.load.p_base * scale
    net.load["q_mvar"] = net.load.q_base * scale
    return net


def supplied(net) -> set[int]:
    g = top.create_nxgraph(net, respect_switches=True)
    src = set(net.ext_grid.bus)
    return set().union(*[c for c in top.connected_components(g) if c & src])


def line_tag(net, li) -> str:
    return f"L{int(net.line.from_bus[li])}-{int(net.line.to_bus[li])}"


# --- state estimation ------------------------------------------------------------------------------
def state_estimation(vals: dict) -> dict:
    t0 = time.time()
    net = scada_net(vals)
    sup = supplied(net)
    dead = [b for b in net.bus.index if b not in sup]
    net.bus.loc[dead, "in_service"] = False
    meas = []  # (label, type, element_type, element, side, value, std)
    for b in net.bus.index:
        if b in sup and f"B{b}.V" in vals:
            vm = vals[f"B{b}.V"] / net.bus.vn_kv[b]
            meas.append((f"B{b}.V", "v", "bus", b, None, vm, 0.004))
    for li in net.line.index:
        f, t = int(net.line.from_bus[li]), int(net.line.to_bus[li])
        sw_ok = net.switch[(net.switch.et == "l") & (net.switch.element == li)].closed.all()
        tag = line_tag(net, li)
        if f in sup and t in sup and sw_ok and f"{tag}.P" in vals:
            for q, mt in (("P", "p"), ("Q", "q")):
                z = vals[f"{tag}.{q}"]
                meas.append((f"{tag}.{q}", mt, "line", li, "from", z, max(0.01, 0.02 * abs(z))))
        elif not sw_ok or f not in sup or t not in sup:
            net.line.at[li, "in_service"] = False
    for ti in net.trafo.index:
        if f"T{ti + 1}.P" in vals and int(net.trafo.lv_bus[ti]) in sup:
            z = vals[f"T{ti + 1}.P"]
            meas.append((f"T{ti + 1}.P", "p", "trafo", ti, "hv", z, max(0.02, 0.02 * abs(z))))
    # Redundancy for bad-data detection: without these, every line flow in a radial feeder is a
    # *critical* measurement (its error hides in the unmeasured load downstream, residual = 0).
    #  - zero-injection buses (no load, no generation): exact "virtual" measurements
    #  - loaded buses: pseudo-measurements from the load profile, with a wide uncertainty (30 %)
    for b in net.bus.index:
        if b in sup and b not in set(net.ext_grid.bus):
            pl = float(net.load[net.load.bus == b].p_mw.sum())
            ql = float(net.load[net.load.bus == b].q_mvar.sum())
            kind = "zero-inj" if pl == 0 else "pseudo"
            for mt, z in (("p", pl), ("q", ql)):
                std = 0.001 if pl == 0 else max(0.02, 0.3 * abs(z))
                meas.append((f"B{b}.{mt.upper()}inj({kind})", mt, "bus", b, None, z, std))
    for label, mt, et, el, side, z, std in meas:
        pp.create_measurement(net, mt, et, z, std, element=el, side=side, name=label)
    out = estimate(net, init="flat", algorithm="wls", maximum_iterations=30)
    ok = out.get("success", False) if isinstance(out, dict) else bool(out)
    res = {"converged": bool(ok), "n_meas": len(meas), "dead_buses": [int(b) for b in dead],
           "ms": None, "version": VERSION}
    if ok:
        resid = []
        for label, mt, et, el, side, z, std in meas:
            if et == "bus" and mt == "v":
                h = net.res_bus_est.vm_pu[el]
            elif et == "bus":
                h = net.res_bus_est.p_mw[el] if mt == "p" else net.res_bus_est.q_mvar[el]
            elif et == "line":
                h = net.res_line_est.p_from_mw[el] if mt == "p" else net.res_line_est.q_from_mvar[el]
            else:
                h = net.res_trafo_est.p_hv_mw[el]
            resid.append((label, (z - h) / std, z, h))
        n_states = 2 * len([b for b in net.bus.index if b in sup]) - 1
        dof = max(1, len(meas) - n_states)
        J = sum(r * r for _, r, _, _ in resid)
        thr = float(chi2.ppf(0.99, dof))
        worst = sorted(resid, key=lambda x: -abs(x[1]))[:5]
        res.update({
            "J": round(J, 1), "J_threshold": round(thr, 1), "dof": dof, "bad_data": bool(J > thr),
            "worst": [{"point": l, "r_norm": round(r, 2), "measured": round(z, 3), "estimated": round(h, 3)}
                      for l, r, z, h in worst],
            "bus_vm_pu": {int(b): round(float(v), 4) for b, v in net.res_bus_est.vm_pu.items()
                          if not math.isnan(v)},
        })
    res["ms"] = round((time.time() - t0) * 1000)
    return res


# --- N-1 -------------------------------------------------------------------------------------------
def check(net, sup_before: set[int]) -> dict:
    try:
        pp.runpp(net, numba=False)
    except Exception:  # noqa: BLE001
        return {"diverged": True}
    sup = supplied(net)
    lost = [b for b in sup_before if b not in sup]
    lost_mw = float(net.load[net.load.bus.isin(lost)].p_mw.sum())
    vm = net.res_bus.vm_pu.dropna()
    vio_v = [int(b) for b, v in vm.items() if v < V_MIN or v > V_MAX]
    over = [line_tag(net, li) for li, v in net.res_line.loading_percent.items() if v > LOAD_MAX]
    over += [f"T{ti + 1}" for ti, v in net.res_trafo.loading_percent.items() if v > LOAD_MAX]
    return {"lost_buses": sorted(int(b) for b in lost), "lost_mw": round(lost_mw, 2), "v_violations": vio_v,
            "overloads": over, "min_vm": round(float(vm.min()), 3) if len(vm) else None,
            "max_loading": round(float(net.res_line.loading_percent.max()), 1)}


def open_ties(net) -> list[int]:
    return [int(s) for s in net.switch.index if not net.switch.closed[s] and net.switch.type[s] == "LBS"]


def contingency_analysis(vals: dict) -> dict:
    t0 = time.time()
    base = scada_net(vals)
    sup0 = supplied(base)
    out = []
    elements = [("line", li, line_tag(base, li)) for li in base.line.index
                if int(base.line.from_bus[li]) in sup0 and
                base.switch[(base.switch.et == "l") & (base.switch.element == li)].closed.all()]
    elements += [("trafo", ti, f"T{ti + 1}") for ti in base.trafo.index]
    for et, idx, tag in elements:
        net = copy.deepcopy(base)
        getattr(net, et).at[idx, "in_service"] = False
        r = check(net, sup0)
        r["element"] = tag
        if r.get("lost_buses"):
            best = None
            for s in open_ties(net):
                n2 = copy.deepcopy(net)
                n2.switch.at[s, "closed"] = True
                r2 = check(n2, sup0)
                if r2.get("diverged"):
                    continue
                ok = not r2["v_violations"] and not r2["overloads"]
                cand = (len(r2["lost_buses"]), not ok, r2["max_loading"], net.switch.name[s], ok)
                best = min(best, cand) if best else cand
            r["restore_via"] = best[3] if best and best[0] < len(r["lost_buses"]) else None
            r["restore_clean"] = bool(best and best[4])
        r["status"] = ("violation" if r.get("overloads") or r.get("v_violations")
                       else "loss_restorable" if r.get("restore_via") and r.get("restore_clean")
                       else "loss_of_supply" if r.get("lost_buses") else "secure")
        out.append(r)
    order = {"violation": 0, "loss_of_supply": 1, "loss_restorable": 2, "secure": 3}
    out.sort(key=lambda r: (order[r["status"]], -r.get("lost_mw", 0)))
    return {"contingencies": out, "n": len(out), "ms": round((time.time() - t0) * 1000),
            "secure": sum(r["status"] == "secure" for r in out),
            "restorable": sum(r["status"] == "loss_restorable" for r in out)}


# --- FLISR -----------------------------------------------------------------------------------------
class Flisr:
    def __init__(self):
        self.handled: frozenset | None = None
        self.result: dict = {"state": "idle"}

    def section(self, net, li: int) -> tuple[set[int], set[int], set[int]]:
        """Lines and interior buses of the isolable section around line li, and the switches bounding it."""
        sw = net.switch[net.switch.et == "l"]
        sw_at = {(int(r.element), int(r.bus)): int(i) for i, r in sw.iterrows()}
        lines, bounds, buses, todo = {li}, set(), set(), [li]
        while todo:
            l = todo.pop()
            for b in (int(net.line.from_bus[l]), int(net.line.to_bus[l])):
                if (l, b) in sw_at:
                    bounds.add(sw_at[(l, b)])
                    continue
                buses.add(b)
                for l2 in net.line.index[(net.line.from_bus == b) | (net.line.to_bus == b)]:
                    l2 = int(l2)
                    if l2 in lines:
                        continue
                    if (l2, b) in sw_at:
                        bounds.add(sw_at[(l2, b)])
                    else:
                        lines.add(l2)
                        todo.append(l2)
        return lines, bounds, buses

    def step(self, vals: dict, db) -> dict:
        net = scada_net(vals)
        trips = [s for s in net.switch.index if vals.get(f"{net.switch.name[s]}.Trip", 0) >= 0.5]
        fis = frozenset(li for li in net.line.index if vals.get(f"{line_tag(net, li)}.FI", 0) >= 0.5)
        if not fis:
            if self.handled is not None:
                self.handled, self.result = None, {"state": "idle", "note": "fault indicators reset"}
            return self.result
        if not trips or self.handled == fis:
            return self.result
        self.handled = fis
        t0 = time.time()
        steps = []

        self.result = {"state": "running", "steps": steps, "mode": FLISR_MODE}

        def note(text):
            steps.append({"t": round(time.time() - t0, 2), "text": text})
            db.execute("INSERT INTO events(source,text) VALUES('flisr',%s)", (text,))
            db.execute("INSERT INTO ems_results VALUES('flisr', now(), %s) ON CONFLICT(kind) DO UPDATE "
                       "SET ts=excluded.ts, result=excluded.result", (json.dumps(self.result),))
            log("FLISR:", text)

        trip_names = [net.switch.name[s] for s in trips]
        note(f"Protection trip on {', '.join(trip_names)}; fault indicators on "
             f"{', '.join(line_tag(net, li) for li in sorted(fis))}")
        # 1. locate: the FI line farthest from the source (tripped breaker treated as closed)
        g_net = copy.deepcopy(net)
        g_net.switch.loc[trips, "closed"] = True
        g = top.create_nxgraph(g_net, respect_switches=False)
        dist = nx.single_source_shortest_path_length(g, int(net.ext_grid.bus.iloc[0]))
        faulted = max(fis, key=lambda li: max(dist.get(int(net.line.from_bus[li]), 0),
                                              dist.get(int(net.line.to_bus[li]), 0)))
        lines, bounds, inner = self.section(net, faulted)
        note(f"LOCATE: fault in section {{{', '.join(line_tag(net, l) for l in sorted(lines))}}} "
             f"bounded by {', '.join(net.switch.name[s] for s in sorted(bounds))}")
        self.result.update({"faulted_section": [line_tag(net, l) for l in sorted(lines)],
                            "isolated_buses": sorted(inner), "trip": trip_names})
        if FLISR_MODE != "auto":
            note("ADVISORY mode: switching plan proposed, waiting for operator")
            self.result["state"] = "advisory"
            return self.result
        # 2. isolate
        for s in sorted(bounds):
            if net.switch.closed[s] and s not in trips:
                if not self.cmd(net.switch.name[s], "open", note):
                    note(f"ABORT: could not open {net.switch.name[s]}; faulted section NOT isolated, "
                         "no restoration attempted. Operator action required.")
                    self.result.update({"state": "aborted", "seconds": round(time.time() - t0, 1)})
                    return self.result
        note("ISOLATE: faulted section isolated")
        # 3. upstream restoration
        for s in trips:
            if s not in bounds:
                self.cmd(net.switch.name[s], "close", note)
        # 4. downstream restoration via tie switches, chosen by power flow
        for _ in range(3):
            vals2 = self.wait_settle()
            net = scada_net(vals2)
            for l in lines:
                net.line.at[l, "in_service"] = False
            sup_now = supplied(net)
            dead = [int(b) for b in net.bus.index if b not in sup_now and b not in inner]
            if not dead:
                break
            options = []
            for s in open_ties(net):
                if s in bounds:
                    continue
                n2 = copy.deepcopy(net)
                n2.switch.at[s, "closed"] = True
                r = check(n2, set(net.bus.index))
                if r.get("diverged"):
                    continue
                restored = [b for b in dead if b not in r["lost_buses"]]
                if restored:
                    options.append((-len(restored), bool(r["v_violations"] or r["overloads"]), r["max_loading"],
                                    net.switch.name[s], r))
            if not options:
                note(f"No tie switch can restore buses {dead}: crew dispatch needed")
                break
            options.sort()
            for o in options:
                note(f"option {o[3]}: restores {-o[0]} buses, max loading {o[2]} %, min V {o[4]['min_vm']} pu"
                     f"{' (VIOLATION)' if o[1] else ''}")
            best = options[0]
            if best[1]:
                note(f"best option {best[3]} would violate limits: left for the operator")
                break
            self.cmd(best[3], "close", note)
        vals3 = self.wait_settle()
        net3 = scada_net(vals3)
        dead3 = [int(b) for b in net3.bus.index if vals3.get(f"B{b}.V", 1) < 1]
        lost_mw = float(net3.load[net3.load.bus.isin(dead3)].p_mw.sum())
        note(f"RESTORED: done in {time.time() - t0:.1f} s; still de-energised: buses {dead3} "
             f"({lost_mw:.2f} MW, inside the isolated section)")
        self.result.update({"state": "done", "seconds": round(time.time() - t0, 1), "dead_buses": dead3,
                            "unserved_mw": round(lost_mw, 2)})
        return self.result

    def cmd(self, switch: str, action: str, note):
        body = json.dumps({"switch": switch, "action": action, "by": "flisr"}).encode()
        req = urllib.request.Request(CMD_URL, data=body, method="POST", headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=15) as r:
                res = json.load(r)
        except Exception as e:  # noqa: BLE001
            res = {"result": f"failed: {e}"}
        note(f"{action.upper()} {switch}: {res.get('result')} ({res.get('ms', '?')} ms via {res.get('by_pod', '?')})")
        self.wait_settle()
        return res.get("result") == "confirmed"

    @staticmethod
    def wait_settle(seconds=3.0) -> dict:
        time.sleep(seconds)
        return read_scada()


def main():
    exit_on_sigterm()
    log(f"{VERSION} starting, FLISR mode {FLISR_MODE}")
    flisr, n = Flisr(), 0
    while True:
        t0 = time.time()
        try:
            vals = read_scada()
            if len(vals) < 50:
                log(f"waiting for SCADA data ({len(vals)} fresh points)")
                time.sleep(CYCLE)
                continue
            with connect() as db:
                fl = flisr.step(vals, db)
                db.execute("INSERT INTO ems_results VALUES('flisr', now(), %s) ON CONFLICT(kind) DO UPDATE "
                           "SET ts=excluded.ts, result=excluded.result", (json.dumps(fl),))
                se = state_estimation(read_scada() if fl.get("state") == "done" else vals)
                db.execute("INSERT INTO ems_results VALUES('se', now(), %s) ON CONFLICT(kind) DO UPDATE "
                           "SET ts=excluded.ts, result=excluded.result", (json.dumps(se),))
                if n % N1_EVERY == 0:
                    ca = contingency_analysis(vals)
                    db.execute("INSERT INTO ems_results VALUES('n1', now(), %s) ON CONFLICT(kind) DO UPDATE "
                               "SET ts=excluded.ts, result=excluded.result", (json.dumps(ca),))
            n += 1
        except Exception:  # noqa: BLE001
            log(traceback.format_exc())
        time.sleep(max(0.5, CYCLE - (time.time() - t0)))


if __name__ == "__main__":
    main()

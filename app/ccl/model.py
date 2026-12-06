"""Grid model shared by the simulator (field zone) and the control-centre apps.

Base: the CIGRE medium-voltage benchmark network that ships with pandapower
(110 kV grid infeed, two 110/20 kV transformers, two 20 kV feeders, three open tie switches).
We add feeder-head circuit breakers and a few remote-controlled sectionalising switches,
because FLISR needs devices it can operate.

The point list (which IEC 104 address carries which value) is derived from the model
deterministically, the same way a real project generates the SCADA database from
engineering data: both sides of the 104 link use the same list.
"""
from __future__ import annotations

import functools
import warnings

warnings.filterwarnings("ignore")

import pandapower as pp  # noqa: E402
import pandapower.networks as pn  # noqa: E402

# Extra switches: (bus, line index, type, name). Line indices are pandapower's.
EXTRA_SWITCHES = [
    (1, 0, "CB", "CB-F1"),      # feeder 1 head breaker (at the 20 kV busbar, on Line 1-2)
    (12, 10, "CB", "CB-F2"),    # feeder 2 head breaker (on Line 12-13)
    (3, 1, "LBS", "RMU3-A"),    # ring main unit at bus 3, towards bus 2
    (3, 2, "LBS", "RMU3-B"),    # ring main unit at bus 3, towards bus 4
    (3, 9, "LBS", "RMU3-C"),    # ring main unit at bus 3, towards bus 8
    (8, 9, "LBS", "RMU8-A"),    # ring main unit at bus 8, towards bus 3
    (8, 5, "LBS", "RMU8-B"),    # ring main unit at bus 8, towards bus 7
    (13, 11, "LBS", "RMU13"),   # ring main unit at bus 13, towards bus 14
]

# Which RTU (IEC 104 common address) hosts which part of the grid.
RTUS = {
    1: {"name": "rtu-sub-hv", "port": 2404, "title": "110/20 kV substation"},
    2: {"name": "rtu-feeder1", "port": 2405, "title": "Feeder 1 ring main units"},
    3: {"name": "rtu-feeder2", "port": 2406, "title": "Feeder 2 ring main units"},
}
SUB_BUSES = {0, 1, 12}
FEEDER2_BUSES = {13, 14}

LOAD_SCALE_BASE = 0.62   # CIGRE loads are peak values; scale to a normal day


@functools.lru_cache(maxsize=1)
def _base_net():
    net = pn.create_cigre_network_mv(with_der=False)
    for bus, line, typ, name in EXTRA_SWITCHES:
        pp.create_switch(net, bus=bus, element=line, et="l", type=typ, closed=True, name=name)
    names = []
    for i, s in net.switch.iterrows():
        if s["name"]:
            names.append(s["name"])
        elif s.et == "t":
            names.append(f"CB-T{int(s.element) + 1}")
        else:
            names.append(f"LBS{int(s.bus)}-{int(s.element)}")
    net.switch["name"] = names
    net.load["p_base"] = net.load.p_mw
    net.load["q_base"] = net.load.q_mvar
    return net


def build_net():
    """A fresh copy of the lab grid model."""
    import copy
    return copy.deepcopy(_base_net())


def bus_rtu(bus: int) -> int:
    if bus in SUB_BUSES:
        return 1
    if bus in FEEDER2_BUSES:
        return 3
    return 2


def line_rtu(net, li: int) -> int:
    return bus_rtu(int(net.line.from_bus[li]))


def switch_rtu(net, si: int) -> int:
    return bus_rtu(int(net.switch.bus[si]))


@functools.lru_cache(maxsize=1)
def point_list() -> list[dict]:
    """[{ca, ioa, type: 'float'|'dp'|'sp', kind, idx, name, unit}] - the SCADA database."""
    net = _base_net()
    pts = []
    for b in net.bus.index:
        pts.append(dict(ca=bus_rtu(b), ioa=100 + b, type="float", kind="bus_kv", idx=int(b),
                        name=f"B{b}.V", unit="kV", nominal=float(net.bus.vn_kv[b])))
    for li, ln in net.line.iterrows():
        ca, tag = line_rtu(net, li), f"L{int(ln.from_bus)}-{int(ln.to_bus)}"
        pts += [dict(ca=ca, ioa=200 + li, type="float", kind="line_p", idx=int(li), name=f"{tag}.P", unit="MW"),
                dict(ca=ca, ioa=300 + li, type="float", kind="line_q", idx=int(li), name=f"{tag}.Q", unit="Mvar"),
                dict(ca=ca, ioa=400 + li, type="float", kind="line_i", idx=int(li), name=f"{tag}.I", unit="A"),
                dict(ca=ca, ioa=500 + li, type="float", kind="line_load", idx=int(li), name=f"{tag}.Load", unit="%"),
                dict(ca=ca, ioa=1100 + li, type="sp", kind="fault_ind", idx=int(li), name=f"{tag}.FI", unit="")]
    for ti, t in net.trafo.iterrows():
        pts += [dict(ca=1, ioa=600 + ti, type="float", kind="trafo_p", idx=int(ti), name=f"T{ti + 1}.P", unit="MW"),
                dict(ca=1, ioa=700 + ti, type="float", kind="trafo_load", idx=int(ti), name=f"T{ti + 1}.Load", unit="%")]
    pts += [dict(ca=1, ioa=800, type="float", kind="grid_p", idx=0, name="GRID.P", unit="MW"),
            dict(ca=1, ioa=801, type="float", kind="grid_q", idx=0, name="GRID.Q", unit="Mvar"),
            dict(ca=1, ioa=802, type="float", kind="freq", idx=0, name="GRID.f", unit="Hz")]
    for si, s in net.switch.iterrows():
        pts.append(dict(ca=switch_rtu(net, si), ioa=1000 + si, type="dp", kind="switch", idx=int(si),
                        name=f"{s['name']}.Pos", unit=""))
        if s.type == "CB":
            pts.append(dict(ca=switch_rtu(net, si), ioa=1200 + si, type="sp", kind="trip", idx=int(si),
                            name=f"{s['name']}.Trip", unit=""))
    return pts


def points_by_addr() -> dict[tuple[int, int], dict]:
    return {(p["ca"], p["ioa"]): p for p in point_list()}


def switch_addr(si: int) -> tuple[int, int]:
    return switch_rtu(_base_net(), si), 1000 + si


def topology_json() -> dict:
    """Static one-line layout for the HMI: buses with x/y, lines, switches, transformers."""
    import json
    net = _base_net()
    buses = []
    for b in net.bus.index:
        x, y = json.loads(net.bus.geo[b])["coordinates"]
        buses.append(dict(idx=int(b), name=net.bus.name[b], kv=float(net.bus.vn_kv[b]), x=x, y=y))
    lines = [dict(idx=int(i), f=int(r.from_bus), t=int(r.to_bus), name=f"L{int(r.from_bus)}-{int(r.to_bus)}",
                  km=float(r.length_km)) for i, r in net.line.iterrows()]
    switches = [dict(idx=int(i), bus=int(r.bus), et=r.et, el=int(r.element), type=r.type, name=r["name"])
                for i, r in net.switch.iterrows()]
    trafos = [dict(idx=int(i), hv=int(r.hv_bus), lv=int(r.lv_bus), name=f"T{i + 1}") for i, r in net.trafo.iterrows()]
    loads = net.load.groupby("bus").p_base.sum().round(2).to_dict()
    return dict(buses=buses, lines=lines, switches=switches, trafos=trafos,
                loads={int(k): v for k, v in loads.items()}, rtus=RTUS)

#!/usr/bin/env python3
"""Write the DER-placement teaching feeder in this directory.

Original synthetic teaching case, not derived from or calibrated to any utility
network. A 10 kV / 400 V Dyn substation feeds a five-section LV trunk with four
laterals, so that the placement strategies of `add_generators` and `add_ibrs`
choose visibly different buses. Run from anywhere:

    python3 test/data/placement_feeder/generate.py
"""
import json
import math
from pathlib import Path

HERE = Path(__file__).resolve().parent
A = [0.0, -2 * math.pi / 3, 2 * math.pi / 3]
ABCN = ["a", "b", "c", "n"]


def linecode(r=3.0e-4, x=1.0e-4, i_max=250.0):
    lc = {}
    for i in range(1, 5):
        for j in range(1, 5):  # full row-first storage, as the spec defines
            lc[f"R_series_{i}_{j}"] = r if i == j else r / 6
            lc[f"X_series_{i}_{j}"] = x * 3 if i == j else x
    lc["i_max"] = [i_max] * 4
    return lc


def line(f, t, length):
    return {"bus_from": f, "bus_to": t, "terminal_map_from": ABCN,
            "terminal_map_to": ABCN, "linecode": "cable", "length": length}


def load(bus, phases, p, pf=0.95):
    """One load at `bus`: single-phase to neutral, or WYE when given three phases."""
    p = p if isinstance(p, list) else [p]
    q = [round(x * math.tan(math.acos(pf)), 1) for x in p]
    cfg = "WYE" if len(p) == 3 else "SINGLE_PHASE"
    return {"bus": bus, "terminal_map": list(phases) + ["n"], "configuration": cfg,
            "p_nom": p, "q_nom": q, "v_nom": [230.0] * len(p)}


# Trunk lv0-t1-...-t5 is the one longest source-to-leaf path: every lateral
# ends at least one bus closer to the source than t5. Laterals hang off
# t1 (a1-a2), t2 (b1 and c1-c2) and t3 (d1). Buses t4 and c1 carry no load,
# so no strategy can place there.
LINES = {
    "trunk1": ("lv0", "t1", 90.0), "trunk2": ("t1", "t2", 90.0),
    "trunk3": ("t2", "t3", 90.0), "trunk4": ("t3", "t4", 90.0),
    "trunk5": ("t4", "t5", 90.0),
    "lat_a1": ("t1", "a1", 60.0), "lat_a2": ("a1", "a2", 60.0),
    "lat_b1": ("t2", "b1", 70.0),
    "lat_c1": ("t2", "c1", 50.0), "lat_c2": ("c1", "c2", 50.0),
    "lat_d1": ("t3", "d1", 80.0),
}

LOADS = {
    "shop_t1": load("t1", "abc", [6000.0, 6000.0, 6000.0]),
    "h_t2": load("t2", "a", 4000.0),
    "h_t3": load("t3", "b", 3000.0),
    "h_t5": load("t5", "c", 5000.0),
    "h_a1": load("a1", "b", 2500.0),
    "h_a2": load("a2", "c", 3500.0),
    "h_b1": load("b1", "a", 2000.0),
    "h_c2": load("c2", "a", 4500.0),
    "h_d1": load("d1", "b", 3000.0),
}

S_RATING = 250_000.0
ZF = 10_000.0 ** 2 / S_RATING
ZT = 400.0 ** 2 / S_RATING

buses = {"mv": {"terminal_names": ["a", "b", "c"]},
         "lv0": {"terminal_names": ABCN, "perfectly_grounded_terminals": ["n"]}}
for f, t, _ in LINES.values():
    for b in (f, t):
        buses.setdefault(b, {"terminal_names": ABCN})

case = {
    "name": "placement_feeder",
    "meta": {"license": "CC-BY-4.0",
             "description": "Original synthetic teaching fixture, not calibrated to a "
                            "utility population. 10 kV / 400 V Dyn substation and a "
                            "four-wire LV trunk with four laterals, for comparing DER "
                            "placement strategies."},
    "terminal_conventions": {"phase": ["a", "b", "c"], "neutral": ["n"], "earth": []},
    "bus": buses,
    "voltage_source": {"grid": {"bus": "mv", "terminal_map": ["a", "b", "c"],
                                "v_magnitude": [10_000.0 / math.sqrt(3)] * 3,
                                "v_angle": A}},
    "linecode": {"cable": linecode()},
    "line": {k: line(*v) for k, v in LINES.items()},
    "transformer": {"delta_wye": {"sub": {
        "bus_from": "mv", "bus_to": "lv0", "terminal_map_from": ["a", "b", "c"],
        "terminal_map_to": ABCN, "v_nom_from": 10_000.0, "v_nom_to": 400.0,
        "s_rating": S_RATING,
        # 1 % resistance and 4 % reactance, split equally between the windings
        "r_series_from": round(0.005 * ZF, 6), "x_series_from": round(0.02 * ZF, 6),
        "r_series_to": round(0.005 * ZT, 8), "x_series_to": round(0.02 * ZT, 8)}}},
    "load": LOADS,
}

(HERE / "feeder.json").write_text(json.dumps(case, indent=1) + "\n")

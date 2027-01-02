#!/usr/bin/env python3
"""Generate the reference-transformer-unit charts from data/transformer_types.toml.

Writes ``docs/src/assets/transformer_units/*.svg``, used by
``docs/src/transformer_unit_reference.md``. Every point is read from the data
file, so a chart cannot disagree with the units:

* ``impedance.svg``: short-circuit impedance of each three-phase unit against
  rating, with the IEC 60076-5 Table 1 minimum (the step is drawn from
  ``IEC_MIN`` below, transcribed from the standard and checked in
  ``test/transformer_types_tests.jl``);
* ``x_over_r.svg``: X/R of each three-phase unit with a load loss, derived as
  on the reference page;
* ``losses.svg``: no-load and load losses of the EU Tier 1 and Tier 2 series
  and the ENWL units;
* ``supply_systems.svg``: the three low-voltage supply systems and the
  transformer subtype each needs (``docs/src/transformer_types_explained.md``);
* ``half_winding.svg``: the full-winding and half-winding short-circuit tests
  of a split-phase unit and the leakage star of the model (same page);
* ``workflow.svg``: match, check and snap (``docs/src/howto_transformer_units.md``);
* ``nameplate_fields.svg``: where a unit's nameplate values land in a
  transformer record (same page);
* ``check_bands.svg``: the zones of the impedance check of ``analyze``
  (``docs/src/findings.md``).

Only the Python standard library is needed:

    python3 scripts/diagrams/generate_transformer_unit_diagrams.py          # write
    python3 scripts/diagrams/generate_transformer_unit_diagrams.py --check  # verify
"""

from __future__ import annotations

import math
import sys
import tomllib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from figstyle import CPAR, INK, MUTE, OPT, PAR, REPO, STR, VAR, Svg, run_generator  # noqa: E402

OUT = REPO / "docs" / "src" / "assets" / "transformer_units"
DATA = tomllib.loads((REPO / "data" / "transformer_types.toml").read_text())

# IEC 60076-5:2006 Table 1, recognized minimum impedance: (upper kVA, percent).
IEC_MIN = [(630, 4.0), (1250, 5.0), (2500, 6.0)]

STYLE = {  # series -> (color, marker)
    "AU-QLD": (PAR, "circle"),
    "AU-WA-HP": (CPAR, "open_diamond"),
    "UK-ENWL": (STR, "square"),
    "EU-548-T1": (VAR, "triangle"),
    "EU-548-T2": (INK, "triangle_down"),
}

W, H = 680, 400
X0, X1, Y0, Y1 = 78, 520, 30, 340      # plot box
LEGEND_X = 538


def three_phase(series):
    return sorted((u for u in DATA["unit"] if u["series"] == series and u["phases"] == 3),
                  key=lambda u: u["s_rating_kVA"])


class LogX:
    def __init__(self, lo, hi):
        self.lo, self.hi = math.log10(lo), math.log10(hi)

    def __call__(self, v):
        return X0 + (math.log10(v) - self.lo) / (self.hi - self.lo) * (X1 - X0)


class LinY:
    def __init__(self, lo, hi):
        self.lo, self.hi = lo, hi

    def __call__(self, v):
        return Y1 - (v - self.lo) / (self.hi - self.lo) * (Y1 - Y0)


class LogY(LinY):
    def __init__(self, lo, hi):
        super().__init__(math.log10(lo), math.log10(hi))

    def __call__(self, v):
        return super().__call__(math.log10(v))


def marker(g: Svg, x, y, kind, color, r=4.2):
    if kind == "circle":
        g.circle(x, y, r, fill=color)
    elif kind == "square":
        g.rect(x - r, y - r, 2 * r, 2 * r, fill=color, stroke="none")
    elif kind == "diamond":
        g.path(f"M{x:g},{y - r * 1.3:g} L{x + r * 1.3:g},{y:g} L{x:g},{y + r * 1.3:g} "
               f"L{x - r * 1.3:g},{y:g} Z", color="none", width=0, fill=color)
    elif kind == "open_diamond":     # hollow, so a coincident marker shows inside
        q = r * 1.8
        g.path(f"M{x:g},{y - q:g} L{x + q:g},{y:g} L{x:g},{y + q:g} L{x - q:g},{y:g} Z",
               color=color, width=1.5)
    elif kind == "triangle":
        g.path(f"M{x:g},{y - r * 1.3:g} L{x + r * 1.2:g},{y + r:g} L{x - r * 1.2:g},{y + r:g} Z",
               color="none", width=0, fill=color)
    elif kind == "triangle_down":
        g.path(f"M{x:g},{y + r * 1.3:g} L{x + r * 1.2:g},{y - r:g} L{x - r * 1.2:g},{y - r:g} Z",
               color="none", width=0, fill=color)
    elif kind == "open":
        g.circle(x, y, r, fill="#ffffff", stroke=color, width=1.6)


def axes(g: Svg, xs: LogX, ys, xticks, yticks, xlabel, ylabel, ylog=False):
    g.rect(X0, Y0, X1 - X0, Y1 - Y0, stroke=MUTE, width=1)
    for t in xticks:
        x = xs(t)
        g.line(x, Y0, x, Y1, color="#eaeef2", width=1)
        g.line(x, Y1, x, Y1 + 5, color=MUTE, width=1)
        g.text(x, Y1 + 19, f"{t:g}", size=11, anchor="middle")
    for t in yticks:
        y = ys(t)
        g.line(X0, y, X1, y, color="#eaeef2", width=1)
        g.line(X0 - 5, y, X0, y, color=MUTE, width=1)
        g.text(X0 - 9, y + 4, f"{t:g}", size=11, anchor="end")
    g.text((X0 + X1) / 2, Y1 + 42, xlabel, size=12, anchor="middle")
    g.add(f'<g transform="translate(22,{(Y0 + Y1) / 2:g}) rotate(-90)">')
    g.text(0, 0, ylabel, size=12, anchor="middle")
    g.add("</g>")


def legend(g: Svg, entries, y=Y0 + 6):
    for label, color, kind in entries:
        if kind == "dash":
            g.line(LEGEND_X, y, LEGEND_X + 22, y, color=color, width=1.6, dash="6 4")
        elif kind == "line":
            g.line(LEGEND_X, y, LEGEND_X + 22, y, color=color, width=1.6)
            marker(g, LEGEND_X + 11, y, "circle", color, r=3)
        elif kind == "line_dash":
            g.line(LEGEND_X, y, LEGEND_X + 22, y, color=color, width=1.6, dash="3 3")
            marker(g, LEGEND_X + 11, y, "circle", color, r=3)
        elif kind == "line_open_solid":
            g.line(LEGEND_X, y, LEGEND_X + 22, y, color=color, width=1.6)
            marker(g, LEGEND_X + 11, y, "open", color, r=3)
        else:
            marker(g, LEGEND_X + 11, y, kind, color)
        g.text(LEGEND_X + 30, y + 4, label, size=11, color=INK)
        y += 22


def series_points(g, xs, ys, series, value):
    color, kind = STYLE[series]
    for u in three_phase(series):
        v = value(u)
        if v is not None:
            marker(g, xs(u["s_rating_kVA"]), ys(v), kind, color)


def xr(u):
    if "pk_W" not in u:
        return None
    r = u["pk_W"] / (1000 * u["s_rating_kVA"])
    z = u["uk_percent"] / 100
    return math.sqrt(z * z - r * r) / r


XTICKS = [25, 50, 100, 250, 500, 1000, 2500]


def fig_impedance() -> Svg:
    g = Svg(W, H, "Impedance of the reference units against rating",
            "Short-circuit impedance in percent of each three-phase reference unit against "
            "its rating on a logarithmic axis, by series, with the IEC 60076-5 minimum as "
            "a dashed step.")
    xs, ys = LogX(20, 3000), LinY(2.5, 7.0)
    axes(g, xs, ys, XTICKS, [3, 4, 5, 6, 7], "Rating (kVA)", "Impedance $u_k$ (%)")
    pts, lo = [], 20
    for hi, z in IEC_MIN:
        pts += [(xs(max(lo, 25)), ys(z)), (xs(hi), ys(z))]
        lo = hi
    g.wire(*pts, color=OPT, width=1.6, dash="6 4")
    for i in range(len(IEC_MIN) - 1):
        hi, z = IEC_MIN[i]
        g.line(xs(hi), ys(z), xs(hi), ys(IEC_MIN[i + 1][1]), color=OPT, width=1.6, dash="6 4")
    for s in ("EU-548-T1", "UK-ENWL", "AU-WA-HP", "AU-QLD"):
        series_points(g, xs, ys, s, lambda u: u["uk_percent"])
    legend(g, [("IEC 60076-5 min.", OPT, "dash")] +
           [(s, STYLE[s][0], STYLE[s][1]) for s in ("AU-QLD", "AU-WA-HP", "UK-ENWL")] +
           [("EU (both tiers)", STYLE["EU-548-T1"][0], STYLE["EU-548-T1"][1])])
    return g


def fig_x_over_r() -> Svg:
    g = Svg(W, H, "X/R of the reference units against rating",
            "Ratio of leakage reactance to winding resistance of each three-phase "
            "reference unit with a load loss, against its rating on a logarithmic axis, "
            "by series.")
    xs, ys = LogX(20, 3000), LinY(0, 10)
    axes(g, xs, ys, XTICKS, [0, 2, 4, 6, 8, 10], "Rating (kVA)", "$X/R$")
    for s in ("EU-548-T1", "EU-548-T2", "UK-ENWL", "AU-WA-HP", "AU-QLD"):
        series_points(g, xs, ys, s, xr)
    legend(g, [(s, STYLE[s][0], STYLE[s][1]) for s in STYLE])
    return g


def fig_losses() -> Svg:
    g = Svg(W, H, "Losses of the EU classes and the ENWL units against rating",
            "No-load loss and load loss in watts against rating, both on logarithmic "
            "axes: EU 548/2014 Tier 1 and Tier 2 as lines, the ENWL units as squares.")
    xs, ys = LogX(20, 3000), LogY(40, 30000)
    axes(g, xs, ys, XTICKS, [50, 100, 300, 1000, 3000, 10000, 30000],
         "Rating (kVA)", "Loss (W)")
    for s, dash in (("EU-548-T1", None), ("EU-548-T2", "3 3")):
        color = STYLE[s][0]
        us = three_phase(s)
        for field, open_ in (("pk_W", False), ("p0_W", True)):
            pts = [(xs(u["s_rating_kVA"]), ys(u[field])) for u in us]
            g.wire(*pts, color=color, width=1.6, dash=dash)
            for x, y in pts:
                marker(g, x, y, "open" if open_ else "circle", color, r=3)
    color, kind = STYLE["UK-ENWL"]
    for u in three_phase("UK-ENWL"):
        for field in ("pk_W", "p0_W"):
            marker(g, xs(u["s_rating_kVA"]), ys(u[field]), kind, color, r=3.4)
    g.text(xs(1000), ys(16000), "load loss", size=11, anchor="end")
    g.text(xs(1100), ys(420), "no-load loss", size=11, anchor="start")
    legend(g, [("Tier 1, load", STYLE["EU-548-T1"][0], "line"),
               ("Tier 1, no-load", STYLE["EU-548-T1"][0], "line_open_solid"),
               ("Tier 2", STYLE["EU-548-T2"][0], "line_dash"),
               ("UK-ENWL", color, kind)])
    return g


# ── Schematics ────────────────────────────────────────────────────────────────
GREEN = "#1a7f37"


def _pair(g: Svg, xc, yt, yb, lv_split=False):
    """A core with a primary coil and a secondary coil (split in two halves)."""
    g.core(xc, yt - 4, yb + 4, gap=7)
    g.coil_v(xc - 24, yt, yb, face=+1, bumps=4)
    if lv_split:
        ym = (yt + yb) / 2
        g.coil_v(xc + 24, yt, ym - 6, face=-1, bumps=2)
        g.coil_v(xc + 24, ym + 6, yb, face=-1, bumps=2)
        g.line(xc + 24, ym - 6, xc + 24, ym + 6)
    else:
        g.coil_v(xc + 24, yt, yb, face=-1, bumps=4)


def fig_supply_systems() -> Svg:
    g = Svg(960, 350, "Three low-voltage supply systems",
            "Three panels. Left: a delta-wye unit whose primary is connected in delta to "
            "three medium-voltage phases and whose secondary star feeds three phases and an "
            "earthed neutral at 230 V phase to neutral and 400 V phase to phase. Middle: a "
            "single-phase unit whose secondary is center-tapped; the earthed center tap is "
            "the neutral, each leg is 120 V to it and the two legs are 240 V apart. Right: a "
            "single-wire earth return line taken from two phases by an isolating unit; a "
            "distribution unit along the line returns its primary current through earth.")
    yc1, yc2 = 318, 338          # captions
    # Panel 1: three-phase four-wire
    ox = 20
    g.text(ox + 150, 30, "three-phase four-wire", anchor="middle", weight="bold", color=INK)
    top, left, bot = (ox + 110, 95), (ox + 60, 150), (ox + 110, 205)
    g.wire(top, left, bot, top)
    g.line(ox + 10, 95, top[0], 95)
    g.line(ox + 10, 150, left[0], 150)
    g.line(ox + 10, 205, bot[0], 205)
    for v in (top, left, bot):
        g.node(*v)
    g.text(ox + 10, 80, "MV phases", size=11, anchor="start")
    g.core(ox + 145, 85, 215, gap=7)
    cx, cy = ox + 185, 150
    for y, name in ((95, "a"), (150, "b"), (205, "c")):
        g.wire((cx, cy), (cx + 30, y), (cx + 100, y))
        g.math(cx + 104, y + 5, name, color=MUTE, size=13, check=False)
    g.node(cx, cy)
    g.wire((cx, cy), (cx, 250), (cx + 100, 250))
    g.math(cx + 104, 255, "n", color=MUTE, size=13, check=False)
    g.node(cx, 250)
    g.line(cx, 250, cx, 268)
    g.ground(cx, 268)
    g.text(ox + 150, yc1, "230 V to neutral, 400 V phase to phase", anchor="middle", size=12)
    g.text(ox + 150, yc2, "delta_wye", anchor="middle", size=12, font="mono", color=INK)
    # Panel 2: split-phase
    ox = 340
    g.text(ox + 150, 30, "split-phase", anchor="middle", weight="bold", color=INK)
    xc, yt, yb = ox + 120, 80, 220
    _pair(g, xc, yt, yb, lv_split=True)
    g.line(ox + 20, yt, xc - 24, yt)
    g.line(ox + 20, yb, xc - 24, yb)
    g.text(ox + 20, yt - 10, "MV phase", size=11, anchor="start")
    g.text(ox + 20, yb + 20, "neutral", size=11, anchor="start")
    xr = ox + 270
    ym = (yt + yb) / 2
    g.line(xc + 24, yt, xr, yt)
    g.line(xc + 24, yb, xr, yb)
    g.line(xc + 24, ym, xr, ym)
    g.node(xc + 24, ym)
    xg = xr - 20
    g.node(xg, ym)
    g.line(xg, ym, xg, ym + 30)
    g.ground(xg, ym + 30)
    g.text(xr + 4, yt + 4, "leg 1", size=11)
    g.math(xr + 4, ym + 5, "n", color=MUTE, size=13, check=False)
    g.text(xr + 4, yb + 4, "leg 2", size=11)
    g.text(xc + 44, (yt + ym) / 2 + 4, "120 V", size=11, color=PAR)
    g.text(xc + 44, (ym + yb) / 2 + 4, "120 V", size=11, color=PAR)
    g.text(ox + 150, yc1, "120 V to the center tap, 240 V across", anchor="middle", size=12)
    g.text(ox + 150, yc2, "center_tap", anchor="middle", size=12, font="mono", color=INK)
    # Panel 3: SWER
    ox = 660
    g.text(ox + 150, 30, "single-wire earth return", anchor="middle", weight="bold", color=INK)
    xc, yt, yb = ox + 70, 80, 180
    _pair(g, xc, yt, yb)
    g.line(ox + 10, yt, xc - 24, yt)
    g.line(ox + 10, yb, xc - 24, yb)
    g.text(ox + 10, yt - 10, "phase 1", size=11, anchor="start")
    g.text(ox + 10, yb + 20, "phase 2", size=11, anchor="start")
    g.line(xc + 24, yt, ox + 290, yt)
    g.line(xc + 24, yb, xc + 24, 230)
    g.ground(xc + 24, 230)
    g.text(ox + 180, yt - 10, "SWER line", size=11, anchor="middle")
    xd = ox + 250
    g.line(xd, yt, xd, 130)
    g.coil_v(xd, 130, 190, face=-1, bumps=3)
    g.line(xd, 190, xd, 230)
    g.ground(xd, 230)
    g.node(xd, yt)
    g.text(xc + 24, 258, "isolating unit", anchor="middle", size=11)
    g.text(xd, 258, "customer unit", anchor="middle", size=11)
    g.path(f"M {xd - 14} 276 L {xc + 44} 276", color=GREEN, width=1.4, dash="5 3")
    g.arrow(xc + 40, 276, 180, color=GREEN, size=5)
    g.text((xd + xc) / 2 + 12, 296, "return through earth", anchor="middle", size=11, color=GREEN)
    g.text(ox + 150, yc1, "isolating unit: primary phase to phase", anchor="middle", size=12)
    g.text(ox + 150, yc2, "single_phase", anchor="middle", size=12, font="mono", color=INK)
    return g


def _ct_test(g: Svg, ox, title, legs):
    """One short-circuit test of a split-phase unit. ``legs`` is "full" (outer
    terminals shorted) or "half" (leg 1 shorted to the center tap)."""
    g.text(ox + 140, 30, title, anchor="middle", weight="bold", color=INK)
    xc, yt, yb = ox + 130, 80, 220
    ym = (yt + yb) / 2
    _pair(g, xc, yt, yb, lv_split=True)
    xs = ox + 40
    g.line(xs, yt, xc - 24, yt)
    g.line(xs, yb, xc - 24, yb)
    g.circle(xs, ym, 14, fill="#ffffff", stroke=INK)
    g.text(xs, ym + 5, "~", anchor="middle", size=14, color=INK)
    g.line(xs, yt, xs, ym - 14)
    g.line(xs, ym + 14, xs, yb)
    xr = ox + 230
    g.line(xc + 24, yt, xr, yt)
    g.line(xc + 24, yb, xr, yb)
    g.line(xc + 24, ym, xr - 40, ym)
    g.node(xc + 24, ym)
    if legs == "full":
        g.line(xr, yt, xr, yb, width=2.4, color=PAR)
        g.circle(xr - 40, ym, 3.4, fill="#ffffff", stroke=INK)
        g.text(ox + 140, 262, "outer terminals shorted,", anchor="middle", size=12)
        g.text(ox + 140, 280, "center tap open", anchor="middle", size=12)
    else:
        g.line(xr, yt, xr, ym, width=2.4, color=PAR)
        g.line(xr - 40, ym, xr, ym, width=2.4, color=PAR)
        g.circle(xr, yb, 3.4, fill="#ffffff", stroke=INK)
        g.text(ox + 140, 262, "leg 1 shorted to the center tap,", anchor="middle", size=12)
        g.text(ox + 140, 280, "leg 2 open", anchor="middle", size=12)


def fig_half_winding() -> Svg:
    g = Svg(960, 330, "Short-circuit tests of a split-phase unit",
            "Left: the full-winding test, with the outer secondary terminals shorted and "
            "the center tap open, measures z_H + z_L/2. Middle: the half-winding test, with "
            "leg 1 shorted to the center tap and leg 2 open, measures z_H + z_L. Right: the "
            "leakage star of the model, a primary arm z_H and an arm z_L on each leg, each "
            "on the base of its own winding voltage.")
    _ct_test(g, 0, "full-winding test", "full")
    _ct_test(g, 310, "half-winding test", "half")
    g.math(140, 312, "$z_H + z_L/2$", color=CPAR, anchor="middle", check=False)
    g.math(450, 312, "$z_H + z_L$", color=CPAR, anchor="middle", check=False)
    # Star
    ox = 640
    g.text(ox + 150, 30, "leakage star of the model", anchor="middle", weight="bold", color=INK)
    hub = (ox + 170, 150)
    g.terminal(ox + 20, 150, "H", side="left")
    g.zbox_h(ox + 20, hub[0], 150, "z_{H}")
    g.node(*hub)
    g.wire(hub, (hub[0] + 30, 90), (ox + 210, 90))
    g.zbox_h(ox + 210, ox + 290, 90, "z_{L}")
    g.wire(hub, (hub[0] + 30, 210), (ox + 210, 210))
    g.zbox_h(ox + 210, ox + 290, 210, "z_{L}", label_above=False)
    g.terminal(ox + 290, 90, "1", side="right")
    g.terminal(ox + 290, 210, "2", side="right")
    g.text(ox + 150, 262, "full: H to 1 and 2 in series", anchor="middle", size=12)
    g.text(ox + 150, 280, "half: H to 1, 2 open", anchor="middle", size=12)
    return g


def fig_workflow() -> Svg:
    g = Svg(900, 200, "Matching, checking and snapping transformers",
            "Four boxes left to right: declare a region; match each transformer to the "
            "reference units of that region; check the case with analyze, which reports "
            "atypical impedance, X/R or losses; and, if wanted, snap matching transformers "
            "with augment_case, which records every value in the manifest and in "
            "meta.provenance.transformer_snap.")
    boxes = [
        ("declare a region", "region =", "configuration"),
        ("match", "match_transformer_unit", "one unit, or why not"),
        ("check", "analyze", "atypical Z, X/R, losses"),
        ("snap (optional)", "augment_case", "manifest, meta.provenance"),
    ]
    w, h, gap, y = 190, 96, 32, 50
    for k, (title, code, note) in enumerate(boxes):
        x = 20 + k * (w + gap)
        g.rect(x, y, w, h, fill="#ffffff", rx=6, dash="6 4" if k == 3 else None)
        g.text(x + w / 2, y + 26, title, anchor="middle", weight="bold", color=INK, size=13)
        g.text(x + w / 2, y + 52, code, anchor="middle", font="mono", color=INK, size=12)
        g.text(x + w / 2, y + 76, note, anchor="middle", size=11)
        if k < 3:
            g.line(x + w, y + h / 2, x + w + gap - 9, y + h / 2)
            g.arrow(x + w + gap - 8, y + h / 2, 0, color=INK, size=5)
    g.text(450, 180, "match and check change nothing; the snap writes only what its options allow",
           anchor="middle", size=12)
    return g


def fig_nameplate_fields() -> Svg:
    g = Svg(900, 350, "Where the nameplate values of a reference unit go",
            "Per-phase equivalent circuit of a two-winding transformer record: a series "
            "impedance on the from winding (r_series_from, x_series_from), an ideal "
            "transformer, a series impedance on the to winding (r_series_to, x_series_to) "
            "and a shunt branch across the to winding (g_no_load, b_no_load). The load loss "
            "Pk gives the resistance r = Pk/S and the impedance uk the reactance "
            "x = sqrt(uk^2 - r^2), each split equally between the two windings in per unit. "
            "The no-load loss P0 gives the conductance g = P0/V^2 and the no-load current I0 "
            "the susceptance b = -sqrt(I0^2 - (P0/S)^2) S/V^2.")
    yt, yb, xc = 110, 220, 380
    g.terminal(60, yt, "from", side="left")
    g.terminal(60, yb, "", side="left")
    g.zbox_h(60, xc - 24, yt, "", w=70)
    g.line(60, yb, xc - 24, yb)
    _pair(g, xc, yt, yb)
    g.zbox_h(xc + 24, 660, yt, "", w=70)
    g.line(xc + 24, yb, 780, yb)
    g.node(660, yt)
    g.node(660, yb)
    g.zbox_v(660, yt, yb, "", h=46)
    g.line(660, yt, 780, yt)
    g.terminal(780, yt, "to", side="right")
    g.terminal(780, yb, "", side="right")
    g.text(208, 62, "r_series_from", anchor="middle", font="mono", color=INK, size=12)
    g.text(208, 80, "x_series_from", anchor="middle", font="mono", color=INK, size=12)
    g.text(532, 62, "r_series_to", anchor="middle", font="mono", color=INK, size=12)
    g.text(532, 80, "x_series_to", anchor="middle", font="mono", color=INK, size=12)
    g.text(676, 160, "g_no_load", font="mono", color=INK, size=12)
    g.text(676, 178, "b_no_load", font="mono", color=INK, size=12)
    g.text(xc, 262, "load loss and impedance, half on each winding in per unit",
           anchor="middle", size=12)
    g.math(xc, 292, r"$r = P_k / S_r, \quad x = \sqrt{u_k^2 - r^2}$", color=CPAR,
           anchor="middle", check=False)
    g.text(700, 262, "no-load loss and no-load current", anchor="middle", size=12)
    g.math(700, 292, r"$g = P_0 / V^2$", color=CPAR, anchor="middle", check=False)
    g.math(700, 326, r"$b = -\sqrt{I_0^2 - (P_0/S_r)^2}\; S_r / V^2$", color=CPAR,
           anchor="middle", check=False)
    return g


def fig_check_bands() -> Svg:
    g = Svg(900, 210, "How the reference check grades an impedance",
            "A horizontal impedance axis with five zones. In the middle, the band of the "
            "reference units at the transformer's rating, widened by the delivery "
            "tolerance: no finding. On either side, up to a factor of 1.5 beyond the "
            "band: the transformer is listed in I.PROV.XFMR_Z_OFF_REFERENCE. Further "
            "out: the warning W.PROV.XFMR_Z_ATYPICAL, the size of a wrong impedance base.")
    y, h = 70, 34
    xs = [40, 200, 350, 550, 700, 860]
    fills = ["#f3d2cf", "#f8e9c6", "#d9ecd9", "#f8e9c6", "#f3d2cf"]
    names = ["warning", "listed", "no finding", "listed", "warning"]
    for k in range(5):
        g.rect(xs[k], y, xs[k + 1] - xs[k], h, fill=fills[k], width=1.0)
        g.text((xs[k] + xs[k + 1]) / 2, y + 22, names[k], anchor="middle", color=INK, size=13)
    for x, lab in ((xs[1], "band bottom over 1.5"), (xs[2], "band bottom"),
                   (xs[3], "band top"), (xs[4], "1.5 times the band top")):
        g.line(x, y + h, x, y + h + 8)
        g.text(x, y + h + 26, lab, anchor="middle", size=12)
    g.text(450, y - 30, "band: smallest to largest impedance of the units,", anchor="middle", size=12)
    g.text(450, y - 14, "widened by the IEC 60076-1 delivery tolerance", anchor="middle", size=12)
    g.text(120, 160, "XFMR_Z_ATYPICAL", anchor="middle", font="mono", color=INK, size=11)
    g.text(780, 160, "XFMR_Z_ATYPICAL", anchor="middle", font="mono", color=INK, size=11)
    g.text(275, 178, "XFMR_Z_OFF_REFERENCE", anchor="middle", font="mono", color=INK, size=11)
    g.text(625, 178, "XFMR_Z_OFF_REFERENCE", anchor="middle", font="mono", color=INK, size=11)
    g.text(450, 200, "impedance on the transformer's own rating", anchor="middle", size=12)
    return g


FIGURES = {
    "impedance.svg": fig_impedance,
    "x_over_r.svg": fig_x_over_r,
    "losses.svg": fig_losses,
    "supply_systems.svg": fig_supply_systems,
    "half_winding.svg": fig_half_winding,
    "workflow.svg": fig_workflow,
    "nameplate_fields.svg": fig_nameplate_fields,
    "check_bands.svg": fig_check_bands,
}


def main() -> int:
    return run_generator(__doc__, FIGURES, OUT)


if __name__ == "__main__":
    sys.exit(main())

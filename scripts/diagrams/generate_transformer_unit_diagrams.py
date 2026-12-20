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
  and the ENWL units.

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
    "AU-WA-HP": (CPAR, "diamond"),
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
    axes(g, xs, ys, XTICKS, [3, 4, 5, 6, 7], "Rating (kVA)", "Impedance uk (%)")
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
    axes(g, xs, ys, XTICKS, [0, 2, 4, 6, 8, 10], "Rating (kVA)", "X/R")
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
         "Rating (kVA)", "Loss (watts)")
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


FIGURES = {
    "impedance.svg": fig_impedance,
    "x_over_r.svg": fig_x_over_r,
    "losses.svg": fig_losses,
}


def main() -> int:
    return run_generator(__doc__, FIGURES, OUT)


if __name__ == "__main__":
    sys.exit(main())

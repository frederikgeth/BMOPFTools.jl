#!/usr/bin/env python3
"""Generate the figures of the page "Droop curves on the voltage window".

Writes ``docs/src/assets/droop_window/*.svg``:

* ``pruned_knots.svg``: the AS/NZS 4777.2 volt-var curve and the statutory
  phase-to-neutral window. The two knots inside the window remain; the two
  outside it are pruned, because on the window the curve equals the straight
  extension of its neighbouring segment.
* ``volt_watt_hypograph.svg``: the region under the volt-watt cap over two
  windows. Without the 260 V knot it is an intersection of two half-planes
  (convex); with it, a chord leaves the region (not convex).
* ``priority_pq.svg``: the P-Q plane at 253 V. The volt-var demand at
  95 % active power lies outside the rating circle; reactive priority moves
  it left to the circle, active priority moves it up.
* ``smoothing_margin.svg``: the cubic-spline smoothing around the 258 V knot
  for two smoothing widths, against the window edge at 253 V.
* ``var_priority_capability.svg``: the active-power capability of a unit
  under reactive power priority, ``min(volt-watt cap, sqrt(1 - Q_VV(U)^2))``,
  with the three points of the AS/NZS 4777.2:2020 combined test (Appendix
  G.2.2). On the window it is concave.

The curves are evaluated here from their closed forms (Python standard
library only), independently of the Julia implementation. The drawing
primitives and palette are those of ``generate_transformer_diagrams.py``.

    python3 scripts/diagrams/generate_droop_window_diagrams.py          # write
    python3 scripts/diagrams/generate_droop_window_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import argparse
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from generate_transformer_diagrams import INK, MUTE, REPO, VAR, Svg  # noqa: E402
from generate_droop_encoding_diagrams import GREEN, ORANGE, Axes, cubic  # noqa: E402

OUT = REPO / "docs" / "src" / "assets" / "droop_window"

# AS/NZS 4777.2:2020 Australia A, fractions of the apparent-power rating.
VV_U = [207.0, 220.0, 240.0, 258.0]
VV_Q = [0.44, 0.0, 0.0, -0.60]
VW_U = [253.0, 260.0]
VW_P = [1.0, 0.2]
# Statutory phase-to-neutral window, 230 V +10 % / -6 %.
LO, HI = 216.2, 253.0
RED = "#cf222e"
SHADE = "#eef2f6"


def pwl(xs, ys, u):
    """Piecewise-linear function through (xs, ys), clamped flat outside."""
    if u <= xs[0]:
        return ys[0]
    if u >= xs[-1]:
        return ys[-1]
    for i in range(len(xs) - 1):
        if xs[i] <= u <= xs[i + 1]:
            return ys[i] + (ys[i + 1] - ys[i]) * (u - xs[i]) / (xs[i + 1] - xs[i])
    raise AssertionError(u)


def vv(u):
    return pwl(VV_U, VV_Q, u)


def vw(u):
    return pwl(VW_U, VW_P, u)


def segment_line(xs, ys, i):
    """The straight line through segment i, as a function of u."""
    a = (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i])
    return lambda u: ys[i] + a * (u - xs[i])


def window_band(s, ax, lo, hi, label=None):
    X1, Y1 = ax.px(lo, ax.yr[1])
    X2, Y2 = ax.px(hi, ax.yr[0])
    s.rect(X1, Y1, X2 - X1, Y2 - Y1, fill=SHADE, stroke="none", width=0.0)
    for x in (lo, hi):
        Xa, Ya = ax.px(x, ax.yr[0])
        Xb, Yb = ax.px(x, ax.yr[1])
        s.line(Xa, Ya, Xb, Yb, color=MUTE, width=1.0, dash="4 3")
    if label:
        s.text((X1 + X2) / 2, Y1 + 16, label, size=12, anchor="middle")


def dot(s, ax, x, y, filled, color=INK):
    X, Y = ax.px(x, y)
    if filled:
        s.circle(X, Y, 4.5, fill=color)
    else:
        s.circle(X, Y, 4.5, fill="#ffffff", stroke=color, width=1.6)


def pruned_knots() -> Svg:
    s = Svg(800, 420, "Knots of the volt-var curve on the statutory window",
            "The AS/NZS volt-var curve from 200 to 265 volts with the window "
            "216.2 to 253 volts shaded. The knots at 220 and 240 volts lie inside "
            "the window and are drawn as filled dots. The knots at 207 and 258 "
            "volts lie outside and are drawn hollow. Dashed straight lines extend "
            "the segments next to them; inside the window each dashed line lies "
            "exactly on the curve, so the outside knots do not change the law "
            "there.")
    ax = Axes(s, 92, 30, 470, 320, (200.0, 265.0), (-0.65, 0.65))
    window_band(s, ax, LO, HI, "window")
    ax.frame([200, 210, 220, 230, 240, 250, 260], [-0.6, -0.4, -0.2, 0.0, 0.2, 0.4, 0.6],
             "monitored voltage U (V)", "Q / rating", yfmt="{:.1f}")
    left = segment_line(VV_U, VV_Q, 0)
    right = segment_line(VV_U, VV_Q, 2)
    s.wire(*(ax.px(u, left(u)) for u in (200.0, 220.0)), color=ORANGE, width=1.6, dash="6 4")
    s.wire(*(ax.px(u, right(u)) for u in (240.0, 265.0)), color=ORANGE, width=1.6, dash="6 4")
    ax.polyline(vv, color=INK, width=2.2)
    for x in (220.0, 240.0):
        dot(s, ax, x, vv(x), True, VAR)
    for x in (207.0, 258.0):
        dot(s, ax, x, vv(x), False, MUTE)
    legend = [("dot", VAR, "kept knot: needs an encoding"),
              ("ring", MUTE, "pruned knot: outside the window"),
              ("line", ORANGE, "straight extension of the")]
    for i, (kind, c, label) in enumerate(legend):
        y = 60 + 26 * i
        if kind == "dot":
            s.circle(590, y, 4.5, fill=c)
        elif kind == "ring":
            s.circle(590, y, 4.5, fill="#ffffff", stroke=c, width=1.6)
        else:
            s.line(578, y, 602, y, color=c, width=1.6, dash="6 4")
        s.text(610, y + 4, label, size=12, color=INK)
    s.text(610, 112 + 18, "neighbouring segment", size=12, color=INK)
    s.text(578, 170, "4 knots on the curve,", size=12)
    s.text(578, 188, "2 of them on the window", size=12)
    return s


def hypograph_panel(s, x0, lo, hi, title, chord):
    ax = Axes(s, x0, 46, 250, 250, (240.0, 266.0), (0.0, 1.15))
    s.text(x0 + 125, 30, title, size=13, anchor="middle", color=INK)
    window_band(s, ax, lo, hi)
    n = 120
    top = [(lo + i * (hi - lo) / n, vw(lo + i * (hi - lo) / n)) for i in range(n + 1)]
    poly = [(lo, 0.0)] + top + [(hi, 0.0)]
    d = "M " + " L ".join(f"{X:g} {Y:g}" for X, Y in (ax.px(x, y) for x, y in poly)) + " Z"
    s.path(d, color="none", width=0.0, fill="#dbe7ff")
    ax.frame([240, 250, 260], [0.0, 0.5, 1.0], "U (V)", "P / rating", yfmt="{:.1f}")
    ax.polyline(vw, color=INK, width=2.2)
    Xs, Ys = ax.px(253.0, ax.yr[0])
    Xe, Ye = ax.px(253.0, ax.yr[1])
    s.line(Xs, Ys, Xe, Ye, color=GREEN, width=1.2, dash="2 3")
    for x in VW_U:
        inside = lo < x < hi
        dot(s, ax, x, vw(x), inside, VAR if inside else MUTE)
    if chord:
        (a, b) = chord
        s.wire(ax.px(a, vw(a)), ax.px(b, vw(b)), color=RED, width=2.0)
        dot(s, ax, a, vw(a), True, RED)
        dot(s, ax, b, vw(b), True, RED)
    return ax


def volt_watt_hypograph() -> Svg:
    s = Svg(720, 400, "Region under the volt-watt cap over two windows",
            "Two panels show the region P at most the volt-watt cap, shaded blue, "
            "between 240 and 266 volts. Left: the window ends at 258 volts. The "
            "region has one corner, at 253 volts, where the cap turns down; it is "
            "the intersection of two half-planes and is convex. Right: the window "
            "ends at 265 volts and includes the 260 volt knot where the cap "
            "flattens again. A red chord joins two points of the region at 258 "
            "and 265 volts and passes above the cap near 260 volts, so the region "
            "is not convex. A dotted green line marks the 253 volt statutory "
            "limit.")
    hypograph_panel(s, 80, 241.0, 258.0, "window to 258 V: convex", None)
    hypograph_panel(s, 430, 241.0, 265.0, "window to 265 V: not convex", (258.0, 265.0))
    s.text(80, 360, "filled dot: knot inside the window; hollow: outside. "
           "Dotted green: 253 V statutory limit.", size=12)
    s.text(80, 380, "A cap y ≤ f(U) is convex where f is concave: the 253 V corner "
           "is harmless, the 260 V corner is not.", size=12)
    return s


def var_priority_capability() -> Svg:
    s = Svg(800, 420, "Active-power capability under reactive power priority",
            "Active power as a fraction of the rating against the monitored "
            "voltage, 200 to 265 volts. A dashed orange curve is the volt-watt "
            "cap. A dotted blue curve is the room the apparent-power circle leaves "
            "after the volt-var reactive power, the square root of one minus Q "
            "squared. The solid black curve is the smaller of the two, the "
            "capability under reactive priority. Three red points are the "
            "expected values of the AS/NZS 4777.2:2020 combined test: 90 percent "
            "at 207 volts, 84 percent at 254.4 volts and 43 percent at 258 volts; "
            "all lie on the black curve. On the shaded statutory window the black "
            "curve is concave.")
    ax = Axes(s, 92, 30, 470, 320, (200.0, 265.0), (0.0, 1.1))
    window_band(s, ax, LO, HI, "window")
    ax.frame([200, 210, 220, 230, 240, 250, 260], [0.0, 0.2, 0.4, 0.6, 0.8, 1.0],
             "monitored voltage U (V)", "P / rating", yfmt="{:.1f}")

    def room(u):
        return math.sqrt(1.0 - vv(u) ** 2)

    ax.polyline(vw, color=ORANGE, width=1.6, dash="7 4")
    ax.polyline(room, color=VAR, width=1.6, dash="2 3")
    ax.polyline(lambda u: min(vw(u), room(u)), color=INK, width=2.4, n=520)
    for u, p in ((207.0, 0.90), (254.4, 0.84), (258.0, 0.43)):
        dot(s, ax, u, p, True, RED)
    legend = [(ORANGE, "7 4", "volt-watt cap"), (VAR, "2 3", "√(1 − Q_VV(U)²)"),
              (INK, None, "capability: the smaller")]
    for i, (c, dsh, label) in enumerate(legend):
        y = 60 + 26 * i
        s.line(578, y, 610, y, color=c, width=2.0, dash=dsh)
        s.text(618, y + 4, label, size=12, color=INK)
    s.circle(594, 138, 4.5, fill=RED)
    s.text(618, 142, "AS/NZS 4777.2 G.2.2", size=12, color=INK)
    s.text(578, 184, "concave on the window;", size=12)
    s.text(578, 202, "its convex corners, at", size=12)
    s.text(578, 220, "207 and 260 V, lie outside", size=12)
    return s


def arrow_head(s, x1, y1, x2, y2, color, size=9):
    """A filled triangular head at (x2, y2), pointing from (x1, y1)."""
    a = math.atan2(y2 - y1, x2 - x1)
    pts = [(x2, y2),
           (x2 - size * math.cos(a - 0.4), y2 - size * math.sin(a - 0.4)),
           (x2 - size * math.cos(a + 0.4), y2 - size * math.sin(a + 0.4))]
    d = "M " + " L ".join(f"{round(x, 2):g} {round(y, 2):g}" for x, y in pts) + " Z"
    s.path(d, color=color, width=1.0, fill=color)


def priority_pq() -> Svg:
    s = Svg(800, 500, "Reactive and active power priority in the P-Q plane",
            "Active power P against reactive power Q, both as fractions of the "
            "rating, with the rating circle. A red point at P = 0.95 and "
            "Q = -0.433 is the volt-var demand at 253 volts; it lies outside the "
            "circle. A blue arrow moves it left, keeping Q, to P = 0.901 on the "
            "circle: reactive power priority, which BMOPFTools models. An orange "
            "arrow moves it up, keeping P, to Q = -0.312 on the circle: active "
            "power priority, which BMOPFTools refuses. If P is pinned at 0.95, "
            "the blue move is not allowed and no point on the curve is feasible "
            "at this voltage.")
    ax = Axes(s, 92, 30, 300, 400, (0.75, 1.05), (-0.55, -0.15))
    ax.frame([0.8, 0.9, 1.0], [-0.5, -0.4, -0.3, -0.2],
             "active power P / rating", "Q / rating", yfmt="{:.1f}")
    n = 180
    arc = [(math.cos(-math.pi / 2 + i * math.pi / n), math.sin(-math.pi / 2 + i * math.pi / n))
           for i in range(n + 1)]
    s.wire(*(ax.px(p, q) for p, q in arc if -0.55 <= q <= -0.15 and p >= 0.75),
           color=INK, width=2.0)
    q = vv(253.0)
    p = 0.95
    X0, Y0 = ax.px(p, q)
    Xr, Yr = ax.px(math.sqrt(1 - q * q), q)
    Xa, Ya = ax.px(p, -math.sqrt(1 - p * p))
    s.line(X0, Y0, Xr + 4, Yr, color=VAR, width=2.2)
    arrow_head(s, X0, Y0, Xr, Yr, VAR)
    s.line(X0, Y0, Xa, Ya + 4, color=ORANGE, width=2.2, dash="6 3")
    arrow_head(s, X0, Y0, Xa, Ya, ORANGE)
    s.circle(X0, Y0, 5, fill=RED)
    s.circle(Xr, Yr, 4, fill=VAR)
    s.circle(Xa, Ya, 4, fill=ORANGE)
    Xc, Yc = ax.px(0.77, -0.53)
    s.text(Xc, Yc, "inside the rating circle", size=12)
    legend = [(RED, "demand at 253 V: P = 0.95, Q = -0.433"),
              (VAR, "reactive priority: keep Q, lower P"),
              (ORANGE, "active priority: keep P, clip Q")]
    for i, (c, label) in enumerate(legend):
        y = 60 + 26 * i
        s.circle(430, y, 5, fill=c)
        s.text(444, y + 4, label, size=12, color=INK)
    s.text(430, 150, "BMOPFTools models reactive priority,", size=12)
    s.text(430, 168, "as AS/NZS 4777.2 and IEEE 1547 require,", size=12)
    s.text(430, 186, "and refuses active priority.", size=12)
    s.text(430, 220, "With P pinned at 0.95 the blue move", size=12)
    s.text(430, 238, "is not allowed: the curve cannot be", size=12)
    s.text(430, 256, "met at 253 V, and the OPF must keep", size=12)
    s.text(430, 274, "the voltage away from it.", size=12)
    return s


def smoothing_margin() -> Svg:
    s = Svg(800, 400, "Smoothing band of the 258 volt knot against the window",
            "The volt-var curve between 245 and 265 volts, exact and smoothed by "
            "the cubic spline with smoothing width 1 volt and 1.5 volts, with the "
            "window up to 253 volts shaded. The 1 volt band around 258 volts runs "
            "from 253.84 to 262.16 volts and does not reach the window, so the "
            "knot can be pruned. The 1.5 volt band runs from 251.76 to 264.24 "
            "volts and enters the window, so the knot is kept.")
    ax = Axes(s, 92, 30, 470, 300, (245.0, 265.0), (-0.65, 0.05))
    window_band(s, ax, 245.0, HI, "window")
    ax.frame([245, 250, 255, 260, 265], [-0.6, -0.4, -0.2, 0.0],
             "monitored voltage U (V)", "Q / rating", yfmt="{:.1f}")
    a = 0.60 / 18.0                       # slope change at 258 V, per volt

    def smooth(e):
        return lambda u: vv(u) - a * (max(u - 258.0, 0.0) - cubic(u - 258.0, e))

    for e, c, dsh in ((1.0, GREEN, "7 4"), (1.5, ORANGE, "2 3")):
        w = 6.0 * math.log(2.0) * e
        for x in (258.0 - w, 258.0 + w):
            X1, Y1 = ax.px(x, ax.yr[0])
            X2, Y2 = ax.px(x, ax.yr[1])
            s.line(X1, Y1, X2, Y2, color=c, width=1.0, dash=dsh)
        ax.polyline(smooth(e), color=c, width=1.8, dash=dsh, n=400)
    ax.polyline(vv, color=INK, width=2.2)
    legend = [(INK, None, "exact curve"), (GREEN, "7 4", "cubic spline, ε = 1 V"),
              (ORANGE, "2 3", "cubic spline, ε = 1.5 V")]
    for i, (c, dsh, label) in enumerate(legend):
        y = 60 + 26 * i
        s.line(578, y, 610, y, color=c, width=2.0, dash=dsh)
        s.text(618, y + 4, label, size=12, color=INK)
    s.text(578, 150, "band half-width Δ = 6 ln2 · ε", size=12)
    s.text(578, 168, "ε = 1 V: band 253.84–262.16 V", size=12)
    s.text(578, 186, "misses the window: prune 258 V", size=12)
    s.text(578, 210, "ε = 1.5 V: band 251.76–264.24 V", size=12)
    s.text(578, 228, "enters the window: keep 258 V", size=12)
    return s


FIGURES = {
    "priority_pq.svg": priority_pq,
    "smoothing_margin.svg": smoothing_margin,
    "pruned_knots.svg": pruned_knots,
    "var_priority_capability.svg": var_priority_capability,
    "volt_watt_hypograph.svg": volt_watt_hypograph,
}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true",
                    help="fail if a committed figure is stale or missing")
    args = ap.parse_args()
    figs = {name: fn().render() for name, fn in FIGURES.items()}
    if args.check:
        stale = [n for n, s in figs.items()
                 if not (OUT / n).is_file() or (OUT / n).read_text() != s]
        extra = sorted(p.name for p in OUT.glob("*.svg") if p.name not in figs)
        for n in stale:
            print(f"stale or missing: {OUT / n}", file=sys.stderr)
        for n in extra:
            print(f"not generated by this script: {OUT / n}", file=sys.stderr)
        return 1 if stale or extra else 0
    OUT.mkdir(parents=True, exist_ok=True)
    for n, s in figs.items():
        (OUT / n).write_text(s)
    print(f"wrote {len(figs)} figures to {OUT.relative_to(REPO)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

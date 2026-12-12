#!/usr/bin/env python3
"""Generate the figures of the tech note "Certifying global optimality from
one local solve".

Writes ``docs/src/assets/global_bounds/*.svg``:

* ``circuit_plane.svg``: the worked example in the (I, V) plane: Ohm's law
  (a line, the affine set), the load (a hyperbola) and their two
  intersections, inside the variable box;
* ``two_solutions.svg``: the worked example (one line, one constant-power
  load). The objective along the line V = 1 - rI, the two feasible points, and
  the Lagrangian of each local solution restricted to that line: convex and
  touching at the high-voltage optimum, concave at the low-voltage one, where
  only the box bounds it;
* ``curvature_payment.svg``: a concave reduced Lagrangian on an interval, the
  eigenvalue bound, and two diagonal-shift underestimators (one optimal, one
  too large), whose free minima are the shifted bounds;
* ``flow_inputs.svg``: what the method starts from: one local solve, its
  candidate and multipliers, the Lagrangian, and its reduction to the
  circuit laws;
* ``flow_logic.svg``: the decision logic: the curvature test passes (the
  bound meets the objective) or fails (the Lagrangian is bounded over a box,
  leaving a gap), and either way the result is a lower bound only;
* ``flow_contributions.svg``: which ingredients are inherited, and from whom,
  and what this note adds to each.

The curves are closed forms evaluated here (Python standard library only),
independently of the Julia implementation. The drawing primitives and palette
are those of ``generate_transformer_diagrams.py`` and the axes those of
``generate_droop_encoding_diagrams.py``.

    python3 scripts/diagrams/generate_global_bound_diagrams.py          # write
    python3 scripts/diagrams/generate_global_bound_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from generate_transformer_diagrams import INK, MUTE, REPO, VAR, Svg  # noqa: E402
from generate_transformer_diagrams import MATH_FONT  # noqa: E402
from generate_droop_encoding_diagrams import GREEN, ORANGE, Axes  # noqa: E402

OUT = REPO / "docs" / "src" / "assets" / "global_bounds"


class ClippedAxes(Axes):
    """Axes whose curves are clipped to the plotting frame (y range)."""

    def polyline(self, f, n=240, **kw):
        lo, hi = self.yr
        xs = [self.xr[0] + i * (self.xr[1] - self.xr[0]) / n for i in range(n + 1)]
        ys = [f(x) for x in xs]
        runs, run = [], []
        for k, (x, y) in enumerate(zip(xs, ys)):
            inside = lo <= y <= hi
            if k > 0:
                x0, y0 = xs[k - 1], ys[k - 1]
                was = lo <= y0 <= hi
                if inside != was:            # crossing: add the boundary point
                    yb = hi if (y > hi or y0 > hi) else lo
                    xb = x0 + (yb - y0) * (x - x0) / (y - y0)
                    run.append(self.px(xb, yb))
                    if was:
                        runs.append(run)
                        run = []
            if inside:
                run.append(self.px(x, y))
        if run:
            runs.append(run)
        for r in runs:
            if len(r) >= 2:
                self.svg.wire(*r, **kw)

# The worked example: V + rI = 1, VI = p, minimize I.
R, P = 0.25, 0.75
I_HV, I_LV = 1.0, 3.0                       # roots of r I^2 - I + p = 0
I_BOX = (0.0, 4.0)                          # 0 <= I <= 4 (and V >= 0)


def multiplier(i):
    """Stationarity 1 = y (V - rI) with V = 1 - rI: y = 1 / (1 - 2 r I)."""
    return 1.0 / (1.0 - 2.0 * R * i)


def lagrangian(i, y):
    """L = I - y (V I - p) on the line V = 1 - r I."""
    return i - y * ((1.0 - R * i) * i - P)


def circuit_plane() -> Svg:
    s = Svg(780, 430, "The worked example in the (I, V) plane",
            "Source current I on the horizontal axis, receiving voltage V on the "
            "vertical axis. Ohm's law V = 1 - I/4 is a straight line; every point "
            "on it satisfies the affine circuit equation. The load V I = 3/4 is a "
            "hyperbola. They cross at exactly two points, (1, 3/4) and (3, 1/4), "
            "which form the whole feasible set inside the box 0 <= I <= 4, "
            "0 <= V <= 1.1. Moving along the line leaves the hyperbola, so a step "
            "in a circuit-feasible direction is not OPF-feasible.")
    ax = ClippedAxes(s, 92, 30, 450, 330, (-0.2, 4.3), (-0.05, 1.2))
    X1, Y1 = ax.px(0.0, 1.1)
    X2, Y2 = ax.px(4.0, 0.0)
    s.rect(X1, Y1, X2 - X1, Y2 - Y1, fill="#f6f8fa", stroke="#d0d7de", width=1.0,
           dash="4 3")
    ax.frame([0, 1, 2, 3, 4], [0.0, 0.25, 0.5, 0.75, 1.0], "source current I (pu)",
             "voltage V", yfmt="{:.2f}")
    ax.polyline(lambda i: 1.0 - R * i, color=VAR, width=2.2)
    ax.polyline(lambda i: P / i if i > 1e-9 else 1e9, n=600, color=ORANGE, width=2.0,
                dash="7 4")
    for i in (I_HV, I_LV):
        X, Y = ax.px(i, 1.0 - R * i)
        s.circle(X, Y, 5.0, fill=INK)
    X, Y = ax.px(I_HV, 0.75)
    s.text(X + 10, Y - 10, "(1, 3/4)", size=12, color=INK)
    X, Y = ax.px(I_LV, 0.25)
    s.text(X + 8, Y - 12, "(3, 1/4)", size=12, color=INK)
    # The circuit-feasible direction Z = (1, -1/4) along the line.
    Xa, Ya = ax.px(1.6, 1.0 - R * 1.6)
    Xb, Yb = ax.px(2.3, 1.0 - R * 2.3)
    s.line(Xa, Ya - 14, Xb, Yb - 14, color=VAR, width=1.4)
    s.path(f"M {Xb:g} {Yb - 14:g} l -8 -1 l 3 6 Z", color=VAR, width=1.0, fill=VAR)
    s.text((Xa + Xb) / 2, (Ya + Yb) / 2 - 24, "direction Z", size=12, color=VAR,
           anchor="middle")
    legend = [(VAR, None, "Ohm's law V = 1 − I/4"),
              (ORANGE, "7 4", "load V·I = 3/4")]
    for k, (c, d, label) in enumerate(legend):
        y = 60 + 26 * k
        s.line(560, y, 594, y, color=c, width=2.0, dash=d)
        s.text(602, y + 4, label, size=13, color=INK)
    s.circle(577, 120, 5.0, fill=INK)
    s.text(602, 124, "feasible points", size=13, color=INK)
    s.rect(566, 140, 22, 14, fill="#f6f8fa", stroke="#d0d7de", width=1.0, dash="4 3")
    s.text(602, 152, "variable box", size=13, color=INK)
    s.text(560, 190, "affine set: the line", size=12)
    s.text(560, 208, "feasible set: two points", size=12)
    return s


def two_solutions() -> Svg:
    s = Svg(720, 430, "Two local solutions and their Lagrangians",
            "The source current I from 0 to 4 on the horizontal axis. The "
            "objective is the diagonal line. Only two points are feasible, I = 1 "
            "and I = 3. At I = 1 the Lagrangian with the solver's multiplier is a "
            "convex parabola that touches the objective there and never goes "
            "below 1, so 1 is a lower bound for every feasible point: the "
            "solution is certified. At I = 3 the Lagrangian is a concave parabola "
            "that touches the objective at 3 and falls to -1.5 at the edge of "
            "the box, I = 0: a valid lower bound, but far below 3.")
    ax = ClippedAxes(s, 92, 30, 450, 330, (-0.25, 4.25), (-2.0, 4.5))
    lo, hi = I_BOX
    X1, Y1 = ax.px(lo, ax.yr[1])
    X2, Y2 = ax.px(hi, ax.yr[0])
    s.rect(X1, Y1, X2 - X1, Y2 - Y1, fill="#f6f8fa", stroke="#d0d7de", width=1.0,
           dash="4 3")
    ax.frame([0, 1, 2, 3, 4], [-2, -1, 0, 1, 2, 3, 4],
             "source current I (pu)", "value")
    X0, Y0 = ax.px(ax.xr[0], 0.0)
    X3, _ = ax.px(ax.xr[1], 0.0)
    s.line(X0, Y0, X3, Y0, color="#d0d7de", width=1.0)
    ax.polyline(lambda i: i, color=INK, width=2.0)
    y_hv, y_lv = multiplier(I_HV), multiplier(I_LV)
    ax.polyline(lambda i: lagrangian(i, y_hv), color=GREEN, width=2.0)
    ax.polyline(lambda i: lagrangian(i, y_lv), color=ORANGE, width=2.0, dash="7 4")
    for i in (I_HV, I_LV):
        X, Y = ax.px(i, i)
        s.circle(X, Y, 5.0, fill=INK)
    # The bound from the low-voltage point: the box minimum of its Lagrangian.
    X, Y = ax.px(lo, lagrangian(lo, y_lv))
    s.circle(X, Y, 4.0, fill=ORANGE)
    s.text(X + 8, Y + 16, "−1.5", size=12, color=ORANGE)
    X, Y = ax.px(I_HV, I_HV)
    s.text(X + 10, Y + 20, "I = 1, V = 3/4", size=12, color=INK)
    X, Y = ax.px(I_LV, I_LV)
    s.text(X - 10, Y - 12, "I = 3, V = 1/4", size=12, color=INK, anchor="end")
    legend = [(INK, None, "objective I"),
              (GREEN, None, "L at I = 1 (y = 2)"),
              (ORANGE, "7 4", "L at I = 3 (y = −2)")]
    for k, (c, d, label) in enumerate(legend):
        y = 60 + 26 * k
        s.line(560, y, 594, y, color=c, width=2.0, dash=d)
        s.text(602, y + 4, label, size=13, color=INK)
    s.circle(577, 146, 5.0, fill=INK)
    s.text(602, 150, "feasible points", size=13, color=INK)
    s.rect(566, 166, 22, 14, fill="#f6f8fa", stroke="#d0d7de", width=1.0, dash="4 3")
    s.text(602, 178, "box 0 ≤ I ≤ 4", size=13, color=INK)
    s.text(560, 214, "curvature along the line:", size=12)
    s.text(560, 232, "2yr = +1 and −1", size=12)
    return s


# A concave reduced Lagrangian phi(w) = c + g w + m w^2 / 2 on |w| <= rho.
C, G, M, RHO = 0.0, 0.5, -1.0, 1.0


def phi(w):
    return C + G * w + 0.5 * M * w * w


def shifted(w, sh):
    """phi plus a quadratic that vanishes at the box ends: phi - sh/2 (rho^2 - w^2)."""
    return phi(w) - 0.5 * sh * (RHO * RHO - w * w)


def curvature_payment() -> Svg:
    s_opt = abs(G) / RHO - M                # optimal shift in one dimension
    s_big = 3.0
    s = Svg(790, 430, "Paying for negative curvature with the box",
            "A concave function on the interval from -1 to 1 (black). Adding a "
            "multiple of w squared minus one, which is zero at both ends of the "
            "interval and negative inside, gives a convex function below it. "
            "With the optimal multiple (green) the convex function's free minimum "
            "is -1, the true minimum on the interval. With a larger multiple "
            "(orange, dashed) the minimum is -1.5625, still a valid but looser "
            "bound.")
    ax = ClippedAxes(s, 92, 30, 450, 330, (-1.6, 1.6), (-2.0, 0.6))
    for w in (-RHO, RHO):
        X1, Y1 = ax.px(w, ax.yr[0])
        X2, Y2 = ax.px(w, ax.yr[1])
        s.line(X1, Y1, X2, Y2, color="#d0d7de", width=1.0, dash="4 3")
    ax.frame([-1.5, -1, -0.5, 0, 0.5, 1, 1.5], [-2, -1.5, -1, -0.5, 0, 0.5],
             "free coordinate w", "value")
    ax.polyline(phi, color=INK, width=2.2)
    ax.polyline(lambda w: shifted(w, s_opt), color=GREEN, width=2.0)
    ax.polyline(lambda w: shifted(w, s_big), color=ORANGE, width=2.0, dash="7 4")
    for sh, col in ((s_opt, GREEN), (s_big, ORANGE)):
        w_star = -G / (M + sh)
        X, Y = ax.px(w_star, shifted(w_star, sh))
        s.circle(X, Y, 4.0, fill=col)
    X, Y = ax.px(-RHO, phi(-RHO))
    s.text(X - 10, Y - 8, "−1", size=12, color=GREEN, anchor="end")
    w_big = -G / (M + s_big)
    X, Y = ax.px(w_big, shifted(w_big, s_big))
    s.text(X + 8, Y + 18, "−1.5625", size=12, color=ORANGE)
    legend = [(INK, None, "φ(w) = w/2 − w²/2"),
              (GREEN, None, "φ + (s/2)(w² − 1), s = 1.5"),
              (ORANGE, "7 4", "φ + (s/2)(w² − 1), s = 3")]
    for k, (c, d, label) in enumerate(legend):
        y = 60 + 26 * k
        s.line(560, y, 594, y, color=c, width=2.0, dash=d)
        s.text(602, y + 4, label, size=12, color=INK)
    s.text(560, 160, "dashed lines: the box |w| ≤ 1", size=12)
    s.text(560, 186, "dots: free minima of the", size=12)
    s.text(560, 204, "convex underestimators", size=12)
    s.text(560, 230, "eigenvalue bound here:", size=12)
    s.text(560, 248, "−|g|ρ + ½λρ² = −1", size=12)
    return s


# Flow diagrams ---------------------------------------------------------------

LINE = 16                                   # text line pitch in flow boxes
SOFT = "#f6f8fa"                            # neutral box fill
GREEN_FILL = "#eaf5ec"
ORANGE_FILL = "#fbefe6"
BLUE_FILL = "#eaf0fb"


def flow_box(s: Svg, x, y, w, h, lines, *, stroke=INK, fill=SOFT, head=None,
             size=12, color=INK):
    """A rounded box with a bold first line (``head``) and centered lines.

    A line given as ``("math", text)`` is drawn with the math helper."""
    s.rect(x, y, w, h, fill=fill, stroke=stroke, width=1.4, rx=6)
    rows = ([("head", head)] if head else []) + [
        l if isinstance(l, tuple) else ("text", l) for l in lines]
    y0 = y + h / 2 - (len(rows) - 1) * LINE / 2 + 4
    for k, (kind, t) in enumerate(rows):
        yy = y0 + k * LINE
        if kind == "head":
            s.text(x + w / 2, yy, t, size=size + 1, color=stroke if stroke != INK
                   else INK, anchor="middle", weight="bold")
        elif kind == "math":
            s.math(x + w / 2, yy, t, color=color, size=size + 2, anchor="middle")
        else:
            s.text(x + w / 2, yy, t, size=size, color=color, anchor="middle")


def flow_arrow(s: Svg, *pts, color=INK, label=None, label_at=None, dash=None):
    """A polyline ending in an arrowhead, with an optional label."""
    s.wire(*pts, color=color, width=1.6, dash=dash)
    (x0, y0), (x1, y1) = pts[-2], pts[-1]
    dx, dy = x1 - x0, y1 - y0
    n = (dx * dx + dy * dy) ** 0.5
    ux, uy = dx / n, dy / n
    a, b = 9.0, 4.5
    p1 = (x1 - a * ux + b * uy, y1 - a * uy - b * ux)
    p2 = (x1 - a * ux - b * uy, y1 - a * uy + b * ux)
    s.path(f"M {x1:g} {y1:g} L {p1[0]:g} {p1[1]:g} L {p2[0]:g} {p2[1]:g} Z",
           color=color, width=1.0, fill=color)
    if label:
        lx, ly = label_at
        s.text(lx, ly, label, size=12, color=color, anchor="middle", weight="bold")


def flow_inputs() -> Svg:
    s = Svg(780, 200, "What the method starts from",
            "Four boxes from left to right. A local solve of the OPF with Ipopt "
            "returns a candidate operating point and constraint multipliers. The "
            "multipliers, with their signs projected, define the Lagrangian, "
            "which lies below the objective on the feasible set. Eliminating the "
            "affine circuit laws reduces the Lagrangian to a constant c, a "
            "reduced gradient g and a reduced Hessian M. The constraints are read "
            "from the solver's own model, with the coefficients as solved.")
    w, h, gap, x0, y = 165, 96, 32, 12, 30
    boxes = [
        ("Local solve", ["Ipopt on the JuMP", "model of the OPF", "(nonconvex QCQP)"]),
        ("Candidate", ["operating point x̂", "and multipliers y", "(signs projected)"]),
        ("Lagrangian", [("math", "L = f − Σ y_{i}(g_{i} − b_{i})"),
                        "a floor under f", "on the feasible set"]),
        ("Reduced form", ["eliminate Ohm and", "Kirchhoff exactly:", ("math", "c,  g,  M")]),
    ]
    for k, (head, lines) in enumerate(boxes):
        x = x0 + k * (w + gap)
        flow_box(s, x, y, w, h, lines, head=head,
                 fill=BLUE_FILL if k == 3 else SOFT, stroke=VAR if k == 3 else INK)
        if k:
            flow_arrow(s, (x - gap + 3, y + h / 2), (x - 3, y + h / 2))
    # The model rows feed the Lagrangian and the reduction as they were solved.
    xa, xb = x0 + 2 * (w + gap), x0 + 4 * w + 3 * gap
    s.rect(xa, 152, xb - xa, 30, fill="none", stroke=MUTE, width=1.0, rx=6, dash="4 3")
    s.text((xa + xb) / 2, 171, "constraint rows read from the solver model, coefficients as solved",
           size=11, color=MUTE, anchor="middle")
    for xc in (xa + w / 2, xa + w + gap + w / 2):
        flow_arrow(s, (xc, 151), (xc, y + h + 3), color=MUTE, dash="4 3")
    return s


def flow_logic() -> Svg:
    s = Svg(780, 330, "From the reduced Lagrangian to a bound",
            "A decision. If the reduced Hessian M is positive semidefinite and "
            "the reduced gradient g is zero up to tolerance, the Lagrangian is "
            "convex along the circuit laws, its minimum equals the candidate's "
            "objective, and the candidate is the global optimum up to tolerance. "
            "Otherwise the Lagrangian is bounded over a box that contains every "
            "feasible point, which gives a valid but looser lower bound and "
            "leaves a gap to the candidate's objective; without a finite box the "
            "result is indeterminate. Either way the output is a lower bound; a "
            "certificate also needs a feasible upper bound.")
    # input
    flow_box(s, 14, 128, 140, 74, [("math", "c,  g,  M"), "after elimination"],
             head="Reduced form", fill=BLUE_FILL, stroke=VAR)
    # decision diamond
    cx, cy, dw, dh = 268, 165, 168, 112
    s.path(f"M {cx - dw / 2:g} {cy:g} L {cx:g} {cy - dh / 2:g} L {cx + dw / 2:g} {cy:g} "
           f"L {cx:g} {cy + dh / 2:g} Z", color=INK, width=1.4, fill=SOFT)
    s.text(cx, cy - 8, "M ⪰ 0 and", size=13, color=INK, anchor="middle", font=MATH_FONT)
    s.text(cx, cy + 10, "g ≈ 0 ?", size=13, color=INK, anchor="middle", font=MATH_FONT)
    s.text(cx, cy + 28, "(Theorem 2)", size=11, color=MUTE, anchor="middle")
    flow_arrow(s, (157, cy), (cx - dw / 2 - 3, cy))
    # pass branch
    bx, bw, bh = 410, 196, 92
    flow_box(s, bx, 18, bw, bh, ["L is convex along the", "circuit laws: LB = f(x̂)",
                                 "up to tolerance"],
             head="Test passes", fill=GREEN_FILL, stroke=GREEN)
    flow_arrow(s, (cx, cy - dh / 2), (cx, 64), (bx - 3, 64), color=GREEN,
               label="yes", label_at=(cx + 20, 84))
    # fail branch
    flow_box(s, bx, 196, bw, 110, ["bound L over a box ⊇ F", "(Sections 4 and 5):",
                                  "valid, looser; gap", "f(x̂) − LB > 0"],
             head="Test fails", fill=ORANGE_FILL, stroke=ORANGE)
    flow_arrow(s, (cx, cy + dh / 2), (cx, 251), (bx - 3, 251), color=ORANGE,
               label="no", label_at=(cx + 18, 241))
    s.text(bx + bw / 2, 322, "no finite box → indeterminate", size=11, color=MUTE,
           anchor="middle")
    # output
    ox, ow = 640, 126
    flow_box(s, ox, 112, ow, 106, ["no feasible point", "is cheaper; still", "needs a feasible",
                                   "upper bound (§7)"],
             head="Lower bound LB")
    flow_arrow(s, (bx + bw, 64), (ox + ow / 2, 64), (ox + ow / 2, 109), color=GREEN)
    flow_arrow(s, (bx + bw, 251), (ox + ow / 2, 251), (ox + ow / 2, 221), color=ORANGE)
    return s


def flow_contributions() -> Svg:
    rows = [
        ("Lagrangian bound at a local", "solver's multipliers in OPF", "Phan (2012)",
         "applied to the explicit-neutral", "current-voltage OPF, unbalanced"),
        ("KKT + PSD Lagrangian Hessian", "⇒ global; as an OPF test",
         "Molzahn, Lesieutre, DeMarco (2014)",
         "curvature tested along the circuit", "laws, after exact elimination"),
        ("rigorous bounds: pay for dual", "residuals with primal bounds",
         "Neumaier–Shcherbina (2004), Jansson et al. (2008)",
         "a failed test still yields a bound;", "solver residuals priced into it"),
        ("convexify with a diagonal", "shift on a box (αBB)", "Adjiman et al. (1998)",
         "shift proved in exact rationals", "on the stored coefficients"),
        ("feasibility-based bounds", "tightening (FBBT)", "Belotti et al. (2010)",
         "box derived from the solver", "model's own rows (caps, power rows)"),
    ]
    rh, pitch, top = 62, 72, 58
    h = top + len(rows) * pitch + 4
    s = Svg(780, h, "Inherited ingredients and what this note adds",
            "Two columns joined by arrows. Left, the inherited ingredients with "
            "their sources: the Lagrangian bound at a local solver's multipliers "
            "in OPF (Phan 2012); the KKT plus positive semidefinite Hessian test "
            "(Molzahn, Lesieutre and DeMarco 2014, testGlobalOpt); rigorous "
            "bounding from approximate duals (Neumaier and Shcherbina 2004, "
            "Jansson et al. 2008); the alpha-BB diagonal shift (Adjiman et al. "
            "1998); feasibility-based bounds tightening (Belotti et al. 2010). "
            "Right, what this note adds to each: application to the "
            "current-voltage OPF on unbalanced feeders; the curvature test along "
            "the circuit laws after exact elimination; a bound when the test "
            "fails, with solver residuals priced in; a shift proved in exact "
            "rational arithmetic; and a box derived from the solver model's own "
            "rows.")
    lx, lw, rx, rw = 14, 330, 436, 330
    s.text(lx + lw / 2, 36, "Inherited", size=14, color=INK, anchor="middle", weight="bold")
    s.text(rx + rw / 2, 36, "Added in this note", size=14, color=VAR, anchor="middle",
           weight="bold")
    for k, (a1, a2, src, b1, b2) in enumerate(rows):
        y = top + k * pitch
        s.rect(lx, y, lw, rh, fill=SOFT, stroke=INK, width=1.2, rx=6)
        s.text(lx + lw / 2, y + 19, a1, size=12, color=INK, anchor="middle")
        s.text(lx + lw / 2, y + 35, a2, size=12, color=INK, anchor="middle")
        s.text(lx + lw / 2, y + 52, src, size=11, color=MUTE, anchor="middle", italic=True)
        flow_box(s, rx, y, rw, rh, [b1, b2], fill=BLUE_FILL, stroke=VAR, color=INK)
        flow_arrow(s, (lx + lw + 4, y + rh / 2), (rx - 4, y + rh / 2), color=VAR)
    return s


FIGURES = {
    "circuit_plane.svg": circuit_plane,
    "two_solutions.svg": two_solutions,
    "curvature_payment.svg": curvature_payment,
    "flow_inputs.svg": flow_inputs,
    "flow_logic.svg": flow_logic,
    "flow_contributions.svg": flow_contributions,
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

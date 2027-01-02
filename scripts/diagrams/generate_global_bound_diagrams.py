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
  and what this note adds to each;
* ``penalty_curvature.svg``: the worked example without a basis: the
  curvature left on the current after the voltage is factored out of the
  penalized Hessian, 2yr − y²/σ, against the penalty weight σ, for both
  local solutions;
* ``shift_on_current.svg``: the low-voltage solution without a basis: the
  Lagrangian along Ohm's law, the penalized Lagrangian with the voltage
  minimized out, and the same function with a shift on the current, whose free
  minimum is the box minimum of the first;
* ``flow_two_routes.svg``: the two routes of the estimate to a bound (the
  penalty route with its three steps, and the basis elimination) and how the
  result is chosen between them;
* ``flow_outcomes.svg``: for the reference page, the questions to ask of a
  result in order (is there a Lagrangian bound, is the gap negative, is it
  closed, is it mostly complementarity, is there negative curvature) and the
  action each answer leads to.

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
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from figstyle import run_generator, INK, MATH_FONT, MUTE, REPO, VAR, Svg  # noqa: E402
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
    s.text(Xa - 4, Ya - 28, "direction Z", size=12, color=VAR)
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
    s.text(560, 232, "$2yr = +1$ and $-1$", size=12)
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
    # The dot sits where three curves cross: label it from the gap between the
    # green and orange curves, with a leader.
    Xl, Yl = ax.px(-1.3, -0.72)
    s.line(X - 4, Y - 4, Xl + 6, Yl + 4, color=GREEN, width=1.0)
    s.text(Xl, Yl, "−1", size=12, color=GREEN, anchor="end")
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
    s.text(560, 160, "gray lines: the box |w| ≤ 1", size=12)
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
            s.text(x + w / 2, yy, t, size=size + 1, color=stroke, anchor="middle", weight="bold")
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
         "applied to the reduced Lagrangian of a",
         "local OPF solve, whether the test passes or not"),
        ("convexify with a diagonal", "shift on a box (αBB)", "Adjiman et al. (1998)",
         "shift proved in exact rationals, or chosen", "per variable on a large sparse model"),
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
            "the circuit laws after exact elimination; the same bounding applied "
            "to the reduced Lagrangian of a local OPF solve, whether the test "
            "passes or not; a shift proved in exact "
            "rational arithmetic, or chosen per variable on a large sparse "
            "model; and a box derived from the solver model's own "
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

# The worked example without a basis. With the penalty (sigma / 2)(V + rI - 1)^2
# the Hessian in (V, I) is [[sigma, sigma r - y], [sigma r - y, sigma r^2]];
# factoring V out leaves 2 y r - y^2 / sigma on I.
R_LINE = 0.25


def kept_curvature(log_sigma, y):
    return 2 * y * R_LINE - y * y / 10.0 ** log_sigma


def penalty_curvature() -> Svg:
    s = Svg(720, 400, "Curvature left on the current against the penalty weight",
            "The penalty weight sigma on a logarithmic horizontal axis from 1 to "
            "100,000. Two curves show the curvature left on the current I after "
            "the voltage is factored out of the penalized Hessian, 2yr minus y "
            "squared over sigma. At the high-voltage solution (y = 2) it is "
            "negative below sigma = 4, crosses zero there and rises to the "
            "reduced curvature +1. At the low-voltage solution (y = −2) it stays "
            "below the reduced curvature −1 for every weight and rises to it.")
    ax = ClippedAxes(s, 92, 30, 450, 300, (0.0, 5.0), (-3.0, 1.5))
    ax.frame([], [-3, -2, -1, 0, 1], "penalty weight σ", "left on I")
    for t in range(6):
        X, _ = ax.px(t, ax.yr[0])
        s.line(X, 330, X, 335, color=MUTE, width=1.0)
        s.text(X, 349, ("1", "10", "10²", "10³", "10⁴", "10⁵")[t], size=12,
               anchor="middle")
    X0, Y0 = ax.px(0.0, 0.0)
    X1, _ = ax.px(5.0, 0.0)
    s.line(X0, Y0, X1, Y0, color="#d0d7de", width=1.0)
    y_hv, y_lv = multiplier(I_HV), multiplier(I_LV)
    for y, c in ((y_hv, GREEN), (y_lv, ORANGE)):
        _, Y = ax.px(0.0, 2 * y * R_LINE)
        s.line(X0, Y, X1, Y, color=c, width=1.0, dash="2 4")
    ax.polyline(lambda t: kept_curvature(t, y_hv), color=GREEN, width=2.0)
    ax.polyline(lambda t: kept_curvature(t, y_lv), color=ORANGE, width=2.0, dash="7 4")
    # The smallest weight that makes the penalized Hessian positive definite.
    t4 = math.log10(y_hv * y_hv / (2 * y_hv * R_LINE))
    X, Y = ax.px(t4, 0.0)
    s.circle(X, Y, 4.5, fill=GREEN)
    s.text(X + 8, Y + 18, "σ = 4", size=12, color=GREEN)
    legend = [(GREEN, None, "at I = 1 (y = 2)"),
              (ORANGE, "7 4", "at I = 3 (y = −2)"),
              (MUTE, "2 4", "limit $2yr$")]
    for k, (c, d, label) in enumerate(legend):
        y = 60 + 26 * k
        s.line(560, y, 594, y, color=c, width=2.0 if k < 2 else 1.0, dash=d)
        s.text(602, y + 4, label, size=13, color=INK)
    s.text(560, 160, r"$2yr - y^2/\sigma$ rises to", size=12)
    s.text(560, 178, "$2yr$ from below.", size=12)
    return s


# The low-voltage solution with a shift on the current. With the penalty and a
# change lam of Ohm's multiplier, minimizing over V at fixed I leaves a function
# of I alone; the shift subtracts (s / 2) I (4 - I), zero at both ends of the box.
SIGMA_SHIFT, S_SHIFT, LAM_SHIFT = 20.0, 1.5, 6.0


def voltage_minimized(i, s=0.0, lam=0.0):
    """min over V of the penalized Lagrangian at I = 3, with shift s on I."""
    y, sig, d = multiplier(I_LV), SIGMA_SHIFT, i - I_LV
    lo, hi = I_BOX
    return (I_LV + 0.5 * sig * (R * d) ** 2 + lam * R * d
            - ((sig * R - y) * d + lam) ** 2 / (2 * sig)
            - 0.5 * s * (i - lo) * (hi - i))


def shift_on_current() -> Svg:
    s = Svg(760, 430, "A shift on the current at the low-voltage solution",
            "The source current I from 0 to 4 on the horizontal axis. Black: the "
            "Lagrangian of the solution at I = 3 along Ohm's law, a concave "
            "parabola that is -1.5 at I = 0. Orange, dashed: the penalized "
            "Lagrangian with weight 20 after the voltage is minimized out. It "
            "bends down more and is -2.4 at I = 0, the bound of the kept block. "
            "Green: the same function with the shift 1.5 on the current and the "
            "multiplier of Ohm's law changed by 6. It is convex, lies below the "
            "black curve inside the box, and its free minimum is -1.5 at I = 0, "
            "the minimum of the black curve over the box.")
    ax = ClippedAxes(s, 92, 30, 450, 330, (-0.5, 4.5), (-3.0, 3.5))
    for i in I_BOX:
        X1, Y1 = ax.px(i, ax.yr[0])
        X2, Y2 = ax.px(i, ax.yr[1])
        s.line(X1, Y1, X2, Y2, color="#d0d7de", width=1.0, dash="4 3")
    ax.frame([0, 1, 2, 3, 4], [-3, -2, -1, 0, 1, 2, 3], "source current I (pu)", "value")
    ax.polyline(lambda i: lagrangian(i, multiplier(I_LV)), color=INK, width=2.2)
    ax.polyline(voltage_minimized, color=ORANGE, width=2.0, dash="7 4")
    ax.polyline(lambda i: voltage_minimized(i, S_SHIFT, LAM_SHIFT), color=GREEN, width=2.0)
    kept, best = voltage_minimized(0.0), voltage_minimized(0.0, S_SHIFT, LAM_SHIFT)
    X, Y = ax.px(0.0, kept)
    s.circle(X, Y, 4.0, fill=ORANGE)
    s.text(X + 10, Y + 14, "−2.4", size=12, color=ORANGE)
    X, Y = ax.px(0.0, best)
    s.circle(X, Y, 4.0, fill=GREEN)
    s.text(X - 6, Y - 9, "−1.5", size=12, color=GREEN, anchor="end")
    X, Y = ax.px(I_LV, I_LV)
    s.circle(X, Y, 5.0, fill=INK)
    s.text(X - 8, Y - 8, "candidate", size=12, color=INK, anchor="end")
    legend = [(INK, None, "L along Ohm's law"),
              (ORANGE, "7 4", "V minimized out, σ = 20"),
              (GREEN, None, "the same with s = 1.5, λ = 6")]
    for k, (c, d, label) in enumerate(legend):
        y = 60 + 26 * k
        s.line(560, y, 590, y, color=c, width=2.0, dash=d)
        s.text(597, y + 4, label, size=12, color=INK)
    s.text(560, 160, "gray lines: the box 0 ≤ I ≤ 4", size=12)
    s.text(560, 186, "dots at I = 0: the two bounds", size=12)
    return s


def flow_two_routes() -> Svg:
    s = Svg(780, 486, "Two routes to the bound",
            "A flow from left to right. The Lagrangian and the model rows enter "
            "a decision: does the model have more affine equalities than "
            "dense_limit? If so, the penalty route runs first, without a basis, "
            "in up to three steps, each tried while the gap is open: a diagonal "
            "shift where the kept block would be expensive, the kept block, and "
            "the optimized shifts. Its bound is returned when the gap is closed "
            "or the optimized shifts gave the bound. If the route refuses, or "
            "leaves the gap open in any other way, the basis elimination runs as "
            "well and the larger bound is returned. Smaller models go to the "
            "basis elimination directly.")
    cy = 250
    flow_box(s, 12, cy - 40, 128, 80, ["multipliers and", "rows, as solved"],
             head="Lagrangian", fill=BLUE_FILL, stroke=VAR)
    cx, dw, dh = 238, 160, 116
    s.path(f"M {cx - dw / 2:g} {cy:g} L {cx:g} {cy - dh / 2:g} L {cx + dw / 2:g} {cy:g} "
           f"L {cx:g} {cy + dh / 2:g} Z", color=INK, width=1.4, fill=SOFT)
    s.text(cx, cy - 10, "more affine", size=12, color=INK, anchor="middle")
    s.text(cx, cy + 6, "equalities than", size=12, color=INK, anchor="middle")
    s.text(cx, cy + 22, "dense_limit ?", size=12, color=INK, anchor="middle")
    flow_arrow(s, (143, cy), (cx - dw / 2 - 3, cy))
    # the penalty route and its steps
    sx, sw, top, sh = 346, 236, 14, 278
    s.rect(sx, top, sw, sh, fill=GREEN_FILL, stroke=GREEN, width=1.4, rx=6)
    s.text(sx + sw / 2, top + 21, "Penalty route, no basis", size=13, color=GREEN,
           anchor="middle", weight="bold")
    steps = [("1  Diagonal shift", "only where step 2 is expensive"),
             ("2  Kept block", "over growing penalty weights"),
             ("3  Optimized shifts", "one shift per boxed variable")]
    bh, pitch = 56, 84
    for k, (head, line) in enumerate(steps):
        y = top + 36 + k * pitch
        flow_box(s, sx + 12, y, sw - 24, bh, [line], head=head, fill="#ffffff")
        if k:
            flow_arrow(s, (sx + sw / 2, y - pitch + bh + 2), (sx + sw / 2, y - 3))
            s.text(sx + sw / 2 + 10, y - 9, "gap still open", size=11, color=MUTE)
    flow_arrow(s, (cx, cy - dh / 2), (cx, 100), (sx - 3, 100), color=GREEN,
               label="yes", label_at=(cx + 20, 120))
    # the basis elimination
    by, bbh = 384, 88
    flow_box(s, sx, by, sw, bbh, ["sparse QR basis,", "reduced form c, g, M,",
                                  "eigenvalue penalty"],
             head="Basis elimination", fill=ORANGE_FILL, stroke=ORANGE)
    flow_arrow(s, (cx, cy + dh / 2), (cx, by + bbh / 2), (sx - 3, by + bbh / 2),
               color=ORANGE, label="no", label_at=(cx + 18, by + bbh / 2 - 10))
    flow_arrow(s, (sx + sw / 2, top + sh + 3), (sx + sw / 2, by - 3), color=MUTE, dash="4 3")
    s.text(sx + sw / 2 + 10, 336, "refused, or gap open", size=11, color=MUTE)
    s.text(sx + sw / 2 + 10, 351, "without a bound from step 3:", size=11, color=MUTE)
    s.text(sx + sw / 2 + 10, 366, "both bounds, larger one kept", size=11, color=MUTE)
    # output
    ox, ow = 648, 120
    flow_box(s, ox, cy - 32, ow, 64, ["at most OPT,", "up to rounding"], head="Lower bound")
    xo = ox + ow / 2
    flow_arrow(s, (sx + sw + 2, 100), (xo, 100), (xo, cy - 35), color=GREEN)
    s.text(sx + sw + 10, 74, "gap closed, or", size=11, color=GREEN)
    s.text(sx + sw + 10, 89, "bound from step 3", size=11, color=GREEN)
    flow_arrow(s, (sx + sw + 2, by + bbh / 2), (xo, by + bbh / 2), (xo, cy + 35), color=ORANGE)
    return s


def flow_outcomes() -> Svg:
    rows = [
        ("is there a Lagrangian bound?", "bound_source = \"lagrangian\"",
         "no", "Refused or inapplicable", ["read the Finding: add the missing",
                                          "limits, or change the unsupported rows"],
         MUTE, SOFT),
        ("is the gap negative?", "candidate below the bound",
         "yes", "Candidate outside its limits", ["solve with bound_relax_factor = 0,",
                                                "then check the candidate"],
         ORANGE, ORANGE_FILL),
        ("is the gap at most 10⁻⁴?", "relative to the objective",
         "yes", "Closed", ["no cheaper feasible point beyond the",
                           "gap; check the candidate's feasibility"],
         GREEN, GREEN_FILL),
        ("is half of it complementarity?", "terms[\"complementarity\"]",
         "yes", "Loose multipliers", ["solve again at tight", "solver tolerances"],
         ORANGE, ORANGE_FILL),
        ("is negative curvature reported?", "I.GLOBAL.NEGATIVE_CURVATURE",
         "yes", "These multipliers cannot certify", ["try full_space = :always, then a",
                                                    "global solver or a relaxation"],
         ORANGE, ORANGE_FILL),
    ]
    step, top, qx, qw, qh, ax, aw = 84, 14, 150, 250, 62, 500, 268
    s = Svg(780, top + step * len(rows) + 6, "From the result to the next step",
            "Five questions asked of a global-bound result, from top to bottom; "
            "the first that applies gives the action. Is there a Lagrangian "
            "bound? If not, the bound refused or the model is inapplicable: read "
            "the Finding and add the missing limits or change the unsupported "
            "rows. Is the gap negative? Then the candidate lies outside its "
            "limits: solve with bound_relax_factor = 0 and check the candidate. "
            "Is the relative gap at most 0.0001? Then it is closed: no cheaper "
            "feasible point exists beyond the gap, and the candidate's "
            "feasibility remains to be checked. Is at least half of the gap "
            "complementarity? Then the multipliers are loose: solve again at "
            "tight solver tolerances. Is negative curvature reported? Then "
            "these multipliers cannot certify the point, which may still be "
            "good: try full_space = :always, then a global solver or a "
            "relaxation.")
    flow_box(s, 12, top, 106, qh, ["status, gap,", "Findings"], head="Result",
             fill=BLUE_FILL, stroke=VAR)
    flow_arrow(s, (121, top + qh / 2), (qx - 3, top + qh / 2))
    for i, (q, sub, ans, head, lines, color, fill) in enumerate(rows):
        y = top + i * step
        flow_box(s, qx, y, qw, qh, [q, sub])
        flow_box(s, ax, y, aw, qh, lines, head=head, fill=fill, stroke=color)
        flow_arrow(s, (qx + qw + 3, y + qh / 2), (ax - 3, y + qh / 2), color=color,
                   label=ans, label_at=(qx + qw + 36, y + qh / 2 - 6))
        if i + 1 < len(rows):
            flow_arrow(s, (qx + qw / 2, y + qh + 2), (qx + qw / 2, y + step - 3),
                       label="yes" if ans == "no" else "no",
                       label_at=(qx + qw / 2 + 22, y + qh + 16))
    return s


FIGURES = {
    "circuit_plane.svg": circuit_plane,
    "two_solutions.svg": two_solutions,
    "curvature_payment.svg": curvature_payment,
    "flow_inputs.svg": flow_inputs,
    "flow_logic.svg": flow_logic,
    "flow_contributions.svg": flow_contributions,
    "penalty_curvature.svg": penalty_curvature,
    "shift_on_current.svg": shift_on_current,
    "flow_two_routes.svg": flow_two_routes,
    "flow_outcomes.svg": flow_outcomes,
}


def main() -> int:
    return run_generator(__doc__, FIGURES, OUT)


if __name__ == "__main__":
    sys.exit(main())

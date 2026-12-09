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
  too large), whose free minima are the shifted bounds.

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


FIGURES = {
    "circuit_plane.svg": circuit_plane,
    "two_solutions.svg": two_solutions,
    "curvature_payment.svg": curvature_payment,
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

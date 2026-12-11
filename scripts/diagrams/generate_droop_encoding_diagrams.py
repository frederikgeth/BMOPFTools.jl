#!/usr/bin/env python3
"""Generate the figures of the tutorial "One curve, five encodings".

Writes ``docs/src/assets/droop_encodings/*.svg``:

* ``encodings_at_a_knot.svg``: the AS/NZS 4777.2 volt-var curve near its
  240 V breakpoint, exact and under the softplus, quadratic-spline,
  cubic-spline and swish encodings at one smoothing width;
* ``second_derivatives.svg``: the second derivative of the softplus,
  quadratic-spline and cubic-spline hinges at one smoothing width, which is
  the kernel each one averages the hinge against;
* ``hull_windows.svg``: the curve and its convex hull over three voltage
  windows, shrinking onto the curve.

The curves are evaluated here from their closed forms (Python standard
library only), independently of the Julia implementation. The drawing
primitives and palette are those of ``generate_transformer_diagrams.py``.

    python3 scripts/diagrams/generate_droop_encoding_diagrams.py          # write
    python3 scripts/diagrams/generate_droop_encoding_diagrams.py --check  # verify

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

OUT = REPO / "docs" / "src" / "assets" / "droop_encodings"

# AS/NZS 4777.2 volt-var curve: Q as a fraction of rating against volts.
XS = [207.0, 220.0, 240.0, 258.0]
YS = [0.44, 0.0, 0.0, -0.60]
GREEN = "#1a7f37"
ORANGE = "#bc4c00"
PURPLE = "#8250df"


def hinges():
    """(slope, knot) pairs of the ReLU-sum encoding, baseline YS[0]."""
    out = []
    for i in range(len(XS) - 1):
        s = (YS[i + 1] - YS[i]) / (XS[i + 1] - XS[i])
        if s != 0.0:
            out += [(s, XS[i]), (-s, XS[i + 1])]
    return out


def softplus(z, e):
    return max(z, 0.0) + e * math.log1p(math.exp(-abs(z) / e))


def swish(z, e):
    t = z / e
    return z / (1.0 + math.exp(-t)) if t > -700 else 0.0


def spline(z, e):
    w = 4.0 * math.log(2.0) * e          # equal peak error with softplus
    if z <= -w:
        return 0.0
    if z >= w:
        return z
    return (z + w) ** 2 / (4.0 * w)


def cubic(z, e):
    w = 6.0 * math.log(2.0) * e          # equal peak error with softplus
    if z <= -w:
        return 0.0
    if z >= w:
        return z
    if z <= 0.0:
        return (z + w) ** 3 / (6.0 * w * w)
    return z + (w - z) ** 3 / (6.0 * w * w)


def curve(u, hinge=None, e=None):
    acc = YS[0]
    for s, k in hinges():
        z = u - k
        acc += s * (max(z, 0.0) if hinge is None else hinge(z, e))
    return acc


def hull(lo, hi):
    """Upper and lower hull vertices of the curve's graph over [lo, hi]."""
    pts = sorted({lo, hi, *[x for x in XS if lo < x < hi]})
    pts = [(x, curve(x)) for x in pts]

    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    def chain(ok):
        h = []
        for p in pts:
            while len(h) >= 2 and not ok(cross(h[-2], h[-1], p)):
                h.pop()
            h.append(p)
        return h

    return chain(lambda c: c < 0), chain(lambda c: c > 0)


class Axes:
    """Linear data-to-pixel map with a framed plot area."""

    def __init__(self, svg, x0, y0, w, h, xr, yr):
        self.svg, self.x0, self.y0, self.w, self.h = svg, x0, y0, w, h
        self.xr, self.yr = xr, yr

    def px(self, x, y):
        X = self.x0 + (x - self.xr[0]) / (self.xr[1] - self.xr[0]) * self.w
        Y = self.y0 + self.h - (y - self.yr[0]) / (self.yr[1] - self.yr[0]) * self.h
        return round(X, 2), round(Y, 2)

    def frame(self, xticks, yticks, xlabel, ylabel, yfmt="{:g}"):
        s = self.svg
        s.rect(self.x0, self.y0, self.w, self.h, stroke="#d0d7de", width=1.0)
        for t in xticks:
            X, _ = self.px(t, self.yr[0])
            s.line(X, self.y0 + self.h, X, self.y0 + self.h + 5, color=MUTE, width=1.0)
            s.text(X, self.y0 + self.h + 19, f"{t:g}", size=12, anchor="middle")
        for t in yticks:
            _, Y = self.px(self.xr[0], t)
            s.line(self.x0 - 5, Y, self.x0, Y, color=MUTE, width=1.0)
            s.text(self.x0 - 9, Y + 4, yfmt.format(t), size=12, anchor="end")
        s.text(self.x0 + self.w / 2, self.y0 + self.h + 40, xlabel, size=13, anchor="middle")
        s.text(self.x0 - 52, self.y0 + self.h / 2, ylabel, size=13, anchor="middle")

    def polyline(self, f, n=240, **kw):
        pts = [self.px(self.xr[0] + i * (self.xr[1] - self.xr[0]) / n,
                       f(self.xr[0] + i * (self.xr[1] - self.xr[0]) / n)) for i in range(n + 1)]
        self.svg.wire(*pts, **kw)


def encodings_at_a_knot() -> Svg:
    e = 1.0          # smoothing width in volts, exaggerated so the corners show
    s = Svg(720, 400, "Droop encodings at a breakpoint",
            "The AS/NZS volt-var curve between 234 and 248 volts. The exact curve "
            "has a kink at 240 volts where the slope turns negative. Softplus and "
            "the quadratic and cubic splines all round the corner on the same "
            "side, below it, with the same peak error at the knot. The quadratic "
            "spline meets the exact curve again 2.8 volts either side, the cubic "
            "spline 4.2 volts either side, softplus only approaches it. Swish "
            "rounds it from above and overshoots slightly into the deadband "
            "before the knot.")
    ax = Axes(s, 92, 30, 440, 300, (234.0, 248.0), (-0.30, 0.05))
    ax.frame([234, 236, 238, 240, 242, 244, 246, 248], [-0.3, -0.2, -0.1, 0.0],
             "monitored voltage U (V)", "Q / rating", yfmt="{:.1f}")
    for w, dash in ((4.0 * math.log(2.0) * e, "4 3"), (6.0 * math.log(2.0) * e, "1 3")):
        for x in (240 - w, 240 + w):        # spline transition bands
            X1, Y1 = ax.px(x, ax.yr[0])
            X2, Y2 = ax.px(x, ax.yr[1])
            s.line(X1, Y1, X2, Y2, color="#d0d7de", width=1.0, dash=dash)
    ax.polyline(lambda u: curve(u), color=INK, width=2.2)
    ax.polyline(lambda u: curve(u, softplus, e), color=VAR, width=1.8)
    ax.polyline(lambda u: curve(u, spline, e), color=GREEN, width=1.8, dash="7 4")
    ax.polyline(lambda u: curve(u, cubic, e), color=PURPLE, width=1.8, dash="2 3")
    ax.polyline(lambda u: curve(u, swish, e), color=ORANGE, width=1.8)
    legend = [(INK, None, "exact (kinked)"), (VAR, None, "softplus"),
              (GREEN, "7 4", "quadratic spline"), (PURPLE, "2 3", "cubic spline"),
              (ORANGE, None, "swish")]
    for i, (c, d, label) in enumerate(legend):
        y = 60 + 26 * i
        s.line(556, y, 590, y, color=c, width=2.0, dash=d)
        s.text(598, y + 4, label, size=13, color=INK)
    s.text(556, 206, "smoothing width ε = 1 V", size=12)
    s.text(556, 224, "grey dashed: quadratic band", size=12)
    s.text(556, 242, "240 ± 4 ln2·ε", size=12)
    s.text(556, 260, "grey dotted: cubic band", size=12)
    s.text(556, 278, "240 ± 6 ln2·ε", size=12)
    return s


def second_derivatives() -> Svg:
    s = Svg(720, 400, "Second derivatives of the smooth hinges",
            "The second derivative of three smooth hinges against the distance "
            "from the breakpoint in units of the smoothing width, scaled by the "
            "smoothing width. Softplus gives a smooth bell of height 0.25 that "
            "never reaches zero. The quadratic spline gives a flat step of height "
            "0.18 that jumps to zero at 2.77 widths. The cubic spline gives a "
            "triangle of height 0.24 that falls continuously to zero at 4.16 "
            "widths. Each curve encloses unit area.")
    ax = Axes(s, 92, 30, 440, 300, (-6.0, 6.0), (0.0, 0.30))
    ax.frame([-6, -4, -2, 0, 2, 4, 6], [0.0, 0.1, 0.2, 0.3],
             "distance from the breakpoint z / ε", "ε · h″(z)", yfmt="{:.1f}")

    def logistic_bump(t):
        q = 1.0 / (1.0 + math.exp(-t))
        return q * (1.0 - q)

    wq = 4.0 * math.log(2.0)
    wc = 6.0 * math.log(2.0)
    ax.polyline(logistic_bump, color=VAR, width=1.8)
    # The quadratic spline's curvature is a step: draw its jumps as verticals.
    hq = 1.0 / (2.0 * wq)
    s.wire(*(ax.px(x, y) for x, y in ((-6.0, 0.0), (-wq, 0.0), (-wq, hq),
                                       (wq, hq), (wq, 0.0), (6.0, 0.0))),
           color=GREEN, width=1.8, dash="7 4")
    s.wire(*(ax.px(x, y) for x, y in ((-6.0, 0.0), (-wc, 0.0), (0.0, 1.0 / wc),
                                       (wc, 0.0), (6.0, 0.0))),
           color=PURPLE, width=1.8, dash="2 3")
    legend = [(VAR, None, "softplus: C∞"), (GREEN, "7 4", "quadratic spline: C¹"),
              (PURPLE, "2 3", "cubic spline: C²")]
    for i, (c, d, label) in enumerate(legend):
        y = 60 + 26 * i
        s.line(556, y, 590, y, color=c, width=2.0, dash=d)
        s.text(598, y + 4, label, size=13, color=INK)
    s.text(556, 158, "same peak error ε ln2", size=12)
    s.text(556, 176, "each curve has unit area", size=12)
    s.text(556, 194, "(the averaging kernel)", size=12)
    return s


def hull_windows() -> Svg:
    s = Svg(720, 420, "Convex hull of the volt-var curve over three windows",
            "The AS/NZS volt-var curve from 205 to 260 volts and the convex hull of "
            "its graph over three voltage windows: 207 to 258 volts, 230 to 250 "
            "volts and 242 to 250 volts. The widest hull is a large quadrilateral, "
            "the middle one a triangle under the slope; the narrowest is the curve "
            "segment itself, drawn as a thick green stroke.")
    ax = Axes(s, 92, 30, 470, 320, (205.0, 260.0), (-0.65, 0.50))
    ax.frame([210, 220, 230, 240, 250, 260], [-0.6, -0.4, -0.2, 0.0, 0.2, 0.4],
             "monitored voltage U (V)", "Q / rating", yfmt="{:.1f}")
    fills = [("#dbe7ff", VAR, (207.0, 258.0)), ("#fde2c8", ORANGE, (230.0, 250.0))]
    for fill, stroke, (lo, hi) in fills:
        up, dn = hull(lo, hi)
        poly = up + list(reversed(dn))[1:-1]
        d = "M " + " L ".join(f"{X:g} {Y:g}" for X, Y in (ax.px(x, y) for x, y in poly)) + " Z"
        s.path(d, color=stroke, width=1.4, fill=fill)
    ax.polyline(lambda u: curve(u), color=INK, width=2.2)
    # Inside one linear segment the hull is the segment itself: a polygon of
    # zero area, drawn as a thick stroke over the curve.
    up, _ = hull(242.0, 250.0)
    s.wire(*(ax.px(x, y) for x, y in up), color=GREEN, width=5.0)
    labels = [(VAR, "[207, 258] V"), (ORANGE, "[230, 250] V"), (GREEN, "[242, 250] V")]
    for i, (c, label) in enumerate(labels):
        y = 60 + 26 * i
        s.rect(586, y - 8, 22, 14, fill="none", stroke=c, width=2.0)
        s.text(616, y + 4, label, size=13, color=INK)
    s.text(586, 150, "window → hull", size=12)
    s.text(586, 168, "narrower window,", size=12)
    s.text(586, 186, "tighter relaxation", size=12)
    s.text(586, 216, "black: exact law", size=12, color=INK)
    return s


FIGURES = {
    "encodings_at_a_knot.svg": encodings_at_a_knot,
    "hull_windows.svg": hull_windows,
    "second_derivatives.svg": second_derivatives,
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

#!/usr/bin/env python3
"""Generate the line-geometry specification diagrams (staged pages).

Writes every figure used by ``docs/src/spec/geometry/*.md`` to
``docs/src/spec/geometry/assets/``. The drawing primitives, palette and label
markup are those of ``generate_transformer_diagrams.py`` in this directory.
Label colors follow the notation page: red for real parameters, brown for
complex ones.

Only the Python standard library is needed. Run from anywhere:

    python3 scripts/diagrams/generate_geometry_diagrams.py          # write
    python3 scripts/diagrams/generate_geometry_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import argparse
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from generate_transformer_diagrams import (  # noqa: E402
    CPAR, INK, MUTE, PANEL, PAR, REPO, Svg)

OUT = REPO / "docs" / "src" / "spec" / "geometry" / "assets"
FILL = "#d9dee7"


def _dim(g: Svg, x1, y1, x2, y2, label, lx, ly, anchor="start", color=PAR):
    """A dimension line with a label."""
    g.line(x1, y1, x2, y2, color=MUTE, width=1.0)
    g.math(lx, ly, label, color=color, anchor=anchor, size=14)


def fig_wire_constructions() -> Svg:
    g = Svg(780, 300, "Wire constructions",
            "A bare overhead conductor with its radius a and geometric mean "
            "radius g. A concentric-neutral cable: core, insulation, and k "
            "neutral strands on a circle of radius R cn. A tape-shielded "
            "cable: core, insulation, and a thin tape shield of mean radius "
            "g ts.")
    # overhead ----------------------------------------------------------------
    g.text(120, 30, "overhead", size=14, color=INK, anchor="middle", weight="bold")
    cx, cy = 120, 150
    g.circle(cx, cy, 46, fill=FILL, stroke=INK, width=1.6)
    g.circle(cx, cy, 36, fill="none", stroke=MUTE, width=1.0)
    g.circle(cx, cy, 2.5)
    _dim(g, cx, cy, cx + 46, cy, "a", cx + 52, cy + 5)
    _dim(g, cx, cy, cx - 25.5, cy - 25.5, "g", cx - 6, cy - 16, anchor="start")
    g.text(120, 232, "radius and geometric", size=12, anchor="middle")
    g.text(120, 248, "mean radius", size=12, anchor="middle")
    # concentric neutral --------------------------------------------------------
    g.text(385, 30, "cn_cable", size=14, color=INK, anchor="middle", weight="bold")
    cx, cy = 385, 150
    g.circle(cx, cy, 62, fill=PANEL, stroke=INK, width=1.4)      # insulation
    g.circle(cx, cy, 24, fill=FILL, stroke=INK, width=1.6)       # core
    k, R = 12, 70
    for n in range(k):
        t = 2 * math.pi * n / k
        g.circle(cx + R * math.cos(t), cy + R * math.sin(t), 7, fill=FILL,
                 stroke=INK, width=1.3)
    g.circle(cx, cy, 2.5)
    a = math.radians(-30)
    _dim(g, cx, cy, cx + R * math.cos(a), cy + R * math.sin(a), "R^{cn}",
         cx + 86, cy - 40)
    g.line(cx - 62, cy + 92, cx + 62, cy + 92, color=MUTE, width=1.0)
    g.math(cx, cy + 108, "d^{ins}", color=PAR, anchor="middle", size=14)
    g.line(cx - 62, cy + 84, cx - 62, cy + 96, color=MUTE, width=1.0)
    g.line(cx + 62, cy + 84, cx + 62, cy + 96, color=MUTE, width=1.0)
    g.text(cx - 96, cy - 62, "k strands", size=12, anchor="end")
    # tape shield -----------------------------------------------------------------
    g.text(650, 30, "ts_cable", size=14, color=INK, anchor="middle", weight="bold")
    cx, cy = 650, 150
    g.circle(cx, cy, 70, fill=FILL, stroke=INK, width=1.6)       # tape (outer)
    g.circle(cx, cy, 64, fill=PANEL, stroke=INK, width=1.3)      # insulation
    g.circle(cx, cy, 24, fill=FILL, stroke=INK, width=1.6)       # core
    g.circle(cx, cy, 2.5)
    a = math.radians(-30)
    _dim(g, cx, cy, cx + 67 * math.cos(a), cy + 67 * math.sin(a), "g^{ts}",
         cx + 80, cy - 40)
    g.line(cx - 64, cy, cx - 24, cy, color=MUTE, width=1.0)
    g.math(cx - 44, cy - 12, "t^{ins}", color=PAR, anchor="middle", size=14)
    g.text(650, 248, "tape of thickness", size=12, anchor="middle")
    g.math(712, 248, "t^{tp}", color=PAR, anchor="start", size=13)
    g.text(385, 284, "the screen of a cable is one equivalent conductor, coaxial "
           "with its core", size=12, anchor="middle")
    return g


def fig_line_geometry() -> Svg:
    g = Svg(780, 320, "Line geometry and earth return",
            "Left: two conductors i and j above the earth surface, the "
            "distance D i j between them, and the distance S i j from "
            "conductor i to the mirror image of conductor j below the "
            "surface. Right: three earth-return models. Modified Carson "
            "places the return at an equivalent depth D e. Full Carson adds "
            "a correction to the perfect-earth images. Deri moves the mirror "
            "plane down by the complex depth p.")
    # geometry ----------------------------------------------------------------
    ys = 170                                    # earth surface
    g.line(30, ys, 400, ys, color=INK, width=1.8)
    for x in range(40, 400, 22):
        g.line(x, ys, x - 9, ys + 9, color=MUTE, width=1.0)
    g.text(34, ys - 8, "earth surface, y = 0", size=11, anchor="start")
    xi, yi, xj, yj = 130, 70, 290, 105
    for x, y, name in ((xi, yi, "i"), (xj, yj, "j")):
        g.circle(x, y, 9, fill=FILL, stroke=INK, width=1.6)
        g.math(x, y - 16, name, color=INK, anchor="middle", size=15)
    yj_img = ys + (ys - yj)
    g.circle(xj, yj_img, 9, fill="none", stroke=MUTE, width=1.3)
    g.text(xj + 16, yj_img + 5, "image of j", size=11, anchor="start")
    g.line(xi + 9, yi + 2, xj - 9, yj - 2, color=PAR, width=1.4)
    g.math((xi + xj) / 2, (yi + yj) / 2 - 10, "D_{ij}", color=PAR, anchor="middle", size=15)
    g.line(xi + 5, yi + 8, xj - 6, yj_img - 7, color=PAR, width=1.4, dash="5 4")
    g.math(205, 205, "S_{ij}", color=PAR, anchor="end", size=15)
    g.line(xi, yi + 9, xi, ys, color=MUTE, width=1.0, dash="3 3")
    g.math(xi - 8, 130, "y_{i}", color=PAR, anchor="end", size=14)
    g.line(xj, yj + 9, xj, ys, color=MUTE, width=1.0, dash="3 3")
    g.math(xj + 8, 145, "y_{j}", color=PAR, anchor="start", size=14)
    g.line(xj, ys, xj, yj_img - 9, color=MUTE, width=1.0, dash="3 3")
    g.text(215, 300, "one row of the matrix per conductor", size=12, anchor="middle")
    # models --------------------------------------------------------------------
    x0 = 450
    g.text(x0 + 150, 30, "earth-return models", size=14, color=INK, anchor="middle",
           weight="bold")
    rows = (
        (70, "modified_carson", "return at an equivalent depth", "Dₑ ≈ 658.9 √(ρ/f) m", PAR),
        (150, "full_carson", "images in a perfect earth, plus", "(ωμ₀/π)(P + jQ)", CPAR),
        (230, "deri", "mirror plane lowered by the complex depth", "p = √(ρ/(jωμ₀))", CPAR),
    )
    for y, name, line1, formula, color in rows:
        g.rect(x0, y - 22, 300, 62, fill=PANEL, rx=5, width=1.2)
        g.text(x0 + 12, y - 3, name, size=12.5, color=INK, weight="bold",
               font="ui-monospace, Menlo, Consolas, monospace")
        g.text(x0 + 12, y + 14, line1, size=11.5)
        g.text(x0 + 12, y + 31, formula, size=12.5, color=color)
    g.text(x0 + 150, 300, "they agree when S √(ωμ₀/ρ) ≪ 1", size=12, anchor="middle")
    return g


FIGURES = {
    "wire_constructions.svg": fig_wire_constructions,
    "line_geometry.svg": fig_line_geometry,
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

#!/usr/bin/env python3
"""Generate the figures of the page "Spatial diagnostics".

Writes ``docs/src/assets/spatial/*.svg``: the lengths and the endpoint gap of a
routed line (``length-evidence.svg``), two circuits on the same poles
(``shared-infrastructure.svg``), and a direct line next to a series path
(``direct-series.svg``).

    python3 scripts/diagrams/generate_spatial_diagrams.py          # write
    python3 scripts/diagrams/generate_spatial_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from figstyle import run_generator, CPAR, INK, MUTE, PANEL, REPO, VAR, Svg  # noqa: E402

OUT = REPO / "docs" / "src" / "assets" / "spatial"


def terminal(g: Svg, x: float, y: float) -> None:
    g.circle(x, y, 4.5, fill=PANEL, stroke=INK, width=1.6)


def fig_length_evidence() -> Svg:
    g = Svg(760, 260, "Chord, route and endpoint gap of one line",
            "Bus A and bus B are joined by a dashed straight line, the chord. A solid "
            "route of three segments starts at bus A, passes two vertices and ends at a "
            "point some distance from bus B. A dotted line from there to bus B is the "
            "endpoint gap.")
    a, b, end = (80, 190), (650, 190), (560, 120)
    v1, v2 = (190, 65), (440, 65)
    g.line(*a, *b, color=MUTE, width=1.4, dash="7 5")
    g.wire(a, v1, v2, end, color=VAR, width=2.2)
    g.line(*end, *b, color=CPAR, width=1.8, dash="2 3")
    for x, y in (v1, v2):
        g.circle(x, y, 3, fill=VAR)
    terminal(g, *a)
    terminal(g, *b)
    g.circle(*end, 4.5, fill=VAR)
    g.text(a[0], a[1] + 26, "bus A", size=14, color=INK, anchor="middle")
    g.text(b[0], b[1] + 26, "bus B", size=14, color=INK, anchor="middle")
    g.text(315, 48, "route through the stored vertices", size=13, color=VAR, anchor="middle")
    g.text(365, 210, "chord between the bus coordinates", size=13, anchor="middle")
    g.text(end[0] - 12, end[1] + 18, "route end", size=13, color=VAR, anchor="end")
    g.text(618, 150, "endpoint gap", size=13, color=CPAR)
    return g


def fig_shared_infrastructure() -> Svg:
    g = Svg(760, 260, "Two circuits on the same poles",
            "Left, the map: two poles carry an MV conductor and, below it, an LV "
            "conductor. Right, the model: MV bus A is joined to MV bus B by one line and "
            "LV bus A to LV bus B by another. Nothing connects the two circuits.")
    g.text(180, 32, "on the map", size=14, color=INK, anchor="middle", weight="bold")
    g.text(570, 32, "in the model", size=14, color=INK, anchor="middle", weight="bold")
    for x in (70, 290):
        g.line(x, 75, x, 210, color="#b4bcc5", width=7)
        g.text(x, 232, "pole", size=12, anchor="middle")
    for y, name, color, dash in ((95, "MV circuit", VAR, None), (140, "LV circuit", CPAR, "8 4")):
        g.line(70, y, 290, y, color=color, width=2.2, dash=dash)
        g.text(180, y - 9, name, size=13, color=color, anchor="middle")
        g.line(470, y + (0 if dash is None else 30), 670, y + (0 if dash is None else 30),
               color=color, width=2.2, dash=dash)
    for y, name, color in ((95, "MV", VAR), (170, "LV", CPAR)):
        terminal(g, 470, y)
        terminal(g, 670, y)
        g.text(458, y + 5, f"{name} bus A", size=13, color=color, anchor="end")
        g.text(682, y + 5, "bus B", size=13, color=color)
    return g


def fig_direct_series() -> Svg:
    g = Svg(760, 300, "A direct line and a series path between the same buses",
            "A direct line with terminals 1, 2, 3 and 4 joins bus A to bus B. Two more "
            "lines, each with terminals 1 and 4 only, join A to J and J to B. Bus J has "
            "a shunt to earth and a load.")
    a, j, b = (90, 160), (380, 160), (670, 160)
    g.wire(a, (90, 75), (670, 75), b, color=VAR, width=2.2)
    g.line(*a, *j, color=CPAR, width=2.2, dash="8 4")
    g.line(*j, *b, color=CPAR, width=2.2, dash="8 4")
    g.text(380, 62, "direct line: terminals 1, 2, 3, 4", size=13, color=VAR, anchor="middle")
    for x in (235, 525):
        g.text(x, 148, "terminals 1, 4", size=13, color=CPAR, anchor="middle")
    g.line(340, 205, 420, 205)
    g.line(j[0], j[1], j[0], 205)
    g.zbox_v(340, 205, 262, "", h=30)
    g.ground(340, 262)
    g.text(322, 238, "shunt", size=13, color=INK, anchor="end")
    g.line(420, 205, 420, 248)
    g.arrow(420, 252, 90, color=INK)
    g.text(434, 238, "load", size=13, color=INK)
    for (x, y), name, dx in ((a, "bus A", -14), (b, "bus B", 14)):
        terminal(g, x, y)
        g.text(x + dx, y + 24, name, size=14, color=INK, anchor="middle")
    terminal(g, *j)
    g.text(j[0] + 12, j[1] + 24, "bus J", size=14, color=INK)
    return g


FIGURES = {
    "length-evidence.svg": fig_length_evidence,
    "shared-infrastructure.svg": fig_shared_infrastructure,
    "direct-series.svg": fig_direct_series,
}


def main() -> int:
    return run_generator(__doc__, FIGURES, OUT)


if __name__ == "__main__":
    sys.exit(main())

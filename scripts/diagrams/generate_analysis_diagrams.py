#!/usr/bin/env python3
"""Generate the figure of the page "Analysis & reports".

Writes ``docs/src/assets/analysis/analysis_flow.svg``: what ``analyze`` does with
a network, from the prepared copy through the describing and judging passes to the
report, with the configuration and the regional reference data as side inputs.

    python3 scripts/diagrams/generate_analysis_diagrams.py          # write
    python3 scripts/diagrams/generate_analysis_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from figstyle import run_generator, CORE, INK, MUTE, REPO, Svg  # noqa: E402

OUT = REPO / "docs" / "src" / "assets" / "analysis"

DESCRIBE = ("inventory", "voltage levels", "connectivity", "service areas", "diversity",
            "operational", "load models", "provenance")
JUDGE = ("pre-flight", "schema", "completeness", "domain rules", "redundancy", "integrity",
         "specification", "benchmark")
REGIONAL = ("service areas", "provenance")


def box(s: Svg, x: float, y: float, w: float, h: float, title: str, lines=(), fill="none",
        dash=None) -> None:
    s.rect(x, y, w, h, fill=fill, rx=5, dash=dash)
    s.text(x + w / 2, y + 23, title, size=14, color=INK, anchor="middle", weight="bold")
    for i, line in enumerate(lines):
        s.text(x + w / 2, y + 46 + 19 * i, line, size=13, anchor="middle")


def step(s: Svg, x1: float, x2: float, y: float) -> None:
    s.line(x1, y, x2 - 8, y)
    s.arrow(x2 - 7, y, 0, color=INK)


def fig_flow() -> Svg:
    s = Svg(900, 400, "What analyze does with a network",
            "From left to right: the network is prepared as a copy, eight passes describe it, "
            "eight passes judge it, the findings are consolidated, and the report is returned. "
            "The configuration sets thresholds and options of the passes. Regional reference data, used "
            "only when a region or an earthing profile is set, enters two of the describing "
            "passes: service areas and provenance.")
    mid = 205
    box(s, 15, mid - 50, 120, 100, "network", ("dictionary", "or file"))
    box(s, 165, mid - 50, 135, 100, "prepare", ("a copy:", "one snapshot,", "terminal roles"))
    for x, title, passes in ((330, "describe", DESCRIBE), (510, "judge", JUDGE)):
        box(s, x, mid - 105, 150, 210, title)
        for i, name in enumerate(passes):
            marked = title == "describe" and name in REGIONAL
            if marked:
                s.rect(x + 14, mid - 74 + 21 * i, 122, 19, fill=CORE, stroke="none", rx=3)
            s.text(x + 75, mid - 60 + 21 * i, name, size=13, anchor="middle",
                   color=INK if marked else MUTE)
    box(s, 690, mid - 50, 90, 100, "gather", ("coverage,", "roll-up"))
    box(s, 810, mid - 50, 78, 100, "report", ("results,", "findings"))
    for x1, x2 in ((135, 165), (300, 330), (480, 510), (660, 690), (780, 810)):
        step(s, x1, x2, mid)
    # Side inputs.
    box(s, 330, 15, 330, 50, "configuration", ("thresholds and options",))
    for x in (405, 585):
        s.line(x, 65, x, 92)
        s.arrow(x, 93, 90, color=INK)
    box(s, 255, 340, 300, 52, "regional reference data",
        ("only with a region or an earthing profile",), dash="6 4")
    s.line(405, 340, 405, 318, dash="6 4")
    s.arrow(405, 317, 270, color=INK)
    return s


FIGURES = {"analysis_flow.svg": fig_flow}

if __name__ == "__main__":
    sys.exit(run_generator(__doc__, FIGURES, OUT))

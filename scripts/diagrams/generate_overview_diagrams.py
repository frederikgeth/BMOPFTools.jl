#!/usr/bin/env python3
"""Generate the overview figure of the documentation home page.

Writes ``docs/src/assets/overview/documentation_map.svg``: the order of the
documentation sections in a study, the way back from verification to case
review, and the optional branches.

    python3 scripts/diagrams/generate_overview_diagrams.py          # write
    python3 scripts/diagrams/generate_overview_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from figstyle import run_generator, INK, MUTE, PANEL, REPO, VAR, Svg  # noqa: E402

OUT = REPO / "docs" / "src" / "assets" / "overview"


def box(g: Svg, x, y, w, title, line, color=INK, dash=None) -> None:
    g.rect(x, y, w, 52, fill=PANEL, stroke=color, width=1.5, rx=5, dash=dash)
    g.text(x + w / 2, y + 22, title, size=14, color=INK, anchor="middle", weight="bold")
    g.text(x + w / 2, y + 41, line, size=12, anchor="middle")


def fig_documentation_map() -> Svg:
    g = Svg(760, 500, "Routes through the BMOPFTools documentation",
            "Five sections follow each other: getting started, network models and data, "
            "inspect and prepare cases, power flow and OPF studies, verify and diagnose "
            "results. An arrow leads from verification back to case preparation. Dashed "
            "arrows lead from network models and from studies to advanced formulations "
            "and numerics, and from verification to automation and integration. Reference "
            "and development supports every stage.")
    x, w, top, pitch = 70, 320, 20, 80
    steps = (("Getting started", "install, follow one bundled case"),
             ("Network models & data", "what the declarations mean"),
             ("Inspect & prepare cases", "read evidence, select changes, recheck"),
             ("Power flow & OPF studies", "ask a question, run the study"),
             ("Verify & diagnose results", "check the result against its case"))
    mid = [top + k * pitch + 26 for k in range(len(steps))]
    for k, (title, line) in enumerate(steps):
        box(g, x, top + k * pitch, w, title, line)
        if k:
            g.line(x + w / 2, top + k * pitch - 28, x + w / 2, top + k * pitch - 8)
            g.arrow(x + w / 2, top + k * pitch - 7, 90, color=INK)
    # back from verification to case preparation
    g.wire((x, mid[4]), (35, mid[4]), (35, mid[2]), (x - 8, mid[2]), color=VAR)
    g.arrow(x - 7, mid[2], 0, color=VAR)
    g.text(44, mid[3] + 42, "if the result questions the case", size=12, color=VAR)
    # optional branches
    xb, wb, bus_x = 470, 270, 430
    ya, yb = (mid[1] + mid[3]) / 2, mid[4]
    box(g, xb, ya - 26, wb, "Advanced formulations & numerics", "explain or extend the machinery",
        MUTE)
    box(g, xb, yb - 26, wb, "Automation & integration", "automate an established workflow",
        MUTE)
    for y in (mid[1], mid[3]):
        g.line(x + w, y, bus_x, y, color=MUTE, dash="5 4")
    g.line(bus_x, mid[1], bus_x, mid[3], color=MUTE, dash="5 4")
    g.line(bus_x, ya, xb - 8, ya, color=MUTE, dash="5 4")
    g.arrow(xb - 7, ya, 0, color=MUTE)
    g.line(x + w, yb, xb - 8, yb, color=MUTE, dash="5 4")
    g.arrow(xb - 7, yb, 0, color=MUTE)
    box(g, x, 428, xb + wb - x, "Reference & development",
        "API, Finding codes, contract domains, contributor guidance: at every stage")
    return g


FIGURES = {
    "documentation_map.svg": fig_documentation_map,
}


def main() -> int:
    return run_generator(__doc__, FIGURES, OUT)


if __name__ == "__main__":
    sys.exit(main())

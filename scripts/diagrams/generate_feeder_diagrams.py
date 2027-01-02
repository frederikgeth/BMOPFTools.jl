#!/usr/bin/env python3
"""Generate the feeder one-line and multi-wire diagrams of the guide pages.

Writes ``docs/src/assets/feeders/*.svg``:

* ``verification_g1.svg``: fixture G1 of the page "Validation": a four-wire
  feeder earthed only at the source, with a generator between phase a and the
  neutral at its end, and the two voltages that a limit there could bound.

    python3 scripts/diagrams/generate_feeder_diagrams.py          # write
    python3 scripts/diagrams/generate_feeder_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from figstyle import run_generator, CPAR, INK, MUTE, PANEL, PAR, REPO, VAR, Svg  # noqa: E402

OUT = REPO / "docs" / "src" / "assets" / "feeders"
OUTLINE = "#c4ccd4"


def bus(g: Svg, x: float, name: str, ys: dict) -> None:
    """A bus: a light outline around its terminals, which are not connected."""
    top, bottom = min(ys.values()), max(ys.values())
    g.rect(x - 16, top - 20, 32, bottom - top + 40, stroke=OUTLINE, rx=10)
    g.text(x, top - 30, name, size=13, color=INK, anchor="middle")
    for y in ys.values():
        g.circle(x, y, 4.2, fill=PANEL, stroke=INK, width=1.6)


def source(g: Svg, x: float, y: float, r: float = 15) -> None:
    """A generator symbol: a circle with a sine wave."""
    g.circle(x, y, r, fill=PANEL, stroke=INK, width=1.6)
    g.path(f"M {x - 8:g} {y:g} q 4 -8 8 0 q 4 8 8 0")


def span(g: Svg, x: float, y1: float, y2: float, color: str) -> None:
    """A voltage between two heights, as a double-headed arrow."""
    g.line(x, y1, x, y2, color=color, width=1.2)
    g.arrow(x, y1 + 6, -90, color=color, size=6)
    g.arrow(x, y2 - 6, 90, color=color, size=6)


def fig_verification_g1() -> Svg:
    g = Svg(800, 350, "The feeder of fixture G1",
            "A 230 V source feeds bus sourcebus. Four-wire line l1 runs to bus busm "
            "and line l2 to bus buse; each wire has impedance 0.4 + j0.15 ohm. The "
            "neutral is earthed at the source bus only. A three-phase generator der_m "
            "is connected at busm, with cost -3 and a limit of 9 kW per phase. A "
            "single-phase generator der_e, cost -1, is connected between phase a and "
            "the neutral at buse. Two arrows at buse mark the voltage from phase a to "
            "the neutral, which the limit vpn_max of 240 V bounds, and the voltage "
            "from phase a to earth. Loads on every phase at busm and buse are not "
            "drawn.")
    ys = {"a": 75, "b": 105, "c": 135, "n": 175}
    earth = 290
    xs, xm, xe = 130, 360, 590
    # conductors
    for name, y in ys.items():
        start = xs if name == "n" else 65
        g.line(start, y, xs, y)
        g.line(xs, y, xm, y)
        g.line(xm, y, xe, y)
        g.text(xs + 28, y - 5, name, size=12)
    g.line(65, ys["a"], 65, ys["c"])
    source(g, 50, 105)
    g.text(50, 150, "230 V", size=12, color=INK, anchor="middle")
    for x, name in ((xs, "sourcebus"), (xm, "busm"), (xe, "buse")):
        bus(g, x, name, ys)
    for x, name in (((xs + xm) / 2, "l1"), ((xm + xe) / 2, "l2")):
        g.text(x, 45, name, size=12, color=INK, anchor="middle")
        g.text(x, 62, r"$0.4 + j0.15\ \Omega$ per wire", size=11, color=CPAR, anchor="middle")
    # earth at the source neutral only
    g.line(xs, ys["n"] + 4.2, xs, earth)
    g.line(30, earth, 770, earth, width=1.8)
    for k in range(30):
        g.line(42 + 25 * k, earth, 34 + 25 * k, earth + 9, color=MUTE, width=1.0)
    g.text(xs + 10, 245, "earthed here only", size=12)
    # der_m at busm
    g.line(xm, ys["n"] + 20, xm, 217)
    source(g, xm, 232)
    g.text(xm + 24, 230, "der_m, three-phase", size=12, color=INK)
    g.text(xm + 24, 246, "cost −3, limit 9 kW per phase", size=11, color=PAR)
    # der_e between phase a and the neutral at buse
    xg = 645
    g.wire((xe + 4.2, ys["a"]), (xg, ys["a"]), (xg, 110))
    source(g, xg, 125)
    g.wire((xg, 140), (xg, ys["n"]), (xe + 4.2, ys["n"]))
    g.text(xg + 7, 195, "der_e, a–n", size=12, color=INK, anchor="middle")
    g.text(xg + 7, 211, "cost −1", size=11, color=PAR, anchor="middle")
    # the two voltages
    xv, xw = 690, 745
    for x in (xv, xw):
        g.line(xg, ys["a"], x + 8, ys["a"], color=MUTE, width=1.0, dash="3 3")
    g.line(xg, ys["n"], xv + 8, ys["n"], color=MUTE, width=1.0, dash="3 3")
    span(g, xv, ys["a"], ys["n"], VAR)
    span(g, xw, ys["a"], earth, VAR)
    g.math(xv + 7, 130, "$|V_{an}|$", color=VAR, size=14)
    g.math(xw + 7, 215, "$|V_{a}|$", color=VAR, size=14)
    g.text(xv, 55, r"limit vpn_max: $|V_{an}| \le 240\ \mathrm{V}$", size=12, color=PAR,
           anchor="middle")
    g.text(400, 332, "loads on every phase at busm and buse are not drawn", size=12,
           anchor="middle")
    return g


FIGURES = {
    "verification_g1.svg": fig_verification_g1,
}


def main() -> int:
    return run_generator(__doc__, FIGURES, OUT)


if __name__ == "__main__":
    sys.exit(main())

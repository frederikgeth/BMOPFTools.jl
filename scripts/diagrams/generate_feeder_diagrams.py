#!/usr/bin/env python3
"""Generate the feeder one-line and multi-wire diagrams of the guide pages.

Writes ``docs/src/assets/feeders/*.svg``:

* ``verification_g1.svg``: fixture G1 of the page "Validation": a four-wire
  feeder earthed only at the source, with a generator between phase a and the
  neutral at its end, and the two voltages that a limit there could bound.
* ``case_anatomy.svg``: the bundled four-wire feeder of the page "Anatomy of a
  case", with each bus drawn as its terminals.
* ``three_grounds.svg``: the ground reference, the neutral conductor and the
  grounding electrode, on one feeder, for the grounding tutorial.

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


def bus(g: Svg, x: float, name: str, ys: dict, left: float = 16) -> None:
    """A bus: a light outline around its terminals, which are not connected.
    ``left`` widens the outline, to take in the taps of the devices there."""
    top, bottom = min(ys.values()), max(ys.values())
    g.rect(x - left, top - 20, left + 16, bottom - top + 40, stroke=OUTLINE, rx=10)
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


def fig_case_anatomy() -> Svg:
    g = Svg(800, 300, "The case read on this page",
            "A 10 kV grid source feeds bus mv with terminals a, b and c. A delta-wye "
            "transformer sub connects mv to bus lv0, which has terminals a, b, c and n; "
            "its neutral is grounded there only. Four-wire cable f1, 120 m, runs to bus "
            "lv1 and cable f2, 150 m, to bus lv2. A house connects between phase a and "
            "the neutral at lv1, and another between phase c and the neutral at lv2. "
            "The third house and the shop are not drawn.")
    ys = {"a": 70, "b": 100, "c": 130, "n": 170}
    mv = {k: ys[k] for k in "abc"}
    x0, xt1, xt2, x1, x2, x3 = 120, 175, 265, 320, 500, 690
    for name, y in mv.items():
        g.line(65, y, xt1, y)
        g.text(85, y - 5, name, size=12)
    g.line(65, ys["a"], 65, ys["c"])
    source(g, 50, 100)
    g.text(50, 145, "grid", size=12, color=INK, anchor="middle")
    for name, y in ys.items():
        g.line(xt2, y, x3, y)
        g.text(x3 + 24, y + 4, name, size=12)
    g.rect(xt1, 50, xt2 - xt1, 140, fill=PANEL, rx=4)
    g.xfmr_oneline((xt1 + xt2) / 2, 98, r=14)
    g.text((xt1 + xt2) / 2, 140, "sub", size=12, color=INK, anchor="middle")
    g.text((xt1 + xt2) / 2, 158, "delta-wye", size=12, anchor="middle")
    bus(g, x0, "mv", mv)
    for x, name, left in ((x1, "lv0", 16), (x2, "lv1", 46), (x3, "lv2", 46)):
        bus(g, x, name, ys, left)
    g.text((x1 + x2) / 2 - 15, 58, "f1, 120 m", size=12, color=INK, anchor="middle")
    g.text((x2 + x3) / 2 - 15, 58, "f2, 150 m", size=12, color=INK, anchor="middle")
    g.line(x1, ys["n"] + 4.2, x1, 212)
    g.ground(x1, 212)
    g.text(x1, 242, "neutral grounded here only", size=12, anchor="middle")
    for x, phase in ((x2 - 26, "a"), (x3 - 26, "c")):
        g.wire((x - 9, ys[phase]), (x - 9, 208))
        g.wire((x + 9, ys["n"]), (x + 9, 208))
        g.node(x - 9, ys[phase])
        g.node(x + 9, ys["n"])
        g.rect(x - 17, 208, 34, 28, fill=PANEL)
        g.text(x, 256, f"house, {phase}–n", size=12, color=INK, anchor="middle")
    return g


def fig_three_grounds() -> Svg:
    g = Svg(800, 300, "Three things called ground",
            "A phase conductor and a neutral conductor run above the earth, drawn as a "
            "hatched line and labeled 1, the ground reference at 0 V. The neutral "
            "conductor is labeled 2. At the source a direct link ties the neutral to "
            "earth, so its voltage there is exactly zero. At the load, a resistor "
            "labeled 3, the grounding electrode, ties it to earth. An arrow between "
            "neutral and earth marks the neutral-to-earth voltage U_n. The load "
            "connects phase to neutral.")
    yp, yn, ye = 60, 130, 250
    xs, xv, xr, xl = 130, 350, 560, 690
    g.line(50, yp, 740, yp)
    g.line(50, yn, 740, yn)
    g.text(50, yp - 9, "phase conductor", size=13, color=INK)
    g.text(50, yn - 9, "(2) neutral conductor", size=13, color=INK, weight="bold")
    g.line(40, ye, 750, ye, width=1.8)
    for k in range(29):
        g.line(52 + 25 * k, ye, 44 + 25 * k, ye + 9, color=MUTE, width=1.0)
    g.text(395, ye + 32, "(1) ground reference, 0 V", size=13, color=INK, weight="bold",
           anchor="middle")
    g.node(xs, yn)
    g.line(xs, yn, xs, ye)
    g.text(xs + 10, 186, "perfect grounding:", size=12)
    g.text(xs + 10, 203, "$U_n = 0$", size=12)
    g.node(xr, yn)
    g.zbox_v(xr, yn, ye, "", h=50)
    g.text(xr + 16, 186, "(3) grounding electrode", size=13, color=INK, weight="bold")
    g.text(xr + 16, 203, "an impedance to earth", size=12)
    span(g, xv, yn, ye, VAR)
    g.math(xv + 8, 186, "U_{n}", color=VAR, size=15)
    g.text(xv + 8, 205, "neutral-to-earth voltage", size=12)
    g.node(xl, yp)
    g.node(xl, yn)
    g.line(xl, yp, xl, 78)
    g.rect(xl - 11, 78, 22, 34, fill=PANEL)
    g.line(xl, 112, xl, yn)
    g.text(xl + 18, 99, "load", size=12, color=INK)
    return g


FIGURES = {
    "case_anatomy.svg": fig_case_anatomy,
    "three_grounds.svg": fig_three_grounds,
    "verification_g1.svg": fig_verification_g1,
}


def main() -> int:
    return run_generator(__doc__, FIGURES, OUT)


if __name__ == "__main__":
    sys.exit(main())

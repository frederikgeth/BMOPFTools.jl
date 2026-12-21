#!/usr/bin/env python3
"""Generate the figures of the section "The size of an earth tie".

Writes ``docs/src/assets/earthing/*.svg``:

* ``earth_tie_measures.svg``: a neutral conductor with an electrode at the
  transformer and at two customers. It marks the two quantities the conductor
  ratio compares (an electrode and the conductor path to the nearest other
  earth) and the two paths a return current divides between.
* ``earth_tie_regimes.svg``: the three regimes of an earth point: several
  earths on one conductor (``multi``), earths on separate conductors of one
  island that devices join (``earth_return``), and one earth (``single``).
* ``neutral_earth_return.svg``: the figure of the section "A neutral tied to
  its source only through earth". Two feeders from a transformer star point:
  one whose neutral conductor is bonded to the star point, and one whose
  neutral is earthed only through electrodes, so the return current reaches
  the star point only through earth.

    python3 scripts/diagrams/generate_earthing_diagrams.py          # write
    python3 scripts/diagrams/generate_earthing_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from figstyle import run_generator, CPAR, INK, MUTE, PAR, REPO, VAR, Svg  # noqa: E402

OUT = REPO / "docs" / "src" / "assets" / "earthing"
GREEN = "#1a7f37"


def electrode(s: Svg, x: float, y: float, label: str, depth: float = 86) -> None:
    """An electrode from the conductor at (x, y) down to the earth symbol."""
    s.node(x, y)
    s.zbox_v(x, y, y + depth, label, color=PAR)
    s.ground(x, y + depth)


def fig_measures() -> Svg:
    s = Svg(800, 300, "Measures of an earth tie",
            "A neutral conductor from a transformer star point past two customers. "
            "Each of the three points has an electrode to earth. The electrode at the "
            "second customer is compared with the neutral conductor back to the first "
            "customer, the nearest other earth. A return current entering at a customer "
            "divides between the neutral conductor and the earth.")
    y = 110
    xs = (110, 360, 610)
    s.text(xs[0], 40, "transformer star point", anchor="middle")
    s.text(xs[1], 40, "customer 1", anchor="middle")
    s.text(xs[2], 40, "customer 2", anchor="middle")
    s.text(40, y + 5, "neutral", anchor="start")
    s.zbox_h(xs[0], xs[1], y, "Z_{1}")
    s.zbox_h(xs[1], xs[2], y, "Z_{2}")
    electrode(s, xs[0], y, "R_{0}")
    electrode(s, xs[1], y, "R_{1}")
    electrode(s, xs[2], y, "R_{2}")
    # the return current entering at customer 2 and its two paths
    s.line(xs[2], y - 52, xs[2], y - 30, color=VAR)
    s.arrow(xs[2], y - 26, 90, label="I", color=VAR, offset=(12, -4), anchor="start")
    s.path(f"M {xs[2] - 26} {y - 40} L {xs[1] + 40} {y - 40}", color=GREEN, width=1.4, dash="5 3")
    s.text((xs[1] + xs[2]) / 2 + 8, y - 48, "in the conductor", color=GREEN, anchor="middle", size=12)
    s.path(f"M {xs[2] + 62} {y + 20} L {xs[2] + 62} {y + 76}", color=GREEN, width=1.4, dash="5 3")
    s.text(xs[2] + 70, y + 52, "through earth", color=GREEN, size=12)
    s.text(360, 262, "conductor ratio of the electrode at customer 2:", anchor="end")
    s.math(368, 263, "$R_2 / |Z_2|$", color=INK, check=False)
    return s


def fig_regimes() -> Svg:
    s = Svg(720, 250, "Regimes of an earth point",
            "Three sketches. Multi: one conductor with two electrodes. Earth return: two "
            "separate conductors, each with one electrode, joined through a device, so the "
            "device current returns through earth. Single: one conductor with one electrode, "
            "which carries no current.")
    y = 90
    # multi
    s.text(120, 34, "multi", anchor="middle", weight="bold", color=INK)
    s.line(50, y, 190, y)
    electrode(s, 70, y, "", depth=70)
    electrode(s, 170, y, "", depth=70)
    s.text(120, 214, "the conductor parallels", anchor="middle", size=12)
    s.text(120, 230, "the earth path", anchor="middle", size=12)
    # earth return
    s.text(360, 34, "earth return", anchor="middle", weight="bold", color=INK)
    s.line(280, y, 330, y)
    s.line(390, y, 440, y)
    s.rect(330, y - 12, 60, 24, fill="#ffffff")
    s.text(360, y + 4, "device", anchor="middle", size=11)
    electrode(s, 295, y, "", depth=70)
    electrode(s, 425, y, "", depth=70)
    s.text(360, 214, "the device current", anchor="middle", size=12)
    s.text(360, 230, "returns through earth", anchor="middle", size=12)
    # single
    s.text(600, 34, "single", anchor="middle", weight="bold", color=INK)
    s.line(530, y, 670, y)
    electrode(s, 600, y, "", depth=70)
    s.text(600, 214, "no current: the value", anchor="middle", size=12)
    s.text(600, 230, "changes no solution", anchor="middle", size=12)
    return s


def _feeder(s: Svg, x0: float, y: float, bonded: bool) -> None:
    """A star point at x0 and a neutral past two customers, 300 px wide."""
    xs = (x0 + 90, x0 + 180, x0 + 270)
    s.xfmr_oneline(x0, y - 70)
    s.text(x0, y - 98, "transformer", anchor="middle", size=12)
    s.line(x0, y - 57, x0, y)
    s.node(x0, y)
    s.text(x0 - 10, y + 4, "star point", anchor="end", size=12)
    s.ground(x0, y + 36)
    s.line(x0, y, x0, y + 36)
    if bonded:
        s.line(x0, y, xs[2], y)
    else:
        s.line(xs[0] - 34, y, xs[2], y)
        s.text((x0 + xs[0] - 34) / 2, y - 8, "no bond", anchor="middle", size=11, color=PAR)
    for k, x in enumerate(xs):
        electrode(s, x, y, "R_{%d}" % k, depth=56)
    s.text(xs[2] + 10, y + 4, "neutral", size=12)
    # return current entering at the far customer
    s.line(xs[2], y - 44, xs[2], y - 22, color=VAR)
    s.arrow(xs[2], y - 18, 90, label="I", color=VAR, offset=(12, -4), anchor="start")
    if bonded:
        s.path(f"M {xs[2] - 20} {y - 30} L {x0 + 14} {y - 30}", color=GREEN, width=1.4, dash="5 3")
        s.arrow(x0 + 14, y - 30, 180, color=GREEN, size=5)
        s.text((x0 + xs[2]) / 2, y - 38, "most returns in the neutral", color=GREEN,
               anchor="middle", size=12)
    else:
        yg = y + 96
        s.path(f"M {xs[2] + 16} {y + 72} L {xs[2] + 16} {yg} L {x0 + 16} {yg} L {x0 + 16} {y + 50}",
               color=GREEN, width=1.4, dash="5 3")
        s.arrow(x0 + 16, y + 52, 270, color=GREEN, size=5)
        s.text((x0 + xs[2]) / 2, yg + 22, "all of it returns through earth", color=GREEN,
               anchor="middle", size=12)


def fig_earth_return_only() -> Svg:
    s = Svg(820, 285, "A neutral tied to its source only through earth",
            "Two feeders from a transformer star point that is earthed. On the left the "
            "neutral conductor is bonded to the star point, so a customer's return current "
            "flows back mostly in the neutral. On the right the neutral conductor is not "
            "bonded to the star point and is earthed only through electrodes R0, R1 and R2, "
            "so all of the return current passes through earth to reach the star point.")
    s.text(200, 26, "bonded: the neutral is tied to its source", anchor="middle",
           weight="bold", color=INK)
    s.text(620, 26, "not bonded: the return reaches it only through earth", anchor="middle",
           weight="bold", color=INK)
    _feeder(s, 70, 150, bonded=True)
    _feeder(s, 490, 150, bonded=False)
    return s


FIGURES = {
    "earth_tie_measures.svg": fig_measures,
    "earth_tie_regimes.svg": fig_regimes,
    "neutral_earth_return.svg": fig_earth_return_only,
}


def main() -> int:
    return run_generator(__doc__, FIGURES, OUT)


if __name__ == "__main__":
    sys.exit(main())

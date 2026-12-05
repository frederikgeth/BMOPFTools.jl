#!/usr/bin/env python3
"""Generate the DC-network specification diagrams (staged pages).

Writes every figure used by ``docs/src/spec/dc/*.md`` to
``docs/src/spec/dc/assets/``. The drawing primitives, palette and label markup
are those of ``generate_transformer_diagrams.py`` in this directory, so the
figures read like the transformer and inverter-based-resource figures:

* a conductor is a line with a resistance box, a device port a box across two
  rails;
* label colors follow the notation page: blue for variables, red for real
  parameters.

Only the Python standard library is needed. Run from anywhere:

    python3 scripts/diagrams/generate_dc_diagrams.py          # write
    python3 scripts/diagrams/generate_dc_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from generate_transformer_diagrams import INK, MUTE, PANEL, PAR, REPO, VAR, Svg  # noqa: E402

OUT = REPO / "docs" / "src" / "spec" / "dc" / "assets"


def _device(g: Svg, x, ytop, ybot, label, w=30, h=34):
    """A device port: a box on a vertical branch between two rails."""
    cy = (ytop + ybot) / 2
    g.line(x, ytop, x, cy - h / 2)
    g.line(x, cy + h / 2, x, ybot)
    g.rect(x - w / 2, cy - h / 2, w, h, fill=PANEL)
    g.text(x, cy + 4, label, size=11, color=INK, anchor="middle")


def fig_bus_arrangements() -> Svg:
    g = Svg(780, 300, "DC bus arrangements",
            "A single pole whose devices return through earth; a pole with a "
            "metallic return conductor grounded at one end; and a bipole with "
            "a positive pole, a negative pole and a metallic return.")
    # Single pole, earth return ---------------------------------------------
    g.text(120, 30, "one terminal", size=14, color=INK, anchor="middle", weight="bold")
    g.text(120, 48, "earth return", size=12, anchor="middle")
    g.zbox_h(50, 190, 100, "R_{1}", color=PAR)
    g.terminal(50, 100, "p")
    g.terminal(190, 100, "p", side="right")
    g.arrow(78, 100, 0, label="I_{1}", offset=(0, -10))
    _device(g, 190, 104, 200, "load")
    g.ground(190, 200)
    g.line(50, 104, 50, 200, dash="4 3", color=MUTE)
    g.ground(50, 200, color=MUTE)
    g.text(120, 250, "port [p]: the second", size=12, anchor="middle")
    g.text(120, 266, "side is earth", size=12, anchor="middle")
    # Pole and metallic return ----------------------------------------------
    g.text(385, 30, "two terminals", size=14, color=INK, anchor="middle", weight="bold")
    g.text(385, 48, "pole and metallic return", size=12, anchor="middle")
    g.zbox_h(310, 460, 100, "R_{1}", color=PAR)
    g.zbox_h(310, 460, 190, "R_{2}", color=PAR, label_above=False)
    g.terminal(310, 100, "p")
    g.terminal(310, 190, "m")
    g.terminal(460, 100, "p", side="right")
    g.terminal(460, 190, "m", side="right")
    g.arrow(338, 100, 0, label="I_{1}", offset=(0, -10))
    g.arrow(338, 190, 0, label="I_{2}", offset=(0, -10))
    g.line(310, 194, 310, 222)
    g.ground(310, 222)
    g.text(385, 250, "one grounding: no earth current", size=12, anchor="middle")
    g.math(385, 272, "I_{1} + I_{2} = 0", anchor="middle", size=14)
    # Bipole ------------------------------------------------------------------
    g.text(650, 30, "three terminals", size=14, color=INK, anchor="middle", weight="bold")
    g.text(650, 48, "bipole", size=12, anchor="middle")
    for y, name in ((90, "p"), (150, "m"), (210, "q")):
        g.zbox_h(580, 720, y, "", color=PAR)
        g.terminal(580, y, name)
        g.terminal(720, y, name, side="right")
    g.math(650, 74, "U_{p} > 0", anchor="middle", size=13)
    g.math(650, 238, "U_{q} < 0", anchor="middle", size=13)
    g.node(604, 150)
    g.line(604, 150, 604, 172)
    g.ground(604, 172)
    g.text(650, 262, "unbalance returns in m", size=12, anchor="middle")
    g.text(650, 278, "(and in earth, if grounded twice)", size=12, anchor="middle")
    return g


def fig_converter() -> Svg:
    g = Svg(780, 300, "AC/DC converter and droop law",
            "Left: a converter box between its AC coil, which injects power P "
            "into the AC bus, and its DC port, which draws the current I dc "
            "from the first DC terminal and returns it at the second. Right: "
            "the droop law against the port voltage taken in the direction of "
            "its setpoint (s is the sign of the setpoint), constant at the lower power limit below U lo, "
            "rising with slope one over k, flat in the dead band around the "
            "setpoint at the reference power, rising again and constant at "
            "the upper limit above U hi.")
    # Converter ---------------------------------------------------------------
    g.text(190, 30, "coupling", size=14, color=INK, anchor="middle", weight="bold")
    g.rect(150, 90, 80, 110, fill=PANEL, rx=4)
    g.text(172, 116, "AC", size=12, color=INK, anchor="middle")
    g.text(208, 186, "DC", size=12, color=INK, anchor="middle")
    g.line(150, 200, 230, 90, color=MUTE, width=1.0)
    # AC side
    g.line(60, 110, 150, 110)
    g.line(60, 180, 150, 180)
    g.terminal(60, 110, "a")
    g.terminal(60, 180, "n")
    g.arrow(108, 110, 180, label="J", offset=(0, -10))
    g.math(105, 152, "P = Re(V J*)", anchor="middle", size=13)
    # DC side
    g.line(230, 110, 320, 110)
    g.line(230, 180, 320, 180)
    g.terminal(320, 110, "p", side="right")
    g.terminal(320, 180, "q", side="right")
    g.arrow(272, 110, 180, label="I^{dc}", offset=(0, -10))
    g.polarity(300, 124, 168, "U^{dc}", side="left")
    g.math(190, 236, "U^{dc} I^{dc} = P", anchor="middle", size=15)
    g.text(190, 262, "drawn from the DC bus, injected into the AC bus", size=12,
           anchor="middle")
    # Droop -------------------------------------------------------------------
    g.text(590, 30, "droop", size=14, color=INK, anchor="middle", weight="bold")
    x0, x1, y0 = 440, 750, 160
    g.line(x0, y0, x1, y0, color=MUTE, width=1.2)
    g.arrow(x1, y0, 0, color=MUTE, size=5)
    g.line(x0, 262, x0, 52, color=MUTE, width=1.2)
    g.arrow(x0, 52, 270, color=MUTE, size=5)
    g.math(x1 + 4, y0 + 20, "s U^{dc}", anchor="end", size=14)
    g.math(x0 + 12, 64, "P", color=INK, anchor="start", size=14)
    xs = [490, 560, 620, 690]
    ylo, yref, yhi = 240, 130, 75
    g.wire((x0, ylo), (xs[0], ylo), (xs[1], yref), (xs[2], yref), (xs[3], yhi),
           (x1 - 12, yhi), color=VAR, width=2.4)
    for x, name, below in ((xs[0], "U^{lo}", True), (xs[3], "U^{hi}", True)):
        g.line(x, y0 - 4, x, y0 + 4, color=MUTE, width=1.2)
        g.math(x, y0 + 22 if below else y0 - 10, name, color=MUTE, anchor="middle", size=13)
    xm = (xs[1] + xs[2]) / 2
    g.line(xm, y0 - 4, xm, y0 + 4, color=MUTE, width=1.2)
    g.math(xm, y0 + 22, "s U^{set}", color=PAR, anchor="middle", size=13)
    g.line(xs[1], yref, xs[1], y0, color=MUTE, width=0.8, dash="3 3")
    g.line(xs[2], yref, xs[2], y0, color=MUTE, width=0.8, dash="3 3")
    g.math(xm, yref - 8, "2δ", color=PAR, anchor="middle", size=13)
    g.line(x0, yref, xs[1], yref, color=MUTE, width=0.8, dash="3 3")
    g.math(x0 - 6, yref + 5, "P^{ref}", color=PAR, anchor="end", size=13)
    g.math(x0 - 6, yhi + 5, "P^{hi}", color=PAR, anchor="end", size=13)
    g.math(x0 - 6, ylo + 5, "P^{lo}", color=PAR, anchor="end", size=13)
    g.line(x0, yhi, xs[3], yhi, color=MUTE, width=0.8, dash="3 3")
    g.text(668, 112, "slope", size=12, anchor="start")
    g.math(702, 112, "1/k", color=PAR, anchor="start", size=13)
    g.text(590, 288, "exports more to AC as the DC voltage rises", size=12,
           anchor="middle")
    return g


FIGURES = {
    "dc_bus_arrangements.svg": fig_bus_arrangements,
    "dc_converter.svg": fig_converter,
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

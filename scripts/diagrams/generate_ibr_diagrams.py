#!/usr/bin/env python3
"""Generate the inverter-based-resource specification diagrams (staged pages).

Writes every figure used by ``docs/src/spec/ibr/*.md`` to
``docs/src/spec/ibr/assets/``. The drawing primitives, palette and label markup
are those of ``generate_transformer_diagrams.py`` in this directory, so the two
sets of figures read alike:

* a coil is drawn as a controlled source between its positive terminal and its
  reference, with the arrow in the direction of positive coil current ``J``
  (leaving the device at the positive terminal);
* label colors follow the notation page: blue for complex variables, red for
  real parameters.

Only the Python standard library is needed. Run from anywhere:

    python3 scripts/diagrams/generate_ibr_diagrams.py          # write
    python3 scripts/diagrams/generate_ibr_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from generate_transformer_diagrams import INK, MUTE, PANEL, PAR, REPO, VAR, Svg  # noqa: E402

OUT = REPO / "docs" / "src" / "spec" / "ibr" / "assets"


def _source(g: Svg, x, ytop, ybot, label, up=True, label_side="right", cy=None):
    """A coil between two rails: a circle on a vertical branch, with the
    positive-current arrow inside and the coil-current label beside it."""
    cy, r = (ytop + ybot) / 2 if cy is None else cy, 15
    g.line(x, ytop, x, cy - r)
    g.line(x, cy + r, x, ybot)
    g.circle(x, cy, r, fill=PANEL, stroke=INK, width=1.6)
    g.line(x, cy + 8, x, cy - 8, color=VAR, width=1.6)
    g.arrow(x, cy - 5 if up else cy + 5, 270 if up else 90, size=5)
    g.node(x, ytop)
    g.node(x, ybot)
    if label_side == "right":
        g.math(x + r + 5, cy + 5, label, anchor="start", size=15)
    else:
        g.math(x - r - 5, cy + 5, label, anchor="end", size=15)


def fig_topologies() -> Svg:
    g = Svg(780, 300, "Converter topologies",
            "SINGLE_PHASE has one coil across two terminals. THREE_LEG has one "
            "coil per cyclic terminal pair. FOUR_LEG has one coil per phase, "
            "all returning to the neutral.")
    # SINGLE_PHASE ----------------------------------------------------------
    g.text(110, 34, "SINGLE_PHASE", size=14, color=INK, anchor="middle", weight="bold")
    g.line(50, 90, 150, 90)
    g.line(50, 210, 150, 210)
    g.terminal(50, 90, "p")
    g.terminal(50, 210, "q")
    _source(g, 150, 90, 210, "J_{1}")
    g.polarity(112, 105, 195, "V_{1}", side="left")
    g.arrow(92, 90, 180, label="I_{p}", offset=(0, -10))
    g.text(110, 262, "one coil, p → q", size=12, anchor="middle")
    # THREE_LEG -------------------------------------------------------------
    g.text(375, 34, "THREE_LEG", size=14, color=INK, anchor="middle", weight="bold")
    for y, name, x_end in ((80, "t_{1}", 480), (150, "t_{2}", 410), (220, "t_{3}", 480)):
        g.line(270, y, x_end, y)
        g.terminal(270, y, name)
    _source(g, 350, 80, 150, "J_{1}")
    _source(g, 410, 150, 220, "J_{2}")
    _source(g, 480, 80, 220, "J_{3}", up=False)
    g.arrow(308, 80, 180, label="I_{1}", offset=(0, -10))
    g.text(375, 262, "coil k: terminal k → terminal k+1, cyclically", size=12,
           anchor="middle")
    g.math(375, 282, "I_{k} = J_{k} − J_{k−1}", anchor="middle", size=14)
    # FOUR_LEG --------------------------------------------------------------
    g.text(655, 34, "FOUR_LEG", size=14, color=INK, anchor="middle", weight="bold")
    for y, name, x_end in ((70, "a", 620), (115, "b", 670), (160, "c", 720)):
        g.line(570, y, x_end, y)
        g.terminal(570, y, name)
    g.line(570, 225, 720, 225)
    g.terminal(570, 225, "n")
    _source(g, 620, 70, 225, "J_{a}", label_side="left", cy=193)
    _source(g, 670, 115, 225, "J_{b}", label_side="left", cy=193)
    _source(g, 720, 160, 225, "J_{c}", label_side="left", cy=193)
    g.text(655, 262, "coil k: phase k → neutral", size=12, anchor="middle")
    g.math(655, 282, "I_{n} = −(J_{a} + J_{b} + J_{c})", anchor="middle", size=14)
    return g


def _axes(g: Svg, x0, x1, y_axis, ytop, ybot, ylabel):
    g.line(x0, y_axis, x1, y_axis, color=MUTE, width=1.2)
    g.arrow(x1, y_axis, 0, color=MUTE, size=5)
    g.line(x0, ybot, x0, ytop, color=MUTE, width=1.2)
    g.arrow(x0, ytop, 270, color=MUTE, size=5)
    g.math(x1 + 4, y_axis + 20, "U^{mon}", anchor="end", size=14)
    g.math(x0 + 12, ytop + 12, ylabel, color=INK, anchor="start", size=14)


def fig_control_curves() -> Svg:
    g = Svg(780, 300, "Control functions",
            "The Volt-VAr function is constant at the injection limit below the "
            "first breakpoint, falls to zero at the second, stays zero to the "
            "third, falls to the absorption limit at the fourth and is "
            "constant beyond. The Volt-Watt function is constant at the high "
            "limit up to its first breakpoint, falls to the low limit at the "
            "second and is constant beyond.")
    # Volt-VAr --------------------------------------------------------------
    g.text(205, 30, "Volt-VAr", size=14, color=INK, anchor="middle", weight="bold")
    x0, x1, y0 = 50, 370, 150
    _axes(g, x0, x1, y0, 50, 265, "f^{VV}")
    xs, top, bot = [110, 170, 250, 310], 80, 240
    g.wire((x0, top), (xs[0], top), (xs[1], y0), (xs[2], y0), (xs[3], bot),
           (x1 - 12, bot), color=VAR, width=2.4)
    for k, x in enumerate(xs, start=1):
        g.line(x, y0 - 4, x, y0 + 4, color=MUTE, width=1.2)
        g.math(x, y0 + (22 if k < 3 else -10), f"U_{{{k}}}", color=PAR,
               anchor="middle", size=14)
    g.line(xs[0], top, xs[0], y0, color=MUTE, width=0.8, dash="3 3")
    g.line(xs[3], bot, xs[3], y0, color=MUTE, width=0.8, dash="3 3")
    g.math(x0 - 6, top + 5, "q^{inj}", color=PAR, anchor="end", size=14)
    g.math(x0 - 6, bot + 5, "q^{abs}", color=PAR, anchor="end", size=14)
    g.line(x0, bot, xs[3], bot, color=MUTE, width=0.8, dash="3 3")
    g.text(140, 66, "injects", size=11, anchor="middle")
    g.text(210, 140, "zero", size=11, anchor="middle")
    g.text(300, 258, "absorbs", size=11, anchor="middle")
    # Volt-Watt -------------------------------------------------------------
    g.text(590, 30, "Volt-Watt", size=14, color=INK, anchor="middle", weight="bold")
    x0, x1, y0 = 450, 750, 240
    _axes(g, x0, x1, y0, 50, 240, "f^{VW}")
    xs, top, bot = [570, 660], 90, 200
    g.wire((x0, top), (xs[0], top), (xs[1], bot), (x1 - 12, bot), color=VAR,
           width=2.4)
    for k, x in zip((5, 6), xs):
        g.line(x, y0 - 4, x, y0 + 4, color=MUTE, width=1.2)
        g.math(x, y0 + 22, f"U_{{{k}}}", color=PAR, anchor="middle", size=14)
        g.line(x, top if k == 5 else bot, x, y0, color=MUTE, width=0.8, dash="3 3")
    g.math(x0 - 6, top + 5, "p^{high}", color=PAR, anchor="end", size=14)
    g.math(x0 - 6, bot + 5, "p^{low}", color=PAR, anchor="end", size=14)
    g.line(x0, bot, xs[1], bot, color=MUTE, width=0.8, dash="3 3")
    g.text(600, 282, "a ceiling on active power, not a setpoint", size=12,
           anchor="middle")
    return g


FIGURES = {
    "ibr_topologies.svg": fig_topologies,
    "control_curves.svg": fig_control_curves,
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

#!/usr/bin/env python3
"""Generate the component model figures (bus, grounding, shunt, capacitor,
generator, switch).

Writes ``docs/src/spec/assets/components/*.svg`` for the component pages in
``docs/src/spec/``. The figures draw with the shared style of
``figstyle.py``: labels typeset by LaTeX, symbol colors from the notation page
(blue complex variables, black real variables, red real parameters, brown
complex parameters), and a plain white panel.

Only the Python standard library is needed. Run from anywhere:

    python3 scripts/diagrams/generate_component_diagrams.py          # write
    python3 scripts/diagrams/generate_component_diagrams.py --check  # verify

Each figure records the rule it must agree with (``FIGURE_CONTRACTS``); keep
the drawing and the page in step when changing either.
"""

from __future__ import annotations

import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from figstyle import (  # noqa: E402
    CPAR, INK, MUTE, PAR, REPO, VAR, Svg, run_generator,
)

OUT = REPO / "docs" / "src" / "spec" / "assets" / "components"


# ── Small symbols ─────────────────────────────────────────────────────────────
def cap_v(g: Svg, x, y1, y2, label=None, side="right"):
    """Vertical capacitor between (x,y1) and (x,y2)."""
    ym = (y1 + y2) / 2
    g.line(x, y1, x, ym - 5)
    g.line(x, ym + 5, x, y2)
    g.line(x - 13, ym - 5, x + 13, ym - 5, width=2.4)
    g.line(x - 13, ym + 5, x + 13, ym + 5, width=2.4)
    if label:
        if side == "right":
            g.math(x + 18, ym + 5, label, color=PAR, size=14)
        else:
            g.math(x - 18, ym + 5, label, color=PAR, size=14, anchor="end")


def cap_h(g: Svg, x1, x2, y, label=None):
    """Horizontal capacitor between (x1,y) and (x2,y)."""
    xm = (x1 + x2) / 2
    g.line(x1, y, xm - 5, y)
    g.line(xm + 5, y, x2, y)
    g.line(xm - 5, y - 13, xm - 5, y + 13, width=2.4)
    g.line(xm + 5, y - 13, xm + 5, y + 13, width=2.4)
    if label:
        g.math(xm, y - 18, label, color=PAR, size=14, anchor="middle")


def src_v(g: Svg, x, y1, y2, label=None, side="right"):
    """Vertical power-injection coil (a circle with a sine) between y1 and y2;
    its current enters at y1."""
    ym, r = (y1 + y2) / 2, 13
    g.line(x, y1, x, ym - r)
    g.line(x, ym + r, x, y2)
    g.circle(x, ym, r, fill="#ffffff", stroke=INK, width=1.6)
    g.path(f"M {x - 7:g} {ym:g} q 3.5 -7 7 0 t 7 0", width=1.4)
    if label:
        if side == "right":
            g.math(x + 19, ym + 5, label, color=VAR, size=14)
        else:
            g.math(x - 19, ym + 5, label, color=VAR, size=14, anchor="end")


def src_h(g: Svg, x1, x2, y, label=None):
    """Horizontal power-injection coil between (x1,y) and (x2,y)."""
    xm, r = (x1 + x2) / 2, 13
    g.line(x1, y, xm - r, y)
    g.line(xm + r, y, x2, y)
    g.circle(xm, y, r, fill="#ffffff", stroke=INK, width=1.6)
    g.path(f"M {xm - 7:g} {y:g} q 3.5 -7 7 0 t 7 0", width=1.4)
    if label:
        g.math(xm, y - 19, label, color=VAR, size=14, anchor="middle")


def earth_rail(g: Svg, x1, x2, y):
    g.line(x1, y, x2, y, width=2.4)
    g.text(x2 + 8, y + 4, "earth", size=12)


# ── Three connections (capacitor and generator) ───────────────────────────────
def three_connections(g: Svg, vertical, horizontal, labels, top=70):
    """WYE, DELTA and SINGLE_PHASE panels, each element drawn by ``vertical``
    (between a phase line and the neutral rail) or ``horizontal`` (between two
    terminal lines)."""
    lab = labels
    # WYE: phase k to the neutral rail
    g.text(130, 30, "WYE", size=13, color=INK, anchor="middle", weight="bold")
    xs = {"a": 50, "b": 110, "c": 170, "n": 230}
    for t, x in xs.items():
        g.terminal(x, top, t, side="top")
    for k, t in enumerate("abc", start=1):
        vertical(g, xs[t], top, 220, f"{lab}_{{{k}}}" if lab else None, side="right")
    g.wire((xs["a"], 220), (xs["n"], 220))
    g.line(xs["n"], top, xs["n"], 220)
    for t in "abc":
        g.node(xs[t], 220)
    g.node(xs["n"], 220)
    # DELTA: element k spans (k, k+1) cyclically
    g.text(400, 30, "DELTA", size=13, color=INK, anchor="middle", weight="bold")
    xd = {"a": 330, "b": 400, "c": 470}
    for t, x in xd.items():
        g.terminal(x, top, t, side="top")
    ys = {"ab": 120, "bc": 170, "ca": 225}
    g.line(xd["a"], top, xd["a"], ys["ca"])
    g.line(xd["b"], top, xd["b"], ys["bc"])
    g.line(xd["c"], top, xd["c"], ys["ca"])
    horizontal(g, xd["a"], xd["b"], ys["ab"], f"{lab}_{{1}}" if lab else None)
    horizontal(g, xd["b"], xd["c"], ys["bc"], f"{lab}_{{2}}" if lab else None)
    horizontal(g, xd["a"], xd["c"], ys["ca"], f"{lab}_{{3}}" if lab else None)
    for (p, q), y in (("ab", ys["ab"]), ("bc", ys["bc"]), ("ca", ys["ca"])):
        g.node(xd[p], y)
        g.node(xd[q], y)
    # SINGLE_PHASE: one element from the first terminal to the second
    g.text(640, 30, "SINGLE_PHASE", size=13, color=INK, anchor="middle", weight="bold")
    x1, x2 = 600, 680
    g.terminal(x1, top, "a", side="top")
    g.terminal(x2, top, "n", side="top")
    g.line(x1, top, x1, 150)
    g.line(x2, top, x2, 150)
    horizontal(g, x1, x2, 150, f"{lab}_{{1}}" if lab else None)
    g.node(x1, 150)
    g.node(x2, 150)
    g.text(640, 190, "first terminal to second:", size=12, anchor="middle")
    g.text(640, 207, "[a, n] or [a, b]", size=12, anchor="middle")


def fig_capacitor() -> Svg:
    g = Svg(760, 300, "Capacitor bank configurations",
            "A WYE bank has one element from each phase terminal to the neutral; "
            "a DELTA bank has one element per phase pair, element k spanning "
            "terminals k and k+1 cyclically; a SINGLE_PHASE bank has one element "
            "from its first terminal to its second. Element k has susceptance "
            "b_k = Q_k^rated / (V^nom)^2.")
    three_connections(g, cap_v, cap_h, "b")
    g.math(380, 278, "$b_{k} = Q^{\\text{rated}}_{k} / (V^{\\text{nom}})^{2}$",
           color=PAR, anchor="middle")
    return g


def fig_generator() -> Svg:
    g = Svg(760, 300, "Generator configurations",
            "A WYE generator has one coil from each phase terminal to the "
            "neutral; a DELTA generator has one coil per phase pair, the coil "
            "current entering at the first terminal of the pair; a SINGLE_PHASE "
            "generator has one coil from its first terminal to its second. The "
            "power box, apparent-power circle and current circle apply per coil.")
    three_connections(g, src_v, src_h, "S")
    g.text(380, 278, "one coil each: power box, apparent-power circle and current "
           "circle apply per coil", size=12, anchor="middle")
    return g


# ── Shunt ─────────────────────────────────────────────────────────────────────
def fig_shunt() -> Svg:
    g = Svg(560, 330, "Shunt",
            "A shunt connects terminals a, b, c and n of one bus to earth "
            "through an admittance matrix Y_s = G_s + jB_s, so its terminal "
            "currents are I_s = Y_s U with U the terminal voltages to earth.")
    ys = {"a": 60, "b": 105, "c": 150, "n": 195}
    xt, xb1, xb2 = 80, 250, 380
    for t, y in ys.items():
        g.terminal(xt, y, t, side="left")
        g.line(xt, y, xb1, y)
        g.arrow(xt + 70, y, 0, f"I_{{s,{t}}}", offset=(0, -9))
    g.rect(xb1, 40, xb2 - xb1, 175, fill="#ffffff")
    g.math((xb1 + xb2) / 2, 120, "$Y_{s} = G_{s} + jB_{s}$", color=CPAR,
           anchor="middle", size=15)
    g.text((xb1 + xb2) / 2, 145, "one row and column", size=12, anchor="middle")
    g.text((xb1 + xb2) / 2, 161, "per terminal", size=12, anchor="middle")
    g.line((xb1 + xb2) / 2, 215, (xb1 + xb2) / 2, 245)
    g.ground((xb1 + xb2) / 2, 245)
    g.math(315, 290, "$I_{s} = Y_{s}\\,U$", color=VAR, anchor="middle")
    g.text(315, 312, "U: terminal voltages to earth", size=12, anchor="middle")
    return g


# ── Switch ────────────────────────────────────────────────────────────────────
def _switch_panel(g: Svg, x0, closed: bool):
    xf, xt = x0 + 40, x0 + 250
    for k, (t, y) in enumerate((("a", 90), ("n", 160))):
        g.terminal(xf, y, t, side="left")
        g.terminal(xt, y, t, side="right")
        c1, c2 = x0 + 120, x0 + 170
        g.line(xf, y, c1, y)
        g.line(c2, y, xt, y)
        g.circle(c1, y, 3.2)
        g.circle(c2, y, 3.2)
        if closed:
            g.line(c1, y, c2, y, width=2.2)
            g.arrow(x0 + 80, y, 0, f"I_{{{t}}}", offset=(0, -9))
        else:
            g.line(c1, y, c2 - 4, y - 22, width=2.2)
    title = "closed" if closed else "open"
    g.text(x0 + 145, 40, title, size=13, color=INK, anchor="middle", weight="bold")
    if closed:
        g.math(x0 + 145, 215, "$U^{\\text{fr}}_{k} = U^{\\text{to}}_{k}$",
               color=VAR, anchor="middle")
        g.text(x0 + 145, 238, "current free, within its limits", size=12,
               anchor="middle")
    else:
        g.math(x0 + 145, 215, "$I_{k} = 0$", color=VAR, anchor="middle")
        g.text(x0 + 145, 238, "voltages not coupled", size=12, anchor="middle")


def fig_switch() -> Svg:
    g = Svg(640, 260, "Switch states",
            "A closed switch ties each from terminal to its to terminal, "
            "U^fr_k = U^to_k, with a free current within its limits; an open "
            "switch carries no current, I_k = 0, and does not couple the "
            "voltages.")
    _switch_panel(g, 10, closed=True)
    _switch_panel(g, 330, closed=False)
    return g


# ── Bus ───────────────────────────────────────────────────────────────────────
def fig_bus() -> Svg:
    g = Svg(760, 360, "Bus terminals, voltage bounds and KCL",
            "A bus with terminals a, b, c and n above earth. The currents from "
            "terminal a into its elements sum to zero (KCL). Four kinds of "
            "voltage bound: phase to ground |U_a|, phase to neutral |U_a - U_n| "
            "and phase to phase |U_a - U_b|, each with a minimum and a maximum, "
            "and neutral |U_n|, with a maximum only.")
    xb = 220
    ys = {"a": 70, "b": 130, "c": 190, "n": 250}
    yE = 315
    g.line(xb, ys["a"] - 25, xb, ys["n"] + 15, width=1.0, color=MUTE, dash="3 3")
    for t, y in ys.items():
        g.node(xb, y)
        g.math(xb - 12, y - 8, t, color=VAR, anchor="end", check=False)
    earth_rail(g, 60, 640, yE)
    # KCL at terminal a: each current flows from the bus into an element,
    # the notation page's direction for branch terminal currents.
    for dy, lab in ((-26, "I_{e_1,a}"), (0, "I_{e_2,a}"), (26, "I_{e_3,a}")):
        g.line(xb - 120, ys["a"] + dy, xb - 4, ys["a"], color=INK, width=1.2)
        g.arrow(xb - 64, ys["a"] + dy / 2, math.degrees(math.atan2(dy, -116)), None)
        g.math(xb - 126, ys["a"] + dy + 5, lab, color=VAR, size=13, anchor="end")
    g.math(xb - 100, ys["c"] + 10, "$\\sum_{e} I_{e,a} = 0$", color=VAR,
           anchor="middle")
    g.text(xb - 100, ys["c"] + 32, "KCL at every terminal", size=12, anchor="middle")
    # Bounds: a measurement line per bound kind
    def meas(x, y1, y2, tag):
        g.line(x, y1, x, y2, color=INK, width=1.1)
        g.line(x - 5, y1, x + 5, y1, color=INK, width=1.1)
        g.line(x - 5, y2, x + 5, y2, color=INK, width=1.1)
        g.line(xb, y1, x, y1, color=MUTE, width=0.8, dash="2 3")
        if y2 != yE:
            g.line(xb, y2, x, y2, color=MUTE, width=0.8, dash="2 3")
        g.text(x, y1 - 8, tag, size=12, color=INK, anchor="middle")
    meas(300, ys["a"], yE, "1")
    meas(350, ys["a"], ys["n"], "2")
    meas(400, ys["a"], ys["b"], "3")
    meas(450, ys["n"], yE, "4")
    legend = [("1", "phase to ground", "$|U_{a}|$"),
              ("2", "phase to neutral", "$|U_{a} - U_{n}|$"),
              ("3", "phase to phase", "$|U_{a} - U_{b}|$"),
              ("4", "neutral", "$|U_{n}|$")]
    for i, (tag, kind, expr) in enumerate(legend):
        y = 90 + 38 * i
        g.text(500, y, tag, size=12, color=INK)
        g.text(520, y, kind, size=12)
        g.math(625, y + 1, expr, color=VAR, size=14)
    g.text(500, 260, "1–3: a min and a max; 4: a max only", size=12)
    return g


# ── Grounding ─────────────────────────────────────────────────────────────────
def fig_grounding() -> Svg:
    g = Svg(780, 340, "How a neutral reaches earth",
            "Four cases. A floating neutral has no path to earth. A shunt "
            "connects the neutral to earth through an admittance. A perfectly "
            "grounded terminal is held at 0 V with a free earth current. A "
            "transformer winding neutral is grounded through y_n from "
            "r/x_neutral: absent fields mean no branch, an explicit zero a solid "
            "ground.")
    yt, yg = 80, 235
    cols = [100, 290, 480, 680]
    titles = ["floating", "shunt to earth", "perfectly grounded",
              "transformer neutral"]
    for x, t in zip(cols, titles):
        g.text(x, 34, t, size=13, color=INK, anchor="middle", weight="bold")
    # floating
    x = cols[0]
    g.terminal(x, yt, "n", side="left")
    g.line(x, yt, x, yt + 50)
    g.ground(x, yg)
    g.text(x, yg + 40, "no path to earth", size=12, anchor="middle")
    # shunt
    x = cols[1]
    g.terminal(x, yt, "n", side="left")
    g.zbox_v(x, yt, yg, "Y_{s}", h=46, color=CPAR)
    g.ground(x, yg)
    g.text(x, yg + 40, "a shunt from n to earth", size=12, anchor="middle")
    # perfectly grounded
    x = cols[2]
    g.terminal(x, yt, "n", side="left")
    g.line(x, yt, x, yg)
    g.arrow(x, (yt + yg) / 2, 90, "I^{gnd}", offset=(14, 5), anchor="start")
    g.ground(x, yg)
    g.math(x + 14, yt + 5, "$U_{n} = 0$", color=VAR, size=14)
    g.text(x, yg + 40, "perfectly_grounded_terminals", size=12, anchor="middle",
           font="mono")
    # transformer winding neutral
    x = cols[3]
    g.coil_v(x - 40, yt - 20, yt + 60, face=+1, bumps=3)
    g.line(x - 40, yt + 60, x, yt + 60)
    g.terminal(x, yt + 60, "n", side="right")
    g.zbox_v(x, yt + 60, yg, "y_{n}", h=40, color=CPAR, dash="5 3")
    g.ground(x, yg)
    g.text(x, yg + 36, "r_neutral_*, x_neutral_*", size=12, anchor="middle", font="mono")
    g.text(x, yg + 56, "absent: no branch", size=12, anchor="middle")
    g.text(x, yg + 74, "zero: solid ground", size=12, anchor="middle")
    return g


FIGURES = {
    "bus.svg": fig_bus,
    "grounding.svg": fig_grounding,
    "shunt.svg": fig_shunt,
    "capacitor.svg": fig_capacitor,
    "generator.svg": fig_generator,
    "switch.svg": fig_switch,
}

# The rule each drawing must agree with. Reviewers check these when either
# side changes; the strings are not executed.
FIGURE_CONTRACTS = {
    "capacitor.svg": "b_k = Q_k^rated / (V^nom)^2; DELTA element k spans (k, k+1) "
                     "cyclically; WYE elements return to the neutral.",
    "generator.svg": "SINGLE_PHASE: one coil from the first terminal to the "
                     "second; DELTA: one coil per phase pair; limits per coil.",
    "grounding.svg": "r/x_neutral absent: no branch; explicit zero: solid ground.",
    "shunt.svg": "I_s = Y_s U with U node-to-ground; earth is implicit.",
    "switch.svg": "closed: U^fr = U^to per conductor; open: I = 0.",
}


def main() -> int:
    return run_generator(__doc__, FIGURES, OUT)


if __name__ == "__main__":
    sys.exit(main())

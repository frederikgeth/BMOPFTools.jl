#!/usr/bin/env python3
"""Generate the figures of the technical note on multiconductor prices.

Writes every figure used by ``docs/src/dlmp_explained.md`` to
``docs/src/assets/prices/``. The drawing primitives, palette and label markup
are those of ``generate_transformer_diagrams.py`` in this directory: blue for
variables, red for real parameters, gray for annotations.

Only the Python standard library is needed. Run from anywhere:

    python3 scripts/diagrams/generate_price_diagrams.py          # write
    python3 scripts/diagrams/generate_price_diagrams.py --check  # verify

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
    CORE, INK, MUTE, OPT, PANEL, PAR, REPO, VAR, Svg)

OUT = REPO / "docs" / "src" / "assets" / "prices"
GOOD = "#1a7f37"   # a part that lowers the price
BAD = "#b3261e"    # a part that raises it


def _phasor(g: Svg, x0, y0, angle_deg, length, color=VAR, label=None,
            label_dx=0.0, label_dy=0.0, width=2.2, dash=None):
    """An arrow from (x0, y0) at ``angle_deg`` (counter-clockwise from +x)."""
    a = math.radians(angle_deg)
    x1, y1 = x0 + length * math.cos(a), y0 - length * math.sin(a)
    g.line(x0, y0, x1, y1, color=color, width=width, dash=dash)
    g.arrow(x1 - 4 * math.cos(a), y1 + 4 * math.sin(a), -angle_deg, color=color,
            size=6)
    if label:
        g.math(x1 + label_dx, y1 + label_dy, label, color=color, anchor="middle")
    return x1, y1


def _box(g: Svg, x, y, w, h, lines, fill=PANEL, stroke=INK, size=13,
         color=INK):
    g.rect(x, y, w, h, fill=fill, stroke=stroke, rx=6)
    n = len(lines)
    for k, s in enumerate(lines):
        g.text(x + w / 2, y + h / 2 + (k - (n - 1) / 2) * (size + 4) + size / 3,
               s, size=size, color=color, anchor="middle")


def _harrow(g: Svg, x1, x2, y, color=INK):
    g.line(x1, y, x2 - 6, y, color=color)
    g.arrow(x2 - 6, y, 0, color=color, size=6)


def _varrow(g: Svg, x, y1, y2, color=INK):
    g.line(x, y1, x, y2 - 6, color=color)
    g.arrow(x, y2 - 6, 90, color=color, size=6)


def fig_ports() -> Svg:
    g = Svg(640, 340, "Ports at one bus",
            "Terminals a, b, c and n of one bus above earth. A device or probe "
            "draws power across a terminal pair: a-n, a-b, a-earth. The price "
            "of a port, per kWh, is 1000 times the conjugate of the difference "
            "of the KCL duals divided by the port voltage. The n-earth port "
            "usually has too small a voltage for an assessed price.")
    xs = {"a": 120, "b": 220, "c": 320, "n": 420}
    ybus = 70
    for name, x in xs.items():
        g.line(x, ybus, x, 230, color=INK if name != "n" else MUTE)
        g.terminal(x, ybus, f"μ_{{{name}}}, U_{{{name}}}", side="top")
    g.line(80, 250, 520, 250, color=INK, width=2.2)
    g.text(530, 254, "earth", size=12)
    # ports
    def port(x1, x2, y, label, color=PAR, dash=None):
        g.wire((x1, y), (x2, y), color=color, dash=dash, width=2.0)
        g.circle(x1, y, 3, fill=color); g.circle(x2, y, 3, fill=color)
        g.text((x1 + x2) / 2, y - 7, label, size=12, color=color,
               anchor="middle")
    port(xs["a"], xs["n"], 120, "a-n (phase to neutral)")
    port(xs["a"], xs["b"], 165, "a-b (phase to phase)")
    g.wire((xs["a"] - 30, 205), (xs["a"] - 30, 250), color=PAR, width=2.0)
    g.wire((xs["a"] - 30, 205), (xs["a"], 205), color=PAR, width=2.0)
    g.circle(xs["a"], 205, 3, fill=PAR)
    g.text(xs["a"] - 36, 232, "a-earth", size=12, color=PAR, anchor="end")
    g.wire((xs["n"], 205), (xs["n"] + 30, 205), (xs["n"] + 30, 250),
           color=OPT, width=2.0, dash="5 4")
    g.circle(xs["n"], 205, 3, fill=OPT)
    g.text(xs["n"] + 38, 232, "n-earth: small voltage",
           size=12, color=MUTE)
    g.math(40, 300, "π_{P} + jπ_{Q} = 1000 × ((μ_{x} − μ_{y}) / (U_{x} − U_{y}))^{*}",
           color=VAR, size=16)
    g.text(40, 324, "μ in currency/h per A, U in V, π per kWh; one formula for "
           "every port x-y; earth has μ = 0 and U = 0", size=12)
    return g


def fig_decomposition() -> Svg:
    g = Svg(760, 400, "How a price is decomposed",
            "Left: the price is the change of the optimal cost when a small "
            "withdrawal is added at a port and the OPF is solved again, with "
            "everything free to respond. Right: the parts hold the dispatch "
            "where the optimizer left it, so the network responds as a power "
            "flow; each part is a multiplier times that response, and the "
            "parts sum to the price.")
    # left panel
    g.rect(20, 20, 300, 360, fill="#f6f8fa", stroke="#d0d7de", rx=8)
    g.text(170, 46, "The price", size=15, color=INK, anchor="middle",
           weight="bold")
    _box(g, 45, 66, 250, 44, ["add dP + j dQ at one port"])
    _varrow(g, 170, 110, 136)
    _box(g, 45, 136, 250, 64, ["solve the OPF again:", "dispatch, voltages, flows",
                               "all move"])
    _varrow(g, 170, 200, 226)
    _box(g, 45, 226, 250, 44, ["read the change of the optimal cost"])
    _varrow(g, 170, 270, 296)
    _box(g, 45, 296, 250, 44, ["dJ* = π_P dP + π_Q dQ"], stroke=VAR, color=VAR)
    g.text(170, 374, "a property of the optimum; no convention",
           size=11, anchor="middle")
    # right panel
    g.rect(340, 20, 400, 360, fill="#f6f8fa", stroke="#d0d7de", rx=8)
    g.text(540, 46, "The parts", size=15, color=INK, anchor="middle",
           weight="bold")
    _box(g, 365, 66, 350, 44, ["add dP + j dQ; hold generators, IBRs, taps"])
    _varrow(g, 540, 110, 130)
    _box(g, 365, 130, 350, 44, ["power-flow response: dU, dI, d(losses)"])
    rows = [
        ("tariff × extra supply", "energy + loss + demand", INK),
        ("−η · dg over voltage-limit rows", "voltage", INK),
        ("−η · dg over rating rows", "congestion", INK),
        ("−η · dg − z · dx, device rows and bounds", "device", INK),
    ]
    y = 190
    for left, right, color in rows:
        g.text(380, y + 14, left, size=12.5, color=color)
        g.text(700, y + 14, right, size=12.5, color=MUTE, anchor="end")
        g.line(380, y + 24, 700, y + 24, color="#d0d7de", width=1)
        y += 32
    _box(g, 365, 322, 350, 30, ["Σ parts = price (exactly)"],
         stroke=VAR, color=VAR)
    g.text(540, 374,"how the total is shared depends on what is held",
           size=11, anchor="middle")
    return g


def fig_neutral_cancellation() -> Svg:
    g = Svg(560, 250, "Neutral current cancellation",
            "Phase a carries a current I_a. A small current dI_b drawn on phase "
            "b lags by 120 degrees. The neutral carries the sum, which is "
            "shorter than I_a, so the neutral loss falls although power still "
            "flows from the source to the load on both phases.")
    cx, cy = 90, 50
    g.line(cx - 30, cy, cx + 360, cy, color="#d0d7de", width=1)
    L = 300
    _phasor(g, cx, cy, 0, L, color=VAR, label="I_{a}", label_dy=-10)
    x1, y1 = cx + L, cy
    small = 110
    x2, y2 = _phasor(g, x1, y1, -120, small, color=PAR,
                     label="dI_{b}", label_dx=-22, label_dy=8)
    g.line(cx, cy, x2, y2, color=GOOD, width=2.4)
    ang = math.degrees(math.atan2(-(y2 - cy), x2 - cx))
    g.arrow(x2 - 4 * math.cos(math.radians(ang)),
            y2 + 4 * math.sin(math.radians(ang)), -ang, color=GOOD, size=6)
    g.math((cx + x2) / 2 - 40, (cy + y2) / 2 + 30, "I_{n} = I_{a} + dI_{b}",
           color=GOOD)
    g.text(20, 212, "The neutral current is shorter than the phase-a current, "
           "so the neutral loss falls.", size=13, color=INK)
    g.text(20, 234, "The marginal loss of phase b is negative; no power flows "
           "backwards.", size=13, color=INK)
    return g


def fig_cross_phase() -> Svg:
    g = Svg(760, 370, "How one phase moves another",
            "Left: mutual reactance. Current on phase a drops a voltage "
            "minus j X_m I_a on phases b and c; it lengthens the phase-b "
            "voltage and shortens the phase-c one. Right: neutral shift. The "
            "floating neutral rises to r_n I_a, which shortens the a-n voltage "
            "and lengthens the b-n and c-n voltages.")
    # left: mutual reactance
    cx, cy, L = 190, 170, 120
    g.text(190, 30, "mutual reactance (earthed neutral)", size=13, color=INK,
           anchor="middle", weight="bold")
    _phasor(g, cx, cy, 0, L, color=MUTE, label="U_{a}", label_dx=16, label_dy=5)
    for ang, name, sign in ((-120, "b", +1), (120, "c", -1)):
        x1, y1 = _phasor(g, cx, cy, ang, L, color=MUTE)
        # −j Xm Ia points straight down in the drawing (angle −90°).
        x2, y2 = _phasor(g, x1, y1, -90, 34, color=PAR)
        g.line(cx, cy, x2, y2, color=BAD if sign > 0 else GOOD, width=2.4)
        g.math(x2 - 26, y2 + (4 if name == "b" else 10),
               f"U_{{{name}}}", color=BAD if sign > 0 else GOOD)
    g.math(cx - 50, cy + 128, "−jX_{m}I_{a}", color=PAR, size=14)
    g.text(190, 330, "phase b rises, phase c falls", size=13, color=INK,
           anchor="middle")
    # right: neutral shift
    cx, cy = 560, 170
    g.text(560, 30, "neutral shift (floating neutral)", size=13, color=INK,
           anchor="middle", weight="bold")
    g.circle(cx, cy, 3, fill=MUTE)
    sx = 30
    g.circle(cx + sx, cy, 4, fill=PAR)
    g.math(cx + sx + 4, cy + 22, "U_{n} = r_{n}I_{a}", color=PAR, size=14)
    for ang, name, grows in ((0, "a", False), (-120, "b", True), (120, "c", True)):
        a = math.radians(ang)
        tip = (cx + L * math.cos(a), cy - L * math.sin(a))
        g.line(cx, cy, tip[0], tip[1], color=MUTE, width=1.4, dash="4 3")
        color = BAD if grows else GOOD
        g.line(cx + sx, cy, tip[0], tip[1], color=color, width=2.4)
        g.circle(tip[0], tip[1], 3.5, fill=color)
        g.math(tip[0] + (14 if name == "a" else -18), tip[1] + (5 if name == "a" else (18 if name == "b" else -8)),
               f"U_{{{name}n}}", color=color)
    g.text(560, 330, "a-n falls, b-n and c-n rise", size=13, color=INK,
           anchor="middle")
    g.text(380, 354, "red: magnitude rises · green: magnitude falls · "
           "gray: before", size=12, anchor="middle")
    return g


def fig_feeder() -> Svg:
    g = Svg(760, 350, "The test feeder",
            "Each bus is drawn as four separate terminals a, b, c and n inside "
            "a light outline; the terminals are not connected to each other. "
            "An ideal 230 V three-phase source feeds terminals a, b and c of "
            "bus src, whose neutral is grounded. One four-conductor line, "
            "resistance r on each phase and r_n on the neutral, runs to bus "
            "b2. A load is connected between terminals a and n of b2. The "
            "neutral of b2 is connected to the source neutral through r_n and "
            "is grounded at b2 only in Case 3. Prices are read at four ports "
            "of b2: a-n, b-n, c-n and b-earth.")
    ys = {"a": 70, "b": 110, "c": 150, "n": 190}
    xsrc, xbus = 170, 480

    def bus(x, name):
        g.rect(x - 16, ys["a"] - 22, 32, ys["n"] - ys["a"] + 44,
               fill="none", stroke="#c4ccd4", rx=10)
        g.text(x, ys["a"] - 30, name, size=12, color=INK, anchor="middle")
        for t_name, y in ys.items():
            g.circle(x, y, 4.2, fill=PANEL, stroke=INK, width=1.6)

    # source
    g.rect(30, 54, 84, 112, fill=PANEL, stroke=INK, rx=6)
    g.text(72, 102, "230 V", size=13, color=INK, anchor="middle")
    g.text(72, 120, "0.30/kWh", size=12, color=PAR, anchor="middle")
    for name in ("a", "b", "c"):
        g.line(114, ys[name], xsrc - 4.2, ys[name])
    # source neutral grounded
    g.wire((xsrc - 4.2, ys["n"]), (xsrc - 40, ys["n"]), (xsrc - 40, 236))
    g.ground(xsrc - 40, 236)
    bus(xsrc, "src")
    # line: one impedance per conductor, terminal to terminal
    for name, y in ys.items():
        g.zbox_h(xsrc + 4.2, xbus - 4.2, y, "r_{n}" if name == "n" else "r",
                 w=50, h=14, color=PAR)
        g.text(xsrc + 24, y - 6, name, size=11, color=MUTE)
    bus(xbus, "b2")
    # load between a and n of b2
    xl = xbus + 60
    g.wire((xbus + 4.2, ys["a"]), (xl, ys["a"]), (xl, 102))
    g.rect(xl - 12, 102, 24, 56, fill=PANEL, stroke=INK)
    g.text(xl, 135, "P", size=13, color=INK, anchor="middle")
    g.wire((xl, 158), (xl, ys["n"]), (xbus + 4.2, ys["n"]))
    g.text(xl + 18, 134, "load a-n", size=12, color=INK)
    # optional ground of the b2 neutral
    xg = xbus + 26
    g.circle(xg, ys["n"], 2.6, fill=MUTE)
    g.line(xg, ys["n"], xg, 236, dash="4 3", color=MUTE)
    g.ground(xg, 236, color=MUTE)
    g.text(xg, 264, "neutral grounded at b2 in Case 3 only;", size=11,
           anchor="middle")
    g.text(xg, 279, "otherwise it floats, joined to the source neutral "
           "by the neutral conductor", size=11, anchor="middle")
    # probe ports
    xp = 650
    g.text(xp, 74, "prices read at", size=12, color=INK)
    for k, s in enumerate(["a-n", "b-n", "c-n", "b-earth"]):
        g.text(xp + 10, 96 + 20 * k, s, size=12, color=VAR)
    # what each case adds
    g.text(30, 312, "Baseline: P on every phase.  Case 1: P on phase a only.  "
           "Case 2: neutral rated 30 A, generator on a-n.", size=12, color=INK)
    g.text(30, 334, "Case 3: mutual reactance, grounded b2 neutral, PV and a "
           "245 V limit on b.  Case 4: PV and a 245 V limit on b-n.",
           size=12, color=INK)
    return g


FIGURES = {
    "feeder.svg": fig_feeder,
    "ports.svg": fig_ports,
    "decomposition.svg": fig_decomposition,
    "neutral_cancellation.svg": fig_neutral_cancellation,
    "cross_phase.svg": fig_cross_phase,
}


def build() -> dict[str, str]:
    return {name: fn().render() for name, fn in FIGURES.items()}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true",
                    help="fail if a committed figure is stale or missing")
    args = ap.parse_args()
    figs = build()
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

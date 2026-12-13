#!/usr/bin/env python3
"""Generate the transformer specification diagrams (staged pages).

Writes every figure used by ``docs/src/spec/transformers/*.md`` to
``docs/src/spec/transformers/assets/`` from the geometry defined below. The
figures share one visual language so they read as a set:

* coils are drawn with their bumps facing the core, and the dotted end of a
  coil is the end its EMF and current are referenced to;
* current arrows point **into the element** (the bus convention of the
  specification), and coil currents ``J`` are distinguished from terminal
  currents ``I``;
* label colors follow the notation page: blue for complex variables, red for
  real parameters, brown for complex parameters;
* every figure has an opaque white panel, so it reads in light and dark themes.

Only the Python standard library is needed. Run from anywhere:

    python3 scripts/diagrams/generate_transformer_diagrams.py          # write
    python3 scripts/diagrams/generate_transformer_diagrams.py --check  # verify

``--check`` exits non-zero when a committed SVG differs from what this script
produces, so stale figures fail review. Each figure also records the equation
it must agree with (``FIGURE_CONTRACTS``); keep the drawing and the equation in
step when changing either.
"""

from __future__ import annotations

import argparse
import math
import re
import sys
from pathlib import Path
from xml.sax.saxutils import escape

REPO = Path(__file__).resolve().parents[2]
OUT = REPO / "docs" / "src" / "spec" / "transformers" / "assets"

# ── Palette (notation colors, tuned for contrast on white) ────────────────────
INK = "#1f2328"        # wires, outlines
MUTE = "#57606a"       # captions, annotations
VAR = "#1a47c8"        # complex variable (blue)
PAR = "#b3261e"        # real parameter (red)
CPAR = "#8a4b0f"       # complex parameter (brown)
CORE = "#e8eaed"       # ideal-core fill
OPT = "#8c959f"        # optional element (dashed)
PANEL = "#ffffff"

MATH_FONT = "'STIX Two Math', 'Cambria Math', 'Times New Roman', Times, serif"
TEXT_FONT = "Helvetica, Arial, sans-serif"


# ── Minimal SVG builder ───────────────────────────────────────────────────────
class Svg:
    def __init__(self, w: float, h: float, title: str, desc: str):
        self.w, self.h = w, h
        self.title, self.desc = title, desc
        self.items: list[str] = []

    # primitives -------------------------------------------------------------
    def add(self, s: str) -> None:
        self.items.append(s)

    def line(self, x1, y1, x2, y2, color=INK, width=1.6, dash=None):
        d = f' stroke-dasharray="{dash}"' if dash else ""
        self.add(f'<line x1="{x1:g}" y1="{y1:g}" x2="{x2:g}" y2="{y2:g}" '
                 f'stroke="{color}" stroke-width="{width:g}"{d}/>')

    def wire(self, *pts, color=INK, width=1.6, dash=None):
        p = " ".join(f"{x:g},{y:g}" for x, y in pts)
        d = f' stroke-dasharray="{dash}"' if dash else ""
        self.add(f'<polyline points="{p}" fill="none" stroke="{color}" '
                 f'stroke-width="{width:g}" stroke-linejoin="round"{d}/>')

    def rect(self, x, y, w, h, fill="none", stroke=INK, width=1.6, rx=0, dash=None):
        d = f' stroke-dasharray="{dash}"' if dash else ""
        self.add(f'<rect x="{x:g}" y="{y:g}" width="{w:g}" height="{h:g}" '
                 f'rx="{rx:g}" fill="{fill}" stroke="{stroke}" '
                 f'stroke-width="{width:g}"{d}/>')

    def circle(self, x, y, r, fill=INK, stroke="none", width=1.4):
        self.add(f'<circle cx="{x:g}" cy="{y:g}" r="{r:g}" fill="{fill}" '
                 f'stroke="{stroke}" stroke-width="{width:g}"/>')

    def path(self, d, color=INK, width=1.6, fill="none", dash=None):
        ds = f' stroke-dasharray="{dash}"' if dash else ""
        self.add(f'<path d="{d}" fill="{fill}" stroke="{color}" '
                 f'stroke-width="{width:g}" stroke-linejoin="round"{ds}/>')

    def text(self, x, y, s, size=13, color=MUTE, anchor="start", weight="normal",
             italic=False, font=TEXT_FONT):
        st = ' font-style="italic"' if italic else ""
        self.add(f'<text x="{x:g}" y="{y:g}" font-family="{font}" '
                 f'font-size="{size:g}" fill="{color}" text-anchor="{anchor}" '
                 f'font-weight="{weight}"{st}>{escape(s)}</text>')

    def math(self, x, y, s, color=VAR, size=16, anchor="start"):
        """Math label with a tiny markup: ``X_{sub}`` and ``X^{sup}``.

        The leading run of each segment is italic (a symbol); subscripts and
        superscripts are upright (descriptive labels such as ``fr``)."""
        self.add(f'<text x="{x:g}" y="{y:g}" font-family="{MATH_FONT}" '
                 f'font-size="{size:g}" fill="{color}" text-anchor="{anchor}" '
                 f'xml:space="preserve">{_math_tspans(s, size)}</text>')

    # electrical symbols --------------------------------------------------------
    def node(self, x, y):
        self.circle(x, y, 3.0)

    def terminal(self, x, y, label, side="left", color=VAR):
        self.circle(x, y, 4.2, fill=PANEL, stroke=INK, width=1.6)
        if side == "left":
            self.math(x - 10, y + 5, label, color=color, anchor="end")
        elif side == "right":
            self.math(x + 10, y + 5, label, color=color, anchor="start")
        elif side == "top":
            self.math(x, y - 11, label, color=color, anchor="middle")
        else:
            self.math(x, y + 22, label, color=color, anchor="middle")

    def zbox_h(self, x1, x2, y, label, w=46, h=16, color=CPAR, dash=None,
               label_above=True):
        cx = (x1 + x2) / 2
        self.line(x1, y, cx - w / 2, y, dash=dash)
        self.line(cx + w / 2, y, x2, y, dash=dash)
        self.rect(cx - w / 2, y - h / 2, w, h, fill=PANEL, dash=dash)
        ly = y - h / 2 - 7 if label_above else y + h / 2 + 18
        self.math(cx, ly, label, color=color, anchor="middle")

    def zbox_v(self, x, y1, y2, label, w=16, h=40, color=CPAR, dash=None,
               label_side="right"):
        cy = (y1 + y2) / 2
        self.line(x, y1, x, cy - h / 2, dash=dash)
        self.line(x, cy + h / 2, x, y2, dash=dash)
        self.rect(x - w / 2, cy - h / 2, w, h, fill=PANEL, dash=dash)
        if label_side == "right":
            self.math(x + w / 2 + 6, cy + 5, label, color=color, anchor="start")
        else:
            self.math(x - w / 2 - 6, cy + 5, label, color=color, anchor="end")

    def coil_v(self, x, y1, y2, face=+1, bumps=4, dot=None):
        """Vertical coil between (x,y1) and (x,y2); bumps bulge toward ``face``
        (+1 right, -1 left). ``dot`` is "top" or "bottom" (polarity mark)."""
        r = (y2 - y1) / (2 * bumps)
        sweep = 1 if face > 0 else 0
        d = f"M {x:g} {y1:g}"
        for i in range(bumps):
            d += f" A {r:g} {r:g} 0 0 {sweep} {x:g} {y1 + 2 * r * (i + 1):g}"
        self.path(d, width=1.8)
        if dot:
            dy = y1 + 7 if dot == "top" else y2 - 7
            self.circle(x - face * 10, dy, 3.4)

    def core(self, x, y1, y2, gap=8):
        self.rect(x - gap / 2, y1, gap, y2 - y1, fill=CORE, stroke=INK, width=1.2,
                  rx=2)

    def arrow(self, x, y, direction, label=None, color=VAR, offset=(0, -9),
              anchor="middle", size=7):
        """Filled arrowhead centred at (x,y) pointing ``direction`` (deg; 0 is
        +x, 90 is +y/down)."""
        a = math.radians(direction)
        ux, uy = math.cos(a), math.sin(a)
        px, py = -uy, ux
        tip = (x + ux * size, y + uy * size)
        b1 = (x - ux * size + px * size * 0.62, y - uy * size + py * size * 0.62)
        b2 = (x - ux * size - px * size * 0.62, y - uy * size - py * size * 0.62)
        self.add(f'<polygon points="{tip[0]:.2f},{tip[1]:.2f} {b1[0]:.2f},'
                 f'{b1[1]:.2f} {b2[0]:.2f},{b2[1]:.2f}" fill="{color}"/>')
        if label:
            self.math(x + offset[0], y + offset[1], label, color=color,
                      anchor=anchor)

    def polarity(self, x, ytop, ybot, label, side="left", color=VAR):
        """+/− marks at a coil or terminal pair, with the voltage label."""
        self.text(x, ytop + 5, "+", size=16, color=color, anchor="middle")
        self.text(x, ybot + 5, "−", size=16, color=color, anchor="middle")
        ym = (ytop + ybot) / 2 + 5
        if side == "left":
            self.math(x - 8, ym, label, color=color, anchor="end")
        elif side == "right":
            self.math(x + 8, ym, label, color=color, anchor="start")
        else:
            self.math(x, ym, label, color=color, anchor="middle")

    def ground(self, x, y, color=INK, dash=None):
        self.line(x - 11, y, x + 11, y, color=color, width=1.8)
        self.line(x - 7, y + 4.5, x + 7, y + 4.5, color=color, width=1.6)
        self.line(x - 3, y + 9, x + 3, y + 9, color=color, width=1.4)

    def xfmr_oneline(self, cx, cy, r=13, label=None, color=INK):
        self.add(f'<circle cx="{cx - r * 0.6:g}" cy="{cy:g}" r="{r:g}" fill="none" '
                 f'stroke="{color}" stroke-width="1.6"/>')
        self.add(f'<circle cx="{cx + r * 0.6:g}" cy="{cy:g}" r="{r:g}" fill="none" '
                 f'stroke="{color}" stroke-width="1.6"/>')
        if label:
            self.math(cx, cy - r - 8, label, color=PAR, anchor="middle", size=14)

    # output ------------------------------------------------------------------
    def render(self) -> str:
        head = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {self.w:g} '
                f'{self.h:g}" width="{self.w:g}" height="{self.h:g}" role="img" '
                f'aria-labelledby="title desc">\n'
                f"  <title id=\"title\">{escape(self.title)}</title>\n"
                f"  <desc id=\"desc\">{escape(self.desc)}</desc>\n"
                f'  <rect x="0.5" y="0.5" width="{self.w - 1:g}" height="{self.h - 1:g}" '
                f'rx="8" fill="{PANEL}" stroke="#d0d7de"/>\n')
        body = "".join(f"  {s}\n" for s in self.items)
        return head + body + "</svg>\n"


def _math_tspans(s: str, size: float) -> str:
    """Translate ``A_{b}^{c}`` markup into tspans (sub/sup shifted with dy)."""
    out, i, base_italic = [], 0, True
    small = size * 0.7
    shift = 0.0
    prev_script_width = None      # width of an immediately preceding script
    while i < len(s):
        ch = s[i]
        if ch in "_^" and i + 1 < len(s) and s[i + 1] == "{":
            j = s.index("}", i)
            content = s[i + 2:j]
            target = size * 0.3 if ch == "_" else -size * 0.42
            dy = target - shift
            # Stack a sub/superscript pair: move back over the first script.
            dx = f' dx="{-prev_script_width:.2f}"' if prev_script_width else ""
            out.append(f'<tspan{dx} dy="{dy:.2f}" font-size="{small:.1f}" '
                       f'font-style="normal">{escape(content)}</tspan>')
            shift = target
            prev_script_width = None if prev_script_width else 0.5 * small * len(content)
            i = j + 1
            continue
        prev_script_width = None
        # plain run up to the next markup character
        j = i
        while j < len(s) and not (s[j] in "_^" and j + 1 < len(s) and s[j + 1] == "{"):
            j += 1
        run = s[i:j]
        dy = -shift
        # Latin letters are italic symbols; digits, operators, Greek capitals
        # (Σ, Δ, Φ) and punctuation stay upright.
        for k, tok in enumerate(re.findall(r"[A-Za-z]+|[^A-Za-z]+", run)):
            italic = base_italic and tok[0].isascii() and tok[0].isalpha()
            style = "italic" if italic else "normal"
            dys = f' dy="{dy:.2f}"' if k == 0 and abs(dy) > 1e-9 else ""
            out.append(f'<tspan{dys} font-size="{size:g}" font-style="{style}">'
                       f"{escape(tok)}</tspan>")
        shift = 0.0
        i = j
    return "".join(out)


# ── Reusable sub-drawings ─────────────────────────────────────────────────────
def winding_pair(g: Svg, *, x0=60, x1=640, ytop=80, ybot=240, xc=None,
                 left=("p", "q"), right=("p", "q"), zfr="Z^{fr}", zto="Z^{to}",
                 shunt="right", shunt_label="Y_{0}", yn=False, labels=True, jfr="J^{fr}", jto="J^{to}",
                 efr="E^{fr}", eto="E^{to}", vfr="V^{fr}", vto="V^{to}",
                 ifr="I^{fr}", ito="I^{to}", ratio="N : 1", bumps=4):
    """A dressed winding pair: series leakage on each coil about an ideal core,
    the no-load shunt across the terminal side of one coil, optional neutral
    grounding. Used by the single-phase and per-leg Yd/Dy figures."""
    xc = (x0 + x1) / 2 if xc is None else xc
    cl, cr = xc - 34, xc + 34                    # coil base lines
    g.core(xc, ytop - 6, ybot + 6)
    g.coil_v(cl, ytop, ybot, face=+1, bumps=bumps, dot="top")
    g.coil_v(cr, ytop, ybot, face=-1, bumps=bumps, dot="top")
    if ratio:
        g.math(xc, ytop - 18, ratio, color=PAR, anchor="middle", size=15)
    # left side: terminal p → Z^fr → coil top; terminal q → coil bottom
    zl1, zl2 = (x0 + 110 if shunt == "left" else x0 + 70), cl - 40
    if zfr:
        g.zbox_h(zl1, zl2, ytop, zfr)
    else:
        g.line(zl1, ytop, zl2, ytop)
    g.line(x0, ytop, zl1, ytop)
    g.line(zl2, ytop, cl, ytop)
    g.line(x0, ybot, cl, ybot)
    g.terminal(x0, ytop, left[0], side="left")
    g.terminal(x0, ybot, left[1], side="left")
    # right side: coil top → Z^to → shunt node → terminal
    zr1, zr2 = cr + 40, x1 - 120
    xs = x1 - 70                                  # shunt column
    g.line(cr, ytop, zr1, ytop)
    if zto:
        g.zbox_h(zr1, zr2, ytop, zto)
    else:
        g.line(zr1, ytop, zr2, ytop)
    g.line(zr2, ytop, x1, ytop)
    g.line(cr, ybot, x1, ybot)
    g.terminal(x1, ytop, right[0], side="right")
    g.terminal(x1, ybot, right[1], side="right")
    if shunt == "right":
        g.zbox_v(xs, ytop, ybot, shunt_label, label_side="left")
        g.node(xs, ytop)
        g.node(xs, ybot)
    elif shunt == "left":
        xsl = x0 + 84
        g.zbox_v(xsl, ytop, ybot, shunt_label, label_side="right")
        g.node(xsl, ytop)
        g.node(xsl, ybot)
    if yn:
        for xg, lab in ((x0 + 22, "y_{n}"), (x1 - 22, "y_{n}")):
            g.node(xg, ybot)
            g.zbox_v(xg, ybot, ybot + 62, lab, h=26, color=CPAR, dash="5 3",
                     label_side="right" if xg < xc else "left")
            g.ground(xg, ybot + 62)
    if not labels:
        return
    # currents: terminal currents I at the terminals, coil currents J at coils
    g.arrow(x0 + 34, ytop, 0, ifr, offset=(0, -10))
    g.arrow(cl - 20, ytop, 0, jfr, offset=(0, -10))
    g.arrow(x1 - 30, ytop, 180, ito, offset=(0, -10))
    g.arrow(cr + 22, ytop, 180, jto, offset=(0, -10))
    # voltages
    g.polarity(x0 + 14, ytop + 22, ybot - 22, vfr, side="right")
    g.polarity(x1 - 14, ytop + 22, ybot - 22, vto, side="left")
    g.polarity(cl - 26, ytop + 34, ybot - 34, efr, side="left")
    g.polarity(cr + 26, ytop + 34, ybot - 34, eto, side="right")


def mini_pair(g: Svg, ox, oy, *, zfr=True, zto=True, y0=True, title=""):
    """Compact winding pair for the lossless-variant grid (no labels)."""
    w = 290
    xc = ox + w / 2
    yt, yb = oy + 46, oy + 136
    g.text(ox + w / 2, oy + 16, title, size=13, color=INK, anchor="middle",
           weight="bold")
    g.core(xc, yt - 4, yb + 4, gap=7)
    g.coil_v(xc - 26, yt, yb, face=+1, bumps=3, dot="top")
    g.coil_v(xc + 26, yt, yb, face=-1, bumps=3, dot="top")
    xl, xr = ox + 16, ox + w - 16
    if zfr:
        g.zbox_h(xl + 18, xc - 54, yt, "Z^{fr}", w=36, h=13)
    else:
        g.line(xl + 18, yt, xc - 54, yt)
    g.line(xl, yt, xl + 18, yt)
    g.line(xc - 54, yt, xc - 26, yt)
    g.line(xl, yb, xc - 26, yb)
    g.line(xc + 26, yt, xc + 54, yt)
    if zto:
        g.zbox_h(xc + 54, xr - 40, yt, "Z^{to}", w=36, h=13)
    else:
        g.line(xc + 54, yt, xr - 40, yt)
    g.line(xr - 40, yt, xr, yt)
    g.line(xc + 26, yb, xr, yb)
    if y0:
        g.zbox_v(xr - 22, yt, yb, "Y_{0}", w=13, h=30, label_side="left")
        g.node(xr - 22, yt)
        g.node(xr - 22, yb)
    for x in (xl, xr):
        g.circle(x, yt, 3.4, fill=PANEL, stroke=INK)
        g.circle(x, yb, 3.4, fill=PANEL, stroke=INK)


# ── Figures ───────────────────────────────────────────────────────────────────
def fig_ideal_pair() -> Svg:
    g = Svg(640, 300, "Ideal winding pair",
            "Two coils on an ideal core. Each coil has a dotted end; its EMF E is "
            "measured from the dotted end and its coil current J flows into the "
            "dotted end. E^fr/U^nom_fr equals E^to/U^nom_to and the ampere-turns "
            "U^nom_fr J^fr + U^nom_to J^to sum to zero.")
    xc, yt, yb = 320, 80, 230
    g.core(xc, yt - 6, yb + 6)
    g.coil_v(xc - 34, yt, yb, face=+1, dot="top")
    g.coil_v(xc + 34, yt, yb, face=-1, dot="top")
    g.math(xc, yt - 22, "U^{nom}_{fr} : U^{nom}_{to}", color=PAR, anchor="middle",
           size=15)
    g.wire((xc - 34, yt), (110, yt))
    g.wire((xc - 34, yb), (110, yb))
    g.wire((xc + 34, yt), (530, yt))
    g.wire((xc + 34, yb), (530, yb))
    for x, side in ((110, "left"), (530, "right")):
        g.circle(x, yt, 4.2, fill=PANEL, stroke=INK)
        g.circle(x, yb, 4.2, fill=PANEL, stroke=INK)
    g.arrow(180, yt, 0, "J^{fr}", offset=(0, -11))
    g.arrow(460, yt, 180, "J^{to}", offset=(0, -11))
    g.polarity(xc - 62, yt + 34, yb - 34, "E^{fr}", side="left")
    g.polarity(xc + 62, yt + 34, yb - 34, "E^{to}", side="right")
    g.text(xc, 282, "ideal core: no leakage, no magnetizing current",
           size=12, anchor="middle")
    return g


def fig_coil_incidence() -> Svg:
    g = Svg(720, 300, "Coil incidence: wye and delta coils",
            "Left: a wye coil spans phase terminal k and the neutral n; its coil "
            "current J_k enters at k and returns at n. Right: a delta coil spans "
            "phase terminals k and k'; terminal k collects J_k from its own coil "
            "and minus J of the coil that ends there.")
    # wye panel
    g.text(30, 30, "wye coil", size=13, color=INK, weight="bold")
    xk, xn = 70, 70
    g.wire((60, 80), (200, 80))
    g.wire((60, 220), (200, 220))
    g.terminal(60, 80, "k", side="left")
    g.terminal(60, 220, "n", side="left")
    g.coil_v(200, 80, 220, face=+1, bumps=4, dot="top")
    g.arrow(130, 80, 0, "J_{k}", offset=(0, -10))
    g.arrow(130, 220, 180, None)
    g.polarity(170, 108, 192, "V_{k}", side="left")
    g.math(250, 145, "V_{k} = U_{k} − U_{n}", anchor="start", size=15)
    g.math(250, 172, "I_{k} = J_{k},   I_{n} = −Σ_{k} J_{k}", anchor="start", size=15)
    del xk, xn
    # delta panel
    ox = 380
    g.text(ox + 10, 30, "delta coil", size=13, color=INK, weight="bold")
    rails = {"k": ox + 40, "k'": ox + 90, "k''": ox + 140}
    for lab, x in rails.items():
        g.line(x, 60, x, 250)
        g.terminal(x, 60, lab, side="top")
    # coil k spans k (dotted) → k'
    cx = ox + 230
    g.coil_v(cx, 110, 210, face=-1, bumps=3, dot="top")
    g.wire((rails["k"], 110), (cx, 110))
    g.node(rails["k"], 110)
    g.wire((cx, 210), (rails["k'"], 210))
    g.node(rails["k'"], 210)
    g.arrow(rails["k"] + 70, 110, 0, "J_{k}", offset=(0, -10))
    g.polarity(cx + 22, 128, 192, "V_{k}", side="right")
    g.math(ox + 10, 280, "V_{k} = U_{k} − U_{k'},   I_{k} = J_{k} − J_{k''}", size=15)
    return g


def fig_single_phase() -> Svg:
    g = Svg(700, 360, "Single-phase transformer equivalent circuit",
            "Series leakage Z^fr and Z^to on the two coils of an ideal winding "
            "pair. The no-load shunt Y_0 sits across the to-side terminals, outside "
            "Z^to, so the to-side terminal current is I^to = J^to + Y_0 V^to. "
            "Optional neutral grounding branches y_n are dashed.")
    winding_pair(g, x0=70, x1=630, ytop=80, ybot=240, yn=True,
                 left=("p", "q"), right=("p", "q"))
    g.text(350, 345, "dashed: optional neutral-grounding branches", size=12,
           anchor="middle")
    return g


def fig_single_phase_variants() -> Svg:
    g = Svg(640, 380, "Single-phase leakage placements and the lossless limit",
            "Four placements of the same equations: leakage on both coils, Gamma "
            "(all leakage on the from coil), reverse Gamma (all on the to coil), "
            "and the ideal pair with no leakage and no shunt.")
    mini_pair(g, 20, 10, title="leakage on both coils")
    mini_pair(g, 330, 10, zto=False, title="Γ: from-side leakage only")
    mini_pair(g, 20, 195, zfr=False, title="reverse Γ: to-side only")
    mini_pair(g, 330, 195, zfr=False, zto=False, y0=False, title="ideal: Z = 0, Y₀ = 0")
    return g


def fig_center_tap() -> Svg:
    g = Svg(720, 400, "Center-tap transformer equivalent circuit",
            "One HV coil with leakage Z_1 couples to two LV half-windings, each "
            "with leakage Z_2. Winding 2 is dotted at leg terminal t1, winding 3 "
            "is dotted at the center tap tn. The no-load shunt Y_0 spans the "
            "terminals t1 and tn.")
    xc, yt, yb = 330, 80, 320
    ym1, ym2 = 190, 210                     # LV coil split
    g.core(xc, yt - 6, yb + 6)
    g.coil_v(xc - 34, yt, yb, face=+1, bumps=6, dot="top")
    g.coil_v(xc + 34, yt, ym1, face=-1, bumps=3, dot="top")
    g.coil_v(xc + 34, ym2, yb, face=-1, bumps=3, dot="top")
    g.math(xc, yt - 22, "N : 1 : 1", color=PAR, anchor="middle", size=15)
    # HV
    g.terminal(70, yt, "t_{ph}", side="left")
    g.terminal(70, yb, "t_{n}", side="left")
    g.line(70, yt, 140, yt)
    g.zbox_h(140, 230, yt, "Z_{1}")
    g.line(230, yt, xc - 34, yt)
    g.line(70, yb, xc - 34, yb)
    g.arrow(110, yt, 0, "I_{s}", offset=(0, -10))
    g.polarity(86, yt + 30, yb - 30, "U_{hv}", side="right")
    # LV: centre connection
    xr = 640
    g.wire((xc + 34, ym1), (xc + 34, ym2))
    g.node(xc + 34, 200)
    g.line(xc + 34, 200, xr, 200)
    g.line(xc + 34, yt, 410, yt)
    g.zbox_h(410, 490, yt, "Z_{2}")
    g.line(490, yt, xr, yt)
    g.line(xc + 34, yb, 410, yb)
    g.zbox_h(410, 490, yb, "Z_{2}", label_above=False)
    g.line(490, yb, xr, yb)
    xs = 540
    g.zbox_v(xs, yt, 200, "Y_{0}", h=34, label_side="left")
    g.node(xs, yt)
    g.node(xs, 200)
    g.terminal(xr, yt, "t_{1}", side="right")
    g.terminal(xr, 200, "t_{n}", side="right")
    g.terminal(xr, yb, "t_{2}", side="right")
    g.arrow(xr - 20, yt, 180, "I_{1}", offset=(0, -10))
    g.arrow(xr - 20, 200, 180, "I_{n}", offset=(0, -10))
    g.arrow(xr - 20, yb, 180, "I_{2}", offset=(0, -10))
    g.arrow(400, yt, 180, "J_{1}", offset=(0, -10))
    g.polarity(588, yt + 26, 174, "u_{1}", side="right")
    g.polarity(588, 226, yb - 26, "u_{2}", side="right")
    g.text(xc + 58, ym1 - 4, "winding 2", size=11, anchor="start")
    g.text(xc + 58, ym2 + 14, "winding 3", size=11, anchor="start")
    g.text(xc - 58, yb + 26, "winding 1", size=11, anchor="end")
    g.text(390, 388, "winding 3 is dotted at the center tap:", size=12,
           anchor="end")
    g.math(398, 388, "u_{2} = U_{tn} − U_{t2}", size=14)
    return g


def _yd_connection(dy: bool) -> Svg:
    name = "Delta–wye" if dy else "Wye–delta"
    pairing = "k−1" if dy else "k+1"
    g = Svg(720, 440, f"{name} connection on three core legs",
            f"Each core leg k carries one wye coil (phase k to the star point) and "
            f"one delta coil. The delta coil of leg k spans delta terminals k and "
            f"{pairing}. Dots mark the coil ends the EMF and coil current refer to.")
    legs = {"a": 100, "b": 220, "c": 340}
    order = ["a", "b", "c"]
    xc = 330
    wl, dl = xc - 32, xc + 32
    # wye side
    xn = 210
    g.line(xn, legs["a"] + 36, xn, 400)
    g.wire((xn, 400), (60, 400))
    g.terminal(60, 400, "n", side="left")
    for k in order:
        y = legs[k]
        g.core(xc, y - 42, y + 42)
        g.coil_v(wl, y - 36, y + 36, face=+1, bumps=3, dot="top")
        g.coil_v(dl, y - 36, y + 36, face=-1, bumps=3, dot="top")
        g.wire((60, y - 36), (wl, y - 36))
        g.terminal(60, y - 36, k, side="left")
        g.wire((wl, y + 36), (xn, y + 36))
        g.node(xn, y + 36)
        g.arrow(150, y - 36, 0, f"J_{{{k}}}", offset=(0, -9), size=6)
    # delta rails
    rails = {"a": 470, "b": 520, "c": 570}
    for k, x in rails.items():
        g.line(x, 50, x, 400)
        g.wire((x, 50), (660, 50 + 0)) if False else None
    for k, x in rails.items():
        g.terminal(x, 46, k, side="top")
    for i, k in enumerate(order):
        y = legs[k]
        kp = order[(i - 1) % 3] if dy else order[(i + 1) % 3]
        g.wire((dl, y - 36), (rails[k], y - 36))
        g.node(rails[k], y - 36)
        g.wire((dl, y + 36), (rails[kp], y + 36))
        g.node(rails[kp], y + 36)
        g.text(612, y + 5, f"coil {k}–{kp}", size=12, color=INK, anchor="start")
    g.text(150, 30, "wye side", size=13, color=INK, weight="bold", anchor="middle")
    g.text(520, 20, "delta side", size=13, color=INK, weight="bold", anchor="middle")
    g.text(360, 430, f"delta coil k spans terminals (k, {pairing})", size=12,
           anchor="middle")
    return g


def fig_wye_delta() -> Svg:
    return _yd_connection(dy=False)


def fig_delta_wye() -> Svg:
    return _yd_connection(dy=True)


def fig_yd_leg() -> Svg:
    g = Svg(700, 300, "Per-leg equivalent circuit of a wye–delta transformer",
            "One core leg: the wye coil with leakage Z^w, the delta coil with its "
            "coil-base leakage Z^d_coil, and for a wye–delta unit the no-load "
            "shunt across the delta coil terminals. The delta coil current is "
            "minus the wye coil current divided by n_eff.")
    winding_pair(g, x0=70, x1=630, ytop=80, ybot=240, zfr="Z^{w}",
                 zto="Z^{d}_{coil}", left=("k", "n"), right=("k", "k'"),
                 jfr="J^{w}_{k}", jto="J^{d}_{k}", efr="E^{w}_{k}", eto="E^{d}_{k}",
                 vfr="V^{w}_{k}", vto="V^{d}_{k}", ifr="I^{w}_{k}", ito="",
                 ratio="1 : n_{eff}", shunt_label="Y_{0}/3")
    g.text(350, 290, "Delta terminal k receives J(k) − J(k″) from the series coils "
           "plus the excitation current", size=12, anchor="middle")
    return g


def fig_nwinding_star() -> Svg:
    g = Svg(700, 420, "n-winding leakage star referred to winding 1",
            "Each winding k contributes a leakage arm Z_k between its referred "
            "coil voltage V_k/N_k and a common core node. For a star-realizable "
            "set the pairwise short-circuit impedance is Z_i + Z_j; in general "
            "the leakage is the matrix Z_B referred to winding 1.")
    cx, cy = 350, 210
    g.circle(cx, cy, 5)
    g.math(cx + 12, cy - 10, "e", color=VAR)
    ports = [(-1, 0, "1"), (0.0, -1, "2"), (1, 0, "3"), (0.0, 1, "n")]
    for dx, dy, k in ports:
        ex, ey = cx + dx * 230, cy + dy * 150
        mx1, my1 = cx + dx * 40, cy + dy * 30
        mx2, my2 = cx + dx * 150, cy + dy * 105
        if dy == 0:
            g.line(cx, cy, mx1, my1)
            g.zbox_h(mx1, mx2, cy, f"Z_{{{k}}}")
            g.line(mx2, cy, ex, ey)
        else:
            g.line(cx, cy, cx, my1)
            g.zbox_v(cx, my1, my2, f"Z_{{{k}}}", label_side="right")
            g.line(cx, my2, ex, ey)
        g.circle(ex, ey, 4.2, fill=PANEL, stroke=INK)
        lab = f"V_{{{k}}} / N_{{{k}}}"
        if dx < 0:
            g.math(ex - 10, ey + 5, lab, anchor="end")
        elif dx > 0:
            g.math(ex + 10, ey + 5, lab, anchor="start")
        elif dy < 0:
            g.math(ex, ey - 12, lab, anchor="middle")
        else:
            g.math(ex, ey + 24, lab, anchor="middle")
    g.text(cx + 120, cy + 110, "windings 4 … n−1 not drawn", size=12, anchor="middle")
    g.text(30, 40, "referred to winding 1:", size=12, color=INK)
    g.math(30, 66, "x_{sc}[i,j] = X_{i} + X_{j}", color=CPAR, size=15)
    g.text(30, 92, "(star-realizable sets only)", size=12)
    return g


def fig_regulator() -> Svg:
    g = Svg(700, 320, "Single-phase step-voltage regulator as modeled",
            "A regulating winding pair with ratio n_eff couples the source and "
            "regulated sides. The two reference terminals q are the same physical "
            "bushing, so a zero-impedance bond with its own current J_bond ties "
            "them; the sides are galvanically connected.")
    winding_pair(g, x0=70, x1=630, ytop=76, ybot=216, zfr="Z^{fr}", zto="Z^{to}",
                 shunt="left", left=("p", "q"), right=("p", "q"),
                 ratio="n_{eff} : 1", ito="", jto="J^{to}", ifr="")
    g.wire((70, 216), (70, 280), (630, 280), (630, 216), width=2.6)
    g.arrow(350, 280, 0, "J^{bond}", offset=(0, -10))
    g.text(350, 304, "bond: the two q terminals are one bushing", size=12,
           anchor="middle")
    g.math(350, 24, "type B: n_{eff} = 1/a      type A: n_{eff} = a", color=PAR,
           anchor="middle", size=14)
    return g


def fig_open_delta() -> Svg:
    g = Svg(720, 330, "Open-delta regulator bank (ABBC)",
            "Two line-to-line regulators: regulator 1 is in series with phase A "
            "and referenced to phase B; regulator 2 is in series with phase C and "
            "referenced to phase B. Phase B, common to both, passes straight "
            "through. The neutral is not part of the bank: its continuity must be "
            "an explicit element in the case.")
    ys = {"A": 80, "B": 160, "C": 240, "N": 300}
    xl, xr = 90, 630
    for ph, y in ys.items():
        g.terminal(xl, y, ph, side="left")
        g.terminal(xr, y, ph, side="right")
    g.text(xl, 36, "from (source)", size=12, color=INK, anchor="middle")
    g.text(xr, 36, "to (regulated)", size=12, color=INK, anchor="middle")
    # phase B: galvanic straight-through
    g.line(xl, ys["B"], xr, ys["B"], width=2.8)
    g.text(560, ys["B"] - 9, "straight-through", size=11, anchor="middle")

    def reg(x, ph, name, ratio):
        y, yb = ys[ph], ys["B"]
        g.line(xl, y, x - 40, y)
        g.line(x + 40, y, xr, y)
        g.rect(x - 40, y - 18, 80, 36, fill=CORE, rx=6)
        g.text(x, y + 4, name, size=12, color=INK, anchor="middle")
        g.math(x, y - 26 if ph == "A" else y + 40, ratio, color=PAR,
               anchor="middle", size=15)
        ref_y = y + 18 if ph == "A" else y - 18
        g.line(x, ref_y, x, yb)
        g.node(x, yb)

    reg(250, "A", "reg 1 (A–B)", "a_{1}")
    reg(430, "C", "reg 2 (C–B)", "a_{2}")
    # neutral: no connection through the bank
    g.line(xl, ys["N"], 300, ys["N"])
    g.line(420, ys["N"], xr, ys["N"])
    g.text(360, ys["N"] + 4, "no connection", size=12, color=PAR, anchor="middle")
    return g


def fig_ideal_networks() -> Svg:
    g = Svg(720, 300, "Well-posedness of ideal transformers in a network",
            "Left: two ideal transformers in parallel. Unequal ratios make the "
            "voltage equations contradictory; equal ratios leave the current split "
            "undetermined. Right: a secondary with no ground reference leaves its "
            "common-mode voltage undetermined.")
    # parallel ideal
    g.text(180, 30, "ideal units in parallel", size=13, color=INK, weight="bold",
           anchor="middle")
    g.line(40, 80, 40, 220, width=3)
    g.line(320, 80, 320, 220, width=3)
    for y, lab in ((110, "N_{a}"), (190, "N_{b}")):
        g.line(40, y, 162, y)
        g.line(198, y, 320, y)
        g.xfmr_oneline(180, y, label=lab)
    g.math(180, 252, "N_{a} ≠ N_{b}: infeasible", color=PAR, anchor="middle", size=14)
    g.math(180, 276, "N_{a} = N_{b}: current split free", color=PAR, anchor="middle",
           size=14)
    # floating secondary
    ox = 400
    g.text(ox + 150, 30, "secondary with no reference", size=13, color=INK,
           weight="bold", anchor="middle")
    g.line(ox + 20, 90, ox + 20, 210, width=3)
    g.ground(ox + 20, 228)
    g.line(ox + 20, 210, ox + 20, 228)
    g.line(ox + 20, 150, ox + 132, 150)
    g.xfmr_oneline(ox + 150, 150, label="N")
    g.line(ox + 168, 150, ox + 280, 150)
    g.line(ox + 280, 90, ox + 280, 210, width=3)
    g.text(ox + 270, 236, "no earth, no grounded", size=12, anchor="end")
    g.text(ox + 270, 252, "neutral on this side", size=12, anchor="end")
    g.math(ox + 150, 276, "U + c·1 also solves, for any c", color=PAR,
           anchor="middle", size=14)
    return g


FIGURES = {
    "ideal_pair.svg": fig_ideal_pair,
    "coil_incidence.svg": fig_coil_incidence,
    "single_phase.svg": fig_single_phase,
    "single_phase_variants.svg": fig_single_phase_variants,
    "center_tap.svg": fig_center_tap,
    "wye_delta.svg": fig_wye_delta,
    "delta_wye.svg": fig_delta_wye,
    "yd_leg.svg": fig_yd_leg,
    "nwinding_star.svg": fig_nwinding_star,
    "regulator.svg": fig_regulator,
    "open_delta.svg": fig_open_delta,
    "ideal_networks.svg": fig_ideal_networks,
}

# The equation each drawing must agree with. Reviewers check these when either
# side changes; the strings are not executed.
FIGURE_CONTRACTS = {
    "single_phase.svg": "I^to = J^to + Y_0 V^to with V^to the to-side TERMINAL "
                        "coil voltage: Y_0 sits outside Z^to.",
    "center_tap.svg": "u_2 = U(t_n) - U(t_2); Y_0 across terminals (t_1, t_n).",
    "wye_delta.svg": "delta coil k spans (k, k+1); I_del,k uses (k, k-1).",
    "delta_wye.svg": "delta coil k spans (k, k-1); I_del,k uses (k, k+1).",
    "yd_leg.svg": "J^d_k = -J^w_k / n_eff; Y_0 across delta coils for Yd.",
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

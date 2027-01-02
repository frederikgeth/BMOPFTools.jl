#!/usr/bin/env python3
"""Shared figure style for the documentation diagram generators.

Every ``generate_*_diagrams.py`` script in this directory draws with the
:class:`Svg` builder defined here, so all generated figures share one visual
language, the one of the IEEE PES Task Force specification figures
(https://github.com/distribution-system-opt/math-and-data-model-specifications):

* **Labels are typeset by LaTeX** (Computer Modern) and stored as outlined
  glyph paths, so a figure depends on no system font and its sub- and
  superscripts are placed by TeX, not estimated.
* **Symbol colors follow the notation page**: blue for complex variables,
  black for real variables, red for real parameters, brown for complex
  parameters, purple for strings (:data:`SYMBOL_KINDS`).
* **A plain white background**, so a figure reads on the light and dark
  documentation themes alike.

Label rendering
---------------

``Svg.math(x, y, s)`` takes a small markup, ``J^{fr}_{k}``, or raw LaTeX math
between dollar signs, ``"$\\frac{a}{b}$"``. ``Svg.text`` takes plain prose.
Both are converted to LaTeX (:func:`math_tex`, :func:`text_tex`), and each
distinct LaTeX string is rendered once, by ``pdflatex`` and ``pdftocairo``,
into ``label_cache.json`` next to this file: its glyph outlines, width, height
and depth. The cache is committed, so a generator's ``--check`` needs neither
tool; only a new or changed label does. A generator run without ``--check``
renders the labels its figures miss and adds them to the cache.

    python3 scripts/diagrams/figstyle.py --check   # cache holds no unused label; self-test
    python3 scripts/diagrams/figstyle.py --prune   # drop unused labels

Symbol colors
-------------

A math label drawn in one of the notation colors is checked against
:data:`SYMBOLS`: a resistance drawn brown, or a complex voltage drawn black,
is recorded as a violation, and a generator's ``--check`` then fails. Labels
drawn in a neutral color (annotations, axis names, data series) are not
checked.

Only the Python standard library is needed to run a generator; rendering a
new label also needs ``pdflatex`` (with ``amsmath`` and ``amssymb``) and
``pdftocairo`` (Poppler).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path
from xml.sax.saxutils import escape

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
CACHE = HERE / "label_cache.json"

# ── Palette (notation colors, tuned for contrast on white) ────────────────────
INK = "#1f2328"        # wires, outlines; real variables (black)
MUTE = "#57606a"       # captions, annotations
VAR = "#1a47c8"        # complex variable (blue)
PAR = "#b3261e"        # real parameter (red)
CPAR = "#8a4b0f"       # complex parameter (brown)
STR = "#7b2f9e"        # string-valued data (purple)
CORE = "#e8eaed"       # ideal-core fill
OPT = "#8c959f"        # optional element (dashed)
PANEL = "#ffffff"

# The notation colors, by symbol kind. A math label drawn in one of these is
# checked against SYMBOLS.
SYMBOL_KINDS = {
    "complex_variable": VAR,
    "real_variable": INK,
    "real_parameter": PAR,
    "complex_parameter": CPAR,
    "string": STR,
}
_KIND_OF_COLOR = {c: k for k, c in SYMBOL_KINDS.items() if k != "real_variable"}

# Kept so that a generator importing them still runs; labels no longer use them.
MATH_FONT = "'STIX Two Math', 'Cambria Math', 'Times New Roman', Times, serif"
TEXT_FONT = "Helvetica, Arial, sans-serif"

# ── Symbol registry ───────────────────────────────────────────────────────────
# The kind of each symbol the figures draw, keyed by its head (the base letter
# or Greek letter before any script), optionally refined by its superscript.
# The kinds follow docs/src/spec/notation.md and the component pages: U is a
# node-to-ground voltage, V a coil or terminal-pair voltage, I a terminal
# current, J a coil current, E an EMF (all complex variables); Z and Y are
# complex parameters, R, X, G, B real ones; N and n_eff are real ratios.
SYMBOLS: dict[str, str] = {
    "U": "complex_variable", "V": "complex_variable", "I": "complex_variable",
    "J": "complex_variable", "E": "complex_variable", "S": "complex_variable",
    "u": "complex_variable",
    "Z": "complex_parameter", "Y": "complex_parameter", "y": "complex_parameter",
    "R": "real_parameter", "X": "real_parameter", "G": "real_parameter",
    "B": "real_parameter", "N": "real_parameter", "n": "real_parameter",
    "r": "real_parameter", "x": "real_parameter", "a": "real_parameter",
    "P": "real_variable", "Q": "real_variable",
}
# Refinements by head and superscript (a quantity that is a parameter although
# its head letter is usually a variable, or the reverse).
SYMBOL_OVERRIDES: dict[tuple[str, str], str] = {
    ("U", "nom"): "real_parameter", ("U", "set"): "real_parameter",
    ("U", "hi"): "real_parameter", ("U", "lo"): "real_parameter",
    ("U", "mon"): "real_variable",
    ("P", "hi"): "real_parameter", ("P", "lo"): "real_parameter",
    ("P", "ref"): "real_parameter",
    ("I", "dc"): "real_variable", ("U", "dc"): "real_variable",
}


# Whole labels whose kind differs on one page (registered by that generator).
SYMBOL_LABELS: dict[str, str] = {}


def register_symbols(labels: dict[str, str]) -> None:
    """Register the kind of whole labels that a page uses differently from the
    global table (the IBR breakpoints U_1..U_6 are parameters, say)."""
    for label, kind in labels.items():
        if kind not in SYMBOL_KINDS:
            raise ValueError(f"unknown symbol kind {kind!r}")
        SYMBOL_LABELS[label] = kind


def symbol_kind(label: str) -> str | None:
    """The registered kind of a math label's head symbol, or ``None`` when the
    label is an equation, an annotation or an unregistered symbol."""
    if label in SYMBOL_LABELS:
        return SYMBOL_LABELS[label]
    if label.startswith("$") or any(op in label for op in ("=", "<", ">", "≤", "≠", ":", ",")):
        return None
    m = re.match(r"^([A-Za-z])(?:_\{([^}]*)\})?(?:\^\{([^}]*)\})?(?:_\{([^}]*)\})?$",
                 label.strip())
    if not m:
        return None
    head, sup = m.group(1), m.group(3) or ""
    # A word in either script position names the quantity (U^{nom} and
    # U_{nom} are the same parameter); an index subscript (k, 1, a) does not.
    subs = [s for s in (m.group(2), m.group(4)) if s and re.fullmatch(r"[A-Za-z]{2,}", s)]
    for script in [sup, *subs]:
        if (head, script) in SYMBOL_OVERRIDES:
            return SYMBOL_OVERRIDES[(head, script)]
    return SYMBOLS.get(head)


# ── LaTeX conversion ──────────────────────────────────────────────────────────
# Unicode characters the generators use, as LaTeX math (valid in text mode
# through \ensuremath).
UNICODE_MATH = {
    "−": "-", "·": "\\cdot", "×": "\\times", "±": "\\pm", "≤": "\\le", "≥": "\\ge",
    "≠": "\\neq", "≈": "\\approx", "≪": "\\ll", "⊇": "\\supseteq", "⪰": "\\succeq",
    "→": "\\to", "⇒": "\\Rightarrow", "∞": "\\infty", "√": "\\surd", "½": "\\tfrac12",
    "²": "^{2}", "³": "^{3}", "¹": "^{1}", "⁴": "^{4}", "⁵": "^{5}", "⁻": "^{-}",
    "₀": "_{0}", "ₑ": "_{e}", "″": "''",
    "Γ": "\\Gamma", "Δ": "\\Delta", "Σ": "\\Sigma", "α": "\\alpha", "δ": "\\delta",
    "ε": "\\varepsilon", "η": "\\eta", "λ": "\\lambda", "μ": "\\mu", "π": "\\pi",
    "ρ": "\\rho", "σ": "\\sigma", "φ": "\\varphi", "ω": "\\omega", "§": "\\S",
}
# Text-mode \S would pull a bitmap (Type 3) font; § is set through math.
UNICODE_TEXT = {"–": "--", "…": "\\ldots{}", "\u0302": "\\^{}"}

# Words that read as prose inside a math label.
_PROSE = re.compile(r"[A-Za-z]{3,}")


def _script_tex(s: str, sup: bool) -> str:
    # A superscript of letters is a label (fr, to, d, w, eff) and is upright,
    # as on the pages; so is a subscript word (fr, sc). A subscript index
    # (k, k-1, a, 1) stays math italic, and so does a pair of indices (ij, an).
    if not sup and re.fullmatch(r"[i-n]{2}|[abc][abcn]", s):
        return s
    if re.fullmatch(r"[A-Za-z]{2,}", s) or (sup and re.fullmatch(r"[A-Za-z]+", s)):
        return "\\mathrm{" + s + "}"
    return _base_tex(s)


def _base_tex(s: str) -> str:
    out, i = [], 0
    while i < len(s):
        ch = s[i]
        if ch in "_^" and s.startswith("{", i + 1):
            depth, j = 0, i + 1
            while True:
                depth += {"{": 1, "}": -1}.get(s[j], 0)
                if depth == 0:
                    break
                j += 1
            out.append(ch + "{" + _script_tex(s[i + 2:j], ch == "^") + "}")
            i = j + 1
            continue
        m = _PROSE.match(s, i)
        if m and (i == 0 or not s[i - 1].isalpha()):
            # A run of prose words, with the spaces and commas between them.
            m = re.compile(r"[A-Za-z]{3,}(?:[ ,]+[A-Za-z]{2,})*,?").match(s, i)
            word = m.group(0)
            lead = "\\ " if i > 0 and s[i - 1] == " " else ""
            trail = "\\ " if m.end() < len(s) and s[m.end()] == " " else ""
            out.append(lead + "\\text{" + word + "}" + trail)
            i = m.end()
            continue
        if s.startswith("Re(", i):
            out.append("\\operatorname{Re}(")
            i += 3
            continue
        if ch == " ":
            j = i
            while j < len(s) and s[j] == " ":
                j += 1
            n = j - i
            out.append("\\qquad " if n >= 3 else "\\quad " if n == 2 else " ")
            i = j
            continue
        if ch == "*" and i > 0 and (s[i - 1].isalnum() or s[i - 1] in ")}"):
            out.append("^{*}")
        elif ch in UNICODE_MATH:
            out.append(UNICODE_MATH[ch] + " ")
        elif ch in "%#&":
            out.append("\\" + ch)
        else:
            out.append(ch)
        i += 1
    return "".join(out)


def math_tex(s: str) -> str:
    """LaTeX math for a label in the generators' markup, or raw LaTeX between
    dollar signs."""
    if len(s) >= 2 and s.startswith("$") and s.endswith("$"):
        return s[1:-1]
    return _base_tex(s)


_TEXT_ESCAPE = {"\\": "\\textbackslash{}", "{": "\\{", "}": "\\}", "$": "\\$",
                "&": "\\&", "#": "\\#", "%": "\\%", "_": "\\_", "~": "\\textasciitilde{}",
                "^": "\\textasciicircum{}", "<": "\\ensuremath{<}", ">": "\\ensuremath{>}",
                "|": "\\ensuremath{|}"}


# A standalone letter in prose is a variable (``y = 2``, ``f(x)``, ``⊇ F``) and
# is set in math italic, except the article and a unit: a letter after a
# number or an interval (``1 V``, ``[0, 1] V``), after ``in``/``per``, after a slash (``/h``) or alone in
# parentheses after a space (``voltage (V)``). The letter a is the article
# unless it names a phase: joined to another terminal (``a-n``, ``[a, b]``,
# ``a-earth``), after the word phase, or alone as a whole label.
_UNIT = re.compile(r"(?:^|\s)\([VAWFHSm]\)")
_PHASE_BEFORE = re.compile(r"(?:\bphase[ -]|(?<![A-Za-z])[A-Za-z][-–]|\[[A-Za-z], )$")
_PHASE_AFTER = re.compile(r"(?:[-–](?:[A-Za-z](?![A-Za-z])|earth)|, [A-Za-z][\],])")
_LONE = re.compile(r"(?<![A-Za-z0-9_'’])([A-Za-z])(\u0302?)(?![A-Za-z0-9_'’])")


def _lone_letter_is_math(s: str, m: re.Match) -> bool:
    if _UNIT.match(s, max(m.start() - 2, 0)):
        return False
    if m.group(1) in "aA" and not (s.strip() == m.group(1)
                                   or _PHASE_BEFORE.search(s[:m.start()])
                                   or _PHASE_AFTER.match(s, m.end())):
        return False
    before = s[:m.start()].rstrip()
    if m.group(1).isupper() and before.endswith("bus"):     # a bus by name
        return False
    if re.search(r"(?:^|[^A-Za-z])(?:in|per)$", before) \
            or before[-1:] in ("/", "]") or before[-1:].isdigit():
        return False
    return True


def text_tex(s: str) -> str:
    """LaTeX text-mode source for a prose label. A span between dollar signs
    is passed through as math; a standalone variable letter is set as math."""
    if "$" in s:
        parts = s.split("$")
        if len(parts) % 2 == 0:
            raise ValueError(f"unbalanced $ in {s!r}")
        return "".join(text_tex(p) if k % 2 == 0 else "$" + p + "$"
                       for k, p in enumerate(parts))
    pieces, last = [], 0
    for m in _LONE.finditer(s):
        if _lone_letter_is_math(s, m):
            pieces.append(_text_chars(s[last:m.start()]))
            sym = m.group(1)
            pieces.append("\\ensuremath{" + ("\\hat{" + sym + "}" if m.group(2) else sym) + "}")
            last = m.end()
    pieces.append(_text_chars(s[last:]))
    return "".join(pieces)


def _text_chars(s: str) -> str:
    out = []
    for i, ch in enumerate(s):
        if ch == "-" and s[i + 1:i + 2].isdigit() and (i == 0 or s[i - 1] in " ([:,="):
            out.append("\\ensuremath{-}")      # a negative number, not a hyphen
            continue
        if ch in _TEXT_ESCAPE:
            out.append(_TEXT_ESCAPE[ch])
        elif ch in UNICODE_TEXT:
            out.append(UNICODE_TEXT[ch])
        elif ch in UNICODE_MATH:
            out.append("\\ensuremath{" + UNICODE_MATH[ch] + "}")
        elif ord(ch) > 127:
            raise ValueError(f"no LaTeX mapping for {ch!r} (U+{ord(ch):04X}) in {s!r}")
        else:
            out.append(ch)
    return "".join(out)


# ── Label cache ───────────────────────────────────────────────────────────────
# One TeX unit of the cache is one SVG user unit at a 10-unit font size; a
# label of size s is drawn scaled by s/10.
_RENDER_SIZE = 10.0
_PREAMBLE = r"""\documentclass[10pt]{article}
\usepackage{amsmath,amssymb}
\pagestyle{empty}
\hoffset=-1in \voffset=-1in
\newsavebox\lb
\newcommand\lbl[2]{\sbox\lb{#2}%
  \typeout{LBLDIM #1 \the\wd\lb\space\the\ht\lb\space\the\dp\lb}%
  \pdfpagewidth=\dimexpr\wd\lb+0.2pt\relax
  \pdfpageheight=\dimexpr\ht\lb+\dp\lb+0.4pt\relax
  \shipout\hbox{\vbox to \pdfpageheight{\vss\hbox{\kern0.1pt\raise\dimexpr\dp\lb+0.2pt\relax\copy\lb}}}}
\begin{document}
"""


class LabelCache:
    """Rendered labels: glyph outlines shared by all labels, and per label its
    box and its body (glyph uses and rules), in TeX big points."""

    def __init__(self, path: Path = CACHE):
        self.path = path
        data = json.loads(path.read_text()) if path.is_file() else {}
        self.glyphs: dict[str, str] = data.get("glyphs", {})
        self.labels: dict[str, dict] = data.get("labels", {})
        self.used: set[str] = set()
        self.missing: dict[str, str] = {}
        self.dirty = False

    @staticmethod
    def key(source: str) -> str:
        # The preamble sets fonts and macros, so it is part of what a label
        # renders to: a changed preamble gives every label a new key.
        return hashlib.sha1((_PREAMBLE + source).encode()).hexdigest()[:16]

    def get(self, source: str) -> dict | None:
        k = self.key(source)
        self.used.add(k)
        if k in self.labels:
            return self.labels[k]
        self.missing[k] = source
        return None

    def render_missing(self) -> int:
        """Render every requested label that is not cached; returns the count."""
        if not self.missing:
            return 0
        for tool in ("pdflatex", "pdftocairo"):
            if shutil.which(tool) is None:
                raise SystemExit(f"{len(self.missing)} figure label(s) are not in "
                                 f"{self.path.name} and rendering them needs {tool}.")
        items = sorted(self.missing.items())
        with tempfile.TemporaryDirectory() as tmp:
            tmpd = Path(tmp)
            body = "".join(f"\\lbl{{{k}}}{{{src}}}\n" for k, src in items)
            (tmpd / "l.tex").write_text(_PREAMBLE + body + "\\end{document}\n")
            run = subprocess.run(["pdflatex", "-interaction=nonstopmode", "-halt-on-error",
                                  "l.tex"], cwd=tmpd, capture_output=True, text=True)
            if run.returncode != 0:
                err = "\n".join(l for l in run.stdout.splitlines() if l.startswith("!") or
                                l.startswith("l."))
                raise SystemExit("pdflatex failed on a figure label:\n" + err)
            dims = {}
            for line in (tmpd / "l.log").read_text(errors="replace").splitlines():
                if line.startswith("LBLDIM "):
                    _, k, w, h, d = line.split()
                    dims[k] = tuple(float(v.removesuffix("pt")) * 72 / 72.27
                                    for v in (w, h, d))
            for page, (k, src) in enumerate(items, start=1):
                svg = tmpd / f"p{page}.svg"
                subprocess.run(["pdftocairo", "-svg", "-f", str(page), "-l", str(page),
                                "l.pdf", svg.name], cwd=tmpd, check=True)
                w, h, d = dims[k]
                self.labels[k] = {"tex": src, "w": round(w, 3), "h": round(h, 3),
                                  "d": round(d, 3), "body": self._absorb(svg, h, src)}
        self.dirty = True
        n = len(items)
        self.missing.clear()
        return n

    @staticmethod
    def _round_path(d: str) -> str:
        """Glyph outlines to 0.01 TeX point: far below what a figure shows,
        and a third of the size of pdftocairo's six decimals."""
        def r(m):
            v = round(float(m.group(0)), 2)
            return f"{v:g}" if v != 0 else "0"
        d = re.sub(r"-?\d+\.?\d*(?:e-?\d+)?", r, d)
        d = re.sub(r"\s+", " ", d).strip()
        # pdftocairo ends each outline with a redundant move after the close.
        d = re.sub(r"Z M [-\d. ]+$", "Z", d)
        # No space is needed around a command letter, nor before a minus sign.
        d = re.sub(r" ?([MLCZ]) ?", r"\1", d)
        return re.sub(r" -", "-", d)

    def _absorb(self, svg: Path, height: float, src: str = "") -> list:
        """Glyph uses and rules of one rendered page, relative to the label's
        baseline origin; glyph outlines go to the shared table."""
        ns = {"s": "http://www.w3.org/2000/svg", "x": "http://www.w3.org/1999/xlink"}
        root = ET.parse(svg).getroot()
        local = {}
        for g in root.iterfind(".//s:defs/s:g/s:g", ns):
            p = g.find("s:path", ns)
            d = self._round_path(p.get("d")) if p is not None else ""
            if not d and len(g):
                # A bitmap (Type 3) font: its glyphs carry no outline.
                raise SystemExit(f"figure label {src!r} uses a font without "
                                 "outlines (a bitmap Type 3 font)")
            gid = "g" + hashlib.sha1(d.encode()).hexdigest()[:10]
            self.glyphs.setdefault(gid, d)
            local[g.get("id")] = gid
        # The page has 0.1pt (x) and 0.2pt (y) of padding; the baseline sits
        # 0.2pt + depth above the page bottom, i.e. at y = height + 0.2pt.
        ox, oy = 0.1 * 72 / 72.27, height + 0.2 * 72 / 72.27
        out = []

        def walk(el):
            tag = el.tag.split("}")[1]
            if tag == "defs":
                return
            if tag == "use":
                ref = (el.get("{http://www.w3.org/1999/xlink}href") or el.get("href"))[1:]
                out.append(["u", local[ref], round(float(el.get("x")) - ox, 3),
                            round(float(el.get("y")) - oy, 3)])
                return
            if tag == "path":
                stroke = el.get("stroke")
                tr = el.get("transform", "")
                if tr:
                    a = [float(v) for v in re.findall(r"-?[\d.]+(?:e-?\d+)?", tr)]
                    a[4] -= ox
                    a[5] -= oy
                    tr = "matrix(" + ",".join(f"{v:.6g}" for v in a) + ")"
                out.append(["p", self._round_path(el.get("d")), tr,
                            float(el.get("stroke-width", 0)) if stroke and stroke != "none" else 0])
                return
            for c in el:
                walk(c)

        walk(root)
        return out

    def save(self) -> None:
        if not self.dirty:
            return
        data = {"_comment": "Rendered figure labels; see scripts/diagrams/figstyle.py. "
                            "Regenerate, do not edit.",
                "glyphs": dict(sorted(self.glyphs.items())),
                "labels": dict(sorted(self.labels.items()))}
        self.path.write_text(json.dumps(data, indent=0, ensure_ascii=False,
                                        separators=(",", ":")) + "\n")
        self.dirty = False

    def prune(self, keep: set[str]) -> int:
        drop = [k for k in self.labels if k not in keep]
        for k in drop:
            del self.labels[k]
        glyphs = {u[1] for lab in self.labels.values() for u in lab["body"] if u[0] == "u"}
        for gid in [g for g in self.glyphs if g not in glyphs]:
            del self.glyphs[gid]
        self.dirty = self.dirty or bool(drop)
        return len(drop)


_CACHE: LabelCache | None = None
COLOR_VIOLATIONS: list[str] = []


def label_cache() -> LabelCache:
    global _CACHE
    if _CACHE is None:
        _CACHE = LabelCache()
    return _CACHE


# ── Minimal SVG builder ───────────────────────────────────────────────────────
class Svg:
    def __init__(self, w: float, h: float, title: str, desc: str):
        self.w, self.h = w, h
        self.title, self.desc = title, desc
        self.items: list = []

    # primitives -------------------------------------------------------------
    def add(self, s) -> None:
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

    # labels ------------------------------------------------------------------
    def _label(self, x, y, source, color, size, anchor):
        # Resolved at render time, so that missing labels can be rendered in
        # one LaTeX run for the whole figure set.
        self.add(("label", x, y, source, color, size, anchor))
        label_cache().get(source)

    def text(self, x, y, s, size=13, color=MUTE, anchor="start", weight="normal",
             italic=False, font=TEXT_FONT):
        if not s:
            return
        src = text_tex(s)
        if "mono" in font:
            src = "\\texttt{" + src + "}"
        if italic:
            src = "\\textit{" + src + "}"
        if weight == "bold":
            src = "\\textbf{" + src + "}"
        self._label(x, y, src, color, size, anchor)

    def math(self, x, y, s, color=VAR, size=16, anchor="start", check=True):
        """Math label: the generators' markup (``X_{sub}``, ``X^{sup}``) or raw
        LaTeX between dollar signs. A word script (``fr``) is set upright, an
        index (``k``) in italic. ``check=False`` exempts a label that names
        something (a terminal) from the symbol-color check."""
        if not s:
            return
        kind = _KIND_OF_COLOR.get(color) if color != INK else "real_variable"
        expected = symbol_kind(s)
        if check and expected and kind and color in (VAR, PAR, CPAR, STR, INK) and expected != kind:
            if color != INK or expected in SYMBOL_KINDS:
                COLOR_VIOLATIONS.append(f"{s!r} drawn as {kind}, registered as {expected}")
        self._label(x, y, "$" + math_tex(s) + "$", color, size, anchor)

    # electrical symbols --------------------------------------------------------
    def node(self, x, y):
        self.circle(x, y, 3.0)

    def terminal(self, x, y, label, side="left", color=VAR):
        self.circle(x, y, 4.2, fill=PANEL, stroke=INK, width=1.6)
        if side == "left":
            self.math(x - 10, y + 5, label, color=color, anchor="end", check=False)
        elif side == "right":
            self.math(x + 10, y + 5, label, color=color, anchor="start", check=False)
        elif side == "top":
            self.math(x, y - 11, label, color=color, anchor="middle", check=False)
        else:
            self.math(x, y + 22, label, color=color, anchor="middle", check=False)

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
        self.math(x, ytop + 5, "$+$", color=color, anchor="middle", size=15)
        self.math(x, ybot + 5, "$-$", color=color, anchor="middle", size=15)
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
    def _render_label(self, item, used: set) -> str:
        _, x, y, source, color, size, anchor = item
        lab = label_cache().get(source)
        if lab is None:
            raise SystemExit(f"figure label not rendered: {source!r}")
        s = size / _RENDER_SIZE
        dx = {"start": 0.0, "middle": -lab["w"] / 2, "end": -lab["w"]}[anchor]
        parts = []
        for u in lab["body"]:
            if u[0] == "u":
                used.add(u[1])
                parts.append(f'<use href="#{u[1]}" x="{u[2]:g}" y="{u[3]:g}"/>')
            else:
                _, d, tr, sw = u
                t = f' transform="{tr}"' if tr else ""
                paint = (f'fill="none" stroke="{color}" stroke-width="{sw:g}"' if sw
                         else f'fill="{color}"')
                parts.append(f'<path d="{d}"{t} {paint}/>')
        return (f'<g transform="translate({x:g},{y:g}) scale({s:g}) translate({dx:g},0)" '
                f'fill="{color}">' + "".join(parts) + "</g>")

    def render(self) -> str:
        cache = label_cache()
        cache.render_missing()
        used: set = set()
        body = []
        for it in self.items:
            body.append(self._render_label(it, used) if isinstance(it, tuple) else it)
        defs = "".join(f'<path id="{g}" d="{cache.glyphs[g]}"/>' for g in sorted(used))
        head = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {self.w:g} '
                f'{self.h:g}" width="{self.w:g}" height="{self.h:g}" role="img" '
                f'aria-labelledby="title desc">\n'
                f"  <title id=\"title\">{escape(self.title)}</title>\n"
                f"  <desc id=\"desc\">{escape(self.desc)}</desc>\n"
                + (f"  <defs>{defs}</defs>\n" if defs else "")
                + f'  <rect width="{self.w:g}" height="{self.h:g}" fill="{PANEL}"/>\n')
        return head + "".join(f"  {s}\n" for s in body) + "</svg>\n"


# ── Generator driver ──────────────────────────────────────────────────────────
def run_generator(doc: str, figures: dict, out: Path) -> int:
    """The shared ``main`` of the generators: write the figures, or with
    ``--check`` fail when a committed figure is stale, missing or extra, or a
    label breaks the symbol colors."""
    ap = argparse.ArgumentParser(description=doc.splitlines()[0])
    ap.add_argument("--check", action="store_true",
                    help="fail if a committed figure is stale or missing")
    args = ap.parse_args()
    figs = build_figures(figures, render=not args.check)
    rc = 0
    if COLOR_VIOLATIONS:
        for v in sorted(set(COLOR_VIOLATIONS)):
            print(f"symbol color: {v}", file=sys.stderr)
        rc = 1
    if args.check:
        stale = [n for n, s in figs.items()
                 if not (out / n).is_file() or (out / n).read_text() != s]
        extra = sorted(p.name for p in out.glob("*.svg") if p.name not in figs)
        for n in stale:
            print(f"stale or missing: {out / n}", file=sys.stderr)
        for n in extra:
            print(f"not generated by this script: {out / n}", file=sys.stderr)
        return 1 if stale or extra or rc else 0
    out.mkdir(parents=True, exist_ok=True)
    for n, s in figs.items():
        (out / n).write_text(s)
    label_cache().save()
    print(f"wrote {len(figs)} figures to {out.relative_to(REPO)}")
    return rc


def build_figures(figures: dict, render: bool = True) -> dict[str, str]:
    """Draw every figure, render any missing label in one LaTeX run (unless
    ``render`` is false, when a missing label is an error), then serialize."""
    drawn = {name: fn() for name, fn in figures.items()}
    cache = label_cache()
    if cache.missing and not render:
        for src in sorted(cache.missing.values()):
            print(f"label not in {CACHE.name}: {src}", file=sys.stderr)
        raise SystemExit("figure labels are missing from the cache: run the generator "
                         "without --check (needs pdflatex and pdftocairo)")
    cache.render_missing()
    return {name: g.render() for name, g in drawn.items()}


def _all_generators():
    import importlib
    sys.path.insert(0, str(HERE))
    for p in sorted(HERE.glob("generate_*_diagrams.py")):
        yield importlib.import_module(p.stem)


def self_test() -> list[str]:
    """Rules of this module that a figure change would not exercise; returns
    the failures (run by ``--check``)."""
    fails = []
    # A word script names the quantity in either position; an index does not.
    for label, kind in (("U^{nom}", "real_parameter"), ("U_{nom}", "real_parameter"),
                        ("U_{k}^{nom}", "real_parameter"), ("U_{k}", "complex_variable"),
                        ("U_{a}", "complex_variable"), ("I^{dc}", "real_variable")):
        if symbol_kind(label) != kind:
            fails.append(f"symbol_kind({label!r}) is {symbol_kind(label)!r}, expected {kind!r}")
    # A lone letter: units and the article are upright, variables and phases
    # are math italic.
    for label, italic in (("voltage U (V)", "U"), ("U (V)", "U"), ("depth (m)", ""),
                          ("f(x)", "fx"), ("load a-n", "an"), ("coil a–c", "ac"),
                          ("[a, n] or [a, b]", "anab"), ("phase a only", "a"),
                          ("the phase-a current", "a"), ("a shunt from n", "n"),
                          ("A cap", ""), ("a", "a"), ("a-earth", "a"), ("[207, 258] V", ""), ("30 A, b-n", "bn"), ("bus B", ""), ("bus j", "j")):
        got = "".join(re.findall(r"\\ensuremath\{([A-Za-z])\}", text_tex(label)))
        if got != italic:
            fails.append(f"text_tex({label!r}) sets {got!r} in math, expected {italic!r}")
    # A pair of indices is italic, a word is upright.
    for script, tex in (("ij", "ij"), ("an", "an"), ("fr", "\\mathrm{fr}"),
                        ("sc", "\\mathrm{sc}")):
        if _script_tex(script, False) != tex:
            fails.append(f"subscript {script!r} is {_script_tex(script, False)!r}")
    # The cache key covers the preamble, so a preamble change re-renders.
    global _PREAMBLE
    saved, k0 = _PREAMBLE, LabelCache.key("x")
    try:
        _PREAMBLE = saved + "%"
        if LabelCache.key("x") == k0:
            fails.append("the label cache key does not depend on the preamble")
    finally:
        _PREAMBLE = saved
    return fails


def main() -> int:
    ap = argparse.ArgumentParser(description="Check or prune the figure label cache.")
    ap.add_argument("--check", action="store_true", help="fail on unused cached labels")
    ap.add_argument("--prune", action="store_true", help="drop unused cached labels")
    args = ap.parse_args()
    # The generators import this file as the module ``figstyle``; when it runs
    # as a script that is a second module object, with a cache of its own.
    sys.path.insert(0, str(HERE))
    import figstyle
    fails = figstyle.self_test()
    for f in fails:
        print(f"self-test: {f}", file=sys.stderr)
    cache = figstyle.label_cache()
    for mod in _all_generators():
        for fn in mod.FIGURES.values():
            fn()
    keep = set(cache.used)
    unused = [k for k in cache.labels if k not in keep]
    if args.prune:
        n = cache.prune(keep)
        cache.save()
        print(f"pruned {n} unused label(s)")
        return 0
    for k in unused:
        print(f"unused cached label: {cache.labels[k]['tex']}", file=sys.stderr)
    if cache.missing:
        print(f"{len(cache.missing)} label(s) missing from the cache", file=sys.stderr)
    return 1 if (unused or cache.missing or fails) and args.check else 0


if __name__ == "__main__":
    sys.exit(main())

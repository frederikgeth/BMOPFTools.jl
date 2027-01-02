#!/usr/bin/env python3
"""Generate the reference-unit page from data/transformer_types.toml.

Source: data/transformer_types.toml (units, series, sources, assumptions).
Output: docs/src/transformer_unit_reference.md.

    python3 scripts/generate_transformer_unit_reference.py --write
    python3 scripts/generate_transformer_unit_reference.py --check   # CI: fail when stale

The check also fails when the page would contain an underscore that Markdown
reads as emphasis, when a unit's provenance names a source or assumption
that the file does not define, or when a defined source or assumption is used
by no unit.
"""

from __future__ import annotations

import argparse
import math
import re
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "data/transformer_types.toml"
PAGE = ROOT / "docs/src/transformer_unit_reference.md"
FIGS = "assets/transformer_units"

FIELD_LABEL = {
    "s_rating_kVA": "rating", "ratios_V": "voltage ratios", "vector_group": "vector group",
    "mounting": "mounting", "uk_percent": "impedance",
    "uk_half_percent": "half-winding impedance", "p0_W": "no-load loss",
    "pk_W": "load loss", "i0_percent": "no-load current", "taps": "taps",
    "lv_configuration": "secondary configuration", "mv_connection": "primary connection",
}


def fmt_num(x: float) -> str:
    return f"{x:g}"


def fmt_ratios(ratios) -> str:
    return ", ".join(f"{fmt_num(p / 1000)}/{fmt_num(s / 1000)}" for p, s in ratios)


def fmt_taps(t) -> str:
    if t is None:
        return ""
    lo, hi = t["range_percent"]
    return f"{fmt_num(lo)} to +{fmt_num(hi)} % ({t['positions']} × {fmt_num(t['step_percent'])} %)"


def xr(u) -> str:
    if "pk_W" not in u:
        return ""
    r = u["pk_W"] / (1000 * u["s_rating_kVA"])
    z = u["uk_percent"] / 100
    return f"{math.sqrt(z * z - r * r) / r:.2f}"


def basis_link(ref: str) -> str:
    kind, key = ref.split(":", 1)
    return f"[`{key}`](@ref {'src' if kind == 'source' else 'asm'}-{key.replace('_', '-')})"


# Free text from the data file: a source or assumption key becomes a link to
# its entry, and any other token with an underscore (a file path, an
# identifier) is set in code, so Markdown does not read the underscore as
# emphasis.
def prose(text: str, data) -> str:
    keys = {**{k: "source" for k in data["sources"]},
            **{k: "assumption" for k in data["assumptions"]}}
    def repl(m):
        tok = m.group(0)
        core = tok.rstrip(".,;:)")
        tail = tok[len(core):]
        if core in keys:
            return basis_link(f"{keys[core]}:{core}") + tail
        return f"`{core}`{tail}"
    parts = re.split(r"(`[^`]*`|<[^>]*>)", text)
    return "".join(p if i % 2 else re.sub(r"[\w./-]*[A-Za-z0-9]_[\w./-]*", repl, p)
                   for i, p in enumerate(parts))


def check_refs(data) -> list[str]:
    errors = []
    used = {"source": set(), "assumption": set()}
    for u in data["unit"]:
        for field, ref in u["provenance"].items():
            kind, key = ref.split(":", 1)
            table = data["sources"] if kind == "source" else data["assumptions"]
            if key not in table:
                errors.append(f"{u['id']}: {field} names undefined {ref}")
            used[kind].add(key)
    # Gate sources are cited by the tests and assumptions, not by a unit field.
    gate_sources = {"iec_60076_5", "gems_2012", "cfr_431_196", "e3_meps_ris_2011"}
    for key in data["sources"]:
        if key not in used["source"] and key not in gate_sources:
            errors.append(f"source {key} is used by no unit")
    for key in data["assumptions"]:
        if key not in used["assumption"]:
            errors.append(f"assumption {key} is used by no unit")
    return errors


def series_section(series, units, data) -> list[str]:
    out = [f"### {series['id']}", "", prose(series["description"], data), ""]
    three = all(u["phases"] == 3 for u in units)
    half = any("uk_half_percent" in u for u in units)
    head = ["Unit", "kVA", "kV", "Group" if three else "Group or secondary", "uk (%)"] + \
        (["uk half (%)"] if half else []) + \
        ["P0 (W)", "Pk (W)", "X/R", "I0 (%)", "Taps", "Mounting"]
    out += ["| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    for u in units:
        col4 = u["vector_group"] if u["phases"] == 3 else \
            u.get("lv_configuration", "").replace("split_", "split ").replace("_", "-") or "—"
        row = [f"`{u['id']}`", fmt_num(u["s_rating_kVA"]), fmt_ratios(u["ratios_V"]), col4,
               fmt_num(u["uk_percent"])] + \
              ([fmt_num(u["uk_half_percent"]) if "uk_half_percent" in u else "—"] if half else []) + \
              [fmt_num(u["p0_W"]) if "p0_W" in u else "—",
               fmt_num(u["pk_W"]) if "pk_W" in u else "—", xr(u) or "—",
               fmt_num(u["i0_percent"]) if "i0_percent" in u else "—",
               fmt_taps(u.get("taps")) or "—", u.get("mounting", "").replace("_", " ")]
        out.append("| " + " | ".join(row) + " |")
    out.append("")
    # Basis of each field across the series, in field order.
    out += ["| Field | Basis |", "|---|---|"]
    for field, label in FIELD_LABEL.items():
        refs = []
        for u in units:
            ref = u["provenance"].get(field)
            if ref and ref not in refs:
                refs.append(ref)
        if refs:
            out.append(f"| {label} | {', '.join(basis_link(r) for r in refs)} |")
    out.append("")
    return out


def render(data) -> str:
    units_by_series: dict[str, list] = {}
    for u in data["unit"]:
        units_by_series.setdefault(u["series"], []).append(u)
    for us in units_by_series.values():
        us.sort(key=lambda u: (u["phases"], u["subtype"], u["s_rating_kVA"]))
    n_units = len(data["unit"])

    out = [
        "```@raw html",
        "<!-- Generated by scripts/generate_transformer_unit_reference.py from",
        "     data/transformer_types.toml. Do not edit; edit that file and regenerate. -->",
        "```",
        "",
        "# [Reference transformer units](@id transformer-unit-reference)",
        "",
        f"The {n_units} reference distribution-transformer units that "
        "[`transformer_unit`](@ref) returns, with the source or labeled assumption "
        "behind every value. Use this page to look up a unit's parameters or to "
        "check where a value comes from. Each unit is one rating of a unit that a "
        "utility purchase specification, a utility publication or a regulation "
        "class defines. A unit describes a plausible real transformer of its "
        "region, not the one installed in a given network. "
        "[`transformer_unit_parameters`](@ref) converts a unit's values to a "
        "transformer's own bases, and the opt-in pass 7 of [`augment_case`](@ref) "
        "writes them into matching transformers (see "
        "[Fill transformer data from reference units](@ref howto-transformer-units)). "
        "[Why distribution transformers differ](@ref transformer-types-explained) "
        "explains what sets the values and what a unit cannot tell you.",
        "",
        "```@docs",
        "transformer_units",
        "transformer_unit",
        "match_transformer_unit",
        "transformer_unit_parameters",
        "```",
        "",
        "## Reading the tables",
        "",
        "Impedance `uk` is the short-circuit impedance at rated current on the "
        "principal tap, on the unit's own rating. `P0` and `Pk` are the no-load "
        "loss and the load loss at rated current, and `I0` the no-load current "
        "at rated voltage in percent of rated current: the whole exciting "
        "current, whose reactive (magnetizing) part is √(I0² − (P0/S)²). A "
        "load loss and its impedance are at the reference temperature of "
        "their source: 75 °C for the units that follow IEC 60076-1, and "
        "55 °C for the North American units, whose losses follow from an "
        "efficiency that 10 CFR 431 defines at that temperature. For a "
        "split-phase unit, `uk half` is the impedance from the primary to "
        "one half of the secondary with the other half open, on the unit's "
        "rating at the half-winding voltage. Voltage ratios are rated primary/secondary "
        "voltages in kV, line to line for three-phase units; a unit offered at "
        "several primary voltages has the same parameters at each. Taps are "
        "off-circuit taps on the primary winding. The X/R column is derived, "
        "not printed in any source: the per-unit resistance is the load loss "
        "over the rating, and the reactance follows from the impedance.",
        "",
        "```math",
        r"r = \frac{P_k}{S_r}, \qquad x = \sqrt{u_k^2 - r^2}",
        "```",
        "",
        "Here ``S_r`` is the rated power in VA and ``u_k`` the impedance in per "
        "unit. A dash marks a value that no source or assumption gives; the "
        "loader returns `nothing` for it rather than a guess.",
        "",
        "Each value's basis is a source, read as printed (or by a rule the "
        "source states, such as the EU regulation's linear interpolation between "
        "rated powers), or a labeled assumption, listed with its reasons under "
        "[Assumptions](#Assumptions). `transformer_unit(id).provenance` returns "
        "the same basis for each field. Sources are graded A (a regulation or "
        "international standard) or B (a utility document, or a government report "
        "that reproduces a standard's table); an assumption is "
        "grade C. Manufacturer documents only corroborate an assumption in the "
        "data file and define no unit.",
        "",
        "## Impedance, X/R and losses against rating",
        "",
        "Each marker in the three figures stands for a three-phase unit of the tables "
        "below.",
        "",
        f"![Short-circuit impedance of every three-phase unit against rating, with the IEC 60076-5 minimum]({FIGS}/impedance.svg)",
        "",
        "The dashed step is the recognized minimum impedance of IEC 60076-5 "
        "Table 1. Units of both Australian utilities sit below it at 25 kVA (and "
        "Horizon Power at 63 kVA), and the flat ENWL impedance sits below it from "
        "800 kVA; the test suite records these units by name.",
        "",
        f"![X/R ratio of every three-phase unit with a load loss, against rating]({FIGS}/x_over_r.svg)",
        "",
        f"![No-load and load losses of the EU Tier 1 and Tier 2 classes and the ENWL units, against rating]({FIGS}/losses.svg)",
        "",
        "## Units by series",
        "",
    ]
    for s in data["series"]:
        out += series_section(s, units_by_series.get(s["id"], []), data)

    out += ["## Sources", ""]
    for key, s in data["sources"].items():
        out += [f'### [`{key}`](@id src-{key.replace("_", "-")})', "",
                f"Grade {s['grade']}. {s['citation']}."
                + (f" <{s['url']}>" if "url" in s else ""), "", prose(s["note"], data), ""]
    out += ["## Assumptions", "",
            "Each assumption stands until a source replaces it; its basis says "
            "which source would.", ""]
    for key, a in data["assumptions"].items():
        out += [f'### [`{key}`](@id asm-{key.replace("_", "-")})', "",
                prose(a["statement"], data), "", f"Basis: {prose(a['basis'], data)}", ""]
    out += [
        "## Not covered",
        "",
        "- North American three-phase pad-mounted units and the three-phase "
        "classes of 10 CFR 431.196 are not in the data.",
        "- Single-phase units of the UK and EU are not in the data. ENWL ES322 "
        "Table 1 gives their losses but no impedance.",
        "- Queensland losses rest on the EU proxy: the Australian MEPS tables "
        "(AS 2374.1.2) have not been read.",
        "- Zero-sequence impedance, core construction (three-limb or five-limb) "
        "and the split of a center-tapped unit's impedance between its half "
        "windings are not given for any unit.",
        "",
    ]
    return "\n".join(out)


# Lines of prose (outside code, math, links' targets, HTML comments and image
# lines) with a bare word-internal underscore, which Markdown would read as
# emphasis; the docs build rejects them (docs/rendered_markup.jl).
def bare_underscores(text: str) -> list[str]:
    bad, fenced = [], False
    for n, line in enumerate(text.splitlines(), 1):
        if line.startswith("```"):
            fenced = not fenced
            continue
        if fenced or line.startswith(("<!--", "     ", "![")) or line.startswith("#"):
            continue
        plain = re.sub(r"``[^`]*``|`[^`]*`|\(@[^)]*\)|<[^>]*>", "", line)
        if re.search(r"[A-Za-z0-9]_[A-Za-z0-9]", plain):
            bad.append(f"line {n}: bare underscore in prose: {line[:80]}")
    return bad


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--write", action="store_true")
    g.add_argument("--check", action="store_true")
    args = ap.parse_args()
    data = tomllib.loads(DATA.read_text())
    errors = check_refs(data)
    text = render(data)
    errors += bare_underscores(text)
    for e in errors:
        print(e, file=sys.stderr)
    if args.check:
        if not PAGE.is_file() or PAGE.read_text() != text:
            print(f"stale: {PAGE.relative_to(ROOT)}; run with --write", file=sys.stderr)
            return 1
        return 1 if errors else 0
    PAGE.write_text(text)
    print(f"wrote {PAGE.relative_to(ROOT)}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())

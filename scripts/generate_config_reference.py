#!/usr/bin/env python3
"""Generate the configuration reference page and JSON Schema from the defaults.

Sources: config/default.toml (keys, defaults, kinds and order) and
config/reference.toml (what each key does, its unit, the Findings it decides,
the entry points that read it, open tables and retired keys).

Outputs: docs/src/config_reference.md and schemas/config.schema.json.

    python3 scripts/generate_config_reference.py --write
    python3 scripts/generate_config_reference.py --check   # CI: fail when stale

The check also fails when a default has no reference entry, an entry names no
default, or an entry cites a Finding code missing from the Finding registry.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULTS = ROOT / "config/default.toml"
REFERENCE = ROOT / "config/reference.toml"
REGISTRY = ROOT / "generated/finding-registry.json"
PAGE = ROOT / "docs/src/config_reference.md"
SCHEMA = ROOT / "schemas/config.schema.json"
SCHEMA_ID = "https://github.com/frederikgeth/BMOPFTools.jl/schemas/config.schema.json"
BAND_PARENT = ("operational", "feeder_length")
WILDCARD = "*"


# ── reading ─────────────────────────────────────────────────────────────────

def leaves(table: dict, open_tables: set[str], prefix: tuple = ()):
    """Yield (path tuple, value) for each key, stopping at open tables."""
    for key, value in table.items():
        path = prefix + (key,)
        if isinstance(value, dict) and ".".join(path) not in open_tables:
            yield from leaves(value, open_tables, path)
        else:
            yield path, value


def reference_key(path: tuple) -> str:
    """The reference.toml key of a default: band names become `*`."""
    if path[: len(BAND_PARENT)] == BAND_PARENT and len(path) == len(BAND_PARENT) + 2:
        path = BAND_PARENT + (WILDCARD,) + path[len(BAND_PARENT) + 1 :]
    return ".".join(path)


def kind(value) -> str:
    if isinstance(value, bool):
        return "bool"
    if isinstance(value, int):
        return "integer"
    if isinstance(value, float):
        return "float"
    if isinstance(value, str):
        return "string"
    if isinstance(value, list):
        return "array"
    if isinstance(value, dict):
        return "table"
    raise TypeError(f"unsupported TOML value {value!r}")


def load():
    defaults = tomllib.loads(DEFAULTS.read_text())
    reference = tomllib.loads(REFERENCE.read_text())
    return defaults, reference


def entries(reference: dict) -> dict[str, dict]:
    skip = {"open_tables", "retired", "section"}
    return {k: v for k, v in reference.items() if k not in skip}


def validate(defaults: dict, reference: dict) -> list[str]:
    errors: list[str] = []
    open_tables = set(reference.get("open_tables", []))
    ref = entries(reference)
    seen: set[str] = set()
    for path, _ in leaves(defaults, open_tables):
        key = reference_key(path)
        seen.add(key)
        if key not in ref:
            errors.append(f"config/default.toml `{'.'.join(path)}` has no entry `{key}` in config/reference.toml")
    for key in ref:
        if key not in seen:
            errors.append(f"config/reference.toml entry `{key}` names no key of config/default.toml")
    for section in defaults:
        if section not in reference.get("section", {}):
            errors.append(f"config/reference.toml has no [section.{section}]")
    codes = {f["code"] for f in json.loads(REGISTRY.read_text())["findings"]}
    for key, entry in ref.items():
        for field in ("effect", "unit", "findings", "used_by"):
            if field not in entry:
                errors.append(f"config/reference.toml `{key}` lacks `{field}`")
        items = entry.get("items")
        if items is not None and items != "string":
            errors.append(f"config/reference.toml `{key}` has items = {items!r}; only \"string\" is defined")
        if "pattern" in entry:
            re.compile(entry["pattern"])
        for code in entry.get("findings", []):
            if code not in codes:
                errors.append(f"config/reference.toml `{key}` cites `{code}`, which is not in the Finding registry")
    return errors


# ── JSON Schema ─────────────────────────────────────────────────────────────

def value_schema(value, description: str | None = None, items: str | None = None,
                 pattern: str | None = None) -> dict:
    k = kind(value)
    out: dict
    if k == "bool":
        out = {"type": "boolean"}
    elif k == "integer":
        out = {"type": "integer"}
    elif k == "float":
        # load_config accepts an integer where the default is a float.
        out = {"type": "number"}
    elif k == "string":
        out = {"type": "string"}
        if pattern:
            out["pattern"] = pattern
    elif k == "array":
        # An empty default holds numbers unless its reference entry declares
        # `items = "string"`.
        item = value[0] if value else ("" if items == "string" else 0.0)
        out = {"type": "array", "items": value_schema(item)}
    else:
        raise TypeError(k)
    out["default"] = value
    if description:
        out["description"] = description
    return out


def table_schema(table: dict, path: tuple, reference: dict, open_tables: set[str]) -> dict:
    ref = entries(reference)
    props: dict = {}
    for key, value in table.items():
        sub = path + (key,)
        dotted = ".".join(sub)
        desc = ref.get(reference_key(sub), {}).get("effect")
        items = ref.get(reference_key(sub), {}).get("items")
        pattern = ref.get(reference_key(sub), {}).get("pattern")
        if dotted in open_tables:
            props[key] = {"type": "object", "description": desc} if desc else {"type": "object"}
        elif isinstance(value, dict):
            props[key] = table_schema(value, sub, reference, open_tables)
        else:
            props[key] = value_schema(value, desc, items, pattern)
    # Optional multi-boundary policy under each feeder-length band.
    if path[: len(BAND_PARENT)] == BAND_PARENT and len(path) == len(BAND_PARENT) + 1:
        props["multi_boundary"] = {
            "type": "object",
            "description": "Thresholds for zones with more than one qualified supply-boundary bus; absent by default.",
            "additionalProperties": False,
            "properties": {k: value_schema(v, ref.get(reference_key(path + (k,)), {}).get("effect"))
                           for k, v in table.items() if not isinstance(v, dict)},
        }
    out = {"type": "object", "additionalProperties": False, "properties": props}
    section = reference.get("section", {}).get(path[0]) if len(path) == 1 else None
    if section:
        out["title"] = section["title"]
    return out


def add_retired(schema: dict, retired: list[str]) -> None:
    """Retired keys stay valid (load_config warns and drops them)."""
    for dotted in retired:
        node = schema
        parts = dotted.split(".")
        for part in parts[:-1]:
            props = node.setdefault("properties", {})
            node = props.setdefault(part, {"type": "object", "additionalProperties": False,
                                           "properties": {}, "deprecated": True})
        node.setdefault("properties", {})[parts[-1]] = {
            "deprecated": True,
            "description": "Retired: accepted for compatibility, ignored with a warning.",
        }


def build_schema(defaults: dict, reference: dict) -> dict:
    open_tables = set(reference.get("open_tables", []))
    body = table_schema(defaults, (), reference, open_tables)
    body.pop("title", None)
    add_retired(body, reference.get("retired", []))
    return {
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "$id": SCHEMA_ID,
        "title": "BMOPFTools threshold configuration",
        "description": ("Generated from config/default.toml and config/reference.toml by "
                        "scripts/generate_config_reference.py; do not edit. Every key is optional: "
                        "a file is merged over the packaged defaults."),
        **body,
    }


# ── Markdown ────────────────────────────────────────────────────────────────

def fmt(value) -> str:
    if isinstance(value, bool):
        return "`true`" if value else "`false`"
    if isinstance(value, str):
        return f'`"{value}"`'
    if isinstance(value, list):
        return "`[" + ", ".join(fmt(v).strip("`") for v in value) + "]`"
    if isinstance(value, float):
        text = repr(value)
        if "e" in text:
            mant, exp = text.split("e")
            return f"`{mant.rstrip('0').rstrip('.') if '.' in mant else mant}e{int(exp)}`"
        return f"`{value:g}`" if abs(value) < 1e6 else f"`{value:.0f}`"
    return f"`{value}`"


def cell(text: str) -> str:
    return text.replace("\n", " ").replace("|", "\\|")


def section_rows(section: str, table: dict, reference: dict, open_tables: set[str]):
    ref = entries(reference)
    rows: dict[str, dict] = {}
    for path, value in leaves({section: table}, open_tables):
        key = reference_key(path)
        row = rows.setdefault(key, {"defaults": [], "kind": kind(value)})
        if WILDCARD in key.split("."):
            band = path[len(BAND_PARENT)]
            row["defaults"].append(f"{band} {fmt(value)}")
        elif ".".join(path) in open_tables:
            row["defaults"].append(", ".join(f"`{name}`" for name in value))
            row["kind"] = "table"
        else:
            row["defaults"].append(fmt(value))
    for key, row in rows.items():
        entry = ref[key]
        yield key, row, entry


def build_page(defaults: dict, reference: dict) -> str:
    open_tables = set(reference.get("open_tables", []))
    sections = reference.get("section", {})
    out: list[str] = []
    w = out.append
    w("```@raw html")
    w("<!-- Generated by scripts/generate_config_reference.py from config/default.toml")
    w("     and config/reference.toml. Do not edit; edit those files and regenerate. -->")
    w("```")
    w("")
    w("# [Configuration reference](@id config-reference)")
    w("")
    w("Every key of the threshold configuration, with its packaged default, kind,")
    w("unit, what it controls, and the Findings it decides. The packaged defaults in")
    w("`config/default.toml` are also the schema: [`load_config`](@ref) and the")
    w("`config=` keyword of [`analyze`](@ref) and [`augment_case`](@ref) reject a key")
    w("not listed here and a value of another kind. An integer is accepted where the")
    w("default is a float. To change a value, see")
    w("[Configure thresholds](@ref howto-thresholds).")
    w("")
    w("The same information is published as a JSON Schema,")
    w("[`schemas/config.schema.json`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/schemas/config.schema.json).")
    w("An editor with a TOML language server (Taplo, or Even Better TOML in VS Code)")
    w("completes and checks a configuration file that starts with")
    w("")
    w("```toml")
    w("#:schema https://raw.githubusercontent.com/frederikgeth/BMOPFTools.jl/main/schemas/config.schema.json")
    w("```")
    w("")
    w("Verification and solver tolerances are keyword arguments of the functions that")
    w("use them, the admittance cutoffs of the Ybus functions are a")
    w("[`YbusCutoffs`](@ref) argument, and augmentation defaults (voltage bands,")
    w("power factors, sizing) are fields of the augmentation recipe. None of them is")
    w("in this file.")
    w("")
    for section, table in defaults.items():
        meta = sections[section]
        w(f"## `[{section}]`: {meta['title']}")
        w("")
        w(meta["intro"].strip())
        w("")
        w("| Key | Default | Kind | Unit | Effect | Findings | Used by |")
        w("|---|---|---|---|---|---|---|")
        for key, row, entry in section_rows(section, table, reference, open_tables):
            findings = ", ".join(f"`{c}`" for c in entry["findings"]) or "—"
            used = ", ".join(f"`{u}`" for u in entry["used_by"])
            w(f"| `{key}` | {cell(' / '.join(row['defaults']))} | {row['kind']} | "
              f"{cell(entry['unit']) or '—'} | {cell(entry['effect'])} | {findings} | {used} |")
        w("")
    # Reverse index: Finding → keys.
    by_code: dict[str, list[str]] = {}
    for key, entry in entries(reference).items():
        for code in entry["findings"]:
            by_code.setdefault(code, []).append(key)
    w("## Findings and the keys that decide them")
    w("")
    w("| Finding | Keys |")
    w("|---|---|")
    for code in sorted(by_code):
        w(f"| `{code}` | {', '.join(f'`{k}`' for k in by_code[code])} |")
    w("")
    w("## Retired keys")
    w("")
    w("Earlier releases read these keys. A file that still sets one loads, with a")
    w("warning, and the key is ignored.")
    w("")
    for key in reference.get("retired", []):
        w(f"- `{key}`")
    w("")
    w("## Packaged defaults")
    w("")
    w("The complete `config/default.toml` of this version, with the reasoning for")
    w("each value in its comments.")
    w("")
    w("````toml")
    w(DEFAULTS.read_text().rstrip("\n"))
    w("````")
    return "\n".join(out) + "\n"


def render() -> tuple[str, str, list[str]]:
    defaults, reference = load()
    errors = validate(defaults, reference)
    if errors:
        return "", "", errors
    page = build_page(defaults, reference)
    schema = json.dumps(build_schema(defaults, reference), indent=2, ensure_ascii=False) + "\n"
    return page, schema, []


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--write", action="store_true")
    mode.add_argument("--check", action="store_true")
    args = parser.parse_args()
    page, schema, errors = render()
    if errors:
        for e in errors:
            print(f"error: {e}", file=sys.stderr)
        return 1
    if args.write:
        PAGE.write_text(page)
        SCHEMA.write_text(schema)
        print(f"wrote {PAGE.relative_to(ROOT)} and {SCHEMA.relative_to(ROOT)}")
        return 0
    stale = [p.relative_to(ROOT) for p, text in ((PAGE, page), (SCHEMA, schema))
             if not p.exists() or p.read_text() != text]
    if stale:
        print("stale configuration reference outputs: " + ", ".join(map(str, stale)), file=sys.stderr)
        print("run: python3 scripts/generate_config_reference.py --write", file=sys.stderr)
        return 1
    print("Configuration reference: up to date")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Check or assemble the changelog fragments in changelog.d/.

Each pull request with a user-visible change adds one new file,
``changelog.d/<topic>.md``, instead of editing the top of CHANGELOG.md. New
files never conflict, so parallel pull requests no longer collide on the
changelog. At release time ``--write`` moves every fragment, in file-name
order, to the top of the bullet list under the first ``## `` heading of
CHANGELOG.md and deletes the fragments.

A fragment holds one or more Markdown bullets: the first line starts with
``- ``, and the other lines are further bullets, indented continuation
lines, or blank lines.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CHANGELOG = ROOT / "CHANGELOG.md"
FRAGMENTS = ROOT / "changelog.d"
IGNORED = {"README.md"}


def fragments() -> list[Path]:
    if not FRAGMENTS.is_dir():
        return []
    return sorted(p for p in FRAGMENTS.iterdir() if p.is_file() and p.name not in IGNORED)


def validate(path: Path) -> list[str]:
    name = path.relative_to(ROOT).as_posix()
    if path.suffix != ".md":
        return [f"{name}: fragments must be .md files"]
    lines = path.read_text().rstrip().splitlines()
    if not lines or not lines[0].startswith("- "):
        return [f"{name}: a fragment must start with a '- ' bullet"]
    errors = []
    for number, line in enumerate(lines, start=1):
        if line and not (line.startswith("- ") or line.startswith("  ")):
            errors.append(f"{name}:{number}: expected a '- ' bullet or an indented continuation line")
    return errors


def assemble(text: str, bullets: list[str]) -> str:
    lines = text.splitlines(keepends=True)
    heading = next((i for i, line in enumerate(lines) if line.startswith("## ")), None)
    if heading is None:
        raise ValueError("CHANGELOG.md has no '## ' release heading")
    insert = next(
        (i for i in range(heading + 1, len(lines))
         if lines[i].startswith("- ") or lines[i].startswith("## ")),
        len(lines),
    )
    block = "".join(bullet.rstrip() + "\n" for bullet in bullets)
    if insert < len(lines) and lines[insert].startswith("## "):
        block += "\n"
    elif insert == len(lines) and lines and lines[-1].strip():
        block = "\n" + block
    return "".join(lines[:insert]) + block + "".join(lines[insert:])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true", help="validate fragments")
    mode.add_argument("--write", action="store_true", help="fold fragments into CHANGELOG.md")
    args = parser.parse_args()
    paths = fragments()
    errors = [error for path in paths for error in validate(path)]
    if errors:
        print("\n".join(f"error: {error}" for error in errors))
        return 1
    if args.check:
        print(f"changelog fragments: {len(paths)} valid")
        return 0
    if not paths:
        print("no changelog fragments to assemble")
        return 0
    bullets = [path.read_text().strip() for path in paths]
    CHANGELOG.write_text(assemble(CHANGELOG.read_text(), bullets))
    for path in paths:
        path.unlink()
    print(f"assembled {len(paths)} fragments into CHANGELOG.md")
    return 0


if __name__ == "__main__":
    sys.exit(main())

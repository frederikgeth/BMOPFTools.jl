#!/usr/bin/env python3
"""Check the documentation sources for Markdown that renders unintentionally.

A wrapped line that starts with a number of three or more digits followed by
``.`` or ``)`` (a year or a page number, for example ``2004.``) is read by
CommonMark as the start of a numbered list. Inside a bulleted reference it
renders as an empty numbered item in the middle of the entry. Ordered lists in
these pages never reach 100 items, so such a line is always a wrapping
accident: rewrap the paragraph so the number is not at the start of a line.

Fenced code blocks are skipped. Run from anywhere:

    python3 scripts/check_docs_markdown.py

Exits non-zero and lists every offending line.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DOCS = REPO / "docs" / "src"
NUMBER_AT_LINE_START = re.compile(r"^\s*\d{3,}[.)](\s|$)")
FENCE = re.compile(r"^\s*(```|~~~)")


def problems(path: Path) -> list[tuple[int, str]]:
    found = []
    in_fence = False
    for lineno, line in enumerate(path.read_text().splitlines(), start=1):
        if FENCE.match(line):
            in_fence = not in_fence
            continue
        if not in_fence and NUMBER_AT_LINE_START.match(line):
            found.append((lineno, line))
    return found


def main() -> int:
    bad = 0
    for path in sorted(DOCS.rglob("*.md")):
        for lineno, line in problems(path):
            rel = path.relative_to(REPO)
            print(f"{rel}:{lineno}: wrapped line starts like a numbered list "
                  f"item; rewrap it: {line.strip()}", file=sys.stderr)
            bad += 1
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

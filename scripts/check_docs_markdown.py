#!/usr/bin/env python3
"""Check the documentation sources for Markdown that renders unintentionally.

A wrapped line that starts with a number of three or more digits followed by
``.`` or ``)`` (a year or a page number, for example ``2004.``) is read by
CommonMark as the start of a numbered list. Inside a bulleted reference it
renders as an empty numbered item in the middle of the entry: rewrap the
paragraph so the number is not at the start of a line. A number that is one
more than the previous item of the same list (``100.`` after ``99.``, as in
the bibliography) and has the same indentation continues that list and is
accepted. The list ends at the next line that is not indented under its item.

A page must also read the same whenever it is opened, so it does not cite this
repository's issues or pull requests: ``#590`` standing on its own, or a link
to this repository's ``issues/`` or ``pull/`` pages. State what the package
does instead (see the writing guide). An upstream reference such as
``powerio#968`` and the link to the issue tracker itself are not matched.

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
NUMBER_AT_LINE_START = re.compile(r"^\s*(\d+)[.)](\s|$)")
TRACKER_REFERENCE = re.compile(
    r"(?<![\w/&])#\d{2,}\b|frederikgeth/BMOPFTools\.jl/(?:issues|pull)/\d+")
FENCE = re.compile(r"^\s*(```|~~~)")


NUMBERED = "wrapped line starts like a numbered list item; rewrap it"
TRACKER = ("cites an issue or pull request of this repository; state what "
           "the package does instead")


def problems(path: Path) -> list[tuple[int, str, str]]:
    found = []
    in_fence = False
    item = None  # (indentation, number) of the open list item
    for lineno, line in enumerate(path.read_text().splitlines(), start=1):
        indent = len(line) - len(line.lstrip())
        match = None if in_fence else NUMBER_AT_LINE_START.match(line)
        if item and line.strip() and indent <= item[0] and not match:
            item = None
        if FENCE.match(line):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        if match:
            number = int(match[1])
            if item is None or indent <= item[0]:
                if number < 100 or item == (indent, number - 1):
                    item = (indent, number)
                else:
                    found.append((lineno, line, NUMBERED))
            elif number >= 100:
                found.append((lineno, line, NUMBERED))
        if TRACKER_REFERENCE.search(line):
            found.append((lineno, line, TRACKER))
    return found


def main() -> int:
    bad = 0
    for path in sorted(DOCS.rglob("*.md")):
        for lineno, line, reason in problems(path):
            rel = path.relative_to(REPO)
            print(f"{rel}:{lineno}: {reason}: {line.strip()[:160]}",
                  file=sys.stderr)
            bad += 1
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

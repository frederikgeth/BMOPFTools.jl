## What and why

<!-- One purpose per pull request. What changes, and why is it needed? -->

## Evidence

<!-- How do you know it is correct? For numerical behavior, say where the
expected values come from: OpenDSS, a closed form, a published value, or a
conservation law. Expected values must not come from the code under test. -->

## Checklist

- [ ] Tests added or updated (positive, negative, and boundary cases where a
      contract changes).
- [ ] `python3 scripts/generate_finding_registry.py --check` and
      `python3 scripts/generate_executable_knowledge.py --check` pass.
- [ ] Docstrings and docs updated for public API changes.
- [ ] `CHANGELOG.md` entry added for user-visible changes.
- [ ] I have read and can explain every changed line, including any
      AI-assisted changes.

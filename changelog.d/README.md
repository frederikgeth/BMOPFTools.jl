# Changelog fragments

Add one new file per pull request with a user-visible change, for example
`changelog.d/ccopt-solver.md`, holding one or more Markdown bullets in the
style of `CHANGELOG.md`:

```markdown
- What changed for a user of the package, then why, then how it was checked.
```

Do not edit `CHANGELOG.md` directly. New files never conflict, so parallel
pull requests no longer collide on the changelog. At release (or in a
housekeeping pull request) run `python3 scripts/assemble_changelog.py --write`,
which moves the fragments, in file-name order, to the top of the current
release section and deletes them. CI runs `--check`.

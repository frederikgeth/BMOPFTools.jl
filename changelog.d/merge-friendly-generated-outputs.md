- Parallel pull requests no longer conflict on the generated exports or the
  changelog. The executable-knowledge export (schema 0.7.0) and the Finding
  registry (schema 0.2.0) drop every value that changed in nearly every pull
  request: the corpus hash, record and Finding counts, the hash of
  `docs/src/findings.md`, and per-file hashes of shared sources. A record's
  `source.sha256` is now the digest of that record's own content, so it
  changes only when the record does. Fixture records keep per-file hashes.
  `explain_finding` no longer returns `documentation.sha256`, and the
  execution response schema moves to 0.7.0. Changelog entries now go in
  `changelog.d/` fragments, which `scripts/assemble_changelog.py` folds into
  `CHANGELOG.md` at release. In a demonstration, two branches that each added
  a Finding and edited `knowledge/executable.toml` conflicted in four files
  under the old layout and merged cleanly, passing both `--check` gates, under
  the new one.

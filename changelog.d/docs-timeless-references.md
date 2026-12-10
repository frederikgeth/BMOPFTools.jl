- Documentation: pages and docstrings no longer cite this repository's issue
  or pull request numbers, or describe earlier behavior; they state what the
  package does. `scripts/check_docs_markdown.py` rejects such references in
  `docs/src`, and the writing guide records the rule. The
  `internal_transformer_grounding` ineligibility reason of `GroundingEdit`
  drops its issue number; no Finding code changes.

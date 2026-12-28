# Repository guidance for coding agents

Use American English for repository-authored prose, comments, docstrings,
diagnostic messages, and new identifiers (for example, analyze, behavior,
center, modeling, optimization, and license). Follow the spelling and
compatibility exceptions in `docs/src/dev/style_guide.md`: preserve existing
API names, serialized keys, accepted input aliases, Finding codes, paths,
published documentation anchors, external protocol strings,
quoted text, publication titles, proper names, and upstream license text.
Regenerate derived files from their sources rather than editing them by hand.
Before writing documentation, docstrings, or Finding messages, read
`docs/src/dev/writing_guide.md`: decide the page type, follow its rules on
claims and evidence, and open one exemplar page of the same type. Use its
patterns-to-avoid table only as a last editing pass.

Read `ARCHITECTURE.md` before changing scientific contracts or cross-repository metadata. This repository owns executable package behavior: APIs, applicability checks, structured results, Finding codes, fixtures, and executable export records. The sibling `multi-graph-book` owns scientific prose, evidence status, misconceptions, and stable `PSK-*` identities.

For scientific guardrails:

1. Link behavior to a stable PSK ID; do not restate or independently revise the scientific claim here.
2. Declare the supported domain in code and metadata. Return an explicit inapplicable or indeterminate result outside that domain instead of guessing.
3. Use stable Finding codes and structured evidence. Match and test codes, not message text.
4. Add positive, negative, boundary, and serialization tests, plus a minimized fixture when a failure witness is central.
5. Update `knowledge/executable.toml`, regenerate the executable export, and run its stale-output/schema checks whenever an API, Finding, fixture, or source path changes.
6. Do not edit the sibling book's generated pair manifest from this repository; repin it from the book after both sides are reviewed.
7. Keep execution adapters curated and thin. Do not expose arbitrary Julia
   evaluation or infer source-to-target mappings. Add or update a CI-tested
   recipe when promoting a contract into the JSON execution interface.

For tests and numerical code:

1. Take expected values from evidence independent of the code under test: an
   OpenDSS cross-check, a closed-form case, a published value, or a
   conservation law. Never paste the implementation's output in as the
   expected result.
2. Take tolerances from `test/tolerances.jl`, or name a local constant and
   say what sets it; do not add raw `atol=`/`rtol=` literals (a test counts
   them). An exact comparison with zero is acceptable only for a sentinel (a
   field that is absent or zero by construction), not for a computed quantity.
3. Record a new kind of evidence for a model component in
   `knowledge/validation_matrix.toml`. Cite the test sets that carry it, with
   the observable and the threshold read from the assertions, not from a file
   header or a test-set name. A test checks that the references resolve and
   that recorded tolerances match the comparison calls; it cannot check that
   the claim is true.
4. Keep `test/package_quality_tests.jl` passing (Aqua, ExplicitImports). Do
   not add a dependency without a `[compat]` entry.

For Git: work on a branch, never commit to `main`, never force-push or rewrite
published history, and keep each pull request to one purpose. Put changelog
entries in a new `changelog.d/<topic>.md` file, not in `CHANGELOG.md`, and on
a merge conflict in generated output regenerate it instead of resolving it by
hand (see "Parallel pull requests and generated files" in
`docs/src/dev/contributing.md`). Planning notes
for multi-session work are temporary; delete them when the work merges.

Where things live:

- `src/BMOPFTools.jl` the module, exports, and the `Finding` type;
  `src/io/` import, export, result I/O, and nodal admittance assembly;
  `src/validation/` schema, domain, integrity, and solution checks;
  `src/analysis/` inspection passes; `src/report/` the Finding registry and
  report renderers; `src/augmentation/` case preparation and manifests;
  `src/lineconstants/` conductor geometry to impedance; `src/network/`
  simplification and Kron reduction; `src/network_tables/` the network as typed
  arrays (internal); `src/execution/` the JSON execution
  interface; `src/knowledge/` scientific contracts.
- `ext/BMOPFOpfExt/` everything that needs JuMP: power flow, OPF, feasibility
  OPF, per-unit scaling, and one file per network element.
- `test/` one `*_tests.jl` file per topic, included from `test/runtests.jl`;
  `test/data/` fixtures with provenance; `test/fixtures/negative/` minimized
  failure witnesses.
- `docs/src/` the built site (every page is listed in `docs/make.jl`);
  `docs/src/findings.md` is the source of the Finding registry.
- `knowledge/`, `generated/`, `schemas/`, `recipes/` executable metadata and
  its generated export; `scripts/` generators and gates; `bin/` CLI and MCP
  launchers.

Run one part of the suite while developing; the full suite is the gate:

```bash
julia --project=test --startup-file=no test/run_selected.jl --list
julia --project=test --startup-file=no test/run_selected.jl opf_warm_start "IBR element"
```

Primary gates:

```bash
python3 scripts/generate_finding_registry.py --check
python3 scripts/generate_executable_knowledge.py --check
julia --project=test --startup-file=no -e \
  'using Test, BMOPFTools; include("test/scientific_contract_tests.jl"); include("test/executable_knowledge_tests.jl"); include("test/execution_interface_tests.jl")'
julia --project=test --startup-file=no test/runtests.jl
```

The executable metadata export is a package discovery surface, not a replacement for runtime API documentation or the book's scientific knowledge base.

# Contributing & workflow

This page is the entry point for contributors: it says what you can
contribute, what a pull request needs, and how to run the tests and the docs
build locally.

BMOPFTools supports the IEEE PES Task Force on *Benchmarking Multiconductor
OPF for Distribution Systems*. The Task Force owns the JSON data model and the
official benchmark data releases. This repository provides the tooling around
them; draft benchmarks are collected in the companion
[BMOPFDraftData](https://github.com/frederikgeth/BMOPFDraftData) repository. Contributions of all kinds are welcome:
draft cases, tooling, documentation, and feedback on the data model itself.

Use **American English** for repository-authored text and new identifiers;
the [spelling policy](style_guide.md#Spelling) lists examples and the exceptions
for existing interfaces, citations, and upstream material.

The rest of the Developer guide covers the conventions and guard-rails:

- [Style guide](style_guide.md): Julia style and the project-specific
  invariants, split into what CI enforces, what we follow, and where we are
  heading.
- [Writing guide](writing_guide.md): how documentation pages, docstrings,
  and Finding messages are written, for both audiences.
- [Versioning & the data model](versioning.md): the two version axes (package
  SemVer and the BMOPF spec version), the migration requirement, and how
  data-model changes go through the Task Force.
- [OPF engine: design & runtime contracts](opf_engine.md): the correctness bar
  for the reference optimizer and the modeling preferences for new
  constraints.
- [Profiling pipeline](profiling.md): where a new check belongs, what makes a
  good new Finding, and what is out of scope.

## Ways to contribute

| Kind | Where it goes | What review looks at |
|---|---|---|
| **Bug reports & questions** | Issue tracker | A minimal reproducer; for conversion bugs, the source `.dss` snippet. |
| **New network cases (draft)** | PR to BMOPFDraftData (see below) | CC BY 4.0 license; conversion sanity. Perfection not required. |
| **Tooling / analysis** | PR | Tests, docstrings, finding-code catalog, coverage. |
| **Documentation & tutorials** | PR | Accuracy against the code, and no overlap with existing tutorials; see the [writing guide](writing_guide.md). |
| **Data-model feedback** | `docs/taskforce_feedback.md` → Task Force | Goes through the Task Force process, not merged here on its own; see [Versioning](versioning.md). |

## Contributing a network case

### Draft benchmarks vs. official benchmarks

There are two tiers of benchmark, and they are governed differently:

- **Draft benchmarks** are collected in BMOPFDraftData. They do not need
  to be perfect. The requirement is that the data is licensed CC BY 4.0 and
  that you have the right to release it that way. A draft case is a useful
  contribution even with open warnings or rough edges.
- **Official benchmarks** fall under Task Force governance. Contributing a
  case does not mean the Task Force will adopt it as an official benchmark;
  that is a separate process the Task Force decides.

### Adding a draft case

1. **Convert** your source with [`from_dss`](../conversion.md) (OpenDSS in,
   BMOPF `Dict` out).
2. **Sanity-check** with [`analyze`](../analysis.md): read the findings and make
   sure nothing is badly wrong. Aim to clear `E.` (error) findings, but a draft
   with understood warnings is still welcome — read the
   [finding-code reference](../findings.md).
3. **Cross-check** against OpenDSS where you can: solve the case and compare it
   with the source deck's power flow, as in
   [solution projection and power-flow comparison](../solution_projection.md). A
   case that matches its source deck is more trustworthy than one that only
   parses, and the comparison helps when the Task Force later assesses it.
4. **Prepare** the case if it is destined to be an OPF benchmark — see
   [case augmentation](../augmentation.md) (`fix_case` → `add_generators` →
   `augment_case`), which records every change in a `TransformationManifest`.
5. **Open a pull request** against BMOPFDraftData, and confirm the license in
   the case header. Only small test fixtures, with their provenance, go under
   `test/data/` in this repository.

!!! note "Benchmark data lives outside this repository"
    The Task Force owns the official benchmark releases. Source networks,
    converted benchmark cases and their generation pipeline are kept in
    [BMOPFDraftData](https://github.com/frederikgeth/BMOPFDraftData), so they can
    be versioned, licensed and cited independently of the tooling. This
    repository bundles only small test fixtures under `test/data/`.

## Contributing tooling or analysis

A pull request that adds an analysis pass, a conversion fix, or an OPF feature
should include:

- **Tests** under `test/` (add the file to `test/runtests.jl`).
- **A docstring** on every exported or public name, listed on an API page.
  The test suite and the docs build (`checkdocs = :public`) both fail
  otherwise. Record a new or removed name in `test/public_api.toml`.
- **A `findings.md` row** if you introduce a new finding code, with its trigger
  and rationale, followed by `python3 scripts/generate_finding_registry.py --write`
  (the registry is generated from that page). Finding codes are a stable,
  matched-on API; see the [style guide](style_guide.md).
- **Coverage**: Codecov reports on every pull request; explain any drop.
  Coverage is reported for information and is not a merge gate.
- **Independent expected values**: numerical tests take their expected values
  from an OpenDSS cross-check, a closed-form case, a published value, or a
  conservation law, never from the output of the code under test. Tolerances
  come from `test/tolerances.jl`; see
  [Test tolerances](style_guide.md#Test-tolerances).
- **One purpose per pull request**, with a changelog fragment in
  `changelog.d/` for user-visible changes (see
  [Parallel pull requests and generated files](@ref contributing-parallel-prs)).
- **Understood code**: AI coding tools are welcome, but you must have read
  and be able to explain every line you submit.

See the [style guide](style_guide.md) for the full set of conventions.

## Contributing a tutorial

A new tutorial must not substantially overlap an existing one. Check the
[starting-point map](../choose_tutorial.md) first. A tutorial earns its own
page only if it teaches a workflow or feature that no existing tutorial walks
through. If your idea overlaps an existing tutorial, propose merging your
material into that page instead. When two pages drift into heavy overlap, we
consider merging them. Write the page to the [writing guide](writing_guide.md),
and list it in `docs/make.jl`.

## Local development loop

From the package root, set up the test environment once. The manifests are
not committed, so this resolves them for your checkout:

```sh
julia --project=test -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
```

Then run the tests:

```sh
# full test suite; tests that need JuMP, Ipopt or OpenDSSDirect are skipped
# when the package cannot be loaded, unless BMOPF_REQUIRE_TEST_DEPS=true (as in CI)
julia --project=test --startup-file=no test/runtests.jl

# the same suite in three processes, as in CI; each needs about 3.5 GB of memory
julia --project=test --startup-file=no test/run_parallel.jl 3

# one part of the suite: patterns match test-set names and included file names.
# The setup (imports, helpers) of the other test files is still evaluated.
julia --project=test --startup-file=no test/run_selected.jl --list
julia --project=test --startup-file=no test/run_selected.jl opf_warm_start "IBR element"

```

The parallel run takes its test files from `test/runtests.jl`, so a new file
needs no other entry. The processes are balanced with the times in
`test/test_unit_seconds.toml`. If one process regularly finishes much later than
the others, refresh them with `test/run_parallel.jl --update-times`.
Top-level helpers of a test file are global to the suite: give them a
file-specific prefix, so that no other file redefines them.

The DiffOpt, ExaModels and downstream-extension suites each have their own
environment; one CI job runs all three. Instantiate each one once, as in
`.github/workflows/ci.yml`; the downstream suite also develops the mock
extension package under `test/fixtures/MockOpfExtension`:

```sh
julia --project=test/diffopt -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
julia --project=test/diffopt test/diffopt/runtests.jl

julia --project=test/examodels -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
julia --project=test/examodels test/examodels/runtests.jl

julia --project=test/downstream -e 'using Pkg; Pkg.develop([PackageSpec(path="."), PackageSpec(path="test/fixtures/MockOpfExtension")]); Pkg.instantiate()'
julia --project=test/downstream test/downstream/runtests.jl
```

Integration tests on the restricted CSIRO and ENWL data run only when
`BMOPF_RESTRICTED_DATA` points at a BMOPFDraftData checkout; see
`test/RESTRICTED_DATA.md`.

The benchmark networks, their analysis reports and the pipeline that
generates them live in
[BMOPFDraftData](https://github.com/frederikgeth/BMOPFDraftData); run the
pipeline from that repository. The `scripts/generate_output.jl` and
`scripts/run_benchmark.jl` files in this repository are older copies that
differ from the ones there.

Build the documentation locally:

```sh
julia --project=docs -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
julia --project=docs docs/make.jl
# open docs/build/index.html
```

The build takes several minutes. It fails on a broken cross-reference, an
`@example` block that throws, a public docstring missing from the manual, or
Markdown that leaks into the rendered pages; the
[style guide](style_guide.md) lists
these checks.

One-off data-migration scripts live in `scripts/oneoff/`.

## [Scientific guardrails and generated metadata](@id contributing-guardrails)

BMOPFTools owns executable behavior: APIs, applicability checks, Findings,
fixtures, and exports. The companion book *What Power-Network Models
Preserve* owns the scientific claims and their stable `PSK-*` identities. Read `AGENTS.md` and
`ARCHITECTURE.md` before changing a scientific contract or cross-repository
metadata. In short: link behavior to a PSK id, declare the supported domain and
return an explicit inapplicable/indeterminate result outside it, match Finding
codes rather than message text, and add positive, negative, boundary and
serialization tests (with a minimized fixture when a failure witness is central).

The primary gates, also run in CI:

```sh
python3 scripts/generate_finding_registry.py --check
python3 scripts/generate_executable_knowledge.py --check
julia --project=test --startup-file=no -e 'using Test, BMOPFTools; include("test/scientific_contract_tests.jl"); include("test/executable_knowledge_tests.jl"); include("test/execution_interface_tests.jl")'
julia --project=test --startup-file=no test/runtests.jl
```

CI's metadata job also runs these checks, which need only Python 3.11:

```sh
python3 scripts/check_llms_entrypoint.py    # llms.txt is present, documented, and published
python3 scripts/check_docs_markdown.py      # no accidental numbered list, no issue or pull request numbers
python3 scripts/check_release_metadata.py   # bundled-schema fingerprint and dependency bounds
for g in scripts/diagrams/generate_*_diagrams.py; do python3 "$g" --check; done  # figures match their generators
python3 scripts/diagrams/figstyle.py --check  # the label cache holds no unused label
```

A figure with a generator under `scripts/diagrams/` is derived output: change
the script and rerun it, never the SVG. Every generator draws with the shared
`scripts/diagrams/figstyle.py`, which gives all figures the style of the Task
Force specification figures:

- **Labels are typeset by LaTeX.** `Svg.math` takes `J^{fr}_{k}` markup or raw
  LaTeX between dollar signs; `Svg.text` takes prose, with optional `$…$`
  spans. A superscript of letters is set upright, as a label; a lone variable
  letter in prose is set in math italic.
- **Labels are stored as outlines.** Each label is rendered once by
  `pdflatex` and `pdftocairo` into `scripts/diagrams/label_cache.json`, which
  is committed. A `--check` run therefore needs no TeX. A new or changed label
  needs both tools locally: run the generator without `--check`, then
  `figstyle.py --prune` to drop labels no figure uses.
- **Symbol colors are checked.** A math label drawn in a notation color must
  match the kind recorded for it in `figstyle.SYMBOLS`; a figure that draws a
  resistance brown fails its `--check`. A page that uses a symbol differently
  registers it with `register_symbols`. Data series use colors outside the
  notation palette.

The documentation job then compares the committed `llms.txt` with the copy
the docs build writes.

### Fixtures used as evidence

A fixture that supports a claim about the engine's physics or limits follows
the rules on [Verification design](../verification/design.md):

- **Name the wrong answer it is built against.** Choose a circuit on which two
  plausible readings of the quantity give different results, and load it hard
  enough that the difference exceeds the tolerance.
- **Take the expected value from evidence independent of the code under
  test**: an OpenDSS comparison, a closed form, a published value, or a
  conservation law. Never paste the implementation's output.
- **Recompute the checked quantity by another route** than the expression that
  produced it.
- **Take tolerances from `test/tolerances.jl`**, or name a local constant and
  say what sets it.
- **Where the fixture tells two readings apart, run the other reading as a
  control** and assert that it lands elsewhere, by margins rather than pasted
  values.
- **Record it in `knowledge/validation_matrix.toml`.** Give a check an `id` and
  the record fields (`question`, `alternative`, `controls`, `origin`) when it
  answers a review question; the integrity test checks the references.

### Executable discovery export

`knowledge/executable.toml` is the package-owned registry for executable contracts and Findings. The generator validates its source paths, exported API, fixture metadata, and Finding definitions, then writes:

- `generated/executable_knowledge.jsonl`, containing contract, API, Finding,
  fixture, and recipe records, one per line; and
- `generated/executable-knowledge-manifest.json`, containing package identity,
  the PSK and contract identifiers, and the sorted list of source paths.

After changing a Finding, fixture, contract, or a cited documentation page,
regenerate with `--write` and check with `--check`, as in the gates above.

The sibling book pins this export in its federated pair manifest. That link lets book retrieval expose an implemented guardrail without copying package semantics into the scientific registry.

The [JSON execution interface and recipes](../execution_interface.md) use these
same stable identifiers. Recipe metadata is canonical under `recipes/` and is
validated by the executable-knowledge generator.

### [Parallel pull requests and generated files](@id contributing-parallel-prs)

Most pull requests change the generated exports or the changelog, and several
are usually open at once. Both are laid out so that two pull requests that
change different things also change different lines. GitHub can then merge
the second one after the first without asking you to merge `main` and rerun CI.

The generated files follow two rules:

- **Each output line depends only on its own source item.** A record's
  `source.sha256` is the SHA-256 of that record's canonical JSON with the
  digest field removed. It changes only when the record changes. Whole-file
  hashes of shared sources do not appear: before schema 0.7.0, 101 of 107
  records hashed `knowledge/executable.toml`, so any two pull requests that
  touched it conflicted on every one of those lines. Only fixture records keep
  per-file hashes, because fixture files are frozen evidence.
- **No aggregates.** The outputs carry no corpus hash, record counts, Finding
  count, or hash of `docs/src/findings.md`. Each would change in nearly every
  pull request. When two pull requests each add one Finding, both would write
  the same new count: Git merges that silently and the result is wrong. Count
  the records, or hash the file, where you need the number. The sibling book
  pins the exact Git revision and tree, which already fixes every byte.

The `--check` gates still regenerate everything and compare bytes. If a merge
of `main` does conflict in `generated/` or in
`src/report/finding_registry_generated.jl`, for example because both sides
edited the same Finding, resolve the sources and regenerate rather than
editing the output:

```bash
git checkout --theirs generated/ src/report/finding_registry_generated.jl
python3 scripts/generate_finding_registry.py --write
python3 scripts/generate_executable_knowledge.py --write
```

Changelog entries go in a new file, `changelog.d/<topic>.md`, with one or more
Markdown bullets. Do not edit `CHANGELOG.md` directly. A new file cannot
conflict. At release, or in a housekeeping pull request, fold the fragments in
with `python3 scripts/assemble_changelog.py --write`. CI runs `--check`, which
validates the bullet format.

`.gitattributes` marks the generated files `linguist-generated`, so GitHub
collapses their diffs in review. We do not use a custom Git merge driver:
GitHub's server-side merge ignores custom drivers, so a driver would only help
local merges.

## Licensing of contributions

Code is BSD-3-Clause. Network fixtures retain their upstream licenses; see the
README's dataset table and the license files accompanying each dataset.
Task Force feedback is CC BY 4.0. Restricted CSIRO MV/LV datasets and their
LV1 derivatives are stored externally in `BMOPFDraftData/test/data` under
CC BY-NC-SA 4.0. Set `BMOPF_RESTRICTED_DATA` explicitly to run those integration
tests or dataset tutorials. Do not add restricted data back into this package.

By contributing code, you agree to the BSD-3-Clause license. For data, preserve
upstream attribution and terms and only contribute material you may redistribute.

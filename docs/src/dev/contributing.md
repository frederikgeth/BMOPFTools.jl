# Contributing & workflow

BMOPFTools is a community-driven initiative to **support** the IEEE PES Task
Force on *Benchmarking Multiconductor OPF for Distribution Systems*. The Task
Force — not BMOPFTools — owns and manages the JSON data model and the official
benchmark data releases; this repository provides the tooling around them and a
home for *draft* benchmarks. Contributions of all kinds are welcome — draft
cases, tooling, documentation, and feedback on the data model itself.

Use **American English** for repository-authored text and new identifiers;
the [spelling policy](style_guide.md#Spelling) lists examples and the exceptions
for existing interfaces, citations, and upstream material.

This page is the entry point for contributors. The rest of the Developer guide
goes deeper on the conventions and guard-rails:

- [Style guide](style_guide.md) — Julia style plus the project-specific
  invariants, split into what CI enforces, what we follow, and where we are
  still heading.
- [Writing guide](writing_guide.md) — how documentation pages, docstrings,
  and Finding messages are written, for both of our audiences.
- [Versioning & the data model](versioning.md) — the two version axes (package
  SemVer and the BMOPF spec version), the migration requirement, and how
  data-model changes go through the Task Force.
- [OPF engine: design & runtime contracts](opf_engine.md) — the correctness bar for the
  reference optimizer and the modeling preferences for new constraints.
- [Profiling pipeline: priorities](profiling.md) — what makes a good new finding
  and what is currently out of scope.

## Ways to contribute

| Kind | Where it goes | What review looks at |
|---|---|---|
| **Bug reports & questions** | Issue tracker | A minimal reproducer; for conversion bugs, the source `.dss` snippet. |
| **New network cases (draft)** | PR (see below) | CC BY 4.0 license; conversion sanity. Perfection not required. |
| **Tooling / analysis** | PR | Tests, docstrings, finding-code catalog, coverage. |
| **Documentation & tutorials** | PR | Accuracy, and **non-overlap** with existing tutorials. |
| **Data-model feedback** | `docs/taskforce_feedback.md` → Task Force | Goes through the TF process, not merged unilaterally — see [Versioning](versioning.md). |

## Contributing a network case

### Draft benchmarks vs. official benchmarks

There are two tiers of benchmark, and they are governed differently:

- **Draft benchmarks** can be hosted *here*. They **do not need to be perfect** —
  the key requirement is that the data is licensed **CC BY 4.0** (and that you
  have the right to release it that way). A draft case is a useful contribution
  even with open warnings or rough edges.
- **Official benchmarks** fall under **Task Force governance**. Adding a case to
  this repository does **not** mean the Task Force will adopt it as an official
  benchmark — that is a separate process the Task Force navigates and decides.

So: contribute drafts freely; don't assume a draft becomes official.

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
   parses — and helps when the Task Force later assesses it.
4. **Prepare** the case if it is destined to be an OPF benchmark — see
   [case augmentation](../augmentation.md) (`fix_case` → `add_generators` →
   `augment_case`), which records every change in a `TransformationManifest`.
5. **Open a PR**, and confirm the license in the case header.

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
- **A docstring** on every exported or public name — CI fails otherwise
  (`checkdocs = :public`). Record a new or removed name in
  `test/public_api.toml`.
- **A `findings.md` row** if you introduce a new finding code, with its trigger
  and rationale, followed by `python3 scripts/generate_finding_registry.py --write`
  (the registry is generated from that page). Finding codes are a stable,
  matched-on API; see the [style guide](style_guide.md).
- **Coverage** — Codecov reports on every PR; explain any drop. Coverage is
  reported for information and is not a merge gate.
- **Independent expected values** — numerical tests take their expected values
  from an OpenDSS cross-check, a closed-form case, a published value, or a
  conservation law, never from the output of the code under test.
- **One purpose per pull request**, with a `CHANGELOG.md` entry for
  user-visible changes.
- **Understood code** — AI coding tools are welcome, but you must have read
  and be able to explain every line you submit.

See the [style guide](style_guide.md) for the full set of conventions.

## Contributing a tutorial

Tutorials are welcome contributions. The one rule: **a new tutorial must not
substantially overlap an existing one.** Check the
[tutorial map](../choose_tutorial.md) first.

Litmus test: a tutorial earns its own page only if it teaches a workflow or
feature that no existing tutorial already walks through. If your idea overlaps an
existing tutorial, propose **merging** your material into that page rather than
adding a parallel one. When two pages drift into heavy overlap, we will consider
merging them.

## Local development loop

From the package root:

```sh
# full test suite (power-flow comparison tests are skipped when OpenDSSDirect is absent)
julia --project=test --startup-file=no test/runtests.jl

# one part of the suite: patterns match test-set names and included file names.
# The setup (imports, helpers) of the other test files is still evaluated.
julia --project=test --startup-file=no test/run_selected.jl --list
julia --project=test --startup-file=no test/run_selected.jl opf_warm_start "IBR element"

# optional suites, each with its own environment (also run in CI)
julia --project=test/diffopt    test/diffopt/runtests.jl
julia --project=test/examodels  test/examodels/runtests.jl
julia --project=test/downstream test/downstream/runtests.jl
```

The benchmark networks, their analysis reports and the generation pipeline
(`generate_output.jl`, `run_benchmark.jl`) live in
[BMOPFDraftData](https://github.com/frederikgeth/BMOPFDraftData); run them from
that repository.

Build the documentation locally:

```sh
julia --project=docs -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
julia --project=docs docs/make.jl
# open docs/build/index.html
```

One-off data-migration scripts live in `scripts/oneoff/`.

## [Scientific guardrails and generated metadata](@id contributing-guardrails)

BMOPFTools owns executable behavior (APIs, applicability checks, Findings,
fixtures, exports); the companion book *What Power-Network Models Preserve* owns
the scientific claims and their stable `PSK-*` identities. Read `AGENTS.md` and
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

`knowledge/executable.toml` is the package-owned registry for executable contracts and Findings. The generator validates its source paths, exported API, fixture metadata, Finding definitions, and source hashes, then writes:

- `generated/executable_knowledge.jsonl`, containing contract, API, Finding,
  fixture, and recipe records; and
- `generated/executable-knowledge-manifest.json`, containing package identity, record counts, corpus hash, and source hashes.

Check that committed records are current with:

```bash
python3 scripts/generate_finding_registry.py --check
python3 scripts/generate_executable_knowledge.py --check
```

The sibling book pins this export in its federated pair manifest. That link lets book retrieval expose an implemented guardrail without copying package semantics into the scientific registry.

The [JSON execution interface and recipes](../execution_interface.md) use these
same stable identifiers. Recipe metadata is canonical under `recipes/` and is
validated and source-hash-bound by the executable-knowledge generator.

## Licensing of contributions

Code is BSD-3-Clause. Network fixtures retain their upstream licenses; see the
README's dataset table and the license files accompanying each dataset.
Task Force feedback is CC BY 4.0. Restricted CSIRO MV/LV datasets and their
LV1 derivatives are stored externally in `BMOPFDraftData/test/data` under
CC BY-NC-SA 4.0. Set `BMOPF_RESTRICTED_DATA` explicitly to run those integration
tests or dataset tutorials. Do not add restricted data back into this package.

By contributing code, you agree to the BSD-3-Clause license. For data, preserve
upstream attribution and terms and only contribute material you may redistribute.

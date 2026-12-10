# Contributing to BMOPFTools.jl

BMOPFTools is a community-driven Julia toolkit that supports the IEEE PES Task
Force on *Benchmarking Multiconductor OPF for Distribution Systems*. The Task
Force owns the BMOPF data model and governs official benchmark releases. This
repository contains the tooling, documentation, and small test fixtures; draft
benchmark datasets live in the companion
[BMOPFDraftData](https://github.com/frederikgeth/BMOPFDraftData) repository.

Contributions of code, documentation, bug reports, and data-model feedback are
welcome. Participation is covered by the [code of conduct](CODE_OF_CONDUCT.md);
report security problems privately as described in [SECURITY.md](SECURITY.md).

Use **American English** in repository-authored text and new identifiers.
For examples and compatibility exceptions, see the
[spelling policy](docs/src/dev/style_guide.md#spelling).

## Contributor guide

The detailed guidance is published in the latest development documentation:

- [Contributing and workflow](https://frederikgeth.github.io/BMOPFTools.jl/dev/dev/contributing/)
- [Style guide](https://frederikgeth.github.io/BMOPFTools.jl/dev/dev/style_guide/)
- [Versioning and the data model](https://frederikgeth.github.io/BMOPFTools.jl/dev/dev/versioning/)
- [OPF engine scope and status](https://frederikgeth.github.io/BMOPFTools.jl/dev/dev/opf_engine/)
- [Profiling pipeline priorities](https://frederikgeth.github.io/BMOPFTools.jl/dev/dev/profiling/)

To build the guide locally from the repository root:

```sh
julia --project=docs -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
julia --project=docs docs/make.jl
```

Then open `docs/build/index.html` and navigate to **Reference & development → Developer
guide**.

## Where to contribute

- **Bugs and questions:** [open an issue](https://github.com/frederikgeth/BMOPFTools.jl/issues/new)
  with a minimal reproducer. For a conversion problem, include the smallest
  `.dss` snippet that demonstrates it.
- **Code, analysis, and documentation:** [open a pull request](https://github.com/frederikgeth/BMOPFTools.jl/pulls)
  against this repository.
- **Draft network cases:** contribute the source network, generated case, and
  provenance to [BMOPFDraftData](https://github.com/frederikgeth/BMOPFDraftData).
- **Data-model changes:** record implementation feedback in
  [`docs/taskforce_feedback.md`](docs/taskforce_feedback.md) and take the
  proposal through the Task Force process. BMOPFTools does not change the
  shared data model unilaterally. Once accepted, implement the change behind a
  migration step so existing case files continue to parse.

## Pull-request expectations

For code or analysis changes:

- Add tests under `test/` and include new test files from `test/runtests.jl`.
- Add a docstring to every exported or public name and list it on an API
  page; the documentation build uses `checkdocs = :public`. Adding or removing
  an exported or public name is an API change: update `test/public_api.toml`
  in the same pull request.
- Add every new finding code to
  [`docs/src/findings.md`](docs/src/findings.md), including its trigger and
  rationale, then regenerate the registry with
  `python3 scripts/generate_finding_registry.py --write`. Match findings on
  `f.code`; renaming, removing, or changing the meaning of a code is a breaking
  change.
- Changes to scientific contracts, fixtures or knowledge sources follow
  [`AGENTS.md`](AGENTS.md): regenerate the executable-knowledge export with
  `python3 scripts/generate_executable_knowledge.py --write`. CI checks both
  generated outputs.
- Avoid coverage regressions. CI uploads coverage to Codecov for each run.
  Coverage is reported for information and is not a merge gate.
- Keep each pull request to one purpose. For user-visible changes, add a
  changelog fragment `changelog.d/<topic>.md` (one or more `- ` bullets)
  instead of editing `CHANGELOG.md`; fragments are folded in at release with
  `python3 scripts/assemble_changelog.py --write`. See
  [Parallel pull requests and generated files](docs/src/dev/contributing.md#contributing-parallel-prs).
- Take expected values for numerical tests from evidence independent of the
  code under test: an OpenDSS cross-check, a closed-form case, a published
  value, or a conservation law. Do not paste the implementation's own output
  in as the expected result.
- When a test adds a new kind of evidence for a model component (a closed
  form, an OpenDSS comparison, an invariance), record it in
  `knowledge/validation_matrix.toml`, citing the test sets, the observable and
  the threshold as the assertions state them; the validation page is generated
  from it.
- Use a named tolerance from `test/tolerances.jl`, or name a local constant
  and say what sets it. A test fails when the count of raw `atol=`/`rtol=`
  literals rises; see the style guide's section on test tolerances.
- You may use AI coding tools. You must have read and be able to explain every
  line you submit, and the maintainer reads every diff before merging; an
  agent's summary of a change is not a review.
- Keep the package-quality checks in `test/package_quality_tests.jl` passing
  (Aqua and ExplicitImports): no stale dependencies, no missing compat
  entries, no type piracy, no undocumented public names.
- A change that alters the model the engine builds, or how many iterations a
  solve takes, shows up in `test/benchmark_baseline_tests.jl`. If it is
  intended, rewrite the baseline as described in
  [`benchmark/README.md`](benchmark/README.md) and say why. For a change that
  might affect speed, compare timings before and after with
  `benchmark/run.jl --time`.
- Keep the code compatible with Julia 1.10, the floor declared in
  `Project.toml`. CI tests the Julia LTS channel and the latest stable release.

Run the full test suite from the repository root:

```sh
julia --project=test --startup-file=no test/runtests.jl
```

While developing, run only the part you are working on. Patterns match test-set
names and included file names, case-insensitively:

```sh
julia --project=test --startup-file=no test/run_selected.jl --list
julia --project=test --startup-file=no test/run_selected.jl opf_warm_start "IBR element"
```

A selected run reads `test/runtests.jl` and keeps its setup and gates, so there
is no second list to maintain. The full suite remains the gate for a pull
request.

The benchmark-generation scripts (`generate_output.jl`, `run_benchmark.jl`) and
the networks they process live in
[BMOPFDraftData](https://github.com/frederikgeth/BMOPFDraftData); run them from
that repository.

## Contributing a draft network case

Draft cases do not need to be perfect, but they must be redistributable and
traceable to their source. Before opening a pull request in BMOPFDraftData:

1. Convert the source network with `from_dss`.
2. Run `analyze`, investigate all error findings, and document any understood
   warnings.
3. Cross-check the converted case against OpenDSS where possible.
4. If the case is intended for OPF, prepare it with the case-augmentation
   workflow (`fix_case` → `add_generators` → `augment_case`).
5. Preserve the source citation and exact upstream license in the data
   directory and the generated case metadata.

Hosting a draft does not make it an official Task Force benchmark. Adoption is
a separate, Task-Force-governed process.

## Documentation and tutorials

Documentation changes should be accurate, runnable, and covered by the local
documentation build. A new tutorial should teach a workflow or feature not
already covered by the [tutorial guide](https://frederikgeth.github.io/BMOPFTools.jl/dev/choose_tutorial/).
If it substantially overlaps an existing tutorial, extend that tutorial
instead.

## Licensing

- **Code** is licensed under the [BSD-3-Clause license](LICENSE.md).
- **Network data** retains the license of its upstream dataset. Check the
  `License.md` or `license.md` in the relevant data directory and preserve its
  terms and citation in derivatives. The `LV` and `MV` datasets are stored externally in
  `BMOPFDraftData/test/data`; they are
  [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/) and do
  not permit commercial use. The [README](README.md#licensing) has the current
  dataset-by-dataset summary.
- **Task Force feedback** in `docs/taskforce_feedback.md` is
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

By contributing code, you agree that it may be distributed under the
BSD-3-Clause license. For data, only contribute material you have the right to
redistribute, and do not replace an upstream dataset's license with the
repository's code license.

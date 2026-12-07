# Fault-detection study

Which test groups of the suite detect which multiconductor modeling errors,
and how? This directory holds a small mutation study that asks that question
directly (issue #543, phase 6). The results are rendered on the documentation
page *Fault-detection study* in the verification section.

## Files

- `faults.toml`: the seeded faults, each a plausible wrong reading of the
  model written as exact text substitutions in the engine source, and the
  test groups, each a list of test files selected by exact name.
- `run_fault_study.py`: the driver.
- `run_group.jl`: runs one test group in a fresh Julia process and reports the
  paths of the loaded package and extension, the test totals Julia recorded,
  and a marker that the process reached the end.
- `test_harness.py`: a self-test of the classifier on synthetic output and,
  with `--julia`, of `run_group.jl` end to end.
- `results_before.json`, `results_after.json`: the published results, at the
  commit the study was first run on and after the tests it led to (see
  Published runs below).

## Setting up from a clean checkout

`test/Manifest.toml` is not committed. Create the test environment once, from
the repository root:

```sh
julia --project=test -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
```

The study needs the optional test dependencies, JuMP, Ipopt and
OpenDSSDirect; `BMOPF_REQUIRE_TEST_DEPS=true` is set for every group so that a
missing one fails rather than skips.

## Running

```sh
python3 scripts/fault_study/test_harness.py --julia
python3 scripts/fault_study/run_fault_study.py --workdir /some/scratch/dir --fresh
python3 scripts/fault_study/run_fault_study.py --workdir /some/scratch/dir --faults bus-angle-sign
python3 scripts/fault_study/run_fault_study.py --workdir /other/dir --commit 78873ada4 --fresh
```

`--commit` studies another revision (default `HEAD`) with the harness of this
checkout: the faults, the groups and the classification stay the same, and
only the engine and the tests under study change. The driver never edits this
checkout:

1. It creates a detached git worktree of the studied revision under the work
   directory. An existing worktree there must be a clean worktree of this
   repository at that revision, or the driver stops.
2. It copies the test environment and points it at the worktree.
3. For the baseline and then each fault, it applies the edits in the
   worktree, runs every test group in its own process, and reverts.

Each group runs
`julia --project=<env> scripts/fault_study/run_group.jl <worktree> <files>`,
which selects exactly those files through `test/run_selected.jl --exact`.
Every requested file must be one the worktree's `runtests.jl` includes, or the
run stops before any test. The selection runs inside one outer test set, and
the process prints that test set's pass, fail, error and broken totals as
Julia recorded them. The baseline must pass in every group.

## What a result records

For every fault and every group:

- **Outcome:** `passed`, `detected`, `incomplete` (the process stopped, printed
  no totals, or passed with fewer tests than the baseline and no error to
  explain it), `unreconciled` (the totals and the printed failures disagree),
  `selection_failed` or `wrong_source` (the driver then stops).
- **Failures by kind:**
  - `assertion`: a failing comparison, credited as numerical evidence;
  - `solve_status`: a failed status check, recognized by the termination
    status in its expression or MathOptInterface status strings in its value;
  - `after_failed_solve`: a failing comparison in a test set whose solve had
    already failed, which may read a rejected point and is not credited as
    numerical evidence;
  - `error`: an exception, inside or outside a test.
- **Each failure:** its test set, file, line, expression and evaluated value.
- **Totals and coverage:** the totals, the assertion count against the
  baseline's, and a `coverage_loss` flag when fewer tests ran.

A fault is *detected* when any group detects it, *survived* when every group
passed with the baseline's coverage, and *incomplete* otherwise.

The results carry the studied commit, the SHA-256 of `faults.toml`,
`run_group.jl` and `run_fault_study.py`, the backend versions (Julia, Ipopt,
Ipopt_jll, JuMP, OpenDSSDirect, DSS C-API), and every package version of the
resolved test environment with the SHA-256 of its Manifest (the worktree path
replaced by a placeholder). A results file with different metadata is
refused unless `--fresh` is given, so a partial rerun never mixes revisions.
Each group's full output is kept under `<workdir>/logs/`.

A full run takes one to two hours, most of it process start-up and
recompiling the package after each edit.

## Adding a fault

Write the wrong reading in words and scope it to what the edit changes. Give
its origin (`historical` for a defect this package once had, `plausible`
otherwise), and say whether a fixture was built for it after it was known
(`targeted`). Keep each edit to the smallest change that expresses the wrong
reading, and check that it compiles. The driver refuses an edit whose `old`
text does not occur the stated number of times.

## Published runs

Both were produced with the harness at the commit that added
`results_before.json` and `results_after.json`:

```sh
git checkout <that commit>
julia --project=test -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
python3 scripts/fault_study/run_fault_study.py --workdir /tmp/fs-before --commit 78873ada4 --fresh
python3 scripts/fault_study/run_fault_study.py --workdir /tmp/fs-after --commit cd5a064c7 --fresh
```

`78873ada4` is the revision the study was first run on; `cd5a064c7` includes
the tests the study led to (#563, #564, #575, #576). A rerun matches only if the
resolved environment does: compare `meta.environment.manifest_sha256` and
`meta.environment.packages` in the published files.

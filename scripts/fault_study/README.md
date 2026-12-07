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
  paths of the loaded package and extension and a completion marker.
- `results.json`: the published results, copied from the work directory.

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
python3 scripts/fault_study/run_fault_study.py --workdir /some/scratch/dir --fresh
python3 scripts/fault_study/run_fault_study.py --workdir /some/scratch/dir --faults bus-angle-sign
cp /some/scratch/dir/results.json scripts/fault_study/results.json
```

The driver never edits this checkout:

1. It creates a detached git worktree of `HEAD` under the work directory. An
   existing worktree there must be a clean worktree of this repository at
   `HEAD`, or the driver stops.
2. It copies the test environment and points it at the worktree.
3. For the baseline and then each fault, it applies the edits in the
   worktree, runs every test group in its own process, and reverts.

Each group runs
`julia --project=<env> scripts/fault_study/run_group.jl <worktree> <files>`,
which selects exactly those files through `test/run_selected.jl --exact`. The
baseline must pass in every group.

## What a result records

For every fault and every group:

- **Outcome:** `passed`, `detected`, `incomplete` (the process stopped, or
  printed no summary), or `wrong_source` (the package or extension was not
  loaded from the worktree; the driver then stops).
- **Failures by kind:** a failing assertion, a failed solve-status check, or
  an error.
- **Each failure:** its test set, file, line, expression and evaluated value.
- **Assertion count** against the baseline's; fewer means some assertions
  were never reached.

A fault is *detected* when any group detects it, *survived* when every group
completed and passed, and *incomplete* otherwise.

The results carry the commit, the SHA-256 of `faults.toml`, `run_group.jl`
and `run_fault_study.py`, and the backend versions (Julia, Ipopt, Ipopt_jll,
JuMP, OpenDSSDirect, DSS C-API). A results file with different metadata is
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

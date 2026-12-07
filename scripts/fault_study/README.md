# Fault-detection study

Which classes of evidence in the test suite detect which multiconductor
modeling errors? This directory holds a small mutation study that asks that
question directly (issue #543, phase 6). The results are rendered on the
documentation page *Fault-detection study* in the verification section.

## Files

- `faults.toml`: the seeded faults, each a plausible wrong reading of the
  model written as exact text substitutions in the engine source, and the
  mapping from test files to evidence classes.
- `run_fault_study.py`: the driver.
- `results.json`: the recorded results (copied here from the work directory), one entry per fault plus the baseline,
  with the commit they were produced at.

## Running

```sh
python3 scripts/fault_study/run_fault_study.py --workdir /some/scratch/dir
python3 scripts/fault_study/run_fault_study.py --workdir /some/scratch/dir --faults bus-angle-sign
```

The driver never edits this checkout. It creates a detached git worktree of
`HEAD` under the work directory, copies the test environment and points it at
that worktree, then for each fault applies the edits, runs
`test/run_selected.jl` on the test files of every evidence class, and reverts.
A baseline run without a fault must pass first. Each run's full output is kept
under `<workdir>/logs/`.

A failure is attributed to the test file that called the failing assertion
(the first `*_tests.jl` frame of its stack trace), and the file to its
evidence class. A fault counts as detected by a class when at least one
assertion in that class fails or errors. A run that exits with an error and no
attributable failure is recorded as aborted.

The full run takes a few minutes per fault, most of it recompiling the
package after each edit. It needs the optional test dependencies
(OpenDSSDirect, Ipopt); `BMOPF_REQUIRE_TEST_DEPS=true` is set so that a
missing one fails rather than skips.

## Adding a fault

Write the wrong reading in words, give its origin (`historical` for a defect
this package once had, `plausible` otherwise), and say whether a fixture was
built for it after it was known (`targeted`). Keep each edit to the smallest
change that expresses the wrong reading, and check that it compiles. The
driver refuses an edit whose `old` text does not occur the stated number of
times.

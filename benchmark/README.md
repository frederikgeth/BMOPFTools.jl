# Benchmarks

A small suite that answers two questions about a change:

1. **Did the engine's behavior on a fixed case change?** Model size, solver
   status, optimum, and iteration count. This does not depend on the machine,
   so it is checked in the test suite and in CI.
2. **Did it get slower or allocate more?** This depends on the machine, so it
   is measured on demand and compared between two runs on the same machine.

## Cases

`cases.jl` builds deterministic synthetic four-wire feeders: a tree of buses,
one single-phase load per bus on alternating phases, and a three-phase
generator at every fourth bus so that an optimal power flow has a dispatch to
choose. There is no randomness; a case is its arguments. The standard sizes are
20, 100 and 400 buses. The networks bundled with the package are a handful of
buses each and too small to show a regression.

These cases measure the software. They are not benchmarks of any real network
and their results say nothing about one.

## Behavior check

```sh
julia --project=benchmark -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
julia --project=benchmark benchmark/run.jl
```

compares each case with `baseline.toml` and exits with status 1 on a
departure. `test/benchmark_baseline_tests.jl` runs the same comparison in the
test suite.

- Bus count, number of variables and constraints, nonzeros of the admittance
  matrix, counts of analysis findings, and solver statuses must match exactly.
- The objective must match to a relative `1e-6`.
- The iteration count may fall, or rise to 1.5 times the recorded value plus 5.
  It depends on the solver build and the linear solver behind it, so an exact
  match across platforms is not expected; a large rise is the signal.

When a change is meant to alter the model or the solve, rewrite the baseline
and say why in the pull request:

```sh
julia --project=benchmark benchmark/run.jl --update
```

## Timings

```sh
julia --project=benchmark benchmark/run.jl --time --save before.toml
# switch to the other revision, then
julia --project=benchmark benchmark/run.jl --time --against before.toml
```

prints the median time, allocation count and memory of each stage (parse,
analyze, nodal admittance, model build, OPF solve, power-flow solve) on each
case, and the ratio to the reference run. Compare only runs made on the same
machine, with little else running. No timing is stored in the repository.

`benchmarks.jl` defines `SUITE` in the form PkgBenchmark.jl and
AirspeedVelocity.jl read, so those tools can also run it.

The first call of each entry point in a fresh session is dominated by
compilation (the first OPF model build takes many seconds), which these
warmed-up timings exclude.

## Relation to `bench/`

`bench/` holds study scripts written for particular questions, such as the
Ipopt barrier-strategy comparison. They take external cases and produce
records for analysis. This directory is the regression suite.

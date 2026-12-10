# Verify a claimed-feasible solution

Run from the repository root:

```sh
julia --startup-file=no --project=. recipes/verify_solution/recipe.jl
```

The equivalent CLI call is:

```sh
bin/bmopf verify-solution \
  --case test/fixtures/negative/claimed-feasible-invalid-solution/network.json \
  --result test/fixtures/negative/claimed-feasible-invalid-solution/claimed-solved-result.json \
  --pretty
```

The result says `LOCALLY_SOLVED`, but independent profiling emits
`E.SOL.VOLT_VIOLATION`. This is the compact operational companion to the
pedagogical “Trust but verify” tutorial: solver termination describes the
solver's view of the posed problem, while Findings record BMOPFTools' separate
checks against the supplied case and result.

Read `result.results.verdict` first. Its `status` is `failed` here, its
`feasibility.failing_codes` name the checks that fail, and its `coverage` and
`tolerances` say what was assessed and how strictly. The supplied result has
no `provenance` block, so the verdict reports it as not bound to a case.

The execution envelope still reports `completed`, because verification ran
successfully. That status must not be read as a clean profile. The recipe does
not establish global optimality, correctness of the intended model, or complete
coverage of every equation and device. The book's `PSK-000003` owns the broader
scientific invalid-inference statement; this package recipe demonstrates one
ordinary verification operation and therefore does not claim that PSK identity
in executable metadata.

The recipe then writes the same result as an OPF solution exchange file
(format `BMOPFTools.opf_solution/1`, see `docs/src/solution_file_reference.md`),
bound to the case with `write_solution(...; case=...)` because the fixture has
no provenance, and verifies the file by path. The verdict is the same, and the
case binding is `matched`. The CLI accepts the exchange file for `--result`.

The recipe also checks a package minimum-PF policy against a supplied curtailed
400 W / 900 var operating point. It requires a stable minimum-PF violation and
failed compliance evidence without running a solver. Its original example,
assertions and emitted response remain unchanged.

# Tell two feasible roots apart with the operability check

Run from the repository root:

```sh
julia --startup-file=no --project=. recipes/verify_operability/recipe.jl
```

The equivalent CLI call, for the low-voltage root, is:

```sh
bin/bmopf verify-solution \
  --case test/fixtures/negative/operability-low-voltage-root/case.json \
  --result test/fixtures/negative/operability-low-voltage-root/result-low-root.json \
  --operability --pretty
```

Through the MCP adapter, pass `"operability": true` to `bmopf_verify_solution`.

The fixture is one source, one line and one constant-power load, with two
results: the high-voltage root and the low-voltage root of the same load. Both
solve the circuit equations, so the feasibility part of the verdict cannot tell
them apart: neither fails a check. The results carry voltages only, which
makes that part `indeterminate` rather than `passed`.

`operability = true` adds `result.results.verdict.operability`, the block of
[`check_operability`](../../docs/src/operability_reference.md). Both roots
are regular points of the frozen-dispatch equations, and Kantorovich's
conditions hold around each. The certificate then separates them:

- the high-voltage root lies in a region around the no-load voltages that
  holds exactly one solution: `I.SOL.OPERABILITY_NO_LOAD_CONNECTED`, tier
  `no_load_connected`;
- the low-voltage root lies outside every such region:
  `W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION`, tier `local_uniqueness`.

The recipe prints the low-voltage response. The operability block never
changes the feasibility verdict. It does not assess dynamic stability or
protection, and a certificate that does not hold is inconclusive, not a proof
that no operating point exists. The scientific statements are the book's
`PSK-000020` and `PSK-000021`, which the `solved_point_operability` contract
links; this recipe demonstrates the package operation and does not claim
those identities in its own metadata.

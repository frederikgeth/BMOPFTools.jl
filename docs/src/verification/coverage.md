# Coverage, discrepancies and reproduction

This page is for readers who need to know where the evidence stops, and for
developers who want to reuse the fixtures or run the suite. It collects what
the verification suite does not show: the stated gaps
and inapplicable kinds of the [evidence matrix](@ref validation-matrix), the
questions its evidence records leave open, the comparisons that run by hand
rather than in CI, and the known discrepancies between the two sides of a
comparison. The lists in the first section are generated from
[`knowledge/validation_matrix.toml`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/knowledge/validation_matrix.toml),
so they change with it.

## Gaps, open questions and manual comparisons

```@eval
import TOML, Markdown
using BMOPFTools
matrix = TOML.parsefile(joinpath(pkgdir(BMOPFTools), "knowledge", "validation_matrix.toml"))
labels = Dict("closed_form" => "Closed form", "equation" => "Equation",
    "opendss" => "OpenDSS", "cross_tool" => "Other tool",
    "invariance" => "Invariance", "published" => "Published", "empirical" => "Empirical")
# A dollar sign would open math, and an underscore outside a code span would
# open emphasis (`radial3_vmax ... s_max` swallows the text between them).
function plain(text)
    parts = String.(split(replace(text, "\$" => "\\\$"), '`'))
    parts[1:2:end] .= replace.(parts[1:2:end], "_" => "\\_")
    return join(parts, '`')
end
io = IOBuffer()
println(io, "### Stated gaps")
println(io)
for row in matrix["row"], (kind, reason) in sort!(collect(get(row, "gaps", Dict())))
    println(io, "- **", plain(row["component"]), "**, ", labels[kind], ". ", plain(reason))
end
for limit in matrix["limit"]
    haskey(limit, "gap") && println(io, "- **Limit: ", plain(limit["name"]), "**. ", plain(limit["gap"]))
end
println(io)
println(io, "### Open questions")
println(io)
for row in matrix["row"], cell in get(row, "evidence", []), check in cell["check"]
    haskey(check, "open_question") || continue
    println(io, "- **`", check["id"], "`** (", plain(row["component"]), "). ", plain(check["open_question"]))
end
println(io)
println(io, "### Comparisons run by hand")
println(io)
for row in matrix["row"], cell in get(row, "evidence", []), check in cell["check"]
    get(check, "execution", "ci") == "manual" || continue
    where = "`" * get(check, "script", get(check, "test", "")) * "`"
    println(io, "- **", plain(row["component"]), "**, ", labels[cell["kind"]], ": ", where,
            ". Reproduced: ", plain(check["reproduced"]), ".")
end
println(io)
println(io, "### Kinds that do not apply")
println(io)
for row in matrix["row"], (kind, reason) in sort!(collect(get(row, "not_applicable", Dict())))
    println(io, "- **", plain(row["component"]), "**, ", labels[kind], ". ", plain(reason))
end
println(io)
println(io, "*Empirical evidence.* ", plain(matrix["empirical_note"]))
Markdown.parse(String(take!(io)))
```

## Known discrepancies

Differences between the two sides of a comparison that are understood and
accepted, with where each is described:

- **The hand-built networks omit the source's residual impedance.** OpenDSS
  keeps a micro-ohm source impedance under `model=ideal`; the `from_dss` import
  carries it as an internal source branch, and the hand-built networks do not.
  On the five decks of the attribution test in `test/independence_tests.jl`,
  the imported networks' node voltages agree with OpenDSS within 5.3e-6 V and
  the hand-built networks' within 0.025 V, the larger error at the source bus.
  That is agreement of node voltages on those decks, not evidence that the
  conversion is exact (#553). The hand-built networks keep omitting it: they
  are written from the specification rather than from OpenDSS's internals,
  and the residual (5e-6 relative on the 11 kV source bus) is forty times
  below the default relative tolerance (#569).
- **The open-delta regulator deck `pf_open_delta_reg`.** OpenDSS does not
  converge on it, so it is not compared with OpenDSS; its test checks the
  regulated voltages against the taps. Converged open-delta decks carry the
  comparison.
- **`pf_zip_3ph` in the linearized-Ybus residual.** Excluded because of a line
  import quirk, not for a Ybus reason.
- **W1 and X1.** The asserted dispatch is this package's optimum;
  PowerModelsDistribution's differs by a few watts. See [bound-binding
  optima](limits_dispatch.md#Bound-binding-optima).
- **Center-tap leakage at an extreme boost point.** After an optimized tap,
  total losses are asserted against OpenDSS within 8 %, where the fixed-tap
  center-tap comparisons hold within 3 %. The test records the residual as
  about 5 % of the copper loss, a known leakage deviation of the `center_tap`
  model. See [split-phase transformer
  depth](circuit_equations.md#Split-phase-transformer-depth).
- **The load sweep stops at ×1.5.** OpenDSS stops converging on the deck
  between ×1.6 and ×1.7, and where the loadability limit lies has not been
  established.

## What the solution checker takes on trust

[`profile_solution`](@ref) checks reported values against the case data:
constant-power load against its nameplate, the network balance from reported
injections and losses, bounds, and the internal consistency of each phasor.
Some relations it reconstructs from the solved voltages: the power of a
voltage-dependent load from its load law, shunt power, the volt-watt cap, and
Ohm's law on DC branches. It does not reconstruct AC branch currents, device
power S = V·conj(I) from terminal voltages and currents, or nodal current
balance.

Injected one at a time into the result of a three-phase feeder with
constant-power loads, a deleted load, power moved between load phases, an
inconsistent phasor and tampered losses are detected; a line current with its
sign flipped, two phase voltages swapped at a bus, a self-consistent voltage
error, a load current inconsistent with its reported power and a
self-consistent error in a line current are not. That feeder does not exercise
the load-law, shunt, volt-watt or DC reconstructions. The outcomes are pinned
in `test/independence_tests.jl`; issue #566 proposes reconstructing device
power, branch currents and nodal KCL from the raw result.

The load-law reconstruction evaluates each delta coil at its line-to-line
voltage, between terminal k and terminal k+1 cyclically (across the pair for a
two-terminal delta), as the engine builds the coils. A tightly solved delta ZIP
or constant-impedance load raises no `W.SOL.LOAD_MODEL_RESIDUAL`, and a
tampered coil power does; `test/independence_tests.jl` pins both against the
closed-form constant-impedance law.

## Reusing this for your own tool

| You want to … | Use | Evidence obtained |
|---|---|---|
| test power-flow / component implementations | the `.dss` cases + a live OpenDSS solve, compared as on [Circuit equations and external comparisons](circuit_equations.md) | agreement with OpenDSS for the aligned fixture models |
| test optimization behavior | the closed-form targets, plus the PMD test-suite values as cross-tool regressions | correctness on the closed-form fixtures; agreement with another implementation on the PMD values, not general globality |
| validate smart-IBR control | the volt-var and volt-watt setpoints | control laws are enforced as modeled |
| validate your network-limit encodings | the bind-and-recompute method + the [limit inventory](limits_dispatch.md#The-limit-inventory) | agreement with the intended quantity on the tested binding fixtures |

The `.dss` files do not depend on BMOPFTools: point your own solver at a
case, solve the same `.dss` in OpenDSS for the reference voltages, and compare
node by node with the mapping and tolerances given there. The two reuse paths
differ in what they need. The closed-form and PMD numbers are tables you can
copy, with no dependency. The `.dss` cases need an OpenDSS solve to produce the
reference, because OpenDSS is the external reference implementation of this
suite.


## Running the suite

The OPF and OpenDSS tests need optional dependencies, which
[`test/runtests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/runtests.jl)
checks for:

- the optimization tests (`opf_tests.jl`, `pmd_opf_port_tests.jl`,
  `volt_var_watt_tests.jl` and the others in the OPF extension group) run when
  JuMP and Ipopt are present (`_HAS_JUMP_IPOPT`);
- the OpenDSS comparisons (`powerflow_comparison_tests.jl` and others) also
  need OpenDSSDirect.jl (`_HAS_ODS`).

When a dependency is absent, the affected test set is recorded with
`@test_skip` rather than failed, so the core suite runs anywhere. CI sets
`BMOPF_REQUIRE_TEST_DEPS=true`, so that a missing dependency fails instead.
The global-optimality script needs Gurobi and runs by hand only (see [Operating
limits and dispatch](limits_dispatch.md#Global-optimality-certificate)).

To run the whole suite, from the package root:

```bash
julia --project=test --startup-file=no test/runtests.jl
```

To list the test files and run a selection of them by name:

```bash
julia --project=test --startup-file=no test/run_selected.jl --list
```

```bash
julia --project=test --startup-file=no test/run_selected.jl powerflow_comparison
```

# Engine validation evidence

BMOPFTools ships a reference nonlinear four-wire rectangular current–voltage OPF ([`solve_opf`](opf.md)) used to
validate cases and profile solutions. A reference solver is only as useful as its
own validation, so this page documents **how that engine is tested** — both so you
can judge the results and so you can **reuse the setup for your own tool**. 

The goal of our implementation is to be consistent with generally accepted
circuit-modeling practice in the presence of nonlinear elements, including
constant-power loads. OpenDSS is used as an external reference implementation,
not assumed to be ground truth; agreement can reveal implementation consistency
but cannot decide which modeling assumptions are appropriate. For the latter,
see "A perspective on transformer modeling for distribution system analysis",
with full bibliographic details below.

Three questions every distribution-OPF engine must answer. The suite treats
them as separate evidence axes and records explicit gaps where coverage is not
yet complete:

1. **Is the solution a valid power flow for the implemented equations?** — *feasibility*: do the solved
   voltages and currents actually satisfy Kirchhoff's laws and the component
   models? We check this against **OpenDSS**. The same check is available for
   **your own** solved cases by [projecting the OPF onto a determined power
   flow](solution_projection.md).
2. **Does it reproduce a known or external dispatch target?** — *optimality
   evidence*: given the objective and operating bounds, does the optimizer reach
   the analytic target on cases with a derivable optimum, and does it reproduce
   selected **PowerModelsDistribution (PMD)** regressions? PMD agreement is a
   cross-implementation regression, not a global-optimality certificate.
3. **Are tested network limits encoded correctly?** — *limit correctness*: does
   each covered limit (voltage magnitude, angle, current, power, sequence) hold
   the engineering meaning it claims, given that the variables are *rectangular*
   and most limits are therefore **not** box bounds on a variable? OpenDSS has no
   OPF limits to compare against, so we check each limit by **driving the network
   onto it and recomputing the limited quantity from the primal solution**.

The philosophy is the one stated in [the OPF formulation](opf.md): the accuracy of
the network physics matters more than any single objective. The suite therefore
samples component models across isolated fixtures, checks a smaller set of
analytic optima, and exposes the remaining limit-test backlog below. It does not
claim exhaustive coverage of every parameter combination.

!!! warning "What this validation does and does not establish"
    Agreement with OpenDSS establishes **cross-implementation consistency for
    deliberately aligned equations**. Analytic fixtures establish correctness on
    those restricted cases. Neither is empirical validation against field
    measurements, nor proof that a chosen load/source/grounding model is adequate
    for a particular real feeder. Likewise, a successful local NLP solve is not a
    global-optimality certificate. Read the results as implementation evidence
    within the documented model scope.

If you are building your own engine there are **two ways to reuse this**: adopt
the *harness* (the `.dss` cases and the comparison method), or adopt the
*locked-in numbers* (the objective and voltage baselines tabulated below) as
regression targets. The test files are the source of truth. Inventory counts are
computed during the documentation build rather than copied by hand; numerical
tables below state assertion targets and tolerances but should still be reviewed
when the underlying fixtures change.

## [Evidence matrix](@id validation-matrix)

The matrix gives one row per model component and one column per kind of
evidence. A cell names the test files that carry the evidence. It says what
kind of evidence exists, not how much; the list below the table names the test
sets, and the sections after it give the detail.

| Kind | What it is |
|---|---|
| Closed form | An expected value derived by hand for a small case. |
| Equation | An equation of the specification, or a conservation law, recomputed on a solved point by a route independent of the model that produced it. |
| OpenDSS | Agreement with OpenDSS on the same network. This is comparative evidence between two implementations, not validation against measurements. |
| Other tool | Agreement with stored results of another tool. |
| Invariance | A result that must not change under a transformation with a known effect: SI against per unit, a terminal permutation. |
| Published | Agreement with a value from a paper or a standard. |
| Empirical | Agreement with field or laboratory measurements. |

A cell that names test files holds evidence. Any other cell is one of three
things, each with its own mark:

- **gap**: the evidence is missing for a stated reason, given in the list below
  the table;
- **n/a**: the kind cannot apply to the component, for a stated reason;
- **·**: not attempted.

A cited comparison that is run by hand rather than in CI is marked *(manual)*.

The matrix is generated from
[`knowledge/validation_matrix.toml`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/knowledge/validation_matrix.toml).
`test/validation_matrix_tests.jl` is a reference-integrity check on that file.
It verifies that every cited test file contains a test set of the cited name,
that every cited fixture exists and is named in the code of a cited test set,
that a test set cited as an OpenDSS comparison refers to OpenDSS, and, for the
entries marked *checked* below, that the stated absolute and relative
tolerances equal the loosest ones the cited test sets pass to the
voltage-comparison helpers. It also checks that each kind is classified once,
that the evidence records below name test sets that exist, and that no cited
test set is a skipped scaffold. It does not verify the scientific claim:
whether an assertion is the right one, and whether its expected value is
independent of the code under test, is established by review.

```@eval
import TOML, Markdown
using BMOPFTools
matrix = TOML.parsefile(joinpath(pkgdir(BMOPFTools), "knowledge", "validation_matrix.toml"))
labels = Dict("closed_form" => "Closed form", "equation" => "Equation",
    "opendss" => "OpenDSS", "cross_tool" => "Other tool",
    "invariance" => "Invariance", "published" => "Published", "empirical" => "Empirical")
kinds = matrix["kinds"]
short(path) = "`" * replace(basename(path), "_tests.jl" => "", ".jl" => "") * "`"
source(check) = haskey(check, "script") ? short(check["script"]) * " *(manual)*" : short(check["test"])
plain(text) = replace(text, "\$" => "\\\$")     # a dollar sign would open math
io = IOBuffer()
println(io, "| Component | ", join((labels[k] for k in kinds), " | "), " |")
println(io, "|---|", repeat("---|", length(kinds)))
for row in matrix["row"]
    cells = String[]
    for kind in kinds
        found = filter(cell -> cell["kind"] == kind, get(row, "evidence", []))
        if !isempty(found)
            push!(cells, join(unique(source(check) for check in only(found)["check"]), ", "))
        elseif haskey(get(row, "gaps", Dict()), kind)
            push!(cells, "**gap**")
        elseif haskey(get(row, "not_applicable", Dict()), kind)
            push!(cells, "n/a")
        else
            push!(cells, "·")
        end
    end
    println(io, "| ", row["component"], " | ", join(cells, " | "), " |")
end
println(io)
println(io, "*Empirical.* ", plain(matrix["empirical_note"]))
println(io)
println(io, "Test sets, observables, and thresholds per component:")
println(io)
for row in matrix["row"]
    println(io, "- **", row["component"], "**")
    for cell in get(row, "evidence", [])
        println(io, "  - *", labels[cell["kind"]], ".* ", plain(get(cell, "note", "")))
        for check in cell["check"]
            cited = haskey(check, "script") ? source(check) * "." :
                short(check["test"]) * ": " * join(("`" * name * "`" for name in check["testsets"]), ", ") * "."
            parts = [cited,
                     "Compares " * plain(check["observable"]) * " (" * plain(check["unit"]) * ").",
                     "Threshold: " * plain(check["threshold"]) * (haskey(check, "atol") ? " (checked)." : ".")]
            fixtures = get(check, "fixtures", String[])
            isempty(fixtures) || push!(parts, "Fixtures: " *
                join(("`" * first(splitext(basename(f))) * "`" for f in fixtures), ", ") * ".")
            haskey(check, "id") && push!(parts, "Evidence record: `" * check["id"] * "`, below.")
            println(io, "    - ", join(parts, " "))
        end
    end
    for (kind, reason) in sort!(collect(get(row, "gaps", Dict())))
        println(io, "  - *", labels[kind], ", gap.* ", plain(reason))
    end
    for (kind, reason) in sort!(collect(get(row, "not_applicable", Dict())))
        println(io, "  - *", labels[kind], ", not applicable.* ", plain(reason))
    end
end
Markdown.parse(String(take!(io)))
```

A threshold is the one in the assertion. Solver settings such as the Ipopt
tolerance are not thresholds and are not listed here. The named tolerances are
defined, with what sets each of them, in `test/tolerances.jl`; see
[Test tolerances](dev/style_guide.md#Test-tolerances).

### [Evidence records](@id evidence-records)

A few checks carry a full record: the question they answer, where the expected
value comes from, the plausible wrong interpretation the fixture is built
against, and whether the cited assertions reject it. They answer four review
questions: what mistake does this catch, on which circuit, which calculation
produced the reference, and did the comparison run. The three below are
pilots: one binding limit in a four-wire network, one line rating with a
shunt, and one transformer where two readings of the same nameplate are
told apart by one comparison and not by another.

```@eval
import TOML, Markdown
using BMOPFTools
matrix = TOML.parsefile(joinpath(pkgdir(BMOPFTools), "knowledge", "validation_matrix.toml"))
plain(text) = replace(text, "\$" => "\\\$")
origin = Dict("derived" => "derived (a closed form, or the limit or law itself)",
    "recomputed_live" => "recomputed live by the reference tool at test time",
    "stored_external" => "stored from another tool or a publication",
    "self_regression" => "this package's own earlier value")
claim = Dict("agrees" => "agrees with the reference",
    "binding" => "the limited quantity is at its bound, recomputed independently",
    "distinguishes" => "rejects the named alternative",
    "satisfied" => "the quantity is shown within its bound")
execution = Dict("ci" => "in CI", "manual" => "by hand", "skipped" => "skipped")
io = IOBuffer()
for row in matrix["row"], cell in get(row, "evidence", []), check in cell["check"]
    haskey(check, "id") || continue
    println(io, "**`", check["id"], "`** — ", row["component"])
    println(io)
    fields = Pair{String,String}[]
    haskey(check, "question") && push!(fields, "Question" => check["question"])
    haskey(check, "test") && push!(fields, "Assertions" => "`" * check["test"] * "`: " *
        join(("`" * name * "`" for name in check["testsets"]), ", "))
    haskey(check, "script") && push!(fields, "Script" => "`" * check["script"] * "`")
    push!(fields, "Observable" => check["observable"] * " (" * check["unit"] * "), within " * check["threshold"])
    haskey(check, "origin") && push!(fields, "Expected value" => origin[check["origin"]])
    haskey(check, "reference") && push!(fields, "Reference" => check["reference"])
    haskey(check, "data_path") && push!(fields, "Data path" => check["data_path"])
    haskey(check, "shared") && push!(fields, "Shared by both sides" => check["shared"])
    if haskey(check, "alternative")
        push!(fields, "Alternative" => check["alternative"] *
            (check["rejects_alternative"] ? " Rejected" : " Not rejected") *
            " by the cited assertions; run in " *
            join(("`" * name * "`" for name in check["controls"]), ", ") * ".")
        haskey(check, "alternative_detail") && push!(fields, "Controls observe" => check["alternative_detail"])
    end
    haskey(check, "regression_only") && push!(fields, "Not evidence" => check["regression_only"])
    haskey(check, "claim") && push!(fields, "Shows" => claim[check["claim"]])
    run = execution[get(check, "execution", "ci")]
    haskey(check, "reproduced") && (run *= "; external value reproduced " * check["reproduced"])
    push!(fields, "Runs" => run)
    haskey(check, "open_question") && push!(fields, "Open" => check["open_question"])
    for (name, value) in fields
        println(io, "- *", name, ".* ", plain(value))
    end
    println(io)
end
Markdown.parse(String(take!(io)))
```

## Feasibility — agreement with OpenDSS

Source: [`test/powerflow_comparison_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/powerflow_comparison_tests.jl)
and the OpenDSS fixtures in
[`test/data/pf_comparison/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/test/data/pf_comparison).

The current inventory is generated from the checked-out sources:

```@example validation_inventory
using BMOPFTools
root = pkgdir(BMOPFTools)
test_source = read(joinpath(root, "test", "powerflow_comparison_tests.jl"), String)
n_testsets = length(collect(eachmatch(r"@testset\b", test_source)))
case_dir = joinpath(root, "test", "data", "pf_comparison")
n_dss_cases = count(f -> endswith(lowercase(f), ".dss"), readdir(case_dir))
(testsets_in_file = n_testsets, dss_fixtures = n_dss_cases)
```

This is an implementation inventory, not a count of statistically independent
experiments: nested testsets and multiple operating points can exercise the same
fixture.

### The method: two ways to solve the power flow

The comparisons reach a BMOPF power-flow solution by two routes, and both are
used:

- [`solve_pf`](@ref), a determined power flow: Kirchhoff's current law holds
  exactly, there is no objective, and the operating limits are removed with
  two kinds of exception. A transformer that declares a nameplate `s_rating`
  keeps its per-coil apparent-power cap, so an overloaded unit can make the
  power flow infeasible; and supported controller equations stay in force
  (the Volt-var reactive-power equality and the Volt-watt active-power cap).
  A limit-free OpenDSS solve is comparable only where neither binds.
- [`solve_feasibility_opf`](opf.md#Feasibility-relaxation), which relaxes
  Kirchhoff's current law with an **elastic slack current** at every bus
  terminal that is not perfectly grounded, ungrounded source-bus phases
  included. It keeps every other hard constraint of
  [`solve_opf`](@ref): voltage bounds, angle limits and device limits. Its
  objective is the sum of the squared slack currents in A², plus a
  documented tie-break term for the degenerate Yd/Dy transformer
  parametrization. The result reports `total_slack_magnitude_A`, the
  Euclidean norm of the slack currents. A converged solution with that norm
  near zero is a point at which the implemented equations hold with the
  hard constraints satisfied; it does not by itself show that the residuals
  of those equations, recomputed independently, are small. The comparison
  decks carry no operating limits, so the hard constraints are inactive
  there.

```julia
res     = solve_feasibility_opf(net; optimizer = Ipopt.Optimizer)
slack_A = res["total_slack_magnitude_A"]
@test slack_A < 1e-3          # amperes: the network balances with no injected slack
```

A third route, [projecting an OPF dispatch onto a power
flow](solution_projection.md), pins the decisions of an optimal solution and
re-solves with `solve_pf`; it checks a solution rather than the component
models.

The same network is then solved in OpenDSS through OpenDSSDirect.jl, and the
complex node voltages are compared one-to-one. OpenDSS is solved *live* at test
time — there are no stored golden voltages; the version-controlled `.dss` files
define the baseline for a given repository revision (see [Voltage source as current slack](opf.md#source-slack)
for how the source/slack convention is matched).

On the BMOPF side the optimizer is **Ipopt at its defaults** — `tol = 1e-8`,
`max_iter = 3000`, the MUMPS linear solver — with output silenced. The one
change is in the feasibility variant, which sets `acceptable_tol = 1e-8`. That
tightens one criterion of Ipopt's "acceptable" termination; it does not
disable that termination path, which `acceptable_iter = 0` would do, and the
other acceptable criteria keep their defaults. A tolerance setting is not by
itself a bound on the error of the solution; the voltage, slack and loss
assertions below are the observed checks. A residual difference can reflect an
implementation/model mismatch or incomplete convergence; the comparison helper
therefore refuses any OpenDSS solve that did not converge, including every
re-solve at another load level, source angle or tap, and it requires the
inverter-control loop to settle before its iteration limit. It also fails when
the BMOPF result lacks a node that OpenDSS reports, unless the test names that
node as one the network does not model, so a lost terminal cannot pass
unnoticed. Only the earth reference, node `0`, is excluded, by its name: a
neutral that OpenDSS holds at zero volts is compared like any other node, in
volts against the absolute tolerance.

The node-name mapping bridges the two conventions:

| OpenDSS node | BMOPF terminal |
|---|---|
| `bus.1` / `bus.2` / `bus.3` | `1` / `2` / `3` (phases) |
| `bus.4` | `n` (neutral) |
| `bus.0` | earth reference — skipped |

### Aligning the OpenDSS reference with the BMOPF model

The `.dss` cases deliberately depart from a default OpenDSS run. The point of
every deviation is the same: make OpenDSS evaluate the *same intended
mathematical model* that BMOPF solves. This removes known defaults and fallbacks
as confounds; a remaining mismatch must still be triaged among implementation
differences, conversion differences, and incomplete convergence.

| Setting (in every case `.dss`) | OpenDSS default | Why we override it |
|---|---|---|
| `New Circuit … model=ideal` | source has an internal (Thévenin) impedance from `MVAsc1`/`MVAsc3` | BMOPF fixes the source-bus voltage directly (the [current-slack convention](opf.md)). A non-ideal source would sag under load, so the source bus itself would disagree on every case. `model=ideal` reduces the internal impedance to a very small value rather than to zero: on the 0.415 kV `pf_3ph_line` deck about 1.7 µΩ of reactance per phase, read from the source's primitive admittance. The resulting source-bus sag is far below the comparison tolerance. |
| `Load`/`PVSystem … Vminpu=0 Vmaxpu=2` (and `Vcutoff=0` for ZIP/exponential) | ≈ `Vminpu=0.95`, `Vmaxpu=1.05` | Outside that band OpenDSS silently switches a constant-power load to constant-impedance — a convergence aid BMOPF has no equivalent for. Widening the band keeps `model=1` strictly constant-P/Q (and the ZIP/exponential models on their true curve) across the whole voltage sweep. |
| `Set Tolerance=1e-8` | `1e-4` (per-unit voltage-change convergence) | At the default, OpenDSS permits a voltage-change stopping threshold of ≈ `1e-4` pu — about `1.1 V` on an 11 kV base and comparable to the voltage-comparison `atol`. Tightening to `1e-8` reduces this convergence confound; the resulting voltage/residual assertions, not the setting alone, measure agreement. |
| `Set MaxIterations=100` | `15` | Headroom so the tighter tolerance is actually reached rather than silently capping out. |
| `Set DefaultBaseFreq=50` | `60` (or whatever a Windows GUI session persisted to the registry/environment) | Line and transformer reactances are interpreted *at the base frequency*, so an ambient default silently rescales every `X`. BMOPF impedances are given in ohms, not at a frequency; the decks pin 50 Hz explicitly (also the default frequency of [`to_pmd`](@ref)) so OpenDSS interprets the reactances the same way. The absolute value matters less than locking it unambiguously: with the solve frequency tracking the base frequency, the ohmic reactances are used as written either way — but the lock removes the dependency on the host's configuration so the cases are portable and reproducible. |

Two further points on what we deliberately do **not** touch, so the "match the
math, don't tune the answer" claim stays honest:

- **Regulators are fixed-tap transformers**, not `RegControl` objects: the tap
  (`tap=1.05`, …) is baked into the winding, so there is no automatic tap-changing
  control loop to disable and the comparison is at a known, deterministic tap.
  `VoltageBases`/`CalcVoltageBases` (reporting only) and the solution `Algorithm`
  (left at the default `Normal`) are likewise untouched — neither changes the
  physics.
- **The open-delta regulator fixture (`pf_open_delta_reg`) does not produce a
  converged OpenDSS reference** (it stops at the iteration limit), so it is not
  compared with OpenDSS: its test checks the regulated line-to-line voltages
  against the taps only. The comparison helper refuses any non-converged OpenDSS
  solve. The converged open-delta decks in `test/data/opf_review_oracles/` carry
  the cross-engine check for this subtype.

### Tolerances and their rationale

The voltage comparison (`_cmp_volts`) uses:

| Case class | `atol` | `rtol` | Observed and allowed error |
|---|---:|---:|---|
| Lines, loads, single-phase & autotransformer | 0.3 V | 1e-3 | on the ~240 V load nodes the allowed error is 0.3 V (`atol` binds). The largest observed errors, 0.03–0.09 V, are on neutral nodes and are explained below; phase nodes agree within 0.01 V |
| 3-phase Yd / Dy transformers, ≈ 72 % loading | 0.1 V | 1e-3 | `rtol` binds on every energized node: the allowed error is 0.23 V on the 233 V Dy LV nodes, 0.40 V on the 400 V Yd LV nodes and 6.4 V on the 6.35 kV HV nodes. The observed LV errors are 0.16 V (Dy) and 0.28 V (Yd), so `atol = 0.1 V` binds only on the zero-volt neutral nodes. Against the ≈ 6 V series drop on the Dy LV side, the allowed error is about 4 % of the drop |
| n-winding transformers (all-wye and delta `Dyn`/`Dyyn`) | 0.3 V | 1e-3 | the HV/MV nodes are tens of kV, so `rtol` binds: the delta cases agree to ≈ 5e-5 relative (≈ 0.7 V on a 14 kV node), well inside 1e-3 |

`isapprox` passes a node when `|ΔV| ≤ max(atol, rtol·max(|V_ref|, |V|))`, so
`rtol` binds on any node above `atol/rtol` (300 V for the first row, 100 V for
the second) and `atol` below it. A tolerance states what the comparison
accepts. Whether it would reject a particular wrong model, such as a reversed
vector-group rotation or the impedance on the wrong side, is a separate
question that these comparisons do not test directly; the primitive-admittance
gates below do.

**Where the residual comes from.** On the four-wire line and load decks the
phase voltages agree within 0.01 V, and the largest errors, 0.03–0.09 V, sit on
the neutral nodes. They have an identified cause, a difference between the two
circuits rather than between the two solvers. Each deck earths the source
neutral through a 1 mΩ reactor, and OpenDSS reports the voltage across it:
0.047 V on `pf_3ph_line`, where the reactor carries the 47 A neutral return. A
BMOPF voltage source [fixes its bus neutral at 0 V](spec/source.md), so BMOPF
holds that node at 0 V where OpenDSS reports 0.047 V, and the same offset
appears on the far neutral. Agreement between per-unit and SI solves (to ~1e-8 V) shows that
variable scaling does not limit the comparison; on its own it cannot show
where a remaining discrepancy comes from.

Two further checks back up the voltage match: the feasibility slack norm
(`< 1e-3 A`), and total transformer losses against OpenDSS (`rtol = 0.05`).

### What the cases isolate

Each `.dss` file is a minimal 2-bus-style fixture that isolates one modeling
concern, so a failure points straight at the responsible component:

| Case file | Isolates |
|---|---|
| `pf_1ph_line`, `pf_3ph_line` | single- and three-phase line series impedance, unbalanced 4-wire loads |
| `pf_1ph_freeneutral`, `pf_1ph_impedanceneutral`, `pf_1ph_perfectneutral` | neutral grounding: floating, grounding-reactor (Z = 0.2 Ω), and perfectly grounded |
| `pf_zip_1ph`, `pf_zip_3ph`, `pf_zip_delta`, `pf_exp_1ph`, `pf_delta_load` | voltage-dependent load models — ZIP (distinct P/Q fractions), exponential (γ), and delta (line-to-line) connection |
| `pf_1ph_xfmr`, `pf_yd_xfmr`, `pf_dy_xfmr` | transformer windings/vector groups: YY, Yd, Dy (the split-phase decks are listed below; `pf_center_tap_xfmr` is used by the round-trip harness only) |
| `pf_dy_xfmr_rneut`, `pf_dy_xfmr_tap` | a Dy unit whose **only earth path is its internal neutral impedance** (`rneut`/`xneut` → `r_neutral_to`/`x_neutral_to`, 2 + j1 Ω, with no external grounding reactor), and a Dy unit at a **fixed off-nominal tap** (`taps=` → `tap`). The first is also the oracle for the profiler: OpenDSS solves it, so `analyze` must not report its low-voltage island as unreferenced |
| `pf_3wdg_unequal_kva` | a three-winding unit with **unequal winding ratings**, which separates two readings of the per-winding `%R` base (winding 1's rating in OpenDSS, each winding's own rating otherwise). The importer follows OpenDSS: the imported primitive admittance agrees with the OpenDSS one to 1e-6 relative, and the node voltages agree within 2 V or 3e-3 relative (`test/powerio_numerical_tests.jl`) |
| `pf_combined_3ph_split` | **source-bus angle offset**: one MV source feeding a 3-phase Dy *and* a split-phase center-tap transformer, solved both at the baseline angle and at a non-zero (+17°) source angle (see [Source-angle convention](#Source-angle-convention) below) |
| `pf_3wdg_nwinding`, `pf_3wdg_nwinding_unbalanced`, `pf_4wdg_nwinding` | **general n-winding** transformer (all-wye), 3- and 4-winding, against OpenDSS's own multi-winding solve — exact ZB leakage (all pairwise reactances, no star approximation), balanced and unbalanced loading, SI and per-unit |
| `pf_3wdg_dyn`, `pf_3wdg_dyn_unbalanced`, `pf_4wdg_dyyn`, `pf_3wdg_dyn_zgnd` | **n-winding with a DELTA winding** (`Dyn`/`Dyyn`, delta primary): winding count (3/4), neutral grounding (solid vs 0.5 Ω-shunt MV neutral), unbalanced loading, the `solve_pf`/feasibility-OPF paths, and per-unit. The delta coil is line-to-line (`delta_roll = -1` matches OpenDSS's 30° rotation; `r_winding`/`x_sc` on the delta coil base `n_ph·V_LL²/S`) |
| `pf_center_tap_loaded`, `pf_center_tap_balanced_heavy`, `pf_center_tap_240`, `pf_center_tap_singleleg_pn`, `pf_center_tap_oneleg_extreme` | split-phase **coupled-coil** model under load — leg symmetry on a balanced heavy load, a 240 V phase-to-phase load, a single leg-to-neutral load, and an extreme one-leg load (see [Split-phase transformer depth](#Split-phase-transformer-depth)) |
| `pf_autotransformer` | a single-phase step-voltage regulator (Type B autotransformer) at a fixed tap |
| `pf_open_delta_reg` | an open-delta (ABBC) regulator bank. **Not an OpenDSS reference**: OpenDSS does not converge on this deck, so its test checks the regulated line-to-line voltages against the taps only (see the note above). The open-delta decks marked † carry the comparison with OpenDSS |
| `pf_mesh_unequal_ratio` † | a low-voltage **mesh closed across two transformers of unequal ratio**: the circulating current driven by the ratio mismatch, in SI and per-unit — the oracle for one voltage base per galvanic zone. `pf_autotransformer` is re-used the same way with a regulator nameplate voltage pair, which must not rescale the per-unit model |
| `pf_4w_two_section` † | **neutral phasors along a two-section four-wire feeder** with single-phase loads on different phases: the neutral voltage rotates by tens of degrees between the two ends of a section while the phases barely move, so a line angle window must leave the solution unchanged |
| `pf_delta_gen_1ph` † | a **two-terminal line-to-line generator** (`DELTA`, one coil), against OpenDSS's single-phase `Generator` across two phases; also the reference coil current for the test that its two per-conductor ratings act as one limit, whichever terminal the tighter one is listed against |
| `pf_open_delta_neutral`, `pf_open_delta_neutral_jumper` † | an **open-delta regulator bank on a four-wire feeder whose downstream neutral is not earthed**. The bank does not connect its neutral terminals; the neutral is carried past it by an explicit jumper, ideal in the first deck and 0.5 Ω in the second. The second is the oracle against an implicit neutral bond, which would short the jumper and report no neutral rise |
| `pf_cap_wye`, `pf_cap_delta` | fixed shunt **capacitor banks** (wye / delta) as a constant susceptance `B = q_rated/v_nom²`, validated against OpenDSS's own `Capacitor` solve in both SI and per-unit, and cross-checked against the equivalent `shunt` object |
| `pf_pv_1ph`, `pf_pv_4leg` | IBR current injection at a pinned dispatch — single-phase and FOUR_LEG |

† These decks live in
[`test/data/opf_review_oracles/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/test/data/opf_review_oracles)
and are exercised by `test/opf_review_opendss_tests.jl`. They are kept apart from
`pf_comparison/` because that folder is also swept by the `from_dss` round-trip
harness, and so they are not counted in the generated inventory above.

!!! note "Why these cases use an external oracle"
    The engine has two cheap internal checks: solve in per-unit and in SI and
    compare, or close a power balance. Both are blind to an error the two unit
    systems *share* — a wrong coil count, a missing conductor, a constraint
    applied to the wrong terminal. Each daggered case was written for a defect
    of that kind, found in a review of the engine, and is therefore held
    against OpenDSS instead. The design rule for new tests follows: prefer an
    independent solver where the case can be expressed in one; fall back to a
    closed-form answer; use per-unit-against-SI agreement only as a supplement.
    Fixes with no OpenDSS counterpart at snapshot level (the DC network,
    inverter control laws, the feasibility-slack metric) rest on closed-form
    and power-balance oracles in `test/opf_review_regression_tests.jl`.

The same decks hold the **profiler** to account. Every deck in
`pf_comparison/` (and the SWER feeder) is a case OpenDSS accepts, so `analyze` must
report no error on them and a bounded number of warnings: the noise-budget test
in `test/profiler_consolidation_tests.jl`. One exception is recorded there by
name (`pf_pv_1ph`, `E.INT.UNKNOWN_TERMINAL`, an import artifact), so a new error
on any other deck fails the test. The profiler's
own system-type verdicts (voltage levels, high-leg banks, which island is
referenced) are checked against `solve_pf` on the JSON fixtures in
[`test/data/profiler_systems/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/test/data/profiler_systems),
and its reading of inverter constraints against an independent linear program
(`test/ibr_rules_tests.jl`), because a single solve that returns zero current
shows zero is feasible, not that it is forced.

Single-phase, FOUR_LEG per-phase, and FOUR_LEG AVERAGE-reference **smart-IBR
droop** are additionally validated against OpenDSS `InvControl` (deadband, slope,
and saturation regimes) in `test/powerflow_comparison_tests.jl`.

**Each case must produce a meaningful voltage difference between its buses.** If
every terminal sat at ≈ 1 pu there would be nothing for a model error to
perturb and agreement would be trivial, so each fixture is loaded to create a
real drop: the line and load cases sag 5–11 % under load, and the transformers
add 2–3.5 % of series drop on top of the turns ratio (the autotransformer is
loaded to ≈ 82 % of rating for exactly this reason — at light load it would only
exercise the fixed tap, not the series impedance). A dedicated **load-scaling
sweep** solves `pf_3ph_line` at ×0.5 / ×1.0 / ×1.5 and asserts that agreement
holds as the operating point moves and that the most heavily loaded phase sags
further at each step. At those three points phase 3 sits 5.0 %, 11.0 % and
19.4 % below nominal, with a worst node error of 0.02, 0.05 and 0.11 V.

The sweep stops at ×1.5 by choice. In a check made for this page (not part of
the suite), OpenDSS stopped converging between ×1.6 and ×1.7, and BMOPF's
feasibility solve was inconsistent between ×1.7 and ×2.0: it converged at
×1.7 and ×1.9 and hit its iteration limit at ×1.8 and ×2.0. A solver failing
to converge is not evidence of the loadability limit, so where that limit lies
on this deck is not established. On a simple fold, two power-flow solutions
exist below the limit loading, a high-voltage and a low-voltage one; they
merge at the limit, and beyond it there is none.

### Source-angle convention

Every other fixture pins the slack reference at `New Circuit … angle=0`, so a
mistake in the **source-angle convention** — BMOPF's `voltage_source.v_angle` is
in **radians**, OpenDSS's `angle` in **degrees** — would never surface. The
`pf_combined_3ph_split` case closes that gap. It is one MV source feeding two
branches at once: a three-phase `delta_wye` (the 30° vector-group shift) and a
split-phase `center_tap` (the leg-polarity model). It is solved twice:

- **baseline** (`angle=0`) confirms the *combined* model is correct, isolating any
  model error from a convention error;
- **offset** rotates the slack reference by **+17°** — a non-30°-multiple, so a
  wrong unit or a flipped sign would show as a tens-of-percent mismatch, not a
  small one. The OpenDSS reference is re-angled in place (`Edit Vsource.source
  angle=17; Solve`) and BMOPF's `v_angle` is shifted by the same amount in radians.

Because a single-source, generator-free network has the source as its only angle
anchor, the offset must **rigidly rotate the whole solution** — every transformer
phase shift is relative and survives the rotation. The feasibility solve
converging from the offset also exercises the angle-aware voltage initialization.
A companion analysis test asserts the corollary: **vector-group tagging**
(terminal-map topology) and **voltage-level tagging** (`v_magnitude` / `v_nom`
ratios) read no angle, so both are byte-identical with and without the offset.

### Split-phase transformer depth

The split-phase (`center_tap`) transformer gets extra scrutiny because its two
LV half-windings are tightly coupled on a shared core — a per-leg *decoupled*
drop omits that coupling and silently spreads the legs apart under load. The OPF
therefore imposes the OpenDSS-consistent 5×5 primitive admittance (see the
[OPF reference](opf.md) and [Transformer primitive admittance](spec/transformer-admittance.md)),
and a family of fixtures pins it down rather than a single light-load case:

- **Leg symmetry under a balanced heavy load** (`pf_center_tap_balanced_heavy`):
  a perfectly balanced load must keep the two legs equal; the fixture asserts
  `|V_leg1 − V_ctr| ≈ |V_ctr − V_leg2|` directly, which a decoupled per-leg
  model fails.
- **Phase-to-phase, single-leg, and extreme one-leg loads**
  (`pf_center_tap_240` / `_singleleg_pn` / `_oneleg_extreme`): the 240 V load
  exercises the series-aiding winding polarity with zero center-tap current;
  the unbalanced loads drive the legs apart and check the split against OpenDSS.
  Node voltages are asserted at **atol 0.3 V / rtol 3e-3** (the general default
  is rtol 1e-3; `pf_center_tap_loaded` uses 0.5 V / 2e-3) and total losses
  within **3 %**.
- **OPF ↔ Ybus agreement** (`center_tap OPF and Ybus models agree`): the OPF
  builder and the Ybus exporter implement the device independently, so a test
  asserts the center-tap KCL closes on the `_yprim_center_tap` admittance, so
  the two paths cannot drift apart unnoticed.
- **Continuous tap optimization under drop + unbalance** (*optimized tap vs
  OpenDSS (center_tap)*): a free HV tap on `pf_center_tap_loaded` (5 km feeder,
  heavy unequal legs) is optimized, then OpenDSS is solved with that tap set on
  winding 1. Node voltages are asserted at **atol 0.5 V** (observed ≈ 0.25 V)
  and **total losses at rtol 0.08** (observed ≈ 5 %)
  (the core loss matches OpenDSS exactly on the boosted LV; the residual is a
  documented center_tap leakage deviation at this extreme
  boost point, see [transformer models](transformer_models.md)), and a wide-band
  internal-exactness check confirms the free degree-2 T-model reproduces the
  fixed-`Yprim` re-solve at ``t^\star`` (asserted at **atol 1e-3 V**) — so
  promoting the ratio to a variable adds no modeling error.
- **Exact tap² referral for Yd/Dy** (*optimized tap vs OpenDSS (delta_wye Dy)*,
  and *Yd/Dy fixed tap across the schema band*): the coupled delta-arm leakage
  carries the exact ``tap²`` referral (matching OpenDSS's winding-1
  self-impedance scaling — verified directly against OpenDSS's short-circuit
  `Yprim`), applied identically in the OPF and the `Yprim` export. Validated at
  the ±10 % schema band edges at 4 fixed taps for both Yd and Dy against
  OpenDSS's turns-scaled `Yprim`, plus the Dy optimized free tap — asserted at
  atol 0.5 V / rtol 3e-3 (observed ≈ 0.3 V) at *every* tap, not just nominal.

### Parse-path and primitive-admittance gates

Two further testsets validate the transformer modeling beyond the hand-built
fixtures above:

- **`from_dss` transformer fidelity** (`single_phase`/`wye_delta`/`delta_wye`):
  the vector-group cases above are built as hand-authored BMOPF nets; this set
  runs the *parse* path (`from_dss` of the same `.dss`) through `solve_pf` and
  compares to OpenDSS, matching voltages and total losses. It guards the
  no-load shunt normalization — placed on **winding 2** (the OpenDSS
  convention), including the magnetizing susceptance (`%imag` → negative
  `b_no_load`) — and the `delta_wye` leakage carried by PowerIO's BMOPF
  export, plus the `phases=1` requirement on grounding reactors without which
  the Dy neutral floats and the solve diverges.
- **Transformer `Yprim` matches OpenDSS** (`single_phase`, `center_tap`,
  `wye_delta`, `delta_wye`): the correctness gate from
  [Transformer primitive admittance](spec/transformer-admittance.md#7.-Validation-and-implementation) — the per-element primitive
  admittance is compared term-by-term against OpenDSS's own
  `CktElement.YPrim()`. This is the check that catches turns-ratio direction, √3
  scaling, shunt placement, and winding-polarity sign errors directly: it would
  have caught the original `center_tap` leg-split bug, and extending it to the
  delta subtypes exposed (and now guards) an inverted Yd/Dy export primitive
  that every symmetry/passivity oracle had passed. The Yd/Dy fixtures carry the
  wye neutral as an explicit bus terminal with external grounding, so the
  OpenDSS node set aligns directly with the BMOPF one.
- **OPF ↔ `Yprim` export at a solved setpoint** (`single_phase`, `wye_delta`,
  `delta_wye`, incl. off-nominal fixed taps; plus the `center_tap` variant
  above): the OPF builders and the `Yprim` export implement each subtype
  independently, so after a `solve_pf` the element current implied by the
  exported admittance (``I = Y_p V``) is compared node-by-node against the
  solved winding-current variables. This is the standing drift guard between
  the OPF engine and the exported primitive matrices.
- **Internal winding neutral grounding (`rneut`/`xneut`)**: OpenDSS grounds an
  impedance-grounded wye star point through a transformer-internal branch; the
  BMOPF `r/x_neutral_from`/`to` fields reproduce it. Validated three ways on an
  unbalanced Dy fixture whose ONLY LV earth path is that branch: full PF node
  voltages vs OpenDSS (the branch anchors the galvanically isolated LV island's
  reference; the grounded-wye star absorbs the zero-sequence load current
  metallically, so both engines agree at ≈0 V on the neutral), the
  `Yprim` neutral-node diagonal entry-wise vs `CktElement.YPrim()` (with a
  counterfactual check that omitting the stamp misses OpenDSS by ≈``|y_n|``),
  and the OPF↔`Yprim` setpoint gate.
- **PowerIO import fidelity** (`from_dss`): fixed off-nominal `taps=`, neutral
  grounding, and validated 3-phase 3-winding transformers arrive through
  PowerIO's BMOPF export and are checked end to end against OpenDSS.
  Unsupported winding sets refuse loudly.

### System nodal admittance gates

The gates above validate *per-element* primitives. Two further testsets validate
the *assembled* [system nodal admittance matrix](spec/nodal-admittance.md) — the
whole-network ``\mathbf{Y}`` built by [`ybus_passive`](@ref) /
[`ybus_linearized`](@ref) — against OpenDSS's own system matrix and power flow.

- **Passive `Ybus` matches OpenDSS `getYsparse`** (`test/ybus_tests.jl`): on
  purpose-built **load-free** decks (`test/data/ybus/`), OpenDSS's system Y is
  exactly the passive-element `Yprim`s plus the `Vsource` primitive. Compared
  over the non-source buses, `ybus_passive` reproduces OpenDSS's
  `YMatrix.getYsparse()` term-by-term — to machine precision for the line-Π and
  capacitor case, and ``\sim 10^{-6}`` for the imported Yd transformer (the
  residual is `%r`/`%noloadloss` import rounding, not a model difference).
  Load-free is deliberate: OpenDSS folds a load's linearized admittance
  (``\approx \overline{S}/|V|^2``) into its `getYsparse` diagonal, so a case with
  loads would not isolate the passive network.
- **Linearized `Ybus` power-flow residual** (`test/ybus_linearized_tests.jl`):
  at OpenDSS's converged voltage ``\mathbf{v}_0``, the fixed-point relation
  ``\mathbf{Y}\,\mathbf{v}_0 = \mathbf{i}_{\text{comp}}(\mathbf{v}_0)`` must hold
  — i.e. the net current is ``\approx 0`` at every non-source node. This is
  asserted for **both** fold modes (`:constant_z` and `:all`) across the
  `pf_comparison` ZIP (single-phase and delta), exponential, and constant-power
  decks, and
  is the strongest single check: it exercises the passive assembly *and* the
  load folding together against an independent OpenDSS power flow, with the load
  model's constant-Z / constant-I / constant-P split reconstructed exactly. One
  deck, `pf_zip_3ph`, is excluded because of a line-import quirk, not for any
  Ybus reason.

The `Ybus` gates run without JuMP — they need only OpenDSSDirect.jl — so they
execute on any CI job that has the OpenDSS reference available, independently of
the solver stack.

### Reusing the feasibility setup

The `.dss` files are portable and engine-agnostic: point your own solver at a
case, solve the same `.dss` in OpenDSS for the reference voltages, and compare
node-by-node with the mapping and tolerances above. No BMOPFTools dependency is
needed to reuse the baseline.

## [Validating a solution end-to-end — projecting the OPF onto a power flow](@id opf-projection)

The practical workflow now lives in
[Solution projection and power-flow comparison](solution_projection.md), under
**Verify & diagnose results**. It covers pinning a dispatch, BMOPF
self-consistency checks, external-engine comparisons and export qualifications.
The sections here describe the engine's fixtures and validation evidence.

## Dispatch evidence — analytic targets and cross-tool regressions

Feasibility checks agreement with the implemented physics; the tests below add
dispatch evidence. They are grouped by where the expected value comes from,
which sets what each group can show:

| Group | Source of the expected value | What agreement shows |
|---|---|---|
| Closed-form targets | derived by hand for the fixture | correctness on that fixture |
| Values from PowerModelsDistribution's test suite | asserted in PMD's own tests | agreement with another implementation |
| Control-law targets | the control law's own definition | the law is enforced as modeled |
| Bound-binding optima | reproduced in PMD, or this package's own value where marked | the limit is encoded as named, on that fixture |

### Closed-form analytic targets

Source: [`test/opf_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/opf_tests.jl).
Tiny networks whose optimum is solvable by hand, so the target is exact rather
than borrowed. For a single-phase resistive feeder the load-bus voltage is the
root of the power-flow quadratic

```math
V = \frac{V_s + \sqrt{V_s^2 - 4RP}}{2},
```

and dispatch/cost tests pin the objective directly:

| Test | Analytic target | Tolerance |
|---|---|---|
| T1 — single-phase resistive | `V = (V_s + √(V_s² − 4RP))/2 ≈ 947.214 V` | 0.01 V |
| T3 — forced generator dispatch | `V ≈ 974.342 V`, `objective = cost·P_gen/1000` (\$/h) | 0.01 V / 1e-4 \$/h |
| T4 — negative cost ⇒ `p_max` binding | each phase at `p_max = 50 kW`, `objective = −3·P_max/1000` (\$/h) | 1.0 W / 0.01 \$/h |
| T5 — power-balance identity | `P_source = P_load + P_line_loss` | 0.1 W |
| T10 — positive-sequence bound | balanced case, `vpos_max = 1050 V` binds ⇒ `V₁ = V_phase = 1050 V`; the 1 V negative- and zero-sequence bounds are only shown satisfied (at most 1 V) | 5.0 V |

The suite also pins per-unit ⇄ SI agreement, immutability of the input network,
and the result-dictionary contract (see [the result schema](results.md)).

### Values from PowerModelsDistribution's test suite

Source: [`test/pmd_opf_port_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/pmd_opf_port_tests.jl).
These fixtures rebuild PMD's small OPF test networks directly in BMOPF's native
schema (no PMD dependency) and assert the **dispatch totals that PMD's own test
suite asserts** — the slack injection summed over phases, reported as
`voltage_source[...]["ps"|"qs"]`. The values and the formulations below were
checked against the test files of PowerModelsDistribution 0.16.0
(`test/opf_iv.jl`, `test/opf.jl`), where PMD itself asserts them to
`atol = 1e-2` (to `atol = 1` for the delta + ZIP case). The 2/3-bus cases are
PMD's `IVRUPowerModel` tests (the formulation closest to BMOPF's
current-voltage engine); the 4/5-bus cases its `ACPUPowerModel` tests; the
delta + ZIP case its `FOTPUPowerModel` test, a first-order approximation, so
this package's exact AC solve is held to it only within 1 kW/kvar.
They are values stored from another tool, not recomputed live, and agreement
is not a proof of the global optimum.

**Locked-in baseline** (reuse these as regression targets; `atol = 1e-2 kW/kvar`
unless noted):

| Case | Σ pg (kW) | Σ qg (kvar) | PMD test and formulation |
|---|---:|---:|---|
| 2-bus diagonal | 18.209 | 0.208 | `opf_iv.jl`, `IVRUPowerModel` |
| 3-bus balanced | 18.345 | 9.194 | `opf_iv.jl`, `IVRUPowerModel` |
| 3-bus unbalanced | 21.4812 | 9.27263 | `opf_iv.jl`, `IVRUPowerModel` |
| 4-bus phase drop | 18.2632 | 9.02334 | `opf.jl`, `ACPUPowerModel` — also pins load-bus voltages |
| 5-bus phase drop | 59.9363 | −33.5395 | `opf.jl`, `ACPUPowerModel` — also pins mid-bus voltages |
| 3-bus delta + ZIP | 42.0464 | 18.1928 | `opf.jl`, `FOTPUPowerModel` (first-order approximation) — `atol = 1.0 kW/kvar` |

Each fixture rebuilds the network from the underlying OpenDSS source that PMD
ships (`case{2_diag,3_balanced,3_unbalanced,4_phase_drop,5_phase_drop,3_unbalanced_delta_loads}.dss`),
so the chain is OpenDSS case → BMOPF schema → BMOPF OPF → PMD objective.

### Control-law targets: volt-var and volt-watt

Source: [`test/volt_var_watt_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/volt_var_watt_tests.jl).
The smart-IBR Volt-var / Volt-watt droop is encoded as constraints *inside*
the OPF (see [Smooth droop encoding](relu_softplus_encoding.md) and the
[VVWO tutorial](tutorial_vvwo.md)). These tests check the optimizer lands on the
droop curve in every regime:

- **Volt-watt** — active power binds to the curtailment cap at the solved voltage
  (`atol = 5 W`) once the droop region is active (`V > 253 V`);
- **Volt-var** — reactive power follows the four-point characteristic, absorbing
  near `V4` (`atol = 5 var`) and ≈ 0 in the deadband (`|Q| < 30 var`);
- **voltage reference — aggregation** — `PER_PHASE` gives three distinct per-phase
  `Q`'s on an unbalanced bus while `AVERAGE` gives one common `Q` (the contrast the
  VVWO tutorial's appendix shows), plus the exact-vs-smooth encoding agreement as
  the corner-smoothing `ε → 0` (`atol = 2e-3`);
- **voltage reference — quantity** — the six `voltage_reference_type` values split
  correctly into quantity × aggregation, the `_AVERAGED` suffix drives aggregation
  on its own (without the legacy `voltage_aggregation` field), and phase-to-ground
  (`PG_PER_PHASE`) and phase-to-neutral (`PN_PER_PHASE`) dispatch differently once
  the neutral is displaced from ground.

### Bound-binding optima

Source: [`test/pmd_opf_bounds_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/pmd_opf_bounds_tests.jl).
Where the PMD test-suite cases leave the operating bounds slack, these fixtures make the target
bound active at the optimum. Other constraints can be active at the same point:
in G1 and several other two-generator cases one unit sits at its dispatch box,
and in S1 the zero-sequence cap is active alongside the positive-sequence one.
No claim is made that the optimum is unique or non-degenerate. DER generators driven by per-phase linear `cost` push the
network onto the limit, and the dispatch and binding value are pinned. Each
target is reproduced in a matching PMD formulation and hardcoded, so no PMD
dependency is needed at test time. The committed scripts in
[`test/scripts/pmd_reproduction/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/test/scripts/pmd_reproduction)
regenerate the numbers of every two-generator case (F onward) plus the Case-A
pipeline gate; the remaining single-DER targets (B–E) were locked from the
original IVREN reproduction and predate the scripts, so they are legacy
targets until that reproduction is reconstructed. Cases A–E use a single
DER; the later cases carry **two generators** whose split the binding bound
arbitrates. Before a two-generator case is locked, a cost-ratio check scales
each unit's cost by 9 and requires the dispatch of the units the case names
to move by at least 0.05 kW in the direction of the cost change (0.02 kW for
F). That shows the split responds to the cost; it does not show that the
optimum is unique or non-degenerate. All of these targets, and the check, were
last reproduced with PowerModelsDistribution 0.16.0 in December 2026.

The default reference is PMD's explicit-neutral `IVRENPowerModel`, whose wye
power equations are identical to BMOPF's IVR-EN engine. Two limits need other
references: the angle-difference bound (D1) is compared against the three-wire
`IVRUPowerModel` (PMD's EN models implement no angle constraint), and the
sequence bounds (S1–S3) against `ACPUPowerModel` with a custom builder (PMD
implements the sequence constraints only for ACP and wires them into no
shipped problem).

**Locked-in baseline** (dispatch `atol = 1e-2 kW`, binding bound `atol = 1e-2 V/A`;
two-generator rows list Σ pg per unit). The last column says where the
asserted dispatch comes from.

| Case | Binding bound | Bound value | Σ pg (kW) | Origin of the asserted value |
|---|---|---:|---:|---|
| A | bus voltage upper to ground `v_max` | 235 V | 11.7642 | PMD `IVRENPowerModel`, reproduced |
| B | line current `i_max` (no shunt) | 25 A | 17.6243 | PMD `IVRENPowerModel`, legacy |
| C | bus voltage lower to ground `v_min` | 218 V | 106.958 | PMD `IVRENPowerModel`, legacy |
| D | switch current `i_max` | 18 A | 12.6142 | PMD `IVRENPowerModel`, legacy |
| E | generator reactive `q_max` | 8 kvar/phase | — (pg ≈ 0) | PMD `IVRENPowerModel`, legacy |
| F | neutral voltage `vn_max` (2-D disc budget) | 6 V | 0.5809 + 0.4008 | PMD `IVRENPowerModel`, reproduced |
| G1 | phase-to-neutral upper `vpn_max` | 240 V | 27.0 + 3.3943 | PMD `IVRENPowerModel`, reproduced |
| G2 | phase-to-neutral lower `vpn_min` | 218 V | 23.7793 + 4.0 | PMD `IVRENPowerModel`, reproduced |
| H1 | phase-to-phase upper `vpp_max` (pair 1–2) | 405 V | 27.0 + 9.2675 | PMD `IVRENPowerModel`, reproduced |
| H2 | phase-to-phase lower `vpp_min` (per-pair floors) | 395 / 375 V | 11.0412 + 12.4209 | PMD `IVRENPowerModel`, reproduced |
| W1 | line `i_max` **with** from-side shunt | 25 A | 24.0 + 8.5463 | this package's value; PMD gives 24.0 + 8.5491 |
| X1 | transformer nameplate `s_rating` | 10 kVA/phase | 24.0095 + 12.0048 | this package's value; PMD, with a custom builder, gives 24.0010 + 12.0005 |
| D1 | branch angle difference `va_diff_min` | −0.03 rad | 18.0 + 7.6528 | PMD `IVRUPowerModel` (three-wire), reproduced |
| S1 | positive-sequence `vpos_max` | 236 V | 18.0 + 13.2433 | PMD `ACPUPowerModel`, custom builder, reproduced |
| S2 | negative-sequence `vneg_max` | 3 V | 3.4101 + 2.4158 | PMD `ACPUPowerModel`, custom builder, reproduced |
| S3 | zero-sequence `vzero_max` | 3 V | 3.4467 + 2.3883 | PMD `ACPUPowerModel`, custom builder, reproduced |

*Reproduced* means the committed script regenerates the value; *legacy* means
it was locked from an earlier reproduction that the scripts do not cover.
W1 and X1 assert this package's optimum, which differs from PMD's by a few
watts; the validation matrix therefore does not cite them as agreement with
PMD. X1 uses three single-phase units with small leakage, chosen so that the
two tools' rating conventions coincide; it does not settle how an unbalanced
multi-coil transformer should be rated.

The four-wire cases (F, G1, G2) run an explicit neutral conductor grounded
only at the source, so the pn/neutral quantities genuinely differ from
phase-to-ground at the constrained bus, and each fixture carries a
discrimination assertion (e.g. `|V_pg|` off the cap by far more than the
tolerance, or an unbounded bus/pair/line exceeding the capped one's limit) so
a mis-encoded bound cannot pass. Fixture data lives in
`test/data/pmd_bounds/`, shared verbatim between the testsets and the
reproduction scripts.

## Limit-encoding evidence and coverage

Feasibility checks the physics and optimality checks the dispatch — but both take
the **constraint set as given**. Neither asks the prior question: does each
inequality *limit* actually encode the engineering limit it is named for? A limit
can be wrong in a way that passes every test above — a sign error in an angle
constraint still yields "an optimum", just the optimum of the wrong feasible set.

This needs its own axis for two reasons:

- **OpenDSS cannot be the oracle.** OpenDSS is a power-flow engine with no OPF
  inequality limits, so the feasibility harness structurally cannot exercise a
  single limit constraint — they are *invisible* to it.
- **The limits are not box bounds.** The engine's variables are rectangular
  (`vr`, `vi`, `cr`, `ci`), so almost no network limit is a simple bound on a
  variable. They take four mathematically distinct shapes, and each shape hides a
  characteristic error mode:

  | Class | Shape | Encoding (rectangular) | The trap |
  |---|---|---|---|
  | **A — magnitude** | quadratic ball / annulus | `vr²+vi² ∈ [lb², ub²]`; `cr²+ci² ≤ ilim²`; `pg²+qg² ≤ s_max²` | the *lower* bound makes a magnitude limit a **nonconvex annulus** |
  | **B — angle** | bilinear cross/dot | `s = vr_k·vi_j − vi_k·vr_j`, `c = vr_k·vr_j + vi_k·vi_j`, then `tan_min·c ≤ s ≤ tan_max·c` | no angle variable exists; a **flipped cross-product sign or wrong pair ordering** is silent |
  | **C — sequence** | Fortescue then magnitude | `|V₁|², |V₂|², |V₀|²` from the `a`-operator combination of the three phase phasors | a **wrong rotation constant or `1/3` factor** passes feasibility unnoticed |
  | **D — power** | bound on a bilinear expression | `p = vr·ir + vi·ii`; `p_min ≤ p ≤ p_max`; `pf·q + tan_φ·p = 0` | even a "simple" P/Q bound is a **nonconvex constraint**, not a variable bound |

### The method: bind, then recompute from the primal

Source: [`test/network_limit_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/network_limit_tests.jl).
Each test (1) builds a minimal case in which the **target limit is active** at
the optimum, driving the network onto it (other constraints may be active too); (2) solves; (3) **recomputes the
limited quantity from the primal solution by an independent route** — `sqrt(vr²+vi²)`,
`atan2(vi, vr)` differences, an explicit Fortescue matrix, `sqrt(pg²+qg²)` — *never*
by reading back the constraint's own expression — and asserts it equals the named
threshold. Recomputing by a different route is what catches a factor-of, a flipped
sign, or a wrong constant; a test that echoed the constraint expression would not.
This mirrors the **control-law tests** above, which "land on the curve" by the
same logic.

The sequence-bound test T10 in [`opf_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/opf_tests.jl)
is the worked example: it rebuilds `V₁`, `V₂`, `V₀` from the solved rectangular
phase voltages with an independent Fortescue expansion and asserts that `V₁`
sits at `vpos_max`. Its 1 V negative- and zero-sequence bounds are only shown
to hold: the case is balanced, so those components are near zero whether or
not the bounds are encoded. Cases S2 and S3 above are the ones in which the
negative- and zero-sequence bounds bind.

### The limit inventory — test backlog and discussion

The table below enumerates the engine's nontrivial limits (from
`ext/BMOPFOpfExt/`). It is generated from the `[[limit]]` entries of
[`knowledge/validation_matrix.toml`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/knowledge/validation_matrix.toml),
whose cited test sets are checked to exist and not to be skipped scaffolds.
The status words are: **binding** — a test drives the limit onto its bound and
recomputes the limited quantity independently; **satisfied** — a test shows
only that the limit holds; **rejects** — a case that violates the limit does
not solve; **registered** — a test shows the constraint exists in the model;
**post-solve** — the limit is checked on the result only; **gap** — no test.
Test sets are named by the label before the colon in their name; the
bound-binding cases are the letters of the table above.

```@eval
import TOML, Markdown
using BMOPFTools
matrix = TOML.parsefile(joinpath(pkgdir(BMOPFTools), "knowledge", "validation_matrix.toml"))
cell(text) = replace(text, "|" => "\\|")
function label(name)
    head = first(split(name, ": "))
    return head != name && !occursin(' ', head) ? head : "“" * name * "”"
end
io = IOBuffer()
println(io, "| Limit | Class | Encoding | Source | Status |")
println(io, "|---|---|---|---|---|")
for limit in matrix["limit"]
    sources = join(("`" * basename(path) * "`" for path in limit["source"]), ", ")
    # One phrase per status, whichever files its test sets are in.
    statuses = String[]; labels = Dict{String,Vector{String}}(); notes = Dict{String,Vector{String}}()
    for entry in get(limit, "evidence", [])
        status = entry["status"]
        status in statuses || push!(statuses, status)
        append!(get!(labels, status, String[]), label.(entry["testsets"]))
        haskey(entry, "note") && push!(get!(notes, status, String[]), entry["note"])
    end
    entries = [replace(status, "_" => "-") * " (" * join(labels[status], ", ") * ")" *
               join((", " * note for note in unique(get(notes, status, String[]))))
               for status in statuses]
    haskey(limit, "gap") && push!(entries, "gap: " * limit["gap"])
    for id in get(limit, "records", String[])
        push!(entries, "evidence record `" * id * "`")
    end
    println(io, "| ", cell(limit["name"]), " | ", limit["class"], " | ", cell(limit["encoding"]),
            " | ", sources, " | ", cell(join(entries, "; ")), " |")
end
println(io)
println(io, "Two test sets in `test/network_limit_tests.jl`, L-A5 and L-A8, are skipped ",
        "scaffolds and are not cited: the binding tests they describe for the line ",
        "current and for the generator and IBR apparent power do not exist yet.")
Markdown.parse(String(take!(io)))
```

## [Network reduction evidence — Opti-KRON against the published results](@id opti-kron-validation)

[Error-bounded bus reduction](@ref opti-kron) implements robust Opti-KRON
(Mokhtari et al., arXiv:2611.21313). This section compares it with the
paper's results on the IEEE European LV test feeder: 907 nodes, all 1,440
one-minute load samples as training data, H = 5, ε = 0.01, 95% quantile
radii, and `K = 3` worst-case loadings added per iteration. The numbers come
from `scripts/opti_kron_eulv.jl` with Gurobi as the MILP solver and a 1 h time
limit per cell (`OPTI_KRON_TIME_LIMIT=3600`; the script defaults to 7200 s); the feeder data come from the IEEE
European LV test case.

**Structure.** The candidate set has 11,227 pairs and the structural maximum
(no error bound) is 88.6% of buses removed (103 super-nodes), both as in the
paper. The maximum is reproduced only when the reduced network must stay
radial (`preserve_radial=true`, the default); the paper does not state this
constraint, and without it the maximum is 91.1%.

**Reduction (% of buses removed) by set and threshold.** Unmarked cells are
certified for their set and minimal. Cells marked † hit the time limit before
the adversary certified an assignment; the value shown is a proven upper bound
on the reduction, the tighter of the master's lower bound and the certified
result at the next threshold (a larger Ē never needs more super-nodes).

| Set | Ē = 0.001 | 0.002 | 0.003 | 0.004 | 0.005 | Paper, Ē = 0.001 |
|---|---|---|---|---|---|---|
| scenario baseline | 86.7 | 88.2 | 88.3 | 88.5 | 88.6 | 86.7 |
| convex hull | 83.7 | 87.4 | 87.9 | 88.2 | 88.5 | 83.0 |
| box | 79.4 | 85.2 | 86.7 | 87.5 | 88.0 | ≈ 79.5 |
| ellipsoid | ≤ 68.8 † | 68.8 | 76.2 | 79.3 | 81.6 | ≈ 76 |
| Wasserstein ℓ1 | ≤ 83.1 † | 87.1 | 87.7 | 88.4 | 88.6 | 75.0 |
| Wasserstein ℓ2 | ≤ 84.9 † | 87.4 | 88.2 | 88.3 | 88.5 | ≈ 81 |
| Wasserstein ℓ∞ | 69.1 | 78.1 | 84.6 | 86.4 | 87.4 | ≈ 80 |

Paper values marked ≈ are read from its Fig. 2(a); the others are stated in
its text. Screening keeps 64–89% of the candidate pairs at Ē = 0.001 and
90–100% at Ē = 0.005 (paper: 54–70% and 89–98%).

- **The scenario baseline, convex hull and box agree with the paper** to
  within 0.7 percentage points. These sets have no tuning parameters: the
  samples fix them.
- **The ellipsoid and Wasserstein sets depend on calibration choices the paper
  does not fully specify** (the POET covariance tuning and the Wasserstein
  radius; see [Differences from the paper](opti_kron.md#Differences-from-the-paper)). Ours come out
  more conservative for the ellipsoid and ℓ∞ and less conservative for ℓ1 and
  ℓ2. All of them approach the structural maximum as Ē grows, as in the paper.
- **A Wasserstein certificate is a CVaR bound.** With N = 1,440 and ε = 0.01
  it bounds the average error over the worst 1% of the distribution, not
  every individual sample, so single training samples can exceed Ē (by up to
  1.9 Ē in this sweep).

**AC check.** On the same feeder (convex hull, Ē = 0.001), the largest AC
error at the eliminated buses is 0.96 Ē, against 0.92 Ē for the linear model,
and 0.07 Ē after the linear lift ([`lift_solution`](@ref)). The metric
compares each eliminated bus's super-node voltage in the reduced case with its
voltage in an AC power flow of the full network, over 48 training samples
(every 30th minute, starting at minute 1), from
`scripts/opti_kron_ac_validation.jl` (Gurobi for the reduction, Ipopt for the
power flows). The comparison on [Network reduction](@ref network-reduction)
covers kept and eliminated buses on a different sample set, so its numbers
differ.

## Reusing this for your own tool

| You want to … | Use | Evidence obtained |
|---|---|---|
| test power-flow / component implementations | the `.dss` cases + a live OpenDSS solve, compared as above | agreement with OpenDSS for the aligned fixture models |
| test optimization behavior | the closed-form targets, plus the PMD test-suite values as cross-tool regressions | correctness on the closed-form fixtures; agreement with another implementation on the PMD values, not general globality |
| validate smart-IBR control | the volt-var and volt-watt setpoints | control laws are enforced as modeled |
| validate your network-limit encodings | the bind-and-recompute method + the limit inventory | agreement with the intended quantity on the tested binding fixtures |

The two reuse paths are complementary: the analytic and PMD numbers are
*self-contained* baselines (copy the table, no dependency), while the `.dss`
feasibility cases need an OpenDSS solve to regenerate the reference — which is the
point, since OpenDSS is the external reference implementation used by this suite.

## Running the suite

The OPF and OpenDSS tests are optional dependencies, guarded in
[`test/runtests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/runtests.jl):

- the optimality tests (`opf_tests.jl`, `pmd_opf_port_tests.jl`,
  `volt_var_watt_tests.jl`) run when JuMP + Ipopt are present (`_HAS_JUMP_IPOPT`);
- the feasibility comparison (`powerflow_comparison_tests.jl`) additionally needs
  OpenDSSDirect.jl (`_HAS_ODS`).

When a dependency is absent the relevant testset is `@test_skip`-ped rather than
failed, so the core suite runs anywhere; CI sets `BMOPF_REQUIRE_TEST_DEPS=true` so
that a missing dependency fails instead. Run everything from the package root:

```
julia --project=test --startup-file=no test/runtests.jl
```

## [References](@id refs-validation)

1. D. M. Fobes, S. Claeys, F. Geth, C. Coffrin, *PowerModelsDistribution.jl: An
   open-source framework for exploring distribution power flow formulations*,
   Electric Power Systems Research, 2020. (Source of the ported optimality
   fixtures.)
2. R. C. Dugan, T. E. McDermott, *An open source platform for collaborating on
   smart grid research* (OpenDSS), IEEE PES General Meeting, 2011; the
   OpenDSSDirect.jl interface is used for the live reference solves.
3. M. Deakin, A. Pandey, F. Geth, *Mathematical Model and Data Model for
   Up-To-Four-Wire Distribution System OPF*, IEEE Task Force on Benchmarking
   Multiconductor OPF for Distribution Systems, draft V0.2, 2026.
4. R. C. Dugan, "A perspective on transformer modeling for distribution system analysis," 
   2003 IEEE Power Engineering Society General Meeting (IEEE Cat. No.03CH37491), Toronto, 
   ON, Canada, 2003, pp. 114-119 Vol. 1, doi: 10.1109/PES.2003.1267146.

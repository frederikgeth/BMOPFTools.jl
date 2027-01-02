# Operating limits and dispatch

This page is for readers who want to know whether the optimizer reaches the
right dispatch and whether each operating limit means what its name says.
The power-flow comparisons on [Circuit equations and external
comparisons](circuit_equations.md) take the constraint set as given. This
page holds the evidence about the optimization itself: dispatch targets whose
expected value comes from a closed form, from another tool's test suite, from
a control law, or from a reproduction in PowerModelsDistribution; and the
evidence that each operating limit encodes the quantity it is named for.

## Dispatch evidence

Feasibility checks agreement with the implemented physics; the tests below add
dispatch evidence. They are grouped by where the expected value comes from,
which sets what each group can show:

| Group | Source of the expected value | What agreement shows |
|---|---|---|
| Closed-form targets | derived by hand for the fixture | correctness on that fixture |
| Values from PowerModelsDistribution's test suite | asserted in PMD's own tests | agreement with another implementation |
| Control-law targets | the control law's own definition | the law is enforced as modeled |
| Bound-binding optima | reproduced in PMD, or this package's own value where marked | the limit is encoded as named, on that fixture |
| Global-optimality certificate | a global lower bound from an independently written formulation | the local optimum is the global optimum, on that fixture |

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
and the result-dictionary contract (see [the result schema](../results.md)).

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
the OPF (see [Smooth droop encoding](../relu_softplus_encoding.md) and the
[VVWO tutorial](../tutorial_vvwo.md)). These tests check the optimizer lands on the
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

### Global-optimality certificate

Source: [`test/global_optimality_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/global_optimality_tests.jl)
and [`scripts/global_optimality/certify_global_optimality.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/scripts/global_optimality/certify_global_optimality.jl)
(evidence records [`global-optimality-bound`](@ref record-global-optimality-bound)
and [`global-optimality-gurobi`](@ref record-global-optimality-gurobi)).
The groups above compare the engine with other implementations or with closed
forms. Ipopt solves the nonconvex OPF to a local optimum, and agreement between
two local solvers, or two formulations of the same nonconvex problem, does not
show that it is global. This check gives the optimum evidence that does not
rest on agreement, on two small cases:

1. **Lower bound.** The script writes the rectangular current-voltage OPF of
   each case by hand in plain JuMP (`hand_opf.jl`), from the raw JSON and
   without this package's parser or model builders, and solves it with Gurobi's spatial
   branch-and-bound for nonconvex QCQPs (`NonConvex = 2`, `MIPGap` 1e-7).
   Gurobi's best bound is a lower bound on the global optimum. The bilinear
   power equations need finite bounds on the device currents; they follow
   from the device ratings and the voltage floor, `|i| ≤ |S|max / v_min`, so
   they cut off no feasible point. A bound applies only to the model Gurobi
   receives, so the hand-written model rejects at intake, naming the field,
   any component or field it does not implement (a source power bound, a
   generator `s_max`, a line rating, a shunt), rather than ignore it. It
   mirrors a linecode matrix given in triangular shorthand, as the input
   convention says, and the script checks that the shorthand gives the same
   bound.
2. **Feasible point.** `solve_opf` (Ipopt, `SOLVER_TIGHT`, SI) gives a
   dispatch. The hand-written power flow is solved at that dispatch, every
   limit the model supports is read (the voltage limits on the power flow,
   the generator boxes on the dispatch), and the objective is recomputed in
   physical units. That is an upper bound.
3. **Gap.** The certificate is a gap between the two bounds within
   `GLOBAL_OPTIMALITY_GAP_RTOL` = 1e-6 of the objective (floor 1e-6 \$/h),
   ten times Gurobi's `MIPGap`. It compares objectives and feasibility, not
   dispatches, so it holds whether or not the optimum is unique.

| Case | Binding limit | Lower bound (\$/h) | Gap (\$/h) | Gurobi time |
|---|---|---:|---:|---:|
| `radial3_vmax`: single phase, three buses, two generators | `v_max` = 1030 V at the feeder end | −6.766187230 | 1.5e-10 | 0.01 s |
| `fourwire2_vmax`: four wire, coupled 4 × 4 line, two single-phase generators | `v_max` = 245 V on phase 1 | −1.914907281 | 1.1e-9 | 0.02 s |

Reproduced on 2026-12-07 with Gurobi 13.0.3. The objectives are negative
because the cheap generators export at the source's import price. As a
control, forcing the cheapest generator 1 kW below its optimal output gives a
feasible point about 4e-2 \$/h above the bound, so a local optimum that is not
global would fail the certificate. Gurobi cannot run in CI, so the CI test is
a regression against a stored bound: it stores the two bounds, runs the
candidate check of step 2 on the engine's dispatch, asserts the checked
objective against the stored bounds, and runs the control, the intake
rejections and the triangular-matrix check. The script, run by hand,
recomputes the bounds:

```bash
julia --project=scripts/global_optimality -e 'using Pkg; Pkg.instantiate()'
julia --project=scripts/global_optimality --startup-file=no scripts/global_optimality/certify_global_optimality.jl
```

What it does not show: the certificate covers these two cases only. The
hand-written model and the engine share one reading of the data specification
(units of the line matrices, phase-to-ground voltage limits, the sign of an
injection's cost), so an error in that reading would reach both. The
sensitivity of the optimum to a physical-unit perturbation, and its behavior
at an active-set change, are not tested.

The package's own lower bound, `BMOPFTools.bound_opf_global_optimum`
(experimental and not exported; see [Global lower bounds](../global_bounds.md)),
is checked against the same two stored Gurobi bounds. Its numerical estimate,
and its bound proved in exact arithmetic (`method = :verified`), must each lie
within the gap tolerance above of the Gurobi bound (evidence records
[`global-bound-gurobi`](@ref record-global-bound-gurobi) and
[`global-bound-verified`](@ref record-global-bound-verified)). This checks the
package's bound on these two cases; it adds no case to the certificate.

## Limit encoding

Feasibility checks the physics and optimality checks the dispatch, but both
take the constraint set as given. Neither asks the prior question: does each
inequality limit encode the engineering limit it is named for? A limit can be
wrong in a way that passes every test above. A sign error in an angle
constraint still yields an optimum, the optimum of the wrong feasible set.

This needs its own axis for two reasons:

- **OpenDSS cannot be the oracle.** OpenDSS is a power-flow engine with no OPF
  inequality limits, so the comparison with it cannot exercise a limit
  constraint.
- **The limits are not box bounds.** The engine's variables are rectangular
  (`vr`, `vi`, `cr`, `ci`), so almost no network limit is a simple bound on a
  variable. They take four mathematically distinct shapes, and each shape hides a
  characteristic error mode:

  | Class | Shape | Encoding (rectangular) | The trap |
  |---|---|---|---|
  | A: magnitude | quadratic ball / annulus | `vr²+vi² ∈ [lb², ub²]`; `cr²+ci² ≤ ilim²`; `pg²+qg² ≤ s_max²` | the lower bound makes a magnitude limit a nonconvex annulus |
  | B: angle | bilinear cross/dot | `s = vr_k·vi_j − vi_k·vr_j`, `c = vr_k·vr_j + vi_k·vi_j`, then `tan_min·c ≤ s ≤ tan_max·c` | no angle variable exists; a flipped cross-product sign or wrong pair ordering is silent |
  | C: sequence | Fortescue then magnitude | `\|V₁\|², \|V₂\|², \|V₀\|²` from the `a`-operator combination of the three phase phasors | a wrong rotation constant or `1/3` factor passes feasibility unnoticed |
  | D: power | bound on a bilinear expression | `p = vr·ir + vi·ii`; `p_min ≤ p ≤ p_max`; `pf·q + tan_φ·p = 0` | a P or Q bound is a nonconvex constraint, not a variable bound |

### The method: bind, then recompute from the primal

Source: [`test/network_limit_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/network_limit_tests.jl).
Each test builds a minimal case in which the target limit is active at the
optimum (other constraints may be active too), solves it, and recomputes the
limited quantity from the primal solution by an independent route:
`sqrt(vr²+vi²)`, `atan2(vi, vr)` differences, an explicit Fortescue matrix,
`sqrt(pg²+qg²)`. It never reads back the constraint's own expression. It then
asserts that the recomputed quantity equals the named threshold. Recomputing
by a different route is what catches a wrong factor, a flipped sign or a
wrong constant; a test that echoed the constraint expression would not. The
control-law tests above, which check that the dispatch lands on the droop
curve, follow the same logic.

The sequence-bound test T10 in [`opf_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/opf_tests.jl)
is the worked example: it rebuilds `V₁`, `V₂`, `V₀` from the solved rectangular
phase voltages with an independent Fortescue expansion and asserts that `V₁`
sits at `vpos_max`. Its 1 V negative- and zero-sequence bounds are only shown
to hold: the case is balanced, so those components are near zero whether or
not the bounds are encoded. Cases S2 and S3 above are the ones in which the
negative- and zero-sequence bounds bind.

### The limit inventory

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
# Escape table pipes, and underscores outside code spans, which would otherwise
# open emphasis (`s_max ... vpos_min` swallows the text between them).
function cell(text)
    parts = String.(split(replace(text, "|" => "\\|"), '`'))
    parts[1:2:end] .= replace.(parts[1:2:end], "_" => "\\_")
    return join(parts, '`')
end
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
println(io, "*Rejects* entries from `test/limit_boundary_tests.jl` come from a ",
        "determined operating point re-solved with the limit 1 % inside it, on it, ",
        "and 1 % outside it. The outside case must be reported infeasible; a solve that ",
        "stops for any other reason is inconclusive and fails the test. Each test set ",
        "states from its fixture why no operating point satisfies the outside limit.")
Markdown.parse(String(take!(io)))
```

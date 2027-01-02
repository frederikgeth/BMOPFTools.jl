# Scaling, initialization and diagnostics

This page is for choosing and checking the coordinates the solver works in:
which scaling mode to select, what each one risks in practice, how to build
and audit a custom or zone-local policy, and which diagnostics to inspect when
two nominally similar solves behave differently. Every mode is an exact change
of variables, so the physical solution set is the same in all of them; what
changes is the numbers the solver sees, its tolerances and its path.
[Solver coordinates explained](@ref scaling-explained) derives the modes from
the circuit equations, [Units and scaling](opf.md#Units-and-scaling) gives
the rules that assign the voltage bases, and the
[units tutorial](tutorial_units.md) works the classic bases by hand on one
feeder.

## [Choosing a scaling mode](@id scaling-modes)

Network data and extracted results are always SI: volts, amperes, ohms and
watts. The coordinates the solver computes in are a separate choice, made when
the model is built. [`solve_opf`](@ref), [`solve_pf`](@ref),
[`solve_feasibility_opf`](@ref) and [`build_opf_model`](@ref) offer five modes:

| Mode | Select with | Use it when | What it gives | What it costs | Status |
|:--|:--|:--|:--|:--|:--|
| **Classic per-unit** | the default (`per_unit = true`, `s_base`), or `OpfScaling(:classic; power_base)` | almost always | Variables of order one across voltage levels and quantity types; bases propagated from the source automatically. | Solver tolerances are measured in base units ([risk 1](@ref scaling-risks)); physical literals in a hook must be scaled; raw duals are in per-unit. | default |
| **SI** | `per_unit = false`, or `OpfScaling(:si)` | reproducing or benchmarking a raw-SI solve; reading solver tolerances directly in W, A and V | Absolute tolerances are physical; no base bookkeeping in hooks. | One model spans many orders of magnitude; networks with AC/DC converters are numerically fragile. | supported |
| **Custom, one power base** | `OpfScaling(; voltage_bases, power_base)` | controlled conditioning experiments with your own voltage bases | Alternative coordinates that are reproducible and recorded. | Every AC bus must be declared, and the bases must pass the line, switch and transformer consistency checks. Not an expected improvement. | supported, for experiments |
| **Zonal ampacity** | `OpfScaling(:zonal_ampacity)` | networks with many low-voltage zones behind isolating transformers, where one system base leaves LV branch currents far below 1 | Each LV zone's current base is its largest line or switch rating, so enforced branch currents are at most about 1 per unit; source and medium-voltage zones keep 1 MVA. Bases are derived from the network when the model is built and recorded with it. | As for zone-local. A zone without rated branches falls back to a transformer rating or to 1 MVA. Cases with free taps or volt-var control can reach a different local optimum than under classic. | experimental, as zone-local |
| **Zone-local** | `OpfScaling(; voltage_bases, power_bases)` | experimenting with power bases that change across isolating transformers, for example following transformer ratings | Order-one powers in zones of very different size. | There is no single power base: hooks must use [`opf_coordinate_bases`](@ref), and the absolute solver tolerance differs from zone to zone. Limited to the native device families listed [below](#Transformer-local-power-bases). | experimental |

All five share the same rules:

- An explicit `scaling_policy` takes precedence over `per_unit` and `s_base`.
  A conflicting `per_unit = false`, or an `s_base` that conflicts with an SI
  or classic policy, raises an `ArgumentError`. With a custom or zone-local
  policy, `s_base` is ignored with a warning.
- Only voltage and power bases are chosen. Current, impedance and admittance
  bases are always derived from them, so that the power and Ohm's-law
  equations keep their SI form
  ([derivation](scaling_explained.md#What-keeps-an-equation-in-its-SI-form)).
- Results are converted back to SI, and the warm start is built in physical
  coordinates, so a mode change does not change the physical initial state
  ([below](#Inspect-the-start-before-tuning-the-solver)).
- Objective terms built with the `opf_*_term` constructors mean the same in
  every mode, so a tuned weight stays correct
  ([objective weights](objectives.md#Weights-carry-units-—-and-that-is-deliberate)).
- The mode used is recorded by [`opf_diagnostic_schema`](@ref) (its `scaling`
  field) and [`opf_research_provenance`](@ref).

### [Risks of per-unit coordinates](@id scaling-risks)

1. **Solver tolerances are absolute in model coordinates.** Ipopt's
   `constr_viol_tol` defaults to `1e-4`
   ([Ipopt options](https://coin-or.github.io/Ipopt/OPTIONS.html)). At the default 1 MVA power base that is
   100 W in a power row and about 0.4 A in a KCL row on a 230 V bus. A problem
   with degrees of freedom is also held to the scaled optimality tolerance
   `tol`, so this rarely matters there. It matters for a *square* problem — a
   power flow, or an OPF with every decision pinned — which Ipopt may stop as
   soon as the violation is below `constr_viol_tol`, still reporting
   `LOCALLY_SOLVED`. [`solve_pf`](@ref), [`solve_opf`](@ref) and
   [`solve_feasibility_opf`](@ref) therefore tighten the tolerance to `1e-8`
   in per unit when the optimizer takes Ipopt's options. The physical size of the tolerance grows with the power base, and
   under a zone-local policy it differs between zones. For a square or pinned
   solve where the residual matters, solve in SI or pass a tight
   `constr_viol_tol`, and check the physical residual of the result rather than
   the status alone. The mechanism is explained in
   [Zero-degree-of-freedom solves](@ref solver-square-termination).
2. **Physical literals in a hook must be scaled.** The native model variables
   are dimensionless, so a watt cap written as `expr <= 5000` caps 5000 per
   unit. Divide by `opf_coordinate_bases(ctx, bus).power`, which is `1.0` in SI
   and is the correct local base under every policy. `opf_bases(ctx)` is
   `nothing` in SI, and its `s_base` is only a reference value under a
   zone-local policy. See the
   [hook checklist](tutorial_custom_formulations.md#6.-Hook-hygiene).
3. **Raw duals carry the base.** A dual read directly from the JuMP model, or
   with `opf_dual(ctx, key; units = :model)`, belongs to the row as stamped,
   in model coordinates, so the same constraint's dual generally differs
   between an SI and a per-unit solve by the constraint's base factor. [`opf_dual`](@ref) by default, and
   [`opf_physical_dual`](@ref), return the same sensitivity in every mode;
   compare and report those.
4. **The solver path depends on the base**, as the next section explains.

A case that solves in one mode and fails in the other often has a voltage that
nothing determines. Check that before changing the mode
([below](@ref undetermined-voltages)).

### [Objective scaling](@id objective-scaling)

An interior-point solver's stopping tests are absolute in the units the solver
sees, for the objective as for the constraints. Prices of a few 1e-4
currency/kWh give an objective whose gradient, in SI coordinates, is close to
Ipopt's tolerances. The solver then cannot tell the objective from zero: it
stops at its iteration limit, or at a feasible point that is not optimal while
reporting `LOCALLY_SOLVED`. Per-unit coordinates make the gradient larger but
do not remove the dependence on the size of the prices: a thousandth of those
prices fails in per-unit the same way.

[`solve_opf`](@ref), [`solve_pf`](@ref), [`solve_feasibility_opf`](@ref) and
[`build_opf_model`](@ref) therefore divide the objective by a scale before the
solver sees it. A layer between JuMP and the solver applies it and multiplies
the objective value, the objective bound and every dual by the same scale on
the way back. A positive scale changes neither the minimizer nor the sign of a
multiplier, so the result, `JuMP.objective_value`, `JuMP.dual`,
[`opf_dual`](@ref), the physical duals and the marginal prices are those of the
unscaled problem. The JuMP model keeps the objective as written.

| `objective_scale` | Scale |
|:--|:--|
| `:auto` (default) | The largest entry of the objective's gradient at the start values when it is below 1, so the solver sees a largest start gradient of 1; computed each time the model is solved, for an affine or quadratic objective. A larger gradient, a nonlinear objective, a zero gradient at the start (including one that is round-off from cancelling terms), or no objective keep 1. |
| a positive number | That number, for an objective of any type. |
| `:off` | No layer: the solver receives the objective as written, and nothing is recorded. |

`:auto` does not scale a large objective down. Dividing it would shrink the
multipliers, and the solver's absolute complementarity tolerance would then
stop it earlier: on the feeder of the [units tutorial](tutorial_units.md),
whose per-unit start gradient is 250, dividing by 250 left the per-unit
voltages 6.9 mV from the SI solve instead of 0.14 mV. Ipopt scales a gradient
above 100 down itself (its `nlp_scaling_max_gradient`).

The scale, the start gradient and the reason a scale stayed 1 are recorded in
[`result["opt_profile"]`](results.md#opt_profile-—-optimization-profile-screens).
[`profile_solution`](@ref) raises `W.SOL.OBJECTIVE_NEGLIGIBLE` when the start
gradient divided by the scale is below 1e-2, which a fixed scale that is too
large can cause.

On a reduced ENWL feeder whose source is priced at 4e-4 currency/kWh, the
unscaled SI solve ends after 2463 iterations at an objective of −0.2926
(`ALMOST_LOCALLY_SOLVED`). With `:auto` it ends after 49 iterations at
−0.3493, the per-unit optimum to 1e-7. On the test case of
`test/objective_scaling_tests.jl`, a fixed scale of 1 at prices of 1.3e-7
currency/kWh reports `LOCALLY_SOLVED` 0.7 % from the optimum. With `:auto`, a
rescale of every price by 1e-3 that keeps the start gradient below 1 leaves
the scaled problem unchanged, so the objective and every physical dual scale
by 1e-3 to within 1e-9.

Two cases receive no scaling. A model you create yourself and pass as
`model` to [`build_opf_model`](@ref) gets none unless you create it with
[`with_objective_scaling`](@ref). A solver without MathOptInterface's
incremental interface is passed through unwrapped.

```@docs
with_objective_scaling
```

### Power-base sensitivity

Keep the power base fixed and explicit when comparing solver settings: changing
it changes the coordinates the solver works in, and with them the iteration
path and the point where the solver stops. How large the effect is depends on
the feeder; the only recorded measurement is the zonal-ampacity benchmark in
[Choosing zone current bases from ratings](@ref scaling-zone-ratings). There
is no universal best base; BMOPFTools defaults to 1 MVA, and
[ampacity-based zone bases](#Ampacity-based-zone-bases) are the supported
network-derived alternative. The
[adaptive-barrier comparison](solvers.md#Trying-adaptive-barrier-updates-with-Ipopt)
holds the base fixed, so vary the power base in separate runs rather than
together with a solver-option change.

Treat a scaling change as an experiment in numerical coordinates. Compare the
recovered physical quantities and residuals under the same initialization
policy, as well as termination status and solve time. A supported policy does
not guarantee better conditioning or the same local solution from every
starting point, and a base that differs from 1 MVA is not by itself a defect.

### One mode, several names

The same mode appears under different names depending on where you meet it:

| Mode | Legacy keywords | Constructor | Policy type (public, not exported) | `kind` in diagnostics |
|:--|:--|:--|:--|:--|
| Classic per-unit | `per_unit = true`, `s_base` | `OpfScaling(:classic; power_base)` | `BMOPFTools.ClassicPerUnitScaling` | `"classic_per_unit"` |
| SI | `per_unit = false` | `OpfScaling(:si)` | `BMOPFTools.SIUnitsScaling` | `"si_units"` |
| Custom, one power base | — | `OpfScaling(; voltage_bases, power_base)` | `BMOPFTools.ConsistentPerUnitScaling` | `"consistent_per_unit"` |
| Zone-local | — | `OpfScaling(; voltage_bases, power_bases)` | `BMOPFTools.ZonePerUnitScaling` | `"zone_per_unit"` |
| Zonal ampacity | — | `OpfScaling(:zonal_ampacity)` | `BMOPFTools.ZonalAmpacityScaling`, resolved to `ZonePerUnitScaling` when the model is built | `"zonal_ampacity"` before the build; `"zone_per_unit"` with a `"derivation"` record after it |

`OpfScaling` defaults to the `:custom` mode, which yields the custom or the
zone-local policy depending on whether you pass `power_base` or `power_bases`.
Prefer `OpfScaling` over the policy-type constructors; it validates the
combination of arguments.

### Where to look next

Other pages treat the neighboring tasks.

| Task | Where to go |
|:--|:--|
| Understand why the bases are related as they are, and what a zone-local base adds | [Solver coordinates explained](@ref scaling-explained). |
| Learn voltage, current and power bases and objective units | [Units, bases and economics](tutorial_units.md), which derives the classic bases by hand on a bundled feeder. |
| See how the classic voltage bases are assigned | [Units and scaling](opf.md#Units-and-scaling) in the OPF reference. |
| Build a custom or zone-local policy | [Custom and zone-local bases](#Custom-and-zone-local-bases) below. |
| Inspect the coordinates at an AC or DC location | [`opf_coordinate_bases`](@ref). Use the location's bases rather than assuming a universal power base. |
| Inspect model blocks, scaling and initialization evidence | [`opf_diagnostic_schema`](@ref). Check the returned capabilities before relying on semantic-block completeness. |
| Interpret objective weights or compare norm encodings | [Objective weights](objectives.md#Weights-carry-units-—-and-that-is-deliberate), [norms](objectives.md#Which-norm?) and [pitfalls](objectives.md#objective-pitfalls). |

## Custom and zone-local bases

The `per_unit` and `s_base` keywords select the classic policy: one system
power base, with voltage bases seeded at the source and propagated through
isolating transformers. The typed [`OpfScaling`](@ref) boundary makes the same
choice explicit and lets you vary it reproducibly. The examples use the bundled
10 kV / 400 V feeder from the
[units tutorial](tutorial_units.md) and run when the documentation is built.

```@example scaling
using BMOPFTools, JuMP, Ipopt

net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data",
                           "profiler_systems", "eu_tn_four_wire.json"))

ctx = build_opf_model(net; scaling_policy = OpfScaling(:classic; power_base = 1e6))
classic = opf_bases(ctx).v_base                    # propagated voltage base per bus
```

`OpfScaling(:si)` solves in SI, and `OpfScaling(:classic; power_base = …)` is
the keyword default spelled out. To change the voltage and power coordinates
together, supply a complete, compatible voltage-base map. Halving every
propagated voltage base while choosing a 200 kVA power base gives:

```@example scaling
custom_bases = Dict(bus => 0.5 * base for (bus, base) in classic)
policy = OpfScaling(
    name = :half_voltage_200kva,
    power_base = 200e3,
    voltage_bases = custom_bases,
)
ctx = build_opf_model(net; scaling_policy = policy)

opf_coordinate_bases(ctx, "mv").current == 200e3 / custom_bases["mv"]
```

The voltage bases must be consistent: equal across every line, closed switch
and galvanically continuous regulator, and in the ratio of the per-conductor
nominal voltages across every isolating transformer. For an 11 kV coil between
two phases of a three-phase system that voltage is 11 kV/√3, as
[Units and scaling](opf.md#Units-and-scaling) explains; for a winding that page
lists as undecided, the ratio is that of the plain nominal voltages. A map that
breaks either rule raises an `ArgumentError` when the model is built, and the message states the base
that the unit accepts. The current, impedance and admittance
bases are derived from the voltage and power bases. When comparing two
policies, first establish that the physical solution and derivatives agree,
and only then compare solver trajectories; iteration counts alone are not
evidence that the mathematical problems match.

### Transformer-local power bases

A power base may also differ between galvanic zones. Pass per-bus
`power_bases` alongside the voltage bases — here 1 MVA on the MV side and the
transformer's 400 kVA rating on the LV side:

```@example scaling
zone_policy = OpfScaling(
    name = :transformer_local_power,
    voltage_bases = Dict(bus => base for (bus, base) in classic),
    power_bases = Dict(bus => (bus == "mv" ? 1e6 : 400e3) for bus in keys(classic)),
)
ctx = build_opf_model(net; scaling_policy = zone_policy)
evidence = opf_diagnostic_schema(ctx).transformer_scaling
(applied = evidence["applied_to_model"],
 identity = evidence["power_product_identity_passed"])
```

A power base may change only across an isolating transformer, and not across
a line, a closed switch or a galvanically continuous regulator
(`single_phase_autotransformer`, `open_delta_regulator`), where a proposal
with a voltage-base or power-base jump is rejected before the model is built.
Every isolating subtype is supported: `single_phase`, `center_tap`,
`wye_delta`, `delta_wye` and `n_winding`. The engine stamps the ratio of the
two power bases into each transformer's current coupling and referred
impedances, and into the AC/DC converter balance;
[Zone current bases](@ref scaling-zone-bases)
derives these coefficients and links each subtype's factor.

`opf_coordinate_bases(ctx, bus)` and
`opf_coordinate_bases(ctx, bus; domain = :dc)` expose the voltage, current, and
power coordinates to hooks without relying on internal base tables, and
`opf_diagnostic_schema(ctx).acdc_scaling` records every stamped converter
coefficient and the controller mode.

### Ampacity-based zone bases

Choosing a zone power base by hand gets hard on a feeder with hundreds of
low-voltage zones. `OpfScaling(:zonal_ampacity)` derives one from the data: in
a low-voltage zone fed by an isolating transformer, the current base is the
largest per-conductor `i_max` of the zone's lines and closed switches (a
branch rated only by a per-conductor `s_max` counts as ``s_{\max}/V_B``), and
the power base is that current times the zone's voltage base
([why this rule](@ref scaling-zone-ratings)). The rule is computed
by [`zonal_ampacity_bases`](@ref BMOPFTools.zonal_ampacity_bases), which needs no model, so you can inspect
the bases first. On the tutorial feeder the 400 V zone's lines are rated
250 A:

```@example scaling
bases = BMOPFTools.zonal_ampacity_bases(net)
[(z["zone"], z["base_source"], round(z["s_base"]), z["i_base"])
 for z in bases["zones"]]
```

The LV zone gets 230.9 V × 250 A ≈ 57.7 kVA, and the MV zone, which contains
the source, keeps 1 MVA. Three kinds of zone keep the fixed `mv_power_base`
(1 MVA unless you pass another value): a zone that contains a voltage source,
a zone above `lv_threshold` (1 kV line-to-line by default, compared with
``\sqrt{3}\,V_B``), and a zone that touches no isolating transformer. A
network with a single galvanic zone therefore gets the classic 1 MVA
coordinates unchanged.

A low-voltage zone with no rated line or switch uses the largest
[current-scale hint](augmentation_reference.md#Current-scale-hints) of its
branches, if [`augment_case`](@ref) or [`fix_case`](@ref) recorded one in
scale-only mode. Without hints it falls back to the largest per-conductor
rated current of the isolating transformers that touch it (the winding's
declared `i_max_from`, `i_max_to` or `i_max`, otherwise `s_rating` divided by
the phase count and the voltage base), and then to `fallback_power_base`.
Each zone's record says which rule set its base (`"base_source"`), and the
record travels with the model:

```@example scaling
ctx = build_opf_model(net; scaling_policy = OpfScaling(:zonal_ampacity))
derivation = opf_diagnostic_schema(ctx).scaling["derivation"]
(opf_coordinate_bases(ctx, "lv0").current, length(derivation["zones"]))
```

The policy resolves to a zone-local policy when the model is built, so every
rule of [zone-local coordinates](#Transformer-local-power-bases) and its
[costs](@ref scaling-zone-bases) apply. The scaling does not change enforced
thermal limits; a missing `i_max` stays unenforced.

The rule and the benchmark behind it are discussed in
[Choosing zone current bases from ratings](@ref scaling-zone-ratings).

### Auditing a proposed base change

`opf_diagnostic_schema` can also audit a proposal *without* changing the
model. The snippet below is schematic: `"hv"` and `"delta"` stand for the buses
of a two-zone network of your own, and it does not run on the tutorial feeder.

```julia
proposal = opf_diagnostic_schema(
    ctx;
    voltage_bases = Dict("hv" => 11e3 / sqrt(3), "delta" => 415 / sqrt(3)),
    power_bases = Dict("hv" => 10e6, "delta" => 1e6),
).transformer_scaling
proposal["proposal_admissible"]
proposal["power_product_identity_passed"]
proposal["requires_new_transformer_stamping"]
```

The report partitions buses into galvanically continuous zones and gives every
transformer interface's voltage-, current-, and power-coordinate ratios, with
the ratio of voltage bases that a custom policy must have
(`required_voltage_base_ratio_to_from`) beside the nameplate ratio. It
checks the identity ``V_B I_B = S_B`` and records whether explicit current and
power conversion is required. For directly galvanic regulator interfaces it
also reports `galvanic_voltage_base_compatible`; a different voltage base makes
the proposal inadmissible even if the power base is unchanged. Proposed voltage
bases must also pass the check that a model build applies to them
(`voltage_base_check_passed`). For a proposal
that differs from the context, `applied_to_model` stays `false`: this call
audits a design and never mutates an existing model.

## Semantic blocks and local reference scales

After `enforce_kcl!(ctx)`, `opf_diagnostic_schema(ctx).semantic_blocks` lists
the engine's paired coordinates and residuals: rectangular real/imaginary
voltage and current pairs, active/reactive power pairs, and their paired KCL,
voltage-drop, device-power, transformer, switch, and source equations when
present. Each entry is an `OpfSemanticBlock` holding its ordered members, canonical component
labels, physical quantity and unit, model-to-canonical transform, and
residual-set contract.

The set contract is derived from the actual JuMP constraints. An equality to
the origin is `:zero_equality`; paired source-voltage or load-power equations
with nonzero right-hand sides are `:scalar_bounds`. The distinction matters:
treating every equality pair as a zero residual would misreport how the residual
transforms between unit modes.

Selected declarations also carry a local physical reference scale and its
provenance. A load active/reactive residual pair, for example, uses the
per-phase nominal apparent-power magnitude when it is available. This is a
candidate nondimensionalization reference, not an instruction to mutate the
model and not the SI conversion factor. It lets an experiment compare
system-wide per-unit bases with device-local references without parsing JuMP
names or conflating units with numerical equilibration.

```@example scaling
enforce_kcl!(ctx)
blocks = opf_diagnostic_schema(ctx).semantic_blocks
load_blocks = filter(b -> b.quantity == :power &&
                          b.reference_physical_scale !== nothing, blocks)
(blocks = length(blocks), with_local_reference = length(load_blocks))
```

`opf_research_provenance(ctx)["semantic_references"]` serializes these
declarations, including reference-scale sources. Registration is metadata
only: it never changes variables, constraints, bounds, or coefficients.

## Inspect the start before tuning the solver

The [warm-start initialization](opf.md#Warm-start-initialisation) uses
network-wide source, grounding, conductor-map and winding relations to form a
zero-current phasor guess. Its transport diagnostics are available through
`opf_diagnostic_schema(ctx).initialization`. They describe the generated start,
not feasibility of the loaded network.

The initialization policy is invariant to the model coordinates: voltage
levels, phase-angle relationships, and zero neutrals are constructed in the
physical network semantics and then represented in the chosen units. A
different voltage base therefore changes `vr_init`/`vi_init` in model units but
not the physical initial state, which is what makes solver behavior comparable
across scaling policies.

For multi-voltage networks this is enforced by a network-wide sparse phasor
transport solve in per-bus nominal-voltage coordinates. Its rows use the actual
conductor maps and ideal winding equations, so a phase-B single-phase lateral
remains phase B after a label change, center-tap legs remain anti-phase, and
Yd/Dy or WYE/DELTA n-winding phase shifts compose through transformer chains.
Inspect the evidence rather than assuming it worked:

```@example scaling
initialization = opf_diagnostic_schema(ctx).initialization
(applied = initialization["applied"],
 residual = initialization["maximum_normalized_physics_residual"])
```

`initialization["maximum_normalized_residual_by_kind"]` breaks the residual down
by relation. The transport schema covers WYE, DELTA, center-tap, single-phase,
autotransformer, and open-delta relations. Zigzag would need an explicit
connection matrix in both the model and initialization layers and is not
supported.

[Warm-start initialization](@ref Warm-start-initialisation) in the OPF reference
describes the construction and its scope; continue with
[Trusting the solver](bounds/solver_trust.md) for solution branches and
start-dependence. The [solver guide](@ref solvers-common-settings)
connects model coordinates, tolerances and independent validation. Changing
backends and changing a formulation are separate experiments.

## [Voltages that no equation fixes](@id undetermined-voltages)

A network can leave a voltage undetermined. The secondary of an isolating
transformer without an earth connection can shift as a whole, and the primary
neutral of an unloaded transformer can move if nothing ties it to earth. Such a
case has infinitely many solutions, so its linearized equations are singular.
The solver's first step then depends on rounding, and can be as large as
``10^{16}`` in model units. One choice of solver settings, scaling mode or
machine solves the case, and another reports an iteration limit or local
infeasibility.

This is a property of the network, and no scaling mode removes it. It was
checked in January 2027 on every fixture of the package whose solve succeeds,
with nine settings of Ipopt's linear solver, in per unit and in SI. All fixtures
without an undetermined voltage solved with all nine settings in both modes.
Every fixture that solved with only some of the settings had at least one
undetermined voltage. Most fixtures with an undetermined voltage did solve with
all nine, so a successful solve does not show that there is none.

[`analyze`](@ref) reports a part of the network without any reference as
[`E.INT.NO_VOLTAGE_REFERENCE`](findings.md). It does not report a terminal that
is tied to the rest only through the winding of an unloaded transformer. The
remedy is to model what holds the voltage in the real network: the earth
electrode, the neutral connection, or the capacitance of the lines to earth. An
earth connection of 1 Ω at the primary neutral of such a split-phase fixture
makes all nine settings solve in two iterations in both modes
(`test/model_order_tests.jl`).

## [Names and the order of the model](@id model-order)

Rows and columns in another order give another rounding, and on a case with an
undetermined voltage another verdict. The engine therefore builds the model in
a fixed order: buses and elements sorted by identifier, and terminals in the
order in which the bus or the terminal map lists them.

| Change to the case | Effect on the model |
|---|---|
| Rename terminals everywhere, and keep the order of every list and the role of every terminal | None: the same rows, columns, coefficients and start values in the same order |
| Write the entries of a JSON object in another order | None |
| Rename a bus or an element | The same equations. Their order changes if the sorted order of the identifiers changes |
| List the terminals of a bus in another order | The same equations in another order. The start of a voltage that nothing determines can change |

A new order can change the iteration count and the last digits of a result.
When the optimum is not unique, it can also change which optimum is found.

Four conditions apply to the first row:

- New names need a declared role. The names `n` and `n_ref` are read as
  neutrals unless [`terminal_conventions`](conventions.md) lists the roles, so
  declare the roles when you rename.
- `n_ref` is reserved for the grounded return that [`from_dss`](@ref) adds. Do
  not rename it.
- A winding of an `n_winding` transformer with three or more terminals accepts
  only the names `a`, `b`, `c` and `n`.
- Voltage-sequence limits take the phase order from the labels of the source
  when those are recognized phase names, such as `a`, `b`, `c` or `1`, `2`, `3`.
  Exchanging such names changes what is called the positive sequence.

The order is the same for every Julia version; the last digits of the start values
can differ between versions. A `model_hook!` keeps this
property only if it does not loop over a `Dict` or a `Set` to add variables,
constraints or terms.

## Keep a numerical experiment interpretable

For repeated coefficient changes, follow [Repeated solves](repeated_solves.md)
before reusing a model. For a reported operating point, capture
[`opf_research_provenance`](@ref) using the
[experiment-provenance guide](differentiable_extensions.md#Experiment-provenance).
It records scaling and model/parameter fingerprints as well as solver evidence;
full-model provenance collection can be expensive, so use study checkpoints.

Finish with [independent solution verification](tutorial_trust_but_verify.md).
For an additional re-solve comparison, use [solution projection](solution_projection.md).
These checks serve different purposes from model-coordinate diagnostics.

# OPF result dictionary

This page is a reference for the dictionary that [`solve_opf`](@ref) returns,
for anyone who reads, stores or checks OPF results. [`solve_pf`](@ref) and
[`solve_feasibility_opf`](@ref) return the same layout with a few extra keys
(see [Keys added by other entry points](#Keys-added-by-other-entry-points)).
The last section describes the report that [`profile_solution`](@ref) builds
from a result.

The result is a plain `Dict{String,Any}` in SI units (V, A, W, var), whatever
[scaling mode](@ref scaling-modes) the solve used. Its
structure mirrors the input network: top-level keys match the network's
component types, and within each component the result is keyed by the
component id, then by terminal name (or winding label for transformers).

```julia
result = solve_opf(net)

result["termination_status"]   # "LOCALLY_SOLVED", "INFEASIBLE", …
result["objective"]            # objective value; units depend on solve mode
result["solve_time"]           # wall-clock time in seconds

result["bus"]["b1"]["1"]["vm"] # phase-1 voltage magnitude at bus b1 (V)
result["line"]["l1"]["1"]["cr_fr"]  # real part of current at from-terminal "1" (A)
result["generator"]["g1"]["1"]["pg"]  # active power on phase "1" (W)
```

Because the result is a plain dict, it serializes straight to JSON.
[`write_result`](@ref) writes it to a file or `IO`, and [`read_result`](@ref)
reads it back to an identical dict:

```julia
write_result(result, "result.json")
result2 = read_result("result.json")   # result2 == result
```

`write_result` keeps `NaN` tokens and is meant for storing results for this
package. To exchange a solution with other tools, or to check a solution from
another solver, use the strict-JSON [OPF solution exchange file](solution_file_reference.md)
([`write_solution`](@ref), [`read_solution`](@ref)), which separates the
minimal primal point from the derived quantities and binds the solution to its
case.

To turn the [`SolutionReport`](@ref) from [`profile_solution`](@ref) into a
Markdown file, pass a path to [`render_solution`](@ref):
`render_solution(report, "report.md")`.

On the bundled first-case feeder, the top-level keys are:

```@example results
using BMOPFTools, JuMP, Ipopt
net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data",
                           "case_development", "feeder.json"))
result = solve_opf(net; optimizer = optimizer_with_attributes(Ipopt.Optimizer,
                                                              "print_level" => 0))
always = ["termination_status", "primal_status", "result_count", "feasible", # hide
          "objective", "solve_time", "bus", "line", "switch", "load", "generator", # hide
          "ibr", "transformer", "voltage_source", "ground", "capacitor", "dc_bus", # hide
          "dc_branch", "modeled_volt_watt", "modeled_volt_var", "droop_relaxation", "droop_law_residual", # hide
          "complementarity", "opt_profile", "provenance", # hide
          "initialisation", "losses"] # hide
@assert sort(collect(keys(result))) == sort(always) # hide
sort(collect(keys(result)))
```

Every key in this list is present after every `solve_opf` call; a component
type that the network does not have maps to an empty dictionary. The keys
`marginal_prices`, `duals`, `global_bound` and `operability` appear only when
you ask for them, and the keys in the next section only from other entry
points.

## [Tables and plots](@id results-tables)

Five functions flatten the nested dictionary into column tables (NamedTuples
of equal-length vectors, which Tables.jl sinks such as `DataFrame` and
`CSV.write` accept directly). A bound or rating the case does not declare is
`missing`, never 0 or `Inf`. For worked examples, see
[Tabulate, export and plot a result](@ref howto-results).

| Function | One row per | Columns |
|---|---|---|
| [`bus_voltage_table`](@ref) | bus terminal | `bus`, `terminal`, `role`, `vm`, `va`, `v_min`, `v_max`, `vpn`, `vpn_min`, `vpn_max`, `margin` |
| [`branch_current_table`](@ref) | line or switch conductor end | `type`, `id`, `terminal`, `side`, `cm`, `i_max`, `loading` |
| [`device_power_table`](@ref) | load, generator or IBR coil | `type`, `id`, `bus`, `terminal`, `p`, `q`, `convention` |
| [`voltage_profile`](@ref) (in `.table`) | phase terminal reachable from a source | `bus`, `terminal`, `distance`, `v`, `v_min`, `v_max`, `basis` |
| [`conductor_loading`](@ref) (in `.table`) | rated conductor end, by loading | as `branch_current_table`; unrated ends in `.unrated` |

With RecipesBase loaded (through Plots.jl, for example), `plot` draws a
[`VoltageProfile`](@ref) and a [`ConductorLoading`](@ref).

```@docs
bus_voltage_table
branch_current_table
device_power_table
voltage_profile
VoltageProfile
conductor_loading
ConductorLoading
```

## Top-level fields

| Key | Type | Description |
|---|---|---|
| `termination_status` | String | JuMP termination status (e.g. `"LOCALLY_SOLVED"`, `"INFEASIBLE"`, `"TIME_LIMIT"`) |
| `primal_status` | String | Solver status of the primal candidate |
| `result_count` | Int | Number of available solver results |
| `feasible` | Bool | Solver-reported primal feasibility, independent of termination |
| `objective` | Float64 | For default `solve_opf`, cost rate (\$/h). For `solve_feasibility_opf`, the squared slack in A² in either unit mode (plus a tiny transformer tie-break; use `total_slack_magnitude_A`). Custom objectives retain caller-defined units. |
| `solve_time` | Float64 | Solver wall-clock time (s) |
| `bus` | Dict | Per-bus, per-terminal voltage results |
| `line` | Dict | Per-line, per-conductor current results |
| `switch` | Dict | Per-switch, per-conductor current results |
| `load` | Dict | Per-load, per-phase current and absorbed power |
| `generator` | Dict | Per-generator, per-phase current and produced power |
| `ibr` | Dict | Per-IBR, per-phase current and produced power |
| `transformer` | Dict | Per-transformer, per-winding-side currents |
| `voltage_source` | Dict | Per-source, per-phase slack current and imported power |
| `ground` | Dict | `bus => terminal => {cg_r, cg_i, cgm}` [A]: current flowing to earth at each perfectly grounded terminal |
| `capacitor` | Dict | Per-bank terminal currents and delivered reactive power `q` [var] |
| `dc_bus` | Dict | `dc_bus => terminal => {v_dc}` [V], signed pole voltage to earth |
| `dc_branch` | Dict | `dc_branch => conductor => {i_dc}` [A], plus a `loss` entry (see [`losses`](@ref results-losses)) |
| `modeled_volt_watt` | Dict | The Volt-watt cap each IBR coil was actually given (curve, base, smoothing mode, or `complementarity` with no smoothing width), for auditing the controller model; a hinge marked `"exact" => true` was written as its exact value on the voltage window (`droop_pruning`) and is evaluated unsmoothed; empty without a Volt-watt IBR |
| `modeled_volt_var` | Dict | The Volt-var law each IBR coil was given, as `modeled_volt_watt` (`baseline_var`, hinges with `slope_var_per_V`): `Q = baseline_var + Σ slope·h(U − breakpoint)` with `h` the encoding's smoothed hinge; read by [`check_operability`](@ref) to close the frozen-dispatch equations on the law; absent under `droop_encoding=:convex_hull`, which relaxes the law; empty without a Volt-var IBR |
| `droop_relaxation` | Dict | Empty unless `droop_encoding=:convex_hull`: per IBR coil and law, the monitored voltage, its window, the operating point, the exact law's value there, and the deviation (`deviation_var` for volt-var, `excess_W` over the volt-watt cap); a DC droop converter's entry is under `"dc"`, with `port_voltage_V`, `law_p_W` and `deviation_W` [SI] |
| `droop_law_residual` | Dict | Empty unless `droop_encoding=:complementarity`: the same rows as `droop_relaxation`, recomputed from the returned point and the curve as declared, so each deviation is the exact law's residual at the solution (`NaN` without a primal point) [SI] |
| `complementarity` | Dict | Empty unless `droop_encoding=:complementarity`: `n_pairs`, the pairs biactive at the returned point (`n_biactive`, `biactive_pairs`, `biactive_tolerance`), and `solver_certificate`, the solver's own certificate when it reports one (POUNCE: `certificate` one of `"S"`, `"W"`, `"none"`, `"not_searched"`, `"absent"`; `accepted_by`, `n_solves`, `total_iterations`, `max_abs_product`), else `nothing`. A biactive pair makes duals and marginal prices inapplicable |
| `opt_profile` | Dict | Optimization fingerprint of the solve: problem dimensions, active-set counts and dimensionless multiplier elasticities that do not depend on the scaling mode (see [`opt_profile`](#opt_profile-—-optimization-profile-screens)) |
| `marginal_prices` | Dict | Only with `solve_opf(...; marginal_prices=true)` or `marginal_prices=:decomposed`, which also splits each price into parts: KCL duals per bus terminal, the marginal price of power per device coil, settlement totals, self-checks and `PRICE` findings, in physical units. See [Marginal prices](marginal_prices.md) |
| `duals` | Dict | Only with `solve_opf(...; duals=true)`: every supported constraint dual as the sensitivity of the optimal objective to the row's right-hand side in SI units, grouped by constraint family with units, the same in every scaling mode. See [`opf_physical_duals`](@ref) |
| `global_bound` | Dict | Only with `solve_opf(...; global_bound=true)` (or `:estimate`, `:verified`): a lower bound on the global optimum from this solve's multipliers, as [`BMOPFTools.global_bound_to_dict`](@ref) returns it, in objective units. Experimental; see [Global lower bounds](@ref global-bounds). [`profile_solution`](@ref) reads it as supplied optimality evidence |
| `operability` | Dict | Only with `solve_opf(...; operability=true)`: the block [`check_operability`](@ref) returns, saying whether the solved point is a locally isolated solution of the circuit equations with the dispatch held at its solved values. [`profile_solution`](@ref) recomputes it rather than reading it; [`write_solution`](@ref) does not store it. See [Operability](@ref results-operability) |
| `next_steps` | Vector | Only from `solve_opf` and `solve_pf`, and only when `termination_status` is not `OPTIMAL`, `LOCALLY_SOLVED` or their `ALMOST_` forms: the diagnostics to run next, in order, each a `Dict` with a stable `id`, a one-line `text`, the documentation source `page` and its published `url`. An infeasible status (`INFEASIBLE`, `LOCALLY_INFEASIBLE`, `ALMOST_INFEASIBLE`, `INFEASIBLE_OR_UNBOUNDED`) gives `preflight`, `feasibility_opf`, `diagnose`; a status that suggests an unbounded objective (`DUAL_INFEASIBLE`, `NORM_LIMIT`) gives `unbounded`, `numerics`, `solver_settings`; any other status first adds `numerics` and `solver_settings`, because the solver stopped without a verdict on feasibility. Match on `id`, not on `text`. See [Diagnosing infeasibility](@ref infeasibility-tutorial) |
| `check` | Dict | Only with `check=:warn` or `check=:error`: the `mode`, the `error_codes` and the `errors` (`code`, `component_type`, `component_id`, `message`) that [`analyze`](@ref) reported before the solve; empty lists when it reported none. With `:error` and any ERROR Finding the solve throws [`CaseCheckError`](@ref) instead of returning |
| `provenance` | Dict | What binds the result to its solve (see [`provenance`](#provenance-—-what-the-result-was-solved-on)) |
| `initialisation` | Dict | Per-bus, per-terminal Ipopt start values (see below) |
| `losses` | Dict | Network-total active/reactive losses; per-element losses live under each `line`/`transformer`/`dc_branch` (see below) |

## Keys added by other entry points

| Key | Added by | Description |
|---|---|---|
| `is_power_flow` | [`solve_pf`](@ref) | `true`; marks the result of a power flow, where `objective` has no cost meaning |
| `slack_injections` | [`solve_feasibility_opf`](@ref) | `bus => terminal => {cs_r, cs_i, cs_mag}` [A]: the elastic slack current injected into KCL at each terminal that is not perfectly grounded |
| `total_slack_magnitude_A` | [`solve_feasibility_opf`](@ref) | Euclidean norm of all slack currents [A], ``\sqrt{\sum_k |c^s_k|^2}``; read this rather than `objective`, which adds a transformer tie-break |
| `is_feasibility_opf` | [`solve_feasibility_opf`](@ref) | `true` |
| `voltage_floor` | `solve_pf` or `solve_feasibility_opf` with `v_floor_pu` | The optional study floor: its value, definition, the floored magnitudes and those at the floor (see [Trusting the solver](bounds/solver_trust.md)) |
| `custom_injection` | a `solution_hook!` that records it | Net terminal power `p`, `q` [W, var] of devices a custom formulation added, positive into the network, so that the power-balance check in `profile_solution` can account for them |

[`diagnose_infeasibility`](@ref) reads `slack_injections`; the
[infeasibility tutorial](@ref infeasibility-tutorial) shows the keys in use.

## Candidate availability

`termination_status` is distinct from whether a candidate point was returned:
`primal_status` and `result_count` describe that. A `TIME_LIMIT` or
`ITERATION_LIMIT` candidate is kept, including an `INFEASIBLE_POINT`, for
diagnostics; a dual or infeasibility certificate is not a primal operating point.
When no candidate exists, variable-derived results are NaN. `feasible` means the
solver reported a feasible or nearly feasible primal status; it is not
independent validation (see [Verification report fields](@ref results-verification)).

## `bus` — voltages

```
result["bus"][bus_id][terminal] => Dict
```

All voltages are phase-to-ground (i.e. referenced to the global ground at
potential 0 V). The rectangular components `vr`/`vi` are the primary variables
solved by the OPF; `vm` and `va` are derived for convenience.

| Field | Unit | Description |
|---|---|---|
| `vr` | V | Real part of complex voltage |
| `vi` | V | Imaginary part of complex voltage |
| `vm` | V | Voltage magnitude: `√(vr² + vi²)` |
| `va` | rad | Voltage angle: `atan(vi, vr)` |

Grounded terminals (listed in `perfectly_grounded_terminals` or fixed by the
voltage source neutral) are present in the result with `vr = vi = vm = 0`,
`va = 0`.

The neutral terminal voltage is an explicit variable. In a balanced network it
is close to zero; in an unbalanced network it reflects the neutral shift.

## `line` — terminal currents

```
result["line"][line_id][terminal_name] => Dict
```

Conductors are keyed by **terminal name** taken from `terminal_map_from` of the
input line. A line with `terminal_map_from = ["1","2","n"]` produces result
keys `"1"`, `"2"`, `"n"`.

The reported quantities are the **total per-end currents**: the series current
plus that end's π-model shunt half-section, expressed as the current flowing out
of the bus into the branch. This is exactly the quantity the thermal magnitude
limit is enforced on (see the ratings in
[Lines: realization](spec/line.md#Realisation)).

| Field | Unit | Description |
|---|---|---|
| `cr_fr` | A | Real part of total current leaving the from-bus into the line |
| `ci_fr` | A | Imaginary part of total current leaving the from-bus |
| `cr_to` | A | Real part of total current leaving the to-bus into the line |
| `ci_to` | A | Imaginary part of total current leaving the to-bus |
| `cm_fr` | A | Current magnitude at from-end: `√(cr_fr² + ci_fr²)` |
| `cm_to` | A | Current magnitude at to-end: `√(cr_to² + ci_to²)` |

KCL sign convention: current is positive flowing **out of** the bus into the
branch. Internally the OPF solves a single series-current variable per conductor
with `c_to = −c_fr`; the shunt currents are linear functions of the bus voltages
and are added here to form the totals.

`cm_fr ≠ cm_to` when the linecode has a nonzero shunt admittance (π model),
because the two ends draw different shunt currents. For purely series lines (no
shunt) the totals reduce to the series current and `cm_fr = cm_to`.

Besides the per-conductor terminal keys, the line dict carries two reserved
keys: `"ground"` — the device's net current into earth (`cg_r`, `cg_i`, `cgm`
[A]), nonzero only with a phase-to-ground π-shunt — and `"loss"`, the element's
active/reactive losses (see [`losses`](@ref results-losses)).

## `switch` — switch currents

```
result["switch"][switch_id][terminal_name] => Dict
```

Conductors are keyed by terminal name from `terminal_map_from`. Open switches
have all currents fixed to zero; they appear in the result as `cr = ci = cm = 0`.

| Field | Unit | Description |
|---|---|---|
| `cr` | A | Real part of current, positive leaving the from-bus into the switch |
| `ci` | A | Imaginary part of current |
| `cm` | A | Current magnitude: `√(cr² + ci²)` |

Switches are ideal (lossless and voltage-coupling): `cr_from = -cr_to` exactly.
Only the from-side current is stored.

## `load` — absorbed power

```
result["load"][load_id][phase_terminal] => Dict
```

Loads are keyed by **phase terminal** name (the neutral terminal, if present,
carries no independent current variable and is absent from the result). For a
WYE load with `terminal_map = ["1","2","3","n"]` the result has keys `"1"`,
`"2"`, `"3"`.

The power fields confirm that the constant-power constraints were satisfied at
the solved operating point.

| Field | Unit | Description |
|---|---|---|
| `crd` | A | Real part of phase current drawn by the load |
| `cid` | A | Imaginary part of phase current drawn by the load |
| `pd`  | W | Active power absorbed: `Δvr·crd + Δvi·cid` |
| `qd`  | var | Reactive power absorbed: `Δvi·crd − Δvr·cid` |

`Δv = v_phase − v_neutral` for `WYE`/`SINGLE_PHASE`; `Δv = v_pos − v_neg` across
the DELTA element (terminal `k` to terminal `k mod n + 1`). For a feasible
solve `pd ≈ p_nom[k]` and `qd ≈ q_nom[k]`.

## `generator` — produced power

```
result["generator"][gen_id][phase_terminal] => Dict
```

Same terminal indexing as `load` — phase terminals only, neutral absent.

| Field | Unit | Description |
|---|---|---|
| `crg` | A | Real part of phase current injected by the generator |
| `cig` | A | Imaginary part of phase current injected by the generator |
| `pg`  | W | Active power produced: `Δvr·crg + Δvi·cig` |
| `qg`  | var | Reactive power produced: `Δvi·crg − Δvr·cig` |

When the optional `s_max` / `i_max` ratings are supplied the dispatch also
respects the apparent-power circle `pg² + qg² ≤ s_max²` and the
current-magnitude circle `crg² + cig² ≤ i_max²` (see
[Generators: realization](spec/generator.md#Realisation)).

## `ibr` — produced power

```
result["ibr"][ibr_id][phase_terminal] => Dict
```

IBRs are keyed by **phase terminal** name, following the IBR's
`topology`:

- `FOUR_LEG` — keyed by each phase terminal in `terminal_map`; the neutral
  (identified by its role, not its position) carries the summed return current
  and is absent.
- `THREE_LEG` (delta) — keyed by the first terminal of each conductor pair
  `(k, k mod n + 1)`; there is no neutral.
- `SINGLE_PHASE` — a single key, the phase terminal `terminal_map[1]`
  (referenced against `terminal_map[2]`).

| Field | Unit | Description |
|---|---|---|
| `cri` | A | Real part of the coil current injected by the IBR (the phase current, or for `THREE_LEG` the pair current; see below) |
| `cii` | A | Imaginary part of the same current |
| `pg`  | W | Active power produced: `Δvr·cri + Δvi·cii` |
| `qg`  | var | Reactive power produced: `Δvi·cri − Δvr·cii` |

`Δv` is the topology-appropriate voltage difference: phase-to-neutral for
`FOUR_LEG`, phase-to-reference for `SINGLE_PHASE`, and across the conductor pair
for `THREE_LEG`. For `THREE_LEG` the currents are the cyclic **pair** currents
`J[k]`, not conductor currents; a conductor current is `J[k] − J[k−1]`. Sign
convention matches the generator: positive `pg`/`qg` is
power injected into the network. See [IBRs](spec/ibr.md#Realisation) for the
constraint model (box `q_min`/`q_max` bounds, constant-power-factor coupling, the
`s_max` apparent-power circle, and the optional `i_max` current-magnitude limit
`cri² + cii² ≤ i_max²`).

## `transformer` — winding currents

```
result["transformer"][xfmr_id]["fr"|"to"][k] => Dict
```

An `n_winding` transformer is reported differently: its record has one key per
winding, `"w1"` … `"wN"`, each mapping phase-leg index strings to
`cr`/`ci`/`cm` (and `s`/`s_max` on a capped winding). It has no `"fr"`/`"to"`
keys and no `"ground"` entry. The rest of this section describes the two-bus
subtypes.

Transformer results use winding-side keys `"fr"` and `"to"`, each mapping to a
**positional index string** (`"1"`, `"2"`, ...) rather than a terminal name.
The two winding sides may have different terminal maps (e.g. a wye_delta
transformer has a neutral terminal on the wye side but not on the delta side),
so a shared terminal-name key is not well-defined.

To map position back to terminal: position `k` corresponds to
`terminal_map_from[k]` (from-side) or `terminal_map_to[k]` (to-side) in the
input network.

!!! note "Some subtypes index by winding, not terminal"
    For `single_phase` and `single_phase_autotransformer` the neutral is the
    return path, so positions index only the **phase** conductors. For
    `open_delta_regulator` the positions index the **two regulators** (`"1"`,
    `"2"`), not the four bus terminals — the shared-phase straight-through wire
    current is internal and not reported, and neither is the reference-bond
    current of a `single_phase_autotransformer`. In these cases position `k` does not
    align with `terminal_map[k]`.

| Field | Unit | Description |
|---|---|---|
| `cr` | A | Real part of winding current |
| `ci` | A | Imaginary part of winding current |
| `cm` | A | Current magnitude: `√(cr² + ci²)` |
| `s` | VA | Coil apparent power `\|V_coil·I_coil*\|`, on the winding whose nameplate cap is active (the from side, except `delta_wye`, whose wye coils are on the to side). Recorded from the cap's own auxiliaries, so it is exactly the quantity the constraint bounds. |
| `s_max` | VA | The nameplate cap applied to `s` (see the [per-subtype share](@ref transformer-nameplate-cap)). Present on the same winding as `s`. |

`s`/`s_max` appear only on the coil the nameplate cap is stamped on (see
[current vs. apparent-power limits](opf.md#Current-vs-apparent-power-limits)); the
opposite side carries currents only. `profile_solution` compares `s` against
`s_max` and reports `E.SOL.THERMAL_VIOLATION` / `I.SOL.THERMAL_ACTIVE`.

For ideal transformers the apparent power `S = V·I*` is conserved across
windings (up to the ideal turns ratio). Series winding impedances
(`r_series_from`, `x_series_from`, etc.) cause a small difference.

Alongside the `"fr"`/`"to"` winding keys, the transformer dict carries a
`"ground"` entry (net current into earth: `cg_r`, `cg_i`, `cgm` [A]) and a
`"loss"` entry (see [`losses`](@ref results-losses)).

When the transformer's tap is a **free decision variable** (see
[continuous tap optimization](@ref transformer-tap-optimization)), the solved tap
is also reported:

| Field | Unit | Description |
|---|---|---|
| `tap` | — | Optimized dimensionless tap multiplier (`single_phase`, `center_tap`, `delta_wye`, `wye_delta`) |
| `tap_ratio` | — | Optimized regulation ratio — scalar (`single_phase_autotransformer`) or `[a₁, a₂]` (`open_delta_regulator`; an entry is `missing` for a regulator whose tap was fixed while the other was free) |
| `tap_binding` | — | `true` when the optimized tap sits at a `tap_min`/`tap_max` bound (regulation range exhausted); per-regulator vector for `open_delta_regulator` |

These keys are present **only** when the tap was free (`tap_min < tap_max`); a
fixed-tap transformer reports neither.

## [`losses` — active/reactive losses](@id results-losses)

Losses are computed from the terminal-power identity
`S_loss = 1ᵀ S_from + 1ᵀ S_to`, summed over every conductor the element drives
(phases and neutral, both winding sides), using the per-device ledger of
terminal-current injections built during model construction. Because the
injected currents sum to zero internally, the result is independent of the
ground voltage reference.

The top-level `losses` dict holds the network totals over all lines,
transformers, and **DC branches**:

| Field | Unit | Description |
|---|---|---|
| `p_loss` | W | Total active power dissipated (≥ 0 for a passive network) |
| `p_loss_dc` | W | The share of `p_loss` dissipated in DC branches (zero without a DC network). `p_loss − p_loss_dc` is the AC-network loss, which is what closes the AC power balance: a converter enters that balance through its AC injection, which already nets out its DC side. The post-solve validator does not trust this field: it recomputes the share as Σ r·i² from the case resistances and the solved branch currents, and checks each reported voltage drop against r·i |
| `q_loss` | var | Net reactive absorption; **negative** when the network is net-capacitive (line charging, capacitor shunts) |

The same identity is attached **per element** under each line and transformer as
a `"loss"` sub-dict:

```
result["line"][line_id]["loss"]         => Dict
result["transformer"][xfmr_id]["loss"]  => Dict
```

| Field | Unit | Description |
|---|---|---|
| `p_loss` | W | Active power dissipated by this element (≥ 0; a negative value is non-physical and is flagged by `E.SOL.NEG_LOSS`) |
| `q_loss` | var | Net reactive absorption (negative = element is net-capacitive, e.g. line charging or transformer magnetizing) |
| `s_through` | VA | Throughput scale `Σ|V_t||I_t|` over the element's terminals, used to size numerical tolerances (`p_loss` is a difference of large near-equal terminal powers, so its cancellation noise scales with this) |

A DC branch dissipates real power in its pole and return conductors. Its loss
is the ohmic sum over its conductors, `Σₖ (v_from,k − v_to,k)·i_k`, reported as

```
result["dc_branch"][branch_id]["loss"]  => Dict("p_loss" => …)   # W
```

and included in `losses["p_loss"]`. (There is no reactive power on a DC
conductor, so `q_loss` is unaffected.) With DC losses in the total, the power
balance of a hybrid network closes: source injections minus load consumption
equal `losses["p_loss"]`, converters being lossless.

Switches are ideal (lossless) and carry no `"loss"` entry. The per-element
sub-dicts are present only when the result was produced with the loss ledger
(i.e. by `solve_opf`); they may be absent in results from other solvers.

## `voltage_source` — slack current and grid injection

```
result["voltage_source"][source_id][phase_terminal] => Dict
```

The voltage source is the network's current slack: it fixes terminal voltages
**and** injects the slack current that closes KCL at the source bus (see
[Voltage sources: realization](spec/source.md#Realisation)). Results are keyed by
phase terminal (neutral excluded — it carries the summed return current).

| Field | Unit | Description |
|---|---|---|
| `cr` | A | Real part of slack current injected at the phase terminal |
| `ci` | A | Imaginary part of slack current |
| `cm` | A | Current magnitude: `√(cr² + ci²)` |
| `ps` | W | Active power imported into the network: `Δvr·cr + Δvi·ci` |
| `qs` | var | Reactive power imported: `Δvi·cr − Δvr·ci` |

Positive `ps`/`qs` is power flowing **into** the network from the source. To
obtain the total active power drawn from the grid, sum `ps` over all phases:

```julia
src    = result["voltage_source"]["source"]   # your source id
p_grid = sum(v["ps"] for v in values(src))
```

## `provenance` — what the result was solved on

`result["provenance"]` lets a stored result be read apart from the session
that produced it. `solve_opf`, `solve_pf` and `solve_feasibility_opf` write
it; `extract_result` on a staged model does not.

| Field | Description |
|---|---|
| `format` | Layout version of the result dictionary, `"BMOPFTools.opf_result/1"` |
| `package` | `name` and `version` of the package that wrote the result |
| `case_sha256`, `case_hash_method` | Fingerprint of the solved snapshot ([`BMOPFTools.case_sha256`](@ref)) and the method that made it |
| `t_index` | The snapshot that was solved |
| `problem` | `"opf"`, `"power_flow"` or `"feasibility_opf"` |
| `objective` | `"generation_cost"` when `objective` is the default cost rate and no hook or custom builder could have replaced it; `"custom"` otherwise; the problem name for the other entry points |
| `solver` | `name`, and the `options` passed as `solver_options` (options set on the optimizer object itself are not visible here) |
| `per_unit`, `droop_encoding` | How the model was built |

[`profile_solution`](@ref) compares `case_sha256` with the case it is given
and raises `W.SOL.CASE_MISMATCH` when they differ, and it recomputes the
objective only when `objective` is `"generation_cost"`. The fingerprint covers
the case content without its `meta` block. `write_bmopf` writes terminal
roles out explicitly, so a case built in memory and its exported file have
different fingerprints: to keep a case and a result as a pair, solve the case
as it is stored.

## `initialisation` — Ipopt start values

```
result["initialisation"][bus_id][terminal] => Dict
```

The start values set on the `vr`/`vi` JuMP variables before `optimize!` is
called. These are captured immediately after the warm-start setup and before the
solver overwrites them. The section is always present (even for infeasible
results), so it can be read without checking `termination_status` first.

| Field | Unit | Description |
|---|---|---|
| `vr_init` | V | Real part of the start voltage |
| `vi_init` | V | Imaginary part of the start voltage |
| `vm_init` | V | Start voltage magnitude: `√(vr_init² + vi_init²)` |
| `va_init` | rad | Start voltage angle: `atan(vi_init, vr_init)` |

Grounded terminals are recorded as all-zero regardless of the start-value
setting, because they are fixed in the JuMP model and the solver ignores their
start value.

**Convergence diagnostics.** `profile_solution` reads this section and emits
warnings when the start values differ substantially from the solved values:

- `W.SOL.INIT_LEVEL_MISMATCH` — a terminal where `vm_init / vm_solved` is
  outside [0.1, 10]. The most common cause is applying the source voltage
  magnitude to buses on a different voltage level (e.g. a 6.35 kV source
  voltage applied to a 230 V LV bus via flat initialization). The solver may
  still converge but the path is longer and local-minimum risk is higher.
- `W.SOL.INIT_LARGE_ERROR` — a phase terminal where the init error exceeds
  20 % of the solved voltage magnitude. The start was a poor approximation.
- `I.SOL.INIT_NEUTRAL_NONZERO` — a neutral terminal with `vm_init > 0`.
  Neutral start values should be zero; a non-zero value indicates an
  initialization inconsistency.

To compare start and solved voltages manually:

```julia
init  = result["initialisation"]
buses = result["bus"]
for (bid, t_dict) in init
    for (t, ivals) in t_dict
        vm_s = buses[bid][t]["vm"]
        vm_i = ivals["vm_init"]
        vm_s > 0 && println("$bid.$t  ratio=$(round(vm_i/vm_s, digits=2))")
    end
end
```

## Coordinate spaces and sign conventions

| Quantity | Space | Sign |
|---|---|---|
| Bus voltage | Rectangular (`vr`/`vi`), phase-to-ground | — |
| Line current | Rectangular, referenced to from-bus direction | Positive leaving the bus into the line |
| Load current | Rectangular, phase current only | Positive flowing from bus into load |
| Generator current | Rectangular, phase current only | Positive flowing from generator into bus |
| IBR current | Rectangular, coil current (pair current for `THREE_LEG`) | Positive flowing from IBR into bus |
| Switch current | Rectangular, from-side only | Positive leaving the from-bus |
| Source current | Rectangular, phase current only | Positive flowing from source into network |
| Power (all) | `P = Re(V · I*)`, `Q = Im(V · I*)` | Positive = absorbed (load) / produced (generator) |

All phase-to-neutral voltage differences use the **solved** neutral voltage
(explicit JuMP variable), not a forced-zero assumption. This is the correct
reference for 4-wire networks where the neutral is not perfectly grounded.

## `opt_profile` — optimization-profile screens

`result["opt_profile"]` holds counts and screens computed from the solved JuMP
model:

| Field | Description |
|---|---|
| `n_variables`, `n_eq_constraints`, `n_ineq_constraints` | Problem dimensions |
| `degrees_of_freedom`, `dimension_method` | The count `n_variables - n_eq_constraints`, labeled as a count, not an equality-Jacobian rank |
| `n_active`, `n_weakly_active`, `n_unassessed_inequalities` | Inequalities that bind, that bind with a small multiplier, and that could not be assessed |
| `has_duals`, `n_missing_active_duals` | Whether duals were available, and how many binding rows lack one |
| `min_active_elasticity`, `median_active_elasticity`, `max_active_elasticity` | The multiplier elasticity over the binding rows (defined below) |
| `weak_activity_measure`, `tol_active`, `tol_primal` | The measure used for weak activity and its thresholds |
| `strict_complementarity` | A numerical screen on that measure and on the primal activity threshold |
| `n_multiplier_rows_screened`, `n_dual_sign_violations` | Scalar inequality rows with a dual, and those whose dual has the sign that contradicts the row above the weak-activity threshold |
| `complementarity_gap`, `complementarity_gap_relative`, `max_row_complementarity_relative` | The sum over those rows of the absolute products of multiplier and slack, in objective units, with the slack taken on the side the multiplier's sign selects (for an interval row, the lower side for a positive multiplier, the upper side for a negative one); the same as a fraction of the objective's magnitude; and the largest single product as that fraction. `nothing` for the fractions when the objective vanishes. This measures complementarity only, not stationarity, so it bounds neither the error of the duals nor of anything read from them |
| `barrier_iterations`, `solve_time_s`, `units` | Solver iterations, time (s), and whether the model was built in `"SI"` or `"per_unit"` |
| `objective_scale`, `objective_scale_mode`, `objective_gradient_start`, `objective_scale_reason` | The number the objective was divided by before the solver saw it; `"auto"` or `"fixed"`; the largest entry of the objective's gradient at the start, in the model's units and unscaled (`nothing` for a nonlinear objective); and why an automatic scale stayed 1 (`"no_objective"`, `"nonlinear_objective"`, `"zero_gradient"`, `"gradient_at_least_one"`, otherwise `nothing`). All `nothing` with `objective_scale = :off`. See [Objective scaling](@ref objective-scaling) |

The multiplier elasticity is dimensionless: the dual times the row's magnitude
at the solution, divided by the objective's magnitude. Unlike a raw dual, it
is the same in SI and in every per-unit scaling mode, except for an objective
or a row that is numerically zero at the solution (see
[`opf_differentiability_report`](@ref)). Unavailable evidence is
`nothing`; missing active duals or unassessed inequalities leave
`strict_complementarity` unknown. It does not establish local uniqueness,
second-order sufficiency or global optimality.

[`profile_solution`](@ref) copies these fields to
`report.results[:optimization]` and adds two screens there:
`has_active_inequalities` (some assessed inequality binds) and
`has_weakly_active_inequalities` (some binding inequality has a small
multiplier). The keys `is_opf` and `degenerate` are aliases for those two
screens, not task classifications or proofs of non-uniqueness. These four keys
are not in `result["opt_profile"]` itself.

## [Verification report fields (`profile_solution`)](@id results-verification)

The fields above are what the solver returned. [`profile_solution`](@ref) checks
such a result independently and returns a [`SolutionReport`](@ref); this section
describes what it reports.

The report's `results` field is a dictionary with the entries `:verdict`,
`:solution`, `:optimization`, `:transformer_loading` and `:voltage_zones`.
Read `:verdict` first; the other entries hold the detail behind it.

### The verdict

`report.results[:verdict]` states what was established, by which evidence and
at which tolerances. It is built from one record per check, so the Markdown
report and the JSON response say the same thing:

| Field | Content |
|---|---|
| `status` | `failed` when the feasibility checks or the objective check failed; `indeterminate` when feasibility is indeterminate; `checks_passed` otherwise |
| `summary` | One sentence: primal feasibility, objective, optimality evidence, case binding, and how many rows of each equation check were assessed ("18 of 20 terminal balances assessed") |
| `headline` | The messages of the first failing Findings, errors first, which state the physical consequence and its location (`Line 'l1' conductor '1': cm_fr=105.57 A exceeds i_max=50.0 A`) |
| `solver_claim` | `termination_status`, `primal_status` and `claimed_feasible`, as the solver reported them |
| `checks` | One record per check (below) |
| `feasibility` | `status` of primal feasibility alone (`checks_passed`, `failed`, `indeterminate`), `failing_codes` and `n_failing_findings` |
| `objective` | `status` (`passed`, `failed`, `not_assessed`) of the reported objective, with the `reported` and `recomputed` values |
| `optimality` | `tier` (`none`, `local_screens`, `estimated_bound`, `producer_verified_bound`), the multiplier screens, and the supplied global lower bound with its reader checks and `outcome` |
| `case_binding` | `status` (`matched`, `mismatch`, `unbound`) and the two fingerprints |
| `coverage` | Check ids by kind: `assessed`, `partial`, `unassessed`, `disabled`, `not_applicable`; `unassessed` also lists dimensions no check covers, such as `stationarity` |
| `tolerances` | Every tolerance in force ([`[solution]`](@ref config-reference)) |

A check record has an `id`, a `category` (`feasibility` or `objective`), an
`applicability` (`applicable`; `not_applicable` when the case has nothing to
check, such as no switch; `disabled` by configuration), an `outcome`
(`passed`, `failed`, `indeterminate`, `not_assessed`), a `reason`, the rows
assessed and expected, the `worst` row (its location, residual, unit,
tolerance and their ratio, all for the same location, so the comparison can be
reproduced) and the failing `finding_codes`. The checks are
`declared_bounds_and_ratings`, `source_and_ground_references`,
`result_consistency`, `load_setpoints_and_models`, `aggregate_power_balance`,
`dc_network`, the five recomputed equation checks below, and
`objective_value`. Each record is authoritative: a check that has nothing to
check in the case is `not_applicable`, one whose input is missing is
`indeterminate`, and expected rows are counted from the case before the
result is read, so a missing device coil counts as an unassessed row.

An enabled check whose input is missing from the result is `indeterminate`,
and makes primal feasibility indeterminate unless another check failed: a
result without line currents does not pass the line check. Rows outside what
the checker models (a transformer whose tap was a decision variable, a custom
formulation's devices) are counted as not assessed and reduce the coverage,
not the status. A disabled check is reported as disabled.

The [severity](@ref finding-severity) of a solution Finding tells you how it
bears on the verdict:

| Severity | Effect on the verdict | Examples |
|---|---|---|
| `ERROR` | Fails it | A violated bound (`E.SOL.VOLT_VIOLATION`), a recomputed equation that does not close (`E.SOL.KCL_RESIDUAL`), a residual check (`E.SOL.POWER_BALANCE`, `E.SOL.LOAD_RESIDUAL`) |
| `WARNING` | Does not fail it; a check that could not conclude leaves it `indeterminate` | Result data missing (`W.SOL.INCOMPLETE_RESULT`), a declared limit that cannot be assessed (`W.SOL.LIMIT_UNASSESSED`) |
| `INFO` | None | A bound within 1 % of binding (`I.SOL.VOLT_ACTIVE` and the other `_ACTIVE` codes), which is expected at an optimum |

Every Finding that fails the verdict is an error, but an empty
`errors(report)` is not a passing verdict: a check that could not conclude
raises at most a warning. Decide on `status`, or on `feasibility.status` for
primal feasibility alone. An objective that is not the cost of the reported
dispatch fails `objective.status` and `status`, not `feasibility.status`.

The feasibility checks are recomputed from the case. The optimality evidence
is supplied by the solve: the multiplier screens of
[`opt_profile`](#opt_profile-—-optimization-profile-screens) and, when
requested, a global lower bound. It does not change `status`, and no tier is
a certificate, because the candidate is not proved feasible; see
[What a lower bound does not prove](@ref global-bounds-limits).

### Supplied global lower bound

Before a bound in `result["global_bound"]` counts as evidence, the profiler
checks what it can from the result (`reader_checks`): the block names the
result's case (`case_sha256`, which `solve_opf` writes), its solver objective
and candidate objective equal the result's objective, and its gap equals its
candidate objective minus its lower bound. The `outcome` is then:

| `outcome` | Meaning |
|---|---|
| `closed`, `open` | Usable; the gap is within `global_gap_rtol` of the objective, or not. The tier becomes `estimated_bound` or `producer_verified_bound` after the rigor the producer reports; the profiler does not re-derive the bound (`I.SOL.GLOBAL_BOUND`) |
| `above_candidate` | The bound passes the reader checks and lies above the candidate's objective. If the bound is valid, the candidate is not feasible for the stored model. The tier is not raised (`W.SOL.GLOBAL_BOUND_ABOVE_CANDIDATE`) |
| `rejected` | A reader check failed or its data are missing; the bound is not used (`W.SOL.GLOBAL_BOUND_REJECTED`) |
| `not_bounded` | The block carries no bound |

### [Operability](@id results-operability)

This section is the field reference. The formulation and what each tier
establishes are on [Operability of a solved point](@ref operability-explained);
the steps are in [Check the operability of a solution](@ref howto-operability).

`verdict["operability"]` appears when `solution.operability.enabled` is
`true`, the result carries an `operability` block, or the execution interface
is called with `operability=true`. It is the block [`check_operability`](@ref)
returns. The profiler evaluates the circuit equations of the case with
generators and IBRs held at their solved setpoints, taps at their solved
values and loads on their voltage laws, at the reported voltages, and
factorizes their Jacobian once. No power flow is solved. Under
`controllers = "droop"` (the default), Volt-var laws, and Volt-watt caps that
bind, stay on the curves the OPF modeled (see
[Droop laws](@ref operability-droop)); `closure` is then `droop`, otherwise
`frozen_dispatch`. `equilibrium.provenance.droop_laws` lists the laws
closed, or `not_binding` for a Volt-watt cap held at its setpoint;
`equilibrium.provenance.droop_laws_frozen` lists those held at their solved
setpoints, each with a `reason`: `monitors_other_voltage`, `no_modeled_law`,
`relaxed_encoding`, `volt_watt_at_kink`, `rating_binding` or
`coil_not_found` (`I.SOL.OPERABILITY_CONTROLLERS_FROZEN`).

| `status` | `tier` | Meaning |
|---|---|---|
| `evaluated` | `local_regularity` | The Jacobian is nonsingular: the point is a locally isolated solution of these equations (`I.SOL.OPERABILITY_LOCAL_REGULARITY`); `near_singular` says whether the loads have brought its smallest singular value below `near_singular_ratio` of that of the linear part (`W.SOL.JACOBIAN_NEAR_SINGULAR`) |
| `evaluated` | `local_uniqueness` | Kantorovich's conditions hold at the solved point: a solution lies within `kantorovich.existence_radius` of it and no other within `kantorovich.uniqueness_radius` (`I.SOL.OPERABILITY_LOCAL_UNIQUENESS`) |
| `evaluated` | `no_load_connected` | The fixed-point certificate holds on a region around the no-load coil voltages that contains the solved point: it is the only solution in a region that also contains the no-load solution (`I.SOL.OPERABILITY_NO_LOAD_CONNECTED`) |
| `evaluated` | `none` | The Jacobian is singular in Float64 (`W.SOL.JACOBIAN_SINGULAR`) |
| `indeterminate` | `none` | A voltage is missing, or the reported voltages do not solve these equations within the nodal-balance tolerance (`W.SOL.OPERABILITY_INDETERMINATE`) |
| `not_applicable` | `none` | The case or result is outside the scope of the equations; `reasons` lists why (`I.SOL.OPERABILITY_NOT_APPLICABLE`) |

The verdict carries one check record of category `operability` and lists it in
the coverage; neither enters `feasibility.status` or `status`. The tier
`local_regularity` does not show that the point is the high-voltage solution:
in a two-bus constant-power case both solutions are regular below the nose. It
gives no margin to collapse either. The singular values are in per-unit
coordinates (`jacobian.s_base_VA` and the classic voltage bases) and change
with them; `sigma_min_ratio` does not in a case with one voltage base. It is 0
at a singular point and can exceed 1, and a low-voltage solution may show a
larger ratio than the high-voltage one: it measures how close the Jacobian is
to a singular matrix, not a distance in voltage or loading. Free nodes that
nothing connects to, such as spare terminals, carry no equation and are listed
in `equilibrium.isolated_nodes`.

`certificate` holds the fixed-point test, or `null` when
`solution.operability.certificate` is `false`. The test works in the voltages
of the coils with a voltage-dependent injection (loads, the frozen
dispatch and the closed droop laws). With ``W`` their voltages with only the network and the
constant-impedance loads present, it looks for a radius ``\rho`` on a grid of
`certificate_grid` points such that the map ``u \mapsto W - K\,i(u)``,
``K = C Y_{ff}^{-1} C^\top``, is a self-map and a contraction on the region
``|u_c - W_c| \le \rho |W_c|``. Its fields:

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason`: `no_voltage_dependent_injection`, `coil_budget_exceeded` (more coils than `certificate_max_coils`), `no_load_equations_singular` or `zero_no_load_coil_voltage` |
| `outcome` | `contains_candidate` (tier `no_load_connected` at a regular point; the solved point lies in a region that holds exactly one solution and, within the residual tolerance, approximates it); `excludes_candidate`, when the conditions hold on some region but every such region leaves the solved point out, so the solved point, if it solves the equations, is another solution (`W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION`); `inconclusive`, when they hold on no radius of the grid or the solved point lies within `certificate_exclusion_margin` of the certified solution (`I.SOL.OPERABILITY_CERTIFICATE_INCONCLUSIVE`) |
| `radius`, `candidate_radius` | For `contains_candidate`, the smallest valid radius whose region contains the solved point; for `excludes_candidate`, the largest valid radius. `candidate_radius` is the radius of the solved point |
| `valid_radius_min`, `valid_radius_max`, `distance_lower_bound` | The smallest and largest radii on which the conditions hold. Each valid region holds exactly one solution, so the certified solution lies within `valid_radius_min`. For `excludes_candidate`, `distance_lower_bound` is `candidate_radius − valid_radius_min`, a lower bound on the weighted distance between the solved point and the certified solution; it must exceed `certificate_exclusion_margin`, otherwise the outcome is `inconclusive` |
| `load_scale_lower_bound`, `radius_at_bound` | The largest uniform scale of every voltage-dependent injection for which the conditions hold on one region, and that region's radius. For every scale below it, a unique solution lies in that region; a lower bound on the loadability in that direction, not an estimate of it |

An `inconclusive` certificate says nothing about whether the network has an
operating point (PSK-000021). The arithmetic is Float64: "holds" means that
the sufficient conditions hold when the bounds are evaluated in Float64, not a
rounding-verified certificate.

`kantorovich` holds the Newton–Kantorovich test, or `null` when
`solution.operability.kantorovich` is `false` or the point is singular. With
``\eta`` the infinity norm of the Newton correction at the solved point,
``\beta`` the infinity norm of the inverse Jacobian there, and ``\gamma`` a
Lipschitz constant of the Jacobian on a ball of radius ``R``, bounded term by
term of the load laws and the closed droop laws, it looks on a geometric grid of ``R`` up to 1 pu for
``h = \beta\gamma\eta \le 1/2``. Then a solution lies within
``r_0 = (1 - \sqrt{1 - 2h})/(\beta\gamma)`` of the solved point and no other
within ``\min(r_1, R)``, ``r_1 = (1 + \sqrt{1 - 2h})/(\beta\gamma)``. Distances
are the largest change of the real or imaginary part of a node voltage, in per
unit of its voltage base. Its fields:

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason`: `size_budget_exceeded` (more real coordinates than `kantorovich_max_size`; ``\beta`` needs one sparse solve per coordinate) or `factorization_not_finite` |
| `outcome` | `unique` (tier `local_uniqueness` unless the certificate raises it further), or `inconclusive` when no ball of the grid satisfies the conditions |
| `eta`, `beta`, `h`, `ball_radius` | The quantities above, for the ball that gives the largest uniqueness radius |
| `existence_radius`, `uniqueness_radius` | ``r_0`` and ``\min(r_1, R)`` in per unit |

The statement is local, like regularity: on a two-bus case both solutions
satisfy the conditions, each with a ball that excludes the other. It does not
identify the high-voltage solution. The arithmetic is Float64.

`limit_margins` holds, at a regular point, the first limit reached along two
stress directions, or `null` when `solution.operability.limit_margins` is
`false` or the point is singular. Along a direction ``\lambda`` (1 at the
solved point) it takes the tangent ``dV/d\lambda`` from the factorized
Jacobian (one sparse solve per direction) and, for each declared limit, the
change ``\Delta\lambda = (\text{limit} - m)/(dm/d\lambda)`` of the scaled
quantity at which the monitored magnitude ``m`` reaches it, to first order.
The limits are those the profiler checks: `v_min`/`v_max` (phase to earth),
`vpn_min`/`vpn_max`, `vpp_min`/`vpp_max` on buses, and `i_max` per conductor
at both ends of a line. Sequence-voltage, transformer and switch limits are
not included. Its fields:

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason` `no_limits` |
| `n_limits`, `n_lines_unassessed` | Monitored quantities, and rated lines whose admittance or terminals could not be read |
| `directions` | One record per direction: `load` (every load scaled, its constant-impedance share included) and `ibr_active_power` (the active power of every IBR at its setpoint; an IBR curtailed by a closed Volt-watt cap does not scale) |
| `directions[].scaled_active_power_W`, `n_coils` | The active power the direction scales (consumed, or exported) and the coils it scales; `reason` `nothing_to_scale` when there are none |
| `directions[].increase`, `.decrease` | The first limit reached when the scaled quantity grows or shrinks: `delta` (the change, as a fraction of the solved value), `limit_kind` (for example `v_min`, `vpn_max`, `i_max`), the bus and terminal or pair, or the line, conductor and end, the solved `value`, the `limit`, the `sensitivity` ``dm/d\lambda`` and `violated` (the limit is already passed; `delta` is 0). `null` when no limit lies in that sense |

The values are first-order estimates, accurate for small margins: they are not
certified, and the load scale of the certificate is a different quantity.
`I.SOL.OPERABILITY_LIMIT_MARGIN` summarizes them.

`grid_strength` holds, for each IBR, the Thevenin impedance of the passive
network with the loads removed, seen by the unit's coils driven together in
the pattern of their own solved voltages (the positive-sequence impedance for
a balanced three-phase unit), or `null` when
`solution.operability.grid_strength` is `false`. Voltage sources are ideal, so
only the impedance in the case counts. Its fields:

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason`: `no_ibr`, `ibr_budget_exceeded` (more IBRs than `grid_strength_max_ibrs`; one sparse solve per IBR) or `network_singular_without_loads` |
| `ibrs[].z_thevenin_ohm`, `x_over_r` | The impedance, `re` and `im` in ohms, and its X/R ratio |
| `ibrs[].s_short_circuit_VA` | ``\sum_k V_k^2 / \lvert Z \rvert`` over the unit's coils, with ``V_k`` the nominal coil voltage where the case gives one, else the solved one |
| `ibrs[].s_rated_VA`, `scr` | The unit's rating (the sum of `s_max` over its coils) and the short-circuit ratio; `W.SOL.OPERABILITY_WEAK_GRID` when `scr` is below `scr_min` |

`regulation_reserve` says which voltage-regulating devices can still act at
the solved point, or is `null` when `solution.operability.regulation_reserve`
is `false` or the status is `not_applicable`. It reads only the case and the
result, so it is also reported when the status is `indeterminate`. A bound
binds within `reserve_rtol` of the tap range, or of the coil's largest rating
or bound. Its fields:

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason` `no_regulating_device` (no free tap and no IBR with a result) |
| `taps` | One row per free tap (`tap_min < tap_max`, or `tap_ratio_min < tap_ratio_max`; one row per regulator arm): `transformer`, `subtype`, `arm`, `key`, the solved `value`, `min`, `max`, `position` (0 at the lower bound, 1 at the upper) and `at_limit` (the bound's key, or `null`) |
| `ibr_coils` | One row per IBR coil: `p_W`, `q_var`; `q_inject_reserve_var` = ``\min(q_\max, \sqrt{s_\max^2 - P^2}) - Q`` and `q_absorb_reserve_var` = ``Q - \max(q_\min, -\sqrt{s_\max^2 - P^2})``; `p_shed_reserve_W` = ``P - p_\min`` and `p_add_reserve_W` = ``p_\max - P``; `binding` (any of `q_max`, `q_min`, `s_max`, `p_max`, `p_min`); `q_inject_exhausted`, `q_absorb_exhausted`; and, under a Volt-var profile, `volt_var_voltage_V` and `volt_var_region`: `responsive` (on a sloped segment of the declared curve), `deadband`, `saturated_low_voltage` or `saturated_high_voltage` (beyond the end knots, where the law no longer moves Q) |
| `summary` | Counts of free taps and taps at a bound, of IBR coils and coils whose injection or absorption is exhausted, the summed reserves, and the number of coils per Volt-var region |

`I.SOL.OPERABILITY_REGULATION_RESERVE` lists the taps at a bound, the IBR
coils at a reactive-power or rating limit, and the saturated Volt-var laws.
The reserves are those the bounds of the case allow; a tap's direction of
effect on voltage depends on the winding it sits on and is not inferred.

`tangent` reports, for a regular point, the first-order change of the per-unit
voltages per unit of uniform scale of every voltage-dependent injection,
``J^{-1}\,\partial F/\partial\lambda``, from the same factorization:
`max_sensitivity_pu`, at `node` of `bus`. It grows without bound toward the
nose. It is a sensitivity at the solved point, not a margin.

### Recomputed circuit equations

`report.results[:solution]["equation_residuals"]` holds five checks that use
the case and the reported voltages, currents and powers, and no solver data:

- `nodal_balance`: Kirchhoff's current law at every reported bus terminal.
  The lines, shunts, capacitors and transformers of the case are assembled
  into a nodal admittance matrix as in [`ybus_passive`](@ref); at the
  reported voltages, the current it draws from each terminal is compared with
  the reported device, switch and earth currents injected there
  (`E.SOL.KCL_RESIDUAL`). Switches are not merged: each side keeps its
  own row and the reported switch current enters both. Perfectly grounded
  terminals, and the earthed neutral of a voltage-source bus, keep a row
  closed by the reported earth current; a terminal bonded to them through a
  connection whose current is not reported (a regulator's shared neutral)
  shares that row and needs no earth current of its own. The elastic slack
  currents of a feasibility OPF (`slack_injections`) are not part of the
  case, so they are left out of this balance; `relaxed_model` reports the
  balance with them added and the total slack, which says whether the
  relaxed model balances while the status says whether the network does. Only connections whose current the
  result does not report (an autotransformer's reference bond, an open-delta
  bank's common phase, a line of exactly zero impedance) merge terminals into
  one row; `n_reduced_nodes` counts those rows, and each such row is marked
  `reduced`.
- `ideal_connections`: the voltages on the two sides of every closed switch,
  internal bond and zero-impedance line (`E.SOL.CONNECTION_VOLTAGE_RESIDUAL`).
- `open_switches`: the current reported through every open switch, which must
  be zero (`E.SOL.OPEN_SWITCH_CURRENT`); the nodal balance cannot see it.
- `line_currents`: each reported line end current against the line's
  impedance and shunt admittance at the reported end voltages
  (`E.SOL.BRANCH_CURRENT_RESIDUAL`).
- `device_power`: each reported load, generator, IBR and voltage-source coil
  power against `V · conj(I)` (`E.SOL.DEVICE_POWER_RESIDUAL`).

Each summary has a `status` (`passed`, `failed`, `not_assessed`,
`not_applicable`), the row counts, `unassessed_by_reason` with
`n_missing_evidence`, the `unit`, and the ten `worst` rows, each with its
`location`, `residual`, `scale`, `tolerance` and `tolerance_ratio`.

The tolerance of a current row is `abs + rtol × scale`, where `scale` is the
sum of the magnitudes of the terms the row adds up: ``|Y_{ij}|\,|V_j|`` over the row
and the injected current magnitudes. It measures the cancellation in
evaluating the sum, not a physical current. On an unloaded 1 kV line of
1 mΩ, the two admittance terms are 1 MA each while no current flows, and the
default `rtol` of 1e-6 accepts a 2 A residual. Set `current_residual_max_A`
to cap the tolerance with an engineering threshold where that matters.

Current magnitudes (`cm_fr`, `cm_to`, `cm`, `cgm`) are redundant with the
rectangular currents beside them. Wherever both are supplied, the limit
checks use the magnitude of the rectangular current, which the equation
checks also read, and a supplied magnitude that disagrees raises
`E.SOL.CURRENT_MAGNITUDE_INCONSISTENT`.

Reported transformer winding currents and the DC network equations are not
recomputed; the transformers enter the nodal balance through their admittance.
The aggregate power balance is not assessed when a device, capacitor or loss
total is missing from the result, rather than read as zero. A missing device
current leaves it indeterminate; missing loss totals and capacitor records,
which are derived quantities, leave it not assessed and are listed under
`derived_not_supplied`. A device power that the result does not supply, next
to a reported coil current, is computed as `V · conj(I)` for the setpoint,
limit and objective checks and listed under `derived_from_primal`; the
`device_power` check counts that coil as not assessed
(see [OPF solution exchange file](solution_file_reference.md#Checking-a-file)).

### Other fields of `:solution`

`report.results[:solution]` also holds `checks` (the records above),
`solver_claimed_feasible`, `verification_status` (the verdict's
`feasibility.status`), `missing_result_fields`, `coverage` and
`unassessed_dimensions`, together with the power balance
(`power_balance_err`, in W), `loss_fraction` (losses divided by total load)
and counts of active and violated limits. Its `feasible` flag additionally
requires complete assessed data and no failing checks; it is kept for
compatibility, and the verdict replaces it. Bus checks derive magnitude and
angle from `vr`/`vi`; an inconsistent supplied `vm` is an error.

### Transformer coil loading

`profile_solution(net, result).results[:transformer_loading]` exposes per-coil
loading alongside aggregates, in `render_solution` Markdown and in the
`execute_solution_verification` JSON response. Its Findings are the
`E.SOL.THERMAL_VIOLATION` and `I.SOL.THERMAL_ACTIVE` codes of `solution_check`,
with the same tolerances.

Each `coils` row identifies transformer/subtype, constrained `side`, positional
`coil`, bus and terminal pair, supplied `s_VA` and `cap_VA`, utilization `s/cap`,
headroom `cap-s`, comparison status and Finding codes. Derived ratios or sums
that overflow Float64 are null; an overflowing group sum is incomplete, preserving
JSON serialization without inventing a finite total. A null second terminal
denotes the ground reference. Caps are taken from result `s_max`, never inferred
by dividing the case's nameplate. Missing or invalid values remain null with
explicit field paths; a zero cap is retained, with null utilization and finite
headroom. `within_reported_cap` describes only the supplied comparison.

`groups` contains sums of apparent-power magnitudes and caps for each constrained
side/winding, with aggregate and worst-coil utilization. It does not sum opposite
sides, and `sum(|S_coil|)` is not `|sum(S_coil)|`. Aggregate sums require every
expected coil's finite S/cap; incomplete data never becomes zero loading.
Worst utilization is null when any coil has an undefined zero-cap ratio.
A 100 kVA three-coil bank can show 40% aggregate loading while one coil is at
120%; the per-coil row retains its negative headroom and violation Finding.

| Native subtype | Result slots represented | Native nameplate meaning (context only) |
|---|---|---|
| `single_phase` | `fr`, one index per from-side winding pair | Total nameplate shared over coils |
| `center_tap` | `fr/1`, HV coil; `to/1` and `to/3`, the two LV half windings | Whole nameplate on the HV coil, half on each half winding |
| `wye_delta` | `fr`, wye phase positions | Total shared over wye coils |
| `delta_wye` | `to`, wye phase positions | Total shared over wye coils |
| `single_phase_autotransformer` | `fr/1`, through-power winding | Whole regulator nameplate |
| `open_delta_regulator` | `fr/1`, `fr/2`, oriented regulating pairs | Whole per-regulator nameplate on each pair |
| `n_winding` | `w1`…`wN`, phase-leg indices | Each winding's own `s_max` shared over its legs |

Slot interpretation follows the native model's declared terminal maps and neutral
resolution; for `n_winding` the labels a/b/c/n are recognized, as in its native
reader.
Unsupported subtypes, malformed mappings and unrecognized supplied S/cap slots
are listed in `unassessed`, with no inferred physical allocation. This covers
apparent-power records, not a reinterpretation of conductor-current limits.

All rows are **supplied-result evidence**, not independent reconstruction or
authentication of solver stamping or case-to-result provenance. Candidate state
is explicit: `supplied_feasible_candidate` is a solver claim (including a feasible
time-limit candidate), `diagnostic_candidate` retains failed/infeasible candidate
values, and `no_candidate` cannot establish an operating point. The latter two
have unassessed comparisons even if finite diagnostic values are supplied.
Termination/primal status and result count are retained. These labels do not
override whole-network `verification_status` or certify physical feasibility.

The report neither changes ratings nor retries solves. It is separate from
`W.OPS.XFMR_OVERLOADED`, a pre-solve estimate from 90 % of downstream nominal
load. Per-coil pre-solve demand and headroom estimates are in
[Qualified nominal transformer coil headroom](@ref); `analyze` stores them under
`preflight.transformer_coil_headroom`, and they are never substituted for the
supplied-result coil loading above.

### Zero ratings and numerical tolerance

A phase with `s_max = 0` can return a tiny nonzero P/Q value after a numerical
solve. Generator and IBR apparent-power checks use a relative tolerance of
`1e-6` with an absolute floor of `1e-6 VA`; excess above that tolerance remains
an ERROR. The Finding records `tolerance_VA` and `excess_VA`. This is a stated
verification tolerance, not an increase in the equipment rating.

Switch current limits are checked on `cm`, line limits on `cm_fr` and `cm_to`; a
missing switch `cm` is reported as unassessed.

### Exact and modeled Volt-watt compliance

`profile_solution` reports `controller_compliance` separately for each assessed
IBR phase. `exact_profile_compliance` uses the network's declared piecewise-linear
cap and retains `E.SOL.IBR_VIOLATION` for excess output. It is not relaxed to
accommodate smoothing. `modeled_cap_feasibility` reconstructs the supplied
`modeled_volt_watt` curve in SI using its live hinge coefficients, fixed smoothing
width, and softplus/Swish encoding. Native solves export those coefficients.

The report includes both caps and excesses, the signed approximation error,
and `epsilon_V`. Missing or unsupported curve evidence is indeterminate. A
modeled-cap pass concerns that declared curve only; it does not authenticate
solver stamping or establish complete network feasibility.

### Reactive power priority at the solution

For each IBR coil under a Volt-var law, `profile_solution` reports
`reactive_priority`. At the solved monitored voltage and reactive power it
computes the active power a device under reactive power priority would deliver
on its own: the smallest of the available power (`p_max`), the Volt-watt cap,
and the room the apparent-power and current limits leave beside the reactive
power. The current limit is read at the solved coil voltage. A device lowers
its active power whatever the dispatch floor, so `p_min` does not bound this
value. See [Droop curves on the voltage window](droop_window.md) for the rule.

| Field | Meaning |
|:--|:--|
| `monitored_voltage_V`, `q_var`, `p_W` | the solved inputs |
| `p_autonomous_W` | the autonomous active power with the exact Volt-watt cap |
| `p_autonomous_modeled_W` | the same with the cap the model was given (`modeled_volt_watt`) |
| `binding` | the row that sets it: `p_box`, `volt_watt`, `s_max`, `i_max` or `min_pf` |
| `p_given_up_W` | active power the limits took to make room for the reactive power |
| `dispatch_gap_W` | `p_autonomous_modeled_W − p_W`: positive when the dispatch produces less than its model allows, negative when the result produces more than a device could |
| `smoothing_gap_W` | `p_autonomous_W − p_autonomous_modeled_W`: what the encoding of the Volt-watt corner moved |
| `status` | `assessed`; `relaxation` when the coil's laws were relaxed (`droop_encoding = :convex_hull`, see `droop_relaxation`), and then no dispatch Finding is raised; or `no_feasible_active_power` with `shortfall` and `shortfall_unit` when no active power fits beside the reactive power |

It raises `I.SOL.VOLT_VAR_ACTIVE_CURTAILMENT` when the limits took active power,
`I.SOL.IBR_BELOW_AUTONOMOUS` when the OPF dispatched less than the modeled law
allows (it writes `P ≤ min(…)`, a dispatch relaxation of the autonomous law),
and `W.SOL.VOLT_VAR_PRIORITY_NOT_APPLIED` when the result produces more than a
device could, as a power flow can, since it omits the rating.

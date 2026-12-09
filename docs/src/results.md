# OPF result dictionary

`solve_opf` returns a plain `Dict{String,Any}` in SI units (V, A, W, var).
The structure mirrors the input network dict: top-level keys match the network's
component types, and within each component the result is keyed by the component
id, then by terminal name (or winding label for transformers).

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

To turn the [`SolutionReport`](@ref) from [`profile_solution`](@ref) into a
Markdown file, pass a path to [`render_solution`](@ref):
`render_solution(report, "report.md")`.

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
| `modeled_volt_watt` | Dict | The Volt-watt cap each IBR coil was actually given (curve, base, smoothing mode, or `complementarity` with no smoothing width), for auditing the controller model |
| `droop_relaxation` | Dict | Only with `droop_encoding=:convex_hull`: per IBR coil and law, the monitored voltage, its window, the operating point, the exact law's value there, and the deviation (`deviation_var` for volt-var, `excess_W` over the volt-watt cap); a DC droop converter's entry is under `"dc"`, with `port_voltage_V`, `law_p_W` and `deviation_W` [SI] |
| `droop_law_residual` | Dict | Only with `droop_encoding=:complementarity`: the same rows as `droop_relaxation`, recomputed from the returned point and the curve as declared, so each deviation is the exact law's residual at the solution (`NaN` without a primal point) [SI] |
| `complementarity` | Dict | Only with `droop_encoding=:complementarity` (empty otherwise): `n_pairs`, the pairs biactive at the returned point (`n_biactive`, `biactive_pairs`, `biactive_tolerance`), and `solver_certificate`, the solver's own certificate when it reports one (POUNCE: `certificate` one of `"S"`, `"W"`, `"none"`, `"not_searched"`, `"absent"`; `accepted_by`, `n_solves`, `total_iterations`, `max_abs_product`), else `nothing`. A biactive pair makes duals and marginal prices inapplicable |
| `opt_profile` | Dict | Optimization fingerprint of the solve: raw solver status, active sets, and dimensionless multiplier elasticities that do not depend on the scaling mode |
| `marginal_prices` | Dict | Only with `solve_opf(...; marginal_prices=true)` or `marginal_prices=:decomposed`, which also splits each price into parts: KCL duals per bus terminal, the marginal price of power per device coil, settlement totals, self-checks and `PRICE` findings, in physical units. See [Marginal prices](marginal_prices.md) |
| `duals` | Dict | Only with `solve_opf(...; duals=true)`: every supported constraint dual as the sensitivity of the optimal objective to the row's right-hand side in SI units, grouped by constraint family with units, the same in every scaling mode. See [`opf_physical_duals`](@ref) |
| `initialisation` | Dict | Per-bus, per-terminal Ipopt start values (see below) |
| `losses` | Dict | Network-total active/reactive losses; per-element losses live under each `line`/`transformer`/`dc_branch` (see below) |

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
limit is enforced on (see [Lines](opf.md#Lines)).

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
current-magnitude circle `crg² + cig² ≤ i_max²` (see [Generators](opf.md#generators-section)).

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
power injected into the network. See [IBRs](@ref IBRs) for the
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
`s_max` and reports `E.SOL.THERMAL_VIOLATION` / `W.SOL.THERMAL_ACTIVE`.

For ideal transformers the apparent power `S = V·I*` is conserved across
windings (up to the ideal turns ratio). Series winding impedances
(`r_series_from`, `x_series_from`, etc.) cause a small difference.

Alongside the `"fr"`/`"to"` winding keys, the transformer dict carries a
`"ground"` entry (net current into earth: `cg_r`, `cg_i`, `cgm` [A]) and a
`"loss"` entry (see [`losses`](@ref results-losses)).

When the transformer's tap is a **free decision variable** (see
[continuous tap optimization](@ref Continuous-tap-optimisation)), the solved tap
is also reported:

| Field | Unit | Description |
|---|---|---|
| `tap` | — | Optimized dimensionless tap multiplier (`single_phase`, `center_tap`, `delta_wye`, `wye_delta`) |
| `tap_ratio` | — | Optimized regulation ratio — scalar (`single_phase_autotransformer`) or `[a₁, a₂]` (`open_delta_regulator`; an entry is `missing` for a regulator whose tap was fixed while the other was free) |
| `tap_binding` | — | `true` when the optimized tap sits at a `tap_min`/`tap_max` bound (regulation range exhausted); per-regulator vector for `open_delta_regulator` |

These keys are present **only** when the tap was free (`tap_min < tap_max`); a
fixed-tap transformer reports neither.

## [`losses` — active/reactive losses](@id results-losses)

Losses are computed exactly from the **terminal-power identity**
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
| `p_loss` | W | Active power dissipated by this element (≥ 0; a negative value is non-physical and is flagged by `W.SOL.NEG_LOSS`) |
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
[Voltage source as current slack](opf.md#source-slack)). Results are keyed by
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

## Per-unit scaling

`solve_opf` builds the model in per-unit by default (`per_unit=true`) and converts
the result back to SI before returning it. The caller always receives SI units,
whatever the internal representation.

## `opt_profile` — optimization-profile screens

`has_active_inequalities` reports whether any assessed inequality binds;
`has_weakly_active_inequalities` reports small multipliers at binding
inequalities, measured by the dimensionless multiplier elasticity: the dual
times the row's magnitude at the solution, divided by the objective's
magnitude. `tol_active` is its threshold, and the profile's
`min_active_elasticity`, `median_active_elasticity` and
`max_active_elasticity` summarize it over the binding rows. Unlike a raw dual,
the elasticity is the same in SI and in every per-unit scaling mode. The keys `is_opf` and `degenerate` are aliases for those two
screens, not task classifications or proofs of non-uniqueness. Unavailable
evidence is `nothing`. `degrees_of_freedom` is the count
`n_variables - n_eq_constraints`; `dimension_method` labels it as a count, not an
equality-Jacobian rank.

`strict_complementarity` is a numerical screen on that measure and on the
primal activity threshold. Missing active duals or unassessed inequalities leave it unknown.
It does not establish local uniqueness, second-order sufficiency, or global
optimality. The profile records its thresholds and coverage counts.

## [Verification report fields (`profile_solution`)](@id results-verification)

The fields above are what the solver returned. [`profile_solution`](@ref) checks
such a result independently and returns a [`SolutionReport`](@ref); this section
describes what it reports.

`profile_solution` reports `solver_claimed_feasible`, `verification_status`
(`checks_passed`, `failed`, or `indeterminate`), missing paths, and unassessed
dimensions. Its `feasible` flag additionally requires complete assessed data and
no failing checks. None of these flags certifies all network physics or
optimality. Bus checks derive magnitude and angle from `vr`/`vi`; an inconsistent
supplied `vm` is an error. The bound and phasor consistency tolerance is 0.2 %,
with documented absolute floors.

### Transformer coil loading

`profile_solution(net, result).results[:transformer_loading]` exposes per-coil
loading alongside aggregates, in `render_solution` Markdown and in the
`execute_solution_verification` JSON response. Its Findings are the
`E.SOL.THERMAL_VIOLATION` and `W.SOL.THERMAL_ACTIVE` codes of `solution_check`,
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
| `center_tap` | `fr/1`, HV coil | Whole nameplate on the HV coil |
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

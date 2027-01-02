# [Operability report reference](@id operability-reference)

This page lists the fields of the block [`check_operability`](@ref) returns.
What each stage computes, and why, is on
[Operability of a solved point](@ref operability-explained); the steps are in
[Check the operability of a solution](@ref howto-operability).

The block is `verdict["operability"]` in a [`profile_solution`](@ref) report
when `solution.operability.enabled` is `true`, when the result carries an
`operability` block (as `solve_opf(...; operability=true)` writes), or when
the execution interface is called with `operability=true`. The verdict holds
one check record of category `operability` and lists it in the coverage;
neither enters `feasibility.status` or `status`. The record's outcome is
`failed` when the Jacobian is singular, or when the certificate's outcome is
`excludes_candidate`.

Every stage has the same shape: a `status` (`assessed` or `not_assessed`) and
a `reason` when it was not assessed. A stage that is switched off, or that the
point's status does not allow, is `null`.

## [Summary](@id operability-reference-summary)

Start here. `summary` gathers the answers of every stage:

| Field | Meaning |
|---|---|
| `headline` | One paragraph: the tier and closure, the first limit as the load and as IBR export grow, the weakest IBR connection, and the exhausted regulation |
| `status`, `tier`, `closure` | As in the block |
| `first_limits` | One entry per direction and sense from `limit_margins`: `direction`, `sense`, `limit_kind`, `location`, `delta`, `scale`, `beyond_horizon`, `at_limit`, `violated` |
| `certified_injection_scale` | `certificate.load_scale_lower_bound`: a scale of every voltage-dependent injection, generation included, not of the load alone |
| `weakest_ibr`, `n_weak_ibrs`, `n_weak_sections` | The IBR with the lowest short-circuit ratio (`scr`: the multi-infeed ratio where assessed; `scr_single`: the single-unit ratio), the number below `scr_min`, and the number of feeder sections they are on |
| `regulation` | Free taps and taps at a bound; coils that cannot inject or absorb more reactive power; saturated Volt-var laws |
| `n_droop_laws_closed`, `n_droop_laws_frozen` | Droop laws on their modeled curves, and those held at their solved setpoints |

## Status, tier and closure

| `status` | `tier` | Meaning |
|---|---|---|
| `evaluated` | `local_regularity` | The Jacobian is nonsingular (`I.SOL.OPERABILITY_LOCAL_REGULARITY`); `near_singular` says whether its smallest singular value is below `near_singular_ratio` of the linear part's (`W.SOL.JACOBIAN_NEAR_SINGULAR`) |
| `evaluated` | `local_uniqueness` | Kantorovich's conditions hold (`I.SOL.OPERABILITY_LOCAL_UNIQUENESS`) |
| `evaluated` | `no_load_connected` | The fixed-point certificate holds on a region that contains the solved point (`I.SOL.OPERABILITY_NO_LOAD_CONNECTED`) |
| `evaluated` | `none` | The Jacobian is singular in Float64 (`W.SOL.JACOBIAN_SINGULAR`) |
| `indeterminate` | `none` | A voltage is missing, the reported voltages do not solve the equations within the nodal-balance tolerance, the singular-value iteration did not converge (`iteration_not_converged`), or the Jacobian and its linear part alone both have a smallest singular value at most `singular_rtol` of the largest (`below_resolution`); `reason` says which (`W.SOL.OPERABILITY_INDETERMINATE`) |
| `not_applicable` | `none` | The case or result is outside the scope of the equations; `reasons` lists why (`I.SOL.OPERABILITY_NOT_APPLICABLE`) |

`closure` is `droop` when Volt-var laws and binding Volt-watt caps act on the
law the OPF modeled (`controllers = "droop"`, the default), otherwise
`frozen_dispatch`. `regular` is the regularity verdict, `critical_buses` the
buses that carry the singular vector of the smallest singular value, each with
its `share`. `thresholds` echoes the numeric settings used,
`knowledge_ids` the book's claims, and `does_not_establish` what no tier
shows. `findings` lists the Findings of the check.

## Equations, residual and Jacobian

| Block | Fields |
|---|---|
| `equilibrium` | Size of the equations; `isolated_nodes` (free nodes nothing connects to, left out); `provenance`: the closure, the devices and taps pinned, `droop_laws` (laws closed, or `not_binding` for a Volt-watt cap held at its setpoint) and `droop_laws_frozen` (laws held, each with a `reason`: `monitors_other_voltage`, `no_modeled_law`, `relaxed_encoding`, `volt_watt_at_kink`, `rating_binding`, `power_factor_ties_q`, `coil_not_found`; `I.SOL.OPERABILITY_CONTROLLERS_FROZEN`) |
| `residual` | `passed`, `n_rows`, `n_failed`, `worst_node`, `worst_residual_A`, `worst_tolerance_ratio`, and the `tolerance` definition |
| `jacobian` | `size`, `nnz`, `sigma_min` and `sigma_max` in per unit (`s_base_VA` and the classic voltage bases), `sigma_min_relative`, `sigma_min_linear_part`, `sigma_min_ratio` (0 at a singular point; can exceed 1), `iterations`, `converged` |

The singular values change with the per-unit coordinates; `sigma_min_ratio`
does not in a case with one voltage base. The ratio measures how close the
Jacobian is to a singular matrix, not a distance in voltage or loading.

## Certificate

`certificate` holds the fixed-point test (see
[Connected to no load](@ref operability-explained)), or `null` when
`solution.operability.certificate` is `false`.

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason`: `no_voltage_dependent_injection`, `coil_budget_exceeded` (more coils than `certificate_max_coils`; the solves, one per coil in blocks, run in parallel over Julia's threads), `no_load_equations_singular` or `zero_no_load_coil_voltage` |
| `outcome` | `contains_candidate` (the solved point lies in a region that holds exactly one solution); `excludes_candidate`, when every region where the conditions hold leaves the solved point out by more than `certificate_exclusion_margin`, so it is another solution (`W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION`); `inconclusive` otherwise (`I.SOL.OPERABILITY_CERTIFICATE_INCONCLUSIVE`) |
| `region` | The region that decides the outcome: `no_load_uniform` (within a fraction of the no-load coil voltages), or a shifted region `no_load`, `midpoint` or `candidate` (contains only) |
| `radius`, `candidate_radius` | For `contains_candidate` in `no_load_uniform`, the smallest valid radius whose region contains the solved point; in a shifted region, its largest valid radius; for `excludes_candidate`, the largest valid radius. `candidate_radius` is the solved point's in `no_load_uniform` |
| `valid_radius_min`, `valid_radius_max`, `distance_lower_bound` | The smallest and largest radii on which the conditions hold; for `excludes_candidate`, a lower bound on the weighted distance between the solved point and the certified solution |
| `load_scale_lower_bound`, `radius_at_bound`, `region_at_bound` | The largest uniform scale of every voltage-dependent injection (loads, the frozen dispatch and the closed droop laws) for which the conditions hold on one region, over every region tried; that region's radius and name |
| `regions` | One entry per region: `name`, `center`, `shape`, `contains_candidate`, `load_scale_lower_bound`, `radius_at_bound`, `candidate_radius`, `valid_radius_min`, `valid_radius_max`. A shifted region's radii are in units of its shape |
| `n_coils`, `norm`, `arithmetic` | Coils in the test, the norm of the `no_load_uniform` region, and `Float64` |

An `inconclusive` certificate says nothing about whether the network has an
operating point (PSK-000021).

## Kantorovich test

`kantorovich` holds the Newton–Kantorovich test (see
[Local uniqueness](@ref operability-explained)), or `null` when
`solution.operability.kantorovich` is `false` or the point is singular.

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason`: `size_budget_exceeded` (more real coordinates than `kantorovich_max_size`), `factorization_not_finite`, or `sigma_min_not_certified` (no Cholesky factorization of ``J^\top J - s^2 I`` down to ``s = \sigma_{\min}``-estimate/128) |
| `outcome` | `unique`, or `inconclusive` when no ball of the grid satisfies the conditions |
| `eta`, `beta`, `h`, `ball_radius` | The Newton correction, the bound ``1/s`` on the 2-norm of the inverse Jacobian, ``h = \beta\gamma\eta`` and the ball radius, for the ball that gives the largest uniqueness radius |
| `sigma_min_lower_bound` | The ``s`` in per unit for which the factorization of ``J^\top J - s^2 I`` succeeded, so ``s \le \sigma_{\min}(J)`` up to Float64 rounding, which is not bounded |
| `existence_radius`, `uniqueness_radius` | In per unit of the voltage bases, in the 2-norm of the real and imaginary parts of the free node voltages (`norm`) |

## Tangent and limit margins

`tangent` reports, at a regular point, the largest per-unit voltage change per
unit of load scale (`max_sensitivity_pu`), at `node` of `bus`. Its direction
is the `load` direction of the limit margins.

`limit_margins` holds the first limits reached along two stress directions
(see [Limit margins](@ref operability-margins)), or `null` when
`solution.operability.limit_margins` is `false` or the point is singular.
The limits are those the profiler checks: `v_min`/`v_max` (phase to earth),
`vpn_min`/`vpn_max` and `vpp_min`/`vpp_max` on buses; `i_max` per
conductor at both ends of a line; transformer `i_max_from`/`i_max_to` per
terminal (`wye_delta`, `delta_wye`, `center_tap`) or winding pair
(`single_phase`), as winding currents (a neutral grounding impedance
`r/x_neutral` is an earth branch outside them); and, for each generator and
IBR, `s_max` per coil and `i_max` as the OPF limits it: the tightest entry for
a device with one coil, `i_max[k]` for coil ``k`` otherwise, and a trailing
entry `i_max[n + 1]` for the neutral return of a wye device with ``n \ge 2``
coils. Sequence-voltage, switch, line `s_max` and transformer nameplate
(`s_rating`) limits are not included, nor the currents of autotransformers,
open-delta regulators and n-winding units, which the OPF reports per winding.
For Yd and Dy units the monitored current leaves out the no-load branch, as the
current the OPF limits does.

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason` `no_limits` |
| `n_limits`, `n_lines_unassessed` | Monitored quantities, and rated lines whose admittance or terminals could not be read |
| `n_transformers_unassessed`, `n_coils_unassessed` | Rated transformers left out (a subtype whose reported currents are not terminal currents, or an unreadable primitive), and generator or IBR coils whose `i_max` has no entry for them |
| `horizon` | `limit_margin_horizon` |
| `directions` | `load` (every load scaled, its constant-impedance share included) and `ibr_active_power` (the active power of every IBR at its setpoint; an IBR curtailed by a closed Volt-watt cap does not scale) |
| `directions[].scaled_active_power_W`, `n_coils`, `reason` | The active power scaled, the coils scaled, and `nothing_to_scale` or `tangent_not_finite` |
| `directions[].increase`, `.decrease` | The first limit reached as the scaled quantity grows or shrinks, or `null`. `delta`: the change as a fraction of the solved value; `scale`: ``1 \pm`` `delta`; `beyond_horizon`: `delta` exceeds `horizon`, where the estimate only says the limit is far; `limit_kind` (for example `v_min`, `vpn_max`, `i_max`, `s_max`); the bus and terminal or pair, the line, conductor and end, the transformer, side, winding and terminal, or the generator or IBR, coil (or `neutral`) and terminal; the solved `value`, the `limit`, the `sensitivity` ``dm/d\lambda``; `at_limit` (the value meets the limit within the profiler's `bound_violation_rtol`, as a binding OPF bound does; `delta` is 0) and `violated` (past the limit beyond that tolerance; `delta` is 0). A shrinkage above 1 would reverse the quantity and is not reported |

The values are first-order estimates, not certified margins
(`I.SOL.OPERABILITY_LIMIT_MARGIN`).

## Grid strength

`grid_strength` holds each IBR's view of the passive network (see
[Grid strength](@ref operability-margins)), or `null` when
`solution.operability.grid_strength` is `false`.

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason`: `no_ibr`, `ibr_budget_exceeded` (more IBRs than `grid_strength_max_ibrs`) or `network_singular_without_loads` |
| `ibrs[].z_thevenin_ohm`, `x_over_r` | The Thevenin impedance (`re`, `im` in ohms) and its X/R ratio |
| `ibrs[].s_short_circuit_VA` | ``\sum_k V_k^2 / \lvert Z \rvert`` over the unit's coils, ``V_k`` the nominal coil voltage where the case gives one, else the solved one |
| `ibrs[].s_rated_VA`, `scr` | The sum of `s_max` over the coils, and the single-unit short-circuit ratio |
| `ibrs[].scr_interaction` | The multi-infeed short-circuit ratio ``S_{sc,i} / (S_i + n_i \sum_{j \ne i} \mathrm{MIIF}_{ij} S_j / n_j)`` with ``n`` the number of coils, never above `scr`; `W.SOL.OPERABILITY_WEAK_GRID` reads it, where assessed, against `scr_min` |
| `ibrs[].section`, `section_transformers` | The unit's feeder section, named by its first bus in sorted order (the buses joined by lines and closed switches, so transformers separate sections), and the transformers with a terminal on it. `W.SOL.OPERABILITY_WEAK_GRID` is raised once per section with weak units |
| `ibrs[].neighbor_rating_weighted_VA`, `strongest_neighbor` | ``n_i \sum_{j \ne i} \mathrm{MIIF}_{ij} S_j / n_j`` over the rated IBRs, and the neighbor with the largest interaction factor (`ibr`, `miif`) |
| `interaction` | `null` when the stage is not assessed; otherwise `status` (`assessed`, or `not_assessed` with `reason` `no_ibr`, no IBR with a usable Thevenin impedance, or `ibr_budget_exceeded`, more IBRs than `grid_strength_interaction_max_ibrs`), `method`, `n_unrated_ibrs` (IBRs without `s_max` on every coil, which do not count as neighbors) and `n_ibrs_left_out` (IBRs without a usable Thevenin impedance, neither assessed nor neighbors) |

## Regulation reserve

`regulation_reserve` says which voltage-regulating devices can still act (see
[Regulation reserve](@ref operability-margins)), or `null` when
`solution.operability.regulation_reserve` is `false` or the status is
`not_applicable`. It reads only the case and the result, so it is reported
when the status is `indeterminate` too. A bound binds within `reserve_rtol`
of the tap range, or of the coil's largest rating or bound.

| Field | Meaning |
|---|---|
| `status` | `assessed`, or `not_assessed` with `reason` `no_regulating_device` |
| `taps` | One row per free tap (`tap_min < tap_max`, or `tap_ratio_min < tap_ratio_max`; one row per regulator arm): `transformer`, `subtype`, `arm`, `key`, the solved `value`, `min`, `max`, `position` (0 at the lower bound, 1 at the upper) and `at_limit` (the bound's key, or `null`). Which way a tap moves the voltage depends on its winding and is not inferred |
| `coils` | One row per generator or IBR coil: `component`, `id`, `coil`, `terminal`, `p_W`, `q_var`; `q_inject_reserve_var` and `q_absorb_reserve_var` (within `q_min`/`q_max` and the rating circle beside the solved P); `p_shed_reserve_W` (down to `p_min`); `p_add_reserve_W` (up to `p_max`, or the Volt-watt cap `volt_watt_cap_W` where lower); `binding` (any of `q_max`, `q_min`, `s_max`, `p_max`, `volt_watt`, `p_min`); `q_inject_exhausted`, `q_absorb_exhausted`; under a Volt-var profile, `volt_var_voltage_V` and `volt_var_region` (`responsive`, `deadband`, `saturated_low_voltage`, `saturated_high_voltage`) |
| `summary` | Counts of free taps and taps at a bound, of coils and coils whose injection or absorption is exhausted, the summed reserves, and the coils per Volt-var region |

`I.SOL.OPERABILITY_REGULATION_RESERVE` lists the taps at a bound, the coils at
a reactive-power or rating limit, and the saturated Volt-var laws.

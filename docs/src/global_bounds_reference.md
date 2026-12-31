# [Global lower bounds reference](@id global-bounds-reference)

!!! warning "Experimental, not exported"
    These functions are not part of the public API, and their contract may
    change. [Global lower bounds](@ref global-bounds) says how to request a
    bound and what to do with the result; this page is for lookup.

This page lists what the two methods compute, the fields of the result, how
the estimate handles large models, the measured cost, and the API. The terms
are defined in [Global lower bounds](@ref global-bounds), and the derivations
are in the tech note
[Global lower bounds from local-solver multipliers](global_bound_method.md).

## [Estimate and verified bound](@id global-bounds-methods)

|  | `method = :estimate` (default) | `method = :verified` |
|---|---|---|
| box propagation | Float64, widened by an allowance | rational, each side rounded outward |
| Lagrangian | Float64 with rounding and underflow allowances ([ref. 43](references.md#refs)) | exact rationals |
| affine elimination | a sparse QR proposes the basis; LU solve; error bound on the elimination from an approximate inverse (dense), or from comparison matrices and a norm estimate (sparse). Above `dense_limit` equalities a penalty route without a basis is tried first ([Large models](@ref global-bounds-large)) | exact row reduction: no error term; inconsistent rows prove infeasibility, with the combination of rows exported as exact rationals (replayable) |
| curvature | eigenvalue penalty; the eigensolver allowance is heuristic | diagonal shift ``S`` proposed on an exactly power-of-two-scaled copy (or, if that copy cannot be formed, an exact Gershgorin shift), proved by an exact LDLᵀ of ``M + S`` (``S`` diagonal) with positive pivots; the bound uses componentwise radii, ``-\tfrac12 g^\top (M+S)^{-1} g - \tfrac12 \sum_i S_i \rho_i^2``. On each block it also tries an exact LDLᵀ of ``M_b`` with zero pivots: when that proves ``M_b \succeq 0`` with ``g_b`` in its range, the unconstrained minimum ``-\tfrac12 g_b^\top M_b^{+} g_b`` is a bound too, and the larger is kept (neither dominates: the shift uses the box), so a singular convex block need not pay a radius |
| result | estimate of a lower bound | lower bound on the optimum of the stored model, rounded down once |
| scale | 9,374 variables in about a second (largest reduced ENWL feeder); 171,846 variables in under four minutes where the penalty route applies ([Performance](@ref global-bounds-performance)) | small models (`max_variables = 200` by default) |

The estimate's derivation is valid in exact arithmetic; its Float64 evaluation
is not an outward-rounded enclosure, which is why it is labeled an estimate.
The verified path is the reference it is checked against: on the engine test
cases, whose reduced Hessian is positive semidefinite, the two agree within
the gap tolerance. Under negative curvature they differ, in either direction
([tech note, Section 6](@ref global-bound-method)).

## [Result fields](@id global-bounds-result)

| Field | Meaning |
|---|---|
| `lower_bound` | No feasible point is cheaper (`:verified`), or an estimate of that value (`:estimate`). It is the larger of the Lagrangian bound and a lower bound on the objective over the box alone ([tech note, Section 4](@ref global-bound-method)), or that box bound alone when the Lagrangian bound refuses. The box bound minimizes each variable's own terms exactly but bounds each cross term separately, so it can lie below the objective's true minimum over the box: for ``(x-y)^2`` on ``[-1, 1]^2`` it is −2, not 0. |
| `candidate_gap` | The candidate's objective (evaluated exactly, rounded up) minus the lower bound, rounded up. The candidate is not verified feasible, so this is not a verified optimality gap. A negative gap against a verified bound proves the candidate infeasible. |
| `candidate_gap_relative` | `candidate_gap` divided by the larger of the magnitudes of the candidate's objective and of `lower_bound`; its magnitude is at most 2, reached when the two have opposite signs and equal size. `nothing` (JSON `null`) where both magnitudes are at most `gap_atol`: the objective cannot be told from zero, and has no relative gap. |
| `diagnostics["gap_box_fraction"]` | `candidate_gap` divided by the distance from the candidate's objective down to `terms["objective_box_bound"]`: the part of the range known beforehand that the bound leaves open. It depends neither on a constant in the objective nor on its scale, but it falls when the box is wider, so no decision uses it. Absent where the box does not bound the objective or that distance is at most `gap_atol`. |
| `min_reduced_eigenvalue` | Smallest eigenvalue of the matrix whose curvature the bound pays for, in objective units per squared model coordinate. Its size depends on the units, so read the Finding `I.GLOBAL.NEGATIVE_CURVATURE` to learn whether it explains a loose bound. |
| `diagnostics["min_reduced_eigenvalue_matrix"]` | Which matrix that is. `"reduced_hessian"`: the Lagrangian Hessian on the affine feasible directions (basis elimination and `:verified`). `"kept_block"`: the block of the penalized Hessian that the penalty route keeps; it covers only the kept coordinates and depends on the penalty weight, so it is not comparable with the first. `"none"`: no coordinate is left in the matrix, and the value is 0 by convention. The basis elimination leaves inert coordinates out of its matrix; the other two count each as an eigenvalue 0. |
| `terms` | The Lagrangian at the anchor, the curvature and gradient penalty, and the elimination and rounding margins, in objective units. `complementarity` is ``f(x) - L(x)`` at the solver's candidate: the multipliers times the row residuals there. `anchor_projection` is what moving the anchor from the candidate onto the affine equalities changed; it reflects the candidate's equality residuals, not the multipliers. `lagrangian_bound` and `objective_box_bound` (absent when the box leaves the objective unbounded) are the two candidates for `lower_bound`; the other terms describe the Lagrangian bound. |
| `diagnostics["bound_source"]` | `"lagrangian"` or `"objective_box"`: which of the two gave `lower_bound`. The box can win where the multipliers of a genuine local optimum bound the objective less well than its own limits. |
| `diagnostics["box_coverage"]` | How many variables are boxed (`boxed`), how many by explicit bounds (`explicitly_boxed`), and per rule the quadratic rows that implied a box (`quadratic_box_rows`): caps proved to be sums of squares (`proved`), rows that imply none (`not_psd`), device coil currents (`coil_proved`) and magnitude definitions (`magnitude_proved`). Caps with a linear part are counted under `linear_terms_proved`, `linear_terms_empty_row` and `linear_terms_unboxed` (the final box does not bound the linear part). |
| `diagnostics["unboxed_nonbasic"]` | The free coordinates without a finite bound whose curvature block could not be accepted without one: they stop the Lagrangian bound. |
| `diagnostics["lagrangian_refusal"]` | Why the Lagrangian bound refused, when the status is nevertheless `:bounded` because the objective's box bound is finite (`bound_source = "objective_box"`). |
| `diagnostics["small_pivot_columns"]` | Basic columns of the affine elimination that entered on a pivot below `threshold` (relative to the largest coefficient of the row): `count`, and per column the variable name and the pivot. Such a column is independent of the others only through very small coefficients, so the basic block is close to singular: the Lagrangian bound then loses accuracy, or the basis is refused (`W.GLOBAL.BASIS_UNVERIFIED`, whose detail repeats this list). Listed only where no other column could take the row without losing rank. |
| `diagnostics["elimination"]` | Which route gave the result: `"full_space"` (the penalty route of [Large models](@ref global-bounds-large)), or `"dense"` / `"sparse"` (basis elimination). With `"full_space"`, the term `affine_elimination` is the loss of the factored block and `anchor_projection` is zero (the anchor is the candidate itself); `rank`, `nullity` and the basis diagnostics are absent. |
| `diagnostics["full_space"]` | Present when the penalty route was tried; its keys are listed under [Large models](@ref global-bounds-large). |
| `diagnostics["error_test"]` | Sparse elimination only: which bound on the elimination error was used, `"comparison"`, `"norm_estimate"` or `"comparison_and_norm_estimate"` (see [Estimate and verified bound](@ref global-bounds-methods) and [Accuracy of the basis elimination](@ref global-bounds-accuracy)). `diagnostics["inverse_residual"]` is the comparison-matrix test value (it passes below 1), `diagnostics["solve_error_ratio"]` the largest relative change of a solve in one refinement step, and `diagnostics["elimination_error_estimate"]` the norm estimate before its factor. |
| `diagnostics["basis_pivot_tolerance"]` | Present when the first basis had such a column and the columns were selected again with this pivot tolerance, which gave a basis of the same rank without it. |
| `diagnostics["partition_factorizations"]` | Basis elimination: each sparse QR that proposed the basis, in order, with its `ordering` (`"default"`, fill-reducing; `"grouped"`, the retry that puts the unboxed columns first), its rank `tolerance` (`nothing` for SPQR's own), the `rank` and the `seconds` it took. `diagnostics["row_selection_seconds"]` is the time of the QR that selects independent rows, when it runs. |
| `diagnostics["unboxed_nonbasic_accepted"]` | Free coordinates without a finite bound whose block needs no radius: proved positive semidefinite with the reduced gradient in its range (`:verified`), or positive definite after its allowance and outside the retained affine rows (`:estimate`); see the [tech note, Section 5](@ref global-bound-method). `diagnostics["radius"]` covers the boxed coordinates only. |
| `diagnostics["inert_coordinates"]` | `:estimate` only: the number of coordinates in no affine equality the route keeps and no term of the Lagrangian. They contribute nothing, so they need no box. A term whose multiplier is small but not zero counts, so a variable is inert only where the solver returned exactly zero for all of its rows and bounds. |
| `diagnostics["boxed_block_treatment"]` | `:verified` only: per fully boxed block of the reduced Hessian, in block order, which bound was kept, `"diagonal_shift"` (the proved shift) or `"semidefinite_minimum"` (the zero-pivot proof, strictly larger); `diagnostics["semidefinite_boxed_blocks"]` counts the latter. A tie keeps the shift. |
| `diagnostics["negative_curvature_direction"]` | The variables that dominate the most negative direction. |
| `diagnostics["curvature_allowance"]` | How much the method's own allowance in the curvature step lowers the Lagrangian bound, in objective units: rounding of the curvature blocks for `:estimate`, and the cost of the proof's margin for `:verified`. Present when the gap to that bound is open and the whole curvature charge exceeds the threshold set by `gap_atol` and `gap_rtol`. |
| `diagnostics["negative_curvature_sources"]` | `:estimate` only: the curvature of the Lagrangian along that direction, split into the objective's share and one share per row name (the row's name up to its index, such as `load_power_real`). The shares add up to `min_reduced_eigenvalue`; the negative ones name the constraints whose multipliers prevent a certificate. |

`terms` separates the three causes of a loose bound, complementarity,
negative curvature and a large radius (the gap decomposition is in the
[tech note, Section 4](@ref global-bound-method); the remedies are in
[What to do with the result](@ref global-bounds-actions)). A typical
unbounded coordinate: two generators on one bus without reactive-power
limits, or a generator without a reactive limit in parallel with the voltage
source, can exchange unlimited reactive current at no cost. An unboxed
coordinate alone does not make the result `:indeterminate`: for ``\min x^2``
over a free ``x`` both methods give 0.

## [Large models](@id global-bounds-large)

The basis elimination needs a sparse QR of the circuit equations and a dense
block with one row per basic variable and one column per free coordinate. On
models with more than `dense_limit` (4000) affine equalities the estimate
therefore tries a second route first, which needs neither: the penalty
route (the full-space stage of the keyword `full_space`). It adds to the
Lagrangian a penalty ``\tfrac{\sigma}{2}\|\hat A x - \hat b\|^2`` on the
(row-scaled) circuit equations, which is zero at every feasible point, so
the penalized Lagrangian is still a floor under the objective there. Its
Hessian is factorized by a sparse Cholesky on all coordinates except a
**kept set**: boxed coordinates to which neither the Lagrangian nor the
penalty gives curvature once the others are fixed. The kept coordinates get
the eigenvalue penalty over their box, as the free coordinates of the basis
elimination do. The [tech note, Section 6](@ref global-bound-method) derives
the route and works the example.

Forming the block on the kept coordinates costs one solve for each of them.
Where that is large (many kept coordinates on a large model) the route first
tries a **diagonal shift**: a term that is at most zero inside the box gives
the kept coordinates just enough curvature for one sparse Cholesky to cover
every coordinate. The shift lowers the bound, so its result is returned only
when it is within `gap_atol` plus the smaller of `gap_rtol` and 10⁻⁴;
otherwise the kept block is formed. Pass a smaller `gap_rtol` to rule the
looser bound out.

When the gap is still open, usually because the Lagrangian has negative
curvature, the route **optimizes the shifts**: every boxed coordinate may get
one, and an iterative method chooses them, together with new multipliers for
the circuit equations, so that the bound is as large as it can make it. Any
such choice gives a valid bound; the iteration affects only how tight it is.
`shift_factorizations` (default 200) limits the work and 0 switches it off.
The multipliers of the other constraints stay as given, and the best bound of
this kind can still leave a gap.

The optimized shifts run before the remaining weights of the kept block at the
first sign that the kept block will not close the gap: no small shift is
enough, or no positive definite factored block exists. Those weights then run
only if the optimized shifts gain nothing. With a `gap_rtol` below 10⁻⁴ the
kept block always runs first.

`full_space` selects when the route runs: `:auto` (default) on models above
`dense_limit`, `:always`, or `:never`. Its outcome decides what is returned (the figure leaves out the optimized
shifts, which the table includes):

![A flow from the Lagrangian through a decision on the number of affine equalities to the two routes: the penalized Hessian without a basis, and the basis elimination. The penalty route's bound is returned when it is within 10⁻⁴ of the candidate; otherwise the basis elimination runs as well and the larger bound is returned.](assets/global_bounds/flow_two_routes.svg)

| outcome of the penalty route | what happens | `diagnostics["elimination"]` |
|---|---|---|
| a bound below the candidate's objective by at most `gap_atol` plus 10⁻⁴ of the larger magnitude of the two | returned; the basis elimination does not run | `"full_space"` |
| a looser bound from the optimized shifts, on a model above `dense_limit` | returned; the basis elimination does not run, unless the objective's box bound is larger or the candidate violates a row by more than 10⁻⁶ | `"full_space"` |
| any other looser bound | the basis elimination runs too, and the larger bound is returned | `"full_space"`, or `"dense"` / `"sparse"` |
| refused | the basis elimination's result is returned | `"dense"` / `"sparse"` |

The kept block gives a tight bound where the Lagrangian is convex along the
circuit equations apart from flat boxed coordinates. It refuses when the
penalized Hessian has negative eigenvalues or no positive definite block is
found, and it is loose under negative curvature, because it charges that
curvature without the boxes of the factored coordinates. The optimized shifts
are for those cases. The penalty weight
``\sigma`` is tried in decades from 10² to 10⁸ times the largest entry of the
Lagrangian's Hessian; the largest bound is kept.

Like the rest of the estimate the route is a Float64 computation with
allowances. The accuracy of its solves affects only the tightness, because
their residuals are computed and charged. The result rests on a positive
definiteness test of the factored block (a Cholesky of the scaled block
shifted by 10⁻⁹, with allowances for its rounding). One rounding term of the
kept block is estimated with a safety factor of 3 and not bounded: its
worst-case bound was 2.5 in objective units on the 171,846-variable model of
the table below, against an estimate of 0.005 and an objective of 1,495.
Both figures are reported.

`diagnostics["full_space"]` describes the attempt:

| Key | Meaning |
|---|---|
| `status`, `reason` | `"accepted"` (the route gave a bound) or `"refused"`, with the reason of the last weight tried. |
| `route` | What gave the bound: `"kept_block"`, `"diagonal_shift"` or `"optimized_shift"`. |
| `shifted_coordinates`, `shift_cost` | With either kind of shift: how many coordinates it covers, and what it takes off the bound at the candidate, in objective units. No coordinate is kept then, so the kept-block entries below are zero. |
| `attempts`, `weights_tried` | Per weight and route: `route`, `penalty_weight`, `outcome` (`"bound"` or the reason), `kept_coordinates` and `seconds`. |
| `stopped` | Why the trials ended before the last weight, when they did because the kept block kept its negative curvature over two consecutive weights. |
| `penalty_weight`, `pivot_threshold` | The weight ``\sigma`` of the returned bound, and the scaled pivot threshold after its allowances. |
| `kept_coordinates`, `coupled_kept_coordinates`, `kept_set_rounds`, `factorizations` | Size of the kept set, how many of its coordinates are coupled to the factored block, and the work spent finding it. |
| `kept_block_rounding` | `entrywise_bound` (bounded rounding of the kept block), `residual_term_estimate` (the estimated term, with its factor) and `residual_term_bound` (its worst-case bound, not used unless smaller). All in objective units. |
| `threads` | Most tasks that formed the kept block at the same time: the keyword `threads` (default 1), capped by `Threads.nthreads()`, the number of 64-column blocks and `max_workspace_bytes`. It does not change the result. |
| `weights_skipped` | Penalty weights of the kept block that were not tried, because the optimized shifts ran first and gave a larger bound. Absent when there were none. |
| `basis_path`, `lower_bound` | After an accepted route that leaves the gap open: `"tighter"` (the basis elimination's bound was returned; `lower_bound` is the route's own), `"looser"`, `"refused: …"`, or `"skipped"` when it did not run. |
| `seconds` | Time spent in the route. |

### [Accuracy of the basis elimination](@id global-bounds-accuracy)

The basis elimination uses a dense approximate inverse up to `dense_limit` (4000) and a
sparse LU beyond it. The sparse path bounds the elimination error in two
ways. The comparison-matrix bound is componentwise and holds for the computed
factors, but it ignores cancellation in the triangular solves and grows with
the length of the elimination chains: on two 3,410-bus MV/LV models (basic
blocks of about 54,000 rows) it exceeded its limit of 1 by factors of 6·10⁴
and 5·10⁶. The second is an estimate of ``\| |B^{-1}|\, s \|_\infty`` from a
few solves with the factors (the block 1-norm estimator of Higham and
Tisseur with four columns, applied to the forward-error estimate of LAPACK's
`xGERFS`), multiplied by 3 and used for every component. The one-column
estimator (Hager's method) is not used, because its result depended on the
platform's rounding on a test matrix. It is not a proof: the estimator returns a lower bound on
the norm that is usually, not always, within that factor. It is used only
when one step of iterative refinement changes the solves by less than 10⁻⁴
relative (about 5·10⁻¹⁵ on those two models). Where both pass, each
component takes the smaller value; where both refuse, the result is
`W.GLOBAL.BASIS_UNVERIFIED`. `max_basic_size` and
`max_workspace_bytes` refuse models whose basic block or dense workspace is
too large, before anything large is allocated.

## [Performance](@id global-bounds-performance)

On the five reduced ENWL feeders of the first table the estimate takes
between a quarter of the NLP solve's time and about ten times as long, and at
most 2.7 s in that measurement. Measured with Ipopt at `tol = 1e-10`, per unit,
`scripts/global_bound/benchmark_enwl.jl`; the last two rows were measured on
2026-12-10 in one process, in both scenarios, while another job used one core
of the machine, so they are indicative:

| model | variables | NLP solve | estimate | verified |
|---|---|---|---|---|
| radial3, fourwire2 | 32–44 | ~0.01 s | ~1 ms | 1–20 ms |
| ENWL reduced `23_3` | 92 | < 0.01 s | < 0.01 s | ~0.06 s |
| ENWL reduced, five feeders | 1,106–9,374 | 0.09–2.0 s | 0.26–2.7 s | — |
| ENWL reduced `Network_8_Feeder_2` (largest) | 9,374 | 1.2–2.0 s | 0.6–0.9 s | — |

On larger models the cost depends on which route gives the result
([Large models](@ref global-bounds-large)). Measured on 2026-12-14 on one machine (12
BLAS threads, other jobs running, so times are indicative), with Ipopt at
`tol = 1e-10`. Gaps are relative to the candidate's objective; times are the
bound alone, without the snapshot and the box. The middle column is the
basis elimination alone (`full_space = :never`), the last the default:

| model | variables | basis elimination | default (`full_space = :auto`) |
|---|---|---|---|
| ENWL reduced `Network_8_Feeder_2`, base | 9,374 | gap 1.7·10⁻⁶, 2.5 s | gap 1.7·10⁻⁶, 0.9 s (penalty route) |
| ENWL reduced `Network_8_Feeder_2`, doubled DER | 9,374 | gap 4.9, 1.7 s | gap 4.9, 6.6 s (penalty route refuses, basis result) |
| 3,410-bus MV/LV feeder, loads and generators | 57,254 | gap 5.9·10⁻⁴, 145 s | gap 1.2·10⁻⁸, 9 s (penalty route) |
| LV network, loads only (SAPN Harrow, evening peak)¹ | 171,846 | refuses after 14 s (58 GiB workspace) | gap 9.3·10⁻⁶, 220 s (penalty route) |
| LV network with PV export (SAPN Harrow)¹ | 186,116 | refuses after 20 s (workspace), objective box bound | the same result; the penalty route gives way after 30 s |
| 3,410-bus MV/LV feeder with PV and free taps | 59,616 | objective box bound, `I.GLOBAL.NEGATIVE_CURVATURE` | the same result, 109 s, of which the penalty route takes 39 s before it gives way |

¹ Measured on 2026-12-21 with `scripts/global_bound/benchmark_scaling.jl`
(`OpfScaling(:zonal_ampacity)`, Ipopt at `tol = 1e-10`), the first row alone
on the machine.

The penalty route was made faster on 2026-12-30. Its time went to the sparse
products and solves that form the kept block; the products now run on 64
columns at a time in one pass over the entries, and `threads` splits the
columns over tasks. Before and after on the same solved models, one BLAS
thread, other jobs running (minimum of three runs for the first, single runs
for the second). The table above predates the change:

| model | before | after, `threads = 1` | after, `threads = 4` |
|---|---|---|---|
| 3,410-bus MV/LV feeder, loads and generators | 6.6 s | 3.0 s | 1.6 s |
| SAPN Harrow, evening peak | 244 s | 92 s | 42 s |

These are the times of the kept block. By default the diagonal shift now runs
first on both models and closes them without it (same conditions, one run,
penalty route only, `threads` not used):

| model | time | gap, diagonal shift | gap, kept block |
|---|---|---|---|
| 3,410-bus MV/LV feeder, loads and generators | 2.2 s | 2.7·10⁻⁷ | 7.4·10⁻⁹ |
| SAPN Harrow, evening peak | 11 s | 1.7·10⁻⁵ | 8.2·10⁻⁶ |

On cases with negative curvature the optimized shifts give the bound. Gaps are
relative to the candidate's objective (same machine, on 2026-12-31, one BLAS
thread, one run each with other jobs running; the time is that of the
optimization alone). "Before" is the largest bound of the other routes:

| model | variables | gap before | gap, optimized shifts | time |
|---|---|---|---|---|
| ENWL reduced `Network_5_Feeder_4`, doubled DER¹ | 1,106 | 1.19 | 0.024 | 0.04 s |
| ENWL reduced `Network_13_Feeder_2`, doubled DER¹ | 1,316 | 0.061 | 3.0·10⁻⁴ | 0.1 s |
| ENWL reduced `Network_8_Feeder_2`, doubled DER¹ | 9,374 | 4.9 | 0.087 | 2 s |
| 3,410-bus MV/LV feeder, 30 % PV | 58,030 | not measured | 6.5·10⁻⁵ | 5 s |
| 3,410-bus MV/LV feeder, 60 % PV | 59,550 | 5.1 (objective box) | 0.028 | 12 s |
| 3,410-bus MV/LV feeder, 100 % PV | 61,498 | not measured | 0.0060 | 12 s |
| 3,410-bus MV/LV feeder, 60 % PV and free taps | 59,616 | 3.7 (objective box) | 3.7, no gain; gives up | 5 s |
| SAPN Harrow, 60 % PV | 186,116 | 5.5 (objective box) | 0.042 | 26 s |

¹ Below `dense_limit`, so these need `full_space = :always`.

A larger `shift_factorizations` can tighten the bound further. With 300 the gap
is 0.022 on the 60 % PV feeder (19 s), 0.0033 on the 100 % PV feeder (18 s) and
0.039 on Harrow (42 s).

`shift_factorizations = 0` skips the optimization and `full_space = :never` the
whole penalty route. The two tables were measured on different
dates and disagree on the largest feeder with doubled DER: 0.6–0.9 s in the
first, and 6.6 s by default in the second and later one, where the penalty
route runs first and refuses.

## Findings and evidence

Every `GLOBAL` Finding is defined in the
[Finding-code reference](findings.md#GLOBAL-—-global-lower-bounds);
[What to do with the result](@ref global-bounds-actions) maps the common
ones to an action. The evidence behind the methods is in the records whose
id begins with `global-bound-` in
[Verification methods & evidence](validation.md), among them
`global-bound-closed-form`, `global-bound-gurobi`, `global-bound-verified`,
`global-bound-full-space-stage` and `global-bound-sparse-error-estimate`.
They compare the bounds with closed-form optima, with independent Gurobi
global bounds and with the basis elimination; the
[tech note, Section 9](@ref global-bound-method) says what each covers.

## API

```@docs
BMOPFTools.bound_opf_global_optimum
BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS
BMOPFTools.OpfGlobalBound
BMOPFTools.global_bound_to_dict
```

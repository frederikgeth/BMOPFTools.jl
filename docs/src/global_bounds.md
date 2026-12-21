# [Global lower bounds](@id global-bounds)

!!! warning "Experimental, not exported"
    These functions are not part of the public API, and their contract may
    change. That includes the `global_bound` keyword of [`solve_opf`](@ref)
    and [`solve_multiperiod_opf`](@ref) and the block it writes. The default
    lower bound is a numerical estimate
    (`rigor = :estimate`). `method = :verified` gives a lower bound proved
    in exact arithmetic for small models (`rigor = :verified`). Reach the
    functions as `BMOPFTools.name`. A worked example is in the tutorial
    [Is the local optimum global?](tutorial_global_bounds.md).

This page is for engineers and researchers who have solved an OPF and want
to know whether a cheaper operating point could exist. After reading it you
can request a lower bound with the solve, read the gap, and decide what to do
when the gap does not close.

A nonlinear solver such as Ipopt returns a *local* optimum of the nonconvex
multiconductor OPF, and AC OPF problems can have several local optima
([ref. 36](references.md#refs)). `bound_opf_global_optimum` turns one local
solve into a **lower bound**, a value that no feasible operating point can
beat, without a relaxation or a global solver. The solver's point is called
the **candidate** here. When the bound meets the candidate's objective, the
candidate is globally optimal provided it is feasible; otherwise the bound
still says how much better any feasible point could be. By default the bound
is computed in Float64 and is an estimate of such a value
([Estimate and verified bound](#Estimate-and-verified-bound)); statements on
this page about "no cheaper feasible point" carry that qualifier unless the
verified method is named.

## Quick start

!!! note "Prerequisites"
    Julia with `BMOPFTools`, `JuMP` and `Ipopt` installed, and an OPF case
    that solves. The bound supports the default OPF model
    ([Applicability](#Applicability)).

Pass `global_bound=true` to [`solve_opf`](@ref), and solve with the Ipopt
options of [`BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS`](@ref): the bound is only
as tight as the solver's multipliers
([Solver tolerances](@ref global-bounds-tolerances) explains each option). The
bound is off by default because on mid-sized feeders it costs about as much
as the solve ([Performance](#Performance)). The case is the small radial
feeder of the tutorial [Is the local optimum global?](tutorial_global_bounds.md).

```@example gbquick
using BMOPFTools, JuMP, Ipopt

case = joinpath(pkgdir(BMOPFTools), "test", "data", "global_optimality",
                "radial3_vmax.json")
tight = BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS
r = solve_opf(parse_bmopf(case); global_bound=true, solver_options=tight)
gb = r["global_bound"]
@assert gb["status"] == "bounded" && 0 <= gb["candidate_gap_relative"] <= 1e-4 # hide
(status = gb["status"], objective = r["objective"], lower_bound = gb["lower_bound"],
 gap = gb["candidate_gap"], gap_relative = gb["candidate_gap_relative"])
```

The objective is the generation cost in \$/h, and so are `lower_bound` and
`candidate_gap`: the bound is always in the units of the objective, and a
custom objective keeps its own units. `candidate_gap_relative` divides the gap
by the magnitude of the objective. Here the estimate says that no feasible
operating point is cheaper than the candidate by more than the gap.

The same case at Ipopt's default options shows why the options matter:

```@example gbquick
r0 = solve_opf(parse_bmopf(case); global_bound=true)
gb0 = r0["global_bound"]
@assert gb0["candidate_gap"] < 0 # hide
(objective = r0["objective"], lower_bound = gb0["lower_bound"],
 gap = gb0["candidate_gap"], gap_relative = gb0["candidate_gap_relative"])
```

The gap is negative: the candidate's objective lies below the bound. Ipopt
relaxed the variable bounds slightly (`bound_relax_factor`), so the candidate
sits just outside its limits and is cheaper than any point inside them. The
bound is the same to seven digits; the candidate is what changed. On the ENWL
feeders of the tech note a looser solve showed the opposite: at `tol = 1e-6`
every gap was positive and above ``10^{-4}``, from loosely converged
multipliers ([Solver tolerances](@ref global-bounds-tolerances)).

[`profile_solution`](@ref) reads the block, checks that it names the result's
case and objective and that its gap arithmetic holds, and reports it as
optimality evidence; it counts a relative gap up to `global_gap_rtol` (default
``10^{-4}``, see the [configuration reference](config_reference.md)) as
closed ([Verification report fields](@ref results-verification)). "Closed"
means that and no more: the gap is small against an estimate, and the
candidate's feasibility is a separate question.

In the `solve_opf` result the block is a dictionary with strings
(`"status" => "bounded"`); [`BMOPFTools.bound_opf_global_optimum`](@ref)
returns the same content as a struct with symbols (`status == :bounded`).
This page writes the symbols except where it quotes the dictionary.

!!! note "The bound changes the BLAS thread count while it runs"
    The sparse QR of the basis elimination runs on one BLAS thread: with
    several threads it stalled after an OPF solve on a 3,410-bus model. The
    bound sets the BLAS thread count of the whole Julia process to 1 for the
    duration of each QR and restores it afterward, so other tasks in the same
    process that use BLAS at that moment also run on one thread.

## Terms used on this page

| Term | Meaning here |
|---|---|
| candidate | The point the local solver returned, with its objective. It satisfies the constraints to the solver's tolerance, which is not a proof of feasibility. |
| multipliers | The solver's dual values, one per constraint and variable bound: the marginal cost of each limit at the candidate. The bound is built from them. |
| Lagrangian | The objective plus each constraint weighted by its multiplier. With multipliers of the right sign it lies at or below the objective at every feasible point, so its minimum is a lower bound. |
| complementarity | At an exact optimum a limit that is not active has a zero multiplier. An interior-point solver leaves small ones; their sum, `terms["complementarity"]`, is the part of the gap that the solver tolerance causes. |
| box | Finite lower and upper limits on every variable, taken from the model's own bounds and ratings. The Lagrangian is minimized over the circuit equations and the box. An **unboxed** coordinate has no such limit. |
| radius | The distance from the candidate to the far side of the box, per coordinate. |
| negative curvature | Along some direction that satisfies the circuit equations, the Lagrangian bends downward, so its minimum lies at the edge of the box, far below the candidate. The bound is then valid and loose. |
| refuse | A step that cannot justify its result returns none and says why; the result is then `:indeterminate`, or the looser bound of another step. |
| basis elimination, penalty route | The two ways the estimate handles the circuit equations ([Large models](#Large-models)). |

## What to do with the result

Read the row that matches your result. "Gap" is the relative gap
`candidate_gap_relative`, and the Finding codes are in the result's
`findings`.

| You see | It means | What to do |
|---|---|---|
| `status = "bounded"`, gap between 0 and ``10^{-4}`` | By the estimate, no feasible point is cheaper than the candidate by more than the gap: the candidate is globally optimal to that gap, provided it is feasible. With `rigor = "verified"` the first half is proved. | Look at the candidate's constraint residuals with [`profile_solution`](@ref). Small residuals are evidence of feasibility, not a proof ([What a lower bound does not prove](@ref global-bounds-limits)). |
| A negative gap, of any size | The candidate's objective lies below the bound, so the candidate is outside its limits. Against `rigor = "verified"` that is proved; against an estimate it is the likely reading. Relative values of ``-10^{-8}`` to ``-3\cdot10^{-7}`` come from Ipopt's `bound_relax_factor`. | Solve again with `bound_relax_factor = 0` and look at the candidate's residuals with [`profile_solution`](@ref). |
| A larger gap and `I.GLOBAL.GAP_FROM_COMPLEMENTARITY` (`terms["complementarity"]` is at least half of it) | The solve is loosely converged: the solver left a multiplier on every inactive limit, or a residual on rows that carry a multiplier. | Solve again with the options of the [Quick start](#Quick-start). |
| A larger gap and `I.GLOBAL.NEGATIVE_CURVATURE` | These multipliers cannot certify the point. The Finding says nothing about the point's quality: on the two ENWL feeders checked with a global solver, the point was within 0.6 % of the optimum while the estimate left gaps of 6 % and 119 % ([tech note, Section 10](@ref global-bound-method)). On those feeders it occurred mostly with doubled DER, and the load power rows carried most of the negative curvature. | Accept the point with that caveat, or bound it with a global solver on small models: `scripts/global_optimality/engine_model_bound.jl` hands the engine's model to Gurobi. `diagnostics["negative_curvature_sources"]` names the rows responsible. |
| `status = "indeterminate"` with `W.GLOBAL.UNBOXED_COORDINATE` | A variable has no finite limit, so the Lagrangian has no finite minimum along it. The detail names the variables. | Add the limits the equipment has, typically `q_min`/`q_max` on generators, or current and power ratings. |
| `diagnostics["bound_source"] = "objective_box"` | The Lagrangian bound refused and the result is the objective's bound over the box, usually far below the candidate. | Read `diagnostics["lagrangian_refusal"]` and treat it as the row of this table that matches. |
| `W.GLOBAL.BASIS_UNVERIFIED` | The basis elimination failed its accuracy test or exceeded a memory limit ([Large models](#Large-models)). | Try `full_space = :always`, or raise `max_workspace_bytes` if the machine has the memory. |
| `status = "infeasible"` with `E.GLOBAL.PROVEN_INFEASIBLE` | The stored model has no feasible point: bounds that exclude each other, or circuit equations that contradict each other. The detail names them. | Correct the case; the solver's point is not a solution of it. |
| `status = "inapplicable"` with `I.GLOBAL.NOT_APPLICABLE` | The model has content the method does not support, such as smooth Volt-var droop ([Applicability](#Applicability)). | Use `droop_encoding = :convex_hull` for droop, or remove the unsupported rows. |
| `W.GLOBAL.VERIFIED_TOO_LARGE` | `global_bound = :verified` was asked for on a model above `max_variables`. | Use the estimate. |
| `W.GLOBAL.DUALS_UNAVAILABLE` or `I.GLOBAL.CANDIDATE_NOT_CONVERGED` | The solve gave no usable multipliers, or did not converge. | Fix the solve first; a bound from such a point is usually loose. |

The figure gives the same rows as questions, in the order to ask them.

![Five questions asked of a global-bound result from top to bottom, each with the action a matching answer leads to: no Lagrangian bound, read the Finding and add the missing limits or change the unsupported rows; a negative gap, solve with bound_relax_factor = 0 and check the candidate; a gap of at most 10⁻⁴, closed, check the candidate's feasibility; at least half of the gap is complementarity, solve again at tight solver tolerances; negative curvature reported, these multipliers cannot certify the point, use a global solver or a relaxation.](assets/global_bounds/flow_outcomes.svg)

The threshold ``10^{-4}`` is the default of `solution.global_gap_rtol`; if
you configured another value, read the table with it, and pass it as
`gap_rtol` to [`BMOPFTools.bound_opf_global_optimum`](@ref) so that
`I.GLOBAL.GAP_FROM_COMPLEMENTARITY` uses it too (the `global_bound` keyword
of `solve_opf` uses the default).

## [Solver tolerances](@id global-bounds-tolerances)

The bound is computed from the multipliers of the solve, so it is only as
tight as the solve. The options of
[`BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS`](@ref), used in the
[Quick start](#Quick-start), do the following in Ipopt:

- `tol = 1e-10` makes the multipliers complementary: at Ipopt's default
  ``10^{-6}`` an interior-point solver leaves a small multiplier on every
  inactive limit, and their sum appears in the gap as
  `terms["complementarity"]`. On the ENWL feeders of the
  [tech note, Section 10](@ref global-bound-method) this decided whether a
  gap closed: at ``10^{-6}`` no case had a gap below ``10^{-4}``. The tighter
  solve took 1.13 times as long in the median, timed on a shared machine, so
  the factor is indicative.
- `bound_relax_factor = 0` stops Ipopt from relaxing every variable bound by
  a relative ``10^{-8}``. With the relaxation the candidate can lie slightly
  outside its bounds, and its objective then lies slightly below a valid
  lower bound, which shows as a negative gap: about ``-10^{-8}`` relative on
  the multiperiod benchmark (`bench/multiperiod.md`) and
  ``-2.6\cdot10^{-7}`` on the case of the [Quick start](#Quick-start).
- `constr_viol_tol = 1e-10` keeps the residuals of the power and limit rows
  small. Their product with the multipliers is part of
  `terms["complementarity"]` too.
- `acceptable_iter = 0` stops Ipopt from returning a point that meets only
  its looser acceptance criteria.

[`solve_opf`](@ref) does not set these for you, because they lengthen every
solve, including those that do not request a bound. Another solver needs its
own equivalents: a tight optimality tolerance and no relaxation of the
variable bounds.

## Applicability

Supported: the default OPF model, that is, a continuous minimization with an
affine or quadratic objective, affine and quadratic rows, variable bounds and
fixings, and affine vector rows in `Zeros`. A `model_hook!` row of a supported
type is included like any other. Refused (`:inapplicable`,
`I.GLOBAL.NOT_APPLICABLE`): nonlinear rows such as smooth Volt-var and
Volt-watt droop (`droop_encoding` `:softplus`, `:quadratic_spline`,
`:cubic_spline` or `:swish`),
integer variables, parameters, maximization, and any backend
model attribute other than the objective and its sense (an MOI `NLPBlock` set
directly on the backend adds nonlinear rows or a nonlinear objective that
JuMP's constraint lists do not show). The convex-hull droop encoding
(`droop_encoding = :convex_hull`) is linear in the droop and is accepted. Its
rows are built exactly and rounded outward, so they contain every declared
curve over its voltage window for the stored coefficients; its bound is
therefore also a lower bound for the exact piecewise-linear laws (see
[Droop curve encodings](relu_softplus_encoding.md)).

## How the bound works

The solver's multipliers define a Lagrangian that lies below the objective on
the whole feasible set. The method keeps the affine circuit equations exact
and minimizes the Lagrangian over them and over a box that contains every
feasible point. If the Lagrangian is convex along the circuit equations and
the candidate is stationary and complementary, that minimum equals the
candidate's objective, which is the classical sufficient condition behind
MATPOWER's `testGlobalOpt` ([ref. 30](references.md#refs)); otherwise the box
pays for the negative curvature and the residual gradient, and the bound is
looser but still valid. On large models the estimate first reaches the same
minimum without eliminating the circuit equations, through a penalty on them
([Large models](#Large-models)). The tech note
[Global lower bounds from local-solver multipliers](global_bound_method.md)
derives this, works an example and reviews the literature.

## Estimate and verified bound

|  | `method = :estimate` (default) | `method = :verified` |
|---|---|---|
| box propagation | Float64, widened by an allowance | rational, each side rounded outward |
| Lagrangian | Float64 with rounding and underflow allowances ([ref. 43](references.md#refs)) | exact rationals |
| affine elimination | a sparse QR proposes the basis; LU solve; error bound on the elimination from an approximate inverse (dense), or from comparison matrices and a norm estimate (sparse). Above `dense_limit` equalities a penalty route without a basis is tried first ([Large models](#Large-models)) | exact row reduction: no error term; inconsistent rows prove infeasibility, with the combination of rows exported as exact rationals (replayable) |
| curvature | eigenvalue penalty; the eigensolver allowance is heuristic | diagonal shift ``S`` proposed on an exactly power-of-two-scaled copy (or, if that copy cannot be formed, an exact Gershgorin shift), proved by an exact LDLᵀ of ``M + S`` (``S`` diagonal) with positive pivots; the bound uses componentwise radii, ``-\tfrac12 g^\top (M+S)^{-1} g - \tfrac12 \sum_i S_i \rho_i^2``. On each block it also tries an exact LDLᵀ of ``M_b`` with zero pivots: when that proves ``M_b \succeq 0`` with ``g_b`` in its range, the unconstrained minimum ``-\tfrac12 g_b^\top M_b^{+} g_b`` is a bound too, and the larger is kept (neither dominates: the shift uses the box), so a singular convex block need not pay a radius |
| result | estimate of a lower bound | lower bound on the optimum of the stored model, rounded down once |
| scale | 9,374 variables in about a second (largest reduced ENWL feeder); 171,846 variables in two minutes where the penalty route applies ([Performance](#Performance)) | small models (`max_variables = 200` by default) |

The estimate's derivation is valid in exact arithmetic; its Float64 evaluation
is not an outward-rounded enclosure, which is why it is labeled an estimate.
The verified path is the reference it is checked against: on the engine test
cases, whose reduced Hessian is positive semidefinite, the two agree within
the gap tolerance. Under negative curvature they differ, in either direction
([tech note, Section 6](@ref global-bound-method)).

## [What a lower bound does not prove](@id global-bounds-limits)

A lower bound says how much better than the candidate's objective a feasible
point *could* be. It does not prove that the candidate *is* feasible: a
floating-point point satisfies the equalities only to a residual, and small
row-by-row residuals do not prove that a feasible point is near. The largest
normalized residual of the candidate is reported in
`diagnostics["max_candidate_violation"]`. An upper bound, and with it a
certificate, needs a point proved feasible, which the package does not compute.
The tech note gives a counterexample and the conclusive exception: a negative
gap against a verified bound proves the candidate infeasible.

## Reading the result

| Field | Meaning |
|---|---|
| `lower_bound` | No feasible point is cheaper (`:verified`), or an estimate of that value (`:estimate`). It is the larger of the Lagrangian bound and a lower bound on the objective over the box alone ([tech note, Section 4](@ref global-bound-method)), or that box bound alone when the Lagrangian bound refuses. The box bound minimizes each variable's own terms exactly but bounds each cross term separately, so it can lie below the objective's true minimum over the box: for ``(x-y)^2`` on ``[-1, 1]^2`` it is −2, not 0. |
| `candidate_gap` | The candidate's objective (evaluated exactly, rounded up) minus the lower bound, rounded up. The candidate is not verified feasible, so this is not a verified optimality gap. A negative gap against a verified bound proves the candidate infeasible. |
| `min_reduced_eigenvalue` | Curvature of the Lagrangian on the feasible directions. Clearly negative values explain a loose bound. |
| `terms` | The Lagrangian at the anchor, the curvature and gradient penalty, and the elimination and rounding margins, in objective units. `complementarity` is ``f(x) - L(x)`` at the solver's candidate: the multipliers times the row residuals there. `anchor_projection` is what moving the anchor from the candidate onto the affine equalities changed; it reflects the candidate's equality residuals, not the multipliers. `lagrangian_bound` and `objective_box_bound` (absent when the box leaves the objective unbounded) are the two candidates for `lower_bound`; the other terms describe the Lagrangian bound. |
| `diagnostics["bound_source"]` | `"lagrangian"` or `"objective_box"`: which of the two gave `lower_bound`. The box can win where the multipliers of a genuine local optimum bound the objective less well than its own limits. |
| `diagnostics["box_coverage"]` | How many variables are boxed (`boxed`), how many by explicit bounds (`explicitly_boxed`), and per rule the quadratic rows that implied a box (`quadratic_box_rows`): caps proved to be sums of squares (`proved`), rows that imply none (`not_psd`), device coil currents (`coil_proved`) and magnitude definitions (`magnitude_proved`). Caps with a linear part are counted under `linear_terms_proved`, `linear_terms_empty_row` and `linear_terms_unboxed` (the final box does not bound the linear part). |
| `diagnostics["unboxed_nonbasic"]` | The free coordinates without a finite bound whose curvature block could not be accepted without one: they stop the Lagrangian bound. |
| `diagnostics["lagrangian_refusal"]` | Why the Lagrangian bound refused, when the status is nevertheless `:bounded` because the objective's box bound is finite (`bound_source = "objective_box"`). |
| `diagnostics["small_pivot_columns"]` | Basic columns of the affine elimination that entered on a pivot below `threshold` (relative to the largest coefficient of the row): `count`, and per column the variable name and the pivot. Such a column is independent of the others only through very small coefficients, so the basic block is close to singular: the Lagrangian bound then loses accuracy, or the basis is refused (`W.GLOBAL.BASIS_UNVERIFIED`, whose detail repeats this list). Listed only where no other column could take the row without losing rank. |
| `diagnostics["elimination"]` | Which route gave the result: `"full_space"` (the penalty route of [Large models](#Large-models)), or `"dense"` / `"sparse"` (basis elimination). With `"full_space"`, the term `affine_elimination` is the loss of the factored block and `anchor_projection` is zero (the anchor is the candidate itself); `rank`, `nullity` and the basis diagnostics are absent. |
| `diagnostics["full_space"]` | Present when the penalty route was tried; its keys are listed under [Large models](#Large-models). |
| `diagnostics["error_test"]` | Sparse elimination only: which bound on the elimination error was used, `"comparison"`, `"norm_estimate"` or `"comparison_and_norm_estimate"` (see [Estimate and verified bound](#Estimate-and-verified-bound) and [Accuracy of the basis elimination](#Accuracy-of-the-basis-elimination)). `diagnostics["inverse_residual"]` is the comparison-matrix test value (it passes below 1), `diagnostics["solve_error_ratio"]` the largest relative change of a solve in one refinement step, and `diagnostics["elimination_error_estimate"]` the norm estimate before its factor. |
| `diagnostics["basis_pivot_tolerance"]` | Present when the first basis had such a column and the columns were selected again with this pivot tolerance, which gave a basis of the same rank without it. |
| `diagnostics["partition_factorizations"]` | Basis elimination: each sparse QR that proposed the basis, in order, with its `ordering` (`"default"`, fill-reducing; `"grouped"`, the retry that puts the unboxed columns first), its rank `tolerance` (`nothing` for SPQR's own), the `rank` and the `seconds` it took. `diagnostics["row_selection_seconds"]` is the time of the QR that selects independent rows, when it runs. |
| `diagnostics["unboxed_nonbasic_accepted"]` | Free coordinates without a finite bound whose block needs no radius: proved positive semidefinite with the reduced gradient in its range (`:verified`), or positive definite after its allowance and outside the retained affine rows (`:estimate`); see the [tech note, Section 5](@ref global-bound-method). `diagnostics["radius"]` covers the boxed coordinates only. |
| `diagnostics["inert_coordinates"]` | `:estimate` only: the number of coordinates in no affine equality the route keeps and no term of the Lagrangian. They contribute nothing, so they need no box. A term whose multiplier is small but not zero counts, so a variable is inert only where the solver returned exactly zero for all of its rows and bounds. |
| `diagnostics["boxed_block_treatment"]` | `:verified` only: per fully boxed block of the reduced Hessian, in block order, which bound was kept, `"diagonal_shift"` (the proved shift) or `"semidefinite_minimum"` (the zero-pivot proof, strictly larger); `diagnostics["semidefinite_boxed_blocks"]` counts the latter. A tie keeps the shift. |
| `diagnostics["negative_curvature_direction"]` | The variables that dominate the most negative direction. |
| `diagnostics["negative_curvature_sources"]` | `:estimate` only: the curvature of the Lagrangian along that direction, split into the objective's share and one share per row name (the row's name up to its index, such as `load_power_real`). The shares add up to `min_reduced_eigenvalue`; the negative ones name the constraints whose multipliers prevent a certificate. |

`terms` separates the three causes of a loose bound, complementarity,
negative curvature and a large radius (the gap decomposition is in the
[tech note, Section 4](@ref global-bound-method); the remedies are in
[What to do with the result](#What-to-do-with-the-result)). A typical
unbounded coordinate: two generators on one bus without reactive-power
limits, or a generator without a reactive limit in parallel with the voltage
source, can exchange unlimited reactive current at no cost. An unboxed
coordinate alone does not make the result `:indeterminate`: for ``\min x^2``
over a free ``x`` both methods give 0.

## Large models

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

`full_space` selects when the route runs: `:auto` (default) on models above
`dense_limit`, `:always`, or `:never`. Its outcome decides what is returned:

![A flow from the Lagrangian through a decision on the number of affine equalities to the two routes: the penalized Hessian without a basis, and the basis elimination. The penalty route's bound is returned when it is within 10⁻⁴ of the candidate; otherwise the basis elimination runs as well and the larger bound is returned.](assets/global_bounds/flow_two_routes.svg)

| outcome of the penalty route | what happens | `diagnostics["elimination"]` |
|---|---|---|
| a bound within 10⁻⁴ (relative) of the candidate's objective | returned; the basis elimination does not run | `"full_space"` |
| a looser bound | the basis elimination runs too, and the larger bound is returned | `"full_space"`, or `"dense"` / `"sparse"` |
| refused | the basis elimination's result is returned | `"dense"` / `"sparse"` |

The route gives a tight bound where the Lagrangian is convex along the
circuit equations apart from flat boxed coordinates. It refuses when the
penalized Hessian has negative eigenvalues or no positive definite block is
found, and it is loose under negative curvature, because it charges that
curvature without the boxes of the factored coordinates. The penalty weight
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
| `attempts`, `weights_tried` | Per weight: `penalty_weight`, `outcome` (`"bound"` or the reason), `kept_coordinates` and `seconds`. |
| `stopped` | Why the trials ended before the last weight, when they did because the kept block kept its negative curvature over two consecutive weights. |
| `penalty_weight`, `pivot_threshold` | The weight ``\sigma`` of the returned bound, and the scaled pivot threshold after its allowances. |
| `kept_coordinates`, `coupled_kept_coordinates`, `kept_set_rounds`, `factorizations` | Size of the kept set, how many of its coordinates are coupled to the factored block, and the work spent finding it. |
| `kept_block_rounding` | `entrywise_bound` (bounded rounding of the kept block), `residual_term_estimate` (the estimated term, with its factor) and `residual_term_bound` (its worst-case bound, not used unless smaller). All in objective units. |
| `basis_path`, `lower_bound` | When the basis elimination ran after an accepted route: `"tighter"` (its bound was returned; `lower_bound` is the route's own), `"looser"`, or `"refused: …"`. |
| `seconds` | Time spent in the route. |

### Accuracy of the basis elimination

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

## Performance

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
([Large models](#Large-models)). Measured on 2026-12-14 on one machine (12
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

On a model with negative curvature the penalty route is an added cost;
`full_space = :never` skips it. The two tables were measured on different
dates and disagree on the largest feeder with doubled DER: 0.6–0.9 s in the
first, and 6.6 s by default in the second and later one, where the penalty
route runs first and refuses.

## [Multiperiod models](@id global-bounds-multiperiod)

[`solve_multiperiod_opf`](@ref) accepts the same `global_bound` keyword. The
bound covers the whole horizon in one model, so the result carries it once,
as `r["global_bound"]` with `"scope" => "joint"`: compare its `lower_bound`
with `r["objective"]`, not with the cost of one period. The estimate is the
method that applies: `global_bound = :verified` returns `"indeterminate"`
(`W.GLOBAL.VERIFIED_TOO_LARGE`) on all but the smallest horizons. On the
121-bus feeder of `bench/multiperiod.md` (recorded 2026-12-20, one thread),
the bound adds 2.5 s to a 3.4 s call at 24 hourly periods and 10 s to a
14.4 s call at 96 periods of 15 minutes. Those calls ran at Ipopt's default
options, where the gap came out negative at about ``-10^{-8}`` relative; with
the options of the [Quick start](#Quick-start) the solve itself takes longer,
which that benchmark did not time. Where the periods are not coupled
inside the factored block, the penalty route handles each period's part of
that block separately; a model whose factored block is connected across
periods costs more, and `diagnostics["full_space"]["factored_components"]`
shows how many parts there were.

## Limitations

- Under negative curvature of the Lagrangian the bound is usually too loose
  to act on, at every model size measured
  ([tech note, Section 10](@ref global-bound-method)). On the ENWL feeders of
  that study this was mostly the scenario with doubled DER.
- The bound never proves the candidate feasible
  ([What a lower bound does not prove](@ref global-bounds-limits)), and the
  default result is an estimate; the verified method is limited to small
  models ([Estimate and verified bound](#Estimate-and-verified-bound)).
- On models whose basis elimination exceeds `max_workspace_bytes`, only the
  penalty route remains, and it gives a bound only where the Lagrangian has
  no negative curvature.
- The package ships no convex relaxation (SDP, SOC or QC) and no global
  solver. Where the bound does not close, those are the next tools; the
  [tech note, Section 8](@ref global-bound-method) compares the approaches.
  Two scripts in the repository run Gurobi's nonconvex branch and bound and
  need a license: `scripts/global_optimality/engine_model_bound.jl` on the
  engine's own model of a feeder, and
  `scripts/global_optimality/certify_global_optimality.jl` on a hand-written
  model of the small test cases.

## Findings and evidence

Every `GLOBAL` Finding is defined in the
[Finding-code reference](findings.md#GLOBAL-—-global-lower-bounds);
[What to do with the result](#What-to-do-with-the-result) maps the common
ones to an action. The evidence behind the methods is in the records whose
id begins with `global-bound-` in
[Verification methods & evidence](validation.md), among them
`global-bound-closed-form`, `global-bound-gurobi`, `global-bound-verified`,
`global-bound-full-space-stage` and `global-bound-sparse-error-estimate`.
They compare the bounds with closed-form optima, with independent Gurobi
global bounds and with the basis elimination; the
[tech note, Section 9](@ref global-bound-method) says what each covers.

## Reference

```@docs
BMOPFTools.bound_opf_global_optimum
BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS
BMOPFTools.OpfGlobalBound
BMOPFTools.global_bound_to_dict
```

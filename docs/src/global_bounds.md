# [Global lower bounds](@id global-bounds)

!!! warning "Experimental, not exported"
    These functions are not part of the public API, and their contract may
    change. The default lower bound is a numerical estimate
    (`rigor = :estimate`). `method = :verified` gives a lower bound proved
    in exact arithmetic for small models (`rigor = :verified`). Reach the
    functions as `BMOPFTools.name`. A worked example is in the tutorial
    [Is the local optimum global?](tutorial_global_bounds.md).

A nonlinear solver such as Ipopt returns a *local* optimum of the nonconvex
multiconductor OPF, and AC OPF problems can have several local optima
([ref. 36](references.md#refs)). `bound_opf_global_optimum` turns one local
solve into a **lower bound**, a value that no feasible operating point can
beat, without a relaxation or a global solver. When the bound meets the
candidate's objective, the candidate is globally optimal provided it is
feasible; otherwise the bound still says how much better any feasible point
could be.

The solver's multipliers define a Lagrangian that lies below the objective on
the whole feasible set. We keep the affine circuit equations exact and
minimize the Lagrangian over them and over a box that contains every feasible
point. If the Lagrangian is convex along the circuit equations and the
candidate is stationary and complementary, that minimum equals the
candidate's objective, which is the classical sufficient condition behind
MATPOWER's `testGlobalOpt` ([ref. 30](references.md#refs)); otherwise the box
pays for the negative curvature and the residual gradient, and the bound is
looser but still valid. The tech note
[Global lower bounds from local-solver multipliers](global_bound_method.md)
derives this, works an example and reviews the literature.

To keep the bound with the result, pass `global_bound=true` (or `:estimate`,
`:verified`) to [`solve_opf`](@ref). The result then carries the bound as
`result["global_bound"]`, and [`profile_solution`](@ref) reports it in its
verdict as optimality evidence of tier `estimated_bound` or
`producer_verified_bound`, after checking that the block names the result's
case and objective and that its gap arithmetic holds; a bound above the
candidate's objective is reported as such, not as closure
([Verification report fields](@ref results-verification)). It is off by
default: the bound costs about as much as the solve on mid-sized feeders, and
at a default solver tolerance the multipliers are usually too loosely
converged for the gap to close (see [Reading the result](#Reading-the-result)).

## Estimate and verified bound

|  | `method = :estimate` (default) | `method = :verified` |
|---|---|---|
| box propagation | Float64, widened by an allowance | rational, each side rounded outward |
| Lagrangian | Float64 with rounding and underflow allowances ([ref. 43](references.md#refs)) | exact rationals |
| affine elimination | above `dense_limit` equalities a full-space stage first (sparse Cholesky of the penalized Hessian, no basis); otherwise, or where that stage refuses, a sparse QR proposes the basis; LU solve; error bound on the elimination from an approximate inverse (dense), or from comparison matrices and a norm estimate (sparse) | exact row reduction: no error term; inconsistent rows prove infeasibility, with the combination of rows exported as exact rationals (replayable) |
| curvature | eigenvalue penalty; the eigensolver allowance is heuristic | diagonal shift ``S`` proposed on an exactly power-of-two-scaled copy (or, if that copy cannot be formed, an exact Gershgorin shift), proved by an exact LDLᵀ of ``M + \mathrm{diag}(S)`` with positive pivots; the bound uses componentwise radii, ``-\tfrac12 g^\top (M+S)^{-1} g - \tfrac12 \sum_i S_i \rho_i^2``. On each block it also tries an exact LDLᵀ of ``M_b`` with zero pivots: when that proves ``M_b \succeq 0`` with ``g_b`` in its range, the unconstrained minimum ``-\tfrac12 g_b^\top M_b^{+} g_b`` is a bound too, and the larger is kept (neither dominates: the shift uses the box), so a singular convex block need not pay a radius |
| result | estimate of a lower bound | lower bound on the optimum of the stored model, rounded down once |
| scale | 9,374 variables in under a second (largest reduced ENWL feeder) | small models (`max_variables = 200` by default) |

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
| `diagnostics["box_coverage"]` | How many variables are boxed (`boxed`), how many by explicit bounds (`explicitly_boxed`), and per rule the quadratic rows that implied a box (`quadratic_box_rows`): caps proved to be sums of squares (`proved`), rows that imply none (`not_psd`), device coil currents (`coil_proved`) and magnitude definitions (`magnitude_proved`). |
| `diagnostics["unboxed_nonbasic"]` | The free coordinates without a finite bound whose curvature block could not be accepted without one: they stop the Lagrangian bound. |
| `diagnostics["lagrangian_refusal"]` | Why the Lagrangian bound refused, when the status is nevertheless `:bounded` because the objective's box bound is finite (`bound_source = "objective_box"`). |
| `diagnostics["small_pivot_columns"]` | Basic columns of the affine elimination that entered on a pivot below `threshold` (relative to the largest coefficient of the row): `count`, and per column the variable name and the pivot. Such a column is independent of the others only through very small coefficients, so the basic block is close to singular: the Lagrangian bound then loses accuracy, or the basis is refused (`W.GLOBAL.BASIS_UNVERIFIED`, whose detail repeats this list). Listed only where no other column could take the row without losing rank. |
| `diagnostics["elimination"]` | How the affine equalities were handled: `"full_space"` (the full-space stage gave the result), or `"dense"` / `"sparse"` (basis elimination). With `"full_space"`, the term `affine_elimination` is the loss of the factored block and `anchor_projection` is zero (the anchor is the candidate itself); `rank`, `nullity` and the basis diagnostics are absent. |
| `diagnostics["full_space"]` | Present when the full-space stage was tried: `status` (`"accepted"` or `"refused"`), on refusal the `reason`, and where available `penalty_weight` (``\sigma``), `pivot_threshold` (after its allowances), `kept_coordinates`, `coupled_kept_coordinates`, `kept_set_rounds`, `factorizations`, `weights_tried`, `stopped` (why the trials ended early, when they did), `attempts` (weight, outcome, kept coordinates and seconds per weight), `kept_block_rounding` (`entrywise_bound`, `residual_term_estimate`, `residual_term_bound`), `min_kept_eigenvalue` and `seconds`; `basis_path` (`"tighter"`, `"looser"` or `"refused: …"`) when the basis elimination ran after an accepted stage, with the stage's `lower_bound` when the basis bound was returned. |
| `diagnostics["error_test"]` | Sparse elimination only: which bound on the elimination error was used, `"comparison"`, `"norm_estimate"` or `"comparison_and_norm_estimate"` (see [Estimate and verified bound](#Estimate-and-verified-bound) and the paragraph on `dense_limit` below). `diagnostics["inverse_residual"]` is the comparison-matrix test value (it passes below 1), `diagnostics["solve_error_ratio"]` the largest relative change of a solve in one refinement step, and `diagnostics["elimination_error_estimate"]` the norm estimate before its factor. |
| `diagnostics["basis_pivot_tolerance"]` | Present when the first basis had such a column and the columns were selected again with this pivot tolerance, which gave a basis of the same rank without it. |
| `diagnostics["unboxed_nonbasic_accepted"]` | Free coordinates without a finite bound whose block needs no radius: proved positive semidefinite with the reduced gradient in its range (`:verified`), or positive definite after its allowance and outside the retained affine rows (`:estimate`); see the [tech note, Section 5](@ref global-bound-method). `diagnostics["radius"]` covers the boxed coordinates only. |
| `diagnostics["boxed_block_treatment"]` | `:verified` only: per fully boxed block of the reduced Hessian, in block order, which bound was kept, `"diagonal_shift"` (the proved shift) or `"semidefinite_minimum"` (the zero-pivot proof, strictly larger); `diagnostics["semidefinite_boxed_blocks"]` counts the latter. A tie keeps the shift. |
| `diagnostics["negative_curvature_direction"]` | The variables that dominate the most negative direction. |
| `diagnostics["negative_curvature_sources"]` | `:estimate` only: the curvature of the Lagrangian along that direction, split into the objective's share and one share per row name (the row's name up to its index, such as `load_power_real`). The shares add up to `min_reduced_eigenvalue`; the negative ones name the constraints whose multipliers prevent a certificate. |

A loose bound has one of three causes, and `terms` tells them apart (see the
gap decomposition in the [tech note, Section 4](@ref global-bound-method)).
Loosely converged multipliers left on inactive limits show up as
complementarity, which tight solver tolerances remove: on ENWL feeders it
dominates at Ipopt `tol = 1e-6`, with relative gaps of 0.1–7 %, against
1e-7 to 1e-5 at `tol = 1e-10` (measured with
`scripts/global_bound/benchmark_enwl.jl --ipopt-tol`). Genuine negative curvature means these multipliers cannot
certify the point, so a relaxation or a global solver is the next tool. A
large radius comes from a weakly bounded coordinate, and the fix is to add the
limits the equipment really has. Two generators on one bus without
reactive-power limits, or a generator without a reactive limit in parallel
with the voltage source, can exchange unlimited reactive current at no cost,
and the result is then `:indeterminate`. An unboxed coordinate alone does not
force that: for ``\min x^2`` over a free ``x`` both methods give 0.

## Performance

On the reduced ENWL feeders measured here the estimate takes between a
quarter of the NLP solve's time and about ten times as long, and at most a
few seconds. Measured with Ipopt at `tol = 1e-10`, per unit,
`scripts/global_bound/benchmark_enwl.jl`; the last two rows were measured on
2026-12-10 in one process, in both scenarios, while another job used one core
of the machine, so they are indicative:

| model | variables | NLP solve | estimate | verified |
|---|---|---|---|---|
| radial3, fourwire2 | 32–44 | ~0.01 s | ~1 ms | 1–20 ms |
| ENWL reduced 23_3 | 92 | < 0.01 s | < 0.01 s | ~0.06 s |
| ENWL reduced, five feeders | 1,106–9,374 | 0.09–2.0 s | 0.26–2.7 s | — |
| ENWL reduced `Network_8_Feeder_2` (largest) | 9,374 | 1.2–2.0 s | 0.6–0.8 s | — |

The full-space stage was measured on 2026-12-14 on one machine (12 BLAS
threads, other jobs running, so times are indicative), with Ipopt at
`tol = 1e-10` and the basis elimination (`full_space = :never`) as the
comparison:

| model | variables | basis elimination | with the stage (`:auto`) |
|---|---|---|---|
| ENWL reduced `Network_8_Feeder_2`, base | 9,374 | gap 1.7·10⁻⁶, 2.5 s | gap 1.7·10⁻⁶, 0.9 s (stage) |
| ENWL reduced `Network_8_Feeder_2`, doubled DER | 9,374 | gap 4.9, 1.7 s | gap 4.9, 6.6 s (stage refuses, basis result) |
| 3,410-bus MV/LV feeder, loads and generators only | 57,254 | gap 5.9·10⁻⁴, 145 s | gap 1.2·10⁻⁸, 9 s (stage) |
| LV network, loads only | 171,846 | refuses (58 GiB workspace) | gap 3.2·10⁻⁶, 120 s (stage) |
| 3,410-bus MV/LV feeder with PV and free taps | 59,616 | objective box bound, `I.GLOBAL.NEGATIVE_CURVATURE` | the same result; the stage adds about 75 s before it gives up |

Gaps are relative to the candidate objective; times are the bound alone,
without the snapshot and the box. With `full_space = :always` the stage also
ran on the twelve ENWL reduced feeders below `dense_limit`, in both scenarios
of `scripts/global_bound/benchmark_enwl.jl`: where it gave the result (22 of
24) its gap agreed with the basis elimination's to within 3·10⁻⁶ of the
candidate. The last row was measured before the stage's rule that stops the
weight trials on persistent negative curvature was added.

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

On a model with more than `dense_limit` (4000) affine equalities the estimate
first tries its full-space stage (`full_space = :auto`; `:always` and
`:never` override). The stage needs no basis of the equalities. It adds to
the Lagrangian a penalty ``\tfrac{\sigma}{2}\|\hat A x - \hat b\|^2``, which is
zero at every feasible point, and factorizes the penalized Hessian by a
sparse Cholesky on all coordinates except a kept set of boxed ones: those
whose pivot is not safely positive. The kept coordinates get the eigenvalue
penalty over their box, as the free coordinates of the basis elimination do.
The solves enter the bound only through residuals that are computed and
charged, so their accuracy affects the tightness, not the validity; the
result rests on the positive definiteness test of the factored block, a
Cholesky of the scaled block shifted by 10⁻⁹ with allowances for its
rounding, and is an estimate like the rest of this method. One rounding term
of the kept block, a product with the residual of the solves, is estimated
from its computed parts with a safety factor of 3 instead of bounded; its
worst-case bound, which is orders of magnitude larger on the models measured,
is reported next to the estimate in
`diagnostics["full_space"]["kept_block_rounding"]`. The penalty weight
``\sigma`` is tried in decades from 10² to 10⁸ times the largest entry of the
Lagrangian Hessian, the largest bound is kept, and the trials stop at a bound
within 10⁻⁴ (relative) of the candidate, or when the kept block keeps its
negative curvature over two consecutive weights. The stage gives a
bound where the Lagrangian is convex on the affine set apart from flat boxed
coordinates. Where the penalized Hessian has negative eigenvalues (counted
by an LDLᵀ of the matrix shifted by 10⁻⁶ on unit-diagonal scale) the kept
coordinates would have negative curvature, which the stage would charge
without the boxes of the factored coordinates: it refuses, and the basis
elimination below runs instead (`diagnostics["full_space"]` keeps the
reason). The basis elimination also
runs when the stage's bound is more than 10⁻⁴ (relative) below the candidate:
both bounds are valid, and the larger one is returned
(`diagnostics["full_space"]["basis_path"]` says which).

The basis elimination uses a dense approximate inverse up to `dense_limit` and a
sparse LU beyond it. The sparse path bounds the elimination error in two
ways. The comparison-matrix bound is componentwise and holds for the computed
factors, but it ignores cancellation in the triangular solves and grows with
the length of the elimination chains: on two 3,410-bus MV/LV models (basic
blocks of about 54,000 rows) it exceeded its limit of 1 by factors of 6·10⁴
and 5·10⁶. The second is an estimate of ``\| |B^{-1}|\, s \|_\infty`` from a
few solves with the factors (the block 1-norm estimator of Higham and
Tisseur with four columns, applied to the forward-error estimate of LAPACK's
`xGERFS`), multiplied by 3 and used for every component. Four columns and
not one: the one-column estimator (Hager's method) starts from the uniform
vector, and on a matrix where that leaves many entries zero up to rounding
its result depends on the sign rounding gives them (1 or 134, for a norm of
134, on the band triangle of the tests, differing between platforms). It is not a proof: the estimator returns a lower bound on
the norm that is usually, not always, within that factor. It is used only
when one step of iterative refinement changes the solves by less than 10⁻⁴
relative (about 5·10⁻¹⁵ on those two models). Where both pass, each
component takes the smaller value; where both refuse, the result is
`W.GLOBAL.BASIS_UNVERIFIED`. `max_basic_size` and
`max_workspace_bytes` refuse models whose basic block or dense workspace is
too large, before anything large is allocated.

## Findings

| Code | When |
|---|---|
| `E.GLOBAL.PROVEN_INFEASIBLE` | The stored model has no feasible point (impossible bounds, or contradictory equalities found exactly). |
| `I.GLOBAL.NOT_APPLICABLE` | The model is outside the supported domain. |
| `W.GLOBAL.UNBOXED_COORDINATE` | A free coordinate has no finite bound valid for every feasible point, and its curvature block could not be accepted without one. |
| `W.GLOBAL.BASIS_UNVERIFIED` | The basic block failed its invertibility test, or the basic block or workspace exceeds its limit. For dependent basic columns the detail names the unselected rows and the columns that entered the basis on a small pivot. |
| `W.GLOBAL.BOUND_NOT_FINITE` | A term of the bound is not finite. |
| `W.GLOBAL.VERIFIED_TOO_LARGE` | The verified path was requested above `max_variables`. |
| `W.GLOBAL.CURVATURE_UNVERIFIED` | No positive-definite shift was proved exactly (expected only with `shift_attempts = 0`). |
| `W.GLOBAL.NO_CANDIDATE` | The model has no primal values. |
| `W.GLOBAL.DUALS_UNAVAILABLE` | Zero multipliers were used, or non-finite duals were replaced by zero. |
| `I.GLOBAL.NEGATIVE_CURVATURE` | The reduced Lagrangian Hessian has negative curvature. |
| `I.GLOBAL.CANDIDATE_NOT_CONVERGED` | The solver did not report a locally optimal status. |

See the [Finding-code reference](findings.md#GLOBAL-—-global-lower-bounds),
and, for the evidence behind these methods, the records
`global-bound-closed-form`, `global-bound-gurobi` and `global-bound-verified`
in [Verification methods & evidence](validation.md). They compare the bounds
with closed-form optima and with independent Gurobi global bounds.

## Reference

```@docs
BMOPFTools.bound_opf_global_optimum
BMOPFTools.OpfGlobalBound
BMOPFTools.global_bound_to_dict
```

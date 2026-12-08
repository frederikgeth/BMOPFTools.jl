# [Global lower bounds](@id global-bounds)

!!! warning "Experimental, not exported"
    These functions are held out of the public API (issue #590 review). The
    default lower bound is a numerical **estimate** (`rigor = :estimate`): the
    derivation is valid in exact arithmetic, but the Float64 evaluation is not
    a verified enclosure. `method = :verified` gives a verified bound on small
    models (exact rational arithmetic, see below). Reach the functions as
    `BMOPFTools.name`.

## How good is the local optimum?

Ipopt returns a *local* optimum of the nonconvex OPF. Nothing in its status
says whether a different feasible operating point is cheaper.
[`BMOPFTools.bound_opf_global_optimum`](@ref) estimates that with a number: a
lower bound on the objective of **every** feasible point, computed from the
solver's own point and multipliers, with no extra optimization solve. When
the estimate meets the candidate's objective, it is evidence that no feasible
point does much better than the candidate's objective.

**Prerequisites:** [Optimal power flow](opf.md) and the staged API in
[Extending the OPF model](differentiable_extensions.md).

## Usage

```julia
using BMOPFTools, JuMP, Ipopt

ctx = build_opf_model(net)
optimize_opf!(ctx)
b = BMOPFTools.bound_opf_global_optimum(ctx)

b.status                  # :bounded, :inapplicable or :indeterminate
b.rigor                   # :estimate (or :verified with method=:verified)
b.lower_bound             # objective units (currency/h for the default cost)
b.candidate_objective     # the solver's point, recomputed from the model
b.candidate_gap           # candidate_objective − lower_bound
b.min_reduced_eigenvalue  # ≥ 0 (to rounding) ⇒ the bound is expected tight
b.findings                # GLOBAL Finding codes
BMOPFTools.global_bound_to_dict(b)   # JSON-ready; unavailable numbers are `nothing`
```

The model must still be live: call the bound after the solve on the staged
context. The result dictionary of [`solve_opf`](@ref) does not keep the JuMP
model.

## What the bound is

For a minimization and multipliers ``y`` with the sign JuMP uses (nonnegative
on a lower side, nonpositive on an upper side, free on an equality), every
feasible point ``x`` satisfies

```math
f(x) \;\ge\; L(x) = f(x) - \sum_i y_i\,\bigl(g_i(x) - b_i\bigr).
```

This is weak duality, and it holds for **any** sign-valid ``y``: the solver's
duals only make it tight. The OPF is a quadratically constrained program, so
``L`` is a quadratic function. Its minimum over the affine equalities of the
model (kept exactly) and over a box that holds for every feasible point is the
lower bound. Writing the feasible affine set as ``x = x_0 + Z w``, the bound
subtracts from ``L(x_0)``:

- the reduced gradient ``\|Z^\top \nabla L(x_0)\|`` times the radius of the
  box in ``w``, which is near zero at a converged KKT point;
- a curvature penalty ``\tfrac12 \max(0, -\lambda_{\min}(Z^\top H Z))\,R_w^2``,
  zero when the reduced Lagrangian Hessian is positive semidefinite;
- margins for the inexact affine elimination and for floating-point rounding.

When the reduced Hessian is positive semidefinite and the solver converged,
the bound is tight against the candidate's objective. That is a sufficient
condition for global optimality of the kind used by Molzahn, Lesieutre and
DeMarco. Where the Hessian has genuine negative curvature, the bound stays
valid but loosens; `I.GLOBAL.NEGATIVE_CURVATURE` reports it.

### The box

The radius ``R_w`` needs a finite bound on every coordinate the elimination
leaves free. The box is built only from what the stored model implies:

1. explicit variable bounds and fixings;
2. quadratic limit rows (voltage and current magnitude caps) whose stored
   quadratic form is proved, in exact rational arithmetic, to be a sum of
   squares; a nearly-semidefinite form is refused;
3. device-coil power rows. When the stored P and Q rows satisfy
   ``P^2 + Q^2 = |V|^2 |I|^2`` coefficient for coefficient, bounded P and Q
   together with a voltage floor (a matching `>=` row, or fixed source
   voltages) bound the coil current by ``S_{\max}/|V|_{\min}``;
4. interval propagation through the affine rows (line equations, Kirchhoff's
   current law), widened for rounding.

A variable that occurs in a single affine equality and nowhere else, such as
an earth current, is eliminated with its row. That is an exact projection.

When a free coordinate still has no finite bound, the result is
`:indeterminate` and `diagnostics["unboxed_nonbasic"]` names it. This is
usually a property of the data, not a gap in the proof. Two generators on
one bus with no reactive-power limits, or a generator with no reactive limit
in parallel with the voltage source, can exchange unlimited reactive current
at no cost. Add the limits the equipment really has.

## Reading the result

| Field | Meaning |
|---|---|
| `lower_bound` | Estimate of a value no feasible point goes below (the exact derivation is valid; its Float64 evaluation is not a verified enclosure). |
| `candidate_gap` | How far the candidate's objective is above the bound. |
| `candidate_gap_relative` | The same, divided by `|candidate_objective|`. |
| `min_reduced_eigenvalue` | Curvature of the Lagrangian on the feasible directions; clearly negative values explain a loose bound. |
| `terms` | The margins that make up the gap, in objective units. |
| `diagnostics["max_candidate_violation"]` | Largest violation of any row at the candidate, normalized by the row's gradient over the variables not pinned by a fixing row. A diagnostic, not evidence of feasibility. |

!!! warning "A small gap is not a certificate"
    The lower bound is valid whatever the candidate is. The **candidate** is
    only feasible to the solver's tolerance. A small `candidate_gap` therefore
    says that nothing feasible is much cheaper than the candidate's
    objective; it does not say that the candidate is feasible. Minimize ``x``
    over ``0 \le x \le 1`` with ``\epsilon x \ge \epsilon``: the true optimum
    is 1, and at the infeasible point ``x = 0`` the residual is only
    ``\epsilon`` while the bound is 0, so the gap is zero. Read the gap
    together with the candidate's violation, and use
    [`profile_solution`](@ref) on the result.

## The verified reference path

`BMOPFTools.bound_opf_global_optimum(ctx; method=:verified)` proves its bound
in exact rational arithmetic on the stored coefficients, multipliers and
candidate, and rounds outward where it leaves the rationals:

1. **Box:** explicit bounds; exact sum-of-squares proofs of quadratic limit
   rows (square roots rounded up); the coil-power implication on exact
   intervals; interval propagation in rational arithmetic, each new side
   rounded outward.
2. **Lagrangian:** assembled exactly from the sign-projected multipliers.
3. **Affine equalities:** reduced row echelon form over the rationals.
   Feasible points are exactly ``x = x_0 + Z w``, so there is no elimination
   error; inconsistent rows prove the model infeasible (lower bound ``+\infty``).
4. **Curvature:** for each exactly decoupled block of
   ``M = Z^\top H Z``, a shift ``\sigma \ge 0`` is proposed numerically to
   maximize ``c - \tfrac12 g^\top (M+\sigma I)^{-1} g - \tfrac12\sigma R^2``,
   the dual of the trust-region subproblem over the box's ball, and then
   **proved** by an exact LDLᵀ of ``M + \sigma I`` with positive pivots. The
   bound is evaluated exactly.
5. **Rounding:** the rational sum is rounded down once.

Floating point only proposes the shift; it never enters the bound. The cost
grows quickly with size, so the path is limited to `max_variables` (200 by
default). It is the reference the Float64 estimate is checked against: on the
global-optimality test cases the estimate, dense and sparse, agrees with it
within the gap tolerance, and both agree with the independent Gurobi bounds.

## Closing the bracket

[`BMOPFTools.assess_opf_global_optimality`](@ref) adds an upper bound from an
exactly feasible witness point and reports the bracket:

```julia
br = BMOPFTools.assess_opf_global_optimality(ctx)        # witness: the candidate
br.status       # :closed (verified bound), :closed_estimate, :open, ...
br.lower_bound, br.upper_bound, br.gap, br.tolerance
br.witness["feasible_exactly"], br.witness["rows_violated"]
BMOPFTools.optimality_bracket_to_dict(br)

# A repaired or reconstructed point, by variable or variable name:
br = BMOPFTools.assess_opf_global_optimality(ctx; witness=Dict("vr_b3_1" => 1.02))
```

Every stored row and the objective are evaluated at the witness **exactly**:
a Float64 point and Float64 coefficients are rational numbers. Each violation
is divided by the row's gradient norm at the point, taken over the variables
that are not pinned by a fixing row. This gives a scale-invariant, first-order
distance to the row's surface in the coordinates that can move. A large
coefficient on a pinned variable, such as a grounding admittance on a neutral
fixed at zero, therefore cannot hide a real current imbalance. The ``\epsilon x
\ge \epsilon`` example then has normalized violation 1 at ``x = 0``,
whatever ``\epsilon`` is.

Normalized violations are **diagnostics**. They cannot prove that a feasible
point is nearby, because rows can conflict jointly. With ``-1 \le x \le 0``,
``0 \le y \le 1`` and ``x + 2^{-60} y \ge 2^{-60}``, the point ``x = y = 0``
violates the last row by a normalized ``10^{-18}``, yet the only feasible point
is ``x = 0, y = 1``. Minimizing ``y^2`` there has optimum 1, not 0. The witness
therefore gives an upper bound only when it satisfies **every** row exactly.
The bracket is `:closed_estimate` when that bound is within
`max(gap_atol, gap_rtol·|upper|)` of the lower-bound estimate, and `:closed`
when the lower bound is verified (`method = :verified`, passed through to the
bound). `:closed` then proves that the witness is globally optimal to the
tolerance for the stored model.

A witness that violates a row is **repaired** by default. Minimum-norm
Gauss-Newton steps project it onto the stored rows, holding pinned variables
and pulling violated inequalities inside their bounds by `repair_margin`. The
projection becomes the witness only if it satisfies every row exactly; otherwise
`br.witness["repair"]` records what it reached, as a diagnostic. The model is
never changed or re-solved. Pass `repair=false` to judge the witness as given.

A floating-point solver point rarely satisfies equalities exactly, so on real
OPF models the bracket is usually `:open`, with the candidate's exactly
evaluated objective and residuals reported. A verified feasible upper bound
(an enclosure proving that a feasible point exists, e.g. interval Newton on
the power-flow equations) is a separate milestone.

### Rigor

`rigor = :estimate`. The derivation is exact for the stored coefficients. The
Float64 evaluation adds allowances for rounding and underflow in assembly,
products and norms (``\gamma_n = n\,\epsilon`` terms plus an underflow term
per product), an approximate-inverse residual test for the basic block, and
Weyl's inequality for the curvature. The eigensolver's own error is covered
only by a heuristic allowance, and nothing is outward-rounded. The value is
therefore a numerical estimate: use it as a diagnostic of solution quality,
not as a guarantee.

## Applicability

Supported: the default OPF model, meaning a continuous minimization with an
affine or quadratic objective, affine and quadratic rows, variable bounds and
fixings, and affine vector rows in `Zeros`. Refused (`:inapplicable`,
`I.GLOBAL.NOT_APPLICABLE`): nonlinear rows such as smooth Volt-var and
Volt-watt droop, integer variables, parameters, and maximization. A
`model_hook!` row of a supported type is included like any other.

Basic blocks up to `dense_limit` (4000 by default) use a dense approximate
inverse, which gives componentwise error bounds; larger ones use the sparse LU
with a comparison-matrix bound on the inverse norm. `max_basic_size` and
`max_workspace_bytes` refuse models whose basic block or estimated dense
workspace is larger, before anything large is allocated. Where the curvature is negative,
`diagnostics["negative_curvature_direction"]` names the variables that
dominate the most negative direction.

## Findings

| Code | When |
|---|---|
| `I.GLOBAL.NOT_APPLICABLE` | The model is outside the supported domain. |
| `W.GLOBAL.UNBOXED_COORDINATE` | A free coordinate has no finite bound valid for every feasible point. |
| `W.GLOBAL.BASIS_UNVERIFIED` | The basic block failed its invertibility test, or the basic block or workspace exceeds its limit. |
| `W.GLOBAL.BOUND_NOT_FINITE` | A term of the bound is not finite (overflowing multipliers or radius). |
| `W.GLOBAL.VERIFIED_TOO_LARGE` | The verified path was requested above `max_variables`. |
| `W.GLOBAL.CURVATURE_UNVERIFIED` | No positive-definite shift could be proved exactly. |
| `W.GLOBAL.NO_CANDIDATE` | The model has no primal values. |
| `W.GLOBAL.DUALS_UNAVAILABLE` | Zero multipliers were used. |
| `I.GLOBAL.NEGATIVE_CURVATURE` | The reduced Lagrangian Hessian has negative curvature. |
| `I.GLOBAL.CANDIDATE_NOT_CONVERGED` | The solver did not report a locally optimal status. |
| `W.GLOBAL.WITNESS_INFEASIBLE` | The witness (after any repair) does not satisfy every row exactly. |
| `I.GLOBAL.WITNESS_REPAIRED` | The witness was projected onto the rows and the projection satisfies every row exactly. |
| `W.GLOBAL.WITNESS_UNCHECKED` | Refused content prevents an exact witness check. |
| `I.GLOBAL.BRACKET_OPEN` | The bracket is wider than the tolerance. |
| `E.GLOBAL.CROSSED_BOUNDS` | An exactly feasible witness's objective is below the lower-bound estimate beyond the tolerance. |

See the [Finding-code reference](findings.md#GLOBAL-—-global-lower-bounds).

## Reference

```@docs
BMOPFTools.bound_opf_global_optimum
BMOPFTools.OpfGlobalBound
BMOPFTools.global_bound_to_dict
BMOPFTools.assess_opf_global_optimality
BMOPFTools.OpfOptimalityBracket
BMOPFTools.optimality_bracket_to_dict
```

# [Global lower bounds](@id global-bounds)

## How good is the local optimum?

Ipopt returns a *local* optimum of the nonconvex OPF. Nothing in its status
says whether a different feasible operating point is cheaper.
[`bound_opf_global_optimum`](@ref) answers that question with a number: a
lower bound on the objective of **every** feasible point, computed from the
solver's own point and multipliers, with no extra optimization solve. When
the bound meets the candidate's objective, no feasible point can do better
than the candidate's objective, beyond the reported gap.

**Prerequisites:** [Optimal power flow](opf.md) and the staged API in
[Extending the OPF model](differentiable_extensions.md).

## Usage

```julia
using BMOPFTools, JuMP, Ipopt

ctx = build_opf_model(net)
optimize_opf!(ctx)
b = bound_opf_global_optimum(ctx)

b.status                  # :bounded, :inapplicable or :indeterminate
b.lower_bound             # objective units (currency/h for the default cost)
b.candidate_objective     # the solver's point, recomputed from the model
b.candidate_gap           # candidate_objective − lower_bound
b.min_reduced_eigenvalue  # ≥ 0 (to rounding) ⇒ the bound is expected tight
b.findings                # GLOBAL Finding codes
global_bound_to_dict(b)   # JSON-ready; unavailable numbers are `nothing`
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
| `lower_bound` | No feasible point has a lower objective (in exact arithmetic, for the stored model). |
| `candidate_gap` | How far the candidate's objective is above the bound. |
| `candidate_gap_relative` | The same, divided by `|candidate_objective|`. |
| `min_reduced_eigenvalue` | Curvature of the Lagrangian on the feasible directions; clearly negative values explain a loose bound. |
| `terms` | The margins that make up the gap, in objective units. |
| `diagnostics["max_candidate_violation"]` | Largest violation of any row at the candidate, normalized by the row's coefficient magnitude, so that a row scaled by a tiny factor does not hide a violation. |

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

## Closing the bracket

[`assess_opf_global_optimality`](@ref) adds an upper bound from a witness
point and reports the bracket:

```julia
br = assess_opf_global_optimality(ctx)                  # witness: the candidate
br.status                     # :closed, :open, :inapplicable or :indeterminate
br.lower_bound, br.upper_bound, br.gap, br.tolerance
br.witness["max_normalized_violation"]
optimality_bracket_to_dict(br)

# A repaired or reconstructed point, by variable or variable name:
br = assess_opf_global_optimality(ctx; witness=Dict("vr_b3_1" => 1.02))
```

Every stored row and the objective are evaluated at the witness **exactly**:
a Float64 point and Float64 coefficients are rational numbers. Each violation
is divided by the row's gradient norm at the point, taken over the variables
that are not pinned by a fixing row. This gives a scale-invariant, first-order
distance to the row's surface in the coordinates that can move. A large
coefficient on a pinned variable, such as a grounding admittance on a neutral
fixed at zero, therefore cannot hide a real current imbalance. The ``\epsilon x
\ge \epsilon`` example then has normalized violation 1 at ``x = 0``,
whatever ``\epsilon`` is. The witness gives an upper bound only when every
normalized violation is at most `feasibility_tolerance` (`1e-8` by default).
The bracket is `:closed` when the gap is within
`max(gap_atol, gap_rtol·|upper|)`.

A witness that misses the tolerance (a loosely converged candidate, or a
power-flow point mapped onto the model) is **repaired** by default. Minimum-norm
Gauss-Newton steps project it onto the stored rows, pulling active
inequalities inside their bounds by `repair_margin`. The projection becomes the
witness only if it passes the same exact check. The model is never changed or
re-solved, and `br.witness["repair"]` records what moved and how the objective
changed. Pass `repair=false` to judge the witness as given.

A floating-point point satisfies equalities only to rounding, so the witness
is feasible to the tolerance and not exactly. `:closed` therefore says:
within the tolerances, no feasible operating point is cheaper than this one.
That is strong evidence of global optimality, not a verified certificate.

### Rigor

`rigor = :rounding_aware`. The derivation is exact for the stored
coefficients. Floating-point rounding in assembly, products, norms, the
inverse of the basic block and the eigenvalue is covered by standard error
bounds (``\gamma_n = n\,\epsilon`` terms, an approximate-inverse residual
test, Weyl's inequality). It is not covered by verified interval arithmetic.
The bound is therefore strong evidence about solution quality, not a verified
certificate.

## Applicability

Supported: the default OPF model, meaning a continuous minimization with an
affine or quadratic objective, affine and quadratic rows, variable bounds and
fixings, and affine vector rows in `Zeros`. Refused (`:inapplicable`,
`I.GLOBAL.NOT_APPLICABLE`): nonlinear rows such as smooth Volt-var and
Volt-watt droop, integer variables, parameters, and maximization. A
`model_hook!` row of a supported type is included like any other.

Basic blocks up to `dense_limit` (4000 by default) use a dense approximate
inverse, which gives componentwise error bounds; larger ones use the sparse LU
with a comparison-matrix bound on the inverse norm. `max_basic_size` refuses
larger models outright. Where the curvature is negative,
`diagnostics["negative_curvature_direction"]` names the variables that
dominate the most negative direction.

## Findings

| Code | When |
|---|---|
| `I.GLOBAL.NOT_APPLICABLE` | The model is outside the supported domain. |
| `W.GLOBAL.UNBOXED_COORDINATE` | A free coordinate has no finite bound valid for every feasible point. |
| `W.GLOBAL.BASIS_UNVERIFIED` | The basic block failed its invertibility test or exceeds `max_basic_size`. |
| `W.GLOBAL.BOUND_NOT_FINITE` | A term of the bound is not finite (overflowing multipliers or radius). |
| `W.GLOBAL.NO_CANDIDATE` | The model has no primal values. |
| `W.GLOBAL.DUALS_UNAVAILABLE` | Zero multipliers were used. |
| `I.GLOBAL.NEGATIVE_CURVATURE` | The reduced Lagrangian Hessian has negative curvature. |
| `I.GLOBAL.CANDIDATE_NOT_CONVERGED` | The solver did not report a locally optimal status. |
| `W.GLOBAL.WITNESS_INFEASIBLE` | The witness (after any repair) violates a row beyond the feasibility tolerance. |
| `I.GLOBAL.WITNESS_REPAIRED` | The witness was projected onto the rows and the projection passed the check. |
| `W.GLOBAL.WITNESS_UNCHECKED` | Refused content prevents an exact witness check. |
| `I.GLOBAL.BRACKET_OPEN` | The bracket is wider than the tolerance. |
| `E.GLOBAL.CROSSED_BOUNDS` | The witness's objective is below the lower bound beyond the tolerance. |

See the [Finding-code reference](findings.md#GLOBAL-—-global-lower-bounds).

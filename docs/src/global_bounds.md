# [Global lower bounds](@id global-bounds)

!!! warning "Experimental, not exported"
    These functions are held out of the public API while the method is under
    review (issue #590). The default lower bound is a numerical **estimate**
    (`rigor = :estimate`). `method = :verified` gives a lower bound **proved**
    in exact arithmetic for small models (`rigor = :verified`). Reach the
    functions as `BMOPFTools.name`. A worked example is in the tutorial
    [Is the local optimum global?](tutorial_global_bounds.md).

## The question

A nonlinear solver such as Ipopt returns a *local* optimum of the nonconvex
multiconductor OPF. Its `LOCALLY_SOLVED` status reports that approximate
first-order conditions hold at its tolerances; it says nothing about whether a
different feasible operating point is cheaper. AC OPF problems can have
several local optima ([ref. 36](references.md#refs)), so the question is real.

This page describes how BMOPFTools turns **one local solve** into evidence
about the **global** optimum, without solving a relaxation or running a global
solver:

- a **lower bound** on the objective of every feasible point, from the local
  solution and its multipliers (weak duality);
- an **upper bound** from a point that is checked to be feasible;
- the **bracket** between them. When it closes against a *verified* lower
  bound (status `:closed`), the point is globally optimal to the bracket's
  tolerance for the stored model. Closing against a lower-bound estimate
  (`:closed_estimate`) is evidence, not a proof.

## Related work

The ingredients are established. The sufficient condition of Molzahn,
Lesieutre and DeMarco ([ref. 30](references.md#refs); MATPOWER's
`testGlobalOpt`, [ref. 49](references.md#refs)) tests a candidate with the
local solver's multipliers. Safe bounds from approximate duals pay for the
dual's defects with bounds on the primal variables
([ref. 38](references.md#refs), [ref. 39](references.md#refs)); the curvature
penalty here, an eigenvalue times a squared radius, is that mechanism. The
shifted bound is trust-region duality ([ref. 40](references.md#refs),
[ref. 41](references.md#refs)), and the box is feasibility-based bounds
tightening ([ref. 44](references.md#refs)). Further related work on global
optimality of OPF and on rigorous bounds is listed in the bibliography
(refs. 32–35, 37, 42, 46). How this method is positioned against that
literature is a scientific claim, which the multi-graph book owns, not this
package.

**What the bound is computed on.** The **stamped** explicit-neutral
current-voltage OPF, the model the engine actually solves, with four
properties:

- the affine circuit equations (Ohm's and Kirchhoff's laws) are kept exactly
  as an affine subspace instead of being dualized;
- the box is derived from the **stored** rows, including an implication for
  device coil currents;
- weakly bounded coordinates (neutrals, earth currents, unrated generators)
  are handled explicitly;
- an exact reference path proves the bound for small models.

## The lower bound

### Weak duality

Write the OPF as a quadratically constrained program: minimize ``f(x)``
subject to ``\ell_i \le g_i(x) \le u_i``, with ``f`` and every ``g_i``
quadratic. For multipliers ``y_i`` with the sign JuMP uses (nonnegative on a
lower side, nonpositive on an upper side, free on an equality) and the side
``b_i`` that sign selects, every feasible point satisfies

```math
f(x) \;\ge\; L(x) \;=\; f(x) - \sum_i y_i\,\bigl(g_i(x) - b_i\bigr),
```

because each subtracted term is nonnegative on the feasible set
([ref. 48](references.md#refs)). This holds for **any** sign-valid ``y``. The
solver's multipliers only make the bound tight; wrong-signed ones are
projected to zero. ``L`` is a quadratic function, so

```math
\mathrm{OPT} \;\ge\; \min_{x \in \mathcal{A} \cap \mathcal{B}} L(x),
```

where ``\mathcal{A}`` is the affine subspace of the equality rows, kept
exactly, and ``\mathcal{B}`` is a box that contains every feasible point.

### Affine elimination

The affine equalities are written as ``x = x_0 + Z w``. Here ``w`` collects
the free (nonbasic) coordinates, ``x_0`` keeps the candidate's free
coordinates, and ``Z`` solves for the basic ones. On ``\mathcal{A}``,

```math
L(x_0 + Zw) = c + g^\top w + \tfrac12\, w^\top M w,
\qquad g = Z^\top \nabla L(x_0),\quad M = Z^\top \nabla^2 L\, Z .
```

At a converged KKT point, the reduced gradient ``g`` is close to zero, and
``c = L(x_0)`` differs from the candidate's objective only by complementarity.
The box gives ``|w_k| \le \rho_k`` for every free coordinate, hence
``\|w\| \le R``.

### Curvature

If ``M`` is positive semidefinite, ``L`` is convex on the feasible directions
and the curvature costs nothing. Convexity alone does not make the bound
tight against the candidate's objective: that also needs the candidate to be
feasible, stationary (``g`` close to zero) and complementary (``c`` close to
the candidate's objective). When all of these hold, the minimum of the reduced
Lagrangian equals the candidate's objective, which is the situation the
sufficient condition of [ref. 30](references.md#refs) detects.

That is a statement about the exact minimum. The number the code returns can
still lie below it when ``M`` is positive semidefinite but **singular**. The
verified path proves a strictly positive definite ``M + S``, so it needs a
small shift even then, and pays ``\tfrac12 \sum_i S_i \rho_i^2`` on the box
radius; the estimate pays its eigenvalue allowance on ``R^2`` in the same way.
With a large radius this is visible: for ``\min (x-y)^2`` over
``[-10^8, 10^8]^2``, anchored at the optimum with zero multipliers, the
optimum is 0 and the verified bound is about −40,000. The bound is valid; it
is not tight. Tight limits on the free coordinates keep this margin small.

When ``M`` has negative curvature, it must be paid for with the radius. Two
treatments are used:

- **Eigenvalue penalty** (the estimate):
  ``\min_{0\le t\le R}\bigl(-\|g\|\,t + \tfrac12\lambda_{\min}(M)\,t^2\bigr)``,
  the mechanism of [ref. 39](references.md#refs).
- **Shifted bound** (the verified path): for any diagonal ``S \succeq 0``
  with ``M + S \succ 0``,
  ```math
  c + g^\top w + \tfrac12 w^\top M w \;\ge\;
  c - \tfrac12\, g^\top (M+S)^{-1} g - \tfrac12 \sum_i S_i\,\rho_i^2
  \qquad \text{for all } |w_i| \le \rho_i .
  ```
  With ``S = \sigma I`` this is the dual of the trust-region subproblem over
  the ball ``\|w\| \le R``, which is exact for the optimal ``\sigma``
  ([ref. 40](references.md#refs), [ref. 41](references.md#refs)). At that
  ``\sigma`` it is never weaker than the eigenvalue penalty, since
  ``g^\top w \ge -\|g\|\|w\|`` and
  ``w^\top M w \ge \lambda_{\min}\|w\|^2``. The code proposes the shift
  numerically, once uniform and once scaled by each coordinate's radius, proves
  each proposal exactly, and keeps the larger bound. The proposal is not the
  exact optimum, so the proved bound can also be slightly looser than the
  estimate: for ``\min -x^2`` over ``[-1, 1]`` anchored at 0, the verified
  bound is −1.000000000001 and the estimate −1.0000000000000082. On the
  negatively curved example of the tutorial it is tighter (−61.7 against
  −80.5 \$/h).

Both are applied per **decoupled block** of ``M``, each block with its own
radius, so that a negatively curved block does not charge its curvature to
the radius of the whole network.

### The box

The radius needs a finite bound on every free coordinate. The box is built
only from what the stored model implies:

1. explicit variable bounds and fixings;
2. quadratic limit rows (voltage and current caps). The stored quadratic form
   is proved, in exact rational arithmetic, to be a sum of squares of linear
   forms; a nearly semidefinite form is refused. Rounded coefficients can turn
   an intended ``|x + a y| \le 1`` into an indefinite stored form;
3. device-coil power rows. When the stored ``P`` and ``Q`` rows satisfy
   ``P^2 + Q^2 = |V|^2 |I|^2`` coefficient for coefficient, bounded ``P`` and
   ``Q`` together with a voltage floor (a matching `>=` row, or fixed source
   voltages) bound the coil current by ``S_{\max}/|V|_{\min}``;
4. interval propagation through the affine rows
   ([ref. 44](references.md#refs)).

A variable that occurs in a single affine equality and nowhere else, such as
an earth current, is eliminated with its row; that is an exact projection.
Rows are read strictly at intake: only −Inf as a lower side and +Inf as an
upper side mean "absent". A row with a lower side of +Inf, an upper side of
−Inf, or a lower side above its upper side admits no point. Such a row proves
the model infeasible (status `:infeasible`, `E.GLOBAL.PROVEN_INFEASIBLE`)
instead of being dropped.
When a free coordinate still has no finite bound, the result is
`:indeterminate` and `diagnostics["unboxed_nonbasic"]` names it. That is
usually a property of the data. Two generators on one bus without
reactive-power limits, or a generator without a reactive limit in parallel
with the voltage source, can exchange unlimited reactive current at no cost.

## Estimate and verified bound

|  | `method = :estimate` (default) | `method = :verified` |
|---|---|---|
| box propagation | Float64, widened by an allowance | rational, each side rounded outward |
| Lagrangian | Float64 with rounding and underflow allowances ([ref. 43](references.md#refs)) | exact rationals |
| affine elimination | sparse QR proposes the basis; LU solve; componentwise error bound (approximate inverse or comparison matrices) | exact row reduction: no error term; inconsistent rows prove infeasibility, with the combination of rows exported as exact rationals (replayable) |
| curvature | eigenvalue penalty; the eigensolver allowance is heuristic | diagonal shift ``S`` proposed on an exactly power-of-two-scaled copy (or, if that copy cannot be formed, an exact Gershgorin shift), **proved** by an exact LDLᵀ of ``M + \mathrm{diag}(S)`` with positive pivots; the bound uses componentwise radii, ``-\tfrac12 g^\top (M+S)^{-1} g - \tfrac12 \sum_i S_i \rho_i^2`` |
| result | estimate of a lower bound | lower bound on the optimum of the stored model, rounded down once |
| scale | 113,000 variables in 7.4 s (ENWL) | small models (`max_variables = 200` by default) |

The estimate's derivation is valid in exact arithmetic. Its Float64 evaluation
is not an outward-rounded enclosure, which is why it is labeled an estimate.
Reviews of this work found two counterexamples, both from underflow: a
Lagrangian coefficient that underflowed to zero received no allowance, and a
product that underflowed in the box propagation cut a feasible point off.
Both are fixed and kept as regressions. Allowances of this kind are not a
proof that no such case is left, and the eigensolver's own error relies on a
heuristic allowance. The verified path is the
reference the estimate is checked against: on the engine test cases, whose
reduced Hessian is positive semidefinite, the two agree within the gap
tolerance. Under negative curvature they differ. On the tutorial's example
the verified bound is the tighter of the two; that is measured there, not
guaranteed (see Curvature above).

## Upper bounds and the bracket

A lower bound alone says how much better than the candidate's objective a
feasible point *could* be. To prove that the candidate *is* good, a feasible
point with that objective is needed.

**Only exact feasibility counts.** Small row-by-row residuals do not prove
that a feasible point is nearby, because rows can conflict jointly. With
``-1 \le x \le 0``, ``0 \le y \le 1`` and ``x + 2^{-60} y \ge 2^{-60}``, the
point ``x = y = 0`` violates the last row by a normalized ``10^{-18}``. Yet
the only feasible point is ``x = 0, y = 1``, and ``\min y^2`` has optimum 1,
not 0. [`BMOPFTools.assess_opf_global_optimality`](@ref) therefore evaluates
every stored row at the witness in exact rational arithmetic, and takes the
witness's objective as an upper bound only if **every** row holds exactly.

A floating-point solver point rarely satisfies equalities exactly, so on real
OPF models the candidate usually gives no upper bound. Its exactly evaluated
objective and residuals are then reported as diagnostics, and the bracket is
`:open`. With `repair=true`, a witness that violates a row is projected onto
the rows: minimum-norm Gauss–Newton steps, with fixed variables held. The
projection is used only if it is exactly feasible, and its settings
(`repair_margin`, `repair_target`) never decide acceptance. The result's
`point` is the point the report is about (the repaired one when a repair was
accepted), so a reported upper bound can be checked against it. Proving that a feasible point exists near
the candidate is the planned next milestone: an interval Newton or Krawczyk
test on the equality system ([ref. 45](references.md#refs)).

The closure decision compares the exact binary-rational values of the two
bounds and of the tolerance. The reported `gap` and `tolerance` are rounded up
and down, for display. A witness with non-finite coordinates is never
accepted.

| bracket status | meaning |
|---|---|
| `:closed` | verified lower bound and an exactly feasible witness within the tolerance: the witness is globally optimal to the tolerance for the stored model |
| `:closed_estimate` | the same with the lower-bound estimate |
| `:open` | no upper bound, or a gap above the tolerance |
| `:infeasible` | the stored model is proved to have no feasible point |
| `:indeterminate`, `:inapplicable` | as for the lower bound; `:indeterminate` also for crossed bounds (`E.GLOBAL.CROSSED_BOUNDS`) and for an exactly feasible witness of a model reported infeasible (`E.GLOBAL.INFEASIBILITY_CONTRADICTED`) |

## Reading the result

| Field | Meaning |
|---|---|
| `lower_bound` | No feasible point is cheaper (`:verified`), or an estimate of that value (`:estimate`). |
| `candidate_gap` | The candidate's objective (evaluated exactly, rounded up) minus the lower bound, rounded up. The candidate is not verified feasible, so this is not a verified optimality gap. A negative gap against a verified bound proves the candidate infeasible. |
| `min_reduced_eigenvalue` | Curvature of the Lagrangian on the feasible directions. Clearly negative values explain a loose bound. |
| `terms` | The Lagrangian at the anchor, the curvature and gradient penalty, and the elimination and rounding margins, in objective units. `complementarity` is ``f(x) - L(x)`` at the solver's candidate: the multipliers times the row residuals there. `anchor_projection` is what moving the anchor from the candidate onto the affine equalities changed; it reflects the candidate's equality residuals, not the multipliers. |
| `diagnostics["negative_curvature_direction"]` | The variables that dominate the most negative direction. |

**Why a bound is loose.** There are three causes, and they can be told apart
in `terms`:

- **Complementarity:** loosely converged multipliers sit on inactive limits.
  Tight solver tolerances remove it. On ENWL feeders at Ipopt `tol = 1e-6` it
  dominates, with gaps of 0.1–7 %, against 1e-7 to 1e-5 at `tol = 1e-10`.
- **Curvature:** genuine negative curvature for the solver's multipliers.
  These multipliers then do not certify the point, and a relaxation or a
  global solver is the right next tool.
- **Radius:** a weakly bounded coordinate. Add the limits the equipment
  really has.

## Performance

The estimate costs less than the NLP solve on the largest ENWL feeder and
about as much on mid-sized ones. Measured with Ipopt at `tol = 1e-10`, per
unit, `scripts/global_bound/benchmark_enwl.jl`:

| model | variables | NLP solve | estimate | verified |
|---|---|---|---|---|
| radial3, fourwire2 | 32–44 | ~0.01 s | ~1 ms | 1–20 ms |
| ENWL reduced 23_3 | 92 | < 0.01 s | < 0.01 s | ~0.06 s |
| ENWL reduced feeders | 400–9,400 | 0.03–1.2 s | 0.01–2 s | — |
| ENWL unreduced 13_1, 2_4 | 18,000–26,000 | 1.4–12 s | 2–4 s | — |
| ENWL unreduced 8_2 | 113,000 | 27 s | 7.4 s | — |

## Applicability

Supported: the default OPF model, that is, a continuous minimization with an
affine or quadratic objective, affine and quadratic rows, variable bounds and
fixings, and affine vector rows in `Zeros`. A `model_hook!` row of a supported
type is included like any other. Refused (`:inapplicable`,
`I.GLOBAL.NOT_APPLICABLE`): nonlinear rows such as smooth Volt-var and
Volt-watt droop, integer variables, parameters, maximization, and any backend
model attribute other than the objective and its sense (an MOI `NLPBlock` set
directly on the backend adds nonlinear rows or a nonlinear objective that
JuMP's constraint lists do not show).

The estimate uses a dense approximate inverse up to `dense_limit` (4000) and a
sparse LU with comparison-matrix error bounds beyond it. `max_basic_size` and
`max_workspace_bytes` refuse models whose basic block or dense workspace is
too large, before anything large is allocated.

## Findings

| Code | When |
|---|---|
| `E.GLOBAL.PROVEN_INFEASIBLE` | The stored model has no feasible point (impossible bounds, or contradictory equalities found exactly). |
| `I.GLOBAL.NOT_APPLICABLE` | The model is outside the supported domain. |
| `W.GLOBAL.UNBOXED_COORDINATE` | A free coordinate has no finite bound valid for every feasible point. |
| `W.GLOBAL.BASIS_UNVERIFIED` | The basic block failed its invertibility test, or the basic block or workspace exceeds its limit. |
| `W.GLOBAL.BOUND_NOT_FINITE` | A term of the bound is not finite. |
| `W.GLOBAL.VERIFIED_TOO_LARGE` | The verified path was requested above `max_variables`. |
| `W.GLOBAL.CURVATURE_UNVERIFIED` | No positive-definite shift was proved exactly (expected only with `shift_attempts = 0`). |
| `W.GLOBAL.NO_CANDIDATE` | The model has no primal values. |
| `W.GLOBAL.DUALS_UNAVAILABLE` | Zero multipliers were used, or non-finite duals were replaced by zero. |
| `I.GLOBAL.NEGATIVE_CURVATURE` | The reduced Lagrangian Hessian has negative curvature. |
| `I.GLOBAL.CANDIDATE_NOT_CONVERGED` | The solver did not report a locally optimal status. |
| `W.GLOBAL.WITNESS_INFEASIBLE` | The witness (after any repair) does not satisfy every row exactly. |
| `I.GLOBAL.WITNESS_REPAIRED` | The witness was projected onto the rows and the projection satisfies every row exactly. |
| `W.GLOBAL.WITNESS_UNCHECKED` | Refused content prevents an exact witness check. |
| `I.GLOBAL.BRACKET_OPEN` | The bracket is wider than the tolerance. |
| `E.GLOBAL.CROSSED_BOUNDS` | An exactly feasible witness's objective is below the lower bound, by any amount. |
| `E.GLOBAL.INFEASIBILITY_CONTRADICTED` | An exactly feasible witness exists for a model the lower bound reported infeasible. |

See the [Finding-code reference](findings.md#GLOBAL-—-global-lower-bounds),
and, for the evidence behind these methods, the records
`global-bound-closed-form`, `global-bound-verified` and `global-bracket-gurobi`
in [Verification methods & evidence](validation.md). They compare the bounds
with closed-form optima and with independent Gurobi global bounds.

## Reference

```@docs
BMOPFTools.bound_opf_global_optimum
BMOPFTools.OpfGlobalBound
BMOPFTools.global_bound_to_dict
BMOPFTools.assess_opf_global_optimality
BMOPFTools.OpfOptimalityBracket
BMOPFTools.optimality_bracket_to_dict
```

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
- an **upper bound** from a point that is proved feasible, and the **bracket**
  between the two, which would make the point globally optimal to the
  bracket's tolerance. These are not part of the package yet; the section
  [What a lower bound does not prove](@ref global-bounds-limits) says why.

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

A block that contains a free coordinate **without** a finite box has no
radius to pay with. Its reduced quadratic is still bounded below when
``M_b \succeq 0`` and ``g_b`` lies in the range of ``M_b``, with minimum
``-\tfrac12\, g_b^\top M_b^{+} g_b``. The verified path proves exactly
that: an exact LDLᵀ of ``M_b`` without pivoting, allowing a zero pivot only
when its whole column of the Schur complement is zero, and then checking that
``g_b`` has no component along the zero pivots. Any boxed coordinates in the
same block are relaxed (no shift is used there). The estimate accepts such a
block only when it is positive definite after its rounding allowance (the
range condition cannot be checked in floating point) and the unboxed
coordinate occurs in no retained affine equality (otherwise the elimination
error would grow with it); everything else stays `:indeterminate`. For
``\min x^2`` over a free ``x`` both paths give 0.

### The objective's own box bound

The box alone also bounds the objective: each variable's own terms
``q x^2 + a x`` are minimized exactly over its interval, and each cross term
``c\,x_i x_j`` is bounded by its smallest corner product. This is valid for
any quadratic objective and exact for an affine or separable one. Both paths
evaluate it in exact rational arithmetic on the box they use (linear in the
number of objective terms) and return the larger of it and the Lagrangian
bound. Multipliers from a genuine local optimum can be weaker than this.
A line feeding a constant-power load, ``V + I/4 = 1`` and ``VI = 3/4`` with
``0 \le V \le 1.1`` and ``0 \le I \le 4``, has the two solutions
``I = 1`` and ``I = 3``; minimizing ``I``, the multipliers of the
low-voltage point ``I = 3`` give −1.5, while ``I \ge 0`` gives 0. `diagnostics["bound_source"]` says which won
(`"lagrangian"` or `"objective_box"`); `terms["lagrangian_bound"]` and
`terms["objective_box_bound"]` hold both, and the other terms keep
describing the Lagrangian bound.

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
4. magnitude definitions. A monitored voltage magnitude is an auxiliary
   variable ``u`` defined by one equality ``u^2 = (V_a - V_b)^2`` written out
   in its real and imaginary parts, as for the IBR droop inputs. When a
   ``\le`` row caps the same stored quadratic form (a ``v_{\max}`` or
   ``v_{pn,\max}`` cap, compared coefficient for coefficient once grounded
   terminals are dropped), or when the form is proved a sum of squares of
   linear forms whose boxes are known, ``|u|`` is bounded by the square root of
   that maximum, rounded up exactly. Without such a cap, an IBR's magnitude
   variables stay unboxed and the bound is `:indeterminate`;
5. interval propagation through the affine rows
   ([ref. 44](references.md#refs)).

A variable that occurs in a single affine equality and nowhere else, such as
an earth current, is eliminated with its row; that is an exact projection.
Rows are read strictly at intake: only −Inf as a lower side and +Inf as an
upper side mean "absent". A row with a lower side of +Inf, an upper side of
−Inf, or a lower side above its upper side admits no point. Such a row proves
the model infeasible (status `:infeasible`, `E.GLOBAL.PROVEN_INFEASIBLE`)
instead of being dropped.
When a free coordinate still has no finite bound and its curvature block
cannot be accepted without one (see Curvature above), the result is
`:indeterminate` and `diagnostics["unboxed_nonbasic"]` names it; accepted
unboxed coordinates are listed in `diagnostics["unboxed_nonbasic_accepted"]`.
A refusal is usually a property of the data. Two generators on one bus without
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

## [What a lower bound does not prove](@id global-bounds-limits)

A lower bound alone says how much better than the candidate's objective a
feasible point *could* be. To prove that the candidate *is* good, a feasible
point with that objective is needed, and the solver's candidate is not one: a
floating-point point satisfies the equalities only to a residual. The largest
normalized residual of the candidate is reported in
`diagnostics["max_candidate_violation"]`.

**A small residual is not feasibility.** Small row-by-row residuals do not
prove that a feasible point is nearby, because rows can conflict jointly. With
``-1 \le x \le 0``, ``0 \le y \le 1`` and ``x + 2^{-60} y \ge 2^{-60}``, the
point ``x = y = 0`` violates the last row by a normalized ``10^{-18}``. Yet
the only feasible point is ``x = 0, y = 1``, and ``\min y^2`` has optimum 1,
not 0. An upper bound therefore needs a point that satisfies every row
exactly, or a proof that a feasible point exists near the candidate: an
interval Newton or Krawczyk test on the equality system
([ref. 45](references.md#refs)). That, and the bracket it would close, is
planned work (issue #590) and is not in the package yet.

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
| ENWL unreduced `13_1`, `2_4` | 18,000–26,000 | 1.4–12 s | 2–4 s | — |
| ENWL unreduced 8_2 | 113,000 | 27 s | 7.4 s | — |

## Applicability

Supported: the default OPF model, that is, a continuous minimization with an
affine or quadratic objective, affine and quadratic rows, variable bounds and
fixings, and affine vector rows in `Zeros`. A `model_hook!` row of a supported
type is included like any other. Refused (`:inapplicable`,
`I.GLOBAL.NOT_APPLICABLE`): nonlinear rows such as smooth Volt-var and
Volt-watt droop (`droop_encoding` `:softplus`, `:quadratic_spline` or `:swish`),
integer variables, parameters, maximization, and any backend
model attribute other than the objective and its sense (an MOI `NLPBlock` set
directly on the backend adds nonlinear rows or a nonlinear objective that
JuMP's constraint lists do not show). The convex-hull droop encoding
(`droop_encoding = :convex_hull`) is linear in the droop and is accepted. Its
rows are built exactly and rounded outward, so they contain every declared
curve over its voltage window for the stored coefficients; its bound is
therefore also a lower bound for the exact piecewise-linear laws (see
[Droop curve encodings](relu_softplus_encoding.md)).

The estimate uses a dense approximate inverse up to `dense_limit` (4000) and a
sparse LU with comparison-matrix error bounds beyond it. `max_basic_size` and
`max_workspace_bytes` refuse models whose basic block or dense workspace is
too large, before anything large is allocated.

## Findings

| Code | When |
|---|---|
| `E.GLOBAL.PROVEN_INFEASIBLE` | The stored model has no feasible point (impossible bounds, or contradictory equalities found exactly). |
| `I.GLOBAL.NOT_APPLICABLE` | The model is outside the supported domain. |
| `W.GLOBAL.UNBOXED_COORDINATE` | A free coordinate has no finite bound valid for every feasible point, and its curvature block could not be accepted without one. |
| `W.GLOBAL.BASIS_UNVERIFIED` | The basic block failed its invertibility test, or the basic block or workspace exceeds its limit. |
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

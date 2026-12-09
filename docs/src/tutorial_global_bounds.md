# Is the local optimum global?

*A sequel to [Trust but verify](tutorial_trust_but_verify.md): what one local
solve can prove about all other operating points.*

[Trust but verify](tutorial_trust_but_verify.md) checked that a solved OPF
satisfies its own equations. This tutorial asks the next question: could a
**different** feasible operating point be cheaper? A solver status of
`LOCALLY_SOLVED` does not answer it, because the OPF is nonconvex and can have
several local optima ([ref. 36](references.md#refs)).

We work through the experimental functions of
[Global lower bounds](global_bounds.md) on a small radial feeder, for which an
independent global bound from Gurobi's nonconvex branch-and-bound is on
record. Along the way we see what each result proves, and where it stops.

**Prerequisites:** [Optimal power flow](opf.md) and the staged API in
[Extending the OPF model](differentiable_extensions.md). The functions are not
exported, so they are called as `BMOPFTools.name`.

## 1. A local optimum

The case `radial3_vmax` has a source, two loads and two generators, with a
1030 V cap that binds at the optimum. We build the model through the staged
API, because the bound reads the live JuMP model, and solve it with tight
Ipopt tolerances. Section 7 shows why the tolerances matter.

```@example gbound
using BMOPFTools, JuMP, Ipopt

const CASE = joinpath(pkgdir(BMOPFTools), "test", "data", "global_optimality",
                      "radial3_vmax.json")
const TIGHT = ("tol" => 1e-10, "constr_viol_tol" => 1e-10,
               "bound_relax_factor" => 0.0, "acceptable_iter" => 0, "print_level" => 0)

function solved(net; options=TIGHT, kw...)
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, kw...)
    for (k, v) in options
        set_attribute(opf_model(ctx), k, v)
    end
    optimize_opf!(ctx)
    return ctx
end

ctx = solved(parse_bmopf(CASE))
(status = termination_status(opf_model(ctx)), objective = objective_value(opf_model(ctx)))
```

The objective is a generation-cost rate in \$/h. It is negative because the
cheap generators sell power to the source.

## 2. A lower bound from the solver's own multipliers

For any multipliers ``y`` of the right sign, every feasible point satisfies
``f(x) \ge L(x) = f(x) - \sum_i y_i (g_i(x) - b_i)`` (weak duality). Minimizing
``L`` over the circuit's affine equations and a box that contains every
feasible point gives a number that **no** feasible point can beat. No new
optimization problem is solved; the solver's multipliers are reused. The
default computation is a fast Float64 **estimate** of that number
(`rigor = :estimate`); Section 3 computes it with proof.

```@example gbound
b = BMOPFTools.bound_opf_global_optimum(ctx)
(status = b.status, rigor = b.rigor, lower_bound = b.lower_bound,
 candidate = b.candidate_objective, gap = b.candidate_gap,
 min_curvature = b.min_reduced_eigenvalue)
```

The estimate sits about ``10^{-10}`` \$/h below the candidate's objective. The
reduced Lagrangian Hessian has no negative curvature, apart from rounding, so
the Lagrangian is convex on the feasible directions. The candidate is also
nearly stationary and complementary (see `terms` below), so the bound is tight.
That is the situation the sufficient condition of Molzahn, Lesieutre and
DeMarco ([ref. 30](references.md#refs)) detects. The independent Gurobi global
bound for this case is −6.766187230199 \$/h (record
`global-optimality-gurobi` in [Verification methods & evidence](validation.md)).
The estimate and the Gurobi bound agree to about ``10^{-10}``. The estimate is
slightly the larger of the two, which a valid lower bound may be, because
Gurobi stopped at a relative gap of ``10^{-7}``. Whether the estimate is
valid is the subject of Section 3.

Where does the remaining gap come from? The margins are listed:

```@example gbound
b.terms
```

The largest is `complementarity`, the solver's own convergence residual: the
multipliers are slightly nonzero on limits that are not quite active. The
curvature, elimination and rounding margins are smaller.

## 3. Estimate or proof

The number above has `rigor = :estimate`. Its derivation is exact, but its
Float64 evaluation is not an outward-rounded enclosure. On a model this small,
the bound can instead be **proved** in exact rational arithmetic:

```@example gbound
bv = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified)
(status = bv.status, rigor = bv.rigor, lower_bound = bv.lower_bound,
 gap = bv.candidate_gap, proved_shift = bv.diagnostics["max_shift"])
```

The verified path does four things:

- it eliminates the affine equalities exactly;
- it assembles the Lagrangian exactly;
- it proposes a diagonal curvature shift ``S`` numerically and proves it by an
  exact LDLᵀ of ``M + S`` with positive pivots, and on each block also tries
  an exact LDLᵀ of ``M`` with zero pivots, keeping the larger bound;
- it rounds the final rational number down once.

Floating point only proposes; it never enters the bound. The two numbers
agree to about ``10^{-11}``, which supports the estimate on this case. Only
the verified number is a proof.

A proved shift costs ``\tfrac12 \sum_i S_i \rho_i^2``, which grows with the
squared box radius, and a singular block forces ``S > 0``. When such a block
is positive semidefinite with the reduced gradient in its range, the
zero-pivot LDLᵀ proves its exact unconstrained minimum instead:
``\min (x-y)^2`` over ``[-10^8, 10^8]^2`` has optimum 0 and a verified
bound of 0, where a shift alone gave about −40,000. Neither proof dominates,
because the unconstrained minimum ignores the box while the shift uses it,
so both are tried and the larger is kept. The
tech note [Global lower bounds from local-solver multipliers](global_bound_method.md)
explains the distinction between the exact minimum and the number returned.

## 4. Where the radius comes from

The bound pays for negative curvature with a finite box on the coordinates
the elimination leaves free. A coordinate without one is accepted only when
its block of the reduced Hessian needs no radius (positive semidefinite, with
the reduced gradient in its range; see the
[tech note, Section 5](@ref global-bound-method)). The box is derived only
from the stored constraints:

```@example gbound
(coverage = b.diagnostics["box_coverage"], radius = b.diagnostics["radius"])
```

- `proved` counts voltage caps whose stored quadratic form was proved to be a
  sum of squares in exact arithmetic.
- `coil_proved` counts generator and load currents bounded by
  ``|I| \le S_{\max}/|V|_{\min}``, proved on the stored P and Q rows.
- `not_psd` counts rows that imply no box, such as the voltage floors and the
  power rows themselves.

What if the data leaves a current unbounded? Remove the reactive limits of
generator `g3` and add a second identical generator at the same bus:

```@example gbound
net = parse_bmopf(CASE)
for k in ("q_min", "q_max")
    delete!(net["generator"]["g3"], k)
end
net["generator"]["g3b"] = deepcopy(net["generator"]["g3"])
bu = BMOPFTools.bound_opf_global_optimum(solved(net))
(status = bu.status, findings = [f.code for f in bu.findings],
 unbounded = bu.diagnostics["unboxed_nonbasic"])
```

The two generators can circulate any reactive current at no cost, so no
finite radius exists, and the result says so instead of guessing. (The solve
itself does not converge on this degenerate case, which the second finding
reports; the refusal does not depend on that.) This is a
property of the data. Real equipment has reactive limits, and adding them
restores the bound.

## 5. A lower bound is not a certificate

A small gap says that nothing feasible is much cheaper than the candidate's
objective. It does **not** say that the candidate is feasible. A certificate
also needs an upper bound: the objective of a point that satisfies every
constraint. The solver's candidate is not such a point:

```@example gbound
b.diagnostics["max_candidate_violation"]
```

The candidate violates a row by a tiny normalized amount, as any
floating-point solution of equations does. Tiny row-by-row violations do not
prove that a feasible point is near. Here is a model where they are
misleading. With ``-1 \le x \le 0``, ``0 \le y \le 1`` and
``x + 2^{-60} y \ge 2^{-60}``, minimizing ``y^2`` has optimum 1 at
``x = 0, y = 1``. The point ``x = y = 0`` violates the last row by a normalized
``2^{-60} \approx 10^{-18}`` and has objective 0. Accepting it would claim an
optimum of 0 for a problem whose optimum is 1.

An upper bound therefore needs exact feasibility, or a proof that a feasible
point exists near the candidate, with interval methods on the power-flow
equations ([ref. 45](references.md#refs)). That is planned work and not in
the package yet: this tutorial stops at the lower bound.

## 6. When the multipliers cannot certify

Now reward generation instead of charging for it, as a feed-in tariff above
the import price would. Pushing power out against the voltage cap is a
genuinely nonconvex trade-off:

```@example gbound
net = parse_bmopf(CASE)
for g in values(net["generator"])
    g["cost"] = -g["cost"]
end
cn = solved(net)
bn = BMOPFTools.bound_opf_global_optimum(cn)
bnv = BMOPFTools.bound_opf_global_optimum(cn; method=:verified)
(candidate = bn.candidate_objective, estimate = bn.lower_bound,
 verified = bnv.lower_bound, min_curvature = bn.min_reduced_eigenvalue,
 findings = [f.code for f in bn.findings])
```

The reduced Hessian now has clearly negative curvature, and the bounds lie far
below the candidate's objective. The local optimum may still be global: the
bound only says that **these multipliers** cannot prove it. Two details are
instructive.

First, the verified bound is **tighter** than the estimate here, and the
reason is the choice of free coordinates, not the curvature treatment. The two
paths eliminate the circuit equations with different bases, so they bound the
same Lagrangian in different coordinates, with a different radius and a
different reduced Hessian. Holding the model and the multipliers fixed, the
eigenvalue penalty ``\tfrac12 |\lambda_{\min}| R^2`` can be evaluated in each
path's own coordinates (the reduced gradient is negligible at this tolerance):

```@example gbound
penalty(x) = x.terms["lagrangian_at_anchor"] -
             0.5 * abs(x.min_reduced_eigenvalue) * x.diagnostics["radius"]^2
[(coordinates = "estimate basis", radius = bn.diagnostics["radius"],
  min_curvature = bn.min_reduced_eigenvalue, eigenvalue_penalty = penalty(bn),
  bound_returned = bn.lower_bound),
 (coordinates = "verified basis", radius = bnv.diagnostics["radius"],
  min_curvature = bnv.min_reduced_eigenvalue, eigenvalue_penalty = penalty(bnv),
  bound_returned = bnv.lower_bound)]
```

In the verified path's coordinates the eigenvalue penalty already equals its
proved bound: the diagonal shift gains nothing on this case. A shift gains
when the radii differ within one coupled block; the
[tech note](global_bound_method.md) has an example.

Second, the direction of negative curvature points at the coordinates
responsible:

```@example gbound
first(bn.diagnostics["negative_curvature_direction"], 4)
```

Here these are the imaginary parts of a load current, a line current and two
earth currents. For such a case, the next
tools are a convex relaxation or a global solver
(`scripts/global_optimality/certify_global_optimality.jl` runs Gurobi's
nonconvex branch-and-bound on cases in its supported domain).

## 7. Tolerances matter

The same feeder as in Section 1, solved with Ipopt's tolerance at ``10^{-6}``
and its default bound relaxation:

```@example gbound
cl = solved(parse_bmopf(CASE); options=("tol" => 1e-6, "print_level" => 0))
bl = BMOPFTools.bound_opf_global_optimum(cl; method=:verified)
(rigor = bl.rigor, gap = bl.candidate_gap,
 complementarity = bl.terms["complementarity"])
```

The gap is now **negative**: the candidate's objective lies below a verified
bound that holds for every feasible point. The candidate's objective is
evaluated exactly and rounded up, and the gap is rounded up too, so the sign
is reliable: the candidate violates some constraint. The loose solve also leaves
the multipliers less complementary, which loosens the bound on other cases. On
ENWL feeders, gaps grow from 1e-7–1e-5 at `tol = 1e-10` to 0.1–7 % at
`tol = 1e-6`. Solve tightly when you intend to bound.

## Summary

| You want to know | Use | It proves |
|---|---|---|
| whether a cheaper feasible point could exist | `bound_opf_global_optimum(ctx)` | an estimate of a lower bound, fast at feeder scale |
| the same, proved | `bound_opf_global_optimum(ctx; method=:verified)` | a lower bound on the stored model (small models) |
| why a bound is loose | `terms`, `min_reduced_eigenvalue`, `negative_curvature_direction` | complementarity, curvature or radius |

The method's derivation from first principles, its relation to the
literature, and the exact statement of what each result proves are in the
tech note [Global lower bounds from local-solver multipliers](global_bound_method.md);
the result fields and Finding codes are on
[Global lower bounds](global_bounds.md).

# [Global lower bounds](@id global-bounds)

!!! warning "Experimental, not exported"
    These functions are not part of the public API, and their contract may
    change. That includes the `global_bound` keyword of [`solve_opf`](@ref)
    and [`solve_multiperiod_opf`](@ref) and the block it writes. The default
    lower bound is a numerical estimate
    (`rigor = :estimate`). `method = :verified` gives a lower bound proved
    in exact arithmetic for small models (`rigor = :verified`). Reach the
    functions as `BMOPFTools.name`. A worked example is in the tutorial
    [Is the local optimum global?](tutorial_global_bounds.md); the result
    fields, the two methods, the large-model route and the timings are in the
    [Global lower bounds reference](@ref global-bounds-reference).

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
([Estimate and verified bound](@ref global-bounds-methods)); statements on
this page about "no cheaper feasible point" carry that qualifier unless the
verified method is named.

The solver's multipliers define a Lagrangian that lies below the objective on
the whole feasible set. The method keeps the affine circuit equations exact
and minimizes the Lagrangian over them and over a box that contains every
feasible point. If the Lagrangian is convex along the circuit equations and
the candidate is stationary and complementary, that minimum equals the
candidate's objective, which is the classical sufficient condition behind
MATPOWER's `testGlobalOpt` ([ref. 30](references.md#refs)); otherwise the box
pays for the negative curvature and the residual gradient, and the bound is
looser but still valid. On large models the estimate replaces the circuit
equations by a penalty and, where negative curvature keeps the gap open,
chooses added curvature variable by variable to raise the bound
([Large models](@ref global-bounds-large)). The tech note
[Global lower bounds from local-solver multipliers](global_bound_method.md)
derives this, works an example and reviews the literature; this page keeps to
what you do with the result.

## [Quick start](@id global-bounds-quick-start)

!!! note "Prerequisites"
    Julia with `BMOPFTools`, `JuMP` and `Ipopt` installed, and an OPF case
    that solves. The bound supports the default OPF model
    ([Applicability](@ref global-bounds-applicability)).

Pass `global_bound=true` to [`solve_opf`](@ref), and solve with the Ipopt
options of [`BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS`](@ref): the bound is only
as tight as the solver's multipliers
([Solver tolerances](@ref global-bounds-tolerances) explains each option). The
bound is off by default because on mid-sized feeders it costs about as much
as the solve ([Performance](@ref global-bounds-performance)). The case is the small radial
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
by the larger of the magnitudes of the objective and the bound. Here the estimate says that no feasible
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
optimality evidence ([Verification report fields](@ref results-verification)).
It counts the gap between the objective ``f`` and the bound ``\mathrm{LB}`` as
closed when

```math
f - \mathrm{LB} \;\le\; a + r \,\max(|f|, |\mathrm{LB}|),
```

with ``r = 10^{-4}`` (`solution.global_gap_rtol`) and ``a = 10^{-6}`` in
objective units (`solution.global_gap_abs`, see the
[configuration reference](config_reference.md)). "Closed" means that and no
more: the gap is small against an estimate, and the candidate's feasibility
is a separate question.

An objective can be zero or change sign: a net import when generation covers
the load, or a cost with paid export. Three things follow.

- Near zero the absolute part ``a`` decides. What is left of the gap is then
  the residue of the solve, and no fraction of the objective describes it.
  Where both magnitudes are at most ``a``, `candidate_gap_relative` is
  `nothing`: read `candidate_gap`.
- The relative part depends on where the objective has its zero. A constant
  added to the cost makes the same gap look smaller. To compare cases, read
  `candidate_gap` in objective units, or
  `diagnostics["gap_box_fraction"]`, the gap as a fraction of the distance
  from the objective down to its bound over the box. A constant does not change that
  fraction, but a wider box lowers it, so it decides nothing.
- The default ``a`` suits a cost in \$/h. For an objective in other units, set
  it to an amount that is negligible in those units.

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
| negative curvature | Along some direction that satisfies the circuit equations, the Lagrangian bends downward, so its minimum lies at the edge of the box, below the candidate. The bound is then valid and loose. |
| shift | Curvature added to the Lagrangian so that it becomes convex, by a term that is zero or negative everywhere in the box. It keeps the bound valid and lowers it; the penalty route can optimize the shifts so that they lower it as little as possible. |
| refuse | A step that cannot justify its result returns none and says why; the result is then `:indeterminate`, or the looser bound of another step. |
| basis elimination, penalty route | The two ways the estimate handles the circuit equations ([Large models](@ref global-bounds-large)). |

## [What to do with the result](@id global-bounds-actions)

Read the row that matches your result. "Gap" is the relative gap
`candidate_gap_relative`; where the objective is near zero, compare
`candidate_gap` with `solution.global_gap_abs` instead. The Finding codes are
in the result's `findings`.

| You see | It means | What to do |
|---|---|---|
| `status = "bounded"`, gap between 0 and ``10^{-4}``, or `candidate_gap` between 0 and ``10^{-6}`` | By the estimate, no feasible point is cheaper than the candidate by more than the gap: the candidate is globally optimal to that gap, provided it is feasible. With `rigor = "verified"` the first half is proved. | Look at the candidate's constraint residuals with [`profile_solution`](@ref). Small residuals are evidence of feasibility, not a proof ([What a lower bound does not prove](@ref global-bounds-limits)). |
| A negative gap, of any size | The candidate's objective lies below the bound, so the candidate is outside its limits. Against `rigor = "verified"` that is proved; against an estimate it is the likely reading. Relative values of ``-10^{-8}`` to ``-3\cdot10^{-7}`` come from Ipopt's `bound_relax_factor`. | Solve again with `bound_relax_factor = 0` and look at the candidate's residuals with [`profile_solution`](@ref). |
| A larger gap and `I.GLOBAL.GAP_FROM_COMPLEMENTARITY` (`terms["complementarity"]` is at least half of it) | The solve is loosely converged: the solver left a multiplier on every inactive limit, or a residual on rows that carry a multiplier. | Solve again with the options of the [Quick start](@ref global-bounds-quick-start). |
| A larger gap and `I.GLOBAL.NEGATIVE_CURVATURE` | Negative curvature alone keeps the gap to the Lagrangian bound open. The Finding says nothing about the point's quality, and the gap may be a loss of the method ([next section](@ref global-bounds-curvature)). | Call the bound again with `full_space = :always`. If the gap stays open, accept the point with that caveat or use a global solver ([next section](@ref global-bounds-curvature)). |
| `I.GLOBAL.NEGATIVE_CURVATURE` although the gap is between 0 and ``10^{-4}`` | The returned bound is the objective's box bound (`diagnostics["bound_source"] = "objective_box"`), and it closes the gap. The Finding describes the Lagrangian bound, which was lower and is not the one returned. | Read the gap as in the first row; nothing else is needed. |
| `status = "indeterminate"` with `W.GLOBAL.UNBOXED_COORDINATE` | A variable has no finite limit, so the Lagrangian has no finite minimum along it. The detail names the variables. | Add the limits the equipment has, typically `q_min`/`q_max` on generators, or current and power ratings. |
| `diagnostics["bound_source"] = "objective_box"` | The Lagrangian bound refused and the result is the objective's bound over the box, usually far below the candidate. | Read `diagnostics["lagrangian_refusal"]` and treat it as the row of this table that matches. |
| `W.GLOBAL.BASIS_UNVERIFIED` | The basis elimination failed its accuracy test or exceeded a memory limit ([Large models](@ref global-bounds-large)). | Try `full_space = :always`, or raise `max_workspace_bytes` if the machine has the memory. |
| `status = "infeasible"` with `E.GLOBAL.PROVEN_INFEASIBLE` | The stored model has no feasible point: bounds that exclude each other, or circuit equations that contradict each other. The detail names them. | Correct the case; the solver's point is not a solution of it. |
| `status = "inapplicable"` with `I.GLOBAL.NOT_APPLICABLE` | The model has content the method does not support, such as smooth Volt-var droop ([Applicability](@ref global-bounds-applicability)). | Use `droop_encoding = :convex_hull` for droop, or remove the unsupported rows. |
| `W.GLOBAL.VERIFIED_TOO_LARGE` | `global_bound = :verified` was asked for on a model above `max_variables`. | Use the estimate. |
| `W.GLOBAL.DUALS_UNAVAILABLE` or `I.GLOBAL.CANDIDATE_NOT_CONVERGED` | The solve gave no usable multipliers, or did not converge. | Fix the solve first; a bound from such a point is usually loose. |

The figure gives the same rows as questions, in the order to ask them.

![Five questions asked of a global-bound result from top to bottom, each with the action a matching answer leads to: no Lagrangian bound, read the Finding and add the missing limits or change the unsupported rows; a negative gap, solve with bound_relax_factor = 0 and check the candidate; a gap of at most 10⁻⁴, closed, check the candidate's feasibility; at least half of the gap is complementarity, solve again at tight solver tolerances; negative curvature reported, these multipliers cannot certify the point, try full_space = :always, then a global solver or a relaxation.](assets/global_bounds/flow_outcomes.svg)

The thresholds are the defaults of `solution.global_gap_rtol` and
`solution.global_gap_abs`; if you configured other values, read the table with
them, and pass them as `gap_rtol` and `gap_atol` to
[`BMOPFTools.bound_opf_global_optimum`](@ref) so that
`I.GLOBAL.GAP_FROM_COMPLEMENTARITY` and `I.GLOBAL.NEGATIVE_CURVATURE` use them
too (the `global_bound` keyword of `solve_opf` uses the defaults).

## [Reduce a gap caused by negative curvature](@id global-bounds-curvature)

The Finding `I.GLOBAL.NEGATIVE_CURVATURE` is common where generation exports
power, and fixed loads carry most of the curvature on the ENWL feeders
([tech note, Section 10](@ref global-bound-method)). The bound is still valid;
what you can do is make the method pay less for the curvature.

### Ask for the optimized shifts

The optimized shifts run by default only on models with more
than 4000 affine equalities. On a smaller model request them with
`full_space = :always`, which the `global_bound` keyword of `solve_opf` does
not take, so build the model first. Here the generators of the same feeder are
paid to produce, which gives the Lagrangian negative curvature:

```@example gbquick
net = parse_bmopf(case)
for g in values(net["generator"])
    g["cost"] = -g["cost"]
end
ctx = build_opf_model(net; optimizer=Ipopt.Optimizer)
foreach(((k, v),) -> set_attribute(opf_model(ctx), k, v), tight)
set_silent(opf_model(ctx))
optimize_opf!(ctx)
loose = BMOPFTools.bound_opf_global_optimum(ctx)
tighter = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always)
@assert "I.GLOBAL.NEGATIVE_CURVATURE" in [f.code for f in loose.findings] # hide
@assert tighter.diagnostics["full_space"]["route"] == "optimized_shift" # hide
@assert loose.candidate_gap_relative > 0.4 && tighter.candidate_gap_relative < 0.2 # hide
(default = round(loose.candidate_gap_relative; digits=3),
 always = round(tighter.candidate_gap_relative; digits=3))
```

The gap falls from 43 % to 15 % of the objective here and does not close.
On 25 solves of reduced ENWL feeders with negative curvature, the median gap
fell from 78 % to 1.8 % (recorded on 2027-01-02,
[tech note, Section 10](@ref global-bound-method)).

### Spend more factorizations

On large models the optimization can stop at its
limit, `shift_factorizations = 200`. A larger value tightens the bound further,
at a cost proportional to it ([Performance](@ref global-bounds-performance)).
The optimization stops by itself when it makes no more progress.

### Read the cause

The Finding's detail has a `cause`:

| `cause` | What keeps the gap open |
|:---|:---|
| `"curvature"` | The charge for negative curvature, over a ball around the box. |
| `"shift"` | What the optimized shifts take off the bound. They ran already, so only a larger `shift_factorizations` is left to try. |
| `"allowance"` | The method's own allowance, for rounding or for the margin of a proof. It is no evidence of curvature. Try another setting of `full_space` or `method`; none of them is tighter on every model. |

The detail also gives the amount (`curvature_payment`, in objective units) and
its `share` of the gap. `diagnostics["negative_curvature_sources"]`, where the
basis elimination computed it, names the rows responsible.

### Check the point with a global solver

On small models
`scripts/global_optimality/engine_model_bound.jl` hands the engine's model to
Gurobi. On the two ENWL feeders checked that way the candidate was within
0.6 % of the optimum, so an open gap is no evidence against the point.

## [Solver tolerances](@id global-bounds-tolerances)

The bound is computed from the multipliers of the solve, so it is only as
tight as the solve. The options of
[`BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS`](@ref), used in the
[Quick start](@ref global-bounds-quick-start), do the following in Ipopt:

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
  ``-2.6\cdot10^{-7}`` on the case of the [Quick start](@ref global-bounds-quick-start).
- `constr_viol_tol = 1e-10` keeps the residuals of the power and limit rows
  small. Their product with the multipliers is part of
  `terms["complementarity"]` too.
- `acceptable_iter = 0` stops Ipopt from returning a point that meets only
  its looser acceptance criteria.

[`solve_opf`](@ref) does not set these for you, because they lengthen every
solve, including those that do not request a bound. Another solver needs its
own equivalents: a tight optimality tolerance and no relaxation of the
variable bounds.

## [Applicability](@id global-bounds-applicability)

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
the options of the [Quick start](@ref global-bounds-quick-start) the solve itself takes longer,
which that benchmark did not time. Where the periods are not coupled
inside the factored block, the penalty route handles each period's part of
that block separately; a model whose factored block is connected across
periods costs more, and `diagnostics["full_space"]["factored_components"]`
shows how many parts there were.

## Limitations

- Under negative curvature of the Lagrangian the gap usually stays open, and
  the bound supports the candidate only to that gap
  ([Reduce a gap caused by negative curvature](@ref global-bounds-curvature)).
  On the ENWL feeders of the tech note this was mostly the scenario with doubled
  DER, where 22 of 25 gaps came down to 5 % or less with
  `full_space = :always`.
- The bound never proves the candidate feasible
  ([What a lower bound does not prove](@ref global-bounds-limits)), and the
  default result is an estimate; the verified method is limited to small
  models ([Estimate and verified bound](@ref global-bounds-methods)).
- On models whose basis elimination exceeds `max_workspace_bytes` only the
  penalty route remains. Where its optimized shifts gain nothing either, the
  result is the objective's bound over the box. We measured that on a
  3,410-bus feeder with PV and free transformer taps.
- The package ships no convex relaxation (SDP, SOC or QC) and no global
  solver. Where the bound does not close, those are the next tools; the
  [tech note, Section 8](@ref global-bound-method) compares the approaches.
  Two scripts in the repository run Gurobi's nonconvex branch and bound and
  need a license: `scripts/global_optimality/engine_model_bound.jl` on the
  engine's own model of a feeder, and
  `scripts/global_optimality/certify_global_optimality.jl` on a hand-written
  model of the small test cases.

## See also

- [Global lower bounds reference](@ref global-bounds-reference): the result
  fields, the estimate and the verified method side by side, the large-model
  route with its diagnostics, timings, and the API.
- [Is the local optimum global?](tutorial_global_bounds.md): a worked session
  on one feeder.
- [Global lower bounds from local-solver multipliers](global_bound_method.md):
  the derivation, the literature and the closure study.

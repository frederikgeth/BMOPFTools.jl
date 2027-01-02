# Solver guide for OPF

For a route through base policies, starting values and model evidence, see
[Scaling, initialization and diagnostics](numerical_workflows.md).

BMOPFTools builds one four-wire rectangular current–voltage (IVR-EN) OPF
model through JuMP. The solver is selected at the boundary: pass a JuMP
optimizer to [`solve_opf`](@ref), [`solve_pf`](@ref), or
[`solve_feasibility_opf`](@ref). Changing the solver does not change the
network physics, objective, units, or result schema; it changes how the
mathematical program is searched and what solver status is reported.

This page covers four direct solver paths and one JuMP-to-NLPModels path
currently tested with the engine:

| Path | Julia package | Best first use | Important qualification |
|:--|:--|:--|:--|
| Ipopt | [`Ipopt.jl`](https://github.com/jump-dev/Ipopt.jl) | The reference solve and the broadest nonlinear model coverage | Local nonlinear optimization; a successful solve is a local result. |
| POUNCE | `Pounce.jl`, in the POUNCE source repository | An interior-point solver with Ipopt's option names and its own linear algebra | Not yet released or registered: build the native library from source. Local nonlinear optimization. |
| MadNLP | [`MadNLP.jl`](https://github.com/MadNLP/MadNLP.jl) | An alternative local NLP implementation, especially when experimenting with sparse linear algebra or accelerator-backed extensions | Local nonlinear optimization; solver options and defaults differ from Ipopt. |
| CCOpt | [`CCOpt.jl`](https://github.com/madsuite-org/CCOpt.jl), with [`MathOptComplements.jl`](https://github.com/jump-dev/MathOptComplements.jl) and [`NLPModelsJuMP.jl`](https://github.com/JuliaSmoothOptimizers/NLPModelsJuMP.jl) | The exact Volt-var, Volt-watt and DC droop law (`droop_encoding = :complementarity`) with a registered solver | A Scholtes-relaxation solver on MadNLP: each law holds to the complementarity tolerance, which is loosest next to a knot, and no stationarity certificate is reported. |
| ExaModels with NLPModelsIpopt | [`ExaModels.jl`](https://github.com/madsuite-org/ExaModels.jl), [`NLPModelsIpopt.jl`](https://github.com/JuliaSmoothOptimizers/NLPModelsIpopt.jl) | Check the engine through ExaModels' JuMP-to-ExaModel interface | ExaModels is a modeling/derivative path; NLPModelsIpopt still runs Ipopt. Only the focused IVR-EN engine case described below is verified here. |
| Gurobi | [`Gurobi.jl`](https://github.com/jump-dev/Gurobi.jl) | Cross-checks and workflows that need Gurobi, for the quadratic-compatible IVR-EN subset | Commercial software and license required; not every BMOPFTools nonlinear feature is Gurobi-compatible. |

Ipopt, POUNCE and MadNLP are local nonlinear-programming solvers in the same
broad family of interior-point methods. ExaModels translates a JuMP model to an
ExaModel and passes it to an NLPModels-compatible solver; using NLPModelsIpopt
does not give an independent numerical solver from Ipopt. Gurobi is the
quadratic/nonconvex path through the engine: it is useful for the part of the
IVR-EN model that JuMP can represent as affine and quadratic expressions, but
it is not a drop-in replacement for every smooth nonlinear load or control
curve.

The [JuMP models guide](https://jump.dev/JuMP.jl/stable/manual/models/) is a
useful introduction to optimizer objects and solver attributes. The
[PowerModels installation guide](https://lanl-ansi.github.io/PowerModels.jl/stable/)
uses the same practical convention: identify the formulation, install a
compatible optimizer, and make solver settings explicit when comparing runs.

## [Choosing a solver](@id solvers-choosing)

No solver is a dependency of BMOPFTools, and no feature needs Ipopt in
particular. Without an `optimizer` keyword, [`solve_opf`](@ref),
[`solve_pf`](@ref), [`solve_feasibility_opf`](@ref) and
[`build_opf_model`](@ref) use the first loaded of Ipopt, MadNLP and POUNCE
(`Pounce.jl`), in that order, and refuse with an `ArgumentError` if none is
loaded. Pass `optimizer` explicitly in scripts and papers, so that the record
names the solver that was meant.

### Relative strengths

The solvers differ in which models they accept, in robustness and in speed.

| Solver | Use it for | Limits |
|:--|:--|:--|
| Ipopt | The reference solve. The whole test suite runs on it, every engine default was tuned against it, and it has the most mature restoration phase. | Local only. MUMPS by default, and faster linear solvers (HSL, Pardiso) need a separate install. |
| MadNLP | A pure-Julia interior-point solver with the same algorithm family and statuses as Ipopt. Its linear solvers come as registered packages (MadNLPHSL, MadNLPPardiso). | Local only. Its options differ from Ipopt's, so the engine's Ipopt-specific defaults (square power flow, feasibility OPF, warm start) do not apply. Its GPU back end needs models built for the device (ExaModels), not the JuMP path used here. |
| POUNCE | Ipopt's algorithm and option names in Rust, with its own linear solver (FERAL). It solves the exact droop law natively and certifies the answer. On 128 ENWL OPF cases it solved more SI-unit cases than Ipopt (127 against 113), and Ipopt was about 1.6 times faster in per unit. | Local only. Not yet registered: it needs a source checkout and a native build. |
| CCOpt | The exact droop law from a registered package, on MadNLP. | Each law holds only to the complementarity tolerance, loosest next to a knot, and there is no certificate. |
| Gurobi | A global optimum of the quadratic part of the model, and the smooth droop laws through its native `logistic`. | Commercial. Only the affine-and-quadratic subset of devices and controls. |
| ExaModels with NLPModelsIpopt | Passing the model to an NLPModels-compatible solver through ExaModels' model form. | Ipopt underneath, so not an independent check. Tested only on a constant-power case. |

### Control-law encodings and solver support

Volt-var, Volt-watt and DC converter droop laws are piecewise linear, with
kinks that a gradient-based solver cannot take as written. The
`droop_encoding` keyword chooses how the engine writes them (see
[Smooth ReLU encoding](relu_softplus_encoding.md) for the mathematics and
[One curve, six encodings](tutorial_droop_encodings.md) for a worked
comparison). Each encoding asks something different of the solver:

| `droop_encoding` | What the solver must accept | Ipopt | MadNLP | POUNCE | CCOpt | Gurobi |
|:--|:--|:--|:--|:--|:--|:--|
| `:softplus` (default), `:quadratic_spline` | A registered nonlinear operator with analytic derivatives (a smooth surrogate of each kink) | yes | yes | yes | yes (runs on plain MadNLP) | no |
| `:swish` | A native `logistic` operator | no | no | no | no | yes (Gurobi 12 or newer) |
| `:convex_hull` | Linear rows only (a relaxation of each law over its voltage window) | yes | yes | yes | yes (runs on plain MadNLP) | yes |
| `:complementarity` | Complementarity pairs (the exact law) | no | no | yes, natively, with a certificate | yes, through MathOptComplements' bridges, no certificate | no |

A solver that cannot take an encoding is refused with an `ArgumentError`, never
given a silent substitute. User-defined control laws built with
[`opf_piecewise_linear_expression`](@ref) follow the same rules, except that
they have no hull encoding and are refused under `:convex_hull`. A smooth
encoding changes the law by the smoothing width. The hull admits points that
violate the law. Only the complementarity encoding satisfies it at the
solution, to the solver's tolerance.

### Why the exact encoding is harder to scale

The complementarity encoding adds one hinge variable and one pair per distinct
knot, per unit and per phase. On the 538-bus ENWL feeder that is 1510 pairs. A
problem with complementarity constraints violates the constraint
qualifications that interior-point convergence theory assumes: at every
complementary point the multipliers are unbounded or not unique. Solvers
therefore reformulate (a Scholtes relaxation, an exact product or an ℓ₁
penalty) and solve a sequence of NLPs instead of one. The costs are:

- **Time.** On 150 ENWL snapshots the exact encoding on POUNCE was about 25
  times slower than the softplus encoding on Ipopt. It took hundreds of
  iterations over 3 to 14 lowered solves, against 13 to 28 iterations.
- **Conditioning.** Multipliers on the product rows grow without bound as the
  relaxation tightens. About 10 % of those POUNCE solves ended at the
  acceptable level rather than `LOCALLY_SOLVED`; in the case traced, a
  dual-infeasibility check met multipliers of order 10⁹ and downgraded a
  converged solve (POUNCE issue 1341).
- **Certification.** Deciding strong stationarity is combinatorial in the
  biactive pairs. POUNCE skips the search above a size limit, so about a third
  of the 99- and 538-bus solves returned no certificate.
- **Accuracy next to a knot.** A pair accepted at product `tol` pins each side
  only to `tol` divided by the other side, at worst `√tol`, so the law is
  loosest where a monitored voltage sits just past a knot.

A smooth encoding keeps the problem a single smooth NLP of the same size and,
on those snapshots, moved the objective by at most 0.05 % from the exact law.
Use the exact encoding where the law must hold at the solution (an upper bound
for a global optimality gap, a compliance check), and a smooth one for large
studies.

## Install the solvers

Install JuMP and whichever solver packages you intend to use in the same Julia
environment as BMOPFTools. None of the solvers is a hard dependency — add only
the ones you need:

```julia
using Pkg
Pkg.add(["JuMP", "Ipopt"])   # or "MadNLP"; add "CCOpt" or "Gurobi" as needed
# For the optional ExaModels path, add both "ExaModels" and "NLPModelsIpopt".
```

Gurobi.jl also needs a usable Gurobi installation/license. The Julia package
and a license are separate concerns; see the
[Gurobi.jl installation notes](https://github.com/jump-dev/Gurobi.jl#installation)
and the [Gurobi license documentation](https://www.gurobi.com/solutions/licensing/).

!!! note "Gurobi is not a test dependency"
    Because Gurobi is commercial and license-gated, it is deliberately absent
    from `test/Project.toml`. The suite detects it at load time and skips
    `test/gurobi_engine_tests.jl` when the package is missing, fails to load,
    or has no usable license, so a Gurobi-free checkout runs green. To exercise
    that coverage, add Gurobi to the test environment yourself:

    ```julia
    using Pkg
    Pkg.activate("test")
    Pkg.add("Gurobi")
    ```

!!! note "ExaModels is not a declared test dependency"
    Neither ExaModels nor NLPModelsIpopt is in BMOPFTools' `Project.toml` or
    `test/Project.toml`. The main suite skips `test/examodels_engine_tests.jl`
    unless both are available. An isolated CI job runs the engine test with
    dependencies declared in `test/examodels/Project.toml`. From a clone, run:

    ```sh
    julia --project=test/examodels -e 'using Pkg; Pkg.develop(path=pwd()); Pkg.instantiate()'
    julia --project=test/examodels test/examodels/runtests.jl
    ```

!!! note "POUNCE is not a declared test dependency"
    POUNCE is unregistered and loads a native library, so it is absent from
    `test/Project.toml`. The main suite runs `test/pounce_engine_tests.jl` only
    when `using Pounce` succeeds. There is no CI job until POUNCE ships a binary
    package. To run the tests alone from a clone, with the native library built:

    ```sh
    julia --project=test/pounce -e 'using Pkg; Pkg.develop([PackageSpec(path=pwd()), PackageSpec(path="/absolute/path/to/pounce/Pounce.jl")]); Pkg.instantiate()'
    julia --project=test/pounce test/pounce/runtests.jl
    ```

Load the solver package whose optimizer you pass:

```julia
using BMOPFTools, JuMP, Ipopt
# or: using BMOPFTools, JuMP, Pounce
# or: using BMOPFTools, JuMP, MadNLP
# or: using BMOPFTools, JuMP, CCOpt, MathOptComplements, NLPModelsJuMP
# or: using BMOPFTools, JuMP; import ExaModels, NLPModelsIpopt
# or: using BMOPFTools, JuMP, Gurobi
```

Loading JuMP activates BMOPFTools' OPF extension. Without an explicit
optimizer the engine takes the first loaded of Ipopt, MadNLP and POUNCE (see
[Choosing a solver](@ref solvers-choosing)); an explicit optimizer is
preferable in scripts and papers because it records the intended solver and
makes a solver comparison reproducible.

## The common pattern

Assume `net` is a BMOPF network dictionary, for example one returned by
`from_dss` and prepared with the workflow in the
[end-to-end tutorial](tutorial_end_to_end.md). The shortest form is:

```julia
result = solve_opf(net; optimizer = Ipopt.Optimizer)
```

For a controlled run, create an optimizer with attributes and pass it to the
engine:

```julia
opt = optimizer_with_attributes(
    Ipopt.Optimizer,
    "tol" => 1e-8,
    "max_iter" => 3000,
    "print_level" => 0,
)
result = solve_opf(net; optimizer = opt, per_unit = true)
```

You can instead pass raw solver attributes through BMOPFTools:

```julia
result = solve_opf(net;
    optimizer = Ipopt.Optimizer,
    solver_options = ["tol" => 1e-8, "max_iter" => 3000],
)
```

`solver_options` is an iterable of `name => value` pairs. The engine applies
these settings after its own defaults, so user-supplied values win at the point
they are set. Attribute names are solver-specific: `OutputFlag` is a Gurobi
parameter, while `print_level` is an Ipopt or MadNLP option. Do not assume that
an option with a similar name has the same meaning across solvers.

One caveat: `verbose = false` (the default) calls `JuMP.set_silent` only when
the optimizer supports MOI's `Silent` attribute. ExaModels 0.12 does not, so
its underlying solver can still print output. A solver that does support
`Silent` is free to act on it later than the raw attributes you pass. MadNLP,
for instance, overwrites `print_level` with `MadNLP.ERROR` inside `optimize!`
whenever the model is silent, so a `print_level` in `solver_options` only takes
effect under `verbose = true`.

Inspect the result and validate the physical solution rather than relying on a
status string alone:

```julia
println(result["termination_status"])
println(result["objective"])

validation = profile_solution(net, result)
render_solution(validation, stdout)
```

Ipopt, POUNCE, MadNLP, and ExaModels with NLPModelsIpopt commonly report
`"LOCALLY_SOLVED"`; Gurobi may report
`"OPTIMAL"` for a supported quadratic model. These statuses are not
interchangeable claims about global optimality. Read the solver status together
with residuals, bounds, and the independent checks in
[Verification methods & evidence](validation.md).

## Ipopt: the reference local NLP solve

[Ipopt](https://coin-or.github.io/Ipopt/) is the default reference solver for
BMOPFTools. It has the broadest coverage of the engine's smooth nonlinear
features, including voltage-dependent load laws and smoothed control curves.
It is a local solver, so a successful result is a locally optimal or locally
stationary solution of the nonconvex OPF, not a proof that no better feasible
point exists.

### Basic Ipopt example

```julia
using BMOPFTools, JuMP, Ipopt

const IPOPT_OPT = optimizer_with_attributes(
    Ipopt.Optimizer,
    "tol" => 1e-8,
    "max_iter" => 3000,
    "print_level" => 0,
)

result = solve_opf(net; optimizer = IPOPT_OPT)
```

The library supplies phase-aware voltage starts and defaults to per-unit
coordinates. Those two choices are usually more important than immediately
tightening a tolerance.

### [Ipopt's barrier strategy](@id solvers-ipopt-mu-strategy)

A per-unit [`solve_opf`](@ref) with Ipopt runs with
`mu_strategy = "adaptive"`, which chooses the barrier parameter at each
iteration from the complementarity, instead of Ipopt's default `"monotone"`.
Generator, IBR and voltage-source power bounds are stamped divided by the
device's rating, and for small devices those rows sit near Ipopt's own
gradient-scaling threshold. On a perturbed neutral-shift fixture the monotone
strategy then solved 8 of 24 variants and the adaptive one 23 of 24; on ten
3,000–25,000-bus distribution feeders both solved all ten, the adaptive one in
13 % fewer iterations. The measurements are recorded with
`_configure_ipopt_mu_strategy!` in `ext/BMOPFOpfExt/core.jl`. A power flow, a
feasibility OPF, an SI solve and POUNCE keep the solver's default. The engine
does not retry with the other strategy.

A choice of your own wins, whether passed in `solver_options` or set on the
optimizer:

```julia
result = solve_opf(net;
    optimizer = Ipopt.Optimizer,
    solver_options = ["mu_strategy" => "monotone"],
)
```

The [Ipopt options reference](https://coin-or.github.io/Ipopt/OPTIONS.html)
defines `mu_strategy`. On hard, heavily loaded MV feeders the adaptive strategy
has been reported much slower than the monotone one, so try `"monotone"` when a
solve stalls. When comparing the two strategies give both the same `max_iter`
and `max_wall_time` and keep failures and time-outs in the record. The
[barrier benchmark](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/bench/ipopt_barrier.md)
gives a reproducible comparison. See also
[power-base sensitivity](numerical_workflows.md#Power-base-sensitivity).

### Ipopt settings worth experimenting with

- `tol` controls the requested KKT accuracy. Try `1e-6`, `1e-8`, and `1e-10`
  only after checking the physical residuals; a smaller number is not always a
  better-conditioned solve.
- `max_iter` is useful when a difficult case is making progress but needs more
  interior-point iterations. A time limit or external job timeout may still be
  more appropriate for batch studies.
- `linear_solver` can have a large effect on runtime and robustness. MUMPS is
  the common default in Ipopt.jl; an appropriately installed HSL solver can be
  worth testing on larger sparse cases. The linear solver is an algorithmic
  choice, not a change to the OPF.
- `bound_relax_factor` is useful for a diagnostic comparison. Setting it to
  `0.0` makes the solver respect declared bounds without its initial relaxation,
  but may make a difficult boundary solve less forgiving.
- Ipopt's *acceptable* termination stops early after `acceptable_iter`
  consecutive iterates (default 15) that meet looser criteria, and reports
  `ALMOST_LOCALLY_SOLVED`. `acceptable_tol` tightens only one of those
  criteria; the unscaled constraint violation (`acceptable_constr_viol_tol`,
  default `1e-2`) stays loose. Only `acceptable_iter = 0` switches the path
  off. [`solve_feasibility_opf`](@ref) sets it to `0`; for other feasibility
  checks and published comparisons, do the same.
- Switching off acceptable termination does not make `LOCALLY_SOLVED` mean
  the regular tolerances were met. A *square* problem — a power flow, or an
  OPF with every decision pinned — can stop once the constraint violation is
  below `constr_viol_tol` (default `1e-4`, which is 100 W at a 1 MVA base in
  per unit). See
  [Zero-degree-of-freedom solves](@ref solver-square-termination) for when
  this happens and what the engine sets by default.

For example, to expose the Ipopt log while investigating convergence:

```julia
result = solve_opf(net;
    optimizer = Ipopt.Optimizer,
    verbose = true,
    solver_options = ["tol" => 1e-8, "max_iter" => 5000],
)
```

`verbose=true` lets solver output through. It is independent of the numeric
settings, so use `"print_level" => 0` when you want a quiet, reproducible run.

## POUNCE: an Ipopt-compatible interior-point solver

POUNCE is an interior-point local NLP solver written in Rust, with a C API and
a JuMP interface, `Pounce.jl`. It follows Ipopt's algorithm and option names
(`tol`, `max_iter`, `constr_viol_tol`, `acceptable_iter`, `mu_init`,
`warm_start_init_point`, …) and ships its own sparse linear solver, FERAL, as
the default `linear_solver`. It is a local solver: a successful status is a
local result, exactly as for Ipopt.

!!! note "Source checkout until release"
    POUNCE is not yet registered in the General registry and has no binary
    (JLL) package. Build the native library from the POUNCE repository, then
    develop the Julia package from its `Pounce.jl` directory:

    ```sh
    cargo build --release --locked -p pounce-cinterface
    ```

    ```julia
    using Pkg
    Pkg.develop(path = "/absolute/path/to/pounce/Pounce.jl")
    Pkg.add("JuMP")
    ```

    `Pounce.jl` loads the library from the repository's `target/release`
    directory, or from `ENV["POUNCE_LIBRARY_PATH"]` if it is set before
    `using Pounce`. Pounce.jl 0.1 accepts native POUNCE 0.15 to 0.20.

### Basic POUNCE example

```julia
using BMOPFTools, JuMP, Pounce

const POUNCE_OPT = optimizer_with_attributes(
    Pounce.Optimizer,
    "tol" => 1e-8,
    "max_iter" => 3000,
)

result = solve_opf(net; optimizer = POUNCE_OPT)
```

POUNCE reports its solver name as `"POUNCE"`. Because it uses Ipopt's option
names, the engine gives it the same defaults as Ipopt: the per-unit
`constr_viol_tol` of [`solve_pf`](@ref), [`solve_opf`](@ref) and
[`solve_feasibility_opf`](@ref) (see
[Zero-degree-of-freedom solves](@ref solver-square-termination); POUNCE takes
the same square-problem exit), the disabled acceptable termination of
[`solve_feasibility_opf`](@ref), and the warm-start options of
[`resolve_opf!`](@ref). Provenance records `Pounce.jl`'s package version under
`software.solver_package` and the native library's version under
`solver.version`. The native version is the one that identifies the
algorithm.

[`solve_opf`](@ref) also sets one option that Ipopt does not have:
`feral_refine = "no"`. FERAL, POUNCE's linear solver, by default runs its own
iterative refinement inside every back-solve. The interior-point method
already refines each step against the full KKT residual, so on an OPF the
inner loop repeats work. The setting was checked on the 74 multiconductor
ScalingOPF cases (the largest have over two million KKT rows) under
`OpfScaling(:zonal_ampacity)` with POUNCE 0.20.0 and FERAL 0.26.0, four
threads, both settings running side by side on one machine:

| | `feral_refine = "yes"` (FERAL's default) | `feral_refine = "no"` |
|---|---|---|
| Cases solved | 74 of 74 | 74 of 74 |
| Total iterations | 5655 | 5663 |
| Total solve time | 8611 s | 7017 s |
| Largest constraint violation | 9.9e-9 | 9.9e-9 |

71 cases take the same number of iterations; the other three take 1, 2 and 5
more (172 to 173, 83 to 85, 135 to 140). Objectives agree to a relative 1e-8
or better. Solve time falls on every case, by 2 % to 38 % (median 17 %,
19 % in total). The times are single runs on a shared machine, so read them
as ratios.

A value you set wins: `feral_refine` on the optimizer or in `solver_options`
is left alone. [`solve_pf`](@ref) and [`solve_feasibility_opf`](@ref) were not
measured and keep FERAL's default. `feral_scaling = "identity"` saves a
similar amount again on the two cases profiled but is not set: combined with
`feral_refine = "no"` it costs accuracy (the Volt-watt cap of the
exact-complementarity OPF misses its kink by a relative 2e-10, against the
1e-12 the test holds), and POUNCE issue 965 records models it slows down.
FERAL's thread count is not an option: set `ENV["RAYON_NUM_THREADS"]` before
`using Pounce`. On the two cases profiled, four threads were faster than
sixteen.

The optional engine test (`test/pounce_engine_tests.jl`, run alone through
`test/pounce/`) checks closed-form voltages, the voltage-collapse limit of a
per-unit power flow, the analytic marginal price from the KCL duals,
parameter updates, and that each option the engine sets changes what POUNCE
does. `test/pounce_droop_smooth_tests.jl` solves the Volt-var and Volt-watt
closed forms with each smooth droop encoding (`:softplus` emitted as a
registered operator and as built-in expressions, `:quadratic_spline` both
ways) and with `:convex_hull`. `droop_encoding = :swish` does not build on
POUNCE: it emits the `logistic` operator, which MOI's nonlinear parser does not
support (the same holds for Ipopt). These are focused compatibility checks,
not a claim that every device or control curve has been verified with POUNCE.

POUNCE and Ipopt can be loaded in the same Julia session. Comparing them is a
comparison of two implementations *and* of two linear solvers (FERAL against
MUMPS) unless you set `linear_solver` explicitly.

POUNCE also accepts complementarity pairs (`MOI.Complements`), which lets
[`solve_opf`](@ref), [`solve_pf`](@ref) and [`solve_feasibility_opf`](@ref)
write Volt-var/Volt-watt and DC droop laws exactly with
`droop_encoding = :complementarity` (see
[The exact law: complementarity pairs](@ref droop-complementarity)). Each such solve runs several
lowered NLP solves inside POUNCE, so it costs more than a smooth encoding;
POUNCE's `complementarity_*` options pass through `solver_options`.

In a benchmark of 150 half-hourly snapshots of three ENWL low-voltage feeders
(30, 99 and 538 buses, every PV unit with AS/NZS 4777.2 Volt-var and Volt-watt
laws, `tol = 1e-8`), the exact encoding on POUNCE was about 25 times slower
than the softplus encoding on Ipopt (geometric mean). It took hundreds of
iterations over 3 to 14 lowered solves, against 13 to 28 iterations. The
softplus surrogate missed the Volt-var law by up to 56 var per 5.25 kVA unit,
the width of the surrogate. The exact encoding met it to 1e-9 var at the median,
while the objective moved by at most 0.05 %. About 10 % of the exact solves ended
at an acceptable level rather than `LOCALLY_SOLVED`, and on the two larger
feeders about a third returned no certificate: POUNCE skips its certificate
search on a large system whose multipliers are not unique
(`W.SOL.COMPLEMENTARITY_UNCERTIFIED`). Use the exact
encoding when the law must hold at the solution, not to change the dispatch.

Near a knot the law holds only to about the square root of `tol`. POUNCE
accepts a pair when the product of its two sides is below `tol`, so each side
can be about √tol: with `tol = 1e-8`, a hinge in the knot scale can sit
at 1e-4 instead of 0. On a 175 var/V Volt-var slope next to a 240 V knot,
the benchmark saw 3.5 var of residual at a `LOCALLY_SOLVED` point with
certificate S. `result["droop_law_residual"]` reports the residual, so it is
visible. Tighten `tol` (see the warning below for `tol` under 1e-10) if that
matters.

!!! warning "Set `mu_min` when `tol` is below 1e-10"
    POUNCE 0.20 keeps its barrier parameter at or above `mu_min` (default
    1e-11), which Ipopt lowers when you ask for a tighter `tol` and POUNCE
    does not ([POUNCE issue 1336](https://github.com/jkitchin/pounce/issues/1336)).
    With `tol` below about `11 * mu_min` the complementarity residual cannot
    drop below `tol`, so a converged solve ends as `SLOW_PROGRESS` or
    `ITERATION_LIMIT` instead of `LOCALLY_SOLVED`. The point it returns is
    usually the solution, but the status no longer says so. Pass
    `"mu_min" => tol / 11` alongside `tol`:

    ```julia
    solver_options = ("tol" => 1e-11, "constr_viol_tol" => 1e-11,
                      "mu_min" => 1e-12)
    ```

    In the BMOPFTools test suite run with POUNCE as the default optimizer,
    this affected the nine solves that use `tol = 1e-11`. All nine reach
    `LOCALLY_SOLVED` with `mu_min = 1e-12` or lower.

## MadNLP: an alternative local NLP solver

[MadNLP](https://madsuite.org/MadNLP.jl/) is another interior-point local NLP
solver with a JuMP interface. It is a useful independent implementation for
solver parity checks and for experiments with alternative sparse linear
solvers; the MadNLP ecosystem also provides extensions for selected HSL,
Pardiso, and GPU-backed configurations.

### Basic MadNLP example

```julia
using BMOPFTools, JuMP, MadNLP

const MADNLP_OPT = optimizer_with_attributes(
    MadNLP.Optimizer,
    "tol" => 1e-8,
    "max_iter" => 3000,
    "print_level" => MadNLP.ERROR,
)

result = solve_opf(net; optimizer = MADNLP_OPT)
```

!!! warning "`print_level` does not mean the same thing to Ipopt and MadNLP"
    Ipopt's `print_level` is an integer from `0` (silent) to `12`. MadNLP's is
    a `MadNLP.LogLevels` enum running `TRACE` (1) through `ERROR` (6), with no
    level `0` — passing `0` throws
    `ArgumentError: invalid value for Enum LogLevels: 0` at solve time. Use
    `MadNLP.ERROR` for the quietest MadNLP log.

The same call can be written with `solver_options`:

```julia
result = solve_opf(net;
    optimizer = MadNLP.Optimizer,
    solver_options = ["tol" => 1e-9, "bound_relax_factor" => 0.0],
)
```

### MadNLP settings worth experimenting with

- `linear_solver` chooses the KKT linear algebra backend. The default is
  `MadNLP.MumpsSolver`; on a suitable installation, comparing it with another
  supported backend can be more informative than changing the nonlinear
  tolerance.
- `tol`, `max_iter`, `acceptable_tol`, and `bound_relax_factor` play roles
  similar to their Ipopt counterparts, but the defaults and implementation are
  not identical. Compare physical residuals and iteration counts, not just
  wall time.
- `hessian_approximation` can be useful when exact second derivatives are
  expensive or numerically fragile. MadNLP's exact-Hessian path is the natural
  starting point; quasi-Newton choices are an experiment, not a universally
  safer default.
- `jacobian_constant` and `hessian_constant` are performance hints. Set them
  only when the corresponding derivatives really are constant; they are not
  generic convergence switches and should not be enabled for a changing
  parameterized model without checking the formulation.
- `nlp_scaling` controls MadNLP's nonlinear-program scaling. Compare it with
  BMOPFTools' own [coordinate choice](@ref scaling-modes) rather than treating
  the two scaling layers as substitutes.

The authoritative option names and supported linear-solver types are in the
[MadNLP options reference](https://madsuite.org/MadNLP.jl/stable/options/).

## CCOpt: the exact droop law on MadNLP

CCOpt solves mathematical programs with complementarity constraints. It is
built on MadNLP: it relaxes each pair `a ⟂ b` to the Scholtes inequality
`a·b ≤ σ` and drives `σ` toward zero through a sequence of MadNLP solves. Its
JuMP interface needs two more packages, MathOptComplements (which provides the
pair reformulations) and NLPModelsJuMP. All three are in the General registry:

```julia
using Pkg
Pkg.add(["JuMP", "CCOpt", "MathOptComplements", "NLPModelsJuMP"])
```

CCOpt is the solver to use for `droop_encoding = :complementarity` (see
[The exact law: complementarity pairs](@ref droop-complementarity)) when POUNCE
is not available:

```julia
using BMOPFTools, JuMP, CCOpt, MathOptComplements, NLPModelsJuMP

result = solve_pf(net; optimizer = CCOpt.Optimizer,
                  droop_encoding = :complementarity)
```

CCOpt accepts a pair only as two variables, both nonnegative. The engine writes
each hinge as a function paired with a variable, so with MathOptComplements
loaded, BMOPFTools adds the bridges that rewrite it: a slack for the function
side, and the set type taken from the variable's bounds. It adds them only when
the attached solver accepts that form natively. It never adds
MathOptComplements' smoothing or SOS1 bridges, so Ipopt and MadNLP still refuse
the encoding.

The law holds only to CCOpt's complementarity tolerance. A solve ends
`LOCALLY_SOLVED` once every pair's product is at most `tol` (MadNLP's, 1e-8 by
default). A hinge at distance `d` volts from its knot, with knot scale `S` volts,
is then off by at most `tol·S/d` volts, capped at `√tol·S` on the knot itself.
Next to a knot that is loose. At 240.5 V, half a volt past the 240 V Volt-var
knot, CCOpt misses the closed form by 0.11 var, against 0.004 var at 250 V.
`result["droop_law_residual"]` reports the deviation at the returned point.
POUNCE re-solves pairs that are not complementary to `10·tol` and reaches about
1e-9 in the knot scale.

CCOpt reports no stationarity certificate, so `result["complementarity"]` has
`solver_certificate = nothing`. [`profile_solution`](@ref) raises
`W.SOL.COMPLEMENTARITY_UNCERTIFIED` on every CCOpt solve with pairs. Biactive
pairs, and the refusal of duals and prices at them, are handled as for POUNCE.
CCOpt's options are MadNLP's, plus the fields of `CCOpt.RelaxationOptions`
(for example `sigma_min`), and pass through `solver_options`. A model without
pairs (a smooth encoding, or no droop curves) runs on plain MadNLP, with a
warning from CCOpt; use MadNLP directly for those.

The engine test `test/ccopt_engine_tests.jl` checks Volt-var in the power flow,
the Volt-watt cap in the OPF and DC converter droop against their closed forms
in SI and per unit. Each comparison uses the bound above, computed from the
declared curve and `tol`, with a margin of 2. The test also checks that Ipopt
and MadNLP are still refused.

## ExaModels: a JuMP-to-NLPModels path

[`ExaModels.Optimizer`](https://github.com/madsuite-org/ExaModels.jl) accepts
an NLPModels-compatible solver as its first argument. Pass an optimizer
factory to BMOPFTools so JuMP can construct a fresh model for each solve:

```julia
using BMOPFTools, JuMP
import ExaModels, NLPModelsIpopt

exa_optimizer = () -> ExaModels.Optimizer(NLPModelsIpopt.ipopt)
result = solve_opf(net; optimizer = exa_optimizer)
```

The optional engine test exercises a nonlinear constant-power IVR-EN case
through this path, with ExaModels 0.12 and NLPModelsIpopt 0.11 (the compat
bounds in `test/examodels/Project.toml`). It checks the
termination status and a known bus-voltage solution. It also exercises the
staged `build_opf_model` path. This is a focused compatibility check, not a
claim that every BMOPFTools device, control curve, or ExaModels backend has
been verified. The underlying numerical solver in this example is Ipopt; use
the direct MadNLP path for an independent solver implementation comparison.

ExaModels 0.12 does not support MOI's `Silent` attribute. BMOPFTools leaves
the optimizer's output setting alone when that attribute is unavailable, so
`verbose=false` may still produce Ipopt output through this path.

## [Gurobi: the nonconvex-quadratic (global) path](@id solvers-gurobi)

[Gurobi](https://www.gurobi.com/) is a commercial optimizer exposed to JuMP by
[Gurobi.jl](https://github.com/jump-dev/Gurobi.jl). In BMOPFTools it is
appropriate for the quadratic-compatible IVR-EN subset: constant
power/current/impedance models and other features that leave the generated
JuMP model affine or quadratic. Voltage-dependent exponential laws should
remain on Ipopt or MadNLP unless you have separately verified that your exact
formulation is supported by your Gurobi version. Smooth piecewise-linear
control curves (IBR Volt-var and Volt-watt) need the encoding described next,
and an engine solve with a control profile on Gurobi has not been tested.

!!! warning "Volt-var and Volt-watt on Gurobi need `droop_encoding = :swish`"
    The engine smooths each control-curve kink with a hinge surrogate, and
    Gurobi's nonlinear interface accepts only a fixed set of operators. The
    `droop_encoding` keyword selects the surrogate (`:softplus`, the default,
    `:swish`, `:quadratic_spline`, `:cubic_spline` or `:convex_hull`), and
    `softplus` selects
    how the softplus surrogate is emitted. `test/gurobi_engine_tests.jl`
    checks the three smooth forms on a one-variable model:

    | Selection | Emits | On Gurobi |
    |:--|:--|:--|
    | default (`softplus = :user_defined`) | `MOI.UserDefinedFunction` | rejected: `MOI.UnsupportedAttribute` |
    | `softplus = :builtin` | `log1p(exp(⋅))` | rejected: `:log1p` is not a Gurobi operator |
    | `droop_encoding = :swish` | `z · logistic(z / ε)` | accepted: maps to `GRB_OPCODE_LOGISTIC` |

    That test builds the operator alone; it does not solve a network with a
    control profile. A case with a Volt-var or Volt-watt profile must select
    the encoding explicitly, or the solve fails at `optimize!`:

    ```julia
    result = solve_opf(net;
        optimizer = Gurobi.Optimizer,
        droop_encoding = :swish,
        solver_options = ["NonConvex" => 2, "OutputFlag" => 0],
    )
    ```

    `softplus = :swish` is accepted as the older spelling of the same choice.
    Gurobi's nonlinear operators need Gurobi 12.0 or newer. Swish is a
    different surrogate from softplus: it is not monotone or convex near each
    hinge, so check the resulting droop curve against the piecewise-linear
    characteristic. See [Droop curve encodings](relu_softplus_encoding.md) for
    the error analysis. `:quadratic_spline` and `:cubic_spline` emit `ifelse`
    nodes, and whether Gurobi accepts them has not been tested.

    Cases with no control profile are unaffected: the encoding matters only
    once a curve is smoothed. `droop_encoding = :convex_hull` emits no
    nonlinear operator (linear rows in the monitored voltage), so it runs on
    Gurobi as a nonconvex QCQP; it relaxes the control laws rather than
    enforcing them.

The engine's quadratic OPF constraints are generally nonconvex. Set Gurobi's
`NonConvex` parameter explicitly:

```julia
using BMOPFTools, JuMP, Gurobi

const GUROBI_OPT = optimizer_with_attributes(
    Gurobi.Optimizer,
    "NonConvex" => 2,
    "OutputFlag" => 0,
)

result = solve_opf(net; optimizer = GUROBI_OPT)
```

The equivalent BMOPFTools form is:

```julia
result = solve_opf(net;
    optimizer = Gurobi.Optimizer,
    solver_options = ["NonConvex" => 2, "OutputFlag" => 0],
)
```

`NonConvex=2` tells Gurobi to accept and solve nonconvex quadratic structure;
without it, a model containing the engine's nonconvex quadratic constraints
may be rejected. Gurobi then runs spatial branch-and-bound, which seeks a
globally optimal point within its optimality gap rather than a local
stationary point, so it is a different algorithm from Ipopt or MadNLP; compare the returned point and
independent residuals as well as the objective.

### Gurobi settings worth experimenting with

- `OutputFlag` controls Gurobi logging. Keep it at `0` in batch runs and use
  `verbose=true` plus `OutputFlag=1` while diagnosing the solve.
- `TimeLimit` is useful for bounded batch jobs. Always record whether the
  result stopped due to a time limit and whether a feasible point was returned.
- `FeasibilityTol` and `OptimalityTol` affect numerical acceptance. They are
  absolute solver tolerances, so interpret them in the model's working
  coordinates and validate the final SI result.
- `NumericFocus` asks Gurobi to spend more effort on numerical reliability.
  It can help diagnose scaling-sensitive cases, but per-unit modeling should
  be tested first.
- `Threads` and `Presolve` are useful controlled performance experiments. Fix
  them when comparing solver timings across machines or solver versions.

Gurobi environments and licenses deserve one additional caution. If many
models are solved in one process, a shared `Gurobi.Env()` can avoid acquiring
a new license token for every model, but Gurobi environments are not
thread-safe. Do not solve models concurrently through the same environment;
see the [Gurobi.jl environment guidance](https://github.com/jump-dev/Gurobi.jl#reusing-the-same-gurobi-environment-for-multiple-solves).

## [Linear solvers: MUMPS, SPRAL, HSL and Pardiso](@id solvers-linear)

An interior-point iteration is dominated by the factorization of a sparse,
symmetric, indefinite KKT matrix, so the linear solver often sets the run time
on large feeders more than the NLP solver does. Each solver path has its own
choice:

| Solver | Default | Faster options |
|:--|:--|:--|
| Ipopt (`Ipopt_jll`) | MUMPS | SPRAL (`"linear_solver" => "spral"`, built in on Julia 1.9 or newer); HSL MA27, MA57, MA77, MA86 and MA97 (`"hsllib"` and `"linear_solver"`); Pardiso from the Pardiso project (`"pardisolib"` and `"linear_solver" => "pardiso"`) |
| MadNLP | MUMPS (UMFPACK, CHOLMOD and LDL are also bundled) | MadNLPHSL (the HSL MA solvers) and MadNLPPardiso, both registered packages; MadNLP's `linear_solver` option takes the solver type, for example `"linear_solver" => MadNLPHSL.Ma57Solver` |
| POUNCE | FERAL, its own | HSL MA57, when POUNCE is built with `--features ma57` against a CoinHSL install |

HSL is free for academic use but needs a license. For Ipopt, obtain
`HSL_jll.jl` from the [HSL licensing site](https://licences.stfc.ac.uk/products/Software/HSL/LibHSL),
develop it into your environment, and pass its library:

```julia
import HSL_jll
opt = optimizer_with_attributes(Ipopt.Optimizer,
    "hsllib" => HSL_jll.libhsl_path, "linear_solver" => "ma57")
result = solve_opf(net; optimizer = opt)
```

See the [Ipopt.jl README](https://github.com/jump-dev/Ipopt.jl#linear-solvers)
for the HSL, Pardiso and SPRAL details, and the MadNLP and POUNCE documentation
for theirs. A different linear solver changes the pivoting, so iteration counts
and the local solution found can change too. Record it with the other solver
settings when you compare runs.

## [Settings that apply to all solver paths](@id solvers-common-settings)

### Start with the model coordinates

Keep the default `per_unit=true` unless you specifically need a raw-SI
comparison; `per_unit=false` is not a general way to improve a solve. Fix the
coordinate system before changing solver settings, and change one at a time.
[Choosing a scaling mode](@ref scaling-modes) compares SI, classic per-unit and
the custom [`OpfScaling`](@ref) policies, and lists the risks of per-unit
coordinates, including tolerances that are measured in base units. If an SI
solve and a per-unit solve of the same case give meaningfully different
physical results, inspect conditioning, bounds, termination and residuals
before tuning solver parameters.

### Use tolerances as an experiment, not a substitute for validation

The engine applies solver options after its own defaults, but it cannot make a
solver-specific option portable, and it cannot stop a solver from revisiting an
option during `optimize!` (see the `set_silent` caveat above). A useful
comparison fixes the case, objective, coordinate system, and stopping policy,
then changes one solver or one solver setting at a time:

```julia
configs = [
    ("ipopt", Ipopt.Optimizer, ["tol" => 1e-8]),
    ("madnlp", MadNLP.Optimizer, ["tol" => 1e-8]),
]

for (name, optimizer, options) in configs
    result = solve_opf(net; optimizer, solver_options = options)
    println(name, ": ", result["termination_status"])
end
```

Do not mix solver-specific options in a portable configuration object unless
you filter them by solver. For example, `print_level` is meaningful to Ipopt
and MadNLP, while Gurobi uses `OutputFlag`.

### [Zero-degree-of-freedom solves stop on the feasibility tolerance](@id solver-square-termination)

A power flow, or an OPF in which every device is at a fixed setpoint, has as
many equations as unknowns. There is nothing to optimize, and Ipopt treats such
a *square* problem specially: when its iteration stalls and it falls back on
its feasibility restoration, it stops as soon as the constraint violation is
below `constr_viol_tol` and returns `Feasible_Point_Found`, without driving the
residual down to `tol`. The engine reports that outcome as `LOCALLY_SOLVED`;
the raw solver status is available from [`opf_research_provenance`](@ref), or
`JuMP.raw_status` on a staged model. A well-conditioned power flow converges
past the tolerance by Newton steps and never takes this exit. A case close to
infeasibility does: a constant-power load slightly beyond the voltage-collapse
limit of its feeder, which has no power-flow solution, or a pinned OPF whose
limit is slightly too tight.

Two facts make this matter in practice:

- `constr_viol_tol` defaults to `1e-4` and is **absolute**, in the model's
  working coordinates.
- In per-unit, one unit of residual is a base quantity. At the default
  `s_base = 1 MVA`, a residual of `1e-4` in a power row is **100 W**, and in a
  KCL row on a 230 V bus (`I_base ≈ 4.3 kA`) it is about **0.4 A**.

With Ipopt in per unit, [`solve_pf`](@ref), [`solve_opf`](@ref) and
[`solve_feasibility_opf`](@ref) therefore set `constr_viol_tol = 1e-8` by
default: `1e-8` equals Ipopt's default `tol` and is 0.01 W at a 1 MVA base.
The measurements behind this choice are recorded with the constant
`_PER_UNIT_CONSTR_VIOL_TOL` in `ext/BMOPFOpfExt/core.jl`. On the OpenDSS
comparison decks it changed no power-flow iteration count, and a load as
little as 1 W beyond voltage collapse was reported `LOCALLY_INFEASIBLE`
instead of solved with that power missing. For `solve_opf`, a center-tap
transformer whose high-voltage current limit sat 1 % below the current its
fixed loads draw had been reported `LOCALLY_SOLVED` in classic, consistent and
zone-local per unit at a point that violates KCL by 1.55 A; the SI solve
reports it `LOCALLY_INFEASIBLE`, and so does the per-unit solve at the new
default. A `"constr_viol_tol"` in `solver_options` overrides the default, and
SI solves keep Ipopt's `1e-4`, which is then in watts and amperes. The setting
uses Ipopt's option names, which POUNCE shares: with any other optimizer,
including the ExaModels path, the solve warns and leaves the solver's own
tolerance in place. The default is in per-unit coordinates, so its physical
size grows with the power base: 0.01 W at 1 MVA but 10 W at 1 GVA. It narrows
the gap; it is not a physical-residual check. (`solve_feasibility_opf` also
switches off Ipopt's early "acceptable" termination.)

For most studies 100 W is negligible. It is not negligible when the result is
compared against a reference power-flow solver, when small quantities are of
interest (neutral voltages, losses on short lines), or when a constraint is
homogeneous in a small voltage, so that its whole magnitude sits below the
tolerance. In those cases solve in SI (`per_unit = false`), or tighten both
tolerances and consider a system base closer to the feeder's size:

```julia
result = solve_pf(net;
    solver_options = ["tol" => 1e-10, "constr_viol_tol" => 1e-10])

result = solve_pf(net; s_base = 1e5,           # 100 kVA feeder
    solver_options = ["constr_viol_tol" => 1e-8])
```

A problem with at least one degree of freedom is not affected in this way:
Ipopt then requires the scaled optimality error, which includes the constraint
violation, to fall below `tol` (default `1e-8`). Whatever the settings, a
status is a claim by the solver; check physical residuals in SI (see
[Verification methods & evidence](validation.md)).

### A practical solver-selection workflow

1. Start with Ipopt in per-unit coordinates and validate the solution.
2. Run POUNCE or MadNLP on the same case when you want an independent local-NLP result
   or want to investigate linear-solver performance.
3. Try ExaModels with NLPModelsIpopt when you want to check the alternate
   JuMP-to-ExaModel modeling and derivative path on a compatible case.
4. Try Gurobi when the model is in the quadratic-compatible subset and a
   Gurobi solve is useful as a cross-check or part of your deployment stack.
5. Compare objective, termination status, physical residuals, bound activity,
   and runtime. Keep the solver name, package versions, options, coordinate
   system, and result validation with the benchmark record.

For a full discussion of what the engine does and does not model, see the
[OPF engine scope and status](dev/opf_engine.md) page. For the result fields and
status conventions, see [OPF result dictionary](results.md).

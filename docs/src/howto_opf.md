# [Run, control and extend an OPF solve](@id howto-opf)

This page is for readers who have a case that passes [`analyze`](@ref) and want
to solve it: choose the entry point, set the solver and coordinates, add a
constraint of their own, or couple several snapshots in one model. The
equations the engine builds are on the [OPF model](opf.md) page; the result
keys are in the [OPF result dictionary](results.md), and
[Tabulate, export and plot a result](howto_results.md) turns a result into
tables and plots.

## Choose the entry point

The OPF extension loads when JuMP is loaded. Without an explicit `optimizer`,
the first loaded of Ipopt, MadNLP and POUNCE is used:

```julia
using BMOPFTools, JuMP, Ipopt

net    = parse_bmopf("mynetwork.json")
result = solve_opf(net)
```

| Question | Function | What it solves |
|---|---|---|
| What is the cheapest dispatch within the declared limits? | [`solve_opf`](@ref) | The OPF: generation-cost objective, every declared bound |
| What state do fixed setpoints produce? | [`solve_pf`](@ref) | A determined power flow: no objective, operational limits dropped (see [Power-flow inverter controls](opf.md#Power-flow-inverter-controls)) |
| Where would current have to be injected to make an infeasible case balance? | [`solve_feasibility_opf`](@ref), then [`diagnose_infeasibility`](@ref) | The OPF with elastic KCL slack currents (see [Feasibility relaxation](opf.md#Feasibility-relaxation)) |

All three work on a normalized copy of the input and return results in SI
units, whatever coordinates the model was solved in.

## Set the solver and coordinates

The three entry points share these keywords. Defaults are those of the
method signatures in `ext/BMOPFOpfExt/`:

| Keyword | Default | Effect |
|---|---|---|
| `optimizer` | the first loaded of Ipopt, MadNLP and POUNCE | Any JuMP-compatible optimizer; see the [solver guide](@ref solvers-choosing) |
| `solver_options` | `()` | `name => value` pairs applied as raw solver attributes after the engine's own settings, so yours win, e.g. `["max_iter" => 3000, "tol" => 1e-9]` for Ipopt |
| `verbose` | `false` | Stream the solver log instead of silencing it |
| `per_unit`, `s_base` | `true`, `1e6` VA | Build the model in per unit on `s_base`; `per_unit=false` builds it in SI. See [Units and scaling](opf.md#Units-and-scaling) |
| `scaling_policy` | `nothing` | An [`OpfScaling`](@ref) policy; takes precedence over `per_unit` and `s_base` |
| `t_index` | `1` | The time step to solve in a time-series case |
| `droop_encoding`, `softplus` | `:softplus`, `:user_defined` | How Volt-var, Volt-watt and DC droop curves are encoded; see [Droop curve encodings](relu_softplus_encoding.md) |
| `model_hook!`, `solution_hook!` | `nothing` | Formulation extension points; see below |
| `check`, `check_config` | `:none`, built-in thresholds | `solve_opf` and `solve_pf`: run [`analyze`](@ref) first, with `check_config` as its configuration; `:warn` warns on ERROR Findings and solves, `:error` throws a [`CaseCheckError`](@ref) without solving. See [When a solve does not succeed](@ref howto-opf-failed) |

`solve_opf` and `solve_feasibility_opf` also take `volt_var_watt_eps`
(default `2e-3`), the relative smoothing width of the droop curves;
`solve_pf` has no such keyword. `solve_opf` alone takes `marginal_prices`
(see [Marginal prices](marginal_prices.md)) and `duals`. `solve_pf` and
`solve_feasibility_opf` alone take the optional study floor `v_floor_pu`.

The engine's settings that use Ipopt's option names apply to Ipopt and POUNCE,
which shares those names, and are skipped with a warning for any other
optimizer: the per-unit `constr_viol_tol` of `solve_pf`, `solve_opf` and
`solve_feasibility_opf`, and the acceptable-termination settings of
`solve_feasibility_opf` (see
[Zero-degree-of-freedom solves](@ref solver-square-termination)). A per-unit
`solve_opf` with Ipopt also uses `mu_strategy = "adaptive"`
([Ipopt's barrier strategy](@ref solvers-ipopt-mu-strategy)); a value in
`solver_options` overrides each of these.

## [When a solve does not succeed](@id howto-opf-failed)

Read `result["termination_status"]` first. When it is not `OPTIMAL`,
`LOCALLY_SOLVED` or one of their `ALMOST_` forms, `solve_opf` and `solve_pf`
add `result["next_steps"]`: the diagnostics to run next, in order, each with a
stable `id`, a one-line `text`, and the `url` of the documentation page that
covers it.

```julia
result = solve_opf(net)
for step in get(result, "next_steps", [])
    println(step["id"], ": ", step["text"])
end
```

An infeasible status lists `preflight`, `feasibility_opf` and `diagnose`, the
three steps of [Diagnosing infeasibility](tutorial_infeasibility.md). Any other
failure, such as an iteration or time limit, first lists `numerics` and
`solver_settings`, because the solver stopped without a verdict on
feasibility. A status that suggests an unbounded objective (`DUAL_INFEASIBLE`,
`NORM_LIMIT`) lists `unbounded`, `numerics` and `solver_settings`, and no
infeasibility steps. Match on `id` in a script, not on `text`.

To stop a case with data errors from reaching the solver at all, pass
`check = :error`. The solve then runs [`analyze`](@ref) first and throws a
[`CaseCheckError`](@ref), which carries the ERROR Findings, instead of
solving. `check = :warn` warns and solves, and both modes record what the
check found in `result["check"]`. The check uses the built-in analysis
thresholds; pass `check_config = load_config("my_thresholds.toml")` to use the
same configuration as your own `analyze(net; config)` call. The check catches data errors, such as
crossed bounds; a case whose data is consistent but whose limits cannot all be
met passes it and still reaches the solver.

## [Add a constraint or a device: hooks](@id extending-the-formulation)

To add a constraint, swap the objective, or stamp a new device without forking
the package, pass a `model_hook!`. The engine calls it as `hook!(ctx)` after
the standard model is built and before Kirchhoff's current law is enforced and
the model is solved. Use the public extension interface:

| API | Contents |
|---|---|
| `opf_model(ctx)` | the JuMP model; `@constraint` and `@objective` work directly |
| `opf_network(ctx)` | the engine's working copy (snapshot, with per-unit applied) |
| `opf_bases(ctx)` | SI-to-working-coordinate bases, or `nothing` in SI mode |
| `opf_object(ctx, key)` | a native or extension-owned object under a semantic key |
| `opf_diagnostic_schema(ctx)` | versioned scaling, initialization, interface, and semantic-block evidence |
| `add_terminal_injection!(ctx, …)` | the supported way to add a current to KCL |

For example, to cap one generator's phase active power below its box bound:

```julia
using JuMP
result = solve_opf(net; model_hook! = ctx -> begin
    vr = opf_object(ctx, opf_bus_voltage_key("bus1", "1"))
    vi = opf_object(ctx, opf_bus_voltage_key("bus1", "1"; component=:imag))
    crg = opf_object(ctx, opf_generator_current_key("g1", 1))
    cig = opf_object(ctx,
        opf_generator_current_key("g1", 1; component=:imag))
    scale = opf_coordinate_bases(ctx, "bus1").power
    @constraint(opf_model(ctx), vr*crg + vi*cig <= 150e3 / scale)
end)
```

The model is solved in its working units: per unit by default, SI when
`per_unit=false`. Scale constants you write in a hook accordingly; the example
divides by the bus power base.

A `solution_hook!(ctx, result)` runs after the solve and before per-unit
results are converted to SI, with the model still live. In it, read
`JuMP.value` of the variables your `model_hook!` created and add your own keys
to `result`, scaled to SI with `opf_bases(ctx)`. If a hook device writes its
net terminal power to `result["custom_injection"] = Dict("p"=>…, "q"=>…)` (SI,
generator sign), [`profile_solution`](@ref) counts it in the power-balance
check; without it, a correct solve fails the verdict with a spurious
`E.SOL.POWER_BALANCE`.

The [custom formulations tutorial](tutorial_custom_formulations.md) works
through hooks of increasing reach on executed examples.

## [Couple time steps in one model: the staged API](@id staged-api)

`solve_opf` builds, solves and extracts one snapshot in a single call, so it
cannot express a constraint that couples one time step to the next, such as a
battery's state of charge. The same pipeline is also exposed as steps that
build several snapshots into one JuMP model, accept your inter-temporal
constraints, solve once, and extract each snapshot:

| Function | Role |
|---|---|
| `build_opf_model(net; model, add_objective, model_hook!, …)` | build one snapshot's devices and bounds into a shared model; no KCL, no solve |
| `generation_cost(ctx)` | that snapshot's cost-rate expression (\$/h), not yet set as the objective |
| `enforce_kcl!(ctx)` | add KCL for one snapshot |
| `optimize_opf!(ctxs...; kwargs...)` | check the contexts, add any missing KCL, and solve their shared model once |
| `extract_result(ctx; solution_hook!)` | extract one snapshot's SI result after the shared solve |

Pass the same `model` to every `build_opf_model` call, with
`add_objective=false`, so the snapshots share one optimization and one
objective. Each `ctx` keeps its own variables and KCL rows, so snapshots do not
collide; couple them through variables that a `model_hook!` publishes.

The outline below shows the order of the calls for a storage unit. It is a
skeleton, not a runnable script: `nets`, `T`, `E_max`, the hook
`battery_port!(t)` and the battery power expressions `Pexpr[t]` that it
publishes are yours to define. The
[two-snapshot energy-budget example](tutorial_custom_formulations.md#5.-Rung-3-—-two-snapshots,-one-model:-an-energy-budget)
is a complete, executed instance of the pattern.

```julia
using JuMP, Ipopt
model = JuMP.Model(with_objective_scaling(Ipopt.Optimizer))
ctxs  = [build_opf_model(nets[t]; model=model, add_objective=false,
                         model_hook! = battery_port!(t)) for t in 1:T]

# inter-temporal state of charge: SOC[t+1] = SOC[t] − P[t]·Δt, cyclic
duration_hours = fill(1.0, T)  # use the actual duration of every period
@variable(model, soc[1:T+1]); @constraint(model, soc[1] == soc[T+1])
for t in 1:T
    @constraint(model, soc[t+1] == soc[t] - Pexpr[t]*duration_hours[t])
    @constraint(model, 0 <= soc[t+1] <= E_max)
end

@objective(model, Min,
    sum(duration_hours[t] * generation_cost(ctxs[t]) for t in 1:T))
optimize_opf!(ctxs...)
results = [extract_result(c) for c in ctxs]
```

`generation_cost(ctx)` is a rate, not an interval total. A plain sum of rates
gives the same optimizer only when all periods have equal duration, and it is
not a monetary total. Weight by duration when periods differ or when you will
read the objective value as currency.

A snapshot exposes for coupling the same context object that a `model_hook!`
receives, so custom devices are declared as in the single-snapshot case.
Downstream packages should use the accessors [`opf_model`](@ref),
[`opf_network`](@ref), [`opf_bases`](@ref), [`opf_object`](@ref) and
[`add_terminal_injection!`](@ref) rather than the raw context dictionaries.
[Model extensions and sensitivities](differentiable_extensions.md) gives the
compatibility contract and the scientific limitations.

When an extension must act before native device physics is stamped, start with
[`initialize_opf_model`](@ref) and compose the public start-value, limit,
device and objective stages yourself. [`opf_build_manifest`](@ref) records the
stage order and which builder owns each native component; the
differentiable-extensions guide documents this lower-level path.

## [Pose a problem other than OPF](@id beyond-opf)

The staged API exposes the network physics, not only the dispatch problem.
`build_opf_model` adds operational limits only where the case declares them
(`v_min`, `v_max`, `i_max`), so a case without them gives a physics-only model
with the bus voltages free. With `add_objective=false` and a `model_hook!` that
sets its own objective, the same model can host estimation and fitting
problems.

For example, weighted-least-squares state estimation on a bounds-free,
load-free case (a `voltage_source` and `line`s) needs three additions in a
`model_hook!`: a free injection current at each measured bus, added with
`add_terminal_injection!` so that KCL closes with the voltages free; the
measurement functions ``h_i`` of the voltages and currents; and the objective
``\sum_i w_i (z_i - h_i)^2`` over voltage-magnitude and power-injection
measurements ``z_i`` with weights ``w_i``. The device physics, per-unit
handling and multi-snapshot coupling are reused unchanged. No executed example
of state estimation is in these docs yet.

## API reference

```@docs
solve_opf
solve_pf
solve_feasibility_opf
diagnose_infeasibility
CaseCheckError
build_opf_model
enforce_kcl!
optimize_opf!
generation_cost
extract_result
```

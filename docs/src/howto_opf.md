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
| What is the cheapest schedule over several periods, with batteries? | [`solve_multiperiod_opf`](@ref) | One OPF per period in a shared model, linked by storage energy states ([storage](@ref howto-multiperiod)) |

All of them work on a normalized copy of the input and return results in SI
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

If the outcome changes with the solver settings, the scaling mode or the
machine, look for
[a voltage that no equation fixes](@ref undetermined-voltages).

### [Parts of the network without a supply](@id howto-unsupplied-islands)

An open switch or a removed branch can leave loads on buses that no voltage
source reaches. A constant-power load has no operating point there: the solver
drives the voltage toward infinity, where the load current vanishes, and can
report success at millions of volts. `solve_pf`, `solve_opf` and
`solve_multiperiod_opf` therefore stop with an `ArgumentError` that names the
buses and the devices.

| On the disconnected part | Result |
|---|---|
| Load that is not a constant impedance, or a fixed nonzero generator or IBR | Refused |
| Lines, shunts, zero-power devices or constant-impedance loads only | Solved. A constant-impedance load settles at 0 V, which a lower voltage bound in `solve_opf` makes infeasible |
| Any of these, together with a voltage source, a generator or IBR whose P or Q can move, a Volt-var law, or a converter on a `dc_bus` | Solved. Whether that supply is large enough is left to the solver |

To continue, close the switch or restore the branch, add a supply, or remove
the named buses and their devices from the case. The engine does not remove
them for you. An IBR marked `grid_forming` does not count as a supply by that
flag, because the model does not use it.

The same happens to a load whose bus is supplied but whose current has no way back,
such as a single-phase load on a neutral that nothing ties to earth. Kirchhoff's
current law sets its current to zero, so there is no operating point, and the solves
stop with the names of the devices and the buses. What counts is whether a current can
return:

| On a neutral without a tie to earth | Result |
|---|---|
| Loads on two or three phases | Solved. The neutral shifts until the currents add up to zero |
| One load, or several loads on the same phase conductor | Refused |
| A single-phase transformer whose primary returns there, with loads on its secondary | Refused. The winding carries no current, so the transformer supplies nothing |
| Any of these, with a shunt, a capacitor, a constant-impedance load or a dispatchable generator beside them that can carry the current | Left to the solver |

The same rules hold for a phase conductor that nothing else feeds. To continue, restore the
earth or the neutral conductor. [`analyze`](@ref) reports such a part as
`E.PROV.FLOATING_NEUTRAL` if a line or switch carries the neutral.

`solve_feasibility_opf` applies both checks only where no upper voltage limit holds the
part in question: `vn_max` or `vpn_max` for a neutral, any upper limit otherwise. With a
limit, its slack currents show where the supply is missing. Without one, the slack of a
constant-power load vanishes as the voltage grows, and the result would report success.

Two cases are not checked: a solve with a `model_hook!`, a `coupling_hook!` or a
non-empty `build_spec`, because these can add a supply that the case data does not show;
and the staged API, for the same reason.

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
`E.SOL.POWER_BALANCE`. The record holds a total and no terminal currents, so
Kirchhoff's law cannot be checked per terminal and the verdict is
`indeterminate` (`W.SOL.CHECK_UNASSESSED`), not `checks_passed`.

The [custom formulations tutorial](tutorial_custom_formulations.md) works
through hooks of increasing reach on executed examples.

## [Solve several periods with storage](@id howto-multiperiod)

[`solve_multiperiod_opf`](@ref) solves one OPF over several periods jointly, so
that what happens in one period can depend on another. Each period gets the
full single-period model of [`solve_opf`](@ref); the periods are linked by
battery energy states and by any constraints you add. The BMOPF data model has
no storage fields, so a battery is an existing `ibr` (its inverter) plus a
[`MultiperiodStorage`](@ref) value that holds the energy data in Julia.
The [multiperiod tutorial](tutorial_multiperiod_storage.md) works through a
day on a feeder.

The example below is one bus with a stiff source whose energy price is 0.1
then 0.3 per kWh, set by a `time_series` profile on the source's `cost`
([time series](spec/timeseries.md)). A 2 kW load and a 5 kW battery inverter
sit on phase `a`. The battery holds 3 kWh, starts empty and must end where it
started. Because the bus has no branch, the source supplies the load minus the
battery's injection exactly, so the optimum can be checked by hand.

```@example multiperiod
using BMOPFTools, JuMP, Ipopt

bus(prices) = parse_bmopf("""
{"bus":{"src":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"grid":{"bus":"src","terminal_map":["a","b","c"],
   "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944],
   "cost":[1.0,1.0,1.0],"time_series":{"cost":"price"}}},
 "load":{"ld":{"bus":"src","terminal_map":["a","n"],"configuration":"WYE",
   "p_nom":[2000.0],"q_nom":[0.0]}},
 "ibr":{"bess":{"bus":"src","terminal_map":["a","n"],"topology":"SINGLE_PHASE",
   "prime_mover":"BESS","s_max":[5000.0],"p_min":[-5000.0],"p_max":[5000.0],
   "cost":[0.0]}},
 "time_series":{"price":{"values":$(prices)}}}
"""; from_string = true)

battery = MultiperiodStorage(ibr = "bess", energy_capacity_wh = 3000,
                             initial_energy_wh = 0, final_energy_wh = :cyclic,
                             charge_efficiency = 0.9, discharge_efficiency = 0.9)
opt = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

r = solve_multiperiod_opf(bus([0.1, 0.3]); duration_hours = 1.0,
                          storage = [battery], optimizer = opt)
b = r["storage"]["bess"]
println("status       : ", r["termination_status"])
println("total cost   : ", round(r["objective"]; digits = 4))
show1(x) = round.(x; digits = 1) .+ 0.0   # adding 0.0 turns -0.0 into 0.0
println("charge  (W)  : ", show1(b["charge_w"]))
println("discharge (W): ", show1(b["discharge_w"]))
println("energy (Wh)  : ", show1(b["energy_wh"]))
const MP_DOC_RTOL = 1e-6  # relative; a default-tolerance Ipopt solve of a closed form  # hide
@assert r["termination_status"] == "LOCALLY_SOLVED" # hide
@assert isapprox(r["objective"], 0.1 * (2 + 3 / 0.9) + 0.3 * (2 - 2.7); rtol = MP_DOC_RTOL) # hide
@assert b["status"] == "exact" # hide
```

The battery draws 3000/0.9 ≈ 3333 W in the cheap hour to store 3 kWh, and
returns 0.9 × 3000 = 2700 W in the dear one. The cost,
0.1·(2 + 3.333) + 0.3·(2 − 2.7) ≈ 0.323, is below the 0.8 of running without
the battery. With prices 0.1 and 0.11 the round trip loses money, because
0.11 × 0.9 × 0.9 < 0.1, and the battery stays idle:

```@example multiperiod
r2 = solve_multiperiod_opf(bus([0.1, 0.11]); duration_hours = 1.0,
                           storage = [battery], optimizer = opt)
println("total cost : ", round(r2["objective"]; digits = 4))
println("power (W)  : ", round.(r2["storage"]["bess"]["power_w"]; digits = 3))
@assert isapprox(r2["objective"], 0.1 * 2 + 0.11 * 2; rtol = MP_DOC_RTOL) # hide
@assert maximum(abs, r2["storage"]["bess"]["power_w"]) < 1.0 # hide
```

Profile the first result against the battery it was solved with, and against
a 2 kWh battery that the same schedule overfills:

```@example multiperiod
ok  = profile_multiperiod_solution(bus([0.1, 0.3]), r; storage = [battery])
small = MultiperiodStorage(ibr = "bess", energy_capacity_wh = 2000,
                           initial_energy_wh = 0, charge_efficiency = 0.9,
                           discharge_efficiency = 0.9)
bad = profile_multiperiod_solution(bus([0.1, 0.3]), r; storage = [small])
println("as solved   : ", ok.results["verdict"]["status"])
println("2 kWh check : ", bad.results["verdict"]["status"], " ",
        bad.results["verdict"]["failing_codes"])
@assert ok.results["verdict"]["status"] == "checks_passed" # hide
@assert "E.MP.ENERGY_BOUND" in bad.results["verdict"]["failing_codes"] # hide
```

What to know before you use it:

- **Durations are required.** `duration_hours` is one number or one per
  period. The objective is the sum over periods of duration times the
  generation cost rate, so `r["objective"]` is a cost in currency, and
  `r["period_cost"]` splits it by period. Each `r["periods"][k]` is an
  ordinary snapshot result whose `"objective"` is that period's cost rate, so
  `profile_solution(get_snapshot(net, t), r["periods"][k])` checks it like any
  snapshot.
- **A battery is an AC-side IBR.** Its total active-power injection is the net
  discharge; it must allow `p_min < 0` to charge, and with
  `dc_link_coupled = true` also `p_dc_min < 0`. An IBR with a DC side
  (`dc_bus`) is refused.
- **Efficiencies below 1 use a relaxation.** The injection is split into
  charge and discharge powers, which the model allows to be positive at the
  same time. That wastes energy, so the optimizer does it only when wasting
  energy lowers the cost, for example under a negative price. The result then
  reports `"status" => "simultaneous"` and the size in `"max_simultaneous_w"`;
  that schedule cannot be realized as reported. With both efficiencies equal to
  1 the recursion has no split and the status is `"lossless"`.
- **Limit how fast a device's power changes** with
  [`MultiperiodRamp`](@ref), passed in `ramps`. It applies to a generator,
  IBR or voltage source, on the device's total power in W per hour. Periods
  carry average powers, so the change between two periods is spread over the
  time between their midpoints, half the sum of their durations. Pass
  `initial_power_w` to limit the first period as well. Each entry of
  `r["ramps"]` reports the powers and the changes.
- **Add your own coupling** with `coupling_hook!(model, ctxs)`, called once
  after every period is built; return a JuMP expression to add it to the
  objective. [`opf_device_active_power`](@ref) gives a device's power in a
  period to write it on. `model_hook!(ctx, k)` runs per period, with the
  period's position.
- **Check the result** with [`profile_multiperiod_solution`](@ref), passing
  the same `storage` and `ramps`. It profiles every period with
  [`profile_solution`](@ref) and recomputes the stored energy and the ramp
  changes from the periods' SI device powers; `rep.results["verdict"]` states
  the outcome and the `MP` Finding codes ([Finding codes](findings.md)) name
  what failed.
- **Prices and the value of stored energy.** `marginal_prices=true` adds each
  period's marginal prices to `r["periods"][k]`, in currency per kWh like a
  snapshot's ([marginal prices](@ref marginal-prices)). Each storage
  entry carries `"energy_value_per_kwh"`, what one more kWh stored in period
  `k` would save over the horizon. With efficiencies below 1, a battery that
  idles empty or full has a range of valid values, and the solver reports one
  of them. The periods are coupled, so a limit that is active with a
  vanishing multiplier in any period adds `W.PRICE.SENSITIVITY_UNCERTAIN` to
  every period's prices.
- **Duals and the global bound.** `duals=true` adds each period's physical
  duals, per hour like its prices. `global_bound=true` writes an estimated
  lower bound on the global optimum of the whole horizon to
  `r["global_bound"]`. The keyword is experimental, and the estimate is not a
  certificate; [Multiperiod models](@ref global-bounds-multiperiod) says how
  to read it and what it costs.
- **Not covered:** a battery on a DC bus, and an exact (complementarity) model
  of charging and discharging. For those, build the model yourself with the
  staged API below.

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

[`solve_multiperiod_opf`](@ref) is this pattern with a storage model; use the
staged functions directly when you need coupling it does not offer. The
outline below shows the order of the calls for a storage unit. It is a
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
solve_multiperiod_opf
MultiperiodStorage
MultiperiodRamp
opf_device_active_power
```

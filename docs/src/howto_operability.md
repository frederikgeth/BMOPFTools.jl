# [Check the operability of a solution](@id howto-operability)

Use this guide when you have a solved OPF and want to know whether its point
is a locally isolated solution of the network's circuit equations with the
dispatch held fixed, and whether it is the solution connected to no load. The
formulation and what each result establishes are on
[Operability of a solved point](@ref operability-explained).

!!! note "Prerequisites"
    A case and a solved OPF result for it. The check itself runs no solver;
    the worked example below builds its two results in closed form.

## Run the check

Ask the solver for it, or run it on any result afterward:

```julia
result = solve_opf(net; operability=true)      # writes result["operability"]
op = check_operability(net, result)            # the same check, run later
```

To have [`profile_solution`](@ref) report it in the verdict, set
`enabled = true` in the `[solution.operability]` section of a configuration
file (see [Tune profiler thresholds](@ref howto-thresholds)), or pass a result
that carries an `operability` block. Through the JSON interface and the MCP
server, pass `operability = true` to
[`execute_solution_verification`](@ref) or `bmopf_verify_solution`.

## Read the result

Read `status` first, then `tier`:

- `status == "not_applicable"`: the case is outside the scope of the
  frozen-dispatch equations; `reasons` says why (for example a DC network).
  Nothing is said about the network.
- `status == "indeterminate"`: the result lacks a voltage, or its voltages do
  not solve the equations within the nodal-balance tolerance (`residual`
  names the worst node). Fix the result or the case before reading further.
- `status == "evaluated"`: `tier` is `none` (the Jacobian is singular),
  `local_regularity`, `local_uniqueness` or `no_load_connected`.

IBR droop laws stay on the curves the OPF modeled (`closure == "droop"`).
When `I.SOL.OPERABILITY_CONTROLLERS_FROZEN` appears, some laws were held at
their solved setpoints instead; `equilibrium["provenance"]["droop_laws_frozen"]`
gives each one's `reason` (see [Droop laws](@ref operability-droop)). Set
`solution.operability.controllers = "frozen"` to hold every setpoint.

The example below builds a source, one line and a constant-power load, and
checks its two solutions at the same demand. Both are regular; only the
high-voltage one is connected to no load.

```@example operability
using BMOPFTools

V0 = 230.0; Z = 0.5 + 0.3im; S = 10_000.0 + 4_000.0im
net = Dict{String,Any}(
    "bus" => Dict{String,Any}(
        "s" => Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"]),
        "l" => Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])),
    "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
        "bus" => "s", "terminal_map" => ["a"], "v_magnitude" => [V0], "v_angle" => [0.0])),
    "line" => Dict{String,Any}("l1" => Dict{String,Any}("bus_from" => "s", "bus_to" => "l",
        "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
        "R_series_1_1" => real(Z), "X_series_1_1" => imag(Z))),
    "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "l", "terminal_map" => ["a", "n"],
        "configuration" => "WYE", "model" => "constant_power",
        "p_nom" => [real(S)], "q_nom" => [imag(S)])))

# The two roots of |V|⁴ − (V0² − 2c)|V|² + |Z|²|S|² = 0, c = Re(Z conj(S)).
c = real(Z * conj(S))
roots = [((V0^2 - 2c) + b * sqrt((V0^2 - 2c)^2 - 4abs2(Z) * abs2(S))) / 2 for b in (1, -1)]
voltage(m2) = (m2 + conj(Z) * S) / V0
terminal(v) = Dict{String,Any}("vr" => real(v), "vi" => imag(v))
result(V) = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED",
    "bus" => Dict{String,Any}(
        "s" => Dict{String,Any}("a" => terminal(V0), "n" => terminal(0.0)),
        "l" => Dict{String,Any}("a" => terminal(V), "n" => terminal(0.0))))

high = check_operability(net, result(voltage(roots[1])))
low = check_operability(net, result(voltage(roots[2])))
@assert high["regular"] && low["regular"]
@assert high["tier"] == "no_load_connected"
@assert low["tier"] == "local_uniqueness"
@assert low["certificate"]["outcome"] == "excludes_candidate"
(high = (abs(voltage(roots[1])), high["tier"]), low = (abs(voltage(roots[2])), low["tier"]))
```

The low-voltage solution is regular and Kantorovich's conditions hold around
it, so it is locally unique. It lies outside the region around the no-load
voltages that holds the only connected solution, so the check raises
`W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION` and its tier stops at
`local_uniqueness`.

## Read the load-scale bound

`certificate["load_scale_lower_bound"]` is the largest uniform scale of every
voltage-dependent injection, the frozen dispatch included, for which the
certificate holds on one region. Above 1, the solved demand is certified;
below 1, the certificate is inconclusive at the solved demand, which says
nothing about whether a solution exists:

```@example operability
high["certificate"]["load_scale_lower_bound"]
```

For this case the bound equals ``V_0^2 / (4|Z||S|)``:

```@example operability
bound_rtol = 1e-12   # the check and the formula differ only by rounding
@assert isapprox(high["certificate"]["load_scale_lower_bound"], V0^2 / (4abs(Z) * abs(S)); rtol=bound_rtol)
V0^2 / (4abs(Z) * abs(S))
```

## Read the limit margins

`limit_margins` says which voltage or line-current limit the solved point
reaches first when the load grows or shrinks, or the IBR export does, and
after what fraction of the solved value. Declare the limits on the case
(`v_min`/`v_max`, `vpn_*`, `vpp_*` on buses, `i_max` on lines), then read the
first limit in each sense:

```@example operability
net["bus"]["l"]["v_min"] = [190.0]
net["line"]["l1"]["i_max"] = [80.0]
margins = check_operability(net, result(voltage(roots[1])))["limit_margins"]
load = only(d for d in margins["directions"] if d["direction"] == "load")
@assert load["increase"]["limit_kind"] == "v_min" && !load["increase"]["violated"]
(limit = load["increase"]["limit_kind"], extra_load = load["increase"]["delta"])
```

Here the load can grow by about that fraction before the voltage at bus `l`
reaches 190 V. The value extrapolates the tangent at the solved point to
first order: it is accurate for small margins and an estimate for large ones,
not a certified margin. The `ibr_active_power` direction answers the same
question for more IBR export, the usual cause of overvoltage on LV feeders.

## Read the grid strength

`grid_strength["ibrs"]` gives, for each IBR, the Thevenin impedance of the
passive network seen by the unit, its short-circuit power and its
short-circuit ratio (`scr`). Below `scr_min` (3 by default) the check raises
`W.SOL.OPERABILITY_WEAK_GRID`. Voltage sources are ideal, so the ratio counts
only the impedance in the case: model the upstream network (a line from the
source bus with the upstream impedance) for a realistic value.

## Read the regulation reserve

`regulation_reserve` lists the free taps with their position in the range,
and each IBR coil with the reactive power it can still inject or absorb, the
active power it can still shed, the limits that bind and, under a Volt-var
law, whether the law is `responsive`, in its `deadband` or saturated. When a
tap is at a bound, an IBR at a reactive or rating limit, or a Volt-var law
saturated, the check raises `I.SOL.OPERABILITY_REGULATION_RESERVE`. Start
from `regulation_reserve["summary"]` for the totals.

## Tune the check

The `[solution.operability]` keys are listed in the
[configuration reference](@ref config-reference). The ones you are most likely
to change:

- `near_singular_ratio`: the warning threshold on ``\sigma_\min`` relative to
  the linear part. It is a screen, not a margin.
- `certificate_max_coils` and `kantorovich_max_size`: budgets for the two
  checks that need one sparse solve per coil or per coordinate. Above them,
  the check reports `not_assessed` with the reason.
- `scr_min`: the short-circuit ratio below which an IBR connection counts as
  weak.
- `limit_margins`, `grid_strength` and `regulation_reserve`: set `false` to
  skip those stages.
- `reserve_rtol`: how close to a bound a tap or an IBR counts as at it.
- `s_base_VA`: the power base of the reported singular values. The verdict
  does not depend on it.

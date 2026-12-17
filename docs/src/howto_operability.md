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

To have [`profile_solution`](@ref) report it in the verdict, and in an
Operability section of the Markdown report ([`render_solution`](@ref)), set
`enabled = true` in the `[solution.operability]` section of a configuration
file (see [Tune profiler thresholds](@ref howto-thresholds)), or pass a result
that carries an `operability` block. Through the JSON interface and the MCP
server, pass `operability = true` to
[`execute_solution_verification`](@ref) or `bmopf_verify_solution`; on the
command line, add `--operability` to `bin/bmopf verify-solution`. The recipe
`recipes/verify_operability` runs it on the two roots of one load.

## Read the result

`op["summary"]["headline"]` states the answer of every stage in one paragraph;
the rest of `summary` holds the same answers as fields (see
[Operability report reference](@ref operability-reference-summary)). For the
detail, read `status` first, then `tier`:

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
certificate holds on one region, the best over the regions tried
(`region_at_bound`). Below 1 the certificate cannot cover the solved demand,
which says nothing about whether a solution exists:

```@example operability
high["certificate"]["load_scale_lower_bound"]
```

`certificate["regions"]` gives each region's own bound. For the region within
a fraction of the no-load voltage, this case's bound is ``V_0^2 / (4|Z||S|)``;
the shifted regions reach a little further, and none reaches the nose:

```@example operability
bound_rtol = 1e-12   # the check and the formula differ only by rounding
uniform = only(r for r in high["certificate"]["regions"] if r["name"] == "no_load_uniform")
@assert isapprox(uniform["load_scale_lower_bound"], V0^2 / (4abs(Z) * abs(S)); rtol=bound_rtol)
nose = V0^2 / (2 * (real(Z * conj(S)) + abs(Z) * abs(S)))
@assert uniform["load_scale_lower_bound"] <= high["certificate"]["load_scale_lower_bound"] < nose
[(r["name"], r["load_scale_lower_bound"]) for r in high["certificate"]["regions"]]
```

The region within a fraction of the no-load voltage reaches
``(1 + \cos\varphi)/2`` of the nose, with ``\varphi`` the angle between the
line impedance and the load:

```@example operability
φ = angle(Z) - angle(S)
@assert isapprox(uniform["load_scale_lower_bound"] / nose, (1 + cos(φ)) / 2; rtol=bound_rtol)
(φ_degrees = rad2deg(φ), share_of_nose = uniform["load_scale_lower_bound"] / nose)
```

## Read the limit margins

`limit_margins` says which limit the solved point reaches first when the
load grows or shrinks, or the IBR export does, and after what fraction of the
solved value. Declare the limits on the case (`v_min`/`v_max`, `vpn_*`,
`vpp_*` on buses, `i_max` on lines and transformers, `s_max` and `i_max` on
generators and IBRs), then read the first limit in each sense:

```@example operability
net["bus"]["l"]["v_min"] = [190.0]
net["line"]["l1"]["i_max"] = [80.0]
margins = check_operability(net, result(voltage(roots[1])))["limit_margins"]
load = only(d for d in margins["directions"] if d["direction"] == "load")
@assert load["increase"]["limit_kind"] == "v_min" && !load["increase"]["violated"]
(limit = load["increase"]["limit_kind"], extra_load = load["increase"]["delta"],
 far = load["increase"]["beyond_horizon"])
```

Here the load can grow by about that fraction before the voltage at bus `l`
reaches 190 V. The value extrapolates the tangent at the solved point to
first order: it is accurate for small margins and an estimate for large ones,
not a certified margin. `beyond_horizon` marks a margin larger than
`limit_margin_horizon`, where the value only says that the limit is far.

The `ibr_active_power` direction answers the same question for more IBR
export, the usual cause of overvoltage on LV feeders. Add a rooftop PV unit
exporting 6 kW at bus `l` (the load at that bus draws less, so the case
solves with a high voltage), declare a `v_max`, and read the first limit as
the export grows, the unit's grid strength and its reserve:

```@example operability
pv_net = deepcopy(net)
pv_net["bus"]["l"]["v_max"] = [245.0]
pv_net["load"]["ld"]["p_nom"] = [1_000.0]; pv_net["load"]["ld"]["q_nom"] = [400.0]
pv_net["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}("bus" => "l",
    "terminal_map" => ["a", "n"], "topology" => "SINGLE_PHASE", "s_max" => [7_000.0],
    "p_min" => [0.0], "p_max" => [6_000.0], "q_min" => [-3_000.0], "q_max" => [3_000.0]))
P, Q = 6_000.0, 0.0
S_net = complex(1_000.0, 400.0) - complex(P, Q)   # net demand at bus l
c_pv = real(Z * conj(S_net))
m2 = ((V0^2 - 2c_pv) + sqrt((V0^2 - 2c_pv)^2 - 4abs2(Z) * abs2(S_net))) / 2
V_pv = (m2 + conj(Z) * S_net) / V0
pv_result = result(V_pv)
pv_result["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}("a" => Dict{String,Any}("pg" => P, "qg" => Q)))
pv = check_operability(pv_net, pv_result)
export_ = only(d for d in pv["limit_margins"]["directions"] if d["direction"] == "ibr_active_power")
@assert export_["increase"]["limit_kind"] == "s_max" && !export_["increase"]["violated"]
@assert export_["increase"]["delta"] ≈ 7_000.0 / 6_000.0 - 1   # |S| = P(1 + δ) at Q = 0
coil = only(pv["regulation_reserve"]["coils"])
@assert coil["q_absorb_reserve_var"] ≈ 3_000.0   # q_min binds before the rating circle √(7000² − 6000²)
(first_limit = export_["increase"]["limit_kind"], extra_export = export_["increase"]["delta"],
 scr = only(pv["grid_strength"]["ibrs"])["scr"], q_absorb_var = coil["q_absorb_reserve_var"])
```

```@example operability
pv["summary"]["headline"]
```

The unit's own rating binds first: at Q = 0 its apparent power is the
export, so 7 kVA is reached after 1/6 more, before bus `l` reaches 245 V.
Raise `s_max` and the first limit becomes the bus voltage. The unit can
still absorb 3 kvar to pull the voltage down, its `q_min`; the rating
circle would allow 3.6 kvar at 6 kW. The short-circuit ratio counts only the
line impedance, since the source is ideal.

## Read the grid strength

`grid_strength["ibrs"]` gives, for each IBR, the Thevenin impedance of the
passive network seen by the unit, its short-circuit power and its
short-circuit ratio (`scr`), and the multi-infeed ratio (`scr_interaction`)
that also counts its neighbors. When units fall below `scr_min` (3 by
default) the check raises `W.SOL.OPERABILITY_WEAK_GRID` once per feeder
section (`section`: the buses joined by lines and closed switches), naming the
weakest unit and the number of weak ones. Voltage sources are ideal, so the ratio counts
only the impedance in the case: model the upstream network (a line from the
source bus with the upstream impedance) for a realistic value.

## Read the regulation reserve

`regulation_reserve` lists the free taps with their position in the range,
and each generator and IBR coil with the reactive power it can still inject
or absorb, the active power it can still shed or add (up to `p_max`, or a
binding Volt-watt cap), the limits that bind and, under a Volt-var law,
whether the law is `responsive`, in its `deadband` or saturated. When a tap
is at a bound, a coil at a reactive or rating limit, or a Volt-var law
saturated, the check raises `I.SOL.OPERABILITY_REGULATION_RESERVE`. Start
from `regulation_reserve["summary"]` for the totals.

## Tune the check

The `[solution.operability]` keys are listed in the
[configuration reference](@ref config-reference). The ones you are most likely
to change:

- `near_singular_ratio`: the warning threshold on ``\sigma_\min`` relative to
  the linear part. It is a screen, not a margin.
- `certificate_max_coils` and `kantorovich_max_size`: budgets for the
  certificate (one sparse solve per coil) and the Kantorovich test (one sparse
  Cholesky factorization). Above them, the check reports `not_assessed` with
  the reason.
- `scr_min`: the short-circuit ratio below which an IBR connection counts as
  weak.
- `limit_margins`, `grid_strength` and `regulation_reserve`: set `false` to
  skip those stages.
- `reserve_rtol`: how close to a bound a tap or a coil counts as at it.
- `limit_margin_horizon`: the margin above which a first-order estimate is
  marked `beyond_horizon`.
- `s_base_VA`: the power base of the reported singular values. The verdict
  does not depend on it.

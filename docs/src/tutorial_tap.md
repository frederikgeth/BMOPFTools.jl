# [Transformer tap optimization](@id tap-optimisation)

This tutorial is for engineers and researchers who want the OPF to choose
transformer tap settings. Afterward you can make an on-load tap-changer (OLTC)
or regulator tap a continuous decision variable in [`solve_opf`](@ref), read the
solved tap and whether its bound binds, trace a tap schedule over load, and check
what rounding to a discrete regulator step costs.

Most distribution transformers and every step-voltage regulator carry a tap: a
small, switchable change to the turns ratio that trades primary against secondary
voltage. Too low a secondary voltage and the feeder end under-voltages; too high
and it over-voltages. A classical regulator picks its tap from a local voltage
measurement. The tap that gives the lowest losses with all buses in band depends
on the network and the load, so this page lets the OPF choose it.

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`, `JuMP` and `Ipopt`
    (`Pkg.add(["JuMP", "Ipopt"])`), and the JSON input format from the
    [end-to-end tutorial](tutorial_end_to_end.md). The result-dictionary layout
    is documented in [OPF result dictionary](results.md). Building this page
    runs ten Ipopt OPF solves on two- and three-bus cases, a few seconds on a
    laptop. The [VVWO tutorial](tutorial_vvwo.md) covers the complementary
    voltage-control lever, IBR droop, on a real LV feeder.

## The model

A transformer tap is exposed with the same implicit free-variable pattern as
generators and IBRs: bounds make it optimizable.

- Ordinary transformers (`single_phase`, `center_tap`, `delta_wye`, `wye_delta`)
  take a dimensionless multiplier `tap` on the nominal from-side ratio
  ``N_0 = v_{\text{nom,from}}/v_{\text{nom,to}}`` (the `v_nom_from`/`v_nom_to`
  fields), with `tap_min`/`tap_max`. For
  `center_tap` this taps the HV winding, so both LV legs scale together.
- Regulator subtypes (`single_phase_autotransformer`, `open_delta_regulator`) make
  their native `tap_ratio` free with `tap_ratio_min`/`tap_ratio_max`.

`n_winding` is the one subtype without tap support: its ratio is always held at
the nominal turns ratio. Supplying a tap field on an `n_winding` transformer or
its windings raises `ArgumentError` at native OPF-build time. Use a supported
two-bus subtype when tap regulation is required.

If `tap_min < tap_max` the tap becomes a decision variable; otherwise it is fixed.
The solved tap ``t`` enters the winding constraints as the effective ratio
``N = N_0\cdot t``, and the constraints stay quadratic in ``t``; at ``t = 1`` the
model is the fixed-tap transformer. The leakage referral under tap and the
per-subtype equations are in
[Continuous tap optimization](opf_transformers.md#Continuous-tap-optimisation).

```@example tap
using BMOPFTools, JuMP, Ipopt
const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)
solved(r) = r["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL","ALMOST_LOCALLY_SOLVED")
const VTOL = 0.05  # V; Ipopt constraint-violation tolerance (1e-4 per unit) on a ~240 V bus, with margin  # hide
nothing # hide
```

## 1. A single-phase feeder that needs its tap

An 11 kV / 240 V, 50 kVA single-phase transformer feeds a heavy 40 kW + 13 kVAr load.
The source has a unit cost, so minimizing it minimizes imported power, which with a fixed load is the losses.

```@example tap
zbf = 11_000.0^2 / 50_000.0
zbt =    240.0^2 / 50_000.0
feeder(tapfields, vbounds) = parse_bmopf("""
{"bus":{
   "hv":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
   "lv":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]$vbounds}},
 "voltage_source":{"src":{"bus":"hv","terminal_map":["1"],
     "v_magnitude":[11000.0],"v_angle":[0.0],"cost":[1.0]}},
 "load":{"ld":{"bus":"lv","terminal_map":["1","n"],
     "configuration":"SINGLE_PHASE","p_nom":[40000.0],"q_nom":[13000.0]}},
 "transformer":{"single_phase":{"t1":{
     "bus_from":"hv","bus_to":"lv",
     "terminal_map_from":["1","n"],"terminal_map_to":["1","n"],
     "v_nom_from":11000.0,"v_nom_to":240.0,"s_rating":50000.0,
     "r_series_from":$(0.01*zbf),"x_series_from":$(0.04*zbf),
     "r_series_to":$(0.01*zbt),"x_series_to":0.0$tapfields}}}}
"""; from_string=true)

vlv(r) = round(r["bus"]["lv"]["1"]["vm"], digits=2)
ploss(r) = round(r["losses"]["p_loss"], digits=1)
nothing # hide
```

At the fixed nominal tap the secondary sags below 236 V:

```@example tap
r0 = solve_opf(feeder("", ""); optimizer = OPT)
println("fixed tap = 1.0 :  |V_lv| = ", vlv(r0), " V,  losses = ", ploss(r0), " W")
@assert solved(r0) && vlv(r0) < 236  # hide
```

A 236 V lower limit is therefore infeasible at the nominal tap. The load and
source are fixed, so there is no dispatch lever:

```@example tap
r_lim = solve_opf(feeder("", ""","v_min":[236.0],"v_max":[246.0]"""); optimizer = OPT)
println("fixed tap, [236,246] V band  → ", r_lim["termination_status"])
@assert !solved(r_lim)
nothing # hide
```

Now free the tap over ``[0.9, 1.1]`` and re-solve. The optimizer lowers the tap (a
lower from-side ratio raises the secondary), pulling the feeder back into band and
cutting losses at the same time:

```@example tap
free = ""","tap":1.0,"tap_min":0.9,"tap_max":1.1"""
rf = solve_opf(feeder(free, ""","v_min":[236.0],"v_max":[246.0]"""); optimizer = OPT)
t★ = rf["transformer"]["t1"]["tap"]
println("free tap  →  status = ", rf["termination_status"])
println("  optimal tap   = ", round(t★, digits=4), "   (binding bound: ",
        rf["transformer"]["t1"]["tap_binding"], ")")
println("  |V_lv|        = ", vlv(rf), " V")
println("  losses        = ", ploss(rf), " W   (was ", ploss(r0), " W at tap 1.0)")
@assert solved(rf) && 0.9 < t★ < 1.0 && ploss(rf) < ploss(r0)  # hide
@assert abs(rf["bus"]["lv"]["1"]["vm"] - 246.0) < VTOL  # hide
```

With the tap free, the infeasible feeder becomes feasible and losses fall. The
optimum puts the LV bus on its 246 V ceiling. The result also reports whether the
tap bound is binding. A binding tap means the regulation range is exhausted and
another lever, such as a second regulator, DER, or reconductoring, is needed.

## 2. The tap is load-dependent: a tap schedule

Because the right tap depends on loading, sweeping the load traces the tap an OLTC
should follow, an optimized tap schedule. The sweep stops at 1.1 times the base
load: at 1.3 times, the 52 kW + 16.9 kVAr load exceeds the 50 kVA transformer
rating.

```@example tap
taps, vms = Float64[], Float64[]  # hide
for mult in (0.4, 0.7, 1.0, 1.1)
    net = feeder(free, ""","v_min":[232.0],"v_max":[250.0]""")
    net["load"]["ld"]["p_nom"] = [40000.0 * mult]
    net["load"]["ld"]["q_nom"] = [13000.0 * mult]
    r = solve_opf(net; optimizer = OPT)
    @assert solved(r)  # hide
    push!(taps, r["transformer"]["t1"]["tap"]); push!(vms, r["bus"]["lv"]["1"]["vm"])  # hide
    println("load ×", mult, "  →  tap = ", round(r["transformer"]["t1"]["tap"], digits=4),
            ",  |V_lv| = ", vlv(r), " V")
end
@assert issorted(taps; rev = true)  # hide
@assert all(v -> abs(v - 250.0) < VTOL, vms)  # hide
```

At every load level the optimum holds the LV bus on its 250 V ceiling, and the tap
is lowered further as load grows to keep it there (a lower multiplier raises the
secondary). This tap-vs-load curve is the optimized schedule a
line-drop compensator approximates, here derived directly from the network optimum.

## 3. Continuous vs. a real discrete regulator

A physical regulator moves in discrete steps (a 32-step ±10 % regulator has
0.625 %/step). The continuous optimum is a relaxation of that discrete choice, so
its losses are a lower bound on what a real step reaches (for these local
optima). Fix the tap
at the two neighboring steps and re-solve with the same voltage band:

```@example tap
step = 0.10 / 16                      # ±10 % over 32 steps
band = ""","v_min":[236.0],"v_max":[246.0]"""
println("continuous     tap = ", round(t★, digits=5), "  |V_lv| = ", vlv(rf),
        " V,  losses = ", ploss(rf), " W")
rsteps = Dict{String,Any}()  # hide
for (label, t) in (("step below", 1 + floor((t★ - 1) / step) * step),
                   ("step above", 1 + ceil((t★ - 1) / step) * step))
    r = solve_opf(feeder(""","tap":$t""", band); optimizer = OPT)   # tap fixed
    rsteps[label] = r  # hide
    print(rpad(label, 15), "tap = ", round(t, digits=5), "  → ", r["termination_status"])
    solved(r) ? println("  |V_lv| = ", vlv(r), " V,  losses = ", ploss(r), " W") : println()
end
@assert !solved(rsteps["step below"])  # hide
@assert solved(rsteps["step above"]) && ploss(rsteps["step above"]) >= ploss(rf)  # hide
```

The continuous optimum sits on the 246 V ceiling, so the step that boosts the
secondary further (the lower tap) breaks the band, while the other step stays
inside it at a small loss penalty. Rounding has to respect the binding
constraint, so the nearest step is not always usable. The continuous solution
tells you which constraint binds and how much discretization costs.

## 4. Three-phase Dy

The same three tap fields work for a three-phase delta-wye transformer. Here a
500 kVA, 11 kV(Δ) / 415 V(Y) unit feeds a balanced load; freeing the tap holds the
LV bus in a 236–240 V band. (The delta source is set per phase-to-ground, i.e.
``11\,\text{kV}/\sqrt3 = 6350.85`` V; the wye secondary is reported phase-to-neutral.)

```@example tap
zf = 11_000.0^2 / 500_000.0
zt =    415.0^2 / 500_000.0
dy(tapfields, vb) = parse_bmopf("""
{"bus":{
   "hv":{"terminal_names":["1","2","3"]},
   "lv":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]$vb}},
 "voltage_source":{"src":{"bus":"hv","terminal_map":["1","2","3"],
     "v_magnitude":[6350.85,6350.85,6350.85],
     "v_angle":[0.0,-2.0944,2.0944],"cost":[1.0,1.0,1.0]}},
 "load":{"ld":{"bus":"lv","terminal_map":["1","2","3","n"],"configuration":"WYE",
     "p_nom":[110000.0,110000.0,110000.0],"q_nom":[35000.0,35000.0,35000.0]}},
 "transformer":{"delta_wye":{"t1":{
     "bus_from":"hv","bus_to":"lv",
     "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3","n"],
     "v_nom_from":11000.0,"v_nom_to":415.0,"s_rating":500000.0,
     "r_series_from":$(0.01*zf),"x_series_from":$(0.02*zf),
     "r_series_to":$(0.01*zt),"x_series_to":$(0.02*zt)$tapfields}}}}
"""; from_string=true)

rdy = solve_opf(dy(""","tap":1.0,"tap_min":0.95,"tap_max":1.05""",
                   ""","v_min":[236.0,236.0,236.0],"v_max":[240.0,240.0,240.0]""");
                optimizer = OPT)
println("Dy free tap  →  status = ", rdy["termination_status"],
        ",  tap = ", round(rdy["transformer"]["t1"]["tap"], digits=4))
for t in ("1","2","3")
    println("  |V_lv.", t, "| = ", round(rdy["bus"]["lv"][t]["vm"], digits=2), " V")
end
@assert solved(rdy)  # hide
@assert all(236 - VTOL <= rdy["bus"]["lv"][t]["vm"] <= 240 + VTOL for t in ("1","2","3"))  # hide
```

The load is balanced, so the optimizer boosts all three LV phases together into
the band with a single tap. This is the three-phase analogue of Section 1, with
no per-phase code changes. For `delta_wye` and `wye_delta` the delta-arm leakage
is referred under tap as described in
[Continuous tap optimization](opf_transformers.md#Continuous-tap-optimisation).

## Scope

Free taps work on every two-bus subtype (`single_phase`, `center_tap`,
`wye_delta`, `delta_wye`, and the regulators), and the voltage drop stays degree 2
in the tap variables. Free taps on `n_winding` transformers, taps on the to side,
and discrete tap steps are not modeled; round the continuous tap as in Section 3.
The per-subtype equations are in
[Transformer equations in the OPF](@ref Continuous-tap-optimisation).

## Validation

The optimized tap is cross-checked against OpenDSS in
`test/powerflow_comparison_tests.jl` (the *optimized tap vs OpenDSS* test sets):
the tap ``t^\star`` is set on the corresponding OpenDSS winding, the power flow
is solved, and the node voltages are compared with the OPF solution. For the
`single_phase`, `delta_wye`, and `center_tap` cases each node voltage must agree
within the shared OpenDSS-oracle tolerance of `test/tolerances.jl`
(`ORACLE_PF_ATOL_V` = 0.01 V or `ORACLE_PF_RTOL` = 2e-4 relative, whichever is
larger). The `center_tap` case, on a 5 km feeder with heavy unequal leg loads, also
compares total losses, at rtol 0.08. That loss bound is wide because of a known
`center_tap` leakage-model deviation at this extreme boost point, so OPF and
OpenDSS losses there do not agree to the 3 % used for the fixed-tap `center_tap`
comparisons. A further test asserts that the free-tap model reproduces a fixed-tap
re-solve at ``t^\star`` to atol 1e-3 V. The
[circuit-equation verification page](verification/circuit_equations.md) lists the
transformer evidence as a whole.

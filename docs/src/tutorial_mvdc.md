# [MVDC/LVDC converter stations — feeder balancing as an optimization](@id MVDC/LVDC-converter-stations-—-feeder-balancing-as-an-optimisation)

This tutorial is for engineers and researchers who want to model MVDC/LVDC
converter stations: back-to-back soft open points (SOPs), MVDC ties, and DC
feeders. Afterward you can build a station from `ibr` converters that share a
`dc_bus`, let [`solve_opf`](@ref) choose the power transfer between AC feeders,
set up DC-voltage control with a master converter or V–P droop, and model a
resistive DC tie. There is no separate converter object: an AC/DC converter is an
`ibr` that carries a `dc_bus` reference, and several converters sharing one
`dc_bus` form a station. The DC side balances active power, so the station can
route power between AC feeders that the AC topology alone could not.

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`, `JuMP` and `Ipopt` installed, and the
    JSON input format from the [bundled first-case walkthrough](first_case.md).
    Building this page runs eight Ipopt OPF solves on cases of two to three AC
    buses, a few seconds on a laptop. The DC terminal, pole, return, and
    grounding rules used below are in the [conventions](@ref dc-network).

## [Feeder balancing with a soft open point](@id Why-this-is-an-optimisation,-not-a-simulation)

A normally open tie leaves two feeders radial, and a power flow gives one
determined answer. Replace the tie with a soft open point and the power split
across it becomes a decision variable, so the best split is the solution of an
optimization problem. The literature poses the SOP and MVDC benefits this way:
feeder load balancing, loss reduction, voltage support, and DG hosting capacity
([1](@ref refs-mvdc), [2](@ref refs-mvdc), [3](@ref refs-mvdc)). This page
reproduces the simplest of these, loss-minimizing feeder balancing, as one OPF.

## The case: one substation, two unevenly loaded feeders

A single substation feeds two feeders of equal impedance (`R = 1 Ω` each). One
feeder carries 50 kW, the other 10 kW. An SOP ties the two feeder ends through a
DC bus, so the MVDC subsystem is embedded in one AC system, the way a real SOP is
deployed.

```@example mvdc
using BMOPFTools, JuMP, Ipopt
const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)
solved(r) = r["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL","ALMOST_LOCALLY_SOLVED")  # hide
const PTOL = 1.0   # W; Ipopt tolerance on 10–60 kW converter powers, with margin  # hide
const VTOL = 0.05  # V; Ipopt tolerance on a ~1500 V DC pole, with margin  # hide

sop_case() = parse_bmopf("""
{"bus":{
   "sub":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
   "a":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],"v_min":[600.0],"v_max":[1100.0]},
   "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],"v_min":[600.0],"v_max":[1100.0]}},
 "linecode":{"lc":{"R_series_1_1":1.0,"X_series_1_1":0.0}},
 "line":{
   "La":{"bus_from":"sub","bus_to":"a","terminal_map_from":["1"],"terminal_map_to":["1"],"length":1.0,"linecode":"lc"},
   "Lb":{"bus_from":"sub","bus_to":"b","terminal_map_from":["1"],"terminal_map_to":["1"],"length":1.0,"linecode":"lc"}},
 "voltage_source":{
   "s":{"bus":"sub","terminal_map":["1","n"],"v_magnitude":[1000.0,0.0],"v_angle":[0.0,0.0],"cost":[1.0]}},
 "load":{
   "La_load":{"bus":"a","terminal_map":["1","n"],"configuration":"SINGLE_PHASE","p_nom":[50000.0],"q_nom":[0.0]},
   "Lb_load":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE","p_nom":[10000.0],"q_nom":[0.0]}},
 "ibr":{
   "vA":{"bus":"a","terminal_map":["1","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC","s_max":[60000.0],"dc_bus":"dc","dc_terminal_map":["p","m"],"dc_control":"V","dc_v_set":1500.0},
   "vB":{"bus":"b","terminal_map":["1","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC","s_max":[60000.0],"dc_bus":"dc","dc_terminal_map":["p","m"]}},
 "dc_bus":{
   "dc":{"terminal_names":["p","m"],"pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
         "v_dc_min":[1400.0,0.0],"v_dc_max":[1800.0,0.0]}},
 "dc_grounding":{"g":{"dc_bus":"dc","terminal":"m"}}}
"""; from_string=true)

res = solve_opf(sop_case(); optimizer = OPT)
println("vA pg   : ", round(res["ibr"]["vA"]["1"]["pg"], digits=0), " W  (SOP delivers into the heavy feeder)")
println("vB pg   : ", round(res["ibr"]["vB"]["1"]["pg"], digits=0), " W  (SOP draws from the light feeder)")
println("v_dc    : ", round(res["dc_bus"]["dc"]["p"]["v_dc"], digits=1), " V")
println("p_loss  : ", round(res["losses"]["p_loss"], digits=0), " W")
@assert solved(res)  # hide
@assert abs(res["ibr"]["vA"]["1"]["pg"] - 20e3) < PTOL && abs(res["ibr"]["vB"]["1"]["pg"] + 20e3) < PTOL  # hide
```

The source carries a `cost`, so minimizing generation cost minimizes the power it
must supply. With the loads fixed, that is the network loss. The two
converters share `dc_bus = "dc"`, which is what makes them one station; each spans
the pole `p` and the grounded metallic return `m`. Per-converter results live under
`res["ibr"][id]["1"]["pg"]` (AC-side active power, positive into the AC network)
and the DC node voltage under `res["dc_bus"]["dc"]["p"]["v_dc"]`.

Converter `vA` is the **DC-voltage master** (`dc_control = "V"`, `dc_v_set = 1500`).
Like an AC slack bus, an MVDC zone normally has one converter that sets the DC
voltage; without one, nothing holds `v_dc` when a power changes, and the validator
warns with `W.INT.DC_NO_VOLTAGE_REGULATION` ([below](@ref mvdc-validating)). The
master holds `v_dc` and its AC power floats to balance the zone, while `vB`
controls power. Real systems also use V–P droop (`dc_control = "droop"`), which
shares DC-voltage regulation across converters and saturates at their power
limits; the next section covers it.

## [The answer the optimizer computes](@id The-answer-the-optimiser-computes)

The two feeders start at 50 kW and 10 kW. The OPF moves 20 kW across the SOP
(`vA.pg = +20 kW`, `vB.pg = −20 kW`), so both feeders carry 30 kW. That matches,
to solver tolerance, the analytic loss-optimal split `(P_a − P_b)/2` for two
feeders of equal resistance and a lossless station: equalizing the currents
minimizes `Σ I²R`. Removing the SOP shows what it was worth:

```@example mvdc
radial = sop_case()
for k in ("ibr", "dc_bus", "dc_grounding")
    delete!(radial, k)
end
res_radial = solve_opf(radial; optimizer = OPT)
println("radial p_loss : ", round(res_radial["losses"]["p_loss"], digits=0), " W")
reduction = 1 - res["losses"]["p_loss"] / res_radial["losses"]["p_loss"]
println("loss reduction: ", round(100 * reduction, digits=1), " %")
@assert solved(res_radial) && reduction > 0  # hide
@assert 950 < res_radial["losses"]["p_loss"] - res["losses"]["p_loss"] < 990  # W, "about 0.97 kW" below  # hide
```

The converters here have no losses: the DC bus balances their powers exactly. In
a real station the converter loss grows with the transfer, while the feeder loss
saved per extra kilowatt falls to zero at the equal-current point, so the
loss-optimal transfer is below `(P_a − P_b)/2`. For scale, a loss of 2 % of the
20 kW transfer in each converter would be 0.8 kW, against the 0.97 kW
or so of feeder loss saved here.

The losses fall by the printed fraction with no change to the loads served. The
20 kW transfer is the decision the OPF makes, not an output of a load-flow run on
a fixed network; the SOP's value appears once the OPF chooses the transfer.

## Droop control: shared DC-voltage regulation

The case above uses one V-master (`dc_control = "V"`), which works when a single
converter can hold the DC voltage. Real MVDC zones often use **V–P droop**, where
several converters share the DC-voltage regulation, so no single converter is a
single point of failure ([4](@ref refs-mvdc), [5](@ref refs-mvdc)). Droop is a
control law, not free dispatch: each converter's AC-side active power follows its
own P–V characteristic,

```math
p_g = \texttt{dc\_p\_ref} + \frac{v_{dc} - \texttt{dc\_v\_set}}{\texttt{dc\_droop}},
```

saturated at the converter's power limits. `pg` is the AC-side injection, so the
power a converter delivers into the DC link is `−pg`. With `dc_p_ref = 0`, that is
`(dc_v_set − v_dc)/dc_droop`, positive whenever the DC voltage has drooped below
the set-point. The law is written on the pole-voltage magnitude, so on a negative
pole (`dc_v_set < 0`) or with a reversed `dc_terminal_map` it applies to
$|v_{dc}|$ and $|\texttt{dc\_v\_set}|$.

Put two droop converters (`vA`, `vB`) on one `dc_bus` that jointly feed a DC load,
both with `dc_v_set = 1500`, `dc_p_ref = 0`. The DC voltage window
`[1200, 1800] V` is wide enough for the heaviest load below:

```@example mvdc
droop_case(kA, kB, P_load; smaxA = 60000.0, smaxB = 60000.0) = parse_bmopf("""
{"bus":{
   "sub":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
   "a":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],"v_min":[600.0],"v_max":[1100.0]}},
 "linecode":{"lc":{"R_series_1_1":1.0,"X_series_1_1":0.0}},
 "line":{
   "La":{"bus_from":"sub","bus_to":"a","terminal_map_from":["1"],"terminal_map_to":["1"],"length":1.0,"linecode":"lc"}},
 "voltage_source":{
   "s":{"bus":"sub","terminal_map":["1","n"],"v_magnitude":[1000.0,0.0],"v_angle":[0.0,0.0],"cost":[1.0]}},
 "ibr":{
   "vA":{"bus":"a","terminal_map":["1","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC","s_max":[$smaxA],
         "dc_bus":"dc","dc_terminal_map":["p","m"],
         "dc_control":"droop","dc_v_set":1500.0,"dc_p_ref":0.0,"dc_droop":$kA},
   "vB":{"bus":"a","terminal_map":["1","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC","s_max":[$smaxB],
         "dc_bus":"dc","dc_terminal_map":["p","m"],
         "dc_control":"droop","dc_v_set":1500.0,"dc_p_ref":0.0,"dc_droop":$kB}},
 "dc_bus":{
   "dc":{"terminal_names":["p","m"],"pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
         "v_dc_min":[1200.0,0.0],"v_dc_max":[1800.0,0.0]}},
 "dc_load":{"dl":{"dc_bus":"dc","terminal_map":["p","m"],"p":$P_load}},
 "dc_grounding":{"g":{"dc_bus":"dc","terminal":"m"}}}
"""; from_string=true)
nothing # hide
```

The OPF finds the self-consistent `(v_dc, P_A, P_B)` for each case. The table
lists the power each converter delivers into the DC link (`−pg`):

```@example mvdc
println(rpad("kA", 9), rpad("kB", 9), rpad("P_load", 9),
        rpad("P_A→dc", 10), rpad("P_B→dc", 10), "v_dc")
rows = []  # hide
for (kA, kB, P) in ((0.005, 0.005, 10e3), (0.0025, 0.005, 10e3), (0.005, 0.005, 60e3))
    r = solve_opf(droop_case(kA, kB, P); optimizer = OPT)
    PA = -r["ibr"]["vA"]["1"]["pg"]
    PB = -r["ibr"]["vB"]["1"]["pg"]
    @assert solved(r)  # hide
    push!(rows, (PA = PA, PB = PB, v = r["dc_bus"]["dc"]["p"]["v_dc"]))  # hide
    println(rpad(kA, 9), rpad(kB, 9), rpad("$(P/1e3) kW", 9),
            rpad("$(round(PA/1e3, digits=2)) kW", 10),
            rpad("$(round(PB/1e3, digits=2)) kW", 10),
            round(r["dc_bus"]["dc"]["p"]["v_dc"], digits=1), " V")
end
@assert all(r.v < 1500 for r in rows) && rows[3].v < rows[1].v  # hide
@assert abs(rows[2].PA - 2 * rows[2].PB) < PTOL  # hide
@assert all(abs(r.v - (1500 - 0.005 * r.PB)) < VTOL for r in rows)  # hide
```

Three things to read off:

- **The DC voltage droops** below the 1500 V reference, further as the load rises
  (rows 1 and 3). The deviation is the shared signal that tells every converter
  how much to contribute: with `dc_p_ref = 0`, each delivers
  `(dc_v_set − v_dc)/dc_droop` into the link.
- **Power shares inversely to the droop coefficient.** Halving `kA` (a stiffer
  converter, row 2) makes `vA` carry twice what `vB` carries at the same shared
  `v_dc`.
- **Saturation is built in.** Drive a converter past its headroom and its power
  clamps at `s_max` instead of following the droop line. The curve is a saturated
  piecewise-linear P–V characteristic, smoothed with the same softplus encoding as
  the Volt-watt and Volt-var droops so that Ipopt sees a differentiable
  constraint.

To see saturation, shrink `vA` to a 10 kVA nameplate and load the link with
30 kW. Unsaturated droop would split it 15/15 kW at 1425 V, but `vA` can no
longer follow its line:

```@example mvdc
r = solve_opf(droop_case(0.005, 0.005, 30e3; smaxA = 10000.0); optimizer = OPT)
println("P_A→dc : ", round(-r["ibr"]["vA"]["1"]["pg"]/1e3, digits=2), " kW  (clamped at s_max)")
println("P_B→dc : ", round(-r["ibr"]["vB"]["1"]["pg"]/1e3, digits=2), " kW")
println("v_dc   : ", round(r["dc_bus"]["dc"]["p"]["v_dc"], digits=1), " V")
@assert solved(r)  # hide
@assert abs(r["ibr"]["vA"]["1"]["pg"] + 10e3) < PTOL && abs(r["dc_bus"]["dc"]["p"]["v_dc"] - 1400) < VTOL  # hide
```

`vA` clamps at its 10 kW limit. `vB`, still on its droop line, picks up the
remaining 20 kW, which requires the common DC voltage to droop to
`1500 − 20000 × 0.005 = 1400 V`; the solved `v_dc` matches it to solver
tolerance. The saturated converter no longer participates in
voltage regulation; the burden shifts entirely to the ones with headroom.

## [MVDC feeder: a resistive DC tie](@id mvdc-feeder)

The back-to-back SOP above is a point device: both converters share one
`dc_bus`, so the DC link is electrically a single node and, with the lossless
converters of this model, dissipates nothing. Put the two converters on separate
DC buses (`dcA`, `dcB`) and join them with a `dc_branch` carrying a pole
resistance, and the tie becomes an **MVDC feeder**: the pole conductor has its own
`I²R` loss and a pole-voltage drop `I·R`, as an AC line does.

The far feeder `b` now carries the whole 40 kW load; there is no AC path to it, so
all of that power must cross the MVDC feeder. `vscA` is the DC-voltage master
(pins `dcA` at 1500 V); `vscB` floats and delivers into feeder `b`. The pole
resistance is a deliberately large `5 Ω` so the drop is visible:

```@example mvdc
const R_POLE = 5.0   # Ω, DC pole conductor

feeder_tie(; v_dc_min_far = 1200.0) = parse_bmopf("""
{"bus":{
   "sub":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
   "a":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],"v_min":[600.0],"v_max":[1100.0]},
   "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],"v_min":[600.0],"v_max":[1100.0]}},
 "linecode":{"lc":{"R_series_1_1":1.0,"X_series_1_1":0.0}},
 "line":{
   "La":{"bus_from":"sub","bus_to":"a","terminal_map_from":["1"],"terminal_map_to":["1"],"length":1.0,"linecode":"lc"}},
 "voltage_source":{
   "s":{"bus":"sub","terminal_map":["1","n"],"v_magnitude":[1000.0,0.0],"v_angle":[0.0,0.0],"cost":[1.0]}},
 "load":{
   "Lb_load":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE","p_nom":[40000.0],"q_nom":[0.0]}},
 "ibr":{
   "vscA":{"bus":"a","terminal_map":["1","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC","s_max":[60000.0],
           "dc_bus":"dcA","dc_terminal_map":["p","m"],"dc_control":"V","dc_v_set":1500.0},
   "vscB":{"bus":"b","terminal_map":["1","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC","s_max":[60000.0],
           "dc_bus":"dcB","dc_terminal_map":["p","m"]}},
 "dc_bus":{
   "dcA":{"terminal_names":["p","m"],"pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
          "v_dc_min":[1400.0,0.0],"v_dc_max":[1800.0,0.0]},
   "dcB":{"terminal_names":["p","m"],"pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
          "v_dc_min":[$v_dc_min_far,0.0],"v_dc_max":[1800.0,0.0]}},
 "dc_branch":{
   "tie":{"dc_bus_from":"dcA","dc_bus_to":"dcB","terminal_map_from":["p","m"],"terminal_map_to":["p","m"],"r":[$R_POLE,0.0]}},
 "dc_grounding":{"g":{"dc_bus":"dcA","terminal":"m","r":0.0}}}
"""; from_string=true)

res = solve_opf(feeder_tie(); optimizer = OPT)
pA = res["ibr"]["vscA"]["1"]["pg"]
pB = res["ibr"]["vscB"]["1"]["pg"]
i  = res["dc_branch"]["tie"]["1"]["i_dc"]
vA = res["dc_bus"]["dcA"]["p"]["v_dc"]
vB = res["dc_bus"]["dcB"]["p"]["v_dc"]
println("status  : ", res["termination_status"])
println("vscA pg : ", round(pA, digits=0), " W  (master, draws from feeder a into the DC tie)")
println("vscB pg : ", round(pB, digits=0), " W  (delivers into feeder b's load)")
println("i_dc    : ", round(i, digits=1), " A")
println("v_dc A  : ", round(vA, digits=1), " V   (master setpoint)")
println("v_dc B  : ", round(vB, digits=1), " V   (drooped by the pole drop)")
@assert solved(res) && abs(pB - 40e3) < PTOL && -pA > pB && vB < vA  # hide
```

Both Ohm's-law identities hold on the solution, to solver tolerance, because the
OPF imposes the same equations on the DC network:

```@example mvdc
println("pole-voltage drop : ", round(vA - vB, digits=1), " V   vs  i·R  = ", round(i * R_POLE, digits=1), " V")
println("DC feeder loss    : ", round(-pA - pB, digits=1), " W   vs  i²·R = ", round(i^2 * R_POLE, digits=1), " W")
@assert abs((vA - vB) - i * R_POLE) < VTOL && abs((-pA - pB) - i^2 * R_POLE) < PTOL  # hide
```

`vscA` draws more off feeder `a` than the 40 kW load on feeder `b`; the gap is the
`i²·R` loss in the pole conductor. The pole voltage sags from the master's 1500 V
at `dcA` to a lower value at `dcB` by the `i·R` drop, the DC analogue of an AC
feeder's voltage drop. Unlike the shared-bus SOP, whose DC link was lossless,
this MVDC feeder has a line loss. It is reported per branch under
`res["dc_branch"][id]["loss"]["p_loss"]` and counted in the network total
`res["losses"]["p_loss"]`, and it enters both the cost objective (as extra
power the source must supply) and the loss objective [`opf_loss_term`](@ref),
so the optimizer trades it against the AC-side losses when it chooses the
transfer.

Widen the far bus's voltage window. The pole drop pushes `dcB` below the
`1400 V` floor of `dcA`, so if `dcB` inherits `dcA`'s `[1400, 1800]` window, this
operating point is excluded and the local solve reports infeasibility:

```@example mvdc
r_narrow = solve_opf(feeder_tie(; v_dc_min_far = 1400.0); optimizer = OPT)
println("narrow far-bus bound → ", r_narrow["termination_status"])
@assert vB < 1400 && !solved(r_narrow)  # hide
```

The lower `v_dc_min` on `dcB` is the voltage headroom the resistive feeder needs
for its drop. Only `dcA`'s metallic return is grounded in this case; the grounding
rules for DC returns are in the [conventions](@ref dc-network).

## [Validating](@id mvdc-validating)

The static validators catch DC data problems before the solve: dangling `dc_bus`
references, ungrounded DC islands, bad bus arity, and a converter whose AC bus is
energized only through the DC link (`W.INT.DC_FED_AC_ISLAND`). The next block shows
the voltage-control check: demote the V-master to plain power control and no
converter regulates the DC voltage.

```@example mvdc
bad = sop_case()
bad["ibr"]["vA"]["dc_control"] = "P"   # no V-master or droop left in the zone
rep = analyze(bad)
for f in rep.findings
    if f.code == "W.INT.DC_NO_VOLTAGE_REGULATION"
        println(f.severity, " ", f.code, "\n  ", f.message)
    end
end
@assert any(f.code == "W.INT.DC_NO_VOLTAGE_REGULATION" for f in rep.findings)  # hide
```

[`solution_check`](@ref) adds post-solve DC checks
(`E.SOL.DC_VOLT_VIOLATION`, `E.SOL.DC_THERMAL_VIOLATION`). See the
[finding-code reference](findings.md#DC-—-MVDC/LVDC-network).

## [References](@id refs-mvdc)

1. W. Cao, J. Wu, N. Jenkins, *Feeder load balancing in MV distribution networks
   using soft normally-open points*, IEEE PES Innovative Smart Grid Technologies
   Europe (ISGT-Europe), 2014.
2. X. Jiang, Y. Zhou, W. Ming, P. Yang, J. Wu, *An Overview of Soft Open Points in
   Electricity Distribution Networks*, IEEE Transactions on Smart Grid
   **13**(3):1899–1910, 2022.
3. R. de Oliveira, L. W. de Oliveira, E. J. de Oliveira, *Optimization Approach for
   Planning Soft Open Points in a MV-Distribution System to Maximize the Hosting
   Capacity*, Energies **16**(3):1035, 2023, doi:10.3390/en16031035.
4. F. Torres, S. Martinez, C. Roa, E. Lopez, *Comparison Between Voltage Droop and
   Voltage Margin Controllers for MTDC Systems*, IEEE ICA-ACCA, Concepción, Chile, 2018.
5. K. Rouzbehi, A. Miranian, A. Luna, P. Rodriguez, *A Generalized Voltage Droop
   Strategy for Control of Multiterminal DC Grids*, IEEE Transactions on Industry
   Applications **51**(1):607–618, 2015.

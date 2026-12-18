# [Multiperiod OPF: a battery over a day](@id tutorial-multiperiod-storage)

This tutorial is for readers who have run the
[time-series tutorial](tutorial_timeseries.md) and want the hours to depend on
each other. Afterward you can add a battery to a feeder, solve a whole day as
one optimization with [`solve_multiperiod_opf`](@ref), read its schedule,
limit how fast it changes, and check the result with
[`profile_multiperiod_solution`](@ref).

A snapshot sweep solves each hour on its own, so it cannot move energy from one
hour to another. A battery does exactly that: what it stores at noon it can
deliver in the evening. To optimize it, the hours must share one model, linked
by the battery's stored energy.

!!! note "Prerequisites"
    A Julia session with BMOPFTools plus **JuMP** and **Ipopt**, or
    `julia --project=docs` from a clone of the repository. Building the page
    runs five 24-period OPF solves on a three-bus feeder, each in a few
    seconds.

## 1. The feeder, a price and a battery

The feeder is the one from the [time-series tutorial](tutorial_timeseries.md):
a 230 V four-wire line with two spans, a residential load at each bus, and a
24 kW single-phase PV unit on phase `a` of the far bus `b2`, with the voltage
limit 207–253 V. Two things are added. The grid source now has an energy price
that follows a `time_series` profile on its `cost`: 0.12 per kWh overnight,
0.20 by day and 0.36 in the evening peak from 16:00 to 21:00. Exports are
credited at the same price. And a battery inverter, an `ibr` rated 5 kVA, sits
next to the PV on phase `a` of `b2`; its `p_min` of −5 kW lets it charge. The
profiles are illustrative shapes, not measured data.

```@example mp
using BMOPFTools, JuMP, Ipopt, Printf

residential = [0.30, 0.27, 0.26, 0.25, 0.26, 0.30, 0.45, 0.60, 0.55, 0.45, 0.40, 0.40,
               0.40, 0.40, 0.42, 0.48, 0.60, 0.80, 1.00, 0.95, 0.85, 0.70, 0.50, 0.38]
solar       = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.05, 0.20, 0.40, 0.60, 0.78, 0.92,
               1.0, 0.95, 0.82, 0.62, 0.40, 0.18, 0.03, 0.0, 0.0, 0.0, 0.0, 0.0]
price       = [fill(0.6, 7); fill(1.0, 9); fill(1.8, 5); fill(1.0, 3)]  # × 0.20 per kWh

net = parse_bmopf("""
{"bus":{
  "src":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]},
  "b1": {"terminal_names":["a","b","c","n"],
         "vpn_min":[207.0,207.0,207.0],"vpn_max":[253.0,253.0,253.0]},
  "b2": {"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"],
         "vpn_min":[207.0,207.0,207.0],"vpn_max":[253.0,253.0,253.0]}},
 "voltage_source":{"grid":{"bus":"src","terminal_map":["a","b","c"],
     "v_magnitude":[235.0,235.0,235.0],"v_angle":[0.0,-2.0944,2.0944],
     "cost":[0.2,0.2,0.2],"time_series":{"cost":"price"}}},
 "linecode":{"lc":{"R_series_1_1":0.25,"R_series_2_2":0.25,"R_series_3_3":0.25,
                   "R_series_4_4":0.25,
                   "X_series_1_1":0.08,"X_series_2_2":0.08,"X_series_3_3":0.08,
                   "X_series_4_4":0.08}},
 "line":{"l1":{"bus_from":"src","bus_to":"b1",
     "terminal_map_from":["a","b","c","n"],"terminal_map_to":["a","b","c","n"],
     "linecode":"lc","length":0.5},
         "l2":{"bus_from":"b1","bus_to":"b2",
     "terminal_map_from":["a","b","c","n"],"terminal_map_to":["a","b","c","n"],
     "linecode":"lc","length":0.5}},
 "load":{"ld1":{"bus":"b1","terminal_map":["a","b","c","n"],"configuration":"WYE",
     "p_nom":[4000.0,4000.0,4000.0],"q_nom":[1000.0,1000.0,1000.0],
     "time_series":{"p_nom":"residential","q_nom":"residential"}},
         "ld2":{"bus":"b2","terminal_map":["a","b","c","n"],"configuration":"WYE",
     "p_nom":[4000.0,4000.0,4000.0],"q_nom":[1000.0,1000.0,1000.0],
     "time_series":{"p_nom":"residential","q_nom":"residential"}}},
 "ibr":{"pv":{"bus":"b2","terminal_map":["a","n"],"topology":"SINGLE_PHASE",
     "prime_mover":"PV","s_max":[24000.0],"p_min":[0.0],"p_max":[24000.0],
     "cost":[0.0],"time_series":{"p_max":"solar"}},
        "bess":{"bus":"b2","terminal_map":["a","n"],"topology":"SINGLE_PHASE",
     "prime_mover":"BESS","s_max":[5000.0],"p_min":[-5000.0],"p_max":[5000.0],
     "cost":[0.0]}},
 "time_series":{"residential":{"values":$(residential)},
                "solar":{"values":$(solar)},"price":{"values":$(price)}}}
"""; from_string = true)

optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)
println("steps: ", length(price), ", referenced profiles: ",
        sort(collect(keys(net["time_series"]))))
```

The battery's energy is not in the case file: the BMOPF data model has no
storage fields. You describe it in Julia with [`MultiperiodStorage`](@ref),
attached to the `bess` IBR. It holds 13.5 kWh, starts the day half full, must
end the day where it started (a cyclic condition), and loses 5 % on the way in
and 5 % on the way out:

```@example mp
battery = MultiperiodStorage(ibr = "bess", energy_capacity_wh = 13_500,
                             initial_energy_wh = 6_750, final_energy_wh = :cyclic,
                             charge_efficiency = 0.95, discharge_efficiency = 0.95)
```

## 2. The day without the battery

The reference is the same day without the battery. Delete the `bess` IBR:
left in the case without an energy limit, it would be a free 5 kW source. With
no storage, `solve_multiperiod_opf` links nothing, so this is the 24
independent hours of the time-series tutorial, solved in one call. Each hour is
an hour long; `duration_hours` makes that explicit, and the objective is the
day's cost in currency, each hour's cost rate times its duration:

```@example mp
no_battery = deepcopy(net)
delete!(no_battery["ibr"], "bess")
base = solve_multiperiod_opf(no_battery; duration_hours = 1.0, optimizer = optimizer)

pv_power(r) = [sum(ph["pg"] for ph in values(p["ibr"]["pv"])) for p in r["periods"]]
pv_cap = 24_000 .* solar
curtailed_kwh(r) = sum(pv_cap .- pv_power(r)) / 1e3   # each period is 1 h
z(x) = round(x; digits = 2) + 0.0   # for printing: shows a solver's -1e-6 as 0.00
println("status          : ", base["termination_status"])
@printf("cost of the day : %.2f\n", base["objective"])
@printf("PV curtailed    : %.2f kWh\n", z(curtailed_kwh(base)))
@assert base["termination_status"] == "LOCALLY_SOLVED" # hide
@assert curtailed_kwh(base) > 0.1 # hide
```

Around solar noon the PV pushes the far-bus voltage to its 253 V limit, and the
OPF curtails it, as in the time-series tutorial.

## 3. The day with the battery

Now solve the case with the battery and its energy state:

```@example mp
r = solve_multiperiod_opf(net; duration_hours = 1.0, storage = [battery],
                          optimizer = optimizer)
b = r["storage"]["bess"]
println("status          : ", r["termination_status"], ", storage ", b["status"])
@printf("cost of the day : %.2f (%.2f without the battery)\n",
        r["objective"], base["objective"])
@printf("PV curtailed    : %.2f kWh\n", z(curtailed_kwh(r)))
println()
println("hour  price  PV cap kW  PV kW  battery kW  stored kWh")
for t in 1:24
    @printf("%4d  %5.2f  %9.1f  %5.1f  %10.2f  %10.2f\n", t - 1, 0.2 * price[t],
            pv_cap[t] / 1e3, z(pv_power(r)[t] / 1e3), z(b["power_w"][t] / 1e3),
            z(b["energy_wh"][t + 1] / 1e3))
end
const MP_TOL_W = 1.0     # W; far below the kW powers read here  # hide
const MP_TOL_WH = 1.0    # Wh; far below the kWh energies read here  # hide
@assert r["termination_status"] == "LOCALLY_SOLVED" # hide
@assert b["status"] == "exact" # hide
@assert r["objective"] < base["objective"] # hide
@assert curtailed_kwh(r) < 0.01 # hide
@assert all(b["power_w"][t] > MP_TOL_W for t in 19:21) # hide
@assert all(b["power_w"][t] < -MP_TOL_W for t in 1:6) # hide
@assert abs(b["energy_wh"][end] - b["energy_wh"][1]) < MP_TOL_WH # hide
@assert minimum(b["energy_wh"]) > -MP_TOL_WH # hide
@assert maximum(b["energy_wh"]) < 13_500 + MP_TOL_WH # hide
nothing # hide
```

The battery's power is its net discharge: positive into the network, negative
while it charges. Read the schedule in three parts:

- Overnight, at the lowest price, the battery charges until it is full by
  dawn.
- Around solar noon it charges again, from the PV that the voltage limit
  would otherwise curtail; the curtailment disappears. To have room for that
  energy it first discharges in the morning, when the price has already
  risen.
- In the evening peak it discharges until it is empty, then recharges at the
  day price to return to its starting energy, as the cyclic condition
  requires.

Each round trip loses about 10 % of the energy (0.95 × 0.95), so the battery
moves energy only between hours whose prices differ by more than that. The
`"status" => "exact"` line says that it never charged and discharged in the
same hour; with efficiencies below 1 the model could, and would report it (see
[Solve several periods with storage](@ref howto-multiperiod)).

## 4. Limit how fast the battery changes

A battery's power can change quickly, but a network operator may limit how
fast an asset ramps. [`MultiperiodRamp`](@ref) bounds the change of a device's
total power between consecutive periods, in W per hour. Here the battery may
change by at most 2 kW per hour in either direction:

```@example mp
ramp = MultiperiodRamp(device = "bess", kind = :ibr,
                       up_w_per_h = 2_000, down_w_per_h = 2_000)
rr = solve_multiperiod_opf(net; duration_hours = 1.0, storage = [battery],
                           ramps = [ramp], optimizer = optimizer)
changes = only(rr["ramps"])["change_w"]
@printf("cost of the day : %.2f (%.2f without the ramp limit)\n",
        rr["objective"], r["objective"])
@printf("largest change  : %.2f kW per hour\n", maximum(abs, changes) / 1e3)
@assert rr["termination_status"] == "LOCALLY_SOLVED" # hide
@assert maximum(abs, changes) <= 2_000 + MP_TOL_W # hide
@assert maximum(abs, diff(b["power_w"])) > 2_000 # hide
@assert rr["objective"] >= r["objective"] - 1e-6 * abs(r["objective"]) # hide
```

The unconstrained schedule jumps by more than 2 kW between some hours, so the
limit binds and the day costs a little more. Periods carry average powers, so
a change between two periods is spread over the time between their midpoints;
with hour-long periods that is one hour.

## 5. Check the result

A solver status says the solver stopped at a point it accepts; it does not
check that point against the case. [`profile_multiperiod_solution`](@ref)
does. It profiles every hour with [`profile_solution`](@ref), and it recomputes
the battery's energy from the IBR power in each hour's result and checks it
against the capacity and the start and end conditions. Pass the same storage
and ramp values that the solve used: they are what the result must satisfy.

```@example mp
rep = profile_multiperiod_solution(net, rr; storage = [battery], ramps = [ramp])
println("verdict        : ", rep.results["verdict"]["status"])
println("hours passed   : ", count(==("checks_passed"), rep.results["verdict"]["period_status"]), " of 24")
println("ramp at limit  : ", count(f -> f.code == "I.MP.RAMP_ACTIVE", rep.findings), " steps")
@assert rep.results["verdict"]["status"] == "checks_passed" # hide
```

The check is only as good as the values you give it. Checked against a
battery half the size, the same schedule overfills it, and the verdict fails
with the code that says why:

```@example mp
half = MultiperiodStorage(ibr = "bess", energy_capacity_wh = 6_750,
                          initial_energy_wh = 6_750, final_energy_wh = :cyclic,
                          charge_efficiency = 0.95, discharge_efficiency = 0.95)
bad = profile_multiperiod_solution(net, rr; storage = [half], ramps = [ramp])
println("verdict : ", bad.results["verdict"]["status"], " ",
        bad.results["verdict"]["failing_codes"])
@assert bad.results["verdict"]["status"] == "failed" # hide
@assert "E.MP.ENERGY_BOUND" in bad.results["verdict"]["failing_codes"] # hide
```

## Modeling notes

- **What the battery model covers.** Energy capacity and a minimum energy, the
  start and end conditions, and the charge and discharge efficiencies. The
  inverter's own limits (`s_max`, `i_max`, the P and Q boxes) come from the
  `ibr` as in any snapshot. Not modeled: self-discharge, an efficiency that
  depends on power, degradation and its cost (add a throughput cost with
  `coupling_hook!`), and a battery on a DC bus.
- **Prices.** A `time_series` on the source's `cost` gives a time-varying
  energy price; exports are credited at the same price. To price exports
  differently, the import and export need separate devices.
- **Durations.** The hours here are equal, but each period may have its own
  `duration_hours`; the cost and the energy recursion weight by it.
- **One local optimum.** Like every OPF here, the problem is nonconvex and the
  solver returns a local optimum. The verdict checks feasibility, not
  optimality.

!!! tip "Where to go next"
    [Solve several periods with storage](@ref howto-multiperiod) lists the
    options of `solve_multiperiod_opf`, including `coupling_hook!` for your
    own constraints across periods; the [staged API](@ref staged-api) builds
    the joint model step by step when you need coupling it does not offer.
    The [MP Finding codes](findings.md) explain each verification code.

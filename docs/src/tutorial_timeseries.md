# [Time series: a day on an LV feeder](@id timeseries-day)

This tutorial is for readers who can solve a single-period OPF and want to
study a whole day of operation. Afterward you can attach daily load and PV
profiles to a case, take a snapshot of it at any hour, and run one OPF per hour
to find which hours bind which limits.

A single OPF answers the question for one loading. A distribution feeder has a
daily cycle: residential demand is lowest before dawn and peaks in the evening,
and rooftop PV peaks around noon, when demand is low. The binding constraint
moves with the clock, so a case that encodes one operating point shows one
regime and hides the others.

!!! note "Prerequisites"
    A Julia session with BMOPFTools plus **JuMP** and **Ipopt**, or
    `julia --project=docs` from a clone of the repository, and familiarity with
    the pipeline in the [end-to-end tutorial](tutorial_end_to_end.md). Building
    the page runs 26 Ipopt OPF solves on a three-bus feeder. The last section
    points to the same workflow on the LV1 14-bus feeder, which needs a
    restricted dataset and is not executed here.

BMOPF networks carry an optional root-level `"time_series"` collection of named
profiles. Each profile is a vector of multiplicative scale factors, following
the PowerModelsDistribution convention, and any component can bind one of its
parameters to a profile through its own `"time_series"` map
(`parameter name → profile id`). Two functions do the work:

- [`is_timeseries`](@ref) reports whether a network varies over time.
- [`get_snapshot`](@ref) materializes the network at one step:
  `resolved = static × scale[t]`.

[`analyze`](@ref), [`solve_opf`](@ref), [`solve_pf`](@ref), and
[`profile_solution`](@ref) accept a `t_index` keyword and take the snapshot
internally, so a time-series case runs through the ordinary single-period
pipeline. The data model is specified on the [time series](spec/timeseries.md)
page.

## 1. A feeder with a day attached

The feeder below is a 230 V four-wire line with two spans. Each bus carries a
three-phase load of 4 kW per phase at full scale, and the far bus has a
single-phase PV unit on phase `a`. The phase-to-neutral voltage limits are
207–253 V. Two 24-step profiles drive it: a residential shape for both loads
(bound to `p_nom` and `q_nom`, so the power factor stays constant) and a solar
shape for the PV ceiling `p_max`. The profiles are illustrative shapes made up
for this page, not measured data.

```@example ts
using BMOPFTools, JuMP, Ipopt, Printf

residential = [0.30, 0.27, 0.26, 0.25, 0.26, 0.30, 0.45, 0.60, 0.55, 0.45, 0.40, 0.40,
               0.40, 0.40, 0.42, 0.48, 0.60, 0.80, 1.00, 0.95, 0.85, 0.70, 0.50, 0.38]
solar       = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.05, 0.20, 0.40, 0.60, 0.78, 0.92,
               1.0, 0.95, 0.82, 0.62, 0.40, 0.18, 0.03, 0.0, 0.0, 0.0, 0.0, 0.0]

net = parse_bmopf("""
{"bus":{
  "src":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]},
  "b1": {"terminal_names":["a","b","c","n"],
         "vpn_min":[207.0,207.0,207.0],"vpn_max":[253.0,253.0,253.0]},
  "b2": {"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"],
         "vpn_min":[207.0,207.0,207.0],"vpn_max":[253.0,253.0,253.0]}},
 "voltage_source":{"grid":{"bus":"src","terminal_map":["a","b","c"],
     "v_magnitude":[235.0,235.0,235.0],"v_angle":[0.0,-2.0944,2.0944],
     "cost":[1.0,1.0,1.0]}},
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
     "cost":[0.0],"time_series":{"p_max":"solar"}}},
 "time_series":{"residential":{"values":$(residential)},
                "solar":{"values":$(solar)}}}
"""; from_string = true)

println("is_timeseries : ", is_timeseries(net))
for (id, ts) in sort(collect(net["time_series"]); by = first)
    println(rpad(id, 12), " : ", length(ts["values"]), " steps, ",
            "min ", minimum(ts["values"]), ", max ", maximum(ts["values"]))
end
@assert is_timeseries(net) # hide
```

`is_timeseries` requires both halves of the contract: a non-empty root
collection and at least one component that references it. A network with
profiles that no component uses, or with references into a missing
collection, is treated as an ordinary snapshot network.

## 2. Snapshot mechanics

`get_snapshot(net, t)` returns a deep copy with every referenced parameter
scaled and the time-series bookkeeping removed, so the result is a plain
single-period network. Compare 03:00 (`t_index = 4`, 1-based) with noon
(`t_index = 13`):

```@example ts
night = get_snapshot(net, 4)    # 03:00
noon  = get_snapshot(net, 13)   # 12:00

println("03:00  load p_nom = ", night["load"]["ld1"]["p_nom"],
        " W,  PV p_max = ", night["ibr"]["pv"]["p_max"], " W")
println("12:00  load p_nom = ", noon["load"]["ld1"]["p_nom"],
        " W,  PV p_max = ", noon["ibr"]["pv"]["p_max"], " W")
println("snapshot is static    : ", !is_timeseries(noon))
println("original is untouched : ", net["load"]["ld1"]["p_nom"],
        " W, is_timeseries = ", is_timeseries(net))
@assert night["load"]["ld1"]["p_nom"] ≈ net["load"]["ld1"]["p_nom"] .* residential[4] # hide
@assert noon["ibr"]["pv"]["p_max"] ≈ net["ibr"]["pv"]["p_max"] .* solar[13]           # hide
@assert !is_timeseries(noon) && !haskey(noon, "time_series")                          # hide
@assert net["load"]["ld1"]["p_nom"] == [4000.0, 4000.0, 4000.0]                       # hide
```

The profile scales `p_max`, the OPF dispatch bound, rather than a fixed
injection. The solar shape is a ceiling, and the OPF can curtail below it if
the network requires. The original `net` keeps its static values and its
profiles; snapshots never mutate their source.

## 3. Solve one hour

Each `solve_opf` call selects its hour with `t_index`. Passing `t_index` gives
the same result as solving `get_snapshot(net, t)`, because the solver takes the
snapshot before building the model:

```@example ts
optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

result_noon = solve_opf(net; optimizer = optimizer, t_index = 13)
result_snap = solve_opf(get_snapshot(net, 13); optimizer = optimizer)
println("noon status    : ", result_noon["termination_status"])
println("objective (t_index)      : ", result_noon["objective"])
println("objective (get_snapshot) : ", result_snap["objective"])
const OBJTOL = 1e-6  # relative; two identical models solved to Ipopt's default tol 1e-8  # hide
@assert result_noon["termination_status"] == "LOCALLY_SOLVED"                       # hide
@assert isapprox(result_noon["objective"], result_snap["objective"]; rtol = OBJTOL) # hide
```

[`profile_solution`](@ref) checks a result against the bounds of the hour it
was solved for, so it needs the same `t_index`. Checking the noon result
against the 03:00 snapshot, where the PV ceiling is zero, reports errors:

```@example ts
println("errors against noon bounds  : ", length(errors(profile_solution(net, result_noon; t_index = 13))))
println("errors against 03:00 bounds : ", length(errors(profile_solution(net, result_noon; t_index = 4))))
@assert isempty(errors(profile_solution(net, result_noon; t_index = 13)))  # hide
@assert !isempty(errors(profile_solution(net, result_noon; t_index = 4))) # hide
```

## [4. The 24-hour sweep](@id 4.-The-24-hour-sweep-—-a-duck-curve-in-a-table)

Now sweep the day: 24 independent snapshot OPFs, one per hour. For each hour
you record the total load, the PV ceiling and dispatch, the grid exchange at the
source (positive means import), and the largest phase-to-neutral voltage at
each load bus:

```@example ts
vpn_max(res, b) = maximum(abs(complex(res["bus"][b][p]["vr"] - res["bus"][b]["n"]["vr"],
                                      res["bus"][b][p]["vi"] - res["bus"][b]["n"]["vi"]))
                          for p in ("a", "b", "c"))

function hour_row(res, snap)
    (load  = sum(sum(l["p_nom"]) for l in values(snap["load"])),
     pvcap = snap["ibr"]["pv"]["p_max"][1],
     pv    = sum(ph["pg"] for ph in values(res["ibr"]["pv"])),
     grid  = sum(v["ps"] for v in values(res["voltage_source"]["grid"])),
     v1    = vpn_max(res, "b1"), v2 = vpn_max(res, "b2"))
end

println("hour  load kW  PV cap kW  PV kW  grid kW  Vmax b1  Vmax b2")
rows = map(1:24) do t
    res = solve_opf(net; optimizer = optimizer, t_index = t)
    @assert res["termination_status"] == "LOCALLY_SOLVED"
    r = hour_row(res, get_snapshot(net, t))
    @printf("%4d %8.1f %10.1f %6.1f %8.2f %8.1f %8.1f\n", t - 1, r.load / 1e3,
            r.pvcap / 1e3, r.pv / 1e3, r.grid / 1e3, r.v1, r.v2)
    r
end
nothing # hide
```

The peaks and the hours they occur in:

```@example ts
t_imp = argmax(t -> rows[t].grid, 1:24)
t_exp = argmin(t -> rows[t].grid, 1:24)
const CURTAIL_W = 1.0  # W; well above the dispatch error of a solve at tol 1e-8
curtailed = [t - 1 for t in 1:24 if rows[t].pv < rows[t].pvcap - CURTAIL_W]
@printf("peak import : %.2f kW at hour %d\n", rows[t_imp].grid / 1e3, t_imp - 1)
@printf("peak export : %.2f kW at hour %d\n", -rows[t_exp].grid / 1e3, t_exp - 1)
println("hours with PV curtailed below its ceiling: ", curtailed)
const VTOL = 0.05  # V; Ipopt constraint tolerance on a ~250 V bus  # hide
@assert 17 <= t_imp - 1 <= 21                                         # hide
@assert 10 <= t_exp - 1 <= 14                                         # hide
@assert rows[t_exp].grid < 0                                          # hide
@assert !isempty(curtailed) && all(10 <= h <= 14 for h in curtailed)  # hide
@assert all(rows[t].v2 > rows[t].v1 for t in 1:24 if rows[t].grid < 0) # hide
@assert all(rows[t].v2 < rows[t].v1 for t in 19:23)                   # hide
@assert all(rows[t].v2 < rows[t].v1 < 235.0 for t in 1:6)             # hide
@assert maximum(r.v2 for r in rows) < 253.0 + VTOL                    # hide
@assert abs(rows[t_exp].v2 - 253.0) < VTOL                            # hide
nothing # hide
```

Read the table as three regimes:

- Overnight there is no PV, the feeder imports all of its load, and the
  voltages droop slightly from the source toward the far bus.
- Around midday the PV dispatch exceeds the load, the grid exchange goes
  negative (reverse power flow toward the source), and the largest voltage
  is at the PV bus `b2`, the far end of the feeder. In the hours listed above
  the far-bus voltage reaches its 253 V limit and the OPF curtails the PV below
  its ceiling. Volt-var and volt-watt control and export limits act in this
  regime; see the [VVWO tutorial](tutorial_vvwo.md).
- In the evening the PV is gone, the load peaks, the import peaks, and the
  lowest voltage is at the far bus again.

The two limits of this feeder bind at different hours: import at the evening
peak and overvoltage at solar noon. A single-snapshot study shows at most one
of them.

!!! warning "Scope: independent snapshots"
    Each hour above is a separate OPF. The snapshots share no storage energy,
    ramp limits, or other inter-temporal constraints. `get_snapshot` and
    `t_index` give a sequence of single-period problems, which suits
    hosting-capacity envelopes and worst-hour screening. Battery scheduling or
    ramp limits need the snapshots coupled in one model: the
    [multiperiod tutorial](tutorial_multiperiod_storage.md) adds a battery to
    this feeder and solves the day with [`solve_multiperiod_opf`](@ref). To reuse one parameterized model across
    hours instead of rebuilding it, see
    [Repeated solves, parameters and coefficient providers](repeated_solves.md).

The [tap-optimization tutorial](tutorial_tap.md) uses the same sweep pattern
with a synthetic load multiplier as the sweep variable. Here the sweep variable
is the clock, and the shapes ship inside the case.

## 5. The same workflow on the LV1 feeder

!!! note "External dataset, not executed"
    This section uses CC BY-NC-SA data kept in BMOPFDraftData. Set
    `ENV["BMOPF_RESTRICTED_DATA"] = "/path/to/BMOPFDraftData/test/data"`
    before running it. The dataset keeps its upstream license and is not
    bundled with BMOPFTools, so the docs build shows this code without running
    it, and the page quotes no results from it.

The fixture `lv1_14bus_timeseries.json` is the LV1 14-bus feeder from the
[end-to-end tutorial](tutorial_end_to_end.md) with two named 24-step profiles
and two single-phase rooftop PV units added. Its import lacks operating
bounds, so you run [`augment_case`](@ref) once on the time-series network.
Bounds and costs do not vary with time, and augmentation passes the profiles
through unchanged. The sweep from Section 4 then applies, with the medium-voltage
source bus left out of the LV voltage envelope:

```julia
using BMOPFTools, JuMP, Ipopt

path = joinpath(ENV["BMOPF_RESTRICTED_DATA"], "LV", "lv1_14bus_timeseries.json")
net  = parse_bmopf(path)
net_ready, _ = augment_case(net; recipe = AugmentationRecipe())
optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

mv_bus = "b2577"   # the MV source bus, excluded from the LV voltage envelope
for t in 1:24
    res = solve_opf(net_ready; optimizer = optimizer, t_index = t)
    vms = [v["vm"] for (b, terms) in res["bus"] if b != mv_bus
                   for (term, v) in terms if term != "n"]
    println(t - 1, "  ", res["termination_status"], "  Vmin ", minimum(vms),
            "  Vmax ", maximum(vms))
end
```

## Modeling notes

A time series is a named vector of multiplicative scale factors and a
per-parameter binding, so most modeling questions reduce to which parameter you
bind to which profile:

- To change the PV shape (a cloudier day, another season), edit the solar
  profile's `values` or bind `p_max` to another profile. A value of `0.8` means
  80 % of the static `p_max` is available at that step.
- An EV charger is a `load` whose `p_nom` follows a charging profile. A load
  whose power factor changes over the day binds `p_nom` and `q_nom` to
  different profiles.
- In an independent sweep a battery appears as an `ibr` in each snapshot, but
  its state of charge is not carried across hours (see the scope warning
  above). [`solve_multiperiod_opf`](@ref) carries it, with a
  [`MultiperiodStorage`](@ref) attached to that `ibr`.

The [time series](spec/timeseries.md) specification gives the full rules, and
[Modeling notes and FAQ](spec/faq.md) answers other case-building questions.

!!! tip "Where to go next"
    The [end-to-end tutorial](tutorial_end_to_end.md) covers the pipeline each
    snapshot passes through; [DER placement](tutorial_ders.md) grows the PV
    fleet systematically; the [VVWO tutorial](tutorial_vvwo.md) adds the
    inverter voltage control that the midday regime motivates.

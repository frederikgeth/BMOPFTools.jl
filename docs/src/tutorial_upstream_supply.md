# [Where the source sits: busbar, transformer, grid](@id tutorial-upstream-supply)

This tutorial is for engineers who study low-voltage feeders that arrive with
the voltage source pinned on the secondary busbar of the distribution
transformer. Afterward you can supply the same feeder through its transformer
with [`UpstreamSupplyEdit`](@ref), add the medium-voltage grid behind it, and
read how the photovoltaic (PV) hosting capacity, the binding constraint, the
voltage unbalance and the transformer loading change from one model to the
next.

A voltage source in BMOPF is ideal: the bus it sits on keeps its voltage
whatever flows through it. On an LV busbar this removes the transformer from
the study, together with its leakage drop, its tap, its rating and the grid
impedance behind it. Whether that matters depends on the question, so this
page measures it on one feeder in three models:

| Model | What supplies the busbar |
|:--|:--|
| A | An ideal source pinned at 230 V phase-to-neutral |
| B | A 100 kVA 11 kV / 433 V Dyn transformer at a fixed tap, from an ideal 11 kV source |
| C | Model B with a 50 MVA fault level at 11 kV and the tap left to the OPF |

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`, `JuMP` and `Ipopt`, and the
    [scenario edits](scenario_edits.md) page for how edits are applied and
    recorded. Building this page runs 24 Ipopt OPF solves on a four-bus
    feeder, under a minute on a laptop.

## The feeder and the question

The feeder is `test/data/case_development/feeder.json`, which ships with the
package: four buses on one four-wire cable, two unbalanced loads of 3.9 kW
each, and the EN 50160 phase-to-neutral window of 207–253 V on the source bus
and the buses that have customers. The cable is stretched from 200 m to 600 m so that voltage
rise, not the 90 A cable rating, limits export. A three-phase PV system at
the far end may export up to 30 kW per phase at unity power factor, and its
negative cost makes the OPF export as much as the constraints allow. That
export is the hosting capacity of the far bus.

```@example upstream
using BMOPFTools, JuMP, Ipopt, Printf
quiet = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "sb" => "yes",
                                  "max_iter" => 3000)
base = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "case_development", "feeder.json"))
for l in values(base["line"])
    l["length"] *= 3
end
base["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}(
    "bus" => "far", "terminal_map" => ["1", "2", "3", "n"], "topology" => "FOUR_LEG",
    "prime_mover" => "PV", "s_max" => fill(30e3, 3),
    "p_min" => zeros(3), "p_max" => fill(30e3, 3), "q_min" => zeros(3), "q_max" => zeros(3),
    "cost" => fill(-1.0, 3)))
nothing # hide
```

The two edited models start from the same `base`. `region = "AU-QLD"` with
`s_rating = 100e3` selects the 100 kVA unit of the Queensland reference
series. Model B keeps the default `tap = :calibrate`: the tap is fixed at the
value that returns 230 V on the busbar at no load, so A and B agree when
nothing flows. Model C makes the tap a decision in the unit's range and adds
the grid's Thevenin impedance with `s_sc`.

```@example upstream
supply(; kw...) = UpstreamSupplyEdit(; v_upstream = 11_000.0, region = "AU-QLD",
                                     s_rating = 100e3, kw...)
net_b, man_b = apply_scenario(base, supply(); name = "B")
net_c, man_c = apply_scenario(base, supply(tap = :free, s_sc = 50e6); name = "C")
models = ["A  pinned busbar" => base, "B  transformer, fixed tap" => net_b,
          "C  + 50 MVA grid, free tap" => net_c]
choice = only(man_b.edit_selections[1]["choices"])
println("unit ", choice["unit"], ", calibrated tap ", round(choice["tap"]; digits = 4))
```

## Three models, one feeder

The function below solves one model and reads six quantities from the
result:

- the PV export, the hosting capacity;
- the highest phase-to-neutral voltage, and the binding constraint: the
  voltage ceiling, the cable rating, the transformer rating or the end of the
  tap range;
- the voltage unbalance factor (VUF) at the far bus, the ratio of the
  negative- to the positive-sequence voltage;
- the transformer loading, the source's apparent power over the rating. The
  source sits on the 11 kV side, so this includes the transformer's losses.
- the short-circuit ratio (SCR) at the busbar, the busbar fault level over
  the hosting capacity. The fault level is the three-phase
  ``S''_k = U_n^2/|Z_T + Z_Q|`` at the busbar's 400 V nominal voltage, in the
  IEC 60909 manner: the transformer impedance ``Z_T`` from the unit's
  ``r`` and ``x`` per unit on its rated 433 V, and the grid impedance
  ``Z_Q`` from its 50 MVA at X/R 10, referred to 433 V by the rated ratio.
  The voltage and transformer correction factors are taken as 1.

```@example upstream
const V_MAX = 253.0
const FEEDER = ("source", "near", "joint", "far")   # the LV buses
const UNIT = transformer_unit(choice["unit"])
const U_N = 400.0                         # busbar nominal line-to-line voltage [V]
function fault_level(s_sc_mv)             # three-phase S''k at the busbar [VA]
    u_rt = UNIT.ratios_V[1][2]            # rated secondary, 433 V
    z_t = (UNIT.r_pu + im * UNIT.x_pu) * u_rt^2 / UNIT.s_rating_VA
    z_q = isfinite(s_sc_mv) ? u_rt^2 / s_sc_mv * (1 + 10im) / abs(1 + 10im) : 0im
    U_N^2 / abs(z_t + z_q)
end
vph(r, b, t) = complex(r["bus"][b][t]["vr"], r["bus"][b][t]["vi"]) -
               complex(r["bus"][b]["n"]["vr"], r["bus"][b]["n"]["vi"])
function vuf(r, b)
    a = cis(2π / 3)
    v1, v2, v3 = (vph(r, b, t) for t in ("1", "2", "3"))
    abs(v1 + a^2 * v2 + a * v3) / abs(v1 + a * v2 + a^2 * v3)
end
function study(net; s_sc_mv = Inf)
    r = solve_opf(net; optimizer = quiet)
    p = sum(v["pg"] for v in values(r["ibr"]["pv"]))
    vmax = maximum(abs(vph(r, b, t)) for b in FEEDER for t in ("1", "2", "3"))
    cable = maximum(r["line"][l][t]["cm_fr"] / net["linecode"]["cable"]["i_max"][k]
                    for l in ("l1", "l2", "l3") for (k, t) in enumerate(("1", "2", "3", "n")))
    s_src = abs(sum(complex(v["ps"], v["qs"]) for v in values(only(values(r["voltage_source"])))))
    tx = get(get(r, "transformer", Dict()), "upstream_grid", nothing)
    s_r = get(only(values(get(get(net, "transformer", Dict()), "delta_wye", Dict("_" => Dict())))),
              "s_rating", Inf)
    binding = String[]
    vmax >= V_MAX - 0.01 && push!(binding, "voltage")
    cable >= 0.99 && push!(binding, "cable rating")
    s_src / s_r >= 0.99 && push!(binding, "transformer rating")
    tx !== nothing && get(tx, "tap_binding", false) === true && push!(binding, "tap range")
    s_k = isfinite(s_r) ? fault_level(s_sc_mv) : Inf
    tap = tx !== nothing && haskey(tx, "tap") ? tx["tap"] :
          isfinite(s_r) ? net["transformer"]["delta_wye"]["upstream_grid"]["tap"] : NaN
    (; status = r["termination_status"], p, vmax, binding = join(binding, " + "),
       vuf = vuf(r, "far"), loading = isfinite(s_r) ? s_src / s_r : NaN, s_k, scr = s_k / p, tap)
end
results = [label => study(net; s_sc_mv = label[1] == 'C' ? 50e6 : Inf) for (label, net) in models]
fmt(x, d) = isfinite(x) ? string(round(x; digits = d)) : isinf(x) ? "∞" : "—"
@printf("%-28s %8s %8s %8s %9s %10s %6s %7s  %s\n", "model", "PV [kW]", "Vmax [V]", "VUF [%]",
        "load [%]", "S''k [MVA]", "SCR", "tap", "binding")
for (label, o) in results
    @printf("%-28s %8.1f %8.2f %8.3f %9s %10s %6s %7s  %s\n", label, o.p / 1e3, o.vmax,
            100 * o.vuf, fmt(100 * o.loading, 1), fmt(o.s_k / 1e6, 3), fmt(o.scr, 1),
            fmt(o.tap, 3), o.binding)
end
@assert all(o.status in ("LOCALLY_SOLVED", "OPTIMAL") for (_, o) in results)
hc = Dict(label[1] => o.p for (label, o) in results)
@assert hc['B'] < hc['A'] < hc['C']
```

Read the table from the top. The voltage ceiling binds in all three models,
but at different exports. In model A the busbar is held at 230 V, so the
whole window above it is available to the cable's voltage rise. In model B
the export also flows back through the transformer, whose leakage impedance
raises the busbar voltage under reverse power flow; the far bus reaches
253 V at a lower export, so model A overstates the hosting capacity of a
transformer left at its calibrated tap. In model C the OPF moves the tap to
the end of its range, which lowers the busbar voltage and buys back more
than the transformer cost, until the tap range binds as well. The tap of
these Queensland units is off-circuit, so model C answers "what is the best
fixed setting for this export case", not "what would an on-load tap changer
do minute by minute".

Two quantities exist only in models B and C: the transformer loading and
the busbar fault level behind the SCR. Here the loading stays well below the
rating, so the transformer constrains this feeder through its impedance and
tap, not its rating. The 50 MVA grid lowers the busbar fault level only a
little, because the transformer's ``u_k`` of 4 % on 100 kVA dominates it.
The unit's rated 433 V is above the 400 V busbar, so the fault level at the
busbar's own voltage is below the unit's nameplate figure ``S_r/u_k``. In
model A the fault level is infinite, so the SCR is too, and any
grid-strength argument about inverters made from that model is empty.

The unbalance column shows the third effect. The pinned busbar has perfectly
balanced voltages by construction. With the transformer in place the busbar
voltage follows the unbalanced load currents, so the VUF at the far bus
rises.

## The tap and the MV voltage

Model C chose a tap for one assumed 11 kV voltage. The MV voltage is an
assumption too, and the tap that is best at one MV voltage is not best at
another. The sweep below fixes the tap at each of the unit's seven positions
(0.95 to 1.10 in 2.5 % steps), sets the 11 kV source to 0.97, 1.00 or 1.03
per unit, and records the hosting capacity of model B.

```@example upstream
taps = 0.95:0.025:1.10
v_mv = (0.97, 1.00, 1.03)
@printf("%6s", "tap")
foreach(v -> @printf("%12s", "MV $(v) pu"), v_mv); println()
grid = Dict{Tuple{Float64,Float64},Float64}()
for t in taps
    @printf("%6.3f", t)
    for v in v_mv
        n, _ = apply_scenario(base, supply(tap = t))
        n["voltage_source"]["grid"]["v_magnitude"] .*= v
        r = solve_opf(n; optimizer = quiet)
        ok = r["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        grid[(t, v)] = ok ? sum(x["pg"] for x in values(r["ibr"]["pv"])) / 1e3 : NaN
        @printf("%12s", ok ? fmt(grid[(t, v)], 1) : "infeasible")
    end
    println()
end
@assert grid[(1.10, 1.03)] < grid[(1.10, 0.97)]
@assert isnan(grid[(0.95, 1.00)])
@assert abs(grid[(1.10, 1.00)] - hc['C'] / 1e3) < 0.5   # kW: the grid barely matters here
```

Each column rises with the tap, because a higher tap on the delta winding
lowers the secondary voltage. Each row falls as the MV voltage rises,
because the 11 kV voltage passes straight through to the busbar. At no load
the busbar voltage scales with the ratio of MV voltage to tap, so a 6 %
higher MV voltage needs about a 6 % higher tap, between two and three steps,
for the same export; the table shows that trade. An infeasible cell is one
where the busbar is above 253 V before the PV exports anything, so no export
is feasible. The tap-1.10 entry at 1.00 per unit matches model C, which says
the 50 MVA grid impedance changes the hosting capacity of this feeder very
little. A hosting-capacity figure from a pinned busbar hides this dependence
on the MV voltage; the model with the transformer shows which assumption the
answer rests on.

## When not to use it

Keep the pinned busbar when the busbar voltage is what you know: a measured
time series at the transformer secondary, or a planning study whose boundary
condition is a stated busbar voltage. Supplying such a case through a
reference transformer replaces a measurement with two assumptions, the unit
and the MV voltage. Use [`SourceImpedanceEdit`](@ref) alone when the
transformer is already in the case and only the grid behind it is missing.
The reference unit is a plausible unit of its region, not the installed one:
when the installed unit's nameplate is known, pass it as `parameters`
instead. `analyze` reports a source pinned on an LV busbar that supplies
loads as `I.PROV.SOURCE_AT_LV_BUSBAR`, so that this choice is made on
purpose.

## See also

- [Scenario edits](scenario_edits.md): the other edits, how they compose,
  and how a manifest records what an edit changed.
- [Transformer tap optimization](@ref tap-optimisation): the free-tap model
  in detail.
- [Placing DERs and reading the binding constraint](tutorial_ders.md): the
  same binding-constraint reading on a larger feeder.

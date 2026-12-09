# [Phase-allocation Monte Carlo](@id phase-allocation-mc)

*How much do unknown customer phases matter on one LV feeder?*

Which phase each single-phase customer is connected to drives voltage
unbalance, neutral current and losses on a low-voltage (LV) feeder. Utility
records often do not say. Probabilistic LV impact studies already use Monte
Carlo sampling, for example over which houses adopt low-carbon technologies
and over their demand and generation profiles, and report the spread of the
outcomes rather than a single number ([1](@ref refs-phase-mc)); that study
kept each house's phase connection fixed. This tutorial applies the same idea
to the phase connection itself: it draws many allocations, solves each, and
reports the spread.

This tutorial runs such a study with [`ServicePhaseEdit`](@ref) and
[`run_case_sweep`](@ref). It draws 20 seeded allocations, adds two
deterministic rules as reference points, and repeats the sweep with the
customer neutrals earthed through [`GroundingEdit`](@ref). Every code block
runs when the docs are built, so the numbers and figures below are computed,
not pasted.

!!! warning "A seeded allocation is a study assumption"
    `:seeded_uniform` draws each customer's phase independently and uniformly.
    That is this tutorial's modeling assumption, not a practice taken from the
    cited literature, and not a model of how
    customers are actually phased on any network. Real allocations follow
    installation practice, history and local constraints, and are often far
    from uniform. The spread below answers *"how sensitive is this feeder to
    the allocation, under this assumption?"*, not *"what is the allocation?"*.

!!! note "Prerequisites"
    [First case: inspect, solve and verify](first_case.md) and the
    [Scenario edits](scenario_edits.md) page. The page needs JuMP and Ipopt
    and solves 45 power flows.

## 1. A small LV feeder with single-phase services

The feeder is **synthetic and built in this page**; it is not taken from a real
network. A 240 V three-phase source with a solidly earthed star point feeds a
four-wire backbone of four 80 m sections. Each backbone bus feeds three
customers through 25 m two-wire services (one phase conductor and the
neutral): 12 constant-power loads of 1.0–4.4 kW at a power factor of 0.95.
The cable impedances are illustrative values of the order of a 95 mm²
aluminum four-core backbone and a 25 mm² service cable, not datasheet values.
The customer neutrals are not earthed: the only earth connection is at the
source.

Every service starts on phase 1. That is a placeholder, not a third
reference allocation: [`ServicePhaseEdit`](@ref) with `operation = :rephase`
changes only the parent-side terminal of each service, so the starting phase
labels have no effect on the drawn allocations.

```@setup phasemc
using BMOPFTools
include(joinpath(pkgdir(BMOPFTools), "docs", "strip_plot.jl"))
```

```@example phasemc
using BMOPFTools, JuMP, Ipopt
const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

const DEMAND_KW = [3.5, 1.2, 2.4, 4.0, 1.8, 2.9, 1.5, 3.2, 2.1, 4.4, 1.0, 2.6]

function lv_feeder()
    four = ["1", "2", "3", "n"]
    backbone = Dict{String,Any}()            # Ω/m, 4 × 4, with mutual reactance
    for i in 1:4, j in 1:4
        backbone["R_series_$(i)_$(j)"] = i == j ? 3.2e-4 : 0.0
        backbone["X_series_$(i)_$(j)"] = i == j ? 0.8e-4 : 0.3e-4
    end
    service = Dict{String,Any}(              # Ω/m, 2 × 2: phase and neutral
        "R_series_1_1" => 1.2e-3, "R_series_2_2" => 1.2e-3,
        "R_series_1_2" => 0.0,    "R_series_2_1" => 0.0,
        "X_series_1_1" => 0.9e-4, "X_series_2_2" => 0.9e-4,
        "X_series_1_2" => 0.4e-4, "X_series_2_1" => 0.4e-4)
    bus = Dict{String,Any}("src" => Dict{String,Any}("terminal_names" => four,
        "perfectly_grounded_terminals" => ["n"]))
    line = Dict{String,Any}(); load = Dict{String,Any}()
    parent = "src"; c = 0
    for k in 1:4
        pole = "p$k"
        bus[pole] = Dict{String,Any}("terminal_names" => four)
        line["main_$k"] = Dict{String,Any}("bus_from" => parent, "bus_to" => pole,
            "terminal_map_from" => four, "terminal_map_to" => four,
            "linecode" => "backbone", "length" => 80.0)
        parent = pole
        for _ in 1:3
            c += 1; id = lpad(c, 2, '0'); house = "house_$id"
            bus[house] = Dict{String,Any}("terminal_names" => ["1", "n"])
            line["svc_$id"] = Dict{String,Any}("bus_from" => pole, "bus_to" => house,
                "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
                "linecode" => "service", "length" => 25.0)
            p = 1000 * DEMAND_KW[c]
            load[house] = Dict{String,Any}("bus" => house, "terminal_map" => ["1", "n"],
                "configuration" => "WYE", "model" => "constant_power",
                "p_nom" => [p], "q_nom" => [p * tan(acos(0.95))], "v_nom" => [230.0])
        end
    end
    Dict{String,Any}("name" => "synthetic_lv_services", "bus" => bus,
        "voltage_source" => Dict{String,Any}("tx" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(240.0, 3),
            "v_angle" => [0.0, -2pi/3, 2pi/3])),
        "linecode" => Dict{String,Any}("backbone" => backbone, "service" => service),
        "line" => line, "load" => load)
end

net = lv_feeder()
println(length(net["line"]), " lines, ", length(net["load"]), " customers, ",
        sum(DEMAND_KW), " kW in total")
```

## 2. What to measure

Three outcomes per solved allocation, each read from the solved result:

- **maximum neutral-voltage magnitude** over all buses, ``\max |V_n|``,
  measured against the earth reference at the source. Unbalanced phase
  currents return on the neutral and lift it above earth along the feeder.
- **maximum voltage-unbalance factor** over the four backbone buses,
  ``\mathrm{VUF} = |V_2|/|V_1|``, the ratio of negative- to positive-sequence
  voltage. Subtracting the neutral voltage from all three phases changes
  only the zero sequence, so phase-to-neutral and phase-to-earth voltages give
  the same VUF.
- **line active losses**, the sweep's standard `p_loss` metric: the sum of
  the active losses in the backbone and service lines. It does not include
  power dissipated in earth electrodes; section 4 reports that separately for
  the earthed cases.

Before computing any outcome, every result must have terminated successfully
with a feasible primal point. A failed or infeasible solve can still return
voltages and losses (for example zeros at an iteration limit), which would
look like an excellent allocation. For this fixed example the build fails and
names the scenario instead of dropping the draw.

```@example phasemc
function require_solved(name, r)
    t = r["termination_status"]; p = r["primal_status"]
    t in ("LOCALLY_SOLVED", "OPTIMAL") && p == "FEASIBLE_POINT" ||
        error("scenario '$name' did not solve: termination $t, primal $p")
    r
end

vbus(r, b, t) = complex(r["bus"][b][t]["vr"], r["bus"][b][t]["vi"])

max_neutral_v(r) = maximum(abs(vbus(r, b, "n")) for b in keys(r["bus"])
                           if haskey(r["bus"][b], "n"))

function max_vuf(r)
    a = cis(2pi / 3)
    maximum(("p1", "p2", "p3", "p4")) do b
        V = [vbus(r, b, t) for t in ("1", "2", "3")]
        abs(V[1] + a^2 * V[2] + a * V[3]) / abs(V[1] + a * V[2] + a^2 * V[3])
    end
end
nothing # hide
```

As a first reference, solve the placeholder allocation, with all 12 customers
on phase 1. It is an extreme allocation, not a plausible one.

```@example phasemc
r_all1 = require_solved("all on phase 1", solve_pf(net; optimizer = OPT))
println(r_all1["termination_status"], ": max |Vn| = ", round(max_neutral_v(r_all1), digits = 1),
        " V, max VUF = ", round(100 * max_vuf(r_all1), digits = 2),
        " %, line losses = ", round(r_all1["losses"]["p_loss"]), " W")
```

## 3. One seeded allocation

[`preview_scenario`](@ref) shows what an edit would do without solving.
`line_ids = :all` selects every radial end service the operation supports,
and `assign = :seeded_uniform` draws a phase for each. The seeded rule hashes
the seed and each line id with SHA-256, so seed 1 gives the same allocation
on every Julia version and platform.

```@example phasemc
edit(s) = ServicePhaseEdit(line_ids = :all, operation = :rephase,
                           assign = :seeded_uniform, seed = s)
pv = preview_scenario(net, [edit(1)])
```

Every choice is recorded as a structured record, with the line, the phase,
its order and the draw:

```@example phasemc
for c in pv.selections[1]["choices"]
    println(rpad(c["line"], 8), "phase ", c["phase"], "   draw ", round(c["draw"], digits = 3))
end
```

Every sweep row carries the same records in its manifest, under
`edit_selections`, one per edit; services that keep their phase are listed
too. The helper below reads the allocation from the phase edit's choices and
sums the demand on each phase.

```@example phasemc
function allocation(manifest)
    sel = only(s for s in manifest["edit_selections"] if haskey(s, "choices"))
    Dict(c["line"] => c["phase"] for c in sel["choices"])
end
phase_kw(phase) = [sum(DEMAND_KW[parse(Int, id[5:end])] for (id, p) in phase if p == ph; init = 0.0)
                   for ph in ("1", "2", "3")]
phase_kw(allocation(manifest_to_dict(apply_scenario(net, [edit(1)])[2])))
```

## 4. The sweep

Twenty seeds of the seeded rule, plus two deterministic rules as reference
points:

- `:round_robin` cycles through phases 1, 2, 3 in breadth-first order from
  the source, so each backbone bus gets one customer per phase;
- `:balance_greedy` places the largest demand first, each on the phase with
  the least demand so far, a simple greedy heuristic for phase balancing.

The sweep runs twice: once as built (only the source star point earthed) and
once with every customer neutral also earthed through a 10 Ω electrode, a multiple
earthed neutral (MEN) arrangement. The 10 Ω value is an assumption for this
study, recorded in the manifest, not a design value.

```@example phasemc
const Z_MEN = 10.0     # Ω, per customer electrode
men = GroundingEdit(template = :load_buses, impedance = Z_MEN,
    assumptions = ["MEN earthing at every customer point, 10 Ω electrode (study assumption)"])

function specs(prefix, extra)
    scenario(name, r; seed = nothing) = CaseScenario(name = "$(prefix)$name",
        edits = ScenarioEdit[ServicePhaseEdit(line_ids = :all, operation = :rephase,
                                              assign = r, seed = seed); extra])
    [[scenario("seed_$s", :seeded_uniform; seed = s) for s in 1:20];
     scenario("balance_greedy", :balance_greedy); scenario("round_robin", :round_robin)]
end

rows = run_case_sweep(net, [specs("", ScenarioEdit[]); specs("men_", ScenarioEdit[men])];
                      solve = n -> solve_pf(n; optimizer = OPT), keep_results = true)
for row in rows
    row["status"] == "completed" || error("scenario '$(row["name"])' failed: $(row["error"])")
    require_solved(row["name"], row["result"])
end
println(length(rows), " scenarios solved; termination statuses ",
        unique(r["termination_status"] for r in rows), ", primal statuses ",
        unique(r["result"]["primal_status"] for r in rows))
```

`completed` means only that the solve ran, which is why the loop above also
checks the termination and primal status of every row. Each row keeps the hash of the
materialized case, the full manifest of edits and the solution profile, so
any point in the figures can be traced back to its allocation.

```@example phasemc
# Power in the MEN electrodes: |V_n|² / Z at each earthed customer neutral.
electrode_w(row) = startswith(row["name"], "men_") ?
    sum(abs2(vbus(row["result"], b, "n")) / Z_MEN for b in keys(net["load"])) : 0.0
outcomes(row) = (vn = max_neutral_v(row["result"]), vuf = 100 * max_vuf(row["result"]),
                 loss = row["metrics"]["p_loss"], electrode = electrode_w(row),
                 kw = phase_kw(allocation(row["manifest"])))
out = Dict(row["name"] => outcomes(row) for row in rows)

println(rpad("allocation", 20), rpad("kW on phases 1/2/3", 22), rpad("max |Vn| [V]", 14),
        rpad("max VUF [%]", 13), "line losses [W]")
for name in ("seed_1", "seed_2", "seed_3", "balance_greedy", "round_robin")
    o = out[name]
    println(rpad(name, 20), rpad(join(round.(o.kw, digits = 1), " / "), 22),
            rpad(round(o.vn, digits = 2), 14), rpad(round(o.vuf, digits = 2), 13), round(o.loss))
end
```

In the earthed cases, the electrodes dissipate power that `p_loss` does not
count. It is small next to the line losses here:

```@example phasemc
for name in ("seed_3", "balance_greedy", "round_robin")
    o = out["men_" * name]
    println(rpad("men_" * name, 22), "line ", round(o.loss, digits = 1), " W + electrodes ",
            round(o.electrode, digits = 1), " W = ", round(o.loss + o.electrode, digits = 1), " W")
end
```

## 5. The distributions

Each dot is one seeded allocation; the two symbols are the deterministic
rules. The upper strip of each panel has the source earth only, the lower
strip adds the 10 Ω MEN electrodes at every customer.

```@example phasemc
strips = ("source earth only" => "", "+ MEN, 10 Ω per customer" => "men_")
seeds = ["seed_$s" for s in 1:20]
panel(title, unit, f) = (title = title, unit = unit, data = Dict(
    label => (draws = [f(out[prefix * s]) for s in seeds],
              marks = [("balance_greedy", f(out[prefix * "balance_greedy"])),
                       ("round_robin", f(out[prefix * "round_robin"]))])
    for (label, prefix) in strips))
strip_plot([panel("Maximum neutral-voltage magnitude", "V", o -> o.vn),
            panel("Maximum voltage-unbalance factor", "%", o -> o.vuf),
            panel("Line active losses", "W", o -> o.loss)];
           rows = first.(strips))
```

A summary of the seeded spread, as the range and the median:

```@example phasemc
median(x) = (y = sort(x); n = length(y); (y[(n + 1) ÷ 2] + y[n ÷ 2 + 1]) / 2)
for (label, prefix) in strips, (name, f) in (("max |Vn| [V]", o -> o.vn),
                                             ("max VUF [%]", o -> o.vuf),
                                             ("line losses [W]", o -> o.loss))
    x = [f(out[prefix * s]) for s in seeds]
    println(rpad(label, 26), rpad(name, 17), "min ", rpad(round(minimum(x), sigdigits = 3), 7),
            "median ", rpad(round(median(x), sigdigits = 3), 7), "max ", round(maximum(x), sigdigits = 3))
end
# Pin the conclusions that section 6 states in prose. # hide
spread(f, p = "") = (x = [f(out[p * s]) for s in seeds]; maximum(x) / minimum(x)) # hide
@assert 4.5 < spread(o -> o.vn) < 5.5        # max |Vn|: "a factor of about five" # hide
@assert spread(o -> o.vuf) > 6               # max VUF: "more than six" # hide
@assert 1.8 < spread(o -> o.loss) < 2.3      # losses: "roughly double" # hide
g, rr = out["balance_greedy"], out["round_robin"] # hide
@assert round.(g.kw, digits = 1) == [10.3, 10.2, 10.1] && round.(rr.kw, digits = 1) == [13.4, 7.2, 10.0] # hide
@assert rr.vn < g.vn && rr.vuf < g.vuf && abs(rr.loss - 453) < 1 && abs(g.loss - 502) < 1 # hide
@assert count(s -> (o = out[s]; o.vn < min(g.vn, rr.vn) && o.vuf < min(g.vuf, rr.vuf) && o.loss < min(g.loss, rr.loss)), seeds) == 2 # hide
@assert sum(DEMAND_KW[[10, 8, 12]]) ≈ sum(DEMAND_KW[[1, 2, 4, 7]]) ≈ sum(DEMAND_KW[[3, 5, 6, 9, 11]]) ≈ sum(DEMAND_KW) / 3 # an even 10.2 kW split exists # hide
@assert all(s -> 0.9 < out["men_" * s].vn / out[s].vn <= 1 && abs(out["men_" * s].vuf / out[s].vuf - 1) < 0.02, seeds) # MEN barely moves Vn and VUF # hide
@assert all(s -> out["men_" * s].electrode < 0.05 * out["men_" * s].loss, [seeds; "balance_greedy"; "round_robin"]) # hide
```

## 6. Reading the result

**The allocation matters more than any one number suggests.** Across 20 draws
on the same feeder with the same demand, the maximum neutral voltage varies
by a factor of about five from the best to the worst draw, the maximum VUF by
more than six, and the line losses roughly double. A study that solved one assumed allocation would report one
point from that range without saying which.

**Balancing kilowatts is not balancing the feeder.** `:balance_greedy` gives
more even phase totals than `:round_robin` (10.3 / 10.2 / 10.1 kW against
13.4 / 7.2 / 10.0 kW), yet `:round_robin` gives lower neutral displacement,
VUF and line losses here (453 W against 502 W in the table above). A rule's
objective, here an even kW split per phase, is not the electrical outcome:
losses also depend on where each customer sits along the feeder. Greedy is not the most even split either: these
twelve demands also admit 10.2 / 10.2 / 10.2 kW. The greedy rule balances the totals per galvanic
island and ignores *where* along the feeder each customer is. Round-robin
puts the three customers of every backbone bus on three different phases, so
their unbalanced currents partly cancel bus by bus along the backbone instead
of only in total at the source. On another feeder, or with other demands, the order can change.
Two of the twenty random draws beat both rules on every outcome. Neither rule is
an optimal phasing; phase balancing as an optimization problem, choosing
phase swaps to minimize unbalance, is a separate study ([2](@ref refs-phase-mc)).

**MEN electrodes at 10 Ω barely move the neutral.** The earthed lower strips
shift only slightly, and the VUF hardly at all: earth current flows in the
zero-sequence path and leaves the negative sequence almost unchanged. A 10 Ω electrode is large compared with the impedance of
the neutral conductor back to the source, so it diverts little of the neutral
current into the earth. The neutral voltage is set mainly by the allocation,
not by this earthing arrangement. Lower electrode impedances, or a different
earthing template, change that; see [Neutral-grounding
scenarios](scenario_edits.md#Neutral-grounding-scenarios) and
[Ground, neutral, and earth return](tutorial_grounding.md). The model has
no soil, touch-voltage or protection behavior.

## 7. What this study does and does not show

- It shows how sensitive **this synthetic feeder** is to the phase allocation,
  under a uniform, independent draw per customer, with one fixed demand
  snapshot.
- It does not estimate the real allocation of any network, nor the
  probability of any outcome on a real network. With 12 customers and three
  phases there are 3¹² = 531 441 allocations; 20 draws show the spread, not
  its tails. Probabilistic impact studies also sample demand and generation
  profiles and where low-carbon technologies are installed
  ([1](@ref refs-phase-mc)); this page fixes all of those.
- The two rules are reference points, not recommendations.

To scale the study up, raise the seed count, add demand scenarios through
`CaseScenario(demand_scale = …)` or time-series snapshots, or swap the power
flow for an OPF in the `solve` callback; [`run_case_sweep`](@ref) keeps every
row's manifest and case hash, and [`write_case_log`](@ref) records them with
the stated assumptions.

## [References](@id refs-phase-mc)

1. A. Navarro-Espinosa, L. F. Ochoa, "Probabilistic impact assessment of low
   carbon technologies in LV distribution systems," *IEEE Transactions on
   Power Systems* 31(3) (2016) 2192–2203.
2. J. Zhu, M.-Y. Chow, F. Zhang, "Phase balancing using mixed-integer
   programming," *IEEE Transactions on Power Systems* 13(4) (1998) 1487–1492.

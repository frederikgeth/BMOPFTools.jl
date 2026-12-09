# Placing DERs and reading the *binding constraint*

!!! note "External dataset"
    This tutorial uses CC BY-NC-SA data kept in BMOPFDraftData. Set
    `ENV["BMOPF_RESTRICTED_DATA"] = "/path/to/BMOPFDraftData/test/data"`
    before running it. The dataset retains its upstream license and is not
    bundled with BMOPFTools. These dataset examples are shown as code and
    are not executed by the package documentation build.

This tutorial is for you if you study hosting capacity or DER coordination
and want to read an OPF result for which network constraint limits the DERs.
Afterward you can place a DER fleet with a recipe, impose voltage and thermal
limits, and identify the binding constraint from the solved result.

Such studies turn on one question: when the cheap distributed generation
wants to run, which network constraint stops it? A power flow answers it only
after the fact: inject some power, solve, and check whether a voltage or a
current came out too high. An optimal power flow (OPF) dispatches the DERs
against the network physics and the operating envelope in one solve, and the
**active constraint set** of the optimum, the constraints that hold with
equality, names the limit. Which constraint binds, and which DER is curtailed
to respect it, is the result to read, more than the objective value.

The tutorial places DERs on a raw LV feeder with recipes (`add_ibrs` and
`add_generators`) and runs three scenarios on the same feeder and DER fleet.
Scenarios B and C share the operating point and the limit set and differ only
in the service-cable linecode (its ampacity, plus zeroed charging shunts), yet
the active constraint moves from voltage to thermal, and the optimal dispatch
moves with it.

The framing follows the network-aware curtailment / dynamic-hosting-capacity view
of Badmus & Pandey [[1]](@ref refs-ders), on the four-wire IVR-EN model of Deakin,
Pandey & Geth [[2]](@ref refs-ders); see also [Positioning & ecosystem](positioning.md)
for where BMOPFTools sits relative to the wider distribution-OPF ecosystem.

!!! note "Prerequisites"
    The [utility-data end-to-end tutorial](tutorial_end_to_end.md) introduces the
    conversion and preparation pipeline used here and requires the same external
    dataset. You also need JuMP and Ipopt; see [Installation](installation.md).
    These dataset examples are not executed during the docs build. For a
    self-contained introduction, use [First case](first_case.md), followed by
    [Developing OPF case families](tutorial_case_development.md).

The complete, standalone script is
[`examples/place_and_solve_ders.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/examples/place_and_solve_ders.jl):

```
julia --project=test examples/place_and_solve_ders.jl
```

## The setup

We use the real `LV1_14bus` feeder (11 kV / 433 V, two single-phase customers on
phases 1 and 2), loaded from its BMOPF JSON export with [`parse_bmopf`](@ref).

!!! note "Terminal names differ from the from_dss path"
    This case comes from a BMOPF JSON file whose phase terminals are numbered
    `"1"`, `"2"`, `"3"`; the `from_dss` path used in the end-to-end tutorial
    labels the same feeder's terminals `"a"`, `"b"`, `"c"`. The physics is the
    same; only the label convention differs. See the
    [terminals primer](terminals_primer.md).

Instead of hand-writing each DER, declare them with a recipe. The library
chooses the buses from the network's own semantics and records every field it
writes:

```julia
using BMOPFTools

IBR_RECIPE = IBRRecipe(
    strategy = :load_following,   # one PV IBR per load bus
    s_fraction = 5.0,             # s_max = 5.0 × local load (50 kVA here)
    s_to_p_ratio = 0.90,          # p_avail = 0.9 × s_max: leaves VA headroom
    cost_basis = :uniform, der_cost_uniform = 0.2)   # cheaper than the slack (1.0)

GEN_RECIPE = GeneratorRecipe(
    strategy = :load_following,
    der_p_fraction = 0.5,         # p_max = 0.5 × local load (5 kW here)
    cost_basis = :uniform, der_cost_uniform = 0.3)   # dearer than PV, cheaper than slack
```

!!! note "Why both `add_ibrs` and `add_generators`"
    The two calls place different objects: converter-interfaced `ibr` units
    with an apparent-power nameplate and a `P²+Q²≤s_max²` circle, and thin
    `generator` units with only an active-power box and a cost. Placing both
    gives two priced tiers below the slack (cheap PV IBRs, mid-priced
    generators). The `:load_following` strategy puts one of each on every load
    bus; the IBRs are PV because `:PV` is the default `prime_mover`. See
    [Adding IBRs](@ref adding-IBRs-der-placement) for the object choice,
    absolute (kVA) sizing, zero-load buses, and other DER technologies.

The scenarios need some network changes before placement, so one function
wraps the whole preparation. It loads the JSON, strips the pre-existing DERs
(the recipes place every DER), scales the source voltage so the LV head sits
at `head_pu` on a 230 V base, and stretches the two service drops to 30 m
(the raw drops of about 6 m are too short to develop an LV voltage rise). For
scenario C it also moves the drops onto a derated 16 mm² linecode with its
charging shunts zeroed:

```julia
const LV_LN_V    = 230.0                        # phase-to-neutral base we report in
const HEAD_SCALE = LV_LN_V / (433.0 / sqrt(3))  # 433 V feeder head → 230 V base
const DROP_LINES = ("l_3726", "l_2126")         # the two service drops

function base_net(; head_pu = 1.0, drop_m = 30.0, derate = false, imax = 90.0)
    net = parse_bmopf(joinpath(ENV["BMOPF_RESTRICTED_DATA"], "LV", "lv1_14bus.json"))
    delete!(net, "ibr"); delete!(net, "generator")   # clean slate: recipes place all DERs

    # Strip any source cost so augment_case prices the slack itself, and scale the head.
    for (_, vs) in net["voltage_source"]
        delete!(vs, "cost")
        vs["v_magnitude"] = [HEAD_SCALE * head_pu * v for v in vs["v_magnitude"]]
    end

    for lid in DROP_LINES
        line = net["line"][lid]
        line["length"] = drop_m
        if derate   # scenario C: a private, derated linecode on the drops only
            lc = deepcopy(net["linecode"][line["linecode"]])
            for k in keys(lc)   # zero the charging shunt: thermal limit on conductor current alone
                (startswith(k, "G_") || startswith(k, "B_")) && (lc[k] = 0.0)
            end
            lc["i_max"] = fill(imax, length(lc["i_max"]))
            net["linecode"]["derated_$lid"] = lc
            line["linecode"] = "derated_$lid"
        end
    end

    net, _ = add_ibrs(net; recipe = IBR_RECIPE)
    net, _ = add_generators(net; recipe = GEN_RECIPE)
    return net
end

lv_buses(net) = [b for b in keys(net["bus"])
                 if b != first(values(net["voltage_source"]))["bus"]]

# EN 50160 phase-to-neutral envelope, imposed explicitly on every LV bus on the
# 230 V base (so we control exactly the limit we mean).
function set_vpn_limits!(net)
    for b in lv_buses(net)
        net["bus"][b]["vpn_max"] = fill(1.10 * LV_LN_V, 3)
        net["bus"][b]["vpn_min"] = fill(0.90 * LV_LN_V, 3)
    end
    return net
end
```

`augment_case` then fills the IBR active-power bounds and EN 50549-1 reactive
box, the generator reactive limits, and a per-phase slack price (the
`P²+Q²≤s_max²` circle is part of the OPF's IBR model, not an augmented field).
The thermal pass stays off, so the current limits are the ratings already on
the linecodes: `lv1_14bus.json` carries `i_max = 600` A on every linecode (the
OpenDSS default, not a conductor rating), and scenario C replaces it on the two
drops with `imax`. Two [`AugmentationRecipe`](@ref) presets both skip the
EN 50160 phase-to-neutral, phase-to-phase and unbalance passes; A keeps the
loose `v_min`/`v_max` guard bounds (0.85/1.15 pu), while B and C drop them and
take their voltage ceiling from `set_vpn_limits!`:

```julia
RECIPE_NOLIMITS = AugmentationRecipe(          # scenario A
    apply_vpn_bounds = false, apply_vpp_bounds = false,
    apply_vneg_bounds = false, apply_thermal = false)
RECIPE_LIMITS   = AugmentationRecipe(          # scenarios B and C
    apply_vpn_bounds = false, apply_vpp_bounds = false,
    apply_vneg_bounds = false, apply_v_bounds = false)
```

```@setup ders
# Metric and reporting helpers — identical to examples/place_and_solve_ders.jl
# (see that script for the commented versions): vpn_pu reads the phase-to-neutral
# magnitude, max_thermal the worst cm_fr/i_max utilization, classify names the
# headline active constraint, and run_scenario/show_outcome wrap
# augment_case → solve_opf → report.
using JuMP, Ipopt, Printf

const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0,
                                      "max_iter" => 2000)
const VPN_MAX_PU = 1.10

function vpn_pu(res, b, t)
    ph = res["bus"][b]
    (haskey(ph, t) && haskey(get(ph, "n", Dict()), "vr")) || return 0.0
    n = ph["n"]
    return abs((ph[t]["vr"] - n["vr"]) + im * (ph[t]["vi"] - n["vi"])) / LV_LN_V
end

function max_thermal(net, res)
    worst = 0.0
    for (lid, line) in get(net, "line", Dict())
        lc   = get(get(net, "linecode", Dict()), get(line, "linecode", ""), Dict())
        imax = get(lc, "i_max", nothing)
        imax isa AbstractVector || continue
        tmf   = string.(get(line, "terminal_map_from", String[]))
        cvals = get(get(res, "line", Dict()), lid, Dict())
        for (k, t) in enumerate(tmf)
            (haskey(cvals, t) && k <= length(imax)) || continue
            cm = get(cvals[t], "cm_fr", NaN)
            (isfinite(cm) && imax[k] > 0) || continue
            worst = max(worst, cm / Float64(imax[k]))
        end
    end
    worst
end

function classify(max_vpn, thermal)
    v_act = max_vpn >= 0.99 * VPN_MAX_PU
    t_act = thermal >= 0.99
    v_act && t_act && return "voltage + thermal"
    t_act && return "thermal (i_max)"
    v_act && return "voltage (vpn_max)"
    return "generation bounds only"
end

function run_scenario(net, recipe)
    aug, _ = augment_case(net; recipe = recipe)
    res = solve_opf(aug; optimizer = OPT, per_unit = true)
    max_vpn = maximum(vpn_pu(res, b, t) for b in lv_buses(aug) for t in ("1", "2", "3"))
    thermal = max_thermal(aug, res)
    P = Dict{String,Float64}(); Q = Dict{String,Float64}()
    for kind in ("ibr", "generator"), (id, ph) in get(res, kind, Dict())
        P[id] = sum(v["pg"] for v in values(ph)) / 1000
        Q[id] = sum(v["qg"] for v in values(ph)) / 1000
    end
    exp_kw = -sum(v["ps"] for v in values(first(values(res["voltage_source"])))) / 1000
    return (; status = res["termination_status"], max_vpn, thermal,
              binding = classify(max_vpn, thermal), P, Q, export_kw = exp_kw)
end

function show_outcome(o)
    @printf("  status          : %s\n", o.status)
    @printf("  max V (φ-n)     : %.4f pu   (ceiling %.2f)\n", o.max_vpn, VPN_MAX_PU)
    @printf("  max thermal use : %.0f %% of i_max\n", 100 * o.thermal)
    for id in sort(collect(keys(o.P)))
        @printf("  %-10s      : P = %6.2f kW   Q = %+6.2f kvar\n", id, o.P[id], o.Q[id])
    end
    @printf("  net grid export : %6.2f kW   (negative slack P)\n", o.export_kw)
    println("  → BINDING       : ", o.binding)
end
```

The blocks below also call reporting helpers: the worst phase-to-neutral
voltage (`vpn_pu`), the worst `cm_fr/i_max` utilization (`max_thermal`), a
classifier that names the active constraint within 1 % of its bound
(`classify`), and a `run_scenario` wrapper around `augment_case → solve_opf`.
They are defined in a setup block hidden from this page, so to run the
scenarios use
[`examples/place_and_solve_ders.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/examples/place_and_solve_ders.jl),
which contains the same helpers (its `run_scenario` also takes a label). The
numbers quoted below come from running that script; they were last checked
against the package in December 2026. The recipes place one PV IBR and one
generator on each load bus:

```julia
demo = base_net()
for (iid, ibr) in sort(collect(demo["ibr"]); by = first)
    println("  IBR  ", rpad(iid, 11), "bus=", rpad(ibr["bus"], 8),
            "topo=", rpad(ibr["topology"], 13), "s_max=", ibr["s_max"], " VA")
end
for (gid, g) in sort(collect(demo["generator"]); by = first)
    println("  GEN  ", rpad(gid, 11), "bus=", rpad(g["bus"], 8),
            "cfg=", rpad(g["configuration"], 14), "p_max=", g["p_max"], " W")
end
```

Because the loads, and therefore the PV, sit on different phases, the export
is unbalanced, which is why the model keeps the neutral explicit (no Kron
reduction). Both DER tiers are priced below the slack, so the OPF sees a
merit order: cheap PV, then the mid-priced generators, then slack import.

## Three scenarios

### A — cheap DERs, no network limit

The economic baseline: head at nominal, no EN 50160 ceiling (only the 0.85/1.15 pu
guard bounds), and only the stored 600 A linecode ratings (the
`RECIPE_NOLIMITS` preset). The OPF is then a pure cost sort:

```julia
A = run_scenario(base_net(), RECIPE_NOLIMITS)
show_outcome(A)
```

Both PV units run to their 45 kW bound, and the surplus (≈ 66 kW) is exported:
the slack absorbs negative power. The mid-priced generators stay near zero
(≈ 0.1 kW each) even though the slack price is higher than theirs. Each
drop already carries about 140 A (the 24 % of the stored 600 A rating that
the script prints), so the marginal loss of injecting one more kilowatt at
those buses makes it worth less than the generators' 0.3 \$/kWh. Losses, not
a hard limit, set their dispatch: fixing the generators at `p_max` (set
`p_min = p_max` before solving) gives a higher cost. No voltage or current
limit binds, yet the network already shapes the dispatch.

### B — head run high, healthy cable → voltage binds

Now raise the feeder head to 1.05 pu (utilities run the LV head high to cover
downstream drop — precisely when midday PV export over-voltages the far end) and
impose the EN 50160 phase-to-neutral envelope (0.90–1.10 × 230 V) on every LV
bus with `set_vpn_limits!`:

```julia
B = run_scenario(set_vpn_limits!(base_net(head_pu = 1.05)), RECIPE_LIMITS)
show_outcome(B)
```

The maximum phase-to-neutral voltage sits at the 1.10 pu ceiling and the
dispatch changes. Two things happen in the same solve:

- **The IBRs absorb reactive power for voltage support** (≈ −11 kvar each), and
  that Q sits inside both of their limits. `augment_case` filled the reactive box
  from the rated active power with the default power factor
  `ibr_default_pf = 0.90`:

  ```math
  q_{\min} = -p_{\max}\tan(\arccos 0.90) = -45 \times 0.484
           \approx -21.79\ \text{kvar}.
  ```

  This happens to equal ``\sqrt{s_{\max}^2 - p_{\text{avail}}^2} =
  \sqrt{50^2 - 45^2}`` only because the recipe's `s_to_p_ratio = 0.90` matches
  `ibr_default_pf`; with another ratio the box edge and the
  `P²+Q²≤s_max²` circle part ways. At ≈ 40 kW and ≈ −11 kvar neither the box
  nor the circle is active: the voltage ceiling is held by curtailment and
  reactive absorption together, and only reading the active set tells you which
  constraints bind.
- **The merit order holds on the way down.** The dearer generators go to zero
  before the cheaper PV is curtailed, from 45 kW to ≈ 40 kW per unit. The two units sit on different phases, and the
  neutral current their unbalanced export drives shifts the neutral-point
  voltage at the load buses — part of the phase-to-neutral rise a three-wire
  (Kron-reduced) model grounds away.

A power flow of the scenario A dispatch at this head voltage would report the
over-voltage and stop; the OPF changes the dispatch to respect the limit.

### C — same case, a thin cable → thermal binds instead

Keep the head, feeder, DER fleet, and the 1.10 pu ceiling, and change only
the service drops' linecode: a derated 16 mm² ampacity (`i_max = 90 A`)
instead of the stored 600 A, with its charging shunts zeroed:

```julia
C = run_scenario(set_vpn_limits!(base_net(head_pu = 1.05, derate = true)),
                 RECIPE_LIMITS)
show_outcome(C)
```

The thermal limit binds at 100 % of `i_max`, and the voltage stays below the
ceiling (≈ 1.090 pu; the classifier's 1 % tolerance still labels the outcome
"voltage + thermal"). The OPF curtails the PV to ≈ 32.6 kW per unit to hold
the conductor current at its rating: a different binding constraint, and a
different curtailment, than in the voltage case. The reactive dispatch flips
too: with no over-voltage to counter, each PV now injects ≈ +5 kvar instead
of absorbing ≈ 11 kvar.

### Summary

```julia
using Printf
@printf("%-16s%10s%12s%12s%9s   %s\n",
        "scenario", "max V(pu)", "thermal(%)", "export(kW)", "ΣP(kW)", "binding")
for (name, o) in (("A — no limits", A), ("B — voltage", B), ("C — thermal", C))
    @printf("%-16s%10.4f%12.0f%12.1f%9.1f   %s\n", name, o.max_vpn,
            100 * o.thermal, o.export_kw, sum(values(o.P)), o.binding)
end
```

B and C differ only in the service-drop linecode (its ampacity, plus zeroed
charging shunts), yet the active constraint moves from voltage to thermal,
and with it how far the PV is curtailed and how much the feeder exports.
Tightening a constraint cannot lower the optimal cost, and here it raises it
through lost export revenue.

## Appendix: the hosting-capacity curve and the constraint crossover

One parameter can flip the binding constraint, so sweep it: hold the
scenario-C setup fixed and vary only the cable ampacity:

```julia
@printf("%8s%12s%13s   %s\n", "i_max(A)", "max V(pu)", "export(kW)", "binding")
for imax in (60.0, 90.0, 120.0, 160.0, 220.0, 600.0)
    o = run_scenario(set_vpn_limits!(base_net(head_pu = 1.05, derate = true,
                                              imax = imax)), RECIPE_LIMITS)
    @printf("%8.0f%12.4f%13.1f   %s\n", imax, o.max_vpn, o.export_kw, o.binding)
end
```

While the cable is thin the thermal limit binds and every extra ampere of
rating buys more export (≈ 29 kW at 60 A, ≈ 43 kW at 90 A). At 120 A both
constraints are active at once; this is the crossover. From 160 A on the
voltage ceiling takes over: the voltage sits at 1.10 pu, export plateaus at
≈ 57 kW, and uprating the conductor no longer buys hosting capacity, because
the limit is now a voltage limit.

That crossover is the network-aware hosting-capacity question of
[[1]](@ref refs-ders), read from the OPF's active constraint set.

## [References](@id refs-ders)

1. E. O. Badmus, A. Pandey, *ANOCA: AC Network-aware Optimal Curtailment Approach
   for Dynamic Hosting Capacity*, IEEE Conference on Decision and Control (CDC),
   Milan, Italy, 2024.
2. M. Deakin, A. Pandey, F. Geth, *Mathematical Model and Data Model for
   Up-To-Four-Wire Distribution System OPF*, IEEE Task Force on Benchmarking
   Multiconductor OPF for Distribution Systems, draft V0.2, 2026.

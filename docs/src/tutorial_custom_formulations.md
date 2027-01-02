# [Custom formulations: CVR, envelopes, and hooks](@id custom-formulations)

*The reference OPF is a starting point: conservation voltage reduction without
writing a hook, a connection-point export cap as one constraint, a
phase-balancing objective, and a two-period energy budget through the staged
API.*

This tutorial is for readers who want to change the optimization problem
itself, not only its data. Research formulations rarely stop at least-cost
dispatch: conservation voltage reduction (CVR), dynamic operating envelopes,
unbalance mitigation, and multi-period coupling all change the problem. The
engine offers a ladder of extension points, documented in the
[OPF reference](opf.md): the `model_hook!` seam and the
[staged API](@ref staged-api). You climb that ladder one rung at a time, and
start with the rung people skip: checking whether the study you want can
already be written as data, without touching the formulation.

For replaceable device ownership, semantic object and parameter registries,
and DiffOpt-compatible research models, continue with
[Extending the OPF model](differentiable_extensions.md) after this page.

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`, `JuMP` and `Ipopt`. The feeder is
    bundled with the package, and every block on this page runs in a few
    seconds. Three earlier tutorials help:
    [units & economics](tutorial_units.md) (`opf_bases(ctx)`, the \$/h
    objective), [load models](tutorial_load_models.md) (why voltage dependence
    matters), and [tap optimization](tutorial_tap.md) (the free-tap
    mechanics).

## 1. The extension ladder

Each rung gives more control than the one above it and asks more of your code.

| Rung | Mechanism | Reach |
|---|---|---|
| 0 | data configuration only | anything the schema already says: costs, bounds, free taps, control profiles |
| 1 | `model_hook!` adds constraints | couplings the schema cannot express (aggregate caps, fairness, custom devices via `add_terminal_injection!`) |
| 2 | `model_hook!` replaces the objective (+ variables), `solution_hook!` reads back | different questions: minimax, unbalance, estimation |
| 3 | staged API (`build_opf_model` → `generation_cost` → `optimize_opf!` → `extract_result`) | several snapshots in one model: storage, ramps, energy budgets |

Climb no higher than the study requires. Each rung up makes the study harder
to review, and a hook that re-implements something the schema already says is
a second copy that can drift from the first.

The running network is a small European TN four-wire feeder: a 10 kV / 400 V
Dyn transformer, two cable sections, three single-phase households and a
three-phase shop, about 25 kW in total. Augmentation adds the voltage band,
with a floor of 0.9 pu phase to neutral. Grid import is priced at
0.25 \$/kWh.

```@example custom
using BMOPFTools, JuMP, Ipopt

path = joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                "eu_tn_four_wire.json")
base, _ = augment_case(parse_bmopf(path); recipe = AugmentationRecipe())
src_id  = "grid"
xfmr_id = "sub"
base["voltage_source"][src_id]["cost"] = [0.25, 0.25, 0.25]
OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)
solved(r) = string(r["termination_status"]) in ("LOCALLY_SOLVED", "OPTIMAL") # hide

v_floor = base["bus"]["lv2"]["vpn_min"][1]
println("LV voltage floor from augmentation (vpn_min): ",
        round(v_floor; digits = 1), " V")
```

## 2. Rung 0 — CVR needs no hook at all

Conservation voltage reduction means operating the feeder at the low end of
the voltage band so that voltage-dependent demand shrinks. It sounds like a
custom formulation, but its three ingredients are all data: a
voltage-dependent load model, a controllable voltage (free the transformer
tap with `tap_min < tap_max`), and the standard cost objective (import is
priced, so minimizing cost minimizes demand). Run the 2×2 experiment, load
model × tap freedom:

```@example custom
zip = Dict{String,Any}(
    "alpha_z" => [0.4], "alpha_i" => [0.3], "alpha_p" => [0.3],
    "beta_z"  => [0.4], "beta_i"  => [0.3], "beta_p"  => [0.3])

cvr = Dict{String,Any}()
println("case                      P_import      tap      LV Vmin")
for (label, model, free_tap) in (
        ("constant-P, fixed tap", "constant_power", false),
        ("constant-P, free tap",  "constant_power", true),
        ("ZIP, fixed tap",        "zip",            false),
        ("ZIP, free tap",         "zip",            true))
    net = deepcopy(base)
    for (_, d) in net["load"]
        d["model"] = model
        model == "zip" && merge!(d, zip)
    end
    if free_tap
        net["transformer"]["delta_wye"][xfmr_id]["tap_min"] = 0.90
        net["transformer"]["delta_wye"][xfmr_id]["tap_max"] = 1.10
    end
    r = solve_opf(net; optimizer = OPT)
    @assert solved(r)
    p_imp = sum(ph["ps"] for ph in values(r["voltage_source"][src_id]))
    tap   = get(get(r["transformer"], xfmr_id, Dict()), "tap", 1.0)
    vmin  = minimum(v["vm"] for (b, ts) in r["bus"] if b != "mv"   # skip the MV source bus
                            for (t, v) in ts if t != "n")
    cvr[label] = (; p_imp, tap, vmin)
    println(rpad(label, 24), lpad(round(p_imp; digits = 1), 10), " W",
            lpad(round(tap; digits = 4), 9), lpad(round(vmin; digits = 1), 9), " V")
end
saving = 1 - cvr["ZIP, free tap"].p_imp / cvr["ZIP, fixed tap"].p_imp
println("ZIP demand reduction from the free tap: ", round(100 * saving; digits = 1), " %")
@assert cvr["constant-P, free tap"].tap < 1.0     # raises the secondary voltage # hide
@assert cvr["ZIP, free tap"].tap > 1.0            # lowers it # hide
@assert cvr["ZIP, free tap"].vmin < 1.01 * v_floor # hide
@assert saving > 0.05 # hide
loss_cut = cvr["constant-P, fixed tap"].p_imp - cvr["constant-P, free tap"].p_imp # hide
@assert 10.0 < loss_cut < 100.0 # hide
nothing # hide
```

Read the tap column: the load model reverses the optimal decision. With
constant-power loads the optimizer lowers the tap ratio, which raises the
secondary voltage: less current for the same power means lower losses, and
the import falls by a few tens of watts. With ZIP loads it moves the tap the
other way and brings the lowest LV voltage to within 1 % of the 0.9 pu floor,
shedding the demand reduction printed above. That is CVR, from data alone.
It is also the warning from the [load-models tutorial](tutorial_load_models.md):
run a CVR study with constant-power loads and the method looks worthless by
construction.

## 3. Rung 1 — a constraint the schema cannot express

Now something data cannot say: two rooftop PV systems at different buses
share one connection agreement, so their combined export may not exceed a
cap. This is the flat ancestor of a dynamic operating envelope. Per-device
`p_max` cannot say "jointly"; a short hook can. The hook builds each
generator's total active power the same way the engine's own objective does,
as the bilinear ``\sum_k \Delta v_k \cdot c^g_k`` over phase terms, and
constrains the sum.

One unit rule matters here: the hook sees the model in per-unit (the
default), so divide a physical literal by the power base of the bus it
belongs to, `opf_coordinate_bases(ctx, bus).power`, which is `1.0` in SI mode
([units tutorial](tutorial_units.md)).

```@example custom
function with_ders(net; cost = 0.10)
    n = deepcopy(net)
    n["generator"] = Dict{String,Any}()
    for (gid, bus) in (("pv1", "lv1"), ("pv2", "lv2"))
        n["generator"][gid] = Dict{String,Any}(
            "bus" => bus, "terminal_map" => ["a", "b", "c", "n"],
            "configuration" => "WYE",
            "p_min" => zeros(3),          "p_max" => fill(4000.0, 3),
            "q_min" => fill(-2000.0, 3),  "q_max" => fill(2000.0, 3),
            "cost"  => fill(cost, 3))
    end
    n
end

# Per-phase active power of a three-phase device as JuMP expressions.
# `key(k, component)` returns the semantic key of conductor k's current.
function phase_powers(ctx, bus, tm, key)
    model = opf_model(ctx)
    vr(t) = opf_object(ctx, opf_bus_voltage_key(bus, t))
    vi(t) = opf_object(ctx, opf_bus_voltage_key(bus, t; component=:imag))
    has_n = "n" in opf_network(ctx)["bus"][bus]["terminal_names"]
    ref_r = has_n ? vr("n") : 0.0      # a three-wire bus is referenced to earth
    ref_i = has_n ? vi("n") : 0.0
    [@expression(model,
        (vr(tm[k]) - ref_r) * opf_object(ctx, key(k, :real)) +
        (vi(tm[k]) - ref_i) * opf_object(ctx, key(k, :imag))) for k in 1:3]
end

function gen_p(ctx, gid)
    g = opf_network(ctx)["generator"][gid]
    sum(phase_powers(ctx, g["bus"], g["terminal_map"],
        (k, c) -> opf_generator_current_key(gid, k; component = c)))
end

net = with_ders(base; cost = -0.05)            # export credited: both want full output
r0  = solve_opf(net; optimizer = OPT)
pg0 = sum(ph["pg"] for g in values(r0["generator"]) for ph in values(g))

cap_W = 9_000.0
r1 = solve_opf(net; optimizer = OPT, model_hook! = ctx -> begin
    sb = opf_coordinate_bases(ctx, "lv1").power   # W → per-unit
    @constraint(opf_model(ctx),
        gen_p(ctx, "pv1") + gen_p(ctx, "pv2") <= cap_W / sb)
end)
pg1 = sum(ph["pg"] for g in values(r1["generator"]) for ph in values(g))

println("joint DER output, uncapped : ", round(pg0; digits = 1), " W")
println("joint DER output, capped   : ", round(pg1; digits = 1), " W  (cap ", cap_W, ")")
@assert solved(r1) # hide
@assert pg0 > cap_W # hide
@assert isapprox(pg1, cap_W; rtol = 1e-4)
```

The cap binds, and the optimizer decides how the 9 kW splits between the two
systems and across their phases. This co-optimized allocation is what
per-device static limits cannot express, and repeating the same pattern over
feeder scenarios is how operating-envelope studies are built.

## 4. Rung 2 — replace the question: balance the feeder head

The standard objective answers "cheapest dispatch". A distribution engineer
often asks a different question: how balanced can the substation infeed be?
That is a minimax problem, with new variables and a new objective. The hook
adds epigraph variables that bracket the three per-phase source powers and
minimizes the spread; `solution_hook!` reads the achieved value back into the
result in SI:

```@example custom
function src_p(ctx)
    vs = opf_network(ctx)["voltage_source"][src_id]
    phase_powers(ctx, vs["bus"], vs["terminal_map"],
        (k, c) -> opf_voltage_source_current_key(src_id, k; component = c))
end

net = with_ders(base; cost = 0.10)
r0  = solve_opf(net; optimizer = OPT)
p0  = sort([ph["ps"] for ph in values(r0["voltage_source"][src_id])])
println("least-cost per-phase import : ", round.(p0; digits = 1),
        "   spread ", round(p0[end] - p0[1]; digits = 1), " W")

spread = Ref{Any}()
r2 = solve_opf(net; optimizer = OPT,
    model_hook! = ctx -> begin
        model = opf_model(ctx)
        es   = src_p(ctx)
        t_hi = @variable(model)
        t_lo = @variable(model)
        for e in es
            @constraint(model, e <= t_hi)
            @constraint(model, e >= t_lo)
        end
        spread[] = @expression(model, t_hi - t_lo)
        @objective(model, Min, spread[])
    end,
    solution_hook! = (ctx, result) -> begin
        sb = opf_coordinate_bases(ctx, "mv").power
        result["head_spread_W"] = abs(JuMP.value(spread[])) * sb
    end)
p2  = sort([ph["ps"] for ph in values(r2["voltage_source"][src_id])])
pg2 = sum(ph["pg"] for g in values(r2["generator"]) for ph in values(g))
println("balanced   per-phase import : ", round.(p2; digits = 1),
        "   spread ", round(r2["head_spread_W"]; digits = 3), " W")
println("DER output with the spread-only objective: ", round(pg2; digits = 1), " W")
@assert solved(r2) # hide
@assert 500.0 < p0[end] - p0[1] < 2000.0 # hide
@assert r2["head_spread_W"] < 1.0 # hide
nothing # hide
```

The least-cost dispatch leaves a spread of about a kilowatt between phases.
With the new objective the
DERs re-dispatch per phase until the spread is below one watt, so the MV
network upstream sees a symmetric load. But notice what was given up: the
objective now says nothing about cost. Every balanced operating point is
optimal, and the solver returned an arbitrary member of that set. A replaced
objective means you own the economics. The repair is composition:
[`generation_cost`](@ref) hands you the engine's own \$/h expression to blend
back in:

```@example custom
r3 = solve_opf(net; optimizer = OPT, model_hook! = ctx -> begin
    model = opf_model(ctx)
    es   = src_p(ctx)
    t_hi = @variable(model); t_lo = @variable(model)
    for e in es
        @constraint(model, e <= t_hi)
        @constraint(model, e >= t_lo)
    end
    sb = opf_coordinate_bases(ctx, "mv").power
    # The spread is per-unit power; ×sb/1000 puts it in kW, penalized at
    # 1 $/h per kW, commensurate with generation_cost's $/h.
    @objective(model, Min,
        generation_cost(ctx) + 1.0 * (t_hi - t_lo) * sb / 1000)
end)
p3  = sort([ph["ps"] for ph in values(r3["voltage_source"][src_id])])
pg3 = sum(ph["pg"] for g in values(r3["generator"]) for ph in values(g))
println("balanced + cheap: per-phase ", round.(p3; digits = 1),
        "   DER output ", round(pg3; digits = 1), " W")
@assert solved(r3) # hide
@assert p3[end] - p3[1] < 1.0 # hide
@assert pg3 > 0.999 * 24_000.0 # hide
@assert pg3 > pg2 # hide
nothing # hide
```

The import is still balanced, now at the cheap balanced point: PV at
0.10 \$/kWh undercuts the 0.25 \$/kWh import, so the DERs run at their full
24 kW capability, against the arbitrary dispatch the spread-only objective
returned. The weight is an engineering choice with units; write it down in
your study, because the objective value now mixes \$/h with a penalty term and
is no longer a pure cost rate.

## 5. Rung 3 — two snapshots, one model: an energy budget

`solve_opf` builds, solves and extracts a single snapshot, so it cannot couple
time steps. The [staged API](@ref staged-api) separates those steps. Here is
the smallest multi-period study: two hours (normal load, then light load),
and one PV plant allowed at most 5 kWh across both. This battery-like energy
budget forces the optimizer to allocate the energy where it is worth most:

```@example custom
netA = with_ders(base; cost = 0.10)                 # hour 1: full load
netB = deepcopy(netA)
for (_, d) in netB["load"]
    d["p_nom"] = 0.4 .* Float64.(d["p_nom"])        # hour 2: light load
end

model = JuMP.Model(with_objective_scaling(Ipopt.Optimizer)); JuMP.set_silent(model)
ctxs  = [build_opf_model(n; model = model, add_objective = false) for n in (netA, netB)]

Δt_h = 1.0
sb   = opf_coordinate_bases(ctxs[1], "lv1").power
Ppv1 = [gen_p(c, "pv1") for c in ctxs]
@constraint(model, sum(Ppv1[t] * Δt_h for t in 1:2) <= 5_000.0 / sb)   # 5 kWh budget
@objective(model, Min, sum(Δt_h * generation_cost(c) for c in ctxs))
optimize_opf!(ctxs...)              # finalizes each snapshot's KCL, then solves once

results = [extract_result(c) for c in ctxs]
p_pv1 = [sum(ph["pg"] for ph in values(r["generator"]["pv1"])) for r in results]
for (t, p) in enumerate(p_pv1)
    println("hour ", t, ": pv1 dispatches ", round(p; digits = 1), " W")
end
used = sum(p_pv1) * Δt_h
println("energy used: ", round(used; digits = 1), " Wh of the 5000 Wh budget")
@assert termination_status(model) == MOI.LOCALLY_SOLVED # hide
@assert isapprox(p_pv1[1], 5_000.0; rtol = 1e-3) # hide
@assert abs(p_pv1[2]) < 1.0 # hide
@assert used <= 5_000.0 * (1 + 1e-4)
```

The optimizer spends the whole budget in hour 1, where the load is higher,
and idles the plant in the light hour. The run shows that the budget binds and
where it is spent; why hour 1 wins is a question for the duals, not answered
here. Note the contract details that make this correct rather than merely
runnable: the shared model is created with
[`with_objective_scaling`](@ref), as the engine's own solves are
([objective scaling](@ref objective-scaling)); every snapshot is built into it
with `add_objective = false`; the objective duration-weights each snapshot's
[`generation_cost`](@ref), which is a rate in \$/h (see the
[units tutorial](tutorial_units.md)); [`optimize_opf!`](@ref) finalizes KCL
for every snapshot and solves the shared model once; and each `ctx` extracts
its own SI result afterwards. Real storage studies replace the one budget
constraint with a state-of-charge recursion; the
[staged API](@ref staged-api) shows that pattern.

## 6. Hook hygiene

A checklist for hook code:

- **Scale every physical literal.** The model is per-unit by default;
  `opf_coordinate_bases(ctx, bus)` is the authoritative local dictionary and
  returns `1.0` for `power` in SI mode. Under a uniform policy
  `opf_bases(ctx).s_base` gives the same value; with zone-local bases it is
  only a reference value, and `opf_bases(ctx)` is `nothing` in SI mode.
- **Prefer rung 0.** If the schema can say it (§2), say it in data. Data
  round-trips, is validated, and appears in `analyze` reports; hook code does
  none of those.
- **A replaced objective is a replaced question** (§4): bring the economics
  back explicitly with [`generation_cost`](@ref), and document your weights
  and their units.
- **Reuse the engine's own power expressions** (the ``\Delta v \cdot c``
  bilinears of §3) rather than adding new power variables. They are what the
  objective and results use, so your constraint means what the report says.
- **Read custom values back with `solution_hook!`**, scaling by the local
  power base (§4). If your hook injects current with `add_terminal_injection!`,
  also write its terminal power to `result["custom_injection"]` so the
  power-balance check of [`profile_solution`](@ref) accounts for it
  ([OPF reference](opf.md)). The verdict of such a result is `indeterminate`
  at best, because the currents of your device are not reported per terminal.
- **Verify like you would any solve.** A hooked model is still a nonconvex
  NLP, and the [trust-but-verify tutorial](tutorial_trust_but_verify.md)
  applies unchanged, more so because part of the formulation is now yours.

Before choosing a lift, smoothing term, or redundant bound for your own
constraints, read the [formulation helper guide](@ref opf-formulation-helpers)
for each helper's domain; those helpers are contributor interfaces, not
public API.

!!! tip "Where to go next"
    The [OPF reference](opf.md) documents the full `ctx` surface, the
    `solution_hook!` contract, and the state-of-charge staged pattern;
    [beyond OPF](@ref beyond-opf) sketches estimation-type problems on the
    same seam. The [load-models tutorial](tutorial_load_models.md) explains
    why the CVR result of §2 hinges on the load model, and the
    [tap tutorial](tutorial_tap.md) covers the free-tap mechanics it used.
    For IBR volt-var and volt-watt behavior (control, not optimization), see
    the [PV control study](tutorial_vvwo.md) before reaching for a hook.

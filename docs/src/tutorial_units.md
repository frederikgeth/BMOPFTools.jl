# [Units, bases, scaling, and economics](@id units-and-economics)

*One feeder, two voltage levels: derive every base by hand, check that SI and
per-unit solves agree, then price the dispatch.*

A power-system study rests on three unit systems that are often conflated:
the units the data is stored in, the units the solver computes in, and the
units the objective is priced in. Getting any of the three wrong does not
crash anything; it silently rescales your answer. This tutorial is for
readers who want to check those three layers on their own cases. It works a
single MV/LV feeder through all three: you derive the voltage, current,
impedance and power bases by hand and check them against the engine, confirm
that an SI solve and a per-unit solve of the same case return the same
solution, and then go from \$/kWh coefficients to a priced 24-hour day,
reconstructing the solver's objective value along the way.

The feeder is a small synthetic teaching fixture bundled with the package, so
every code block on this page is executed when the documentation is built.
Where the prose quotes a number, you can read it in the output next to it, and
hidden assertions fail the build if the output stops supporting the prose.
Solver-dependent quantities (iteration counts, convergence gaps) are described
qualitatively because they change with solver versions.

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`, `JuMP` and `Ipopt`, and the
    [terminals primer](terminals_primer.md). No external data is needed.

## 1. Two separate choices, often conflated

The BMOPF data model is SI: volts, amperes, ohms, siemens, watts and vars,
equipment properties as the manufacturer states them, with no system MVA base
anywhere in the file (see [Units](conventions.md#Units) and the
[terminals primer](terminals_primer.md)). The exceptions are the economics,
where `cost` fields are energy prices in \$/kWh, and a few construction-data
fields of the line-geometry library (temperatures in °C, tape lap in percent;
see [Units of the wire/geometry libraries](conventions.md#Units-of-the-wire/geometry-libraries)).

Whether the *solver* computes in SI or in per-unit is a second, independent
choice, made at solve time with the `per_unit` keyword of
[`solve_opf`](@ref) (default `true`). Per-unit here is a normalized working
copy: the network is scaled, solved, and the results converted back, so the
caller sees SI either way. Representation and numerical scaling are different
concerns; conflating them is how "per-unit data" ends up with undocumented
bases baked into published case files. The four solver coordinate modes, and
what each gains and risks, are compared in
[Choosing a scaling mode](@ref scaling-modes).

## 2. One feeder, two voltage levels

The bundled `eu_tn_four_wire` fixture has exactly the structure the per-unit
method was invented for: a 10 kV medium-voltage source behind a 400 kVA
delta-wye transformer feeding a four-wire 400 V feeder with a handful of
single-phase and three-phase customers.

```@example units
using BMOPFTools

path = joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                "eu_tn_four_wire.json")
net  = parse_bmopf(path)

src = first(values(net["voltage_source"]))
println("source bus          : ", src["bus"])
println("source v_magnitude  : ", round.(Float64.(src["v_magnitude"]); digits = 2), " V")

xfmr = first(values(net["transformer"]["delta_wye"]))
println("transformer         : ", xfmr["bus_from"], " -> ", xfmr["bus_to"])
println("v_nom_from / v_nom_to : ", xfmr["v_nom_from"], " V / ", xfmr["v_nom_to"], " V")
println("s_rating            : ", xfmr["s_rating"], " VA")
println("buses / lines / loads : ", length(net["bus"]), " / ",
        length(net["line"]), " / ", length(net["load"]))
@assert xfmr["v_nom_from"] == 10000 && xfmr["v_nom_to"] == 400 && xfmr["s_rating"] == 400e3 # hide
```

Read the numbers. The source magnitude is 5773.5 V phase-to-neutral
(10 kV/√3; a voltage source is defined terminal-to-ground, never as an implied
line-to-line figure), while this transformer's `v_nom_from`/`v_nom_to` are the
nameplate winding reference voltages, 10000 V and 400 V line-to-line. There
are two voltage levels and one ratio between them; everything below follows
from these three numbers plus one free choice.

## 3. Deriving the bases by hand

Per-unit needs one system power base ``S_B`` (a free choice; the solver
default is ``10^6`` VA) and a voltage base per bus. The engine derives the
voltage bases the classical way:

1. seed the source bus with the source's phase-to-neutral magnitude,
2. propagate through every *isolating* transformer by its `v_nom` ratio,
3. lines, closed switches, and galvanically continuous regulators
   (`single_phase_autotransformer`, `open_delta_regulator`) preserve the base:
   a cable does not change the voltage level, and a regulator's tap is a
   winding coefficient, not a coordinate change,
4. everything else follows per bus:

```math
Z_B = \frac{V_B^2}{S_B}, \qquad
I_B = \frac{S_B}{V_B}, \qquad
Y_B = \frac{S_B}{V_B^2}.
```

That is four lines of arithmetic for this feeder; do it by hand:

```@example units
s_base = 1e6                                       # VA — the solver default

v_base_mv = maximum(abs, Float64.(src["v_magnitude"]))          # 10 kV / √3
v_base_lv = v_base_mv * xfmr["v_nom_to"] / xfmr["v_nom_from"]   # through the ratio

println("            MV (", src["bus"], ")      LV feeder")
println("V_base  : ", lpad(round(v_base_mv; digits = 3), 10), " V ",
        lpad(round(v_base_lv; digits = 3), 10), " V")
println("Z_base  : ", lpad(round(v_base_mv^2 / s_base; digits = 3), 10), " Ω ",
        lpad(round(v_base_lv^2 / s_base; digits = 4), 10), " Ω")
println("I_base  : ", lpad(round(s_base / v_base_mv; digits = 2), 10), " A ",
        lpad(round(s_base / v_base_lv; digits = 1), 10), " A")
println("Y_base  : ", lpad(round(s_base / v_base_mv^2; digits = 5), 10), " S ",
        lpad(round(s_base / v_base_lv^2; digits = 2), 10), " S")
@assert isapprox(v_base_lv, 400 / sqrt(3); rtol = 1e-12) # hide
@assert isapprox(v_base_mv^2 / v_base_lv^2, 625; rtol = 1e-12) # hide
```

Two things deserve attention. First, the LV base lands on 230.94 V, the
phase-to-neutral value of a 400 V system, even though both `v_nom`s are
line-to-line. For a three-phase transformer the line-to-line ratio is the
phase-to-neutral ratio, so propagating a phase-to-neutral seed through it stays
phase-to-neutral. Second, the impedance bases differ by the ratio squared,
33.33 Ω against 0.0533 Ω, a factor of ``25^2 = 625``. That is the referral
factor that makes a nameplate percent impedance mean the same thing on either
side of the transformer.

Now check the arithmetic against the engine's own bookkeeping. The base
computation lives in the OPF extension (it is internal — shown here for
verification, not as API):

```@example units
using JuMP, Ipopt              # loading these activates the OPF extension
ext   = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
bases = ext._compute_bases(net, s_base)

@assert isapprox(bases.v_base[src["bus"]], v_base_mv; rtol = 1e-12)
@assert isapprox(bases.v_base[xfmr["bus_to"]], v_base_lv; rtol = 1e-12)
@assert isapprox(bases.z_base[xfmr["bus_to"]], v_base_lv^2 / s_base; rtol = 1e-12)
println("hand-derived bases match the engine on all ",
        length(bases.v_base), " buses: ",
        all(isapprox(bases.v_base[b],
                     b == src["bus"] ? v_base_mv : v_base_lv; rtol = 1e-12)
            for b in keys(bases.v_base)))
```

Every LV bus inherits the transformer's low-side base through the line
adjacency: on this feeder the base changes at the one isolating transformer
and nowhere else. This is the same NamedTuple a [`solve_opf`](@ref)
`model_hook!` receives from `opf_bases(ctx)` when it needs to express a
physical-unit constraint inside a per-unit model.

!!! note "Beyond the classic bases"
    The `per_unit`/`s_base` keywords are shorthand for the classic
    [`OpfScaling`](@ref) policy. SI, custom voltage bases and zone-local power
    bases are numerical-experiment tools rather than tutorial material; they
    are compared, with their risks, in
    [Choosing a scaling mode](@ref scaling-modes).

## [4. SI and per-unit solves agree](@id 4.-SI-≡-per-unit,-demonstrated)

Per-unit is a reversible change of variables, so it must not change the
solution. That is a testable claim: solve the same OPF both ways and compare.
First give the case operating bounds and an economic setting (a 15 kW
three-phase DER competing with the grid; §6 prices it):

```@example units
net_ready, _ = augment_case(net; recipe = AugmentationRecipe())

src_id = first(keys(net_ready["voltage_source"]))
net_ready["voltage_source"][src_id]["cost"] = [0.25, 0.25, 0.25]   # $ / kWh import

net_ready["generator"] = Dict{String,Any}("der1" => Dict{String,Any}(
    "bus" => "lv2", "terminal_map" => ["a", "b", "c", "n"],
    "configuration" => "WYE",
    "p_min" => zeros(3),          "p_max" => fill(5000.0, 3),   # W, per phase
    "q_min" => fill(-3000.0, 3),  "q_max" => fill(3000.0, 3),   # var, per phase
    "cost"  => [0.10, 0.10, 0.10]))                             # $ / kWh

optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

res_pu = solve_opf(net_ready; optimizer = optimizer)                    # per_unit = true is the default
res_si = solve_opf(net_ready; optimizer = optimizer, per_unit = false)

dv = maximum(abs(res_pu["bus"][b][t]["vm"] - res_si["bus"][b][t]["vm"])
             for b in keys(res_pu["bus"]) for t in keys(res_pu["bus"][b]))

println("status      : ", res_pu["termination_status"], " / ", res_si["termination_status"])
println("objective   : ", res_pu["objective"], "  (per-unit solve)")
println("              ", res_si["objective"], "  (SI solve)")
println("max |ΔV|    : ", round(dv; sigdigits = 3), " V  across all buses and terminals")
@assert res_pu["termination_status"] == res_si["termination_status"] == "LOCALLY_SOLVED" # hide
@assert dv < 1e-3 # hide
@assert isapprox(res_pu["objective"], res_si["objective"]; rtol = 1e-4) # hide
```

Both solves return SI results; `per_unit` never leaks into the output (see the
[result dictionary](results.md)). The voltages agree to well under a millivolt
and the objectives to several significant figures. The remaining gap is the
convergence tolerance of the interior-point method, not a modeling
difference. The two runs solve different nonlinear programs (every variable
and coefficient rescaled) and land on the same physical solution.

## 5. Why solvers care anyway

If the answer is the same, the reason to normalize is the path to it, which
is not scale-invariant: interior-point
initialization, barrier updates, and stopping tests all react to the numeric
magnitude of variables and constraints. Compare what the two solves reported:

```@example units
for (name, r) in (("per-unit", res_pu), ("SI", res_si))
    p = r["opt_profile"]
    println(rpad(name, 9), ": ", lpad(p["barrier_iterations"], 3), " barrier iterations",
            ", median active multiplier elasticity ",
            round(p["median_active_elasticity"]; sigdigits = 3))
end
@assert isapprox(res_pu["opt_profile"]["median_active_elasticity"], res_si["opt_profile"]["median_active_elasticity"]; rtol = 1e-2) # hide
```

The iteration counts differ. The multiplier elasticity (how strongly each
binding limit pushes on the objective, as the relative change of the objective
for a relative change of the limit) agrees, because it is dimensionless by
construction. A raw dual read from the JuMP model would not: the same
constraint's dual differs between the two solves by the constraint's base,
often by orders of magnitude, so duals are only interpretable together with
their scaling. But be careful what you conclude about convergence:

!!! warning "An observation, not a theorem"
    Whether per-unit scaling helps convergence is instance- and
    formulation-dependent, a documented open question for this engine
    ([Choosing a scaling mode](@ref scaling-modes), refs 18–20 in the
    [Bibliography](references.md#refs)). The iteration counts above are
    one data point on one small feeder, printed at build time so you can watch
    them change across solver versions. The two modes exist so the question can
    be benchmarked; per-unit became the default because DC-network cases are
    numerically fragile in SI, not because SI is wrong.

Per-unit also leaves some scale differences in place. Dividing every LV line
impedance by the same ``Z_B`` leaves their ratios untouched: a feeder whose
short service drops and long mains differ by a factor of several hundred in
SI differs by the same factor in per-unit. Per-unit compresses scale
differences across voltage levels and across quantity types (volts, ohms,
amperes); spread within one quantity at one level, flagged as
[`W.DOM.LINE_IMPEDANCE_SPREAD`](findings.md) — survives normalization and is a
property of the network itself.

The starting point is constructed in physical coordinates and then expressed
in the chosen model units, so changing the bases does not silently change the
physical initial state. That matters when you compare solver behavior across
scaling policies; see
[Inspect the start before tuning the solver](numerical_workflows.md#Inspect-the-start-before-tuning-the-solver).
The power base is also a free choice that changes the solver path; keep it
explicit when comparing solver settings
([power-base sensitivity](numerical_workflows.md#Power-base-sensitivity)).

## 6. Economics: pricing the dispatch

Now the third unit system. Every dispatchable element (generators, IBRs and
the voltage source) takes a `cost` field: a per-phase vector of energy prices
in \$/kWh. The OPF rejects a scalar, because per-phase pricing is the general
case and silent broadcasting invites silent errors. For a snapshot, the
objective is the total cost rate

```math
\min \; \sum_{e} \sum_{k} \frac{c_{e,k}}{1000}\, P_{e,k}
\qquad \left[\tfrac{\$}{\text{kWh}} \cdot \tfrac{\text{W}}{1000} = \tfrac{\$}{\text{h}}\right]
```

with ``P_{e,k}`` the active power injected into the network by element
``e``'s phase term ``k``, in watts ([objective specification](spec/objective.md)).
The sign convention is uniform, and the source is not a special case. Its
injection is grid import, so a positive source cost is the import tariff, and
a negative injection (reverse flow) is credited at the same price. Above, the
grid is priced at 0.25 \$/kWh against a 0.10 \$/kWh DER, so the DER runs at
its 15 kW capacity and the grid supplies the remainder of the 25 kW load plus
losses.

The check is to reconstruct the solver's objective from nothing but the
result dictionary and the input prices:

```@example units
p_src = [ph["ps"] for ph in values(res_pu["voltage_source"][src_id])]   # W, per phase
p_der = [ph["pg"] for ph in values(res_pu["generator"]["der1"])]

println("grid import per phase : ", round.(p_src; digits = 1), " W   Σ = ",
        round(sum(p_src); digits = 1), " W")
println("DER dispatch per phase: ", round.(p_der; digits = 1), " W   Σ = ",
        round(sum(p_der); digits = 1), " W")

obj_hand = sum(0.25 .* p_src ./ 1000) + sum(0.10 .* p_der ./ 1000)      # \$/h

println("objective, by hand    : ", obj_hand, "  \$/h")
println("objective, solver     : ", res_pu["objective"], "  \$/h")
@assert isapprox(obj_hand, res_pu["objective"]; rtol = 1e-10)
@assert isapprox(sum(p_der), 15e3; rtol = 1e-4) # hide
@assert length(unique(round.(p_src; digits = 0))) == 3 # hide
```

The two numbers agree to machine precision: the objective is the stated
formula and nothing more. Note the per-phase grid powers in the output. They
are not balanced, because the single-phase customers load the phases
unequally, and on a feeder with more generation one phase can back-feed while
the total imports. Each phase term is priced by its own coefficient, which is
why `cost` is a vector, and why a deliberately unbalanced tariff (useful in
unbalance-mitigation studies) can be expressed. The static checks on this
field are narrower than the field itself:
[`W.DOM.GEN_COST_HIGH`](findings.md) flags generator prices above
10 \$/kWh (a likely \$/MWh paste) and `W.DOM.GEN_COST_NEGATIVE` flags negative
ones; [`W.DOM.COST_PHASE_NONUNIFORM`](findings.md) flags per-phase vectors that
differ, on generators and voltage sources, when you probably meant them
equal. None of these checks IBR `cost` vectors, so review them by hand.

!!! note "Cheap DER and export credit"
    With export credited at the import price, a DER priced below the grid and
    sized above the load makes exporting optimal, and the objective goes
    negative. That is correct market behavior, not a bug. If it is not the
    study you meant to run, change the DER's capacity (`p_max`), its price, or
    add an export limit at the source.

## 7. From rate to energy: the timestep

The snapshot objective is a rate (\$/h). Money is the integral of that
rate, and you choose the integration step: BMOPFTools has no built-in timestep
duration. The [time-series mechanism](tutorial_timeseries.md) gives you the
snapshots; converting to currency is one multiplication per step,
``\text{cost} = \sum_t \; \text{rate}_t \cdot \Delta t_h`` with ``\Delta t_h``
in hours ([spec](spec/timeseries.md)). A profile is a named vector of
multiplicative scale factors that a component's parameter references. Give the
feeder an hourly residential load shape, and turn the DER into zero-marginal-cost
rooftop PV whose available power follows an irradiance shape (hourly steps, so
``\Delta t_h = 1``):

```@example units
ts = deepcopy(net_ready)

load_shape = [0.35, 0.30, 0.28, 0.28, 0.30, 0.40, 0.60, 0.70, 0.55, 0.45, 0.40, 0.38,
              0.38, 0.40, 0.42, 0.50, 0.65, 0.85, 1.00, 0.95, 0.85, 0.70, 0.55, 0.42]
pv_shape   = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.05, 0.20, 0.45, 0.70, 0.90, 1.00,
              1.00, 0.90, 0.70, 0.45, 0.20, 0.05, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]

ts["time_series"] = Dict{String,Any}(
    "load_shape" => Dict{String,Any}("values" => load_shape),
    "pv_shape"   => Dict{String,Any}("values" => pv_shape))
for (_, d) in ts["load"]
    d["time_series"] = Dict{String,Any}("p_nom" => "load_shape", "q_nom" => "load_shape")
end
ts["generator"]["der1"]["cost"] = [0.0, 0.0, 0.0]                       # PV: no fuel
ts["generator"]["der1"]["time_series"] = Dict{String,Any}("p_max" => "pv_shape")

rates = [solve_opf(ts; optimizer = optimizer, t_index = t)["objective"]
         for t in 1:24]                                           # $/h, one per hour
Δt_h  = 1.0                                                       # hourly profile steps

println("hourly cost rates (\$/h):")
println("  overnight : ", join(round.(rates[1:6]; digits = 2), "  "))
println("  daytime   : ", join(round.(rates[7:18]; digits = 2), "  "))
println("  evening   : ", join(round.(rates[19:24]; digits = 2), "  "))
println("daily energy cost = Σ rate·Δt = ", round(sum(rates .* Δt_h); digits = 2), " \$")
@assert minimum(rates[10:14]) < 0 && all(>(0), rates[1:6]) # hide
@assert argmax(rates) in 19:21 # hide
```

The rates tell the feeder's story in currency: modest import cost overnight,
negative rates through the middle of the day (the rooftop PV pushes the
feeder into export, credited at the import price), and the peak cost in the
evening. The daily figure is their sum only because the steps are one hour;
a 15-minute profile would need `Δt_h = 0.25`, and mixed step lengths need the
general dot product. Forgetting `Δt` is the classic \$ against \$/h unit
bug: it rescales every result by the step count.

!!! note "True multi-period studies"
    Summing independently solved snapshots prices a day, but it cannot
    couple the hours (storage, ramps). For a multi-period model, the staged
    API exposes the pieces: [`build_opf_model`](@ref) with
    `add_objective = false`, [`generation_cost`](@ref) for each period's rate
    expression (multiply each by its duration in hours before summing into
    one objective), then [`enforce_kcl!`](@ref) and [`extract_result`](@ref).

## 8. The checklist

Unit errors are silent, so check them off explicitly:

- **Data is SI**: volts, amperes, ohms, watts. The exceptions are `cost` in
  \$/kWh and a few wire-data fields in °C or percent
  ([conventions](conventions.md#Units)). Nothing in a BMOPF file is per-unit.
- **`per_unit` is a solver setting**, default `true`; results come back in SI
  either way. Reach for `per_unit = false` (equivalently
  `scaling_policy = OpfScaling(:si)`) only to benchmark or reproduce a raw-SI
  solve; an explicit `scaling_policy` overrides `per_unit` and `s_base`.
- **Per-unit tolerances are in base units.** Ipopt's default constraint
  violation tolerance (``10^{-4}``) is 100 W at a 1 MVA base. For a power flow or a fully pinned OPF,
  check the physical residual, not only the status
  ([risks of per-unit coordinates](@ref scaling-risks)).
- **Voltage bases change at isolating transformers and nowhere else**:
  seeded phase-to-neutral at the source, propagated by `v_nom` ratios; lines,
  closed switches, and regulators/autotransformers keep one base; ``Z_B, I_B,
  Y_B`` follow per bus. In a `model_hook!`, scale physical literals with
  `opf_bases(ctx)`.
- **`s_rating` on a transformer is also its impedance base**: the nameplate
  sets both the loading cap and the per-unit referral
  ([transformer models](transformer_models.md)).
- **The objective is a rate** (\$/h): per-phase \$/kWh coefficients times
  injected watts over 1000. Positive cost minimizes injection; export is
  credited at the same price. Multiply by the step duration in hours before
  calling anything "cost".
- **Duals carry units too.** A raw dual from an SI solve and one from a
  per-unit solve differ by the constraint's base factor (§5); compare
  dimensionless measures or duals converted to physical units.

!!! tip "Where to go next"
    [Units and scaling](opf.md#Units-and-scaling) states the engine's
    per-unit contract, and [Choosing a scaling mode](@ref scaling-modes)
    compares the modes and their risks; the
    [objective specification](spec/objective.md) has the full formulation and
    sign-convention test; the [time-series tutorial](tutorial_timeseries.md)
    builds the day this tutorial priced; and
    [Trust but verify](tutorial_trust_but_verify.md) extends §6's
    reconstruct-it-yourself discipline to every other quantity in the result.

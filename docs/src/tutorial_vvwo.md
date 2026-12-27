# PV volt-var / volt-watt droop inside the OPF

This tutorial is for readers who model rooftop PV inverters with AS/NZS 4777.2
[[6]](@ref refs-vvwo) volt-var and volt-watt droop and want the OPF, rather
than an outer power-flow loop, to find the inverter set-points. Afterward you
can attach droop curves to the `ibr` components of a case, solve them together
with the four-wire network, and add hard voltage, neutral, and thermal limits
on top of the droop.

!!! note "External dataset, not executed"
    The main study uses CC BY-NC-SA data kept in BMOPFDraftData. Set
    `ENV["BMOPF_RESTRICTED_DATA"] = "/path/to/BMOPFDraftData/test/data"`
    before running it. The dataset keeps its upstream license and is not
    bundled with BMOPFTools, so the docs build shows the study code without
    running it and this page quotes no results from it. The appendix runs on
    an inline feeder and is executed.

!!! note "Prerequisites"
    A Julia session with BMOPFTools plus **JuMP** and **Ipopt**
    (`using Pkg; Pkg.add(["JuMP", "Ipopt"])`), or `julia --project=test` from a
    clone of the repository. If the pipeline (parse → augment → solve) is new
    to you, start with the [end-to-end tutorial](tutorial_end_to_end.md). The
    study runs four Ipopt OPF solves on a 14-bus feeder, and the appendix three
    on a two-bus feeder. This feeder ships as native BMOPF JSON with numbered
    terminals `"1"`/`"2"`/`"3"`, whereas networks imported with `from_dss` use
    `"a"`/`"b"`/`"c"`; see the [terminals primer](terminals_primer.md).

The complete script is
[`examples/vvwo_tutorial.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/examples/vvwo_tutorial.jl).
Run it from the repository root:

```bash
julia --project=test examples/vvwo_tutorial.jl
```

## [PV inverters as distributed control](@id vvwo-distributed-control)

Each inverter's droop reads one local quantity, its own terminal voltage
magnitude $U_{n,k} = |\Delta v_k|$: volt-var sets reactive power
$q = -f^{VV}(U)$ and volt-watt caps active power $p \le f^{VW}(U)$. The
inverters are coupled only through the network, because one unit's export
raises the voltage its neighbors measure. A power-flow tool such as OpenDSS
closes this loop by iterating the controls until set-points and voltages agree.
BMOPFTools writes the droop as constraints of the OPF and solves them together
with the four-wire network equations, so there is no outer loop. The smooth
encoding of the piecewise-linear curves (softplus by default, one of four
encodings) is explained in [One curve, six encodings](tutorial_droop_encodings.md)
and derived in [Droop curve encodings](relu_softplus_encoding.md). The four-wire
formulation follows Mhanna, Geth, Quiertant & Mancarella [[5]](@ref refs-vvwo).

Farivar, Chen & Low [[1]](@ref refs-vvwo) and Zhou et al. [[2]](@ref refs-vvwo)
showed that on a balanced radial feeder under the LinDistFlow model
[[3]](@ref refs-vvwo), with a monotone droop, the local controllers reach a
unique equilibrium that minimizes one convex network-wide objective. That
result does not cover an unbalanced four-wire feeder with per-phase droop and
active-power curtailment, which is the case studied here; [[4]](@ref refs-vvwo)
surveys distributed optimization and control more broadly. In this study PV is
priced at zero and grid import is priced positively, so the OPF pushes each
unit toward its nameplate until the droop or a hard limit stops it.

## The setup

The study uses the `LV1_14bus` feeder (11 kV / 433 V, two single-phase
customers on phases 1 and 2), stored externally as
`BMOPFDraftData/test/data/LV/lv1_14bus.json`. To create the overvoltage that
volt-var and volt-watt control respond to, `base_net()` puts a PV cluster at
each customer connection and operates the feeder near its hosting capacity:

- the feeder head is tapped to 1.05 pu, as utilities do to cover downstream
  voltage drop, which is when midday PV export raises the far end;
- the two service drops are set to 30 m, longer than in the raw dataset, so
  the export develops a voltage rise; and
- each PV cluster is 45 kVA and free to run to nameplate (about eight 5.25 kVA
  rooftop inverters behind one pole-top transformer).

The loads, and therefore the PV units, sit on different phases, so the export
is unbalanced and the explicit neutral matters. The objective minimizes priced
grid import, so with PV priced at zero the OPF maximizes export until a
constraint stops it. `base_net()` builds the network fresh for each scenario:
it parses the JSON, retaps the head, lengthens the two service drops, and
places the two PV clusters:

```julia
using BMOPFTools
using JuMP, Ipopt

const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0,
                                      "max_iter" => 500)
const LV_LN_V = 230.0        # LV phase-to-neutral nominal (V)

# A single-phase PV nameplate on `phase` of `bus`: p_avail = s_max so the unit is
# free to run to nameplate (curtailed only by Volt-watt or a hard limit); cost 0
# so the OPF maximizes export (every exported W displaces priced grid import).
pv(bus, phase) = Dict{String,Any}(
    "bus" => bus, "terminal_map" => [phase, "n"], "topology" => "SINGLE_PHASE",
    "prime_mover" => "PV", "s_max" => [45_000.0], "p_avail" => 45_000.0,
    "p_max" => [45_000.0], "p_min" => [0.0], "cost" => [0.0])

function base_net()
    net = parse_bmopf(joinpath(ENV["BMOPF_RESTRICTED_DATA"], "LV", "lv1_14bus.json"))

    vs = first(values(net["voltage_source"]))
    haskey(vs, "cost") || (vs["cost"] = fill(1.0, length(vs["v_magnitude"]) - 1))
    f = LV_LN_V / (433.0 / sqrt(3))               # source sits on the 11 kV side
    vs["v_magnitude"] = [f * 1.05 * v for v in vs["v_magnitude"]]   # head → 1.05 pu

    net["line"]["l_3726"]["length"] = 30.0        # service drop to b3230 (phase 1)
    net["line"]["l_2126"]["length"] = 30.0        # service drop to b2656 (phase 2)

    net["ibr"] = Dict{String,Any}("pv_a" => pv("b3230", "1"),
                                  "pv_b" => pv("b2656", "2"))
    return net
end
```

The helpers below collect the LV buses (limits and the reported maximum must
not touch the 11 kV source bus), compute the phase-to-neutral magnitude in pu,
build an [`AugmentationRecipe`](@ref) that disables every automatic bound pass
(each scenario adds the limits it wants), and print a one-line report of a
solved OPF:

```julia
using Printf

lv_buses(net) = [b for b in keys(net["bus"])
                 if b != first(values(net["voltage_source"]))["bus"]]

function vpn_pu(res, b, t)              # phase-to-neutral magnitude (pu of 230 V)
    ph = res["bus"][b]
    (haskey(ph, t) && haskey(get(ph, "n", Dict()), "vr")) || return 0.0
    n = ph["n"]
    return abs((ph[t]["vr"] - n["vr"]) + im * (ph[t]["vi"] - n["vi"])) / LV_LN_V
end

# Disable every automatic augment_case bound pass; scenario C toggles thermal on.
manual_recipe(; thermal=false) = AugmentationRecipe(
    apply_v_bounds=false, apply_vpn_bounds=false, apply_vpp_bounds=false,
    apply_vneg_bounds=false, apply_thermal=thermal, apply_q_bounds=false,
    apply_slack_generator=false, apply_ibr=false)

function solve_and_report(aug)
    res = solve_opf(aug; optimizer=OPT, per_unit=true)
    res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL") ||
        error("OPF did not solve: ", res["termination_status"])
    vmax = maximum(vpn_pu(res, b, t) for b in lv_buses(aug) for t in ("1", "2", "3"))
    P   = sum(v["pg"] for ph in values(res["ibr"]) for v in values(ph)) / 1000
    Q   = sum(v["qg"] for ph in values(res["ibr"]) for v in values(ph)) / 1000
    exp = -sum(v["ps"] for v in values(first(values(res["voltage_source"])))) / 1000
    @printf("max V (φ-n) : %.4f pu   P_total = %.1f kW   Q_total = %+.1f kvar   export = %.1f kW\n",
            vmax, P, Q, exp)
    return (vmax=vmax, P=P, Q=Q, exp=exp)
end
```

## Three scenarios

Scenario A has no droop, B adds the droop to the constraints, and C adds hard
network limits on top of the droop.

### A — unity power factor, no limits (no droop)

PV runs at unity power factor and no network limits are imposed. Nothing reads
the voltage the export creates, so each unit runs to its nameplate:

```julia
netA = base_net()
for (_, inv) in netA["ibr"]
    inv["q_min"] = [0.0]; inv["q_max"] = [0.0]    # pin Q = 0: unity-PF baseline
end
augA, _ = augment_case(netA; recipe=manual_recipe())
A = solve_and_report(augA)
```

On this feeder the worst phase-to-neutral voltage exceeds the 1.10 pu limit. A
power-flow tool reports this overvoltage; it has no way to change the dispatch.

### B — AS/NZS 4777.2 droop in the constraints (the distributed equilibrium)

Now attach a blank volt-var / volt-watt control profile to each unit and let
[`augment_case`](@ref) fill the curves from the AS/NZS 4777.2 "Australia A"
preset in the configuration. The OPF solves the droop and the network in one
step:

```julia
function attach_droop!(net)
    net["control_profile"] = Dict("vvw" =>
        Dict("volt_var" => Dict{String,Any}(), "volt_watt" => Dict{String,Any}()))
    for (_, inv) in net["ibr"]; inv["control_profile"] = "vvw"; end
    return net
end

cfg = deepcopy(BMOPFTools.load_config())
cfg["augment"]["smart_ibr"]["enabled"] = true     # fill blank curves from the preset
cfg["augment"]["smart_ibr"]["region"]  = "Aus_A"  # AS/NZS 4777.2:2020 "Australia A"

netB = attach_droop!(base_net())
augB, _ = augment_case(netB; config=cfg, recipe=manual_recipe())

println("volt_var  : ", augB["control_profile"]["vvw"]["volt_var"])
println("volt_watt : ", augB["control_profile"]["vvw"]["volt_watt"])
B = solve_and_report(augB)
```

The preset's breakpoints are volts on a 230 V phase-to-neutral supply, so
`augment_case` installs them only where every unit under the profile reads a
nominal voltage within 9 % of that, phase to neutral. Otherwise it leaves the
curves blank, the OPF refuses the profile, and the manifest (discarded as `_`
above) says why in `edit_findings`. The units here fit. The voltage follows the
source magnitude, so a head held above nominal can push a 433 V secondary out of
the 9 %: state `v_declared` on the inverter buses then.
[Pass 5](@ref "Pass 5 — Smart-IBR Volt-var/Volt-watt defaults (optional)")
gives the rule.

Compared with A, the units absorb reactive power and export less active power,
and the worst voltage falls. To see which segment of the curves each unit sits
on, print its own monitored voltage and dispatch:

```julia
resB = solve_opf(augB; optimizer=OPT, per_unit=true)
for id in sort(collect(keys(augB["ibr"])))
    ibr = augB["ibr"][id]
    bus = ibr["bus"]; ph = ibr["terminal_map"][1]
    v = vpn_pu(resB, bus, ph) * LV_LN_V
    p = resB["ibr"][id][ph]["pg"] / 1000
    q = resB["ibr"][id][ph]["qg"] / 1000
    @printf("%s @ %s phase %s : V(φ-n) = %.1f V   P = %.1f kW   Q = %+.1f kvar\n",
            id, bus, ph, v, p, q)
end
```

Compare each printed voltage with the curve breakpoints printed above:
volt-var absorbs reactive power on the ramp from 240 V to 258 V, and volt-watt
caps active power on the ramp from 253 V to 260 V. The droop is a deadband law
with no voltage target, so nothing in B holds the voltage below a given
limit; on an unbalanced four-wire feeder it can still end above 1.10 pu.

### [C — hard limits enforced by the OPF](@id C-—-hard-limits-only-an-optimiser-can-enforce-(beyond-the-equivalence))

Keep the droop and add the limits that the local law does not enforce: a
1.10 pu phase-to-neutral ceiling, a cap on the neutral-to-ground voltage, and
current ratings on the LV lines from the recipe's thermal pass:

```julia
netC = attach_droop!(base_net())
for b in lv_buses(netC)
    netC["bus"][b]["vpn_max"] = fill(1.10 * LV_LN_V, 3)
    netC["bus"][b]["vpn_min"] = fill(0.90 * LV_LN_V, 3)
    netC["bus"][b]["vn_max"]  = 0.10 * LV_LN_V    # neutral rise — a four-wire-only limit
end
augC, _ = augment_case(netC; config=cfg, recipe=manual_recipe(thermal=true))
C = solve_and_report(augC)
```

If B ends above the ceiling, C curtails more PV until the worst voltage sits
at the ceiling, within the solver tolerance: the OPF enforces the limit as a
constraint instead of tuning set-points by trial and error. If the droop
alone already keeps the voltage below 1.10 pu, the limits are inactive and C
returns B's dispatch. Compare the two rows in the next table to see which case
your run is in; raising the head tap in `base_net()` pushes B above the ceiling
and makes the limit bind.

### Comparing the scenarios

```julia
@printf("%-22s %10s %13s %15s %12s\n",
        "scenario", "max V (pu)", "P_total (kW)", "Q_total (kvar)", "export (kW)")
for (label, o) in (("A — unity PF", A), ("B — droop", B), ("C — droop + limits", C))
    @printf("%-22s %10.4f %13.1f %15.1f %12.1f\n", label, o.vmax, o.P, o.Q, o.exp)
end
```

Each added constraint can only raise the minimized objective (priced grid
import) or leave it unchanged, provided Ipopt finds the global optimum of each
scenario; it returns local optima, so check the table rather than assume it.
On this net-exporting feeder a higher objective appears as less export.

!!! note "What VV/VW control costs in this model"
    There is no explicit price on reactive support or on curtailment here.
    The only term in the objective is priced grid import; PV active power is
    priced at zero, and reactive power is not priced at all. So the economic cost
    of the droop is entirely *implicit* — it shows up as foregone export
    revenue (Volt-watt curtailment lowers the exported active power, and the
    reactive absorption of Volt-var consumes VA headroom that would otherwise
    carry active export). It appears as the objective increase from A to B to C
    in the comparison table. The native `cost` field prices active power only
    (`cost[k]·P_k/1000`, a \$/h rate with `P_k` in W); there is no built-in reactive-power price or curtailment
    penalty. To model an *explicit* ancillary-service payment for reactive
    support — or a compensation for curtailed active power — extend the objective
    with a [`model_hook!`](opf.md) that adds the corresponding term (a cost on
    `|Q|`, or a penalty on `p_avail − P`); the objective then prices those
    services directly rather than only through lost export.

## Appendix: the monitored voltage — quantity and aggregation

The voltage a droop law reacts to has two independent choices, both set
through the curve's `voltage_reference` (one of the six
`voltage_reference_type` values; see [Monitored voltage](spec/ibr/control_profile.md#3.-Monitored-voltage)).

- **Quantity:** `PN_*` uses the phase-to-neutral magnitude
  $\lvert v_\varphi - v_n\rvert$ (the default), `PG_*` the phase-to-ground
  magnitude $\lvert v_\varphi\rvert$, and `PP_*` the phase-to-phase magnitude.
  On a four-wire feeder the neutral is displaced from ground, so the
  phase-to-ground and phase-to-neutral references make the units see different
  voltages and dispatch differently.
- **Aggregation:** a three-phase (`FOUR_LEG`) unit can respond to each phase's
  own magnitude (the `_PER_PHASE` suffix, the default) or to the mean of the
  three (the `_AVERAGED` suffix, like a single three-phase unit that regulates
  on its average terminal voltage).

To see both effects, use a deliberately unbalanced minimal feeder: a stiff
source, one four-wire line, 8 kW on phase 1 and 2 kW on phase 3, and a
3 × 10 kVA `FOUR_LEG` PV unit. The load-bus neutral is not grounded, so it
rises under unbalance and phase-to-neutral differs from phase-to-ground. This
block runs in the docs build, with the helpers from the setup above:

```@setup vvwo
using BMOPFTools, JuMP, Ipopt, Printf
const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0,
                                      "max_iter" => 500)
const LV_LN_V = 230.0
function vpn_pu(res, b, t)
    ph = res["bus"][b]
    (haskey(ph, t) && haskey(get(ph, "n", Dict()), "vr")) || return 0.0
    n = ph["n"]
    return abs((ph[t]["vr"] - n["vr"]) + im * (ph[t]["vi"] - n["vi"])) / LV_LN_V
end
manual_recipe(; thermal=false) = AugmentationRecipe(
    apply_v_bounds=false, apply_vpn_bounds=false, apply_vpp_bounds=false,
    apply_vneg_bounds=false, apply_thermal=thermal, apply_q_bounds=false,
    apply_slack_generator=false, apply_ibr=false)
cfg = deepcopy(BMOPFTools.load_config())
cfg["augment"]["smart_ibr"]["enabled"] = true
cfg["augment"]["smart_ibr"]["region"]  = "Aus_A"
```

```@example vvwo
function aside_net(vref)
    net = parse_bmopf("""
    {"bus":{
       "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
       "lb" :{"terminal_names":["1","2","3","n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
         "v_magnitude":[245.0,245.0,245.0],"v_angle":[0.0,-2.0944,2.0944],"cost":[1.0,1.0,1.0]}},
     "linecode":{"lc":{"R_series_1_1":0.4,"R_series_2_2":0.4,"R_series_3_3":0.4,"R_series_4_4":0.4,
         "X_series_1_1":0.1,"X_series_2_2":0.1,"X_series_3_3":0.1,"X_series_4_4":0.1}},
     "line":{"l1":{"bus_from":"src","bus_to":"lb","linecode":"lc","length":1.0,
         "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"]}},
     "load":{"la":{"bus":"lb","terminal_map":["1","n"],"configuration":"WYE","p_nom":[8000.0],"q_nom":[0.0]},
             "lc":{"bus":"lb","terminal_map":["3","n"],"configuration":"WYE","p_nom":[2000.0],"q_nom":[0.0]}},
     "control_profile":{"vvw":{"volt_var":{},"volt_watt":{}}},
     "ibr":{"pv":{"bus":"lb","terminal_map":["1","2","3","n"],"topology":"FOUR_LEG",
         "prime_mover":"PV","s_max":[10000.0,10000.0,10000.0],
         "p_avail":30000.0,"p_max":[10000.0,10000.0,10000.0],"p_min":[0.0,0.0,0.0],
         "control_profile":"vvw","cost":[0.0,0.0,0.0]}}}
    """; from_string=true)
    for law in ("volt_var", "volt_watt")
        net["control_profile"]["vvw"][law]["voltage_reference"] = vref
    end
    return net
end

qs = Dict{String,Vector{Float64}}()
vs = Dict{String,Vector{Float64}}()
for vref in ("PN_PER_PHASE", "PN_AVERAGED", "PG_PER_PHASE")
    aug, _ = augment_case(aside_net(vref); config=cfg, recipe=manual_recipe())
    res = solve_opf(aug; optimizer=OPT, per_unit=true)
    @assert res["termination_status"] == "LOCALLY_SOLVED" # hide
    qs[vref] = [res["ibr"]["pv"][ph]["qg"] / 1000 for ph in ("1", "2", "3")]
    vs[vref] = [vpn_pu(res, "lb", ph) for ph in ("1", "2", "3")]
    @printf("%-13s V(φ-n) = [%.3f %.3f %.3f] pu   Q = [%+.2f %+.2f %+.2f] kvar   ΣQ = %+.2f\n",
            vref, vs[vref]..., qs[vref]..., sum(qs[vref]))
end
const QTOL = 1e-3  # kvar; equal by construction under one averaged voltage, up to Ipopt tol  # hide
spread(x) = maximum(x) - minimum(x) # hide
@assert spread(qs["PN_AVERAGED"]) < QTOL                                    # hide
@assert argmin(qs["PN_PER_PHASE"]) == 2 && argmax(qs["PN_PER_PHASE"]) == 1  # hide
@assert spread(vs["PN_AVERAGED"]) > spread(vs["PN_PER_PHASE"])             # hide
@assert spread(qs["PG_PER_PHASE"]) < spread(qs["PN_PER_PHASE"])            # hide
@assert sum(qs["PG_PER_PHASE"]) < sum(qs["PN_PER_PHASE"])                  # hide
nothing # hide
```

Reading the three rows:

- `PN_PER_PHASE` against `PN_AVERAGED` shows aggregation. Per phase, each
  phase reacts to its own voltage, so the high-voltage phase 2 absorbs the
  most and the heavily loaded phase 1 the least. Averaged, every phase reacts
  to the common mean and gets the same reactive power, and the individual
  phase voltages spread further apart.
- `PN_PER_PHASE` against `PG_PER_PHASE` shows the quantity. The
  phase-to-neutral law concentrates its absorption on the high phase, while
  the phase-to-ground law, which does not see the neutral rise, spreads its
  absorption more evenly across the phases and here absorbs slightly more in
  total. Which law is appropriate is a question for the standard; that they
  differ at all is a four-wire effect.

The laws give different dispatches because the bus is unbalanced. The
balanced-network result of [[1]](@ref refs-vvwo) and [[2]](@ref refs-vvwo)
does not distinguish them: in a single-phase equivalent there is only one
voltage. The four-wire OPF resolves the per-phase detail.

## [References](@id refs-vvwo)

1. M. Farivar, L. Chen, S. H. Low, *Equilibrium and dynamics of local voltage
   control in distribution systems*, 52nd IEEE Conference on Decision and Control
   (CDC), Florence, Italy, 2013, pp. 4329–4334, doi:10.1109/CDC.2013.6760555.
2. X. Zhou, M. Farivar, Z. Liu, L. Chen, S. H. Low, *Reverse and Forward
   Engineering of Local Voltage Control in Distribution Networks*, IEEE
   Transactions on Automatic Control, vol. 66, no. 3, pp. 1116–1128, 2021,
   doi:10.1109/TAC.2020.2994184 (arXiv:1801.02015).
3. M. E. Baran, F. F. Wu, *Optimal Capacitor Placement on Radial Distribution
   Systems*, IEEE Transactions on Power Delivery, vol. 4, no. 1, pp. 725–734,
   1989, doi:10.1109/61.19265. (Introduces the DistFlow / LinDistFlow branch
   model — the balanced, radial approximation the equivalence rests on.)
4. D. K. Molzahn, F. Dörfler, H. Sandberg, S. H. Low, S. Chakrabarti, R. Baldick,
   J. Lavaei, *A Survey of Distributed Optimization and Control Algorithms for
   Electric Power Systems*, IEEE Transactions on Smart Grid, vol. 8, no. 6,
   pp. 2941–2962, 2017, doi:10.1109/TSG.2017.2720471.
5. S. Mhanna, F. Geth, L. Quiertant, P. Mancarella, *Volt-VAr-Watt Optimization in
   Four-Wire Low-Voltage Networks: Exact Nonlinear Models and Smooth
   Approximations*, IEEE Transactions on Power Systems, 2026.
6. AS/NZS 4777.2:2020, *Grid connection of energy systems via inverters, Part 2:
   Inverter requirements*, Standards Australia / Standards New Zealand, 2020.

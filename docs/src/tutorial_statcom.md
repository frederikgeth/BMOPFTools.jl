# [D-STATCOM unbalance study](@id statcom-unbalance)

This case study is for engineers and researchers who want to know what an
inverter-interfaced shunt compensator can do about voltage unbalance on a low-voltage
(LV) feeder. A STATCOM, called a D-STATCOM in distribution systems, is modeled in
BMOPFTools as an IBR. After this page you can add one with [`add_statcom!`](@ref),
choose between reactive-only control and active power circulation between phases,
dispatch it with [`solve_opf`](@ref), and add a per-conductor current limit.

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`, `JuMP` and `Ipopt` installed, and the
    JSON input format from the [bundled first-case walkthrough](first_case.md).
    Building this page runs eight Ipopt solves (one power flow, seven OPFs) on a
    two-bus feeder, a few seconds on a laptop.

LV feeders are unbalanced because single-phase loads and rooftop PV are spread
unevenly across the phases ([1](@ref refs-statcom)). Reactive power is a weak lever
there: LV cables are resistive, so voltage magnitude responds mainly to active power
([1](@ref refs-statcom), [2](@ref refs-statcom)). A four-wire converter has a second
lever, because its three phase legs share one DC link. With no energy source behind
the link it can still move active power from the lightly loaded phases to the heavily
loaded one while its net active power stays zero, the DC-link balance
``\sum_k P_k = 0`` of [3](@ref refs-statcom) and [4](@ref refs-statcom). In
[`add_statcom!`](@ref) the two behaviors are one keyword: reactive-only (the
default, per-phase active power clamped to zero) or `dc_link_coupled = true`
(per-phase active power free within the apparent-power circle, coupled by
``\sum_k P_k = 0``). The formulation is in the
[IBR reference](@ref ibr-statcom).

## 1. An unbalanced four-wire LV feeder

A 230 V three-phase source feeds a short, resistive (``R/X = 5``) four-wire cable to
a single load bus whose phase 1 carries six times the load of phases 2 and 3, a
deliberately stark single-phase concentration.

```@example statcom
using BMOPFTools, JuMP, Ipopt
const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

feeder() = parse_bmopf("""
{"bus":{
    "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
    "b1": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
     "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
 "linecode":{"lc":{"R_series_1_1":0.4,"X_series_1_1":0.08,
                   "R_series_2_2":0.4,"X_series_2_2":0.08,
                   "R_series_3_3":0.4,"X_series_3_3":0.08,
                   "R_series_4_4":0.4,"X_series_4_4":0.08}},
 "line":{"l1":{"bus_from":"src","bus_to":"b1",
     "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],
     "linecode":"lc","length":1.0}},
 "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE",
     "p_nom":[18000.0,3000.0,3000.0],"q_nom":[2000.0,500.0,500.0]}}}
"""; from_string=true)
nothing # hide
```

The headline metric is the **voltage unbalance factor** (VUF), the ratio of the
negative- to positive-sequence voltage magnitude. The helper below prints it with
the per-phase voltage magnitudes and the feeder's active losses, and returns them
so the page can check its conclusions.

```@example statcom
solved(r) = r["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL","ALMOST_LOCALLY_SOLVED")

function report(label, r, bus="b1")
    if !solved(r)
        println(rpad(label, 34), r["termination_status"]); return nothing
    end
    b = r["bus"][bus]
    V = [b[t]["vr"] + im*b[t]["vi"] for t in ("1","2","3")]
    a  = exp(im*2pi/3)
    V1 = (V[1] + a*V[2] + a^2*V[3]) / 3
    V2 = (V[1] + a^2*V[2] + a*V[3]) / 3
    println(rpad(label, 34),
            "VUF = ", rpad(round(abs(V2)/abs(V1)*100, digits=2), 5), " %   ",
            "phase V = ", round.(abs.(V), digits=1), " V   ",
            "loss = ", round(r["losses"]["p_loss"], digits=0), " W")
    return (vuf = abs(V2)/abs(V1), vm = abs.(V), loss = r["losses"]["p_loss"])
end
const VTOL = 0.05  # V; Ipopt constraint-violation tolerance on a ~230 V bus, with margin  # hide
const PTOL = 1.0   # W; Ipopt equality tolerance on a ~10 kW converter leg, with margin  # hide
nothing # hide
```

With no compensation, phase 1 sags well below the lightly loaded phases.

```@example statcom
r0 = solve_opf(feeder(); optimizer = OPT)
m0 = report("no STATCOM", r0)
@assert m0 !== nothing && m0.vm[1] < m0.vm[2]  # hide
nothing # hide
```

## 2. The simulation reflex: a fixed reactive setpoint

With a power-flow simulation, you pick a reactive setpoint, here a symmetric
+5 kVAr per phase, and evaluate it with [`solve_pf`](@ref). Fix the device
(`p = 0`, `q` pinned) and let the power flow report the operating point.

```@example statcom
sim = feeder()
add_statcom!(sim, "b1"; s_max = 15_000.0)              # reactive-only nameplate
si = sim["ibr"]["statcom_b1"]
si["p_min"] = [0.0,0.0,0.0];      si["p_max"] = [0.0,0.0,0.0]
si["q_min"] = [5000.0,5000.0,5000.0]; si["q_max"] = [5000.0,5000.0,5000.0]

m2 = report("fixed +5 kVAr/phase (solve_pf)", solve_pf(sim; optimizer = OPT))
@assert m2 !== nothing && m2.loss > m0.loss  # hide
@assert abs(m2.vuf - m0.vuf) < 0.1 * m0.vuf  # hide
println("loss change      : ", round(m0.loss, digits=0), " W → ", round(m2.loss, digits=0), " W")
println("VUF change       : ", round(100m0.vuf, digits=2), " % → ", round(100m2.vuf, digits=2), " %")
```

The VUF changes by less than a tenth of its value. The reactive injection lifts all
three phase voltages together and cannot preferentially raise the sagging phase on
a resistive feeder ([1](@ref refs-statcom)). The extra reactive current also raises
the feeder losses, as printed above. A power flow evaluates one setpoint; finding
the best per-phase split needs a search over setpoints, which is the OPF.

## [3. Reactive-only, optimally dispatched](@id 3.-Reactive-only,-optimally-dispatched-—-still-not-enough)

Give the device its full reactive freedom and let [`solve_opf`](@ref) choose the
per-phase vars optimally, but keep it reactive-only. To make the limit concrete,
impose a lower voltage bound on the load bus and ask whether reactive support can
hold it. The AS IEC 60038:2022 supply floor is ``0.90 \times 230 = 207\,V``
([5](@ref refs-statcom)); the bound here is 209 V, the floor plus a small operating
margin. Besides filling the
STATCOM's dispatch box, [`augment_case`](@ref) prices the grid connection, so the
OPF minimizes imported power; with the load fixed and the converter drawing no net
power, that is the same as minimizing feeder losses. `s_max` is the rating per
phase.

```@example statcom
bounded() = (n = feeder();
    n["bus"]["b1"]["v_min"] = [209.0, 209.0, 209.0];
    n["bus"]["b1"]["v_max"] = [253.0, 253.0, 253.0]; n)

for s in (15_000.0, 30_000.0, 60_000.0)
    n = bounded(); add_statcom!(n, "b1"; s_max = s); n, _ = augment_case(n)
    r = solve_opf(n; optimizer = OPT)
    @assert !solved(r)  # hide
    report("reactive-only, s_max = $(Int(s/1000)) kVA", r)
end
p_load = sum(feeder()["load"]["ld"]["p_nom"])
println("feeder active load : ", p_load / 1000, " kW")
```

Ipopt reports local infeasibility at every rating: the reactive-only STATCOM does
not hold the heavy phase above 209 V even at 60 kVA per phase. That is twice the
per-phase rating that balances the feeder in §4, and 180 kVA in total against the
active load printed above. More vars cannot substitute for the active power the
phase is short of.

## 4. Active power circulation balances the feeder

Now set the one keyword `dc_link_coupled = true`, so the converter may circulate
active power between phases under ``\sum_k P_k = 0``. [`augment_case`](@ref) opens the
per-phase active range to ``\pm s_{\max}`` and pins the net to zero; the per-phase
apparent-power circle still bounds each leg.

```@example statcom
n = bounded()
add_statcom!(n, "b1"; s_max = 30_000.0, dc_link_coupled = true)
n, _ = augment_case(n)
inv = n["ibr"]["statcom_b1"]
println("per-phase P range : ", inv["p_min"], " … ", inv["p_max"], " W")
println("net DC-link bound : [", inv["p_dc_min"], ", ", inv["p_dc_max"], "] W")

ract = solve_opf(n; optimizer = OPT)
m4 = report("active circulation, 30 kVA", ract)
@assert m4 !== nothing && minimum(m4.vm) >= 209 - VTOL && m4.vuf < 0.01 * m0.vuf  # hide
nothing # hide
```

The same 30 kVA-per-phase rating that was locally infeasible with reactive-only
control now holds every phase inside the window. The per-phase dispatch shows the
mechanism: the converter sources active power on the heavy phase and sinks it on
the light phases, summing to zero, so it draws no net energy.

```@example statcom
ph = ract["ibr"]["statcom_b1"]
for t in ("1","2","3")
    println("phase $t :  P = ", rpad(round(ph[t]["pg"], digits=0), 8), " W   ",
                          "Q = ", round(ph[t]["qg"], digits=0), " var")
end
println("Σ P over phases : ", round(sum(ph[t]["pg"] for t in ("1","2","3")), digits=2), " W")
@assert abs(sum(ph[t]["pg"] for t in ("1","2","3"))) < PTOL  # hide
@assert ph["1"]["pg"] > 0 && ph["2"]["pg"] < 0 && ph["3"]["pg"] < 0  # hide
```

On the feeder without voltage limits, the optimizer drives the VUF below 1 % of
its uncompensated value and, by flattening the phase currents, cuts the feeder
losses, since balanced currents minimize the resistive ``\sum R|I|^2``:

```@example statcom
n = feeder(); add_statcom!(n, "b1"; s_max = 30_000.0, dc_link_coupled = true)
n, _ = augment_case(n)
report("no STATCOM (repeat)", r0)
mu = report("active circulation", solve_opf(n; optimizer = OPT))
@assert mu !== nothing && mu.vuf < 0.01 * m0.vuf && mu.loss < m0.loss  # hide
nothing # hide
```

## 5. A physically faithful current limit

The apparent-power circle ``P_k^2 + Q_k^2 \le s_{\max}^2`` is the constant-MVA
idealization. A real converter is limited by its current, and ``|S_k| =
|\Delta V_k|\,|I_k|``, so its capability shrinks as the terminal voltage sags. Supply
an optional per-conductor `i_max` and the model captures that rolloff
([3](@ref refs-statcom)); the balancing authority is then bounded by amps, not VA.
`i_max` is per conductor: one entry per phase plus a final entry for the neutral,
which on a four-wire converter doing unbalance compensation can carry more current
than any phase. On the feeder without voltage limits from §4, add a 40 A per-phase
current cap, with a generously rated neutral so that the phase limit is what binds.
A residual unbalance remains, and the per-conductor current magnitudes show the
heavy-phase leg at its 40 A cap:

```@example statcom
n = feeder(); add_statcom!(n, "b1"; s_max = 30_000.0, dc_link_coupled = true)
n["ibr"]["statcom_b1"]["i_max"] = [40.0, 40.0, 40.0, 120.0]   # A per conductor: a,b,c,n
n, _ = augment_case(n)
r5 = solve_opf(n; optimizer = OPT)
m5 = report("active circulation + i_max = 40 A", r5)
st = r5["ibr"]["statcom_b1"]
I  = [st[t]["cri"] + im*st[t]["cii"] for t in ("1", "2", "3")]
for (t, i) in zip(("1", "2", "3"), I)
    println("phase $t   : |I| = ", round(abs(i), digits=1), " A")
end
println("neutral   : |I| = ", round(abs(-sum(I)), digits=1), " A")
const ITOL = 0.01  # A; Ipopt constraint-violation tolerance on a 40 A limit, with margin  # hide
@assert m5 !== nothing && abs(abs(I[1]) - 40.0) < ITOL  # hide
@assert m5.vuf > mu.vuf  # hide
```

## [Summary of the four controls](@id statcom-why-optimization)

The table collects the results of §§1–4 for one converter on one feeder.

| Control of the same converter | Voltage unbalance | Heavy phase held at 209 V? |
|---|---|---|
| None | see §1 | no bound imposed |
| Fixed reactive setpoint (power flow) | VUF changed by less than 10 % (§2) | not checked |
| Reactive-only, optimally dispatched | locally infeasible up to 60 kVA (§3) | no |
| Active power circulation (OPF) | VUF below 1 % of the uncompensated value (§4) | yes |

Which degree of freedom you give the converter, and how you dispatch it, decides
the outcome. A power flow can score a fixed per-phase ``(P, Q)`` setpoint, but the
setpoint that balances the feeder lies on the DC-link balance ``\sum_k P_k = 0``
intersected with three per-phase apparent-power circles, and the OPF finds it.

!!! tip "Where to go next"
    The [IBR reference](spec/ibr.md#Realisation) gives the full IBR/STATCOM formulation, including the
    DC-link coupling and the `i_max` rolloff; [STATCOMs and active power circulation](@ref "STATCOMs and active power circulation")
    documents how [`add_statcom!`](@ref) and `augment_case` fill the dispatch box. The
    [SWER case study](tutorial_swer.md) shows the other side: on a single-phase SWER
    line, where there is no phase imbalance to correct, an optimally dispatched
    reactive compensator does hold the voltage window.

## [References](@id refs-statcom)

1. D. Pullaguram, S. Mishra, N. Senroy, *Coordinated single-phase control scheme for
   voltage unbalance reduction in low voltage network*, Philosophical Transactions of
   the Royal Society A **375**(2100):20160308, 2017.
2. O. Rahman, D. Robinson, S. Elphick, *Mitigation of Solar PV Impact in Four-Wire LV
   Radial Distribution Feeders Through Reactive Power Management Using STATCOMs*,
   Electronics **14**(15):3063, 2025.
3. R. Heidari, F. Geth, *Improved Algebraic Inverter Modelling for Four-Wire Power
   Flow Optimization*, arXiv:2403.07285, 2024.
4. M. Deakin, R. Heidari, X. Deng, *Power Converter DC Link Ripple and Network
   Unbalance as Active Constraints in Distribution System Optimal Power Flow*,
   arXiv:2512.18293, 2025.
5. Standards Australia, *AS IEC 60038:2022 Standard voltages*, 2022.

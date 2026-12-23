# [SWER case study: why optimization matters](@id SWER-case-study:-why-optimisation-matters)

This case study follows one rural feeder — a **Single-Wire Earth-Return (SWER)**
line — to show *where optimization earns its keep* in distribution planning. Every
code block runs when the docs are built, so the voltages below are real.

!!! note "Prerequisites"
    A Julia session with BMOPFTools plus **JuMP** and **Ipopt**
    (`using Pkg; Pkg.add(["JuMP", "Ipopt"])`), or `julia --project=docs` from a
    clone of the repository. Building this page runs six Ipopt solves (four
    power flows, two OPFs) — a few seconds on a laptop.

## What SWER is, and why it is hard

A SWER line carries single-phase power on **one conductor**, using the **earth
itself as the return path**. There is no second wire. A dedicated *isolating
transformer* taps the three-phase medium-voltage network and feeds the SWER line;
distribution transformers along the line step down to 230/240 V for customers, each
earthed so the load current returns through the ground. By halving the conductor
count and the pole hardware, SWER electrifies vast, sparsely populated areas at a
fraction of the cost of a two- or three-wire line. It is the backbone of rural
electrification in Australia, New Zealand, Brazil and southern Africa. In
Queensland, Ergon Energy runs SWER at 12.7 kV (off 22 kV feeders) and 19.1 kV
(off 33 kV).

The economy comes at a price: **voltage regulation**. A SWER line is long, lightly
built and high-impedance, so it sits on a knife-edge between two opposite failure
modes:

- **Peak demand → undervoltage.** Rural load has grown far beyond the original
  design — air-conditioning, variable-speed-drive motors — and
  the voltage drop along a high-impedance single conductor with an earth return is
  severe (N. Hosseinzadeh, J. E. Mayer, P. J. Wolfs, [*Rural Single Wire Earth
  Return distribution networks – Associated problems and cost-effective
  solutions*](https://doi.org/10.1016/j.ijepes.2010.08.009), IJEPES 33(2), 2011).
- **Light load + rooftop PV → overvoltage.** Modern rural customers export solar.
  Reverse power flow on the same high-impedance line pushes the far end *above*
  its limit. On real, very long SWER lines the light-load line-charging
  (Ferranti) rise adds to this, and shunt reactors are used to compensate it (the
  North Jericho case study: P. J. Wolfs, [*Capacity improvements for rural single
  wire earth return systems*](https://doi.org/10.1109/ipec.2005.206925), IPEC
  2005). The fixture used below models no shunt capacitance, so the overvoltage
  demonstrated here is purely PV reverse flow.

Because **voltage regulation is the capacity-limiting factor**, the cheapest way to
carry more load or host more PV is not a bigger conductor — it is *better voltage
control*. The North Jericho study reports that replacing **fixed** shunt reactors
with **controllable** ones raised feeder capacity substantially. That is the thread this case
study pulls on: a single fixed setting cannot serve both failure modes, but an
optimizer dispatching a controllable device per operating point can.

!!! note "Modeling SWER faithfully"
    BMOPF models the earth return as a solidly-grounded bus neutral, so a SWER line
    is a single phase conductor whose linecode impedance carries the loop. The
    split-phase (center-tapped) distribution transformer is modeled as a full
    coupled-coil 3-winding unit — the primitive admittance is reconstructed from the
    OpenDSS short-circuit set carried by PowerIO's BMOPF export, so
    its two legs track OpenDSS even under heavy, unbalanced loading. See the
    [end-to-end tutorial](tutorial_end_to_end.md) for the general pipeline and
    [Verification methods & evidence](validation.md) for the OpenDSS cross-checks.

## 1. Load and diagnose

The case ships with the package: a Queensland-style isolated-SWER feeder — a 22 kV
three-phase source, a phase-to-phase isolating transformer to a 12.7 kV single-wire
backbone, a single-ended distribution transformer (`dx1` → `lv_1`) and a split-phase
center-tapped one (`dx2` → `lv_2`).

```@example swer
using BMOPFTools

dss = joinpath(pkgdir(BMOPFTools), "test", "data", "SWER", "Master.dss")
net = from_dss(dss)

report = analyze(net)
println("SWER zones         : ", report.results[:connectivity]["n_swer_zones"])
println("split-phase zones  : ", report.results[:connectivity]["n_split_phase_zones"])
println("lv_1 nominal (V)   : ",
        round(report.results[:voltage_levels]["bus_voltage_map"]["lv_1"], digits=1))
```

[`analyze`](@ref) recognizes the topology directly: the transformer-isolated
backbone, whose spans carry one conductor and no neutral, is flagged
`I.PROV.SWER_ZONE`, and the center-tap-fed section as split-phase. The Finding
reads the modeled conductors: here the deck really is an earth-return line, but
a two-wire line whose metallic neutral was left out of the data would be
flagged the same way, so it is a prompt to confirm the return path. The other
customer bus, `lv_1`, is an ordinary two-wire 240 V service behind its own
transformer: no branch there uses the earth as a return, so it is a
`single_phase` zone, not SWER.

```@example swer
for f in report.findings
    f.code in ("I.PROV.SWER_ZONE", "I.PROV.SPLIT_PHASE_ZONE") &&
        println(f.code, " — ", f.message)
end
```

## 2. Stress it into a realistic feeder

The committed fixture is a deliberately small canonical case (it is also a unit-test
network). Real SWER lines run *tens of kilometers* on a high-resistance conductor and
carry an aggregated peak up to the isolating-transformer rating. We stretch the
backbone to ~96 km and use a realistic 2.5 Ω/km conductor, and size the two
distribution transformers to their customers (the canonical stubs ship at a token
rating) — plain edits to the network dictionary, which doubles as a tour of the
data model.

```@example swer
# The SWER backbone is lines l1 and l2 (they share the linecode `swer`).
backbone = [net["line"][id] for id in ("l1", "l2")]
for line in backbone
    line["length"] *= 8.0                              # 12 km → 96 km
    net["linecode"][line["linecode"]]["R_series_1_1"] = 2.5 / 1000  # Ω/m
end

# Right-size the transformers (the OPF enforces each nameplate `s_rating` as a
# per-winding apparent-power cap, so an undersized unit is flagged as overloaded
# rather than silently run past its rating). The distribution transformers are
# sized to the ~40 kW leg they each serve; the isolating transformer must carry
# the whole 80 kW peak PLUS the reactive support the compensator (below) pushes
# through it, so it is the larger 150 kVA unit.
for (_, sub) in net["transformer"], (id, x) in sub
    id == "dx1" && (x["s_rating"] = 63_000.0)      # single-ended distribution xfmr
    id == "dx2" && (x["s_rating"] = 50_000.0)      # split-phase distribution xfmr
    id == "iso" && (x["s_rating"] = 150_000.0)     # isolating xfmr (peak + reactive)
end

println("backbone length (km): ", sum(l["length"] for l in backbone)/1000)
```

The LV taps must stay inside the Australian **AS IEC 60038:2022**
supply-voltage range (230 V nominal, −10 %/+10 % → **207–253 V**) — the same
window that inverter standards such as AS/NZS 4777.2 key their responses off; we
hold the 12.7 kV backbone to ±10 %.

```@example swer
function set_limits!(n)
    for b in ("lv_1", "lv_2")
        nph = count(t -> t != "n", n["bus"][b]["terminal_names"])
        n["bus"][b]["vpn_min"] = fill(207.0, nph)
        n["bus"][b]["vpn_max"] = fill(253.0, nph)
    end
    for b in ("swer_0", "swer_1", "swer_2")
        n["bus"][b]["v_min"] = [11430.0]; n["bus"][b]["v_max"] = [13970.0]
    end
    n
end
nothing # hide
```

Next, the measurement helper and the operating points. `vpn` reads the
phase-to-neutral magnitude out of a solved result — the quantity the limits bind.
An operating point is just a scaled copy of the loads: the fixture ships **5 kW**
of canonical load, so `scale(16.0)` lifts it to an **80 kW aggregated peak** — the
whole of it crossing the 150 kVA isolating transformer (real SWER peaks are
transformer-limited), while the two distribution transformers (63 and 50 kVA above)
each carry their ~40 kW leg. `scale(2.0)` is a **10 kW light-load trough**. The OPF
enforces every transformer's nameplate as a hard per-winding apparent-power cap, so
the dispatch we compute below respects the thermal limits as well as the voltage
window — no operating point runs a transformer past its rating. That coupling is
the point of the isolating transformer's headroom: it has to carry the peak *and*
the reactive support the compensator injects to hold the far-end voltage.

```@example swer
using JuMP, Ipopt, Printf
const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

# Phase-to-neutral voltage magnitude at bus `bid`, terminal `ph`, from a result.
vpn(res, bid, ph) = (b = res["bus"][bid];
    abs((b[ph]["vr"] + im*b[ph]["vi"]) -
        (haskey(b, "n") ? b["n"]["vr"] + im*b["n"]["vi"] : 0.0 + 0im)))

# Operating point = the fixture's loads scaled by K (deepcopy → scenarios stay independent).
scale(K) = (n = deepcopy(net); for (_, ld) in n["load"]
    ld["p_nom"] = ld["p_nom"].*K; ld["q_nom"] = get(ld,"q_nom",[0.0]).*K; end; n)
nothing # hide
```

The overvoltage driver is rooftop PV at the `lv_1` tap. **55 kW**, roughly a
dozen 5 kW rooftop systems behind one tap, exceeds the 10 kW trough, so power
flows *back up* the line. The IBR dict pins the unit at full, unity-power-factor
output, so the power flow sees a fixed injection rather than a dispatchable
device:

```@example swer
function add_pv!(n, kw)
    n["ibr"] = get(n, "ibr", Dict{String,Any}())
    n["ibr"]["pv"] = Dict{String,Any}(
        "bus" => "lv_1", "terminal_map" => ["a","n"], "topology" => "SINGLE_PHASE",
        "prime_mover" => "PV",
        "s_max"   => [kw*1100.0],   # VA rating: 10 % headroom over P, typical sizing
        "p_min"   => [kw*1000.0],   # p_min = p_max pins P at full output —
        "p_max"   => [kw*1000.0],   #   a fixed injection, not a decision variable
        "q_min"   => [0.0],
        "q_max"   => [0.0],         # q pinned to 0: unity power factor
        "p_avail" => [kw*1000.0])   # irradiance-limited available power (= P here)
    return n
end
nothing # hide
```

Finally the two candidate devices. The **fixed reactor** is a constant inductive
shunt (no decision variable), at **120 kVAr** sized by trial so the light-load PV
overvoltage comes back inside 253 V. The **controllable compensator** is an IBR with
`p = 0` and reactive power free in a band, which the OPF dispatches
(STATCOM-like); its **180 kVAr** band gives headroom in *both* directions so the
device rating does not bind. Both sit at the SWER end, `swer_2` — the classic
location for a SWER line reactor. `Vpf` solves a power flow and returns the `lv_1` voltage and the result.
[`solve_pf`](@ref) does not cap transformers at their `s_rating`: it reports
the operating point, and each coil's loading `s` against its nameplate share
`s_max` comes back in the result, so overloads are checked afterward. `Vopf`
solves an OPF
in which imported power at the source is priced: with the loads and PV fixed,
that objective minimizes network losses, so the compensator is dispatched to the
least-loss setting that keeps every customer inside the voltage window. It returns
the `lv_1` voltage, the compensator dispatch, and the full result. Both error
readably if the solve fails.

```@example swer
add_reactor!(n, kvar) = (n["shunt"] = get(n, "shunt", Dict{String,Any}());
    n["shunt"]["reac"] = Dict{String,Any}("bus"=>"swer_2", "terminal_map"=>["a"],
        "B_1_1" => -kvar*1000.0 / 12700.0^2); n)   # fixed inductive susceptance (S)
add_comp!(n, kvar) = (n["ibr"] = get(n, "ibr", Dict{String,Any}());
    n["ibr"]["comp"] = Dict{String,Any}("bus"=>"swer_2", "terminal_map"=>["a","n"],
        "topology"=>"SINGLE_PHASE", "s_max"=>[kvar*1000.0], "p_min"=>[0.0],
        "p_max"=>[0.0], "q_min"=>[-kvar*1000.0], "q_max"=>[kvar*1000.0],
        "p_avail"=>[0.0]); n)

# Price imported power at the source (one entry per source phase).
price!(n) = (for (_, vs) in n["voltage_source"]
    vs["cost"] = fill(1.0, length(vs["v_magnitude"])); end; n)

function Vpf(n)
    r = solve_pf(n; optimizer=OPT)   # reports transformer loading, no cap
    st = r["termination_status"]
    st in ("LOCALLY_SOLVED", "OPTIMAL") || error("PF did not solve: status = ", st)
    vpn(r, "lv_1", "a"), r
end
iso_kva(r) = r["transformer"]["iso"]["fr"]["1"]["s"] / 1000   # isolating-transformer loading
function Vopf(n)
    r = solve_opf(price!(set_limits!(n)); optimizer=OPT)
    st = r["termination_status"]
    st in ("LOCALLY_SOLVED", "OPTIMAL") || error("OPF did not solve: status = ", st)
    vpn(r, "lv_1", "a"), r["ibr"]["comp"]["a"]["qg"]/1000, r
end
nothing # hide
```

## 3. The two failure modes

A determined power flow ([`solve_pf`](@ref)) at each operating point shows the
feeder fall out of the AS IEC 60038:2022 supply-voltage window at *both* ends of its
operating range.

```@example swer
v_peak_nc, _ = Vpf(scale(16.0))
v_pv_nc,   _ = Vpf(add_pv!(scale(2.0), 55.0))

println("PEAK demand            lv_1 = ", round(v_peak_nc, digits=1),
        " V   (< 207    → UNDERVOLTAGE)")
println("LIGHT load + 55 kW PV  lv_1 = ", round(v_pv_nc, digits=1),
        " V   (> 253    → OVERVOLTAGE)")
@assert v_peak_nc < 207 && v_pv_nc > 253  # hide
```

## 4. A fixed reactor cannot serve both

A fixed shunt reactor sized to cure the light-load PV overvoltage *absorbs reactive
power all the time*, so at peak demand it **deepens** the undervoltage and pushes
the isolating transformer past its 150 kVA rating. The North Jericho study
identifies voltage regulation as what sets the capacity of a SWER line, and
proposes controllable reactors in place of fixed ones.

```@example swer
v_peak_fr, r_peak_fr = Vpf(add_reactor!(scale(16.0), 120.0))
v_pv_fr,   _         = Vpf(add_reactor!(add_pv!(scale(2.0), 55.0), 120.0))

println("PEAK  + fixed 120 kVAr reactor  lv_1 = ", round(v_peak_fr, digits=1), " V   (WORSE)")
println("PV    + fixed 120 kVAr reactor  lv_1 = ", round(v_pv_fr, digits=1), " V   (better)")
println("PEAK  + fixed reactor: isolating transformer carries ",
        round(iso_kva(r_peak_fr), digits=1), " kVA (rating 150 kVA)")
@assert v_peak_fr < v_peak_nc && v_pv_fr <= 253 && iso_kva(r_peak_fr) > 150  # hide
```

## 5. One controllable compensator, optimally dispatched

Replace the fixed reactor with a **controllable** compensator and let
[`solve_opf`](@ref) choose its reactive output: least losses, subject to the
voltage window and the transformer ratings. The *same device* now **injects** vars
at peak and **absorbs** vars under PV — the degree of freedom that a fixed setting
lacks. The last column lists every customer terminal's phase-to-neutral voltage,
so you can see which limit the dispatch stops at.

```@example swer
vp, qp, rp = Vopf(add_comp!(scale(16.0), 180.0))
vl, ql, rl = Vopf(add_comp!(add_pv!(scale(2.0), 55.0), 180.0))

customer_v(r) = join(["$b.$t = $(round(vpn(r, b, t), digits=1)) V"
                      for b in ("lv_1", "lv_2")
                      for t in sort(collect(keys(r["bus"][b]))) if t != "n"], ",  ")
@printf("PEAK  + compensator: Q = %+5.1f kVAr, losses = %4.1f kW | %s\n",
        qp, rp["losses"]["p_loss"]/1e3, customer_v(rp))
@printf("PV    + compensator: Q = %+5.1f kVAr, losses = %4.1f kW | %s\n",
        ql, rl["losses"]["p_loss"]/1e3, customer_v(rl))
const VTOL = 0.05  # V; Ipopt constraint-violation tolerance on a ~230 V bus, with margin  # hide
@assert qp > 0 && ql < 0 && max(abs(qp), abs(ql)) < 180  # hide
@assert abs(min(vpn(rp, "lv_2", "a"), vpn(rp, "lv_2", "b")) - 207) < VTOL  # hide
@assert abs(vl - 253) < VTOL  # hide
```

Both operating points are now inside the AS IEC 60038:2022 window, served by one
device. Each dispatch stops where a voltage limit binds: at peak, the
lowest split-phase leg on `lv_2` sits on the 207 V floor (more injection would
only raise losses); under PV, `lv_1` sits on the 253 V ceiling (more absorption
would draw extra reactive current down the line). The compensator never reaches
its 180 kVAr rating.

## [Why optimization matters](@id swer-why-optimization)

The table is computed from the results above — the same live numbers, side by side:

```@example swer
@printf("%-18s | %-14s | %-20s | %s\n",
        "operating point", "no control", "fixed 120 kVAr", "compensator (OPF)")
println("-"^85)
@printf("%-18s | %6.1f V under | %6.1f V worse      | %6.1f V ok  (%+.0f kVAr)\n",
        "peak demand", v_peak_nc, v_peak_fr, vp, qp)
@printf("%-18s | %6.1f V over  | %6.1f V ok         | %6.1f V ok  (%+.0f kVAr)\n",
        "light + 55 kW PV", v_pv_nc, v_pv_fr, vl, ql)
```

Voltage regulation is the SWER capacity limit, and no single static setting spans
the operating range — the optimizer's per-operating-point reactive dispatch is what
unlocks capacity (the controllable-reactor capacity gains of the North Jericho
study). Where reactive support runs out, the same OPF machinery sizes and
dispatches real-power DERs and smart-inverter Volt-var.

!!! tip "Where to go next"
    The [DER placement tutorial](tutorial_ders.md) sites and sizes DERs and shows
    how the binding constraint flips; the [VVWO tutorial](tutorial_vvwo.md) puts
    **distributed** smart-IBR Volt-var/Volt-watt control *inside* the OPF, so
    every rooftop PV does autonomously what the lumped compensator did here.
    [`examples/swer_tutorial.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/examples/swer_tutorial.jl)
    is a standalone script of a similar study; it uses a 216.2 V floor instead of
    207 V and a peak load scale of 12 instead of 16, so its numbers differ.

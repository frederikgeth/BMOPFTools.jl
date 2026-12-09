# [Why distribution prices are different](@id dlmp-explained)

A locational marginal price says what one more unit of power costs the system at
a given place. Transmission market practice has given that number a familiar
intuition. In a multiconductor distribution network, much of that intuition
fails. Phases at one bus have different prices, a price depends on the return
path you name, and a price can be negative with no reverse flow and no
negative offer.

This note explains why, on four small networks that you can solve and check
against closed forms. It is a technical note, not a manual: the API, the
report fields and the applicability rules are in
[Marginal prices](marginal_prices.md).

**Read this if** you compute or interpret prices from a multiconductor OPF, or
you carry intuition about LMPs over from transmission.

**Prerequisites:** [Optimal power flow](opf.md) and the
[buses & terminals primer](terminals_primer.md).

## The short version

A price is the derivative of the optimal cost with respect to a withdrawal.
For DC-OPF, Baker and Gangammanavar (2024) show that prices obey circuit laws:
prices act as node voltages, and binding line limits act as sources. This note
uses an AC analogue of that picture as its own interpretation, not as their
result. The stationarity conditions of the current-voltage OPF make the KCL
duals solve a linear *adjoint* network, driven by the voltage sources, the
devices and every binding limit. In a single-phase transmission model that
network has one conductor per bus, and in DC-OPF no voltage limits either.
Distribution adds three things that make it harder to read:

1. **Several conductors per bus**, coupled by mutual impedance and sharing a
   neutral. A withdrawal on one phase changes the currents and voltages of the
   others.
2. **Losses and voltage limits** that matter. Line resistance is comparable
   to reactance, and voltage limits, not thermal limits, usually bind.
3. **Devices between terminals.** A load sits between a phase and the neutral,
   or between two phases, not between a node and ground.

Each of these opens a route to a price that a positive-sequence model cannot
produce. The four cases below show one route each.

## What transmission prices assume

In a DC-OPF market model the price at bus ``k`` is the dual of the nodal power
balance and splits into two parts: an energy part, which is the same
everywhere, and a congestion part from binding line limits. The model has no
losses, no reactive power and no voltage magnitudes. An AC model adds a loss
part, but stays single-phase. Its phase is the positive sequence of a
balanced network.

The split into parts is a convention. Litvinov et al. (2004) and Cheng and
Overbye (2006) show that the price at each bus does not depend on the choice of
the reference (slack) bus, while its energy, loss and congestion parts do.

In such a model a price goes negative in only a few ways:

| | Mechanism | Needs |
|---|---|---|
| T1 | A binding line limit plus loop flow: extra load at a bus relieves the limit (Kirchhoff's voltage law) | a meshed network |
| T2 | Counterflow: extra load reduces losses because power flows back towards the source | reverse flow |
| T3 | A generator offers at a negative price (must-run, subsidies) | an offer below zero |
| T4 | An upper voltage limit binds: extra load lowers the voltage | an AC model |

The PyPSA example "Negative LMPs from line congestion" reproduces T1 on Baker's
three-bus network.

## Five ideas to hold before reading a distribution price

### 1. A price is a local sensitivity

The dual of a constraint is the derivative of the optimal cost with respect to
the constraint's right-hand side, at a locally optimal point where the
multipliers are unique. The OPF is nonconvex, so a price describes the solution
the solver returned. Another local optimum has other prices. Ndrio, Winnicki
and Bose (2024) show that prices from local multipliers still support the
dispatch as an equilibrium. Revenue adequacy, in contrast, is guaranteed only
under a sufficient condition. That is why the report gives the settlement surplus
without asserting its sign.

### 2. KCL in current prices current, not power

The OPF writes Kirchhoff's current law in current. The dual ``\mu_k`` of the
law at terminal ``k`` is therefore a price of current, in currency per hour per
ampere (the unit of `node_duals` in the report). A price of power needs a pair
of terminals and the voltage between them, in volts. For a withdrawal across
the port from ``x`` to ``y``, the price in currency per kWh and per kvarh is

```math
\pi_P + j\,\pi_Q = 1000\,\frac{\text{W}}{\text{kW}} \times
\left(\frac{\mu_x - \mu_y}{U_x - U_y}\right)^{*}.
```

The ratio itself is in currency per watt-hour; the factor 1000 converts it to
the per-kWh prices the report prints. Applied to the exported duals without
it, the formula gives prices 1000 times too small.

![Ports at one bus](assets/prices/ports.svg)

So "the price at bus 7" has no meaning in a four-wire network until you say
what the device is connected to. Phase a to neutral, phase a to earth and phase
a to phase b are three different numbers. Port prices are not additive: the
price of a-b is not the price of a-n minus that of b-n, because each divides by
its own voltage. A port whose voltage is small divides a small difference of
duals by a small voltage. The report marks a port `indeterminate` when its
voltage is below `min_port_voltage` times the bus's reference voltage. A
neutral-to-earth port usually falls below that threshold, but one with a
large enough neutral voltage is assessed like any other port.

### 3. Reactive power has its own price

Every port has a price of reactive power ``\pi_Q`` next to the active one. Low
voltage lines have resistance of the same order as their reactance, so active
and reactive withdrawals move voltages and losses by comparable amounts, and
the two prices are of comparable size.

### 4. Losses are quadratic

Losses grow with the square of the current. The marginal loss of an extra
kilowatt is therefore about twice the average loss per kilowatt. In a
lossy network, payments at marginal prices therefore usually exceed what the
sources are paid. The difference is the `settlement` surplus of the report,
which can still be negative (idea 1).

### [5. A decomposition answers a narrower question than the price](@id dlmp-decomposition)

The price answers: if the withdrawal grows and the OPF is solved again with
everything free to respond, how much does the optimal cost change? A
decomposition answers something else. With the dispatch held where the
optimizer left it, which source or limit accounts for how much of that price?

![How a price is decomposed](assets/prices/decomposition.svg)

Holding the dispatch turns the model into a power flow. Its response to the
withdrawal (voltages, currents, losses) is fixed by the network alone. Each
part is a multiplier times that response:

- the tariff times the extra supply gives the **energy**, **loss** and
  **demand** parts;
- the multiplier of a binding voltage limit times the voltage change gives the
  **voltage** part;
- the multiplier of a binding rating times the current change gives the
  **congestion** part;
- the multiplier of a binding device limit gives the **device** part.

The parts sum exactly to the price. Hold something else, and the same total is
shared differently, just as the transmission parts move with the reference bus.
Read the total as the price and the parts as a description.
[Decomposing a price](marginal_prices.md#Decomposing-a-price) gives the rules.

## Where mutual impedance and the neutral enter

### Losses: only resistance dissipates, but cross terms can be negative

For the series currents ``\mathbf{I}`` of a line with impedance matrix
``\mathbf{Z} = \mathbf{R} + j\mathbf{X}``, the loss is

```math
P_{\text{loss}} = \mathrm{Re}\left(\mathbf{I}^{H} \mathbf{Z} \mathbf{I}\right)
= \sum_{k} R_{kk} |I_k|^2 + \sum_{k \ne l} R_{kl}\,\mathrm{Re}\left(I_k^{*} I_l\right).
```

Only the resistive part dissipates. Mutual reactance does not appear. The cross
terms, however, carry the sign of ``\cos`` of the angle between two currents,
and three-phase currents sit 120° apart. On a four-wire line the neutral
carries the sum of the phase currents. Load added on a lightly loaded phase
partly cancels the neutral current, and the loss falls:

![Neutral current cancellation](assets/prices/neutral_cancellation.svg)

Which three-wire model reproduces this depends on the transformation, and the
usual Kron reduction does not. Kron reduction assumes the neutral voltage is
zero at both ends of each branch. It gives
``\mathbf{Z}_{pp} - \mathbf{Z}_{pn}\mathbf{Z}_{nn}^{-1}\mathbf{Z}_{np}``,
which for the diagonal line of D1 below is ``r\,\mathbf{I}_3``: the neutral
resistance ``r_n`` disappears.

The transformation that keeps it substitutes ``I_n = -\sum_\phi I_\phi`` and
expresses the voltages relative to the neutral. That holds when no device
current goes to earth. The phase impedance becomes
``\mathbf{T}\mathbf{Z}\mathbf{T}^\top`` with
``\mathbf{T} = [\mathbf{I}_3 \mid -\mathbf{1}]``, which for D1 is
``r\,\mathbf{I}_3 + r_n \mathbf{1}\mathbf{1}^\top``. Its off-diagonal
entries ``r_n`` are the cross terms that make D1's marginal loss negative.
Geth, Heidari and Koirala (2022) derive this transformation in §2.3 and
contrast it with Kron reduction in §2.6. The b-earth probe of D1 sends its
current to earth, which breaks the substitution. That is why its price differs
from the b-n price.

### Voltages: mutual reactance and the neutral move the other phases

Mutual reactance dissipates nothing but moves voltages. A current ``I_a``
changes the voltage of phase ``b`` by ``-Z_{ba} I_a``. With ``I_a`` in phase
with ``U_a`` and a reactive mutual impedance, that change points along the
lagging phase ``b`` and against the leading phase ``c``. Load on phase a
therefore *raises* the magnitude of phase b's voltage. With a floating neutral,
the return current lifts the neutral by ``r_n I_a``. That shortens the a-n
voltage and lengthens the b-n and c-n voltages:

![How one phase moves another](assets/prices/cross_phase.svg)

Wang and Yu (2016) attribute the differences between phase prices in a
three-phase DC-OPF to this mutual coupling.

A single-phase model can also see extra load raise a voltage. On a lossless
two-bus feeder at zero reactive power, the receiving voltage depends on the
square of the transferred power. At a bus that exports, an extra withdrawal
reduces the transfer and raises the voltage towards the source. What a
single-phase model cannot represent is two phases at the same bus with
opposite sensitivities to the same limit. In D3, load on phase a worsens a
binding overvoltage on phase b, while load on phase c relieves it.

### The sequence view

Take a three-wire phase impedance matrix with equal self entries ``Z_s`` and
equal mutual entries ``Z_m``. Its sequence impedances are
``Z_1 = Z_s - Z_m`` and ``Z_0 = Z_s + 2Z_m``. A balanced withdrawal sees
``Z_1``. A withdrawal on one phase drives its own phase through ``Z_s``, and

```math
Z_s = \frac{2 Z_1 + Z_0}{3} = Z_1 + \frac{Z_0 - Z_1}{3}.
```

The difference is ``(Z_0 - Z_1)/3 = Z_m``. Which matrix you start from matters.
For phase-to-neutral withdrawals, the phase-to-neutral transformation above
adds ``z_{nn}`` (less the phase-neutral couplings) to every entry. For D1 it
gives ``Z_s = r + r_n`` and ``Z_m = r_n``, so ``Z_1 = r`` and
``Z_0 = r + 3r_n``. A single-phase withdrawal then sees the larger impedance
``r + r_n``, and its marginal loss and voltage drop exceed what a
positive-sequence model predicts. A Kron-reduced matrix gives ``Z_m = 0``
for the same line, and would miss this. Lines that are not transposed couple
the sequences, so even a balanced load produces some negative-sequence
voltage.

## Four worked cases

All four cases use one feeder: an ideal 230 V three-phase source with an earthed
neutral, one four-conductor line, and a load bus. The source sells at 0.30 per
kWh. Each case is pinned by a test against evidence that does not read the
engine's duals (`test/marginal_price_mechanism_tests.jl`). D1 and D2 are
checked against exact closed forms; D3 and D4 against an independently
written JuMP model.

```@example dlmp
using BMOPFTools, JuMP, Ipopt

const TARIFF = 0.30

function feeder(; r=0.1, rn=0.1, xs=0.0, xm=0.0, p=10_000.0, generator=nothing,
                neutral_rating=nothing, earthed_neutral=false,
                load_bus=Dict{String,Any}())
    lc = Dict{String,Any}()
    for i in 1:4, j in 1:4
        lc["R_series_$(i)_$(j)"] = i == j ? (i == 4 ? rn : r) : 0.0
        lc["X_series_$(i)_$(j)"] = (i <= 3 && j <= 3) ? (i == j ? xs : xm) : 0.0
    end
    neutral_rating === nothing || (lc["i_max"] = [1e4, 1e4, 1e4, neutral_rating])
    b2 = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])
    earthed_neutral && (b2["perfectly_grounded_terminals"] = ["n"])
    merge!(b2, load_bus)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                                      "perfectly_grounded_terminals" => ["n"]),
            "b2" => b2),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
            "bus" => "src", "terminal_map" => ["a", "b", "c"],
            "v_magnitude" => fill(230.0, 3), "v_angle" => [0.0, -2π/3, 2π/3],
            "cost" => fill(TARIFF, 3))),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}("l1" => Dict{String,Any}(
            "bus_from" => "src", "bus_to" => "b2",
            "terminal_map_from" => ["a", "b", "c", "n"],
            "terminal_map_to" => ["a", "b", "c", "n"],
            "linecode" => "lc", "length" => 1.0)),
        "load" => Dict{String,Any}("an" => Dict{String,Any}(
            "bus" => "b2", "terminal_map" => ["a", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [p], "q_nom" => [0.0])))
    generator === nothing || (net["generator"] = Dict{String,Any}("g" => generator))
    return net
end

# A single-phase generator whose reactive power is fixed at zero.
generator(terminals, cost) = Dict{String,Any}("bus" => "b2",
    "terminal_map" => terminals, "configuration" => "SINGLE_PHASE",
    "p_min" => [0.0], "p_max" => [20_000.0], "q_min" => [0.0], "q_max" => [0.0],
    "cost" => [cost])

function prices(net)
    ctx = build_opf_model(net)
    set_silent(BMOPFTools.opf_model(ctx))
    optimize_opf!(ctx)
    report = opf_marginal_prices(ctx; decompose=true, ports=[("b2", "a", "n"),
        ("b2", "b", "n"), ("b2", "c", "n"), ("b2", "b", nothing)])
    println(rpad("port", 12), rpad("price", 10), rpad("energy", 10),
            rpad("loss", 10), rpad("voltage", 10), "congestion")
    for p in filter(p -> p.component_type == :probe, report.port_prices)
        show4(x) = rpad(round(x; digits=4) + 0.0, 10)   # + 0.0 prints -0.0 as 0.0
        part(k) = show4(real(p.components[k]))
        println(rpad(p.component_id, 12), show4(p.active_price),
                part(:energy), part(:loss), part(:voltage), part(:congestion))
    end
    return report
end
nothing # hide
```

### D1: a negative marginal loss without reverse flow

A 10 kW load on phase a, nothing on phases b and c, and a floating neutral at the
load bus.

```@example dlmp
prices(feeder());
nothing # hide
```

- The a-n price is above the tariff: the load's own losses.
- The b-n price is *below* the tariff, with a negative loss part. A small load on
  b-n partly cancels the neutral current that phase a drives, as in the phasor
  figure, and the losses fall. No power flows back to the source on any phase.
- The b-earth price equals the tariff. That withdrawal returns through the
  earth, not the neutral, so it leaves the neutral current, and the losses,
  unchanged to first order.

The same bus and phase give two prices that differ only in the return path.
The marginal loss of b-n is exact in closed form,
``2 r_n I\,\mathrm{Re}(1/U_{bn})/(1-\kappa)`` watts per watt, with ``\kappa``
the loop voltage drop over the load voltage; the loss part is the tariff times
it. Away from the loadability limit, ``\kappa`` is well below 1 and the marginal loss
is about ``-r_n I/U``. It lowers the price but cannot make it negative unless
the neutral drops a voltage comparable to the phase voltage.

Near the loadability limit, ``\kappa \to 1`` and the factor
``1/(1-\kappa)`` amplifies a small neutral drop. Take the same source with
``r = 0.1`` Ω, ``r_n = 0.001`` Ω and ``\kappa = 0.999``, on the high-voltage
branch. The neutral rises by only 1.14 V, yet the b-n price is −1.19 per kWh
at the 0.30 tariff. The small-drop reading holds only away from the nose.

### D2: a binding neutral rating makes a price negative

Some low-voltage cables have a neutral of reduced cross-section. Give the
neutral a 30 A rating, below the current the load would draw. A local generator
on a-n at 1.20 per kWh, four times the tariff, is then dispatched only to keep
the neutral within its rating.

```@example dlmp
prices(feeder(; neutral_rating=30.0, generator=generator(["a", "n"], 1.20)));
nothing # hide
```

- The a-n price is 1.20: the generator is the marginal unit there.
- The b-n price is **negative**. A kilowatt drawn on b-n cancels part of the
  neutral current, and the expensive generator can back off. The saving exceeds
  the tariff. The congestion part carries it: the binding rating is on a
  conductor that a positive-sequence model does not contain.
- The b-earth price is again the tariff.

The derivative of the optimal cost is again exact in closed form. When the
voltage drops are small it reduces to ``\pi_{bn} \approx 1.5\,c - c_g/2``,
negative when the generator costs more than three times the tariff. The
exact crossover for this feeder is ``c_g/c \approx 3.08``. This is the
multiconductor version of T1. The "loop" is the neutral, which every phase
shares.

### D3: mutual reactance passes a limit from one phase to another

Now earth the neutral at the load bus, and give the phases a self reactance of
0.3 Ω and a mutual reactance of 0.15 Ω. A 20 kW load on phase a alone raises
phase b above the source voltage and lowers phase c, as the figure predicts:

```@example dlmp
r = prices(feeder(; xs=0.3, xm=0.15, p=20_000.0, earthed_neutral=true))
[p.component_id => round(p.voltage; digits=1)
 for p in r.port_prices if p.component_type == :probe]
```

Add free photovoltaics on phase b and an upper voltage limit of 245 V on that
phase. The PV is curtailed to respect it.

```@example dlmp
prices(feeder(; xs=0.3, xm=0.15, p=20_000.0, earthed_neutral=true,
              generator=generator(["b", "n"], 0.0),
              load_bus=Dict{String,Any}("v_max" => [1e4, 245.0, 1e4])));
nothing # hide
```

- The a-n price is far above the tariff, with a large positive voltage part.
  More load on phase a *worsens* the overvoltage on phase b, so it costs PV
  output.
- The c-n price is **negative**. Phase c has no limit, no generator and no
  reverse flow. A load on phase c pulls phase b's voltage down through the
  mutual reactance, which lets more free PV in.

Two phases at one bus have opposite sensitivities to the same binding limit:
withdrawal on a worsens it and withdrawal on c relieves it. That pair of
phase-specific signs is what a positive-sequence model cannot represent.

### D4: the neutral shift does the same without mutual reactance

Return to the floating neutral and the purely resistive line. With 20 kW on phase
a, the neutral rises and the b-n voltage exceeds the source voltage. Add free
PV on b-n with a phase-to-neutral limit of 245 V.

```@example dlmp
prices(feeder(; p=20_000.0, generator=generator(["b", "n"], 0.0),
              load_bus=Dict{String,Any}("vpn_max" => [1e4, 245.0, 1e4])));
nothing # hide
```

- The a-n price has a positive voltage part. Load on the heavy phase lifts the
  neutral further and pushes b-n up, so again load worsens an overvoltage.
- The c-n price also has a positive voltage part. A current on phase c shifts
  the neutral towards phase c, away from phase b, which also lengthens b-n.
- The b-n price is the PV's cost, zero: PV is the marginal unit on that port.

## Sources of negative prices in a multiconductor network

All four transmission routes T1 to T4 remain. The multiconductor model adds the
following:

| | Mechanism | Shown in |
|---|---|---|
| D1 | Negative marginal loss without reverse flow: load on a light phase cancels neutral or return current | D1 |
| D2 | A binding neutral rating: load on a light phase relieves it | D2 |
| D3 | Mutual impedance: load on one phase relieves a voltage limit on another | D3 (on phase c) |
| D4 | Neutral shift: load on one phase moves the floating neutral and every phase-to-neutral voltage | D4 |
| D5 | Declared unbalance limits or penalties (`vuf_max`, `vneg_max`; the penalty of Zabihi, Badesa and Hernández, 2025) | not shown here |
| D6 | Reactive prices, whose sign follows the voltage regime and is often negative near an upper limit | not shown here |

**A part is not a price.** A mechanism makes one part negative. The price goes
negative only when that part outweighs the energy part, which in practice
takes a binding limit with a large multiplier (D2, D3). Away from the
loadability limit, a negative loss part alone (D1) lowers a price but does
not reverse it; near that limit it can (see D1). That is one reading of why
published studies disagree: Zabihi, Badesa and Hernández report negative
prices on the least-loaded phase with an unbalance penalty in the objective,
while a three-phase study of unbalanced renewables
([TechRxiv 11419221](https://doi.org/10.36227/techrxiv.11419221.v1)) reports
that active-power prices do not go strongly negative. D2 and D3 show that no penalty is needed: the physical
limits of the network suffice.

## Edge cases to expect

- **Three phases, three prices.** At one bus the phase-to-neutral prices
  differ, and one can be negative while the others are high.
- **Phase to neutral is not phase to earth.** They differ by the return path
  (D1, D2) and by the neutral voltage.
- **Load can make an overvoltage worse.** Through mutual impedance (D3) or the
  neutral (D4), load on one phase raises the voltage of another.
- **Port prices are not additive.** The price of a-b is not a-n minus b-n.
- **A small port voltage makes a price uncertain.** The report marks a port
  `indeterminate` when its voltage is below `min_port_voltage` times the bus
  reference. Neutral-to-earth ports usually are; one with a large neutral
  voltage is assessed.
- **The settlement surplus can be negative.** Nothing in a nonconvex model
  guarantees it.
- **A vanishing multiplier on an active limit is a warning, not a verdict.**
  Where a limit starts or stops binding, a price can depend on the direction
  of the change. A vanishing multiplier can also accompany a well-defined
  price, and the report says what it detected
  ([When prices are not reported](marginal_prices.md#When-prices-are-not-reported)).
- **Another local optimum, other prices.** See
  [Is the local optimum global?](tutorial_global_bounds.md).
- **The parts move with what is held.** An inverter on a volt-var curve, for
  example, keeps following the voltage.
- **The unit follows the objective.** Under a loss objective, the "prices" are
  marginal loss factors in watts of loss per kilowatt delivered.

## What this note does not show

- **Loop flow on a radial feeder.** A neutral earthed at several points closes
  loops through the earth, so the bus graph of a radial feeder is not radial in
  its conductors. Whether that brings T1 back on real feeders is not
  demonstrated here.
- **The size of the positive-sequence error on a real feeder.** The sequence
  identity above is exact, but no measured feeder is priced both ways here.
- **Delta-wye transformers.** A wye-delta or delta-wye transformer maps one
  low-voltage phase-to-neutral load onto two medium-voltage phases, so that
  price inherits both. No case here exercises that.

## References

- K. Baker and H. Gangammanavar, "Locational marginal prices obey DC circuit
  laws", arXiv:2403.19032, 2024.
- X. Cheng and T. J. Overbye, "An energy reference bus independent LMP
  decomposition algorithm", *IEEE Transactions on Power Systems* 21(3), 2006.
- E. Litvinov, T. Zheng, G. Rosenwald and P. Shamsollahi, "Marginal loss
  modeling in LMP calculation", *IEEE Transactions on Power Systems* 19(2),
  2004.
- F. Geth, R. Heidari and A. Koirala, "Computational analysis of impedance
  transformations for four-wire power networks with sparse neutral grounding",
  *ACM e-Energy* 2022, arXiv:2206.07274.
- M. Ndrio, A. Winnicki and S. Bose, "Pricing economic dispatch with AC power
  flow via local multipliers and conic relaxation", *IEEE Transactions on
  Control of Network Systems* 11(3), 2024.
- A. Papavasiliou, "Analysis of distribution locational marginal prices",
  *IEEE Transactions on Smart Grid* 9(5), 2018,
  [doi:10.1109/TSG.2017.2673860](https://doi.org/10.1109/TSG.2017.2673860).
- A. Zabihi, L. Badesa and A. Hernández, "On the impact of voltage unbalance on
  distribution locational marginal prices", arXiv:2511.13971, 2025.
- W. Wang and N. Yu, "LMP decomposition with three-phase DCOPF for distribution
  system", *IEEE ISGT Asia*, 2016.

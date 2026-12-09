# [Marginal prices at electrical ports](@id dlmp-explained)

A locational marginal price answers one question: what does one more unit of
power cost the system? In a multiconductor AC network, that question is not
complete until it says **which electrical withdrawal** is meant. A balanced
three-phase withdrawal, one more kilowatt on phase b to neutral, and one more
kilowatt on phase b to earth are three different perturbations of the same
network. The marginal-pricing principle is the same for all three; the
answers differ.

This note works through that idea on small networks you can solve and check.
It defines the perturbation a price refers to and derives the price and its
decomposition for the solved nonlinear model. It shows where a balanced
model and a multiconductor model agree, then changes one thing at a time: the
return path, a shared rated conductor, and the phase of the withdrawal against
one binding limit. Each case is pinned by a test against evidence that does
not read the engine's duals. The API, the report fields and the applicability
rules are in the [Marginal prices reference](marginal_prices.md).

**Prerequisites:** [Optimal power flow](opf.md) and the
[buses & terminals primer](terminals_primer.md).

## What a price refers to

### The perturbation

Take a regular locally optimal solution of the OPF, with optimal cost
``J^\star`` in currency per hour. Add an infinitesimal withdrawal of
**delivered** power, ``dP`` in kW and ``dQ`` in kvar, across a specified
**port**: an ordered pair of terminals at one bus, or a terminal and earth.
Re-solve, staying on the same local solution branch. The port's active and
reactive prices ``\pi_P`` and ``\pi_Q`` are the coefficients of

```math
dJ^\star = \pi_P\, dP + \pi_Q\, dQ .
```

Two questions engineers ask follow directly:

- A customer at a fixed power factor draws ``dQ = \tan\varphi\, dP``, so their
  price per kWh is ``\pi_P + \pi_Q \tan\varphi``.
- A voltage-dependent (ZIP) customer who raises nominal demand changes
  delivered power by the load law's factor at the solved voltage. The
  reference page gives that
  [nominal-demand price](marginal_prices.md#Delivered-power-and-nominal-demand).

The price is local. The OPF is nonconvex, and another local optimum has other
prices. Ndrio, Winnicki and Bose (2024) show that prices from local
multipliers still support the dispatch as an equilibrium, while revenue
adequacy is guaranteed only under a sufficient condition.

**Regularity matters.** The formula below returns a multiplier. When the
solution sits where a limit starts or stops binding, the optimal cost can have
different left and right slopes. The returned multiplier lies between them;
it can equal either slope or lie strictly between, and each is a valid
supporting price. One example: a 0.10 per kWh generator capped at exactly the
load, with a 0.30 per kWh source behind it that cannot export (`p_min = 0`).
Left and right slopes are 0.10 and 0.30, and the returned multiplier is 0.20.
If the source could take surplus power at 0.30, the generator would stay at
its cap on both sides and there would be no kink. The report's status `:assessed`
means the implemented checks passed: a locally optimal status, available
duals, no vanishing multiplier on an active limit within tolerance, no
blocking differentiability annotation, and agreeing self checks. It does not prove that the price is a two-sided derivative. Check the
active set, or re-solve on both sides, before reading it as one.

### The port price

The OPF writes Kirchhoff's current law in current, so its dual ``\mu_k`` at
terminal ``k`` is a price of current, in currency per hour per ampere (the
unit of `node_duals` in the report). Drawing ``dP + j\,dQ`` (kW, kvar) across
the port from ``x`` to ``y`` at the solved port voltage ``U_x - U_y`` (in
volts) takes the current

```math
dI = 1000\,\frac{\text{W}}{\text{kW}} \times
\left(\frac{dP + j\,dQ}{U_x - U_y}\right)^{*} \quad \text{(amperes)}
```

out of ``x`` and back into ``y``. The optimal cost changes by
``\mathrm{Re}\left((\mu_x - \mu_y)^* \, dI\right)``. Collecting the factors of
``dP`` and ``dQ`` gives the price in currency per kWh and per kvarh:

```math
\pi_P + j\,\pi_Q = 1000\,\frac{\text{W}}{\text{kW}} \times
\left(\frac{\mu_x - \mu_y}{U_x - U_y}\right)^{*}.
```

The ratio itself is in currency per watt-hour. Without the factor 1000, a
price recomputed from the exported duals comes out 1000 times too small.

![Ports at one bus](assets/prices/ports.svg)

Phase a to neutral, phase a to earth and phase a to phase b are three ports
and, in general, three prices. Port prices are not additive: the price of a-b
is not that of a-n minus that of b-n, because each divides by its own voltage.
A small port voltage divides a small difference of duals by a small number.
The report marks a port `indeterminate` below `min_port_voltage` times the
bus's reference voltage. Neutral-to-earth ports usually fall below that
threshold, but one with a large enough neutral voltage is assessed like any
other port.

## Where balanced and multiconductor models agree

Papavasiliou (2018) prices a 15-bus single-phase radial network. The package
reproduces the published price of real power at all 14 load buses to the last
printed digit, with and without a binding line limit. The same network built
as three mutually coupled phases, with the same positive-sequence impedance
and balanced loads, gives that price on every phase-to-neutral port
(`test/marginal_price_oracle_tests.jl`). For a symmetric network at a balanced
operating point, the multiconductor model and its single-phase equivalent ask
the same question and give the same answer.

A balanced *increment* at an unbalanced operating point is a different
matter. One more kilowatt split equally across the three phase-to-neutral
ports costs ``(\pi_a + \pi_b + \pi_c)/3``, the average of the three port
prices, and that average need not equal the price of a positive-sequence
model of the same total load (see the end of D1).

The feeder used below shows the same thing. It has an ideal 230 V three-phase
source with an earthed neutral, one four-conductor line (0.1 Ω per phase and
0.1 Ω neutral), and a load bus whose neutral floats. The source sells at 0.30
per kWh.

```@example dlmp
using BMOPFTools, JuMP, Ipopt

const TARIFF = 0.30

function feeder(; r=0.1, rn=0.1, xs=0.0, xm=0.0, p=10_000.0, generator=nothing,
                neutral_rating=nothing, earthed_neutral=false,
                load_bus=Dict{String,Any}(), balanced=false)
    lc = Dict{String,Any}()
    for i in 1:4, j in 1:4
        lc["R_series_$(i)_$(j)"] = i == j ? (i == 4 ? rn : r) : 0.0
        lc["X_series_$(i)_$(j)"] = (i <= 3 && j <= 3) ? (i == j ? xs : xm) : 0.0
    end
    neutral_rating === nothing || (lc["i_max"] = [1e4, 1e4, 1e4, neutral_rating])
    b2 = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])
    earthed_neutral && (b2["perfectly_grounded_terminals"] = ["n"])
    merge!(b2, load_bus)
    load(phase) = Dict{String,Any}("bus" => "b2", "terminal_map" => [phase, "n"],
        "configuration" => "SINGLE_PHASE", "p_nom" => [p], "q_nom" => [0.0])
    loads = Dict{String,Any}("an" => load("a"))
    balanced && (loads["bn"] = load("b"); loads["cn"] = load("c"))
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
        "load" => loads)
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

With 10 kW on each phase to neutral, the neutral carries no current. Every
phase-to-neutral port then has the price of a single-phase two-bus feeder
with loop resistance 0.1 Ω: the tariff times ``V/(2U - V)``. The neutral's
resistance plays no part.

```@example dlmp
prices(feeder(; balanced=true));
nothing # hide
```

The b-earth row is a different perturbation: its current returns through the
earth, not the conductors.

## What the balanced model cannot ask

Each case below changes one thing and keeps the rest. D1 and D2 are checked
against exact closed forms, D3 and D4 against an independently written JuMP
model with explicit power rows (`test/marginal_price_mechanism_tests.jl`).

### D1: the return path

Load only phase a with 10 kW. The b-n and b-earth ports are now different
withdrawals on the same phase.

```@example dlmp
prices(feeder());
nothing # hide
```

- The a-n price is the two-bus price with loop resistance ``r + r_n``: the
  load's own current returns through the neutral.
- The b-n price is *below* the tariff, with a negative loss part. A small load
  on b-n draws a current that lags phase a's current by about 120°. It
  partly cancels the neutral current, and the losses fall. No power flows
  back to the source on any phase.
- The b-earth price is the tariff. That current returns through the earth,
  leaving the neutral current, and so the losses, unchanged to first order.

![Neutral current cancellation](assets/prices/neutral_cancellation.svg)

The marginal loss of b-n is exact in closed form,
``2 r_n I\,\mathrm{Re}(1/U_{bn})/(1-\kappa)`` watts per watt. Here ``I`` is
phase a's current and ``\kappa`` is the loop voltage drop divided by the load
voltage. The loss part is the tariff times this marginal loss. Away from the
loadability limit, ``\kappa`` is well below 1 and the marginal loss is about
``-r_n I/U``. It lowers the price but cannot make it negative unless the
neutral drops a voltage comparable to the phase voltage.

Near the limit, ``\kappa \to 1`` and the factor ``1/(1-\kappa)`` amplifies a
small neutral drop. With ``r = 0.1`` Ω, ``r_n = 0.001`` Ω and
``\kappa = 0.999`` on the high-voltage branch, the neutral rises by only
1.14 V, yet the b-n price is −1.19 per kWh at the 0.30 tariff.

Back at the 10 kW operating point, a balanced increment of one kilowatt,
split equally across a-n, b-n and c-n, costs the average of the three port
prices. A positive-sequence model spreads the same 10 kW evenly over the
three phases and prices that balanced point instead:

```@example dlmp
d1 = Dict(p.component_id => p.active_price
          for p in prices(feeder()).port_prices if p.component_type == :probe)
increment = (d1["b2:a-n"] + d1["b2:b-n"] + d1["b2:c-n"]) / 3
spread = Dict(p.component_id => p.active_price for p in
    prices(feeder(; p=10_000.0 / 3, balanced=true)).port_prices
    if p.component_type == :probe)
(balanced_increment=round(increment; digits=6),
 positive_sequence=round(spread["b2:a-n"]; digits=6))
```

The difference is small here, and it is exact: the two numbers answer
different questions.

### D2: a shared, rated conductor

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
  neutral current, by the same phasor cancellation as in D1, so the expensive
  generator can back off. The congestion part carries it.
- The b-earth price is the tariff: that withdrawal does not touch the neutral.

The derivative of the optimal cost is exact in closed form. When the voltage
drops are small it reduces to ``\pi_{bn} \approx 1.5\,c - c_g/2``, which is
negative above ``c_g = 3c``. The exact crossover for this feeder is
``c_g/c \approx 3.08``. The mechanism is the cancellation of phasors in one
conductor that every phase shares and that has its own rating. No meshed
redistribution of real power is involved.

### D3: the phase of withdrawal against one binding limit

Earth the neutral at the load bus, and give the phases a self reactance of
0.3 Ω and a mutual reactance of 0.15 Ω. A 20 kW load on phase a alone raises
phase b above the source voltage and lowers phase c:

```@example dlmp
r = prices(feeder(; xs=0.3, xm=0.15, p=20_000.0, earthed_neutral=true))
[p.component_id => round(p.voltage; digits=1)
 for p in r.port_prices if p.component_type == :probe]
```

A current ``I_a`` changes the voltage of phase b by ``-Z_{ba} I_a``. With
``I_a`` in phase with ``U_a`` and a reactive mutual impedance, that change
lengthens phase b's voltage and shortens phase c's:

![How one phase moves another](assets/prices/cross_phase.svg)

Now add free photovoltaics on phase b and an upper voltage limit of 245 V on
that phase. The PV is curtailed to respect it.

```@example dlmp
prices(feeder(; xs=0.3, xm=0.15, p=20_000.0, earthed_neutral=true,
              generator=generator(["b", "n"], 0.0),
              load_bus=Dict{String,Any}("v_max" => [1e4, 245.0, 1e4])));
nothing # hide
```

- The a-n price is far above the tariff, with a large positive voltage part:
  more load on phase a worsens the overvoltage on phase b and costs PV output.
- The c-n price is **negative**. Phase c has no limit, no generator and no
  reverse flow. Load on phase c pulls phase b's voltage down through the
  mutual reactance and lets more free PV in.

The voltage changes in these sentences are the **held-dispatch** response,
the one the decomposition uses: the PV output is held while the withdrawal
grows. When the OPF re-optimizes and the limit stays binding, the PV is
redispatched and phase b stays at 245 V. The voltage part values the
held-dispatch voltage change at the limit's multiplier.

Two ports at one bus have opposite sensitivities to the same binding voltage
limit. A single-phase model can also see extra load raise a voltage: on a
lossless two-bus feeder at zero reactive power, the receiving voltage depends
on the square of the transfer, so extra withdrawal at an exporting bus raises
its voltage. What it cannot represent is this pair of phase-specific signs.

### D4: the same through the neutral

Return to the floating neutral and the purely resistive line. With 20 kW on
phase a, the neutral rises by ``r_n I_a``. The b-n voltage then exceeds the
source voltage (right panel of the figure above). Add free PV on b-n with a
phase-to-neutral limit of 245 V.

```@example dlmp
prices(feeder(; p=20_000.0, generator=generator(["b", "n"], 0.0),
              load_bus=Dict{String,Any}("vpn_max" => [1e4, 245.0, 1e4])));
nothing # hide
```

- The a-n price has a positive voltage part. Load on the heavy phase lifts the
  neutral further and pushes b-n up.
- The c-n price also has a positive voltage part. A current on phase c shifts
  the neutral towards phase c, away from phase b, which also lengthens b-n.
- The b-n price is the PV's cost, zero: PV is the marginal unit on that port.

## [How the decomposition works](@id dlmp-decomposition)

![How a price is decomposed](assets/prices/decomposition.svg)

The price is a property of the optimum. A decomposition answers a narrower
question: with the dispatch held where the optimizer left it, which source or
limit accounts for how much of the price? At a stationary point of the
minimization,

```math
\nabla f = J_h^\top \lambda + J_g^\top \eta + z,
```

with ``h`` the equality rows (KCL among them), ``g`` the inequality rows with
multipliers ``\eta``, and ``z`` the bound multipliers. The equality
multipliers balance ``J_h^\top \lambda = \nabla f + \sum_g r_g``, a sum of
sources: the objective gradient, and one signed term per group ``g`` of active
limits,

```math
r_g = -J_g^\top \eta_g - z_g ,
```

with ``\eta_g`` and ``z_g`` the row and bound multipliers of that group.
The rows are written as the model writes them. An upper voltage limit, for
example, is the row ``|U|^2 \le U_{\max}^2``, so its raw multiplier
``\eta`` contributes ``-2\eta |U|\, d|U|`` along a response ``dx``, not
``\eta\, d|U|``. Reproducing a voltage part from a solver dual needs that
factor.

To attribute those sources, remove the fixed variables and stack the equality
Jacobian with the gradients of the held quantities (generator and IBR powers,
free taps):

```math
A = \begin{bmatrix} J_h \\ C \end{bmatrix}.
```

The held response to a current withdrawal ``e`` at a KCL row solves
``A\,dx = e``. For each source, solve the transposed system
``A^\top y_g = r_g``. Then

```math
r_g^\top dx = y_g^\top A\, dx = y_g^\top e ,
```

so the part of the KCL dual owed to source ``g`` is ``y_g`` read at that row.
One factorization of ``A`` serves every source and every port. This identity
earns the circuit picture. The KCL duals solve a linear adjoint network driven
by the objective and by each binding limit. For DC-OPF, Baker and
Gangammanavar (2024) show that prices obey circuit laws, with binding line
limits acting as sources; the AC statement here is this note's
interpretation, not their result.

Three consequences:

- **The parts depend on the holds.** ``C`` is a choice. Hold something else,
  and the same total is shared differently, as the energy, loss and congestion
  parts of transmission LMPs move with the reference bus (Litvinov et al.
  2004; Cheng and Overbye 2006).
- **The total does not need the decomposition.** The price comes from the
  duals directly. If ``A`` is singular, the decomposition is reported
  `indeterminate` and the price is still available.
- **The tariff split needs three conditions.** The objective part is split
  into energy, loss and demand only when the solved objective is the
  generation cost itself, every voltage source has a common tariff in
  physical units, and the inventory closes. Closing means that at each
  checked node the objective part equals the tariff plus the loss and demand
  shares. Otherwise the part is reported whole as `:objective`. The check
  skips terminals whose voltage to earth is below 10 % of the largest at
  their bus. Such a terminal can still enter an assessed port, a 220 V port
  between a 230 V and a 10 V terminal for example. A consumption missing from
  the inventory there then ends up in `:energy` while the split is reported
  as made. The total price is unaffected.
  [Decomposing a price](marginal_prices.md#Decomposing-a-price) lists the
  held quantities and the parts.

## Where mutual impedance and the neutral enter

### Losses

For the series currents ``\mathbf{I}`` of a line with impedance matrix
``\mathbf{Z} = \mathbf{R} + j\mathbf{X}``,

```math
P_{\text{loss}} = \mathrm{Re}\left(\mathbf{I}^{H} \mathbf{Z} \mathbf{I}\right)
= \sum_{k} R_{kk} |I_k|^2 + \sum_{k \ne l} R_{kl}\,\mathrm{Re}\left(I_k^{*} I_l\right).
```

Only resistance dissipates, but the cross terms follow the cosine of the
angle between two currents, and they can be negative. Which three-wire model
keeps those terms depends on the transformation:

- **Kron reduction** assumes the neutral voltage is zero at both ends of each
  branch and gives
  ``\mathbf{Z}_{pp} - \mathbf{Z}_{pn}\mathbf{Z}_{nn}^{-1}\mathbf{Z}_{np}``.
  For D1's diagonal line that is ``r\,\mathbf{I}_3``: the neutral resistance
  disappears.
- **The phase-to-neutral transformation** substitutes
  ``I_n = -\sum_\phi I_\phi`` and expresses voltages relative to the neutral.
  The phase impedance becomes ``\mathbf{T}\mathbf{Z}\mathbf{T}^\top`` with
  ``\mathbf{T} = [\mathbf{I}_3 \mid -\mathbf{1}]``. For D1 that is
  ``r\,\mathbf{I}_3 + r_n \mathbf{1}\mathbf{1}^\top``, whose off-diagonal
  ``r_n`` are D1's cross terms.

The substitution needs the branch's earth-return current to vanish. Geth,
Heidari and Koirala (2022) derive the transformation in §2.3 and contrast it
with Kron reduction in §2.6. Their sufficient conditions are one ground per
continuous neutral section, no conductor-to-earth shunts, and no device
injecting into earth. D1's b-earth probe violates the last one, which is why
its price differs from the b-n price.

### Voltages

Mutual reactance dissipates nothing but moves voltages across phases (D3). A
floating neutral moves every phase-to-neutral voltage at once (D4). Wang and
Yu (2016) attribute phase-to-phase price differences in a three-phase DC-OPF
to mutual coupling.

### The sequence view

Take a three-wire phase impedance matrix with equal self entries ``Z_s`` and
equal mutual entries ``Z_m``. Its sequence impedances are ``Z_1 = Z_s - Z_m``
and ``Z_0 = Z_s + 2Z_m``, and

```math
Z_s = \frac{2 Z_1 + Z_0}{3} = Z_1 + \frac{Z_0 - Z_1}{3}.
```

For D1's line, the phase-to-neutral transformation gives ``Z_s = r + r_n``,
``Z_m = r_n``, ``Z_1 = r`` and ``Z_0 = r + 3r_n``. A Kron-reduced matrix gives
``Z_m = 0``. This compares impedances, not marginal losses at an operating
point. A marginal loss also depends on the currents already flowing. D1 shows
this: its b-n withdrawal sees ``Z_s > Z_1``, yet its marginal loss is negative,
because of phase a's existing neutral current.

## How this relates to single-phase AC prices

Losses, reactive prices, binding voltage limits and negative congestion parts
already arise in single-phase AC models; Papavasiliou (2018) analyzes all of
them. Hanif et al. (2018) decompose multiphase prices with wye and delta
connections on a linearized model. What this note adds is the exact local port
formula for the solved nonlinear multiconductor model, and four mechanisms
checked against independent evidence:

| | Mechanism | Perturbation that differs |
|---|---|---|
| D1 | A negative marginal loss without reverse flow, from cancellation in a shared return conductor | b-n against b-earth |
| D2 | A binding rating on a shared conductor relieved by withdrawal on another phase | b-n against a-n |
| D3 | Opposite sensitivities of two phases to one binding voltage limit, through mutual impedance | a-n against c-n |
| D4 | The same through the shift of a floating neutral | a-n against b-n |

A mechanism makes one part of a price negative. The price itself goes negative
only when that part outweighs the rest: in D2 and D3 through a binding limit,
and in D1 only near the loadability limit. Published studies differ here.
Zabihi, Badesa and Hernández (2025) report negative prices on the least-loaded
phase with a voltage-unbalance penalty in the objective, while a three-phase
study of unbalanced renewables
([TechRxiv 11419221](https://doi.org/10.36227/techrxiv.11419221.v1)) reports
that active-power prices do not go strongly negative. D2 and D3 show that the
physical limits of the network can produce negative prices without a penalty.

## Reading a report

- **Three phases, three prices.** At one bus the phase-to-neutral prices
  differ, and one can be negative while the others are high.
- **`:assessed` means the checks passed**, not that the price is a two-sided
  derivative (see *Regularity matters* above). A vanishing multiplier on an
  active limit is a warning that can also accompany a well-defined price
  ([When prices are not reported](marginal_prices.md#When-prices-are-not-reported)).
- **Check settlement completeness before reading the surplus.** `settlement`
  sums the assessed device ports. A device port below `min_port_voltage`
  carries a `W.PRICE.PORT_VOLTAGE_TOO_SMALL` Finding. If such a port carries
  power, its payment is missing from the totals, and the surplus can look
  negative for that reason alone. Only once every device payment is counted
  is a negative surplus an economic result; a nonconvex model does not rule
  it out.
- **Another local optimum, other prices.** See
  [Is the local optimum global?](tutorial_global_bounds.md).
- **The parts move with what is held.** An inverter on a volt-var curve, for
  example, keeps following the voltage.
- **The unit follows the objective.** Under a loss objective, the "prices" are
  marginal loss factors in watts of loss per kilowatt delivered.

## What this note does not show

- **How large or common these effects are on real feeders.** That needs the
  same feeder priced for phase-specific and for balanced withdrawals, and a
  report of what a positive-sequence model misses.
- **Loop flow through a multiply earthed neutral.** A neutral earthed at
  several points closes loops through the earth. Whether that produces
  meshed-network price effects on real feeders is not tested here.
- **Delta-wye transformers.** A wye-delta or delta-wye transformer maps one
  low-voltage phase-to-neutral load onto two medium-voltage phases. No case
  here exercises that.

## References

- K. Baker and H. Gangammanavar, "Locational marginal prices obey DC circuit
  laws", arXiv:2403.19032, 2024.
- X. Cheng and T. J. Overbye, "An energy reference bus independent LMP
  decomposition algorithm", *IEEE Transactions on Power Systems* 21(3), 2006.
- F. Geth, R. Heidari and A. Koirala, "Computational analysis of impedance
  transformations for four-wire power networks with sparse neutral grounding",
  *ACM e-Energy* 2022, arXiv:2206.07274.
- S. Hanif, M. Barati, A. Kargarian, H. B. Gooi and T. Hamacher, "Multiphase
  distribution locational marginal prices: approximation and decomposition",
  *IEEE Power & Energy Society General Meeting*, 2018.
- E. Litvinov, T. Zheng, G. Rosenwald and P. Shamsollahi, "Marginal loss
  modeling in LMP calculation", *IEEE Transactions on Power Systems* 19(2),
  2004.
- M. Ndrio, A. Winnicki and S. Bose, "Pricing economic dispatch with AC power
  flow via local multipliers and conic relaxation", *IEEE Transactions on
  Control of Network Systems* 11(3), 2024.
- A. Papavasiliou, "Analysis of distribution locational marginal prices",
  *IEEE Transactions on Smart Grid* 9(5), 2018,
  [doi:10.1109/TSG.2017.2673860](https://doi.org/10.1109/TSG.2017.2673860).
- W. Wang and N. Yu, "LMP decomposition with three-phase DCOPF for distribution
  system", *IEEE ISGT Asia*, 2016.
- A. Zabihi, L. Badesa and A. Hernández, "On the impact of voltage unbalance on
  distribution locational marginal prices", arXiv:2511.13971, 2025.

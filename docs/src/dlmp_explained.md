# [Marginal prices at electrical ports](@id dlmp-explained)

A locational marginal price tells us what one more unit of power costs the
system. In a single-phase or positive-sequence model, "one more unit at bus
*k*" is a complete question. In a multiconductor network it is not, because
power can be drawn between several pairs of conductors at the same bus. One
more kilowatt between phase b and neutral, one more kilowatt between phase b
and earth, and one more kilowatt spread evenly over three phases are different
withdrawals, so the same pricing principle gives them different prices.

A **port** names the two terminals across which power is withdrawn: two
terminals of one bus, or a terminal and earth. The ports in this note's
tables are **probes**. A probe asks for the marginal cost of an additional
withdrawal across a terminal pair. It adds no base demand and can be placed
across an existing load, such as a-n here, or across an unused port, such as
b-earth, where nothing on the feeder is connected.

We work on a two-bus feeder small enough to solve by hand. A balanced load,
where the multiconductor model and its single-phase equivalent agree, comes
first, followed by four variants of the same feeder, each built to isolate
one mechanism:

| Case | What we change | Ports we compare | What we see | Part of the price that carries it |
|---|---|---|---|---|
| [Baseline](@ref dlmp-case-baseline) | nothing: equal load on every phase | a-n, b-n, c-n | the single-phase price on every phase | energy and loss |
| [1](@ref dlmp-case-1) | load on phase a only | b-n and b-earth | a negative marginal loss with no reverse flow | loss |
| [2](@ref dlmp-case-2) | a 30 A neutral rating and an expensive local generator | a-n and b-n | a withdrawal on one phase relieves a conductor every phase shares | congestion |
| [3](@ref dlmp-case-3) | mutual reactance, plus PV held back by a voltage limit on phase b | a-n and c-n | one limit pushes two phases' prices in opposite directions | voltage |
| [4](@ref dlmp-case-4) | a floating neutral instead of mutual reactance, plus PV held back by a limit on b-n | a-n and c-n | load on phase a or on phase c pushes the limited b-n voltage up | voltage |

A model with one price per bus cannot tell apart the ports these cases
compare.

You will need [Optimal power flow](opf.md) and the
[buses & terminals primer](terminals_primer.md). The API, the report fields
and the rules for when a price is reported are in the
[Marginal prices reference](marginal_prices.md). Every number below is
computed live when the documentation is built, and
`test/marginal_price_mechanism_tests.jl` checks each case against evidence
that does not read the engine's duals: exact closed forms for the baseline
and Cases 1 and 2, and an independently written JuMP model with explicit
power rows for Cases 3 and 4.

```@raw html
<a id="What-a-price-refers-to"></a>
```

## What a price is

### The perturbation

Take a locally optimal OPF solution with optimal cost ``J^\star`` (currency
per hour). Pick a port from terminal ``x`` to terminal ``y``; a positive
probe current leaves the network at ``x`` and returns at ``y``, and the
probe absorbs power across the pair. Add a small withdrawal of delivered
power across that port, ``dP`` in kW and ``dQ`` in kvar, and solve again
without leaving the local solution. The port's active and reactive prices ``\pi_P`` and
``\pi_Q`` are the coefficients in

```math
dJ^\star = \pi_P\, dP + \pi_Q\, dQ .
```

A customer at a fixed power factor draws ``dQ = \tan\varphi\, dP`` and so
pays ``\pi_P + \pi_Q \tan\varphi`` per kWh. For a voltage-dependent (ZIP)
load, raising nominal demand changes delivered power by a factor that depends
on the solved voltage; the reference page gives that
[nominal-demand price](marginal_prices.md#Delivered-power-and-nominal-demand).

Because the OPF is nonconvex, these prices belong to the local optimum we
found, and another local optimum would have its own. Ndrio, Winnicki and
Bose (2024) show that prices built from local multipliers still support the
dispatch as an equilibrium, although revenue adequacy then needs a sufficient
condition. The derivative also assumes the solution is regular. A change of
active set, a limit starting or stopping to bind, can leave the optimal cost
without a derivative; [Appendix B](@ref dlmp-kinks) shows an example and what
the reported number means there.

### The port price

The OPF writes Kirchhoff's current law in currents, so its dual ``\mu_k`` at
terminal ``k`` prices current, in currency per hour per ampere (the unit of
`node_duals` in the report). Drawing ``dP + j\,dQ`` (kW, kvar) across a port
from ``x`` to ``y`` at the solved port voltage ``U_x - U_y`` (volts) takes
the current

```math
dI = 1000\,\frac{\text{W}}{\text{kW}} \times
\left(\frac{dP + j\,dQ}{U_x - U_y}\right)^{*} \quad \text{(amperes)}
```

out of ``x`` and returns it into ``y``. The optimal cost changes by
``\mathrm{Re}\left((\mu_x - \mu_y)^* \, dI\right)``, and collecting the
factors of ``dP`` and ``dQ`` gives the price in currency per kWh and per
kvarh:

```math
\pi_P + j\,\pi_Q = 1000\,\frac{\text{W}}{\text{kW}} \times
\left(\frac{\mu_x - \mu_y}{U_x - U_y}\right)^{*}.
```

The ratio on its own is in currency per watt-hour, so a price recomputed from
the exported duals without the factor 1000 comes out a thousand times too
small.

![Four terminals a, b, c and n of one bus above an earth line, each with its voltage and its nodal price. Colored links mark the ports a-n, a-b and a-earth; each port price follows from the two nodal prices and the two voltages it joins.](assets/prices/ports.svg)

The same formula covers every port: phase to neutral, phase to earth (where
``\mu = 0`` and ``U = 0``) and phase to phase. A price to earth exists only
where the model gives the withdrawal a way back through earth. In an unearthed
delta island there is none: only prices between two of its terminals are
defined, and the report marks a port to earth
[`indeterminate`](@ref price-floating-zones). Port prices do not add up,
because each port divides by its own voltage, so the a-b price is not the a-n
price minus the b-n price. A port with a small voltage divides a small
difference of duals by a small number, and the report marks it
`indeterminate` when its voltage is below `min_port_voltage` times the
largest terminal voltage at its bus. Neutral-to-earth ports usually fall below that threshold;
one with a large enough neutral voltage is priced like any other port.

## Reading a price in parts

The price says what a withdrawal costs. The report can also say why, by
splitting the price into parts that add up to it exactly. The reference lists
[all the parts](marginal_prices.md#The-parts), including demand response,
device limits, unclassified limits, and an unsplit objective part for when
the energy split cannot be justified. In these feeder examples four parts
suffice:

- **energy**: the common source tariff, 0.30 per kWh;
- **loss**: the tariff times the extra network loss the withdrawal causes,
  which can be negative;
- **voltage**: the cost through binding voltage limits;
- **congestion**: the cost through binding current or power ratings.

The energy part stays at 0.30 even where a local generator sets the price. At
the a-n port in Case 2, loss and congestion bring the total to the local
generator's marginal cost of 1.20.

![Two columns. Left, the price: add dP + j dQ at one port, solve the OPF again, and read the change of the optimal cost. Right, the parts: add the same power with generators, IBRs and taps held, take the power-flow response, and value it as energy, loss, demand, voltage, congestion and device parts, which add up exactly to the price.](assets/prices/decomposition.svg)

The split answers a narrower question than the price does. To attribute the
cost, the decomposition holds the dispatch of generators, IBRs and taps where
the optimizer left it, lets the network respond to the withdrawal as a power
flow, and values that response at the tariff and at each binding limit's
multiplier. When the OPF re-solves for real, the dispatch moves too. The
total is the same either way, but the shares depend on what is held.
[Appendix A](@ref dlmp-decomposition) derives the split and lists the
conditions under which the energy and loss parts are separated.

## The test feeder

All cases use one feeder:

![A 230 V source with a grounded neutral feeds bus src. A four-wire line, resistance r per phase and r_n in the neutral, leads to bus b2, where a load connects phase a to the neutral. The neutral of b2 is grounded in Case 3 only.](assets/prices/feeder.svg)

An ideal 230 V three-phase source with an earthed
neutral sells energy at 0.30 per kWh. One four-conductor line with 0.1 Ω on
each phase and 0.1 Ω on the neutral runs to a load bus `b2`, whose neutral
floats unless a case earths it. We read prices at four ports of `b2`: a-n,
b-n, c-n and b-earth. The function `feeder()` builds the network, with
keyword arguments for the changes each case makes, and `prices()` solves the
OPF and prints each port's price with its parts.

!!! details "The code for `feeder()`, `generator()` and `prices()`"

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

```@raw html
<a id="Where-balanced-and-multiconductor-models-agree"></a>
```

## [Baseline: a balanced load](@id dlmp-case-baseline)

Put 10 kW on each phase to neutral. The three load currents are equal and
120° apart, so they sum to zero and the neutral carries no current. Each
phase then behaves like a single-phase two-bus feeder with loop resistance
0.1 Ω, and we expect every phase-to-neutral port to have that feeder's price,
the tariff times ``V/(2U - V)``, where ``V`` is the source voltage and ``U``
the load voltage. The neutral's resistance should not appear at all.

```@example dlmp
baseline = prices(feeder(; balanced=true));
nothing # hide
```

That is what we get: 0.30 of energy and 0.012 of loss on every phase. The
b-earth port happens to show the same price here, but it is a different
withdrawal, whose current returns through the earth instead of the
conductors; Case 1 separates the two.

The agreement holds on larger networks too. Papavasiliou (2018) prices a
15-bus single-phase radial network, and the package reproduces the published
price of real power at all 14 load buses to the last printed digit, with and
without a binding line limit. Building the same network as three mutually
coupled phases with the same positive-sequence impedance and balanced loads
gives that price on every phase-to-neutral port
(`test/marginal_price_oracle_tests.jl`). For a symmetric network at a
balanced operating point, the multiconductor model and its single-phase
equivalent ask the same question.

```@raw html
<a id="What-the-balanced-model-cannot-ask"></a>
<a id="D1:-the-return-path"></a>
```

## [Case 1: the return path](@id dlmp-case-1)

Now we put the 10 kW on phase a only. The neutral carries phase a's full
current back to the source, and a withdrawal on phase b has two possible
return paths: the neutral (port b-n) or the earth (port b-earth).

```@example dlmp
case1 = prices(feeder());
nothing # hide
```

The a-n price, 0.3256, is the two-bus price with loop resistance
``r + r_n``, since the load's own current returns through the neutral. The
b-n price, 0.2937, is below the tariff, with a negative loss part. A small
load on b-n draws a current that lags phase a's current by about 120°, so
adding it to the neutral current makes the neutral current shorter and the
neutral losses fall. Nothing flows back to the source on any phase. The
b-earth withdrawal returns through the earth, leaves the neutral current
alone, and to first order changes no losses, so its price is the tariff.

![Phasor triangle: the phase-a current I_a and a small current dI_b that lags it by 120 degrees add up to a neutral current shorter than I_a.](assets/prices/neutral_cancellation.svg)

The marginal loss of b-n has an exact closed form,
``2 r_n I\,\mathrm{Re}(1/U_{bn})/(1-\kappa)`` watts per watt, where ``I`` is
phase a's current and ``\kappa`` is the loop voltage drop divided by the load
voltage. The loss part is the tariff times this marginal loss. Away from the
loadability limit ``\kappa`` is well below 1, the marginal loss is about
``-r_n I/U``, and the price stays positive unless the neutral drops a voltage
comparable to the phase voltage.

The factor ``1/(1-\kappa)`` comes from the load on phase a, which draws
constant power. When a withdrawal on b-n moves the neutral, the a-n voltage
changes, the a-n load changes its current to keep its power, and that current
moves the neutral again. Near the loadability limit, ``\kappa \to 1`` and
this feedback makes a small neutral drop matter a great deal. With
``r = 0.1`` Ω, ``r_n = 0.001`` Ω and ``\kappa = 0.999``, the a-n load draws
about 131 kW, only 0.033 W below the most this loop can deliver. We take the
upper of the two power-flow solutions, but even that is far from nominal:
the load sees 115.06 V on a 230 V source. The neutral rises by only 1.14 V,
yet the b-n price is −1.19 per kWh at the 0.30 tariff.

A positive-sequence model would not see any of this. It spreads the 10 kW
evenly over the three phases, which is the baseline at a third of the load,
and prices that balanced point. The nearest question we can put to the
multiconductor model is the price of one more kilowatt split equally over
a-n, b-n and c-n, which is the average of the three port prices:

```@example dlmp
d1 = Dict(p.component_id => p.active_price
          for p in case1.port_prices if p.component_type == :probe)
increment = (d1["b2:a-n"] + d1["b2:b-n"] + d1["b2:c-n"]) / 3
spread = Dict(p.component_id => p.active_price for p in
    prices(feeder(; p=10_000.0 / 3, balanced=true)).port_prices
    if p.component_type == :probe)
(balanced_increment=round(increment; digits=6),
 positive_sequence=round(spread["b2:a-n"]; digits=6))
```

The two numbers differ slightly, and the difference is exact: one is a
balanced increment at an unbalanced operating point, the other the price at a
balanced operating point.

```@raw html
<a id="D2:-a-shared,-rated-conductor"></a>
```

## [Case 2: a rated neutral](@id dlmp-case-2)

Some low-voltage cables have a neutral of reduced cross-section. We give the
neutral a 30 A rating, below the current the phase-a load would draw, and add
a local generator on a-n that costs 1.20 per kWh, four times the tariff. The
generator is dispatched only to keep the neutral within its rating, so we
expect the neutral rating to show up in the congestion parts.

```@example dlmp
case2 = prices(feeder(; neutral_rating=30.0, generator=generator(["a", "n"], 1.20)));
nothing # hide
```

On a-n the generator is the marginal unit and the price is its cost, 1.20.
The b-n price is −0.1339. A kilowatt drawn on b-n shortens the neutral
current by the same phasor cancellation as in Case 1, so the expensive
generator can back off, and the congestion part (−0.4299) carries that
saving. The b-earth withdrawal does not touch the neutral and pays the
tariff.

The derivative of the optimal cost again has an exact closed form. With
small voltage drops it reduces to ``\pi_{bn} \approx 1.5\,c - c_g/2``, for
tariff ``c`` and generator cost ``c_g``, which turns negative above
``c_g = 3c``; the exact crossover on this feeder is ``c_g/c \approx 3.08``.
The negative price comes from phasors cancelling in one conductor that every
phase shares and that has its own rating; the feeder is radial, and no power
flows around a loop.

```@raw html
<a id="D3:-the-phase-of-withdrawal-against-one-binding-limit"></a>
```

## [Case 3: mutual reactance and a voltage limit](@id dlmp-case-3)

We earth the neutral at the load bus, so that it no longer shifts, and give
the phases a self reactance of 0.3 Ω and a mutual reactance of 0.15 Ω. With
20 kW on phase a alone, phase b rises above the source voltage and phase c
falls:

```@example dlmp
nolimit = prices(feeder(; xs=0.3, xm=0.15, p=20_000.0, earthed_neutral=true))
[p.component_id => round(p.voltage; digits=1)
 for p in nolimit.port_prices if p.component_type == :probe]
```

The reason is the mutual term. A current ``I_a`` changes phase b's voltage
by ``-Z_{ba} I_a``. With ``I_a`` roughly in phase with ``U_a`` and a reactive
mutual impedance, that change lengthens phase b's voltage and shortens phase
c's (left panel):

![Two phasor diagrams. Left, mutual reactance with an earthed neutral: U_b gets longer and U_c shorter. Right, a floating neutral moves toward phase a: U_an gets shorter, U_bn and U_cn longer.](assets/prices/cross_phase.svg)

*Both panels: 20 kW on phase a; gray is the voltage before the load, and the
labels say which magnitudes rise and which fall. Left, neutral grounded at b2:
the phase voltages are measured from earth, and the current on phase a adds
``-jX_m I_a`` to phases b and c. Right, floating neutral: the phase voltages
are measured from the neutral point, which the load moves by ``r_n I_a``.*

Next we add free PV on phase b and a 245 V upper limit on that phase. The PV
has to be curtailed to respect the limit, so any withdrawal that moves phase
b's voltage should now carry a voltage part.

```@example dlmp
case3 = prices(feeder(; xs=0.3, xm=0.15, p=20_000.0, earthed_neutral=true,
                      generator=generator(["b", "n"], 0.0),
                      load_bus=Dict{String,Any}("v_max" => [1e4, 245.0, 1e4])));
nothing # hide
```

The a-n price, 0.9306, is far above the tariff because of its voltage part
(0.6052): more load on phase a raises phase b further and costs PV output.
The c-n price, −0.2706, is negative, although phase c has no limit, no
generator and no reverse flow. Load on phase c pulls phase b down through the
mutual reactance and lets more free PV in. The b-n price is the PV's cost,
zero, since the PV is the marginal unit on that phase.

These voltage changes are the held-dispatch response that the decomposition
uses: the PV output stays fixed while the withdrawal grows. When the OPF
re-optimizes with the limit still binding, the PV is redispatched and phase b
stays at 245 V; the voltage part values the held-dispatch voltage change at
the limit's multiplier.

A single-phase model can also see extra load raise a voltage. On a lossless
two-bus feeder at zero reactive power, the receiving voltage depends on the
square of the transfer, so extra withdrawal at an exporting bus raises its
voltage. What it has no way to represent is two ports at one bus with
opposite sensitivities to the same limit.

```@raw html
<a id="D4:-the-same-through-the-neutral"></a>
```

## [Case 4: a floating neutral and a voltage limit](@id dlmp-case-4)

The same coupling appears without any mutual impedance. We go back to the
purely resistive line with a floating neutral and put 20 kW on phase a. The
neutral at the load bus rises by ``r_n I_a``, which shortens a-n and
lengthens b-n and c-n (right panel of the figure above), so the b-n voltage
exceeds the source voltage. We add free PV on b-n with a phase-to-neutral
limit of 245 V.

```@example dlmp
case4 = prices(feeder(; p=20_000.0, generator=generator(["b", "n"], 0.0),
                      load_bus=Dict{String,Any}("vpn_max" => [1e4, 245.0, 1e4])));
nothing # hide
```

The a-n price has a positive voltage part (0.0888), because load on the heavy
phase lifts the neutral further and pushes b-n up. The c-n price has one as
well (0.0523): a current on phase c pulls the neutral towards phase c, away
from phase b, which also lengthens b-n. Unlike Case 3, both phases push the
same way here. The b-n price is again the PV's cost, zero.

The table collects the comparisons from the solves above, with the part of
the price that sets the two ports apart. Cases 3 and 4 differ exactly there:
mutual reactance gives the two phases voltage parts of opposite sign, the
neutral shift gives them the same sign.

```@example dlmp
using Markdown # hide
probe(r, port) = only(p for p in r.port_prices # hide
    if p.component_type == :probe && p.component_id == "b2:" * port) # hide
num(x) = (round(x; digits=4) < 0 ? "−" : "") * string(abs(round(x; digits=4))) # hide
signed(x) = round(x; digits=4) == 0 ? "0.0" : (x < 0 ? "−" : "+") * string(abs(round(x; digits=4))) # hide
rows = ["| Case | Port pair | Active prices [currency/kWh] | Decisive component |", # hide
        "|:--|:--|:--|:--|"] # hide
for (name, r, (x, y), k) in (("Baseline", baseline, ("a-n", "b-n"), :loss), # hide
                             ("Case 1", case1, ("b-n", "b-earth"), :loss), # hide
                             ("Case 2", case2, ("a-n", "b-n"), :congestion), # hide
                             ("Case 3", case3, ("a-n", "c-n"), :voltage), # hide
                             ("Case 4", case4, ("a-n", "c-n"), :voltage)) # hide
    px, py = probe(r, x), probe(r, y) # hide
    push!(rows, "| $name | $x / $y | $(num(px.active_price)) / " * # hide
        "$(num(py.active_price)) | $k: $(signed(real(px.components[k]))) / " * # hide
        "$(signed(real(py.components[k]))) |") # hide
end # hide
Markdown.parse(join(rows, "\n")) # hide
```

## Where mutual impedance and the neutral enter

### Losses

For the series currents ``\mathbf{I}`` of a line with impedance matrix
``\mathbf{Z} = \mathbf{R} + j\mathbf{X}``,

```math
P_{\text{loss}} = \mathrm{Re}\left(\mathbf{I}^{H} \mathbf{Z} \mathbf{I}\right)
= \sum_{k} R_{kk} |I_k|^2 + \sum_{k \ne l} R_{kl}\,\mathrm{Re}\left(I_k^{*} I_l\right).
```

Only resistance dissipates, but the cross terms follow the cosine of the
angle between two currents and can be negative; that is Case 1's mechanism.
Whether a three-wire model keeps those terms depends on how it was derived
from the four-wire one. Kron reduction assumes the neutral voltage is zero at
both ends of each branch and gives
``\mathbf{Z}_{pp} - \mathbf{Z}_{pn}\mathbf{Z}_{nn}^{-1}\mathbf{Z}_{np}``; for
our diagonal line that is ``r\,\mathbf{I}_3``, and the neutral resistance
disappears. The phase-to-neutral transformation instead substitutes
``I_n = -\sum_\phi I_\phi`` and measures voltages from the neutral. The
phase impedance becomes ``\mathbf{T}\mathbf{Z}\mathbf{T}^\top`` with
``\mathbf{T} = [\mathbf{I}_3 \mid -\mathbf{1}]``, which for our line is
``r\,\mathbf{I}_3 + r_n \mathbf{1}\mathbf{1}^\top``; its off-diagonal
``r_n`` are exactly Case 1's cross terms.

That substitution is valid only when no current returns through the earth.
Geth, Heidari and Koirala (2022) derive the transformation in §2.3 and
compare it with Kron reduction in §2.6. Their sufficient conditions are one
ground per continuous neutral section, no conductor-to-earth shunts, and no
device injecting into earth. Case 1's b-earth withdrawal breaks the last one,
which is why its price differs from the b-n price.

### Voltages

Mutual reactance dissipates nothing, but it moves voltages from one phase to
another (Case 3). A floating neutral moves every phase-to-neutral voltage at
once (Case 4). Wang and Yu (2016) attribute phase-to-phase price differences
in a three-phase DC-OPF to mutual coupling. [Appendix C](@ref dlmp-sequence-view)
explains why sequence impedances alone cannot predict these effects.

```@raw html
<a id="How-this-relates-to-single-phase-AC-prices"></a>
```

## How the cases relate to earlier work

Losses, reactive prices, binding voltage limits and negative congestion parts
all occur in single-phase AC models already, and Papavasiliou (2018)
analyzes each of them. Hanif et al. (2018) decompose multiphase prices with
wye and delta connections on a linearized model. The port price here is
exact and local for the solved nonlinear multiconductor model. What a
single-phase model lacks is the degree of freedom the cases turn on: with
one price per bus it cannot distinguish b-n from b-earth, or a-n from c-n.

Published studies report different outcomes for negative prices, under
different models. Zabihi, Badesa and Hernández (2026) study an objective
with a voltage-unbalance penalty and report negative prices on the
least-loaded phase. Edmonds et al. (2020) report that in their case studies
active-power prices did not become highly negative, while reactive-power
prices did. Neither establishes how often negative active prices occur across
feeders. Cases 2 and 3 show negative active prices under a binding physical
limit with no unbalance penalty in the objective; in Case 1 the loss part
alone does so only near the loadability limit.

## Reading a report

When you read a price report from your own network, keep these points in
mind.

- The status `:assessed` means the implemented checks passed. It does not
  guarantee that the price is a two-sided derivative; see
  [Appendix B](@ref dlmp-kinks). A vanishing
  multiplier on an active limit raises a warning, which can also accompany a
  well-defined price
  ([When prices are not reported](marginal_prices.md#When-prices-are-not-reported)).
- Check that settlement is complete before reading the surplus. `settlement`
  sums the assessed device ports, and a device port below `min_port_voltage`
  carries a `W.PRICE.PORT_VOLTAGE_TOO_SMALL` Finding. If such a port carries
  power, its payment is missing from the totals, the settlement is marked
  `incomplete` with `W.PRICE.SETTLEMENT_INCOMPLETE`, and the surplus can look
  negative for that reason alone. Once every device payment is counted, a
  negative surplus is an economic result, which a nonconvex model does not
  rule out.
- A different local optimum gives different prices; see
  [Is the local optimum global?](tutorial_global_bounds.md).
- The parts move with what is held. An inverter on a volt-var curve, for
  example, keeps following the voltage during the held response.
- The unit follows the objective. Under a loss objective the "prices" are
  marginal loss factors, in watts of loss per kilowatt delivered.

## What this note does not show

We have not measured how large or common these effects are on real feeders.
That needs a real feeder priced for phase-specific and for balanced
withdrawals, and a comparison with what a positive-sequence model reports.

A neutral earthed at several points closes loops through the earth. Whether
that produces meshed-network price effects on real feeders is not tested
here.

A wye-delta or delta-wye transformer maps one low-voltage phase-to-neutral
load onto two medium-voltage phases. None of the cases includes one.

## [Appendix A: how the decomposition is computed](@id dlmp-decomposition)

At a stationary point of the minimization,

```math
\nabla f = J_h^\top \lambda + J_g^\top \eta + z,
```

where ``h`` are the equality rows (KCL among them) with multipliers
``\lambda``, ``g`` the inequality rows with multipliers ``\eta``, and ``z``
the bound multipliers. Rearranged, the equality multipliers balance
``J_h^\top \lambda = \nabla f + \sum_g r_g``: the objective gradient plus one
term for each group ``g`` of active limits,

```math
r_g = -J_g^\top \eta_g - z_g ,
```

with ``\eta_g`` and ``z_g`` the row and bound multipliers of that group.
These terms use the rows as the model writes them. An upper voltage limit,
for example, is the row ``|U|^2 \le U_{\max}^2``, so its raw multiplier
``\eta`` contributes ``-2\eta |U|\, d|U|`` along a response ``dx``, not
``\eta\, d|U|``, and reproducing a voltage part from a solver dual needs
that factor of ``2|U|``.

To attribute the sources, we remove the fixed variables and stack the
equality Jacobian with the gradients of the held quantities (generator and
IBR powers, free taps):

```math
A = \begin{bmatrix} J_h \\ C \end{bmatrix}.
```

The held response to a current withdrawal ``e`` at a KCL row solves
``A\,dx = e``. For each source we solve the transposed system
``A^\top y_g = r_g``, and then

```math
r_g^\top dx = y_g^\top A\, dx = y_g^\top e ,
```

so the part of the KCL dual owed to source ``g`` is ``y_g`` read at that row.
One factorization of ``A`` serves every source and every port. The identity
also gives a circuit reading: the KCL duals solve a linear adjoint network
driven by the objective and by each binding limit. Baker and
Gangammanavar (2024) prove that prices obey circuit laws in DC-OPF, with
binding line limits acting as sources; carrying the picture over to AC is our
interpretation, not their result.

The parts depend on the holds. ``C`` is a choice, and holding something else
shares the same total differently, just as the energy, loss and congestion
parts of transmission LMPs move with the reference bus (Litvinov et al. 2004;
Cheng and Overbye 2006). The total price, by contrast, does not depend on the
decomposition. It comes straight from the duals, so if ``A`` is singular the
decomposition is reported `indeterminate` while the price is still available.

The objective part is split into energy, loss and demand only when three
conditions hold: the solved objective is the generation cost itself,
every voltage source has a common tariff in physical units, and the inventory
closes. The inventory closes when, at each node (a terminal near earth
included), the objective part equals the tariff plus the loss and demand
shares. Otherwise the objective part is reported whole as `:objective`. A
consumption the inventory does not list, such as a current added with
`add_terminal_injection!`, therefore stops the split from being made instead
of ending up in `:energy`.
[Decomposing a price](marginal_prices.md#Decomposing-a-price) lists the held
quantities and the parts.

## [Appendix B: kinks and what `:assessed` covers](@id dlmp-kinks)

Take one lossless bus with a generator at 0.10 per kWh capped at exactly the
load, and behind it a source at 0.30 per kWh that cannot export
(`p_min = 0`). One more unit of load has to come from the source, so the
optimal cost rises at 0.30 per kWh; one unit less is taken off the
generator, so it falls at 0.10 per kWh. Those two directional prices are the
precise statement: the optimal cost has no derivative at this load. If the
source could absorb surplus power at 0.30, the generator would stay at its
cap on both sides and there would be no kink.

The port formula still returns a number, the multiplier the solver found, but
nothing singles that value out: another solver or formulation could return
another value between 0.10 and 0.30, and the test checks only that the
reported price lies in that interval. Because
this dispatch problem is convex, every value in the interval is a supporting
price. A nonconvex AC OPF need not have a supporting line at a kink at all,
so outside convex examples like this one the number is best read as one
multiplier, not as a price that any withdrawal direction would see.

The report's status `:assessed` means the implemented checks passed: a
locally optimal status, available duals, no vanishing multiplier on an active
limit within tolerance, no blocking differentiability annotation, and
agreeing self checks. It does not prove that the price is a two-sided
derivative. Before reading it as one, check the active set or re-solve with
the withdrawal nudged both ways.

```@raw html
<a id="The-sequence-view"></a>
```

## [Appendix C: the sequence view](@id dlmp-sequence-view)

Take a three-wire phase impedance matrix with equal self entries ``Z_s`` and
equal mutual entries ``Z_m``. Its sequence impedances are ``Z_1 = Z_s - Z_m``
and ``Z_0 = Z_s + 2Z_m``, and

```math
Z_s = \frac{2 Z_1 + Z_0}{3} = Z_1 + \frac{Z_0 - Z_1}{3}.
```

For our line the phase-to-neutral transformation gives ``Z_s = r + r_n``,
``Z_m = r_n``, ``Z_1 = r`` and ``Z_0 = r + 3r_n``, while the Kron-reduced
matrix has ``Z_m = 0``. This compares impedances, though, not marginal losses
at an operating point, which also depend on the currents already flowing.
Case 1 shows the difference: its b-n withdrawal sees ``Z_s > Z_1``, yet its
marginal loss is negative because of phase a's existing neutral current.

## References

- K. Baker and H. Gangammanavar, "Locational marginal prices obey DC circuit
  laws", arXiv:2403.19032, 2024.
- X. Cheng and T. J. Overbye, "An energy reference bus independent LMP
  decomposition algorithm", *IEEE Transactions on Power Systems* 21(3), 2006.
- L. Edmonds, M. N. Faqiry, H. Wu and A. Palani, "Three-phase distribution
  locational marginal pricing to manage unbalanced variable renewable
  energy", TechRxiv preprint, 2020,
  [doi:10.36227/techrxiv.11419221.v1](https://doi.org/10.36227/techrxiv.11419221.v1).
- F. Geth, R. Heidari and A. Koirala, "Computational analysis of impedance
  transformations for four-wire power networks with sparse neutral grounding",
  *ACM e-Energy* 2022, arXiv:2206.07274.
- S. Hanif, M. Barati, A. Kargarian, H. B. Gooi and T. Hamacher, "Multiphase
  distribution locational marginal prices: approximation and decomposition",
  *IEEE Power & Energy Society General Meeting*, 2018.
- E. Litvinov, T. Zheng, G. Rosenwald and P. Shamsollahi, "Marginal loss
  modeling in LMP calculation", *IEEE Transactions on Power Systems*
  19(2), 2004.
- M. Ndrio, A. Winnicki and S. Bose, "Pricing economic dispatch with AC power
  flow via local multipliers and conic relaxation", *IEEE Transactions on
  Control of Network Systems* 11(3), 2024.
- A. Papavasiliou, "Analysis of distribution locational marginal prices",
  *IEEE Transactions on Smart Grid* 9(5), 2018,
  [doi:10.1109/TSG.2017.2673860](https://doi.org/10.1109/TSG.2017.2673860).
- W. Wang and N. Yu, "LMP decomposition with three-phase DCOPF for distribution
  system", *IEEE ISGT Asia*, 2016.
- A. Zabihi, L. Badesa and A. Hernández, "On the impact of voltage unbalance on
  distribution locational marginal prices", *International Journal of
  Electrical Power & Energy Systems* 177, article 111808, 2026,
  [doi:10.1016/j.ijepes.2026.111808](https://doi.org/10.1016/j.ijepes.2026.111808).

# [Why distribution transformers differ](@id transformer-types-explained)

A case arrives with a 315 kVA transformer and no impedance. What should the
impedance be? The answer depends on where the network is: on the
low-voltage system the transformer supplies, on what its utility specifies,
and on what the energy regulation of its country requires. This page explains
those three influences for engineers who fill or check transformer data, and
for researchers who want to know how far a
[reference unit](transformer_unit_reference.md) can stand in for an installed
one. The [how-to guide](@ref howto-transformer-units) shows the steps; this
page gives the reasons.

!!! note "Prerequisites"
    The examples use only BMOPFTools and the data file it ships
    (`data/transformer_types.toml`); no solver is needed.

## Supply systems and unit types

A distribution transformer is built for the low-voltage system behind it, and
the three common systems need three different units:

![Three supply systems: a three-phase delta-wye unit supplying a four-wire 230/400 V network; a single-phase center-tapped unit supplying 120/240 V split-phase service; a single-wire earth return isolating unit whose primary current returns through earth](assets/transformer_units/supply_systems.svg)

- **Three-phase four-wire, nominally 230/400 V** (Europe, the United Kingdom,
  Australia). A delta-wye unit with its LV star point earthed. Its vector
  group, the IEC symbol for the winding connections and their phase shift, is
  usually Dyn11: delta primary, wye secondary with the neutral brought out,
  secondary voltages leading by 30° (regional Western Australia uses Dyn1).
  The rated secondary voltage is above the nominal one, to cover the drop in
  the network: 400 V on the continental units of the library, 415 V in
  Western Australia and 433 V in Queensland and the United Kingdom. In
  BMOPFTools the unit is a `delta_wye` transformer.
- **Split-phase, 120/240 V** (North America). A single-phase unit whose
  secondary is center-tapped: two 120 V legs in series, the center tap
  earthed and carried as the neutral. It is a `center_tap` transformer.
- **Single-wire earth return (SWER)** (rural Australia and New Zealand). An
  isolating transformer takes one SWER line from two phases of the
  three-phase network, and distribution transformers along the line feed
  their primary current back through earth. The isolating unit is a
  `single_phase` transformer whose primary is connected phase to phase. The
  [SWER case study](tutorial_swer.md) works with such a feeder.

The vector group, the voltages and the subtype follow from the system, so the
library matches a transformer to units of the same subtype and voltages
before it compares anything else. What remains to choose is the impedance and
the losses.

## Impedance, fault current and voltage drop

The short-circuit impedance ``u_k`` is the voltage, per unit of rated
voltage, that drives rated current through the unit with its secondary
shorted; a test report calls it `%Z`
([From test report to transformer model](tutorial_transformer_tests.md)). It
sets two quantities that pull in opposite directions. With an infinitely strong
supply, the current of a bolted fault (a short circuit of zero impedance) at
the LV terminals is the rated
current divided by the impedance, so a low impedance means a high fault
current that the LV fuses and cables must withstand:

```math
I_{\mathrm{sc}} = \frac{I_r}{u_k}, \qquad I_r = \frac{S_r}{\sqrt{3}\,V_{\mathrm{LL}}}.
```

Here ``I_r`` is the rated current in A, ``S_r`` the rated power in VA and
``V_{\mathrm{LL}}`` the rated line-to-line voltage in V (for a single-phase
unit, ``I_r = S_r / V``). A high impedance, on the other hand, means a larger
voltage drop under load. To first order, the drop at rated current and power
factor ``\cos\varphi`` is

```math
\Delta V \approx r \cos\varphi + x \sin\varphi ,
```

with ``r`` and ``x`` the per-unit resistance and reactance. The Queensland
315 kVA unit and the North American 25 kVA pole-mounted unit show the two
ends of the trade-off:

```@example types
using BMOPFTools

function tradeoff(id, v_ll, phases)
    u = transformer_unit(id)
    i_r = phases == 3 ? u.s_rating_VA / (sqrt(3) * v_ll) : u.s_rating_VA / v_ll
    i_sc = i_r / u.uk_pu
    cosφ = 0.9; sinφ = sqrt(1 - cosφ^2)
    approx = u.r_pu * cosφ + u.x_pu * sinφ
    # The exact drop: the sending voltage that delivers rated current at
    # 1 per unit and power factor 0.9 through the series impedance.
    exact = abs(1 + complex(cosφ, -sinφ) * complex(u.r_pu, u.x_pu)) - 1
    println(rpad(id, 30), "uk ", round(100u.uk_pu; digits = 2), " %   fault ",
            round(i_sc / 1e3; digits = 1), " kA   drop ", round(100approx; digits = 2),
            " % (exact ", round(100exact; digits = 2), " %)")
    (; i_sc, approx, exact)
end
q = tradeoff("AU-QLD-3P-Dyn11-433V-315kVA", 433, 3)
n = tradeoff("NA-1P-CT-OH-120-240V-25kVA", 240, 1)
@assert 10.4e3 < q.i_sc < 10.6e3 && 7.3e3 < n.i_sc < 7.5e3                 # hide
@assert abs(q.approx - q.exact) < 1e-3 && abs(n.approx - n.exact) < 1e-3   # hide
nothing # hide
```

The first-order drop agrees with the exact one within 0.1 % on both units
(the block asserts it). A 4 % impedance on the 315 kVA unit already gives a
fault current above 10 kA at the terminals, and a lower impedance would raise
it further. The 25 kVA unit is small enough that its fault current stays near
7 kA even at 1.4 %, so North American utilities buy single-phase units with
impedances below 2 % and keep the voltage drop small. IEC 60076-5 lists a
recognized minimum impedance that rises with rating, from 4 % up to 630 kVA
([ref. 64](references.md#refs)): the value a unit's short-circuit withstand is designed for when
the purchaser specifies nothing else. It is not a limit. The Queensland and
Western Australian 25 kVA units (3.3 %) and the Electricity North West units
of 800 and 1000 kVA (4.75 %) sit below it. The
[impedance chart](transformer_unit_reference.md) shows each series against
that minimum.

The choice is the utility's. Electricity North West
specifies 4.75 % for every rating from 25 to 1000 kVA ([ref. 95](references.md#refs)), Energex
publishes a ladder from 3.3 % to 6.25 % ([ref. 96](references.md#refs)), and the EU regulation does
not specify an impedance at all ([ref. 92](references.md#refs)). Two networks with the same rating and the same voltages can
therefore have units whose impedances differ by a fifth.

## Regulated losses, unregulated impedance

A transformer's losses cost energy every hour it is energized, over a life of
decades, and its owner does not always pay for them. Energy regulation
therefore sets them: the European Union by maximum no-load and load losses
for each rating (Regulation 548/2014, two tiers; [ref. 92](references.md#refs)), the United States
by a minimum efficiency at half load (10 CFR 431.196; [ref. 93](references.md#refs)), and Australia
by a minimum efficiency at half load (the GEMS Determination referencing
AS 2374.1.2; [ref. 94](references.md#refs), its Table 1 reproduced in
[ref. 98](references.md#refs)). Impedance, by
contrast, is a system-design choice with no direct energy cost, so no
regulation in the library fixes it.

Two consequences follow for a reference unit. Its losses come from the
regulation of its own region: the EU and UK units carry the loss limits the
regulation prints, the North American and Australian units the total loss at
half load that the regulated efficiency implies. In both cases they are the
largest losses the regulation permits: a reference unit is the least efficient unit a utility may buy, not
the average of an installed fleet, which contains older units with higher
losses and newer ones with lower. Its impedance is firm only where a utility
specification states it; elsewhere it is a labeled assumption, recorded as
such in the unit's `provenance`. An efficiency at half load fixes only the
total loss ``P_0 + P_k/4``, so for the North American and Australian units
the split between no-load and load loss, and the X/R that follows from it, is
a labeled assumption: one third for North America, and the ratio of the EU
Tier 1 limits at the same rating for Australia (assumption
`au_losses_meps_half_load` on the
[reference page](@ref transformer-unit-reference)).

A load loss also depends on the winding temperature it is stated at. The EU
and UK units state it at 75 °C, the reference temperature of IEC 60076-1
([ref. 62](references.md#refs)). The North American losses follow from an efficiency that
10 CFR 431 defines at 55 °C and half load, so their resistance is that of a
cooler winding, lower than the same unit's at 75 °C by the temperature
coefficient of its conductor. The reference temperature of the Australian
efficiencies is set in AS 2374.1.2 itself, which the library has not read.

## X/R ratio and rating

The ratio of reactance to resistance decides how the voltage drop depends on
the power factor, and it changes with size. The per-unit resistance is the
load loss over the rating, ``r = P_k / S_r``, and the regulations allow load
losses that grow more slowly than the rating. With the impedance fixed by the
specification, the reactance ``x = \sqrt{u_k^2 - r^2}`` is then nearly
constant while ``r`` falls, so X/R rises:

```@example types
for series in ("EU-548-T1", "EU-548-T2")
    us = sort(transformer_unit.(transformer_units(series = series)); by = u -> u.s_rating_VA)
    println(rpad(series, 11), join(["$(round(Int, u.s_rating_VA / 1e3)) kVA: " *
            "$(round(u.x_pu / u.r_pu; digits = 1))" for u in us[[1, 3, 7, 9, 15]]], "   "))
end
t1 = sort(transformer_unit.(transformer_units(series = "EU-548-T1")); by = u -> u.s_rating_VA) # hide
t2 = sort(transformer_unit.(transformer_units(series = "EU-548-T2")); by = u -> u.s_rating_VA) # hide
@assert all(t2[k].x_pu / t2[k].r_pu > t1[k].x_pu / t1[k].r_pu for k in eachindex(t1))       # hide
@assert t1[end].x_pu / t1[end].r_pu > 10 * t1[1].x_pu / t1[1].r_pu                           # hide
# OpenDSS's defaults: xhl = 7 % and %r = 0.2 on each of two windings.
xr_default = 7 / (2 * 0.2)
xr_library = maximum(u.x_pu / u.r_pu for u in transformer_unit.(transformer_units()) if u.r_pu !== nothing)
println("OpenDSS default X/R ", xr_default, "; largest in the library ", round(xr_library; digits = 1))
@assert xr_default > 2 * xr_library  # hide
nothing # hide
```

Over the EU range X/R grows more than tenfold, from below 1 at 25 kVA. Tier 2
allows lower load losses than Tier 1 at every rating, so a Tier 2 unit has
the higher X/R (both assertions run in the block). The rise is not strictly
monotonic: where two neighboring ratings share an impedance and the loss
limit steps between them, X/R can dip slightly, as it does in Tier 1 between
1600 and 2000 kVA. The [X/R chart](transformer_unit_reference.md) shows every
series.

Small units therefore have a voltage drop dominated by resistance, nearly
independent of the reactive load, and large units one dominated by reactance.
A transformer that keeps OpenDSS's defaults has an X/R of 17.5 whatever its
rating, more than twice the largest X/R of any unit in the library (the last
lines of the block). On a small unit that makes the voltage drop respond to
reactive power far more than a real unit's would. [`analyze`](@ref) reports a
transformer that still carries those defaults as `I.PROV.DSS_DEFAULT_XFMR`
([Finding reference](findings.md)).

## Half-winding impedance of split-phase units

A split-phase unit has two short-circuit tests, and a full description needs
both. In the full-winding test the two legs are shorted together at their
outer terminals, so current flows through the whole 240 V secondary. In the
half-winding test one leg is shorted to the center tap and the other is open,
so current flows through half the secondary:

![The full-winding and half-winding short-circuit tests of a split-phase unit, and the leakage star of the model: a primary arm and two equal leg arms](assets/transformer_units/half_winding.svg)

The model represents the unit as a star of three leakage arms: ``z_H`` on the
primary and ``z_L`` on each leg, each on the base of its own winding voltage
(the [center-tap specification](spec/transformers/center_tap.md) gives the
equations).
On those bases the full-winding test measures ``z_H + z_L/2`` and the
half-winding test ``z_H + z_L``. One measured impedance fixes only the first
sum, so it does not determine the arms. Snohomish PUD publishes both values
for its units ([ref. 97](references.md#refs)):

```@example types
for id in ("NA-1P-CT-OH-120-240V-25kVA", "NA-1P-CT-PAD-120-240V-25kVA",
           "NA-1P-CT-OH-120-240V-167kVA")
    u = transformer_unit(id)
    println(rpad(id, 30), "full ", round(100u.uk_pu; digits = 2), " %   half ",
            round(100u.uk_half_pu; digits = 2), " %   half/full ",
            round(u.uk_half_pu / u.uk_pu; digits = 2))
end
@assert all(u -> 1.3 < u.uk_half_pu / u.uk_pu < 1.5,                          # hide
            transformer_unit.(transformer_units(series = "NA-1P-CT")))         # hide
nothing # hide
```

How the leakage divides between the arms depends on the winding arrangement.
In an interlaced secondary (the specification's "interleaved" half-windings),
where each leg is wound in two halves on either side of the primary,
Kersting's split ([ref. 5](references.md#refs)) gives a half-winding impedance of ``1.5r + j1.2x``.
A manufacturer's rule of thumb takes it as ``1.5r + j2.0x``; no utility
document or standard read for the library states that rule, so it is offered
only as a named convention. The relative error of each rule against the
published half-winding values:

```@example types
na = transformer_unit.(transformer_units(series = "NA-1P-CT"))
kersting = [abs(complex(1.5u.r_pu, 1.2u.x_pu)) / u.uk_half_pu - 1 for u in na]
other = [abs(complex(1.5u.r_pu, 2.0u.x_pu)) / u.uk_half_pu - 1 for u in na]
println("1.5r + j1.2x: ", round(100minimum(kersting); digits = 1), " % to ",
        round(100maximum(kersting); digits = 1), " %")
println("1.5r + j2.0x: ", round(100minimum(other); digits = 1), " % to ",
        round(100maximum(other); digits = 1), " %")
@assert -0.16 < minimum(kersting) && maximum(kersting) < 0.02 && minimum(other) > 0.24  # hide
nothing # hide
```

The half-winding impedance is 1.3 to 1.5 times the full-winding impedance on
every unit of the series.

The interlaced split comes within 16 % of every unit, mostly below, and the
rule of thumb overestimates every unit by a quarter or more, so neither
describes these units well. The snap pass therefore fits the split to the unit's own half-winding
value, keeping both rules' resistance split, and falls back to the interlaced
split when a unit gives none; the [`transformer_unit_parameters`](@ref)
docstring states all three rules.

## Limits of a reference unit

A reference unit is a real-looking unit of its region: one rating of a unit
that a utility specification, a utility publication or a regulation class
defines, with the source of every value. It can tell you:

- whether a transformer's data are plausible for its region, which is what
  the reference-unit check of [`analyze`](@ref) asks. An impedance outside
  the units' delivery tolerance is only listed, because another supplier's
  unit differs by that much; the check warns from a factor of 1.5 beyond it,
  where a wrong impedance base (off by √3, 3 or 4) is the usual cause
  ([Finding reference](findings.md));
- values to fill when a case has none, with a record of where they came from,
  which is what the snap pass of [`augment_case`](@ref) does.

It cannot tell you:

- the installed unit's values. Units of one rating and series built by
  different manufacturers differ within the delivery tolerances of
  IEC 60076-1: ±10 % on an impedance below 10 % and +15 % on each loss
  ([ref. 62](references.md#refs)).
- the installed fleet's losses. A reference unit sits at its regulation's
  limit; an older unit can have higher losses, and a unit bought to a
  utility's loss-capitalization formula lower ones.
- anything the sources do not state. A unit without a load loss has no X/R,
  and the library leaves it absent rather than guessing.

A study whose conclusion depends on which unit is installed should say so;
the reference units give the plausible range, not the answer.

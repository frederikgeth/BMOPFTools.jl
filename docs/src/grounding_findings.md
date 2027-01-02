# [Grounding and neutral findings explained](@id grounding-findings)

*What each grounding and neutral finding means electrically, and how to tell
a modeling error from a legitimate feature of the network.*

The findings on this page are the ones people most often ask about, because
they concern something a positive-sequence tool never shows: where the neutral
is, and what ties the network to earth. For the modeling background, read
[Ground, neutral and earth return](tutorial_grounding.md) first; this page is
about reading the profiler's output. Every block is executed when the
documentation is built, and the outcome each section describes is asserted, so
a change in the profiler that alters it fails the build.

The examples use the regional fixtures in `test/data/profiler_systems/`, named
after the IEC 60364 earthing systems. In a **TN** system the supply neutral is
earthed at the source and customer protective conductors connect back to it;
`eu_tn_four_wire` models this as one perfect ground at the transformer star
point. In a **TT** system each customer has its own electrode, connected to
the installation's exposed metalwork but not to the neutral, so the network
model looks the same as TN: the neutral is earthed at the source only. The
Australian and New Zealand **MEN** (multiple earthed neutral) practice, a form
of TN-C-S, bonds the neutral to earth at every customer installation as well
as at the transformer, so the neutral has many earth paths in parallel;
`au_men_four_wire` models them as finite electrodes (10 Ω at the transformer,
30 Ω at each customer). Modeled instead as perfect grounds at every bus, an
MEN neutral is held at zero volts everywhere, and
[`I.PROV.KRON_REDUCIBLE`](@ref kron-reducible-men) then fires for a
legitimate reason. An **IT** system is unearthed or earthed through a high
impedance; the `it_delta_island_*` fixtures cover it.

```@example grounding
using BMOPFTools

case(name) = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data",
                                  "profiler_systems", name * ".json"))
codes(report, prefixes...) = sort([f.code for f in report.findings
                                   if any(p -> occursin(p, f.code), prefixes)])
nothing # hide
```

## Two different questions

The profiler asks two separate questions, and they are easy to confuse.

1. **Does every island have a voltage reference?** An *island* is a set of
   buses joined by conductors; transformer windings separate islands. Every
   voltage in the model is measured to one common reference (earth). If nothing
   in an island is tied to that reference, its voltages can all shift by the
   same amount and still satisfy every equation: the problem has no unique
   answer. This is `E.INT.NO_VOLTAGE_REFERENCE`.
2. **Does every neutral conductor have a path to earth?** A neutral section is
   the set of buses joined by a *neutral* conductor. If it reaches no earth,
   the neutral's potential is undefined even when the phases are referenced
   some other way. This is `E.PROV.FLOATING_NEUTRAL` (or `W.` when nothing uses
   the neutral).

Both questions, and the conductor-group test below, read one body of evidence.
What counts as a tie to the reference:

| In the data | Counts as |
|---|---|
| `perfectly_grounded_terminals` on a bus | a zero-impedance tie |
| a `voltage_source` | pins each of its terminals, and the neutral of its bus |
| a `shunt` row with a nonzero sum (for example a one-terminal earth electrode) | a finite tie, for that terminal |
| a `WYE` or one-terminal `SINGLE_PHASE` load with no neutral in its map, on a phase with nonzero demand | a tie for that phase terminal: the solver writes the load against earth |
| a generator written the same way, with both P and Q fixed and not both zero | the same. A generator with a dispatch range is not a reference: a shift of its terminal voltages is absorbed by its output |
| line shunt admittance to earth (`G/B_from/to`, the line's capacitance), as the engine stamps it: from the linecode scaled by length, or from the line itself when it carries inline impedance; over the mapped conductors only | a finite tie at both ends |
| a transformer's `r_neutral_*` / `x_neutral_*` on a side with a neutral terminal | a finite tie at the winding's star point, or a perfect one when both are zero |

A delta-connected capacitor bank, whose admittance rows sum to zero, ties
phases to each other and not to earth, so it does not count.

A tie references only the conductors it reaches. Conductors form groups
through the elements that fix voltage differences between them:

- a line conductor, end to end;
- the terminals of one transformer winding;
- the two ends of a load, generator or IBR coil that can carry current. A
  zero-power load coil, or a generator coil whose bounds or ratings force zero
  current, ties nothing; for IBR coils see the note below;
- two shunt terminals with a nonzero admittance entry between them (listing a
  terminal in a shunt's map does not by itself connect it to anything);
- the terminal pairs a capacitor bank actually stamps.

Each group needs its own tie. An earth shunt on a neutral that is carried along a delta feeder,
with no winding or load between that neutral and the phases, leaves the phases
free to shift together; `E.INT.NO_VOLTAGE_REFERENCE` then names the floating
group (`detail["scope"] = "conductor_group"`), although the island as a whole
has a reference.

!!! note "When an IBR counts as a connection"
    An IBR coil ties its two terminals unless the constraints the solver
    stamps on it (P and Q bounds, power-factor rules, zero-base Volt-var or
    Volt-watt laws, DC-link balance) force its active and reactive power to
    zero at every voltage; voltage-dependent limits are never used to drop a
    coil. See `E.INT.NO_VOLTAGE_REFERENCE` in the
    [finding-code reference](findings.md#INT-—-structural-integrity).

## A floating neutral

Start from the European feeder, whose neutral is earthed at the transformer,
and remove that earth:

```@example grounding
net = case("eu_tn_four_wire")
delete!(net["bus"]["lv0"], "perfectly_grounded_terminals")
report = analyze(net)
println(codes(report, "FLOATING", "NO_VOLTAGE", "WYE_NEUTRAL"))
@assert codes(report, "FLOATING", "NO_VOLTAGE", "WYE_NEUTRAL") == ["E.INT.NO_VOLTAGE_REFERENCE", "E.PROV.FLOATING_NEUTRAL", "I.PROV.WYE_NEUTRAL_UNGROUNDED"] # hide
nothing # hide
```

Three findings, one cause. The neutral joins the LV buses but reaches no earth
(`E.PROV.FLOATING_NEUTRAL`); since it was the island's only tie to the
reference, the island has none either (`E.INT.NO_VOLTAGE_REFERENCE`); and the
INFO names the transformer star point where the earth is missing.

**When it is right:** always, for a solver. This case has no unique solution.

**The repair is one earth, and which kind is a modeling decision.** A real
electrode is not a perfect ground:

```@example grounding
net["shunt"] = Dict{String,Any}("electrode" => Dict{String,Any}(
    "bus" => "lv0", "terminal_map" => ["n"], "G_1_1" => 1 / 10.0, "B_1_1" => 0.0))
report = analyze(net)
println(codes(report, "FLOATING", "NO_VOLTAGE", "WYE_NEUTRAL"))
println(report.results[:provenance]["grounding"]["n_grounding_points"], " earthing point")
@assert isempty(codes(report, "FLOATING", "NO_VOLTAGE", "WYE_NEUTRAL")) # hide
nothing # hide
```

A 10 Ω electrode clears all three. In this case it is the only earth, so no
current can return through it: the star-point neutral sits at earth potential
and the neutral rises along the feeder by the drop of the neutral current, the
same solution as with a perfect ground. The choice matters once there is a
second earth path, such as customer multiple-earthed-neutral (MEN) bonds,
distributed electrodes, or a fault: a perfect ground then diverts return
current from the neutral conductor into earth that a real electrode would not
(see
[Ground, neutral and earth return](tutorial_grounding.md)). Use
`perfectly_grounded_terminals` only where zero neutral voltage is a fair
statement, such as a substation earth mat.

### The unused neutral

If a neutral section floats but no load or generator connects to it, nothing
depends on its potential, and the severity drops:

```@example grounding
net = case("eu_tn_four_wire")
delete!(net["bus"]["lv0"], "perfectly_grounded_terminals")
for l in values(net["load"])           # single-phase loads go phase-to-phase
    l["configuration"] == "SINGLE_PHASE" && (l["terminal_map"] = ["a", "b"])
end
delete!(net["load"], "shop")           # the wye shop uses the neutral: remove it
println(codes(analyze(net), "FLOATING", "NO_VOLTAGE"))
@assert codes(analyze(net), "FLOATING", "NO_VOLTAGE") == ["E.INT.NO_VOLTAGE_REFERENCE", "W.PROV.FLOATING_NEUTRAL"] # hide
nothing # hide
```

The neutral finding drops to `W.PROV.FLOATING_NEUTRAL`: latent rather than
active, because no device depends on the neutral's potential. The island
finding stays an error, because the island as a whole still has no tie to the
reference. The two questions are answered separately, and one earth answers
both.

## Earthing through an impedance at the transformer

Many MV systems earth the transformer star point through a resistor or an
arc-suppression coil, and some LV systems use an impedance too. In the data
that is `r_neutral_to` / `x_neutral_to` (or `_from`) on the transformer:

```@example grounding
net = case("eu_tn_four_wire")
delete!(net["bus"]["lv0"], "perfectly_grounded_terminals")
net["transformer"]["delta_wye"]["sub"]["r_neutral_to"] = 5.0     # a 5 Ω earthing resistor
report = analyze(net)
println(isempty(errors(report)) ? "no errors" : [f.code for f in errors(report)])
@assert isempty(errors(report)) # hide
nothing # hide
```

The star point is tied to earth through 5 Ω, so the island is referenced and
the neutral is not floating. The same field on a side that has no neutral
terminal (the delta side) is ignored by the network builders, so it is not
counted there.

!!! note "An earthing impedance on the source bus"
    A `voltage_source` pins the neutral of its own bus to zero volts. A shunt
    on that terminal then carries no current, and the profiler says so with
    `W.DOM.SHUNT_ON_GROUNDED`. To study an impedance-earthed supply, model the
    source behind a transformer and put the impedance on the transformer's
    star point, as above.

## An island with no reference

An unearthed delta secondary, or an isolated (unearthed) industrial IT system,
has no intentional tie to earth at all. (An IT system may instead be earthed
through a high impedance; model that impedance as a shunt.)

```@example grounding
bare = analyze(case("it_delta_island_unreferenced"))
finding = only(errors(bare))
println(finding.code)
println(finding.message)
@assert finding.code == "E.INT.NO_VOLTAGE_REFERENCE" # hide
nothing # hide
```

**When it is right:** when the model truly contains no path to earth. The
line-to-line voltages are defined; the position of the whole triangle relative
to earth is not. A power flow on this case returns *an* answer, and its
phase-to-earth voltages are an accident of the starting point.

**When the physical system is fine:** always, in the sense that such systems
operate every day. What ties them to earth is the capacitance of their
conductors. Put that in the data and the island is referenced:

```@example grounding
capacitive = case("it_delta_island_capacitive")
println("B to earth per meter: ", capacitive["linecode"]["cable"]["B_from_1_1"] * 2, " S/m")
println(isempty(errors(analyze(capacitive))) ? "no errors" : "errors")
@assert isempty(errors(analyze(capacitive))) # hide
nothing # hide
```

The finding is therefore not "this network is wrong" but "this model is
missing the thing that references it". If you do not have capacitance data, a
high-resistance shunt on each phase at one bus is the usual stand-in; state it
as an assumption.

## [A neutral tied to its source only through earth](@id earth-return-only)

A neutral section can have earths and still be wrong. In a multiple-earthed
system the neutral conductor is bonded to the star point of the transformer
that supplies it, and the electrodes along the feeder are in parallel with
that bond. If the bond is missing from the data, every ampere that returns on
the neutral has to leave it through an electrode and cross the earth to reach
the star point. The figure shows the two cases.

![Two feeders from an earthed transformer star point: on the left the neutral conductor is bonded to the star point and the return current flows back in the neutral; on the right the neutral is not bonded and is earthed only through electrodes, so the return current passes through earth](assets/earthing/neutral_earth_return.svg)

The block below takes the Australian MEN feeder and moves the transformer to
its own bus, `tx`, joined to `lv0` by a three-wire lead. The star point stays
perfectly grounded at `tx`, but the feeder neutral now starts at `lv0`, where
its only earth is the 10 Ω transformer electrode:

```@example grounding
net = case("au_men_four_wire")
net["bus"]["tx"] = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                                    "perfectly_grounded_terminals" => ["n"])
net["transformer"]["delta_wye"]["sub"]["bus_to"] = "tx"
net["line"]["lead"] = Dict{String,Any}("bus_from" => "tx", "bus_to" => "lv0",
    "terminal_map_from" => ["a", "b", "c"], "terminal_map_to" => ["a", "b", "c"],
    "length" => 1.0, "R_series_1_1" => 1e-3, "R_series_2_2" => 1e-3, "R_series_3_3" => 1e-3)
report = analyze(net)
println(codes(report, "NEUTRAL", "FLOATING", "NO_VOLTAGE"))
f = only(f for f in report.findings if f.code == "W.PROV.NEUTRAL_EARTH_RETURN_ONLY")
println(f.detail["buses"], ": ", f.detail["n_electrodes"], " electrodes, lowest ",
        round(f.detail["min_electrode_ohm"]; digits = 1), " Ω")
@assert codes(report, "NEUTRAL", "FLOATING", "NO_VOLTAGE") == ["W.PROV.NEUTRAL_EARTH_RETURN_ONLY"] # hide
@assert isempty(codes(analyze(case("au_men_four_wire")), "NEUTRAL_EARTH")) # hide
nothing # hide
```

The neutral is earthed, so it is not floating, and the island is referenced,
so the earlier findings stay silent. `W.PROV.NEUTRAL_EARTH_RETURN_ONLY` names
the section and its electrodes. The earthing table does not show the defect:

```@example grounding
for z in report.results[:provenance]["earthing_zones"]
    println(rpad(join(z["buses"], ","), 16), z["star_earthing"])
end
lv = only(z for z in report.results[:provenance]["earthing_zones"] if "lv0" in z["buses"]) # hide
@assert lv["star_earthing"] == "perfect" # hide
nothing # hide
```

The LV zone's star point reads `perfect`, which is true of the star point at
`tx`. The table reports how each zone's supply is referenced; whether the
neutral conductor reaches that reference is the finding's question.

Carry the neutral on the lead and the bond is restored:

```@example grounding
net["line"]["lead"]["terminal_map_from"] = ["a", "b", "c", "n"]
net["line"]["lead"]["terminal_map_to"] = ["a", "b", "c", "n"]
net["line"]["lead"]["R_series_4_4"] = 1e-3
println(codes(analyze(net), "NEUTRAL_EARTH"))
@assert isempty(codes(analyze(net), "NEUTRAL_EARTH")) # hide
nothing # hide
```

A tie counts as a bond when it holds the neutral at the reference: a perfect
ground on the neutral, the neutral of a voltage source's bus, the neutral of a
transformer winding that supplies the zone, or an earth tie small enough to
act as a perfect ground. The last test reuses the ratio of
`W.PROV.EARTH_NEAR_SOLID`: an electrode below
`provenance.earthing.near_solid_conductor_ratio` (5 %) of the neutral
conductor path it serves counts as a bond. That covers the 0.1 µΩ reactor that
OpenDSS decks use to write a solid ground, and it does not depend on the
voltage level.

**When it is right:** rarely in a multiple-earthed system, where the bond is
part of the design. The common legitimate cause is a study of a broken
neutral: the part of the feeder beyond the break really does return through
earth, and the finding marks it. A model that leaves out the bond at the
substation, or that brings a star point out on a terminal the feeder neutral
does not connect to, is a data error; the earth return then carries the whole
unbalance current and raises the neutral voltage at every customer.

The finding does not judge a section that touches a grounding bank or another
multi-terminal shunt, or a winding neutral with an internal impedance, because
those can carry a conductive return that the check cannot see. Nor does it
judge a zone with no identified supply.

## [The size of an earth tie](@id earth-tie-size)

The findings above ask whether a tie to earth exists. A further group asks
whether its size is plausible. An ohm value alone cannot answer that: the
same 10 Ω is an ordinary customer electrode, an ordinary low-voltage
transformer earth and an ordinary 11 kV neutral earthing resistor, and it
passes about fifty times more current at 12.7 kV to ground than at 230 V. The
profiler therefore compares each finite tie with something in the same case,
and the comparisons hold unchanged at 120 V, 230 V or medium voltage, for
single-phase, split-phase and three-phase systems.

### What is measured

The words follow the [data model conventions](@ref grounding-words): the
**ground reference** is the zero-voltage node of the model, earth is the soil,
and an **earth tie** is anything that connects one terminal to the ground
reference: a perfectly grounded terminal, a one-terminal shunt, a transformer
neutral impedance, or the neutral of a voltage-source bus, which the solver
holds at the reference. An earth tie often stands for a field electrode, such
as a rod or a substation earth grid, but it can also be a resistor, a reactor
or an assumption. Two groupings of the network are used. A **galvanic island**
is the part of the network that conductors connect; a transformer separates
two islands. A **conductor section** is one conductor followed through lines
and closed switches, for example the neutral of a low-voltage feeder.

![A neutral conductor with an electrode at the transformer and at two customers; the electrode at the second customer is compared with the conductor back to the first](assets/earthing/earth_tie_measures.svg)

`results[:provenance]["earth_points"]` holds one record per earth tie:

```@example grounding
points = analyze(case("au_men_four_wire")).results[:provenance]["earth_points"]["points"]
for p in points
    println(rpad(p["bus"], 4), rpad(p["role"], 12), rpad(p["regime"], 6),
            round(p["impedance_ohm"]; digits = 1), " Ω  ",
            round(p["nominal_tie_current_a"]; digits = 1), " A  ratio to conductor ",
            round(p["conductor_ratio"]; digits = 0))
end
@assert [p["role"] for p in points] == ["transformer", "customer", "customer"] # hide
@assert all(p -> p["regime"] == "multi" && p["conductor_ratio"] > 100, points) # hide
nothing # hide
```

Each record carries:

- the role, read from what is connected at the terminal: `source`,
  `transformer`, `customer` (a load, generator or IBR) or `network`;
- the regime, shown in the next figure;
- the nominal tie current: the nominal voltage to ground over the tie
  impedance. It is a scale for the tie, not a fault current or a
  prospective fault current, because it leaves out the source and line
  impedance. It is also given as a ratio to the rated current of the
  transformer that feeds the island;
- the conductor ratio: the tie impedance over the conductor path to the
  nearest other earth. Here the electrodes are several hundred times larger
  than the neutral beside them, so nearly all return current stays in the
  neutral.

![Three sketches: two electrodes on one conductor; two conductors with one electrode each, joined by a device; one conductor with one electrode](assets/earthing/earth_tie_regimes.svg)

A conductor section with several earths also carries an earth-return share:
the fraction of a unit return current, injected by the connected devices in
proportion to their ratings, that leaves the conductor through earth.

The conductor path and the share use the self-impedance of the conductor and
ignore its coupling to the other conductors of the line. On an uncoupled line
the share equals the earth current of a power-flow solve. On a coupled line
it overstates it: the phase current induces a voltage along the neutral that
keeps return current in it. For one load at the end of a line the factor is
``|z_{nn}| / |z_{nn} - z_{pn}|``, with ``z_{nn}`` the self-impedance of the
neutral and ``z_{pn}`` its mutual impedance to the loaded phase, both in
Ω/m. The factor grows with the ratio of mutual to self impedance. In
`test/earth_return_share_pf_tests.jl` it is 1.07 on a cable-like line with a
small mutual impedance and 1.45 on an overhead four-wire line compiled from
geometry with modified Carson, so on overhead lines the share can be
overstated by nearly half. The measure ranks earth ties and finds the extreme
cases; for the current an electrode carries, solve the case.

A one-terminal shunt on a phase conductor, such as a single-phase capacitor,
is also a record (its `terminal_role` is `phase`), but it is not an earthing
electrode: a capacitor counts toward the island's capacitance to earth, and
the check after a solve leaves such shunts out.

### The findings and what to do about each

| Code | What it says | What to do |
|---|---|---|
| `W.PROV.EARTH_NEAR_SOLID` | A finite tie is below 5 % of the conductor path to the nearest other earth, so it acts as a perfect ground. | Check the unit (siemens or ohm). If zero voltage is meant, declare `perfectly_grounded_terminals`. |
| `W.PROV.EARTH_WEAK_REFERENCE` | An island with no voltage source and no perfect earth is held only by ties that carry less current than its capacitance to earth. | Check the unit. Expected for a deliberately unearthed system with an insulation monitor. |
| `I.PROV.EARTH_RETURN_DOMINANT` | In a section with several earths, more than a third of the return current leaves the conductor through earth. | Intended when every bus is earthed, and can be genuine on a long multi-grounded overhead feeder, where the measure also overstates the share. In a short cable section with customer electrodes, check the electrode values. |
| `I.PROV.EARTH_VALUE_NO_EFFECT` | The tie is the island's only tie to the reference, so no current flows in it. | Nothing: the value cannot change a solution. Do not tune it. |
| `I.PROV.EARTH_NEUTRAL_CAPACITIVE` | A neutral tie has a capacitive reactance. | Check the sign of `x_neutral_*` or of the shunt `B`. |
| `I.PROV.EARTH_NEAR_RESONANT` | An inductive tie is tuned to within a factor 2 of the island's line capacitance, as an arc-suppression coil is. | Expect voltages to earth that are sensitive to the capacitance data. |

The thresholds are in `provenance.earthing` in the
[configuration reference](@ref config-reference). They are judgments, not
values from a standard.

### A stand-in for a perfect ground

A common shortcut writes a "solid" earth as a very large conductance. The
block below applies that shortcut at both ends of the feeder:

```@example grounding
net = case("au_men_four_wire")
net["shunt"]["men_tx"]["G_1_1"] = 1000.0            # 1 mΩ
net["shunt"]["men_2"]["G_1_1"] = 1000.0
report = analyze(net)
println(codes(report, "PROV.EARTH"))
share(r) = only(r.results[:provenance]["earth_points"]["sections"])["earth_return_share"]
println("share of the return current through earth: ",
        round(100 * share(analyze(case("au_men_four_wire"))); digits = 1), " % with the fixture's electrodes, ",
        round(100 * share(report); digits = 0), " % with the stand-ins")
@assert codes(report, "PROV.EARTH") == ["I.PROV.EARTH_RETURN_DOMINANT", "W.PROV.EARTH_NEAR_SOLID"] # hide
@assert isempty(codes(analyze(case("au_men_four_wire")), "PROV.EARTH")) # hide
@assert share(report) > 1 / 3 > share(analyze(case("au_men_four_wire"))) # hide
nothing # hide
```

With the stand-ins the earth carries most of the return current and the
neutral voltage rise along the feeder disappears. The section "Floating,
impedance-grounded, solid: one experiment" of
[Ground, neutral and earth return](tutorial_grounding.md) solves the three
circuits and shows what that does to the customer's voltage. If zero neutral
voltage is what you mean, declare `perfectly_grounded_terminals`, which says
so; if it is not, enter the electrode resistance.

**When it is right:** a large substation earth mat beside a long, thin
neutral can fall under the ratio.

### What is not judged

The test for a small tie is against a conductor, never against the nominal
voltage or a rating, because electrode impedances do not scale with the
voltage level: a 10 Ω electrode at 12.7 kV to ground has a nominal tie
current of 1270 A, far above the rating of a small transformer, and is still ordinary.
An earth that no conductor parallels is therefore not judged for size. That
includes every electrode of a single-wire earth-return feeder, and it
includes a single earth:

```@example grounding
net = case("eu_tn_four_wire")
delete!(net["bus"]["lv0"], "perfectly_grounded_terminals")
net["shunt"] = Dict{String,Any}("electrode" => Dict{String,Any}(
    "bus" => "lv0", "terminal_map" => ["n"], "G_1_1" => 1e6, "B_1_1" => 0.0))
println(codes(analyze(net), "PROV.EARTH"))
@assert codes(analyze(net), "PROV.EARTH") == ["I.PROV.EARTH_VALUE_NO_EFFECT"] # hide
nothing # hide
```

A micro-ohm electrode that is the island's only tie to earth carries no
current, so its value cannot change a power flow or an OPF.
`I.PROV.EARTH_VALUE_NO_EFFECT` says that, so that an odd-looking value is not
blamed for a result it cannot cause. To compare such an earth, or any value,
with the practice of a region or a utility, select a design-practice profile:
see [Compare earthing with a design practice](@ref howto-earthing-profiles).

### A weak reference

An unearthed island is tied to earth through its line capacitance, and often
through the high impedance of an insulation monitor. The monitor holds the
island's voltage to earth only while it carries more current than the
capacitance does. The capacitive fixture has 24 µS of line susceptance to
earth, which a tie balances at 41.7 kΩ:

```@example grounding
function monitored(r)
    net = case("it_delta_island_capacitive")
    net["shunt"] = Dict{String,Any}("monitor" => Dict{String,Any}(
        "bus" => "it0", "terminal_map" => ["a"], "G_1_1" => 1 / r, "B_1_1" => 0.0))
    codes(analyze(net), "PROV.EARTH")
end
println("10 kΩ:  ", monitored(10e3))
println("100 kΩ: ", monitored(100e3))
@assert monitored(10e3) == String[] # hide
@assert monitored(100e3) == ["W.PROV.EARTH_WEAK_REFERENCE"] # hide
nothing # hide
```

The criterion is the one for high-resistance grounding in IEEE Std 142
([ref. 83](references.md#refs)): the resistor current is at least the
system's charging current. The finding is not raised in an island that holds
a voltage source or a perfect earth, because that island is firmly
referenced whatever its other ties are.

**When it is right:** an unearthed system with a megohm insulation monitor is
meant to be weakly referenced.

### After a solve

[`profile_solution`](@ref) reads the voltage across every finite tie on a
neutral or earth terminal from the result and reports its current and
dissipated power in `results[:solution]["earth_ties"]`.
`W.SOL.EARTH_VOLTAGE_RISE` is raised when that voltage exceeds 50 V, the
conventional a.c. touch-voltage limit of IEC 60364-4-41 (ref. 89 in the
[bibliography](references.md#refs)). The threshold is in
volts, not a share of the nominal voltage, because the voltage a person or
animal tolerates does not scale with the voltage level: 10 % of nominal would
be 23 V at 230 V and 1270 V at 12.7 kV. The voltage across an electrode is not
a touch voltage, so this is a screen on the model, not a safety assessment;
`solution.earth_voltage_rise_max_fraction` adds a test relative to the
nominal voltage. This is the direct reading of what the case-only measures
estimate, and it is the one check that applies to earth-return electrodes.
`I.SOL.NEUTRAL_SHIFT` reports the largest neutral voltage of the case whether
or not the neutral is earthed there; this check adds the current the
electrode carries.

## Was the neutral removed, or was it never there?

Most LV networks are four-wire. Many datasets, though, arrive with three
conductors because an earlier tool eliminated the neutral (Kron reduction),
which assumes the neutral sits at zero volts at every bus. Three findings
concern this.

| Code | What it says |
|---|---|
| `I.PROV.KRON_LIKELY` | An LV level has branches but none carries a neutral: the neutral may have been eliminated. A candidate, not a verdict. |
| `I.PROV.KRON_REDUCIBLE` | Every neutral is perfectly grounded, so eliminating it would be exact. The explicit neutral adds variables and no information. |
| `W.PROV.IMPLICIT_GROUNDING` | Components reference a neutral terminal, no branch carries a neutral, and some of those neutrals have no grounding: the intended return path is not determined by the data. |

**A candidate that deserves a look.** Take the four-wire feeder and strip the
neutral conductor from its lines, as a reduction would:

```@example grounding
net = case("eu_tn_four_wire")
for line in values(net["line"])
    line["terminal_map_from"] = ["a", "b", "c"]; line["terminal_map_to"] = ["a", "b", "c"]
end
lc = net["linecode"]["cable"]
net["linecode"]["cable"] = merge(Dict{String,Any}(k => v for (k, v) in lc if !occursin("4", k)),
                                 Dict{String,Any}("i_max" => fill(250.0, 3)))
report = analyze(net)
println(codes(report, "KRON", "IMPLICIT"))
@assert codes(report, "KRON", "IMPLICIT") == ["I.PROV.KRON_LIKELY", "W.PROV.IMPLICIT_GROUNDING"] # hide
nothing # hide
```

The loads still connect to a neutral terminal that no conductor carries:
`I.PROV.KRON_LIKELY` raises the question and `W.PROV.IMPLICIT_GROUNDING` states
the consequence. Go back to the source data: if the neutral was eliminated, the
study cannot show neutral voltage rise or neutral current, and you should say
so or restore the conductor.

**The same absence, harmless.** A network that is three-wire by construction
raises nothing. The delta island behind a wye-delta transformer has no neutral
that could have been removed:

```@example grounding
report = analyze(case("it_delta_island_capacitive"))
println(codes(report, "KRON", "IMPLICIT"))
println(report.results[:provenance]["wires_by_level"]["LV_231V"]["delta_fed"])
@assert isempty(codes(report, "KRON", "IMPLICIT")) # hide
@assert report.results[:provenance]["wires_by_level"]["LV_231V"]["delta_fed"] === true # hide
nothing # hide
```

A section supplied only by delta secondary windings is recognized as three-wire
and not flagged. The test is per electrically connected section, so a
separately sourced feeder at the same nominal voltage is still assessed, and
`delta_fed` is true for a level only when all of its buses are in such
sections. The check considers only levels below 1 kV and never flags an MV
level: three-wire MV is common in some regions (much of Europe and Australia)
and four-wire multigrounded MV in others (North America), so a missing MV
neutral is no evidence of a reduction.

### [The explicit neutral that adds nothing](@id kron-reducible-men)

The MEN fixture earths its neutral through finite electrodes, and raises no
reduction finding. Replace each electrode by a perfect ground, a common
idealization of MEN bonds:

```@example grounding
println(codes(analyze(case("au_men_four_wire")), "KRON"))
net = case("au_men_four_wire")
for s in values(net["shunt"])
    net["bus"][s["bus"]]["perfectly_grounded_terminals"] = ["n"]
end
delete!(net, "shunt")
println(codes(analyze(net), "KRON"))
@assert isempty(codes(analyze(case("au_men_four_wire")), "KRON")) # hide
@assert codes(analyze(net), "KRON") == ["I.PROV.KRON_REDUCIBLE"] # hide
nothing # hide
```

With every neutral pinned to zero volts, the neutral conductor carries no
voltage information: `I.PROV.KRON_REDUCIBLE`. For an MEN network that is a
consequence of the modeling choice, not a defect; it says the four-wire model
can be reduced to three wires exactly. It is a warning sign only where the
perfect grounds were added to make a case solve. Finite electrodes keep the
neutral voltage rise the perfect grounds remove. See
[Network reduction](@ref network-reduction) for removing such a neutral exactly.

## Reading order for a grounding problem

1. Look at `results[:provenance]["grounding"]`: `n_neutral_components`,
   `n_grounding_points`, `n_floating`, and, when neutral conductors are
   present on branches, `floating_components` (the bus lists of the floating
   neutral sections).
2. If there is an `E.` finding, find the island or neutral section it names and
   ask what should tie it to earth. The `I.PROV.WYE_NEUTRAL_UNGROUNDED` finding
   usually points at the place.
3. Decide what kind of tie is true: a finite electrode, a transformer
   impedance, line capacitance, or a perfect ground. Each is a statement about
   the physical system.
4. If `W.PROV.NEUTRAL_EARTH_RETURN_ONLY` is raised, find where the neutral
   should be bonded to its source
   ([A neutral tied to its source only through earth](@ref earth-return-only)).
5. For a finite tie, look at its record in
   `results[:provenance]["earth_points"]` and at the `EARTH_` findings: is
   it small enough to act as a perfect ground, or too large to hold the
   island ([The size of an earth tie](@ref earth-tie-size))?
6. Re-run and compare codes. After a solve, `results[:solution]["earth_ties"]`
   shows what each electrode carries.

A worked example of the whole loop is in
[Profile your first messy case](tutorial_profile_messy_case.md).

## Related codes

These codes also concern neutrals and earth returns; the
[finding-code reference](findings.md) has the full triggers.

| Code | What it says |
|---|---|
| `E.INT.NO_RETURN_PATH` | The current of a load or a fixed injection cannot return, so the case has no operating point and `solve_pf` refuses it. A floating neutral that feeds loads on two or three phases does not raise it: their currents return through one another. |
| [`I.PROV.SWER_ZONE`](findings.md#Zone-phase-topology) | A transformer-isolated zone is modeled with one phase conductor and no neutral on its branches, consistent with a single-wire earth return (SWER) section. A metallic neutral left out of the data looks the same, so confirm the return path. |
| [`W.INT.WYE_WITHOUT_NEUTRAL`](findings.md#INT-—-structural-integrity) | A wye load or generator sits at a bus with no identifiable neutral, which implies an undeclared earth return. |
| [`W.INT.IMAX_NO_NEUTRAL`](findings.md#INT-—-structural-integrity) | A star generator or IBR with two or more phases rates only its phase conductors; the neutral, which can carry more current under unbalance compensation, needs its own `i_max` entry. |
| [`W.CONV.MULTIPLE_NEUTRALS`](findings.md#CONV-—-terminal-role-conventions) | One bus carries more than one terminal classified as neutral. |
| [`W.SOL.EARTH_VOLTAGE_RISE`](findings.md#SOL-—-solution-profiling) | After a solve, the voltage across a finite earth tie exceeds 50 V (configurable): the electrode carries current that no conductor returns. |
| [`I.SOL.NEUTRAL_SHIFT`](findings.md#SOL-—-solution-profiling) | After a solve, the largest neutral terminal voltage and its bus. Unbalance or an earthing impedance makes it nonzero. |

# [Why conductor data and impedances are kept apart](@id conductor-types-explained)

A line's series impedance in an OPF case comes from somewhere: a utility's
linecode table, an OpenDSS default, Carson's equations applied to a pole
geometry. This page is for readers who want to know how BMOPFTools gets from
a named standard conductor to an impedance and a rating, which steps rest on
published data and which on a model, and where the models stop. The
[reference page](@ref conductor-type-reference) lists the conductors and the
tolerances; the [how-to](@ref howto-conductor-types) shows the workflow.

## Two layers

A standard conductor, such as BS EN 50182 AAAC "Oak" (7 wires of 4.65 mm),
is a construction that every maker builds to the same dimensions. What a
standard or a maker's catalogue fixes about it is **primitive data**: the
stranding, the wire materials, the overall diameter, the DC resistance at
20 °C and its temperature coefficient. Its GMR, AC resistance and reactance
are not primitive: they follow from the primitive data through a model of
how current distributes in the strands, and the reactance also depends on
the line's geometry.

The catalogue `data/conductor_types.toml` holds only primitive data, and the
loader rejects impedance fields. The impedances are derived by a separate
calculation layer, [`stranded_conductor_parameters`](@ref), and by Carson's
equations in [`compile_linecode`](@ref). Published GMRs and AC resistances
are kept as test oracles, not as data.

We keep the layers apart for two reasons. First, the data and the model
change for different reasons: a transcription error is fixed in the
catalogue, a better current-distribution model (a finite-element cable
model, for example) replaces the calculation, and neither change should
touch the other. Second, a published impedance mixes the two: it was
computed by its publisher with an undocumented model at an undocumented
current, and publishers differ for the same construction: Kersting's ACSR
resistances lie 2.7 % above the maker's own for Linnet, and single-layer ACSR
GMRs vary with the current at which they were measured.
Deriving the values ourselves makes the model explicit and lets the tests
measure how far it is from each publisher.

## What the calculation assumes

The GMR assumes equal current in every conducting wire and takes the exact
geometric mean distance of the strands; a steel core carries no current. The
AC resistance is the exact skin effect of the equivalent tube, the annulus of
the conducting layers. Both hold for homogeneous conductors (AAC, AAAC,
hard-drawn copper) and for ACSR with two aluminium layers, where the tests find
the derived GMR within 1 % to 1.5 % and the AC resistance within 2.5 % of
published values.

The models do not hold where the steel core is magnetized. In ACSR with one
aluminium layer, the layer's helical current magnetizes the core, and
published GMRs are 15 % to several times smaller than the nonmagnetic value,
depending on the current at which they were measured. There the calculation
returns `nothing` with the reason, rather than a number known to be wrong in
an unknown direction by an unknown amount; `core_magnetization = :neglect`
returns the nonmagnetic bound instead. The cases are tabulated on the
[reference page](@ref conductor-type-reference).

## Names identify, resistances confirm

To use the catalogue on an imported case, BMOPFTools must decide which
conductor a linecode describes. [`match_conductor_type`](@ref) reads the
conductor's code from the linecode's id or name. It does not identify a
conductor from its resistance: between 20 °C and 90 °C a conductor's
AC resistance is 25 % to 28 % above its DC resistance at 20 °C (for Oak and
Moon), and conductors of different materials, sizes and constructions fall
in the same band. The bands of AL3 and AL5 Oak overlap over most of their
width. A resistance that falls outside the band of the named
conductor is evidence of an error, most often a unit error; one that falls
inside it supports the name but does not prove it.

## What a rating is

A conductor has no single ampacity. Its rating is the current at which it
reaches a design temperature under assumed weather: ambient temperature,
wind speed and angle, solar radiation. Publishers choose different
conditions and different design temperatures, so the catalogue keeps
ratings as tables with one column per set of conditions, and every column
states its conditions. A table whose conditions were not printed alongside
it names the assumption that supplies them.

A rating snapped into a case is the published rating of the named conductor
under those conditions. It is not a rating of the installed line: clearance
to ground at the design temperature, joints, terminations and the protection
settings may all limit the line to less. BMOPFTools records which table and
column it used so that a reader of the case can tell.

## What is not covered

The catalogue holds bare overhead conductors only. Insulated aerial bundled
cable and underground cable need a different calculation layer, for which
the data model already separates construction from impedance. Ampacity is
transcribed, not computed: no thermal model (IEEE 738, CIGRE TB 601) is
implemented, so a rating under conditions no table states cannot be derived.

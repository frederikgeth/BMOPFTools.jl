# [Fill transformer data from reference units](@id howto-transformer-units)

Imported cases often lack a transformer's leakage impedance or core losses:
an OpenDSS deck that relies on defaults, a GIS export that records only the
rating, a hand-built study case. This page is for you if you need plausible
values for those fields and can say which region the network belongs to. You
will select a set of [reference units](transformer_unit_reference.md), let
[`augment_case`](@ref) write their values into the transformers that match
one, and read back what it wrote and why.

![The workflow: declare a region, match each transformer to the reference units of the region, check the case with analyze, and optionally snap matching transformers with augment_case](assets/transformer_units/workflow.svg)

Matching and checking read the case and change nothing, so you can run them
first; this page goes straight to the snap and checks afterwards.

A snapped value describes a plausible unit of that region. It is not a
measurement of the transformer installed in your network, and not every value
of a unit comes from a document of its region: each one names either a source
or a labeled assumption. The Australian losses, for example, meet the
Australian minimum efficiency at half load, but their split between no-load
and load loss is borrowed from the EU limits, and the EU impedances are
customary values.
Every value written is tagged `:heuristic` in the
[manifest](augmentation_reference.md), and the case records which unit and
which sources or assumptions it came from.

!!! note "Prerequisites"
    BMOPFTools only; the pass runs no solver. The bracketing example near the
    end also needs JuMP and Ipopt.

The page uses the nameplate quantities of the
[reference unit tables](@ref transformer-unit-reference):

- ``u_k``, the short-circuit impedance in per unit of the rating (the `%Z` of
  a test report);
- ``P_k``, the load loss at rated current, and ``P_0``, the no-load loss;
- ``I_0``, the no-load current.

![Per-phase equivalent circuit of a two-winding transformer record: a series impedance on each winding and a shunt branch across the to winding, with the formulas that turn the load loss, the impedance, the no-load loss and the no-load current into those fields](assets/transformer_units/nameplate_fields.svg)

[From test report to transformer model](tutorial_transformer_tests.md) shows
how these become the fields of a transformer record. A **region** is where
the units are used (`"AU-QLD"`, `"AU-WA"`, `"UK"`, `"EU"` or `"US"`), and a
**series** is one family of units within a region, such as `"EU-548-T1"` and
`"EU-548-T2"`, the units at the Tier 1 (2015) and Tier 2 (2021) loss limits of
EU Regulation 548/2014. [`transformer_units`](@ref) lists both.

## Snap a case

Snapping is pass 7 of `augment_case` and is off by default. Turn it on in the
configuration and name a region; the pass refuses to guess one. Here the
European teaching fixture has lost the leakage impedance of its 400 kVA,
10 kV / 400 V Dyn unit:

```@example snap
using BMOPFTools

net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                           "eu_tn_four_wire.json"))
sub = net["transformer"]["delta_wye"]["sub"]
foreach(k -> delete!(sub, k), ("r_series_from", "x_series_from", "r_series_to", "x_series_to"))

cfg = load_config()
snap = cfg["augment"]["transformer_snap"]
snap["enabled"] = true
snap["region"] = "EU"
snap["series"] = ["EU-548-T1"]      # EU 548/2014 Tier 1 losses

net′, manifest = augment_case(net; config = cfg)
for e in manifest.entries
    startswith(e.rule, "transformer_snap") || continue
    println(rpad(e.field, 15), round(e.new_value; sigdigits = 4), "   ", e.rule)
end
t = net′["transformer"]["delta_wye"]["sub"]
@assert t["r_series_from"] ≈ 4600 / 400e3 / 2 * 10000^2 / 400e3   # hide
@assert t["g_no_load"] ≈ 3 * 430 / 400^2                           # hide
nothing # hide
```

The unit's 4600 W load loss gives a resistance of 1.15 % and its 4 %
impedance a reactance of 3.83 %, split equally between the windings in per
unit. The 430 W no-load loss becomes the wye-side conductance
`g_no_load = 3 × 430 / 400²` S. EU 548/2014 states no no-load current, so
`b_no_load` stays absent. The [`transformer_unit_parameters`](@ref) docstring
gives the conversion for every subtype.

Both tiers of EU 548/2014 have a 400 kVA unit, so without `series` the
transformer matches two units and is left alone. The next block shows that
outcome:

```@example snap
snap["series"] = String[]
_, m = augment_case(net; config = cfg)
skip = only(e for e in m.entries if e.field == "(transformer_snap_skipped)")
println(skip.note)
@assert occursin("ambiguous", skip.note)   # hide
nothing # hide
```

A transformer is snapped only when exactly one unit fits. The pass compares
the subtype, the frequency (when `meta.frequency` states one), both rated
voltages within `voltage_rtol` (3 % by default, which keeps 400, 415 and
433 V apart) and the rating. Everything else is recorded and skipped:
`:ambiguous`, `:off_series` (no unit at this rating), `:no_match`, or
`:not_applicable` (`n_winding` units, regulators, single-phase banks). The
same rules drive [`match_transformer_unit`](@ref), which you can call first
to see what a case will match.

## Read what was written

The case keeps a record of each transformer the pass considered, under
`meta.provenance.transformer_snap`. It survives [`write_bmopf`](@ref) and
[`parse_bmopf`](@ref), so a case shared with someone else still says where
its transformer data came from:

```@example snap
rec = net′["meta"]["provenance"]["transformer_snap"]["delta_wye/sub"]
for k in ("status", "unit", "mode", "fields_written", "fields_kept")
    println(rpad(k, 16), rec[k])
end
println(rpad("basis of pk_W", 16), rec["basis"]["pk_W"])
println(rpad("basis of uk", 16), rec["basis"]["uk_percent"])
nothing # hide
```

`basis` names the source or labeled assumption behind each value of the unit;
the [reference unit page](transformer_unit_reference.md) cites them. Here the
losses come from the regulation and the 4 % impedance from an assumption
about customary practice.

## Choose what the pass may change

The defaults write only what is missing:

- **`mode = "fill_missing"`** writes a field the transformer lacks. The
  resistances of the two windings are filled as a pair, and so are the
  reactances; a pair with one side supplied is left alone and the record says
  so. The legacy lumped `r_series`/`x_series` and a separate second leg of a
  center-tap unit count as supplied. An explicit zero means an ideal winding
  and is kept, unless you set `treat_zero_as_missing = true` for an importer
  that writes zeros for unknown values; the zero placeholders the new values
  supersede are then removed. An explicit `no_load_shunt` is kept whole.
- **`mode = "replace"`** writes the unit's whole set and removes the fields it
  supersedes. Use it to replace values you know are placeholders. The
  manifest keeps each old value. An explicit `no_load_shunt` is replaced only
  when the unit states both its no-load loss and its no-load current, so
  that neither component is dropped.
- **`fields`** selects the groups: `"leakage"`, `"no_load"` and `"taps"`. The
  default leaves out `"taps"`, because a tap range makes the tap a continuous
  decision of the OPF (see the [tap tutorial](tutorial_tap.md)); add it only
  when that is what you want. A range that would exclude the stored `tap` is
  not written.
- **`rating_mismatch = "per_unit"`** applies the nearest rating by ratio to a
  transformer whose rating no unit has. The values are then the per-unit
  values of another unit on your transformer's rating, and the record says
  `rating_transfer = true`. The default, `"skip"`, leaves such a transformer
  alone.
- **`mounting`** keeps units whose mounting contains the word you give, such
  as `"pole"` or `"pad"`. North American pole- and pad-mounted units of one
  rating differ, so a split-phase case needs it.

## Split-phase units

A split-phase (center-tap) unit has two impedances on its nameplate: the full
winding (primary to both 120 V legs in series) and the half winding (primary to
one leg). The model needs a primary arm and a leg arm, and how the impedance
divides between them depends on how the secondary is wound. The
`half_winding_rule` option chooses the split:

```@example snap
na = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                          "na_mgn_split_phase.json"))
ct = na["transformer"]["center_tap"]["pole"]
for rule in ("unit", "kersting_interlaced", "rh15_xh20")
    p = transformer_unit_parameters("NA-1P-CT-OH-120-240V-25kVA", ct, "center_tap";
                                    half_winding_rule = rule)
    zb_h, zb_l = 7200^2 / 25e3, 120^2 / 25e3
    zh = complex(p.fields["r_series_from"], p.fields["x_series_from"]) / zb_h
    zl = complex(p.fields["r_series_to"], p.fields["x_series_to"]) / zb_l
    println(rpad(rule, 21), "full ", round(100abs(zh + zl / 2); digits = 2), " %   half ",
            round(100abs(zh + zl); digits = 2), " %")
end
p = transformer_unit_parameters("NA-1P-CT-OH-120-240V-25kVA", ct, "center_tap")
zh = complex(p.fields["r_series_from"], p.fields["x_series_from"]) / (7200^2 / 25e3)  # hide
zl = complex(p.fields["r_series_to"], p.fields["x_series_to"]) / (120^2 / 25e3)       # hide
@assert abs(zh + zl) ≈ 0.0192 && abs(zh + zl / 2) ≈ 0.014                             # hide
nothing # hide
```

All three keep the unit's 1.40 % full-winding impedance. The default, `"unit"`,
also reproduces the 1.92 % half-winding impedance Snohomish PUD publishes for
this unit. `"kersting_interlaced"` (primary 0.5R + j0.8X, legs R + j0.4X, for a
secondary whose legs are each wound in two halves around the primary) gives
1.87 %. `"rh15_xh20"` (1.5R + j2.0X) is a manufacturer's rule of thumb that no
utility document or standard read for the library states; it gives 2.53 %, a
third above the published value, and is there to reproduce studies that used
it. A unit that states no
half-winding impedance falls back to the interlaced split, and the record
says so.

## High-leg delta banks

A high-leg (four-wire) delta bank is a `center_tap` lighting unit with one or
two `single_phase` power units ([system types](@ref systems-high-leg)). The
pass treats the lighting unit like any split-phase unit. A lighting unit with
a line-to-line primary matches only if the library offers that primary voltage;
at 12.47 kV it is a `no_match`. The power units are
240 V single-phase units, which the library does not hold, so the pass
records them as `no_match` and leaves their data alone: write their leakage
and core values from a nameplate or a test report.

## Bracket over plausible units

When several units fit a transformer, the pass skips it as ambiguous rather
than choose. To see whether the choice matters, run the case once with each
end of the range: [`TransformerSnapEdit`](@ref) replaces the transformer data
with the lowest- or highest-impedance compatible unit of a region, and
[`run_case_sweep`](@ref) solves both.

```julia
low  = CaseScenario(name = "lowest uk",
                    edits = [TransformerSnapEdit(region = "EU", pick = :lowest_uk)])
high = CaseScenario(name = "highest uk",
                    edits = [TransformerSnapEdit(region = "EU", pick = :highest_uk)])
rows = run_case_sweep(net, [low, high]; solve = n -> solve_pf(n; optimizer = Ipopt.Optimizer))
```

At 400 kVA the EU Tier 1 and Tier 2 units have the same 4 % impedance, so
the picks differ in load loss (4600 W and 3250 W). Unlike the pass, the edit
always replaces the fields it writes, and each row's manifest records the unit
chosen for each transformer. [Scenario edits](@ref scenario-edits) describes
the edit in full.

## Check the result

Two checks are worth running after a snap:

- The [reference-unit check](findings.md) of [`analyze`](@ref)
  (`analyze(net; region = "EU")`, see
  [Check a case against your region](@ref howto-regional-checks)) compares every
  transformer with the units of a region. A unit snapped at its own rating passes it, so a
  finding after the snap points at a transformer the pass did not touch.
- The tests of this package simulate the factory tests on the snapped
  records: the short-circuit test returns the unit's impedance and load loss,
  the open-circuit test its no-load loss and no-load current, and the
  primitive admittance matches OpenDSS for a deck written from the same
  published values. The `transformer_reference_units` row of the
  [validation matrix](validation.md) lists them.

## What the pass does not do

- It does not identify the installed transformer. Two units of the same
  rating and series give the same values; real units differ by their
  manufacturer's design, within the tolerances of IEC 60076-1.
- It does not snap `n_winding` units, regulators, or single-phase banks
  written as one record. A `wye_delta` record is converted like the others,
  but the library holds no wye-delta unit, so none matches one today.
- It does not set the vector group, the terminal mapping, or the grounding.
- It never fills a field the unit does not state: a unit without a load loss
  gives no leakage, because its X/R is unknown.

[Why distribution transformers differ](@ref transformer-types-explained)
explains how utilities choose impedances, why losses are regulated, and what
a reference unit cannot tell you.

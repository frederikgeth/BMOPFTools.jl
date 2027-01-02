# [Rate lines from standard conductors](@id howto-conductor-types)

Imported cases often name a line's conductor, such as `OAK_4w` or `MOON_3ph`,
but carry no current rating, or a rating whose basis nobody recorded. This
page is for you if the names in your case are conductor code names and you
can say which region the network belongs to. You will look up the conductor
in the [standard conductor catalog](@ref conductor-type-reference), check
that each name agrees with its linecode's resistance, and let
[`augment_case`](@ref) write the published rating of the named conductor.

A written rating is the rating a utility or maker publishes for that
conductor under stated weather and temperature conditions. It is not a rating
of the installed line, which sag clearances, joints and terminations may
limit further. Every value written is tagged `:heuristic` in the
[manifest](augmentation_reference.md), and the case records the conductor,
the rating table, the column and its conditions.

!!! note "Prerequisites"
    BMOPFTools only; nothing on this page runs a solver.

## Find the conductor and its ratings

A **region** is where a conductor is used, such as `"AU-QLD"`, `"GB-NGED"` or
`"DE"`; a conductor listed for `"GB"` applies in `"GB-NGED"`. A **series** is
one family within a region, such as the AL3 and AL5 aluminum-alloy
conductors of BS EN 50182, which share code names. Look a code up with
[`conductor_types`](@ref):

```@example cond
using BMOPFTools

conductor_types(code = "oak")
```

Each conductor has ratings in one or more **rating tables**, one per
publisher, with one **column** per set of conditions (season, wind, design
temperature). [`conductor_ratings`](@ref) lists them with the conditions each
column states:

```@example cond
r = only(filter(r -> r.column == "pre_fault_summer_50C",
                conductor_ratings("GB-AAAC-AL3-OAK"; table = "nged_sd8a3")))
(r.i_max, r.conditions["season"], r.conditions["max_conductor_C"], r.conditions["wind_m_per_s"])
```

Choose the table of your network operator where there is one, and the column
whose conditions match your study.

## Check the names in a case

This page builds a small case: an Oak linecode compiled from the catalog,
the same linecode with its resistance in Ω/km stored as Ω/m (a common import
error), and a linecode whose name carries no code.

```@example cond
function oak_linecode()
    g = Dict{String,Any}(
        "wire_data" => Dict{String,Any}("w" => conductor_wire_data("GB-AAAC-AL3-OAK"; temperature_C = 50)),
        "line_geometry" => Dict{String,Any}("g" => Dict{String,Any}(
            "frequency" => 50.0, "earth_resistivity" => 100.0, "temperature" => 50.0,
            "conductors" => Any[Dict{String,Any}("wire_data" => "w", "x" => x, "y" => 10.0, "terminal" => t)
                                for (x, t) in ((-0.6, "a"), (0.0, "b"), (0.6, "c"), (1.2, "n"))])))
    compile_linecode(g, "g")
    Dict{String,Any}(k => v for (k, v) in g["linecode"]["g"]
                     if startswith(k, "R_series_") || startswith(k, "X_series_"))
end
oak = oak_linecode()
net = Dict{String,Any}("meta" => Dict{String,Any}("frequency" => 50.0),
    "linecode" => Dict{String,Any}(
        "oak_4w" => oak,
        "OAK_feeder2" => Dict{String,Any}(k => (startswith(k, "R_series_") ? 1000v : v) for (k, v) in oak),
        "lc_17" => deepcopy(oak)))
nothing # hide
```

[`match_conductor_type`](@ref) reads a code from the element's id or `name`.
The name identifies the conductor; the resistance only confirms or contradicts
it, because a resistance alone fits conductors of several materials and
constructions. The `lc_17` linecode has Oak's resistance, but its name says
nothing, so it is left alone:

```@example cond
status(id) = match_conductor_type(net, "linecode", id;
                                  region = "GB-NGED", series = "GB-AAAC-AL3").status
st = Dict(id => status(id) for id in ("oak_4w", "OAK_feeder2", "lc_17"))
@assert st == Dict("oak_4w" => :matched, "OAK_feeder2" => :inconsistent, "lc_17" => :unnamed)
st
```

Without `series`, the name `oak_4w` fits both AL3 and AL5 Oak. Their
resistance bands, from 20 °C to 90 °C, overlap, so the match is ambiguous
rather than a guess:

```@example cond
m = match_conductor_type(net, "linecode", "oak_4w"; region = "GB-NGED")
@assert m.status === :ambiguous
m.named
```

To check a whole case, run [`analyze`](@ref) with a region
([Check a case against your region](@ref howto-regional-checks)). Where codes repeat, as here,
set the check's own `region` and `series`. An element whose name
and resistance disagree raises `W.PROV.CONDUCTOR_NAME_MISMATCH`:

```@example cond
cfg = load_config()
cfg["provenance"]["conductor_reference"]["region"] = "GB-NGED"
cfg["provenance"]["conductor_reference"]["series"] = ["GB-AAAC-AL3"]
rep = analyze(net; config = cfg)
hits = filter(f -> f.code == "W.PROV.CONDUCTOR_NAME_MISMATCH", rep.findings)
@assert [f.component_id for f in hits] == ["OAK_feeder2"]
print(only(hits).message)
```

Fix the data before you rate it: a rating snapped onto a linecode whose
resistance is wrong by a factor of 1000 would hide the error behind a
plausible-looking limit.

## Write the ratings

Snapping is off by default. Turn it on under `[augment.conductor_snap]`, with
the region, the series, and the rating table and column:

```@example cond
s = cfg["augment"]["conductor_snap"]
s["enabled"] = true
s["region"] = "GB-NGED"
s["series"] = ["GB-AAAC-AL3"]
s["rating_table"] = "nged_sd8a3"
s["rating_column"] = "pre_fault_summer_50C"
net′, manifest = augment_case(net; config = cfg)
@assert net′["linecode"]["oak_4w"]["i_max"] == fill(298.0, 4)
@assert !haskey(net′["linecode"]["OAK_feeder2"], "i_max")
net′["linecode"]["oak_4w"]["i_max"]
```

The 298 A on each conductor is the value NGED's SD8A/3 prints for Oak AL3 in
summer at a 50 °C design temperature. The inconsistent linecode is skipped,
and the manifest says why. With `recipe.apply_thermal`, the thermal pass that
follows estimates a rating from the resistance for every linecode the snap
left without one, including `lc_17`. The case records the basis of every
snapped rating:

```@example cond
rec = net′["meta"]["provenance"]["conductor_snap"]["linecode/oak_4w"]
(rec["conductor"], rec["rating_table"], rec["rating_column"], rec["rating_basis"])
```

The pass fills only absent values unless `mode = "replace"`. A conductor whose
resistance does not fit the named conductor, usually a reduced neutral, never
gets its rating. With `mode = "replace"` it keeps the `i_max` entry it has;
without one the linecode is left unrated. Give such a neutral its own
`wire_data` entry and compile the linecode from the geometry, where each wire
carries its own `i_max`.

A line's own `i_max` overrides its linecode's in the OPF. The record lists such
lines under `lines_with_own_i_max`, and [`ConductorSnapEdit`](@ref) raises
`W.SCENARIO.LINE_RATING_OVERRIDES` for them.

## Compare rating sets

A thermal conclusion can depend on the rating set. [`ConductorSnapEdit`](@ref)
replaces the ratings in a [scenario sweep](@ref scenario-edits), so you can
run the same study with summer and winter ratings, or with two publishers'
tables:

```@example cond
winter, _ = apply_scenario(net′, [ConductorSnapEdit(region = "GB-NGED", series = "GB-AAAC-AL3",
                                   rating = ("nged_sd8a3", "pre_fault_winter_50C"))]; name = "winter")
@assert winter["linecode"]["oak_4w"]["i_max"] == fill(335.0, 4)
winter["linecode"]["oak_4w"]["i_max"]
```

## Build a line from its geometry

When the case has the pole geometry rather than a linecode, start from the
wires: [`conductor_wire_data`](@ref) returns a `wire_data` entry with the
conductor's resistance, radius and derived GMR, and, with `rating`, its
published rating. [`compile_linecode`](@ref) then applies Carson's equations
to the geometry. [Why conductor data and impedances are kept apart](@ref conductor-types-explained)
explains what is derived and where the derivation declines.

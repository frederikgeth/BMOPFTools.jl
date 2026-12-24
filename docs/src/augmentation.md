# Case augmentation

This guide is for you if you have an imported distribution model and want to
turn it into an OPF benchmark: a case with explicit bounds, costs and
capability assumptions that another person can rerun and question. After
reading it you can run the preparation pipeline, read the record it leaves,
and decide which of its assumptions to revisit for your study.

An import can already carry ratings, source controls and limits, but it rarely
carries everything an OPF needs. Missing voltage bounds or costs do not make
the nonlinear power-flow equations unsolvable, but they leave the optimization
under-constrained and hard to compare across studies. Conversion fidelity and
operating feasibility are separate questions; this page is about the second.
The approach follows the benchmark curation of PGLib-OPF
([ref. 1](@ref augrefs)), with the source of every added value recorded.

!!! note "Prerequisites"
    The executed example uses the feeder in
    `test/data/case_development/feeder.json`, which ships with the package,
    and needs JuMP and Ipopt. The OPF solve takes well under a second.

## The operations

Four operations prepare and vary a case. Each returns a
`(net′, TransformationManifest)` pair and never mutates its input.

| Operation | What it changes | Reference |
|---|---|---|
| [`fix_case`](@ref) | Structural repairs: drops islands and inert elements, optionally idealizes near-zero impedances, removes redundant bounds | [`fix_case` passes](@ref fix) |
| [`add_generators`](@ref), [`add_ibrs`](@ref) | Places dispatchable `generator` or `ibr` elements at buses chosen by a stated rule, never at random | [Adding generators](@ref "Adding generators (DER placement)"), [Adding IBRs](@ref adding-IBRs-der-placement) |
| [`augment_case`](@ref) | Fills missing voltage bounds, optional thermal limits, the slack price and DER reactive capability, and optionally transformer data from reference units; never overwrites a value unless that last pass is asked to replace it | [`augment_case` passes](@ref "augment_case — audited study assumptions") |
| [`apply_scenario`](@ref) | Changes a physical assumption on purpose, such as a source setpoint or a load law | [Scenario edits](@ref scenario-edits) |

The manifest records every value an operation writes or deliberately skips,
with the rule that produced it and a confidence tag. It is what makes the
prepared case self-documenting: you can see which numbers come from a
standard and which are design choices.

## [Order of the operations](@id why-this-sequence)

The preparation operations form a pipeline:

```
fix_case ──► add_generators / add_ibrs ──► augment_case ──► solve_opf
 repair        place DERs                    fill gaps
 topology      (nameplate, p bounds, cost)   (voltage bounds, limits,
                                              q bounds, slack cost)
```

Each step depends on the one before it.

1. **Repair first.** Bounds and generators written onto a broken topology are
   wasted or wrong: a DER on an islanded bus injects into nothing, and a
   thermal limit on a zero-impedance loop means nothing. `fix_case` drops the
   islands and inert elements first, so that every later pass sees the network
   that will be solved.
2. **Place before augmenting.** Placement writes only the active-power side of
   a DER (`p_min`, `p_max` and `cost` for a generator; the nameplate for an
   IBR). `augment_case` then derives the reactive capability of every DER from
   one rule. In the opposite order the new DERs would have active-power
   bounds and no reactive bounds, which removes the flexibility you placed
   them to study.
3. **Augment last.** `augment_case` only fills missing fields, so running it
   again changes nothing. Run last, it sees the final element set and bounds
   it once.

The [fields table](@ref fields-by-operation) in the reference shows which
operation writes which field.

Placement is optional. For a power-flow benchmark, such as a CVR or state
estimation study, run `fix_case` and then `augment_case`; the source then
remains the only injector. Add DERs when the dispatch itself is what you
study.

## Worked example

Load the shipped feeder and repair it. The manifest lists what `fix_case`
changed and what it deliberately left alone. On this feeder it merges two
series lines at a pass-through bus, leaves the lines at bus `near` unmerged
because a load is attached there, and removes the source bus's
phase-to-neutral bounds, which the fixed source voltage already satisfies.

```@example augment
using BMOPFTools, JuMP, Ipopt
net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "case_development", "feeder.json"))
net1, fix_mf = fix_case(net)
[(e.component_type, e.component_id, e.field, e.rule) for e in fix_mf.entries]
```

Place one PV inverter at each load bus. The recipe states the rule; the
manifest records every field written, all tagged `:synthetic`:

```@example augment
net2, ibr_mf = add_ibrs(net1; recipe = IBRRecipe(strategy = :load_following))
sort(collect(keys(net2["ibr"])))
```

Fill the gaps. Counting the manifest entries by confidence tag shows how much
of the case rests on standards and how much on estimates:

```@example augment
net3, aug_mf = augment_case(net2)
tags = Dict{Symbol,Int}()
for e in aug_mf.entries
    tags[e.confidence] = get(tags, e.confidence, 0) + 1
end
tags
```

[`render_manifest`](@ref) prints every entry with its old value, new value,
rule and note. Here is the part for one placed inverter:

```@example augment
[(e.field, e.rule, e.confidence) for e in aug_mf.entries if e.component_id == "pv_far"]
```

`p_max` and `p_min` come from the nameplate and the PV prime mover, and the
reactive bounds from the EN 50549-1 power factor. Solve the prepared case and
check the solver status before reading any number from it:

```@example augment
res = solve_opf(net3; optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "sb" => "yes"))
@assert res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL") &&
        res["primal_status"] == "FEASIBLE_POINT"
(res["termination_status"], res["primal_status"])
```

To ship the case, write it with [`write_bmopf`](@ref) and, if you want, the
manifests alongside it ([Serializing the manifest](@ref Serialising-the-manifest)).
To check the solution against the case's own limits, pass both to
[`profile_solution`](@ref).

Each operation runs its own analyses of the network. If you already have the
report of an [`analyze`](@ref) call on the same network, pass it as
`analysis = report` to skip them. The report must come from the network being
transformed: after `fix_case` or a placement, analyze the new network before
passing a report on.

The [end-to-end tutorial](tutorial_end_to_end.md) runs this pipeline on a
larger external feeder. The [DER placement tutorial](tutorial_ders.md) and
the [VVWO tutorial](tutorial_vvwo.md) go further into placement and smart-IBR
control, and [Developing OPF case families](tutorial_case_development.md)
builds comparable scenario sets with explicit placement.

## Choosing a placement strategy

No placement is correct in general. Each one makes a different constraint the
first to bind, so choose it from the question the benchmark should probe:

| Research question | Strategy | What binds first |
|---|---|---|
| Realistic prosumer dispatch, CVR, self-consumption | `:load_following` | Mild, distributed counter-flow where the demand already is |
| Voltage rise, embedded-generation hosting capacity | `:topology_targeted` with `topology_mode = :leaves` | Voltage rise at feeder ends, far from the source |
| Bulk reverse power flow, upstream thermal limits | `:topology_targeted` with `topology_mode = :near_source`, or `:hosting_capacity` | Transformer and head-of-feeder loading |

The figure below runs each strategy on a small teaching feeder,
`test/data/placement_feeder/feeder.json`: a 250 kVA, 10 kV / 400 V
substation, a trunk of five sections (`t1` to `t5`) and four laterals. Nine
buses carry a load. Buses `t4` and `c1` carry none, and no strategy places a
unit there, because placement is restricted to load buses. The example
asserts each placed bus set, so a change in placement breaks the docs build.

```@setup placement
# Draws the feeder as a schematic SVG: the voltage source on the left, the
# longest branch on the top row, each lateral on a row of its own, and every
# placed ibr as a circle whose area is proportional to its total s_max.
struct PlacementFigure
    svg::String
end
Base.show(io::IO, ::MIME"image/svg+xml", f::PlacementFigure) = print(io, f.svg)

function feeder_tree(net)
    edges = [(l["bus_from"], l["bus_to"], :line) for l in values(net["line"])]
    for group in values(net["transformer"]), t in values(group)
        push!(edges, (t["bus_from"], t["bus_to"], :transformer))
    end
    adjacent = Dict{String,Vector{String}}()
    for (a, b, _) in edges
        push!(get!(adjacent, a, String[]), b)
        push!(get!(adjacent, b, String[]), a)
    end
    root = first(values(net["voltage_source"]))["bus"]
    children = Dict{String,Vector{String}}()
    seen = Set([root])
    queue = [root]
    while !isempty(queue)
        b = popfirst!(queue)
        children[b] = [c for c in sort(adjacent[b]) if !(c in seen)]
        union!(seen, children[b])
        append!(queue, children[b])
    end
    height(b) = 1 + maximum(height.(children[b]); init = 0)
    # Depth-first: the deepest child continues its parent's row; every other
    # subtree starts a new row below.
    pos = Dict{String,Tuple{Int,Int}}()
    row = Ref(0)
    function place(b, depth)
        pos[b] = (depth, row[])
        kids = sort(children[b]; by = c -> (-height(c), c))
        isempty(kids) && (row[] += 1)
        foreach(c -> place(c, depth + 1), kids)
    end
    place(root, 0)
    return edges, pos
end

function placement_figure(net, panels)
    edges, pos = feeder_tree(net)
    load_buses = Set(l["bus"] for l in values(net["load"]))
    dx, dy, pw, ph = 46, 28, 350, 205
    s_largest = maximum(sum(i["s_max"]) for (_, ibrs) in panels for i in values(ibrs))
    radius(s) = 22 * sqrt(s / s_largest)
    out = IOBuffer()
    width, height = 2pw + 20, 2ph + 60
    print(out, """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $width $height" width="100%" style="max-width:$(width)px" font-family="sans-serif" role="img">
    <title>Where each DER placement strategy puts ibr units on one feeder</title>
    <desc>Four copies of the same radial feeder. Circles mark placed units; circle area is proportional to nameplate apparent power.</desc>
    <rect width="$width" height="$height" fill="#ffffff"/>
    """)
    for (k, (label, ibrs)) in enumerate(panels)
        ox, oy = 10 + ((k - 1) % 2) * pw, 10 + ((k - 1) ÷ 2) * ph
        xy(b) = (ox + 22 + dx * pos[b][1], oy + 58 + dy * pos[b][2])
        total = sum(sum(i["s_max"]) for i in values(ibrs)) / 1000
        print(out, """<rect x="$(ox + 2)" y="$(oy + 2)" width="$(pw - 4)" height="$(ph - 4)" rx="6" fill="none" stroke="#d0d4da"/>
        <text x="$(ox + 12)" y="$(oy + 20)" font-size="13" font-weight="bold" fill="#1f2328">$label</text>
        <text x="$(ox + 12)" y="$(oy + 35)" font-size="11" fill="#57606a">$(length(ibrs)) units, $(round(total; digits = 1)) kVA in total</text>
        """)
        for (a, b, kind) in edges
            (xa, ya), (xb, yb) = xy(a), xy(b)
            print(out, """<polyline points="$xa,$ya $xa,$yb $xb,$yb" fill="none" stroke="#8c959f" stroke-width="1.5"/>""")
            if kind == :transformer
                xm = (xa + xb) / 2
                print(out, """<circle cx="$(xm - 4)" cy="$ya" r="6" fill="#ffffff" stroke="#57606a"/><circle cx="$(xm + 4)" cy="$ya" r="6" fill="none" stroke="#57606a"/>""")
            end
        end
        for i in values(ibrs)
            x, y = xy(i["bus"])
            print(out, """<circle cx="$x" cy="$y" r="$(round(radius(sum(i["s_max"])); digits = 2))" fill="#e8730c" fill-opacity="0.55" stroke="#b35400"/>""")
        end
        for (b, _) in pos
            x, y = xy(b)
            fill = b in load_buses ? "#1f2328" : "#ffffff"
            print(out, """<circle cx="$x" cy="$y" r="1.8" fill="$fill" stroke="#1f2328"/>""")
            print(out, """<text x="$(x + 4)" y="$(y - 5)" font-size="9" fill="#57606a" stroke="#ffffff" stroke-width="2.5" paint-order="stroke">$b</text>""")
        end
    end
    ly = 2ph + 32
    print(out, """<circle cx="24" cy="$ly" r="1.8" fill="#1f2328"/><text x="32" y="$(ly + 4)" font-size="11" fill="#1f2328">load bus</text>
    <circle cx="104" cy="$ly" r="1.8" fill="#ffffff" stroke="#1f2328"/><text x="112" y="$(ly + 4)" font-size="11" fill="#1f2328">bus without load</text>
    <text x="236" y="$(ly + 4)" font-size="11" fill="#1f2328">ibr nameplate:</text>""")
    x = 330
    for s in (2_000, 20_000, 80_000)
        r = radius(s)
        print(out, """<circle cx="$(x + r)" cy="$ly" r="$(round(r; digits = 2))" fill="#e8730c" fill-opacity="0.55" stroke="#b35400"/><text x="$(x + 2r + 5)" y="$(ly + 4)" font-size="11" fill="#1f2328">$(s ÷ 1000) kVA</text>""")
        x += 2r + 60
    end
    print(out, "</svg>")
    return PlacementFigure(String(take!(out)))
end
```

```@example placement
using BMOPFTools
feeder = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "placement_feeder", "feeder.json"))
strategies = [
    (label = ":load_following", strategy = :load_following, kw = (;)),
    (label = ":topology_targeted, :leaves", strategy = :topology_targeted,
     kw = (; topology_mode = :leaves)),
    (label = ":topology_targeted, :near_source", strategy = :topology_targeted,
     kw = (; topology_mode = :near_source)),
    (label = ":hosting_capacity", strategy = :hosting_capacity, kw = (;)),
]
panels = [s.label => add_ibrs(feeder; recipe = IBRRecipe(; strategy = s.strategy, s.kw...))[1]["ibr"]
          for s in strategies]

placed_buses(ibrs) = sort([i["bus"] for i in values(ibrs)])
every_load_bus = ["a1", "a2", "b1", "c2", "d1", "t1", "t2", "t3", "t5"]
expected = [every_load_bus, ["a2", "b1", "c2", "d1", "t5"], ["t1", "t2"], every_load_bus]
@assert placed_buses.(last.(panels)) == expected
# add_generators chooses the same buses for the same strategy.
for (s, buses) in zip(strategies, expected)
    gens = add_generators(feeder; recipe = GeneratorRecipe(; strategy = s.strategy, s.kw...))[1]["generator"]
    @assert placed_buses(gens) == buses
end
# :hosting_capacity defaults to the transformer-rating basis, which shares
# 0.8 × 250 kVA over the load buses.
roundoff = 1e-9  # relative error of a sum of nine floating-point shares
@assert isapprox(sum(sum(i["s_max"]) for i in values(last(panels[4]))), 0.8 * 250_000; rtol = roundoff)
# Setting the local-load basis explicitly gives back the :load_following units.
@assert add_ibrs(feeder; recipe = IBRRecipe(strategy = :hosting_capacity,
                                            size_basis = :fraction_of_local_load))[1]["ibr"] ==
        last(panels[1])
placement_figure(feeder, panels)
```

*Figure.* The same feeder under four placement strategies. The source and
the substation transformer are on the left; filled dots are load buses. Each
orange circle is one placed `ibr`, its area proportional to the unit's total
`s_max`, on one scale for all four panels.

`:load_following` puts one unit at every load bus, sized to 0.8 times the
local load. Topology mode `:leaves` keeps only the degree-one buses: the end
of the trunk and the end of each lateral. Load buses along a branch, such as
`a1` and `t3`, get nothing. Topology mode `:near_source` takes the first half
of the longest source-to-leaf path, here `mv`, `lv0`, `t1` and `t2`, and
places at its load buses, `t1` and `t2`. `:hosting_capacity` places at
the same buses as `:load_following` but sizes from the transformer rather
than the load: each unit gets 0.8 times the 250 kVA rating times its bus's
share of the load, 200 kVA in total. With
`size_basis = :fraction_of_local_load` set explicitly, it gives the same
units as `:load_following`.

Running several strategies on one base feeder gives a family of instances,
each with a different active constraint. Such a family is more useful for
comparing OPF formulations and solvers than one instance. The sizing bases
and cost options are listed in the reference under
[Adding generators](@ref "Adding generators (DER placement)") and
[Adding IBRs](@ref adding-IBRs-der-placement).

## [Reading the manifest](@id starting-point)

The operations produce a defensible default, not the one true benchmark.
Every value written is copied from a published standard, flagged as an
estimate, or marked as a design choice, and the confidence tag says which.
Use the tags to decide where to spend your review time:

- **`:standard`** entries, such as the EN 50160 low-voltage windows and the
  EN 50549-1 reactive capability, can stay unless your case targets a
  jurisdiction with different rules. Then change the recipe field, such as
  `v_declared_lv` or `q_capability_pf`, and rerun. The slack price is tagged
  `:standard` because the specification fixes the form of the slack cost
  term; its value of 1.0 \$/kWh is the recipe default `slack_cost`, which you
  should set for your study.
- **`:heuristic`** entries, such as the solver guard bounds, the medium- and
  high-voltage planning windows and estimated thermal ratings, are estimates or
  planning practice. Check them against real data before you
  rely on them.
- **`:synthetic`** entries, every DER placement, are design choices and the
  first thing to revisit: the strategy, the size fraction and the cost basis.
  Change them and you change what the OPF decides.

The intended loop is to run, read and rerun. Because every operation is pure,
you can change one recipe field and repeat the step:

```julia
net3, mf = add_generators(net2;
             recipe = GeneratorRecipe(strategy = :topology_targeted,
                                      topology_mode = :leaves))
render_manifest(mf)          # every placement and the rule behind it
# The feeder-end DERs are too large for this study: lower the fraction.
net3, mf = add_generators(net2;
             recipe = GeneratorRecipe(strategy = :topology_targeted,
                                      topology_mode = :leaves,
                                      der_p_fraction = 0.3))
```

## Sources of the defaults

The defaults follow established practice in two communities.

Transmission OPF research found that raw network snapshots make poor
benchmarks: they lack generation limits, costs and thermal ratings, so an OPF
over them is under-constrained and results cannot be compared across studies.
PGLib-OPF answered this by curating a library with reasonable values for key
parameters ([ref. 1](@ref augrefs)). `augment_case` does the same for
four-wire distribution networks, and records the source of every value
instead of writing it silently. The design goals for unbalanced OPF
benchmarks make the same demand: a benchmark must state its bounds and
assumptions to be reproducible ([ref. 4](@ref augrefs)).

Where a published standard gives a value, the default uses it, so that the
default can be audited. Low-voltage windows follow EN 50160:2010 and DER reactive
capability follows EN 50549-1:2019. IEEE 1547-2018 ([ref. 5](@ref augrefs))
states reactive capability differently, as a fraction of nameplate apparent
power; [Pass 3](@ref "Pass 3 — Generation") of the reference says how to model
it. Conductor ampacity is the exception: no standard can be applied from the
data an import usually carries, so the thermal pass is an opt-in estimate,
tagged `:heuristic`. The medium- and high-voltage windows (±6 % and ±5 %) are
planning practice and carry the same tag.

Where no value can be standardized, chiefly where to place generation and how
large to make it, the literature treats the choice as a scenario to vary.
EPRI's DRIVE hosting-capacity method contrasts distributed placement, many
small injections like residential rooftop PV, with centralized placement, one
large interconnection, because the two stress a feeder in opposite ways
([ref. 2](@ref augrefs)). NREL's SMART-DS models expose DER siting and sizing
as configurable scenarios over a fixed base network ([ref. 3](@ref augrefs)).
The placement strategies are the BMOPF counterparts of those choices, and the
`:synthetic` tag records that they are design decisions, not measurements.

## Limitations

`augment_case` does not set the following:

- **Zero-sequence voltage bound (`vzero_max`).** The right limit depends on
  the earthing system: TN, TT and IT systems behave differently in zero
  sequence. Without knowing the neutral earthing it cannot be standardized.
  The earthing zones from [`provenance_analysis`](@ref) can help you choose a
  value.
- **Reactive load (`q_nom`).** Existing reactive demand is kept as it is. If
  loads were imported with the OpenDSS default power factor of 0.88, flagged
  by `I.PROV.DSS_DEFAULT_PF`, review the values before treating them as
  benchmark data.
- **Transformer ratings.** No transformer thermal rating is inferred. The
  nameplate `s_rating` (VA) must come from the source data; when it is
  present, the OPF enforces it.

## [References](@id augrefs)

Numbered citations on this page refer to this list. The power-quality and
ampacity standards are cited where they are used in the
[Augmentation reference](augmentation_reference.md).

1. S. Babaeinejadsarookolaee et al., "The power grid library for benchmarking
   AC optimal power flow algorithms," arXiv:1908.02788, 2019. (PGLib-OPF,
   maintained by the IEEE PES Task Force on Benchmarks for Validation of
   Emerging Power System Algorithms.)
2. Electric Power Research Institute, *Distribution Resource Integration and
   Value Estimation (DRIVE)*, EPRI, Palo Alto, CA, 2016. Hosting-capacity
   method contrasting distributed and centralized DER placement.
3. B. Palmintier et al., "SMART-DS: Synthetic models for advanced, realistic
   testing — distribution systems and scenarios," National Renewable Energy
   Laboratory (NREL), Golden, CO, 2017.
4. F. Geth, A. C. Chapman, R. Heidari, J. Clark, "Considerations and design
   goals for unbalanced optimal power flow benchmarks," *Electric Power Systems
   Research* 235 (2024) 110646.
5. IEEE Std 1547-2018, *IEEE Standard for Interconnection and Interoperability
   of Distributed Energy Resources with Associated Electric Power Systems
   Interfaces*, IEEE, 2018.

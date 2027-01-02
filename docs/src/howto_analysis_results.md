# [Read, copy and edit analysis results](@id howto-analysis-results)

Use this page when you write code that works with the output of [`analyze`](@ref):
to look up a value, filter a list, change records for your own table, or save a
report. To read a report yourself, [`render`](@ref) is easier.

## Look up a value

`report.results` has one dictionary per pass. The
[result-key reference](analysis_results.md) lists their keys; start from the pass
that answers your question in
[the table of passes](analysis.md#The-passes):

```@example results
using BMOPFTools

net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                           "eu_tn_four_wire.json"))
report = analyze(net)
levels = report.results[:voltage_levels]
println(levels["n_levels"], " voltage levels; buses without one: ", length(levels["unassigned_buses"]))
@assert levels["n_levels"] == 2 # hide
nothing # hide
```

Keys marked "Conditional" in the reference can be absent, so read them with
`get(result, key, default)`.

## Loop over records

Lists and tables of records work with indexing, loops, `length`, `filter` and
comprehensions:

```@example results
points = report.results[:provenance]["earth_points"]["points"]
for p in points
    println(p["bus"], ".", p["terminal"], "  ", p["role"])
end
at_customers = [p["bus"] for p in points if p["role"] == "customer"]
@assert !isempty(points) # hide
nothing # hide
```

## Edit a copy

Treat results as read-only. Large lists are kept in a compact form, and each read
of a record builds a new dictionary. Writing into that dictionary raises no error, and the edit is
lost with it. Take a `copy` of the list first, which gives an ordinary `Vector`:

```@example results
points[1]["note"] = "checked on site"                 # lost
println("edit in place kept: ", haskey(points[1], "note"))

mine = copy(points)
mine[1]["note"] = "checked on site"                   # kept
println("edit in the copy kept: ", haskey(mine[1], "note"))
@assert !haskey(points[1], "note") && haskey(mine[1], "note") # hide
nothing # hide
```

`copy` gives an ordinary `Dict` for a compact table. `deepcopy` does not help: it returns the compact
form. The reference marks these lists and tables "compact"; they are

- `results[:voltage_levels]["transformer_transitions"]`,
- `results[:provenance]["earth_points"]["points"]`,
- the tables in `results[:inventory]["transformer"]["phase_relations"]`, one per transformer subtype,
- `items` and `locations` of the [cleanup review](@ref spatial-review-keys).

To keep an edit in the report, put the copy back under its key. Two habits follow for code that takes
any result:

- Test for `AbstractVector` and `AbstractDict`, not `Vector` and `Dict`, because a compact
  list is not a `Vector`.
- In a loop that reads several fields of one record, keep the record in a variable
  (`p = points[k]`). On a large case, repeating `points[k]["..."]` rebuilds it every time.

## Find every component behind a Finding

A code raised on many components arrives as one rolled-up Finding.
[`expand_findings`](@ref) returns one per component, so that a loop need not know the
difference:

```@example results
for k in 1:30                                         # 30 loads with a low power factor
    load = deepcopy(net["load"]["h3"])
    load["q_nom"] = 2 .* load["p_nom"]
    net["load"]["low_pf_$k"] = load
end
many = analyze(net)
merged = only(f for f in many.findings if f.code == "W.DOM.LOAD_PF_LOW")
println(merged.detail["count"], " components, for example ", first(merged.detail["components"]))
each = [f.component_id for f in expand_findings(many) if f.code == "W.DOM.LOAD_PF_LOW"]
println(length(each), " Findings after expand_findings")
@assert is_rolled_up(merged) && length(each) == 30 # hide
nothing # hide
```

Treat the `detail` of a merged Finding as read-only too: for some codes the records in
`detail["by_component"]` are built on each read.
[Report consolidation](analysis.md#Report-consolidation) describes when this happens.

## Save a report

A path that ends in `.json` writes all results and Findings. In the file, compact lists
are ordinary arrays:

```@example results
import JSON3
render(report, "report.json")
saved = JSON3.read(read("report.json", String))
println(length(saved.results.provenance.earth_points.points), " earth points in the file, ",
        length(points), " in the report")
@assert length(saved.results.provenance.earth_points.points) == length(points) # hide
rm("report.json") # hide
nothing # hide
```

JSON has no infinity and no not-a-number, so such values are written as `null`.

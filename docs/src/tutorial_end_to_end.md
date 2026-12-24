# From OpenDSS to a solved OPF benchmark

!!! note "External dataset"
    This tutorial uses CC BY-NC-SA data kept in BMOPFDraftData. Set
    `ENV["BMOPF_RESTRICTED_DATA"] = "/path/to/BMOPFDraftData/test/data"`
    before running it. The dataset retains its upstream license and is not
    bundled with BMOPFTools. These dataset examples are shown as code and
    are not executed by the package documentation build.

!!! warning "Known import failure on this deck"
    When this page was checked (December 2026, PowerIO 0.11.12), a deck
    that sets `basefrequency` or `defaultbasefrequency` after `New Circuit`
    imported with a voltage source of `v_magnitude = [0, 0, 0]`. `LV1_14bus`
    does this. `augment_case` then writes zero voltage bounds and raises
    `E.DOM.VMAX_NONPOSITIVE`, and the OPF returns 0 V everywhere. Check
    `net["voltage_source"]` after import. Until the import is fixed, the
    stages below reproduce only on a copy of the deck with those `set`
    lines removed.

This tutorial is for you if you have a utility OpenDSS model and want an OPF
benchmark from it. It takes one real feeder from its OpenDSS deck to a solved,
exported case with an audit trail, through every stage of the preparation
pipeline. Afterward you can run each stage on your own feeder and know which
page covers it in depth.

```
load → analyze → fix → place DERs → augment → re-validate → solve → export
```

Each stage gets one short section here. The focused pages go deeper:

- [Reading augmentation provenance](tutorial_nameplate.md): what the manifest
  says was derived, assumed, or left unknown.
- [From test report to transformer model](tutorial_transformer_tests.md):
  building transformer parameters from test data instead of defaults.
- [Placing DERs](tutorial_ders.md): how the binding constraint moves with the
  network limits; the [VVWO tutorial](tutorial_vvwo.md) adds smart-IBR
  Volt-var/Volt-watt control inside the OPF.
- [Case augmentation](augmentation.md) (guide) and the
  [Augmentation reference](augmentation_reference.md): every pass, flag and
  default of `fix_case`, `add_generators`/`add_ibrs` and `augment_case`.
- [Simplifying a network](tutorial_simplify.md) and
  [Network reduction: which tool?](network_reduction.md): shrinking the
  prepared case.

New to the package? Start with [First case: inspect, solve and verify](first_case.md)
for a bundled example, and return here for the OpenDSS conversion and
preparation steps on the external utility dataset.

Run the code blocks in order in one Julia session with the external dataset
available. These blocks are not executed by the documentation build, so the
build does not check them; inventory counts and findings can change with the
importer version. Companion scripts live in
[`examples/lv1_14bus_walkthrough.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/examples/lv1_14bus_walkthrough.jl)
(analysis) and
[`examples/augment_and_solve.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/examples/augment_and_solve.jl)
(preparation and solve).

The feeder is `LV1_14bus`: a real LV network whose OpenDSS deck declares an
11 kV / 433 V delta-wye transformer, nine cables, four normally-closed switches
(a fifth, normally-open switch is commented out), two single-phase loads and
three neutral grounding reactors. The deck also sets every load to 1 kW
(`batchedit load..* kw=1`).

!!! note "Prerequisites"
    A Julia session with BMOPFTools plus JuMP and Ipopt for the solve
    step: `using Pkg; Pkg.add(["JuMP", "Ipopt"])` in your own environment. If
    you are working from a clone of the repository, the docs environment
    already has everything: `julia --project=docs`. First time with Julia, or
    unsure what any of that means? Start with
    [Installation & first steps](installation.md).

## 1. Load — OpenDSS → BMOPF

[`from_dss`](@ref) parses the OpenDSS model in-process (via
[PowerIO.jl](https://github.com/eigenergy/PowerIO.jl)) and returns the BMOPF
network as a plain `Dict{String,Any}`.

```julia
using BMOPFTools

dss_path = joinpath(ENV["BMOPF_RESTRICTED_DATA"], "LV", "LV1_14bus", "Master.dss")
net = from_dss(dss_path)

for comp in ("bus", "line", "linecode", "switch", "load", "shunt", "voltage_source")
    n = length(get(net, comp, Dict()))
    n > 0 && println(rpad(comp, 16), ": ", n)
end
xfmr = get(net, "transformer", Dict())
println(rpad("transformer", 16), ": ", sum(length(v) for v in values(xfmr) if v isa Dict; init=0),
        "  (", join(keys(xfmr), ", "), ")")
```

`from_dss` reports what it could not convert: the `Warning` it prints lists
every piece of OpenDSS information that has no BMOPF representation and was
dropped (here mostly fields such as the voltage source's `basemva` and the
linecode classes that the per-line impedances replace). The console preview
shows one line per diagnostic class. The full list stays inspectable at
`net["_meta"]["powerio_warnings"]`, and the same diagnostics
reach [`analyze`](@ref) as findings (see
[Ingest warnings](@ref ingest-warnings)).

## 2. Analyze & diagnose

[`analyze`](@ref) runs fifteen passes (inventory, connectivity, voltage levels,
provenance, schema, completeness, domain rules, redundancy, integrity, spec
conformance, benchmark readiness, and more) and returns a
[`SummaryReport`](@ref). Each diagnostic is a [`Finding`](@ref) with a stable
dot-separated code; see [Analysis & reports](analysis.md) for what each pass
computes and the [finding-code reference](findings.md) for the full catalog.

```julia
report = analyze(net)
render(report, "LV1_14bus_case_report.md")      # save for review
println("ERRORs   : ", length(errors(report)))
println("WARNINGs : ", length(warnings(report)))
println("INFOs    : ", length(infos(report)))
```

Match findings on their code, never on message text. On a utility import the
warnings typically flag structural details such as degree-1 buses with
nothing attached (`W.CONN.DANGLING`, here switch and stub endpoints) and
lines without a current rating (`W.PROV.I_MAX_ABSENT`). The feeder has no
local generation: `report.results[:operational]["passive_feeder"]` is true.
A passive load feeder imports by construction, so that is recorded as a fact
rather than raised as a warning. It does mean there is nothing for an OPF to
optimize yet; the DER-placement step below adds it. The missing operating
bounds show up as INFO findings such as `I.PRE.NO_VOLT_BOUNDS`, which the
augmentation step fills.

```julia
for f in warnings(report)
    println("WARN  [", f.code, "]  ", f.message)
end
```

The full report renders to a terminal or a Markdown file. Its one-line
modeling-convention statement (wires per voltage level, grounding style, line
models) makes the case's implicit assumptions explicit:

```julia
render(report, stdout)
```

## 3. Fix — structural repair

[`fix_case`](@ref) applies idempotent structural repairs and returns the
repaired network plus a [`TransformationManifest`](@ref) recording every change.
The default [`FixRecipe`](@ref) runs the exact and scope-reducing repairs
(largest connected component, series-line merging, zero-load removal, satisfied
source-bus bounds, earthed ideal conductors); the passes that idealize
impedances or change OPF physics are opt-in. The
[`fix_case` pass table](@ref fix) lists all eleven. On this feeder the
manifest shows the stub lines and their leaf buses removed, and the lines at
buses where the linecode changes left unmerged.

```julia
net_fixed, fix_mf = fix_case(net; recipe = FixRecipe())

render_manifest(fix_mf)
```

Structural repairs can leave unused records in the `linecode` catalog when
lines are merged or converted to switches. Inspect the surviving lines and their
references when checking limits; an unused linecode does not describe an active
branch. The readback in Step 5 follows those references without deleting records.

## 4. Place DERs

The feeder is passive, so there is nothing for an OPF to optimize yet.
[`add_ibrs`](@ref) (and its sibling [`add_generators`](@ref)) declare a DER
fleet with a recipe and let the library choose buses from the network's own
semantics, recording every field it writes. Here a `:load_following` recipe
places one PV IBR on each load bus. The
[augmentation guide](@ref "Choosing a placement strategy") maps the other
strategies to research questions.

```julia
ibr_recipe = IBRRecipe(
    strategy     = :load_following,   # one PV IBR per load bus
    s_fraction   = 5.0,               # s_max = 5 × local load
    s_to_p_ratio = 0.90,              # leave VA headroom for reactive support
    cost_basis   = :uniform, der_cost_uniform = 0.2,   # cheaper than the slack
)

net_der, der_mf = add_ibrs(net_fixed; recipe = ibr_recipe)

render_manifest(der_mf)
```

## 5. Augment — standards-grounded gap-filling

[`augment_case`](@ref) fills missing bounds and costs without overwriting any
value already present, and records each fill's rule and confidence tag in
the manifest. The voltage and reactive-capability passes draw on EN 50160 and
EN 50549-1 (the P-based cos φ = 0.90 rule does not reproduce IEEE 1547-2018;
see [Pass 3](@ref "Pass 3 — Generation")). Synthetic thermal estimation is
opt-in: `AugmentationRecipe()` has `apply_thermal = false`.

```julia
net_ready, aug_mf = augment_case(net_der; recipe = AugmentationRecipe())

render_manifest(aug_mf)
```

Read the current limits that are actually present. A line's own `i_max` takes
precedence over its referenced linecode's `i_max`. Reading only the linecodes
therefore misses line-level overrides. The following loop reports the selected
current-limit array in amperes and its storage location for each surviving line;
the location does not establish how the rating was obtained:

```julia
linecodes = get(net_ready, "linecode", Dict())
for (line_id, line) in sort(collect(net_ready["line"]); by = first)
    imax = get(line, "i_max", nothing)
    location = "line"
    if imax === nothing
        lc_id = get(line, "linecode", nothing)
        lc = get(linecodes, lc_id, Dict())
        imax = get(lc, "i_max", nothing)
        location = "linecode $(lc_id)"
    end
    println(rpad(line_id, 36),
            imax === nothing ? "no i_max on line or referenced linecode" :
                               string("i_max = ", imax, " A (", location, ")"))
end
println("New i_max writes in this augmentation: ",
        count(e -> e.field == "i_max" && e.new_value !== nothing, aug_mf.entries))
```

This readback shows the stored limits, not which augmentation passes ran.
An absent `i_max` does not rule out a separate `s_max` limit. Use the manifest
to distinguish newly written values from limits that were already present
before augmentation.

!!! warning "Absent ratings stay absent"
    The tutorial's source DSS files declare neither `normamps` nor `emergamps`,
    so its lines carry no `i_max` after `from_dss` (see
    [Line ratings](@ref dss-line-ratings)), and the default augmentation
    above adds none, so the OPF has no line `i_max` to enforce. Saved networks
    from older imports can still hold `i_max` arrays that materialize the
    OpenDSS 600 A default; re-import from the source DSS to remove them. Do
    not remove ratings merely because they equal 600 A: explicit ratings can
    have that value too. Zero is a binding limit, not a marker for an absent one.

If your study explicitly calls for synthetic ampacity estimates, select
`AugmentationRecipe(apply_thermal = true)`; it fills only eligible linecodes
that lack `i_max` and tags each estimate `:heuristic`. Read the
[thermal pass](@ref "Pass 2 — Thermal limits") reference for its resistance lookup and
applicability limits before relying on the numbers.

A transformer's thermal limit is a different mechanism: its nameplate
`s_rating` is stored in VA, and the OPF enforces its winding power limits.
`augment_case` does not infer a transformer thermal rating.

## 6. Re-validate

Re-running [`analyze`](@ref) on the prepared case shows what the pipeline
actually changed. Raw counts say little; the useful signal is which finding
codes appeared and disappeared, so the block diffs them:

```julia
report2 = analyze(net_ready)

all_codes(r) = Set(f.code for f in [errors(r); warnings(r); infos(r)])
before, after = all_codes(report), all_codes(report2)

println("ERRORs   : ", length(errors(report)),   " → ", length(errors(report2)))
println("WARNINGs : ", length(warnings(report)), " → ", length(warnings(report2)))
println("Cleared  : ", join(sort(collect(setdiff(before, after))), ", "))
println("New      : ", join(sort(collect(setdiff(after, before))), ", "))
```

Augmentation clears `I.PRE.NO_VOLT_BOUNDS`: every bus now carries voltage
bounds. Bounds being present does not make the OPF solvable; the solve in
Step 7 checks that. New INFO codes are consequences of the fills (e.g.
`I.PROV.OVERLAPPING_VOLTAGE_BOUNDS` notes that the phase-to-ground and
phase-to-neutral envelopes now coexist). `passive_feeder` is now false:
the DER-placement step gave the feeder local active capacity, and that pass
counts both dispatchable `generator` units and the `ibr` fleet we placed (a PV
IBR on each load bus, sized well above the local load), so the feeder is no
longer a passive import. `W.CONN.DANGLING` also disappears, because
`fix_case` removed the dangling stubs in Step 3; gap-filling does not change
structure. Read each new warning by code as well. Re-validation is a diff to
be read, not a score to be zeroed.

## 7. Solve

`solve_opf` lives in a package extension that loads once JuMP and a solver
such as Ipopt are present. It solves the four-wire IVR-EN model
(see [Optimal power flow](opf.md)) and returns a result dictionary mirroring the
network structure (see [OPF result dictionary](results.md)).

```julia
using JuMP, Ipopt

optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)
result = solve_opf(net_ready; optimizer = optimizer, per_unit = true)

println("Termination : ", result["termination_status"])
println("Cost rate   : ", round(result["objective"]; sigdigits = 6), " \$/h")
```

Expect a negative objective: the PV fleet placed in Step 4 is priced below
the slack and sized at five times the local load, so the PV runs at its
available power and the feeder exports the surplus. Negative grid import is
revenue at the slack price, hence a negative cost.

### Inspecting the result dictionary

`result` is a plain `Dict{String,Any}` in SI units whose structure mirrors the
network: top-level keys are component types, then component id, then terminal.
The full field reference is in [OPF result dictionary](results.md); here we read
a few solved quantities directly:

```julia
b = "b2656"                                    # a load bus with a 1-phase customer
println("Bus '", b, "' terminal voltages (V):")
for (t, v) in sort(collect(result["bus"][b]); by = first)
    println("  terminal ", rpad(t, 3), " |V| = ", round(v["vm"]; digits = 2))
end

# Total active power imported from the grid = Σ ps over the source phases.
src    = first(values(result["voltage_source"]))
p_grid = sum(v["ps"] for v in values(src))
println("\nGrid import : ", round(p_grid / 1e3; digits = 2), " kW")
println("Network loss: ", round(result["losses"]["p_loss"] / 1e3; digits = 2), " kW")
```

Look at the fourth terminal: the neutral at `b2656` sits above ground, not
at 0 V. The single-phase load and PV on this bus load the phases unevenly,
the imbalance current returns through the neutral conductor, and the neutral
point shifts. The phase-to-neutral voltages the customer sees therefore
differ from the phase-to-ground magnitudes. The four-wire model resolves
this shift; a Kron-reduced three-wire model would set the neutral to 0 V.
Grid import is negative, as anticipated above: the feeder exports the PV
surplus.

### Profiling the solution

[`profile_solution`](@ref) checks the result against the network bounds,
flagging violations, near-active constraints, and residuals, without access to
solver internals, and returns a [`SolutionReport`](@ref):

```julia
sol_report = profile_solution(net_ready, result)

println("Solution ERRORs   : ", length(errors(sol_report)))
println("Solution WARNINGs : ", length(warnings(sol_report)))

render_solution(sol_report, stdout)
```

!!! tip "When the OPF is infeasible"
    If `solve_opf` reports an infeasible status, swap in
    `solve_feasibility_opf`, which relaxes the problem with elastic current
    slacks, then call `diagnose_infeasibility` to rank the buses absorbing the
    most slack. The [Bounds & feasibility](bounds/index.md) chapter explains how
    to trust and act on the solver's verdict.

## 8. Export

To inspect the exported network interactively, drag and drop the BMOPF case JSON
onto [Tellegen](https://tellegen.dev/). Bus `latitude`/`longitude` fields are
preserved by default; coordinates are optional. See
[Visualizing a case with Tellegen](visualization.md) for the steps and the
`include_coordinates=false` option for strict BMOPF schema consumers.

[`write_bmopf`](@ref) serializes the benchmark-ready case.
[`manifest_to_dict`](@ref) turns each manifest into a JSON-serializable `Dict`,
giving every downstream consumer a complete, auditable record of what was
repaired, placed, and filled.

The solved result and the solution report export the same way:
[`write_result`](@ref) writes the result dict to JSON (read it back with
[`read_result`](@ref)), and [`render_solution`](@ref) writes the human-readable
report to a Markdown file when given a path instead of an `IO`.

```julia
out_dir = mktempdir()
write_bmopf(net_ready, joinpath(out_dir, "LV1_14bus_ready.json"))     # the case
write_result(result,   joinpath(out_dir, "LV1_14bus_result.json"))    # solved values
render_solution(sol_report, joinpath(out_dir, "LV1_14bus_report.md")) # the report

manifests = Dict(
    "fix"     => manifest_to_dict(fix_mf),
    "der"     => manifest_to_dict(der_mf),
    "augment" => manifest_to_dict(aug_mf),
)

# The manifests are plain dicts: write them next to the case with any JSON
# library, and the audit trail ships with the benchmark.
using JSON3
open(io -> JSON3.write(io, manifests), joinpath(out_dir, "LV1_14bus_manifests.json"), "w")

# The result JSON round-trips back to an identical dict.
roundtrip = read_result(joinpath(out_dir, "LV1_14bus_result.json"))
println("Result JSON round-trips : ",
        roundtrip["bus"] == result["bus"])

println("Wrote case, result, report, and manifests to ", out_dir)
println("Captured ", sum(length(m["entries"]) for m in values(manifests)),
        " transformation entries across the three manifests")
```

To check the solved case in more depth, continue with
[Trust but verify](tutorial_trust_but_verify.md); to shrink the prepared case
before a study, see [Network reduction: which tool?](network_reduction.md).

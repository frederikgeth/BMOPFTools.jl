# Reading augmentation provenance: derived, assumed, unknown

!!! note "External dataset"
    This tutorial uses CC BY-NC-SA data kept in BMOPFDraftData. Set
    `ENV["BMOPF_RESTRICTED_DATA"] = "/path/to/BMOPFDraftData/test/data"`
    before running it. The dataset retains its upstream license and is not
    bundled with BMOPFTools. These dataset examples are shown as code and
    are not executed by the package documentation build.

This tutorial is for you if you prepare cases with [`augment_case`](@ref) and
need to say, for each value it wrote, where that value came from. Afterward
you can sort a manifest's entries into what was derived from a standard, what
was assumed, and what was left unknown, and decide which to check before
publishing.

Real network data arrives incomplete. A cable has an impedance but no current
rating; a bus has a nominal voltage but no operating envelope; a feeder has
loads but nothing dispatchable to optimize. Turning that into a model an OPF
can respect means writing numbers the source never gave you, and the study is
only as defensible as the record of where each one came from. BMOPFTools
records every value a preparation pass writes in a **manifest**, together
with the rule that produced it and a **confidence tag**. This tutorial takes
one incomplete feeder through `augment_case` and reads that provenance back
out.

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`; the augmentation passes need no
    solver. The [Case augmentation](augmentation.md) guide explains the
    workflow, and the [Augmentation reference](augmentation_reference.md)
    lists every pass and rule.

## 1. An incomplete case

We start from a small LV feeder and, to mimic datasheets that list conductor
impedances but no ampacities, strip the current ratings. The case is still
valid, but as an OPF it says little: with no voltage bounds nothing can be
infeasible, and with no ratings no current limit can bind.

```julia
using BMOPFTools, Printf

raw = parse_bmopf(joinpath(ENV["BMOPF_RESTRICTED_DATA"], "LV", "lv1_14bus.json"))
for (_, lc) in raw["linecode"]; delete!(lc, "i_max"); end   # datasheets w/o ratings

n_bus_no_bounds = count(b -> !haskey(b, "v_min"), values(raw["bus"]))
n_lc_no_rating  = count(lc -> !haskey(lc, "i_max"), values(raw["linecode"]))
(buses_without_bounds = "$n_bus_no_bounds / $(length(raw["bus"]))",
 linecodes_without_rating = "$n_lc_no_rating / $(length(raw["linecode"]))")
```

## 2. Fill the gaps — and record where each number came from

[`augment_case`](@ref) fills only what is missing, never overwriting, and returns
the augmented network together with a [`TransformationManifest`](@ref). It never
mutates its input. The thermal pass is off by default, so the recipe enables it
here; without `apply_thermal = true` the stripped linecodes stay unrated.

```julia
recipe  = AugmentationRecipe(apply_thermal = true)
net, mf = augment_case(raw; recipe)
length(mf.entries)   # one entry per value written (or deliberately skipped)
```

Each entry carries a `confidence` tag. Grouping the written values by tag
sorts them from values traceable to a standard to values that are your
choice:

```julia
tier(c) = c === :standard  ? "1. standards-derived" :
          c === :heuristic ? "2. heuristic (estimate or numerical default)" :
          c === :synthetic ? "3. synthetic (design choice)" :
                             String(c)

byt = Dict{String,Int}()
for e in mf.entries
    e.new_value === nothing && continue          # skips are recorded too
    byt[tier(e.confidence)] = get(byt, tier(e.confidence), 0) + 1
end
sort(collect(byt))
```

One representative rule from each kind, so the tags are concrete:

```julia
seen = String[]
for e in mf.entries
    (e.new_value === nothing || e.rule in seen) && continue
    push!(seen, e.rule)
    @printf("[%-9s] %-30s → %s.%s\n", e.confidence, e.rule[1:min(30,end)],
            e.component_type, e.field)
end
```

Reading those tiers back as engineering judgment:

- **Standards-derived** (`:standard`): the rule is traceable to a published
  standard. The low-voltage envelopes use EN 50160 (`EN50160:2010§4.2.2`), and the
  slack cost follows the form the Task Force spec fixes
  (`TFspec_Eq135_slack_generation`); the spec fixes the form of the cost term,
  not its value, so the 1.0 \$/kWh default (`slack_cost`) is yours to choose.
  Traceability does not make the value applicable everywhere: confirm the jurisdiction, voltage class, revision,
  planning/operational purpose, and any local connection agreement before using
  the value in a published study.
- **Heuristic** (`:heuristic`): three kinds of value share this tag. The thermal
  ratings (`heuristic_ampacity_estimate`): the pass takes the earth-return
  resistance out of the diagonal resistance R₁₁, uses the rest as a size
  fingerprint and looks up a working ampacity. This is not a
  standards-conformant rating: a resistance does not identify the conductor's
  material, class, temperature or installation (see the
  [thermal pass](@ref "Pass 2 — Thermal limits")). On this feeder the
  effect is visible in the notes: the resistances are above their 20 °C values,
  and a 185 mm² copper linecode matches the 120 mm² row. Only linecodes whose
  impedance classification and resistance recovery meet
  `thermal_min_confidence` (default `:medium`) are rated; the `:high` /
  `:medium` / `:low` tags appear only on the skip entries, where they report that
  classification, not ampacity confidence. Check every estimate against your
  real conductor schedule before publishing. The second kind is the loose
  guard bounds (`solver_regularisation` on `v_min`/`v_max`) and the
  instantaneous unbalance limit `vuf_max`: study policies, not physical claims.
  The third is the voltage window of medium- and high-voltage buses
  (`planning_practice`), which no standard states.
- **Synthetic** (`:synthetic`): design choices. These appear when you place
  dispatchable generation, which is a scenario choice rather than a fact. Placement
  goes before `augment_case`, so the generation pass gives the new generators
  their reactive bounds (see
  [Order of the operations](@ref why-this-sequence)):

```julia
raw_der, der_mf = add_generators(raw)
net_der, _      = augment_case(raw_der; recipe)
[(e.rule, e.confidence) for e in der_mf.entries if e.confidence === :synthetic] |> unique
```

## 3. What must stay unknown

The passes fill what can be defaulted with a stated rule and leave the rest.
The confidence tag tells you what to revisit:

- A conductor's material and installation cannot be recovered from a resistance
  alone, so the ampacity is a heuristic estimate, tagged `:heuristic` rather than
  presented as a standard, and written only when the thermal pass is requested.
- Values a datasheet omits, such as a transformer's core-loss branch or a
  load's ZIP split, are not invented. By default `augment_case` adds no such
  field; it fills operating envelopes, not missing physics. The one exception
  is opt-in: the [reference-unit pass](@ref howto-transformer-units) copies a
  transformer's leakage and core losses from a published unit of a region you
  name, tagged `:heuristic` and recorded unit by unit.
- Where to place DER, and how large, is a study input, not a derivable
  quantity. [`add_generators`](@ref) records every placement as a
  `:synthetic` entry with its stated strategy; it never places at random.

## 4. Provenance travels with the case

The manifest serializes, so the augmented case and its provenance can ship as
a pair, `case.json` and `case_manifest.json`, and every default stays
auditable after the study:

```julia
sort(collect(keys(manifest_to_dict(mf))))
```

For the human-readable view, `render_manifest(mf)` prints the full diff
grouped by component. A benchmark is only as defensible as its
least-documented default; the tag on every number tells the next reader or
reviewer which values to check first.

!!! tip "Where to go next"
    The [Augmentation reference](augmentation_reference.md) documents every
    pass and rule; the [conversion guide](conversion.md) covers importing
    OpenDSS data in the first place. Once the model is built and solved,
    [Trust but verify](tutorial_trust_but_verify.md) checks the solution as
    carefully as this page documented the inputs.

# Scenario edits: opt-in, previewable physical changes to a study case (#135).
#
# Unlike `augment_case` (gap-filling of absent study bounds) and `fix_case`
# (structural repairs), a scenario edit deliberately changes the represented
# physics: a source setpoint, a load law, a connection, a grounding point. Each
# edit plans its changes against the case it receives, and `apply_scenario`
# commits exactly the plan `preview_scenario` reports, so the two cannot differ.
#
# Shared contract (see docs/src/augmentation.md, "Scenario edits"):
# - The input is never mutated; `apply_scenario` returns an independent copy.
# - Explicitly selected objects must be eligible (otherwise `ArgumentError`).
#   Objects reached through a selection rule (such as `:all`) that are not
#   eligible are skipped and reported as `I.SCENARIO.EXCLUDED` Findings with a
#   stable reason code.
# - `:target` edits are idempotent. `:scale` edits multiply a recorded baseline,
#   not the current value, so applying "+5 %" twice gives +5 %, not +10.25 %.
#   The baseline is kept in `net["extras"]["scenario_provenance"]` so the rule
#   survives `write_bmopf`/`parse_bmopf`; `compound=true` opts out explicitly.

"""
    ScenarioEdit

Supertype of the scenario edits accepted by [`apply_scenario`](@ref),
[`preview_scenario`](@ref) and [`CaseScenario`](@ref)'s `edits` field.
Implemented edits: [`SourceVoltageEdit`](@ref), [`LoadLawEdit`](@ref),
[`DeltaLoadEdit`](@ref), [`GroundingEdit`](@ref), [`ServicePhaseEdit`](@ref).
"""
abstract type ScenarioEdit end

"""
    ScenarioPreview

Planned effect of a list of [`ScenarioEdit`](@ref)s, returned by
[`preview_scenario`](@ref) without copying or changing the case.

Fields
------
- `name`       — scenario name
- `selections` — one entry per edit: `"edit"` (its type name) and `"selected"`
                 (the component ids it will change, in application order)
- `entries`    — the [`TransformEntry`](@ref) records `apply_scenario` will write
- `findings`   — edit Findings, including `I.SCENARIO.EXCLUDED` exclusions
"""
struct ScenarioPreview
    name       :: String
    selections :: Vector{Dict{String,Any}}
    entries    :: Vector{TransformEntry}
    findings   :: Vector{Finding}
end

# Recipe record stored in the manifest: the scenario name and each edit's type
# and parameters, in application order.
struct ScenarioEditRecord
    name  :: String
    edits :: Vector{Dict{String,Any}}
end

_edit_to_dict(e::ScenarioEdit) = Dict{String,Any}(
    "type" => string(nameof(typeof(e))),
    "parameters" => Dict{String,Any}(string(k) => _jsonable(getfield(e, k))
                                     for k in fieldnames(typeof(e))))

# Edits nested in a recipe (such as `CaseScenario.edits`) serialize with their
# parameters instead of as an opaque string.
_jsonable(e::ScenarioEdit) = _edit_to_dict(e)

const _SCENARIO_PROVENANCE_KEY = "scenario_provenance"

_scenario_baseline_key(family, id, field) = "$family/$id/$field"

function _scenario_provenance(net)
    extras = get(net, "extras", nothing)
    extras isa AbstractDict || return nothing
    prov = get(extras, _SCENARIO_PROVENANCE_KEY, nothing)
    prov isa AbstractDict ? prov : nothing
end

# Recorded baseline for one field, or `nothing`. A malformed record is an error:
# silently ignoring it would let a `:scale` edit compound.
function _scenario_baseline(net, family, id, field)
    prov = _scenario_provenance(net)
    prov === nothing && return nothing
    rec = get(prov, _scenario_baseline_key(family, id, field), nothing)
    rec === nothing && return nothing
    rec isa AbstractDict && haskey(rec, "baseline") || throw(ArgumentError(
        "extras.$_SCENARIO_PROVENANCE_KEY[\"$(_scenario_baseline_key(family, id, field))\"] " *
        "must be an object with a \"baseline\" entry"))
    rec["baseline"]
end

# The planning state threaded through the edits of one scenario. `net` is the
# working case: the caller's own dict during a preview of the first edit, and
# the private copy afterwards. Planning functions never write to `net`; they
# return a list of field writes that `_commit_plan!` applies.
mutable struct _ScenarioPlan
    name       :: String
    entries    :: Vector{TransformEntry}
    findings   :: Vector{Finding}
    selections :: Vector{Dict{String,Any}}
    baselines  :: Vector{Tuple{String,Dict{String,Any}}}
end
_ScenarioPlan(name) = _ScenarioPlan(name, TransformEntry[], Finding[],
                                    Dict{String,Any}[], Tuple{String,Dict{String,Any}}[])

function _scenario_exclude!(plan, edit, family, id, reason, detail=Dict{String,Any}())
    d = merge(Dict{String,Any}("edit" => string(nameof(typeof(edit))),
                               "reason" => reason), detail)
    push!(plan.findings, Finding(INFO, "I.SCENARIO.EXCLUDED", :scenario, Symbol(family), id,
        "$family '$id' was not selected by $(nameof(typeof(edit))): $reason.", d))
end

function _validate_scenario_name(name)
    isempty(strip(name)) && throw(ArgumentError("scenario name must not be empty"))
end

# Validate the edit list itself (types, not data). Accepts any iterable.
function _scenario_edit_list(edits)
    list = collect(edits)
    all(e -> e isa ScenarioEdit, list) ||
        throw(ArgumentError("expected ScenarioEdit entries, got $(unique(typeof.(list)))"))
    list
end

# Plan every edit in order. Each edit after the first sees the effect of the
# ones before it, so a preview must commit to a private copy as soon as there
# is a second edit; a single-edit preview never copies.
function _plan_scenario(net::Dict{String,Any}, edits, name; commit::Bool)
    _validate_scenario_name(name)
    list = _scenario_edit_list(edits)
    plan = _ScenarioPlan(String(name))
    work = commit || length(list) > 1 ? deepcopy(net) : net
    for edit in list
        writes = _plan_edit(work, edit, plan)
        if work !== net
            # Commit baselines with the writes, so a later edit of the same
            # field scales the original value rather than this edit's result.
            _commit_writes!(work, writes)
            _commit_baselines!(work, plan)
        end
    end
    work, plan
end

# A planned field write: `path` is the chain of dict keys from the case root.
struct _FieldWrite
    path  :: Vector{String}
    value :: Any
end

# A write of this value deletes the field.
struct _DeleteField end
const _DELETE_FIELD = _DeleteField()

function _commit_writes!(net, writes::Vector{_FieldWrite})
    for w in writes
        d = net
        for k in w.path[1:end-1]
            d = get!(d, k, Dict{String,Any}())   # e.g. the first shunt of a case
        end
        if w.value === _DELETE_FIELD
            delete!(d, w.path[end])
        else
            d[w.path[end]] = deepcopy(w.value)
        end
    end
end

function _commit_baselines!(net, plan::_ScenarioPlan)
    isempty(plan.baselines) && return
    extras = get!(net, "extras", Dict{String,Any}())
    extras isa AbstractDict || throw(ArgumentError("net[\"extras\"] must be an object"))
    prov = get!(extras, _SCENARIO_PROVENANCE_KEY, Dict{String,Any}())
    for (key, rec) in plan.baselines
        haskey(prov, key) || (prov[key] = deepcopy(rec))
    end
end

"""
    preview_scenario(net, edits; name="scenario") -> ScenarioPreview

Plan `edits` (a vector of [`ScenarioEdit`](@ref)s, applied in order) without
changing `net`. The result lists the selected components, the field changes
and the Findings, including the components a selection rule skipped
(`I.SCENARIO.EXCLUDED`). [`apply_scenario`](@ref) runs the same planning code
and commits exactly these entries. Malformed edits and ineligible explicit
selections raise the same `ArgumentError` as `apply_scenario`.
"""
function preview_scenario(net::Dict{String,Any}, edits; name::AbstractString="scenario")
    _, plan = _plan_scenario(net, edits, name; commit=false)
    ScenarioPreview(plan.name, plan.selections, plan.entries, plan.findings)
end

"""
    apply_scenario(net, edits; name="scenario") -> (net′, manifest)

Apply `edits` (a vector of [`ScenarioEdit`](@ref)s) in order to an independent
deep copy of `net`, and return it with a [`TransformationManifest`](@ref).
`net` is never mutated. Each edit sees the result of the edits before it.

The manifest's `recipe` records the scenario name and every edit's parameters;
its `entries` record each field change with old and new values; its
`edit_findings` hold the edit Findings, including components a selection rule
skipped (`I.SCENARIO.EXCLUDED`). `findings_before`/`findings_after` are the
usual [`benchmark_readiness_check`](@ref) snapshots.

A scenario edit changes the represented physics. It does not retune limits,
bases, declarations or other devices to keep the case feasible, and a
successful edit is not evidence that the resulting case is feasible.

Baselines for `:scale` edits are stored in `net′["extras"]["scenario_provenance"]`,
keyed by `"<family>/<id>/<field>"`, so that re-applying a scale to an edited
(or written and re-parsed) case multiplies the original value, not the edited one.
"""
function apply_scenario(net::Dict{String,Any}, edits; name::AbstractString="scenario")
    out, plan = _plan_scenario(net, edits, name; commit=true)
    before = Finding[]; after = Finding[]
    benchmark_readiness_check(net, before); benchmark_readiness_check(out, after)
    record = ScenarioEditRecord(plan.name, [_edit_to_dict(e) for e in _scenario_edit_list(edits)])
    out, TransformationManifest(string(Dates.now()), record, plan.entries, before, after,
                                plan.findings)
end

_recipe_to_dict(r::ScenarioEditRecord) = Dict{String,Any}(
    "type" => "ScenarioEditRecord",
    "parameters" => Dict{String,Any}("name" => r.name, "edits" => r.edits))

# ── SourceVoltageEdit (#418) ─────────────────────────────────────────────────

"""
    SourceVoltageEdit(; source_ids=:all, mode=:scale, factor=nothing,
                        v_magnitude=nothing, compound=false)

Change the AC voltage-magnitude setpoint `v_magnitude` of selected
`voltage_source` elements. A [`ScenarioEdit`](@ref) for
[`apply_scenario`](@ref) (issue #418).

Selection
---------
- `source_ids` — a vector of source ids, or `:all`. An explicit id that is
  unknown, duplicated or ineligible raises an `ArgumentError`; under `:all`, an
  ineligible source is skipped and reported as `I.SCENARIO.EXCLUDED` with
  `reason` one of `unresolved_terminal_roles`, `malformed_setpoint`,
  `no_phase_terminal` or `time_varying_setpoint`.

Modes
-----
- `mode = :scale` multiplies the **baseline** magnitude of each phase-role
  terminal by `factor` (finite, > 0). Terminal roles come from the case's
  terminal conventions, not from label spelling. Neutral and earth entries
  are left as they are. The baseline is the value recorded in
  `extras.scenario_provenance` by the first edit that touched this field, or
  the current value if there is none, so a repeated scale does not compound.
  `compound = true` multiplies the current value instead.
- `mode = :target` sets the magnitudes to `v_magnitude` [V], a vector with one
  entry per `terminal_map` entry (applied to every selected source) or a
  `Dict` from source id to such a vector. The value is the terminal's potential
  relative to the reference, exactly as the source's own `v_magnitude` is read.
  Entries at neutral and earth terminals must equal the current values.

`v_angle` is never changed. No other field is touched: bus declarations and
bounds, transformer ratings and taps, load `v_nom`, other sources and per-unit
bases all keep their values. This mirrors OpenDSS `Vsource.pu` as an operating
setpoint, but `factor` is relative to the authored baseline, not to `basekv`.

If an edited source shares an AC island (lines, closed switches, transformers)
with a source that is not edited, `W.SCENARIO.SOURCE_REFERENCE_CHANGED` reports
the island's sources; nothing else is changed to reconcile them. A source whose
`time_series` scales `v_magnitude` is not supported in this release.

# Example
```julia
high, manifest = apply_scenario(net, [SourceVoltageEdit(factor=1.05)]; name="high_v")
```
"""
Base.@kwdef struct SourceVoltageEdit <: ScenarioEdit
    source_ids  :: Union{Vector{String},Symbol} = :all
    mode        :: Symbol = :scale
    factor      :: Union{Float64,Nothing} = nothing
    v_magnitude :: Union{Vector{Float64},Dict{String,Vector{Float64}},Nothing} = nothing
    compound    :: Bool = false
end

_svedit_real(x) = x isa Real && !(x isa Bool) && isfinite(x)

function _validate_edit(e::SourceVoltageEdit)
    e.mode in (:scale, :target) ||
        throw(ArgumentError("SourceVoltageEdit mode must be :scale or :target, got :$(e.mode)"))
    if e.source_ids isa Symbol
        e.source_ids === :all ||
            throw(ArgumentError("SourceVoltageEdit source_ids must be :all or a vector of ids"))
    else
        isempty(e.source_ids) && throw(ArgumentError("SourceVoltageEdit source_ids must not be empty"))
        length(unique(e.source_ids)) == length(e.source_ids) ||
            throw(ArgumentError("SourceVoltageEdit source_ids contains duplicates"))
    end
    if e.mode === :scale
        e.factor === nothing && throw(ArgumentError("mode = :scale requires a factor"))
        e.v_magnitude === nothing ||
            throw(ArgumentError("mode = :scale does not take v_magnitude; use mode = :target"))
        isfinite(e.factor) && e.factor > 0 ||
            throw(ArgumentError("SourceVoltageEdit factor must be finite and positive, got $(e.factor)"))
    else
        e.v_magnitude === nothing && throw(ArgumentError("mode = :target requires v_magnitude"))
        e.factor === nothing ||
            throw(ArgumentError("mode = :target does not take a factor; use mode = :scale"))
        e.compound && throw(ArgumentError("compound applies only to mode = :scale"))
        vecs = e.v_magnitude isa Dict ? collect(values(e.v_magnitude)) : [e.v_magnitude]
        all(v -> !isempty(v) && all(x -> isfinite(x) && x >= 0, v), vecs) ||
            throw(ArgumentError("target v_magnitude must be nonempty, finite and nonnegative"))
        if e.v_magnitude isa Dict && e.source_ids isa Vector
            Set(keys(e.v_magnitude)) == Set(e.source_ids) || throw(ArgumentError(
                "target v_magnitude keys must equal source_ids"))
        end
    end
    nothing
end

# Eligibility of one source: (phase positions, reason). `reason === nothing`
# means eligible.
function _svedit_eligibility(net, sid, vs, roles)
    vs isa AbstractDict || return (Int[], "malformed_setpoint")
    tm = get(vs, "terminal_map", nothing)
    mags = get(vs, "v_magnitude", nothing)
    angs = get(vs, "v_angle", nothing)
    (tm isa AbstractVector && mags isa AbstractVector && angs isa AbstractVector &&
     length(mags) == length(tm) && length(angs) == length(tm) &&
     all(x -> _svedit_real(x) && x >= 0, mags) && all(_svedit_real, angs)) ||
        return (Int[], "malformed_setpoint")
    ts = get(vs, "time_series", nothing)
    ts isa AbstractDict && haskey(ts, "v_magnitude") && return (Int[], "time_varying_setpoint")
    ctx = _device_index_context(net, "voltage_source", sid, vs; roles)
    ctx.evidence["reason"] === nothing || return (Int[], "unresolved_terminal_roles")
    phases = findall(==("phase"), ctx.evidence["resolved_roles"])
    isempty(phases) && return (Int[], "no_phase_terminal")
    (phases, nothing)
end

# AC islands for the reference-consistency check: lines, closed switches and
# every transformer (electrically coupled, unlike galvanic islands).
function _svedit_ac_islands(net)
    ds = _DisjointSets{String}()
    foreach(b -> _ds_find!(ds, b), keys(get(net, "bus", Dict())))
    link(a, b) = a isa AbstractString && b isa AbstractString && _ds_union!(ds, a, b)
    for kind in ("line", "switch"), (_, c) in get(net, kind, Dict())
        c isa AbstractDict || continue
        kind == "switch" && get(c, "open_switch", false) === true && continue
        link(get(c, "bus_from", nothing), get(c, "bus_to", nothing))
    end
    for (subtype, sub) in get(net, "transformer", Dict())
        sub isa AbstractDict || continue
        for (_, c) in sub
            c isa AbstractDict || continue
            if subtype in WINDING_LIST_SUBTYPES
                buses = [get(w, "bus", nothing) for w in get(c, "windings", []) if w isa AbstractDict]
                for k in 2:length(buses)
                    link(buses[1], buses[k])
                end
            else
                link(get(c, "bus_from", nothing), get(c, "bus_to", nothing))
            end
        end
    end
    ds
end

function _plan_edit(net, e::SourceVoltageEdit, plan::_ScenarioPlan)
    _validate_edit(e)
    sources = get(net, "voltage_source", Dict())
    roles = _index_roles(net)
    explicit = e.source_ids isa Vector
    candidates = explicit ? copy(e.source_ids) : sort!(collect(keys(sources)))
    if explicit
        for sid in candidates
            haskey(sources, sid) || throw(ArgumentError("unknown voltage_source '$sid'"))
        end
    end
    if e.v_magnitude isa Dict && !explicit
        for sid in keys(e.v_magnitude)
            haskey(sources, sid) || throw(ArgumentError("unknown voltage_source '$sid' in target v_magnitude"))
        end
    end
    writes = _FieldWrite[]
    selected = String[]
    for sid in candidates
        vs = sources[sid]
        # A per-source target selects only the sources it names.
        if e.v_magnitude isa Dict && !explicit && !haskey(e.v_magnitude, sid)
            continue
        end
        phases, reason = _svedit_eligibility(net, sid, vs, roles)
        if reason !== nothing
            explicit && throw(ArgumentError(
                "voltage_source '$sid' is not eligible for SourceVoltageEdit: $reason"))
            _scenario_exclude!(plan, e, "voltage_source", sid, reason)
            continue
        end
        current = Float64.(vs["v_magnitude"])
        recorded = _scenario_baseline(net, "voltage_source", sid, "v_magnitude")
        baseline = recorded === nothing ? current : Float64.(recorded)
        length(baseline) == length(current) || throw(ArgumentError(
            "recorded v_magnitude baseline of voltage_source '$sid' has length " *
            "$(length(baseline)), the source has $(length(current)) terminals"))
        new = copy(current)
        if e.mode === :scale
            base = e.compound ? current : baseline
            for k in phases
                new[k] = base[k] * e.factor
            end
            all(isfinite, new) || throw(ArgumentError("scaled v_magnitude of '$sid' overflowed"))
            rule = "scenario_source_voltage_scale"
            note = "$(plan.name): phase-terminal magnitudes × $(e.factor) of the " *
                   (e.compound ? "current value (compound = true)" :
                    recorded === nothing ? "current value (recorded as baseline)" : "recorded baseline")
        else
            target = e.v_magnitude isa Dict ? e.v_magnitude[sid] : e.v_magnitude
            length(target) == length(current) || throw(ArgumentError(
                "target v_magnitude for '$sid' has length $(length(target)); " *
                "the source has $(length(current)) terminals"))
            for k in eachindex(target)
                k in phases && continue
                target[k] == current[k] || throw(ArgumentError(
                    "target v_magnitude for '$sid' changes non-phase terminal " *
                    "'$(vs["terminal_map"][k])' ($(current[k]) → $(target[k])); " *
                    "reference entries are not edited"))
            end
            new = copy(target)
            rule = "scenario_source_voltage_target"
            note = "$(plan.name): phase-terminal magnitudes set to an explicit target [V]"
        end
        push!(selected, sid)
        push!(writes, _FieldWrite(["voltage_source", sid, "v_magnitude"], new))
        push!(plan.entries, TransformEntry(:voltage_source, sid, "v_magnitude",
            copy(current), copy(new), rule, :synthetic, note))
        recorded === nothing && push!(plan.baselines,
            (_scenario_baseline_key("voltage_source", sid, "v_magnitude"),
             Dict{String,Any}("baseline" => copy(current), "edit" => "SourceVoltageEdit",
                              "scenario" => plan.name)))
    end
    push!(plan.selections, Dict{String,Any}("edit" => "SourceVoltageEdit", "selected" => selected))
    _svedit_reference_check!(net, e, plan, selected)
    writes
end

function _svedit_reference_check!(net, e, plan, selected)
    isempty(selected) && return
    sources = get(net, "voltage_source", Dict())
    length(sources) > 1 || return
    ds = _svedit_ac_islands(net)
    groups = Dict{String,Vector{String}}()
    for (sid, vs) in sources
        b = vs isa AbstractDict ? get(vs, "bus", nothing) : nothing
        b isa AbstractString || continue
        push!(get!(groups, _ds_find!(ds, b), String[]), sid)
    end
    sel = Set(selected)
    for (_, ids) in groups
        edited = sort!([s for s in ids if s in sel])
        others = sort!([s for s in ids if !(s in sel)])
        isempty(edited) || isempty(others) || push!(plan.findings,
            Finding(WARNING, "W.SCENARIO.SOURCE_REFERENCE_CHANGED", :scenario,
                :voltage_source, first(edited),
                "SourceVoltageEdit changed source(s) $(join(edited, ", ")) that share an " *
                "AC island with unedited source(s) $(join(others, ", ")); their setpoints " *
                "were not reconciled.",
                Dict{String,Any}("edit" => "SourceVoltageEdit", "edited" => edited,
                                 "unedited" => others)))
    end
end

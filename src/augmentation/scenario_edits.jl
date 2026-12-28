# Scenario edits: opt-in, previewable physical changes to a study case (#135).
#
# Unlike `augment_case` (gap-filling of absent study bounds) and `fix_case`
# (structural repairs), a scenario edit deliberately changes the represented
# physics: a source setpoint, a load law, a connection, a grounding point. Each
# edit plans its changes against the case it receives, and `apply_scenario`
# commits exactly the plan `preview_scenario` reports, so the two cannot differ.
#
# Shared contract (see docs/src/scenario_edits.md):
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
[`DeltaLoadEdit`](@ref), [`GroundingEdit`](@ref), [`ServicePhaseEdit`](@ref),
[`TransformerSnapEdit`](@ref), [`ConductorSnapEdit`](@ref).
"""
abstract type ScenarioEdit end

"""
    ScenarioPreview

Planned effect of a list of [`ScenarioEdit`](@ref)s, returned by
[`preview_scenario`](@ref) without copying or changing the case. It prints as
a readable summary (see [`render_scenario`](@ref)).

Fields
------
- `name`       — scenario name
- `edits`      — each edit's type and parameters, in application order
- `selections` — one entry per edit: `"edit_index"`, `"edit"` (type name),
                 `"selected"` (the component ids it will change or confirm, in
                 application order), `"entries"` (the 1-based range of its rows
                 in `entries`, or `nothing`), `"excluded"` (how many components
                 its rule skipped) and, for edits that choose something per
                 component, `"choices"` (structured records, such as a seeded
                 draw)
- `entries`    — the [`TransformEntry`](@ref) records `apply_scenario` will write
- `findings`   — edit Findings, including `I.SCENARIO.EXCLUDED` exclusions; each
                 carries the `"edit_index"` of the edit that raised it
"""
struct ScenarioPreview
    name       :: String
    edits      :: Vector{Dict{String,Any}}
    selections :: Vector{Dict{String,Any}}
    entries    :: Vector{TransformEntry}
    findings   :: Vector{Finding}
end

# Recipe record stored in the manifest: the scenario name, each edit's type and
# parameters in application order, and the identity of the input and output
# cases. What each edit selected and chose is in `manifest.edit_selections`.
struct ScenarioEditRecord
    name            :: String
    edits           :: Vector{Dict{String,Any}}
    source_sha256   :: String
    case_sha256     :: String
    package_version :: String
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
    edit_index :: Int
    rejected   :: Vector{Tuple{String,String,String,String}}   # (family, id, reason, evidence text)
end
_ScenarioPlan(name) = _ScenarioPlan(name, TransformEntry[], Finding[], Dict{String,Any}[],
                                    Tuple{String,Dict{String,Any}}[], 0,
                                    Tuple{String,String,String,String}[])

function _scenario_exclude!(plan, edit, family, id, reason, detail=Dict{String,Any}())
    d = merge(Dict{String,Any}("edit" => string(nameof(typeof(edit))),
                               "edit_index" => plan.edit_index, "reason" => reason), detail)
    push!(plan.findings, Finding(INFO, "I.SCENARIO.EXCLUDED", :scenario, Symbol(family), id,
        "$family '$id' was not selected by $(nameof(typeof(edit))): $reason.", d))
end

# One ineligible component: an exclusion under a rule, or (for an explicit
# selection) a rejection collected so that every bad id is reported at once.
# `detail` adds evidence to the exclusion Finding.
function _scenario_reject!(plan, edit, explicit::Bool, family, id, reason, detail=Dict{String,Any}())
    explicit ? push!(plan.rejected, (String(family), String(id), String(reason),
                                     _reason_evidence(edit, reason, detail))) :
               _scenario_exclude!(plan, edit, family, id, reason, detail)
    nothing
end

# What to do about an ineligibility reason; edits add their own methods.
_reason_hint(::ScenarioEdit, ::AbstractString) = ""

# The numbers behind the rejection of one component, for the error message;
# edits add their own methods.
_reason_evidence(::ScenarioEdit, ::AbstractString, detail) = ""

function _throw_rejections!(plan, edit)
    isempty(plan.rejected) && return
    name = nameof(typeof(edit))
    lines = String[]
    for reason in unique(r[3] for r in plan.rejected)
        ids = ["$(r[1]) '$(r[2])'$(r[4])" for r in plan.rejected if r[3] == reason]
        hint = _reason_hint(edit, reason)
        push!(lines, "  $reason: $(join(ids, ", "))" * (isempty(hint) ? "" : "\n    → $hint"))
    end
    empty!(plan.rejected)
    throw(ArgumentError("$name (edit $(plan.edit_index)): explicitly selected components " *
                        "are not eligible:\n" * join(lines, "\n")))
end

function _validate_scenario_name(name)
    isempty(strip(name)) && throw(ArgumentError("scenario name must not be empty"))
end

# Validate the edit list itself (types, not data). Accepts any iterable.
_scenario_edit_list(edit::ScenarioEdit) = ScenarioEdit[edit]
function _scenario_edit_list(edits)
    edits isa Union{AbstractVector,Tuple} || throw(ArgumentError(
        "expected a ScenarioEdit or a vector of them, got $(typeof(edits))"))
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
    for (i, edit) in enumerate(list)
        plan.edit_index = i
        n_entries = length(plan.entries); n_base = length(plan.baselines)
        n_sel = length(plan.selections)
        writes = _plan_edit(work, edit, plan)
        _throw_rejections!(plan, edit)
        length(plan.selections) == n_sel + 1 ||
            error("internal: $(nameof(typeof(edit))) must record exactly one selection")
        # Provenance records are part of the change set.
        prov = _scenario_provenance(work)
        for (key, rec) in plan.baselines[n_base+1:end]
            prov !== nothing && haskey(prov, key) && continue
            push!(plan.entries, TransformEntry(:extras, _SCENARIO_PROVENANCE_KEY, key, nothing,
                deepcopy(rec), "scenario_provenance_record", :synthetic,
                "$(plan.name): baseline or ownership record (see clear_scenario_provenance)"))
        end
        sel = plan.selections[end]
        sel["edit_index"] = i
        sel["entries"] = length(plan.entries) > n_entries ? [n_entries + 1, length(plan.entries)] : nothing
        sel["excluded"] = count(f -> f.code == "I.SCENARIO.EXCLUDED" &&
                                     get(something(f.detail, Dict()), "edit_index", 0) == i, plan.findings)
        if !get(sel, "explicit", true) && isempty(sel["selected"])
            push!(plan.findings, Finding(WARNING, "W.SCENARIO.EMPTY_SELECTION", :scenario,
                :network, nothing,
                "$(nameof(typeof(edit))) (edit $i) selected no component; it changed nothing" *
                (sel["excluded"] > 0 ? " ($(sel["excluded"]) excluded, see I.SCENARIO.EXCLUDED)." : "."),
                Dict{String,Any}("edit" => string(nameof(typeof(edit))), "edit_index" => i,
                                 "excluded" => sel["excluded"])))
        end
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
    ScenarioPreview(plan.name, [_edit_to_dict(e) for e in _scenario_edit_list(edits)],
                    plan.selections, plan.entries, plan.findings)
end

"""
    apply_scenario(net, edits; name="scenario") -> (net′, manifest)

Apply `edits` (a vector of [`ScenarioEdit`](@ref)s) in order to an independent
deep copy of `net`, and return it with a [`TransformationManifest`](@ref).
`net` is never mutated. Each edit sees the result of the edits before it.

The manifest's `recipe` records the scenario name, every edit's parameters
and the input and output case hashes; its `entries` record each field change
with old and new values; its `edit_selections` record what each edit selected
and chose; its `edit_findings` hold the edit Findings, including components a
selection rule skipped (`I.SCENARIO.EXCLUDED`). `findings_before`/`findings_after` are the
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
    record = ScenarioEditRecord(plan.name, [_edit_to_dict(e) for e in _scenario_edit_list(edits)],
        _case_hash(net), _case_hash(out), string(Base.pkgversion(BMOPFTools)))
    out, TransformationManifest(string(Dates.now()), record, plan.entries, before, after,
                                plan.findings, plan.selections)
end

_recipe_to_dict(r::ScenarioEditRecord) = Dict{String,Any}(
    "type" => "ScenarioEditRecord",
    "parameters" => Dict{String,Any}("name" => r.name, "edits" => r.edits,
        "source_sha256" => r.source_sha256,
        "case_sha256" => r.case_sha256, "package_version" => r.package_version))

"""
    clear_scenario_provenance(net) -> net′

Return a deep copy of `net` without `extras["scenario_provenance"]`, so that the
case's current values become the baselines of later `:scale` edits and its
scenario-created objects are no longer treated as owned by an edit. Use it when
an edited case should become a new base case; without it, a `:scale` edit on a
saved edited case multiplies the original value, by design.
"""
function clear_scenario_provenance(net::Dict{String,Any})
    out = deepcopy(net)
    extras = get(out, "extras", nothing)
    if extras isa AbstractDict
        delete!(extras, _SCENARIO_PROVENANCE_KEY)
        isempty(extras) && delete!(out, "extras")
    end
    out
end

# ── Rendering ────────────────────────────────────────────────────────────────

"""
    render_scenario(x; io=stdout, max_ids=8)

Print a readable summary of a [`ScenarioPreview`](@ref) or of the manifest
returned by [`apply_scenario`](@ref): per edit, its parameters, how many
components it selected and changed, and the components its rule skipped,
grouped by reason (at most `max_ids` ids per reason are listed). Other edit
Findings follow. For the field-by-field diff use [`render_manifest`](@ref).
A `ScenarioPreview` prints this summary in the REPL.
"""
function render_scenario(x::Union{ScenarioPreview,TransformationManifest}; io::IO=stdout,
                         max_ids::Int=8)
    name, edits, sels, entries, findings = if x isa ScenarioPreview
        (x.name, x.edits, x.selections, x.entries, x.findings)
    elseif x.recipe isa ScenarioEditRecord
        (x.recipe.name, x.recipe.edits, x.edit_selections, x.entries, x.edit_findings)
    elseif x.recipe isa CaseScenario && !isempty(x.recipe.edits)
        (x.recipe.name, [_edit_to_dict(e) for e in x.recipe.edits], x.edit_selections,
         x.entries, x.edit_findings)
    else
        throw(ArgumentError("render_scenario needs a preview, or a manifest from " *
                            "apply_scenario or from materialize_scenario with edits"))
    end
    kind = x isa ScenarioPreview ? "preview" : "applied"
    println(io, "Scenario '$name' ($kind): $(length(edits)) edit(s), $(length(entries)) change(s)")
    for (i, ed) in enumerate(edits)
        params = join(["$k=$(v isa AbstractString ? v : repr(v))" for (k, v) in sort!(collect(ed["parameters"]); by=first)
                       if v !== nothing && v != "nothing"], ", ")
        sel = i <= length(sels) ? sels[i] : Dict{String,Any}()
        r = get(sel, "entries", nothing)
        nchg = r === nothing ? 0 : r[2] - r[1] + 1
        println(io, "  $i. $(ed["type"])($params)")
        println(io, "     selected $(length(get(sel, "selected", []))), changes $nchg, " *
                    "excluded $(get(sel, "excluded", 0))")
        groups = Dict{String,Vector{String}}()
        for f in findings
            f.code == "I.SCENARIO.EXCLUDED" || continue
            d = something(f.detail, Dict())
            get(d, "edit_index", 0) == i || continue
            push!(get!(groups, string(d["reason"]), String[]), string(f.component_id))
        end
        for reason in sort!(collect(keys(groups)))
            ids = groups[reason]
            shown = join(ids[1:min(end, max_ids)], ", ") *
                    (length(ids) > max_ids ? ", … ($(length(ids) - max_ids) more)" : "")
            println(io, "     excluded ($reason): $shown")
        end
    end
    others = [f for f in findings if f.code != "I.SCENARIO.EXCLUDED"]
    isempty(others) || println(io, "  Findings:")
    for f in others
        println(io, "    [$(f.code)] $(f.message)")
    end
    nothing
end

Base.show(io::IO, ::MIME"text/plain", p::ScenarioPreview) = render_scenario(p; io)

# ── SourceVoltageEdit (#418) ─────────────────────────────────────────────────

"""
    SourceVoltageEdit(; source_ids=:all, mode=:scale, factor=nothing,
                        v_magnitude=nothing, compound=false)

Change the AC voltage-magnitude setpoint `v_magnitude` of selected
`voltage_source` elements. A [`ScenarioEdit`](@ref) for
[`apply_scenario`](@ref).

Selection
---------
- `source_ids` — a source id, a vector of ids, or `:all`. An explicit id that is
  unknown, duplicated or ineligible raises an `ArgumentError` (listing every
  ineligible id with a remedy); under `:all`, an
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
  entry per entry of the source's own `v_magnitude` (applied to every selected
  source; as in the OPF engine, trailing perfectly grounded terminals may be
  omitted from both) or a
  `Dict` from source id to such a vector, whose keys are then an explicit
  selection (an unknown or ineligible key is an error). The value is the terminal's potential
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
struct SourceVoltageEdit <: ScenarioEdit
    source_ids  :: Union{Vector{String},Symbol}
    mode        :: Symbol
    factor      :: Union{Float64,Nothing}
    v_magnitude :: Union{Vector{Float64},Dict{String,Vector{Float64}},Nothing}
    compound    :: Bool
end
function SourceVoltageEdit(; source_ids=:all, mode::Symbol=:scale, factor=nothing,
                           v_magnitude=nothing, compound::Bool=false)
    vm = v_magnitude === nothing ? nothing :
         v_magnitude isa AbstractDict ?
            Dict{String,Vector{Float64}}(string(k) => _edit_floats(v, "v_magnitude")
                                         for (k, v) in v_magnitude) :
         _edit_floats(v_magnitude, "v_magnitude")
    SourceVoltageEdit(_edit_ids(source_ids, "source_ids"), mode,
                      factor === nothing ? nothing : _edit_float(factor, "factor"), vm, compound)
end

# Keyword normalization shared by the edits: a single id, a vector or tuple of
# strings or symbols, or a Symbol rule; real numbers of any type.
function _edit_ids(x, name)
    x isa Symbol && return x
    x isa Union{AbstractString,Symbol} && return [String(x)]
    x isa Union{AbstractVector,Tuple} && all(v -> v isa Union{AbstractString,Symbol}, x) &&
        return String[String(v) for v in x]
    throw(ArgumentError("$name must be an id, a vector of ids or a rule Symbol, got $(repr(x))"))
end
function _edit_float(x, name)
    x isa Real && !(x isa Bool) || throw(ArgumentError("$name must be a real number, got $(repr(x))"))
    Float64(x)
end
function _edit_floats(x, name)
    x isa Real && !(x isa Bool) && return [Float64(x)]
    x isa Union{AbstractVector,Tuple} && all(v -> v isa Real && !(v isa Bool), x) ||
        throw(ArgumentError("$name must be a number or a vector of numbers, got $(repr(x))"))
    Float64[x...]
end

_reason_hint(::SourceVoltageEdit, r::AbstractString) =
    r == "time_varying_setpoint" ? "resolve the time series first, e.g. materialize_scenario with a t_index" :
    r == "unresolved_terminal_roles" ? "declare terminal_conventions so phase terminals can be identified" :
    r == "malformed_setpoint" ? "v_magnitude and v_angle need one finite entry per terminal_map entry" :
    r == "no_phase_terminal" ? "the source has no phase-role terminal to scale" : ""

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
# Eligibility of one source: (phase positions, reason). `reason === nothing`
# means eligible. As in the OPF engine, `v_magnitude`/`v_angle` may omit
# trailing terminals that are perfectly grounded (an exact zero reference).
function _svedit_eligibility(net, sid, vs, roles)
    vs isa AbstractDict || return (Int[], "malformed_setpoint")
    tm = get(vs, "terminal_map", nothing)
    mags = get(vs, "v_magnitude", nothing)
    angs = get(vs, "v_angle", nothing)
    (tm isa AbstractVector && mags isa AbstractVector && angs isa AbstractVector &&
     length(angs) == length(mags) && 1 <= length(mags) <= length(tm) &&
     all(x -> _svedit_real(x) && x >= 0, mags) && all(_svedit_real, angs)) ||
        return (Int[], "malformed_setpoint")
    bus = get(get(net, "bus", Dict()), get(vs, "bus", ""), nothing)
    grounded = bus isa AbstractDict ? String.(get(bus, "perfectly_grounded_terminals", String[])) : String[]
    all(t -> String(t) in grounded, tm[length(mags)+1:end]) || return (Int[], "malformed_setpoint")
    ts = get(vs, "time_series", nothing)
    ts isa AbstractDict && haskey(ts, "v_magnitude") && return (Int[], "time_varying_setpoint")
    ctx = _device_index_context(net, "voltage_source", sid, vs; roles)
    ctx.evidence["reason"] === nothing || return (Int[], "unresolved_terminal_roles")
    phases = [k for k in findall(==("phase"), ctx.evidence["resolved_roles"]) if k <= length(mags)]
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
    # A per-source target names its sources: they are an explicit selection.
    explicit = e.source_ids isa Vector || e.v_magnitude isa Dict
    candidates = e.source_ids isa Vector ? copy(e.source_ids) :
                 e.v_magnitude isa Dict ? sort!(collect(keys(e.v_magnitude))) :
                 sort!(collect(keys(sources)))
    if explicit
        for sid in candidates
            haskey(sources, sid) || throw(ArgumentError("unknown voltage_source '$sid'"))
        end
    end
    writes = _FieldWrite[]
    selected = String[]
    for sid in candidates
        vs = sources[sid]
        phases, reason = _svedit_eligibility(net, sid, vs, roles)
        if reason !== nothing
            _scenario_reject!(plan, e, explicit, "voltage_source", sid, reason)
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
                "the source's v_magnitude has $(length(current)) entries"))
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
    push!(plan.selections, Dict{String,Any}("edit" => "SourceVoltageEdit", "selected" => selected,
                                            "explicit" => explicit))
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

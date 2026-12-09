# LoadLawEdit (#416): assign a voltage-dependent load law at a declared
# reference voltage. Scenario-edit contract in scenario_edits.jl.
#
# The runtime law (ext/BMOPFOpfExt/load.jl) for sub-load k with coil voltage
# magnitude V and reference V₀ = v_nom[k]:
#   zip          P = p_nom·(α_Z (V/V₀)² + α_I (V/V₀) + α_P),  Q likewise with β
#   exponential  P = p_nom·(V/V₀)^γ_P,                       Q = q_nom·(V/V₀)^γ_Q
#   constant_impedance / constant_current / constant_power = ZIP (1,0,0)/(0,1,0)/(0,0,1)
# Matching P(V₀) = p_nom requires α_Z + α_I + α_P = 1 (likewise β); the edit
# enforces that instead of inventing a renormalization.

const _LOAD_LAWS = (:constant_power, :constant_current, :constant_impedance, :zip, :exponential)
const _LOAD_LAW_FIELDS = ("alpha_z", "alpha_i", "alpha_p", "beta_z", "beta_i", "beta_p",
                          "gamma_p", "gamma_q")
# Floating-point rounding of a sum of three normalized coefficients.
const _ZIP_SUM_TOL = 1e-9

"""
    LoadLawEdit(; load_ids=:all, law, alpha=nothing, beta=nothing,
                  gamma_p=nothing, gamma_q=nothing, normalize=false, preset=nothing,
                  reference=:existing, v_ref=nothing, reanchor=:reject,
                  allow_base_mismatch=false)

Assign a voltage-dependent load law to selected loads, preserving `p_nom` and
`q_nom` as the power at a declared reference voltage. A [`ScenarioEdit`](@ref)
for [`apply_scenario`](@ref) (issue #416).

Law and coefficients
--------------------
- `law` — `:constant_power`, `:constant_current`, `:constant_impedance`, `:zip`
  or `:exponential`, the laws of the OPF engine.
- `:zip` needs `alpha = (α_Z, α_I, α_P)` and `beta = (β_Z, β_I, β_P)`, either one
  tuple for every sub-load or a vector of tuples, one per sub-load. Each triple
  must sum to 1, so that the law gives exactly `p_nom` (`q_nom`) at the reference
  voltage; individual coefficients may be negative, as measured ZIP fits often
  are. `normalize = true` divides each triple by its sum instead (for published
  coefficients that sum to 1 only after rounding) and records the original values.
- `:exponential` needs `gamma_p` and `gamma_q`, a number or one per sub-load.
- Per-sub-load vectors (of triples, exponents or `v_ref`) require explicit
  `load_ids`, since loads with another sub-load count could not use them.
- The constant laws take no coefficients. Nothing is defaulted.
- `preset = "bokhari2014_class_residential_c"` (see [`load_law_presets`](@ref)) uses a
  ZIP law transcribed from the literature instead of `law`/`alpha`/`beta`; the
  manifest records the source, table, page and printed values.

Reference voltage (`reference`), resolved per sub-load and recorded
---------------------------------------------------------------------
- `:explicit` — `v_ref` [V], a number or one per sub-load, in the sub-load's own
  coil coordinate (phase-to-neutral for WYE coils, line-to-line for DELTA and
  phase-to-phase `SINGLE_PHASE` coils).
- `:existing` — the load's current finite positive `v_nom`.
- `:connection_nominal` — the nominal bus voltage propagated from the sources'
  **baseline** setpoints (a [`SourceVoltageEdit`](@ref) does not move it) through
  transformer ratios. Phase-to-neutral coils use it directly. A phase-to-phase
  coil uses the pair voltage of the bus's nominal phase arrangement, computed
  as the voltage-bound pass does: from a declared `va_nom`, else 2× on a
  recognized split-phase bus or √3× on a three-phase bus. Two undeclared
  terminals are ambiguous (120° or 180° apart), so such a load is not eligible.

Re-anchoring
------------
If a load already has a voltage-dependent law and the reference moves, its
`p_nom`/`q_nom` were stated at the old reference. `reanchor = :reject` (default)
refuses; `reanchor = :preserve_reference_power` evaluates the old law at the new
reference and stores that as the new `p_nom`/`q_nom`. That keeps the power at the
new reference only: no law change preserves the whole voltage response.

Other rules
-----------
- Coefficient fields that the new law does not use are deleted, with an audit
  entry each. `p_nom`/`q_nom` change only when re-anchoring.
- Loads with a `time_series` entry are not supported yet.
- After the edit, each edited voltage-dependent load's reference is checked
  against its connection voltage (PSK-000004), with the same geometry as
  `:connection_nominal`: a ratio outside 0.8–1.25 is an `ArgumentError` unless
  `allow_base_mismatch = true` (then `E.SCENARIO.LOAD_REFERENCE_MISMATCH`), and
  a load whose connection voltage cannot be determined is reported as
  `W.SCENARIO.LOAD_REFERENCE_UNCHECKED`. Network quantities are computed once
  per edit.
- Selection follows the scenario-edit contract: explicit ids must be eligible;
  under `:all` an ineligible load is reported as `I.SCENARIO.EXCLUDED` with
  `reason` one of `unresolved_terminal_roles`, `malformed_load`,
  `time_varying_load`, `coefficient_count`, `reference_count`,
  `unresolved_reference` or `reanchor_required`.

# Example
```julia
cvr, mf = apply_scenario(net, [LoadLawEdit(law=:zip,
    alpha=(0.4, 0.3, 0.3), beta=(0.6, 0.2, 0.2), reference=:connection_nominal)])
```
"""
struct LoadLawEdit <: ScenarioEdit
    load_ids            :: Union{Vector{String},Symbol}
    law                 :: Symbol
    alpha               :: Union{NTuple{3,Float64},Vector{NTuple{3,Float64}},Nothing}
    beta                :: Union{NTuple{3,Float64},Vector{NTuple{3,Float64}},Nothing}
    gamma_p             :: Union{Float64,Vector{Float64},Nothing}
    gamma_q             :: Union{Float64,Vector{Float64},Nothing}
    normalize           :: Bool
    reference           :: Symbol
    v_ref               :: Union{Float64,Vector{Float64},Nothing}
    reanchor            :: Symbol
    allow_base_mismatch :: Bool
    preset              :: Union{String,Nothing}
end
function LoadLawEdit(; load_ids=:all, law=nothing, alpha=nothing, beta=nothing,
                     gamma_p=nothing, gamma_q=nothing, normalize::Bool=false,
                     reference::Symbol=:existing, v_ref=nothing, reanchor::Symbol=:reject,
                     allow_base_mismatch::Bool=false, preset=nothing)
    if preset !== nothing
        law in (nothing, :zip) || throw(ArgumentError("a preset is a ZIP law; omit law or pass law = :zip"))
        alpha === nothing && beta === nothing && gamma_p === nothing && gamma_q === nothing ||
            throw(ArgumentError("preset already defines the coefficients; omit alpha, beta, gamma_p, gamma_q"))
        normalize && throw(ArgumentError("preset coefficients are already normalized"))
        pr = load_law_preset(preset)
        law, alpha, beta, preset = :zip, pr.alpha, pr.beta, pr.name
    end
    law isa Symbol || throw(ArgumentError("law is required (or give a preset); got $(repr(law))"))
    LoadLawEdit(_edit_ids(load_ids, "load_ids"), law, _lle_triples(alpha, "alpha"),
                _lle_triples(beta, "beta"), _lle_scalar_or_vec(gamma_p, "gamma_p"),
                _lle_scalar_or_vec(gamma_q, "gamma_q"), normalize, reference,
                _lle_scalar_or_vec(v_ref, "v_ref"), reanchor, allow_base_mismatch,
                preset === nothing ? nothing : String(preset))
end

# ── Literature presets ───────────────────────────────────────────────────────

const _PRESET_PATH = normpath(joinpath(@__DIR__, "..", "..", "data", "load_law_presets.toml"))
const _PRESETS = Ref{Any}(nothing)

function _preset_table()
    _PRESETS[] === nothing || return _PRESETS[]
    raw = TOML.parsefile(_PRESET_PATH)
    sources = raw["sources"]
    table = Dict{String,Any}()
    for p in raw["preset"]
        src = sources[p["source"]]
        a = Tuple(Float64.(p["alpha"])); b = Tuple(Float64.(p["beta"]))
        table[p["name"]] = (
            name = p["name"], kind = p["kind"], description = p["description"],
            alpha = a ./ sum(a), beta = b ./ sum(b),
            alpha_published = a, beta_published = b,
            source = src["citation"], doi = src["doi"], region = src["region"],
            table = p["table"], page = p["page"], printed_name = p["printed_name"],
            season = get(p, "season", nothing), v0_V = p["v0_V"],
            fit_family = p["fit_family"], fit_basis = p["fit_basis"],
            fit_min_V = get(p, "fit_min_V", nothing), fit_max_V = get(p, "fit_max_V", nothing),
            v_cut_V = get(p, "v_cut_V", nothing), p0_W = get(p, "p0_W", nothing),
            q0_var = get(p, "q0_var", nothing))
    end
    _PRESETS[] = table
end

_preset_range_text(pr) = pr.fit_min_V === nothing && pr.fit_max_V === nothing ?
    "fitted range not stated" :
    "fitted over $(something(pr.fit_min_V, "?"))–$(something(pr.fit_max_V, "?")) V"

"""
    load_law_presets() -> Vector{String}

Names of the literature ZIP presets available to [`load_law_preset`](@ref) and
`LoadLawEdit(preset = ...)`, sorted. Each name starts with its source and fit
family. From Bokhari et al. (2014) there are three families:
`bokhari2014_class_*` (13 customer classes, Table VI), `bokhari2014_device_*`
(29 devices fitted with their actual cut-off voltage, Table VII second half;
the fits the classes are built from) and `bokhari2014_cvr_*` (the same 29
devices fitted with a 100 V cut-off, Table VII first half; the fits the paper
uses for CVR assessment).
"""
load_law_presets() = sort!(collect(keys(_preset_table())))

"""
    load_law_preset(name) -> NamedTuple

A ZIP load law transcribed from the literature, with its provenance. Fields:

- `alpha`, `beta` — the (Z, I, P) triples for active and reactive power, each
  divided by its sum so that it gives exactly the nominal power at the
  reference voltage; `alpha_published`, `beta_published` are the values as
  printed (two decimals, summing to 1 only within rounding);
- `source`, `doi`, `table`, `page`, `printed_name` — where the values come from;
- `region`, `season`, `v0_V` (the test's nominal voltage), and for devices
  `v_cut_V`, `p0_W`, `q0_var` (the cut-off voltage of the fit and the tested
  unit's nominal powers);
- `fit_family` (`"cutoff_100V"`, `"actual_cutoff"` or `"class_aggregation"`),
  `fit_basis` (what the paper says about the fit) and `fit_min_V`/`fit_max_V`,
  each `nothing` where the paper does not establish it;
- `kind` — `"customer_class"` or `"device"`; `description`.

A ZIP fit is valid only over the voltages it was fitted to. The 100 V-cut-off
device fits used the data between 100 V and 130 V on 120 V equipment, about
0.83–1.08 per unit; for the actual-cut-off fits and the class aggregates the
paper states no upper end. Their large, opposite-signed reactive coefficients
extrapolate poorly outside the fitted data. They were measured on US
120 V / 60 Hz appliances; applying them to other supply systems treats the
per-unit response as transferable, which is a study assumption.

# Example
```julia
p = load_law_preset("bokhari2014_class_residential_c")
p.alpha, p.table, p.page, p.fit_family
LoadLawEdit(preset = "bokhari2014_class_residential_c", reference = :connection_nominal)
```
"""
function load_law_preset(name::Union{AbstractString,Symbol})
    t = _preset_table()
    key = String(name)
    haskey(t, key) && return t[key]
    tokens = filter(w -> length(w) >= 3 && !(w in ("class", "device", "cvr")),
                    split(lowercase(replace(key, "bokhari2014_" => "")), r"[_\s-]+"))
    close = [k for k in keys(t) if any(w -> occursin(w, k), tokens)]
    throw(ArgumentError("unknown load-law preset '$key'" *
        (isempty(close) ? "; see load_law_presets()" : "; did you mean $(join(sort!(close), ", "))?")))
end

# A triple is three numbers (tuple or vector); a vector of triples is per sub-load.
function _lle_triples(x, name)
    x === nothing && return nothing
    is3(t) = t isa Union{Tuple,AbstractVector} && length(t) == 3 &&
             all(v -> v isa Real && !(v isa Bool), t)
    is3(x) && return (Float64(x[1]), Float64(x[2]), Float64(x[3]))
    x isa Union{Tuple,AbstractVector} && !isempty(x) && all(is3, x) &&
        return [(Float64(t[1]), Float64(t[2]), Float64(t[3])) for t in x]
    throw(ArgumentError("$name must be three numbers (Z, I, P) or a vector of such triples, " *
                        "one per sub-load; got $(repr(x))"))
end
_lle_scalar_or_vec(x, name) = x === nothing ? nothing :
    x isa Real && !(x isa Bool) ? Float64(x) : _edit_floats(x, name)

_reason_hint(::LoadLawEdit, r::AbstractString) =
    r == "unresolved_reference" ? "pass reference = :explicit with v_ref, or reference = :connection_nominal" :
    r == "reanchor_required" ? "pass reanchor = :preserve_reference_power, or keep reference = :existing" :
    r == "coefficient_count" ? "give one coefficient triple or exponent per sub-load, or a single one for all" :
    r == "reference_count" ? "give one v_ref per sub-load, or a single value" :
    r == "time_varying_load" ? "resolve the time series first (materialize_scenario with t_index)" :
    r == "unresolved_terminal_roles" ? "declare terminal_conventions" : ""

# Relative difference below which an existing anchor counts as the same
# reference voltage (floating-point rounding of √3 and propagated bases).
const _REANCHOR_RTOL = 1e-9

_lle_count(x) = x isa AbstractVector ? length(x) : nothing
_lle_at(x, k) = x isa AbstractVector ? x[k] : x

function _validate_edit(e::LoadLawEdit)
    e.law in _LOAD_LAWS ||
        throw(ArgumentError("LoadLawEdit law must be one of $(_LOAD_LAWS), got :$(e.law)"))
    e.reference in (:explicit, :existing, :connection_nominal) || throw(ArgumentError(
        "LoadLawEdit reference must be :explicit, :existing or :connection_nominal"))
    e.reanchor in (:reject, :preserve_reference_power) || throw(ArgumentError(
        "LoadLawEdit reanchor must be :reject or :preserve_reference_power"))
    if e.load_ids isa Symbol
        e.load_ids === :all || throw(ArgumentError("load_ids must be :all or a vector of ids"))
    else
        isempty(e.load_ids) && throw(ArgumentError("load_ids must not be empty"))
        length(unique(e.load_ids)) == length(e.load_ids) ||
            throw(ArgumentError("load_ids contains duplicates"))
    end
    zip_given = e.alpha !== nothing || e.beta !== nothing
    exp_given = e.gamma_p !== nothing || e.gamma_q !== nothing
    if e.law === :zip
        e.alpha !== nothing && e.beta !== nothing ||
            throw(ArgumentError("law = :zip requires both alpha and beta"))
        exp_given && throw(ArgumentError("law = :zip does not take gamma_p/gamma_q"))
        for (name, c) in (("alpha", e.alpha), ("beta", e.beta))
            triples = c isa AbstractVector ? c : [c]
            isempty(triples) && throw(ArgumentError("$name must not be empty"))
            for t in triples
                all(isfinite, t) || throw(ArgumentError("$name coefficients must be finite"))
                s = sum(t)
                if e.normalize
                    isfinite(s) && abs(s) > _ZIP_SUM_TOL || throw(ArgumentError(
                        "$name coefficients $t sum to $s and cannot be normalized"))
                else
                    abs(s - 1) <= _ZIP_SUM_TOL || throw(ArgumentError(
                        "$name coefficients $t sum to $s, not 1; the law would not give " *
                        "the nominal power at the reference voltage. Pass normalize = true " *
                        "to divide by the sum"))
                end
            end
        end
    elseif e.law === :exponential
        e.gamma_p !== nothing && e.gamma_q !== nothing ||
            throw(ArgumentError("law = :exponential requires both gamma_p and gamma_q"))
        zip_given && throw(ArgumentError("law = :exponential does not take alpha/beta"))
        for (name, g) in (("gamma_p", e.gamma_p), ("gamma_q", e.gamma_q))
            vals = g isa AbstractVector ? g : [g]
            !isempty(vals) && all(isfinite, vals) ||
                throw(ArgumentError("$name must be nonempty and finite"))
        end
    else
        zip_given || exp_given || e.normalize ||
            return (_validate_reference_args(e); _validate_vector_scope(e))
        throw(ArgumentError("law = :$(e.law) takes no coefficients"))
    end
    _validate_reference_args(e)
    _validate_vector_scope(e)
end

function _validate_vector_scope(e::LoadLawEdit)
    vec = any(x -> x isa AbstractVector, (e.alpha, e.beta, e.gamma_p, e.gamma_q, e.v_ref))
    vec && e.load_ids === :all && throw(ArgumentError(
        "per-sub-load vectors (alpha, beta, gamma_p, gamma_q, v_ref) need explicit load_ids; " *
        "with load_ids = :all every load with a different sub-load count would be skipped"))
    nothing
end

function _validate_reference_args(e::LoadLawEdit)
    if e.reference === :explicit
        e.v_ref === nothing && throw(ArgumentError("reference = :explicit requires v_ref"))
        vals = e.v_ref isa AbstractVector ? e.v_ref : [e.v_ref]
        !isempty(vals) && all(v -> isfinite(v) && v > 0, vals) ||
            throw(ArgumentError("v_ref must be finite and positive"))
    else
        e.v_ref === nothing ||
            throw(ArgumentError("v_ref is used only with reference = :explicit"))
    end
    nothing
end

# Old law's power multiplier at r = V/V₀ for one sub-load, as the runtime reads
# its fields (an absent ZIP family is constant power; an absent exponent is 0).
function _lle_old_factor(load, family::Symbol, k::Int, r::Float64)
    model = string(get(load, "model", "constant_power"))
    coeff(key) = (c = get(load, key, nothing); c === nothing ? 0.0 :
                  Float64(c isa AbstractVector ? (length(c) == 1 ? c[1] : c[k]) : c))
    model == "constant_power" && return 1.0
    model == "constant_impedance" && return r^2
    model == "constant_current" && return r
    keys = family === :p ? ("alpha_z", "alpha_i", "alpha_p", "gamma_p") :
                           ("beta_z", "beta_i", "beta_p", "gamma_q")
    if model == "zip"
        all(k_ -> get(load, k_, nothing) === nothing, keys[1:3]) && return 1.0
        return coeff(keys[1]) * r^2 + coeff(keys[2]) * r + coeff(keys[3])
    elseif model == "exponential"
        return r^coeff(keys[4])
    end
    throw(ArgumentError("unsupported load model '$model'"))
end

# Device-index context with the sub-load count the OPF engine uses. A
# SINGLE_PHASE load that does not list exactly two terminals is built like a
# WYE load (one sub-load per phase terminal, referenced to earth or neutral),
# which the generic index context leaves unassessed. `nothing` if unresolved.
function _lle_load_context(net, lid, load, roles)
    ctx = _device_index_context(net, "load", lid, load; roles)
    ctx.evidence["reason"] === nothing || return nothing
    if ctx.n === nothing && string(get(load, "configuration", "WYE")) == "SINGLE_PHASE"
        n = count(==("phase"), ctx.evidence["resolved_roles"])
        n >= 1 || return nothing
        return (n=n, neutral=ctx.neutral, domain="phase_to_reference", evidence=ctx.evidence)
    end
    ctx.n === nothing || ctx.n < 1 ? nothing : ctx
end

# Per-coil coordinate: :pn (phase to neutral/earth) or :pp (phase to phase), or
# `nothing` when the coil's terminals do not resolve to either.
function _lle_coil_coordinates(load, ctx)
    cfg = string(get(load, "configuration", "WYE"))
    roles = ctx.evidence["resolved_roles"]
    if cfg == "DELTA"
        return fill(:pp, ctx.n)
    elseif cfg == "SINGLE_PHASE" && length(roles) == 2
        roles == ["phase", "neutral"] || roles == ["neutral", "phase"] ? (return [:pn]) :
        roles == ["phase", "phase"] ? (return [:pp]) : (return nothing)
    elseif cfg in ("WYE", "SINGLE_PHASE")
        return fill(:pn, ctx.n)
    end
    nothing
end

# Network quantities a LoadLawEdit needs, computed once per edit (not per
# load): bus phase-to-neutral nominal voltages propagated from the sources'
# baseline setpoints, the error if that propagation failed, and the split-phase
# buses for the pair geometry.
mutable struct _LLECache
    bases :: Union{Dict{String,Float64},Nothing}
    cause :: Union{String,Nothing}
    split :: Union{Set{String},Nothing}
    earth :: Union{Set{String},Nothing}
end
_LLECache() = _LLECache(nothing, nothing, nothing, nothing)

function _lle_bases!(net, cache::_LLECache)
    cache.bases === nothing || return cache.bases
    srcs = get(net, "voltage_source", Dict())
    restored = Dict{String,Any}()
    for (sid, vs) in srcs
        rec = _scenario_baseline(net, "voltage_source", sid, "v_magnitude")
        if rec === nothing || !(vs isa AbstractDict)
            restored[sid] = vs
        else
            v = copy(vs); v["v_magnitude"] = copy(rec); restored[sid] = v
        end
    end
    shallow = copy(net)
    shallow["voltage_source"] = restored
    cache.bases = try
        Dict{String,Float64}(_assign_nominal_voltages(shallow))
    catch err
        err isa InterruptException && rethrow()
        cache.cause = sprint(showerror, err)
        Dict{String,Float64}()
    end
end
_lle_split!(net, cache::_LLECache) =
    cache.split === nothing ? (cache.split = _split_phase_buses(net)) : cache.split
_lle_earth!(net, cache::_LLECache) =
    cache.earth === nothing ? (cache.earth = Set{String}(_earth_labels(net))) : cache.earth

# A pair voltage below this fraction of the phase-to-neutral base means the two
# terminals are declared (nearly) in phase: there is no usable coil reference.
const _LLE_MIN_PAIR_FACTOR = 1e-6

# Pair-voltage factor of sub-load k's coil (a phase-to-phase pair), from the
# bus's declared or recognized phase arrangement, shared with the voltage-bound
# pass (`_pair_voltage_factors`). `nothing` when the arrangement is unknown or
# the pair is declared in phase.
function _lle_pair_factor(net, load, k, cache::_LLECache)
    bus = net["bus"][load["bus"]]
    nt = _neutral_terminal(bus)
    earth = _lle_earth!(net, cache)
    phases = [String(t) for t in get(bus, "terminal_names", String[])
              if String(t) != nt && !(String(t) in earth)]
    tm = String.(load["terminal_map"])
    pair = if string(get(load, "configuration", "WYE")) == "DELTA"
        length(tm) == 2 ? (tm[1], tm[2]) : (tm[k], tm[mod1(k + 1, 3)])
    else
        (tm[1], tm[2])
    end
    i = findfirst(==(pair[1]), phases); j = findfirst(==(pair[2]), phases)
    (i === nothing || j === nothing || i == j) && return nothing
    factors = _pair_voltage_factors(bus, length(phases), String(load["bus"]) in _lle_split!(net, cache))
    factors === nothing && return nothing
    a, b = minmax(i, j); n = length(phases)
    f = factors[(a - 1) * n - (a * (a - 1)) ÷ 2 + (b - a)]
    f > _LLE_MIN_PAIR_FACTOR ? f : nothing
end

# Expected coil references from the connection geometry: the propagated
# phase-to-neutral base for phase-to-neutral coils, and the declared pair
# voltage for phase-to-phase coils. Used both by `reference =
# :connection_nominal` and by the post-edit check, so the two never disagree.
# Returns (values, tags) or (nothing, why).
function _lle_expected_refs(net, load, ctx, cache::_LLECache)
    coords = _lle_coil_coordinates(load, ctx)
    coords === nothing && return (nothing, "coil terminals are neither phase-to-neutral nor phase-to-phase")
    base = get(_lle_bases!(net, cache), String(get(load, "bus", "")), nothing)
    base isa Real && isfinite(base) && base > 0 ||
        return (nothing, cache.cause === nothing ? "no nominal voltage propagated to the bus" :
                         "nominal-voltage propagation failed: $(cache.cause)")
    vals = Float64[]; tags = String[]
    for (k, c) in enumerate(coords)
        if c === :pn
            push!(vals, Float64(base)); push!(tags, "connection_nominal_phase_to_neutral")
        else
            f = _lle_pair_factor(net, load, k, cache)
            f === nothing && return (nothing, "the bus's phase arrangement does not determine the pair voltage")
            push!(vals, f * Float64(base)); push!(tags, "connection_nominal_pair_from_arrangement")
        end
    end
    (vals, tags)
end

function _lle_resolve_reference(net, lid, load, ctx, e, cache::_LLECache)
    n = ctx.n
    if e.reference === :explicit
        c = _lle_count(e.v_ref)
        c === nothing || c == n || return (nothing, "reference_count", nothing)
        return ([Float64(_lle_at(e.v_ref, k)) for k in 1:n], nothing, fill("explicit", n))
    elseif e.reference === :existing
        v = get(load, "v_nom", nothing)
        vals = v isa Real ? fill(Float64(v), n) :
               v isa AbstractVector && all(x -> x isa Real, v) &&
               length(v) in (1, n) ? Float64.(length(v) == 1 ? fill(v[1], n) : v) : nothing
        vals !== nothing && all(x -> isfinite(x) && x > 0, vals) ||
            return (nothing, "unresolved_reference", nothing)
        return (vals, nothing, fill("existing", n))
    end
    vals, tags = _lle_expected_refs(net, load, ctx, cache)
    vals === nothing && return (nothing, "unresolved_reference", nothing)
    all(v -> isfinite(v) && v > 0, vals) || return (nothing, "unresolved_reference", nothing)
    (vals, nothing, tags)
end

function _plan_edit(net, e::LoadLawEdit, plan::_ScenarioPlan)
    _validate_edit(e)
    loads = get(net, "load", Dict())
    explicit = e.load_ids isa Vector
    candidates = explicit ? copy(e.load_ids) : sort!(collect(keys(loads)))
    if explicit
        for lid in candidates
            haskey(loads, lid) || throw(ArgumentError("unknown load '$lid'"))
        end
    end
    roles = _index_roles(net)
    cache = _LLECache()
    planned_ref = Dict{String,Vector{Float64}}()
    writes = _FieldWrite[]
    selected = String[]
    edited_dependent = String[]
    reject(lid, reason) = _scenario_reject!(plan, e, explicit, "load", lid, reason)
    for lid in candidates
        load = loads[lid]
        if !(load isa AbstractDict)
            reject(lid, "malformed_load"); continue
        end
        if get(load, "time_series", nothing) isa AbstractDict && !isempty(load["time_series"])
            reject(lid, "time_varying_load"); continue
        end
        ctx = _lle_load_context(net, lid, load, roles)
        if ctx === nothing
            reject(lid, "unresolved_terminal_roles"); continue
        end
        n = ctx.n
        p = get(load, "p_nom", nothing); q = get(load, "q_nom", nothing)
        if !(p isa AbstractVector && q isa AbstractVector && length(p) == length(q) == n &&
             all(x -> _svedit_real(x), p) && all(x -> _svedit_real(x), q))
            reject(lid, "malformed_load"); continue
        end
        counts = filter(!isnothing, [_lle_count(e.alpha), _lle_count(e.beta),
                                     _lle_count(e.gamma_p), _lle_count(e.gamma_q)])
        if any(c -> c != n, counts)
            reject(lid, "coefficient_count"); continue
        end
        vref, reason, sources = _lle_resolve_reference(net, lid, load, ctx, e, cache)
        if reason !== nothing
            reject(lid, reason); continue
        end
        old_model = string(get(load, "model", "constant_power"))
        old_v = get(load, "v_nom", nothing)
        old_vals = old_v isa AbstractVector && length(old_v) in (1, n) &&
                   all(x -> _svedit_real(x) && x > 0, old_v) ?
                   Float64.(length(old_v) == 1 ? fill(old_v[1], n) : old_v) :
                   _svedit_real(old_v) && old_v > 0 ? fill(Float64(old_v), n) : nothing
        moves = old_model != "constant_power" &&
                (old_vals === nothing ||
                 any(k -> !isapprox(vref[k], old_vals[k]; rtol=_REANCHOR_RTOL), 1:n))
        if moves && old_vals === nothing
            reject(lid, "reanchor_required"); continue   # old law has no anchor to evaluate
        end
        if moves && e.reanchor === :reject
            reject(lid, "reanchor_required"); continue
        end
        new_p = Float64.(p); new_q = Float64.(q)
        if moves
            for k in 1:n
                r = vref[k] / old_vals[k]
                new_p[k] = p[k] * _lle_old_factor(load, :p, k, r)
                new_q[k] = q[k] * _lle_old_factor(load, :q, k, r)
            end
        end
        push!(selected, lid)
        # Field writes, one audit entry each.
        fields = Dict{String,Any}("model" => String(e.law), "v_nom" => vref)
        if e.law === :zip
            for (name, c, keys) in (("alpha", e.alpha, ("alpha_z", "alpha_i", "alpha_p")),
                                    ("beta", e.beta, ("beta_z", "beta_i", "beta_p")))
                triples = [_lle_at(c, k) for k in 1:n]
                e.normalize && (triples = [t ./ sum(t) for t in triples])
                for (j, key) in enumerate(keys)
                    fields[key] = [Float64(t[j]) for t in triples]
                end
            end
        elseif e.law === :exponential
            fields["gamma_p"] = [Float64(_lle_at(e.gamma_p, k)) for k in 1:n]
            fields["gamma_q"] = [Float64(_lle_at(e.gamma_q, k)) for k in 1:n]
        end
        note = "$(plan.name): law :$(e.law) at reference [" *
               join(unique(sources), ", ") * "]" *
               (e.preset === nothing ? "" : (pr = load_law_preset(e.preset);
                    "; preset $(e.preset) ($(pr.table), p. $(pr.page)): published " *
                    "alpha=$(pr.alpha_published), beta=$(pr.beta_published), normalized by " *
                    "their sums; $(pr.fit_family) fit, " * _preset_range_text(pr) *
                    " on $(pr.v0_V) V equipment")) *
               (e.normalize && e.law === :zip ? "; coefficients normalized by their sum " *
                    "(given: alpha=$(e.alpha), beta=$(e.beta))" : "")
        for key in ("model", "v_nom", _LOAD_LAW_FIELDS...)
            old = get(load, key, nothing)
            if haskey(fields, key)
                new = fields[key]
                old == new && continue
                push!(writes, _FieldWrite(["load", lid, key], new))
                push!(plan.entries, TransformEntry(:load, lid, key, deepcopy(old), deepcopy(new),
                    "scenario_load_law", :synthetic, note))
            elseif old !== nothing
                push!(writes, _FieldWrite(["load", lid, key], _DELETE_FIELD))
                push!(plan.entries, TransformEntry(:load, lid, key, deepcopy(old), nothing,
                    "scenario_load_law_obsolete_field", :synthetic,
                    "$(plan.name): field not used by law :$(e.law); removed"))
            end
        end
        if moves
            for (key, old, new) in (("p_nom", p, new_p), ("q_nom", q, new_q))
                old == new && continue
                push!(writes, _FieldWrite(["load", lid, key], new))
                push!(plan.entries, TransformEntry(:load, lid, key, deepcopy(old), copy(new),
                    "scenario_load_law_reanchor", :synthetic,
                    "$(plan.name): old law :$old_model evaluated at the new reference " *
                    "(power preserved at the reference voltage only)"))
            end
        end
        e.law === :constant_power || (push!(edited_dependent, lid); planned_ref[lid] = vref)
    end
    push!(plan.selections, Dict{String,Any}("edit" => "LoadLawEdit", "selected" => selected,
                                            "explicit" => explicit))
    cause = cache.cause
    if cause !== nothing
        for f in plan.findings
            f.code == "I.SCENARIO.EXCLUDED" && f.detail !== nothing &&
                get(f.detail, "edit_index", 0) == plan.edit_index &&
                f.detail["reason"] == "unresolved_reference" && (f.detail["cause"] = cause)
        end
    end
    if !isempty(edited_dependent)
        _lle_base_check!(net, e, plan, edited_dependent, planned_ref, cache)
    end
    writes
end

# Band of v_nom / expected coil reference accepted as the right coordinate:
# the default band of `check_load_voltage_base_consistency`.
const _LLE_BASE_RATIO = (0.8, 1.25)

# Post-edit voltage-base check (PSK-000004), one load at a time, with the
# same connection geometry the reference resolution uses (a declared `va_nom`,
# split phase, or balanced three-phase). The package contract
# `check_load_voltage_base_consistency` assumes the balanced arrangement for
# DELTA loads; this check follows the declared one instead, so a reference that
# `:connection_nominal` derived is never rejected by a different geometry.
function _lle_base_check!(net, e, plan, ids, planned_ref, cache)
    roles = _index_roles(net)
    mismatched = Tuple{String,Vector{Float64},Vector{Float64}}[]
    for lid in sort(ids)
        load = net["load"][lid]
        ctx = _lle_load_context(net, lid, load, roles)
        expected, why = ctx === nothing ? (nothing, "terminal roles unresolved") :
                        _lle_expected_refs(net, load, ctx, cache)
        vref = planned_ref[lid]
        if expected === nothing
            push!(plan.findings, Finding(WARNING, "W.SCENARIO.LOAD_REFERENCE_UNCHECKED", :scenario,
                :load, lid, "LoadLawEdit could not check the reference voltage of load '$lid' " *
                "against its connection: $why.",
                Dict{String,Any}("edit" => "LoadLawEdit", "edit_index" => plan.edit_index,
                                 "v_nom" => vref, "reason" => why, "knowledge_ids" => ["PSK-000004"])))
            continue
        end
        ratios = vref ./ expected
        all(r -> _LLE_BASE_RATIO[1] <= r <= _LLE_BASE_RATIO[2], ratios) ||
            push!(mismatched, (lid, vref, expected))
    end
    isempty(mismatched) && return nothing
    if !e.allow_base_mismatch
        throw(ArgumentError("LoadLawEdit leaves load(s) " *
            join(["'$(m[1])' (v_nom $(round.(m[2]; digits=1)) V, connection $(round.(m[3]; digits=1)) V)"
                  for m in mismatched], ", ") *
            " outside the band $(_LLE_BASE_RATIO) of the connection voltage (PSK-000004); check " *
            "the reference, or pass allow_base_mismatch = true"))
    end
    for (lid, vref, expected) in mismatched
        push!(plan.findings, Finding(ERROR, "E.SCENARIO.LOAD_REFERENCE_MISMATCH", :scenario,
            :load, lid, "Load '$lid' has v_nom $(round.(vref; digits=1)) V for a connection " *
            "voltage of $(round.(expected; digits=1)) V (allowed by allow_base_mismatch = true).",
            Dict{String,Any}("edit" => "LoadLawEdit", "edit_index" => plan.edit_index,
                             "v_nom" => vref, "expected" => expected, "ratio_band" => collect(_LLE_BASE_RATIO),
                             "knowledge_ids" => ["PSK-000004"])))
    end
    nothing
end

"""
    mix_zip(classes) -> (alpha = (α_Z, α_I, α_P), beta = (β_Z, β_I, β_P))

Aggregate ZIP coefficients of several load classes that share one bus, one
connection and one reference voltage V₀. Each entry of `classes` is a named
tuple `(alpha, beta, p, q)`: the class's ZIP triples and its nominal active and
reactive power at V₀ [W, var].

ZIP is closed under this aggregation. The aggregate active power is
Σᵢ pᵢ (α_Zᵢ r² + α_Iᵢ r + α_Pᵢ) with r = V/V₀, which is ΣP·(α_Z r² + α_I r + α_P)
for α = Σᵢ (pᵢ/Σp) αᵢ, at every voltage, not only at V₀; likewise β with
reactive weights qᵢ/Σq. Each class triple must sum to 1, and then so do the
results. The exponential law is not closed under aggregation (a sum of powers
of r is not a power of r), so there is no exponential counterpart.

Weights may be negative (for example a capacitive class among inductive ones),
but `Σp` and `Σq` must be nonzero; with `Σq = 0` the aggregate reactive law is
undefined and `mix_zip` throws.

# Example
```julia
mix = mix_zip([(alpha=(1.0, 0.0, 0.0), beta=(1.0, 0.0, 0.0), p=600.0, q=100.0),
               (alpha=(0.0, 0.0, 1.0), beta=(0.0, 0.0, 1.0), p=400.0, q=300.0)])
LoadLawEdit(law=:zip, alpha=mix.alpha, beta=mix.beta, reference=:existing)
```
"""
function mix_zip(classes)
    list = collect(classes)
    isempty(list) && throw(ArgumentError("mix_zip needs at least one class"))
    triple(t, name) = begin
        length(t) == 3 && all(x -> x isa Real && isfinite(x), t) ||
            throw(ArgumentError("$name must be three finite numbers"))
        s = sum(t)
        abs(s - 1) <= _ZIP_SUM_TOL ||
            throw(ArgumentError("$name $(Tuple(t)) sums to $s, not 1"))
        Float64.(Tuple(t))
    end
    alphas = NTuple{3,Float64}[]; betas = NTuple{3,Float64}[]
    ps = Float64[]; qs = Float64[]
    for c in list
        all(k -> hasproperty(c, k), (:alpha, :beta, :p, :q)) ||
            throw(ArgumentError("each class needs alpha, beta, p and q"))
        push!(alphas, triple(c.alpha, "alpha")); push!(betas, triple(c.beta, "beta"))
        c.p isa Real && isfinite(c.p) && c.q isa Real && isfinite(c.q) ||
            throw(ArgumentError("class powers p and q must be finite"))
        push!(ps, c.p); push!(qs, c.q)
    end
    P = sum(ps); Q = sum(qs)
    P != 0 || throw(ArgumentError("total active power Σp is zero; the aggregate active law is undefined"))
    Q != 0 || throw(ArgumentError("total reactive power Σq is zero; the aggregate reactive law is undefined"))
    agg(ts, ws, W) = ntuple(j -> sum(ws[i] * ts[i][j] for i in eachindex(ts)) / W, 3)
    (alpha = agg(alphas, ps, P), beta = agg(betas, qs, Q))
end

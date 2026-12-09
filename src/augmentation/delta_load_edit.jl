# DeltaLoadEdit (#415): reconnect a three-phase wye load as a delta load with a
# declared power allocation. Scenario-edit contract in scenario_edits.jl.
#
# A 3-wire delta draws no zero-sequence line current, so no allocation
# reproduces an unbalanced wye load's line currents. At the balanced nominal
# reference Vₐ, V_b = a²Vₐ, V_c = aVₐ (positive sequence, a = e^{j2π/3}),
# removing the zero-sequence current I₀ = (Iₐ+I_b+I_c)/3 changes no total power,
# since Σ V_k conj(I₀) = conj(I₀) Σ V_k = 0. The sequence-matched allocation
# keeps exactly the positive- and negative-sequence line currents:
#   I'_k = I_k − I₀,   I_ab = (I'_a − I'_b)/3 (cyclic, zero circulating current),
# so that I_ab − I_ca = I'_a, and S_ab = V_ab conj(I_ab), Σ S_pair = Σ S_k.
# The allocation is independent of |V|: currents scale as 1/|V|, pair
# voltages as |V|.

"""
    DeltaLoadEdit(; load_ids, allocation=:sequence_match, weights=nothing,
                    sequence=:positive, law_policy=:reject)

Reconnect selected three-phase WYE loads as DELTA loads across their three
phase terminals. A [`ScenarioEdit`](@ref) for [`apply_scenario`](@ref)
(issue #415). This changes the study's load connection; it is not an
equivalence.

Selection
---------
`load_ids` is required: a load id, a vector of ids, or `:all`. Reconnecting
loads changes the network, so it is never the default.

Supported loads
---------------
WYE loads with exactly three phase-role terminals (and optionally a neutral),
resolved from the case's terminal conventions. The delta pairs follow the
order of the phase terminals in `terminal_map`: `(t₁,t₂)`, `(t₂,t₃)`, `(t₃,t₁)`,
as the engine reads a DELTA load. A neutral is never a delta terminal.

Allocation of the nominal complex power
---------------------------------------
- `:sequence_match` (default) — remove the zero-sequence part of the wye load's
  currents at the balanced nominal reference and take the delta currents with
  no circulating component. The delta then draws the same positive- and
  negative-sequence line currents and the same total complex power as the wye
  load at that reference, and no neutral current. For a balanced load it
  reduces to `:equal`. Under strong unbalance a pair can get negative active
  power; that is reported (`W.SCENARIO.DELTA_PAIR_NEGATIVE_POWER`), not repaired.
- `:equal` — each pair gets one third of the total complex power.
- `:weights` — pair `j` gets `weights[j]` of the total (three finite weights
  summing to one).

Only the total complex power at the reference is preserved by every option;
off-reference behavior and per-phase currents are not.

`sequence` declares the phase rotation of the phase terminals in their
`terminal_map` order: `:positive` (t₁ leads t₂ leads t₃) or `:negative`. It
matters only for `:sequence_match`, and is recorded.

Load laws
---------
A constant-power load is converted directly; its `v_nom`, if present, is
multiplied by √3 to give the line-to-line coordinate of the balanced
arrangement. A voltage-dependent load is rejected unless
`law_policy = :carry_coefficients`, which keeps its (identical per-phase)
coefficients as the pair coefficients, anchored at √3·`v_nom`. That changes its
physical response: the coefficients now act on pair voltages. The connection
change and the anchor change are separate manifest entries. Apply a
[`LoadLawEdit`](@ref) afterwards for any other law.

Under `:all`, an ineligible load is reported as `I.SCENARIO.EXCLUDED` with
`reason` one of `not_three_phase_wye`, `unresolved_terminal_roles`,
`malformed_load`, `time_varying_load`, `voltage_dependent_law`,
`unequal_coefficients` or `unequal_reference`.
"""
struct DeltaLoadEdit <: ScenarioEdit
    load_ids   :: Union{Vector{String},Symbol}
    allocation :: Symbol
    weights    :: Union{NTuple{3,Float64},Nothing}
    sequence   :: Symbol
    law_policy :: Symbol
end
# `load_ids` has no default: a connection change of every load must be asked for (`:all`).
function DeltaLoadEdit(; load_ids, allocation::Symbol=:sequence_match, weights=nothing,
                       sequence::Symbol=:positive, law_policy::Symbol=:reject)
    w = weights === nothing ? nothing : _lle_triples(weights, "weights")
    w isa AbstractVector && throw(ArgumentError("weights must be three numbers, one per pair"))
    DeltaLoadEdit(_edit_ids(load_ids, "load_ids"), allocation, w, sequence, law_policy)
end

_reason_hint(::DeltaLoadEdit, r::AbstractString) =
    r == "voltage_dependent_law" ? "pass law_policy = :carry_coefficients, or reconnect first and apply LoadLawEdit afterwards" :
    r == "not_three_phase_wye" ? "only WYE loads with three phase terminals (and optionally a neutral) can be reconnected" :
    r == "unequal_coefficients" ? "make the law identical on every phase first (LoadLawEdit)" :
    r == "unequal_reference" ? "make v_nom identical on every phase first" :
    r == "time_varying_load" ? "resolve the time series first (materialize_scenario with t_index)" : ""

function _validate_edit(e::DeltaLoadEdit)
    e.allocation in (:sequence_match, :equal, :weights) || throw(ArgumentError(
        "DeltaLoadEdit allocation must be :sequence_match, :equal or :weights"))
    e.sequence in (:positive, :negative) ||
        throw(ArgumentError("DeltaLoadEdit sequence must be :positive or :negative"))
    e.law_policy in (:reject, :carry_coefficients) ||
        throw(ArgumentError("DeltaLoadEdit law_policy must be :reject or :carry_coefficients"))
    if e.allocation === :weights
        e.weights === nothing && throw(ArgumentError("allocation = :weights requires weights"))
        all(isfinite, e.weights) && abs(sum(e.weights) - 1) <= _ZIP_SUM_TOL ||
            throw(ArgumentError("weights must be finite and sum to 1, got $(e.weights)"))
    else
        e.weights === nothing ||
            throw(ArgumentError("weights are used only with allocation = :weights"))
    end
    if e.load_ids isa Symbol
        e.load_ids === :all || throw(ArgumentError("load_ids must be :all or a vector of ids"))
    else
        isempty(e.load_ids) && throw(ArgumentError("load_ids must not be empty"))
        length(unique(e.load_ids)) == length(e.load_ids) ||
            throw(ArgumentError("load_ids contains duplicates"))
    end
    nothing
end

"""
Pair complex powers `[S₁₂, S₂₃, S₃₁]` of the sequence-matched delta for wye
phase powers `S` at unit-magnitude balanced phasors of the given rotation.
"""
function _delta_sequence_match(S::AbstractVector{<:Complex}, sequence::Symbol)
    a = cis(2pi / 3)
    V = sequence === :positive ? [1.0 + 0im, a^2, a] : [1.0 + 0im, a, a^2]
    I = conj.(S ./ V)
    I0 = sum(I) / 3
    Ip = I .- I0
    pairs = ((1, 2), (2, 3), (3, 1))
    [(V[i] - V[j]) * conj((Ip[i] - Ip[j]) / 3) for (i, j) in pairs]
end

function _plan_edit(net, e::DeltaLoadEdit, plan::_ScenarioPlan)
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
    writes = _FieldWrite[]
    selected = String[]
    reject(lid, reason) = _scenario_reject!(plan, e, explicit, "load", lid, reason)
    for lid in candidates
        load = loads[lid]
        if !(load isa AbstractDict)
            reject(lid, "malformed_load"); continue
        end
        if string(get(load, "configuration", "WYE")) != "WYE"
            reject(lid, "not_three_phase_wye"); continue
        end
        if get(load, "time_series", nothing) isa AbstractDict && !isempty(load["time_series"])
            reject(lid, "time_varying_load"); continue
        end
        ctx = _device_index_context(net, "load", lid, load; roles)
        if ctx.evidence["reason"] !== nothing
            reject(lid, "unresolved_terminal_roles"); continue
        end
        tm = String.(load["terminal_map"])
        rs = ctx.evidence["resolved_roles"]
        phase_terms = [tm[i] for i in eachindex(tm) if rs[i] == "phase"]
        if length(phase_terms) != 3 || any(r -> !(r in ("phase", "neutral")), rs)
            reject(lid, "not_three_phase_wye"); continue
        end
        p = get(load, "p_nom", nothing); q = get(load, "q_nom", nothing)
        if !(p isa AbstractVector && q isa AbstractVector && length(p) == length(q) == 3 &&
             all(_svedit_real, p) && all(_svedit_real, q))
            reject(lid, "malformed_load"); continue
        end
        model = string(get(load, "model", "constant_power"))
        coeff_fields = [k for k in _LOAD_LAW_FIELDS if haskey(load, k)]
        v0 = get(load, "v_nom", nothing)
        if v0 isa AbstractVector && length(v0) > 1 && !allequal(v0)
            reject(lid, "unequal_reference"); continue
        end
        if model != "constant_power"
            if e.law_policy === :reject
                reject(lid, "voltage_dependent_law"); continue
            end
            uniform = all(k -> (v = load[k]; !(v isa AbstractVector) || length(v) == 1 ||
                                allequal(v)), coeff_fields)
            if !uniform
                reject(lid, "unequal_coefficients"); continue
            end
        end
        S = complex.(Float64.(p), Float64.(q))
        Spair = if e.allocation === :sequence_match
            _delta_sequence_match(S, e.sequence)
        elseif e.allocation === :equal
            fill(sum(S) / 3, 3)
        else
            [w * sum(S) for w in e.weights]
        end
        new_p = real.(Spair); new_q = imag.(Spair)
        push!(selected, lid)
        how = e.allocation === :sequence_match ? "sequence-matched ($(e.sequence) rotation)" :
              e.allocation === :equal ? "equal thirds" : "weights $(e.weights)"
        # What is preserved depends on the law and the allocation: a
        # constant-power load keeps its specified total P + jQ at every
        # operating point; sequence matching also keeps the positive- and
        # negative-sequence line currents, but only at the balanced reference.
        kept = model == "constant_power" ?
            "specified total complex power kept at every operating point" :
            "total complex power equal at the reference voltage only (carried law)"
        lines_kept = e.allocation === :sequence_match ?
            "; line currents match the wye load's (zero sequence removed) at the balanced reference only" :
            "; line currents are not matched"
        note = "$(plan.name): WYE → DELTA across $(join(phase_terms, ", ")); $how; $kept$lines_kept"
        for (key, old, new) in (("configuration", get(load, "configuration", nothing), "DELTA"),
                                ("terminal_map", load["terminal_map"], phase_terms),
                                ("p_nom", p, new_p), ("q_nom", q, new_q))
            push!(writes, _FieldWrite(["load", lid, key], new))
            push!(plan.entries, TransformEntry(:load, lid, key, deepcopy(old), deepcopy(new),
                "scenario_delta_connection", :synthetic, note))
        end
        v = get(load, "v_nom", nothing)
        if v !== nothing
            vals = v isa AbstractVector ? Float64.(v) : [Float64(v)]
            new_v = fill(sqrt(3) * vals[1], 3)
            push!(writes, _FieldWrite(["load", lid, "v_nom"], new_v))
            push!(plan.entries, TransformEntry(:load, lid, "v_nom", deepcopy(v), new_v,
                "scenario_delta_reference", :synthetic,
                "$(plan.name): phase-to-neutral anchor × √3 = line-to-line anchor of the " *
                "balanced arrangement" * (model == "constant_power" ? "" :
                "; law coefficients carried to the pairs (physical response changes)")))
        end
        for k in coeff_fields
            old = load[k]
            vals = old isa AbstractVector ? Float64.(old) : [Float64(old)]
            new = fill(vals[1], 3)
            old == new && continue
            push!(writes, _FieldWrite(["load", lid, k], new))
            push!(plan.entries, TransformEntry(:load, lid, k, deepcopy(old), new,
                "scenario_delta_reference", :synthetic,
                "$(plan.name): coefficient carried to each pair"))
        end
        neg = findall(<(0), new_p)
        isempty(neg) || push!(plan.findings, Finding(WARNING,
            "W.SCENARIO.DELTA_PAIR_NEGATIVE_POWER", :scenario, :load, lid,
            "DeltaLoadEdit gave load '$lid' negative active power on pair(s) $(neg) " *
            "under $(e.allocation) allocation; the pair supplies power at the reference.",
            Dict{String,Any}("edit" => "DeltaLoadEdit", "allocation" => String(e.allocation),
                             "pairs" => neg, "p_nom" => new_p)))
    end
    push!(plan.selections, Dict{String,Any}("edit" => "DeltaLoadEdit", "selected" => selected,
                                            "explicit" => explicit))
    writes
end

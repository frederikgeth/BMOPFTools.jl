# Source impedance: put a Thevenin equivalent of the upstream grid behind an
# ideal voltage source (a ScenarioEdit). A BMOPF voltage source is ideal: it
# pins its bus voltages and supplies any current, so the bus it sits on is an
# infinite bus. This edit moves the source onto a new internal bus and joins
# that bus to the original one through a three-phase series impedance built
# from the upstream short-circuit power (IEC 60909-0 network feeder) or from
# explicit sequence impedances.

"""
    SourceImpedanceEdit(; source_ids=:all, s_sc=nothing, x_over_r=10.0,
                          z0_over_z1=1.0, x0_over_r0=nothing,
                          z1=nothing, z0=nothing, v_base=nothing,
                          c_factor=1.0, id_prefix="srcz_")

Give selected `voltage_source` elements a Thevenin impedance: the source moves
to a new internal bus and a three-phase series branch joins that bus to the
bus it was on. A [`ScenarioEdit`](@ref) for [`apply_scenario`](@ref).

A BMOPF voltage source is ideal, so the bus it sits on is an infinite bus:
no voltage drop, no unbalance and unlimited short-circuit power. Use this edit
to model the strength of the grid behind the source, for example the
published fault level at a substation busbar, or to replace a converter
default such as the OpenDSS 2000 MVA (`W.PROV.DSS_DEFAULT_SOURCE_Z`).

Impedance
---------
Give either a short-circuit power or explicit sequence impedances:

- `s_sc` [VA], the three-phase short-circuit power at the source bus. The
  positive-sequence magnitude is the IEC 60909-0 network-feeder impedance
  `|Z1| = c_factor·U² / s_sc`, split by `x_over_r` (default 10, the
  standard's `R = 0.1·X` when the ratio is unknown; `Inf` gives a pure
  reactance). `U` is `v_base` [V, line-to-line] or, when it is `nothing`,
  √3 times the nominal voltage of the source, the value
  [`voltage_level_analysis`](@ref) also starts from. It does not move with the
  setpoint `v_magnitude`. `c_factor = 1.0`
  suits power-flow studies; IEC 60909 uses 1.05–1.1 for maximum
  short-circuit currents. The zero-sequence magnitude is `z0_over_z1·|Z1|`,
  split by `x0_over_r0` (default `x_over_r`).
- `z1`, `z0` [Ω, complex], the positive- and zero-sequence impedances
  (`z0` defaults to `z1`), for example OpenDSS `Vsource` `Z1`/`Z0`.

The branch carries the symmetric phase matrix with self impedance
`(Z0 + 2Z1)/3` and mutual impedance `(Z0 − Z1)/3` on the three phase
conductors. Its zero-sequence current returns through earth, because the
source is referenced to earth and the original bus's neutral is held at
earth potential (below).

Effect on each selected source at bus `B`
-----------------------------------------
1. A new bus `<id_prefix><source id>` with the source's three phase
   terminals, no neutral, and the `v_declared` of `B` if it has one.
2. A linecode and a 1 m line of the same id from the new bus to `B`, phase
   terminals only. The linecode's `source` field names it a Thevenin
   equivalent, so provenance checks do not treat it as authored line data,
   and its `derivation` records the inputs.
3. The source moves to the new bus with its phase entries only; its
   magnitudes, angles, bounds and cost are unchanged. A neutral or earth
   entry is dropped: the new bus has no neutral.
4. The neutral-role terminals of `B` that the source held at 0 V are added to
   `B`'s `perfectly_grounded_terminals`, so the edit changes the series
   impedance and nothing else.

Bounds (`p_min`, `p_max`, `q_min`, `q_max`) and `cost` now apply behind the
impedance; `W.SCENARIO.SOURCE_BOUNDS_REFERRED` says so when the source has
them. New ids that clash with existing components get a numeric suffix.

Selection
---------
`source_ids` is a source id, a vector of ids, or `:all`. An explicit id that
is unknown or ineligible raises an `ArgumentError`; under `:all` an ineligible
source is reported as `I.SCENARIO.EXCLUDED` with `reason` one of
`unresolved_terminal_roles`, `malformed_setpoint`, `no_phase_terminal`,
`time_varying_setpoint`, `not_three_phase`, `shared_bus` (another voltage source
sits on the same bus, which would get a second branch in parallel) or
`already_has_source_impedance`
(the source was already moved by this edit or by [`UpstreamSupplyEdit`](@ref),
or it sits behind a line whose linecode is tagged as a Thevenin equivalent,
as [`from_dss`](@ref) imports an OpenDSS `Vsource`; apply edits to the base
case, or replace that impedance by hand).

# Example
```julia
# 250 MVA fault level at an 11 kV busbar, X/R = 10, Z0 = Z1
strong, manifest = apply_scenario(net, [SourceImpedanceEdit(s_sc=250e6)])
```
"""
struct SourceImpedanceEdit <: ScenarioEdit
    source_ids :: Union{Vector{String},Symbol}
    s_sc       :: Union{Float64,Nothing}
    x_over_r   :: Float64
    z0_over_z1 :: Float64
    x0_over_r0 :: Union{Float64,Nothing}
    z1         :: Union{ComplexF64,Nothing}
    z0         :: Union{ComplexF64,Nothing}
    v_base     :: Union{Float64,Nothing}
    c_factor   :: Float64
    id_prefix  :: String
end
function SourceImpedanceEdit(; source_ids=:all, s_sc=nothing, x_over_r=10.0,
                             z0_over_z1=1.0, x0_over_r0=nothing, z1=nothing, z0=nothing,
                             v_base=nothing, c_factor=1.0, id_prefix::AbstractString="srcz_")
    opt(x, name) = x === nothing ? nothing : _edit_float(x, name)
    SourceImpedanceEdit(_edit_ids(source_ids, "source_ids"), opt(s_sc, "s_sc"),
        _edit_float(x_over_r, "x_over_r"), _edit_float(z0_over_z1, "z0_over_z1"),
        opt(x0_over_r0, "x0_over_r0"), _edit_complex(z1, "z1"), _edit_complex(z0, "z0"),
        opt(v_base, "v_base"), _edit_float(c_factor, "c_factor"), String(id_prefix))
end

function _edit_complex(x, name)
    x === nothing && return nothing
    x isa Number && !(x isa Bool) ||
        throw(ArgumentError("$name must be a (complex) number, got $(repr(x))"))
    ComplexF64(x)
end

_reason_hint(::SourceImpedanceEdit, r::AbstractString) =
    r == "not_three_phase" ? "the edit needs a source with exactly three phase-role terminals" :
    r == "already_has_source_impedance" ? "apply the edit to the base case; a second impedance would be in series with the first" :
    _reason_hint(SourceVoltageEdit(factor=1.0), r)

_srcz_ratio_ok(x) = (isfinite(x) && x >= 0) || x == Inf

function _validate_source_ids(ids, edit)
    if ids isa Symbol
        ids === :all || throw(ArgumentError("$edit source_ids must be :all or a vector of ids"))
    else
        isempty(ids) && throw(ArgumentError("$edit source_ids must not be empty"))
        length(unique(ids)) == length(ids) ||
            throw(ArgumentError("$edit source_ids contains duplicates"))
    end
end

function _validate_edit(e::SourceImpedanceEdit)
    _validate_source_ids(e.source_ids, "SourceImpedanceEdit")
    (e.s_sc === nothing) != (e.z1 === nothing) || throw(ArgumentError(
        "SourceImpedanceEdit needs exactly one of s_sc (short-circuit power) or z1 (impedance)"))
    if e.s_sc !== nothing
        isfinite(e.s_sc) && e.s_sc > 0 ||
            throw(ArgumentError("s_sc must be finite and positive, got $(e.s_sc)"))
        e.z0 === nothing || throw(ArgumentError("z0 goes with z1; with s_sc use z0_over_z1"))
        _srcz_ratio_ok(e.x_over_r) ||
            throw(ArgumentError("x_over_r must be nonnegative (Inf for a pure reactance)"))
        isfinite(e.z0_over_z1) && e.z0_over_z1 > 0 ||
            throw(ArgumentError("z0_over_z1 must be finite and positive"))
        e.x0_over_r0 === nothing || _srcz_ratio_ok(e.x0_over_r0) ||
            throw(ArgumentError("x0_over_r0 must be nonnegative (Inf for a pure reactance)"))
        isfinite(e.c_factor) && e.c_factor > 0 ||
            throw(ArgumentError("c_factor must be finite and positive"))
        e.v_base === nothing || (isfinite(e.v_base) && e.v_base > 0) ||
            throw(ArgumentError("v_base must be finite and positive"))
    else
        for (name, z) in (("z1", e.z1), ("z0", e.z0))
            z === nothing && continue
            isfinite(z) && real(z) >= 0 && abs(z) > 0 ||
                throw(ArgumentError("$name must be finite and nonzero with a nonnegative resistance, got $z"))
        end
        e.v_base === nothing || throw(ArgumentError("v_base is used only with s_sc"))
    end
    isempty(strip(e.id_prefix)) && throw(ArgumentError("id_prefix must not be empty"))
    nothing
end

# Split a magnitude by an X/R ratio (Inf: pure reactance).
function _srcz_split(zmag, xr)
    xr == Inf && return complex(0.0, zmag)
    r = zmag / sqrt(1 + xr^2)
    complex(r, xr * r)
end

# Sequence impedances (Z1, Z0) of the edit for line-to-line base `U`.
function _srcz_sequence(e::SourceImpedanceEdit, U)
    e.z1 !== nothing && return (e.z1, something(e.z0, e.z1))
    z1mag = e.c_factor * U^2 / e.s_sc
    (_srcz_split(z1mag, e.x_over_r),
     _srcz_split(e.z0_over_z1 * z1mag, something(e.x0_over_r0, e.x_over_r)))
end

# Symmetric 3×3 phase-impedance linecode (Ω per meter, used on a 1 m line).
function _srcz_linecode(z1, z0, derivation)
    zs, zm = (z0 + 2z1) / 3, (z0 - z1) / 3
    lc = Dict{String,Any}("source" => "Thevenin equivalent (scenario edit)",
                          "derivation" => derivation)
    for i in 1:3, j in 1:3
        z = i == j ? zs : zm
        lc["R_series_$(i)_$(j)"] = real(z)
        lc["X_series_$(i)_$(j)"] = imag(z)
    end
    lc
end

# A fresh id `base`, `base_2`, … not in `taken`; the chosen id is added to it.
function _scenario_fresh_id!(taken::Set{String}, base::AbstractString)
    id = String(base); k = 1
    while id in taken
        k += 1; id = "$(base)_$k"
    end
    push!(taken, id)
    id
end

# Whether a line at `bid` carries a linecode tagged as a source (Thevenin)
# equivalent, as from_dss writes the impedance of an OpenDSS Vsource.
function _srcmove_behind_thevenin(net, bid)
    lcs = get(net, "linecode", Dict())
    any(get(net, "line", Dict())) do (_, l)
        l isa AbstractDict && (get(l, "bus_from", nothing) == bid || get(l, "bus_to", nothing) == bid) &&
            _is_source_equivalent_linecode(get(lcs, get(l, "linecode", ""), nothing))
    end
end

# Eligibility shared by the two source-moving edits: the source's three phase
# positions, the neutral-role terminals of its bus, and a reason (`nothing` if
# eligible).
function _srcmove_eligibility(net, sid, vs, roles)
    phases, reason = _svedit_eligibility(net, sid, vs, roles)
    reason === nothing || return (phases, String[], reason)
    length(phases) == 3 || return (phases, String[], "not_three_phase")
    prov = _scenario_provenance(net)
    prov !== nothing && (haskey(prov, "voltage_source/$sid/source_impedance") ||
                         haskey(prov, "voltage_source/$sid/upstream_supply")) &&
        return (phases, String[], "already_has_source_impedance")
    _srcmove_behind_thevenin(net, vs["bus"]) &&
        return (phases, String[], "already_has_source_impedance")
    any(((k, o),) -> k != sid && o isa AbstractDict && get(o, "bus", nothing) == vs["bus"],
        get(net, "voltage_source", Dict())) && return (phases, String[], "shared_bus")
    bus = net["bus"][vs["bus"]]
    neutrals = String[t for t in String.(get(bus, "terminal_names", String[]))
                      if roles !== nothing && t in roles.neutral]
    (phases, neutrals, nothing)
end

# Selection candidates shared by the two source-moving edits.
function _srcmove_candidates(net, ids)
    sources = get(net, "voltage_source", Dict())
    explicit = ids isa Vector
    if explicit
        for sid in ids
            haskey(sources, sid) || throw(ArgumentError("unknown voltage_source '$sid'"))
        end
    end
    (explicit ? copy(ids) : sort!(collect(keys(sources))), explicit)
end

# Plan the move of source `sid` to bus `newbus` (phase entries only) and the
# ideal grounding of the neutrals it held at 0 V on its old bus (unless
# `ground_neutrals = false`). `angle_shift` is added to every phase angle;
# `magnitudes` replaces the phase magnitudes. Returns the old source fields.
function _srcmove_plan!(writes, plan, net, sid, vs, phases, neutrals, newbus, angle_shift,
                        rule, note, editname; ground_neutrals::Bool=true, added="impedance",
                        magnitudes=nothing)
    old = Dict{String,Any}(k => deepcopy(vs[k]) for k in ("bus", "terminal_map", "v_magnitude", "v_angle"))
    tm = String.(vs["terminal_map"])
    new = Dict{String,Any}("bus" => newbus, "terminal_map" => tm[phases],
        "v_magnitude" => magnitudes === nothing ? Float64.(vs["v_magnitude"])[phases] : magnitudes,
        "v_angle" => Float64.(vs["v_angle"])[phases] .+ angle_shift)
    for k in ("bus", "terminal_map", "v_magnitude", "v_angle")
        old[k] == new[k] && continue
        push!(writes, _FieldWrite(["voltage_source", sid, k], new[k]))
        push!(plan.entries, TransformEntry(:voltage_source, sid, k, deepcopy(old[k]),
            deepcopy(new[k]), rule, :synthetic, note))
    end
    bid = vs["bus"]
    bus = net["bus"][bid]
    grounded = String.(get(bus, "perfectly_grounded_terminals", String[]))
    missing_n = ground_neutrals ? [n for n in neutrals if !(n in grounded)] : String[]
    if !isempty(missing_n)
        g = vcat(grounded, missing_n)
        push!(writes, _FieldWrite(["bus", bid, "perfectly_grounded_terminals"], g))
        push!(plan.entries, TransformEntry(:bus, bid, "perfectly_grounded_terminals",
            copy(grounded), copy(g),   # an absent field is the empty list, as in the baseline
            rule, :synthetic,
            "$(plan.name): neutral held at 0 V by voltage_source '$sid' before it moved, now an ideal ground"))
        _scenario_baseline(net, "bus", bid, "perfectly_grounded_terminals") === nothing &&
            push!(plan.baselines, (_scenario_baseline_key("bus", bid, "perfectly_grounded_terminals"),
                Dict{String,Any}("baseline" => copy(grounded), "edit" => editname,
                                 "scenario" => plan.name)))
    end
    bounded = [k for k in ("p_min", "p_max", "q_min", "q_max")
               if get(vs, k, nothing) isa AbstractVector && !isempty(vs[k])]
    haskey(vs, "cost") && push!(bounded, "cost")
    isempty(bounded) || push!(plan.findings, Finding(WARNING,
        "W.SCENARIO.SOURCE_BOUNDS_REFERRED", :scenario, :voltage_source, sid,
        "$editname moved voltage_source '$sid' from bus '$bid' to bus '$newbus': its " *
        "$(join(bounded, ", ")) now apply at the new bus, upstream of the added " *
        "$added, and include its losses. Rescale them if they were meant at '$bid'.",
        Dict{String,Any}("edit" => editname, "edit_index" => plan.edit_index,
                         "fields" => bounded, "old_bus" => bid, "new_bus" => newbus)))
    old
end

# Record a whole new component at `path` (["bus", id] or
# ["transformer", subtype, id]) and its ownership.
function _scenario_add_object!(writes, plan, path::Vector{String}, record, rule, note,
                               editname, extra=Dict{String,Any}())
    family, id = path[1], path[end]
    push!(writes, _FieldWrite(path, record))
    push!(plan.entries, TransformEntry(Symbol(family), id, "*", nothing, deepcopy(record), rule,
                                       :synthetic, note))
    push!(plan.baselines, ("$family/$id/owner", merge(Dict{String,Any}("baseline" => nothing,
        "edit" => editname, "scenario" => plan.name), extra)))
end

# Line-to-line nominal voltage of a three-phase source (`source_nominal.jl`), not
# its set-point.
_srcmove_v_ll(net, sid) = sqrt(3) * _source_nominal(net, sid)

# Add the Thevenin bus, linecode and line of `e` for source `sid` (phase
# labels `ph`, line-to-line base `U`), the line ending at bus `to_bus`. Returns
# the new ids and the manifest note.
function _srcz_branch!(writes, plan, taken, e::SourceImpedanceEdit, sid, ph, U, to_bus, editname;
                       declared=nothing)
    z1, z0 = _srcz_sequence(e, U)
    base = "$(e.id_prefix)$sid"
    nb = _scenario_fresh_id!(taken["bus"], base)
    lid = _scenario_fresh_id!(taken["line"], base)
    lcid = _scenario_fresh_id!(taken["linecode"], base)
    derivation = Dict{String,Any}(
        "method" => e.s_sc === nothing ? "sequence_impedance" : "iec60909_network_feeder",
        "tool" => "BMOPFTools $editname",
        "z1_ohm" => [real(z1), imag(z1)], "z0_ohm" => [real(z0), imag(z0)])
    if e.s_sc !== nothing
        derivation["s_sc_VA"] = e.s_sc; derivation["v_base_V"] = U
        derivation["c_factor"] = e.c_factor; derivation["x_over_r"] = e.x_over_r
        derivation["z0_over_z1"] = e.z0_over_z1
    end
    desc = e.s_sc === nothing ? "Z1 = $(z1) Ω, Z0 = $(z0) Ω" :
           "S″k = $(e.s_sc) VA at U = $(round(U; sigdigits=6)) V (Z1 = $(round(z1; sigdigits=6)) Ω)"
    note = "$(plan.name): Thevenin equivalent behind voltage_source '$sid', $desc"
    owner = Dict{String,Any}("source" => sid)
    bus = Dict{String,Any}("terminal_names" => copy(ph))
    declared === nothing || (bus["v_declared"] = declared)
    _scenario_add_object!(writes, plan, ["bus", nb], bus,
        "scenario_source_impedance", note, editname, owner)
    _scenario_add_object!(writes, plan, ["linecode", lcid], _srcz_linecode(z1, z0, derivation),
        "scenario_source_impedance", note, editname, owner)
    _scenario_add_object!(writes, plan, ["line", lid],
        Dict{String,Any}("bus_from" => nb, "bus_to" => to_bus, "terminal_map_from" => copy(ph),
                         "terminal_map_to" => copy(ph), "linecode" => lcid, "length" => 1.0),
        "scenario_source_impedance", note, editname, owner)
    (nb, lid, lcid, note)
end

function _plan_edit(net, e::SourceImpedanceEdit, plan::_ScenarioPlan)
    _validate_edit(e)
    candidates, explicit = _srcmove_candidates(net, e.source_ids)
    sources = get(net, "voltage_source", Dict())
    roles = _index_roles(net)
    taken = Dict(f => Set{String}(keys(get(net, f, Dict()))) for f in ("bus", "line", "linecode"))
    writes = _FieldWrite[]
    selected = String[]
    for sid in candidates
        vs = sources[sid]
        phases, neutrals, reason = _srcmove_eligibility(net, sid, vs, roles)
        if reason !== nothing
            _scenario_reject!(plan, e, explicit, "voltage_source", sid, reason)
            continue
        end
        push!(selected, sid)
        bid = vs["bus"]
        U = something(e.v_base, _srcmove_v_ll(net, sid))
        ph = String.(vs["terminal_map"])[phases]
        nb, lid, lcid, note = _srcz_branch!(writes, plan, taken, e, sid, ph, U, bid,
                                            "SourceImpedanceEdit"; declared=_declared_nominal(net, bid))
        old = _srcmove_plan!(writes, plan, net, sid, vs, phases, neutrals, nb, 0.0,
                             "scenario_source_impedance", note, "SourceImpedanceEdit")
        push!(plan.baselines, ("voltage_source/$sid/source_impedance", Dict{String,Any}(
            "baseline" => old, "edit" => "SourceImpedanceEdit", "scenario" => plan.name,
            "bus" => nb, "line" => lid, "linecode" => lcid)))
    end
    push!(plan.selections, Dict{String,Any}("edit" => "SourceImpedanceEdit",
                                            "selected" => selected, "explicit" => explicit))
    writes
end

# Default voltage floor for the power flow and the feasibility OPF (issue #562).
#
# Near voltage collapse a nodal model has a high-voltage and a low-voltage
# branch of solutions. Without a lower voltage bound, the power flow can land on
# the low-voltage root, and the feasibility OPF past the nose can wander between
# the two and run to the iteration limit. This package prefers the high-voltage
# solution: a bus that declares no lower voltage bound gets a default floor of
# default_v_floor_pu · V_base on voltage magnitudes that do not depend on the
# earth reference:
#
#   * a bus with two or more phase terminals: every phase-to-phase magnitude,
#     |v_i − v_j| ≥ default_v_floor_pu · V_base;
#   * a bus with one phase terminal: its phase-to-neutral magnitude, or its
#     phase-to-earth magnitude when the bus has no neutral.
#
# Phase-to-earth magnitudes on multi-phase buses are deliberately not floored.
# An ungrounded delta has no defined voltage to earth (one corner can solve at
# 0 V), and on high-leg or open-delta secondaries the legs sit at half the
# per-unit base; a phase-to-earth floor would make healthy networks infeasible
# there. Phase-to-phase magnitudes are at least V_base on every such bus
# observed (two legs of a split-phase or high-leg bank: 2 × leg = V_base;
# three-phase wye: √3 V_base), so a 0.5 floor is well clear of normal operation.
#
#   * V_base is the classic per-unit voltage base (the source's phase-to-neutral
#     magnitude propagated through isolating transformers by their nominal
#     ratios), computed on the SI working network, so the floor is the same
#     number of volts in SI, in classic per unit and under any other scaling
#     policy.
#   * A bus that declares any lower voltage bound (`v_min`, `vpn_min`,
#     `vpp_min`, `vpos_min`) gets no floor, so a declared bound is never
#     tightened. The power flow ignores declared bounds by design, so such a
#     bus has no lower voltage bound in the power flow at all.
#   * Phase terminals are those `v_min` applies to (not neutrals or earth
#     labels). A pair whose two terminals are both grounded or source-fixed,
#     or a single-phase terminal that is, carries no floor.
#
# The floor is part of the problem it is added to. A feasibility OPF whose
# solution sits on the floor reports the least residual current with every
# floored magnitude at or above the floor, not the distance to the nearest
# power flow; the result records what was floored and what sits on it.

# Private working-net keys: the floor in working units and in volts.
const _DEFAULT_V_FLOOR_KEY = "_default_v_floor"
const _DEFAULT_V_FLOOR_SI_KEY = "_default_v_floor_V"

# A solved terminal "sits on" the floor within this relative tolerance; one
# constant, shared with the post-solve Finding (src/validation/solution.jl).
const _DEFAULT_V_FLOOR_ACTIVE_RTOL = BMOPFTools._DEFAULT_V_FLOOR_ACTIVE_RTOL

# The floor's definition, recorded verbatim in every result that carries it.
const _DEFAULT_V_FLOOR_DEFINITION =
    "On a bus that declares no lower voltage bound (v_min, vpn_min, vpp_min, " *
    "vpos_min): every phase-to-phase magnitude |v_i - v_j| >= v_floor_pu * V_base " *
    "if the bus has two or more phase terminals; otherwise the phase-to-neutral " *
    "magnitude (phase-to-earth without a neutral) >= v_floor_pu * V_base. V_base " *
    "is the bus's classic per-unit voltage base (phase-to-neutral nominal). On a " *
    "three-phase wye bus the phase-to-phase floor is v_floor_pu / sqrt(3) of the " *
    "line-to-line nominal (0.29 pu at v_floor_pu = 0.5)."

# Keyword validation shared by solve_pf and solve_feasibility_opf.
function _check_default_v_floor(floor_pu)
    floor_pu === nothing && return nothing
    (floor_pu isa Real && isfinite(floor_pu) && 0 < floor_pu < 1) ||
        throw(ArgumentError(
            "default_v_floor_pu must be `nothing` (no default floor) or a real " *
            "number strictly between 0 and 1, got $(repr(floor_pu))"))
    return Float64(floor_pu)
end

_declares_lower_voltage_bound(bus) =
    any(f -> get(bus, f, nothing) !== nothing, _MAGNITUDE_LOWER_FIELDS)

"""
    _stamp_default_voltage_floor!(working, floor_pu)

Record the default floor, in volts, on every bus of the SI working network that
declares no lower voltage bound. Runs before any per-unit scaling.
"""
function _stamp_default_voltage_floor!(working::Dict{String,Any}, floor_pu)
    floor_pu === nothing && return working
    v_base = _compute_classic_bases(working, 1.0).v_base   # V_base does not depend on S_base
    for (bid, bus) in get(working, "bus", Dict())
        bus isa AbstractDict || continue
        _declares_lower_voltage_bound(bus) && continue
        floor_V = floor_pu * v_base[String(bid)]
        bus[_DEFAULT_V_FLOOR_SI_KEY] = floor_V
        bus[_DEFAULT_V_FLOOR_KEY] = floor_V
    end
    return working
end

"""
    _scale_default_voltage_floor!(working, bases)

Convert the stamped floor to the working coordinates of a scaled network.
"""
function _scale_default_voltage_floor!(working::Dict{String,Any}, bases)
    bases === nothing && return working
    for (bid, bus) in get(working, "bus", Dict())
        bus isa AbstractDict && haskey(bus, _DEFAULT_V_FLOOR_SI_KEY) || continue
        bus[_DEFAULT_V_FLOOR_KEY] =
            Float64(bus[_DEFAULT_V_FLOOR_SI_KEY]) / bases.v_base[String(bid)]
    end
    return working
end

"""
    _add_default_voltage_floor!(ctx, floor_pu)

Add the default floor on every bus carrying a stamped floor (phase-to-phase
pairs on multi-phase buses, phase-to-neutral or phase-to-earth on single-phase
ones), register the rows as `:bus_voltage_default_floor`, and register the
extractor that reports the floor in the result.
"""
function _add_default_voltage_floor!(ctx::OpfContext, floor_pu)
    floor_pu === nothing && return nothing
    model = ctx.model; vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
    earth = BMOPFTools._earth_labels(ctx.net)
    fixed = _source_fixed_terminals(ctx.net)
    nlabels = BMOPFTools._neutral_labels(ctx.net)
    pinned(key) = key in ctx.grounded || key in fixed
    # Each entry: (bus, kind, terminals, working floor, floor in V). For
    # "phase_to_earth" the magnitude is |v_t|; otherwise |v_t1 − v_t2|.
    floored = Tuple{String,String,Vector{String},Float64,Float64}[]
    for (bid, bus) in get(ctx.net, "bus", Dict())
        bus isa AbstractDict && haskey(bus, _DEFAULT_V_FLOOR_KEY) || continue
        b = String(bid)
        floor_w = Float64(bus[_DEFAULT_V_FLOOR_KEY])
        floor_V = Float64(bus[_DEFAULT_V_FLOOR_SI_KEY])
        terminals = get(ctx.bus_terminals, bid, String[])
        neutral = BMOPFTools._neutral_terminal(terminals, nlabels)
        phases = [String(t) for t in terminals
                  if t != neutral && !(t in earth) && haskey(vr, (b, String(t)))]
        if length(phases) >= 2
            for i in 1:length(phases)-1, j in i+1:length(phases)
                ki = (b, phases[i]); kj = (b, phases[j])
                pinned(ki) && pinned(kj) && continue
                push!(floored, (b, "phase_to_phase", [phases[i], phases[j]], floor_w, floor_V))
            end
        elseif length(phases) == 1
            k = (b, phases[1])
            pinned(k) && continue
            if neutral !== nothing && haskey(vr, (b, String(neutral)))
                push!(floored, (b, "phase_to_neutral", [phases[1], String(neutral)], floor_w, floor_V))
            else
                push!(floored, (b, "phase_to_earth", [phases[1]], floor_w, floor_V))
            end
        end
    end
    sort!(floored; by=e -> (e[1], e[3]))
    for (b, kind, ts, floor_w, _) in floored
        dr, di = _floor_difference(vr, vi, b, ts)
        cref = @constraint(model, dr^2 + di^2 >= floor_w^2)
        _register_semantic_constraint!(ctx, :bus_voltage_default_floor, (b, ts...), cref)
    end
    BMOPFTools.register_opf_result_extractor!(ctx, :BMOPFToolsDefaultVoltageFloor,
        (c, result) -> _extract_default_voltage_floor!(c, result, floor_pu, floored))
    return floored
end

# Rectangular components of the floored voltage: v_t, or v_t1 − v_t2.
_floor_difference(vr, vi, b, ts) = length(ts) == 1 ?
    (vr[(b, ts[1])], vi[(b, ts[1])]) :
    (vr[(b, ts[1])] - vr[(b, ts[2])], vi[(b, ts[1])] - vi[(b, ts[2])])

# Report the floor in volts (it survives per-unit unwrapping untouched) and the
# floored magnitudes whose solved value sits on it.
function _extract_default_voltage_floor!(ctx::OpfContext, result::Dict{String,Any},
                                         floor_pu::Float64, floored)
    model = ctx.model
    solved = JuMP.termination_status(model) in (JuMP.MOI.LOCALLY_SOLVED,
                 JuMP.MOI.OPTIMAL, JuMP.MOI.ALMOST_LOCALLY_SOLVED) &&
             JuMP.result_count(model) >= 1 &&
             JuMP.primal_status(model) != JuMP.MOI.NO_SOLUTION
    floors = Dict{String,Any}[]
    at_floor = Dict{String,Any}[]
    for (b, kind, ts, floor_w, floor_V) in floored
        entry = Dict{String,Any}("bus" => b, "kind" => kind,
                                 "terminals" => copy(ts), "floor_V" => floor_V)
        push!(floors, entry)
        solved || continue
        dr, di = _floor_difference(ctx.vars[:vr], ctx.vars[:vi], b, ts)
        vm_w = hypot(JuMP.value(dr), JuMP.value(di))
        if vm_w <= floor_w * (1 + _DEFAULT_V_FLOOR_ACTIVE_RTOL)
            push!(at_floor, merge(entry, Dict{String,Any}("vm_V" => vm_w * floor_V / floor_w)))
        end
    end
    result["default_voltage_floor"] = Dict{String,Any}(
        "v_floor_pu" => floor_pu,
        "voltage_base" => "classic per-unit voltage base of the bus",
        "definition" => _DEFAULT_V_FLOOR_DEFINITION,
        "three_phase_wye_effective_floor_pu_of_line_to_line" => floor_pu / sqrt(3),
        "active_rtol" => _DEFAULT_V_FLOOR_ACTIVE_RTOL,
        "floors" => floors,
        "at_floor" => at_floor,
    )
    return result
end

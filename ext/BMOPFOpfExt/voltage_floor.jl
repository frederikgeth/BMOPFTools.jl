# Default voltage floor for the power flow and the feasibility OPF (issue #562).
#
# Near voltage collapse a nodal model has a high-voltage and a low-voltage
# branch of solutions. Without a lower voltage bound, the power flow can land on
# the low-voltage root, and the feasibility OPF past the nose can wander between
# the two and run to the iteration limit. This package prefers the high-voltage
# solution: a terminal whose bus declares no lower voltage bound gets a default
# floor |v| ≥ default_v_floor_pu · V_base.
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
#   * The floor applies to the terminals `v_min` would apply to: phase
#     terminals, not neutrals, earth labels, grounded or source-fixed ones.
#
# The floor is part of the problem it is added to. A feasibility OPF whose
# solution sits on the floor reports the least residual current with every
# floored terminal at or above the floor, not the distance to the nearest power
# flow; the result records which terminals were floored and which sit on it.

# Private working-net keys: the floor in working units and in volts.
const _DEFAULT_V_FLOOR_KEY = "_default_v_floor"
const _DEFAULT_V_FLOOR_SI_KEY = "_default_v_floor_V"

# A solved terminal "sits on" the floor within this relative tolerance; one
# constant, shared with the post-solve Finding (src/validation/solution.jl).
const _DEFAULT_V_FLOOR_ACTIVE_RTOL = BMOPFTools._DEFAULT_V_FLOOR_ACTIVE_RTOL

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

Add |v|² ≥ floor² at each eligible phase terminal of every bus carrying a
stamped floor, register the rows as `:bus_voltage_default_floor`, and register
the extractor that reports the floor in the result.
"""
function _add_default_voltage_floor!(ctx::OpfContext, floor_pu)
    floor_pu === nothing && return nothing
    model = ctx.model; vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
    earth = BMOPFTools._earth_labels(ctx.net)
    fixed = _source_fixed_terminals(ctx.net)
    nlabels = BMOPFTools._neutral_labels(ctx.net)
    floored = Dict{Tuple{String,String},Tuple{Float64,Float64}}()   # key => (working, V)
    for (bid, bus) in get(ctx.net, "bus", Dict())
        bus isa AbstractDict && haskey(bus, _DEFAULT_V_FLOOR_KEY) || continue
        floor_w = Float64(bus[_DEFAULT_V_FLOOR_KEY])
        floor_V = Float64(bus[_DEFAULT_V_FLOOR_SI_KEY])
        terminals = get(ctx.bus_terminals, bid, String[])
        neutral = BMOPFTools._neutral_terminal(terminals, nlabels)
        for t in terminals
            (t == neutral || t in earth) && continue
            key = (String(bid), String(t))
            (key in ctx.grounded || key in fixed) && continue
            haskey(vr, key) || continue
            cref = @constraint(model, vr[key]^2 + vi[key]^2 >= floor_w^2)
            _register_semantic_constraint!(ctx, :bus_voltage_default_floor, key, cref)
            floored[key] = (floor_w, floor_V)
        end
    end
    BMOPFTools.register_opf_result_extractor!(ctx, :BMOPFToolsDefaultVoltageFloor,
        (c, result) -> _extract_default_voltage_floor!(c, result, floor_pu, floored))
    return floored
end

# Report the floor in volts (it survives per-unit unwrapping untouched) and the
# terminals whose solved magnitude sits on it.
function _extract_default_voltage_floor!(ctx::OpfContext, result::Dict{String,Any},
                                         floor_pu::Float64, floored)
    model = ctx.model
    solved = JuMP.termination_status(model) in (JuMP.MOI.LOCALLY_SOLVED,
                 JuMP.MOI.OPTIMAL, JuMP.MOI.ALMOST_LOCALLY_SOLVED) &&
             JuMP.result_count(model) >= 1 &&
             JuMP.primal_status(model) != JuMP.MOI.NO_SOLUTION
    terminals = Dict{String,Any}()
    at_floor = Dict{String,Any}[]
    for (key, (floor_w, floor_V)) in sort!(collect(floored); by=first)
        bid, t = key
        get!(terminals, bid, Dict{String,Any}())[t] = floor_V
        solved || continue
        vm_w = hypot(JuMP.value(ctx.vars[:vr][key]), JuMP.value(ctx.vars[:vi][key]))
        if vm_w <= floor_w * (1 + _DEFAULT_V_FLOOR_ACTIVE_RTOL)
            push!(at_floor, Dict{String,Any}(
                "bus" => bid, "terminal" => t,
                "vm_V" => vm_w * floor_V / floor_w, "floor_V" => floor_V))
        end
    end
    result["default_voltage_floor"] = Dict{String,Any}(
        "v_floor_pu" => floor_pu,
        "voltage_base" => "classic per-unit voltage base of the bus",
        "active_rtol" => _DEFAULT_V_FLOOR_ACTIVE_RTOL,
        "terminals" => terminals,
        "terminals_at_floor" => at_floor,
    )
    return result
end

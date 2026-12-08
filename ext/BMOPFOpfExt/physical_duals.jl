# Physical-unit duals: one exposed quantity in every scaling mode.
#
# For a registered row g(x) ∈ S with right-hand side b, the physical dual is
#
#     ∂f*/∂b_SI = sense_sign · dual_JuMP / c_row
#
# where c_row is the SI size of one model unit of the row and sense_sign is +1
# for a minimization and −1 for a maximization. JuMP's dual of g(x) ∈ S in a
# minimization is ∂f*/∂b for equality, `≤` and `≥` rows alike (MOI's
# Lagrangian convention), so only the objective sense needs correcting. The
# native objectives are in the same physical units in every scaling mode
# (costs are scaled by each bus's power base), so no objective factor enters.
# `marginal_prices.jl` applies the same rule to KCL and load-power rows.
#
# Each supported family declares the unit of its row and how to find the bus
# that owns the row's coordinates. A family that is not declared here is
# rejected explicitly rather than converted with a guessed base.

# Squared voltage-magnitude bounds `|ΔV|² ≥ v_lim²` / `≤ v_lim²` (model V²).
const _PHYSICAL_DUAL_V2_BOUNDS = (
    :bus_voltage_lower, :bus_voltage_upper,
    :bus_vpn_lower, :bus_vpn_upper,
    :bus_vpp_lower, :bus_vpp_upper,
    :bus_positive_sequence_lower, :bus_positive_sequence_upper,
    :bus_voltage_study_floor,
)

# Rows in V² that are not a bound on one magnitude (`|V2|² ≤ u²|V1|²`).
const _PHYSICAL_DUAL_V2_ROWS = (:bus_voltage_unbalance_factor,)

# Normalized magnitude cones `(a/lim)² + (b/lim)² ≤ 1`: dimensionless rows.
const _PHYSICAL_DUAL_NORMALIZED = (
    :line_current_thermal, :switch_current_thermal,
    :transformer_current_thermal, :nwind_current_thermal,
    :ibr_current_thermal, :ibr_neutral_current_thermal,
    :transformer_apparent_power_circle, :bus_neutral_voltage_upper,
    :dc_branch_current_thermal, :dc_branch_power_thermal,
)

_dual_owner_bus(ctx, component, id, field="bus") =
    String(ctx.net[component][string(id)][field])

# family => (unit, domain, index -> owning bus)
function _physical_dual_declaration(ctx::OpfContext, family::Symbol, index)
    ac(unit, bus) = (unit=unit, domain=:ac, bus=String(bus))
    dc(unit, bus) = (unit=unit, domain=:dc, bus=String(bus))
    name = String(family)
    if family in (:kcl_r, :kcl_i)
        return ac(:A, index[1])
    elseif family == :kcl_dc
        return dc(:A, index[1])
    elseif family in (:ground_voltage_real, :ground_voltage_imag)
        return ac(:V, index[1])
    elseif family in (:source_voltage_real, :source_voltage_imag,
                      :source_neutral_voltage_real, :source_neutral_voltage_imag)
        return ac(:V, _dual_owner_bus(ctx, "voltage_source", index[1]))
    elseif family in (:line_voltage_drop_real, :line_voltage_drop_imag)
        return ac(:V, _dual_owner_bus(ctx, "line", index[1], "bus_from"))
    elseif family in (:switch_voltage_coupling_real, :switch_voltage_coupling_imag)
        return ac(:V, _dual_owner_bus(ctx, "switch", index[1], "bus_from"))
    elseif family == :load_power_real
        return ac(:W, _dual_owner_bus(ctx, "load", index[1]))
    elseif family == :load_power_imag
        return ac(:var, _dual_owner_bus(ctx, "load", index[1]))
    elseif family in (:source_p_lower, :source_p_upper)
        return ac(:W, _dual_owner_bus(ctx, "voltage_source", index[1]))
    elseif family in (:source_q_lower, :source_q_upper)
        return ac(:var, _dual_owner_bus(ctx, "voltage_source", index[1]))
    elseif occursin(r"^generator_p_(lower|upper|equality)$", name)
        return ac(:W, _dual_owner_bus(ctx, "generator", index[1]))
    elseif occursin(r"^generator_q_(lower|upper|equality)$", name)
        return ac(:var, _dual_owner_bus(ctx, "generator", index[1]))
    elseif family == :dc_load_power
        return dc(:W, _dual_owner_bus(ctx, "dc_load", index, "dc_bus"))
    elseif family in _PHYSICAL_DUAL_V2_BOUNDS || family in _PHYSICAL_DUAL_V2_ROWS
        return ac(:V2, index isa Tuple ? index[1] : index)
    elseif family in _PHYSICAL_DUAL_NORMALIZED
        return (unit=:dimensionless, domain=:none, bus=nothing)
    elseif occursin(r"^v[ri]_(lower_bound|upper_bound|fixed)$", name)
        return ac(:V, index[1])
    elseif occursin(r"^c[ri]_fr_(lower_bound|upper_bound|fixed)$", name)
        return ac(:A, _dual_owner_bus(ctx, "line", index[1], "bus_from"))
    end
    return nothing
end

# Families listed in the unsupported-family error message.
const _PHYSICAL_DUAL_DOCUMENTED_FAMILIES = (
    "kcl_r/kcl_i (A)", "kcl_dc (A, DC)", "ground_voltage_* (V)",
    "source_voltage_*, source_neutral_voltage_* (V)",
    "line_voltage_drop_* (V)", "switch_voltage_coupling_* (V)",
    "load_power_real (W)", "load_power_imag (var)",
    "source_p_*/generator_p_* (W)", "source_q_*/generator_q_* (var)",
    "dc_load_power (W, DC)", "bus voltage-magnitude bounds (V²)",
    "bus_voltage_unbalance_factor (V²)",
    "normalized magnitude cones (dimensionless)",
    "vr/vi bounds (V)", "line cr_fr/ci_fr bounds (A)",
)

function _physical_row_scale(ctx::OpfContext, decl)
    decl.unit === :dimensionless && return 1.0
    ctx.bases === nothing && return 1.0
    if decl.domain === :dc
        bases = BMOPFTools.opf_dc_coordinate_bases(ctx, decl.bus)
        decl.unit === :A && return bases.current
        decl.unit === :V && return bases.voltage
        decl.unit === :W && return bases.power
    else
        # `opf_physical_scale` falls back to 1.0 for an unknown bus, which
        # would silently mix units; require the bus to carry a base.
        haskey(ctx.bases.v_base, decl.bus) || throw(ArgumentError(
            "no per-unit base is recorded for bus $(repr(decl.bus))"))
        return BMOPFTools.opf_physical_scale(ctx, decl.unit; bus=decl.bus)
    end
    throw(ArgumentError("unsupported DC row unit $(decl.unit)"))
end

const _PHYSICAL_DUAL_UNIT_LABEL = Dict(
    :A => "objective_per_A", :V => "objective_per_V",
    :V2 => "objective_per_V2", :W => "objective_per_W",
    :var => "objective_per_var",
    :dimensionless => "objective_per_unit_normalized_row",
)

function BMOPFTools.opf_physical_dual(ctx::OpfContext,
                                      key::BMOPFTools.OpfModelKey; result=1)
    cref = _semantic_constraint(ctx, key)
    decl = _physical_dual_declaration(ctx, key.family, key.index)
    decl === nothing && throw(ArgumentError(
        "no physical-unit dual conversion is declared for constraint family " *
        ":$(key.family); use `opf_dual(ctx, key; units=:model)` for the raw model dual. Supported: " *
        join(_PHYSICAL_DUAL_DOCUMENTED_FAMILIES, "; ")))
    set = JuMP.constraint_object(cref).set
    set isa Union{MOI.EqualTo,MOI.LessThan,MOI.GreaterThan} || throw(ArgumentError(
        "constraint $key has set $(typeof(set)); only scalar equality and " *
        "inequality rows have a physical-unit dual"))
    if decl.unit === :dimensionless
        # A zero-radius cap is stamped as component equalities in physical
        # coordinates instead of the normalized cone; it is not this row form.
        (set isa MOI.LessThan && MOI.constant(set) == 1.0) || throw(ArgumentError(
            "constraint $key is not in the normalized form `(a/lim)² + (b/lim)² ≤ 1`; " *
            "zero-radius caps are not supported yet"))
    end
    model = ctx.model
    sense = JuMP.objective_sense(model)
    sense == MOI.FEASIBILITY_SENSE && throw(ArgumentError(
        "the model has no objective, so a dual is not an objective sensitivity"))
    index = _solution_result_index(result)
    JuMP.has_duals(model; result=index) || throw(ArgumentError(
        "the solver returned no duals for result $index"))
    raw = JuMP.dual(cref; result=index)
    scale = _physical_row_scale(ctx, decl)
    sense_sign = sense == MOI.MIN_SENSE ? 1.0 : -1.0
    value = sense_sign * Float64(raw) / scale

    limit_sensitivity = nothing
    if key.family in _PHYSICAL_DUAL_V2_BOUNDS
        # Row |ΔV|² ≷ v_lim² with v_lim in model volts: by the chain rule
        # ∂f*/∂v_lim,SI = ∂f*/∂(v_lim,SI²) · 2 v_lim,SI.
        rhs = MOI.constant(set)
        rhs >= 0 || throw(ArgumentError(
            "constraint $key has a negative squared-magnitude bound $rhs"))
        limit_sensitivity = 2.0 * value * sqrt(rhs * scale)
    end
    return (
        value = value,
        unit = _PHYSICAL_DUAL_UNIT_LABEL[decl.unit],
        row_unit = decl.unit,
        family = key.family,
        domain = decl.domain,
        bus = decl.bus,
        limit_sensitivity = limit_sensitivity,
        limit_unit = limit_sensitivity === nothing ? nothing : "objective_per_V",
    )
end

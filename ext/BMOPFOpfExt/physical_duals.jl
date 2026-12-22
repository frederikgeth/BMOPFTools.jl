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

# DC voltage rows and bounds in DC volts of the bus named first in the index.
const _PHYSICAL_DUAL_DC_VOLTAGE_ROWS = (
    :dc_bus_voltage_ln_equality, :dc_bus_voltage_ln_lower, :dc_bus_voltage_ln_upper,
    :dc_bus_voltage_ll_equality, :dc_bus_voltage_ll_lower, :dc_bus_voltage_ll_upper,
    :v_dc_lower_bound, :v_dc_upper_bound, :v_dc_fixed,
)

# Rows in V² that are not a bound on one magnitude (`|V2|² ≤ u²|V1|²`, stamped
# divided by u²; at u = 0 it is `V2 = 0`, two component rows in V).
const _PHYSICAL_DUAL_V2_ROWS = (:bus_voltage_unbalance_factor,)

# Normalized magnitude cones `(a/lim)² + (b/lim)² ≤ 1`: dimensionless rows.
# `_cone_limit_owner` says in which unit and bus base each one's `lim` is.
const _PHYSICAL_DUAL_NORMALIZED = (
    :line_current_thermal, :switch_current_thermal,
    :transformer_current_thermal, :nwind_current_thermal,
    :ibr_current_thermal, :ibr_neutral_current_thermal,
    :generator_current_thermal, :generator_neutral_current_thermal,
    :generator_power_circle,
    :transformer_apparent_power_circle, :nwind_apparent_power_circle,
    :line_apparent_power_circle, :switch_apparent_power_circle,
    :ibr_power_circle, :bus_neutral_voltage_upper,
    :bus_negative_sequence_upper, :bus_zero_sequence_upper,
    :dc_branch_current_thermal, :dc_branch_power_thermal,
)

function _dual_owner_bus(ctx, component, id, field="bus")
    record = get(get(ctx.net, component, Dict()), string(id), nothing)
    record isa AbstractDict && haskey(record, field) || throw(ArgumentError(
        "no $component $(repr(string(id))) with a $(repr(field)) in the working network"))
    return String(record[field])
end

# The transformer record and its subtype; the index of a transformer row does
# not name the subtype, and the rows of different subtypes share families.
function _dual_transformer(ctx::OpfContext, tid)
    id = string(tid)
    for (subtype, devices) in get(ctx.net, "transformer", Dict())
        devices isa AbstractDict && haskey(devices, id) &&
            return String(subtype), devices[id]
    end
    throw(ArgumentError("no transformer $(repr(id)) in the working network"))
end

function _dual_side_bus(xfmr, side)
    label = String(side)
    label in ("fr", "from") && return String(xfmr["bus_from"])
    label == "to" && return String(xfmr["bus_to"])
    throw(ArgumentError("unknown transformer side label $(repr(side))"))
end

_dual_winding_bus(xfmr, k) = String(BMOPFTools._nw_windings(xfmr)[Int(k)].bus)

# Yd/Dy: the wye and delta buses (`wye_delta` has its wye winding on the
# from side).
function _dual_wye_delta_buses(subtype, xfmr)
    wye_from = subtype == "wye_delta"
    return (wye = String(wye_from ? xfmr["bus_from"] : xfmr["bus_to"]),
            delta = String(wye_from ? xfmr["bus_to"] : xfmr["bus_from"]))
end

# The transformer and n-winding families with a declared conversion. Dispatch
# is on exact membership, so a hook's own family that merely starts with
# `transformer_` is reported as unsupported instead of decoded.
const _PHYSICAL_DUAL_TRANSFORMER_FAMILIES = Set{Symbol}([
    :transformer_voltage_real, :transformer_voltage_imag,
    :transformer_current_coupling_real, :transformer_current_coupling_imag,
    :transformer_neutral_balance_real, :transformer_neutral_balance_imag,
    :transformer_current_return_real, :transformer_current_return_imag,
    :transformer_current_pin_real, :transformer_current_pin_imag,
    :transformer_galvanic_bond_real, :transformer_galvanic_bond_imag,
    :transformer_tap_reciprocal,
    :transformer_power_link_p, :transformer_power_link_q,
    :nwind_ampere_turn_real, :nwind_ampere_turn_imag,
    :nwind_voltage_drop_real, :nwind_voltage_drop_imag,
    :nwind_power_link_p, :nwind_power_link_q,
])

# Transformer and n-winding rows. Each row's residual is one physical quantity
# in the base of one side, but the side is not always the one its index
# label names (centre-tap voltage rows labelled by leg are in primary volts;
# Yd voltage rows labelled by the wye side are in delta-bus volts; Yd current
# coupling rows labelled by the delta side are in wye amperes).
function _transformer_dual_declaration(ctx::OpfContext, family::Symbol, index)
    ac(unit, bus) = (unit=unit, domain=:ac, bus=String(bus))
    name = String(family)
    if startswith(name, "nwind_")
        xfmr = _dual_transformer(ctx, index[1])[2]
        family in (:nwind_ampere_turn_real, :nwind_ampere_turn_imag) &&
            return ac(:A, _dual_winding_bus(xfmr, 1))      # winding-1 amperes
        family in (:nwind_voltage_drop_real, :nwind_voltage_drop_imag) &&
            return ac(:V, _dual_winding_bus(xfmr, 1))      # winding-1 volts
        family == :nwind_power_link_p && return ac(:W, _dual_winding_bus(xfmr, index[2]))
        family == :nwind_power_link_q && return ac(:var, _dual_winding_bus(xfmr, index[2]))
        return nothing
    end
    subtype, xfmr = _dual_transformer(ctx, index[1])
    from, to = String(xfmr["bus_from"]), String(xfmr["bus_to"])
    yd = subtype in ("wye_delta", "delta_wye")
    if family in (:transformer_voltage_real, :transformer_voltage_imag)
        return ac(:V, yd ? _dual_wye_delta_buses(subtype, xfmr).delta : from)
    elseif family in (:transformer_current_coupling_real,
                      :transformer_current_coupling_imag)
        yd && return ac(:A, _dual_wye_delta_buses(subtype, xfmr).wye)
        subtype in ("single_phase", "center_tap") && return ac(:A, to)
        return ac(:A, from)          # regulators: one current base on both sides
    elseif family in (:transformer_neutral_balance_real,
                      :transformer_neutral_balance_imag)
        yd && return ac(:A, _dual_wye_delta_buses(subtype, xfmr).wye)
        subtype == "center_tap" && return ac(:A, to)
    elseif family in (:transformer_current_return_real,
                      :transformer_current_return_imag)
        subtype == "center_tap" && return ac(:A, from)
    elseif family in (:transformer_current_pin_real, :transformer_current_pin_imag)
        subtype == "center_tap" && return ac(:A, _dual_side_bus(xfmr, index[2]))
    elseif family in (:transformer_galvanic_bond_real, :transformer_galvanic_bond_imag)
        return ac(:V, from)
    elseif family == :transformer_tap_reciprocal
        return (unit=:dimensionless, domain=:none, bus=nothing)
    elseif family == :transformer_power_link_p
        return ac(:W, _dual_side_bus(xfmr, index[2]))
    elseif family == :transformer_power_link_q
        return ac(:var, _dual_side_bus(xfmr, index[2]))
    end
    return nothing
end

# Unit, domain and bus of a normalized cone's `lim`, for its rating
# sensitivity and for a zero-radius cap stamped as component equalities.
function _cone_limit_owner(ctx::OpfContext, family::Symbol, index)
    ac(unit, bus) = (unit=unit, domain=:ac, bus=String(bus))
    dc(unit, bus) = (unit=unit, domain=:dc, bus=String(bus))
    if family == :line_current_thermal
        return ac(:A, _dual_owner_bus(ctx, "line", index[1], "bus_from"))
    elseif family == :line_apparent_power_circle
        return ac(:VA, _dual_owner_bus(ctx, "line", index[1], "bus_from"))
    elseif family == :switch_current_thermal
        return ac(:A, _dual_owner_bus(ctx, "switch", index[1], "bus_from"))
    elseif family == :switch_apparent_power_circle
        return ac(:VA, _dual_owner_bus(ctx, "switch", index[1], "bus_from"))
    elseif family in (:ibr_current_thermal, :ibr_neutral_current_thermal)
        return ac(:A, _dual_owner_bus(ctx, "ibr", index[1]))
    elseif family == :ibr_power_circle
        return ac(:VA, _dual_owner_bus(ctx, "ibr", index[1]))
    elseif family in (:generator_current_thermal, :generator_neutral_current_thermal)
        return ac(:A, _dual_owner_bus(ctx, "generator", index[1]))
    elseif family == :generator_power_circle
        return ac(:VA, _dual_owner_bus(ctx, "generator", index[1]))
    elseif family == :transformer_current_thermal
        return ac(:A, _dual_side_bus(_dual_transformer(ctx, index[1])[2], index[2]))
    elseif family == :transformer_apparent_power_circle
        return ac(:VA, _dual_side_bus(_dual_transformer(ctx, index[1])[2], index[2]))
    elseif family == :nwind_current_thermal
        return ac(:A, _dual_winding_bus(_dual_transformer(ctx, index[1])[2], index[2]))
    elseif family == :nwind_apparent_power_circle
        return ac(:VA, _dual_winding_bus(_dual_transformer(ctx, index[1])[2], index[2]))
    elseif family == :bus_neutral_voltage_upper
        return ac(:V, index[1])
    elseif family in (:bus_negative_sequence_upper, :bus_zero_sequence_upper)
        return ac(:V, index)                       # indexed by the bus alone
    elseif family == :dc_branch_current_thermal
        return dc(:A, _dual_owner_bus(ctx, "dc_branch", index[1], "dc_bus_from"))
    elseif family == :dc_branch_power_thermal
        return dc(:W, _dual_owner_bus(ctx, "dc_branch", index[1], "dc_bus_from"))
    end
    return nothing
end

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
    elseif family in (:line_power_link_p, :line_power_link_q)
        return ac(family == :line_power_link_p ? :W : :var,
                  _dual_owner_bus(ctx, "line", index[1], "bus_from"))
    elseif family in (:switch_power_link_p, :switch_power_link_q)
        return ac(family == :switch_power_link_p ? :W : :var,
                  _dual_owner_bus(ctx, "switch", index[1], "bus_from"))
    elseif family in (:ibr_power_link_p, :ibr_power_link_q)
        return ac(family == :ibr_power_link_p ? :W : :var,
                  _dual_owner_bus(ctx, "ibr", index[1]))
    elseif family == :dc_load_power
        return dc(:W, _dual_owner_bus(ctx, "dc_load", index, "dc_bus"))
    elseif family in (:load_impedance_current_real, :load_impedance_current_imag)
        return ac(:A, _dual_owner_bus(ctx, "load", index[1]))      # I == Y·ΔV
    elseif family in (:load_voltage_squared_definition,           # W == |ΔV|²
                      :load_voltage_squared_lower_bound,          # W ≥ floor²
                      :load_voltage_magnitude_definition)         # s² == W
        return ac(:V2, _dual_owner_bus(ctx, "load", index[1]))
    elseif family == :load_voltage_magnitude_lower_bound          # s ≥ floor
        return ac(:V, _dual_owner_bus(ctx, "load", index[1]))
    elseif family == :load_log_voltage_definition
        # (ΔVr/ref)² + (ΔVi/ref)² == exp(2(ℓ − ℓ0)): dimensionless.
        return (unit=:dimensionless, domain=:none, bus=nothing)
    elseif family in _PHYSICAL_DUAL_V2_BOUNDS || family in _PHYSICAL_DUAL_V2_ROWS
        return ac(:V2, index isa Tuple ? index[1] : index)
    elseif family in _PHYSICAL_DUAL_NORMALIZED
        return (unit=:dimensionless, domain=:none, bus=nothing)
    elseif family in _PHYSICAL_DUAL_TRANSFORMER_FAMILIES
        index isa Tuple && length(index) >= 2 || return nothing
        return _transformer_dual_declaration(ctx, family, index)
    elseif family in _PHYSICAL_DUAL_DC_VOLTAGE_ROWS
        return dc(:V, index isa Tuple ? index[1] : index)
    elseif family == :dc_branch_voltage_drop
        # `i == (v_from - v_to)/r` (amperes) for a resistive conductor,
        # `v_from == v_to` (volts) for an ideal one.
        branch = ctx.net["dc_branch"][string(index[1])]
        r = get(branch, "r", Float64[])
        resistive = index[2] <= length(r) && !iszero(r[index[2]])
        return dc(resistive ? :A : :V, String(branch["dc_bus_from"]))
    elseif family == :dc_source_power
        return dc(:W, _dual_owner_bus(ctx, "dc_source", index, "dc_bus"))
    elseif family == :dc_converter_power_balance
        # `U·I == (S_ac/S_dc)·P_ac`: in the DC network's power coordinate.
        return dc(:W, _dual_owner_bus(ctx, "ibr", index, "dc_bus"))
    elseif family == :dc_converter_voltage_control
        return dc(:V, _dual_owner_bus(ctx, "ibr", index, "dc_bus"))
    elseif family == :dc_converter_droop
        # `P_ac == curve(U)`: in the converter's AC power coordinate.
        return ac(:W, _dual_owner_bus(ctx, "ibr", index))
    elseif family == :bus_voltage_magnitude_definition
        return ac(:V2, index[1])                                     # u² == |ΔV|²
    elseif family == :bus_voltage_magnitude_lower_bound
        return ac(:V, index[1])                                      # u ≥ 0
    elseif family in (:bus_line_voltage_unbalance_upper,             # m_k ⋚ (1 ± u)·m̄
                      :bus_line_voltage_unbalance_lower,
                      :bus_phase_voltage_unbalance_upper,
                      :bus_phase_voltage_unbalance_lower)
        return ac(:V, index[1])
    elseif occursin(r"^v[ri]_(lower_bound|upper_bound|fixed)$", name)
        return ac(:V, index[1])
    elseif (m = match(_CURRENT_BOUND_PATTERN, name)) !== nothing
        return _current_bound_declaration(ctx, m[1], index)
    elseif (m = match(_DC_BOUND_PATTERN, name)) !== nothing
        kind = m[1]
        bus = kind == "idc_br" ? _dual_owner_bus(ctx, "dc_branch", index[1], "dc_bus_from") :
              kind == "idc_load" ? _dual_owner_bus(ctx, "dc_load", index, "dc_bus") :
              kind in ("idc_src", "pdc_src") ? _dual_owner_bus(ctx, "dc_source", index, "dc_bus") :
              kind == "idc_conv" ? _dual_owner_bus(ctx, "ibr", index, "dc_bus") :
              (index isa Tuple ? index[1] : index)
        return dc(kind == "pdc_src" ? :W : :A, bus)
    end
    return nothing
end

# Bounds and fixings on current variables (the box bounds ±i_max that ratings
# set, and zero fixings), in amperes of the bus that owns the variable.
const _DC_BOUND_PATTERN =
    r"^(idc_br|idc_load|idc_src|idc_conv|idc_gnd|pdc_src)_(?:lower_bound|upper_bound|fixed)$"

const _CURRENT_BOUND_PATTERN =
    r"^c[ri](_fr|_sw|_xf|_nw|_src|_gnd|d|g|i)_(?:lower_bound|upper_bound|fixed)$"

function _current_bound_declaration(ctx::OpfContext, kind, index)
    ac(bus) = (unit=:A, domain=:ac, bus=String(bus))
    kind == "_fr" && return ac(_dual_owner_bus(ctx, "line", index[1], "bus_from"))
    kind == "_sw" && return ac(_dual_owner_bus(ctx, "switch", index[1], "bus_from"))
    kind == "_src" && return ac(_dual_owner_bus(ctx, "voltage_source", index[1]))
    kind == "_gnd" && return ac(index[1])
    kind == "d" && return ac(_dual_owner_bus(ctx, "load", index[1]))
    kind == "g" && return ac(_dual_owner_bus(ctx, "generator", index[1]))
    kind == "i" && return ac(_dual_owner_bus(ctx, "ibr", index[1]))
    kind == "_xf" &&
        return ac(_dual_side_bus(_dual_transformer(ctx, index[1])[2], index[2]))
    kind == "_nw" &&
        return ac(_dual_winding_bus(_dual_transformer(ctx, index[1])[2], index[2]))
    return nothing
end

# Families listed in the unsupported-family error message.
const _PHYSICAL_DUAL_DOCUMENTED_FAMILIES = (
    "kcl_r/kcl_i (A)", "kcl_dc (A, DC)", "ground_voltage_* (V)",
    "source_voltage_*, source_neutral_voltage_* (V)",
    "line_voltage_drop_* (V)", "switch_voltage_coupling_* (V)",
    "load_power_real (W)", "load_power_imag (var)",
    "source_p_*/generator_p_* (W)", "source_q_*/generator_q_* (var)",
    "line/switch/ibr/transformer/nwind power links (W, var)",
    "transformer and n-winding voltage (V) and current (A) rows",
    "dc_load_power (W, DC)", "bus voltage-magnitude bounds (V²)",
    "bus_voltage_unbalance_factor (V²; V for a zero vuf_max)",
    "normalized magnitude cones (dimensionless) and their zero-radius caps",
    "voltage-dependent load rows (A, V, V², dimensionless)",
    "DC rows and DC current/power bounds", "shared voltage-magnitude rows (V², V)",
    "bus line/phase voltage-unbalance-rate rows (V)",
    "vr/vi bounds (V)",
    "bounds on line, switch, transformer, n-winding, source, ground, load, generator and IBR currents (A)",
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

# A context whose terms enter a shared objective with a weight reports its
# duals per unit of its own terms: the sensitivity of the shared objective
# divided by the weight. `solve_multiperiod_opf` weights each period's cost
# rate by the period's duration, so a period's duals and prices come out per
# hour, as for a single snapshot. A context without a recorded weight has 1.
const _OBJECTIVE_WEIGHT_KEY = :BMOPFToolsObjectiveWeight
_objective_weight(ctx::OpfContext) =
    Float64(get(ctx.extension_state, _OBJECTIVE_WEIGHT_KEY, 1.0))

# The factor that turns the raw dual of `key` into ∂f*/∂b_SI, or `nothing`
# when the family has no declared conversion. Shared with the marginal prices,
# so both read every dual through one conversion. The caller has checked that
# the model has an objective.
function _physical_dual_factor(ctx::OpfContext, key::BMOPFTools.OpfModelKey)
    decl = _physical_dual_declaration(ctx, key.family, key.index)
    decl === nothing && return nothing
    sense_sign = JuMP.objective_sense(ctx.model) == MOI.MAX_SENSE ? -1.0 : 1.0
    return sense_sign / (_row_scale(ctx.model, _semantic_constraint(ctx, key)) *
                         _physical_row_scale(ctx, decl) * _objective_weight(ctx))
end

const _PHYSICAL_DUAL_UNIT_LABEL = Dict(
    :A => "objective_per_A", :V => "objective_per_V",
    :V2 => "objective_per_V2", :W => "objective_per_W",
    :var => "objective_per_var", :VA => "objective_per_VA",
    :dimensionless => "objective_per_unit_normalized_row",
)

# The `lim` a normalized cone was built with, in model units (recorded by
# `_soc_norm!`), or `nothing` for a row it did not build.
function _recorded_cone_limit(model, cref)
    limits = get(model.ext, _CONE_LIMITS_KEY, nothing)
    limits === nothing && return nothing
    return get(limits, JuMP.index(cref), nothing)
end

function BMOPFTools.opf_physical_dual(ctx::OpfContext,
                                      key::BMOPFTools.OpfModelKey; result=1)
    cref = _semantic_constraint(ctx, key)
    decl = _physical_dual_declaration(ctx, key.family, key.index)
    decl === nothing && throw(ArgumentError(
        "no physical-unit dual conversion is declared for constraint family " *
        ":$(key.family) at index $(repr(key.index)); use " *
        "`opf_dual(ctx, key; units=:model)` for the raw model dual. Supported: " *
        join(_PHYSICAL_DUAL_DOCUMENTED_FAMILIES, "; ")))
    model = ctx.model
    # The set alone; building the constraint's function object is costly.
    set = MOI.get(model, MOI.ConstraintSet(), cref)
    cone = key.family in _PHYSICAL_DUAL_NORMALIZED
    owner = cone ? _cone_limit_owner(ctx, key.family, key.index) : nothing
    if cone && !(set isa MOI.LessThan && MOI.constant(set) == 1.0)
        # A zero-radius cap is stamped as component equalities on the cone's
        # own quantity (amperes, volt-amperes or volts of the owning bus).
        (set isa Union{MOI.EqualTo,MOI.Zeros} && owner !== nothing) ||
            throw(ArgumentError("constraint $key is neither the normalized form " *
                "`(a/lim)² + (b/lim)² ≤ 1` nor a zero-radius equality"))
        decl = owner
    elseif key.family in _PHYSICAL_DUAL_V2_ROWS && set isa Union{MOI.EqualTo,MOI.Zeros}
        decl = (unit=:V, domain=decl.domain, bus=decl.bus)
    elseif !(set isa Union{MOI.EqualTo,MOI.LessThan,MOI.GreaterThan})
        throw(ArgumentError("constraint $key has set $(typeof(set)); only " *
            "scalar rows and zero-radius caps have a physical-unit dual"))
    end
    sense = JuMP.objective_sense(model)
    sense == MOI.FEASIBILITY_SENSE && throw(ArgumentError(
        "the model has no objective, so a dual is not an objective sensitivity"))
    index = _solution_result_index(result)
    JuMP.has_duals(model; result=index) || throw(ArgumentError(
        "the solver returned no duals for result $index"))
    nonunique = _nonunique_multiplier_reason(model)
    nonunique === nothing || throw(ArgumentError(
        "no physical dual for $key: $nonunique"))
    raw = JuMP.dual(cref; result=index)
    # A row stamped divided by σ (`_box_constraints!`, `vuf_max`) is reported
    # unscaled: its dual is the stamped dual divided by σ. Other rows carry no
    # recorded scale (σ = 1).
    raw = raw isa AbstractVector ? raw : raw / _row_scale(model, cref)
    unit_scale = _physical_row_scale(ctx, decl)
    scale = unit_scale * _objective_weight(ctx)
    sense_sign = sense == MOI.MIN_SENSE ? 1.0 : -1.0
    value = raw isa AbstractVector ? sense_sign .* Float64.(raw) ./ scale :
            sense_sign * Float64(raw) / scale

    row_limit_sensitivity = nothing
    row_limit_unit = nothing
    if key.family in _PHYSICAL_DUAL_V2_BOUNDS
        # Row |ΔV|² ≷ v_lim² with v_lim in model volts: by the chain rule
        # ∂f*/∂v_lim,SI = ∂f*/∂(v_lim,SI²) · 2 v_lim,SI. The objective weight is
        # already in `value`; v_lim,SI takes the row's unit conversion alone.
        rhs = MOI.constant(set)
        rhs >= 0 || throw(ArgumentError(
            "constraint $key has a negative squared-magnitude bound $rhs"))
        row_limit_sensitivity = 2.0 * value * sqrt(rhs * unit_scale)
        row_limit_unit = "objective_per_V"
    elseif cone && decl.unit === :dimensionless && owner !== nothing
        # (a/lim)² + (b/lim)² ≤ 1 is a² + b² ≤ lim²·r with r = 1, so moving
        # lim moves r by 2/lim: ∂f*/∂lim = 2·(∂f*/∂r)/lim, in model units,
        # then divided by the base of lim.
        lim = _recorded_cone_limit(model, cref)
        if lim !== nothing && lim > 0
            row_limit_sensitivity = 2.0 * value / lim / _physical_row_scale(ctx, owner)
            row_limit_unit = _PHYSICAL_DUAL_UNIT_LABEL[owner.unit]
        end
    end
    return (
        value = value,
        unit = _PHYSICAL_DUAL_UNIT_LABEL[decl.unit],
        row_unit = decl.unit,
        family = key.family,
        # A normalized cone is dimensionless; report the bus that owns its limit.
        domain = owner !== nothing ? owner.domain : decl.domain,
        bus = owner !== nothing ? owner.bus : decl.bus,
        row_limit_sensitivity = row_limit_sensitivity,
        row_limit_unit = row_limit_unit,
    )
end

# ── Table of every supported dual, for result export ────────────────────────

const _PHYSICAL_DUALS_SCHEMA = "bmopftools.physical_duals/v1"
const _PHYSICAL_DUALS_CONVENTION =
    "derivative of the optimal objective with respect to the row's " *
    "right-hand side in SI units; positive when raising the right-hand side " *
    "raises the objective"

# A row's index as a JSON array, whatever its shape: a tuple's elements in
# order, a scalar key as a one-element array, no index as an empty array.
_dual_index_json(index::Tuple) = Any[_dual_index_element(x) for x in index]
_dual_index_json(::Nothing) = Any[]
_dual_index_json(index) = Any[_dual_index_element(index)]
_dual_index_element(x::Symbol) = String(x)
_dual_index_element(x::AbstractString) = String(x)
_dual_index_element(x::Integer) = Int(x)
_dual_index_element(x) = string(x)

function _inapplicable_physical_duals(reason::AbstractString)
    return Dict{String,Any}(
        "schema" => _PHYSICAL_DUALS_SCHEMA,
        "status" => "inapplicable",
        "reason" => String(reason),
        "convention" => _PHYSICAL_DUALS_CONVENTION,
        "families" => Dict{String,Any}(),
        "unsupported_families" => Dict{String,Any}(),
    )
end

function BMOPFTools.opf_physical_duals(ctx::OpfContext; result=1)
    model = ctx.model
    index = _solution_result_index(result)
    status = JuMP.termination_status(model)
    status in (MOI.OPTIMAL, MOI.LOCALLY_SOLVED, MOI.ALMOST_OPTIMAL,
               MOI.ALMOST_LOCALLY_SOLVED) ||
        return _inapplicable_physical_duals(
            "the model is not solved to a locally optimal point ($(status))")
    JuMP.objective_sense(model) == MOI.FEASIBILITY_SENSE &&
        return _inapplicable_physical_duals(
            "the model has no objective, so a dual is not an objective sensitivity")
    has_duals = try
        JuMP.has_duals(model; result=index)
    catch err
        _rethrow_fatal(err)
        false
    end
    has_duals || return _inapplicable_physical_duals(
        "the solver returned no duals")
    nonunique = _nonunique_multiplier_reason(model)
    nonunique === nothing || return _inapplicable_physical_duals(nonunique)

    families = Dict{String,Any}()
    unsupported = Dict{String,Any}()
    keys_sorted = _sort_by_key(BMOPFTools.opf_object_keys(ctx; kind=:constraint),
                               k -> (String(k.family), repr(k.index)))
    for key in keys_sorted
        ctx.objects[key] isa JuMP.ConstraintRef || continue
        dual = try
            BMOPFTools.opf_physical_dual(ctx, key; result=index)
        catch err
            err isa ArgumentError || rethrow()
            name = String(key.family)
            unsupported[name] = get(unsupported, name, 0) + 1
            continue
        end
        # Units are per row: one family can hold rows of different forms
        # (a zero-radius cap among normalized cones is a vector in amperes).
        entry = get!(() -> Dict{String,Any}("rows" => Any[]),
                     families, String(key.family))
        row = Dict{String,Any}(
            "index" => _dual_index_json(key.index),
            "unit" => dual.unit,
            "row_unit" => String(dual.row_unit),
            "domain" => String(dual.domain),
            "bus" => dual.bus,
            "value" => dual.value,
        )
        if dual.row_limit_sensitivity !== nothing
            row["row_limit_sensitivity"] = dual.row_limit_sensitivity
            row["row_limit_unit"] = dual.row_limit_unit
        end
        push!(entry["rows"], row)
    end
    return Dict{String,Any}(
        "schema" => _PHYSICAL_DUALS_SCHEMA,
        "status" => "assessed",
        "reason" => "",
        "convention" => _PHYSICAL_DUALS_CONVENTION,
        "termination_status" => string(status),
        "families" => families,
        "unsupported_families" => unsupported,
    )
end

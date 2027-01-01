# Generic build/solve engine shared by every problem formulation.
#
# Each problem (OPF, feasibility OPF, and future power-flow / state-estimation
# variants) is expressed as a small *build recipe* — a function that declares
# which start values, bounds, device constraints, slacks, and objective to add.
# `_build_and_solve` owns the invariant pipeline around those recipes:
#
#   1. snapshot / per-unit the network
#   2. build the JuMP model + index structures + variables
#   3. initialize the KCL accumulators
#   4. run the problem's `build!(ctx)` recipe        ← the only part that varies
#   5. enforce KCL and optimize
#   6. extract the standard result dict
#   7. run the problem's optional `extract!(ctx, result)` hook for extra keys
#   8. unwrap per-unit
#
# This mirrors the PowerModels/InfrastructureModels pattern where a generic
# `solve_model(data, type, optimizer, build_method)` core is parameterized by a
# per-problem `build_*` function.

"""
    OpfContext

Bundle of everything a build recipe needs, threaded through the device-constraint
helpers in place of the previous 7 positional arguments. Field names match the
local variables the helpers already expect.

- `model`         — the JuMP model
- `net`           — the working network dict (snapshot + per-unit applied)
- `bus_terminals` — `Dict{String,Vector{String}}` bus → ordered terminals
- `grounded`      — `Set{Tuple{String,String}}` perfectly-grounded (bus, terminal)
- `vars`          — variable dict returned by `_build_vars`
- `kcl_r`/`kcl_i` — per-terminal KCL accumulator expressions
- `branch_inj`    — per two-port-device injection ledger (see `_new_branch_ledger`),
  populated as side effect of `_kcl_add!` so element complex losses can be
  computed exactly from terminal powers: `branch_inj[block][id]` is a vector of
  `(bus, terminal, cr_expr, ci_expr)`, each the current the element injects INTO
  that bus terminal (KCL "into bus" sign). The element's complex loss is then
  `S_loss = Σ V·conj(I_into_element) = −Σ V·conj(I_into_bus)`.
"""
struct OpfContext
    model
    net::Dict{String,Any}
    bus_terminals::Dict{String,Vector{String}}
    grounded::Set{Tuple{String,String}}
    vars::Dict
    kcl_r::Dict
    kcl_i::Dict
    branch_inj::Dict{String,Any}
    # Per-unit bases (`nothing` when the model is built in SI units), used by the
    # IBR Volt-var/Volt-watt droop to scale SI breakpoint voltages into model
    # units. `relu_eps` is the relative smoothing for the smooth-ReLU droop and
    # `relu_ops` caches the selected smooth-ReLU operators by (model-unit) ε.
    #
    # `bases` also lets a `model_hook!` author express physical-unit constraints:
    # by default `per_unit=true`, so `ctx.model`'s variables (voltages, currents,
    # powers) are per-unit and any watt/volt/amp literal in a hook must be divided
    # by the matching base. When present, `bases` is a NamedTuple carrying
    # `s_base` (VA), per-bus `v_base`/`i_base`/`z_base`/`y_base` Dicts, and the DC
    # `v_dc_base`/`i_dc_base`/`z_dc_base`; e.g. a watt cap becomes
    # `expr <= P_watts / ctx.bases.s_base`. In SI mode `bases === nothing` and the
    # literal is used as-is (divide by 1.0).
    bases
    relu_eps::Float64
    # Internal hinge mode resolved from the public (droop_encoding, softplus)
    # pair: :user_defined, :builtin, :swish, :spline, :spline_builtin, :cubic,
    # :cubic_builtin or :hull.
    softplus::Symbol
    # Public droop encoding: :softplus, :swish, :quadratic_spline,
    # :cubic_spline or :convex_hull.
    droop_encoding::Symbol
    # Restrict IBR droop curves to the voltage window of their monitored
    # quantity (`droop_pruning=true`); never active in a power flow.
    droop_pruning::Bool
    relu_ops::Dict{Float64,Any}
    # Stable downstream-extension substrate. `objects` maps public
    # `BMOPFTools.OpfModelKey`s to live JuMP objects; `extension_state` is
    # namespaced by an extension-owned key; `lifecycle` guards one-shot model
    # finalization and post-KCL mutation.
    objects::Dict{BMOPFTools.OpfModelKey,Any}
    extension_state::Dict{Any,Any}
    parameter_bindings::Dict{BMOPFTools.OpfModelKey,BMOPFTools.OpfParameterBinding}
    parameter_aliases::Dict{Symbol,BMOPFTools.OpfModelKey}
    coefficient_usage::Dict{BMOPFTools.OpfCoefficientKey,Int}
    regularizations::Dict{Symbol,BMOPFTools.OpfRegularization}
    differentiability_annotations::Dict{
        Symbol,BMOPFTools.OpfDifferentiabilityAnnotation}
    manifest::BMOPFTools.OpfBuildManifest
    build_spec::BMOPFTools.OpfBuildSpec
    result_extractors::Dict{Symbol,Function}
    lifecycle::Base.RefValue{Symbol}
end

function BMOPFTools.opf_piecewise_linear_expression(
        ctx::OpfContext,
        input,
        breakpoints::AbstractVector{<:Real},
        values::AbstractVector{<:Real};
        epsilon)
    eps = Float64(epsilon)
    isfinite(eps) && eps > 0 || throw(ArgumentError(
        "epsilon must be finite and positive, got $epsilon"))
    curve = BMOPFTools._piecewise_linear_hinges(breakpoints, values)
    isempty(curve.hinges) && return curve.baseline
    _check_hinge_width(ctx.softplus, curve.hinges, eps)
    op = relu_operator_for!(ctx.relu_ops, ctx.model, eps; mode=ctx.softplus)
    return curve_expr(op, input, curve.baseline, curve.hinges)
end

BMOPFTools.opf_model(ctx::OpfContext) = ctx.model
BMOPFTools.opf_network(ctx::OpfContext) = ctx.net
function BMOPFTools.opf_bases(ctx::OpfContext)
    bases = ctx.bases
    if bases !== nothing && hasproperty(bases, :s_base_bus)
        local_bases = collect(values(bases.s_base_bus))
        if !isempty(local_bases) &&
           any(!isapprox(value, first(local_bases); rtol=1.0e-12, atol=0.0)
               for value in local_bases)
            warned = get(ctx.extension_state,
                :BMOPFToolsNonuniformSBaseWarning, false)
            if !warned
                @warn "opf_bases(ctx).s_base is a reference power base under nonuniform scaling; use opf_coordinate_bases(ctx, bus).power for local coordinates"
                ctx.extension_state[:BMOPFToolsNonuniformSBaseWarning] = true
            end
        end
    end
    return bases
end
BMOPFTools.opf_scaling_policy(ctx::OpfContext) = ctx.bases === nothing ?
    BMOPFTools.SIUnitsScaling() : ctx.bases.scaling_policy

function BMOPFTools.opf_ac_coordinate_bases(ctx::OpfContext, bus::AbstractString)
    id = String(bus)
    haskey(get(ctx.net, "bus", Dict()), id) ||
        throw(ArgumentError("unknown AC bus $(repr(id))"))
    ctx.bases === nothing && return (
        voltage=1.0, current=1.0, power=1.0,
        impedance=1.0, admittance=1.0,
    )
    return (
        voltage=Float64(ctx.bases.v_base[id]),
        current=Float64(ctx.bases.i_base[id]),
        power=_ac_power_base(ctx.bases, id),
        impedance=Float64(ctx.bases.z_base[id]),
        admittance=Float64(ctx.bases.y_base[id]),
    )
end

function BMOPFTools.opf_dc_coordinate_bases(ctx::OpfContext, bus::AbstractString)
    id = String(bus)
    haskey(get(ctx.net, "dc_bus", Dict()), id) ||
        throw(ArgumentError("unknown DC bus $(repr(id))"))
    ctx.bases === nothing && return (
        voltage=1.0, current=1.0, power=1.0, impedance=1.0,
    )
    return (
        voltage=Float64(ctx.bases.v_dc_base[id]),
        current=Float64(ctx.bases.i_dc_base[id]),
        power=_dc_power_base(ctx.bases),
        impedance=Float64(ctx.bases.z_dc_base[id]),
    )
end

function BMOPFTools.opf_coordinate_bases(
    ctx::OpfContext,
    location::AbstractString;
    domain::Symbol = :ac,
)
    domain == :ac && return BMOPFTools.opf_ac_coordinate_bases(ctx, location)
    domain == :dc && return BMOPFTools.opf_dc_coordinate_bases(ctx, location)
    throw(ArgumentError("coordinate-base domain must be :ac or :dc, got :$domain"))
end

function BMOPFTools.opf_initialization_data(ctx::OpfContext)
    state = get(ctx.extension_state, :BMOPFToolsInitialization, nothing)
    transport = state isa AbstractDict ?
        get(state, :phasor_transport, nothing) : nothing
    transport === nothing && return Dict{String,Any}(
        "schema_version" => "bmopf-opf-initialization-v1",
        "available" => false,
        "method" => "network_wide_ideal_phasor_transport",
    )
    return Dict{String,Any}(
        "schema_version" => "bmopf-opf-initialization-v1",
        "available" => true,
        "method" => "network_wide_ideal_phasor_transport",
        "coordinate_system" => "per_bus_nominal_voltage_normalized",
        "applied" => transport.applied,
        "coordinate_count" => transport.coordinate_count,
        "physics_equation_count" => transport.equation_count,
        "equation_count_by_kind" => copy(transport.equation_count_by_kind),
        "maximum_normalized_physics_residual" =>
            transport.maximum_normalized_physics_residual,
        "maximum_normalized_residual_by_kind" =>
            copy(transport.maximum_normalized_residual_by_kind),
        "transformer_component_count_by_subtype" =>
            copy(transport.transformer_component_count_by_subtype),
        "unsupported_transformer_subtypes" =>
            copy(transport.unsupported_transformer_subtypes),
        "qualification" => Dict{String,Any}(
            "claim" => "deterministic zero-current phasor transport through represented network connection equations",
            "does_not_establish" => [
                "initial feasibility under load",
                "solver convergence",
                "support for transformer connections absent from the BMOPF schema",
            ],
        ),
    )
end

function BMOPFTools.opf_transformer_scaling_contract_data(
        ctx::OpfContext; voltage_bases=nothing, power_bases=nothing)
    buses = sort!(String.(collect(keys(get(ctx.net, "bus", Dict())))))
    current_voltage_bases = if ctx.bases === nothing
        Dict(bus => 1.0 for bus in buses)
    else
        Dict(bus => Float64(ctx.bases.v_base[bus]) for bus in buses)
    end
    current_power_bases = if ctx.bases === nothing
        Dict(bus => 1.0 for bus in buses)
    else
        Dict(bus => _ac_power_base(ctx.bases, bus) for bus in buses)
    end

    function normalize_map(input, defaults)
        input === nothing && return copy(defaults), String[], String[]
        normalized = Dict{String,Float64}()
        invalid = String[]
        for (raw_bus, raw_value) in input
            bus = String(raw_bus)
            value = try
                Float64(raw_value)
            catch
                push!(invalid, bus)
                continue
            end
            if isfinite(value) && value > 0
                normalized[bus] = value
            else
                push!(invalid, bus)
            end
        end
        missing = sort!(collect(setdiff(Set(buses), Set(keys(normalized)))))
        extra = sort!(collect(setdiff(Set(keys(normalized)), Set(buses))))
        append!(invalid, extra)
        return normalized, missing, sort!(unique!(invalid))
    end

    vbase, missing_voltage, invalid_voltage = normalize_map(
        voltage_bases, current_voltage_bases,
    )
    pbase, missing_power, invalid_power = normalize_map(
        power_bases, current_power_bases,
    )
    complete = isempty(missing_voltage) && isempty(invalid_voltage) &&
        isempty(missing_power) && isempty(invalid_power)

    zones = BMOPFTools._galvanic_zones(ctx.net; include_neutral_only=true)
    sort!(zones; by=zone -> join(sort!(collect(zone)), "\0"))
    zone_records = Dict{String,Any}[]
    bus_zone = Dict{String,String}()
    inconsistent_zones = String[]
    for (position, zone) in enumerate(zones)
        members = sort!(String.(collect(zone)))
        zone_id = "zone-$(position)"
        foreach(bus -> bus_zone[bus] = zone_id, members)
        values = sort!(unique!(Float64[pbase[bus] for bus in members
            if haskey(pbase, bus)]))
        zone_complete = all(bus -> haskey(pbase, bus), members)
        consistent = zone_complete && length(values) == 1
        consistent || push!(inconsistent_zones, zone_id)
        push!(zone_records, Dict{String,Any}(
            "zone" => zone_id,
            "buses" => members,
            "power_base_complete" => zone_complete,
            "power_base_constant" => consistent,
            "power_bases" => values,
        ))
    end

    interfaces = Dict{String,Any}[]
    winding_context = BMOPFTools._WindingContext(ctx.net)
    function add_interface!(id, subtype, from_bus, to_bus,
                            nominal_from, nominal_to, factor_from, factor_to; winding_to=nothing)
        from_bus = String(from_bus); to_bus = String(to_bus)
        haskey(vbase, from_bus) && haskey(vbase, to_bus) &&
            haskey(pbase, from_bus) && haskey(pbase, to_bus) || return
        vf = vbase[from_bus]; vt = vbase[to_bus]
        sf = pbase[from_bus]; st = pbase[to_bus]
        ifrom = sf / vf; ito = st / vt
        voltage_ratio = vt / vf
        power_ratio = st / sf
        current_ratio = ito / ifrom
        same_galvanic_zone =
            get(bus_zone, from_bus, nothing) == get(bus_zone, to_bus, nothing)
        galvanically_continuous =
            String(subtype) in BMOPFTools.GALVANIC_CONTINUOUS_SUBTYPES
        galvanic_voltage_compatible = !galvanically_continuous ||
            isapprox(vf, vt; rtol=1.0e-10, atol=0.0)   # as the build check
        identity_error = abs(voltage_ratio * current_ratio - power_ratio) /
            max(abs(power_ratio), eps(Float64))
        # `ctx.net` states each winding's `v_nom` per unit of its own bus base.
        volts(v, bus) = ctx.bases === nothing ? Float64(v) :
            Float64(v) * ctx.bases.v_base[bus]
        nominal_ratio = try
            volts(nominal_to, to_bus) / volts(nominal_from, from_bus)
        catch
            nothing
        end
        # The ratio the custom-base check enforces: one voltage coordinate across
        # a galvanically continuous unit, else that of the per-conductor nominals.
        required_ratio = galvanically_continuous ? 1.0 :
            nominal_ratio === nothing ? nothing :
            BMOPFTools._per_conductor_ratio(
                volts(nominal_from, from_bus), factor_from, volts(nominal_to, to_bus), factor_to)
        record = Dict{String,Any}(
            "transformer" => String(id),
            "subtype" => String(subtype),
            "bus_from" => from_bus,
            "bus_to" => to_bus,
            "zone_from" => get(bus_zone, from_bus, nothing),
            "zone_to" => get(bus_zone, to_bus, nothing),
            "voltage_base_from" => vf,
            "voltage_base_to" => vt,
            "power_base_from" => sf,
            "power_base_to" => st,
            "current_base_from" => ifrom,
            "current_base_to" => ito,
            "voltage_coordinate_ratio_to_from" => voltage_ratio,
            "current_coordinate_ratio_to_from" => current_ratio,
            "power_coordinate_ratio_to_from" => power_ratio,
            "power_product_identity_relative_error" => identity_error,
            "nameplate_voltage_ratio_to_from" => nominal_ratio,
            "required_voltage_base_ratio_to_from" => required_ratio,
            "voltage_base_ratio_compatible" => required_ratio !== nothing &&
                isapprox(voltage_ratio, required_ratio; rtol=1.0e-10, atol=0.0),
            "requires_explicit_current_conversion" =>
                !isapprox(current_ratio, 1.0; rtol=1.0e-12, atol=0.0),
            "requires_explicit_power_conversion" =>
                !isapprox(power_ratio, 1.0; rtol=1.0e-12, atol=0.0),
            "same_galvanic_zone" => same_galvanic_zone,
            "galvanically_continuous" => galvanically_continuous,
            "galvanic_voltage_base_compatible" =>
                galvanic_voltage_compatible,
            "requires_shared_conductor_voltage_conversion" =>
                galvanically_continuous && !galvanic_voltage_compatible,
        )
        winding_to === nothing || (record["winding_to"] = winding_to)
        push!(interfaces, record)
    end

    transformers = get(ctx.net, "transformer", Dict())
    for subtype in BMOPFTools.TRANSFORMER_SUBTYPES
        subtype == "n_winding" && continue
        for (id, transformer) in get(transformers, subtype, Dict())
            add_interface!(
                id, subtype,
                get(transformer, "bus_from", ""),
                get(transformer, "bus_to", ""),
                get(transformer, "v_nom_from", 1.0),
                get(transformer, "v_nom_to", 1.0),
                BMOPFTools._winding_factors(winding_context, subtype, transformer)...,
            )
        end
    end
    for (id, transformer) in get(transformers, "n_winding", Dict())
        windings = BMOPFTools._nw_windings(transformer)
        isempty(windings) && continue
        factors = BMOPFTools._winding_factors(winding_context, "n_winding", transformer)
        for winding in 2:length(windings)
            add_interface!(
                id, "n_winding", windings[1].bus, windings[winding].bus,
                windings[1].v_nom, windings[winding].v_nom,
                factors[1], factors[winding];
                winding_to=winding,
            )
        end
    end
    sort!(interfaces; by=record -> (
        record["transformer"], record["subtype"],
        get(record, "winding_to", 0),
    ))

    identity_passed = all(record ->
        record["power_product_identity_relative_error"] <= 1.0e-12,
        interfaces,
    )
    inconsistent_galvanic_voltage_interfaces = [
        "$(record["subtype"])/$(record["transformer"]):" *
        "$(record["bus_from"])->$(record["bus_to"])"
        for record in interfaces
        if record["galvanically_continuous"] &&
           !record["galvanic_voltage_base_compatible"]
    ]
    sort!(inconsistent_galvanic_voltage_interfaces)
    galvanic_voltage_compatibility_passed =
        isempty(inconsistent_galvanic_voltage_interfaces)
    # Proposed voltage bases must pass the check that a build with them applies;
    # the bases of the model itself have passed it, or come from classic
    # propagation, which may keep contradictory ratios in a mesh. `ctx.net` is in
    # units of the current bases, so the check takes the proposal in them too.
    voltage_base_check_passed = voltage_bases === nothing || complete && try
        _validate_custom_voltage_bases!(ctx.net, Dict(
            bus => vbase[bus] / current_voltage_bases[bus] for bus in buses))
        true
    catch err
        err isa ArgumentError || rethrow()
        false
    end
    proposal_admissible = complete && isempty(inconsistent_zones) &&
        identity_passed && galvanic_voltage_compatibility_passed &&
        voltage_base_check_passed
    local_power_change = any(record ->
        record["requires_explicit_power_conversion"], interfaces)
    coordinate_change_from_current = complete && any(bus ->
        !isapprox(vbase[bus], current_voltage_bases[bus]; rtol=1.0e-12, atol=0.0) ||
        !isapprox(pbase[bus], current_power_bases[bus]; rtol=1.0e-12, atol=0.0),
        buses,
    )
    applied_to_model = proposal_admissible && !coordinate_change_from_current &&
        ctx.bases !== nothing &&
        ctx.bases.scaling_policy isa BMOPFTools.ZonePerUnitScaling
    return Dict{String,Any}(
        "schema_version" => "bmopf-transformer-scaling-contract-v1",
        "available" => complete,
        "proposal_admissible" => proposal_admissible,
        "applied_to_model" => applied_to_model,
        "coordinate_contract" =>
            "I_base(bus)=S_base(bus)/V_base(bus); transformer coupling must retain explicit side-base coefficients",
        "bus_voltage_bases" => vbase,
        "bus_power_bases" => pbase,
        "zones" => zone_records,
        "interfaces" => interfaces,
        "interface_count" => length(interfaces),
        "local_power_base_change_present" => local_power_change,
        "coordinate_change_from_current_model" => coordinate_change_from_current,
        "requires_new_transformer_stamping" =>
            coordinate_change_from_current && (local_power_change ||
                !galvanic_voltage_compatibility_passed),
        "power_product_identity_passed" => identity_passed,
        "voltage_base_check_passed" => voltage_base_check_passed,
        "galvanic_voltage_compatibility_passed" =>
            galvanic_voltage_compatibility_passed,
        "inconsistent_galvanic_voltage_interfaces" =>
            inconsistent_galvanic_voltage_interfaces,
        "inconsistent_galvanic_zones" => inconsistent_zones,
        "missing_voltage_base_buses" => missing_voltage,
        "invalid_voltage_base_buses" => invalid_voltage,
        "missing_power_base_buses" => missing_power,
        "invalid_power_base_buses" => invalid_power,
        "qualification" => Dict{String,Any}(
            "claim" => "algebraic base-conversion contract for a proposed coordinate system",
            "does_not_establish" => [
                "that the proposed bases improve numerical behavior",
                applied_to_model ?
                    "support for transformer families outside the qualified policy slice" :
                    "that proposed local power bases have been applied to OPF equations",
                "solver convergence or endpoint quality",
            ],
        ),
    )
end
function BMOPFTools.opf_acdc_scaling_contract_data(ctx::OpfContext)
    converters = Dict{String,Any}[]
    supported_modes = Set(("P", "V", "droop"))
    for (id, inverter) in sort!(collect(get(ctx.net, "ibr", Dict())); by=first)
        inverter isa AbstractDict && haskey(inverter, "dc_bus") || continue
        ac_bus = String(get(inverter, "bus", ""))
        dc_bus = String(get(inverter, "dc_bus", ""))
        ac = BMOPFTools.opf_ac_coordinate_bases(ctx, ac_bus)
        dc = BMOPFTools.opf_dc_coordinate_bases(ctx, dc_bus)
        expected = ac.power / dc.power
        stored = Float64(get(inverter, "_ac_to_dc_power_factor", 1.0))
        mode = String(get(inverter, "dc_control", "P"))
        coefficient_passed = isapprox(
            stored, expected; rtol=1.0e-12, atol=0.0,
        )
        push!(converters, Dict{String,Any}(
            "converter" => String(id),
            "ac_bus" => ac_bus,
            "dc_bus" => dc_bus,
            "control_mode" => mode,
            "control_mode_qualified" => mode in supported_modes,
            "ac_voltage_base" => ac.voltage,
            "ac_current_base" => ac.current,
            "ac_power_base" => ac.power,
            "dc_voltage_base" => dc.voltage,
            "dc_current_base" => dc.current,
            "dc_power_base" => dc.power,
            "expected_ac_to_dc_power_factor" => expected,
            "stamped_ac_to_dc_power_factor" => stored,
            "coefficient_contract_passed" => coefficient_passed,
            "distinct_power_coordinates" =>
                !isapprox(ac.power, dc.power; rtol=1.0e-12, atol=0.0),
            "power_balance_coordinate_equation" =>
                "Udc_pu*Idc_pu=(S_ac/S_dc)*Pac_pu",
        ))
    end
    coefficient_contract_passed = all(record ->
        record["coefficient_contract_passed"] === true, converters)
    control_modes_qualified = all(record ->
        record["control_mode_qualified"] === true, converters)
    return Dict{String,Any}(
        "schema_version" => "bmopf-acdc-scaling-contract-v1",
        "available" => !isempty(converters),
        "applied_to_model" => coefficient_contract_passed &&
            control_modes_qualified,
        "converter_count" => length(converters),
        "converters" => converters,
        "distinct_power_coordinates_present" => any(record ->
            record["distinct_power_coordinates"] === true, converters),
        "coefficient_contract_passed" => coefficient_contract_passed,
        "control_modes_qualified" => control_modes_qualified,
        "qualification" => Dict{String,Any}(
            "claim" => "native lossless AC/DC power-balance and controller coordinate conversion",
            "does_not_establish" => [
                "that the chosen bases improve solver behavior",
                "converter-loss model covariance because the native converter is lossless",
                "support for custom converter builders that bypass the native balance",
            ],
        ),
    )
end

function BMOPFTools.opf_diagnostic_schema(
    ctx::OpfContext;
    voltage_bases = nothing,
    power_bases = nothing,
)
    ac = Dict{String,Any}(
        String(bus) => BMOPFTools.opf_coordinate_bases(
            ctx, String(bus); domain=:ac,
        )
        for bus in sort!(collect(keys(get(ctx.net, "bus", Dict()))); by=string)
    )
    dc = Dict{String,Any}(
        String(bus) => BMOPFTools.opf_coordinate_bases(
            ctx, String(bus); domain=:dc,
        )
        for bus in sort!(collect(keys(get(ctx.net, "dc_bus", Dict()))); by=string)
    )
    semantic_blocks = BMOPFTools.opf_semantic_blocks(ctx)
    semantic_blocks_available = ctx.lifecycle[] == :kcl_finalized
    semantic_state = get(ctx.extension_state,
        :BMOPFToolsSemanticBlockSummary, Dict{Symbol,Any}())
    semantic_blocks_registered = semantic_state isa AbstractDict &&
        get(semantic_state, :native_registered, false)
    return BMOPFTools.OpfDiagnosticSchema(
        v"1.0.0",
        BMOPFTools.opf_scaling_policy_data(
            BMOPFTools.opf_scaling_policy(ctx),
        ),
        Dict{String,Any}("ac" => ac, "dc" => dc),
        semantic_blocks,
        BMOPFTools.opf_initialization_data(ctx),
        BMOPFTools.opf_transformer_scaling_contract_data(
            ctx; voltage_bases, power_bases,
        ),
        BMOPFTools.opf_acdc_scaling_contract_data(ctx),
        Dict{String,Any}(
            "semantic_blocks" => semantic_blocks_available,
            "semantic_blocks_available" => semantic_blocks_available,
            "semantic_blocks_registered" => semantic_blocks_registered,
            "lifecycle" => string(ctx.lifecycle[]),
            "initialization_provenance" => true,
            "transformer_scaling_interfaces" => true,
            "acdc_scaling_interfaces" => true,
            "custom_builder_semantics" =>
                "advanced qualified registration through BMOPFTools.register_opf_semantic_block!",
        ),
    )
end

BMOPFTools.opf_neutral_labels(ctx::OpfContext) = copy(BMOPFTools._neutral_labels(ctx.net))
BMOPFTools.opf_lifecycle(ctx::OpfContext) = ctx.lifecycle[]
function BMOPFTools.opf_build_manifest(ctx::OpfContext)
    manifest = ctx.manifest
    return BMOPFTools.OpfBuildManifest(
        manifest.problem, manifest.formulation, manifest.per_unit,
        manifest.s_base, copy(manifest.stages), copy(manifest.component_owners))
end
function BMOPFTools.opf_build_spec(ctx::OpfContext)
    spec = ctx.build_spec
    return BMOPFTools.OpfBuildSpec(
        family_builders=copy(spec.family_builders),
        component_builders=copy(spec.component_builders),
        coefficient_providers=copy(spec.coefficient_providers))
end
BMOPFTools.opf_stage_completed(ctx::OpfContext, stage::Symbol) =
    stage in ctx.manifest.stages

const _OPF_STAGE_ORDER = Dict{Symbol,Int}(
    :variables => 1,
    :start_values => 2,
    :operational_limits => 3,
    :device_physics => 4,
    :objective => 5,
    :kcl => 6,
)

function _validate_opf_stage(ctx::OpfContext, stage::Symbol;
                             required::Tuple=())
    ctx.lifecycle[] == :building || throw(ArgumentError(
        "cannot run OPF construction stage '$stage' after KCL finalization"))
    stage in ctx.manifest.stages && throw(ArgumentError(
        "OPF construction stage '$stage' has already completed"))
    for dependency in required
        dependency in ctx.manifest.stages || throw(ArgumentError(
            "OPF construction stage '$stage' requires '$dependency' first"))
    end
    rank = get(_OPF_STAGE_ORDER, stage, nothing)
    rank === nothing && throw(ArgumentError("unknown OPF construction stage '$stage'"))
    completed_ranks = Int[get(_OPF_STAGE_ORDER, s, 0) for s in ctx.manifest.stages]
    maximum(completed_ranks; init=0) < rank || throw(ArgumentError(
        "OPF construction stage '$stage' is out of order; completed stages are " *
        "$(ctx.manifest.stages)"))
    return nothing
end

function _run_opf_stage!(ctx::OpfContext, stage::Symbol, action::Function;
                         required::Tuple=())
    _validate_opf_stage(ctx, stage; required)
    action()
    push!(ctx.manifest.stages, stage)
    return ctx
end

function BMOPFTools.register_opf_object!(ctx::OpfContext,
                                         key::BMOPFTools.OpfModelKey,
                                         object; replace::Bool=false)
    haskey(ctx.parameter_bindings, key) && throw(ArgumentError(
        "cannot replace or re-register parameter-bound OPF model object $key; " *
        "update it through its OpfParameterBinding"))
    if haskey(ctx.objects, key) && !replace
        throw(ArgumentError("OPF model object key already registered: $key"))
    end
    ctx.objects[key] = object
    return object
end

function BMOPFTools.register_opf_constraint!(ctx::OpfContext,
                                             family::Symbol, index, constraint;
                                             replace::Bool=false)
    return BMOPFTools.register_opf_object!(ctx,
        BMOPFTools.OpfModelKey(:constraint, family, index), constraint;
        replace=replace)
end

function _register_semantic_constraint!(ctx, family::Symbol, index, constraint)
    constraint === nothing && return nothing
    ctx === nothing && return constraint
    return BMOPFTools.register_opf_constraint!(ctx, family, index, constraint)
end

function BMOPFTools.opf_object(ctx::OpfContext, key::BMOPFTools.OpfModelKey)
    haskey(ctx.objects, key) ||
        throw(KeyError("no OPF model object registered for $key"))
    return ctx.objects[key]
end

function BMOPFTools.opf_object_keys(ctx::OpfContext; kind=nothing)
    keys_all = collect(keys(ctx.objects))
    kind === nothing && return keys_all
    kind isa Symbol || throw(ArgumentError("kind must be a Symbol or nothing"))
    return filter(key -> key.kind == kind, keys_all)
end

const _OPF_SEMANTIC_BLOCK_STATE_KEY = :BMOPFToolsSemanticBlocks

function _copy_semantic_block(block::BMOPFTools.OpfSemanticBlock)
    return BMOPFTools.OpfSemanticBlock(
        block.id,
        block.kind,
        copy(block.members),
        copy(block.components),
        block.quantity,
        block.physical_unit;
        set_contract=block.set_contract,
        model_to_canonical=copy(block.model_to_canonical),
        reference_physical_scale=block.reference_physical_scale,
        reference_scale_source=block.reference_scale_source,
        owner=block.owner,
        metadata=copy(block.metadata),
    )
end

function _opf_semantic_block_registry(ctx::OpfContext)
    return BMOPFTools.extension_state!(ctx, _OPF_SEMANTIC_BLOCK_STATE_KEY) do
        Dict{String,BMOPFTools.OpfSemanticBlock}()
    end
end

function _opf_semantic_block_member_index(ctx::OpfContext)
    return BMOPFTools.extension_state!(ctx, :BMOPFToolsSemanticBlockMemberIndex) do
        Dict{BMOPFTools.OpfModelKey,Set{String}}()
    end
end

function BMOPFTools.register_opf_semantic_block!(
    ctx::OpfContext,
    block::BMOPFTools.OpfSemanticBlock;
    replace::Bool = false,
)
    # Native semantic blocks are lazy so ordinary solves do not pay for their
    # metadata. Once KCL has been finalized, a custom registration must see
    # the native registry immediately; otherwise an overlap can appear to
    # register successfully and fail only at the later schema call. The
    # in-progress guard keeps native table entries from recursing here.
    if ctx.lifecycle[] == :kcl_finalized
        state = BMOPFTools.extension_state!(
            ctx, :BMOPFToolsSemanticBlockSummary,
        )
        if !get(state, :native_registration_in_progress, false)
            _register_native_semantic_blocks!(ctx)
        end
    end
    registry = _opf_semantic_block_registry(ctx)
    haskey(registry, block.id) && !replace && throw(ArgumentError(
        "OPF semantic-block id already registered: $(repr(block.id))",
    ))
    for member in block.members
        haskey(ctx.objects, member) || throw(ArgumentError(
            "semantic-block member is not present in the OPF object registry: $member",
        ))
    end
    member_index = _opf_semantic_block_member_index(ctx)
    candidate_ids = Set{String}()
    for member in block.members
        union!(candidate_ids, get(member_index, member, Set{String}()))
    end
    if replace
        delete!(candidate_ids, block.id)
    end
    isempty(candidate_ids) || begin
        conflicting_id = first(sort!(collect(candidate_ids)))
        overlap = intersect(
            Set(registry[conflicting_id].members), Set(block.members),
        )
        throw(ArgumentError(
            "semantic block $(repr(block.id)) overlaps registered block " *
            "$(repr(conflicting_id)) at $(collect(overlap))",
        ))
    end
    if replace && haskey(registry, block.id)
        for member in registry[block.id].members
            ids = get(member_index, member, Set{String}())
            delete!(ids, block.id)
            isempty(ids) && delete!(member_index, member)
        end
    end
    copied = _copy_semantic_block(block)
    registry[block.id] = copied
    for member in copied.members
        push!(get!(member_index, member, Set{String}()), copied.id)
    end
    return block
end

function BMOPFTools.opf_semantic_blocks(ctx::OpfContext; kind=nothing)
    kind in (nothing, :variable, :constraint) || throw(ArgumentError(
        "kind must be :variable, :constraint, or nothing",
    ))
    # Native blocks are intentionally lazy: ordinary solves do not pay for
    # semantic metadata they never inspect.  A schema/provenance request after
    # KCL finalization is the first point at which all native rows exist.
    ctx.lifecycle[] == :kcl_finalized &&
        _register_native_semantic_blocks!(ctx)
    registry = _opf_semantic_block_registry(ctx)
    blocks = [block for block in values(registry) if
        isnothing(kind) || block.kind == kind]
    sort!(blocks; by=block -> block.id)
    return _copy_semantic_block.(blocks)
end

const _NATIVE_VARIABLE_SEMANTIC_PAIRS = (
    (:vr, :vi, (:real, :imag), :voltage, :V),
    (:cr_gnd, :ci_gnd, (:real, :imag), :current, :A),
    (:cr_fr, :ci_fr, (:real, :imag), :current, :A),
    (:cr_to, :ci_to, (:real, :imag), :current, :A),
    (:cr_sw, :ci_sw, (:real, :imag), :current, :A),
    (:crd, :cid, (:real, :imag), :current, :A),
    (:crg, :cig, (:real, :imag), :current, :A),
    (:cr_src, :ci_src, (:real, :imag), :current, :A),
    (:cr_xf, :ci_xf, (:real, :imag), :current, :A),
    (:cr_nw, :ci_nw, (:real, :imag), :current, :A),
    (:cri, :cii, (:real, :imag), :current, :A),
    (:p_ibr, :q_ibr, (:active, :reactive), :power, :VA),
    (:transformer_coil_p, :transformer_coil_q,
        (:active, :reactive), :power, :VA),
    (:nwind_coil_p, :nwind_coil_q,
        (:active, :reactive), :power, :VA),
)

const _NATIVE_CONSTRAINT_SEMANTIC_PAIRS = (
    (:kcl_r, :kcl_i, (:real, :imag), :current, :A),
    (:source_voltage_real, :source_voltage_imag,
        (:real, :imag), :voltage, :V),
    (:source_neutral_voltage_real, :source_neutral_voltage_imag,
        (:real, :imag), :voltage, :V),
    (:line_voltage_drop_real, :line_voltage_drop_imag,
        (:real, :imag), :voltage, :V),
    (:switch_voltage_coupling_real, :switch_voltage_coupling_imag,
        (:real, :imag), :voltage, :V),
    (:load_power_real, :load_power_imag,
        (:active, :reactive), :power, :VA),
    (:load_impedance_current_real, :load_impedance_current_imag,
        (:real, :imag), :current, :A),
    (:transformer_voltage_real, :transformer_voltage_imag,
        (:real, :imag), :voltage, :V),
    (:transformer_current_coupling_real, :transformer_current_coupling_imag,
        (:real, :imag), :current, :A),
    (:transformer_current_pin_real, :transformer_current_pin_imag,
        (:real, :imag), :current, :A),
    (:transformer_neutral_balance_real, :transformer_neutral_balance_imag,
        (:real, :imag), :current, :A),
    (:transformer_current_return_real, :transformer_current_return_imag,
        (:real, :imag), :current, :A),
    (:transformer_galvanic_bond_real, :transformer_galvanic_bond_imag,
        (:real, :imag), :voltage, :V),
    (:nwind_ampere_turn_real, :nwind_ampere_turn_imag,
        (:real, :imag), :current, :A),
    (:nwind_voltage_drop_real, :nwind_voltage_drop_imag,
        (:real, :imag), :voltage, :V),
    (:transformer_power_link_p, :transformer_power_link_q,
        (:active, :reactive), :power, :VA),
    (:nwind_power_link_p, :nwind_power_link_q,
        (:active, :reactive), :power, :VA),
    (:power_link_p, :power_link_q,
        (:active, :reactive), :power, :VA),
    (:ibr_power_link_p, :ibr_power_link_q,
        (:active, :reactive), :power, :VA),
)

function _semantic_numeric_at(value, position::Integer)
    value isa Real && return Float64(value)
    value isa AbstractVector && 1 <= position <= length(value) &&
        value[position] isa Real && return Float64(value[position])
    return nothing
end

function _working_power_to_physical(ctx::OpfContext, value::Real, bus=nothing)
    scale = if ctx.bases === nothing
        1.0
    elseif bus === nothing
        ctx.bases.s_base
    else
        _ac_power_base(ctx.bases, bus)
    end
    return Float64(value) * scale
end

function _native_semantic_reference_scale(
    ctx::OpfContext,
    kind::Symbol,
    real_family::Symbol,
    index,
)
    if kind == :variable && real_family == :p_ibr &&
       index isa Tuple && length(index) >= 2
        id = string(index[1])
        phase = Int(index[2])
        device = get(get(ctx.net, "ibr", Dict{String,Any}()), id, nothing)
        device isa AbstractDict || return nothing, nothing
        value = _semantic_numeric_at(get(device, "s_max", nothing), phase)
        (isnothing(value) || value <= 0) && return nothing, nothing
        return _working_power_to_physical(ctx, value, get(device, "bus", "")),
            "IBR per-phase s_max nameplate"
    elseif kind == :constraint && real_family == :load_power_real &&
           index isa Tuple && length(index) >= 2
        id = string(index[1])
        phase = Int(index[2])
        device = get(get(ctx.net, "load", Dict{String,Any}()), id, nothing)
        device isa AbstractDict || return nothing, nothing
        active = _semantic_numeric_at(get(device, "p_nom", nothing), phase)
        reactive = _semantic_numeric_at(get(device, "q_nom", nothing), phase)
        isnothing(active) && isnothing(reactive) && return nothing, nothing
        magnitude = hypot(something(active, 0.0), something(reactive, 0.0))
        magnitude > 0 || return nothing, nothing
        return _working_power_to_physical(ctx, magnitude, get(device, "bus", "")),
            "load per-phase nominal apparent power"
    end
    return nothing, nothing
end

function _native_semantic_pair_set_contract(ctx, real_key, imaginary_key)
    sets = map((real_key, imaginary_key)) do key
        object = ctx.objects[key]
        object isa JuMP.ConstraintRef || return nothing
        return JuMP.constraint_object(object).set
    end
    if all(set -> set isa JuMP.MOI.EqualTo && iszero(set.value), sets)
        return :zero_equality
    end
    # A paired nonzero equality is still coordinatewise in the declared model
    # basis. Keeping its actual scalar sets prevents a false origin-residual
    # claim while allowing downstream tools to transform the bounds exactly
    # for diagonal/conformal representations.
    return :scalar_bounds
end

function _register_native_semantic_pair_table!(
    ctx::OpfContext,
    kind::Symbol,
    table,
)
    keys_by_family = Dict{Symbol,Dict{Any,BMOPFTools.OpfModelKey}}()
    for key in BMOPFTools.opf_object_keys(ctx; kind)
        keys_by_family_for_kind = get!(
            keys_by_family, key.family, Dict{Any,BMOPFTools.OpfModelKey}(),
        )
        keys_by_family_for_kind[key.index] = key
    end
    registered = 0
    for (real_family, imaginary_family, components, quantity, unit) in table
        real_keys = get(keys_by_family, real_family,
            Dict{Any,BMOPFTools.OpfModelKey}())
        imaginary_keys = get(keys_by_family, imaginary_family,
            Dict{Any,BMOPFTools.OpfModelKey}())
        for index in sort!(collect(intersect(
            Set(keys(real_keys)), Set(keys(imaginary_keys)),
        )); by=repr)
            if kind == :variable && !(
                ctx.objects[real_keys[index]] isa JuMP.VariableRef &&
                ctx.objects[imaginary_keys[index]] isa JuMP.VariableRef
            )
                # Some public `kind=:variable` registry families are derived
                # JuMP expressions retained for backwards compatibility (for
                # example receiving-end line currents). They are semantic
                # observables, but not independent coordinate blocks.
                continue
            elseif kind == :constraint && !(
                ctx.objects[real_keys[index]] isa JuMP.ConstraintRef &&
                ctx.objects[imaginary_keys[index]] isa JuMP.ConstraintRef
            )
                continue
            end
            id = string(
                kind, "/", real_family, "+", imaginary_family, "/", repr(index),
            )
            reference_scale, reference_source =
                _native_semantic_reference_scale(
                    ctx, kind, real_family, index,
                )
            block = BMOPFTools.OpfSemanticBlock(
                id,
                kind,
                [real_keys[index], imaginary_keys[index]],
                components,
                quantity,
                unit;
                set_contract=kind == :constraint ?
                    _native_semantic_pair_set_contract(
                        ctx, real_keys[index], imaginary_keys[index],
                    ) : :none,
                reference_physical_scale=reference_scale,
                reference_scale_source=reference_source,
                owner=:BMOPFTools,
                metadata=Dict{String,Any}(
                    "real_family" => string(real_family),
                    "imaginary_family" => string(imaginary_family),
                    "index" => repr(index),
                    "registration" => "native explicit family-pair table",
                ),
            )
            BMOPFTools.register_opf_semantic_block!(ctx, block)
            registered += 1
        end
    end
    return registered
end

function _register_native_semantic_blocks!(ctx::OpfContext)
    state = BMOPFTools.extension_state!(ctx, :BMOPFToolsSemanticBlockSummary)
    get(state, :native_registered, false) && return ctx
    get(state, :native_registration_in_progress, false) && return ctx

    # Native registration spans two tables. A user block registered before
    # KCL can conflict part-way through either table; keep materialization
    # atomic so a failure never leaves a half-populated registry or a false
    # native_registered flag.
    registry = _opf_semantic_block_registry(ctx)
    member_index = _opf_semantic_block_member_index(ctx)
    registry_snapshot = Dict(
        id => _copy_semantic_block(block) for (id, block) in registry
    )
    member_index_snapshot = Dict(
        member => copy(ids) for (member, ids) in member_index
    )
    state_snapshot = copy(state)
    state[:native_registration_in_progress] = true
    try
        variable_count = _register_native_semantic_pair_table!(
            ctx, :variable, _NATIVE_VARIABLE_SEMANTIC_PAIRS,
        )
        constraint_count = _register_native_semantic_pair_table!(
            ctx, :constraint, _NATIVE_CONSTRAINT_SEMANTIC_PAIRS,
        )
        state[:native_variable_blocks] = variable_count
        state[:native_constraint_blocks] = constraint_count
        state[:native_registered] = true
        delete!(state, :native_registration_in_progress)
        return ctx
    catch
        empty!(registry)
        merge!(registry, registry_snapshot)
        empty!(member_index)
        for (member, ids) in member_index_snapshot
            member_index[member] = ids
        end
        empty!(state)
        merge!(state, state_snapshot)
        delete!(state, :native_registration_in_progress)
        rethrow()
    end
end

function BMOPFTools.register_opf_objective_term!(
        ctx::OpfContext, key::BMOPFTools.OpfModelKey, term;
        replace::Bool=false)
    key.kind == :objective || throw(ArgumentError(
        "an OPF objective-term key must have kind=:objective; got $(key.kind)"))
    (term isa Real || term isa JuMP.AbstractJuMPScalar) || throw(ArgumentError(
        "an OPF objective term must be a real constant or scalar JuMP object"))
    if term isa JuMP.AbstractJuMPScalar
        try
            JuMP.check_belongs_to_model(term, ctx.model)
        catch
            throw(ArgumentError(
                "the OPF objective term belongs to a different JuMP model"))
        end
    end
    return BMOPFTools.register_opf_object!(ctx, key, term; replace)
end

function _solution_result_index(result)
    result isa Integer && result >= 1 || throw(ArgumentError(
        "result must be a positive integer"))
    return Int(result)
end

function _semantic_constraint(ctx::OpfContext,
                              key::BMOPFTools.OpfModelKey)
    key.kind == :constraint || throw(ArgumentError(
        "an OPF constraint query requires kind=:constraint; got $(key.kind)"))
    constraint = BMOPFTools.opf_object(ctx, key)
    constraint isa JuMP.ConstraintRef || throw(ArgumentError(
        "the object registered for $key is not a scalar or vector JuMP constraint"))
    return constraint
end

function BMOPFTools.opf_primal(ctx::OpfContext,
                               key::BMOPFTools.OpfModelKey; result=1)
    key.kind in (:variable, :parameter, :expression, :objective) ||
        throw(ArgumentError(
            "an OPF primal query requires a variable, parameter, expression, " *
            "or objective key; got $(key.kind)"))
    index = _solution_result_index(result)
    object = BMOPFTools.opf_object(ctx, key)
    object isa Real && return object
    object isa JuMP.AbstractJuMPScalar || throw(ArgumentError(
        "the object registered for $key is not a scalar JuMP object"))
    return JuMP.value(object; result=index)
end

function BMOPFTools.opf_constraint_value(
        ctx::OpfContext, key::BMOPFTools.OpfModelKey; result=1)
    index = _solution_result_index(result)
    return JuMP.value(_semantic_constraint(ctx, key); result=index)
end

function BMOPFTools.opf_constraint_slack(
        ctx::OpfContext, key::BMOPFTools.OpfModelKey; result=1)
    constraint = _semantic_constraint(ctx, key)
    value = JuMP.value(constraint; result=_solution_result_index(result))
    return _slack(value, JuMP.constraint_object(constraint).set)
end

function BMOPFTools.opf_dual(ctx::OpfContext,
                             key::BMOPFTools.OpfModelKey; result=1,
                             units::Symbol=:physical)
    units === :physical &&
        return BMOPFTools.opf_physical_dual(ctx, key; result=result).value
    units === :model || throw(ArgumentError(
        "units must be :physical or :model, got $(repr(units))"))
    return JuMP.dual(_semantic_constraint(ctx, key);
                     result=_solution_result_index(result))
end

function BMOPFTools.opf_objective_value(ctx::OpfContext; result=1)
    return JuMP.objective_value(ctx.model;
                                result=_solution_result_index(result))
end

_copy_regularization(record::BMOPFTools.OpfRegularization) =
    BMOPFTools.OpfRegularization(
        record.name, record.method, record.weight, record.units,
        record.term_key, copy(record.targets), record.purpose, record.owner,
        deepcopy(record.metadata))

function BMOPFTools.register_opf_regularization!(
        ctx::OpfContext, name::Symbol; method::Symbol, weight::Real,
        term_key::BMOPFTools.OpfModelKey, targets=BMOPFTools.OpfModelKey[],
        purpose::AbstractString, units::Symbol=:dimensionless,
        owner::Symbol=:downstream, metadata=Dict{String,Any}(),
        replace::Bool=false)
    isempty(string(name)) && throw(ArgumentError(
        "regularization name must be non-empty"))
    isempty(string(method)) && throw(ArgumentError(
        "regularization method must be non-empty"))
    haskey(ctx.regularizations, name) && !replace && throw(ArgumentError(
        "OPF regularization name already registered: '$name'"))
    weight_value = Float64(weight)
    isfinite(weight_value) && weight_value >= 0 || throw(ArgumentError(
        "regularization weight must be finite and non-negative"))
    isempty(strip(purpose)) && throw(ArgumentError(
        "regularization purpose must be non-empty"))
    term_key.kind == :objective || throw(ArgumentError(
        "regularization term_key must have kind=:objective"))
    haskey(ctx.objects, term_key) || throw(ArgumentError(
        "regularization objective term is not registered: $term_key"))
    target_keys = targets isa BMOPFTools.OpfModelKey ?
                  BMOPFTools.OpfModelKey[targets] :
                  BMOPFTools.OpfModelKey[targets...]
    length(unique(target_keys)) == length(target_keys) || throw(ArgumentError(
        "a regularization declaration cannot repeat a target"))
    for target in target_keys
        haskey(ctx.objects, target) || throw(ArgumentError(
            "regularization target is not registered: $target"))
    end
    metadata isa AbstractDict || throw(ArgumentError(
        "regularization metadata must be a dictionary"))
    metadata_copy = Dict{String,Any}(
        string(key) => deepcopy(value) for (key, value) in metadata)
    try
        _canonical_sha256(metadata_copy)
    catch err
        throw(ArgumentError(
            "regularization metadata is not deterministically hashable: " *
            sprint(showerror, err)))
    end
    record = BMOPFTools.OpfRegularization(
        name, method, weight_value, units, term_key, target_keys,
        String(purpose), owner, metadata_copy)
    ctx.regularizations[name] = record
    return _copy_regularization(record)
end

function BMOPFTools.opf_regularizations(ctx::OpfContext)
    return Dict(name => _copy_regularization(record)
        for (name, record) in ctx.regularizations)
end

const _DIFFERENTIABILITY_ANNOTATION_KINDS = Set((
    :nonsmooth_operator, :dynamic_branch,
    :unsupported_parameter_location))

_copy_differentiability_annotation(
        record::BMOPFTools.OpfDifferentiabilityAnnotation) =
    BMOPFTools.OpfDifferentiabilityAnnotation(
        record.name, record.kind, record.description, record.owner, record.key,
        record.blocking, deepcopy(record.metadata))

function BMOPFTools.register_opf_differentiability_annotation!(
        ctx::OpfContext, name::Symbol; kind::Symbol,
        description::AbstractString, owner::Symbol=:downstream, key=nothing,
        blocking::Bool=true, metadata=Dict{String,Any}(),
        replace::Bool=false)
    isempty(string(name)) && throw(ArgumentError(
        "differentiability annotation name must be non-empty"))
    kind in _DIFFERENTIABILITY_ANNOTATION_KINDS || throw(ArgumentError(
        "unsupported differentiability annotation kind '$kind'; expected " *
        ":nonsmooth_operator, :dynamic_branch, or " *
        ":unsupported_parameter_location"))
    isempty(strip(description)) && throw(ArgumentError(
        "differentiability annotation description must be non-empty"))
    (key === nothing || key isa BMOPFTools.OpfModelKey ||
     key isa BMOPFTools.OpfCoefficientKey) || throw(ArgumentError(
        "differentiability annotation key must be nothing, OpfModelKey, or " *
        "OpfCoefficientKey"))
    haskey(ctx.differentiability_annotations, name) && !replace &&
        throw(ArgumentError(
            "OPF differentiability annotation already registered: '$name'"))
    metadata isa AbstractDict || throw(ArgumentError(
        "differentiability annotation metadata must be a dictionary"))
    metadata_copy = Dict{String,Any}(
        string(metadata_key) => deepcopy(value)
        for (metadata_key, value) in metadata)
    try
        _canonical_sha256(metadata_copy)
    catch err
        throw(ArgumentError(
            "differentiability annotation metadata is not deterministically " *
            "hashable: " * sprint(showerror, err)))
    end
    record = BMOPFTools.OpfDifferentiabilityAnnotation(
        name, kind, String(description), owner, key, blocking, metadata_copy)
    ctx.differentiability_annotations[name] = record
    return _copy_differentiability_annotation(record)
end

function BMOPFTools.opf_differentiability_annotations(ctx::OpfContext)
    return Dict(name => _copy_differentiability_annotation(record)
        for (name, record) in ctx.differentiability_annotations)
end

function _canonical_write(io::IO, value)
    if value === nothing
        write(io, "n;")
    elseif value === missing
        write(io, "m;")
    elseif value isa Bool
        write(io, value ? "b1;" : "b0;")
    elseif value isa Integer
        text = string(value)
        write(io, "i", string(ncodeunits(text)), ":", text, ";")
    elseif value isa AbstractFloat
        text = value isa Union{Float16,Float32,Float64} ?
               string(typeof(value), ":", bitstring(value)) :
               string(typeof(value), ":", value)
        write(io, "f", string(ncodeunits(text)), ":", text, ";")
    elseif value isa Rational
        write(io, "r{")
        _canonical_write(io, numerator(value))
        _canonical_write(io, denominator(value))
        write(io, "};")
    elseif value isa Complex
        write(io, "c{")
        _canonical_write(io, real(value))
        _canonical_write(io, imag(value))
        write(io, "};")
    elseif value isa AbstractString
        write(io, "s", string(ncodeunits(value)), ":", value, ";")
    elseif value isa Symbol
        text = string(value)
        write(io, "y", string(ncodeunits(text)), ":", text, ";")
    elseif value isa BMOPFTools.OpfModelKey
        _canonical_write(io, (value.kind, value.family, value.index))
    elseif value isa NamedTuple
        _canonical_write(io, Dict(string(key) => getfield(value, key)
                                  for key in keys(value)))
    elseif value isa AbstractDict
        entries = Tuple{String,Vector{UInt8},Any}[]
        for (key, item) in value
            key_bytes = _canonical_bytes(key)
            push!(entries, (bytes2hex(key_bytes), key_bytes, item))
        end
        sort!(entries; by=first)
        write(io, "d", string(length(entries)), "{")
        for (_, key_bytes, item) in entries
            write(io, key_bytes)
            _canonical_write(io, item)
        end
        write(io, "};")
    elseif value isa AbstractArray
        write(io, "a", string(ndims(value)), "[")
        for dimension in size(value)
            _canonical_write(io, dimension)
        end
        write(io, "]")
        write(io, "{")
        for item in value
            _canonical_write(io, item)
        end
        write(io, "};")
    elseif value isa Tuple
        write(io, "t", string(length(value)), "{")
        for item in value
            _canonical_write(io, item)
        end
        write(io, "};")
    elseif value isa AbstractSet
        items = sort!([_canonical_bytes(item) for item in value]; by=bytes2hex)
        write(io, "e", string(length(items)), "{")
        foreach(item -> write(io, item), items)
        write(io, "};")
    else
        throw(ArgumentError(
            "unsupported canonical-hash value of type $(typeof(value))"))
    end
    return io
end

function _assert_canonical_acyclic(value, active=Base.IdSet{Any}())
    if value isa Union{AbstractDict,AbstractArray,AbstractSet}
        value in active && throw(ArgumentError(
            "canonical-hash values cannot contain reference cycles"))
        push!(active, value)
        if value isa AbstractDict
            for (key, item) in value
                _assert_canonical_acyclic(key, active)
                _assert_canonical_acyclic(item, active)
            end
        else
            for item in value
                _assert_canonical_acyclic(item, active)
            end
        end
        delete!(active, value)
    elseif value isa NamedTuple || value isa Tuple
        for item in value
            _assert_canonical_acyclic(item, active)
        end
    end
    return nothing
end

function _canonical_bytes(value)
    _assert_canonical_acyclic(value)
    io = IOBuffer()
    _canonical_write(io, value)
    return take!(io)
end

_canonical_sha256(value) = bytes2hex(SHA.sha256(_canonical_bytes(value)))

_stable_model_text(value) =
    sprint(show, value; context=:compact => true)

# `v` ordered by `key`, which is evaluated once per element. `sort!(v; by=key)`
# evaluates it in every comparison, which dominates when the key prints an
# index. Ties keep their order in both.
_sort_by_key(v, key) = v[sortperm(map(key, v))]

function _model_structure_record(ctx::OpfContext)
    variables = Dict{String,Any}[
        Dict(
            "name" => JuMP.name(variable),
            "index" => repr(JuMP.index(variable)),
            "binary" => JuMP.is_binary(variable),
            "integer" => JuMP.is_integer(variable),
            "parameter" => JuMP.is_parameter(variable),
        ) for variable in JuMP.all_variables(ctx.model)
    ]
    sort!(variables; by=record -> (record["name"], record["index"]))

    constraints = Dict{String,Any}[]
    constraint_types = sort!(collect(JuMP.list_of_constraint_types(ctx.model));
        by=types -> (string(first(types)), string(last(types))))
    for (F, S) in constraint_types
        # MOI stores a parameter's mutable value in a Parameter set. Its
        # existence is represented by variables[i]["parameter"], while its
        # current value belongs exclusively in _parameter_state_record.
        S <: JuMP.MOI.Parameter && continue
        # Printing a type is slow, so name each one once, not once per row.
        function_type, set_type = string(F), string(S)
        for constraint in JuMP.all_constraints(ctx.model, F, S)
            object = JuMP.constraint_object(constraint)
            push!(constraints, Dict{String,Any}(
                "function_type" => function_type,
                "set_type" => set_type,
                "name" => JuMP.name(constraint),
                "function" => _stable_model_text(object.func),
                "set" => _stable_model_text(object.set),
            ))
        end
    end
    sort!(constraints; by=record -> (
        record["function_type"], record["set_type"], record["name"],
        record["function"], record["set"]))
    semantic_keys = [_model_key_record(key) for key in
        _sort_by_key(collect(keys(ctx.objects)),
            key -> (string(key.kind), string(key.family), repr(key.index)))]
    return Dict{String,Any}(
        "schema" => "BMOPFTools.opf_model_structure/v1",
        "problem" => string(ctx.manifest.problem),
        "formulation" => string(ctx.manifest.formulation),
        "per_unit" => ctx.manifest.per_unit,
        "s_base" => ctx.manifest.s_base,
        "scaling_policy" => BMOPFTools.opf_scaling_policy_data(
            BMOPFTools.opf_scaling_policy(ctx)),
        "completed_stages" => string.(ctx.manifest.stages),
        "variables" => variables,
        "constraints" => constraints,
        "objective" => Dict{String,Any}(
            "sense" => string(JuMP.objective_sense(ctx.model)),
            "function_type" => string(JuMP.objective_function_type(ctx.model)),
            "function" => _stable_model_text(JuMP.objective_function(ctx.model)),
        ),
        "semantic_keys" => semantic_keys,
    )
end

function _parameter_state_record(ctx::OpfContext)
    records = Dict{String,Any}[]
    for variable in JuMP.all_variables(ctx.model)
        JuMP.is_parameter(variable) || continue
        push!(records, Dict{String,Any}(
            "name" => JuMP.name(variable),
            "index" => repr(JuMP.index(variable)),
            "value" => JuMP.parameter_value(variable),
        ))
    end
    sort!(records; by=record -> (record["name"], record["index"]))
    return records
end

function _regularization_record(record::BMOPFTools.OpfRegularization)
    return Dict{String,Any}(
        "name" => string(record.name),
        "method" => string(record.method),
        "weight" => record.weight,
        "units" => string(record.units),
        "term_key" => _model_key_record(record.term_key),
        "targets" => [_model_key_record(key) for key in record.targets],
        "purpose" => record.purpose,
        "owner" => string(record.owner),
        "metadata" => deepcopy(record.metadata),
    )
end

function _differentiability_annotation_record(
        record::BMOPFTools.OpfDifferentiabilityAnnotation)
    key = if record.key isa BMOPFTools.OpfModelKey
        Dict{String,Any}("type" => "model", "value" =>
            _model_key_record(record.key))
    elseif record.key isa BMOPFTools.OpfCoefficientKey
        Dict{String,Any}("type" => "coefficient", "value" =>
            _coefficient_key_record(record.key))
    else
        nothing
    end
    return Dict{String,Any}(
        "name" => string(record.name),
        "kind" => string(record.kind),
        "description" => record.description,
        "owner" => string(record.owner),
        "key" => key,
        "blocking" => record.blocking,
        "metadata" => deepcopy(record.metadata),
    )
end

function BMOPFTools.opf_research_hashes(ctx::OpfContext)
    regularizations = [_regularization_record(ctx.regularizations[name])
        for name in sort!(collect(keys(ctx.regularizations)))]
    annotations = [_differentiability_annotation_record(
            ctx.differentiability_annotations[name])
        for name in sort!(collect(keys(ctx.differentiability_annotations)))]
    return Dict{String,Any}(
        "schema" => "BMOPFTools.opf_research_hashes/v1",
        "algorithm" => "SHA-256",
        "canonicalization" => "BMOPFTools.canonical_value/v1",
        "prepared_working_network_sha256" =>
            _canonical_sha256(BMOPFTools._without_parse_time(ctx.net)),
        "model_structure_sha256" =>
            _canonical_sha256(_model_structure_record(ctx)),
        "parameter_state_sha256" =>
            _canonical_sha256(_parameter_state_record(ctx)),
        "regularization_declarations_sha256" =>
            _canonical_sha256(regularizations),
        "differentiability_annotations_sha256" =>
            _canonical_sha256(annotations),
    )
end

_copy_parameter_binding(binding::BMOPFTools.OpfParameterBinding) =
    BMOPFTools.OpfParameterBinding(
        binding.key, binding.parameter, copy(binding.targets), copy(binding.links),
        binding.scope, copy(binding.aliases), binding.input_unit,
        binding.working_unit, binding.to_working_scale, binding.owner)

function _parameter_key(ctx::OpfContext, identifier)
    if identifier isa BMOPFTools.OpfModelKey
        return identifier
    elseif identifier isa Symbol || identifier isa AbstractString
        alias = Symbol(identifier)
        haskey(ctx.parameter_aliases, alias) ||
            throw(KeyError("no OPF parameter registered for alias '$alias'"))
        return ctx.parameter_aliases[alias]
    end
    throw(ArgumentError("an OPF parameter identifier must be an OpfModelKey, " *
                        "Symbol, or string alias"))
end

function BMOPFTools.bind_opf_parameter!(
        ctx::OpfContext, key::BMOPFTools.OpfModelKey, parameter, targets;
        scope=BMOPFTools.OpfParameterScope(:snapshot), aliases=Symbol[],
        input_unit::Symbol=:working, working_unit::Symbol=:working,
        to_working_scale::Real=1.0, owner::Symbol=:downstream,
        role::Symbol=:decision)
    ctx.lifecycle[] == :building || throw(ArgumentError(
        "OPF parameters may only be bound while the context is building"))
    key.kind == :parameter || throw(ArgumentError(
        "an OPF parameter key must have kind=:parameter; got $(key.kind)"))
    role == :structural && throw(ArgumentError(
        "structural OPF parameters require rebuilding the model; topology, " *
        "terminal maps, and dimensions cannot be parameter-bound"))
    role in (:decision, :coefficient) || throw(ArgumentError(
        "OPF parameter role must be :decision, :coefficient, or :structural"))
    haskey(ctx.parameter_bindings, key) && throw(ArgumentError(
        "OPF parameter key already bound: $key"))
    haskey(ctx.objects, key) && throw(ArgumentError(
        "OPF model object key already registered: $key"))

    JuMP.is_parameter(parameter) || throw(ArgumentError(
        "parameter must be a JuMP variable created with JuMP.Parameter"))
    JuMP.owner_model(parameter) === ctx.model || throw(ArgumentError(
        "parameter belongs to a different JuMP model"))
    target_keys = targets isa BMOPFTools.OpfModelKey ?
                  BMOPFTools.OpfModelKey[targets] :
                  BMOPFTools.OpfModelKey[targets...]
    isempty(target_keys) && throw(ArgumentError(
        "an OPF parameter binding requires at least one target"))
    length(unique(target_keys)) == length(target_keys) || throw(ArgumentError(
        "an OPF parameter binding cannot repeat a target"))
    scale = Float64(to_working_scale)
    isfinite(scale) && !iszero(scale) || throw(ArgumentError(
        "to_working_scale must be finite and non-zero"))
    parameter_scope = scope isa Symbol ? BMOPFTools.OpfParameterScope(scope) : scope
    parameter_scope isa BMOPFTools.OpfParameterScope || throw(ArgumentError(
        "scope must be an OpfParameterScope or scope-kind Symbol"))
    alias_symbols = Symbol[Symbol(alias) for alias in aliases]
    length(unique(alias_symbols)) == length(alias_symbols) || throw(ArgumentError(
        "an OPF parameter binding cannot repeat an alias"))
    for alias in alias_symbols
        haskey(ctx.parameter_aliases, alias) && throw(ArgumentError(
            "OPF parameter alias already registered: '$alias'"))
    end

    target_vars = Any[]
    for target_key in target_keys
        target_key.kind == :variable || throw(ArgumentError(
            "OPF parameter targets must have kind=:variable; got $target_key"))
        haskey(ctx.objects, target_key) || throw(ArgumentError(
            "unknown OPF parameter target: $target_key"))
        target = ctx.objects[target_key]
        target isa JuMP.AbstractVariableRef || throw(ArgumentError(
            "OPF parameter target is not a scalar JuMP variable: $target_key"))
        JuMP.is_parameter(target) && throw(ArgumentError(
            "an OPF parameter cannot target another JuMP parameter: $target_key"))
        JuMP.owner_model(target) === ctx.model || throw(ArgumentError(
            "OPF parameter target belongs to a different JuMP model: $target_key"))
        push!(target_vars, target)
    end

    link_keys = [BMOPFTools.OpfModelKey(
        :constraint, :parameter_link, (key, target_key))
        for target_key in target_keys]
    for link_key in link_keys
        haskey(ctx.objects, link_key) && throw(ArgumentError(
            "OPF parameter-link object key already registered: $link_key"))
    end

    # All validation happens before the first mutation, so malformed bindings
    # cannot leave aliases, registry entries, or partial link constraints behind.
    links = Any[]
    for (link_key, target) in zip(link_keys, target_vars)
        link = JuMP.@constraint(ctx.model, target == scale * parameter)
        push!(links, link)
        BMOPFTools.register_opf_object!(ctx, link_key, link)
    end
    binding = BMOPFTools.OpfParameterBinding(
        key, parameter, target_keys, links, parameter_scope, alias_symbols,
        input_unit, working_unit, scale, owner)
    ctx.parameter_bindings[key] = binding
    ctx.objects[key] = parameter
    for alias in alias_symbols
        ctx.parameter_aliases[alias] = key
    end
    return _copy_parameter_binding(binding)
end

function BMOPFTools.opf_parameter_binding(ctx::OpfContext, identifier)
    key = _parameter_key(ctx, identifier)
    haskey(ctx.parameter_bindings, key) ||
        throw(KeyError("no OPF parameter binding registered for $key"))
    return _copy_parameter_binding(ctx.parameter_bindings[key])
end

BMOPFTools.opf_parameter(ctx::OpfContext, identifier) =
    BMOPFTools.opf_parameter_binding(ctx, identifier).parameter

function BMOPFTools.opf_parameter_bindings(ctx::OpfContext)
    return Dict(key => _copy_parameter_binding(binding)
                for (key, binding) in ctx.parameter_bindings)
end

function BMOPFTools.opf_coefficient_provider(
        ctx::OpfContext, key::BMOPFTools.OpfCoefficientKey)
    return get(ctx.build_spec.coefficient_providers, key, nothing)
end

function BMOPFTools.opf_coefficient(
        ctx::OpfContext, key::BMOPFTools.OpfCoefficientKey, default)
    provider = BMOPFTools.opf_coefficient_provider(ctx, key)
    provider === nothing && return default
    ctx.coefficient_usage[key] = get(ctx.coefficient_usage, key, 0) + 1
    value = provider.provide(ctx, key, default)
    value === nothing && throw(ArgumentError(
        "OPF coefficient provider '$(provider.owner)' returned nothing for $key"))
    return value
end

_native_coefficient(ctx::OpfContext, category::Symbol, family::Symbol,
                    component, field::Symbol, index, default) =
    BMOPFTools.opf_coefficient(ctx,
        BMOPFTools.OpfCoefficientKey(
            category, family, string(component), field, index), default)

BMOPFTools.opf_coefficient_providers(ctx::OpfContext) =
    copy(ctx.build_spec.coefficient_providers)

BMOPFTools.opf_coefficient_usage(ctx::OpfContext) = copy(ctx.coefficient_usage)

struct _KKTDiagnosticOwner end

BMOPFTools.opf_kkt_diagnostic(ctx::OpfContext) =
    get(ctx.extension_state, _KKTDiagnosticOwner, nothing)

function BMOPFTools.opf_checked_kkt_factorization(
        ctx::OpfContext; pivot_tolerance::Real=1e-10)
    tolerance = Float64(pivot_tolerance)
    isfinite(tolerance) && 0.0 <= tolerance < 1.0 || throw(ArgumentError(
        "pivot_tolerance must be finite and in [0, 1)"))
    return function checked_kkt_factorization(matrix, diffopt_model)
        dimension = size(matrix, 1)
        size(matrix, 2) == dimension || throw(BMOPFTools.OpfDifferentiationError(
            "KKT Jacobian is not square: size $(size(matrix))"))
        factorization = LinearAlgebra.lu(matrix; check=false)
        successful = try
            LinearAlgebra.issuccess(factorization)
        catch
            hasproperty(factorization, :status) && factorization.status == 0
        end
        pivots = try
            abs.(LinearAlgebra.diag(factorization.U))
        catch
            Float64[]
        end
        pivot_ratio = if isempty(pivots) || any(x -> !isfinite(x), pivots)
            nothing
        else
            largest = maximum(pivots; init=0.0)
            iszero(largest) ? 0.0 : minimum(pivots; init=largest) / largest
        end
        rejected = !successful || pivot_ratio === nothing ||
                   pivot_ratio <= tolerance
        message = if !successful
            "KKT LU factorization is singular"
        elseif pivot_ratio === nothing
            "KKT LU factorization produced unavailable or non-finite pivots"
        elseif rejected
            "KKT LU pivot ratio $(pivot_ratio) is at or below the rejection tolerance $(tolerance)"
        else
            "KKT LU factorization passed the pivot-ratio guard"
        end
        diagnostic = BMOPFTools.OpfKKTDiagnostic(
            rejected ? :rejected : :accepted, dimension, pivot_ratio,
            tolerance, message)
        ctx.extension_state[_KKTDiagnosticOwner] = diagnostic
        rejected && throw(BMOPFTools.OpfDifferentiationError(
            "$message; refusing an unqualified implicit derivative"))
        return factorization
    end
end

_activity_bound_scale(set::JuMP.MOI.LessThan) = abs(set.upper)
_activity_bound_scale(set::JuMP.MOI.GreaterThan) = abs(set.lower)
_activity_bound_scale(set::JuMP.MOI.Interval) =
    max(abs(set.lower), abs(set.upper))

function _constraint_activity(model; active_tolerance, transition_tolerance,
                              dual_tolerance)
    active = String[]
    near = String[]
    weak = String[]
    violated = String[]
    inactive_slacks = Float64[]
    unsupported = 0
    has_duals = try
        JuMP.has_duals(model)
    catch err
        _rethrow_fatal(err)
        false
    end
    objective_scale = has_duals ? _objective_magnitude(model) : 0.0
    for (F, S) in JuMP.list_of_constraint_types(model)
        (S <: JuMP.MOI.LessThan || S <: JuMP.MOI.GreaterThan ||
         S <: JuMP.MOI.Interval) || continue
        # A label is built only for a row that is reported. Formatting the type
        # names for every unnamed row dominated this scan on large models.
        prefix = nothing
        function label(constraint, ordinal)
            name = JuMP.name(constraint)
            isempty(name) || return name
            prefix === nothing && (prefix = "$(F) in $(S) #")
            return string(prefix, ordinal)
        end
        for (ordinal, constraint) in enumerate(JuMP.all_constraints(model, F, S))
            value = try
                JuMP.value(constraint)
            catch err
                _rethrow_fatal(err)
                unsupported += 1
                continue
            end
            set = JuMP.constraint_object(constraint).set
            slack = _slack(value, set)
            slack === nothing && continue
            scale = 1.0 + abs(value) + _activity_bound_scale(set)
            normalized_slack = slack / scale
            if normalized_slack < -active_tolerance
                push!(violated, label(constraint, ordinal))
            elseif abs(normalized_slack) <= active_tolerance
                push!(active, label(constraint, ordinal))
                if has_duals
                    multiplier = try
                        abs(JuMP.dual(constraint))
                    catch err
                        _rethrow_fatal(err)
                        NaN
                    end
                    # Dimensionless, so the classification is the same in
                    # every scaling mode (see `_multiplier_elasticity`).
                    elasticity = _multiplier_elasticity(constraint, multiplier,
                        value, set, objective_scale;
                        zero_row_tolerance=active_tolerance)
                    (isnan(elasticity) || elasticity <= dual_tolerance) &&
                        push!(weak, label(constraint, ordinal))
                end
            else
                push!(inactive_slacks, normalized_slack)
                normalized_slack <= transition_tolerance &&
                    push!(near, label(constraint, ordinal))
            end
        end
    end
    return sort!(active), sort!(near), sort!(weak), sort!(violated),
           isempty(inactive_slacks) ? nothing : minimum(inactive_slacks), unsupported
end

function BMOPFTools.opf_differentiability_report(
        ctx::OpfContext; active_tolerance::Real=1e-7,
        transition_tolerance::Real=1e-5, dual_tolerance::Real=1e-7)
    active_tol = Float64(active_tolerance)
    transition_tol = Float64(transition_tolerance)
    dual_tol = Float64(dual_tolerance)
    0.0 <= active_tol < transition_tol || throw(ArgumentError(
        "require 0 ≤ active_tolerance < transition_tolerance"))
    dual_tol >= 0.0 || throw(ArgumentError(
        "dual_tolerance must be non-negative"))
    status = JuMP.termination_status(ctx.model)
    successful = status in (
        JuMP.MOI.OPTIMAL, JuMP.MOI.LOCALLY_SOLVED,
        JuMP.MOI.ALMOST_OPTIMAL, JuMP.MOI.ALMOST_LOCALLY_SOLVED)
    discrete = sort!(String[
        JuMP.name(variable) for variable in JuMP.all_variables(ctx.model)
        if JuMP.is_binary(variable) || JuMP.is_integer(variable)
    ])
    inequality_count = 0
    for (F, S) in JuMP.list_of_constraint_types(ctx.model)
        if S <: JuMP.MOI.LessThan || S <: JuMP.MOI.GreaterThan ||
           S <: JuMP.MOI.Interval
            inequality_count += JuMP.num_constraints(ctx.model, F, S)
        end
    end
    coefficient_keys = _sort_by_key(collect(keys(ctx.build_spec.coefficient_providers)),
        key -> (string(key.category), string(key.family), key.component,
               string(key.field), repr(key.index)))
    unused = [key for key in coefficient_keys
              if get(ctx.coefficient_usage, key, 0) == 0]
    parameter_keys = _sort_by_key(collect(keys(ctx.parameter_bindings)),
        key -> (string(key.family), repr(key.index)))
    active, near, weak, violated, minimum_inactive_slack, activity_failures = successful ?
        _constraint_activity(ctx.model; active_tolerance=active_tol,
            transition_tolerance=transition_tol, dual_tolerance=dual_tol) :
        (String[], String[], String[], String[], nothing, 0)
    kkt_diagnostic = BMOPFTools.opf_kkt_diagnostic(ctx)
    annotations = [_copy_differentiability_annotation(
            ctx.differentiability_annotations[name])
        for name in sort!(collect(keys(ctx.differentiability_annotations)))]
    nonsmooth = [record for record in annotations
                 if record.kind == :nonsmooth_operator]
    branches = [record for record in annotations
                if record.kind == :dynamic_branch]
    unsupported = [record for record in annotations
                   if record.kind == :unsupported_parameter_location]
    qualifications = String[
        "The IVR-EN OPF is nonconvex; sensitivities describe the selected local primal-dual solution, not a certified global optimizer.",
        "This report does not certify KKT nonsingularity, LICQ, strict complementarity, or second-order sufficiency.",
    ]
    inequality_count > 0 && push!(qualifications,
        "The model has $inequality_count scalar inequality constraints; derivatives are local to the solved active set and should be checked near transitions.")
    any(op -> op isa BuiltinSoftplus, values(ctx.relu_ops)) &&
        push!(qualifications,
            "Smooth droop explicitly uses the native log1p/exp softplus encoding; verify its numerical range for the chosen scaling.")
    any(op -> op isa BuiltinSwish, values(ctx.relu_ops)) &&
        push!(qualifications,
            "Smooth droop uses the native logistic/Swish encoding; it is solver-specific and does not preserve the softplus surrogate's monotonicity, convexity, or one-sided error.")
    ctx.droop_encoding === :convex_hull &&
        haskey(ctx.vars, :droop_hull_evidence) &&
        push!(qualifications,
            "Volt-var/Volt-watt laws are relaxed to the convex hull of each curve over its voltage window: the solution may lie off the curves (see `droop_relaxation` in the result), and sensitivities are those of the relaxation.")
    ctx.droop_encoding === :complementarity &&
        any(op -> op.n_pairs > 0, _exact_hinge_emitters(ctx)) &&
        push!(qualifications,
            "Droop laws are exact: each hinge is a complementarity pair the solver resolves (see `droop_law_residual` in the result for the law's residual at the solution). Where a pair is biactive (a monitored voltage exactly at a knot) the multipliers are not unique, so duals and marginal prices are refused (see `result[\"complementarity\"]`).")
    ctx.droop_encoding === :quadratic_spline && !isempty(ctx.relu_ops) &&
        push!(qualifications,
            "Smooth droop uses the quadratic-spline encoding: it is once continuously differentiable, and its second derivative jumps where a monitored voltage crosses a transition-band edge, so derivatives there are one-sided.")
    ctx.droop_encoding === :cubic_spline && !isempty(ctx.relu_ops) &&
        push!(qualifications,
            "Smooth droop uses the cubic-spline encoding: it is twice continuously differentiable, so the Hessian, and the sensitivities computed from it, stay continuous where a monitored voltage crosses a transition-band edge; only the third derivative jumps there and at each breakpoint.")
    activity_failures > 0 && push!(qualifications,
        "$activity_failures inequality constraint(s) could not be evaluated by the active-set scan.")
    any(key -> key.category == :physics &&
               get(ctx.coefficient_usage, key, 0) > 0, coefficient_keys) &&
        push!(qualifications,
            "Parameterized physics coefficients can change matrix rank, passivity, and conditioning; this report does not certify those properties after an update.")
    !isempty(discrete) && push!(qualifications,
        "Discrete variables are present and are not supported by smooth implicit differentiation.")
    !isempty(unused) && push!(qualifications,
        "$(length(unused)) registered coefficient provider(s) were not consumed; check semantic keys and device ownership.")
    !isempty(near) && push!(qualifications,
        "$(length(near)) inactive inequality constraint(s) are within the active-set transition tolerance; derivatives may be discontinuous under small perturbations.")
    !isempty(weak) && push!(qualifications,
        "$(length(weak)) active inequality constraint(s) have zero, unavailable, or small multipliers; strict complementarity is not supported by the observed solution.")
    !isempty(violated) && push!(qualifications,
        "$(length(violated)) inequality constraint(s) exceed the normalized primal-feasibility tolerance.")
    for (records, label) in ((nonsmooth, "nonsmooth operator"),
                             (branches, "parameter-dependent construction branch"),
                             (unsupported, "unsupported parameter location"))
        isempty(records) && continue
        blocking_count = count(record -> record.blocking, records)
        suffix = blocking_count == 0 ?
            "All are disclosed as nonblocking by their owners." :
            "$blocking_count are marked blocking."
        push!(qualifications,
            "$(length(records)) explicitly declared $label annotation(s). " *
            suffix)
    end
    kkt_diagnostic !== nothing && kkt_diagnostic.status == :rejected &&
        push!(qualifications, kkt_diagnostic.message)
    ctx.lifecycle[] == :kcl_finalized || push!(qualifications,
        "KCL construction is not finalized.")
    successful || push!(qualifications,
        "The model does not have a successful termination status; do not report an unqualified gradient.")
    ready = ctx.lifecycle[] == :kcl_finalized && successful &&
            isempty(discrete) && isempty(unused) && isempty(near) &&
            isempty(weak) && isempty(violated) && activity_failures == 0 &&
            !any(record -> record.blocking, annotations) &&
            (kkt_diagnostic === nothing || kkt_diagnostic.status == :accepted)
    return BMOPFTools.OpfDifferentiabilityReport(
        ready, ctx.lifecycle[], string(status), parameter_keys,
        coefficient_keys, unused, discrete,
        inequality_count, active, near, weak, violated,
        nonsmooth, branches, unsupported,
        minimum_inactive_slack, kkt_diagnostic, qualifications)
end

function _rethrow_fatal(err)
    err isa InterruptException && throw(err)
    err isa StackOverflowError && throw(err)
    err isa OutOfMemoryError && throw(err)
    return nothing
end

function _safe_provenance(f::Function)
    try
        return f()
    catch err
        _rethrow_fatal(err)
        return nothing
    end
end

function _constraint_residual_summary(model)
    JuMP.result_count(model) > 0 || return Dict{String,Any}(
        "evaluated_constraints" => 0,
        "unsupported_constraints" => 0,
        "max_primal_violation" => nothing,
        "max_normalized_primal_violation" => nothing,
        "max_complementarity_product" => nothing,
    )
    evaluated = 0
    unsupported = 0
    max_violation = 0.0
    max_normalized = 0.0
    complementarity = Float64[]
    has_duals = try
        JuMP.has_duals(model)
    catch err
        _rethrow_fatal(err)
        false
    end
    for (F, S) in JuMP.list_of_constraint_types(model)
        for constraint in JuMP.all_constraints(model, F, S)
            value = try
                JuMP.value(constraint)
            catch err
                _rethrow_fatal(err)
                unsupported += 1
                continue
            end
            set = JuMP.constraint_object(constraint).set
            violation = try
                Float64(JuMP.MOI.Utilities.distance_to_set(value, set))
            catch err
                _rethrow_fatal(err)
                unsupported += 1
                continue
            end
            evaluated += 1
            max_violation = max(max_violation, violation)
            value_scale = try
                LinearAlgebra.norm(value)
            catch err
                _rethrow_fatal(err)
                abs(value)
            end
            max_normalized = max(max_normalized, violation / (1.0 + value_scale))
            if has_duals && (set isa JuMP.MOI.LessThan ||
                             set isa JuMP.MOI.GreaterThan ||
                             set isa JuMP.MOI.Interval)
                slack = _slack(value, set)
                multiplier = try
                    abs(JuMP.dual(constraint))
                catch err
                    _rethrow_fatal(err)
                    nothing
                end
                if slack !== nothing && multiplier !== nothing &&
                   isfinite(slack) && isfinite(multiplier)
                    push!(complementarity, abs(slack * multiplier))
                end
            end
        end
    end
    return Dict{String,Any}(
        "evaluated_constraints" => evaluated,
        "unsupported_constraints" => unsupported,
        "max_primal_violation" => evaluated == 0 ? nothing : max_violation,
        "max_normalized_primal_violation" =>
            evaluated == 0 ? nothing : max_normalized,
        "max_complementarity_product" =>
            isempty(complementarity) ? nothing : maximum(complementarity),
    )
end

_model_key_record(key::BMOPFTools.OpfModelKey) = Dict{String,Any}(
    "kind" => string(key.kind), "family" => string(key.family),
    "index" => repr(key.index))

_coefficient_key_record(key::BMOPFTools.OpfCoefficientKey) = Dict{String,Any}(
    "category" => string(key.category), "family" => string(key.family),
    "component" => key.component, "field" => string(key.field),
    "index" => repr(key.index))

function BMOPFTools.opf_research_provenance(
        ctx::OpfContext; active_tolerance::Real=1e-7,
        transition_tolerance::Real=1e-5, dual_tolerance::Real=1e-7)
    model = ctx.model
    report = BMOPFTools.opf_differentiability_report(ctx;
        active_tolerance, transition_tolerance, dual_tolerance)
    manifest = ctx.manifest

    parameter_records = Dict{String,Any}[]
    for key in _sort_by_key(collect(keys(ctx.parameter_bindings)),
                     key -> (string(key.family), repr(key.index)))
        binding = ctx.parameter_bindings[key]
        push!(parameter_records, Dict{String,Any}(
            "key" => _model_key_record(key),
            "scope" => Dict{String,Any}(
                "kind" => string(binding.scope.kind),
                "id" => binding.scope.id === nothing ? nothing :
                        repr(binding.scope.id)),
            "aliases" => string.(binding.aliases),
            "input_unit" => string(binding.input_unit),
            "working_unit" => string(binding.working_unit),
            "to_working_scale" => binding.to_working_scale,
            "owner" => string(binding.owner),
            "value" => _safe_provenance(
                () -> Float64(JuMP.parameter_value(binding.parameter))),
            "targets" => [_model_key_record(target) for target in binding.targets],
        ))
    end

    coefficient_records = Dict{String,Any}[]
    for key in _sort_by_key(collect(keys(ctx.build_spec.coefficient_providers)),
                     key -> (string(key.category), string(key.family),
                         key.component, string(key.field), repr(key.index)))
        provider = ctx.build_spec.coefficient_providers[key]
        push!(coefficient_records, Dict{String,Any}(
            "key" => _coefficient_key_record(key),
            "owner" => string(provider.owner),
            "usage_count" => get(ctx.coefficient_usage, key, 0),
        ))
    end

    owner_records = Dict{String,Any}[
        Dict("component" => repr(component), "owner" => string(owner))
        for (component, owner) in sort!(collect(manifest.component_owners);
                                       by=entry -> repr(first(entry)))]
    initialized = count(variable ->
        _safe_provenance(() -> JuMP.start_value(variable)) !== nothing,
        JuMP.all_variables(model))
    objective = _safe_provenance(() -> Float64(JuMP.objective_value(model)))
    objective !== nothing && !isfinite(objective) && (objective = nothing)
    kkt = report.kkt_diagnostic
    regularization_records = [_regularization_record(ctx.regularizations[name])
        for name in sort!(collect(keys(ctx.regularizations)))]
    annotation_records = [_differentiability_annotation_record(
            ctx.differentiability_annotations[name])
        for name in sort!(collect(keys(ctx.differentiability_annotations)))]
    object_keys = _sort_by_key(collect(keys(ctx.objects)),
        key -> (string(key.kind), string(key.family), repr(key.index)))
    type_names = IdDict{Any,String}()   # printing a type is slow; few are distinct
    reference_counts = Dict{String,Any}()
    reference_records = Dict{String,Any}[]
    objective_records = Dict{String,Any}[]
    for key in object_keys
        kind = string(key.kind)
        type = typeof(ctx.objects[key])
        reference_counts[kind] = get(reference_counts, kind, 0) + 1
        push!(reference_records, Dict{String,Any}(
            "key" => _model_key_record(key),
            "object_type" => get!(() -> string(type), type_names, type),
        ))
        if key.kind == :objective
            value = _safe_provenance(() ->
                Float64(BMOPFTools.opf_primal(ctx, key)))
            value !== nothing && !isfinite(value) && (value = nothing)
            push!(objective_records, Dict{String,Any}(
                "key" => _model_key_record(key), "value" => value))
        end
    end
    semantic_blocks = BMOPFTools.opf_semantic_blocks(ctx)
    semantic_block_records = Dict{String,Any}[
        Dict{String,Any}(
            "id" => block.id,
            "kind" => string(block.kind),
            "members" => [_model_key_record(member) for member in block.members],
            "components" => string.(block.components),
            "quantity" => string(block.quantity),
            "physical_unit" => string(block.physical_unit),
            "set_contract" => string(block.set_contract),
            "model_to_canonical" => [collect(row) for row in eachrow(
                block.model_to_canonical)],
            "reference_physical_scale" => block.reference_physical_scale,
            "reference_scale_source" => block.reference_scale_source,
            "owner" => string(block.owner),
            "metadata" => copy(block.metadata),
        ) for block in semantic_blocks
    ]
    semantic_block_counts = Dict{String,Int}()
    for block in semantic_blocks
        kind = string(block.kind)
        semantic_block_counts[kind] = get(semantic_block_counts, kind, 0) + 1
    end

    return Dict{String,Any}(
        "schema" => "BMOPFTools.opf_research_provenance/v1",
        "hashes" => BMOPFTools.opf_research_hashes(ctx),
        "software" => Dict{String,Any}(
            "julia" => string(VERSION),
            "BMOPFTools" => string(Base.pkgversion(BMOPFTools)),
            "JuMP" => string(Base.pkgversion(JuMP)),
            # Version of the solver package actually in use, keyed by the
            # solver's own name (Ipopt, MadNLP, Gurobi, ...). Reporting a
            # fixed "Ipopt" key here attributed an Ipopt version to solves
            # done with another backend whenever Ipopt merely happened to be
            # loaded, and recorded nothing at all otherwise. The package is
            # found through `_SOLVER_PACKAGE_NAMES` where the solver's name
            # differs from its package's (POUNCE / Pounce).
            "solver_package" => let name = _safe_provenance(
                    () -> JuMP.solver_name(model))
                mod = name === nothing ? nothing : _solver_package_module(name)
                version = mod === nothing ? nothing :
                    _safe_provenance(() -> Base.pkgversion(mod))
                mod === nothing ? nothing : Dict{String,Any}(
                    "name" => name,
                    "version" => version === nothing ? nothing : string(version))
            end,
        ),
        "formulation" => Dict{String,Any}(
            "problem" => string(manifest.problem),
            "formulation" => string(manifest.formulation),
            "per_unit" => manifest.per_unit,
            "s_base" => manifest.s_base,
            "scaling_policy" => BMOPFTools.opf_scaling_policy_data(
                BMOPFTools.opf_scaling_policy(ctx)),
            "lifecycle" => string(ctx.lifecycle[]),
            "completed_stages" => string.(manifest.stages),
            "component_owners" => owner_records,
        ),
        "solver" => Dict{String,Any}(
            "name" => _safe_provenance(() -> JuMP.solver_name(model)),
            "version" => _safe_provenance(() ->
                JuMP.MOI.get(JuMP.backend(model), JuMP.MOI.SolverVersion())),
            "termination_status" => string(JuMP.termination_status(model)),
            "raw_status" => _safe_provenance(() -> JuMP.raw_status(model)),
            "primal_status" => string(JuMP.primal_status(model)),
            "dual_status" => string(JuMP.dual_status(model)),
            "result_count" => JuMP.result_count(model),
            "solve_time_s" => _safe_provenance(() -> JuMP.solve_time(model)),
            "barrier_iterations" => _safe_provenance(() -> Int(
                JuMP.MOI.get(model, JuMP.MOI.BarrierIterations()))),
            "objective_value" => objective,
        ),
        "model" => Dict{String,Any}(
            "variables" => JuMP.num_variables(model),
            "constraints" => sum(JuMP.num_constraints(model, F, S)
                for (F, S) in JuMP.list_of_constraint_types(model)),
            "initialized_variables" => initialized,
            "residuals" => _constraint_residual_summary(model),
        ),
        "semantic_references" => Dict{String,Any}(
            "counts_by_kind" => reference_counts,
            "objects" => reference_records,
            "objective_terms" => objective_records,
            "semantic_block_counts_by_kind" => semantic_block_counts,
            "semantic_blocks" => semantic_block_records,
        ),
        "smoothing" => Dict{String,Any}(
            "volt_var_watt_relative_epsilon" =>
                ctx.softplus === :complementarity ? nothing : ctx.relu_eps,
            "softplus_mode" => string(_spline_encoding(ctx.softplus) !== nothing ?
                (ctx.softplus in (:spline_builtin, :cubic_builtin) ?
                    :builtin : :user_defined) :
                ctx.softplus in (:hull, :complementarity) ? :not_used : ctx.softplus),
            "droop_encoding" => string(ctx.droop_encoding),
            "droop_pruning" => ctx.droop_pruning,
            "droop_compilation" => _droop_compilation_summary(ctx),
            "registered_softplus_operators" =>
                count(op -> !(op isa ComplementarityHinge), values(ctx.relu_ops)),
            # One emitter may be cached under several smoothing widths.
            "complementarity_pairs" => sum((op.n_pairs for op in _exact_hinge_emitters(ctx));
                                           init=0),
            "epigraph_hinges" => sum((op.n_epigraph for op in _exact_hinge_emitters(ctx));
                                     init=0),
            "uses_builtin_softplus" =>
                any(op -> op isa BuiltinSoftplus, values(ctx.relu_ops)),
            "uses_native_logistic" =>
                any(op -> op isa BuiltinSwish, values(ctx.relu_ops)),
        ),
        "parameters" => parameter_records,
        "coefficient_providers" => coefficient_records,
        "regularizations" => regularization_records,
        "differentiability_annotations" => annotation_records,
        "differentiability" => Dict{String,Any}(
            "ready" => report.ready,
            "active_tolerance" => Float64(active_tolerance),
            "transition_tolerance" => Float64(transition_tolerance),
            "dual_tolerance" => Float64(dual_tolerance),
            "active_constraints" => copy(report.active_constraints),
            "near_active_constraints" => copy(report.near_active_constraints),
            "weakly_active_constraints" =>
                copy(report.weakly_active_constraints),
            "violated_constraints" => copy(report.violated_constraints),
            "nonsmooth_operators" =>
                string.(getfield.(report.nonsmooth_operators, :name)),
            "dynamic_branches" =>
                string.(getfield.(report.dynamic_branches, :name)),
            "unsupported_parameter_locations" => string.(getfield.(
                report.unsupported_parameter_locations, :name)),
            "minimum_inactive_slack" => report.minimum_inactive_slack,
            "qualifications" => copy(report.qualifications),
            "kkt" => kkt === nothing ? nothing : Dict{String,Any}(
                "status" => string(kkt.status),
                "dimension" => kkt.dimension,
                "pivot_ratio" => kkt.pivot_ratio,
                "tolerance" => kkt.tolerance,
                "message" => kkt.message,
            ),
        ),
    )
end

function BMOPFTools.extension_state!(ctx::OpfContext, owner,
                                     init::Function=() -> Dict{Symbol,Any}())
    return get!(init, ctx.extension_state, owner)
end

# Support Julia's `do` syntax: `extension_state!(ctx, owner) do ... end` passes
# the anonymous function as the first positional argument.
BMOPFTools.extension_state!(init::Function, ctx::OpfContext, owner) =
    BMOPFTools.extension_state!(ctx, owner, init)

function BMOPFTools.register_opf_result_extractor!(ctx::OpfContext,
                                                   owner::Symbol,
                                                   extract!::Function;
                                                   replace::Bool=false)
    if haskey(ctx.result_extractors, owner) && !replace
        throw(ArgumentError("OPF result extractor already registered by '$owner'"))
    end
    ctx.result_extractors[owner] = extract!
    return extract!
end

function _run_result_extractors!(ctx::OpfContext, result::Dict{String,Any})
    for owner in sort!(collect(keys(ctx.result_extractors)))
        ctx.result_extractors[owner](ctx, result)
    end
    return result
end

function BMOPFTools.add_terminal_injection!(ctx::OpfContext,
                                            bus::AbstractString,
                                            terminal::AbstractString,
                                            cr, ci)
    ctx.lifecycle[] == :building || throw(ArgumentError(
        "terminal injections may only be added while the OPF context is " *
        "building; current lifecycle is $(ctx.lifecycle[])"))
    bid = String(bus); tid = String(terminal)
    haskey(ctx.bus_terminals, bid) ||
        throw(ArgumentError("unknown OPF bus '$bid'"))
    tid in ctx.bus_terminals[bid] || throw(ArgumentError(
        "unknown terminal '$tid' on OPF bus '$bid'"))
    _kcl_add!(ctx.kcl_r, ctx.kcl_i, bid, tid, cr, ci)
    return ctx
end

function _register_native_variables!(ctx::OpfContext)
    for (family, collection) in ctx.vars
        if collection isa AbstractDict
            for (index, object) in collection
                key = BMOPFTools.OpfModelKey(:variable, Symbol(family), index)
                BMOPFTools.register_opf_object!(ctx, key, object)
            end
        else
            key = BMOPFTools.OpfModelKey(:variable, Symbol(family))
            BMOPFTools.register_opf_object!(ctx, key, collection)
        end
    end
    return ctx
end

function _register_native_variable_bounds!(ctx::OpfContext)
    # Bound/fix references may be represented by scalar, quadratic, or other
    # MOI constraint-function types depending on the variable's native bounds.
    # Keep a typed identity key rather than forcing every index into the
    # VariableIndex specialization.
    constraint_identity(cref) = begin
        index = JuMP.index(cref)
        (typeof(index), Int(index.value))
    end
    registered = Set{Tuple{DataType,Int}}()
    for object in values(ctx.objects)
        object isa JuMP.ConstraintRef || continue
        push!(registered, constraint_identity(object))
    end
    for (family, collection) in ctx.vars
        collection isa AbstractDict || continue
        for (index, object) in collection
            object isa JuMP.VariableRef || continue
            if JuMP.is_fixed(object)
                fixed_family = if family == :vr && index in ctx.grounded
                    :ground_voltage_real
                elseif family == :vi && index in ctx.grounded
                    :ground_voltage_imag
                else
                    Symbol("$(family)_fixed")
                end
                cref = JuMP.FixRef(object)
                if !(constraint_identity(cref) in registered)
                    BMOPFTools.register_opf_constraint!(ctx, fixed_family, index, cref)
                    push!(registered, constraint_identity(cref))
                end
                continue
            end
            if JuMP.has_lower_bound(object)
                cref = JuMP.LowerBoundRef(object)
                if !(constraint_identity(cref) in registered)
                    BMOPFTools.register_opf_constraint!(ctx,
                        Symbol("$(family)_lower_bound"), index, cref)
                    push!(registered, constraint_identity(cref))
                end
            end
            if JuMP.has_upper_bound(object)
                cref = JuMP.UpperBoundRef(object)
                if !(constraint_identity(cref) in registered)
                    BMOPFTools.register_opf_constraint!(ctx,
                        Symbol("$(family)_upper_bound"), index, cref)
                    push!(registered, constraint_identity(cref))
                end
            end
        end
    end
    return ctx
end

"""
Register auxiliaries created while device constraints are built: transformer
coil powers (`:s_coil_xf`, keyed as `transformer_coil_p/q` or `nwind_coil_p/q`)
and any variable a builder adds to a `ctx.vars` family after the context was
created, such as the free wye-delta tap reciprocal `:inv_neff`. Idempotent.
"""
function _register_dynamic_auxiliary_variables!(ctx::OpfContext)
    for (family, collection) in ctx.vars
        family === :s_coil_xf && continue
        collection isa AbstractDict || continue
        for (index, object) in collection
            object isa JuMP.VariableRef || continue
            key = BMOPFTools.OpfModelKey(:variable, Symbol(family), index)
            haskey(ctx.objects, key) || BMOPFTools.register_opf_object!(ctx, key, object)
        end
    end
    ledger = get(ctx.vars, :s_coil_xf, nothing)
    ledger isa AbstractDict || return ctx
    for (index, entry) in ledger
        entry isa Tuple && length(entry) >= 2 || continue
        p_variable, q_variable = entry[1], entry[2]
        p_variable isa JuMP.VariableRef || continue
        q_variable isa JuMP.VariableRef || continue
        is_nwinding = index isa Tuple && length(index) >= 2 && index[2] isa Integer
        p_family = is_nwinding ? :nwind_coil_p : :transformer_coil_p
        q_family = is_nwinding ? :nwind_coil_q : :transformer_coil_q
        for (family, variable) in ((p_family, p_variable), (q_family, q_variable))
            key = BMOPFTools.OpfModelKey(:variable, family, index)
            haskey(ctx.objects, key) || BMOPFTools.register_opf_object!(ctx, key, variable)
        end
    end
    return ctx
end

# Fresh per-device injection ledger. Keyed block ("line"/"switch"/"transformer")
# → device id → Vector of (bus, terminal, cr_expr, ci_expr) injected into bus.
_new_branch_ledger() = Dict{String,Any}(
    "line" => Dict{String,Any}(),
    "switch" => Dict{String,Any}(),
    "transformer" => Dict{String,Any}())

# Record one terminal injection for a two-port device into the ledger. `entry`
# is the (block, id) pair identifying the device; nothing disables recording.
function _ledger_add!(branch_inj, entry, bus, terminal, cr_expr, ci_expr)
    branch_inj === nothing && return
    entry === nothing && return
    block, id = entry
    dev = get!(get!(branch_inj, block, Dict{String,Any}()), id, Vector{Any}())
    push!(dev, (bus, terminal, cr_expr, ci_expr))
    return
end

"""
    _add_device_constraints!(ctx)

Add the constraints shared by *every* problem formulation: the voltage source,
all branch/transformer/shunt couplings, and the load/generator/IBR power
equations, each contributing to the KCL accumulators. Voltage and bus-limit
bounds are NOT added here — a build recipe adds them explicitly so that an
unbounded formulation (e.g. power flow) can omit them.
"""
function _add_device_constraints!(ctx::OpfContext)
    _validate_build_spec(ctx)
    _validate_native_transformers(ctx.net)
    for family in _DEVICE_FAMILY_ORDER
        # After the sources, which fix their terminal voltages, and before the
        # ideal elements that can close a loop with a bond.
        family == :line &&
            _record_regulator_bonds!(ctx.model, ctx.net, ctx.vars, ctx.grounded)
        _build_device_family!(ctx, family)
    end
    _check_ideal_ratio_rows!(ctx.model)
    return ctx
end

const _DEVICE_FAMILY_ORDER = (
    :voltage_source, :line, :switch, :transformer, :shunt, :capacitor,
    :load, :generator, :dc_network, :ibr, :grounding,
)

const _FLAT_DEVICE_COLLECTION = Dict{Symbol,String}(
    :voltage_source => "voltage_source",
    :line => "line",
    :switch => "switch",
    :shunt => "shunt",
    :capacitor => "capacitor",
    :load => "load",
    :generator => "generator",
    :ibr => "ibr",
)

const _MIXED_DEVICE_FAMILIES =
    setdiff(Set(keys(_FLAT_DEVICE_COLLECTION)), Set((:line,)))

const _UNSUPPORTED_FAMILY_REPLACEMENTS = Set((
    :line, :transformer, :dc_network,
))

const _SUPPORTED_FAMILY_REPLACEMENTS =
    setdiff(Set(_DEVICE_FAMILY_ORDER), _UNSUPPORTED_FAMILY_REPLACEMENTS)

function _family_ids(ctx::OpfContext, family::Symbol)
    if haskey(_FLAT_DEVICE_COLLECTION, family)
        collection = get(ctx.net, _FLAT_DEVICE_COLLECTION[family], Dict())
        return sort!(String[string(id) for id in keys(collection)])
    elseif family == :transformer
        ids = String[]
        for subtype in BMOPFTools.TRANSFORMER_SUBTYPES
            append!(ids, string.(keys(get(get(ctx.net, "transformer", Dict()),
                                         subtype, Dict()))))
        end
        return sort!(unique!(ids))
    elseif family == :dc_network
        ids = String[]
        for collection in ("dc_bus", "dc_branch", "dc_load", "dc_voltage_source")
            append!(ids, ["$collection/$(id)" for id in keys(get(ctx.net, collection, Dict()))])
        end
        return sort!(ids)
    elseif family == :grounding
        return sort!(["$bus/$terminal" for (bus, terminal) in ctx.grounded])
    end
    return String[]
end

function _validate_build_spec(ctx::OpfContext)
    spec = ctx.build_spec
    for family in keys(spec.family_builders)
        family in _UNSUPPORTED_FAMILY_REPLACEMENTS && throw(ArgumentError(
            "custom whole-family :$family ownership is not supported until " *
            "its native coupling and result-ledger seams are public; " *
            "replacement would otherwise produce incomplete physics or " *
            "silently incomplete flow/loss results"))
        family in _SUPPORTED_FAMILY_REPLACEMENTS || throw(ArgumentError(
            "unsupported OPF device-builder family '$family'; supported " *
            "families are $(sort!(collect(_SUPPORTED_FAMILY_REPLACEMENTS)))"))
    end
    for ((family, id), _) in spec.component_builders
        family == :line && throw(ArgumentError(
            "custom per-component :line ownership is not supported until its " *
            "native branch result-ledger seam is public; omit the line from " *
            "the network and re-stamp its physics through model_hook! instead"))
        family in _MIXED_DEVICE_FAMILIES || throw(ArgumentError(
            "per-component OPF builders are not supported for family '$family'"))
        ids = _family_ids(ctx, family)
        id in ids || throw(ArgumentError(
            "unknown component '$id' for OPF device family '$family'"))
    end
    if haskey(spec.family_builders, :ibr)
        coupled = sort!([id for (id, inv) in get(ctx.net, "ibr", Dict())
                         if inv isa Dict &&
                            (haskey(inv, "dc_bus") ||
                             get(inv, "dc_link_coupled", false) == true)])
        isempty(coupled) || throw(ArgumentError(
            "custom whole-family :ibr ownership is not supported when IBRs " *
            "have native DC coupling ($(join(coupled, ", "))); replacing the " *
            "IBR builder would otherwise remove converter/DC balance physics"))
    end
    for ((family, id), _) in spec.component_builders
        family == :ibr || continue
        inv = get(get(ctx.net, "ibr", Dict()), id, nothing)
        inv isa Dict || continue
        if haskey(inv, "dc_bus") || get(inv, "dc_link_coupled", false) == true
            throw(ArgumentError(
                "custom :ibr ownership for '$id' is not supported because the " *
                "IBR has native DC coupling; replacing it would otherwise " *
                "remove converter/DC balance physics"))
        end
    end
    return ctx
end

function _with_flat_device_subset(action::Function, ctx::OpfContext,
                                  family::Symbol, ids::Vector{String})
    collection_name = _FLAT_DEVICE_COLLECTION[family]
    original = get(ctx.net, collection_name, Dict())
    subset = Dict{String,Any}(id => original[id] for id in ids)
    ctx.net[collection_name] = subset
    try
        return action()
    finally
        ctx.net[collection_name] = original
    end
end

function _build_device_family!(ctx::OpfContext, family::Symbol)
    ids = _family_ids(ctx, family)
    spec = ctx.build_spec
    if haskey(spec.family_builders, family)
        builder = spec.family_builders[family]
        builder.build!(ctx, ids)
        ctx.manifest.component_owners[family] = builder.owner
        return ctx
    end

    assignments = Dict(id => spec.component_builders[(family, id)]
                       for id in ids
                       if haskey(spec.component_builders, (family, id)))
    native_ids = [id for id in ids if !haskey(assignments, id)]
    if isempty(assignments)
        _native_device_family!(ctx, family, ids)
        isempty(ids) || (ctx.manifest.component_owners[family] = :BMOPFTools)
        return ctx
    end

    isempty(native_ids) || _native_device_family!(ctx, family, native_ids)
    for id in native_ids
        ctx.manifest.component_owners[(family, id)] = :BMOPFTools
    end
    for id in sort!(collect(keys(assignments)))
        builder = assignments[id]
        builder.build!(ctx, String[id])
        ctx.manifest.component_owners[(family, id)] = builder.owner
    end
    return ctx
end

function _native_device_family!(ctx::OpfContext, family::Symbol,
                                ids::Vector{String})
    model = ctx.model; net = ctx.net; vars = ctx.vars
    kcl_r = ctx.kcl_r; kcl_i = ctx.kcl_i
    isempty(ids) && family != :grounding && return ctx
    coefficient = isempty(ctx.build_spec.coefficient_providers) ? nothing :
        ((args...) -> _native_coefficient(ctx, args...))
    parameterized_profiles = Set{String}(
        key.component for key in keys(ctx.build_spec.coefficient_providers)
        if key.category == :controller && key.family == :control_profile)
    if haskey(_FLAT_DEVICE_COLLECTION, family)
        collection = get(net, _FLAT_DEVICE_COLLECTION[family], Dict())
        for id in ids
            _validate_magnitude_fields(collection[id], "$family '$id'")
        end
    end
    action = if family == :voltage_source
        () -> _add_source_constraints!(model, net, vars, kcl_r, kcl_i;
                                       constraint_context=ctx)
    elseif family == :line
        () -> begin
            _add_line_constraints!(model, net, vars, kcl_r, kcl_i;
                                   grounded=ctx.grounded,
                                   branch_inj=ctx.branch_inj,
                                   coefficient=coefficient,
                                   constraint_context=ctx)
            _add_line_angle_constraints!(model, net, vars;
                                         constraint_context=ctx)
        end
    elseif family == :switch
        () -> _add_switch_constraints!(model, net, vars, kcl_r, kcl_i;
                                       constraint_context=ctx)
    elseif family == :transformer
        () -> begin
            _add_transformer_constraints!(model, net, vars, kcl_r, kcl_i;
                                          grounded=ctx.grounded,
                                          branch_inj=ctx.branch_inj,
                                          constraint_context=ctx)
            _add_nwinding_constraints!(model, net, vars, kcl_r, kcl_i;
                                       branch_inj=ctx.branch_inj,
                                       constraint_context=ctx)
        end
    elseif family == :shunt
        () -> _add_shunt_constraints!(net, vars, kcl_r, kcl_i; branch_inj=ctx.branch_inj)
    elseif family == :capacitor
        () -> _add_capacitor_constraints!(net, vars, kcl_r, kcl_i)
    elseif family == :load
        () -> _add_load_constraints!(model, net, vars, kcl_r, kcl_i;
                                     coefficient=coefficient,
                                     constraint_context=ctx)
    elseif family == :generator
        () -> _add_generator_constraints!(model, net, vars, kcl_r, kcl_i;
            coefficient=coefficient, constraint_context=ctx)
    elseif family == :dc_network
        () -> _add_dc_network_constraints!(model, net, vars;
                                            constraint_context=ctx)
    elseif family == :ibr
        () -> _add_ibr_constraints!(ctx, kcl_r, kcl_i;
                                    parameterized_profiles=parameterized_profiles,
                                    coefficient=coefficient)
    elseif family == :grounding
        () -> _add_ground_injections!(vars, kcl_r, kcl_i,
                                      ctx.bus_terminals, ctx.grounded)
    else
        throw(ArgumentError("unsupported native OPF device family '$family'"))
    end
    if family in _MIXED_DEVICE_FAMILIES
        _with_flat_device_subset(action, ctx, family, ids)
    else
        action()
    end
    return ctx
end

"""
    _add_ground_injections!(vars, kcl_r, kcl_i, bus_terminals, grounded)

Inject the free ground current `cr_gnd`/`ci_gnd` into the KCL accumulator at every
perfectly grounded terminal (current flowing from earth into the node). The
terminal voltage is fixed to 0; this current is what the solid ground sinks or
sources, giving KCL the degree of freedom to balance the branch currents arriving
at a grounded node — the physical earth-return path.
"""
function _add_ground_injections!(vars, kcl_r, kcl_i, bus_terminals, grounded)
    cr_gnd = vars[:cr_gnd]; ci_gnd = vars[:ci_gnd]
    for (bid, t) in _ordered_terminals(bus_terminals, grounded)
        _kcl_add!(kcl_r, kcl_i, bid, t, cr_gnd[(bid,t)], ci_gnd[(bid,t)])
    end
end

"""
    _add_voltage_and_bus_bounds!(ctx)

Add the hard operational voltage bounds and bus-limit constraints. Shared by
`solve_opf` and `solve_feasibility_opf` (both carry the same non-KCL hard
constraints); the power-flow recipe does not call this.
"""
function _add_voltage_and_bus_bounds!(ctx::OpfContext)
    _add_voltage_bounds!(ctx.model, ctx.net, ctx.bus_terminals, ctx.grounded, ctx.vars;
                         constraint_context=ctx)
    _add_bus_limit_constraints!(ctx.model, ctx.net, ctx.bus_terminals, ctx.grounded, ctx.vars;
                                constraint_context=ctx)
end

function _silence_if_supported!(model, verbose::Bool)
    # JuMP-compatible optimizers need not implement MOI.Silent.
    if !verbose && JuMP.MOI.supports(JuMP.backend(model), JuMP.MOI.Silent())
        JuMP.set_silent(model)
    end
    return model
end

# Ipopt's `constr_viol_tol` for a per-unit solve (issue #561). Ipopt's
# default, 1e-4, is absolute and is measured in model coordinates: in per unit
# at the default 1 MVA base it is 100 W on a power-balance row, and on a KCL
# row 1e-4 of the bus current base (about 0.4 A at 230 V). On a square problem
# (as many equality constraints as free variables) whose iteration stalls,
# Ipopt stops in restoration once the violation is below `constr_viol_tol`,
# returns Feasible_Point_Found, and Ipopt.jl reports LOCALLY_SOLVED. Two cases
# measured before this default applied to every solve:
#
# - `solve_pf`: a constant-power load up to 100 W beyond the voltage-collapse
#   limit of its feeder, which has no power-flow solution, was reported solved
#   with that power missing.
# - `solve_opf`: an OPF is square too once its limits pin every decision. A
#   center-tap transformer whose HV current limit sits 1 % below the current
#   its fixed loads draw (no feasible point; the SI solve reports
#   LOCALLY_INFEASIBLE) was reported solved in classic, consistent and
#   zone-local per unit, even with `tol = 1e-10`, at a point that violates KCL
#   by 1.55 A at an LV terminal (test/opf_per_unit_tolerance_tests.jl).
#
# 1e-8 equals Ipopt's default `tol` and is 0.01 W at a 1 MVA base. On the
# OpenDSS comparison decks it changes no iteration count or status of a
# solvable power flow, and it turns the beyond-collapse power flows into
# LOCALLY_INFEASIBLE down to an excess of 1 W. The tolerance is still in model
# coordinates, so its physical size scales with the power base (10 W at
# 1 GVA) and, under a zone-local policy, differs between zones. It does not
# replace a physical-residual check (`profile_solution`). SI solves are left
# at Ipopt's default: there 1e-4 is in watts and amperes.
const _PER_UNIT_CONSTR_VIOL_TOL = 1e-8

# Set before the caller's `solver_options`, which therefore override it.
# Set for solvers with Ipopt's option vocabulary (`_IPOPT_OPTION_SOLVERS`, or
# a wrapper forwarding raw options to Ipopt); skipped with a warning for any
# other optimizer instead of erroring on an unsupported attribute.
function _configure_per_unit_constr_viol!(model, caller::AbstractString)
    if _ipopt_options_reach_solver(model)
        JuMP.set_optimizer_attribute(model, "constr_viol_tol",
                                     _PER_UNIT_CONSTR_VIOL_TOL)
    else
        @warn "$caller: skipping the Ipopt-vocabulary per-unit `constr_viol_tol` " *
              "default — solver is $(JuMP.solver_name(model)). Its own absolute " *
              "feasibility tolerance is measured in per-unit coordinates and may " *
              "accept a residual of physical size; tighten it via " *
              "`solver_options` or solve with `per_unit=false`."
    end
end

# POUNCE's linear solver, FERAL, by default runs its own iterative refinement
# inside every back-solve. The interior-point method above it already refines
# each step against the residual of the full KKT system and accepts it at a
# set residual ratio, as Ipopt does, so on an OPF the inner loop mostly buys
# digits the outer one discards. On a multiconductor OPF it is a large share
# of the back-solve time. `solve_opf` therefore turns it off. Over the 74
# ScalingOPF cases all still solve, 71 with the same iteration count and three
# with 1, 2 and 5 more, and total solve time falls 19 %. The table is in
# docs/src/solvers.md, "POUNCE".
#
# Scope and limits:
# - The evidence is `solve_opf`, so only `solve_opf` sets it. A power flow
#   and a feasibility OPF keep FERAL's default.
# - `feral_scaling = "identity"` saves about as much again and is NOT set.
#   Together with `feral_refine = "no"` it loses accuracy: the volt-watt cap
#   of the exact-complementarity OPF then misses its kink by 2e-10 relative
#   (test/pounce_droop_complementarity_tests.jl holds it to 1e-12), where
#   either option alone passes. POUNCE's tracker also records models that
#   identity scaling slows down or sends to another verdict
#   (jkitchin/pounce#965).
# - A value the caller chose always wins: an option already set on the
#   optimizer, or passed in `solver_options`, is left alone.
const _POUNCE_OPF_LINEAR_SOLVER_OPTIONS = (
    "feral_refine" => "no",
)

function _configure_pounce_linear_solver!(model)
    JuMP.solver_name(model) == "POUNCE" || return
    for (name, value) in _POUNCE_OPF_LINEAR_SOLVER_OPTIONS
        _raw_attribute_or_nothing(model, name) === nothing || continue
        JuMP.set_attribute(model, name, value)
    end
    return
end

# Ipopt's barrier-parameter strategy for a per-unit `solve_opf`. With the
# default monotone strategy, Ipopt lowers μ as soon as the barrier problem's
# error falls below 10·μ, and from the flat start that can happen at the first
# iteration, after which it may settle far from the optimum. Generator and IBR
# power-bound rows are divided by the device's rating (`_box_constraints!`), and
# for a kW device at a 1 MVA base their gradient at the start is about 1/σ ≈ 100,
# at Ipopt's own gradient-scaling threshold (`nlp_scaling_max_gradient`): Ipopt
# then rescales some of them by a factor that depends on the starting point.
# On the G1 neutral-shift fixture (test/data/pmd_bounds/G1_vpn_max.json,
# `vpn_max` removed) under 24 perturbations of ratings, voltage limit and price,
# that solved 8 of 24 with the monotone strategy and 23 of 24 with the adaptive
# one, which chooses μ each iteration from the complementarity. On ten
# ScalingOPF cases (3,410 to 25,456 buses, EV and PV scenarios, 1 MVA base) all
# solve both ways and the adaptive strategy takes 549 iterations against 630.
#
# Scope and limits:
# - The evidence is per-unit `solve_opf` with Ipopt, so only that sets it. A
#   power flow, a feasibility OPF, an SI solve and POUNCE keep their default.
# - A value the caller chose always wins: an option already set on the
#   optimizer, or passed in `solver_options`, is left alone.
function _configure_ipopt_mu_strategy!(model)
    occursin("Ipopt", JuMP.solver_name(model)) || return
    _raw_attribute_or_nothing(model, "mu_strategy") === nothing || return
    JuMP.set_attribute(model, "mu_strategy", "adaptive")
    return
end

# Whether a solve's working coordinates are per unit (as `_resolve_scaling_policy`
# decides it): the condition for `_configure_per_unit_constr_viol!`.
_is_per_unit_solve(per_unit::Bool, scaling_policy) =
    per_unit && !(scaling_policy isa BMOPFTools.SIUnitsScaling)

"""
    _build_and_solve(net; optimizer, t_index, per_unit, s_base, build!, extract!,
                     configure!, verbose, solver_options, model_hook!,
                     solution_hook!) -> Dict

Generic build/solve engine. `build!(ctx)` is the per-problem recipe run after
variables exist and before KCL is enforced. `extract!(ctx, result)` is an
optional post-solve hook to append problem-specific result keys. `configure!`
is an optional hook to set solver attributes on the freshly created model.

User-facing knobs threaded through from the public solve entry points:
- `verbose`        — when `false` (default), request silence if the optimizer
  supports MOI's `Silent` attribute; otherwise leave its output unchanged.
- `objective_scale` — `:auto` (default), a positive number or `:off`; wraps the
  optimizer with `_with_objective_scaling` (see `objective_scaling.jl`).
- `solver_options` — iterable of `name => value` pairs applied as raw solver
  attributes *after* the problem's own `configure!`, so user options win.
- `model_hook!`    — optional `hook!(ctx)` called after the standard `build!`
  recipe and **before** KCL is enforced, so a hook can add constraints,
  replace the objective, or stamp extra injections into `ctx.kcl_r`/`ctx.kcl_i`.
- `solution_hook!` — optional `hook!(ctx, result)` called after the solve and
  the problem's own `extract!`, but **before** per-unit unwrapping, so a hook
  can read `JuMP.value` of custom variables (the model is still live) and append
  its own result keys. Runs in the model's units (per-unit when `per_unit=true`);
  the hook must scale its outputs to SI via `ctx.bases` so they survive alongside
  the engine's SI result. See the public `solve_opf` docstring for the contract.
"""
function _build_and_solve(net::Dict{String,Any};
                          optimizer,
                          t_index::Int,
                          per_unit::Bool,
                          s_base::Float64,
                          scaling_policy::Union{
                              BMOPFTools.AbstractOpfScalingPolicy,Nothing}=nothing,
                          problem::Symbol,
                          build_spec::BMOPFTools.OpfBuildSpec=BMOPFTools.OpfBuildSpec(),
                          build!::Function,
                          extract!::Union{Function,Nothing}=nothing,
                          configure!::Union{Function,Nothing}=nothing,
                          relu_eps::Float64=2e-3,
                          softplus::Symbol=:user_defined,
                          droop_encoding::Symbol=:softplus,
                          droop_pruning::Bool=false,
                          verbose::Bool=false,
                          solver_options=(),
                          model_hook!::Union{Function,Nothing}=nothing,
                          solution_hook!::Union{Function,Nothing}=nothing,
                          marginal_prices::Union{Bool,Symbol}=false,
                          duals::Bool=false,
                          global_bound::Union{Bool,Symbol}=false,
                          v_floor_pu::Union{Float64,Nothing}=nothing,
                          objective_scale=:auto)

    global_bound in (false, true, :estimate, :verified) || throw(ArgumentError(
        "global_bound must be false, true, :estimate or :verified, got $(repr(global_bound))"))
    working, bases = _prepare_working_net(
        net, t_index, per_unit, s_base, scaling_policy;
        v_floor_pu=v_floor_pu)
    # The slack currents of the feasibility OPF supply every bus, and locating a
    # shortfall is what it is for, so it is refused only where no voltage limit holds.
    _built_from_data(model_hook!, build_spec) && _refuse_unsupplied(working,
        problem === :opf ? "solve_opf" : problem === :power_flow ? "solve_pf" : "solve_feasibility_opf";
        unlimited_only=!(problem in (:opf, :power_flow)))

    model = JuMP.Model(_with_objective_scaling(optimizer, objective_scale))
    _silence_if_supported!(model, verbose)
    configure! === nothing || configure!(model)
    for (name, value) in solver_options
        JuMP.set_attribute(model, string(name), value)
    end

    effective_s_base = bases === nothing ? s_base : bases.s_base
    ctx = _new_context(model, working, bases, relu_eps;
                       problem=problem, s_base=effective_s_base, build_spec=build_spec,
                       softplus=softplus, droop_encoding=droop_encoding,
                       droop_pruning=droop_pruning)

    build!(ctx)
    model_hook! === nothing || model_hook!(ctx)

    _enforce_kcl!(ctx)

    # Before the solve: a case that cannot be hashed must not cost a solution.
    solved_case = BMOPFTools.case_sha256(
        BMOPFTools.is_timeseries(net) ? BMOPFTools.get_snapshot(net, t_index) : net)

    JuMP.optimize!(model)

    result = _extract_results(model, working, ctx.bus_terminals, ctx.grounded,
                              ctx.vars, ctx.branch_inj; bases=ctx.bases)
    extract! === nothing || extract!(ctx, result)
    _run_result_extractors!(ctx, result)

    # User post-solve extraction: read custom-variable values (model still live)
    # and append result keys. Runs in model units, before per-unit unwrapping —
    # the hook scales its own outputs to SI via `ctx.bases`.
    solution_hook! === nothing || solution_hook!(ctx, result)

    # Already in physical units; per-unit unwrapping below leaves it untouched.
    _wants_marginal_prices(marginal_prices) && (result["marginal_prices"] =
        _marginal_prices_dict(BMOPFTools.opf_marginal_prices(ctx;
            decompose=marginal_prices === :decomposed)))
    duals && (result["duals"] = BMOPFTools.opf_physical_duals(ctx))

    # Optimization fingerprint of the best-known solution — must be captured here,
    # while `model` is live (it is discarded when this function returns).
    result["opt_profile"] = _optimization_profile(
        model; per_unit=bases !== nothing)

    # Optional optimality evidence, in objective units (the same in SI and
    # per-unit builds): a lower bound on the global optimum from this solve's
    # multipliers. Supplied evidence for `profile_solution`, not a certificate.
    if global_bound !== false
        block = BMOPFTools.global_bound_to_dict(
            BMOPFTools.bound_opf_global_optimum(ctx;
                method=global_bound === true ? :estimate : global_bound))
        # Names the case the bound was computed on, for the reader's check.
        block["case_sha256"] = solved_case
        result["global_bound"] = block
    end

    default_objective = problem === :opf && model_hook! === nothing &&
        isempty(build_spec.coefficient_providers) &&
        isempty(build_spec.family_builders) && isempty(build_spec.component_builders)
    result["provenance"] = _result_provenance(model;
        case_sha256=solved_case, t_index, problem,
        per_unit=bases !== nothing, solver_options, droop_encoding,
        objective=problem === :opf ? (default_objective ? "generation_cost" : "custom") :
                  string(problem))

    out = bases !== nothing ? _from_per_unit(result, bases, ctx.net) : result
    if problem in (:opf, :power_flow)
        steps = BMOPFTools._solve_next_steps(string(out["termination_status"]))
        steps === nothing || (out["next_steps"] = steps)
    end
    return out
end

# What a result needs to be read apart from the session that produced it: the
# layout version, the case it was solved on, the snapshot, the solver and the
# options the caller set, and which objective the `objective` value belongs to
# (`"generation_cost"` only when no hook or builder could have replaced the
# default; `"custom"` otherwise).
function _result_provenance(model; case_sha256, t_index, problem, per_unit,
                            solver_options, droop_encoding, objective)
    solver = try
        JuMP.solver_name(model)
    catch
        nothing
    end
    options = Dict{String,Any}()
    for (name, value) in solver_options
        options[string(name)] = value isa Union{Real,AbstractString,Bool} ? value : string(value)
    end
    Dict{String,Any}(
        "format" => BMOPFTools._RESULT_FORMAT,
        "package" => Dict{String,Any}("name" => "BMOPFTools",
                                      "version" => BMOPFTools._BMOPFTOOLS_VERSION),
        "case_sha256" => case_sha256,
        "case_hash_method" => BMOPFTools._CASE_FINGERPRINT_METHOD,
        "t_index" => t_index,
        "problem" => string(problem),
        "objective" => objective,
        "solver" => Dict{String,Any}("name" => solver, "options" => options),
        "per_unit" => per_unit,
        "droop_encoding" => string(droop_encoding),
    )
end

# ── Shared build sub-steps ─────────────────────────────────────────────────
# Factored out of `_build_and_solve` so the public staged API (`build_opf_model`,
# `enforce_kcl!`, `optimize!`, `extract_result`) and the fused engine run the
# EXACT same preparation, model, and KCL code — no second implementation to drift.

"""
    _prepare_working_net(net, t_index, per_unit, s_base) -> (working, bases)

Snapshot a time-series net at `t_index` (or deep-copy a static net), normalize
exchange fields through the parser's ingest boundary, and per-unit-scale it
when `per_unit=true`. `bases` is the
per-unit base NamedTuple, or `nothing` in SI mode.
"""
function _resolve_scaling_policy(per_unit::Bool, s_base::Float64,
        scaling_policy::Union{BMOPFTools.AbstractOpfScalingPolicy,Nothing})
    scaling_policy === nothing && return per_unit ?
        BMOPFTools.ClassicPerUnitScaling(s_base) : BMOPFTools.SIUnitsScaling()
    if !per_unit && !(scaling_policy isa BMOPFTools.SIUnitsScaling)
        throw(ArgumentError(
            "per_unit=false conflicts with the supplied non-SI scaling_policy; " *
            "omit per_unit or use BMOPFTools.SIUnitsScaling()"))
    end
    if scaling_policy isa BMOPFTools.SIUnitsScaling
        s_base == 1.0e6 || throw(ArgumentError(
            "s_base is ignored by SIUnitsScaling; omit the conflicting s_base " *
            "keyword or supply a non-SI scaling_policy"))
    elseif scaling_policy isa BMOPFTools.ClassicPerUnitScaling
        s_base == 1.0e6 || s_base == scaling_policy.s_base || throw(ArgumentError(
            "s_base=$s_base conflicts with the supplied classic scaling " *
            "policy base $(scaling_policy.s_base)"))
    elseif s_base != 1.0e6
        @warn "s_base is ignored by the supplied custom scaling_policy; use its explicit power-base fields"
    end
    return scaling_policy
end

function _prepare_working_net(net::Dict{String,Any}, t_index::Int,
                              per_unit::Bool, s_base::Float64,
                              scaling_policy::Union{
                                  BMOPFTools.AbstractOpfScalingPolicy,Nothing}=nothing;
                              v_floor_pu::Union{Float64,Nothing}=nothing)
    # Before a snapshot multiplies them.
    BMOPFTools._refuse_unreadable_numbers(net)
    # Preserve private ownership of non-JSON payloads (e.g. matrices) as well
    # as converting nested typed dictionaries used by programmatic callers.
    #
    # A time-series net's root "time_series" collection is only read while the
    # snapshot is resolved and is then dropped, so it is shared, not copied:
    # copying all T steps for every snapshot made multi-period builds O(T²).
    if BMOPFTools.is_timeseries(net)
        series = net["time_series"]
        working = BMOPFTools._copy_for_normalization(
            Dict{String,Any}(k => v for (k, v) in net if k != "time_series"))
        working["time_series"] = series
        working = BMOPFTools._get_snapshot!(working, t_index)
    else
        working = BMOPFTools._copy_for_normalization(net)
    end
    BMOPFTools._refuse_non_boolean_values(working)
    # Validate the selected snapshot's package policy before normalization can
    # consume malformed role declarations. Do not validate unsliced time arrays.
    _, pf_errors = BMOPFTools._minimum_pf_configuration(working)
    isempty(pf_errors) || throw(ArgumentError(
        "invalid minimum-power-factor policy: " * join((e["reason"] for e in pf_errors), ", ")))
    # Before normalization, which reads `delta_roll` to place a no-load shunt, and
    # before scaling, which reduces `x_sc` to the per-unit leakage matrix.
    _validate_nwinding_couplings(working)
    # Normalize before unit conversion and indexing, including combined leakage
    # and explicit winding-connected excitation. Mutates only our private copy.
    BMOPFTools._normalize_bmopf!(working)
    # One limit entry per phase or pair, also from a case with entries for `n_ref`.
    working = BMOPFTools._without_return_entries(working)
    # Validate before allocating variables or mutating a supplied JuMP model.
    BMOPFTools._validate_delta_loads(working)
    # Before scaling: the voltage bases are computed from these values.
    _validate_transformer_nominal_voltages(working)

    policy = _resolve_scaling_policy(per_unit, s_base, scaling_policy)
    # The optional study voltage floor (#562) is fixed in volts on the SI network,
    # then carried into the working coordinates with the bus voltage base.
    _stamp_voltage_floor!(working, v_floor_pu)
    bases = nothing
    !(policy isa BMOPFTools.SIUnitsScaling) &&
        ((working, bases) = _to_per_unit(working, policy; copy=false))
    _scale_voltage_floor!(working, bases)
    return working, bases
end

"""
    _new_context(model, working, bases, relu_eps; problem, s_base) -> OpfContext

Index the working net, declare all JuMP variables into `model`, initialize the
KCL accumulators and branch-injection ledger, and bundle them into an
`OpfContext`. Adds no constraints and sets no objective.
"""
function _new_context(model, working::Dict{String,Any}, bases, relu_eps::Float64;
                      problem::Symbol, s_base::Float64,
                      softplus::Symbol=:user_defined,
                      droop_encoding::Symbol=:softplus,
                      droop_pruning::Bool=false,
                      build_spec::BMOPFTools.OpfBuildSpec=BMOPFTools.OpfBuildSpec())
    hinge_mode, encoding = _resolve_droop_encoding(softplus, droop_encoding)
    bus_terminals = _bus_terminals(working)
    grounded      = _grounded_terminals(working)

    vars = _build_vars(model, working, bus_terminals, grounded)
    _set_dc_start_values!(vars, working)

    kcl_r, kcl_i = _init_kcl(bus_terminals, grounded)
    branch_inj = _new_branch_ledger()

    manifest = BMOPFTools.OpfBuildManifest(
        problem, :ivr_en, bases !== nothing, s_base, Symbol[:variables],
        Dict{Any,Symbol}())
    owned_spec = BMOPFTools.OpfBuildSpec(
        family_builders=copy(build_spec.family_builders),
        component_builders=copy(build_spec.component_builders),
        coefficient_providers=copy(build_spec.coefficient_providers))
    ctx = OpfContext(model, working, bus_terminals, grounded, vars,
                     kcl_r, kcl_i, branch_inj, bases, relu_eps, hinge_mode,
                     encoding, droop_pruning && problem !== :power_flow,
                     Dict{Float64,Any}(),
                     Dict{BMOPFTools.OpfModelKey,Any}(), Dict{Any,Any}(),
                     Dict{BMOPFTools.OpfModelKey,BMOPFTools.OpfParameterBinding}(),
                     Dict{Symbol,BMOPFTools.OpfModelKey}(),
                     Dict{BMOPFTools.OpfCoefficientKey,Int}(),
                     Dict{Symbol,BMOPFTools.OpfRegularization}(),
                     Dict{Symbol,BMOPFTools.OpfDifferentiabilityAnnotation}(),
                     manifest, owned_spec, Dict{Symbol,Function}(), Ref(:building))
    _register_native_variables!(ctx)
    # Register native fixed/bound references once the complete variable ledger
    # exists.  The same idempotent pass is repeated after device physics so
    # late-created auxiliary variables receive identical treatment.
    _register_native_variable_bounds!(ctx)
    return ctx
end

function BMOPFTools.set_opf_start_values!(ctx::OpfContext)
    return _run_opf_stage!(ctx, :start_values, () -> begin
        _validate_native_transformers(ctx.net)
        if !haskey(ctx.build_spec.family_builders, :voltage_source)
            for (sid, vs) in _ordered(get(ctx.net, "voltage_source", Dict()))
                haskey(ctx.build_spec.component_builders, (:voltage_source, string(sid))) && continue
                _validate_source_reference(sid, vs, ctx.vars)
            end
        end
        # Define the warm start in the working network's physical semantics.
        # In SI this gives each voltage level its propagated nominal magnitude;
        # under a scaling policy the same quantities have already been divided
        # by the matching per-bus voltage bases. Thus equal phase magnitudes,
        # angular relationships, and zero neutrals are invariant while their
        # rectangular coordinate magnitudes transform with V_base.
        _set_level_aware_start_values!(
            ctx.vars, ctx.net, ctx.bus_terminals, ctx.grounded)
        # Apply a network-wide ideal-winding transport solve. This makes
        # phase initialization compositional through transformer chains and
        # terminal maps, including off-three-phase laterals, split phase,
        # regulators, and WYE/DELTA n-winding vector groups.
        transport = _set_topology_aware_voltage_start_values!(
            ctx.vars, ctx.net, ctx.bus_terminals, ctx.grounded; bases=ctx.bases)
        # Seed Yd/Dy currents from the final transported voltage phasors. The
        # voltage write is disabled here so this current pass cannot undo the
        # compositional network solution with a last-local-transformer update.
        _set_yd_dy_start_values!(
            ctx.vars, ctx.net, ctx.grounded; set_voltage_starts=false)
        state = BMOPFTools.extension_state!(ctx, :BMOPFToolsInitialization)
        state[:phasor_transport] = transport
    end; required=(:variables,))
end

function BMOPFTools.add_opf_operational_limits!(ctx::OpfContext)
    return _run_opf_stage!(ctx, :operational_limits,
        () -> _add_voltage_and_bus_bounds!(ctx);
        required=(:start_values,))
end

function BMOPFTools.add_opf_device_constraints!(ctx::OpfContext)
    return _run_opf_stage!(ctx, :device_physics,
        () -> begin
            _add_device_constraints!(ctx)
            # Transformer nameplate constraints create coil-power auxiliaries
            # dynamically. Publish them as soon as device physics exists so
            # staged-model diagnostics do not have to mutate the model by
            # enforcing KCL merely to obtain complete variable semantics.
            _register_dynamic_auxiliary_variables!(ctx)
            _register_native_variable_bounds!(ctx)
        end;
        required=(:start_values,))
end

function BMOPFTools.set_opf_objective!(ctx::OpfContext)
    return _run_opf_stage!(ctx, :objective,
        () -> @objective(ctx.model, Min, BMOPFTools.generation_cost(ctx));
        required=(:device_physics,))
end

"""
    _enforce_kcl!(ctx)

Enforce Kirchhoff's current law: pin every AC KCL accumulator to zero and add
the DC-network nodal balance. Call once, after all device constraints and any
`model_hook!` injections have contributed to `ctx.kcl_r`/`ctx.kcl_i`.
"""
function _enforce_kcl!(ctx::OpfContext)
    _run_opf_stage!(ctx, :kcl, () -> begin
        # Device builders may tighten native auxiliary variables after their
        # initial declaration (for example, redundant current boxes implied by
        # transformer and switch thermal limits). Synchronize those late bound
        # constraints before finalizing the registry so every native MOI row has
        # inspectable semantic ownership.
        _register_dynamic_auxiliary_variables!(ctx)
        _register_native_variable_bounds!(ctx)
        kcl_r_refs, kcl_i_refs =
            _add_kcl_constraints!(ctx.model, ctx.bus_terminals, ctx.kcl_r, ctx.kcl_i)
        for (index, cref) in kcl_r_refs
            BMOPFTools.register_opf_object!(ctx,
                BMOPFTools.OpfModelKey(:constraint, :kcl_r, index), cref)
        end
        for (index, cref) in kcl_i_refs
            BMOPFTools.register_opf_object!(ctx,
                BMOPFTools.OpfModelKey(:constraint, :kcl_i, index), cref)
        end
        _add_dc_kcl_constraints!(ctx.model, ctx.net, ctx.vars;
                                 constraint_context=ctx)
    end; required=(:device_physics,))
    ctx.lifecycle[] = :kcl_finalized
    return ctx
end


# ── KCL guard ──────────────────────────────────────────────────────────────
# `build_opf_model` defers KCL so a `model_hook!` can still contribute to the
# nodal accumulators, which means a staged caller can reach `JuMP.optimize!` on a
# model whose network is electrically disconnected. That failure is SILENT:
# nodal balance is simply absent, so bus voltages are free variables and any
# objective over them is minimized without physics. It bit us for real while
# building `bench/sequence_objective_norms.jl`, where a negative-sequence
# objective reached |V2| ~ 8e-16 with the compensator sitting idle.
#
# Two guards close it, at different exits:
#
#  1. A JuMP optimize hook, which is the one that catches the realistic mistake.
#     A caller reading `JuMP.value(...)` straight off the model — the benchmark
#     harness, the tutorials, every `opf_report_*` helper — never touches
#     `extract_result`, so guarding only that would have missed the original bug
#     entirely.
#  2. A check in `extract_result`, as the backstop for when the hook is not in
#     place: `kcl_guard=false`, or a foreign hook installed after the build.
#
# The registry is keyed on the MODEL rather than the context because a
# multi-period build puts several contexts in one model; all of them must be
# stamped, and the message should say how many are not.
#
# WHAT IS STORED, AND WHY IT IS NOT THE CONTEXT. Two opposite traps meet here.
#
#   * `WeakRef(ctx)` does not work. `OpfContext` is an IMMUTABLE struct, so the
#     WeakRef boxes a copy that is unreachable the moment it is created and
#     reads back as `nothing` immediately. A registry built on it counts zero
#     unstamped contexts forever and never fires — green on every "the guarded
#     path still works" test while doing nothing at all.
#   * Holding the context strongly does not work either. A context owns its
#     model, so a strong value gives the registry a path value -> ctx -> model
#     that reaches its own weak KEY. The key is then never collectable and the
#     registry retains complete JuMP models for the life of the session.
#
# So the registry stores neither: it keeps each context's live
# `manifest.stages` vector, which `_run_opf_stage!` mutates in place. A
# `Vector{Symbol}` references nothing, so the weak key stays collectable, and
# reading it still reflects the context's true stage state.
const _KCL_GUARD_REGISTRY = WeakKeyDict{JuMP.Model,Vector{Vector{Symbol}}}()
const _KCL_GUARD_LOCK = ReentrantLock()

"""
    _install_kcl_guard!(ctx)

Register `ctx`'s stage record against its model and, for the first context on
that model, install the optimize hook. A pre-existing hook is CHAINED, not
replaced — if a caller installs their own hook after this point ours is dropped,
which is why the `extract_result` check exists as well.
"""
function _install_kcl_guard!(ctx::OpfContext)
    model = ctx.model
    stages = ctx.manifest.stages          # mutated in place by _run_opf_stage!
    first_on_model = lock(_KCL_GUARD_LOCK) do
        entries = get(_KCL_GUARD_REGISTRY, model, nothing)
        if entries === nothing
            _KCL_GUARD_REGISTRY[model] = Vector{Symbol}[stages]
            true
        else
            push!(entries, stages)
            false
        end
    end
    first_on_model || return ctx
    prior = model.optimize_hook
    # `origin` is captured so the hook can tell whether it is running on the
    # model it was installed for. `JuMP.copy_model` copies the hook but NOT the
    # registry entry, so a copy would otherwise query itself, find no registered
    # contexts, and permit an unstamped solve — the guard failing OPEN, which is
    # the one direction a guard must never fail.
    origin = model
    JuMP.set_optimize_hook(model, function (m::JuMP.Model; kwargs...)
        _assert_kcl_enforced(m, origin)
        return prior === nothing ?
            JuMP.optimize!(m; ignore_optimize_hook=true, kwargs...) :
            prior(m; kwargs...)
    end)
    return ctx
end

"""Number of contexts registered against `model` whose KCL stage never ran."""
function _unstamped_kcl_contexts(model::JuMP.Model)
    entries = lock(_KCL_GUARD_LOCK) do
        get(_KCL_GUARD_REGISTRY, model, nothing)
    end
    entries === nothing && return 0
    return count(stages -> !(:kcl in stages), entries)
end

const _KCL_SKIPPED_MESSAGE =
    "Without it the network is electrically disconnected: nodal balance is " *
    "absent, so bus voltages are free variables and any objective over them is " *
    "minimized without physics. The solve can still report a successful-looking " *
    "status and plausible values — LOCALLY_SOLVED in the case that motivated " *
    "this check, though the status depends on what equations, objective and " *
    "solver remain."

function _assert_kcl_enforced(model::JuMP.Model,
                              origin::Union{JuMP.Model,Nothing}=nothing)
    if origin !== nothing && model !== origin
        # A hook-bearing model with no guard state of its own: almost always a
        # `JuMP.copy_model` of a guarded model. The copy carries whatever
        # constraints the original had WHEN IT WAS COPIED, which the guard has
        # no way to reconstruct, so it refuses rather than vouching for it.
        throw(ArgumentError(
            "this JuMP model carries a KCL guard copied from another model " *
            "(`JuMP.copy_model` copies the optimize hook but not the guard's " *
            "state), so the guard cannot tell whether KCL was stamped before " *
            "the copy was taken. $_KCL_SKIPPED_MESSAGE Build the snapshot " *
            "against this model with `build_opf_model(...; model=...)`, or " *
            "call `JuMP.set_optimize_hook(model, nothing)` to solve it " *
            "unguarded."))
    end
    n = _unstamped_kcl_contexts(model)
    n == 0 && return nothing
    throw(ArgumentError(
        "enforce_kcl! has not been called on $n staged OPF context(s) built " *
        "into this model. $_KCL_SKIPPED_MESSAGE Call `enforce_kcl!(ctx)` on " *
        "every snapshot after its last constraint is added and before " *
        "optimizing. Pass `kcl_guard=false` to `build_opf_model` / " *
        "`initialize_opf_model` to opt out of this check."))
end

# ── Public staged build/solve/extract API ──────────────────────────────────
# The fused `solve_opf` is the convenience path. These four functions expose the
# same pipeline as discrete, composable steps so a caller (typically an external
# package) can build SEVERAL OPF snapshots into ONE JuMP model, couple them with
# its own cross-snapshot constraints (e.g. battery state-of-charge dynamics
# linking period t to t+1), set a single combined objective, solve once, and
# extract each snapshot's result. Each `ctx` keeps its own variable, KCL, and
# ledger dicts, so multiple contexts coexist in one model without collision.

"""
    BMOPFTools.build_opf_model(net; optimizer=<Ipopt if loaded>, t_index=1,
        per_unit=true, s_base=1e6, model=nothing, add_objective=true,
        build_spec=OpfBuildSpec(), model_hook!=nothing,
        volt_var_watt_eps=2e-3, softplus=:user_defined,
        droop_encoding=:softplus, droop_pruning=false, kcl_guard=true,
        verbose=false) -> ctx

Build the IVR-EN OPF device model, bounds, and (optionally) the generation-cost
objective for one snapshot, **without enforcing KCL or optimizing**. The first
step of the staged API; see the module notes above.

!!! warning "KCL is deferred — you must call `enforce_kcl!` before solving"
    KCL is not stamped here, so that a `model_hook!` can still contribute to the
    accumulators. Until [`enforce_kcl!`](@ref) is called the network is
    **electrically disconnected**: nodal balance is absent, so bus voltages are
    free variables and any objective over them is minimized without physics —
    an unbalance objective, for instance, reaches exactly zero with every
    compensator idle. Call `enforce_kcl!(ctx)` on every snapshot after the last
    constraint is added and before `JuMP.optimize!`.

    Skipping it used to be silent — the solve returned a successful-looking
    status and plausible values (`LOCALLY_SOLVED` in the case that motivated the
    check, though the status depends on what equations, objective and solver
    remain). It is now an error: this call installs a guard that refuses
    `JuMP.optimize!` on a model holding any unstamped context, and
    [`extract_result`](@ref) refuses an unstamped context too. Pass
    `kcl_guard=false` to opt out of the optimize-time check.

- `model` — build into this existing JuMP model instead of a fresh one. Pass the
  same model for every snapshot of a multi-period problem so they share one
  optimization. When `nothing`, a new `JuMP.Model(optimizer)` is created (and
  silenced unless `verbose`).
- `optimizer` — used only when `model` is `nothing`. By default Ipopt, which
  must then be loaded; pass another optimizer, `nothing` for a model without
  one, or a `model`.
- `add_objective` — when `false`, the per-snapshot generation cost is NOT set on
  the model; recover it with [`generation_cost`](@ref) and set one combined
  objective yourself. Setting `@objective` once per snapshot would overwrite, so
  multi-period callers pass `add_objective=false`.
- `build_spec` — assigns typed whole-family or per-component builders and
  coefficient providers. Unsupported ownership transfers are rejected before
  device physics is stamped; see [`OpfBuildSpec`](@ref).
- `kcl_guard` — when `true` (the default), a JuMP optimize hook refuses to solve
  this model while any context built into it has not had `enforce_kcl!` called.
  A pre-existing hook is chained, not replaced. Pass `false` for an expert path
  that deliberately optimizes a partially built model; the [`extract_result`](@ref)
  check still applies. Two limits: a hook installed *after* this call supersedes
  ours, and a `JuMP.copy_model` of a guarded model is refused outright — the copy
  carries the hook but not the guard's state, so the guard cannot tell whether
  KCL was stamped before the copy was taken. Clear it with
  `JuMP.set_optimize_hook(copy, nothing)` if you meant to solve the copy.
- `droop_encoding` — the smooth surrogate of each Volt-var/Volt-watt (and DC
  droop) kink: `:softplus` (default), `:quadratic_spline`, `:cubic_spline` or
  `:swish`. The quadratic spline is exact outside a band of half-width
  `4·ln2·ε` around each breakpoint, the cubic spline outside `6·ln2·ε`; both
  have the same peak error as softplus at the same `volt_var_watt_eps`, and
  the bands of neighboring breakpoints must not overlap. The quadratic spline
  is once continuously differentiable, the cubic spline twice.
  See [`piecewise_linear_value`](@ref) for the error of each encoding.
  `:complementarity` writes each law exactly: every distinct knot becomes a
  hinge variable `t ≥ 0` in a complementarity pair `[t − z, t] ∈
  MOI.Complements(2)`, so `t = max(0, z)`; a Volt-watt cap pairs only its
  convex knots (concave ones are exact as epigraph rows). It needs a solver
  that accepts `MOI.Complements` natively, such as POUNCE, and is refused with
  an `ArgumentError` otherwise. `volt_var_watt_eps` is ignored, and
  `result["droop_law_residual"]` reports each law's residual at the solution.
- `droop_pruning` — when `true`, restrict each IBR Volt-var and Volt-watt
  curve to the voltage window that the bus's limit rows allow for its
  monitored quantity (`vpn_min`/`vpn_max` for phase to neutral, and so on).
  Knots at or outside the window are written as their exact value there (a
  constant or an affine term) instead of an encoded hinge, under every
  encoding; a Volt-watt cap that is concave on the window becomes the exact
  linear rows of its hull. The law on the window is unchanged, and the dropped
  knots' own smoothing error goes away; under softplus or swish, whose hinge
  errors overlap, the encoded curve can still move either way. Off by
  default. A curve without a window (no voltage limit on its quantity, or the
  operational limits not stamped in a staged build) or with live
  coefficients is not pruned.
  `opf_research_provenance(ctx)["smoothing"]["droop_compilation"]` counts the
  knots kept and pruned. See [Droop curves on the voltage window](@ref
  droop-window).
- `softplus` — how a surrogate is emitted. The stable default is
  `:user_defined` (a registered operator with analytic derivatives). Pass
  `:builtin` explicitly for current DiffOpt nonlinear wrappers, which reject
  `MOI.UserDefinedFunction`; the built-in softplus expression has a narrower
  overflow-safe range. `:swish` is the legacy spelling of
  `droop_encoding = :swish`, which emits the native `logistic` primitive as
  `z * logistic(z / ε)` for solvers such as Gurobi that support that
  operator. Swish is not a drop-in mathematical replacement for softplus: its
  local slope can be negative and its curve is not convex. A solver whose
  `MOI.ListOfSupportedNonlinearOperators` omits `:logistic` (Ipopt, POUNCE,
  MadNLP) is refused with an `ArgumentError` when the model is built.
- `model_hook!` — called as `hook!(ctx)` after the standard build, exactly as in
  `solve_opf`, to add custom devices/constraints for this snapshot.

Returns the snapshot's context; use `opf_model`, `opf_object`, `opf_bases`, and
`add_terminal_injection!` to couple snapshots without relying on its layout. Pass it to
[`optimize_opf!`](@ref) to finalize KCL and solve once, then [`extract_result`](@ref).
The manual [`enforce_kcl!`](@ref) plus `JuMP.optimize!` sequence remains supported.
"""
function BMOPFTools.build_opf_model(net::Dict{String,Any};
                                    optimizer=_DefaultOptimizer(),
                                    t_index::Int=1,
                                    per_unit::Bool=true,
                                    s_base::Float64=1e6,
                                    scaling_policy::Union{
                                        BMOPFTools.AbstractOpfScalingPolicy,Nothing}=nothing,
                                    model=nothing,
                                    add_objective::Bool=true,
                                    build_spec::BMOPFTools.OpfBuildSpec=BMOPFTools.OpfBuildSpec(),
                                    model_hook!::Union{Function,Nothing}=nothing,
                                    volt_var_watt_eps::Float64=2e-3,
                                    softplus::Symbol=:user_defined,
                                    droop_encoding::Symbol=:softplus,
                                    droop_pruning::Bool=false,
                                    kcl_guard::Bool=true,
                                    verbose::Bool=false,
                                    objective_scale=:auto)
    ctx = BMOPFTools.initialize_opf_model(net; optimizer, t_index, per_unit,
                                          s_base, scaling_policy, model,
                                          build_spec, volt_var_watt_eps,
                                          softplus, droop_encoding, droop_pruning,
                                          kcl_guard, verbose, objective_scale)
    build_opf!(ctx; add_objective=add_objective)
    model_hook! === nothing || model_hook!(ctx)
    return ctx
end

function BMOPFTools.initialize_opf_model(net::Dict{String,Any};
                                         optimizer=_DefaultOptimizer(),
                                         t_index::Int=1,
                                         per_unit::Bool=true,
                                         s_base::Float64=1e6,
                                         scaling_policy::Union{
                                             BMOPFTools.AbstractOpfScalingPolicy,Nothing}=nothing,
                                         model=nothing,
                                         build_spec::BMOPFTools.OpfBuildSpec=BMOPFTools.OpfBuildSpec(),
                                         volt_var_watt_eps::Float64=2e-3,
                                         softplus::Symbol=:user_defined,
                                         droop_encoding::Symbol=:softplus,
                                         droop_pruning::Bool=false,
                                         kcl_guard::Bool=true,
                                         verbose::Bool=false,
                                         objective_scale=:auto)
    _check_objective_scale_mode(objective_scale)
    working, bases = _prepare_working_net(
        net, t_index, per_unit, s_base, scaling_policy)
    if model === nothing
        # Resolved only here: a caller passing `model` needs no default
        # optimizer, so Ipopt need not be loaded. An explicit `nothing` is
        # JuMP's model without an optimizer.
        model = JuMP.Model(_with_objective_scaling(_resolve_optimizer(optimizer),
                                                   objective_scale))
        _silence_if_supported!(model, verbose)
    end
    effective_s_base = bases === nothing ? s_base : bases.s_base
    ctx = _new_context(model, working, bases, volt_var_watt_eps;
                       problem=:opf, s_base=effective_s_base, build_spec=build_spec,
                       softplus=softplus, droop_encoding=droop_encoding,
                       droop_pruning=droop_pruning)
    kcl_guard && _install_kcl_guard!(ctx)
    return ctx
end

"""
    BMOPFTools.enforce_kcl!(ctx) -> ctx

Enforce Kirchhoff's current law for one snapshot's accumulators (AC nodal balance
+ DC network). Call after every device constraint and `model_hook!` injection for
that snapshot has been added, and before optimizing. In a multi-period build call
it once per snapshot `ctx`.
"""
BMOPFTools.enforce_kcl!(ctx::OpfContext) = _enforce_kcl!(ctx)

BMOPFTools.optimize_opf!(; kwargs...) = throw(ArgumentError(
    "optimize_opf! requires at least one OPF context"))

function BMOPFTools.optimize_opf!(ctx::OpfContext, others::OpfContext...;
                                  kwargs...)
    haskey(kwargs, :ignore_optimize_hook) && throw(ArgumentError(
        "optimize_opf! does not accept ignore_optimize_hook; the existing " *
        "model optimize-hook chain must run"))
    contexts = (ctx, others...)
    model = ctx.model
    all(c -> c.model === model, contexts) || throw(ArgumentError(
        "optimize_opf! contexts must share one JuMP model"))
    # Stage vectors are the live identity also used by the model-wide guard.
    # Keep only those vectors in the registry: retaining a context there would
    # retain its model through the weak registry key.
    supplied = Base.IdSet{Vector{Symbol}}()
    for c in contexts
        stages = c.manifest.stages
        stages in supplied && throw(ArgumentError(
            "optimize_opf! does not accept duplicate contexts"))
        push!(supplied, stages)
        if :kcl in stages
            c.lifecycle[] == :kcl_finalized || throw(ArgumentError(
                "optimize_opf! found inconsistent KCL lifecycle state"))
        else
            _validate_opf_stage(c, :kcl; required=(:device_physics,))
        end
    end
    omitted = lock(_KCL_GUARD_LOCK) do
        entries = get(_KCL_GUARD_REGISTRY, model, Vector{Symbol}[])
        count(stages -> !(:kcl in stages) && !(stages in supplied), entries)
    end
    omitted == 0 || throw(ArgumentError(
        "optimize_opf! omitted $omitted unfinished registered context(s); " *
        "supply them or finalize them with enforce_kcl! before this call"))
    # All known lifecycle failures have been checked before the first mutation.
    for c in contexts
        :kcl in c.manifest.stages || BMOPFTools.enforce_kcl!(c)
    end
    _assert_kcl_enforced(model)
    JuMP.optimize!(model; kwargs...)
    _capture_solution!(model)
    return model
end

"""
    BMOPFTools.generation_cost(ctx) -> JuMP.QuadExpr

The snapshot's total active-power generation-cost expression (the quantity
`solve_opf` minimizes), returned WITHOUT setting it on the model. Sum these
across snapshots — adding any custom terms (e.g. storage throughput cost) — and
call `JuMP.@objective(ctx.model, Min, total)` once for a multi-period solve.
"""
const _GENERATION_COST_KEY =
    BMOPFTools.OpfModelKey(:objective, :generation_cost)

function BMOPFTools.generation_cost(ctx::OpfContext)
    if haskey(ctx.objects, _GENERATION_COST_KEY)
        return ctx.objects[_GENERATION_COST_KEY]
    end
    term = _generation_cost_expr(ctx.model, ctx.net, ctx.vars)
    return BMOPFTools.register_opf_objective_term!(
        ctx, _GENERATION_COST_KEY, term)
end

"""
    BMOPFTools.extract_result(ctx; solution_hook!=nothing,
                              marginal_prices=false, duals=false) -> Dict{String,Any}

Extract one snapshot's result dict from the solved model (call `JuMP.optimize!`
on `ctx.model` first). Mirrors `solve_opf`'s output for that snapshot: runs the
optional `solution_hook!(ctx, result)`, attaches `opt_profile`, and unwraps
per-unit back to SI. Safe to call once per snapshot `ctx` after a single solve.
`marginal_prices=true` adds `result["marginal_prices"]` and `duals=true` adds
`result["duals"]`, as `solve_opf` does.
"""
function BMOPFTools.extract_result(ctx::OpfContext;
                                   solution_hook!::Union{Function,Nothing}=nothing,
                                   marginal_prices::Union{Bool,Symbol}=false,
                                   duals::Bool=false)
    return _extract_result(ctx; solution_hook!, marginal_prices, duals)
end

# `opt_profile`, `reader` (a `_PrimalReader`), `weak_activity` (see
# `_price_weak_activity`) and `optimality` (a `_SharedOptimalitySystem`) cover the
# whole model. A
# caller that extracts several contexts of one shared model builds each once
# and passes it in; otherwise every context would rescan every row and
# variable of the model, and extraction would grow with the square of the
# number of contexts.
function _extract_result(ctx::OpfContext;
                         solution_hook!::Union{Function,Nothing}=nothing,
                         marginal_prices::Union{Bool,Symbol}=false,
                         duals::Bool=false,
                         opt_profile::Union{Dict{String,Any},Nothing}=nothing,
                         reader::Union{_PrimalReader,Nothing}=nothing,
                         weak_activity::Union{Vector{String},Nothing}=nothing,
                         optimality=nothing)
    BMOPFTools.opf_stage_completed(ctx, :kcl) || throw(ArgumentError(
        "enforce_kcl! was never called on this staged OPF context. " *
        "$_KCL_SKIPPED_MESSAGE Call `enforce_kcl!(ctx)` before optimizing, " *
        "then extract."))
    result = _extract_results(ctx.model, ctx.net, ctx.bus_terminals,
                              ctx.grounded, ctx.vars, ctx.branch_inj;
                              bases=ctx.bases, reader)
    _run_result_extractors!(ctx, result)
    solution_hook! === nothing || solution_hook!(ctx, result)
    _wants_marginal_prices(marginal_prices) && (result["marginal_prices"] =
        _marginal_prices_dict(_opf_marginal_prices(ctx;
            decompose=marginal_prices === :decomposed, weak_activity,
            optimality)))
    duals && (result["duals"] = BMOPFTools.opf_physical_duals(ctx))
    per_unit = ctx.bases !== nothing
    result["opt_profile"] = opt_profile === nothing ?
        _optimization_profile(ctx.model; per_unit=per_unit) : deepcopy(opt_profile)
    per_unit ? _from_per_unit(result, ctx.bases, ctx.net) : result
end

# Reload the cached optimizer rather than reaching into a solver's private
# nonlinear evaluator. Repeated equal primal points can otherwise reuse stale
# evaluations after parameter changes on the tested JuMP/MOI stack (#386).
function _refresh_parameter_optimizer!(model::JuMP.Model)
    backend = JuMP.backend(model)
    backend isa JuMP.MOI.Utilities.CachingOptimizer || throw(ArgumentError(
        "parameter re-solve requires a cached JuMP model; rebuild direct_model explicitly"))
    JuMP.MOI.Utilities.reset_optimizer(backend)
    nothing
end

function BMOPFTools.resolve_opf!(ctx::OpfContext, others::OpfContext...;
                                 warm_start::Bool=true, kwargs...)
    model = ctx.model
    all(c -> c.model === model, others) || throw(ArgumentError(
        "resolve_opf! contexts must share one JuMP model"))
    all(c -> :kcl in c.manifest.stages, (ctx, others...)) || throw(ArgumentError(
        "enforce_kcl! must run on every context before resolve_opf!"))
    _assert_kcl_enforced(model)
    if warm_start
        _transfer_warm_start!(ctx, model)
    else
        _restore_cold_start!(ctx, model)
    end
    _refresh_parameter_optimizer!(model)
    JuMP.optimize!(model; kwargs...)
    _capture_solution!(model)
    model
end

# ── Re-solve warm start ────────────────────────────────────────────────────
# `resolve_opf!` must reload the cached optimizer (see
# `_refresh_parameter_optimizer!`), which discards the solver's own iterate.
# Copy the previous solution into JuMP's start attributes first so the reload
# carries it over. Primal starts are portable MOI attributes; dual starts are
# set only where the optimizer supports them. For solvers with Ipopt's option
# vocabulary (`_IPOPT_OPTION_SOLVERS`), the options that make them use those
# starts are set unless the caller already chose a value.
const _WARM_START_STATE_KEY = :BMOPFToolsWarmStart
const _IPOPT_WARM_START_OPTIONS = (
    "warm_start_init_point" => "yes",
    "mu_init" => 1e-6,
    "warm_start_bound_push" => 1e-6,
    "warm_start_mult_bound_push" => 1e-6,
)

_has_usable_primal(model) = JuMP.has_values(model) &&
    JuMP.primal_status(model) in (MOI.FEASIBLE_POINT, MOI.NEARLY_FEASIBLE_POINT)

function _all_constraint_refs(model)
    refs = JuMP.ConstraintRef[]
    for (F, S) in JuMP.list_of_constraint_types(model)
        append!(refs, JuMP.all_constraints(model, F, S))
    end
    return refs
end

# Raw optimizer attribute value, or `nothing` when it was never set.
function _raw_attribute_or_nothing(model, name)
    try
        return JuMP.get_attribute(model, name)
    catch err
        err isa MOI.GetAttributeNotAllowed || err isa MOI.UnsupportedAttribute ||
            err isa KeyError || rethrow()
        return nothing
    end
end

# Snapshot the solution of the solve that just finished into `model.ext`.
# Changing a parameter value (the normal step before `resolve_opf!`) makes JuMP
# discard the solver's result, so the warm start must be captured right after
# each solve rather than read back at re-solve time: `optimize_opf!` and
# `resolve_opf!` do so. A solve without a usable primal point keeps the older
# snapshot, so one failed sweep point does not force cold starts afterwards.
# Values are stored by MOI index.
function _capture_solution!(model::JuMP.Model)
    _has_usable_primal(model) || return nothing
    backend = JuMP.backend(model)
    variables = JuMP.all_variables(model)
    primal = Dict{MOI.VariableIndex,Float64}(zip(JuMP.index.(variables),
        MOI.get(backend, MOI.VariablePrimal(), JuMP.index.(variables))))
    duals = Pair{JuMP.ConstraintRef,Any}[]
    if JuMP.has_duals(model)
        for (F, S) in JuMP.list_of_constraint_types(model)
            cons = JuMP.all_constraints(model, F, S)
            isempty(cons) && continue
            values = try
                MOI.get(backend, MOI.ConstraintDual(), JuMP.index.(cons))
            catch
                continue
            end
            append!(duals, Pair{JuMP.ConstraintRef,Any}.(cons, values))
        end
    end
    model.ext[_WARM_START_STATE_KEY] = (primal=primal, duals=duals)
    return nothing
end

function _transfer_warm_start!(ctx::OpfContext, model)
    # A caller that solved with plain `JuMP.optimize!` and has not modified the
    # model since still has a live solution to capture here.
    _has_usable_primal(model) && _capture_solution!(model)
    snapshot = get(model.ext, _WARM_START_STATE_KEY, nothing)
    snapshot === nothing && return false
    state = BMOPFTools.extension_state!(ctx, _WARM_START_STATE_KEY)
    # Parameters are data, not iterates, and accept no start value.
    variables = filter(!JuMP.is_parameter, JuMP.all_variables(model))
    haskey(state, :original_primal) ||
        (state[:original_primal] = Dict(v => JuMP.start_value(v) for v in variables))
    for v in variables
        x = get(snapshot.primal, JuMP.index(v), nothing)
        x === nothing || JuMP.set_start_value(v, x)
    end
    backend = JuMP.backend(model)
    for (c, d) in snapshot.duals
        JuMP.is_valid(model, c) || continue
        MOI.supports(backend, MOI.ConstraintDualStart(), typeof(JuMP.index(c))) ||
            continue
        JuMP.set_dual_start_value(c, d)
    end
    if _uses_ipopt_options(model)
        owned = get!(state, :owned_options, Set{String}())
        for (name, value) in _IPOPT_WARM_START_OPTIONS
            current = _raw_attribute_or_nothing(model, name)
            (current === nothing || name in owned) || continue
            JuMP.set_attribute(model, name, value)
            push!(owned, name)
        end
    end
    return true
end

# `warm_start=false`: undo what `_transfer_warm_start!` changed, so the solve
# starts from the build's own initialization again. Caller-set options and
# starts that were never replaced are left alone.
function _restore_cold_start!(ctx::OpfContext, model)
    state = get(ctx.extension_state, _WARM_START_STATE_KEY, nothing)
    state === nothing && return false
    variables = filter(!JuMP.is_parameter, JuMP.all_variables(model))
    original = get(state, :original_primal, nothing)
    if original !== nothing
        for v in variables
            JuMP.set_start_value(v, get(original, v, nothing))
        end
        delete!(state, :original_primal)
    end
    backend = JuMP.backend(model)
    for c in _all_constraint_refs(model)
        MOI.supports(backend, MOI.ConstraintDualStart(), typeof(JuMP.index(c))) ||
            continue
        JuMP.set_dual_start_value(c, nothing)
    end
    owned = get(state, :owned_options, Set{String}())
    if "warm_start_init_point" in owned
        JuMP.set_attribute(model, "warm_start_init_point", "no")
    end
    for name in owned
        name == "warm_start_init_point" && continue
        JuMP.set_attribute(model, name, _IPOPT_COLD_DEFAULTS[name])
    end
    empty!(owned)
    return true
end

const _IPOPT_COLD_DEFAULTS = Dict{String,Any}(
    "mu_init" => 0.1,
    "warm_start_bound_push" => 1e-3,
    "warm_start_mult_bound_push" => 1e-3,
)

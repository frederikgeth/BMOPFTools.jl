# solve_multiperiod_opf: several snapshots in one JuMP model, linked by storage
# energy states and by caller constraints. Built only from the public staged
# API (build_opf_model, generation_cost, optimize_opf!, extract_result) plus
# the native IBR power auxiliaries, so a period's physics is exactly
# solve_opf's.

function BMOPFTools.solve_multiperiod_opf(net::Dict{String,Any};
                                          periods=nothing, kwargs...)
    n_steps = BMOPFTools._multiperiod_step_count(net)
    steps = periods === nothing ? collect(1:n_steps) : collect(Int, periods)
    isempty(steps) && throw(ArgumentError(
        "solve_multiperiod_opf: `periods` is empty"))
    for t in steps
        1 <= t <= n_steps || throw(ArgumentError(
            "solve_multiperiod_opf: period $t is outside the profile range " *
            "1:$n_steps"))
    end
    snaps = [BMOPFTools.get_snapshot(net, t) for t in steps]
    return _solve_multiperiod(snaps, steps; kwargs...)
end

function BMOPFTools.solve_multiperiod_opf(nets::AbstractVector; kwargs...)
    isempty(nets) && throw(ArgumentError(
        "solve_multiperiod_opf: the vector of period networks is empty"))
    for (k, n) in enumerate(nets)
        n isa Dict{String,Any} || throw(ArgumentError(
            "solve_multiperiod_opf: period $k is not a Dict{String,Any} network"))
        BMOPFTools.is_timeseries(n) && throw(ArgumentError(
            "solve_multiperiod_opf: period $k is a time-series network; pass " *
            "static networks (get_snapshot) or use the single-network form"))
    end
    return _solve_multiperiod(collect(nets), nothing; kwargs...)
end

# A storage unit's simultaneous charge and discharge counts as negligible below
# this fraction of its power bound. An interior-point solve leaves the inactive
# member of a lossy pair at a positive value of the order of the barrier
# parameter over its reduced cost, far below this; a schedule that wastes
# energy on purpose sits at the power bound's scale.
const _MP_SIMULTANEOUS_RTOL = 1e-6
# Floor for the same test when the power bound is tiny or absent (watts).
const _MP_SIMULTANEOUS_ATOL_W = 1e-3

function _solve_multiperiod(nets::Vector, t_index;
                            duration_hours,
                            storage=(),
                            optimizer=_default_optimizer(),
                            per_unit::Bool=true,
                            s_base::Float64=1e6,
                            scaling_policy::Union{
                                BMOPFTools.AbstractOpfScalingPolicy,Nothing}=nothing,
                            build_spec::BMOPFTools.OpfBuildSpec=BMOPFTools.OpfBuildSpec(),
                            volt_var_watt_eps::Float64=2e-3,
                            softplus::Symbol=:user_defined,
                            droop_encoding::Symbol=:softplus,
                            droop_pruning::Bool=false,
                            solver_options=(),
                            verbose::Bool=false,
                            objective_scale=:auto,
                            model_hook!::Union{Function,Nothing}=nothing,
                            coupling_hook!::Union{Function,Nothing}=nothing)
    T = length(nets)
    dur = BMOPFTools._multiperiod_durations(duration_hours, T)
    units = _check_multiperiod_storage(storage, nets)

    _check_objective_scale_mode(objective_scale)
    model = JuMP.Model(_with_objective_scaling(optimizer, objective_scale))
    _silence_if_supported!(model, verbose)
    # The same defaults solve_opf sets; solver_options below override them.
    _configure_pounce_linear_solver!(model)
    if _is_per_unit_solve(per_unit, scaling_policy)
        _configure_per_unit_constr_viol!(model, "solve_multiperiod_opf")
        _configure_ipopt_mu_strategy!(model)
    end
    for (name, value) in solver_options
        JuMP.set_attribute(model, string(name), value)
    end

    ctxs = map(enumerate(nets)) do (k, n)
        ctx = BMOPFTools.build_opf_model(n; model, per_unit, s_base,
            scaling_policy, add_objective=false, build_spec, volt_var_watt_eps,
            softplus, droop_encoding, droop_pruning, verbose, objective_scale)
        model_hook! === nothing || model_hook!(ctx, k)
        ctx
    end

    built = [_add_multiperiod_storage!(model, ctxs, nets, dur, s) for s in units]

    objective = JuMP.@expression(model,
        sum(dur[k] * BMOPFTools.generation_cost(ctxs[k]) for k in 1:T))
    extra = coupling_hook! === nothing ? nothing : coupling_hook!(model, ctxs)
    if extra === nothing
        JuMP.@objective(model, Min, objective)
    else
        JuMP.@objective(model, Min, objective + extra)
    end

    BMOPFTools.optimize_opf!(ctxs...)

    periods = [BMOPFTools.extract_result(c) for c in ctxs]
    solved = JuMP.has_values(model)
    rates = solved ?
        [JuMP.value(BMOPFTools.generation_cost(c)) for c in ctxs] : fill(NaN, T)
    for k in 1:T
        # A period result reads as a snapshot result: its own cost rate, not
        # the joint objective extract_result reports from the shared model.
        periods[k]["objective"] = rates[k]
    end

    default_objective = model_hook! === nothing && coupling_hook! === nothing &&
        isempty(build_spec.coefficient_providers) &&
        isempty(build_spec.family_builders) && isempty(build_spec.component_builders)
    provenance = _result_provenance(model; case_sha256=nothing, t_index,
        problem=:multiperiod_opf, per_unit=_is_per_unit_solve(per_unit, scaling_policy),
        solver_options, droop_encoding,
        objective=default_objective ? "duration_weighted_generation_cost" : "custom")
    provenance["period_case_sha256"] = [BMOPFTools.case_sha256(n) for n in nets]

    solve_time = try
        JuMP.solve_time(model)
    catch
        NaN
    end
    return Dict{String,Any}(
        "termination_status" => string(JuMP.termination_status(model)),
        "primal_status" => string(JuMP.primal_status(model)),
        "solve_time" => solve_time,
        "objective" => solved ? JuMP.objective_value(model) : NaN,
        "period_cost" => dur .* rates,
        "duration_hours" => dur,
        "t_index" => t_index,
        "periods" => periods,
        "storage" => Dict{String,Any}(b.storage.ibr => _storage_result(b, solved)
                                      for b in built),
        "provenance" => provenance,
    )
end

function _check_multiperiod_storage(storage, nets)
    units = BMOPFTools.MultiperiodStorage[]
    for s in storage
        s isa BMOPFTools.MultiperiodStorage || throw(ArgumentError(
            "solve_multiperiod_opf: `storage` entries must be MultiperiodStorage, " *
            "got $(typeof(s))"))
        any(u -> u.ibr == s.ibr, units) && throw(ArgumentError(
            "solve_multiperiod_opf: IBR '$(s.ibr)' carries more than one storage unit"))
        for (k, n) in enumerate(nets)
            ibr = get(get(n, "ibr", Dict()), s.ibr, nothing)
            ibr isa Dict || throw(ArgumentError(
                "solve_multiperiod_opf: storage IBR '$(s.ibr)' is not in period $k"))
            haskey(ibr, "dc_bus") && throw(ArgumentError(
                "solve_multiperiod_opf: storage IBR '$(s.ibr)' has a DC side " *
                "(dc_bus); only an AC-side IBR's injection is a supported storage port"))
        end
        push!(units, s)
    end
    return units
end

# The IBR's total active-power injection in period k, in model units of that
# period's local power base: the sum of its native per-coil auxiliaries.
function _ibr_total_active_power(ctx, ibr::String)
    keys = [key for key in BMOPFTools.opf_object_keys(ctx; kind=:variable)
            if key.family === :p_ibr && key.index[1] == ibr]
    isempty(keys) && throw(ArgumentError(
        "solve_multiperiod_opf: IBR '$ibr' has no active-power variable in the model"))
    return sum(BMOPFTools.opf_object(ctx, key) for key in keys)
end

# A bound on the IBR's power magnitude in watts, for the split charge and
# discharge powers: the sum of its apparent-power ratings, else of its largest
# active-power limits; `nothing` when the case declares neither.
function _ibr_power_bound_w(ibr::Dict)
    smax = get(ibr, "s_max", nothing)
    smax isa AbstractVector && !isempty(smax) && return sum(Float64, smax)
    smax isa Real && return Float64(smax)
    pmin = get(ibr, "p_min", nothing); pmax = get(ibr, "p_max", nothing)
    (pmin isa AbstractVector && pmax isa AbstractVector) || return nothing
    return sum(max(abs(Float64(a)), abs(Float64(b))) for (a, b) in zip(pmin, pmax))
end

function _add_multiperiod_storage!(model, ctxs, nets, dur, s::BMOPFTools.MultiperiodStorage)
    T = length(ctxs)
    id = s.ibr
    bus = String(nets[1]["ibr"][id]["bus"])
    # Watts per model power unit of each period (the IBR power auxiliaries are
    # in that period's local power base).
    pb = [Float64(BMOPFTools.opf_coordinate_bases(c, bus).power) for c in ctxs]
    P = [_ibr_total_active_power(ctxs[k], id) for k in 1:T]
    # The storage's own variables are scaled to the unit, not to the network's
    # power base: energy as a fraction of capacity, split powers as a fraction
    # of the IBR's power bound. At a 1 MVA base a kWh battery would otherwise
    # sit near 1e-3 model units, where Ipopt's absolute bound relaxation and
    # feasibility tolerance are a visible fraction of the capacity.
    eu = s.energy_capacity_wh
    bound_w = _ibr_power_bound_w(nets[1]["ibr"][id])
    pw = something(bound_w, pb[1])

    e = JuMP.@variable(model, [1:T+1], base_name = "mp_energy_$(id)",
                       lower_bound = s.min_energy_wh / eu, upper_bound = 1.0)
    start = something(s.initial_energy_wh, (s.min_energy_wh + s.energy_capacity_wh) / 2)
    foreach(v -> JuMP.set_start_value(v, start / eu), e)
    s.initial_energy_wh === nothing || JuMP.fix(e[1], s.initial_energy_wh / eu; force=true)

    pch = pdis = nothing
    if BMOPFTools._storage_is_lossless(s)
        for k in 1:T
            JuMP.@constraint(model, e[k+1] == e[k] - dur[k] * (pb[k] / eu) * P[k])
        end
    else
        ub = bound_w === nothing ? nothing : 1.0
        pch = JuMP.@variable(model, [1:T], base_name = "mp_charge_$(id)", lower_bound = 0)
        pdis = JuMP.@variable(model, [1:T], base_name = "mp_discharge_$(id)", lower_bound = 0)
        ηc, ηd = s.charge_efficiency, s.discharge_efficiency
        for k in 1:T
            if ub !== nothing
                JuMP.set_upper_bound(pch[k], ub)
                JuMP.set_upper_bound(pdis[k], ub)
            end
            JuMP.set_start_value(pch[k], 0.0); JuMP.set_start_value(pdis[k], 0.0)
            JuMP.@constraint(model, P[k] == (pw / pb[k]) * (pdis[k] - pch[k]))
            JuMP.@constraint(model, e[k+1] == e[k] +
                dur[k] * (pw / eu) * (ηc * pch[k] - pdis[k] / ηd))
        end
    end
    if s.final_energy_wh === :cyclic
        JuMP.@constraint(model, e[T+1] == e[1])
    elseif s.final_energy_wh isa Float64
        JuMP.@constraint(model, e[T+1] >= s.final_energy_wh / eu)
    end
    return (storage=s, e=e, P=P, pch=pch, pdis=pdis, pb=pb, eu=eu, pw=pw,
            bound_w=bound_w)
end

function _storage_result(b, solved::Bool)
    s = b.storage
    out = Dict{String,Any}(
        "ibr" => s.ibr,
        "energy_capacity_wh" => s.energy_capacity_wh,
        "min_energy_wh" => s.min_energy_wh,
        "charge_efficiency" => s.charge_efficiency,
        "discharge_efficiency" => s.discharge_efficiency,
        "final_energy_wh" => s.final_energy_wh isa Symbol ?
            string(s.final_energy_wh) : s.final_energy_wh,
    )
    if !solved
        out["status"] = "unsolved"
        return out
    end
    out["energy_wh"] = JuMP.value.(b.e) .* b.eu
    out["power_w"] = [JuMP.value(b.P[k]) * b.pb[k] for k in eachindex(b.P)]
    if b.pch === nothing
        out["status"] = "lossless"
        out["max_simultaneous_w"] = 0.0
    else
        ch = JuMP.value.(b.pch) .* b.pw
        dis = JuMP.value.(b.pdis) .* b.pw
        out["charge_w"] = ch
        out["discharge_w"] = dis
        # Clamped at zero: a bound-relaxed solve can leave both slightly negative.
        sim = max(0.0, maximum(min.(ch, dis)))
        out["max_simultaneous_w"] = sim
        threshold = max(_MP_SIMULTANEOUS_ATOL_W,
                        _MP_SIMULTANEOUS_RTOL * something(b.bound_w, 0.0))
        out["status"] = sim <= threshold ? "exact" : "simultaneous"
    end
    return out
end

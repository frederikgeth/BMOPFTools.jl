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
                            ramps=(),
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
                            coupling_hook!::Union{Function,Nothing}=nothing,
                            marginal_prices::Union{Bool,Symbol}=false,
                            global_bound::Union{Bool,Symbol}=false,
                            duals::Bool=false)
    global_bound in (false, true, :estimate, :verified) || throw(ArgumentError(
        "solve_multiperiod_opf: global_bound must be false, true, :estimate or " *
        ":verified, got $(repr(global_bound))"))
    marginal_prices === :decomposed && throw(ArgumentError(
        "solve_multiperiod_opf: marginal_prices=:decomposed is not supported; " *
        "the decomposition differentiates one snapshot's objective, not the " *
        "duration-weighted sum. Use marginal_prices=true."))
    want_prices = _wants_marginal_prices(marginal_prices)
    T = length(nets)
    dur = BMOPFTools._multiperiod_durations(duration_hours, T)
    units = _check_multiperiod_storage(storage, nets)
    ramp_limits = _check_multiperiod_ramps(ramps, nets)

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
        coupling_hook! === nothing && _built_from_data(model_hook!, build_spec) &&
            _refuse_unsupplied_islands(ctx.net, "solve_multiperiod_opf, period $k")
        model_hook! === nothing || model_hook!(ctx, k)
        # This period's duals are read per hour (see `_objective_weight`).
        ctx.extension_state[_OBJECTIVE_WEIGHT_KEY] = dur[k]
        ctx
    end

    built = [_add_multiperiod_storage!(model, ctxs, nets, dur, s) for s in units]
    built_ramps = [_add_multiperiod_ramp!(model, ctxs, nets, dur, r) for r in ramp_limits]

    objective = JuMP.@expression(model,
        sum(dur[k] * BMOPFTools.generation_cost(ctxs[k]) for k in 1:T))
    extra = coupling_hook! === nothing ? nothing : coupling_hook!(model, ctxs)
    if extra === nothing
        JuMP.@objective(model, Min, objective)
    else
        JuMP.@objective(model, Min, objective + extra)
    end

    default_objective = model_hook! === nothing && coupling_hook! === nothing &&
        isempty(build_spec.coefficient_providers) &&
        isempty(build_spec.family_builders) && isempty(build_spec.component_builders)
    # Each period enters the objective only as its weighted generation cost, so
    # its prices are generation-cost prices (read per hour by the weight).
    default_objective && foreach(c -> c.extension_state[_OBJECTIVE_KIND_KEY] =
                                 :generation_cost, ctxs)

    # Before the solve: a case that cannot be hashed must not cost a solution.
    period_case_sha256 = [BMOPFTools.case_sha256(n) for n in nets]

    BMOPFTools.optimize_opf!(ctxs...)

    # One profile and one read of the primal values of the joint model, shared
    # by every period: per period, each would scan all T periods' rows and
    # variables, T times over.
    profile = _optimization_profile(model; per_unit=ctxs[1].bases !== nothing)
    reader = _has_primal_values(model) ? _primal_reader(model) : nothing
    # The price report's sensitivity gate scans every row of the model; read it
    # once. A weakly active limit in any period flags every period's prices:
    # the periods are coupled, so any period's sensitivity can depend on it.
    weak = want_prices && _has_duals(model) ? _price_weak_activity(model) : nothing
    optimality = _SharedOptimalitySystem(ctxs)
    periods = [_extract_result(c; opt_profile=profile, reader,
                               marginal_prices=want_prices, weak_activity=weak,
                               optimality, duals)
               for c in ctxs]
    solved = JuMP.has_values(model)
    # Energy values are multipliers of a local optimum, as prices are: read
    # them only from a solved model (an infeasible stop can return duals).
    solved_duals = solved && JuMP.termination_status(model) in (MOI.OPTIMAL,
        MOI.LOCALLY_SOLVED, MOI.ALMOST_OPTIMAL, MOI.ALMOST_LOCALLY_SOLVED) &&
        _has_duals(model)
    rates = solved ?
        [JuMP.value(BMOPFTools.generation_cost(c)) for c in ctxs] : fill(NaN, T)
    for k in 1:T
        # A period result reads as a snapshot result: its own cost rate, not
        # the joint objective extract_result reports from the shared model.
        periods[k]["objective"] = rates[k]
    end

    provenance = _result_provenance(model; case_sha256=nothing, t_index,
        problem=:multiperiod_opf, per_unit=_is_per_unit_solve(per_unit, scaling_policy),
        solver_options, droop_encoding,
        objective=default_objective ? "duration_weighted_generation_cost" : "custom")
    provenance["period_case_sha256"] = period_case_sha256

    # The bound reads every variable, row and the objective of the model, so
    # through any one period's context it bounds the joint problem: the total
    # cost over the horizon, storage and ramps included.
    bound = nothing
    if global_bound !== false
        bound = BMOPFTools.global_bound_to_dict(BMOPFTools.bound_opf_global_optimum(
            ctxs[1]; method=global_bound === true ? :estimate : global_bound))
        bound["scope"] = "joint"
        bound["period_case_sha256"] = provenance["period_case_sha256"]
    end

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
        "storage" => Dict{String,Any}(b.storage.ibr => _storage_result(b, solved, solved_duals)
                                      for b in built),
        "ramps" => [_ramp_result(b, solved) for b in built_ramps],
        "provenance" => provenance,
        (bound === nothing ? () : ("global_bound" => bound,))...,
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
    sort!(keys; by=key -> key.index)    # one sum, whatever the hash order
    isempty(keys) && throw(ArgumentError(
        "solve_multiperiod_opf: IBR '$ibr' has no active-power variable in the model"))
    return sum(BMOPFTools.opf_object(ctx, key) for key in keys)
end

# A bound on the IBR's power magnitude in watts that holds in every period, for
# the split charge and discharge powers: the sum of its apparent-power ratings,
# else of its largest active-power limits; `nothing` when some period has neither.
# A set with an infinite entry (a coil without a limit) bounds nothing and is
# passed over, and ratings far above the active-power limits of every period give
# way to those (`_power_row_scale`). `ibrs` holds the device in each period: a
# time series can change its limits.
function _ibr_power_bound_w(ibrs)
    function rating(ibr)
        smax = get(ibr, "s_max", nothing)
        smax isa AbstractVector && !isempty(smax) ? sum(Float64, smax) : Inf
    end
    function box(ibr)
        pmin = get(ibr, "p_min", nothing); pmax = get(ibr, "p_max", nothing)
        (pmin isa AbstractVector && pmax isa AbstractVector) || return Inf
        sum(max(abs(Float64(a)), abs(Float64(b))) for (a, b) in zip(pmin, pmax); init=0.0)
    end
    largest_box = maximum(box, ibrs)
    bound = maximum(ibr -> isfinite(rating(ibr)) ? rating(ibr) : box(ibr), ibrs)
    0 < largest_box && bound > _RATING_SCALE_RATIO * largest_box && return largest_box
    return isfinite(bound) ? bound : nothing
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
    bound_w = _ibr_power_bound_w([n["ibr"][id] for n in nets])
    # A bound can be a very large number that stands for "no limit": it stays
    # the bound, but does not scale the rows (`_UNBOXED_RATING_CAP_VA`).
    pw = bound_w === nothing ? pb[1] : min(bound_w, _UNBOXED_RATING_CAP_VA)

    e = JuMP.@variable(model, [1:T+1], base_name = "mp_energy_$(id)",
                       lower_bound = s.min_energy_wh / eu, upper_bound = 1.0)
    start = something(s.initial_energy_wh, (s.min_energy_wh + s.energy_capacity_wh) / 2)
    foreach(v -> JuMP.set_start_value(v, start / eu), e)
    s.initial_energy_wh === nothing || JuMP.fix(e[1], s.initial_energy_wh / eu; force=true)

    pch = pdis = nothing
    balance = Vector{JuMP.ConstraintRef}(undef, T)
    if BMOPFTools._storage_is_lossless(s)
        for k in 1:T
            balance[k] = JuMP.@constraint(model,
                e[k+1] == e[k] - dur[k] * (pb[k] / eu) * P[k])
        end
    else
        ub = bound_w === nothing ? nothing : pw == bound_w ? 1.0 : bound_w / pw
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
            balance[k] = JuMP.@constraint(model, e[k+1] == e[k] +
                dur[k] * (pw / eu) * (ηc * pch[k] - pdis[k] / ηd))
        end
    end
    if s.final_energy_wh === :cyclic
        JuMP.@constraint(model, e[T+1] == e[1])
    elseif s.final_energy_wh isa Float64
        JuMP.@constraint(model, e[T+1] >= s.final_energy_wh / eu)
    end
    return (storage=s, e=e, P=P, pch=pch, pdis=pdis, pb=pb, eu=eu, pw=pw,
            bound_w=bound_w, balance=balance)
end

function _has_duals(model)
    try
        return JuMP.has_duals(model)
    catch err
        _rethrow_fatal(err)
        return false
    end
end

function _storage_result(b, solved::Bool, duals::Bool=false)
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
    if duals
        # Row k is e[k+1] - e[k] - (energy moved in period k) == 0 in units of
        # the capacity. Raising its right-hand side by ε puts ε·capacity Wh
        # into the store during period k, so ∂cost/∂Wh = dual/capacity
        # (minimization); its value is the cost saved, the negative of that.
        out["energy_value_per_kwh"] =
            [-1000.0 * JuMP.dual(row) / b.eu for row in b.balance]
    end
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

# ── Device active power ──────────────────────────────────────────────────────
# The same per-phase terms `_generation_cost_expr` prices (objective.jl):
# Δv·c over the device's phase positions, referenced to its neutral (or, for a
# DELTA generator, to the next terminal).

_ramp_collection(kind::Symbol) = kind === :generator ? "generator" :
    kind === :ibr ? "ibr" : "voltage_source"

function BMOPFTools.opf_device_active_power(ctx::OpfContext, kind::Symbol, id::AbstractString)
    id = String(id)
    kind in BMOPFTools._RAMP_KINDS || throw(ArgumentError(
        "opf_device_active_power: kind must be one of " *
        "$(join(repr.(BMOPFTools._RAMP_KINDS), ", ")), got $(repr(kind))"))
    kind === :ibr && return _ibr_total_active_power(ctx, id)
    dev = get(get(ctx.net, _ramp_collection(kind), Dict()), id, nothing)
    dev isa Dict || throw(ArgumentError(
        "opf_device_active_power: no $(_ramp_collection(kind)) '$id' in the model"))
    model = ctx.model
    vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
    nlabels = BMOPFTools._neutral_labels(ctx.net)
    bus = get(dev, "bus", "")
    tm = Vector{String}(get(dev, "terminal_map", String[]))
    cfg = get(dev, "configuration", "WYE")
    dv(t_ph, t_ref) = t_ref === nothing ? (vr[(bus, t_ph)], vi[(bus, t_ph)]) :
        (@expression(model, vr[(bus, t_ph)] - vr[(bus, t_ref)]),
         @expression(model, vi[(bus, t_ph)] - vi[(bus, t_ref)]))
    P = JuMP.QuadExpr()
    if kind === :generator
        cr = ctx.vars[:crg]; ci = ctx.vars[:cig]
        ph_pos, n_pos = _generator_positions(tm, cfg, nlabels)
        t_n = n_pos === nothing ? nothing : tm[n_pos]
        for (idx, ph) in enumerate(ph_pos)
            t_ref = cfg == "DELTA" ? tm[(ph % length(tm)) + 1] : t_n
            dvr, dvi = dv(tm[ph], t_ref)
            JuMP.add_to_expression!(P, @expression(model,
                dvr * cr[(id, idx)] + dvi * ci[(id, idx)]))
        end
    else
        cfg in ("WYE", "SINGLE_PHASE") || throw(ArgumentError(
            "opf_device_active_power: voltage source '$id' has configuration " *
            "$cfg; only WYE and SINGLE_PHASE are supported"))
        cr = ctx.vars[:cr_src]; ci = ctx.vars[:ci_src]
        ph_pos = _phase_positions(tm, nlabels)
        n_pos = _neutral_pos(tm, nlabels)
        t_n = n_pos !== nothing ? tm[n_pos] :
            BMOPFTools._declared_bus_neutral(BMOPFTools._terminal_roles(ctx.net),
                get(get(ctx.net, "bus", Dict()), bus, nothing))
        for (idx, ph) in enumerate(ph_pos)
            dvr, dvi = dv(tm[ph], t_n)
            JuMP.add_to_expression!(P, @expression(model,
                dvr * cr[(id, idx)] + dvi * ci[(id, idx)]))
        end
    end
    return P
end

# ── Ramp limits ──────────────────────────────────────────────────────────────

function _check_multiperiod_ramps(ramps, nets)
    out = BMOPFTools.MultiperiodRamp[]
    for r in ramps
        r isa BMOPFTools.MultiperiodRamp || throw(ArgumentError(
            "solve_multiperiod_opf: `ramps` entries must be MultiperiodRamp, " *
            "got $(typeof(r))"))
        any(o -> o.kind === r.kind && o.device == r.device, out) && throw(ArgumentError(
            "solve_multiperiod_opf: more than one ramp limit on $(r.kind) '$(r.device)'"))
        coll = _ramp_collection(r.kind)
        for (k, n) in enumerate(nets)
            dev = get(get(n, coll, Dict()), r.device, nothing)
            dev isa Dict || throw(ArgumentError(
                "solve_multiperiod_opf: ramp device $coll '$(r.device)' is not in period $k"))
            if r.kind === :voltage_source
                cfg = get(dev, "configuration", "WYE")
                cfg in ("WYE", "SINGLE_PHASE") || throw(ArgumentError(
                    "solve_multiperiod_opf: ramp on voltage source '$(r.device)' " *
                    "with configuration $cfg is not supported"))
            end
        end
        push!(out, r)
    end
    return out
end

# A power scale for a device's ramp rows (W): its apparent-power rating or its
# largest active-power limit, else 1 kW. The rows are exact to about 1e-8 of it,
# so it must be finite (an infinite entry would turn them into 0 == p and
# 0 <= 0), and a rating far above the active-power limits is left out, as in
# `_power_row_scale`.
function _device_power_scale_w(dev::Dict)
    smax = get(dev, "s_max", nothing)
    rating = smax isa AbstractVector && all(isfinite, smax) ? sum(abs, Float64.(smax); init=0.0) : 0.0
    lims = Float64[]
    for key in ("p_max", "p_min")
        v = get(dev, key, nothing)
        v isa AbstractVector && append!(lims, abs.(Float64.(v)))
        v isa Real && push!(lims, abs(Float64(v)))
    end
    filter!(isfinite, lims)
    s = isempty(lims) ? 0.0 : sum(lims) / (length(lims) > 1 ? 2 : 1)
    s > 0 && return 0 < rating <= _RATING_SCALE_RATIO * s ? rating : s
    return rating > 0 ? min(rating, _UNBOXED_RATING_CAP_VA) : 1e3
end

function _add_multiperiod_ramp!(model, ctxs, nets, dur, r::BMOPFTools.MultiperiodRamp)
    T = length(ctxs)
    coll = _ramp_collection(r.kind)
    dev1 = nets[1][coll][r.device]
    bus = String(dev1["bus"])
    pb = [Float64(BMOPFTools.opf_coordinate_bases(c, bus).power) for c in ctxs]
    ref = maximum(_device_power_scale_w(n[coll][r.device]) for n in nets)
    # One variable per period for the device's power in units of `ref` watts,
    # so the ramp rows are linear and O(1) whatever the network's power base.
    p = JuMP.@variable(model, [1:T], base_name = "mp_ramp_p_$(r.kind)_$(r.device)")
    for k in 1:T
        expr = BMOPFTools.opf_device_active_power(ctxs[k], r.kind, r.device)
        JuMP.@constraint(model, p[k] == (pb[k] / ref) * expr)
    end
    τ = [k == 0 ? dur[1] : (dur[k] + dur[k+1]) / 2 for k in 0:T-1]
    rows!(Δ, τk) = begin
        r.up_w_per_h === nothing || JuMP.@constraint(model, Δ <= r.up_w_per_h * τk / ref)
        r.down_w_per_h === nothing || JuMP.@constraint(model, -Δ <= r.down_w_per_h * τk / ref)
    end
    r.initial_power_w === nothing || rows!(p[1] - r.initial_power_w / ref, τ[1])
    for k in 1:T-1
        rows!(p[k+1] - p[k], τ[k+1])
    end
    return (ramp=r, p=p, ref=ref, τ=τ)
end

function _ramp_result(b, solved::Bool)
    r = b.ramp
    out = Dict{String,Any}(
        "kind" => string(r.kind), "device" => r.device,
        "up_w_per_h" => r.up_w_per_h, "down_w_per_h" => r.down_w_per_h,
        "initial_power_w" => r.initial_power_w,
        "interval_hours" => r.initial_power_w === nothing ? b.τ[2:end] : b.τ,
    )
    solved || return out
    P = JuMP.value.(b.p) .* b.ref
    out["power_w"] = P
    out["change_w"] = r.initial_power_w === nothing ? diff(P) :
        diff(vcat(r.initial_power_w, P))
    return out
end

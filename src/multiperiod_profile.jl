# profile_multiperiod_solution: check a multiperiod result period by period
# (profile_solution) and across periods (storage energy, ramp limits). The
# cross-period checks recompute every quantity from the periods' SI device
# powers and the caller's storage and ramp values; they read the result's own
# storage and ramp blocks only to compare against that recomputation.

"""
    MultiperiodSolutionReport

Returned by [`profile_multiperiod_solution`](@ref).

- `periods` — one [`SolutionReport`](@ref) per period, from
  [`profile_solution`](@ref) on that period's network.
- `results` — `"storage"` (per IBR id: the recomputed energy trajectory and the
  checks), `"ramps"` (per limit: the recomputed powers, changes and limits) and
  `"verdict"` (see below).
- `findings` — the cross-period Findings (section `:multiperiod`).

`errors(report)`, `warnings(report)` and `infos(report)` collect the Findings of every period
and the cross-period ones.
"""
struct MultiperiodSolutionReport
    periods::Vector{SolutionReport}
    results::Dict{String,Any}
    findings::Vector{Finding}
end

errors(r::MultiperiodSolutionReport) =
    vcat(errors(r.findings), (errors(p) for p in r.periods)...)
warnings(r::MultiperiodSolutionReport) =
    vcat(warnings(r.findings), (warnings(p) for p in r.periods)...)
infos(r::MultiperiodSolutionReport) =
    vcat(infos(r.findings), (infos(p) for p in r.periods)...)

"""
    profile_multiperiod_solution(net, result; storage=(), ramps=(),
                                 config=BMOPFTools._DEFAULT_CONFIG)
        -> MultiperiodSolutionReport
    profile_multiperiod_solution(nets::AbstractVector, result; kwargs...)

Check a [`solve_multiperiod_opf`](@ref) result, or any result of the same
layout. Pass the same `storage` and `ramps` the solve used: they state what the
result must satisfy, and the profiler does not take them from the result.

Each period is profiled with [`profile_solution`](@ref) on its own network (the
time-series step `result["t_index"][k]` of `net`, or `nets[k]`). Across periods
the profiler recomputes, from the periods' SI results:

- per storage unit, the IBR's net discharge in each period (the sum of its
  coils' `pg`), and from it and `result["duration_hours"]` the energy
  trajectory, starting from the result's reported start energy. For efficiencies
  below 1 it uses the result's reported charge and discharge powers, after
  checking that they sum to the IBR's power. It checks the trajectory against
  the reported one (`E.MP.ENERGY_RECURSION`), against the energy band
  (`E.MP.ENERGY_BOUND`) and against the start and end conditions
  (`E.MP.ENERGY_END_CONDITION`), and reports simultaneous charging and
  discharging (`W.MP.SIMULTANEOUS_CHARGE`);
- per ramp limit, the device's total power in each period and the change
  between consecutive periods, against the rate times the time between period
  midpoints (`E.MP.RAMP_VIOLATION`, `I.MP.RAMP_ACTIVE`).

Missing data (a period result without the device, a storage unit the result
does not report, durations that do not match the periods) raise
`W.MP.UNASSESSED` and leave the verdict indeterminate.

Tolerances come from the `[solution]` section of `config`: energies use
`bound_violation_rtol` of the capacity with `bound_violation_abs` (Wh) as a
floor; powers and ramp changes use `power_bound_abs` (W) plus
`bound_violation_rtol` of the limit; `active_fraction` marks an active ramp.

`results["verdict"]["status"]` is `"failed"` when a period fails or a
cross-period ERROR is raised, `"indeterminate"` when a period is indeterminate
or a cross-period check could not be made, and `"checks_passed"` otherwise.
Like `profile_solution`, this states that checks hold at the stated
tolerances; it does not certify optimality.
"""
function profile_multiperiod_solution(net::Dict{String,Any}, result::Dict{String,Any};
                                      kwargs...)
    steps = get(result, "t_index", nothing)
    steps isa AbstractVector || throw(ArgumentError(
        "profile_multiperiod_solution: the result has no `t_index` steps; pass " *
        "the period networks as a vector instead"))
    is_timeseries(net) || throw(ArgumentError(
        "profile_multiperiod_solution: the result names time-series steps but " *
        "the network has no referenced time_series profile"))
    nets = [get_snapshot(net, Int(t)) for t in steps]
    return _profile_multiperiod(nets, result; kwargs...)
end

function profile_multiperiod_solution(nets::AbstractVector, result::Dict{String,Any};
                                      kwargs...)
    all(n -> n isa Dict{String,Any}, nets) || throw(ArgumentError(
        "profile_multiperiod_solution: every period network must be a Dict{String,Any}"))
    return _profile_multiperiod(Vector{Dict{String,Any}}(nets), result; kwargs...)
end

export MultiperiodSolutionReport, profile_multiperiod_solution

function _profile_multiperiod(nets::Vector{Dict{String,Any}}, result::Dict{String,Any};
                              storage=(), ramps=(), config::Dict=_DEFAULT_CONFIG)
    _check_config(config)
    t = _solution_tolerances(config)
    tol = (bound_violation_rtol = t["bound_violation_rtol"],
           bound_violation_abs = t["bound_violation_abs"],
           power_bound_abs = t["power_bound_abs"],
           active_fraction = t["active_fraction"])
    findings = Finding[]
    periods_res = get(result, "periods", nothing)
    periods_res isa AbstractVector || throw(ArgumentError(
        "profile_multiperiod_solution: the result has no `periods` vector"))
    length(periods_res) == length(nets) || throw(ArgumentError(
        "profile_multiperiod_solution: the result has $(length(periods_res)) " *
        "periods for $(length(nets)) networks"))
    T = length(nets)
    period_reports = [profile_solution(nets[k], Dict{String,Any}(periods_res[k]); config)
                      for k in 1:T]

    dur = get(result, "duration_hours", nothing)
    durations_ok = dur isa AbstractVector && length(dur) == T &&
        all(d -> d isa Real && isfinite(d) && d > 0, dur)
    if !durations_ok
        push!(findings, Finding(WARNING, "W.MP.UNASSESSED", :multiperiod, :network, nothing,
            "The result has no positive duration_hours for each of its $T periods, " *
            "so storage energy and ramp limits are not assessed.",
            Dict{String,Any}("reason" => "duration_hours")))
    end

    storage_out = Dict{String,Any}()
    ramp_out = Dict{String,Any}[]
    if durations_ok
        d = Float64.(dur)
        for s in storage
            s isa MultiperiodStorage || throw(ArgumentError(
                "profile_multiperiod_solution: `storage` entries must be MultiperiodStorage"))
            storage_out[s.ibr] = _mp_profile_storage(s, periods_res, result, d, tol, findings)
        end
        for r in ramps
            r isa MultiperiodRamp || throw(ArgumentError(
                "profile_multiperiod_solution: `ramps` entries must be MultiperiodRamp"))
            push!(ramp_out, _mp_profile_ramp(r, periods_res, d, tol, findings))
        end
    end

    period_status = [String(p.results[:verdict]["status"]) for p in period_reports]
    failing = sort(unique(f.code for f in findings if f.severity == ERROR))
    status = if any(==("failed"), period_status) || !isempty(failing)
        "failed"
    elseif any(==("indeterminate"), period_status) ||
           any(f -> f.code == "W.MP.UNASSESSED", findings)
        "indeterminate"
    else
        "checks_passed"
    end
    verdict = Dict{String,Any}(
        "status" => status,
        "period_status" => period_status,
        "failing_codes" => failing,
        "tolerances" => Dict{String,Any}(
            "bound_violation_rtol" => tol.bound_violation_rtol,
            "bound_violation_abs" => tol.bound_violation_abs,
            "power_bound_abs" => tol.power_bound_abs,
            "active_fraction" => tol.active_fraction),
    )
    results = Dict{String,Any}("storage" => storage_out, "ramps" => ramp_out,
                               "verdict" => verdict)
    return MultiperiodSolutionReport(period_reports, results, findings)
end

# The total active power of one device in a period result (W), or `nothing`
# when the result does not report it. Field names follow the result layout:
# `pg` for generators and IBRs, `ps` for voltage sources.
function _mp_device_power(period::AbstractDict, collection::String, id::String)
    dev = get(get(period, collection, Dict()), id, nothing)
    dev isa AbstractDict || return nothing
    field = collection == "voltage_source" ? "ps" : "pg"
    total = 0.0
    found = false
    for ph in values(dev)
        ph isa AbstractDict || continue
        v = get(ph, field, nothing)
        v isa Real || return nothing
        total += Float64(v)
        found = true
    end
    return found ? total : nothing
end

_mp_energy_tol(s::MultiperiodStorage, tol) =
    max(tol.bound_violation_abs, tol.bound_violation_rtol * s.energy_capacity_wh)
_mp_power_tol(limit::Real, tol) =
    tol.power_bound_abs + tol.bound_violation_rtol * abs(limit)

function _mp_unassessed!(findings, ctype, id, msg, reason)
    push!(findings, Finding(WARNING, "W.MP.UNASSESSED", :multiperiod, ctype, id, msg,
        Dict{String,Any}("reason" => reason)))
end

function _mp_profile_storage(s::MultiperiodStorage, periods, result, d, tol, findings)
    T = length(periods)
    out = Dict{String,Any}("ibr" => s.ibr, "assessed" => false)
    P = [_mp_device_power(periods[k], "ibr", s.ibr) for k in 1:T]
    if any(isnothing, P)
        _mp_unassessed!(findings, :ibr, s.ibr,
            "IBR $(s.ibr) is missing from at least one period result, so its stored " *
            "energy is not assessed.", "device_missing")
        return out
    end
    P = Float64.(P)
    reported = get(get(get(result, "storage", Dict()), s.ibr, Dict()), "energy_wh", nothing)
    if !(reported isa AbstractVector && length(reported) == T + 1)
        _mp_unassessed!(findings, :ibr, s.ibr,
            "The result reports no energy trajectory of T + 1 values for storage " *
            "$(s.ibr), so its stored energy is not assessed.", "energy_missing")
        return out
    end
    reported = Float64.(reported)
    etol = _mp_energy_tol(s, tol)
    out["power_w"] = P

    # Energy change per period, recomputed from the IBR's power.
    ΔE = if _storage_is_lossless(s)
        -d .* P
    else
        blk = result["storage"][s.ibr]
        ch = get(blk, "charge_w", nothing); dis = get(blk, "discharge_w", nothing)
        if !(ch isa AbstractVector && dis isa AbstractVector &&
             length(ch) == T && length(dis) == T)
            _mp_unassessed!(findings, :ibr, s.ibr,
                "Storage $(s.ibr) has efficiencies below 1 but the result reports no " *
                "charge and discharge powers, so its stored energy is not assessed.",
                "split_missing")
            return out
        end
        ch = Float64.(ch); dis = Float64.(dis)
        for k in 1:T
            mismatch = abs((dis[k] - ch[k]) - P[k])
            if mismatch > _mp_power_tol(P[k], tol)
                push!(findings, Finding(ERROR, "E.MP.ENERGY_RECURSION", :multiperiod,
                    :ibr, s.ibr,
                    "Storage $(s.ibr), period $k: reported discharge minus charge " *
                    "($(round(dis[k] - ch[k]; digits=3)) W) differs from the IBR's " *
                    "power ($(round(P[k]; digits=3)) W).",
                    Dict{String,Any}("period" => k, "kind" => "power_split",
                                     "mismatch_w" => mismatch)))
            end
            sim = min(ch[k], dis[k])
            if sim > tol.power_bound_abs
                push!(findings, Finding(WARNING, "W.MP.SIMULTANEOUS_CHARGE", :multiperiod,
                    :ibr, s.ibr,
                    "Storage $(s.ibr) charges and discharges at the same time in " *
                    "period $k ($(round(sim; digits=3)) W both ways), which wastes " *
                    "energy and cannot be realized as reported.",
                    Dict{String,Any}("period" => k, "simultaneous_w" => sim)))
            end
        end
        d .* (s.charge_efficiency .* ch .- dis ./ s.discharge_efficiency)
    end
    E = vcat(reported[1], reported[1] .+ cumsum(ΔE))
    out["energy_wh"] = E
    out["assessed"] = true

    worst = maximum(abs.(E .- reported))
    worst > etol && push!(findings, Finding(ERROR, "E.MP.ENERGY_RECURSION", :multiperiod,
        :ibr, s.ibr,
        "Storage $(s.ibr): the reported energy trajectory differs from the one " *
        "recomputed from the IBR's power by up to $(round(worst; digits=3)) Wh.",
        Dict{String,Any}("kind" => "trajectory", "max_mismatch_wh" => worst,
                         "tolerance_wh" => etol)))
    for (k, e) in enumerate(E)
        if e < s.min_energy_wh - etol || e > s.energy_capacity_wh + etol
            push!(findings, Finding(ERROR, "E.MP.ENERGY_BOUND", :multiperiod, :ibr, s.ibr,
                "Storage $(s.ibr) holds $(round(e; digits=3)) Wh at the start of " *
                "period $k, outside [$(s.min_energy_wh), $(s.energy_capacity_wh)] Wh.",
                Dict{String,Any}("index" => k, "energy_wh" => e,
                                 "min_energy_wh" => s.min_energy_wh,
                                 "energy_capacity_wh" => s.energy_capacity_wh)))
        end
    end
    end_problem = nothing
    if s.initial_energy_wh !== nothing && abs(E[1] - s.initial_energy_wh) > etol
        end_problem = ("start", "starts with $(round(E[1]; digits=3)) Wh, not the " *
                       "declared $(s.initial_energy_wh) Wh")
    elseif s.final_energy_wh === :cyclic && abs(E[end] - E[1]) > etol
        end_problem = ("cyclic", "ends with $(round(E[end]; digits=3)) Wh but started " *
                       "with $(round(E[1]; digits=3)) Wh")
    elseif s.final_energy_wh isa Float64 && E[end] < s.final_energy_wh - etol
        end_problem = ("final", "ends with $(round(E[end]; digits=3)) Wh, below the " *
                       "required $(s.final_energy_wh) Wh")
    end
    end_problem === nothing || push!(findings, Finding(ERROR, "E.MP.ENERGY_END_CONDITION",
        :multiperiod, :ibr, s.ibr, "Storage $(s.ibr) $(end_problem[2]).",
        Dict{String,Any}("condition" => end_problem[1], "energy_wh" => E)))
    return out
end

function _mp_profile_ramp(r::MultiperiodRamp, periods, d, tol, findings)
    T = length(periods)
    coll = r.kind === :generator ? "generator" : r.kind === :ibr ? "ibr" : "voltage_source"
    out = Dict{String,Any}("kind" => string(r.kind), "device" => r.device,
                           "assessed" => false)
    P = [_mp_device_power(periods[k], coll, r.device) for k in 1:T]
    if any(isnothing, P)
        _mp_unassessed!(findings, r.kind, r.device,
            "The $coll $(r.device) is missing from at least one period result, so its " *
            "ramp limit is not assessed.", "device_missing")
        return out
    end
    P = Float64.(P)
    # Steps: (previous power, power, interval, label) between period midpoints.
    steps = Tuple{Float64,Float64,Float64,Int}[]
    r.initial_power_w === nothing || push!(steps, (r.initial_power_w, P[1], d[1], 1))
    for k in 1:T-1
        push!(steps, (P[k], P[k+1], (d[k] + d[k+1]) / 2, k + 1))
    end
    out["power_w"] = P
    out["change_w"] = [b - a for (a, b, _, _) in steps]
    out["interval_hours"] = [τ for (_, _, τ, _) in steps]
    out["assessed"] = true
    for (a, b, τ, k) in steps
        Δ = b - a
        for (dir, rate, sgn) in (("up", r.up_w_per_h, 1), ("down", r.down_w_per_h, -1))
            rate === nothing && continue
            limit = rate * τ
            excess = sgn * Δ - limit
            if excess > _mp_power_tol(limit, tol)
                push!(findings, Finding(ERROR, "E.MP.RAMP_VIOLATION", :multiperiod,
                    r.kind, r.device,
                    "The $coll $(r.device) changes by $(round(Δ; digits=3)) W into " *
                    "period $k, beyond its $dir-ramp limit of $(round(limit; digits=3)) W " *
                    "over $(τ) h.",
                    Dict{String,Any}("period" => k, "direction" => dir,
                                     "change_w" => Δ, "limit_w" => limit,
                                     "interval_hours" => τ)))
            elseif limit > 0 && sgn * Δ >= (1 - tol.active_fraction) * limit
                push!(findings, Finding(INFO, "I.MP.RAMP_ACTIVE", :multiperiod,
                    r.kind, r.device,
                    "The $coll $(r.device) is at its $dir-ramp limit into period $k " *
                    "($(round(Δ; digits=3)) W of $(round(limit; digits=3)) W).",
                    Dict{String,Any}("period" => k, "direction" => dir,
                                     "change_w" => Δ, "limit_w" => limit)))
            end
        end
    end
    return out
end

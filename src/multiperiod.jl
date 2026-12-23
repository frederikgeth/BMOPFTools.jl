# Multiperiod OPF: the coupling data that the BMOPF JSON data model does not
# carry, as typed Julia values. The solver lives in BMOPFOpfExt
# (ext/BMOPFOpfExt/multiperiod.jl); this file has no JuMP dependency.

"""
    MultiperiodStorage(; ibr, energy_capacity_wh, initial_energy_wh=nothing,
                       final_energy_wh=:cyclic, min_energy_wh=0.0,
                       charge_efficiency=1.0, discharge_efficiency=1.0)

An energy state attached to an existing inverter-based resource (`ibr`) for
[`solve_multiperiod_opf`](@ref). The IBR keeps its own inverter model (ratings,
power boxes, control laws); this value adds only the stored energy and the
recursion that links one period to the next.

The IBR's total active-power injection `P_t` (sum over its coils, positive into
the network) is the battery's net discharge. Charging is a negative injection,
so the IBR must allow `p_min < 0` to charge. With `dc_link_coupled = true` it
also needs `p_dc_min < 0`: an absent `p_dc_min` is read as zero, and
[`augment_case`](@ref) fills it for a `BATTERY`.

Fields, in SI units:

- `ibr` — id of the IBR in every period's network.
- `energy_capacity_wh` — usable energy at the top of the band (Wh), `> 0`.
- `min_energy_wh` — energy at the bottom of the band (Wh), `0 ≤ min < capacity`.
- `initial_energy_wh` — energy at the start of the first period, or `nothing`
  to let the optimizer choose it (only with a cyclic end condition).
- `final_energy_wh` — `:cyclic` (end equals start), a number (the end energy is
  at least this value), or `nothing` (end energy free within the band).
- `charge_efficiency`, `discharge_efficiency` — in `(0, 1]`.

With both efficiencies equal to 1 the energy recursion is
`E[t+1] = E[t] − Δt[t]·P_t`, exact. With either below 1 the injection is split
into charge and discharge powers `P_t = p_dis − p_ch` with `p_ch, p_dis ≥ 0` and
`E[t+1] = E[t] + Δt[t]·(η_ch·p_ch − p_dis/η_dis)`. That split is a convex
relaxation: it allows charging and discharging in the same period, which wastes
energy and is chosen only when wasting energy lowers the cost (for example under
negative prices). The result reports the largest simultaneous power and marks
the storage `"simultaneous"` when it is not negligible; such a schedule is not
physically realizable as reported.
"""
struct MultiperiodStorage
    ibr::String
    energy_capacity_wh::Float64
    min_energy_wh::Float64
    initial_energy_wh::Union{Float64,Nothing}
    final_energy_wh::Union{Float64,Symbol,Nothing}
    charge_efficiency::Float64
    discharge_efficiency::Float64

    function MultiperiodStorage(ibr::AbstractString, energy_capacity_wh::Real,
                                min_energy_wh::Real,
                                initial_energy_wh::Union{Real,Nothing},
                                final_energy_wh::Union{Real,Symbol,Nothing},
                                charge_efficiency::Real,
                                discharge_efficiency::Real)
        isempty(ibr) && throw(ArgumentError("MultiperiodStorage: ibr id is empty"))
        cap = Float64(energy_capacity_wh)
        emin = Float64(min_energy_wh)
        (isfinite(cap) && cap > 0) || throw(ArgumentError(
            "MultiperiodStorage '$ibr': energy_capacity_wh must be finite and " *
            "positive, got $energy_capacity_wh"))
        (isfinite(emin) && 0 <= emin < cap) || throw(ArgumentError(
            "MultiperiodStorage '$ibr': min_energy_wh must satisfy " *
            "0 ≤ min_energy_wh < energy_capacity_wh, got $min_energy_wh"))
        for (name, η) in (("charge_efficiency", charge_efficiency),
                          ("discharge_efficiency", discharge_efficiency))
            (isfinite(η) && 0 < η <= 1) || throw(ArgumentError(
                "MultiperiodStorage '$ibr': $name must be in (0, 1], got $η"))
        end
        e0 = initial_energy_wh === nothing ? nothing : Float64(initial_energy_wh)
        e0 === nothing || (emin <= e0 <= cap) || throw(ArgumentError(
            "MultiperiodStorage '$ibr': initial_energy_wh $e0 is outside " *
            "[$emin, $cap] Wh"))
        ef = if final_energy_wh isa Symbol
            final_energy_wh === :cyclic || throw(ArgumentError(
                "MultiperiodStorage '$ibr': final_energy_wh must be :cyclic, " *
                "a number or nothing, got :$final_energy_wh"))
            :cyclic
        elseif final_energy_wh === nothing
            nothing
        else
            v = Float64(final_energy_wh)
            (emin <= v <= cap) || throw(ArgumentError(
                "MultiperiodStorage '$ibr': final_energy_wh $v is outside " *
                "[$emin, $cap] Wh"))
            v
        end
        e0 === nothing && ef !== :cyclic && throw(ArgumentError(
            "MultiperiodStorage '$ibr': initial_energy_wh may be left free " *
            "(nothing) only with final_energy_wh = :cyclic"))
        new(String(ibr), cap, emin, e0, ef, Float64(charge_efficiency),
            Float64(discharge_efficiency))
    end
end

MultiperiodStorage(; ibr::AbstractString, energy_capacity_wh::Real,
                   initial_energy_wh::Union{Real,Nothing}=nothing,
                   final_energy_wh::Union{Real,Symbol,Nothing}=:cyclic,
                   min_energy_wh::Real=0.0, charge_efficiency::Real=1.0,
                   discharge_efficiency::Real=1.0) =
    MultiperiodStorage(ibr, energy_capacity_wh, min_energy_wh, initial_energy_wh,
                       final_energy_wh, charge_efficiency, discharge_efficiency)

export MultiperiodStorage

const _RAMP_KINDS = (:generator, :ibr, :voltage_source)

"""
    MultiperiodRamp(; device, kind, up_w_per_h=nothing, down_w_per_h=nothing,
                    initial_power_w=nothing)

A ramp-rate limit on one device's total active power for
[`solve_multiperiod_opf`](@ref). `kind` is `:generator`, `:ibr` or
`:voltage_source`; `device` is its id in every period's network.

The power ``P_k`` of period ``k`` is the device's total active power summed
over its phases, in W: an injection for a generator or IBR, the power the
source delivers into the network for a voltage source (the quantity its
`cost` prices). Periods carry average powers, so a change between consecutive
periods is spread over the time between their midpoints,
``\\tau_k = (d_k + d_{k+1})/2`` with ``d`` the period durations in hours:

```math
-R^{\\downarrow} \\tau_k \\le P_{k+1} - P_k \\le R^{\\uparrow} \\tau_k .
```

- `up_w_per_h`, `down_w_per_h` — the rates ``R^{\\uparrow}``, ``R^{\\downarrow}``
  in W/h, `≥ 0`; `nothing` leaves that direction unlimited. At least one must
  be given.
- `initial_power_w` — the average power of a period just before the first, of
  the same duration ``d_1``; when given, the first period is limited against it
  over ``\\tau_0 = d_1``. `nothing` leaves the first period free.

A limit applies to the device's total power, not to each phase.
"""
struct MultiperiodRamp
    kind::Symbol
    device::String
    up_w_per_h::Union{Float64,Nothing}
    down_w_per_h::Union{Float64,Nothing}
    initial_power_w::Union{Float64,Nothing}

    function MultiperiodRamp(kind::Symbol, device::AbstractString,
                             up::Union{Real,Nothing}, down::Union{Real,Nothing},
                             initial::Union{Real,Nothing})
        kind in _RAMP_KINDS || throw(ArgumentError(
            "MultiperiodRamp: kind must be one of $(join(repr.(_RAMP_KINDS), ", ")), " *
            "got $(repr(kind))"))
        isempty(device) && throw(ArgumentError("MultiperiodRamp: device id is empty"))
        up === nothing && down === nothing && throw(ArgumentError(
            "MultiperiodRamp $kind '$device': give up_w_per_h, down_w_per_h or both"))
        for (name, r) in (("up_w_per_h", up), ("down_w_per_h", down))
            r === nothing || (isfinite(r) && r >= 0) || throw(ArgumentError(
                "MultiperiodRamp $kind '$device': $name must be finite and ≥ 0, got $r"))
        end
        initial === nothing || isfinite(initial) || throw(ArgumentError(
            "MultiperiodRamp $kind '$device': initial_power_w must be finite"))
        new(kind, String(device), up === nothing ? nothing : Float64(up),
            down === nothing ? nothing : Float64(down),
            initial === nothing ? nothing : Float64(initial))
    end
end


MultiperiodRamp(; device::AbstractString, kind::Symbol,
                up_w_per_h::Union{Real,Nothing}=nothing,
                down_w_per_h::Union{Real,Nothing}=nothing,
                initial_power_w::Union{Real,Nothing}=nothing) =
    MultiperiodRamp(kind, device, up_w_per_h, down_w_per_h, initial_power_w)

export MultiperiodRamp

"""
    opf_device_active_power(ctx, kind::Symbol, id) -> JuMP expression

The total active power of one device in an OPF context, summed over its
phases, in model units: multiply by `opf_coordinate_bases(ctx, bus).power`
(the device's bus) for watts. `kind` is `:generator`, `:ibr` or
`:voltage_source`. Sign: an injection into the network for a generator or IBR;
for a voltage source, the power it delivers into the network, which is what its
`cost` prices.

For a generator or voltage source the expression is bilinear in terminal
voltages and currents; for an IBR it is the sum of its native power
auxiliaries ([`opf_ibr_power_key`](@ref)). A voltage source is supported in
`WYE` and `SINGLE_PHASE` configuration, as for its cost. Implemented in the
`BMOPFOpfExt` extension.
"""
function opf_device_active_power end
export opf_device_active_power

# Whether the energy recursion needs separate charge and discharge powers.
_storage_is_lossless(s::MultiperiodStorage) =
    s.charge_efficiency == 1.0 && s.discharge_efficiency == 1.0

# The number of steps of a time-series network: every profile that a component
# references must have the same length, or which step `t` means is ambiguous.
function _multiperiod_step_count(net::Dict{String,Any})::Int
    is_timeseries(net) || throw(ArgumentError(
        "solve_multiperiod_opf: the network has no referenced time_series " *
        "profile; pass `periods` with a vector of networks instead, or attach " *
        "profiles (see get_snapshot)"))
    ts_root = net["time_series"]
    lengths = Dict{String,Int}()
    visit(comp) = begin
        refs = get(comp, "time_series", nothing)
        refs isa Dict || return
        for (_, id) in refs
            id = string(id)
            haskey(ts_root, id) || throw(ArgumentError(
                "solve_multiperiod_opf: time_series id '$id' is referenced but " *
                "not defined in the root-level \"time_series\" collection"))
            lengths[id] = length(ts_root[id]["values"])
        end
    end
    for key in TS_COMPONENT_COLLECTIONS
        comps = get(net, key, nothing)
        comps isa Dict || continue
        foreach(c -> c isa Dict && visit(c), values(comps))
    end
    xfmr = get(net, "transformer", nothing)
    if xfmr isa Dict
        for subtype in TRANSFORMER_SUBTYPES
            sub = get(xfmr, subtype, nothing)
            sub isa Dict || continue
            foreach(c -> c isa Dict && visit(c), values(sub))
        end
    end
    distinct = unique(values(lengths))
    length(distinct) == 1 || throw(ArgumentError(
        "solve_multiperiod_opf: referenced time_series profiles have different " *
        "lengths ($(join(sort(["$k=$v" for (k, v) in lengths]), ", "))); " *
        "pass `periods` to choose the steps explicitly"))
    return only(distinct)
end

# Per-period durations in hours, checked against the number of periods.
function _multiperiod_durations(duration_hours, T::Int)::Vector{Float64}
    d = duration_hours isa Real ? fill(Float64(duration_hours), T) :
        Float64.(collect(duration_hours))
    length(d) == T || throw(ArgumentError(
        "solve_multiperiod_opf: duration_hours has $(length(d)) entries for " *
        "$T periods"))
    all(x -> isfinite(x) && x > 0, d) || throw(ArgumentError(
        "solve_multiperiod_opf: every duration_hours entry must be finite and " *
        "positive"))
    return d
end

"""
    solve_multiperiod_opf(net; duration_hours, periods=nothing, storage=(),
                          ramps=(), optimizer, per_unit=true, s_base=1e6,
                          solver_options=(), verbose=false, objective_scale=:auto,
                          marginal_prices=false, duals=false, global_bound=false,
                          model_hook! = nothing, coupling_hook! = nothing)
        -> Dict{String,Any}
    solve_multiperiod_opf(nets::AbstractVector; duration_hours, kwargs...)

Solve one OPF over several periods jointly, so that decisions in one period can
depend on another. Implemented in the `BMOPFOpfExt` extension (load JuMP and an
optimizer).

The first form takes a time-series network (see [`get_snapshot`](@ref)) and
solves the steps `periods` (default: every step; all referenced profiles must
have the same length). The second takes one static network per period. Each
period is built with [`build_opf_model`](@ref) into one shared JuMP model, so
every period has the full single-period physics and limits of
[`solve_opf`](@ref); the periods are linked only by `storage` and by what
`coupling_hook!` adds.

- `duration_hours` — required: one number for all periods, or one per period.
  The optional `time` stamps of a profile are not read.
- `storage` — a collection of [`MultiperiodStorage`](@ref), each attached to an
  IBR present in every period.
- `ramps` — a collection of [`MultiperiodRamp`](@ref) limits on device power
  between consecutive periods.
- `model_hook!(ctx, k)` — called for each period after its build, with the
  period's position `k` (1-based); use it as in `solve_opf`.
- `coupling_hook!(model, ctxs)` — called once after every period and storage
  unit is built; add constraints across periods here. Return `nothing`, or a
  JuMP expression that is added to the objective in currency (for example a
  throughput cost).
- `marginal_prices` — `true` adds each period's marginal prices to its result,
  as `solve_opf(...; marginal_prices=true)` does, in currency per kWh: the
  joint cost's sensitivity to that period's power divided by the period's
  duration, so a period's prices read as a snapshot's. `:decomposed` is
  refused: the decomposition is written for one snapshot's objective.
- `duals` — `true` adds each period's physical duals to its result, as
  `solve_opf(...; duals=true)` does, per hour like its prices.
- `global_bound` — `true`, `:estimate` or `:verified` writes an estimate of a
  lower bound on the global optimum of the whole horizon to
  `result["global_bound"]`, as `solve_opf` does for one snapshot (see the
  experimental [`BMOPFTools.bound_opf_global_optimum`](@ref)). It bounds the
  joint problem (the total cost, storage and ramps included), so compare it
  with `result["objective"]`. The estimate is not a certificate. `:verified`
  returns `"indeterminate"` above its variable limit, which a multiperiod
  model reaches with a few buses and periods. The estimate's time grows
  faster than the solve's with the number of periods.
- `optimizer`, `per_unit`, `s_base`, `solver_options`, `verbose`,
  `objective_scale` — as in `solve_opf`, which also sets the same per-unit
  Ipopt defaults.

As in `solve_opf`, a period with a load or a fixed injection that nothing
supplies is refused with an `ArgumentError`, unless a hook or `build_spec`
changes the model
(see [Parts of the network without a supply](@ref howto-unsupplied-islands)).

The objective is `Σ_k duration_hours[k] · generation_cost(ctx_k)` plus any
`coupling_hook!` term: a cost in currency, not a rate.

Returns a `Dict{String,Any}` with:

- `"termination_status"`, `"primal_status"`, `"solve_time"`
- `"objective"` — the total cost (currency) over the horizon
- `"period_cost"` — per period, `duration_hours[k] · generation cost rate`
- `"duration_hours"`, `"t_index"` (the time-series step of each period, or
  `nothing` for the vector form)
- `"periods"` — one ordinary snapshot result per period, as `solve_opf` returns
  it; its `"objective"` is that period's generation cost rate (currency/hour),
  so it reads as a snapshot result. Its `"opt_profile"` describes the joint
  model (variable and row counts, iterations, active limits of every period),
  the same in every period
- `"storage"` — per storage id: `"energy_wh"` (`T + 1` values, start of each
  period then the end of the last), `"power_w"` (net discharge per period),
  `"charge_w"`/`"discharge_w"` (split model only), `"max_simultaneous_w"`, and
  `"status"`: `"lossless"`, `"exact"` (split model, no simultaneous charge and
  discharge), or `"simultaneous"`. When the solve reaches a local optimum
  and returns duals, also
  `"energy_value_per_kwh"` (`T` values): what one more kWh put into storage
  during period `k` would save over the horizon, from the dual of that
  period's energy balance. Where the battery idles at an energy bound with
  losses, saving and buying back energy have different values and any value
  between them is a valid multiplier; the solver returns one of them
- `"ramps"` — one entry per ramp limit: `"kind"`, `"device"`, `"power_w"` (per
  period), `"change_w"` (from the initial power or the previous period),
  `"interval_hours"` (the ``\\tau`` it was limited over) and the rates
- `"global_bound"` — with `global_bound` set: the bound result, plus
  `"scope" => "joint"` and the periods' `"period_case_sha256"`
- `"provenance"` — package, solver and the options the caller set

Checks before building: `storage` ids must name an AC-side IBR (no `dc_bus`) in
every period, each storage id at most once; each ramp's device must exist in
every period, at most one ramp per device; durations must be positive.
[`profile_multiperiod_solution`](@ref) checks the whole result; a single
period can be checked with `profile_solution(get_snapshot(net, t),
result["periods"][k])`.
"""
function solve_multiperiod_opf end
export solve_multiperiod_opf

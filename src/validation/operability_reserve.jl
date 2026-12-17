# Regulation reserve for `check_operability`: which voltage-regulating devices
# can still act at the solved point.
#
#   Free taps (an OPF decision: tap_min < tap_max, or tap_ratio_min <
#   tap_ratio_max for regulators): the solved position within its range, and
#   whether it sits at a bound.
#
#   IBR coils: the reactive power each can still inject or absorb, bounded by
#   q_min/q_max and by the rating circle beside the solved active power; the
#   active power it can still shed (P − p_min) or add (p_max − P); the limits
#   that bind; and, under a Volt-var law, whether the monitored voltage lies
#   on a sloped segment of the declared curve (responsive), in its deadband,
#   or beyond its end knots (saturated: the law no longer moves Q).
#
# A bound "binds" within reserve_rtol of the device's range or rating. The
# stage reads the case and the result only; it neither solves nor projects.

const _RESERVE_TAP_KEYS = (("tap", "tap_min", "tap_max"),
                           ("tap_ratio", "tap_ratio_min", "tap_ratio_max"))

_reserve_entry(v, k) = v isa AbstractVector ? (k <= length(v) ? v[k] : nothing) : v

function _reserve_taps(net, result, rtol)
    rows = Dict{String,Any}[]
    xres = get(result, "transformer", Dict())
    xres isa AbstractDict || return rows
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(get(net, "transformer", Dict()), subtype, nothing)
        sub isa AbstractDict || continue
        for tid in sort!(collect(keys(sub)))
            x = sub[tid]; x isa AbstractDict || continue
            rec = get(xres, tid, nothing); rec isa AbstractDict || continue
            for (key, kmin, kmax) in _RESERVE_TAP_KEYS
                haskey(rec, key) || continue
                solved = rec[key]
                n = solved isa AbstractVector ? length(solved) : 1
                for k in 1:n
                    t = _reserve_entry(solved, k)
                    lo = _reserve_entry(get(x, kmin, nothing), k)
                    hi = _reserve_entry(get(x, kmax, nothing), k)
                    (t isa Real && lo isa Real && hi isa Real && hi > lo) || continue
                    position = (t - lo) / (hi - lo)
                    at = position <= rtol ? kmin : position >= 1 - rtol ? kmax : nothing
                    push!(rows, Dict{String,Any}("transformer" => string(tid), "subtype" => subtype,
                        "arm" => n > 1 ? k : nothing, "key" => key, "value" => Float64(t),
                        "min" => Float64(lo), "max" => Float64(hi),
                        "position" => _json_number(position), "at_limit" => at))
                end
            end
        end
    end
    rows
end

# Region of the monitored voltage on a declared four-knot Volt-var curve.
function _reserve_volt_var_region(U, bps)
    (U === nothing || !isfinite(U) || length(bps) != 4) && return nothing
    U < bps[1] && return "saturated_low_voltage"
    U > bps[4] && return "saturated_high_voltage"
    bps[2] <= U <= bps[3] && return "deadband"
    "responsive"
end

function _reserve_ibrs(net, result, rtol)
    rows = Dict{String,Any}[]
    labels = _neutral_labels(net)
    profiles = get(net, "control_profile", Dict())
    bus_res = get(result, "bus", Dict())
    for id in sort!(collect(keys(get(net, "ibr", Dict()))))
        inv = net["ibr"][id]; inv isa AbstractDict || continue
        ph_res = get(get(result, "ibr", Dict()), id, nothing); ph_res isa AbstractDict || continue
        cp = get(inv, "control_profile", nothing)
        vv = cp isa String ? get(get(profiles, cp, Dict()), "volt_var", nothing) : nothing
        bps = vv isa AbstractDict ? Float64.(get(vv, "breakpoints", Float64[])) : Float64[]
        topo = get(inv, "topology", "FOUR_LEG")
        t_res = get(bus_res, get(inv, "bus", ""), Dict())
        for (idx, t_ph) in _ibr_coil_keys(inv, labels)
            v = get(ph_res, t_ph, nothing); v isa AbstractDict || continue
            P = get(v, "pg", NaN); Q = get(v, "qg", NaN)
            isfinite(P) && isfinite(Q) || continue
            num(key) = (x = _rating_at(get(inv, key, nothing), idx); x === nothing ? nothing : Float64(x))
            pmin, pmax, qmin, qmax, smax = num("p_min"), num("p_max"), num("q_min"), num("q_max"), num("s_max")
            scale = maximum(abs, filter(!isnothing, [smax, pmin, pmax, qmin, qmax, 1.0]))
            tol = rtol * scale
            circle = smax === nothing ? Inf : sqrt(max(smax^2 - P^2, 0.0))
            qhi = min(qmax === nothing ? Inf : qmax, circle)
            qlo = max(qmin === nothing ? -Inf : qmin, -circle)
            binding = String[]
            qmax !== nothing && qmax - Q <= tol && push!(binding, "q_max")
            qmin !== nothing && Q - qmin <= tol && push!(binding, "q_min")
            smax !== nothing && smax - hypot(P, Q) <= tol && push!(binding, "s_max")
            pmax !== nothing && pmax - P <= tol && push!(binding, "p_max")
            pmin !== nothing && P - pmin <= tol && push!(binding, "p_min")
            U = isempty(bps) ? nothing :
                _ibr_droop_monitor_voltage(inv, get(vv, "voltage_reference", "PN_PER_PHASE"),
                                           topo, idx, t_ph, t_res, labels)
            push!(rows, Dict{String,Any}("ibr" => string(id), "coil" => idx, "terminal" => t_ph,
                "p_W" => Float64(P), "q_var" => Float64(Q),
                "q_inject_reserve_var" => _json_number(max(qhi - Q, 0.0)),
                "q_absorb_reserve_var" => _json_number(max(Q - qlo, 0.0)),
                "p_shed_reserve_W" => pmin === nothing ? nothing : max(P - pmin, 0.0),
                "p_add_reserve_W" => pmax === nothing ? nothing : max(pmax - P, 0.0),
                "binding" => binding,
                "q_inject_exhausted" => "q_max" in binding || ("s_max" in binding && Q >= 0),
                "q_absorb_exhausted" => "q_min" in binding || ("s_max" in binding && Q <= 0),
                "volt_var_voltage_V" => U === nothing ? nothing : _json_number(U),
                "volt_var_region" => _reserve_volt_var_region(U, bps)))
        end
    end
    rows
end

function _operability_regulation_reserve(net::Dict{String,Any}, result::AbstractDict, opts::AbstractDict)
    rtol = Float64(opts["reserve_rtol"])
    taps = _reserve_taps(net, result, rtol)
    coils = _reserve_ibrs(net, result, rtol)
    total(key) = (xs = [r[key] for r in coils if r[key] isa Real]; isempty(xs) ? nothing : sum(xs))
    regions = Dict{String,Int}()
    for r in coils
        g = r["volt_var_region"]; g === nothing || (regions[g] = get(regions, g, 0) + 1)
    end
    Dict{String,Any}(
        "status" => isempty(taps) && isempty(coils) ? "not_assessed" : "assessed",
        "reason" => isempty(taps) && isempty(coils) ? "no_regulating_device" : nothing,
        "reserve_rtol" => rtol,
        "taps" => taps, "ibr_coils" => coils,
        "summary" => Dict{String,Any}(
            "n_free_taps" => length(taps),
            "n_taps_at_limit" => count(r -> r["at_limit"] !== nothing, taps),
            "n_ibr_coils" => length(coils),
            "n_ibr_coils_q_exhausted_inject" => count(r -> r["q_inject_exhausted"], coils),
            "n_ibr_coils_q_exhausted_absorb" => count(r -> r["q_absorb_exhausted"], coils),
            "q_inject_reserve_var" => total("q_inject_reserve_var"),
            "q_absorb_reserve_var" => total("q_absorb_reserve_var"),
            "p_shed_reserve_W" => total("p_shed_reserve_W"),
            "volt_var_regions" => regions))
end

# Devices that can no longer act in some sense.
function _regulation_reserve_finding!(findings, reserve)
    reserve["status"] == "assessed" || return
    s = reserve["summary"]
    at_tap = [r for r in reserve["taps"] if r["at_limit"] !== nothing]
    saturated = [r for r in reserve["ibr_coils"]
                 if r["volt_var_region"] in ("saturated_low_voltage", "saturated_high_voltage")]
    bound = [r for r in reserve["ibr_coils"] if any(in(("q_max", "q_min", "s_max")), r["binding"])]
    isempty(at_tap) && isempty(saturated) && isempty(bound) && return
    parts = String[]
    isempty(at_tap) || push!(parts, "$(length(at_tap)) of $(s["n_free_taps"]) free tap(s) at a bound (" *
        join(("$(r["transformer"])$(r["arm"] === nothing ? "" : "[$(r["arm"])]") at $(r["at_limit"])"
              for r in at_tap[1:min(end, 5)]), ", ") * (length(at_tap) > 5 ? ", …" : "") * ")")
    isempty(bound) || push!(parts, "$(length(bound)) IBR coil(s) at a reactive-power or rating limit")
    isempty(saturated) || push!(parts, "$(length(saturated)) Volt-var law(s) beyond the end of their curve")
    push!(findings, Finding(INFO, "I.SOL.OPERABILITY_REGULATION_RESERVE", :operability, :network, nothing,
        "Some voltage regulation is exhausted at the solved point: " * join(parts, "; ") *
        ". Those devices cannot respond further in that sense.",
        Dict{String,Any}("taps_at_limit" => at_tap[1:min(end, 50)],
            "ibr_coils_at_limit" => bound[1:min(end, 50)],
            "volt_var_saturated" => saturated[1:min(end, 50)], "summary" => s)))
end

"""
    infeasibility_preflight(net, findings) -> Dict{String,Any}

Pre-flight checks that predict infeasibility risk before running the OPF.
Does not run power flow — all checks are static data inspection.

Covers:
- Generation adequacy (local capacity vs load)
- Voltage bound tightness
- Constraint conflict detection (`v_min > v_max`, `p_min > p_max`)
- Generators without an explicit reactive-power bound (no `q_min`/`q_max` and no `s_max`)
- Topological single-point-of-failure risk
"""
function infeasibility_preflight(net::Dict{String,Any},
                                  findings::Vector{Finding};
                                  source::Dict{String,Any}=net)::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> infeasibility_preflight(net, findings; source))
    # `source` is the case as given: `analyze` passes a view as `net`.
    net = _null_to_no_limit(_with_materialized_roles(_with_readable_numbers(net)))
    result = Dict{String,Any}()

    result["transformer_coil_headroom"] = _transformer_headroom_preflight(net, findings)
    result["generation_adequacy"]     = _check_generation_adequacy(net, findings)
    result["voltage_bound_tightness"] = _check_voltage_bounds(net, findings)
    result["constraint_conflicts"]    = _check_constraint_conflicts(net, findings)
    result["source_setpoints"]        = _check_source_setpoints(_with_given_numbers(net, source), findings)
    result["source_bus_generators"]   = _check_source_bus_generators(net, findings)
    result["generator_reactive_bounds"] = _check_generator_reactive_bounds(net, findings)
    result["topological_risk"]        = _check_topological_risk(net, findings)
    result["tpia_status"]           = "not_run"   # stub for future TPIA module

    result
end

function _check_generation_adequacy(net::Dict{String,Any},
                                     findings::Vector{Finding})::Dict{String,Any}
    total_p_load = sum(
        sum(Float64.(get(l, "p_nom", Float64[])))
        for (_, l) in get(net, "load", Dict());
        init=0.0
    )
    total_p_cap = sum(
        sum(Float64.(get(g, "p_max", Float64[])))
        for (_, g) in get(net, "generator", Dict());
        init=0.0
    )
    # IBRs contribute local active-power capacity too (STATCOM-type IBRs are
    # reactive-only and excluded — see `_ibr_active_capacity`).
    total_ibr_cap = _ibr_active_capacity(net)
    total_cap = total_p_cap + total_ibr_cap
    ratio = total_p_load > 0 ? total_cap / total_p_load : nothing

    Dict{String,Any}(
        "total_load_w"      => total_p_load,
        "total_gen_cap_w"   => total_p_cap,
        "total_ibr_cap_w"   => total_ibr_cap,
        "adequacy_ratio"    => ratio,
        "import_dependent"  => ratio === nothing || ratio < 0.5
    )
end

# Bus voltage-magnitude bound pairs of the data model: phase-to-ground,
# phase-to-neutral, phase-to-phase and positive-sequence. Unbalance and
# neutral-shift limits (`vneg_max`, `vzero_max`, `vuf_max`, `lvur_max`,
# `pvur_max`, `vn_max`) do not bound the phase voltage magnitude and are not
# counted as coverage.
const _BUS_VOLTAGE_MAGNITUDE_BOUNDS = (
    ("v", "v_min", "v_max"), ("vpn", "vpn_min", "vpn_max"),
    ("vpp", "vpp_min", "vpp_max"), ("vpos", "vpos_min", "vpos_max"))

"""True when `bus` declares a lower (`:lower`), upper (`:upper`) or either (`:any`)
voltage-magnitude bound of any kind in `_BUS_VOLTAGE_MAGNITUDE_BOUNDS`. A field
whose every entry means "no limit" declares none."""
function _has_voltage_magnitude_bound(bus, side::Symbol=:any)
    bus isa AbstractDict || return false
    any(_BUS_VOLTAGE_MAGNITUDE_BOUNDS) do (_, lo, hi)
        (side != :upper && _limits_something(bus, lo)) || (side != :lower && _limits_something(bus, hi))
    end
end

function _check_voltage_bounds(net::Dict{String,Any},
                                findings::Vector{Finding})::Dict{String,Any}
    buses = get(net, "bus", Dict())
    no_bounds = String[]

    for (id, b) in buses
        _has_voltage_magnitude_bound(b) || push!(no_bounds, id)
    end

    n_with_lower = count(b -> _has_voltage_magnitude_bound(b, :lower), values(buses))
    n_with_upper = count(b -> _has_voltage_magnitude_bound(b, :upper), values(buses))
    by_kind = Dict{String,Any}(kind => count(b -> b isa AbstractDict &&
                                   (haskey(b, lo) || haskey(b, hi)), values(buses))
                               for (kind, lo, hi) in _BUS_VOLTAGE_MAGNITUDE_BOUNDS)

    if !isempty(no_bounds)
        push!(findings, Finding(INFO, "I.PRE.NO_VOLT_BOUNDS", :preflight, :bus, nothing,
            "$(length(no_bounds)) bus(es) have no voltage magnitude bounds — voltage will be unconstrained at these buses.",
            Dict{String,Any}("buses" => no_bounds)))
    end

    Dict{String,Any}(
        "n_buses"              => length(buses),
        "n_with_lower_bound"   => n_with_lower,
        "n_with_upper_bound"   => n_with_upper,
        "n_with_bounds_by_kind" => by_kind,
        "n_without_bounds"     => length(no_bounds),
        "buses_without_bounds" => no_bounds
    )
end

function _check_constraint_conflicts(net::Dict{String,Any},
                                      findings::Vector{Finding})::Dict{String,Any}
    conflicts = Dict{String,Any}[]

    # scalar-or-vector elementwise lower > upper test
    _bounds_conflict(lo, hi) = begin
        lov = lo isa AbstractVector ? Float64.(lo) : [Float64(lo)]
        hiv = hi isa AbstractVector ? Float64.(hi) : [Float64(hi)]
        m = min(length(lov), length(hiv))
        any(lov[i] > hiv[i] for i in 1:m)
    end

    # bus voltage bound pairs: phase-to-ground, phase-to-neutral,
    # phase-to-phase, sequence
    for (id, b) in get(net, "bus", Dict())
        for (lo_k, hi_k) in (("v_min", "v_max"), ("vpn_min", "vpn_max"),
                              ("vpp_min", "vpp_max"), ("vpos_min", "vpos_max"))
            lo = get(b, lo_k, nothing)
            hi = get(b, hi_k, nothing)
            (lo === nothing || hi === nothing) && continue
            if _bounds_conflict(lo, hi)
                push!(conflicts, Dict{String,Any}(
                    "type" => "$lo_k > $hi_k", "component" => "bus", "id" => id,
                    lo_k => lo, hi_k => hi))
                push!(findings, Finding(ERROR, "E.PRE.VBOUND_CONFLICT", :preflight, :bus, id,
                    "Bus '$id': $lo_k > $hi_k — infeasible voltage bounds.",
                    Dict{String,Any}(lo_k => lo, hi_k => hi)))
            end
        end
    end

    # generator power bound pairs
    for (id, g) in get(net, "generator", Dict())
        for (lo_k, hi_k, code, label) in
                (("p_min", "p_max", "E.PRE.PBOUND_CONFLICT", "active"),
                 ("q_min", "q_max", "E.PRE.QBOUND_CONFLICT", "reactive"))
            lo = get(g, lo_k, nothing)
            hi = get(g, hi_k, nothing)
            (lo === nothing || hi === nothing) && continue
            if _bounds_conflict(lo, hi)
                push!(conflicts, Dict{String,Any}(
                    "type" => "$lo_k > $hi_k", "component" => "generator", "id" => id))
                push!(findings, Finding(ERROR, code, :preflight, :generator, id,
                    "Generator '$id': $lo_k > $hi_k — infeasible $label power bounds.",
                    Dict{String,Any}(lo_k => lo, hi_k => hi)))
            end
        end
    end

    Dict{String,Any}(
        "n_conflicts" => length(conflicts),
        "conflicts"   => conflicts
    )
end

function _check_source_setpoints(net::Dict{String,Any},
                                  findings::Vector{Finding})::Dict{String,Any}
    # The source fixes the voltage to earth of every terminal it maps. The OPF
    # leaves `v_min`/`v_max` out at source-fixed terminals, so a setpoint outside
    # the band does not make the model infeasible: it makes the declared band one
    # that the solution cannot meet at that bus. The band is terminal-to-earth and has
    # no entry for the bus neutral or a protective earth, so setpoints are matched
    # to it by terminal label and those are not compared (`_source_phase_setpoints`).
    violations = Dict{String,Any}[]
    unassessed = Dict{String,Any}[]
    # One row per source for the assessment-coverage ledger.
    sources = Dict{String,Any}[]
    row!(sid, bid, status, reason) = push!(sources, Dict{String,Any}(
        "source" => sid, "bus" => bid, "status" => status, "reason" => reason))
    result(status) = Dict{String,Any}("status" => status, "sources" => sources,
        "n_source_oob" => length(violations), "violations" => violations,
        "n_unassessed" => length(unassessed), "unassessed" => unassessed)
    # A malformed `terminal_conventions` block is reported by the conventions
    # check; without usable roles the phase entries cannot be identified.
    roles = _terminal_roles_or_nothing(net)
    if roles === nothing
        for (sid, vs) in get(net, "voltage_source", Dict())
            vs isa Dict && row!(sid, get(vs, "bus", nothing), "indeterminate", "terminal_roles_unresolved")
        end
        return merge(result("not_assessed"), Dict{String,Any}("reason" => "terminal_roles_unresolved"))
    end

    for (sid, vs) in get(net, "voltage_source", Dict())
        vs isa Dict || continue
        bid = get(vs, "bus", nothing)
        bus = bid isa AbstractString ? get(get(net, "bus", Dict()), bid, nothing) : nothing
        if !(bus isa Dict)
            push!(unassessed, Dict{String,Any}("source" => sid, "bus" => bid,
                                               "reason" => "unknown_bus"))
            row!(sid, bid, "indeterminate", "unknown_bus")
            continue
        end
        if get(bus, "v_min", nothing) === nothing && get(bus, "v_max", nothing) === nothing
            row!(sid, bid, "inapplicable", "no_terminal_to_earth_bounds")
            continue
        end

        rows, reasons = _source_phase_setpoints(vs, bus, roles)
        lower, lower_reason = _bus_phase_limit(bus, roles, "v_min")
        upper, upper_reason = _bus_phase_limit(bus, roles, "v_max")
        missed = String[r for r in (reasons..., lower_reason, upper_reason) if r !== nothing]
        row!(sid, bid, isempty(missed) ? "assessed" : "indeterminate",
             isempty(missed) ? nothing : first(missed))
        for reason in missed
            entry = Dict{String,Any}("source" => sid, "bus" => bid, "reason" => reason)
            push!(unassessed, entry)
            _integrity_reports_setpoint_reason(net, sid, vs, bid, bus, reason) && continue
            detail = copy(entry)
            explanation = _setpoint_reason_text(reason)
            if endswith(reason, "_length_mismatch")
                field = first(split(reason, "_length"))
                detail["field"] = field
                detail["observed_length"] = length(bus[field])
                detail["expected_terminals"] = _bound_vector_terminals(bus, roles)
                explanation = "$field has $(length(bus[field])) entries, but the OPF reads one for " *
                    "each of the terminals $(join(detail["expected_terminals"], ", ")) and refuses " *
                    "any other length"
            end
            push!(findings, Finding(WARNING, "W.PRE.SOURCE_SETPOINT_UNASSESSED",
                :preflight, :voltage_source, sid,
                "Voltage source '$sid' was not fully compared with the voltage bounds of " *
                "bus '$bid': $explanation.", detail))
        end

        for (phase, terminal, vm) in rows
            lb = get(lower, terminal, nothing)
            ub = get(upper, terminal, nothing)
            lo_viol = lb !== nothing && vm < lb
            hi_viol = ub !== nothing && vm > ub
            lo_viol || hi_viol || continue
            bound = lo_viol ? "below v_min=$lb V" : "above v_max=$ub V"
            evidence = Dict{String,Any}(
                "source" => sid, "bus" => bid, "terminal" => terminal,
                "phase" => phase, "vm" => vm, "v_min" => lb, "v_max" => ub)
            push!(violations, evidence)
            push!(findings, Finding(WARNING, "W.PRE.SOURCE_VOLTAGE_OOB",
                :preflight, :voltage_source, sid,
                "Voltage source '$sid' fixes terminal '$terminal' of bus '$bid' at " *
                "$(round(vm; digits=2)) V to earth, which is $bound. The OPF does not " *
                "enforce a bus bound at a terminal the source fixes, so no " *
                "solution can meet the declared band there. Correct the setpoint " *
                "or the bound.",
                copy(evidence)))
        end
    end

    result(isempty(unassessed) ? "assessed" : "indeterminate")
end

_setpoint_reason_text(reason) =
    reason == "v_magnitude_not_finite" ? "a v_magnitude entry is not finite" :
    endswith(reason, "_has_nan") ? "$(first(split(reason, "_has_nan"))) has a NaN entry" :
    _humanize(reason)

function _check_source_bus_generators(net::Dict{String,Any},
                                       findings::Vector{Finding})::Dict{String,Any}
    # The voltage source is the network's current slack (see ext/BMOPFOpfExt/source.jl):
    # it fixes the bus voltage and injects a free slack current. An independent
    # generator placed at the same bus therefore sits on a fixed-voltage node and
    # competes with the source's slack injection:
    #   • unbounded (no p_max/q_max) → two free current sources at one fixed-voltage
    #     bus → degenerate split (primal non-uniqueness). Its role should instead be
    #     expressed as bounds/cost on the voltage source.
    #   • bounded → well-posed, but the generator's limits/cost may be intended as
    #     the source's import limits/price; advise modeling them on the source.
    source_buses = Set{String}()
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa Dict || continue
        b = get(vs, "bus", nothing)
        b isa AbstractString && push!(source_buses, b)
    end

    n_unbounded = 0
    n_bounded   = 0
    flagged     = Dict{String,Any}[]

    for (gid, g) in get(net, "generator", Dict())
        g isa Dict || continue
        bus = get(g, "bus", nothing)
        (bus isa AbstractString && bus in source_buses) || continue

        has_p_max = !isempty(Float64.(get(g, "p_max", Float64[])))
        has_q_max = !isempty(Float64.(get(g, "q_max", Float64[])))
        unbounded = !(has_p_max && has_q_max)

        push!(flagged, Dict{String,Any}("generator"=>gid, "bus"=>bus,
                                        "unbounded"=>unbounded))

        if unbounded
            n_unbounded += 1
            push!(findings, Finding(WARNING, "W.PRE.SOURCE_BUS_GENERATOR",
                :preflight, :generator, gid,
                "Generator '$gid' is at voltage-source bus '$bus' and lacks " *
                "p_max/q_max bounds. The voltage source is the network's current " *
                "slack, so two unbounded current injections share one fixed-voltage " *
                "bus — the dispatch split is degenerate (non-unique). Remove this " *
                "generator and express its role as flow bounds/cost on the voltage " *
                "source instead.",
                Dict{String,Any}("generator"=>gid, "bus"=>bus)))
        else
            n_bounded += 1
            push!(findings, Finding(INFO, "I.PRE.SOURCE_BUS_GENERATOR",
                :preflight, :generator, gid,
                "Generator '$gid' is at voltage-source bus '$bus'. This is " *
                "well-posed (the generator is bounded, the source takes the " *
                "remainder), but if its bounds/cost are meant to limit or price " *
                "grid import, set them on the voltage source (p_min/p_max/q_min/" *
                "q_max/cost) instead.",
                Dict{String,Any}("generator"=>gid, "bus"=>bus)))
        end
    end

    Dict{String,Any}(
        "n_source_bus_generators"           => n_unbounded + n_bounded,
        "n_unbounded_source_bus_generators" => n_unbounded,
        "n_bounded_source_bus_generators"   => n_bounded,
        "generators"                        => flagged,
    )
end

function _check_generator_reactive_bounds(net::Dict{String,Any},
                                          findings::Vector{Finding})::Dict{String,Any}
    # A missing q_min/q_max adds no constraint (it does not mean zero): without
    # either bound and without s_max, a generator coil has no explicit bound on
    # its reactive power (issue #560). Current and voltage limits may still
    # limit it implicitly; this screen does not try to prove they do. It
    # applies at every bus; the source-bus degeneracy is the separate
    # W.PRE.SOURCE_BUS_GENERATOR.
    # Coil counts need the terminal roles. A malformed `terminal_conventions`
    # block is reported by the conventions check; without usable roles this
    # screen is not made.
    roles = _terminal_roles_or_nothing(net)
    roles === nothing && return Dict{String,Any}(
        "status" => "not_assessed", "reason" => "terminal_roles_unresolved",
        "n_generators_without_q_bound" => nothing, "generators" => Dict{String,Any}[])
    nlabels = roles.neutral
    source_buses = Set{String}()
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa Dict || continue
        b = get(vs, "bus", nothing)
        b isa AbstractString && push!(source_buses, b)
    end

    gens = get(net, "generator", Dict())
    flagged = Dict{String,Any}[]
    for gid in sort!(collect(keys(gens)))
        g = gens[gid]
        g isa Dict || continue
        # A limit that cannot be read is given, so it is no missing one.
        any(f -> any(x -> x isa Real && isnan(x), get(g, f, ())), ("q_min", "q_max", "s_max")) && continue
        gaps = _generator_q_gaps(g, nlabels)
        isempty(gaps.coils) && continue
        bus = get(g, "bus", nothing)
        proposal = _generator_s_max_proposal(g, gaps.coils, gaps.n_coils)
        detail = Dict{String,Any}(
            "generator"      => gid,
            "bus"            => bus,
            "phases"         => gaps.coils,
            "missing_q_min"  => gaps.missing_q_min,
            "missing_q_max"  => gaps.missing_q_max,
            "at_source_bus"  => bus isa AbstractString && bus in source_buses,
            "has_i_max"      => !isempty(_generator_bound_vector(g, "i_max")),
            "suggested_s_max" => proposal,
            "suggested_fix"  => "set q_min/q_max or s_max on the affected phases, " *
                                "or run bound_generator_reactive_power (opt-in " *
                                "fix_case pass 11), which sets s_max[k] = " *
                                "hypot(max(|p_min[k]|, |p_max[k]|), " *
                                "max(|q_min[k]|, |q_max[k]|))",
        )
        push!(flagged, detail)
        push!(findings, Finding(WARNING, "W.PRE.GENERATOR_Q_BOUND_MISSING",
            :preflight, :generator, String(gid),
            "Generator '$gid' has no explicit reactive-power bound on phase(s) " *
            "$(join(gaps.coils, ", ")): $(_generator_q_gap_sides(gaps)), and no " *
            "s_max there (a missing bound adds no constraint; it does not mean zero). " *
            "Its reactive power may still be limited implicitly by current " *
            "(i_max) and voltage limits. Set q_min/q_max or s_max, or run " *
            "bound_generator_reactive_power.",
            detail))
    end

    Dict{String,Any}(
        "status"                   => "assessed",
        "n_generators_without_q_bound" => length(flagged),
        "generators"               => flagged,
    )
end

# Name the missing side(s) per affected phase for the preflight message, e.g.
# "phase 1 lacks q_max (upper side), phase 2 lacks both q_min and q_max".
function _generator_q_gap_sides(gaps)::String
    parts = String[]
    for k in gaps.coils
        lo = k in gaps.missing_q_min
        hi = k in gaps.missing_q_max
        side = lo && hi ? "lacks both q_min and q_max" :
               lo       ? "lacks q_min (lower side; q_max is declared)" :
                          "lacks q_max (upper side; q_min is declared)"
        push!(parts, "phase $k $side")
    end
    join(parts, ", ")
end

function _check_topological_risk(net::Dict{String,Any},
                                   findings::Vector{Finding})::Dict{String,Any}
    n_vsrc  = length(get(net, "voltage_source", Dict()))
    n_sw    = length(get(net, "switch", Dict()))
    n_open  = count(sw -> get(sw, "open_switch", false), values(get(net, "switch", Dict())))

    # One source is what the specification requires and what a distribution
    # feeder normally has, so it is a reported fact, not a Finding. Any other
    # count is `W.SPEC.N_SOURCES`.
    #
    # `single_point_of_failure` is kept for compatibility and is only the count
    # predicate "at most one modeled source", true for zero sources too. It
    # says nothing about physical redundancy: one modeled source is often an
    # upstream equivalent of a supply whose redundancy the case does not carry.
    spof = n_vsrc <= 1

    Dict{String,Any}(
        "n_voltage_sources"     => n_vsrc,
        "single_point_of_failure" => spof,
        "n_switches"            => n_sw,
        "n_open_switches"       => n_open,
        "n_closed_switches"     => n_sw - n_open
    )
end

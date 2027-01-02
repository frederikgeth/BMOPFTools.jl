# validation/domain_rules.jl
#
# Domain-level plausibility checks — things the JSON Schema cannot express.
# Thresholds are configurable per network voltage class (MV/LV mixed).

# `[domain_rules]` keys that bound the terminal-usage result; defaults apply when
# a caller's threshold dict predates them.
function _terminal_usage_options(thresholds)
    ledger = get(thresholds, "terminal_usage_ledger", false)
    limit = get(thresholds, "terminal_usage_witness_limit", 20)
    ledger isa Bool || throw(ArgumentError("domain_rules.terminal_usage_ledger must be true or false"))
    limit isa Integer && !(limit isa Bool) && limit >= 0 ||
        throw(ArgumentError("domain_rules.terminal_usage_witness_limit must be a non-negative integer"))
    (; ledger, witness_limit=Int(limit))
end

"""
    domain_rules_check(net, findings) -> Dict{String,Any}

Check numerical plausibility of field values. All thresholds are
configurable via the `thresholds` keyword (see `_DEFAULT_THRESHOLDS`).
The `terminal_conventions` result contains read-only declaration/usage evidence,
including reference status, source paths, and explicit inventory completeness.
"""
function domain_rules_check(net::Dict{String,Any},
                             findings::Vector{Finding};
                             thresholds::Dict=_domain_thresholds(),
                             source::Dict{String,Any}=net)::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> domain_rules_check(net, findings; thresholds, source))
    # `thresholds` may name only the keys that the caller changes.
    thresholds = _domain_thresholds(Dict{String,Any}("domain_rules" => thresholds))
    net = _null_to_no_limit(_with_readable_numbers(net))
    # `source` is the case as given: `analyze` passes a view as `net`. Some checks report
    # a value that cannot be read by its shape.
    given = _with_given_numbers(net, source)
    result = Dict{String,Any}()
    n_checks = Ref(0)

    _check_bus_voltage_bounds(net, findings, n_checks)
    _check_bus_limit_applicability(net, findings, n_checks)
    _check_load_power_factor(net, findings, thresholds, n_checks)
    _check_generator_cost(net, findings, thresholds, n_checks)
    _check_line_impedance(net, findings, thresholds, n_checks)
    _check_transformer_ratings(net, findings, thresholds, n_checks)
    _check_transformer_neutral_grounding(net, findings, n_checks)
    _check_transformer_tap_bounds(net, findings, n_checks)
    result["unloaded_free_taps"], result["free_taps_not_named"] =
        _check_unloaded_free_taps(given, findings, n_checks)
    _check_transformer_ideal(net, findings, thresholds, n_checks)
    _check_transformer_resistance_absent(net, findings, n_checks)
    _check_transformer_leakage_physical(net, findings, n_checks)
    _check_transformer_orientation(net, findings, n_checks)
    _check_nonnegative_fields(net, findings, n_checks)
    _check_zero_limits(net, findings, n_checks)
    _check_zero_rating_bounds(net, findings, n_checks)
    _check_power_limit_neutral(net, findings, n_checks)
    _check_zero_length(net, findings, n_checks)
    _check_angle_units(net, findings, n_checks)
    _check_negative_loads(net, findings, n_checks)
    _check_generator_semantics(net, findings, n_checks)
    _check_generator_capability(net, findings, n_checks)
    result["load_voltage_base"] = _check_load_models(net, findings, n_checks, thresholds; given)
    _check_low_impedance_lines(net, findings, thresholds, n_checks)
    _check_adjacent_line_impedance_spread(net, findings, thresholds, n_checks, result)
    _check_ibr_capability(net, findings, n_checks)
    _check_droop_breakpoint_band(net, findings, n_checks)
    _check_volt_var_capability(net, findings, n_checks)
    _check_cost_phase_uniformity(net, findings, n_checks)
    _check_source_voltage_margin(net, findings, thresholds, n_checks)
    _check_shunt_on_grounded_terminal(net, findings, n_checks)
    _check_source_on_grounded_terminal(net, findings, n_checks)
    _check_dc_network(net, findings, n_checks)
    wire_geometry = _wire_geometry_thresholds(thresholds)
    _check_wire_data(net, findings, n_checks, wire_geometry)
    _check_line_geometry(net, findings, n_checks, wire_geometry)
    _check_frequency_consistency(net, findings, n_checks)
    _check_inline_line_impedance(net, findings, n_checks, wire_geometry)
    result["terminal_conventions"] = _check_terminal_conventions(net, findings, n_checks;
        _terminal_usage_options(thresholds)...)

    result["n_checks_run"] = n_checks[]
    result
end

# Backwards-compatible handle on the domain-rules thresholds. These now live in
# `config/default.toml` under `[domain_rules]`; this is a view of that section.
# Pass a `thresholds=` (or `analyze(...; config=)`) to override per call.
const _DEFAULT_THRESHOLDS = _DEFAULT_CONFIG["domain_rules"]

function _check_bus_voltage_bounds(net, findings, n_checks)
    # v_min/v_max are per-phase arrays (phase-to-ground); vn_max is the optional
    # scalar neutral-to-ground maximum. Check value validity on every entry.
    _as_vec(x) = x === nothing ? Float64[] : (x isa AbstractVector ? Float64.(x) : [Float64(x)])
    for (id, b) in get(net, "bus", Dict())
        vmin = get(b, "v_min", nothing)
        vmax = get(b, "v_max", nothing)
        vnmax = get(b, "vn_max", nothing)
        (vmin === nothing && vmax === nothing && vnmax === nothing) && continue
        n_checks[] += 1

        if any(x -> x < 0 && x != -Inf, _as_vec(vmin))     # -Inf: no limit on the entry
            push!(findings, Finding(ERROR, "E.DOM.VMIN_NEGATIVE", :domain_rules, :bus, id,
                "Bus '$id': v_min = $(vmin) V has a negative per-phase entry.",
                Dict{String,Any}("v_min" => vmin)))
        end
        if any(<=(0), _as_vec(vmax))
            push!(findings, Finding(ERROR, "E.DOM.VMAX_NONPOSITIVE", :domain_rules, :bus, id,
                "Bus '$id': v_max = $(vmax) V has a per-phase entry ≤ 0.",
                Dict{String,Any}("v_max" => vmax)))
        end
        if vnmax !== nothing && Float64(vnmax) < 0
            push!(findings, Finding(ERROR, "E.DOM.VNMAX_NEGATIVE", :domain_rules, :bus, id,
                "Bus '$id': vn_max = $(vnmax) V is negative.",
                Dict{String,Any}("vn_max" => vnmax)))
        end
    end
end

# Bus limits that the OPF cannot stamp on this bus. A sequence or unbalance
# limit is defined over exactly three phases; a phase-to-neutral limit needs a
# neutral to refer to. The OPF skips a limit it cannot define, so without this
# report the limit would be absent from the model while present in the data.
const _SEQUENCE_LIMIT_FIELDS = ("vpos_min", "vpos_max", "vneg_max", "vzero_max", "vuf_max",
                                "lvur_max", "pvur_max")
# Those that depend on which phase is the second and which the third.
const _PHASE_ORDER_LIMIT_FIELDS = ("vpos_min", "vpos_max", "vneg_max", "vuf_max")
const _PHASE_NEUTRAL_LIMIT_FIELDS = ("vpn_min", "vpn_max")
function _check_bus_limit_applicability(net, findings, n_checks)
    # A malformed `terminal_conventions` block is reported by the conventions
    # check; without usable roles this assessment is simply not made.
    roles = _terminal_roles_or_nothing(net)
    roles === nothing && return nothing
    _check_limits_held_at_zero(net, findings, n_checks)
    order = nothing
    for (id, b) in get(net, "bus", Dict())
        b isa Dict{String,Any} || continue
        sequence = [f for f in _SEQUENCE_LIMIT_FIELDS if get(b, f, nothing) !== nothing]
        to_neutral = [f for f in _PHASE_NEUTRAL_LIMIT_FIELDS if get(b, f, nothing) !== nothing]
        (isempty(sequence) && isempty(to_neutral)) && continue
        n_checks[] += 1
        neutral = _declared_bus_neutral(roles, b)
        phases = _sequence_phase_terminals(roles, b)
        isempty(phases) && continue
        if !isempty(sequence) && length(phases) != 3
            push!(findings, Finding(WARNING, "W.DOM.BUS_LIMIT_NOT_APPLICABLE", :domain_rules,
                :bus, id,
                "Bus '$id': $(join(sequence, ", ")) is defined over three phases, but " *
                "the bus has $(length(phases)). The OPF does not enforce it here.",
                Dict{String,Any}("fields"=>sequence, "reason"=>"sequence_limit_needs_three_phases",
                                 "n_phases"=>length(phases))))
        end
        ordered = [f for f in sequence if f in _PHASE_ORDER_LIMIT_FIELDS]
        if !isempty(ordered) && length(phases) == 3
            order === nothing && (order = _SequenceOrder(net))
            _, how = order(id, phases)
            how === :untraced && push!(findings, Finding(WARNING, "W.DOM.SEQUENCE_ORDER_UNTRACED", :domain_rules,
                :bus, id,
                "Bus '$id': $(join(ordered, ", ")) depends on the order of the phases, and the " *
                "supply does not show it. The limit takes them as the bus lists them " *
                "($(join(phases, ", "))). In the opposite order the positive and negative " *
                "sequence are swapped, so check that this is the order of the supply.",
                Dict{String,Any}("fields"=>ordered, "phase_order"=>phases)))
        end
        if !isempty(to_neutral) && neutral === nothing
            push!(findings, Finding(WARNING, "W.DOM.BUS_LIMIT_NOT_APPLICABLE", :domain_rules,
                :bus, id,
                "Bus '$id': $(join(to_neutral, ", ")) is a phase-to-neutral limit, but " *
                "the bus has no neutral terminal. The OPF does not enforce it here.",
                Dict{String,Any}("fields"=>to_neutral, "reason"=>"phase_to_neutral_limit_needs_neutral",
                                 "n_phases"=>length(phases))))
        end
    end
end

# A lower magnitude limit above zero on a voltage that the grounding holds at 0 V
# can never be met. The OPF adds no row for it and the solution check does not
# judge it (`_held_by_grounding`), so this is where the contradiction in the data
# shows. Any other limit on such a voltage is met trivially and not reported.
function _check_limits_held_at_zero(net, findings, n_checks)
    reasons = _grounded_terminal_reasons(net)
    isempty(reasons) && return nothing
    limits = _bus_voltage_limits(_with_materialized_roles(net), _roles_or_none(net), keys(reasons))
    n_entries = Dict{Tuple{String,String},Int}()
    for e in limits
        n_entries[(e.bus, e.flavour)] = get(n_entries, (e.bus, e.flavour), 0) + 1
    end
    found = Dict{String,Vector{Dict{String,Any}}}()
    for e in limits
        e.held || continue
        n_checks[] += 1
        e.lb isa Real && e.lb > 0 || continue
        field = e.flavour * "_min"
        values = net["bus"][e.bus][field]
        # Entries of an array of another length cannot be assigned to terminals
        # (`W.INT.DIM_MISMATCH`), and the OPF build refuses it.
        values isa AbstractVector && length(values) == n_entries[(e.bus, e.flavour)] || continue
        terminals = e.b === nothing ? [e.a] : [e.a, e.b]
        push!(get!(Vector{Dict{String,Any}}, found, e.bus), Dict{String,Any}(
            "field" => field, "terminals" => terminals, "limit" => e.lb,
            "grounded_by" => [reasons[(e.bus, t)] for t in terminals]))
    end
    for (bid, entries) in sort!(collect(found); by=first)
        what = join(("$(x["field"]) = $(x["limit"]) V on " * (length(x["terminals"]) == 1 ?
            "terminal '$(only(x["terminals"]))'" : "terminals '$(join(x["terminals"], "' and '"))'")
            for x in entries), ", ")
        push!(findings, Finding(WARNING, "W.DOM.BUS_LIMIT_NOT_APPLICABLE", :domain_rules, :bus, bid,
            "Bus '$bid': $what can never hold, because the grounding fixes that voltage " *
            "at 0 V. The OPF does not enforce it there and the solution check does not judge it.",
            Dict{String,Any}("fields" => unique(x["field"] for x in entries),
                "reason" => "lower_limit_on_voltage_held_at_zero", "entries" => entries)))
    end
end

# DC-network plausibility: resistances ≥ 0, signed line-to-ground / line-to-neutral
# / line-to-line voltage bounds ordered and self-consistent, ratings positive,
# pole-sign sanity, and grounding-topology heads-up (islanded DC, multi-point
# grounding / earth loop).
function _check_dc_network(net, findings, n_checks)
    dc_buses = get(net, "dc_bus", Dict())
    isempty(dc_buses) && isempty(get(net, "dc_branch", Dict())) &&
        isempty(get(net, "dc_grounding", Dict())) && return

    # --- dc_bus voltage bounds (three families) + pole-sign sanity ---
    for (id, b) in dc_buses
        b isa Dict || continue
        n_checks[] += 1
        terms = string.(get(b, "terminal_names", String[]))
        nwire = length(terms)
        pole  = get(b, "pole", Dict())

        vmin = get(b, "v_dc_min", nothing)
        vmax = get(b, "v_dc_max", nothing)
        if vmin isa AbstractVector && vmax isa AbstractVector &&
           length(vmin) == length(vmax)
            for k in eachindex(vmin)
                if Float64(vmin[k]) > Float64(vmax[k])
                    push!(findings, Finding(ERROR, "E.DOM.DC_VBOUND_INVALID",
                        :domain_rules, :dc_bus, id,
                        "dc_bus '$id': line-to-ground v_dc_min[$k] = $(vmin[k]) > " *
                        "v_dc_max[$k] = $(vmax[k]) V.",
                        Dict{String,Any}("v_dc_min" => vmin, "v_dc_max" => vmax)))
                end
                # pole-sign consistency
                if pole isa Dict && k <= nwire
                    role = get(pole, terms[k], nothing)
                    if role == "POSITIVE" && Float64(vmax[k]) <= 0
                        push!(findings, Finding(WARNING, "W.DOM.DC_POLE_SIGN",
                            :domain_rules, :dc_bus, id,
                            "dc_bus '$id': terminal '$(terms[k])' is a POSITIVE " *
                            "pole but v_dc_max[$k] = $(vmax[k]) ≤ 0.", nothing))
                    elseif role == "NEGATIVE" && Float64(vmin[k]) >= 0
                        push!(findings, Finding(WARNING, "W.DOM.DC_POLE_SIGN",
                            :domain_rules, :dc_bus, id,
                            "dc_bus '$id': terminal '$(terms[k])' is a NEGATIVE " *
                            "pole but v_dc_min[$k] = $(vmin[k]) ≥ 0.", nothing))
                    end
                end
            end
        end

        # A perfectly grounded terminal is at 0 V. A declared interval that
        # excludes zero contradicts the grounding; one that contains zero is
        # redundant. (The OPF builder rejects the same data.)
        grounded = net isa Dict{String,Any} ? _dc_grounded_terminals(net) :
                   Set{Tuple{String,String}}()
        for (k, t) in enumerate(terms)
            (String(id), t) in grounded || continue
            lo = vmin isa AbstractVector && k <= length(vmin) && vmin[k] isa Real ? Float64(vmin[k]) : -Inf
            hi = vmax isa AbstractVector && k <= length(vmax) && vmax[k] isa Real ? Float64(vmax[k]) : Inf
            (lo > 0 || hi < 0) || continue
            push!(findings, Finding(ERROR, "E.DOM.DC_VBOUND_INVALID",
                :domain_rules, :dc_bus, id,
                "dc_bus '$id': terminal '$t' is perfectly grounded (0 V), but its " *
                "declared line-to-ground bounds [$(lo), $(hi)] V exclude zero.",
                Dict{String,Any}("terminal" => t, "grounded" => true,
                                 "v_dc_min" => lo, "v_dc_max" => hi)))
        end

        # line-to-neutral / line-to-line family ordering + topology validity
        lnlo = get(b, "vdc_ln_min", nothing); lnhi = get(b, "vdc_ln_max", nothing)
        lllo = get(b, "vdc_ll_min", nothing); llhi = get(b, "vdc_ll_max", nothing)
        has_ln = lnlo !== nothing || lnhi !== nothing
        has_ll = lllo !== nothing || llhi !== nothing
        if lnlo !== nothing && lnhi !== nothing && Float64(lnlo) > Float64(lnhi)
            push!(findings, Finding(ERROR, "E.DOM.DC_VBOUND_INVALID",
                :domain_rules, :dc_bus, id,
                "dc_bus '$id': vdc_ln_min ($lnlo) > vdc_ln_max ($lnhi) V.", nothing))
        end
        if lllo !== nothing && llhi !== nothing && Float64(lllo) > Float64(llhi)
            push!(findings, Finding(ERROR, "E.DOM.DC_VBOUND_INVALID",
                :domain_rules, :dc_bus, id,
                "dc_bus '$id': vdc_ll_min ($lllo) > vdc_ll_max ($llhi) V.", nothing))
        end
        # Oriented (linear) bounds require pole roles to fix the sign. A line-to-
        # neutral bound needs each non-return terminal tagged POSITIVE/NEGATIVE; a
        # line-to-line bound needs both a POSITIVE and a NEGATIVE pole.
        if has_ln
            ret = nothing
            if pole isa Dict
                for (t, r) in pole; String(r) == "METALLIC_RETURN" && (ret = t) end
            end
            for t in terms
                t == ret && continue
                role = pole isa Dict ? String(get(pole, t, "")) : ""
                if !(role in ("POSITIVE", "NEGATIVE"))
                    push!(findings, Finding(ERROR, "E.DOM.DC_POLE_ROLE_REQUIRED",
                        :domain_rules, :dc_bus, id,
                        "dc_bus '$id': terminal '$t' needs a POSITIVE/NEGATIVE pole " *
                        "role to orient its line-to-neutral voltage bound.",
                        Dict{String,Any}("terminal" => t)))
                end
            end
        end
        if has_ll
            haspos = pole isa Dict && any(String(r) == "POSITIVE"  for (_, r) in pole)
            hasneg = pole isa Dict && any(String(r) == "NEGATIVE"  for (_, r) in pole)
            if !(haspos && hasneg)
                push!(findings, Finding(ERROR, "E.DOM.DC_POLE_ROLE_REQUIRED",
                    :domain_rules, :dc_bus, id,
                    "dc_bus '$id': line-to-line bound needs both a POSITIVE and a " *
                    "NEGATIVE pole role.", nothing))
            end
        end
        # line-to-line needs two poles (≥ 3-wire bipole)
        if has_ll && nwire < 3
            push!(findings, Finding(ERROR, "E.DOM.DC_LL_BOUND_NO_POLE",
                :domain_rules, :dc_bus, id,
                "dc_bus '$id' has a line-to-line bound but only $nwire wire(s) — " *
                "line-to-line voltage needs a positive and a negative pole (bipole).",
                Dict{String,Any}("wires" => nwire)))
        end
        # line-to-neutral needs a return/neutral conductor (≥ 2-wire)
        if has_ln && nwire < 2
            push!(findings, Finding(ERROR, "E.DOM.DC_LN_BOUND_NO_NEUTRAL",
                :domain_rules, :dc_bus, id,
                "dc_bus '$id' has a line-to-neutral bound but only $nwire wire(s) — " *
                "no return/neutral conductor.",
                Dict{String,Any}("wires" => nwire)))
        end
        # Families that cannot hold simultaneously. The pole-to-pole voltage is
        # v(POSITIVE) - v(NEGATIVE), so the line-to-ground bounds confine it to
        # [min(pos) - max(neg), max(pos) - min(neg)]. A line-to-line band that
        # misses that interval leaves no operating point.
        if has_ll && pole isa Dict && vmin isa AbstractVector && vmax isa AbstractVector &&
           length(vmin) == length(vmax)
            kp = findall(k -> get(pole, terms[k], nothing) == "POSITIVE", 1:min(nwire, length(vmin)))
            kn = findall(k -> get(pole, terms[k], nothing) == "NEGATIVE", 1:min(nwire, length(vmin)))
            if length(kp) == 1 && length(kn) == 1
                p, n = kp[1], kn[1]
                reach_lo = Float64(vmin[p]) - Float64(vmax[n])
                reach_hi = Float64(vmax[p]) - Float64(vmin[n])
                above = llhi !== nothing && Float64(llhi) < reach_lo - 1e-6
                below = lllo !== nothing && Float64(lllo) > reach_hi + 1e-6
                if reach_lo <= reach_hi && (above || below)
                    push!(findings, Finding(WARNING, "W.DOM.DC_VBOUND_INCONSISTENT",
                        :domain_rules, :dc_bus, id,
                        "dc_bus '$id': the line-to-ground bounds allow a pole-to-pole voltage of " *
                        "$(round(reach_lo; digits=1)) to $(round(reach_hi; digits=1)) V, which the " *
                        "line-to-line band ($(something(lllo, "-")) to $(something(llhi, "-")) V) " *
                        "does not overlap; the two bound families cannot hold together.",
                        Dict{String,Any}("vdc_ll_min" => lllo, "vdc_ll_max" => llhi,
                            "ll_reachable_min" => reach_lo, "ll_reachable_max" => reach_hi)))
                end
            end
        end
    end

    # --- dc_branch: unusual resistances, ratings ≥ 0 ---
    for (id, br) in get(net, "dc_branch", Dict())
        br isa Dict || continue
        n_checks[] += 1
        # Zero and negative resistances have a mathematical meaning and the OPF
        # solves them as given, so both are warnings.
        r = get(br, "r", nothing)
        entries = r isa Union{Real,AbstractVector} ? collect(Any, r) : Any[]
        negative = findall(x -> x isa Real && x < 0, entries)
        zero_r = findall(x -> x isa Real && iszero(x), entries)
        if !isempty(negative)
            push!(findings, Finding(WARNING, "W.DOM.DC_R_NEGATIVE", :domain_rules,
                :dc_branch, id,
                "dc_branch '$id': r = $(r) Ω has a negative per-conductor entry. The OPF " *
                "applies Ohm's law with that value, so the conductor generates power.",
                Dict{String,Any}("r" => r, "conductors" => negative)))
        end
        if !isempty(zero_r)
            push!(findings, Finding(WARNING, "W.DOM.DC_R_ZERO", :domain_rules,
                :dc_branch, id,
                "dc_branch '$id': r = $(r) Ω has a zero per-conductor entry. The OPF " *
                "models that conductor as ideal: no voltage drop and no loss.",
                Dict{String,Any}("r" => r, "conductors" => zero_r)))
        end
        imax = get(br, "i_max", nothing)
        # Zero is a valid "off" rating (the OPF pins the current, as for AC
        # branches) and is reported as W.DOM.ZERO_LIMIT; negative is empty.
        if imax isa AbstractVector && any(<(0), Float64.(imax))
            push!(findings, Finding(ERROR, "E.DOM.DC_RATING_NONPOSITIVE",
                :domain_rules, :dc_branch, id,
                "dc_branch '$id': i_max = $(imax) A has a negative entry.",
                Dict{String,Any}("i_max" => imax)))
        end
        pmax = get(br, "p_max", nothing)
        if pmax isa Real && pmax < 0
            push!(findings, Finding(ERROR, "E.DOM.DC_RATING_NONPOSITIVE",
                :domain_rules, :dc_branch, id,
                "dc_branch '$id': p_max = $(pmax) W is negative.",
                Dict{String,Any}("p_max" => pmax)))
        end
    end

    # --- dc_grounding: negative r (zero is a perfect ground) ---
    groundings = get(net, "dc_grounding", Dict())
    for (id, g) in groundings
        g isa Dict || continue
        n_checks[] += 1
        r = get(g, "r", nothing)
        if r !== nothing && Float64(r) < 0
            push!(findings, Finding(WARNING, "W.DOM.DC_GROUNDING_R_NEGATIVE",
                :domain_rules, :dc_grounding, id,
                "dc_grounding '$id': r = $(r) Ω is negative. The OPF applies Ohm's law " *
                "with that value, so the grounding generates power.",
                Dict{String,Any}("r" => r)))
        end
    end

    # Several earth connections in one group of tied DC terminals: a valid
    # configuration in which earth is a current path. Reported for
    # information, with the earth connections the OPF builder stamps.
    if !isempty(dc_buses)
        connections = _dc_earth_connections(net)
        for terminals in _dc_current_groups(net)
            members = Set(terminals)
            inside = [c for c in connections if c.node in members]
            nodes = unique(c.node for c in inside)
            length(nodes) > 1 || continue
            resistive = any(c -> c.kind == :resistive_grounding, inside)
            group_buses = sort!(unique(first.(terminals)))
            push!(findings, Finding(INFO, "I.DOM.DC_MULTIPOINT_GROUNDING",
                :domain_rules, :network, nothing,
                "DC terminals tied together on dc_bus(es) $(join(group_buses, ", ")) are " *
                "connected to earth at $(length(nodes)) terminals " *
                "($(join(sort!(unique(c.owner for c in inside)), ", "))). Earth is " *
                "then a current path between them: an earth current is possible, " *
                "and its value depends on the operating point (it can be zero, for " *
                "example in balanced operation)." *
                (resistive ? " losses.p_loss_dc reports the conductor loss only; " *
                    "the loss in the grounding resistances is not included." : ""),
                Dict{String,Any}("dc_buses" => group_buses,
                    "n_earth_terminals" => length(nodes),
                    "earth_connections" => [Dict{String,Any}("kind" => String(c.kind),
                        "owner" => c.owner, "dc_bus" => c.node[1],
                        "terminal" => c.node[2]) for c in inside])))
        end
    end

    # --- islanded DC bus (no energizing element reachable in the DC island) ---
    # A dc_bus is islanded only when NO converter (IBR) or dc_source sits anywhere
    # in its DC island (dc_buses joined by dc_branches). A junction bus, or a
    # dc_load bus fed through a dc_branch from a converter/source elsewhere, is not
    # islanded — the previous check required a DIRECTLY-attached IBR and mislabeled
    # both.
    if !isempty(dc_buses)
        dc_set   = Set(string(k) for k in keys(dc_buses))
        par      = Dict(b => b for b in dc_set)
        fnd(x)   = (par[x] == x ? x : (par[x] = fnd(par[x])))
        for (_, br) in get(net, "dc_branch", Dict())
            br isa Dict || continue
            a = string(get(br, "dc_bus_from", "")); c = string(get(br, "dc_bus_to", ""))
            (a in dc_set && c in dc_set) && (par[fnd(a)] = fnd(c))
        end
        _src_buses(comp) = Set(string(get(e, "dc_bus", "")) for (_, e) in
                               get(net, comp, Dict()) if e isa Dict && haskey(e, "dc_bus"))
        energizing = union(_src_buses("ibr"), _src_buses("dc_source"))
        energized_islands = Set(fnd(b) for b in energizing if b in dc_set)
        for (id, _) in dc_buses
            fnd(string(id)) in energized_islands && continue
            push!(findings, Finding(WARNING, "W.DOM.DC_BUS_NO_CONVERTER",
                :domain_rules, :dc_bus, id,
                "dc_bus '$id' is in a DC island with no converter (IBR) or dc_source — " *
                "islanded DC node (no element can energize it).",
                nothing))
        end
    end

    # --- droop control consistent with the converter's P/Q/S capability ---
    # The droop law P = f(v_dc) is a hard equality; if its reference or saturation
    # range fights the converter's own active-power box or apparent-power circle the
    # OPF turns infeasible. Flag the static conflicts.
    profiles = get(net, "control_profile", Dict())
    for (id, inv) in get(net, "ibr", Dict())
        inv isa Dict && String(get(inv, "dc_control", "P")) == "droop" || continue
        smax = Float64.(get(inv, "s_max", Float64[]))
        pmax = Float64.(get(inv, "p_max", Float64[]))
        pmin = Float64.(get(inv, "p_min", Float64[]))
        P_hi = !isempty(pmax) ? sum(pmax) : (isempty(smax) ? 0.0 :  sum(smax))
        P_lo = !isempty(pmin) ? sum(pmin) : (isempty(smax) ? 0.0 : -sum(smax))
        p_ref = Float64(get(inv, "dc_p_ref", 0.0))
        (isnan(P_lo) || isnan(P_hi)) && continue      # a limit that cannot be read
        if !(isfinite(P_lo) && isfinite(P_hi))
            push!(findings, Finding(WARNING, "W.DOM.DC_DROOP_BOUNDS",
                :domain_rules, :ibr, id,
                "IBR '$id': the droop saturates at the active-power limits, but these " *
                "are unlimited. The OPF refuses the case: give finite p_min and p_max, " *
                "or a finite s_max.",
                Dict{String,Any}("dc_p_ref" => p_ref, "p_lo" => P_lo, "p_hi" => P_hi)))
            continue
        end
        if p_ref > P_hi + 1e-6 || p_ref < P_lo - 1e-6
            push!(findings, Finding(WARNING, "W.DOM.DC_DROOP_BOUNDS",
                :domain_rules, :ibr, id,
                "IBR '$id': droop dc_p_ref = $(p_ref) W is outside the converter's " *
                "net active-power capability [$(round(P_lo)), $(round(P_hi))] W — the " *
                "droop equality will fight the P bounds (risking infeasibility).",
                Dict{String,Any}("dc_p_ref" => p_ref, "p_lo" => P_lo, "p_hi" => P_hi)))
        end
        # Droop saturates at ±ΣP, but a power-factor profile forces Q = tanφ·P, so the
        # apparent-power circle caps P at s_max·cosφ < ΣP: the saturation is then
        # unreachable.
        cp = get(inv, "control_profile", nothing)
        has_pf = cp isa AbstractString && haskey(profiles, cp) &&
                 get(profiles[cp], "power_factor", nothing) isa Dict
        if has_pf && !isempty(smax)
            push!(findings, Finding(WARNING, "W.DOM.DC_DROOP_BOUNDS",
                :domain_rules, :ibr, id,
                "IBR '$id': droop control combined with a power_factor profile — the " *
                "forced reactive power shrinks the active-power headroom (s_max " *
                "circle) below the droop's saturation limit, which can make the droop " *
                "setpoint unreachable.",
                Dict{String,Any}("control_profile" => cp)))
        end
    end
end

# How far above the upper voltage limit a Volt-watt curve may start, as a fraction,
# before it reads as a curve of another voltage. 253 V on a 230 V supply is at the
# common +10 % limit and within this of a limit of +0 %.
const _VOLT_WATT_ABOVE_LIMIT = 0.10
# The upper limit assumed for a bus that declares none, as a fraction above its
# nominal voltage. Without it, 253 V would be flagged on the 220 V service on which
# the smart-IBR pass installs it.
const _VOLT_WATT_ASSUMED_LIMIT = 0.10

# Warn when every breakpoint of a Volt-var/Volt-watt curve lies on one side of the
# voltage band of the IBR's bus: the droop is then saturated over the whole band.
# The band is that of the voltage the curve reads, so a phase-to-phase curve is not
# compared with phase-to-earth limits. A bus that declares no such limits is
# represented by the nominal voltage the unit reads.
function _check_droop_breakpoint_band(net, findings, n_checks)
    profiles = get(net, "control_profile", Dict())
    profiles isa Dict && !isempty(profiles) || return
    buses = get(net, "bus", Dict())
    voltages = nothing      # built once, for the first curve without limits

    for (inv_id, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        cp_id = get(inv, "control_profile", nothing)
        cp_id isa AbstractString || continue
        cp = get(profiles, cp_id, nothing)
        cp isa Dict || continue
        get(buses, get(inv, "bus", ""), nothing) isa Dict || continue

        for law in ("volt_var", "volt_watt")
            sub = get(cp, law, nothing)
            sub isa Dict || continue
            bps = get(sub, "breakpoints", nothing)
            bps isa AbstractVector || continue
            n_checks[] += 1
            all(b -> b isa Real && isfinite(b), bps) && !isempty(bps) || continue
            vals = Float64.(bps)
            reference = get(sub, "voltage_reference", "PN_PER_PHASE")
            _known_voltage_reference(reference) || continue
            band, basis = _droop_limit_band(net, inv, reference), "limits"
            if band === nothing
                voltages === nothing && (voltages = _ConnectionVoltages(net))
                read = _ibr_monitored_nominals(voltages, inv, reference)
                read.volts === nothing && continue
                band, basis = extrema(read.volts), "nominal"
            end
            lo, hi = band
            # The band lies wholly in a saturated tail of the curve only when
            # every breakpoint is on one side of it. Breakpoints beyond the
            # band on both sides are how grid codes specify the curve (for
            # example AS/NZS 4777.2 volt-var 207–258 V against a 216–253 V
            # band): the sloped segments still cross the band.
            side = all(<=(lo), vals) ? "below" : all(>=(hi), vals) ? "above" : nothing
            side === nothing && continue
            # A Volt-watt law is meant to leave P alone up to the supply limit, so
            # a curve that starts at or just above it is not out of place.
            upper = basis == "limits" ? hi : (1 + _VOLT_WATT_ASSUMED_LIMIT) * hi
            law == "volt_watt" && side == "above" &&
                minimum(vals) <= (1 + _VOLT_WATT_ABOVE_LIMIT) * upper && continue
            push!(findings, Finding(WARNING,
                "W.DOM.DROOP_BREAKPOINT_OUTSIDE_BAND", :domain_rules, :ibr, inv_id,
                "IBR '$inv_id': every $law breakpoint ($(vals) V) lies $side the " *
                (basis == "limits" ?
                    "bus voltage band [$(round(lo,digits=1)), $(round(hi,digits=1))] V; " *
                    "the droop is saturated over the whole feasible range." :
                    "nominal voltage the unit reads ($(round(lo,digits=1)) V); " *
                    "the droop is saturated there."),
                Dict{String,Any}("breakpoints" => vals, "law" => law, "basis" => basis,
                    "voltage_reference" => reference,
                    "band_V" => [lo, hi], "side" => side)))
        end
    end
end

# The declared limits of the voltage a droop law reads, over all coils, as
# `(lo, hi)`, or `nothing`. Without `vpn_*` limits a phase-to-neutral law is
# compared with `v_min`/`v_max`, which bound the phase to earth: the neutral shift
# between the two is small against the distance to a saturated curve.
function _droop_limit_band(net, inv, reference)
    tm = get(inv, "terminal_map", nothing)
    tm isa AbstractVector && all(t -> t isa AbstractString, tm) && !isempty(tm) || return nothing
    neutrals = _neutral_labels(net)
    topology = string(get(inv, "topology", "FOUR_LEG"))
    topology == "SINGLE_PHASE" && length(tm) < 2 && return nothing
    windows = [first(_ibr_coil_droop_window(net, inv, k, (voltage_reference=reference,)))
               for (k, _) in _ibr_coil_keys(inv, neutrals)]
    isempty(windows) && return nothing
    any(isnothing, windows) || return (minimum(first, windows), maximum(last, windows))
    # A pair of phases has no other limits.
    for (k, t) in _ibr_coil_keys(inv, neutrals)
        spec = _ibr_droop_monitor_terminals(inv, reference, topology, k, t, neutrals)
        spec === nothing && return nothing
        all(p -> p[2] === nothing || p[1] in neutrals || p[2] in neutrals, spec.pairs) || return nothing
    end
    bus = net["bus"][inv["bus"]]
    vmin, vmax = get(bus, "v_min", nothing), get(bus, "v_max", nothing)
    vmin isa AbstractVector && !isempty(vmin) && vmax isa AbstractVector && !isempty(vmax) || return nothing
    lo, hi = minimum(Float64.(vmin)), maximum(Float64.(vmax))
    # An entry without an upper limit leaves the band open; without a lower one it starts at 0.
    isfinite(hi) ? (max(lo, 0.0), hi) : nothing
end

# Warn where reactive power priority cannot keep a coil on its Volt-var curve
# over the declared voltage window: the curve asks for reactive power that the
# reactive box, the rating, the current limit, a minimum power factor or the
# Volt-watt cap leave no active power for. The builder keeps Q on the curve
# and has no rule that clips it, so the OPF can only keep the voltage away
# from that range: an implied voltage limit the device itself does not have.
# Coils whose status is indeterminate (no window where one is needed, a current
# limit on another quantity, laws on different voltages) are not reported.
function _check_volt_var_capability(net, findings, n_checks)
    profiles = get(net, "control_profile", Dict())
    profiles isa AbstractDict && !isempty(profiles) || return
    nl = _neutral_labels(net)
    minimum_pf = try
        first(_power_factor_config_check!(net, Finding[]; strict=false))
    catch
        nothing
    end
    ids = String[]; found = Ragged{_ImpliedVoltageLimit}()
    for (inv_id, inv) in get(net, "ibr", Dict())
        inv isa AbstractDict || continue
        get(inv, "control_profile", nothing) isa AbstractString || continue
        rules = try
            _ibr_control_rules(inv, profiles, nl,
                minimum_pf isa AbstractDict ? get(minimum_pf, inv_id, nothing) : nothing)
        catch e
            e isa Union{ArgumentError,MethodError,InexactError,KeyError,BoundsError} || rethrow()
            continue
        end
        rules.volt_var === nothing && continue
        n_checks[] += 1
        ranges = _ibr_power_ranges(rules)
        n_found = length(found.val)
        for k in 1:rules.n_coils
            w, applies = _ibr_coil_droop_window(net, inv, k, rules.volt_var)
            st = _ibr_volt_var_capability_status(rules, k, w; current_applies=applies,
                                                 ranges=ranges)
            st.status === :implied_voltage_limit || continue
            lo, hi = w === nothing ? (NaN, NaN) : w
            limit = UInt8(findfirst(==(st.limit), _VOLT_VAR_LIMITS))
            push!(found.val, (coil=Int32(k), limit=limit, witness=st.witness, excess=st.excess,
                              in_var=st.unit == "var", declared=w !== nothing, lo=lo, hi=hi))
        end
        length(found.val) == n_found && continue
        push!(ids, String(inv_id)); _close_row!(found)
    end
    _push_batch!(findings, WARNING, "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY", :domain_rules, :ibr,
                 ids, found, _describe_implied_voltage_limit)
end

# One coil whose Volt-var curve asks for more than the device can give over the
# voltage window `[lo, hi]`, when one is `declared`. `limit` is a position in
# `_VOLT_VAR_LIMITS`, the limits `_volt_var_active_interval` can name.
const _VOLT_VAR_LIMITS = (:q_max, :q_min, :s_max, :i_max, :min_pf, :volt_watt, :p_box)
const _ImpliedVoltageLimit = @NamedTuple{coil::Int32, limit::UInt8, witness::Float64,
    excess::Float64, in_var::Bool, declared::Bool, lo::Float64, hi::Float64}

function _describe_implied_voltage_limit(inv_id, found)
    unit(c) = c.in_var ? "var" : "W"
    limit(c) = String(_VOLT_VAR_LIMITS[c.limit])
    coils = Dict{String,Any}[Dict{String,Any}("coil" => Int(c.coil), "limit" => limit(c),
        "witness_V" => c.witness, "excess" => c.excess, "excess_unit" => unit(c),
        "window_V" => c.declared ? [c.lo, c.hi] : nothing,
        "window_declared" => c.declared) for c in found]
    worst = found[argmax([c.excess for c in found])]
    message = "IBR '$inv_id': at $(round(worst.witness; digits=2)) V" *
        (worst.declared ? "" :
            " (no limit is declared for the voltage it monitors, so every voltage was assessed)") *
        " its Volt-var curve " *
        "asks for reactive power that its $(limit(worst)) limit leaves no active " *
        "power for (short by $(round(worst.excess; sigdigits=4)) " *
        "$(unit(worst))). The OPF keeps reactive power on the curve, so it " *
        "can only keep the voltage away from that range, a limit the device itself " *
        "does not have."
    (message, Dict{String,Any}("ibr" => String(inv_id), "coils" => coils))
end

function _check_load_power_factor(net, findings, thresh, n_checks)
    pf_min = Float64(thresh["pf_min"])
    for (id, l) in get(net, "load", Dict())
        p = Float64.(get(l, "p_nom", Float64[]))
        q = Float64.(get(l, "q_nom", Float64[]))
        isempty(p) && continue
        n_checks[] += 1
        for (pi, qi) in zip(p, q)
            s = hypot(pi, qi)
            s <= 0 && continue
            # |p|/s: a negative-p load (embedded export, tolerated by
            # I.DOM.NEGATIVE_LOAD) must not read as pf < 0 here.
            pf = abs(pi) / s
            if pf < pf_min
                push!(findings, Finding(WARNING, "W.DOM.LOAD_PF_LOW", :domain_rules, :load, id,
                    "Load '$id' has power factor $(round(pf, digits=3)) < $pf_min.",
                    Dict{String,Any}("pf" => pf, "threshold" => pf_min)))
                break  # one warning per load
            end
        end
    end
end

function _check_generator_cost(net, findings, thresh, n_checks)
    cost_max = Float64(thresh["cost_max_per_kwh"])
    for (id, g) in get(net, "generator", Dict())
        haskey(g, "cost") || continue
        n_checks[] += 1
        # cost is a per-phase energy-price vector ($/kWh); a scalar is
        # tolerated here for validation only (the OPF requires the vector form)
        c = g["cost"]
        costs = c isa AbstractVector ? Float64.(c) : [Float64(c)]
        if any(<(0), costs)
            push!(findings, Finding(WARNING, "W.DOM.GEN_COST_NEGATIVE", :domain_rules,
                :generator, id,
                "Generator '$id' has negative cost $(minimum(costs)) \$/kWh.",
                Dict{String,Any}("cost" => costs)))
        elseif any(>(cost_max), costs)
            push!(findings, Finding(WARNING, "W.DOM.GEN_COST_HIGH", :domain_rules,
                :generator, id,
                "Generator '$id' cost $(maximum(costs)) \$/kWh exceeds threshold $cost_max \$/kWh.",
                Dict{String,Any}("cost" => costs, "threshold" => cost_max)))
        end
    end
end

"""
    _check_cost_phase_uniformity(net, findings, n_checks)

Warn when a dispatchable element's per-phase `cost` vector is non-uniform across
phases. Costs usually represent a single \$/kWh price applied symmetrically; a
vector with differing entries is more often a data-entry slip than an intended
per-phase price signal. Covers `generator` and `voltage_source` today; extend the
`elements` list as further dispatchable element types gain a `cost` field.
"""
function _check_cost_phase_uniformity(net, findings, n_checks)
    elements = (("generator", :generator), ("voltage_source", :voltage_source))
    for (key, kind) in elements
        for (id, el) in get(net, key, Dict())
            el isa Dict || continue
            haskey(el, "cost") || continue
            c = el["cost"]
            c isa AbstractVector || continue   # scalar cost is uniform by definition
            costs = Float64.(c)
            length(costs) > 1 || continue
            n_checks[] += 1
            spread = maximum(costs) - minimum(costs)
            # Relative tolerance against the largest |cost|; absolute floor guards
            # the all-near-zero case.
            scale = maximum(abs, costs)
            if spread > max(1e-9, 1e-6 * scale)
                push!(findings, Finding(WARNING, "W.DOM.COST_PHASE_NONUNIFORM",
                    :domain_rules, kind, id,
                    "$(uppercasefirst(replace(key, '_' => ' '))) '$id' has " *
                    "non-uniform per-phase cost $(costs) — costs usually apply " *
                    "symmetrically across phases; check this is intentional.",
                    Dict{String,Any}("cost" => costs, "spread" => spread)))
            end
        end
    end
end

"""
    _check_source_voltage_margin(net, findings, thresh, n_checks)

Warn when a voltage source's fixed `v_magnitude` sits within
`source_v_margin_frac` of the (v_max − v_min) band from either bound, on the
source bus or on a same-voltage-base neighbor (reachable via lines/switches;
transformers change the base and are not crossed). A fixed source voltage hard
against a neighbor's phase bound leaves the OPF little headroom there. On the
source bus itself the OPF does not enforce the bound at the terminals the source
fixes. Setpoints and bounds are matched by terminal label, through the
branch's terminal maps for a neighbor; neutral terminals are not compared.
"""
function _check_source_voltage_margin(net, findings, thresh, n_checks)
    margin_frac = Float64(get(thresh, "source_v_margin_frac", 0.05))
    buses = get(net, "bus", Dict())
    sources = get(net, "voltage_source", Dict())
    isempty(sources) && return

    # The bands are per phase terminal; without usable roles (a malformed
    # declaration, reported by the conventions check) they cannot be matched.
    roles = _terminal_roles_or_nothing(net)
    roles === nothing && return

    # Same-base adjacency: lines and switches preserve the voltage base. Each
    # entry keeps the branch's conductor pairs (near terminal, far terminal),
    # because the two ends may name or order their terminals differently. Only
    # branches at a source bus are needed.
    source_buses = Set(get(vs, "bus", "") for (_, vs) in sources if vs isa Dict)
    adj = Dict{String,Vector{Tuple{String,Vector{Tuple{String,String}}}}}()
    for key in ("line", "switch")
        for (_, br) in get(net, key, Dict())
            br isa Dict || continue
            bf = get(br, "bus_from", ""); bt = get(br, "bus_to", "")
            (isempty(bf) || isempty(bt)) && continue
            (bf in source_buses || bt in source_buses) || continue
            pairs = collect(zip(_terminal_list(get(br, "terminal_map_from", nothing)),
                                _terminal_list(get(br, "terminal_map_to", nothing))))
            push!(get!(adj, bf, []), (bt, pairs))
            push!(get!(adj, bt, []), (bf, [(t, f) for (f, t) in pairs]))
        end
    end

    # What the check needs of a bus, read once however many sources and branches
    # reach it: the band (entry position, lower, upper) of each terminal that has
    # both bounds, and its grounded terminals. Neutral-role terminals are left out:
    # a second one can have a bound entry, but its normal voltage is 0 V, so being
    # near a lower bound of 0 V says nothing.
    Band = @NamedTuple{phase::Int, lo::Float64, hi::Float64}
    limits = Dict{String,Tuple{Dict{String,Band},Vector{String}}}()
    function bus_limits(bid)
        get!(limits, bid) do
            bands = Dict{String,Band}()
            bus = get(buses, bid, nothing)
            bus isa Dict || return bands, String[]
            vmin, _ = _bus_phase_limit(bus, roles, "v_min")
            vmax, _ = _bus_phase_limit(bus, roles, "v_max")
            neutral = _declared_bus_neutral(roles, bus)
            for (k, t) in enumerate(_bound_vector_terminals(bus, roles))
                (t == neutral || t in roles.neutral) && continue
                haskey(vmin, t) && haskey(vmax, t) || continue
                # An entry without a limit gives no band.
                isfinite(vmin[t]) && isfinite(vmax[t]) || continue
                vmax[t] > vmin[t] && (bands[t] = (phase=k, lo=vmin[t], hi=vmax[t]))
            end
            bands, String.(_terminal_list(get(bus, "perfectly_grounded_terminals", nothing)))
        end
    end

    for (sid, vs) in sources
        vs isa Dict || continue
        src_bus = get(vs, "bus", "")
        isempty(src_bus) && continue
        source_bus = get(buses, src_bus, nothing)
        source_bus isa Dict || continue
        setpoints, _ = _source_phase_setpoints(vs, source_bus, roles)
        filter!(r -> !(r.terminal in roles.neutral), setpoints)
        isempty(setpoints) && continue
        n_checks[] += 1

        # The Finding for setpoint `v` arriving at `terminal` of bus `bid`, or
        # `nothing` when it is clear of both bounds there.
        function near_bound(bid, terminal, v)
            bands, grounded = bus_limits(bid)
            at = get(bands, terminal, nothing)
            (at === nothing || _grounded_zero(grounded, terminal, v)) && return nothing
            band = at.hi - at.lo
            margin = margin_frac * band
            near_lo = v <= at.lo + margin
            near_lo || v >= at.hi - margin || return nothing
            side = near_lo ? "lower" : "upper"
            bound = near_lo ? at.lo : at.hi
            outside = near_lo ? v < bound : v > bound
            position = outside ? "is $(near_lo ? "below" : "above") the $side voltage bound" :
                "is within $(round(margin_frac*100, digits=1)) % of the band width from the $side voltage bound"
            where, consequence = bid != src_bus ?
                ("neighbor bus '$bid'", "little OPF headroom; risk of infeasibility") :
                ("its bus '$bid'", outside ?
                    "the source fixes this terminal outside its declared band, which the OPF does not enforce there" :
                    "the source fixes this terminal, so its voltage cannot move away from the bound")
            Finding(WARNING, "W.DOM.SOURCE_V_NEAR_BOUND", :domain_rules, :voltage_source, sid,
                "Voltage source '$sid' magnitude $(round(v, digits=1)) V (terminal '$terminal') " *
                "$position $(round(bound, digits=1)) V on $where — $consequence.",
                Dict{String,Any}("v_magnitude" => v, "bus" => bid, "terminal" => terminal,
                    "phase" => at.phase, "side" => side, "bound" => bound, "band" => band))
        end
        # Source bus, then its same-base neighbors (one hop is enough to cover
        # "the next bus"; lines/switches share the base so bounds are comparable).
        # One warning per source.
        function first_near_bound()
            for r in setpoints
                f = near_bound(src_bus, r.terminal, r.vm)
                f === nothing || return f
            end
            for (nb, pairs) in get(adj, src_bus, ()), r in setpoints, (near, far) in pairs
                near == r.terminal || continue
                f = near_bound(nb, far, r.vm)
                f === nothing || return f
            end
            return nothing
        end
        f = first_near_bound()
        f === nothing || push!(findings, f)
    end
end

"""
    _check_shunt_on_grounded_terminal(net, findings, n_checks)

Warn when a `shunt` connects to a terminal that is also perfectly grounded — i.e.
a terminal whose voltage is pinned to 0 V, either by the bus's
`perfectly_grounded_terminals` or by being the neutral of a voltage-source bus
(the source pins its neutral to system ground). On such a terminal the shunt draws
`I = G·V = 0` current, so it is completely inert: it has no effect on the solution
and usually signals either a redundant element or that impedance grounding was
intended where a hard V=0 ground was actually declared.
"""
function _check_shunt_on_grounded_terminal(net, findings, n_checks)
    buses = get(net, "bus", Dict())

    # Build the set of perfectly-grounded (bus, terminal) pairs.
    grounded = Set{Tuple{String,String}}()
    for (bid, bus) in buses
        bus isa Dict || continue
        for t in get(bus, "perfectly_grounded_terminals", String[])
            push!(grounded, (bid, string(t)))
        end
    end
    # Source-bus neutrals are pinned to 0 V by the voltage source.
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa Dict || continue
        bus = get(vs, "bus", "")
        b   = get(buses, bus, Dict())
        nt  = b isa Dict ? _neutral_terminal(b) : nothing
        nt === nothing || push!(grounded, (bus, string(nt)))
    end
    isempty(grounded) && return

    for (id, sh) in get(net, "shunt", Dict())
        sh isa Dict || continue
        bus = get(sh, "bus", "")
        for t in Vector{String}(get(sh, "terminal_map", String[]))
            (bus, t) in grounded || continue
            n_checks[] += 1
            push!(findings, Finding(WARNING, "W.DOM.SHUNT_ON_GROUNDED", :domain_rules,
                :shunt, id,
                "Shunt '$id' is connected to terminal '$t' of bus '$bus', which is " *
                "perfectly grounded (V = 0) — the shunt draws G·V = 0 current and " *
                "is inert. Drop the redundant shunt, or remove the perfect ground " *
                "if impedance grounding was intended.",
                Dict{String,Any}("bus" => bus, "terminal" => t)))
        end
    end
end

"""
    _check_source_on_grounded_terminal(net, findings, n_checks)

Error when a voltage source sets a nonzero reference on a terminal the OPF
holds at 0 V. That set is the OPF's own (`_grounded_terminal_reasons`):
terminals in a bus's `perfectly_grounded_terminals`, the declared
neutral of every voltage-source bus, and transformer neutrals with an explicit
zero grounding impedance. The OPF build refuses the conflicting reference. A
zero reference on a grounded terminal (the usual grounded source neutral) is
consistent and not reported.
"""
function _check_source_on_grounded_terminal(net, findings, n_checks)
    grounded = _grounded_terminal_reasons(net)
    isempty(grounded) && return

    for (sid, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        bus = string(get(vs, "bus", ""))
        tm = string.(get(vs, "terminal_map", String[]))
        vm = get(vs, "v_magnitude", Float64[])
        vm isa AbstractVector || continue
        n_checks[] += 1
        for (k, t) in enumerate(tm)
            haskey(grounded, (bus, t)) && k <= length(vm) || continue
            v = vm[k]
            v isa Real && isfinite(v) && !iszero(v) || continue
            reason = grounded[(bus, t)]
            push!(findings, Finding(ERROR, "E.DOM.SOURCE_ON_GROUNDED", :domain_rules,
                :voltage_source, sid,
                "Voltage source '$sid' sets terminal '$t' of bus '$bus' to " *
                "$(v) V, but the OPF holds that terminal at 0 V ($reason); the " *
                "OPF build refuses the conflicting reference.",
                Dict{String,Any}("bus" => bus, "terminal" => t, "v_magnitude" => v,
                                 "grounded_by" => reason)))
        end
    end
end

function _check_line_impedance(net, findings, thresh, n_checks)
    r_min = Float64(thresh["r_series_min"])
    linecodes = get(net, "linecode", Dict())
    for (id, lc) in linecodes
        lc isa Dict || continue
        R = _pattern_keys_to_matrix(lc, "R_series_")
        R isa AbstractMatrix || continue
        n_checks[] += 1
        low = [i for i in 1:size(R, 1) if R[i, i] < r_min]
        if !isempty(low)
            push!(findings, Finding(WARNING, "W.DOM.LC_ZERO_R", :domain_rules,
                :linecode, id,
                "Linecode '$id' has near-zero or negative self-resistance on " *
                "diagonal entr$(length(low) == 1 ? "y" : "ies") $(low) " *
                "(superconducting?).",
                Dict{String,Any}("entries" => low, "threshold" => r_min)))
        end
    end
end

function _check_zero_limits(net, findings, n_checks)
    # A literal zero limit forces zero flow, a valid "off" rating that the OPF
    # builds as a pinned output. Source tools often use 0 to mean "no limit"
    # — classic semantic abuse worth surfacing.
    for (comp_type, csym, fields) in (
            ("linecode", :linecode, ("i_max", "s_max")), ("line", :line, ("i_max", "s_max")),
            ("switch", :switch, ("i_max", "s_max")), ("generator", :generator, ("i_max", "s_max")),
            ("ibr", :ibr, ("i_max", "s_max")), ("dc_branch", :dc_branch, ("i_max", "p_max")))
        for (id, c) in get(net, comp_type, Dict())
            c isa Dict || continue
            for field in fields
                haskey(c, field) || continue
                n_checks[] += 1
                v = c[field]
                vals = Float64[x for x in (v isa AbstractVector ? v : [v]) if x isa Real]
                if any(==(0.0), vals)
                    push!(findings, Finding(WARNING, "W.DOM.ZERO_LIMIT",
                        :domain_rules, csym, id,
                        "$comp_type '$id' has a zero entry in $field — read " *
                        "literally this pins that flow or output to zero; if it " *
                        "means 'no limit', drop the field instead.",
                        Dict{String,Any}("field" => field, "values" => vals)))
                end
            end
        end
    end
end

# A zero `s_max` or `i_max` entry pins coil k's output to zero (P = Q = 0). If
# that coil's own P or Q bounds exclude zero (p_min > 0, p_max < 0, q_min > 0
# or q_max < 0), the point and the box do not meet and the OPF is infeasible.
# Entry k of each field pairs with bound k, as the OPF pairs them; entries past
# the bound vectors (a generator's or IBR's neutral current) pin no output.
function _check_zero_rating_bounds(net, findings, n_checks)
    for (comp_type, csym) in (("generator", :generator), ("ibr", :ibr))
        for (id, c) in get(net, comp_type, Dict())
            c isa Dict || continue
            pmin = _ibr_boundvec(get(c, "p_min", nothing))
            pmax = _ibr_boundvec(get(c, "p_max", nothing))
            qmin = _ibr_boundvec(get(c, "q_min", nothing))
            qmax = _ibr_boundvec(get(c, "q_max", nothing))
            for field in ("s_max", "i_max")
                v = get(c, field, nothing)
                v isa AbstractVector || continue
                n_checks[] += 1
                bad = Int[]
                excluded = String[]
                for (k, x) in enumerate(v)
                    x isa Real && iszero(x) || continue
                    hits = String[]
                    k <= length(pmin) && pmin[k] > 0 && push!(hits, "p_min")
                    k <= length(pmax) && pmax[k] < 0 && push!(hits, "p_max")
                    k <= length(qmin) && qmin[k] > 0 && push!(hits, "q_min")
                    k <= length(qmax) && qmax[k] < 0 && push!(hits, "q_max")
                    isempty(hits) && continue
                    push!(bad, k)
                    append!(excluded, hits)
                end
                isempty(bad) && continue
                push!(findings, Finding(ERROR, "E.DOM.ZERO_RATING_BOUNDS", :domain_rules,
                    csym, id,
                    "$comp_type '$id' has a zero $field on phase(s) $(bad), which " *
                    "pins their P and Q to zero, but their $(join(unique(excluded), ", ")) " *
                    "excludes zero; no operating point exists.",
                    Dict{String,Any}("field" => field, "phases" => bad,
                                     "bounds" => unique(excluded))))
            end
        end
    end
end

# A ground-referenced apparent-power limit is degenerate on the neutral
# conductor: its reference voltage V_n → 0 at a grounded node, so S = V∘I* ≈ 0
# there and the cap is vacuous even while the neutral current can overheat the
# conductor. Flag a per-conductor s_max whose entry lines up with a neutral
# terminal — a current limit (i_max) is the correct tool for the neutral.
function _check_power_limit_neutral(net, findings, n_checks)
    neutral_labels = _case_neutral_labels(net)
    for (comp_type, csym) in (("line", :line), ("switch", :switch))
        for (id, c) in get(net, comp_type, Dict())
            c isa Dict || continue
            s = get(c, "s_max", nothing)
            (s isa AbstractVector && !isempty(s)) || continue
            tm = get(c, "terminal_map_from", String[])
            tm isa AbstractVector || continue
            np = _case_neutral_pos(neutral_labels, tm)
            n_checks[] += 1
            if np !== nothing && np <= length(s) && Float64(s[np]) > 0.0 &&
                    isfinite(s[np])   # an explicit Inf states "no limit" here
                push!(findings, Finding(WARNING, "W.DOM.POWER_LIMIT_NEUTRAL",
                    :domain_rules, csym, id,
                    "$comp_type '$id' sets a positive s_max on its neutral " *
                    "conductor (entry $np). A ground-referenced power limit is " *
                    "degenerate there — the neutral-to-ground voltage is ≈0, so the " *
                    "cap never binds even as neutral current overheats the conductor. " *
                    "Rate the neutral with i_max instead.",
                    Dict{String,Any}("neutral_index" => np)))
            end
        end
    end
end

function _check_zero_length(net, findings, n_checks)
    for (id, l) in get(net, "line", Dict())
        l isa Dict || continue
        haskey(l, "length") || continue
        n_checks[] += 1
        if Float64(l["length"]) == 0.0
            push!(findings, Finding(WARNING, "W.DOM.ZERO_LENGTH", :domain_rules,
                :line, id,
                "Line '$id' has zero length — degenerate impedance; model " *
                "low-impedance sections with the lossless switch object instead.",
                nothing))
        end
    end
end

function _check_angle_units(net, findings, n_checks)
    # v_angle is radians per the data model; magnitudes beyond 2π are a
    # near-certain degrees-in-a-radians-field unit error
    for (id, vs) in get(net, "voltage_source", Dict())
        vs isa Dict || continue
        va = get(vs, "v_angle", nothing)
        va === nothing && continue
        n_checks[] += 1
        vals = va isa AbstractVector ? Float64.(va) : [Float64(va)]
        if any(a -> abs(a) > 2π, vals)
            push!(findings, Finding(WARNING, "W.DOM.ANGLE_UNITS", :domain_rules,
                :voltage_source, id,
                "Voltage source '$id' has |v_angle| > 2π — angles are radians " *
                "in the data model; this looks like degrees.",
                Dict{String,Any}("v_angle" => vals)))
        end
    end
end

# Validate voltage-dependent load model fields (ZIP / exponential).
# (`_n_subloads` and `_as_vec` are defined in analysis/load_models.jl.)
# Constant-power loads (no `model`, or model="constant_power") are unaffected.
function _check_load_models(net, findings, n_checks,
                            thresholds::AbstractDict=_domain_thresholds(); given=net)
    th = _config_section(Dict{String,Any}("domain_rules" => thresholds), "domain_rules")
    _config_check_numbers(th, "domain_rules"; nonnegative=("load_vnom_ratio_min", "load_vnom_ratio_max"))
    vnom_lo, vnom_hi = th["load_vnom_ratio_min"], th["load_vnom_ratio_max"]
    vnom_lo <= vnom_hi || throw(ArgumentError(
        "invalid BMOPFTools configuration: `domain_rules.load_vnom_ratio_min` ($vnom_lo) exceeds `load_vnom_ratio_max` ($vnom_hi)"))
    # Built for the first load that has a v_nom to compare.
    connection = nothing
    voltages() = connection === nothing ? (connection = _ConnectionVoltages(net)) : connection
    n_compared = 0
    indeterminate = Dict{String,Vector{String}}()     # reason -> loads
    case_roles = _index_roles(net)

    for (id, l) in get(net, "load", Dict())
        l isa Dict || continue
        model = get(l, "model", "constant_power")

        # Fields that belong to each family — used to flag stray/ignored fields.
        zip_fields = ("alpha_z","alpha_i","alpha_p","beta_z","beta_i","beta_p")
        exp_fields = ("gamma_p","gamma_q")
        has_zip = any(k -> haskey(l, k), zip_fields)
        has_exp = any(k -> haskey(l, k), exp_fields)

        if model == "constant_power"
            if has_zip || has_exp
                push!(findings, Finding(INFO, "I.LOAD.MODEL_FIELDS_IGNORED",
                    :domain_rules, :load, id,
                    "Load '$id' has model=constant_power but carries ZIP/exponential " *
                    "coefficient fields; they will be ignored.", nothing))
            end
            continue
        end

        n_checks[] += 1
        ctx = _device_index_context(net,"load",id,l; roles=case_roles)
        # A connection outside the indexing domain (a coil to an earth terminal, or
        # a SINGLE_PHASE map of one phase) can still have a known coil voltage.
        indexed = _check_load_index_fields!(net,id,given["load"][id],findings;ctx)
        if indexed || ctx.n === nothing
            reason = _check_load_nominal_voltage!(findings, voltages, id, l, vnom_lo, vnom_hi)
            reason === nothing ? (n_compared += 1) :
                reason == "" || push!(get!(() -> String[], indeterminate, reason), string(id))
        end
        indexed || continue
        n_sub = ctx.n

        # All voltage-dependent models require v_nom.
        vnom = get(l, "v_nom", nothing)
        if vnom === nothing
            push!(findings, Finding(ERROR, "E.LOAD.VNOM_MISSING", :domain_rules,
                :load, id,
                "Load '$id' has model=$model but no v_nom; the reference voltage " *
                "for the load model is undefined.", nothing))
        elseif any(<=(0.0), vnom isa AbstractVector ? Float64.(vnom) : [Float64(vnom)])
            # Covers both the scalar (`v_nom: 0.0`) and vector cases: any
            # non-positive entry makes the model's v_nom / v_nom² division
            # undefined (the OPF builder errors on it too).
            push!(findings, Finding(ERROR, "E.LOAD.VNOM_NONPOSITIVE", :domain_rules,
                :load, id, "Load '$id' has non-positive v_nom.", nothing))
        end

        # Named degenerate ZIP models: no coefficient fields required.
        if model in ("constant_current", "constant_impedance")
            if has_zip || has_exp
                push!(findings, Finding(INFO, "I.LOAD.MODEL_FIELDS_IGNORED",
                    :domain_rules, :load, id,
                    "Load '$id' has model=$model; ZIP/exponential coefficient fields " *
                    "are redundant and will be ignored.", nothing))
            end
        elseif model == "zip"
            has_exp && push!(findings, Finding(WARNING, "W.LOAD.MODEL_MIXED",
                :domain_rules, :load, id,
                "Load '$id' is model=zip but also carries gamma_p/gamma_q; " *
                "exponential fields are ignored.", nothing))
            _check_zip_coeffs(id, l, n_sub, findings)
        elseif model == "exponential"
            has_zip && push!(findings, Finding(WARNING, "W.LOAD.MODEL_MIXED",
                :domain_rules, :load, id,
                "Load '$id' is model=exponential but also carries ZIP coefficients; " *
                "they are ignored.", nothing))
            _check_exp_coeffs(id, l, n_sub, findings)
        end
    end
    Dict{String,Any}("n_compared" => n_compared,
        "n_indeterminate" => sum(length, values(indeterminate); init=0),
        "indeterminate" => Dict{String,Any}(reason => Dict{String,Any}("count" => length(ids),
            "loads" => first(sort!(ids), _LOAD_VOLTAGE_WITNESSES)) for (reason, ids) in indeterminate))
end

# Example loads kept per reason a load's coil voltage is not known.
const _LOAD_VOLTAGE_WITNESSES = 20

# v_nom plausibility: compare with the nominal voltage across the coils of the load
# (`connection_voltage.jl`). Returns `nothing` when compared, the reason when that
# voltage is not known, and "" when there is no usable v_nom.
function _check_load_nominal_voltage!(findings, voltages, id, l, vnom_lo, vnom_hi)
    vnom = get(l, "v_nom", nothing)
    values = vnom isa Real ? [vnom] : vnom
    values isa AbstractVector && !isempty(values) && all(v -> v isa Real && v > 0, values) || return ""
    expected, reason = _load_coil_voltages(voltages(), l)
    expected === nothing && return reason
    length(values) in (1, length(expected)) || return ""     # reported as an arity error
    coils, _ = _load_coils(voltages().context, l)
    for (k, v_expected) in enumerate(expected)
        vk = Float64(length(values) == 1 ? values[1] : values[k])
        ratio = vk / v_expected
        vnom_lo <= ratio <= vnom_hi && continue
        t, u = coils[k]
        bid = l["bus"]
        push!(findings, Finding(WARNING, "W.LOAD.VNOM_MISMATCH",
            :domain_rules, :load, id,
            "Load '$id' sub-load $k: v_nom=$(round(vk; digits=1)) V differs " *
            "from the nominal voltage $(round(v_expected; digits=1)) V " *
            (u === nothing ? "between phase terminal '$t' and the return" :
                             "between phase terminals '$t' and '$u'") *
            " of bus '$bid' by $(round(abs(ratio-1)*100; digits=0)) %. " *
            "Power setpoint and voltage sensitivity are referenced to the " *
            "wrong operating point.",
            Dict{String,Any}("load"=>id, "sub_load"=>k,
                             "v_nom"=>vk, "v_expected"=>v_expected,
                             "ratio"=>ratio, "bus"=>bid,
                             "terminals"=>u === nothing ? [t] : [t, u],
                             "voltage_coordinate"=>u === nothing ? "phase_to_neutral" : "line_to_line")))
        break  # one warning per load is enough
    end
    nothing
end

# ZIP coefficient checks: per-family arity, and sum ≈ 1 (warning, not error,
# because experimentally-fitted coefficients need not sum exactly to 1).
function _check_zip_coeffs(id, l, n_sub, findings)
    for (z, i, p, lbl) in (("alpha_z","alpha_i","alpha_p","active"),
                           ("beta_z","beta_i","beta_p","reactive"))
        cz = get(l, z, nothing); ci = get(l, i, nothing); cp = get(l, p, nothing)
        all(x -> x === nothing, (cz, ci, cp)) && continue
        # element-wise sum over the broadcast coefficients
        vz = _as_vec(cz, n_sub); vi = _as_vec(ci, n_sub); vp = _as_vec(cp, n_sub)
        (vz === nothing || vi === nothing || vp === nothing) && continue
        for k in 1:n_sub
            s = vz[k] + vi[k] + vp[k]
            if abs(s - 1.0) > 1e-3
                push!(findings, Finding(WARNING, "W.LOAD.ZIP_SUM", :domain_rules,
                    :load, id,
                    "Load '$id' $lbl ZIP coefficients sum to $(round(s, digits=4)) " *
                    "(≠ 1) on sub-load $k; p_nom/q_nom scaling will be off.", nothing))
                break
            end
        end
    end
end

# Exponential exponent checks: γ outside (0,2) has no power-cone form (INFO,
# documentary), γ < 0 is physically unusual (WARNING).
function _check_exp_coeffs(id, l, n_sub, findings)
    for (g, lbl) in (("gamma_p","active"), ("gamma_q","reactive"))
        c = get(l, g, nothing)
        c === nothing && continue
        vals = c isa AbstractVector ? Float64.(c) : [Float64(c)]
        any(<(0.0), vals) && push!(findings, Finding(WARNING,
            "W.LOAD.GAMMA_NEGATIVE", :domain_rules, :load, id,
            "Load '$id' has negative $g ($lbl); power increases as voltage falls — " *
            "verify this is intended.", nothing))
        any(x -> x < 0.0 || x > 2.0, vals) && push!(findings, Finding(INFO,
            "I.LOAD.GAMMA_RANGE", :domain_rules, :load, id,
            "Load '$id' $g has entries outside (0,2); no convex power-cone " *
            "relaxation exists — exact NLP form required.", nothing))
    end
end

function _check_negative_loads(net, findings, n_checks)
    neg = String[]
    for (id, l) in get(net, "load", Dict())
        l isa Dict || continue
        p = get(l, "p_nom", nothing)
        p === nothing && continue
        n_checks[] += 1
        vals = p isa AbstractVector ? Float64.(p) : [Float64(p)]
        any(<(0.0), vals) && push!(neg, id)
    end
    if !isempty(neg)
        push!(findings, Finding(INFO, "I.DOM.NEGATIVE_LOAD", :domain_rules,
            :load, nothing,
            "$(length(neg)) load(s) have negative p_nom — embedded generation " *
            "modeled as negative load; consider explicit generator objects: " *
            "$(join(sort(neg), ", ")).",
            Dict{String,Any}("loads" => sort(neg))))
    end
end

# Generator object-identity checks (semantic projection — see the docs on
# "object identity"). Two collisions:
#   • a generator whose active-power range is entirely ≤ 0 only ever absorbs — it
#     is really a load (the mirror of `I.DOM.NEGATIVE_LOAD`);
#   • a generator connected at LV (≤ 1 kV) is almost certainly an inverter-
#     interfaced DER, which the `ibr` object models faithfully (capability
#     curve, no inertia, current limit, volt-var/volt-watt) — a synchronous
#     `generator` is the wrong asset class for distribution-connected DERs.
function _check_generator_semantics(net, findings, n_checks)
    gens = get(net, "generator", Dict())
    isempty(gens) && return
    vmap = get(_voltage_levels(net), "bus_voltage_map",
               Dict{String,Float64}())

    absorbers = String[]
    ibr_like = String[]
    for (id, g) in gens
        g isa Dict || continue
        n_checks[] += 1
        pmax = get(g, "p_max", nothing)
        if pmax !== nothing
            vals = pmax isa AbstractVector ? Float64.(pmax) : [Float64(pmax)]
            !isempty(vals) && all(<=(0.0), vals) && push!(absorbers, id)
        end
        vb = get(vmap, string(get(g, "bus", "")), nothing)
        vb isa Real && vb > 0 && _voltage_band(vb) == "LV" && push!(ibr_like, id)
    end

    if !isempty(absorbers)
        push!(findings, Finding(INFO, "I.DOM.NEGATIVE_GENERATION", :domain_rules,
            :generator, nothing,
            "$(length(absorbers)) generator(s) can only absorb active power " *
            "(p_max ≤ 0 on all phases) — a consumer modeled as a generator; " *
            "consider explicit load objects: $(join(sort(absorbers), ", ")).",
            Dict{String,Any}("generators" => sort(absorbers))))
    end
    if !isempty(ibr_like)
        push!(findings, Finding(INFO, "I.DOM.GEN_LIKELY_IBR", :domain_rules,
            :generator, nothing,
            "$(length(ibr_like)) generator(s) sit on LV buses (≤ 1 kV) — " *
            "distribution-connected DERs are overwhelmingly inverter-interfaced; " *
            "the `ibr` object models them faithfully (capability curve, no " *
            "inertia, current limit, volt-var/volt-watt control): " *
            "$(join(sort(ibr_like), ", ")).",
            Dict{String,Any}("generators" => sort(ibr_like))))
    end
end

# Generator capability plausibility (mirrors `_check_ibr_capability`):
#   - the optional apparent-power rating `s_max` and current-magnitude limit
#     `i_max` stamp empty feasible circles if any per-phase entry is negative,
#     so a negative entry is an error. A zero entry is a point circle: the OPF
#     pins that output to zero (`_soc_norm!`), a valid "off" rating, reported
#     as `W.DOM.ZERO_LIMIT` by `_check_zero_limits` as for lines and switches.
function _check_generator_capability(net, findings, n_checks)
    for (id, gen) in get(net, "generator", Dict())
        gen isa Dict || continue
        n_checks[] += 1

        for (field, code, unit) in (
                ("s_max", "E.DOM.GEN_SMAX_NONPOSITIVE", "VA"),
                ("i_max", "E.DOM.GEN_IMAX_NONPOSITIVE", "A"))
            v = get(gen, field, nothing)
            arr = v isa AbstractVector ? [Float64(x) for x in v if x isa Number] : nothing
            if arr !== nothing && any(<(0), arr)
                push!(findings, Finding(ERROR, code, :domain_rules,
                    :generator, id,
                    "Generator '$id' has a negative entry in $field $(arr) $unit; " *
                    "a negative limit leaves no operating point (zero pins the " *
                    "output to zero).",
                    Dict{String,Any}(field => arr)))
            end
        end
    end
end

# IBR capability plausibility (IBR extension §3.6'):
#   - s_max and i_max must not be negative (no operating point); a zero
#     entry pins the output to zero and is reported by `_check_zero_limits`;
#   - active/reactive bound pairs must be ordered (p_min ≤ p_max, q_min ≤ q_max),
#     else the feasible box is empty;
#   - a P or Q bound whose magnitude exceeds the kVA nameplate is unreachable
#     inside the apparent-power circle and is almost always a unit error;
#   - a PV prime mover that can absorb active power (p_min < 0) is unphysical.
function _check_ibr_capability(net, findings, n_checks)
    for (id, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        n_checks[] += 1

        smax = get(inv, "s_max", nothing)
        smax_arr = smax isa AbstractVector ? [Float64(x) for x in smax if x isa Number] : nothing
        if smax_arr !== nothing && any(<(0), smax_arr)
            push!(findings, Finding(ERROR, "E.DOM.INV_SMAX_NONPOSITIVE", :domain_rules,
                :ibr, id,
                "IBR '$id' has a negative entry in s_max $(smax_arr) VA; " *
                "a negative rating leaves no operating point (zero pins the output to zero).",
                Dict{String,Any}("s_max" => smax_arr)))
        end

        imax = get(inv, "i_max", nothing)
        imax_arr = imax isa AbstractVector ? [Float64(x) for x in imax if x isa Number] : nothing
        if imax_arr !== nothing && any(<(0), imax_arr)
            push!(findings, Finding(ERROR, "E.DOM.IBR_IMAX_NONPOSITIVE", :domain_rules,
                :ibr, id,
                "IBR '$id' has a negative entry in i_max $(imax_arr) A; " *
                "a negative limit leaves no operating point (zero pins the current to zero).",
                Dict{String,Any}("i_max" => imax_arr)))
        end

        # p_min/p_max/q_min/q_max are per-phase arrays per the spec (a scalar is
        # tolerated as a 1-vector). The capability checks operate elementwise;
        # comparing scalars only (the previous behavior) made all four dead on
        # spec-conformant vector data.
        pmin_v = _ibr_boundvec(get(inv, "p_min", nothing))
        pmax_v = _ibr_boundvec(get(inv, "p_max", nothing))
        qmin_v = _ibr_boundvec(get(inv, "q_min", nothing))
        qmax_v = _ibr_boundvec(get(inv, "q_max", nothing))

        # Empty active/reactive range on any phase (min > max).
        for (lo, hi, code, name, unit) in
                ((pmin_v, pmax_v, "E.DOM.INV_P_BOUNDS", "active",   "W"),
                 (qmin_v, qmax_v, "E.DOM.INV_Q_BOUNDS", "reactive", "var"))
            n = min(length(lo), length(hi))
            bad = [k for k in 1:n if lo[k] > hi[k]]
            if !isempty(bad)
                lo_f = name == "active" ? "p_min" : "q_min"
                hi_f = name == "active" ? "p_max" : "q_max"
                push!(findings, Finding(ERROR, code, :domain_rules, :ibr, id,
                    "IBR '$id' has $lo_f > $hi_f on phase(s) $(bad) " *
                    "($lo_f=$(lo) $unit, $hi_f=$(hi) $unit); the $name-power range is empty.",
                    Dict{String,Any}(lo_f => lo, hi_f => hi, "phases" => bad)))
            end
        end

        # Per-phase bounds larger than that phase's apparent-power rating are
        # unreachable inside the capability circle p² + q² ≤ s_max². Only
        # positive ratings are compared: a zero rating pins that phase's output
        # (W.DOM.ZERO_LIMIT) and a negative one is the error above, and neither
        # stops the check on the other phases.
        if smax_arr !== nothing
            for (field, vv) in (("p_min", pmin_v), ("p_max", pmax_v),
                                ("q_min", qmin_v), ("q_max", qmax_v))
                n = min(length(vv), length(smax_arr))
                bad = [k for k in 1:n if smax_arr[k] > 0 && abs(vv[k]) > smax_arr[k]]
                if !isempty(bad)
                    push!(findings, Finding(WARNING, "W.DOM.INV_BOUND_EXCEEDS_SMAX",
                        :domain_rules, :ibr, id,
                        "IBR '$id': |$field| exceeds the per-phase apparent-power rating " *
                        "s_max on phase(s) $(bad) ($field=$(vv), s_max=$(smax_arr) VA); " *
                        "unreachable inside the capability circle (unit error?).",
                        Dict{String,Any}("field" => field, "value" => vv,
                                         "s_max" => smax_arr, "phases" => bad)))
                end
            end
        end

        # PV prime movers inject only; a negative active-power floor is unphysical.
        if get(inv, "prime_mover", nothing) == "PV" && any(<(0.0), pmin_v)
            push!(findings, Finding(WARNING, "W.DOM.INV_PV_ABSORBS", :domain_rules,
                :ibr, id,
                "IBR '$id' is prime_mover=PV but has p_min < 0 on some phase " *
                "(p_min=$(pmin_v) W) — PV cannot absorb active power; use " *
                "prime_mover=BATTERY for bidirectional devices.",
                Dict{String,Any}("p_min" => pmin_v)))
        end

        # A battery whose coils may absorb (without p_min they have no floor) but
        # whose case leaves out p_dc_min, which the OPF reads as zero: it cannot
        # take net power. A declared p_dc_min is not reported, whatever its
        # value: zero is how a case asks for phase balancing only.
        if get(inv, "prime_mover", nothing) == "BATTERY" &&
           get(inv, "dc_link_coupled", false) === true && !haskey(inv, "dc_bus") &&
           !haskey(inv, "p_dc_min") &&
           (isempty(pmin_v) || sum(pmin_v) < 0)
            push!(findings, Finding(WARNING, "W.DOM.IBR_DC_LINK_NO_CHARGE", :domain_rules,
                :ibr, id,
                "IBR '$id' is prime_mover=BATTERY with dc_link_coupled=true and its " *
                "coils may absorb active power " *
                (isempty(pmin_v) ? "(no p_min)" : "(p_min sums to $(sum(pmin_v)) W)") *
                ", but p_dc_min is absent, which the OPF reads as 0 W; the battery " *
                "can move power between phases but cannot charge from the network. " *
                "Set p_dc_min to the charge limit (a negative number), or run " *
                "`augment_case`; set it to 0 if no net charging is intended.",
                Dict{String,Any}("p_min" => pmin_v)))
        end
    end
end

# Coerce an IBR power-bound field to a Float64 vector: a per-phase array as-is,
# a scalar as a 1-element vector, anything else (absent/malformed) to empty.
function _ibr_boundvec(v)
    v isa AbstractVector && return Float64[Float64(x) for x in v if x isa Number]
    v isa Number && return Float64[Float64(v)]
    return Float64[]
end

# Tap bounds decide whether a tap is a free OPF variable. A malformed pair is
# refused by the OPF build (`_xfmr_tap_bound_issues`); equal bounds fix the tap
# at the bound, which can differ from the stored tap.
function _check_transformer_tap_bounds(net, findings, n_checks)
    xfmr = get(net, "transformer", Dict())
    xfmr isa AbstractDict || return
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa AbstractDict || continue
        for (id, t) in sub
            t isa AbstractDict || continue
            n_checks[] += 1
            for issue in _xfmr_tap_value_issues(subtype, t)
                push!(findings, Finding(ERROR, "E.DOM.XFMR_TAP_INVALID", :domain_rules,
                    :transformer, id, _xfmr_tap_value_message(id, subtype, issue),
                    Dict{String,Any}("subtype" => subtype, "field" => issue.field,
                        "reason" => string(issue.reason), "regulator" => issue.regulator,
                        "value" => issue.value)))
            end
            issues = _xfmr_tap_bound_issues(subtype, t)
            for issue in issues
                push!(findings, Finding(ERROR, "E.DOM.XFMR_TAP_BOUNDS_INVALID", :domain_rules,
                    :transformer, id, _xfmr_tap_bound_message(id, subtype, issue),
                    Dict{String,Any}("subtype" => subtype, "reason" => string(issue.reason),
                        "regulator" => issue.regulator,
                        "tap_min" => issue.tap_min, "tap_max" => issue.tap_max)))
            end
            isempty(issues) || continue
            ordinary = subtype in ("single_phase", "center_tap", "wye_delta", "delta_wye")
            lo_key, hi_key, tap_key = ordinary ? ("tap_min", "tap_max", "tap") :
                ("tap_ratio_min", "tap_ratio_max", "tap_ratio")
            haskey(t, lo_key) && haskey(t, hi_key) || continue
            nreg = subtype == "open_delta_regulator" ? 2 : 1
            for k in 1:nreg
                lo = _odr_entry(t[lo_key], k, nothing); hi = _odr_entry(t[hi_key], k, nothing)
                lo == hi || continue
                stored = _odr_entry(get(t, tap_key, nothing), k, 1.0)
                push!(findings, Finding(INFO, "I.DOM.XFMR_TAP_FIXED_AT_BOUND", :domain_rules,
                    :transformer, id,
                    "Transformer '$id' ($subtype)$(nreg == 2 ? " regulator $k" : ""): " *
                    "$lo_key = $hi_key = $lo fixes the tap at $lo in the OPF" *
                    (stored == lo ? "." : ", not at the stored $tap_key = $stored."),
                    Dict{String,Any}("subtype" => subtype, "regulator" => nreg == 2 ? k : nothing,
                                     "bound" => lo, "stored_tap" => stored)))
            end
        end
    end
end

# A free tap on a transformer that feeds nothing: a variable the solver must
# place although no customer's voltage depends on it.
function _check_unloaded_free_taps(net, findings, n_checks)
    n_checks[] += 1
    named = Dict{String,Any}[]; others = Dict{String,Any}[]
    for u in _unloaded_free_taps(net)
        if u.reason !== nothing
            push!(others, Dict{String,Any}("subtype" => u.subtype, "id" => u.id, "reason" => u.reason))
            continue
        end
        push!(named, Dict{String,Any}("subtype" => u.subtype, "id" => u.id, "downstream_buses" => u.downstream))
        range = join((string(x.regulator === nothing ? "" : "regulator $(x.regulator) ",
                             "from $(x.lo) to $(x.hi)") for x in u.taps), ", ")
        push!(findings, Finding(INFO, "I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS", :domain_rules,
            :transformer, u.id,
            "Transformer '$(u.id)' ($(u.subtype)): the tap is free ($range), but no load, " *
            "generator or IBR is downstream. The tap changes the no-load power there by an " *
            "estimated $(_fmt_va(u.tap_dependent_va)), so two solutions can differ in it and in " *
            "the voltages downstream without meaning. " *
            (u.limit === nothing ? "Fix the tap, or leave this part out of a comparison of solutions." :
             "Leave this part out of a comparison of solutions. Fixing the tap at " *
             "$(join(u.held, ", ")) may make the case infeasible: $(u.limit)."),
            Dict{String,Any}("subtype" => u.subtype, "sides" => u.sides, "buses" => u.buses,
                "taps" => [Dict{String,Any}("regulator" => x.regulator, "min" => x.lo,
                                            "max" => x.hi, "stored" => x.stored, "declared" => x.declared) for x in u.taps],
                "n_downstream_buses" => length(u.downstream),
                "downstream_buses" => u.downstream[1:min(end, _DOWNSTREAM_BUS_WITNESSES)],
                "n_downstream_shunts" => u.n_shunts, "no_load_w" => u.no_load_w,
                "no_load_va" => u.no_load_va, "tap_dependent_va" => u.tap_dependent_va,
                "tap_dependent_limit_share" => _UNLOADED_TAP_POWER_SHARE,
                "tap_dependent_limit_va" => u.rating === nothing ? nothing : _UNLOADED_TAP_POWER_SHARE * u.rating,
                "s_rating_va" => u.rating, "limit_at_held_tap" => u.limit)))
    end
    (named, others)
end

# A neutral impedance (`r/x_neutral_*`) that the OPF and the admittance
# primitives both refuse (`_xfmr_neutral_grounding_issues`): report it before a
# build fails on it.
function _check_transformer_neutral_grounding(net, findings, n_checks)
    xfmr = get(net, "transformer", Dict())
    xfmr isa AbstractDict || return
    largs = _nlabel_args(_xfmr_neutral_labels(net))
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa AbstractDict || continue
        for (id, t) in sub
            t isa AbstractDict || continue
            n_checks[] += 1
            for issue in _xfmr_neutral_grounding_issues(t, subtype, largs...)
                push!(findings, Finding(ERROR, "E.DOM.XFMR_NEUTRAL_UNSUPPORTED", :domain_rules,
                    :transformer, id, _xfmr_neutral_issue_message(id, subtype, issue),
                    Dict{String,Any}("subtype" => subtype, "side" => issue.side,
                                     "reason" => string(issue.reason),
                                     "fields" => issue.fields)))
            end
        end
    end
end

function _check_transformer_ratings(net, findings, thresh, n_checks)
    ratio_max = Float64(thresh["xfmr_ratio_max"])
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            vf = get(t, "v_nom_from", nothing)
            vt = get(t, "v_nom_to",   nothing)
            (vf === nothing || vt === nothing) && continue
            n_checks[] += 1
            vf_f, vt_f = Float64(vf), Float64(vt)

            # Non-positive v_nom yields an undefined or infinite turns ratio —
            # the OPF will fail to build.
            if vf_f <= 0 || vt_f <= 0
                push!(findings, Finding(ERROR, "E.DOM.XFMR_VREF_INVALID", :domain_rules,
                    :transformer, id,
                    "Transformer '$id' has non-positive v_nom_from=$(vf) V or " *
                    "v_nom_to=$(vt) V. The turns ratio N = v_nom_from/v_nom_to " *
                    "is undefined; the OPF cannot be built.",
                    Dict{String,Any}("v_nom_from" => vf, "v_nom_to" => vt)))
                continue
            end

            # direction-agnostic step ratio: 11kV/433V and 433V/11kV are the
            # same physical transformer
            step = max(vt_f / vf_f, vf_f / vt_f)
            if step > ratio_max
                push!(findings, Finding(WARNING, "W.DOM.XFMR_RATIO_OOB", :domain_rules,
                    :transformer, id,
                    "Transformer '$id' step ratio $(round(step, digits=1)):1 exceeds " *
                    "plausibility threshold $(ratio_max):1.",
                    Dict{String,Any}("step_ratio" => step,
                                     "v_nom_from" => vf_f, "v_nom_to" => vt_f)))
            end
        end
    end
end

# Isolating power transformers whose leakage impedance is physically meaningful.
# Regulators / autotransformers (single_phase_autotransformer, open_delta_regulator)
# are intentionally near-ideal tap changers and are excluded.
const _XFMR_LEAKAGE_SUBTYPES = ("single_phase", "center_tap", "wye_delta",
                                "delta_wye", "n_winding")

# Two-bus isolating transformers that have a well-defined `bus_from`/`bus_to`
# orientation and a step direction. Excludes `n_winding` (winding-list shape, no
# from/to pair) and the regulator/autotransformer subtypes (intentionally
# near-unity tap changers, not directional step transformers).
const _XFMR_ORIENTED_SUBTYPES = ("single_phase", "center_tap", "wye_delta",
                                 "delta_wye")

# Flag isolating transformers whose terminals are wired the wrong way round, or
# that step voltage *up* as you move away from the source, in a radial feeder.
#
# Orientation is only meaningful relative to a reference; the natural reference is
# the voltage source. We BFS the connectivity graph (lines, closed switches, and
# all transformers as edges) from every voltage-source bus and label each bus
# with its hop distance to the nearest source. For an isolating transformer the
# endpoint with the smaller distance is *upstream* (toward the source). Then:
#   • if `bus_to` is strictly upstream of `bus_from`, the from/to terminals are
#     reversed relative to power flow → W.DOM.XFMR_REVERSED;
#   • if the upstream-side `v_nom` is strictly below the downstream-side `v_nom`,
#     the transformer boosts voltage away from the source → W.DOM.XFMR_STEP_UP.
# Both are warnings. Equal-distance or unreachable endpoints are skipped.
# A strictly ordered hop distance is still misleading when another path joins
# the transformer endpoints, so the transformer must also be a graph bridge.
function _check_transformer_orientation(net, findings, n_checks)
    xfmr = get(net, "transformer", Dict())
    any(get(xfmr, st, nothing) isa Dict for st in _XFMR_ORIENTED_SUBTYPES) || return

    # Source buses define the orientation reference; without one, "away from the
    # source" is undefined and we cannot orient anything.
    source_buses = Set{String}()
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa Dict || continue
        b = get(vs, "bus", nothing)
        b isa AbstractString && push!(source_buses, string(b))
    end
    isempty(source_buses) && return

    # Connectivity graph: lines, closed switches, and *all* transformers as edges
    # (the transformer being checked is itself an edge, so its two endpoints sit
    # one hop apart and the upstream side is unambiguous).
    adj = Dict{String,Vector{String}}()
    add!(a, b) = (push!(get!(adj, a, String[]), b); push!(get!(adj, b, String[]), a))
    for (_, l) in get(net, "line", Dict())
        l isa Dict || continue
        f = get(l, "bus_from", nothing); t = get(l, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) && add!(string(f), string(t))
    end
    for (_, sw) in get(net, "switch", Dict())
        sw isa Dict || continue
        get(sw, "open_switch", false) && continue
        f = get(sw, "bus_from", nothing); t = get(sw, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) && add!(string(f), string(t))
    end
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (_, t) in sub
            t isa Dict || continue
            f = get(t, "bus_from", nothing); tb = get(t, "bus_to", nothing)
            (f isa AbstractString && tb isa AbstractString) && add!(string(f), string(tb))
        end
    end

    # Multi-source BFS: dist[bus] = hops to the nearest voltage-source bus.
    dist = Dict{String,Int}()
    q = String[]
    for b in source_buses
        dist[b] = 0; push!(q, b)
    end
    while !isempty(q)
        b = popfirst!(q)
        d = dist[b]
        for nb in get(adj, b, String[])
            haskey(dist, nb) && continue
            dist[nb] = d + 1; push!(q, nb)
        end
    end

    # Buses of single-wire earth-return zones, classified only if a step-up
    # candidate needs it.
    swer_cache = Ref{Union{Nothing,Set{String}}}(nothing)
    function swer_buses()
        if swer_cache[] === nothing
            found = Set{String}()
            for z in _classify_zones(net)
                z.topology == :swer && union!(found, z.buses)
            end
            swer_cache[] = found
        end
        swer_cache[]
    end

    for subtype in _XFMR_ORIENTED_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            t isa Dict || continue
            fb = get(t, "bus_from", nothing); tb = get(t, "bus_to", nothing)
            (fb isa AbstractString && tb isa AbstractString) || continue
            fb = string(fb); tb = string(tb)
            df = get(dist, fb, nothing); dt = get(dist, tb, nothing)
            # Unreachable from any source, or equidistant (loop/mesh) → ambiguous.
            (df === nothing || dt === nothing || df == dt) && continue
            # Another path can make the to side look closer to a source even
            # when this transformer's direction and nameplate are correct.
            _transformer_downstream(net, subtype, string(id)).separated || continue
            n_checks[] += 1

            reversed = dt < df                       # bus_to is the upstream side
            if reversed
                push!(findings, Finding(WARNING, "W.DOM.XFMR_REVERSED", :domain_rules,
                    :transformer, id,
                    "Transformer '$id' is oriented toward the source: its " *
                    "downstream terminal `bus_to`='$tb' is closer to a voltage " *
                    "source ($(dt) hops) than `bus_from`='$fb' ($(df) hops). In a " *
                    "radial feeder `bus_from` should be the source-side terminal; " *
                    "the terminals (and likely `v_nom_from`/`v_nom_to`) are swapped.",
                    Dict{String,Any}("bus_from" => fb, "bus_to" => tb,
                                     "dist_from" => df, "dist_to" => dt)))
            end

            # Step direction along source → load. v_nom_from pairs with bus_from.
            vf = get(t, "v_nom_from", nothing); vt = get(t, "v_nom_to", nothing)
            (vf === nothing || vt === nothing) && continue
            vf_f, vt_f = Float64(vf), Float64(vt)
            (vf_f > 0 && vt_f > 0) || continue       # XFMR_VREF_INVALID covers this
            v_up, v_dn = reversed ? (vt_f, vf_f) : (vf_f, vt_f)
            # A SWER isolating transformer legitimately steps up (for example
            # 11 kV line-to-line to a 12.7 kV or 19.1 kV earth-return line). The
            # zone class is a modeled single-wire topology; it cannot tell SWER
            # from a metallic neutral that the data omit.
            if v_up < v_dn && !((reversed ? fb : tb) in swer_buses())
                push!(findings, Finding(WARNING, "W.DOM.XFMR_STEP_UP", :domain_rules,
                    :transformer, id,
                    "Transformer '$id' steps voltage *up* away from the source: " *
                    "upstream v_nom=$(round(v_up, digits=1)) V < downstream " *
                    "v_nom=$(round(v_dn, digits=1)) V. Distribution step transformers " *
                    "normally step down toward the load; this is usually swapped " *
                    "`v_nom_from`/`v_nom_to` (or a genuine boost transformer, if intended). " *
                    "A transformer supplying a zone modeled as single-wire (consistent with SWER) is not flagged.",
                    Dict{String,Any}("v_nom_upstream" => v_up, "v_nom_downstream" => v_dn,
                                     "reversed" => reversed)))
            end
        end
    end
end

# Total leakage on the transformer's winding-local rating bases. A delta-wye
# `r_series`/`x_series` pair is wye-side (to-side) ohms; dividing it by the
# delta primary's base gives a false near-zero result. Reuse the same
# subtype-aware conversion used by the provenance checks.
function _xfmr_z_pu(t::Dict{String,Any}, subtype::String)
    pu = _xfmr_pu(t, subtype)
    pu === nothing && return nothing
    r, x = pu
    x === nothing && return nothing
    hypot(something(r, 0.0), x)
end

# Flag transformers carrying zero / near-zero placeholder leakage. The OPF uses
# the IVR formulation, where series impedance is a *coefficient* in the winding
# voltage-drop equation (`V_fr − N·V_to = R·I − X·jI`), not an inverted
# admittance, so:
#   • exactly-zero leakage collapses cleanly to the ideal constraint
#     `V_fr = N·V_to` — well-posed, NOT degenerate (INFO `I.DOM.XFMR_IDEAL`);
#   • a tiny non-zero leakage (a placeholder for zero carried over from an
#     admittance tool, which forbids exact zero) weakly constrains the series
#     current and is ill-conditioned — exact zero is better (WARNING
#     `W.DOM.XFMR_LOW_IMPEDANCE`, the transformer analogue of a low-impedance
#     line that should be a switch).
# A lossless unit (`R≈0` with realistic `X`) is entirely normal here and is not
# flagged.
function _check_transformer_ideal(net, findings, thresh, n_checks)
    ztol    = Float64(get(thresh, "xfmr_z_min_ohm", 1e-6))
    zpu_min = Float64(get(thresh, "xfmr_z_min_pu",  1e-3))
    xfmr = get(net, "transformer", Dict())
    for subtype in _XFMR_LEAKAGE_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            t isa Dict || continue
            if subtype == "n_winding"
                xvals = Float64[Float64(v) for v in values(get(t, "x_sc", Dict()))]
                ws    = get(t, "windings", Any[])
                rvals = Float64[Float64(get(w, "r_winding", 0.0)) for w in ws if w isa Dict]
            else
                xvals = Float64[Float64(t[k]) for k in
                                ("x_series_from", "x_series_to", "x_series") if haskey(t, k)]
                rvals = Float64[Float64(t[k]) for k in
                                ("r_series_from", "r_series_to", "r_series") if haskey(t, k)]
            end
            if isempty(xvals)
                # `n_winding` requires `x_sc`, so only the two-bus subtypes reach
                # here. The OPF builder reads an absent leakage field as 0.0, so a
                # unit with no reactance field at all is silently ideal, unlike an
                # explicit zero, which `I.DOM.XFMR_IDEAL` reports as a choice.
                subtype == "n_winding" && continue
                subtype == "center_tap" && haskey(t, "x_series_to_2") && continue
                n_checks[] += 1
                push!(findings, Finding(WARNING, "W.DOM.XFMR_LEAKAGE_ABSENT", :domain_rules,
                    :transformer, id,
                    "Transformer '$id' ($subtype) has no leakage reactance field, so the " *
                    "OPF and the admittance export model it as an ideal winding with " *
                    "no series voltage drop. Set the measured or nameplate leakage, or " *
                    "set the reactance fields to exactly 0 if an ideal unit is intended.",
                    Dict{String,Any}("subtype" => subtype,
                                     "r_fields_present" => [k for k in
                                         ("r_series_from", "r_series_to", "r_series")
                                         if haskey(t, k)])))
                continue
            end
            n_checks[] += 1
            X = sum(abs, xvals)
            R = isempty(rvals) ? 0.0 : sum(abs, rvals)

            if X <= ztol
                push!(findings, Finding(INFO, "I.DOM.XFMR_IDEAL", :domain_rules,
                    :transformer, id,
                    "Transformer '$id' ($subtype) has zero or small declared leakage " *
                    "reactance (sum of magnitudes $X Ω, threshold $ztol Ω). The " *
                    "current–voltage equations retain the supplied leakage, including " *
                    "winding resistances (sum of magnitudes $R Ω).",
                    Dict{String,Any}("subtype" => subtype, "x_series_total" => X,
                                     "r_series_total" => R)))
                continue
            end

            # Small non-zero placeholder? (per-unit; n_winding bases differ — skip)
            subtype == "n_winding" && continue
            zpu = _xfmr_z_pu(t, subtype)
            (zpu !== nothing && 0 < zpu < zpu_min) || continue
            push!(findings, Finding(WARNING, "W.DOM.XFMR_LOW_IMPEDANCE", :domain_rules,
                :transformer, id,
                "Transformer '$id' ($subtype) has near-zero series impedance " *
                "(|Z| ≈ $(round(zpu, sigdigits=2)) pu < $(zpu_min) pu on the rating " *
                "base; real units are 1–15 %) — almost certainly a small placeholder " *
                "for zero carried over from an admittance-based tool. In this IVR " *
                "engine a tiny leakage ill-conditions the winding voltage-drop " *
                "equation, whereas exact zero collapses to the well-posed ideal " *
                "constraint V_fr = N·V_to. Set it to exactly zero (the fix recipe can, " *
                "via `apply_snap_transformer_impedance`) or to a realistic %Z.",
                Dict{String,Any}("subtype" => subtype, "z_pu" => zpu,
                                 "x_series_total" => X, "r_series_total" => R)))
        end
    end
end

# 1-based windings of a unit whose series resistance the engine reads as 0 Ω
# because the data does not state it; `nothing` when the unit is not listed.
#
#   • `n_winding`: each winding has its own `r_winding`.
#   • `center_tap`: three star arms, HV (1), LV leg 1 (2) and LV leg 2 (3). A
#     field states its own arm only, except that leg 2 defaults to leg 1.
#   • the two-winding subtypes: listed as a whole (empty list), and only with no
#     resistance field at all. A short-circuit test gives the sum of the two
#     sides, so all of it on one side is a complete statement
#     (docs/src/spec/transformer.md). The legacy `r_series` is a wye-winding
#     field, which the engine reads on wye–delta units only.
function _xfmr_r_absent(t, subtype)
    if subtype == "n_winding"
        ws = get(t, "windings", nothing)
        ws isa AbstractVector || return nothing        # E.COMP.MISSING_REQUIRED
        absent = Int[k for (k, w) in enumerate(ws)
                     if w isa AbstractDict && !haskey(w, "r_winding")]
        return isempty(absent) ? nothing : absent
    elseif subtype == "center_tap"
        leg1 = haskey(t, "r_series_to")
        stated = (haskey(t, "r_series_from"), leg1, leg1 || haskey(t, "r_series_to_2"))
        return all(stated) ? nothing : Int[k for k in 1:3 if !stated[k]]
    end
    fields = subtype in ("wye_delta", "delta_wye") ?
             ("r_series_from", "r_series_to", "r_series") : ("r_series_from", "r_series_to")
    return any(k -> haskey(t, k), fields) ? nothing : Int[]
end

# Report transformers whose series resistance is not stated. The OPF and the
# admittance export read an absent resistance as 0 Ω, so the winding has no
# copper loss and nothing in the data says that this was intended. An explicit
# zero is a lossless model and is not reported. The regulator subtypes are
# near-ideal tap changers and are not checked, as for W.DOM.XFMR_LEAKAGE_ABSENT.
function _check_transformer_resistance_absent(net, findings, n_checks)
    affected = Dict{String,Any}[]
    xfmr = get(net, "transformer", Dict())
    for subtype in _XFMR_LEAKAGE_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa AbstractDict || continue
        for id in sort!(collect(keys(sub)))
            t = sub[id]
            t isa AbstractDict || continue
            n_checks[] += 1
            absent = _xfmr_r_absent(t, subtype)
            absent === nothing && continue
            entry = Dict{String,Any}("id" => id, "subtype" => subtype)
            isempty(absent) || (entry["windings"] = absent)
            push!(affected, entry)
        end
    end
    isempty(affected) && return
    shown = join(("'$(a["id"])'" for a in affected[1:min(end, 5)]), ", ")
    length(affected) > 5 && (shown *= " and $(length(affected) - 5) more")
    push!(findings, Finding(WARNING, "W.DOM.XFMR_RESISTANCE_ABSENT", :domain_rules,
        :transformer, nothing,
        "$(length(affected)) transformer(s) state no series resistance, or omit it on a " *
        "winding: $shown. The OPF and the admittance export read an absent " *
        "resistance as 0 Ω, which understates losses and voltage drop. Set the measured or " *
        "nameplate resistance, or set the field to exactly 0 if a lossless winding is intended.",
        Dict{String,Any}("n_transformers" => length(affected), "transformers" => affected)))
end

# Physics-based reactance-sign / realizability check for transformer leakage.
#
# The subtlety (and the reason this is a SEPARATE rule from the magnitude-only
# `_check_transformer_ideal`, which discards sign via `sum(abs, …)`): a negative
# reactance is NOT automatically an error. Transformer leakage is fitted to an
# equivalent-circuit topology (a star/T split for the two-bus subtypes, the ZB
# short-circuit matrix for `n_winding`), and the *internal* branches of such a
# topology are fictitious — an individual star/T leg can be
# negative and still perfectly physical. What physics does force is:
#
#   • every *measurable* pairwise short-circuit reactance is inductive (≥ 0) —
#     it is a real short-circuit test that stores non-negative magnetic energy;
#   • the leakage reactance MATRIX is positive semidefinite (energy argument),
#     the multi-winding generalization of the above.
#
# So we flag violations of those invariants, never a negative element per se:
#   W.DOM.XFMR_X_NONINDUCTIVE — a measurable short-circuit reactance is negative
#                               for n_winding; for ordinary two-bus units the
#                               legacy check uses the supplied series sum.
#   W.DOM.XFMR_X_NOT_PSD       — negative leakage reactance eigenvalue for an
#                               n_winding or center_tap transformer.
# Mirrors the linecode passivity checks (`W.PROV.X_NONINDUCTIVE` /
# `W.PROV.X_NOT_PSD` in analysis/provenance/linecodes.jl), applied to transformers.
function _check_transformer_leakage_physical(net, findings, n_checks)
    xfmr = get(net, "transformer", Dict())
    # Relative tolerance: an eigenvalue/reactance only counts as negative if it
    # exceeds numerical noise scaled by the matrix magnitude (same idiom as the
    # linecode PSD check).
    negtol(scale) = -1e-9 * max(scale, 1e-12)

    for subtype in _XFMR_LEAKAGE_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            t isa Dict || continue

            if subtype == "n_winding"
                xsc = get(t, "x_sc", Dict())
                xsc isa Dict && !isempty(xsc) || continue
                n_checks[] += 1
                scale = maximum(abs(Float64(v)) for v in values(xsc); init = 0.0)

                # (a) Each measurable pairwise short-circuit reactance ≥ 0.
                neg_pairs = sort!([k for (k, v) in xsc
                                   if Float64(v) < negtol(scale)])
                if !isempty(neg_pairs)
                    vals = Dict{String,Any}(k => Float64(xsc[k]) for k in neg_pairs)
                    push!(findings, Finding(WARNING, "W.DOM.XFMR_X_NONINDUCTIVE",
                        :domain_rules, :transformer, id,
                        "Transformer '$id' (n_winding) has negative pairwise " *
                        "short-circuit reactance on winding pair(s) " *
                        "$(join(neg_pairs, ", ")) (x_sc = $(vals) Ω). A measured " *
                        "short-circuit reactance is inductive by construction — a " *
                        "negative value is almost certainly a sign flip or an X↔B " *
                        "(reactance/susceptance) confusion in the source data.",
                        Dict{String,Any}("subtype" => subtype,
                                         "negative_pairs" => vals)))
                end

                # (b) The reactance matrix imag(ZB) must be PSD.
                evx = _nw_xb_eigvals(t)
                if evx !== nothing && !isempty(evx)
                    emin = minimum(evx)
                    if emin < negtol(maximum(abs, evx))
                        push!(findings, Finding(WARNING, "W.DOM.XFMR_X_NOT_PSD",
                            :domain_rules, :transformer, id,
                            "Transformer '$id' (n_winding) short-circuit reactance " *
                            "matrix is not positive semidefinite (min eigenvalue " *
                            "$(round(emin, sigdigits=3)) Ω < 0) — the pairwise x_sc " *
                            "values are mutually inconsistent and cannot arise from " *
                            "any passive coupled-coil model. (An equivalent star branch may be negative.)",
                            Dict{String,Any}("subtype" => subtype,
                                             "x_eigenvalues" => collect(evx))))
                    end
                end
            elseif subtype == "center_tap"
                # The two LV-referred ports have the reactance matrix
                # [xh+x2 xh; xh xh+x3]; for equal legs its eigenvalues are
                # x2 and x2 + 2xh. Their signs determine magnetic-energy
                # realizability.
                any(k -> haskey(t, k), ("x_series_from", "x_series_to", "x_series_to_2")) || continue
                ratio = _xfmr_turns_ratio(t)
                isfinite(ratio) && ratio > 0 || continue
                n_checks[] += 1
                x2 = Float64(get(t, "x_series_to", 0.0))
                x3 = Float64(get(t, "x_series_to_2", x2))
                xh = Float64(get(t, "x_series_from", 0.0)) / ratio^2
                isfinite(xh + x2 + x3) || continue
                modes = sort!(eigvals(Symmetric([xh + x2 xh; xh xh + x3])))
                if minimum(modes) < negtol(maximum(abs, modes))
                    push!(findings, Finding(WARNING, "W.DOM.XFMR_X_NOT_PSD",
                        :domain_rules, :transformer, id,
                        "Transformer '$id' (center_tap) has a negative leakage " *
                        "reactance eigenvalue on the LV coil base (modes = $modes Ω).",
                        Dict{String,Any}("subtype" => subtype, "x_eigenvalues" => modes)))
                end
            else
                # Two-bus subtypes: leakage is split into star/T legs
                # x_series_from / x_series_to. The individual legs may be
                # negative (a valid split artifact); only the total is measurable.
                legs = Float64[Float64(t[k]) for k in
                               ("x_series_from", "x_series_to", "x_series")
                               if haskey(t, k)]
                isempty(legs) && continue
                n_checks[] += 1
                total = sum(legs)
                scale = maximum(abs, legs)
                if total < negtol(scale)
                    push!(findings, Finding(WARNING, "W.DOM.XFMR_X_NONINDUCTIVE",
                        :domain_rules, :transformer, id,
                        "Transformer '$id' ($subtype) has negative total series " *
                        "reactance (X_from + X_to = $(round(total, sigdigits=3)) Ω < " *
                        "0). The split of leakage across the two windings may " *
                        "legitimately put one leg negative, but their sum is the " *
                        "measurable short-circuit reactance and must be inductive — " *
                        "likely a sign flip or X↔B confusion.",
                        Dict{String,Any}("subtype" => subtype,
                                         "x_series_total" => total,
                                         "x_series_legs" => legs)))
                end
            end
        end
    end
end

function _check_nonnegative_fields(net, findings, n_checks)
    # Schema already enforces nonnegative_number via minimum:0, but JSON Schema
    # validation may not have run. A negative length has no meaning and the OPF
    # build refuses it. Negative resistance and reactance do have one; they are
    # the warnings W.PROV.NONPASSIVE and W.PROV.X_NONINDUCTIVE.
    nonneg_checks = [("line", "length", :line)]
    for (comp_type, field, csym) in nonneg_checks
        for (id, comp) in get(net, comp_type, Dict())
            haskey(comp, field) || continue
            n_checks[] += 1
            val = comp[field]
            if val isa Number && Float64(val) < 0
                push!(findings, Finding(ERROR, "E.DOM.NEGATIVE_VALUE", :domain_rules,
                    csym, id,
                    "$comp_type '$id': $field = $val must be non-negative.",
                    Dict{String,Any}("field" => field, "value" => val)))
            end
        end
    end
end

# ---------------------------------------------------------------------------
# Impedance helpers
# ---------------------------------------------------------------------------

# Compute the Frobenius norm of the absolute series impedance matrix of a
# line: inline matrices are already section totals [Ω]; a linecode is per
# meter and scales by length. Returns nothing if data is missing.
function _line_z_norm(line, linecodes)
    if _line_has_inline_z(line)
        R = _pattern_keys_to_matrix(line, "R_series_")
        X = _pattern_keys_to_matrix(line, "X_series_")
        R isa AbstractMatrix || return nothing
        X isa AbstractMatrix || return nothing
        return sqrt(sum(R[i]^2 + X[i]^2 for i in eachindex(R)))
    end
    lc_id  = get(line, "linecode", nothing)
    lc_id isa AbstractString || return nothing
    lc = get(linecodes, lc_id, nothing)
    lc isa Dict || return nothing
    len = get(line, "length", nothing)
    len isa Number || return nothing
    len = Float64(len)
    len > 0 || return nothing
    R = _linecode_matrix(lc, :R_series_)
    X = _linecode_matrix(lc, :X_series_)
    R isa AbstractMatrix || return nothing
    X isa AbstractMatrix || return nothing
    # Frobenius norm of complex Z matrix scaled by length
    norm_val = 0.0
    for i in eachindex(R)
        norm_val += (R[i]*len)^2 + (X[i]*len)^2
    end
    sqrt(norm_val)
end

# ---------------------------------------------------------------------------
# Check 1: low-impedance lines that should be modeled as switches
# ---------------------------------------------------------------------------

function _check_low_impedance_lines(net, findings, thresh, n_checks)
    z_min = Float64(thresh["z_line_min_ohm"])
    linecodes = get(net, "linecode", Dict())
    for (id, line) in get(net, "line", Dict())
        line isa Dict || continue
        n_checks[] += 1
        z = _line_z_norm(line, linecodes)
        z === nothing && continue
        if z < z_min
            push!(findings, Finding(WARNING, "W.DOM.LINE_LOW_IMPEDANCE", :domain_rules,
                :line, id,
                "Line '$id' has ||Z||_F = $(round(z, sigdigits=3)) Ω < threshold " *
                "$(z_min) Ω — near-zero series impedance; consider replacing with " *
                "a switch object to avoid ill-conditioned KVL constraints.",
                Dict{String,Any}("z_norm_ohm" => z, "threshold" => z_min)))
        end
    end
end

# ---------------------------------------------------------------------------
# Check 2: adjacent lines with wildly different absolute impedances
# ---------------------------------------------------------------------------

function _check_adjacent_line_impedance_spread(net, findings, thresh, n_checks, result)
    z_info = Float64(thresh["z_spread_info"])
    z_warn = Float64(thresh["z_spread_warn"])
    linecodes = get(net, "linecode", Dict())
    lines = get(net, "line", Dict())

    # Buses that host a voltage source, transformer, or switch — excluded from
    # adjacency because fixed voltages or topology breaks remove those coupling rows
    # from the KKT system.
    excluded_buses = Set{String}()
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa Dict && push!(excluded_buses, get(vs, "bus", ""))
    end
    for (_, sw) in get(net, "switch", Dict())
        sw isa Dict || continue
        push!(excluded_buses, get(sw, "bus_from", ""))
        push!(excluded_buses, get(sw, "bus_to",   ""))
    end
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        for (_, t) in get(xfmr, subtype, Dict())
            t isa Dict || continue
            push!(excluded_buses, get(t, "bus_from", ""))
            push!(excluded_buses, get(t, "bus_to",   ""))
        end
    end

    # Build bus → [(line_id, z_norm)] index for lines with computable Z
    bus_lines = Dict{String, Vector{Tuple{String,Float64}}}()
    for (id, line) in lines
        line isa Dict || continue
        z = _line_z_norm(line, linecodes)
        z === nothing && continue
        for bus_field in ("bus_from", "bus_to")
            b = get(line, bus_field, "")
            b in excluded_buses && continue
            push!(get!(bus_lines, b, Tuple{String,Float64}[]), (id, z))
        end
    end

    # Find worst ratio across all qualifying adjacent pairs
    worst_ratio  = 1.0
    worst_pair   = ("", "")
    worst_bus    = ""

    for (bus, entries) in bus_lines
        length(entries) < 2 && continue
        n_checks[] += 1
        for i in eachindex(entries), j in (i+1):length(entries)
            id_a, za = entries[i]
            id_b, zb = entries[j]
            (za == 0.0 || zb == 0.0) && continue
            ratio = max(za, zb) / min(za, zb)
            if ratio > worst_ratio
                worst_ratio = ratio
                worst_pair  = (id_a, id_b)
                worst_bus   = bus
            end
        end
    end

    result["max_adjacent_impedance_ratio"] = worst_ratio

    worst_ratio < z_info && return

    sev = worst_ratio >= z_warn ? WARNING : INFO
    code = worst_ratio >= z_warn ? "W.DOM.LINE_IMPEDANCE_SPREAD" : "I.DOM.LINE_IMPEDANCE_SPREAD"
    push!(findings, Finding(sev, code, :domain_rules, :line, nothing,
        "Adjacent lines '$(worst_pair[1])' and '$(worst_pair[2])' at bus '$worst_bus' " *
        "have ||Z||_F ratio $(round(worst_ratio, sigdigits=3))× — " *
        "large impedance contrasts between neighboring lines cause ill-conditioned " *
        "KKT Jacobians. A change of per-unit base does not change the ratio; " *
        "check the lines' length and impedance data, or reformulate the network around them.",
        Dict{String,Any}("line_a" => worst_pair[1], "line_b" => worst_pair[2],
                         "bus"    => worst_bus,
                         "ratio"  => worst_ratio,
                         "threshold_info" => z_info,
                         "threshold_warn" => z_warn)))
end

# ---------------------------------------------------------------------------
# Terminal-role conventions (phase / neutral / earth)
# ---------------------------------------------------------------------------

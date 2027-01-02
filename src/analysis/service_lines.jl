# analysis/service_lines.jl
#
# Which lines are likely service lines, and whether their conductors match the
# customers behind them.
#
# The pass works on the nodes of `_service_area_index` (service_areas.jl). A
# service leads from a junction or a busbar to a low-voltage end
# (`service_end`), through points without equipment. An end behind a point that
# has equipment of its own is the last span of a main with customers along it,
# and is not compared.

const _SERVICE_LINE_WITNESSES = 20          # lines listed in the Finding

# Phase terminals of the load, generator or IBR `d` at `bus` that it uses. A phase of a
# load with zero power does not count when another phase has power, unless a time
# series can change that.
function _used_phases(kind, d, roles, bus)
    tm = string.(_terminal_list(get(d, "terminal_map", nothing)))
    phases = unique!(String[t for t in tm if !_is_bus_return(t, roles, bus)])
    series = get(d, "time_series", nothing)
    kind == "load" && !(series isa AbstractDict && !isempty(series)) &&
        get(d, "configuration", "WYE") == "WYE" || return phases
    p, q = get(d, "p_nom", nothing), get(d, "q_nom", nothing)
    numbers(x) = x isa AbstractVector && length(x) == length(phases) && all(v -> v isa Real, x)
    numbers(p) && numbers(q) || return phases
    active = [!iszero(p[k]) || !iszero(q[k]) for k in eachindex(phases)]
    any(active) ? phases[active] : phases
end

"""
    _service_lines(net, ix, area_nodes) -> Vector{Dict{String,Any}}

One record per low-voltage line end that looks like a service connection, in the
order of the nodes of `ix` ([`_service_area_index`](@ref)). `area_nodes` holds
the result of [`_service_area_nodes`](@ref) for every area. The keys are listed
in the reference of analysis result keys.
"""
function _service_lines(net, ix, area_nodes)
    roles = _index_roles(net)
    records(kind) = (t = get(net, kind, nothing); t isa AbstractDict ? t : Dict{String,Any}())
    bus_records = records("bus")
    nodes = Dict(m.node => m for area in area_nodes for m in area)
    is_end = falses(length(ix.node_buses))
    foreach(m -> is_end[m.node] = m.service_end, values(nodes))
    passes(m) = m.position === :pass_through && all(iszero, values(m.equipment))

    # Lines between two nodes, and nodes inside which a branch changes the labels.
    between = Dict{Tuple{Int,Int},Vector{Int}}()
    relabeled = falses(length(ix.node_buses))
    for (k, br) in enumerate(ix.branches)
        a, b = ix.node_of[br.a], ix.node_of[br.b]
        if a != b
            push!(get!(() -> Int[], between, minmax(a, b)), k)
        elseif is_end[a]
            rec = records(br.kind)[br.id]
            relabeled[a] |= get(rec, "terminal_map_from", nothing) != get(rec, "terminal_map_to", nothing)
        end
    end

    # Phases used by each customer device, per end, and whether it is connected
    # between two phases alone: a device on two phases and the neutral is not.
    Device = @NamedTuple{phases::Vector{String}, between_two::Bool}
    used = Dict{Int,Vector{Device}}()
    for kind in _CUSTOMER_EQUIPMENT, (_, d) in records(kind)
        b = d isa AbstractDict ? get(d, "bus", nothing) : nothing
        i = b isa AbstractString ? get(ix.bus_index, b, 0) : 0
        (i == 0 || !is_end[ix.node_of[i]] || roles === nothing) && continue
        phases = _used_phases(kind, d, roles, get(bus_records, b, nothing))
        push!(get!(() -> Device[], used, ix.node_of[i]), (; phases,
              between_two = length(phases) == 2 == length(_terminal_list(get(d, "terminal_map", nothing)))))
    end

    map(m for area in area_nodes for m in area if m.service_end) do m
        # Walk from the customer to the point where the service leaves the network.
        here, next = m.node, only(m.neighbors)
        ids = copy(between[minmax(here, next)]); last_span = length(ids)
        while passes(nodes[next])
            here, next = next, only(k for k in nodes[next].neighbors if k != here)
            append!(ids, between[minmax(here, next)])
        end
        attached = nodes[next]
        lengths = [ix.branches[k].length for k in ids]

        conductors = Set{String}(); codes = String[]
        for k in view(ids, 1:last_span)
            br = ix.branches[k]; line = records(br.kind)[br.id]
            at_from = ix.node_of[br.a] == m.node
            bus = get(bus_records, ix.buses[at_from ? br.a : br.b], nothing)
            tm = string.(_terminal_list(get(line, at_from ? "terminal_map_from" : "terminal_map_to", nothing)))
            roles === nothing || union!(conductors, (t for t in tm if !_is_bus_return(t, roles, bus)))
            code = get(line, "linecode", nothing)
            code isa AbstractString && push!(codes, String(code))
        end
        devices = get(used, m.node, Device[])
        phases = sort!(unique(p for dev in devices for p in dev.phases))

        reason = roles === nothing ? "unresolved_terminal_roles" :
                 attached.position === :pass_through ? "end_of_main" :
                 isempty(devices) ? "no_customer" :
                 relabeled[m.node] ? "relabeled_at_end" :
                 isempty(conductors) || length(conductors) > 3 ? "unresolved_phase_conductors" : nothing
        match = reason !== nothing ? nothing :
                !issubset(phases, conductors) ? "phase_not_on_line" :
                length(conductors) < 3 ? "consistent" :
                length(phases) == 1 ? "one_phase_used" :
                length(phases) == 2 && all(dev -> dev.between_two, devices) ? "one_phase_pair_used" :
                "consistent"
        Dict{String,Any}(
            "lines" => String[ix.branches[k].id for k in ids],
            "n_lines_at_customer" => last_span,
            "buses" => m.buses, "attached_to" => attached.buses,
            "attached_position" => String(attached.position),
            "line_length_m" => any(isnan, lengths) ? nothing : sum(lengths),
            "linecodes" => sort!(unique!(codes)),
            "phase_conductors" => sort!(collect(conductors)), "phases_used" => phases,
            "n_customers" => length(devices), "phase_match" => match, "reason" => reason)
    end
end

const _SERVICE_PHASE_MISMATCHES = ("one_phase_used", "one_phase_pair_used")

function _service_line_summary(net, ix, area_nodes, findings)
    services = _service_lines(net, ix, area_nodes)
    compared = [s for s in services if s["phase_match"] !== nothing]
    tally(key, list) = (d = Dict{String,Any}(); for s in list; d[s[key]] = get(d, s[key], 0) + 1; end; d)
    status, reason = isempty(services) ? ("inapplicable", "no_low_voltage_service_end") :
        !isempty(compared) ? ("assessed", nothing) :
        all(s -> s["reason"] == "unresolved_terminal_roles", services) ? ("indeterminate", "unresolved_terminal_roles") :
        any(s -> s["reason"] in ("relabeled_at_end", "unresolved_phase_conductors"), services) ?
            ("indeterminate", "unresolved_phase_conductors") : ("inapplicable", "no_service_with_a_customer")
    n_three = count(s -> length(s["phase_conductors"]) == 3, compared)
    out = Dict{String,Any}("status" => status, "reason" => reason,
        "n_services" => length(services), "n_compared" => length(compared),
        "n_three_phase" => n_three, "n_fewer_phases" => length(compared) - n_three,
        "by_phase_match" => tally("phase_match", compared),
        "by_reason_not_compared" => tally("reason", [s for s in services if s["reason"] !== nothing]),
        "services" => services)
    findings === nothing || _report_service_phases!(findings, out, compared)
    out
end

function _report_service_phases!(findings, out, compared)
    flagged = [s for s in compared if s["phase_match"] in _SERVICE_PHASE_MISMATCHES]
    isempty(flagged) && return
    n, n_three = length(flagged), out["n_three_phase"]
    by_code = Dict{String,Int}()
    for s in flagged, code in s["linecodes"]
        by_code[code] = get(by_code, code, 0) + 1
    end
    uniform = out["n_fewer_phases"] == 0
    push!(findings, Finding(INFO, "I.PROV.SERVICE_PHASE_MISMATCH", :provenance, :network, nothing,
        "$n of $(_counted(n_three, "three-phase service line")) " *
        "$(n == 1 ? "supplies" : "supply") single-phase equipment only. " *
        (uniform && n_three == 1 ? "" :
         uniform ? "No compared service in the case has fewer than three phase conductors, which is consistent with one " *
                   "line type assigned to every service. " :
                   "$(_counted(out["n_fewer_phases"], "compared service")) in the case " *
                   "$(out["n_fewer_phases"] == 1 ? "has" : "have") fewer phase conductors. ") *
        "Check the line type and the phases of the customer: either can be wrong, and a three-phase " *
        "service with one phase in use also exists.",
        Dict{String,Any}("n_mismatched" => n, "n_three_phase_services" => n_three,
            "n_compared" => out["n_compared"], "n_fewer_phases" => out["n_fewer_phases"],
            "n_one_phase_used" => count(s -> s["phase_match"] == "one_phase_used", flagged),
            "n_one_phase_pair_used" => count(s -> s["phase_match"] == "one_phase_pair_used", flagged),
            "all_services_three_phase" => uniform, "by_linecode" => by_code,
            "services" => [Dict{String,Any}(k => s[k] for k in
                ("lines", "buses", "phase_conductors", "phases_used", "phase_match"))
                for s in Iterators.take(flagged, _SERVICE_LINE_WITNESSES)])))
    nothing
end

# The service lines of a case, for callers outside `analyze`.
function _service_lines(net::Dict{String,Any})
    _analysis_memo_active() || return _with_analysis_memo(() -> _service_lines(net))
    levels = voltage_level_analysis(net, Finding[])
    ix = _service_area_index(net; bus_voltage_map=get(levels, "bus_voltage_map", nothing))
    _service_lines(net, ix, [_service_area_nodes(ix, a) for a in eachindex(ix.area_nodes)])
end

# The load of a bus and the connection of the unit placed there, for
# `add_generators` and `add_ibrs`.
#
# A customer's unit follows the service, not one of the loads: its phases are
# those that carry load, and its size follows every load on the bus. Each load
# is read as its coils (the terminal pairs that the solver builds), so neither
# the load IDs nor how demand is divided among records changes the result.

# A phase carries load when the apparent power counted on it exceeds this share
# of the bus total. It leaves out a phase that holds only a trace of demand.
const _PLACEMENT_PHASE_SHARE = 1e-3

# Loads on two phases that differ by less than this share are equal. It only has
# to exceed the rounding of a sum over the loads of one bus (about 1e-16 each).
const _PLACEMENT_TIE_RTOL = 1e-9

const _PlacementCoil = @NamedTuple{load::String, phases::Vector{String},
                                   ret::Union{String,Nothing}, p::Float64, q::Float64}

"""
    _BusLoad

Every load at one bus, as DER and IBR placement reads it.

`p_total` and `q_total` sum all entries of `p_nom` and `q_nom`. `coils` places
them on the bus: one phase and its return `ret` (`nothing` for earth), or two
phases and no return. `phases`, `neutrals` and `earths` are the bus terminals by
role, in `terminal_names` order. `undeclared` is a return terminal that the case
does not declare and `_undeclared_return` found, or `nothing`. `issues` says, per load (or `""` for the bus),
why it could not be placed on the terminals; such a load still counts in the
totals. `mixed` is
true when the loads differ in configuration or terminals.
"""
struct _BusLoad
    loads::Vector{String}
    p_total::Float64
    q_total::Float64
    coils::Vector{_PlacementCoil}
    phases::Vector{String}
    neutrals::Vector{String}
    earths::Vector{String}
    undeclared::Union{String,Nothing}
    issues::Vector{Tuple{String,String}}
    mixed::Bool
end

# Terminal pairs of a load as the solver builds them, or `nothing` when the
# configuration is not one it supports.
function _placement_pairs(cfg, tm, returns)
    if length(tm) == 2 && cfg in ("SINGLE_PHASE", "DELTA")
        return Tuple{String,Union{String,Nothing}}[(tm[1], tm[2])]
    elseif cfg == "DELTA" && length(tm) == 3
        return Tuple{String,Union{String,Nothing}}[(tm[k], tm[mod1(k + 1, 3)]) for k in 1:3]
    elseif cfg in ("WYE", "SINGLE_PHASE")
        k = findfirst(in(returns), tm)
        return Tuple{String,Union{String,Nothing}}[(t, k === nothing ? nothing : tm[k])
                                                   for t in tm if !(t in returns)]
    end
    nothing
end

# The coils of one load, or a String saying why they cannot be read.
function _placement_coils(id, l, terminals, returns, solid)
    raw = get(l, "terminal_map", nothing)
    _index_strings(raw) && !isempty(raw) || return "terminal_map_shape"
    tm = String.(raw)
    all(in(terminals), tm) || return "unknown_terminal"
    allunique(tm) || return "duplicate_terminal"
    pairs = _placement_pairs(uppercase(string(get(l, "configuration", "WYE"))), tm, returns)
    pairs === nothing && return "unsupported_connection"
    p = get(l, "p_nom", nothing)
    q = get(l, "q_nom", nothing)
    q === nothing && (q = zeros(length(pairs)))
    all(v -> _index_numbers(v) && length(v) == length(pairs) && all(isfinite, v), (p, q)) ||
        return "power_shape"
    coils = _PlacementCoil[]
    for (k, (a, b)) in enumerate(pairs)
        b !== nothing && a in returns && ((a, b) = (b, a))    # a reversed coil
        a in returns && return "no_phase_terminal"
        two_phase = b !== nothing && !(b in returns)
        # A return to earth without a terminal is the bus's solidly earthed
        # neutral where it has one: both are the same node.
        push!(coils, (load = id, phases = two_phase ? [a, b] : [a],
                      ret = two_phase ? nothing : something(b, solid, Some(nothing)),
                      p = Float64(p[k]), q = Float64(q[k])))
    end
    isempty(coils) ? "no_phase_terminal" : coils
end

# Terminals that the case earths solidly at bus `b`.
function _placement_grounded(b)
    grounded = b isa AbstractDict ? get(b, "perfectly_grounded_terminals", nothing) : nothing
    grounded isa AbstractVector ? String[string(t) for t in grounded] : String[]
end

# The return conductor among `phases`, the terminals of a bus that no role or
# name identifies as a return: `(terminal, issue)`, each possibly `nothing`.
# `unknown` are those without a declared role. A label like "4" would otherwise
# count as a loaded phase.
#
# An earthed terminal (here, or under the same label at another bus) is the
# return if the bus has more terminals than three phases need, or if every load
# connects to it. Otherwise it may also be the earthed corner of a delta, which
# only a declaration settles. Without an earthed terminal, more than three
# terminals mean that one is a return: the one where every load returns.
function _undeclared_return(members, loads, phases, unknown, returns, here, elsewhere)
    maps = Tuple{String,Vector{String}}[]
    for id in members
        tm = get(loads[id], "terminal_map", nothing)
        _index_strings(tm) && push!(maps, (uppercase(string(get(loads[id], "configuration", "WYE"))), String.(tm)))
    end
    used = Set(t for (_, tm) in maps for t in tm)
    pairs(extra) = [c for (cfg, tm) in maps for c in something(_placement_pairs(cfg, tm, [returns; extra]), ())]
    earthed = [t for t in unknown if t in here]
    isempty(earthed) && (earthed = [t for t in unknown if t in elsewhere])
    if !isempty(earthed)
        if length(earthed) == 1
            t = only(earthed)
            (length(phases) > 3 || all(c -> t in c, pairs([t]))) && return (t, nothing)
        end
        k = findfirst(in(used), earthed)
        return (nothing, k === nothing ? nothing : "undeclared_earthed_terminal '$(earthed[k])'")
    end
    # Loads that share one pair need no roles: the unit goes across that pair.
    coils = pairs(String[])
    if length(phases) <= 3 || !isempty(returns) || length(unique(Set.(coils))) < 2 ||
       (length(used) <= 3 && any(((cfg, tm),) -> cfg == "DELTA" && length(tm) == 3, maps))
        return (nothing, nothing)
    end
    t = last(first(coils))
    t in unknown && all(c -> last(c) == t, coils) ? (t, nothing) : (nothing, "undeclared_terminal_roles")
end

# Every load bus with its `_BusLoad`.
function _collect_load_aggregates(net)::Dict{String,_BusLoad}
    ids = Dict{String,Vector{String}}()
    loads = get(net, "load", Dict())
    for id in sort!(collect(keys(loads)))
        l = loads[id]
        l isa AbstractDict || continue
        bus = string(get(l, "bus", ""))
        isempty(bus) || push!(get!(() -> String[], ids, bus), id)
    end
    roles = _index_roles(net)
    neutral_labels = roles === nothing ? Set{String}() : roles.neutral
    earth_labels = roles === nothing ? Set{String}() : roles.earth
    earthed_labels = Set(t for b in values(get(net, "bus", Dict())) for t in _placement_grounded(b))
    out = Dict{String,_BusLoad}()
    for (bus, members) in ids
        b = get(get(net, "bus", Dict()), bus, nothing)
        names = b isa AbstractDict ? get(b, "terminal_names", nothing) : nothing
        terminals = _index_strings(names) ? String.(names) : String[]
        own = b isa Dict{String,Any} && !isempty(terminals) ? _neutral_terminal(b) : nothing
        neutrals = [t for t in terminals if t == own || t in neutral_labels]
        earths = [t for t in terminals if t in earth_labels && !(t in neutrals)]
        grounded = _placement_grounded(b)
        phases = [t for t in terminals if !(t in neutrals) && !(t in earths)]
        issues = Tuple{String,String}[]
        undeclared = nothing
        unknown = roles === nothing || roles.inferred ? phases : filter(!in(roles.phase), phases)
        if !isempty(unknown)
            undeclared, issue = _undeclared_return(members, loads, phases, unknown,
                                                   vcat(neutrals, earths), grounded, earthed_labels)
            issue === nothing || push!(issues, ("", issue))
            if undeclared !== nothing
                filter!(!=(undeclared), phases)
                push!(isempty(neutrals) ? neutrals : earths, undeclared)
            end
        end
        k = findfirst(in(grounded), neutrals)
        solid = k === nothing ? nothing : neutrals[k]

        coils = _PlacementCoil[]
        connections = Set{Tuple{String,Vector{String}}}()
        ps = Float64[]; qs = Float64[]
        for id in members
            l = loads[id]
            for (key, values) in (("p_nom", ps), ("q_nom", qs))
                v = get(l, key, nothing)
                v isa AbstractVector && append!(values, Float64(x) for x in v if _index_number(x) && isfinite(x))
            end
            tm = get(l, "terminal_map", nothing)
            push!(connections, (uppercase(string(get(l, "configuration", "WYE"))),
                                _index_strings(tm) ? sort(String.(tm)) : String[]))
            read = _placement_coils(id, l, terminals, vcat(neutrals, earths), solid)
            read isa String ? push!(issues, (id, read)) : append!(coils, read)
        end
        # Added in order of value, so that the load IDs do not affect rounding.
        out[bus] = _BusLoad(members, sum(sort!(ps)), sum(sort!(qs)), coils,
                            phases, neutrals, earths, undeclared, issues, length(connections) > 1)
    end
    out
end

# P, Q and counted apparent power on each phase of the bus. A coil between two
# phases puts half on each. The apparent power adds up coil by coil, so demand
# and an export on one phase do not hide each other.
function _phase_totals(agg::_BusLoad)
    p = Dict(t => 0.0 for t in agg.phases); q = copy(p); s = copy(p)
    for c in agg.coils, t in c.phases
        share = 1 / length(c.phases)
        p[t] += share * c.p; q[t] += share * c.q; s[t] += share * hypot(c.p, c.q)
    end
    # Without demand, every phase that a load connects to counts alike.
    if all(iszero, values(s))
        for c in agg.coils, t in c.phases; s[t] = 1.0; end
    end
    (; p, q, s)
end

# The most heavily loaded phase; `terminal_names` order breaks a tie. Values that
# differ only by rounding are a tie, or the order of summation would decide.
function _heaviest_phase(phases, s)
    top = maximum(t -> s[t], phases)
    phases[findfirst(t -> isapprox(s[t], top; rtol = _PLACEMENT_TIE_RTOL), phases)]
end

"""
    _placement_connection(agg, kind; forced, split_phase) -> NamedTuple or String

Terminals, configuration (or topology) and number of equal power entries of the
unit at a bus, with the reason `why`; or a String saying why no unit fits.

- Three phases loaded: one three-phase unit, on the neutral if a load uses one,
  except behind a center tap (a high-leg delta service).
- Two phases loaded: one single-phase unit. It goes across both when all loads
  are phase-to-phase, or when the two are the legs of a split-phase service;
  otherwise on the more heavily loaded phase.
- One phase loaded: one single-phase unit on it.

A single-phase unit returns where the loads return. `kind` is `:generator` or
`:ibr`, `forced` a configuration or topology that the recipe sets, or `nothing`,
and `split_phase()` says whether a center-tapped transformer feeds the bus.
The solver reads a neutral that the case does not declare as a phase, so no
`WYE` or `FOUR_LEG` unit connects to one.
"""
function _placement_connection(agg::_BusLoad, kind::Symbol; forced = nothing, split_phase = () -> false)
    isempty(agg.issues) || return join(
        (isempty(id) ? reason : "$reason (load '$id')" for (id, reason) in agg.issues), ", ")
    s = _phase_totals(agg).s
    total = sum(values(s))
    loaded = [t for t in agg.phases if s[t] > _PLACEMENT_PHASE_SHARE * total]
    length(loaded) > 3 && return "more_than_three_phases"

    star, delta = kind === :ibr ? ("FOUR_LEG", "THREE_LEG") : ("WYE", "DELTA")
    forced in (nothing, star, delta, "SINGLE_PHASE") || throw(ArgumentError(
        "placement: '$forced' is not one of $star, $delta, SINGLE_PHASE"))
    used = Set(c.ret for c in agg.coils if length(c.phases) == 1)
    neutral = findfirst(in(used), agg.neutrals)
    n = neutral === nothing ? nothing : agg.neutrals[neutral]

    if length(loaded) == 3 && forced != "SINGLE_PHASE"
        forced == star && n === nothing && !isempty(agg.neutrals) && (n = first(agg.neutrals))
        # Behind a center tap the third phase is the high leg of a four-wire
        # delta: its voltages to neutral are neither equal nor 120° apart, so a
        # three-phase unit connects to the three phases only.
        if forced === nothing && n !== nothing && split_phase()
            return (; terminal_map = loaded, configuration = delta, n = 3,
                    why = "three phases carry load, high-leg delta service")
        elseif forced != delta && n !== nothing
            n == agg.undeclared && return "undeclared_neutral '$n'"
            return (; terminal_map = [loaded; n], configuration = star, n = 3,
                    why = "three phases carry load, neutral '$n'")
        elseif forced == star && kind === :ibr
            return "no_neutral"
        elseif kind === :generator && forced != delta && (forced == star || nothing in used)
            return (; terminal_map = loaded, configuration = star, n = 3,
                    why = "three phases carry load, returning to earth")
        end
        return (; terminal_map = loaded, configuration = delta, n = 3,
                why = "three phases carry load, no neutral in use")
    end

    # A return that carries only a trace of the demand does not count here.
    returns = Dict{Union{String,Nothing},Float64}()
    idle = all(c -> iszero(c.p) && iszero(c.q), agg.coils)
    for c in agg.coils
        length(c.phases) == 1 || continue
        returns[c.ret] = get(returns, c.ret, 0.0) + (idle ? 1.0 : hypot(c.p, c.q))
    end
    filter!(kv -> last(kv) > _PLACEMENT_PHASE_SHARE * total, returns)
    legs = length(loaded) == 2 && forced != star && !isempty(returns) && split_phase()
    if isempty(returns) || legs || (forced == delta && length(loaded) == 2)
        if length(loaded) == 3    # single-phase forced on three phase-to-phase loads
            first_phase = _heaviest_phase(loaded, s)
            pair = [first_phase, _heaviest_phase(filter(!=(first_phase), loaded), s)]
            loaded = filter(in(pair), loaded)
        end
        length(loaded) == 2 || return "one_phase"
        forced == star && return "no_neutral"
        why = legs ? "the two legs of a split-phase service carry load" :
              isempty(returns) ? "phase-to-phase loads only" : "$delta set by the recipe"
        return (; terminal_map = loaded, configuration = forced == delta ? delta : "SINGLE_PHASE",
                n = 1, why)
    end
    forced == delta && return "one_phase"
    phase = _heaviest_phase(loaded, s)
    ranked = [agg.neutrals; agg.earths]
    k = findfirst(t -> haskey(returns, t), ranked)
    k === nothing && kind === :ibr && return "no_return_terminal"
    forced == star && k !== nothing && ranked[k] == agg.undeclared &&
        return "undeclared_neutral '$(ranked[k])'"
    tm = k === nothing ? [phase] : [phase, ranked[k]]
    why = length(loaded) == 1 ? "one phase carries load" :
          "'$phase' is the most heavily loaded of $(length(loaded)) phases"
    (; terminal_map = tm, configuration = forced == star ? star : "SINGLE_PHASE", n = 1, why)
end

# Connection from an explicit `phase_by_bus` entry, or from the loads.
function _placement_phasing(net, bus, agg, recipe, split_phase)
    generator = recipe isa GeneratorRecipe
    if !haskey(recipe.phase_by_bus, bus)
        forced = generator ? recipe.configuration :
            recipe.inverter_topology === :infer ? nothing : string(recipe.inverter_topology)
        return _placement_connection(agg, generator ? :generator : :ibr;
                                     forced = forced === nothing ? nothing : uppercase(forced),
                                     split_phase)
    end
    phase = recipe.phase_by_bus[bus]
    b = net["bus"][bus]
    nt = _neutral_terminal(b)
    nt !== nothing && phase in _bus_phase_terminals(_roles_or_none(net), b, nt) ||
        throw(ArgumentError("phase override at '$bus' requires a declared phase and explicit neutral"))
    if generator
        recipe.configuration in (nothing, "SINGLE_PHASE") ||
            throw(ArgumentError("phase override requires SINGLE_PHASE generator configuration"))
    else
        recipe.inverter_topology in (:infer, :SINGLE_PHASE, :single_phase) ||
            throw(ArgumentError("phase override requires SINGLE_PHASE inverter topology"))
    end
    (terminal_map = [phase, nt], configuration = "SINGLE_PHASE", n = 1, why = "explicit phase_by_bus")
end

# Connection of every selected bus. A bus without one is left out and reported;
# an explicit request for such a bus fails, as for the other filters.
function _placement_connections(net, selected, loads, recipe, findings, family)
    split = nothing
    connections = Dict{String,NamedTuple}()
    skipped = Dict{String,String}()
    for bus in selected
        on_split() = bus in (split === nothing ? (split = _split_phase_buses(net)) : split)
        c = _placement_phasing(net, bus, loads[bus], recipe, on_split)
        c isa String ? (skipped[bus] = c) : (connections[bus] = c)
    end
    if !isempty(skipped)
        list = join(("'$b': $(skipped[b])" for b in sort!(collect(keys(skipped)))), "; ")
        recipe.bus_ids === nothing ||
            throw(ArgumentError("no unit fits the loads at explicit bus_ids: $list"))
        push!(findings, Finding(WARNING, "W.$family.LOAD_CONNECTION", :augmentation, :bus, nothing,
            "No unit placed at $(length(skipped)) bus(es) whose loads do not give it a connection: $list. " *
            "Where terminal roles are undeclared, add terminal_conventions.",
            Dict{String,Any}("buses" => skipped)))
    end
    mixed = sort!([b for b in keys(connections) if loads[b].mixed])
    isempty(mixed) || push!(findings, Finding(INFO, "I.$family.MIXED_LOADS", :augmentation, :bus, nothing,
        "$(length(mixed)) bus(es) have loads with different connections. The unit there is sized from " *
        "all of them and connected to the phases that carry load; see the terminal_map manifest entries.",
        Dict{String,Any}("buses" => Dict{String,Any}(b => Dict{String,Any}(
            "loads" => loads[b].loads, "terminal_map" => connections[b].terminal_map,
            "configuration" => connections[b].configuration, "reason" => connections[b].why)
            for b in mixed))))
    connections
end

# Manifest text for the connection: the choice, the loads and the phase totals.
function _placement_connection_note(agg::_BusLoad, connection)
    t = _phase_totals(agg)
    phases = join(("$x $(round(t.p[x], digits=1)) W / $(round(t.q[x], digits=1)) var"
                   for x in agg.phases), ", ")
    "$(connection.why); loads: $(join(agg.loads, ", ")); load per phase: $phases"
end

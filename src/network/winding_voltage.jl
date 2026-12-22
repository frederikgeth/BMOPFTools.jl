# The per-conductor nominal voltage a transformer winding implies for its bus.
#
# Bus nominals and per-unit voltage bases are per conductor (phase to the
# reference: neutral, or earth in a zone without a neutral). A winding's `v_nom`
# is the voltage of its coil. The two are related by where the coil is
# connected:
#
#     per-conductor nominal = v_nom / k
#
#   k = 1    the coil lies between a phase and a neutral or earth terminal; a
#            wye winding (its `v_nom` is per coil in an `n_winding` unit); each
#            half of a center-tap secondary (`v_nom_to` is per leg)
#   k = √3   the coil lies between two phases of a three-phase system, or between
#            the high conductor of a high-leg delta and its neutral; a
#            three-terminal delta winding. This does not depend on a neutral
#            being present: in a zone without one, the balanced voltage to
#            earth is still v_nom/√3. `wye_delta` and `delta_wye` units rate
#            both sides phase to phase, so √3 cancels in their ratio
#   k = 2    the coil lies between the two legs of a split-phase (180°) system,
#            whose reference is the center tap; or on a high-leg delta, a
#            triangle with one side center-tapped: every side is twice the leg
#            voltage, so any coil or delta winding across its sides counts too
#
# Two phase labels do not say which of the last two holds. The angle between
# the two conductors is taken from what supplies them (`_PairEvidence`); when
# nothing in the case establishes it, k is an assumption and is marked as one.
#
# Consumers: `_compute_classic_bases` and the custom-base check (per-unit
# bases), and `voltage_level_analysis` (nominal levels). Regulators and
# autotransformers have the same factor on both sides.

const _WindingFactor = @NamedTuple{k::Float64, basis::Symbol, assumed::Bool}

_known_factor(k, basis)::_WindingFactor = (k=Float64(k), basis=basis, assumed=false)
_assumed_factor(k, basis)::_WindingFactor = (k=Float64(k), basis=basis, assumed=true)

# How far the angle between two conductors may be from 120° or 180° and still
# be read as that nominal geometry. It only has to separate the two (60° apart)
# while admitting the few degrees of an unbalanced source setpoint.
const _PHASE_PAIR_ANGLE_TOL_DEG = 10.0

# Coils of one phase-to-phase bank must state one voltage (or one voltage ratio)
# to form an equilateral triangle. This admits nameplate rounding.
const _BANK_RATIO_RTOL = 0.01

"""
    _PairEvidence

Nominal angle evidence for pairs of phase conductors, built once per case.

Conductors joined by lines, closed switches and regulators are one `copper` node,
followed terminal by terminal through the terminal maps. `in_phase` also joins the
phase-to-reference coils of one orientation on one core, or on cores excited by
the same two conductors. `nodes` joins, on top of that, the sides of an open-delta
or closed bank of phase-to-phase units that carries three conductors across at one
voltage ratio. Such a bank passes on voltage differences, not a reference, so a
center tap on one side says nothing about the other: angles about a center tap
(`opposed`) are kept on `in_phase`, all others (`witnesses`) on `nodes`, each as
`(device, angle)`:

- the voltage sources give the angles they declare, in one common reference;
- a three-phase winding, or three phase-to-phase coils of one rating in a
  triangle, gives 120° between its phase terminals;
- a center-tap secondary, or two phase-to-reference coils of opposite orientation
  on one core or on cores excited alike, gives 180° between its legs.

Two conductors with a common witness have a known angle. Labels are never
evidence of an angle.

`legs` holds the copper pairs on the two sides of a center tap: their bus is
referred to it, whatever else connects them. `high_leg` holds those legs that a
witness also puts 120° apart: they belong to a triangle.
"""
struct _PairEvidence
    copper::_DisjointSets{Tuple{String,String}}
    nodes::_DisjointSets{Tuple{String,String}}
    witnesses::Dict{Tuple{String,String},Dict{Tuple{String,String},Float64}}
    in_phase::_DisjointSets{Tuple{String,String}}
    opposed::Dict{Tuple{String,String},Dict{Tuple{String,String},Float64}}
    # Midpoints of two coils in series between a phase and the neutral, as in a
    # zig-zag leg (`_coil_midpoints`). They are never evidence.
    midpoints::Set{Tuple{String,String}}
    legs::Set{Set{Tuple{String,String}}}
    high_leg::Set{Tuple{String,String}}
end

"""
    _WindingContext(net)

What [`_coil_factor`](@ref) needs from a case: the resolved terminal roles and,
built only when a two-terminal coil asks for it, the angle evidence.
"""
struct _WindingContext
    net::Dict{String,Any}
    roles::Union{TerminalRoles,Nothing}
    evidence::Base.RefValue{Union{_PairEvidence,Nothing}}
end
_WindingContext(net::Dict{String,Any}) = _WindingContext(
    net, _index_roles(net), Base.RefValue{Union{_PairEvidence,Nothing}}(nothing))

# Records of one family in a stable order; empty for a family that is not a table.
function _wv_records(table, family)
    group = get(table, family, nothing)
    group isa AbstractDict || return Tuple{String,Any}[]
    sort!(Tuple{String,Any}[(string(id), c) for (id, c) in group if c isa AbstractDict]; by=first)
end

_wv_strings(tm) = tm isa AbstractVector && all(t -> t isa AbstractString, tm)

# Role of terminal `t` at `bus`: `:phase`, `:return` (neutral or earth), or
# `:unresolved`. With inferred roles, a bus's own `neutral_terminal` field wins
# over the naming convention, as in `_device_index_context`.
function _wv_role(ctx::_WindingContext, bus, t)
    roles = ctx.roles
    roles === nothing && return :unresolved
    if roles.inferred
        record = get(get(ctx.net, "bus", Dict()), bus, nothing)
        record isa AbstractDict && get(record, "neutral_terminal", nothing) == t && return :return
    end
    returns = t in roles.neutral || t in roles.earth
    phase = t in roles.phase
    return phase == returns ? :unresolved : phase ? :phase : :return
end

# (bus, terminal map) of every winding of a transformer record.
function _winding_ports(subtype, t)
    subtype in WINDING_LIST_SUBTYPES &&
        return Tuple{String,Any}[(w.bus, w.terminal_map) for w in _nw_windings(t)]
    Tuple{String,Any}[(string(get(t, "bus_$s", "")), get(t, "terminal_map_$s", nothing))
                      for s in ("from", "to")]
end

# Nameplate voltages of a record, in the order of `_winding_ports`.
_winding_ratings(subtype, t) = subtype in WINDING_LIST_SUBTYPES ?
    [w.v_nom for w in _nw_windings(t)] : [get(t, "v_nom_from", nothing), get(t, "v_nom_to", nothing)]

# Nameplate ratio of a two-winding record, or `nothing`.
function _winding_ratio(v)
    length(v) == 2 && all(x -> x isa Real && isfinite(x) && x > 0, v) ? Float64(v[2] / v[1]) : nothing
end

function _PairEvidence(ctx::_WindingContext)
    Node = Tuple{String,String}
    net = ctx.net
    units = Tuple{String,String,Vector{Tuple{String,Any}}}[]
    ratings = Vector[]
    for subtype in TRANSFORMER_SUBTYPES, (id, t) in _wv_records(get(net, "transformer", Dict()), subtype)
        push!(units, (subtype, id, _winding_ports(subtype, t)))
        push!(ratings, _winding_ratings(subtype, t))
    end
    midpoints = _coil_midpoints(ctx, units)
    isphase(bus, t) = _wv_role(ctx, bus, t) === :phase && !((bus, String(t)) in midpoints)
    isreturn(bus, t) = _wv_role(ctx, bus, t) === :return

    copper = _DisjointSets{Node}()
    function join_maps!(a, tma, b, tmb)
        _wv_strings(tma) && _wv_strings(tmb) || return
        foreach((x, y) -> _ds_union!(copper, (a, String(x)), (b, String(y))), tma, tmb)
    end
    for family in ("line", "switch"), (_, c) in _wv_records(net, family)
        family == "switch" && get(c, "open_switch", false) === true && continue
        join_maps!(string(get(c, "bus_from", "")), get(c, "terminal_map_from", nothing),
                   string(get(c, "bus_to", "")), get(c, "terminal_map_to", nothing))
    end
    for (subtype, _, ports) in units
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && join_maps!(ports[1]..., ports[2]...)
    end
    nodes = _DisjointSets{Node}(copy(copper.parent))

    # Two-terminal coils. `cores`: phase ends by orientation, per core or per
    # pair of conductors that excites it. `sides`: the smallest and largest
    # rating of the phase-to-phase coils on each pair of conductors of a bus.
    cores = Dict{Any,NTuple{2,Vector{Node}}}()
    sides = Dict{String,Dict{NTuple{2,String},NTuple{2,Float64}}}()
    banks = Dict{Tuple{String,String},
                 Vector{Tuple{Vector{String},Vector{String},Union{Float64,Nothing}}}}()
    for ((subtype, id, ports), rated) in zip(units, ratings)
        subtype in ("single_phase", "n_winding") || continue
        key, flip = (subtype, id), false
        ends = (Node[], Node[])
        across = 0
        for (k, (bus, tm)) in enumerate(ports)
            _wv_strings(tm) && length(tm) == 2 && tm[1] != tm[2] || continue
            x, y = String(tm[1]), String(tm[2])
            if isphase(bus, x) && isphase(bus, y)
                across += 1
                if key == (subtype, id)
                    rx, ry = _ds_find!(copper, (bus, x)), _ds_find!(copper, (bus, y))
                    flip = rx > ry
                    key = flip ? (ry, rx) : (rx, ry)
                end
                v = get(rated, k, nothing)
                v isa Real && isfinite(v) && v > 0 || continue
                at_bus = get!(sides, bus, valtype(sides)())
                lo, hi = get(at_bus, minmax(x, y), (Inf, 0.0))
                at_bus[minmax(x, y)] = (min(lo, v), max(hi, v))
            elseif isphase(bus, x) && isreturn(bus, y)
                push!(ends[1], (bus, x))
            elseif isreturn(bus, x) && isphase(bus, y)
                push!(ends[2], (bus, y))
            end
        end
        core = get!(cores, key, (Node[], Node[]))
        append!(core[1], ends[flip ? 2 : 1]); append!(core[2], ends[flip ? 1 : 2])
        if length(ports) == 2 && across == 2 && ports[1][1] != ports[2][1]
            push!(get!(banks, (ports[1][1], ports[2][1]), valtype(banks)()),
                  (String.(ports[1][2]), String.(ports[2][2]), _winding_ratio(rated)))
        end
    end

    legs = Set{Set{Node}}()
    leg!(a, b) = push!(legs, Set((_ds_find!(copper, a), _ds_find!(copper, b))))
    for (plus, minus) in values(cores)
        for same in (plus, minus), other in same
            _ds_union!(nodes, first(same), other)
        end
        at_bus = Dict{String,Vector{Node}}()
        foreach(node -> push!(get!(at_bus, node[1], Node[]), node), minus)
        for a in unique(plus), b in unique(get(at_bus, a[1], Node[]))
            leg!(a, b)
        end
    end
    in_phase = _DisjointSets{Node}(copy(nodes.parent))
    # Phase-to-phase units between the same two buses reproduce the primary
    # triangle on the secondary when they carry three conductors across one to
    # one at one ratio: two units (open delta) or three (closed delta).
    for ((from, to), members) in banks
        forward = Dict{String,String}()
        consistent = all(members) do (tf, tt, _)
            all(get!(forward, a, b) == b for (a, b) in zip(tf, tt))
        end
        consistent && length(forward) == 3 && allunique(values(forward)) || continue
        any(m -> m[3] === nothing, members) && continue
        lo, hi = extrema(m[3] for m in members)
        isapprox(lo, hi; rtol=_BANK_RATIO_RTOL) || continue
        foreach(((a, b),) -> _ds_union!(nodes, (from, a), (to, b)), forward)
    end

    # Witnesses, on the joined nodes.
    witnesses = Dict{Node,Dict{Tuple{String,String},Float64}}()
    opposed = Dict{Node,Dict{Tuple{String,String},Float64}}()
    function witness!(kind, id, node, angle; about=witnesses, sets=nodes)
        seen = get!(about, _ds_find!(sets, node), Dict{Tuple{String,String},Float64}())
        get!(seen, (kind, id), Float64(angle))
    end
    function opposed!(kind, id, one, two)
        witness!(kind, id, one, 0.0; about=opposed, sets=in_phase)
        witness!(kind, id, two, pi; about=opposed, sets=in_phase)
    end
    triangle!(kind, id, bus, terminals) =
        foreach((t, a) -> witness!(kind, id, (bus, String(t)), a), terminals, (0.0, -2pi/3, 2pi/3))
    for (_, vs) in _wv_records(net, "voltage_source")
        tm = get(vs, "terminal_map", nothing); va = get(vs, "v_angle", nothing)
        vm = get(vs, "v_magnitude", nothing)
        _wv_strings(tm) && va isa AbstractVector && vm isa AbstractVector || continue
        bus = string(get(vs, "bus", ""))
        for (t, m, a) in zip(tm, vm, va)
            isphase(bus, t) && m isa Real && m > 0 && a isa Real && isfinite(a) || continue
            witness!("voltage_source", "", (bus, String(t)), a)
        end
    end
    for (subtype, id, ports) in units, (k, (bus, tm)) in enumerate(ports)
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        _wv_strings(tm) || continue
        if subtype == "center_tap" && k == 2
            length(tm) == 3 && tm[1] != tm[3] || continue
            one, two = (bus, String(tm[1])), (bus, String(tm[3]))
            opposed!("$subtype/$k", id, one, two)
            leg!(one, two)
        elseif subtype in ("wye_delta", "delta_wye", "n_winding")
            phases = [String(t) for t in tm if isphase(bus, t)]
            length(tm) >= 3 && length(phases) == 3 && triangle!("$subtype/$k", id, bus, phases)
        end
    end
    for (key, (plus, minus)) in cores
        (isempty(plus) || isempty(minus)) && continue
        opposed!("core", string(key), first(plus), first(minus))
    end
    for (bus, at_bus) in sides
        length(at_bus) >= 3 || continue
        terminals = sort!(unique!([t for pair in keys(at_bus) for t in pair]))
        for (i, a) in enumerate(terminals), j in i+1:length(terminals), c in terminals[j+1:end]
            b = terminals[j]
            all(haskey(at_bus, pair) for pair in ((a, b), (b, c), (a, c))) || continue
            lo = minimum(at_bus[p][1] for p in ((a, b), (b, c), (a, c)))
            hi = maximum(at_bus[p][2] for p in ((a, b), (b, c), (a, c)))
            isapprox(lo, hi; rtol=_BANK_RATIO_RTOL) && triangle!("triangle", "$bus/$a/$b/$c", bus, (a, b, c))
        end
    end
    evidence = _PairEvidence(copper, nodes, witnesses, in_phase, opposed, midpoints, legs, Set{Node}())
    for pair in legs
        :three_phase in _witnessed_geometries(evidence, pair...) && union!(evidence.high_leg, pair)
    end
    return evidence
end

# Midpoints of coils in series. A conductor is one when exactly two coil ends and
# nothing else but shunts reach it, one coil goes on to a phase and the other to
# the neutral or earth, their units connect the same buses, and no other coil of
# units between those buses ends at that phase. These conditions tell a zig-zag
# leg from the corner of a delta (both coils go on to phases), from a conductor
# between two transformers in cascade (the units connect different buses), and
# from a leg of a closed high-leg delta (two coils end at the high leg).
function _coil_midpoints(ctx, units)
    Node = Tuple{String,String}
    net = ctx.net
    far_ends = Dict{Node,Vector{Tuple{String,Set{String}}}}(); other = Set{Node}()
    for (_, _, ports) in units
        buses = Set{String}(first.(ports))
        for (bus, tm) in ports
            _wv_strings(tm) || continue
            if length(tm) == 2
                for (t, far) in ((tm[1], tm[2]), (tm[2], tm[1]))
                    push!(get!(far_ends, (bus, String(t)), Tuple{String,Set{String}}[]), (String(far), buses))
                end
            else
                foreach(t -> push!(other, (bus, String(t))), tm)
            end
        end
    end
    touch!(bus, tm) = _wv_strings(tm) && foreach(t -> push!(other, (string(bus), String(t))), tm)
    for family in ("load", "generator", "voltage_source", "ibr", "capacitor"),
        (_, c) in _wv_records(net, family)
        touch!(get(c, "bus", ""), get(c, "terminal_map", nothing))
    end
    for family in ("line", "switch"), (_, c) in _wv_records(net, family)
        touch!(get(c, "bus_from", ""), get(c, "terminal_map_from", nothing))
        touch!(get(c, "bus_to", ""), get(c, "terminal_map_to", nothing))
    end
    function in_series(bus, far)
        length(far) == 2 && far[1][2] == far[2][2] || return false
        roles = [_wv_role(ctx, bus, t) for (t, _) in far]
        Set(roles) == Set((:phase, :return)) || return false
        outer, buses = far[findfirst(==(:phase), roles)]
        return count(coil -> coil[2] == buses, far_ends[(bus, outer)]) == 1
    end
    Set{Node}(node for (node, far) in far_ends
              if _wv_role(ctx, node...) === :phase && in_series(node[1], far) && !(node in other))
end

function _evidence(ctx::_WindingContext)::_PairEvidence
    ctx.evidence[] === nothing && (ctx.evidence[] = _PairEvidence(ctx))
    return ctx.evidence[]
end

# Every geometry that a common witness of two conductors gives them.
function _witnessed_geometries(evidence::_PairEvidence, one, two)
    found = Set{Symbol}()
    for (sets, seen) in ((evidence.nodes, evidence.witnesses), (evidence.in_phase, evidence.opposed))
        a, b = (get(seen, _ds_find!(sets, node), nothing) for node in (one, two))
        (a === nothing || b === nothing) && continue
        for (device, angle) in a
            haskey(b, device) || continue
            apart = abs(rem2pi(angle - b[device], RoundNearest)) * 180 / pi
            push!(found, abs(apart - 120) <= _PHASE_PAIR_ANGLE_TOL_DEG ? :three_phase :
                         abs(apart - 180) <= _PHASE_PAIR_ANGLE_TOL_DEG ? :split_phase : :other)
        end
    end
    return found
end

_center_tapped(evidence::_PairEvidence, bus, t1, t2) =
    Set(_ds_find!(evidence.copper, (String(bus), String(t))) for t in (t1, t2)) in evidence.legs

# Nominal geometry of two conductors of one bus: `:split_phase`, `:three_phase`,
# `:high_leg` (a side of a triangle whose reference is a center tap), or
# `nothing` when no witness, or only conflicting ones, establishes it.
function _pair_geometry(evidence::_PairEvidence, bus, t1, t2)
    _center_tapped(evidence, bus, t1, t2) && return :split_phase
    one, two = (String(bus), String(t1)), (String(bus), String(t2))
    found = _witnessed_geometries(evidence, one, two)
    found == Set((:split_phase,)) && return :split_phase
    found == Set((:three_phase,)) || return nothing
    return any(n -> _ds_find!(evidence.copper, n) in evidence.high_leg, (one, two)) ?
        :high_leg : :three_phase
end

"""
    _coil_factor(ctx, bus, terminal_map) -> (; k, basis, assumed)

Factor `k` between the voltage of a two-terminal coil and the per-conductor
nominal of its bus (coil = `k` × nominal; see the header of this file).

`assumed` is `true` when the case does not determine `k`. The value is then a
stated convention, and `basis` says what is missing:

- `:phase_pair_unknown_angle`: two phases whose angle the evidence does not reach,
  read as a three-phase pair (√3). The trace does not compute phasors, so this
  includes the secondary of an open-wye/open-delta bank, and pairs of conductors
  that three phase-to-phase primaries feed;
- `:series_midpoint`: one end is the midpoint of two coils in series, as in a
  zig-zag leg, whose resultant depends on both coils (1);
- `:unresolved_roles`: a terminal without a single resolved role (1).

A map that does not describe a two-terminal coil gives 1 without the mark; the
terminal-map checks report it.
"""
function _coil_factor(ctx::_WindingContext, bus, tm)::_WindingFactor
    _wv_strings(tm) && length(tm) == 2 && tm[1] != tm[2] ||
        return _known_factor(1, :not_a_coil)
    roles = (_wv_role(ctx, bus, tm[1]), _wv_role(ctx, bus, tm[2]))
    :unresolved in roles && return _assumed_factor(1, :unresolved_roles)
    evidence = _evidence(ctx)
    # A midpoint carries a phase role but is no supply conductor: check it first.
    any(((t, role),) -> role === :phase && (String(bus), String(t)) in evidence.midpoints,
        zip(tm, roles)) && return _assumed_factor(1, :series_midpoint)
    if :return in roles
        t = roles[1] === :phase ? tm[1] : tm[2]
        return _on_high_conductor(ctx, evidence, bus, t) ?
            _known_factor(sqrt(3.0), :high_conductor_to_reference) : _known_factor(1, :phase_to_reference)
    end
    geometry = _pair_geometry(evidence, bus, tm[1], tm[2])
    geometry === :three_phase && return _known_factor(sqrt(3.0), :three_phase_pair)
    geometry === :split_phase && return _known_factor(2, :split_phase_pair)
    geometry === :high_leg && return _known_factor(2, :high_leg_pair)
    # With one end held at earth, the other end's voltage to earth is the coil's.
    record = get(get(ctx.net, "bus", Dict()), bus, nothing)
    grounded = record isa AbstractDict ? get(record, "perfectly_grounded_terminals", nothing) : nothing
    grounded isa AbstractVector && count(in(grounded), tm) == 1 &&
        return _known_factor(1, :phase_to_grounded_terminal)
    return _assumed_factor(sqrt(3.0), :phase_pair_unknown_angle)
end

# Whether terminal `t` is the high conductor of a high-leg delta: the corner of
# the triangle opposite the center tap, at √3 times the leg voltage.
function _on_high_conductor(ctx::_WindingContext, evidence::_PairEvidence, bus, t)
    isempty(evidence.high_leg) && return false
    on_leg(x) = _ds_find!(evidence.copper, (String(bus), String(x))) in evidence.high_leg
    record = get(get(ctx.net, "bus", Dict()), bus, nothing)
    names = record isa AbstractDict ? get(record, "terminal_names", nothing) : nothing
    _wv_strings(names) && !on_leg(t) || return false
    return any(x -> on_leg(x) &&
        :three_phase in _witnessed_geometries(evidence, (String(bus), String(t)), (String(bus), String(x))), names)
end

# A three-terminal delta winding: 2 on a high-leg delta, √3 otherwise.
function _delta_factor(ctx::_WindingContext, bus, tm)::_WindingFactor
    balanced = _known_factor(sqrt(3.0), :delta_winding)
    _wv_strings(tm) || return balanced
    evidence = _evidence(ctx)
    isempty(evidence.legs) && return balanced
    return any(_center_tapped(evidence, bus, tm[i], tm[j]) for i in eachindex(tm) for j in 1:i-1) ?
        _known_factor(2, :high_leg_delta) : balanced
end

"""
    _winding_factors(ctx, subtype, transformer) -> Vector

One [`_coil_factor`](@ref) result per winding, in winding order (`[from, to]`
for the two-bus subtypes).
"""
function _winding_factors(ctx::_WindingContext, subtype, t)::Vector{_WindingFactor}
    if subtype == "n_winding"
        return _WindingFactor[
            length(w.terminal_map) == 2 ? _coil_factor(ctx, w.bus, w.terminal_map) :
            w.connection == "DELTA" ? _delta_factor(ctx, w.bus, w.terminal_map) : _known_factor(1, :wye_winding)
            for w in _nw_windings(t)]
    end
    coil(side) = _coil_factor(ctx, string(get(t, "bus_$side", "")),
                              get(t, "terminal_map_$side", nothing))
    subtype == "single_phase" && return [coil("from"), coil("to")]
    subtype == "center_tap" && return [coil("from"), _known_factor(1, :center_tap_leg)]
    if subtype in ("wye_delta", "delta_wye")
        factors = fill(_known_factor(sqrt(3.0), :phase_to_phase_rating), 2)
        k, side = subtype == "delta_wye" ? (1, "from") : (2, "to")
        factors[k] = _delta_factor(ctx, string(get(t, "bus_$side", "")), get(t, "terminal_map_$side", nothing))
        return factors
    end
    return fill(_known_factor(1, :galvanic), 2)
end

# The winding an `n_winding` unit's other windings are compared with: the first
# one whose factor is determined, so that an assumption about one winding does
# not enter the ratio of two others.
_reference_winding(factors) = something(findfirst(f -> !f.assumed, factors), 1)

# Every factor the wiring of an undetermined winding could have: a grounded
# corner (1), a three-phase pair (√3), a split-phase pair (2), and, for a coil
# in series with another, the zig-zag resultant (1/√3).
_possible_factors(f::_WindingFactor) =
    f.assumed ? (1 / sqrt(3.0), 1.0, sqrt(3.0), 2.0) : (f.k,)

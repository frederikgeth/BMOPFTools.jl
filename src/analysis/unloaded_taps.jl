# analysis/unloaded_taps.jl
#
# Free taps on transformers that feed nothing. Shared by the Finding
# `I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS` and by pass 12 of `fix_case`.

const _TAP_KEYS = ("tap", "tap_min", "tap_max")
const _TAP_RATIO_KEYS = ("tap_ratio", "tap_ratio_min", "tap_ratio_max")
_tap_keys(subtype) = subtype in ("single_phase_autotransformer", "open_delta_regulator") ? _TAP_RATIO_KEYS :
    subtype in ("single_phase", "center_tap", "wye_delta", "delta_wye") ? _TAP_KEYS : nothing

"""
    _free_taps(subtype, t) -> Vector{NamedTuple}

The taps of one transformer record that the OPF optimizes: `regulator` (1 or 2
for an open-delta regulator, otherwise `nothing`), `lo`, `hi`, the `stored` tap,
and whether the record `declared` one; without it the OPF reads 1. Empty for a record with invalid bounds, which the OPF build refuses.
"""
function _free_taps(subtype::AbstractString, t)
    out = NamedTuple{(:regulator, :lo, :hi, :stored, :declared),
                     Tuple{Union{Nothing,Int},Float64,Float64,Any,Bool}}[]
    names = _tap_keys(subtype)
    names === nothing && return out
    key, lo_key, hi_key = names
    haskey(t, lo_key) && haskey(t, hi_key) && isempty(_xfmr_tap_bound_issues(subtype, t)) || return out
    regulators = subtype == "open_delta_regulator" ? (1, 2) : (nothing,)
    for reg in regulators
        k = something(reg, 1)
        lo = _odr_entry(t[lo_key], k, nothing); hi = _odr_entry(t[hi_key], k, nothing)
        lo isa Real && hi isa Real && lo < hi || continue
        push!(out, (regulator=reg, lo=Float64(lo), hi=Float64(hi),
                    stored=_odr_entry(get(t, key, nothing), k, 1.0),
                    declared=_odr_entry(get(t, key, nothing), k, nothing) !== nothing))
    end
    out
end

const _DOWNSTREAM_BUS_WITNESSES = 10

# Largest tap-dependent part of the no-load power behind a transformer, as a
# share of its rating, at which the tap is taken to have no purpose. Over a range
# of 0.9 to 1.1, where V² changes by 41 %, 1 % of the rating stands for a no-load
# power of 2.5 % of the rating. That is above the no-load current of a common
# distribution transformer (about 1 %) and well below a capacitor bank, a heater
# or the charging of kilometers of medium-voltage cable behind the same unit.
const _UNLOADED_TAP_POWER_SHARE = 0.01
# Two powers, or a current and its limit, are equal within this. It only absorbs
# the rounding of sums and squares, so that "at most" holds at the limit itself.
const _NO_LOAD_EQUAL_RTOL = 1e-9
_is_above(x, limit) = !(x <= limit || isapprox(x, limit; rtol=_NO_LOAD_EQUAL_RTOL))

# How many times an impedance counts in the voltage change along a branch: the current
# goes out through one conductor and returns through another. It also covers a voltage
# between two phases, each with a drop of its own.
const _NO_LOAD_PATHS = 2

# Bound on the voltage change along a line per ampere (ohm). The voltage between
# conductors i and j changes by Σₖ (Zᵢₖ - Zⱼₖ)·Iₖ. At one ampere out and one back, through
# any two conductors p and n, that is at most Σ |Zᵢₖ| + |Zⱼₖ| over k = p, n, whatever the
# signs of the mutual impedances are. For i = p and j = n it is |Zᵢᵢ| + |Zⱼⱼ| + 2·|Zᵢⱼ|.
# Conductors that are separate lines have no mutual, and count as `_NO_LOAD_PATHS`.
function _line_z_bound(l, linecodes)
    Z, _ = _line_z_complex(l, linecodes)
    Z === nothing && return NaN
    _loop_z_bound(abs.(Z))
end
function _loop_z_bound(A)
    all(isfinite, A) || return Inf
    bound = _NO_LOAD_PATHS * maximum(A; init=0.0)
    n = size(A, 1)
    for i in 1:n, j in i+1:n
        first_k = second_k = 0.0          # the two largest over k
        for k in 1:n
            x = A[i, k] + A[j, k]
            x > first_k ? ((first_k, second_k) = (x, first_k)) : (second_k = max(second_k, x))
        end
        bound = max(bound, first_k + second_k)
    end
    bound
end

# Bound on the relative voltage change in a transformer per VA behind it. A coil
# carries at most that power over the voltage of one phase, and `volts(bus)` is the
# voltage of one phase. All impedances count by their magnitude, so negative entries of
# the matrix of an n-winding unit cannot cancel others. An impedance from a neutral to
# earth carries the current that returns through earth.
function _transformer_z_bound(subtype, t, volts)
    if subtype in WINDING_LIST_SUBTYPES
        return _NO_LOAD_PATHS * sum(abs, _nw_zb_matrix(t)) / volts(String(_nw_windings(t)[1].bus))^2
    end
    z_to = subtype == "center_tap" ? maximum(abs, _center_tap_leg_ohms(t)) : abs(_xfmr_series_ohms(t, "to"))
    to_earth(side) = (y = _xfmr_neutral_grounding(t, side); y isa Complex ? abs(inv(y)) : 0.0)
    _NO_LOAD_PATHS * ((abs(_xfmr_series_ohms(t, "from")) + to_earth("from")) / volts(t["bus_from"])^2 +
                      (z_to + to_earth("to")) / volts(t["bus_to"])^2)
end

# Every (component, record, keys) whose buses decide what is behind a unit.
function _bus_references(net)
    out = Tuple{String,Any,Any}[]
    records(tables, kind) = (d = get(tables, kind, nothing); d isa AbstractDict ? d : ())
    for (kinds, names) in ((("line", "switch"), ("bus_from", "bus_to")),
                           (("load", "generator", "ibr", "shunt", "capacitor", "voltage_source"), ("bus",)))
        for kind in kinds, (id, r) in records(net, kind); push!(out, ("$kind '$id'", r, names)); end
    end
    for s in TRANSFORMER_SUBTYPES, (id, t) in records(net["transformer"], s)
        what = "transformer '$id'"
        if s in WINDING_LIST_SUBTYPES
            ws = t isa AbstractDict ? get(t, "windings", nothing) : nothing
            ws isa AbstractVector && length(ws) >= 2 ? foreach(w -> push!(out, (what, w, ("bus",))), ws) :
                push!(out, (what, nothing, ()))
        else
            push!(out, (what, t, ("bus_from", "bus_to")))
        end
    end
    out
end

# The first component whose bus is not declared or cannot be read, or `nothing`. What it
# connects may belong behind any unit, so the customers behind none can be counted.
function _dangling_component(net, buses)
    bad = String[what for (what, r, names) in _bus_references(net)
                 if !(r isa AbstractDict) || any(names) do key
                     b = get(r, key, nothing)
                     !(b isa AbstractString && get(buses, b, nothing) isa AbstractDict)
                 end]
    isempty(bad) ? nothing : minimum(bad)
end

# Power that the admittance matrix `Y` (S) on terminals `tm` draws when each
# phase of the bus has `volts` to earth and the neutral has none: active power
# (W), and the sum of the magnitudes of the powers of its elements (VA), so that
# a capacitor does not hide a reactor. Element (i, j) is the off-diagonal entry
# between two terminals, element i the rest of row i, to earth. Two phases are
# √3 apart on a bus with three of them, and otherwise counted as opposite. On the
# secondary of a four-wire delta `is_high` marks the high leg, which has √3·`volts`
# to the neutral; there every two phases are 2·`volts` apart.
function _no_load_draw(tm, Y, is_return, volts, n_phase, is_high=_ -> false)
    size(Y, 1) == size(Y, 2) <= length(tm) && all(isfinite, Y) ||
        throw(ArgumentError("admittance matrix does not fit its terminal map"))
    n = size(Y, 1); returns = [is_return(t) for t in tm[1:n]]
    to_earth = [is_high(t) ? 3volts^2 : volts^2 for t in tm[1:n]]
    between = (n_phase >= 3 ? 3.0 : 4.0) * volts^2
    watts = va = 0.0
    add!(y, v2) = (watts += real(y) * v2; va += abs(y) * v2)
    for i in 1:n
        returns[i] || add!(sum(@view Y[i, :]), to_earth[i])
        for j in i+1:n
            returns[i] && returns[j] && continue
            add!(-(Y[i, j] + Y[j, i]) / 2, returns[i] ? to_earth[j] : returns[j] ? to_earth[i] : between)
        end
    end
    (watts, va)
end

# Excitation that a transformer record holds itself, as `(bus, watts, va)` for
# one volt of the bus per phase: `g/b_no_load` on winding 2, or a `no_load_shunt`
# that has not been turned into a shunt record. Empty when there is none.
function _own_excitation(subtype, t)
    explicit = get(t, "no_load_shunt", nothing)
    winding, g, b = explicit isa AbstractDict ?
        (get(explicit, "winding", nothing), get(explicit, "g", nothing), get(explicit, "b", nothing)) :
        (2, get(t, "g_no_load", nothing), get(t, "b_no_load", nothing))
    g === nothing && b === nothing && return nothing
    y = complex(Float64(something(g, 0)), Float64(something(b, 0)))
    iszero(y) && return nothing
    if subtype in WINDING_LIST_SUBTYPES
        w = _nw_windings(t)[winding]; coils = length(first(_nw_phase_terminals(w.terminal_map)))
        return (String(w.bus), y * coils * (w.connection == "DELTA" ? 3 : 1))
    end
    three = subtype in ("wye_delta", "delta_wye")
    delta = (subtype == "wye_delta") == (winding == 2) && three || subtype == "open_delta_regulator"
    # The legacy fields are the total of the unit, the explicit record is per coil.
    coils = subtype == "open_delta_regulator" ? 2 : three && explicit !== nothing ? 3 : 1
    (string(t[winding == 1 ? "bus_from" : "bus_to"]), y * coils * (delta ? 3 : 1))
end

"""
    _source_setpoint_range(net) -> (lowest, highest)

Phase set-points of the voltage sources over their nominal voltage.
"""
function _source_setpoint_range(net)
    ratios = Float64[]
    for s in _source_nominals(net)
        s.nominal > 0 || continue
        for v in net["voltage_source"][s.source]["v_magnitude"]
            isfinite(v) && !iszero(v) && push!(ratios, abs(v) / s.nominal)
        end
    end
    isempty(ratios) ? (1.0, 1.0) : extrema(ratios)
end

# The taps at which pass 12 of `fix_case` would hold a unit, one per regulator:
# the stored tap, or the nearest value in the range.
function _target_taps(subtype, t)
    values = _held_taps(subtype, t)
    for x in _free_taps(subtype, t)
        values[something(x.regulator, 1)] =
            clamp(_tap_value_is_valid(x.stored) ? Float64(x.stored) : 1.0, x.lo, x.hi)
    end
    values
end

"""
    _unloaded_free_taps(net) -> Vector{NamedTuple}

The transformers with a free tap behind which there is no load, generator or IBR,
also not beyond further transformers, in the order of subtype and id. The units of a
bank of single-phase units or regulators (`_transformer_bank_units`) are judged
together and have the same `node`.

A unit whose downstream side cannot be told, because another path runs beside it, is
listed only when nothing beyond both paths is a customer either. With one, as behind
two regulators beside a phase that passes through, the unit serves it together with
the other path.

`reason` is `nothing` for a unit whose tap has no purpose. Otherwise it says why
the tap is left alone:

- the downstream side cannot be told (`_transformer_downstream` gives a reason),
  as when the secondary is tied to another supply;
- the power behind the unit cannot be estimated;
- the tap decides more than `_UNLOADED_TAP_POWER_SHARE` of the rating.

The power estimate sums, over all buses downstream, what shunts, capacitors, the
shunt admittance of lines and the excitation of transformers draw without load
(`_no_load_draw`). The voltage of a bus is its nominal level, times the set-point
of the sources over their nominal, over the taps between the source and the bus: a
fixed tap at its value, the tap of a unit listed here at `held`, and any other free
tap at nominal, because the solve chooses it. `no_load_w` and `no_load_va` are at
those voltages, and `tap_dependent_va` is the change of `no_load_va` over the range
of the tap. Voltage drops and rises in series impedances are left out of these.

The comparison with limits includes them as a bound. With `ε` the sum, along the path
from the source to a bus, of the impedance of the loop out and back (`_line_z_bound`,
`_transformer_z_bound`) times the no-load power over V², voltages change by a factor of
at most `m = 1/(1 - ε)`: the current through each impedance is itself at most `m` times
its nominal value. Currents grow by `m`, powers by `m²`. Upstream of the unit only its
own no-load power is counted, not that of others there.

In a case with a record that cannot be read, or that names a bus which is not declared,
no unit is judged, and each has a `reason`; the integrity checks report the record.

- `held`: the taps at which `fix_case` would hold the unit (`_target_taps`);
- `buses` are those of the transformer, `downstream` all buses behind it, in
  alphabetical order;
- `n_shunts`: the shunts and capacitors that draw power at those voltages;
- `rating`: the rating of the unit, or the sum of its bank, in VA;
- `limit`: a voltage limit downstream that may not hold at `held`, or a rating or
  current limit of the unit or of a branch downstream that the no-load power may
  exceed, or `nothing`. Limits behind a further free tap belong to that unit. The
  estimate does not know the phases, so one conductor, and one coil of each unit of
  a bank, is taken to carry all of the power behind it. That errs on the high side,
  by up to the number of phases.

Linear in the size of the network.
"""
function _unloaded_free_taps(net::Dict{String,Any})
    try
        _judge_free_taps(net)
    catch err
        err isa _MALFORMED_RECORD_ERRORS || rethrow()
        # A case with a table or record of the wrong type. The checks of the schema say
        # which; here no unit can be judged, and none is held or named. The reason goes to
        # the results of `analyze` and to the manifest of `fix_case`.
        xfmr = net["transformer"]
        units = sort!([(String(s), string(id)) for s in TRANSFORMER_SUBTYPES if get(xfmr, s, nothing) isa AbstractDict
                       for (id, t) in xfmr[s] if t isa AbstractDict && !isempty(_free_taps(s, t))])
        _FreeTapUnit[_unjudged(s, id, -k, xfmr[s][id], String[], "the case has a record that cannot be read ($(nameof(typeof(err))))")
                     for (k, (s, id)) in enumerate(units)]
    end
end

# What a table, record or field of the wrong type raises. A missing field of a value is a
# `FieldError` from Julia 1.12, and an `ErrorException` before.
const _MALFORMED_RECORD_ERRORS = Union{MethodError,TypeError,ArgumentError,BoundsError,KeyError,
    InexactError,DomainError,DimensionMismatch,ErrorException,
    (isdefined(Core, :FieldError) ? (getfield(Core, :FieldError),) : ())...}

const _FreeTapUnit = @NamedTuple{subtype::String, id::String, node::Int, taps::Vector, held::Vector{Float64},
    sides::Vector{String}, buses::Vector{String}, downstream::Vector{String},
    n_shunts::Int, no_load_w::Float64, no_load_va::Float64,
    tap_dependent_va::Float64, rating::Union{Nothing,Float64},
    reason::Union{Nothing,String}, limit::Union{Nothing,String}}

_unjudged(subtype, id, node, t, buses, reason) = (; subtype, id, node, taps=_free_taps(subtype, t),
    held=_target_taps(subtype, t), sides=String[], buses, downstream=String[], n_shunts=0,
    no_load_w=NaN, no_load_va=NaN, tap_dependent_va=NaN, rating=nothing, reason, limit=nothing)

function _judge_free_taps(net::Dict{String,Any})
    out = _FreeTapUnit[]
    xfmr = get(net, "transformer", nothing)
    xfmr isa AbstractDict || return out
    ix = top = nothing; found = []
    for s in TRANSFORMER_SUBTYPES
        sub = get(xfmr, s, nothing)
        for (id, t) in (sub isa AbstractDict ? sub : ())
            t isa AbstractDict || continue
            taps = _free_taps(s, t)
            isempty(taps) && continue
            ix === nothing && (ix = _transformer_bank_downstream_index(net))
            down = _transformer_downstream(ix, s, string(id))
            node = ix.units[(s, string(id))][1]
            top === nothing && (top = _block_tops(ix))
            something(down.n_customers, ix.n_customers[top[node]]) == 0 || continue
            push!(found, (; subtype=String(s), id=string(id), t, taps, down, node))
        end
    end
    isempty(found) && return out
    sort!(found; by = u -> (u.subtype, u.id))

    buses = get(net, "bus", nothing)
    buses isa AbstractDict || (buses = Dict{String,Any}())
    dangling = _dangling_component(net, buses)
    if dangling !== nothing
        why = "$dangling has a bus that is missing or not declared, so what is behind this unit cannot be told"
        return _FreeTapUnit[_unjudged(u.subtype, u.id, u.node, u.t, u.down.buses, why) for u in found]
    end
    roles = _index_roles(net)
    level_of = try              # without levels no power can be estimated
        voltage_level_analysis(net, Finding[])["bus_voltage_map"]
    catch err
        err isa InterruptException && rethrow()
        Dict{String,Float64}()
    end
    record(key) = xfmr[key[1]][key[2]]
    members = Dict{Int,Vector{Tuple{String,String}}}()
    for (key, (node, _)) in ix.units
        push!(get!(() -> Tuple{String,String}[], members, node), key)
    end
    foreach(sort!, values(members))
    listed = Set(u.node for u in found if u.down.reason === nothing)
    is_free(key) = !isempty(_free_taps(key[1], record(key)))

    # Voltage of each node over its nominal, lowest and highest, along the search
    # tree. A transformer node carries the voltage of the side it is entered from.
    side_of(key, bus_node) = first(name for (name, _, b) in ix.units[key][2] if b == bus_node)
    factor = fill(_source_setpoint_range(net), length(ix.order))
    for v in ix.order
        p = ix.parent[v]
        p == 0 && continue
        factor[v] = factor[p]
        haskey(members, p) || continue
        key = first(members[p])
        is_free(key) && !(p in listed) && continue
        gain = _downstream_tap_factors(key[1], record(key), _target_taps(key[1], record(key)), side_of(key, v))
        factor[v] = factor[p] .* gain
    end

    # What draws power without load, per node, and what cannot be estimated.
    n = length(ix.order)
    watts = zeros(n); va = zeros(n); n_shunts = zeros(Int, n); unknown = zeros(Int, n)
    phases(bus) = count(t -> !_is_return(t, bus), _terminal_list(get(bus, "terminal_names", nothing)))
    _is_return(t, bus) = roles isa TerminalRoles && _is_bus_return(t, roles, bus)
    function draw!(bus, power)
        v = get(ix.node_of, bus, 0)
        v == 0 && return (0.0, 0.0)
        at = ix.pre[v]
        w, s = try
            power(get(buses, bus, Dict{String,Any}()))
        catch err
            err isa InterruptException && rethrow()
            (NaN, NaN)
        end
        iszero(s) && return (w, s)
        volts = get(level_of, bus, NaN) * factor[v][2]
        w *= volts^2; s *= volts^2
        isfinite(w) && isfinite(s) ? (watts[at] += w; va[at] += s) : (unknown[at] += 1)
        (w, s)
    end
    # Conductors of a high leg, followed through lines and closed switches. The angle
    # of the bank need not be established: an estimate that is too high is safe.
    high_leg = Set{Tuple{String,String}}()
    banks = _high_leg_banks(net); conductor = isempty(banks) ? identity : first(_conductor_groups(net))
    for b in banks, t in b.high; push!(high_leg, conductor((b.bus_to, t))); end
    is_high(bus, t) = !isempty(high_leg) && conductor((bus, t)) in high_leg
    function at_one_volt(bus, tm, Y)
        rec -> begin
            high = !isempty(high_leg) && any(t -> is_high(bus, t), _terminal_list(get(rec, "terminal_names", nothing)))
            _no_load_draw(tm, Y, t -> _is_return(t, rec), 1.0, high ? 2 : phases(rec), t -> is_high(bus, t))
        end
    end
    entries(family) = ((id, d) for (id, d) in something(get(net, family, nothing), ())
                       if d isa AbstractDict && get(d, "bus", nothing) isa AbstractString)
    for (_, d) in entries("shunt")
        _, s = draw!(d["bus"], rec -> begin
            tm = _terminal_list(d["terminal_map"])
            block(prefix) = (M = _pattern_keys_to_matrix(d, prefix);
                             M === nothing ? zeros(length(tm), length(tm)) : _fitting_block(M, length(tm)))
            at_one_volt(d["bus"], tm, complex.(block("G_"), block("B_")))(rec)
        end)
        v = get(ix.node_of, d["bus"], 0)
        v == 0 || iszero(s) || (n_shunts[ix.pre[v]] += 1)
    end
    neutrals = _cap_neutral_labels(net)
    for (id, d) in entries("capacitor")
        _, s = draw!(d["bus"], rec -> begin
            tm, B = _cap_bmatrix(d; neutral_labels=neutrals, name=id)
            at_one_volt(d["bus"], tm, complex.(0.0, B))(rec)
        end)
        v = get(ix.node_of, d["bus"], 0)
        v == 0 || iszero(s) || (n_shunts[ix.pre[v]] += 1)
    end
    linecodes = something(get(net, "linecode", nothing), Dict{String,Any}())
    ends = Dict{Tuple{String,String},Float64}()          # charging of a line at one of its buses
    for (id, l) in something(get(net, "line", nothing), ())
        l isa AbstractDict || continue
        halves = try
            _line_shunt_complex(l, linecodes)
        catch err
            err isa InterruptException && rethrow()
            (fill(complex(NaN), 1, 1), nothing)
        end
        for (Y, bus_key, map_key) in zip(halves, ("bus_from", "bus_to"), ("terminal_map_from", "terminal_map_to"))
            Y === nothing && continue
            bus = get(l, bus_key, nothing)
            bus isa AbstractString || continue
            _, s = draw!(bus, rec -> at_one_volt(bus, _terminal_list(l[map_key]), Y)(rec))
            ends[(string(id), bus_key)] = s
        end
    end
    for key in keys(ix.units)
        own = try
            _own_excitation(key[1], record(key))
        catch err
            err isa InterruptException && rethrow()
            (last(_transformer_sides(key[1], record(key)))[2], complex(NaN))
        end
        own === nothing || draw!(own[1], _ -> (real(own[2]), abs(own[2])))
    end
    totals = map(x -> cumsum(x), (; watts, va, n_shunts, unknown))
    within(sums, parts) = sum(v -> sums[ix.last[v]] - get(sums, ix.pre[v] - 1, zero(eltype(sums))), parts)
    name_of = Dict(v => b for (b, v) in ix.node_of)

    # Ratings and current limits of the branches, by the node at the far end, with the
    # no-load power or current to compare them with. All of the power beyond a loop
    # counts for each branch in the loop. `value` is at nominal voltages; `power`
    # says whether it grows with the square of the voltage. `over` is the limit in the
    # terms of `value`, and `text` words the problem for a value.
    Check = @NamedTuple{value::Float64, power::Bool, over::Any, text::Function}
    checks = Dict{Int,Vector{Check}}()
    check!(v, value, power, over, text) = push!(get!(() -> Check[], checks, v), (; value, power, over, text))
    behind_node(v) = within(totals.va, (top[v],))
    phase_volts(bus, v=ix.node_of[bus]) = get(level_of, bus, NaN) * factor[v][1]
    function check_current!(v, what, limits, s, volts)
        iszero(s) && return
        for x in limits
            check!(v, s / volts, false, x, amps -> "$what has a current limit that the no-load current " *
                "behind it, up to $(round(amps; sigdigits=3)) A, may exceed")
        end
    end
    z_step = zeros(n)          # relative voltage change per VA behind the node, from its parent
    function impedance!(v, step)
        z = try
            step()
        catch err
            err isa InterruptException && rethrow()
            Inf
        end
        z_step[v] = max(z_step[v], isfinite(z) ? z : Inf)
    end
    listed_limits(v) = v isa AbstractVector ? collect(Any, v) : v === nothing ? Any[] : Any[v]
    for kind in ("line", "switch"), (id, br) in something(get(net, kind, nothing), ())
        br isa AbstractDict || continue
        kind == "switch" && _ybus_switch_is_open(id, br) && continue
        _bus_neutral_only_branch(br, roles, buses) && continue
        a, b = (get(br, key, nothing) for key in ("bus_from", "bus_to"))
        a isa AbstractString && b isa AbstractString || continue
        va_node, vb_node = get(ix.node_of, a, 0), get(ix.node_of, b, 0)
        (va_node == 0 || vb_node == 0 || va_node == vb_node) && continue
        near, far, key = ix.pre[va_node] < ix.pre[vb_node] ? (a, vb_node, "bus_from") : (b, va_node, "bus_to")
        code = kind == "line" ? get(linecodes, get(br, "linecode", nothing), nothing) : nothing
        of(field) = listed_limits(get(br, field, code isa AbstractDict ? get(code, field, nothing) : nothing))
        kind == "line" && ix.parent[far] == ix.node_of[near] &&
            impedance!(far, () -> _line_z_bound(br, linecodes) / phase_volts(near, far)^2)
        s = behind_node(far) + get(ends, (string(id), key), 0.0)
        check_current!(far, "$kind '$id'", of("i_max"), s, phase_volts(near, far))
        for x in (iszero(s) ? Any[] : of("s_max"))
            check!(far, s, true, x, va -> "$kind '$id' has an apparent-power limit that the no-load power " *
                "behind it, up to $(_fmt_va(va)), may exceed")
        end
    end
    # Coils that share the rating of a unit, as in the OPF, and how much more than the
    # power behind it one of them can carry. A coil between two phases can feed the
    # current of one phase to earth, at √3 times the voltage of that phase.
    between_phases(tm, bus) = length(tm) == 2 &&
        !any(x -> _is_return(x, get(buses, bus, Dict{String,Any}())), tm) ? sqrt(3.0) : 1.0
    function coil_use(key, t)
        subtype = key[1]
        subtype in ("wye_delta", "delta_wye") && return (3, 1.0)
        subtype == "center_tap" && return (2, 1.0)       # each half winding has half the rating
        subtype == "open_delta_regulator" && return (1, sqrt(3.0))
        subtype in ("single_phase", "single_phase_autotransformer") || return (1, 1.0)
        maps = [(_terminal_list(get(t, m, nothing)), get(t, b, "")) for (m, b) in
                (("terminal_map_from", "bus_from"), ("terminal_map_to", "bus_to"))]
        coils = subtype == "single_phase" ? minimum(length(_xfmr_winding_pairs(tm, roles === nothing ? nothing : roles.neutral)) for (tm, _) in maps) : 1
        (max(coils, 1), maximum(between_phases(tm, b) for (tm, b) in maps))
    end
    for (v, keys_here) in members
        s = behind_node(v)
        foreach(key -> impedance!(v, () -> _transformer_z_bound(key[1], record(key), phase_volts)), keys_here)
        iszero(s) && continue
        for key in keys_here
            t = record(key); what = "transformer '$(key[2])'"
            rating = get(t, "s_rating", nothing)
            if rating isa Real && isfinite(rating) && rating > 0
                coils, factor_ll = coil_use(key, t)
                check!(v, s, true, rating / coils / factor_ll, va -> "the no-load power behind $what, up to " *
                    "$(_fmt_va(va)), may exceed its rating of $(_fmt_va(Float64(rating)))" *
                    (coils == 1 ? "" : ", which its $coils coils share"))
            end
            for (side, field) in (("from", "i_max_from"), ("to", "i_max_to")), (name, bus, _) in ix.units[key][2]
                name == side && haskey(t, field) && haskey(ix.node_of, bus) &&
                    check_current!(v, what, listed_limits(t[field]), s, phase_volts(bus))
            end
            key[1] in WINDING_LIST_SUBTYPES || continue
            for (k, w) in enumerate(_nw_windings(t))
                haskey(ix.node_of, w.bus) || continue
                b = ix.node_of[w.bus]
                # A winding away from the supply carries what is behind its own bus.
                here = ix.parent[b] == v && top[b] == b ? within(totals.va, (b,)) : s
                winding = "winding $k of $what"
                w.i_max === nothing || check_current!(v, winding, Any[w.i_max], here, phase_volts(w.bus))
                n_coils = max(1, length(first(_nw_phase_terminals(w.terminal_map))))
                w.s_max === nothing || iszero(here) ||
                    check!(v, here, true, w.s_max / n_coils / between_phases(w.terminal_map, w.bus),
                        va -> "the no-load power behind $winding, up to $(_fmt_va(va)), may exceed its rating of $(_fmt_va(w.s_max))")
            end
        end
    end

    # Relative voltage change by the no-load power, summed from the source: per VA of a
    # unit further down (`z_path`), and with the power behind each branch (`change`).
    # `most` is the largest `change` in the subtree of a node.
    z_path = zeros(n); change = zeros(n)
    product(z, s) = iszero(s) || iszero(z) ? 0.0 : z * s
    for v in ix.order
        p = ix.parent[v]
        z_path[v] = z_step[v] + (p == 0 ? 0.0 : z_path[p])
        change[v] = product(z_step[v], behind_node(v)) + (p == 0 ? 0.0 : change[p])
    end
    most = copy(change)
    for v in Iterators.reverse(ix.order)
        p = ix.parent[v]
        p == 0 || (most[p] = max(most[p], most[v]))
    end
    function voltage_margin(node)
        p = ix.parent[node]
        ε = product(z_path[p], behind_node(node)) + (isfinite(change[p]) ? most[node] - change[p] : 0.0)
        # An impedance upstream that cannot be read is infinite in `z_path` already.
        ε < 1 ? 1 / (1 - ε) : Inf
    end

    # The first limit that may not hold, up to the next free tap.
    function missed_limit(node, parts)
        m = voltage_margin(node)
        function exceeded(v)
            texts = String[]
            for c in get(checks, v, ())
                value = c.value * (c.power ? m^2 : m)
                c.over isa Real && !_is_above(value, c.over) && continue
                push!(texts, isfinite(value) ? c.text(value) : "a rating or current limit cannot be compared, " *
                    "because the no-load power or an impedance on its path is unknown or too large")
            end
            isempty(texts) ? nothing : minimum(texts)
        end
        text = exceeded(node)
        text === nothing || return text
        for part in parts
            k = ix.pre[part]
            while k <= ix.last[part]
                v = ix.order[k]
                haskey(members, v) && any(is_free, members[v]) && (k = ix.last[v] + 1; continue)
                text = exceeded(v)
                text === nothing || return text
                if haskey(name_of, v)
                    b = name_of[v]
                    bus = get(buses, b, nothing)
                    missed = isfinite(m) ? _missed_voltage_limit(bus, roles, get(level_of, b, nothing),
                                                                 (factor[v][1] * (2 - m), factor[v][2] * m)) :
                        _has_voltage_magnitude_bound(bus) ? "the voltage there cannot be bounded" : nothing
                    missed === nothing || return "bus '$b' has a voltage limit that may not hold: $missed"
                end
                k += 1
            end
        end
        nothing
    end

    buses_in(parts) = String[name_of[ix.order[k]] for v in parts for k in ix.pre[v]:ix.last[v]
                                 if haskey(name_of, ix.order[k])]
    judged = Dict{Int,Any}()          # a bank is judged once
    for u in found
        parts = u.down.parts
        shared = get!(judged, u.node) do
            u.down.reason === nothing || return (; reason=_undetermined_downstream(u.down.reason), limit=nothing,
                w=NaN, va=NaN, dependent=NaN, rating=nothing, behind=String[])
            keys_here = members[u.node]
            bank = [record(key) for key in keys_here]
            w = within(totals.watts, parts); s = within(totals.va, parts)
            # Change of V² over the range of the tap, over V² at the held tap.
            spread = maximum(zip(keys_here, bank)) do (key, t)
                held = _target_taps(key[1], t); side = first(u.down.sides)
                ends = [held]
                for x in _free_taps(key[1], t), tap in (x.lo, x.hi)
                    push!(ends, [k == something(x.regulator, 1) ? tap : v for (k, v) in enumerate(held)])
                end
                gains = [_downstream_tap_factors(key[1], t, e, side) for e in ends]
                (maximum(last.(gains))^2 - minimum(first.(gains))^2) / first(first(gains))^2
            end
            dependent = s * spread
            ratings = [get(t, "s_rating", nothing) for t in bank]
            rating = all(r -> r isa Real && isfinite(r) && r > 0, ratings) ? Float64(sum(ratings)) : nothing
            reason = if within(totals.unknown, parts) > 0
                "the power that shunts, capacitors or lines behind it draw cannot be estimated"
            elseif rating === nothing && dependent > 0
                "the unit has no valid rating to compare the power behind it with"
            elseif rating !== nothing && _is_above(dependent, _UNLOADED_TAP_POWER_SHARE * rating)
                "the tap decides an estimated $(_fmt_va(dependent)) of what shunts, capacitors, lines and " *
                "cores behind it draw, more than $(round(100 * _UNLOADED_TAP_POWER_SHARE; digits=2)) % of the rating"
            end
            limit = reason === nothing ? missed_limit(u.node, parts) : nothing
            behind = sort!(buses_in(parts))
            (; reason, limit, w, va=s, dependent, rating, behind)
        end
        push!(out, (; u.subtype, u.id, u.node, u.taps, held=_target_taps(u.subtype, u.t),
            sides=unique(u.down.sides), buses=u.down.buses,
            downstream=shared.behind,
            n_shunts=isempty(parts) ? 0 : within(totals.n_shunts, parts), no_load_w=shared.w, no_load_va=shared.va,
            tap_dependent_va=shared.dependent, shared.rating, shared.reason, shared.limit))
    end
    out
end

# A matrix with sparse keys can be smaller than its terminal map; a larger one is
# an error, which `_no_load_draw` raises.
_fitting_block(M, n) = maximum(size(M)) <= n ? _zero_padded_block(M, n) : M

# Per node of a downstream index, the node whose subtree holds everything that the
# paths through it reach: itself where one branch is the only way in, otherwise the
# first node of the loop.
function _block_tops(ix)
    top = collect(1:length(ix.parent))         # a unit without a bus is not in `order`
    for v in ix.order
        p = ix.parent[v]
        top[v] = p == 0 || ix.low[v] >= ix.pre[p] ? v : top[p]
    end
    top
end

_undetermined_downstream(reason) = "its downstream side cannot be told: " * get(Dict(
    "no_source" => "no source reaches it",
    "same_bus" => "all its windings are on one bus",
    "multiple_sources" => "it joins two supplies",
    "parallel_path" => "another path runs beside it"), reason, reason)

# The taps at which a transformer without a free tap is held, one per regulator:
# equal bounds win over the stored tap, as in the OPF. A stored tap that is not
# valid counts as nominal; other checks report it.
function _held_taps(subtype, t)
    names = _tap_keys(subtype)
    names === nothing && return [1.0]
    key, lo_key, hi_key = names
    bounded = haskey(t, lo_key) && haskey(t, hi_key) && isempty(_xfmr_tap_bound_issues(subtype, t))
    map(1:(subtype == "open_delta_regulator" ? 2 : 1)) do k
        v = _odr_entry(get(t, bounded ? lo_key : key, nothing), k, 1.0)
        _tap_value_is_valid(v) ? Float64(v) : 1.0
    end
end

# Smallest and largest factor by which taps held at `values` scale the voltage
# of the downstream side, relative to the nominal ratio. `values` pairs with
# `_tap_keys`: one entry, or one per open-delta regulator.
function _downstream_tap_factors(subtype, t, values, side)
    _tap_keys(subtype) === nothing && return (1.0, 1.0)
    regulator_type = string(get(t, "regulator_type", "B"))
    gains = [_tap_keys(subtype) === _TAP_KEYS ? 1 / v : 1 / _autotransformer_neff(v, regulator_type)
             for v in values]
    side == "from" && (gains = 1 ./ gains)
    extrema(gains)
end

"""
    _missed_voltage_limit(bus, roles, volts, factors) -> Union{Nothing,String}

Whether the voltage-magnitude limits of a bus hold at the nominal voltage
`volts` (per conductor) times the lowest and the highest of `factors`. Returns
`nothing` when they hold or there are none, otherwise what is wrong, including a
limit that cannot be compared.
"""
function _missed_voltage_limit(bus, roles, volts, factors)
    bus isa AbstractDict && _has_voltage_magnitude_bound(bus) || return nothing
    volts === nothing && return "its nominal voltage is undetermined"
    n_phase = count(t -> !_return_only_label(t, roles), string.(get(bus, "terminal_names", String[])))
    entries(v) = v isa Real ? [v] : v isa AbstractVector ? v : Any[nothing]
    for (kind, lo_key, hi_key) in _BUS_VOLTAGE_MAGNITUDE_BOUNDS, key in (lo_key, hi_key)
        get(bus, key, nothing) === nothing && continue
        limits = if kind == "v"
            by_terminal, reason = _bus_phase_limit(bus, roles, key)
            reason === nothing ? collect(values(by_terminal)) : Any[nothing]
        else
            entries(bus[key])
        end
        all(x -> x isa Real, limits) || return "$key cannot be read"
        kind == "vpp" && n_phase != 3 && return "$key cannot be compared on a bus without three phases"
        scale = kind == "vpp" ? sqrt(3.0) : 1.0
        lower = key == lo_key
        voltage = volts * scale * (lower ? factors[1] : factors[2])
        # Rounding of a nominal that equals its limit is not a violation.
        slack = 1e-9 * voltage
        any(x -> lower ? voltage < x - slack : voltage > x + slack, limits) &&
            return "$key is not met at $(round(voltage; sigdigits=5)) V"
    end
    nothing
end

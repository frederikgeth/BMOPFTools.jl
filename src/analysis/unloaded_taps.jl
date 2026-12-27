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
for an open-delta regulator, otherwise `nothing`), `lo`, `hi` and the `stored`
tap. Empty for a record with invalid bounds, which the OPF build refuses.
"""
function _free_taps(subtype::AbstractString, t)
    out = NamedTuple{(:regulator, :lo, :hi, :stored),Tuple{Union{Nothing,Int},Float64,Float64,Any}}[]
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
                    stored=_odr_entry(get(t, key, nothing), k, 1.0)))
    end
    out
end

"""
    _unloaded_free_taps(net) -> Vector{NamedTuple}

The transformers with a free tap and no load, generator or IBR downstream, also
not beyond further transformers. A unit comes after every unit that supplies it.

A unit is left out when its downstream side cannot be told
(`_transformer_downstream` gives a reason), as when the secondary is tied to
another supply by a closed switch or a second transformer, and when a capacitor
is downstream, because the tap then sets the reactive power that the capacitor
delivers to the rest of the network. `n_shunts` counts the downstream shunts
that are not neutral earths; they do not hold a unit back.

Linear in the size of the network.
"""
function _unloaded_free_taps(net::Dict{String,Any})
    Unit = @NamedTuple{subtype::String, id::String, taps::Vector, sides::Vector{String},
                       buses::Vector{String}, n_shunts::Int, visited::Int}
    out = Unit[]
    xfmr = get(net, "transformer", nothing)
    xfmr isa AbstractDict || return out
    free = [(String(s), String(id), taps) for s in TRANSFORMER_SUBTYPES
            for (id, t) in (sub = get(xfmr, s, nothing); sub isa AbstractDict ? sub : ())
            if t isa AbstractDict for taps in (_free_taps(s, t),) if !isempty(taps)]
    isempty(free) && return out

    ix = _memoized(() -> _transformer_downstream_index(net), :transformer_downstream, net)
    # Totals over a subtree, read as a difference of running sums in visiting order.
    roles = _index_roles(net)
    running(family, counts) = begin
        at = zeros(Int, length(ix.order))
        for (_, d) in get(net, family, Dict())
            d isa AbstractDict && counts(d) || continue
            v = get(ix.node_of, get(d, "bus", nothing), 0)
            v == 0 || (at[ix.pre[v]] += 1)
        end
        cumsum(at)
    end
    capacitors = running("capacitor", _ -> true)
    shunts = running("shunt", d -> !_neutral_earth_shunt(d, roles))
    within(sums, v) = sums[ix.last[v]] - get(sums, ix.pre[v] - 1, 0)

    for (subtype, id, taps) in free
        down = _transformer_downstream(ix, subtype, id)
        down.reason === nothing && down.n_customers == 0 || continue
        sum(v -> within(capacitors, v), down.parts) == 0 || continue
        push!(out, (; subtype, id, taps, sides=down.sides, buses=down.buses,
                    n_shunts=sum(v -> within(shunts, v), down.parts),
                    visited=ix.pre[ix.units[(subtype, id)][1]]))
    end
    sort!(out; by = u -> u.visited)
end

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
    _has_voltage_magnitude_bound(bus) || return nothing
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

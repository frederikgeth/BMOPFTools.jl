# The order in which the symmetrical components of a bus take its three phases.
#
# Positive sequence is an order of the phases, and the voltage source states it: its
# `terminal_map` gives the three phases in the order 1, 2, 3, with one `v_angle` each. This
# file carries that order from the source to each bus, along lines, closed switches and
# windings (`_supply_sequence`), and compares it with the order in which the bus lists its
# terminals. The listing itself has no electrical meaning.
#
# The angles of the source are not read. A source whose angles run against its own terminal
# order has a negative-sequence voltage (`W.PROV.SOURCE_NEGATIVE_SEQUENCE`), and so has
# every bus it feeds: a sequence limit there compares with that voltage, and does not take
# the rotation that happens to be present as the positive one.
#
# Nothing shows the order on a bus that no source with three phases feeds (three
# single-phase sources state no order between them), or where two sources disagree. The
# bus then keeps its listed order (`W.DOM.SEQUENCE_ORDER_UNTRACED`).
#
# The OPF limits and objective terms, the solution check, the preflight and `augment_case`
# all take the order from here.

struct _SequenceOrder{N}
    nominals::N
end

_SequenceOrder(net::Dict{String,Any}) =
    _SequenceOrder(_ConductorNominals(_with_stated_phase_order(net), nothing))

# The three terminals `phases` of bus `id` in the order the symmetrical components take
# them, and how that compares with the order given: `:listed`, `:reversed` or `:untraced`.
# Where it is reversed the first terminal stays first, as the angle reference.
function (order::_SequenceOrder)(id, phases)
    length(phases) == 3 || throw(ArgumentError("bus '$id': expected three phases, got $(length(phases))"))
    sequence = _stated_sequence(order, id, phases)
    sequence === nothing ? (phases, :untraced) : sequence == 1 ? (phases, :listed) :
        (phases[[1, 3, 2]], :reversed)
end

# 1 where `phases` are in the order that the source states, -1 where they are in the
# opposite one, `nothing` where the circuit does not show it or one of them is not a
# phase of the supply, such as a terminal that a line joins to a neutral.
function _stated_sequence(order::_SequenceOrder, id, phases)
    n = order.nominals
    all(t -> _carries_supply(n, id, t), phases) || return nothing
    _supply_sequence(n, [n.cv.context.conductor(id, n.label(id, t)) for t in phases])
end

# The network with the angles of each three-phase source replaced by the positive sequence
# of its own terminal order, so that the traced sequence is relative to that order. Other
# sources keep no angles.
function _with_stated_phase_order(net::Dict{String,Any})
    sources = _table(net, "voltage_source")
    isempty(sources) && return net
    is_return = _return_label_predicate(_index_roles(net))
    function stated(source)
        source isa AbstractDict || return source
        out = Dict{String,Any}(source)
        delete!(out, "v_angle")
        labels = _labels(get(source, "terminal_map", nothing))
        neutral = _neutral_terminal(labels)
        phases = findall(t -> !is_return(t, neutral), labels)
        volts = get(source, "v_magnitude", nothing)
        # A fourth conductor without a declared role is the neutral if it is at zero volts.
        length(phases) > 3 && volts isa AbstractVector &&
            filter!(k -> k <= length(volts) && !iszero(volts[k]), phases)
        length(phases) == 3 || return out
        out["v_magnitude"], out["v_angle"] = zeros(length(labels)), zeros(length(labels))
        out["v_magnitude"][phases] .= 1.0
        out["v_angle"][phases] .= (0.0, -2π / 3, 2π / 3)
        out
    end
    merge(net, Dict{String,Any}("voltage_source" => Dict{String,Any}(id => stated(s) for (id, s) in sources)))
end

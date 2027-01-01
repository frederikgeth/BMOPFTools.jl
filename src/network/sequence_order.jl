# The order in which the symmetrical components of a bus take its three phases.
#
# Positive sequence has one definition for the whole case: phase a leads phase b, which
# leads phase c, by 120°. Which conductors are a, b and c is read at the voltage source,
# from the labels in its `terminal_map` (`_phase_rank`), and carried to each bus along
# lines, closed switches and windings (`_supply_sequence`). Neither the order in which a
# bus lists its terminals nor the labels it gives them downstream matters.
#
# The angles of the source are not read. A source that rotates a-c-b has a
# negative-sequence voltage (`W.PROV.SOURCE_NEGATIVE_SEQUENCE`), and so has every bus it
# feeds: a sequence limit there compares with that voltage, and does not take the rotation
# that happens to be present as the positive one.
#
# Nothing shows the phases of a bus that no source feeds, or where two sources on the same
# conductors disagree. The bus then keeps its listed order
# (`W.DOM.SEQUENCE_ORDER_UNTRACED`). Sources on two sides of a transformer are not
# compared; each bus takes the nearest one.
#
# This file is the only place that defines the order. The OPF limits and objective terms,
# the solution check, the preflight and `augment_case` all take it from here.

# The phase names in common use, in the order of positive sequence.
const _PHASE_LABEL_SETS = (("a", "b", "c"), ("1", "2", "3"), ("r", "s", "t"), ("u", "v", "w"), ("l1", "l2", "l3"))

# 1, 2 or 3 for a label that names phase a, b or c, `nothing` for any other.
function _phase_rank(label)
    for set in _PHASE_LABEL_SETS
        k = findfirst(==(lowercase(label)), set)
        k === nothing || return k
    end
    nothing
end

# The ranks of the phases of a source. Three phases with other names are a, b, c in the
# order of the terminal map. `nothing` where neither says which phase is which.
function _source_phase_ranks(labels)
    ranks = _phase_rank.(labels)
    !any(isnothing, ranks) && allunique(ranks) && return Int.(ranks)
    length(labels) == 3 ? [1, 2, 3] : nothing
end

struct _SequenceOrder{N}
    nominals::N
end

_SequenceOrder(net::Dict{String,Any}) =
    _SequenceOrder(_ConductorNominals(_with_standard_rotation(net), nothing))

# The three terminals `phases` of bus `id` in the order the symmetrical components take
# them, and how that compares with the order given: `:listed`, `:reversed` or `:untraced`.
# Where it is reversed the first terminal stays first, as the angle reference.
function (order::_SequenceOrder)(id, phases)
    length(phases) == 3 || throw(ArgumentError("bus '$id': expected three phases, got $(length(phases))"))
    sequence = _label_sequence(order, id, phases)
    sequence === nothing ? (phases, :untraced) : sequence == 1 ? (phases, :listed) :
        (phases[[1, 3, 2]], :reversed)
end

# 1 where `phases` are in the order a, b, c or a cyclic shift of it, -1 where they are in
# the opposite one, `nothing` where the circuit does not show it or one of them is not a
# phase of the supply, such as a terminal that a line joins to a neutral.
function _label_sequence(order::_SequenceOrder, id, phases)
    n = order.nominals
    all(t -> _carries_supply(n, id, t), phases) || return nothing
    _supply_sequence(n, [n.cv.context.conductor(id, n.label(id, t)) for t in phases])
end

# The network with every source at a balanced positive sequence of its phases, so that the
# traced sequence is relative to a-b-c.
function _with_standard_rotation(net::Dict{String,Any})
    sources = _table(net, "voltage_source")
    isempty(sources) && return net
    is_return = _return_label_predicate(_index_roles(net))
    function turned(source)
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
        ranks = _source_phase_ranks(labels[phases])
        ranks === nothing && return out
        out["v_magnitude"], out["v_angle"] = zeros(length(labels)), zeros(length(labels))
        out["v_magnitude"][phases] .= 1.0
        out["v_angle"][phases] .= (-2π / 3) .* (ranks .- 1)
        out
    end
    merge(net, Dict{String,Any}("voltage_source" => Dict{String,Any}(id => turned(s) for (id, s) in sources)))
end

# The order in which the optimization model is built.
#
# A `Dict` iterates in hash order, which depends on the spelling of its keys and
# can change between Julia versions. Rows, columns and the terms of a sum must
# not: a solver's rounding, and on a poorly conditioned case its verdict, depend
# on their order. Every loop that adds a variable, a constraint or a term
# therefore goes through one of the functions below. Elements and buses are
# taken by identifier. Terminals are taken as their bus or terminal map lists
# them, never by name, so renaming terminals leaves the model unchanged.

"The entries of a table, by identifier."
_ordered(table::AbstractDict) = sort!(collect(table); by=first)

"All `(bus, terminal)` pairs: buses by identifier, terminals as the bus lists them."
_ordered_terminals(bus_terminals) =
    [(bus, t) for (bus, terminals) in _ordered(bus_terminals) for t in terminals]

"""
    _ordered_terminals(bus_terminals, members)

The pairs in the collection `members`, in the order of
`_ordered_terminals(bus_terminals)`. Pairs that no bus lists come last, by name.
"""
function _ordered_terminals(bus_terminals, members)
    listed = unique!(filter!(in(members), _ordered_terminals(bus_terminals)))
    length(listed) == length(members) && return listed
    return append!(listed, sort!(collect(setdiff(members, listed))))
end

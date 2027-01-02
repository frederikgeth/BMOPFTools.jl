# The conductor that a regulator carries straight through, for `to_dss`.
#
# The two sides of a regulator share a bushing: the return terminal of a
# `single_phase_autotransformer`, and the phase common to both units of an
# `open_delta_regulator`. The solvers hold the two terminals at one voltage
# (`_regulator_bonds`). An OpenDSS transformer has isolated windings, so without that
# conductor nothing ties the output side to earth unless the case does so elsewhere: the
# voltage across a load is right and the voltages to earth are not.
#
# `to_dss` therefore adds one line per bond, on the copy that it exports. It leaves out
# the bonds that the solvers leave out (`_redundant_regulator_bonds`: both terminals
# earthed, or parallel to another bond), which would only change how a current divides
# between parallel paths, and those that a conductor of the case already provides.

# Resistance of the line, in Ω. OpenDSS has no ideal conductor. At 500 A the drop is 50 mV.
# PowerIO writes a line below about this value as a circuit of ±1 Ω lines and
# constant-impedance loads, and a closed switch as two lines of ±1 Ω, whose extra bus
# breaks the roles of the terminals when the deck is read back. A line of 0.1 mΩ stays one.
const _DSS_LINK_OHM = 1e-4

# A line of the case between the two terminals is the link itself up to this impedance, in
# Ω: that of a closed switch in OpenDSS (1 + 1j Ω per unit of length, at a length of
# 0.001). The bond would short a line of more, so the link is needed beside it.
const _DSS_JUMPER_OHM = 1.5e-3

const _DSSRegulatorUnit = @NamedTuple{subtype::String, id::String}

# The pairs of terminals that a line or closed switch of the case joins directly.
function _dss_jumpers(net)
    pairs = Set{NTuple{2,Tuple{String,String}}}()
    codes = _table(net, "linecode")
    function join!(element, impedance)
        from, to = string(get(element, "bus_from", "")), string(get(element, "bus_to", ""))
        ends = zip(_labels(get(element, "terminal_map_from", nothing)), _labels(get(element, "terminal_map_to", nothing)))
        for (k, (a, b)) in enumerate(ends)
            impedance(k) <= _DSS_JUMPER_OHM && push!(pairs, minmax((from, a), (to, b)))
        end
    end
    for line in _records(_table(net, "line"))
        # PowerIO reports a line whose impedance cannot be read. It joins nothing here.
        Z, n = try _line_z_complex(line, codes) catch err; err isa Union{ArgumentError,MethodError} ? (nothing, 0) : rethrow() end
        Z === nothing || join!(line, k -> k > n ? Inf : abs(Z[k, k]))
    end
    for switch in _records(_table(net, "switch"))
        get(switch, "open_switch", false) === true || join!(switch, _ -> 0.0)
    end
    return pairs
end

"""
    _dss_regulator_links(net) -> (bonds, omitted)

The regulator bonds that an OpenDSS deck of `net` needs as a conductor of its own, as
`_regulator_bonds` gives them, and the units whose terminals do not define the bond.
"""
function _dss_regulator_links(net::Dict{String,Any})
    labels = _neutral_labels(net)
    bonds, omitted = eltype(_regulator_bonds(Dict{String,Any}(), labels))[], _DSSRegulatorUnit[]
    for subtype in GALVANIC_CONTINUOUS_SUBTYPES, (id, unit) in _ordered(_table(_table(net, "transformer"), subtype))
        unit isa AbstractDict || continue
        try
            append!(bonds, _regulator_bonds(Dict(subtype => Dict(string(id) => unit)), labels))
        catch err
            err isa InterruptException && rethrow()
            push!(omitted, (subtype=subtype, id=string(id)))
        end
    end
    isempty(bonds) && return (; bonds, omitted)
    jumpers = _dss_jumpers(net)
    filter!(b -> b.from != b.to && !(minmax(b.from, b.to) in jumpers), bonds)
    # By subtype and id: a unit of each subtype may have the same id.
    keyed = [merge(b, (id=b.subtype * "." * b.id,)) for b in bonds]
    redundant = _redundant_regulator_bonds(keyed, _grounded_terminals(net))
    return (; bonds=[b for (b, k) in zip(bonds, keyed) if !(k.id in redundant)], omitted)
end

# `net` with a line for each of `bonds`, named after its unit. OpenDSS names have no case,
# and PowerIO replaces characters that OpenDSS does not allow in one, so names are compared
# without both. `net` itself is not changed.
function _with_dss_links(net::Dict{String,Any}, bonds)
    isempty(bonds) && return net
    plain(name) = replace(lowercase(name), r"[^a-z0-9]" => "_")
    function unused(name, taken)
        name = first(n for n in Iterators.flatten(((name,), ("$(name)_$k" for k in Iterators.countfrom(2)))) if !(plain(n) in taken))
        push!(taken, plain(name))
        return name
    end
    out = copy(net)
    lines = out["line"] = Dict{String,Any}(_table(net, "line"))
    codes = out["linecode"] = Dict{String,Any}(_table(net, "linecode"))
    code = unused("regulator_link", Set(plain.(keys(codes))))
    codes[code] = Dict{String,Any}("R_series_1_1" => _DSS_LINK_OHM, "X_series_1_1" => 0.0)
    # A switch is a line in the deck.
    taken = Set{String}(plain(id) for kind in ("line", "switch") for id in keys(_table(net, kind)))
    for bond in bonds
        lines[unused("link_" * bond.id, taken)] = Dict{String,Any}(
            "bus_from" => bond.from[1], "terminal_map_from" => [bond.from[2]],
            "bus_to" => bond.to[1], "terminal_map_to" => [bond.to[2]], "linecode" => code, "length" => 1.0)
    end
    return out
end

function _dss_regulator_link_finding(omitted)
    isempty(omitted) && return nothing
    named = join(("'$(u.id)'" for u in first(omitted, 5)), ", ") * (length(omitted) > 5 ? ", ..." : "")
    Finding(WARNING, "W.EXPORT.DSS_LINK_OMITTED", :provenance, :network, nothing,
        "The terminal maps of $(length(omitted)) regulator(s) do not say which terminal passes straight through: $named. " *
        "The deck isolates the two sides of these units, so their voltages to earth can be wrong.",
        Dict{String,Any}("units" => [Dict{String,Any}("subtype" => u.subtype, "id" => u.id) for u in omitted]))
end

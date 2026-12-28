# ext/BMOPFOpfExt/floating_zones.jl
#
# Zones of AC conductors whose KCL duals the model does not fix relative to the
# rest of the network.
#
# With no path to earth at all, every current that enters such a zone also
# leaves within it, so its KCL rows sum to an identity. Adding one constant to
# every KCL dual of the zone changes nothing, and neither does shifting all its
# voltages together: only differences inside the zone are defined. A price
# between a zone terminal and earth, or a terminal of another zone, reads both
# undetermined constants. Three kinds of coil leave the constant open although
# they connect the zone to something:
#
# - a generator or IBR coil whose power is free, because its output absorbs a
#   common shift. Costs or active limits may still fix the constant, which is
#   not established here.
# - a coil with a given power that is the only path out of the zone. KCL then
#   forces its current to zero.
# - coils with given powers whose responses to a common shift cancel. A constant
#   power S across U draws conj(S/U), which changes by −conj(S)·conj(δ)/conj(U)²
#   under a shift δ. For equal powers on three balanced phases the sum is zero.

struct _FloatingZones
    # Terminals of each zone, sorted.
    zones::Vector{Vector{Tuple{String,String}}}
    # Why each zone is undetermined.
    reasons::Vector{String}
    # Zone number of every terminal in one. A terminal that is absent has a KCL
    # dual that the equations fix relative to earth.
    index::Dict{Tuple{String,String},Int}
end

# Relative size, against the terms summed, below which a sum of KCL
# coefficients is rounding.
const _ZONE_SUM_RTOL = 1e-9

# The voltage terms that survive when the KCL rows of a zone are summed, in
# amperes per volt, as `(node, row, column) => coefficient` with 1 for the real
# and 2 for the imaginary part. The elements of the network data leave none in
# a zone without a reference. A current added to the model that is written in
# the voltages, such as a resistance to earth, does.
function _zone_voltage_terms(ctx::OpfContext, zone, voltage_of)
    terms = Dict{Tuple{Tuple{String,String},Int,Int},Float64}()
    for (row, rows) in enumerate((ctx.kcl_r, ctx.kcl_i))
        total = Dict{JuMP.VariableRef,Float64}()
        size = Dict{JuMP.VariableRef,Float64}()
        for node in zone
            haskey(rows, node) || continue
            # Rows are in the current base of their own bus.
            amperes = BMOPFTools.opf_physical_scale(ctx, :A; bus=node[1])
            for (coefficient, variable) in JuMP.linear_terms(rows[node])
                haskey(voltage_of, variable) || continue
                term = amperes * coefficient
                total[variable] = get(total, variable, 0.0) + term
                size[variable] = get(size, variable, 0.0) + abs(term)
            end
        end
        for (variable, sum) in total
            abs(sum) > _ZONE_SUM_RTOL * size[variable] || continue
            node, column = voltage_of[variable]
            terms[(node, row, column)] =
                sum / BMOPFTools.opf_physical_scale(ctx, :V; bus=node[1])
        end
    end
    return terms
end

# Whether the summed current of `nodes` responds to every common shift of their
# voltages.
function _responds_to_shift(terms, nodes)
    response = zeros(2, 2)
    size = 0.0
    for ((node, row, column), value) in terms
        node in nodes || continue
        response[row, column] += value
        size += abs(value)
    end
    return size > 0 && abs(LinearAlgebra.det(response)) > (_ZONE_SUM_RTOL * size)^2
end

# Smallest response to a shift, relative to the coils' own responses, that counts
# as fixing the KCL duals. Where the responses cancel, the voltage is a double
# root of the current balance, so a relative current error e leaves a response of
# about 2√e. The value allows for e up to 6e-4, which a load of 20 W has at a
# solver tolerance of 1e-8 on a 1 MVA base. Three equal loads made unequal by one
# percent respond with about 0.1.
const _SHIFT_RESPONSE_RTOL = 0.05

# Share of the summed current magnitudes that the net current of the coils at a
# zone may reach. Above it the coils act as one, and one coil cannot carry
# current out of a zone unless something else returns it.
const _ALIGNED_CURRENT_SHARE = 0.99

# Zones in one block above which it is not judged and counts as not fixed: the
# test is dense. A bus with an unearthed neutral gives a block of two.
const _MAX_BLOCK_ZONES = 100

# Change of the current drawn by a coil per volt across it, as a real 2×2 matrix
# acting on (real, imaginary). `u` and `s` are the solved voltage and power, and
# `slope` is |U|·dS/d|U|, zero for a constant power.
function _coil_shift_response(u, s, slope)
    direct = conj(slope) / (2 * abs2(u))
    conjugate = (conj(slope) / 2 - conj(s)) / conj(u)^2
    along, across = direct + conjugate, im * (direct - conjugate)
    return [real(along) real(across); imag(along) imag(across)]
end

# |U|·dS/d|U| of a solved load coil. The laws are power laws in |U|, so each part
# of the solved power is scaled by the mean exponent of its terms.
function _load_power_slope(ctx::OpfContext, port, u, s)
    get(ctx.net["load"][port.id], "model", "constant_power") == "constant_power" &&
        return zero(ComplexF64)
    coil = BMOPFTools.load_components(ctx.net, port.id)[port.coil]
    v = abs(u) / BMOPFTools.opf_physical_scale(ctx, :V; bus=port.bus)
    function mean_exponent(law)
        parts = [(t.coefficient * v^t.exponent, t.exponent)
                 for t in BMOPFTools.load_law_terms(law)]
        total = sum(first, parts; init=0.0)
        return iszero(total) ? 0.0 : sum(prod, parts) / total
    end
    return complex(real(s) * mean_exponent(coil.p), imag(s) * mean_exponent(coil.q))
end

# Whether the coils of one block of zones fix the duals of all its zones relative
# to one another. `links` holds `(zone, zone, response, current)`, with the current
# drawn from the first zone. The responses form a
# Laplacian over the zones; its rows and columns are scaled by the size of the
# responses at each zone, so the test does not depend on the units or on coils
# elsewhere.
function _block_is_fixed(links)
    members = unique(Iterators.flatten((a, b) for (a, b, _, _) in links))
    position = Dict(zone => k for (k, zone) in enumerate(members))
    n = length(members)
    n <= _MAX_BLOCK_ZONES || return false
    size = zeros(n)
    laplacian = zeros(2n, 2n)
    span(k) = 2k-1:2k
    net = zeros(ComplexF64, n)
    drawn = zeros(n)
    for (a, b, response, current) in links
        i, j = position[a], position[b]
        magnitude = LinearAlgebra.opnorm(response)
        size[i] += magnitude
        size[j] += magnitude
        net[i] += current
        net[j] -= current
        drawn[i] += abs(current)
        drawn[j] += abs(current)
        laplacian[span(i), span(i)] .+= response
        laplacian[span(j), span(j)] .+= response
        laplacian[span(i), span(j)] .-= response
        laplacian[span(j), span(i)] .-= response
    end
    all(x -> isfinite(x) && x > 0, size) || return false
    all(abs(net[k]) <= _ALIGNED_CURRENT_SHARE * drawn[k] for k in 1:n) || return false
    weight = repeat(1 ./ sqrt.(size); inner=2)
    # Shifting all zones together changes nothing, which gives two zero singular
    # values. The next one decides. No zone is singled out as the reference, so the
    # order of the zones does not matter. For two zones it is twice their response.
    scaled = weight .* laplacian .* weight'
    return LinearAlgebra.svdvals(scaled)[2n-2] > 2 * _SHIFT_RESPONSE_RTOL
end

# Tie or earth the zones that coils with given powers fix. The zones and earth are
# the vertices of a graph with one edge per pair of joined zones. A coil can carry
# current only along a cycle, so each biconnected block is judged by itself.
function _tie_power_coils!(evidence, ctx::OpfContext, voltage)
    ledger = get(ctx.extension_state, _PORT_LEDGER_KEY, nothing)
    (isempty(evidence.power_coils) || ledger === nothing) && return
    referenced = Set(BMOPFTools._ds_find!(evidence.conductors, n)
                     for n in evidence.earthed)
    # `nothing` is earth.
    function vertex(node)
        node === nothing && return nothing
        root = BMOPFTools._ds_find!(evidence.conductors, node)
        return root in referenced ? nothing : root
    end
    joining = [coil for coil in evidence.power_coils
               if vertex(coil.from) != vertex(coil.to)]
    isempty(joining) && return
    ports = Dict(((port.kind, port.id, (port.bus, port.terminal_from),
                   port.terminal_to === nothing ? nothing :
                       (port.bus, port.terminal_to)) => port)
                 for port in values(ledger) if port.domain == :ac)
    number = Dict{Union{Nothing,Tuple{String,String}},Int}()
    roots = Union{Nothing,Tuple{String,String}}[]
    label(root) = get!(number, root) do
        push!(roots, root)
        length(roots)
    end
    links = Dict{Tuple{Int,Int},Vector{Any}}()
    for coil in joining
        port = get(ports, (coil.kind, coil.id, coil.from, coil.to), nothing)
        port === nothing && continue             # not built into this model
        u = voltage(coil.from...) - (coil.to === nothing ? 0.0 : voltage(coil.to...))
        iszero(u) && continue
        current = complex(JuMP.value(port.cr), JuMP.value(port.ci)) *
                  BMOPFTools.opf_physical_scale(ctx, :A; bus=port.bus)
        s = port.withdrawal_sign * u * conj(current)
        slope = port.kind == :load ? _load_power_slope(ctx, port, u, s) :
                zero(ComplexF64)
        drawn = port.withdrawal_sign * current
        a, b = label(vertex(coil.from)), label(vertex(coil.to))
        push!(get!(() -> Any[], links, minmax(a, b)),
              (a, b, _coil_shift_response(u, s, slope), drawn))
    end
    for pairs in BMOPFTools._biconnected_blocks(length(roots), keys(links))
        _block_is_fixed(reduce(vcat, (links[pair] for pair in pairs))) || continue
        for (a, b) in pairs
            x, y = roots[a], roots[b]
            x === nothing ? BMOPFTools._ref_earth!(evidence, y...) :
            y === nothing ? BMOPFTools._ref_earth!(evidence, x...) :
                BMOPFTools._ref_tie!(evidence, x, y)
        end
    end
    return
end

"""
    _floating_zones(ctx, voltage) -> _FloatingZones

Zones of `ctx` whose KCL duals no equation fixes relative to earth: the
conductor groups that `BMOPFTools._reference_evidence(net; for_multipliers=true)`
leaves without a reference once the coils with given powers are judged at the
solved point (`voltage(bus, terminal)`, in volts), and each terminal that no
element touches as a zone of its own. A current that a caller added and wrote in
the voltages can reference a zone or join two. One written in a variable of its
own cannot be judged and changes nothing.

The search is a union-find over the network elements. Coils and KCL rows are
read only for a zone that the other elements leave unreferenced.
"""
function _floating_zones(ctx::OpfContext, voltage)
    evidence = BMOPFTools._reference_evidence(ctx.net; for_multipliers=true)
    for (bus, terminal) in ctx.grounded
        BMOPFTools._ref_earth!(evidence, bus, terminal)
    end
    for (bus, terminals) in ctx.bus_terminals, terminal in terminals
        BMOPFTools._ds_find!(evidence.conductors, (bus, terminal))
    end
    _tie_power_coils!(evidence, ctx, voltage)
    zones = BMOPFTools._unreferenced_groups(evidence)
    if !isempty(zones)
        voltage_of = Dict{JuMP.VariableRef,Tuple{Tuple{String,String},Int}}()
        for (column, family) in enumerate((:vr, :vi)), (node, v) in ctx.vars[family]
            v isa JuMP.VariableRef && (voltage_of[v] = (node, column))
        end
        zone_index = Dict(node => k for (k, zone) in enumerate(zones) for node in zone)
        added = [_zone_voltage_terms(ctx, zone, voltage_of) for zone in zones]
        for (k, terms) in enumerate(added), (node, _, _) in keys(terms)
            other = get(zone_index, node, nothing)
            other === nothing || BMOPFTools._ref_tie!(evidence,
                first(zones[k]), first(zones[other]))
        end
        if any(!isempty, added)
            joined = BMOPFTools._unreferenced_groups(evidence)
            zones = filter(joined) do zone
                members = Set(zone)
                parts = unique(zone_index[node] for node in zone)
                all(k -> isempty(added[k]), parts) && return true
                return !_responds_to_shift(
                    _zone_voltage_terms(ctx, zone, voltage_of), members)
            end
        end
    end
    index = Dict(node => k for (k, zone) in enumerate(zones) for node in zone)
    return _FloatingZones(zones, [_floating_zone_reason(ctx, z) for z in zones], index)
end

# `nothing` for a terminal outside every zone, and for earth.
_zone_of(zones::_FloatingZones, bus, terminal) =
    terminal === nothing ? nothing : get(zones.index, (bus, terminal), nothing)

# Names a zone by its first terminals.
function _zone_label(zone)
    shown = join(("$bus.$terminal" for (bus, terminal) in first(zone, 3)), ", ")
    return length(zone) > 3 ? "$shown, … ($(length(zone)) terminals)" : shown
end

# Whether nothing at all draws a current at `node`.
_untouched(ctx::OpfContext, node) = all((ctx.kcl_r, ctx.kcl_i)) do rows
    !haskey(rows, node) || isempty(JuMP.linear_terms(rows[node]))
end

function _floating_zone_reason(ctx::OpfContext, zone)
    length(zone) == 1 && _untouched(ctx, only(zone)) &&
        return "no element of the model touches terminal $(_zone_label(zone)), so " *
               "its voltage and its KCL dual have no meaning"
    return "the model is not shown to fix the KCL duals of the zone holding " *
           "$(_zone_label(zone)) relative to earth, so only prices between its " *
           "terminals are established"
end

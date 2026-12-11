# Node-by-node comparison of two sets of complex voltages, shared by the tests
# that compare against OpenDSS (`opendss_oracle_helpers.jl`) and by the
# round-trip and projection harness (`roundtrip_helpers.jl`). It depends on
# neither OpenDSS nor a solver, so its own behavior is tested on plain
# dictionaries.
#
# The reference decides what must be observed. Every reference node is
# required unless it is excluded by identity: the earth reference of a bus
# (node `0`), a terminal the fixture declares bonded to earth and the candidate
# folds into its earth reference, or a node the caller declares the candidate
# does not model. A node is never excluded for its voltage. A conductor at zero
# volts is an observation, and a candidate that reports 15 V there is wrong. A
# node map may not send a node to an earth reference unless the fixture
# declares that node bonded to earth: that would turn an observation into an
# exclusion.

# Load-once guard: both helper files include this one.
if !@isdefined(_VOLTAGE_COMPARISON_LOADED)
const _VOLTAGE_COMPARISON_LOADED = true

"""
The outcome of one node-by-node voltage comparison. `required` counts the
reference nodes that had to be observed, `compared` the ones that were.
`excluded` pairs each excluded reference node with the reason. `unverified`
lists candidate nodes that no reference node was compared with; they are
reported and do not fail the comparison, because the reference cannot speak
for a node it does not have. Every other list names a defect.
"""
struct VoltageComparison
    required::Int
    compared::Int
    excluded::Vector{Pair{String,String}}
    missing_nodes::Vector{String}        # required, absent from the candidate
    unmapped::Vector{String}             # required, absent from the node map
    duplicate_targets::Vector{String}    # candidate nodes claimed by two reference nodes
    nonfinite::Vector{String}            # NaN or Inf on either side
    stale_exclusions::Vector{String}     # declared absent, yet present
    earth_targets::Vector{String}        # mapped to an earth reference without a declaration
    over::Vector{Tuple{String,Float64}}  # outside tolerance, with the error in volts
    unverified::Vector{String}           # candidate nodes no reference node was compared with
    undisposed_extra::Vector{String}     # of those, the ones without a disposition, when one is required
    worst_error::Float64                 # volts; NaN when nothing was compared
    worst_node::String
end

"A comparison passes when something was compared and nothing was defective."
voltage_comparison_ok(c::VoltageComparison) =
    c.compared > 0 && c.compared == c.required && isempty(c.missing_nodes) &&
    isempty(c.unmapped) && isempty(c.duplicate_targets) && isempty(c.nonfinite) &&
    isempty(c.stale_exclusions) && isempty(c.earth_targets) && isempty(c.over) &&
    isempty(c.undisposed_extra)

"""
    is_earth_node(node) -> Bool

Whether `node` (`"bus.node"`) is the earth reference of its bus. OpenDSS and
the comparison helpers write it as node `0`. It is identified by its name,
never by its voltage.
"""
is_earth_node(node::AbstractString) = endswith(node, ".0")

"""
    compare_node_voltages(reference, candidate; atol, rtol,
                          node_map=nothing, absent=String[], earth=String[],
                          extra=nothing) -> VoltageComparison

Compare `candidate` with `reference`, both `"bus.node" => complex volts`.

Each reference node is compared with the candidate node of the same name, or
with `node_map[node]` when a map is given. A map must name a target for every
required node and must not send two of them to one target: two values that
agree do not establish that they belong to the same terminal.

A node passes when `|ΔV| <= max(atol, rtol * max(|V_ref|, |V_cand|))`, so the
absolute tolerance, in volts, is what binds a node near zero volts.

`absent` names reference nodes the candidate does not model on purpose. One
that the candidate does contain is reported as stale.

`earth` names reference nodes that the fixture declares bonded to earth
without impedance. A tool that folds such a terminal into its earth reference
reports no node for it. This earth contraction is accepted only for a declared
node, and only explicitly: without a map, when the candidate has no node of
that name; with a map, when the map sends the node to an earth reference
(node `0`). The reference value itself must then be within `atol` of zero
volts: a terminal declared earthed that the reference holds at 15 V is a
defect. A declared node that the candidate does report, under its own name or
its mapped one, is compared like any other. A map that sends an undeclared
node to an earth reference is a defect.

`extra` gives the disposition of candidate nodes that no reference node is
compared with. With the default `nothing` they are reported and accepted.
For a like-for-like comparison, pass the list of candidate nodes that may
legitimately have no counterpart (internal or auxiliary nodes); any other is
a defect.
"""
function compare_node_voltages(reference::AbstractDict, candidate::AbstractDict;
                               atol::Real, rtol::Real, node_map=nothing,
                               absent=String[], earth=String[],
                               extra=nothing)::VoltageComparison
    excluded = Pair{String,String}[]
    missing_nodes = String[]; unmapped = String[]; nonfinite = String[]
    earth_targets = String[]
    over = Tuple{String,Float64}[]
    claimed = Dict{String,Vector{String}}()   # candidate node => reference nodes
    required = 0; compared = 0
    worst_error = NaN; worst_node = ""
    absent_set = Set{String}(String(node) for node in absent)
    earth_set = Set{String}(String(node) for node in earth)
    for node in sort!(String[String(k) for k in keys(reference)])
        v_ref = reference[node]
        if is_earth_node(node)
            push!(excluded, node => "earth reference")
            continue
        end
        target = node_map === nothing ? node : get(node_map, node, nothing)
        if node in absent_set
            push!(excluded, node => "declared as not modeled")
            continue
        end
        to_earth = target !== nothing && is_earth_node(String(target))
        contracted = node in earth_set &&
            (node_map === nothing ? !haskey(candidate, node) : to_earth)
        if to_earth && !(node in earth_set)
            required += 1
            push!(earth_targets, node)
            continue
        end
        if contracted
            if !isfinite(v_ref)
                push!(nonfinite, node)
            elseif abs(v_ref) > atol
                push!(over, (node, abs(v_ref)))
            end
            push!(excluded, node => "declared bonded to earth; folded into the earth reference")
            continue
        end
        required += 1
        if target === nothing
            push!(unmapped, node)
            continue
        end
        target = String(target)
        push!(get!(claimed, target, String[]), node)
        if !haskey(candidate, target)
            push!(missing_nodes, node)
            continue
        end
        v_cand = candidate[target]
        if !(isfinite(v_ref) && isfinite(v_cand))
            push!(nonfinite, node)
            continue
        end
        compared += 1
        err = abs(v_cand - v_ref)
        if isnan(worst_error) || err > worst_error
            worst_error = err; worst_node = node
        end
        isapprox(v_cand, v_ref; atol=atol, rtol=rtol) || push!(over, (node, err))
    end
    duplicate_targets = sort!([target for (target, nodes) in claimed if length(nodes) > 1])
    stale = sort!([node for node in absent_set
                   if haskey(candidate, node_map === nothing ? node :
                                        String(get(node_map, node, node)))])
    unverified = sort!([String(node) for node in keys(candidate)
                        if !haskey(claimed, String(node)) && !is_earth_node(String(node))])
    undisposed = extra === nothing ? String[] :
        sort!(setdiff(unverified, Set{String}(String(node) for node in extra)))
    return VoltageComparison(required, compared, excluded, missing_nodes, unmapped,
        duplicate_targets, nonfinite, stale, earth_targets, over, unverified, undisposed,
        worst_error, worst_node)
end

"One line per defect, then the counts and the worst error. For a test log."
function describe(c::VoltageComparison)::String
    lines = String[]
    isempty(c.missing_nodes) || push!(lines, "absent from the candidate: " * join(c.missing_nodes, ", "))
    isempty(c.unmapped) || push!(lines, "no target in the node map: " * join(c.unmapped, ", "))
    isempty(c.duplicate_targets) ||
        push!(lines, "target of more than one reference node: " * join(c.duplicate_targets, ", "))
    isempty(c.nonfinite) || push!(lines, "not finite: " * join(c.nonfinite, ", "))
    isempty(c.stale_exclusions) ||
        push!(lines, "declared as not modeled, yet present: " * join(c.stale_exclusions, ", "))
    isempty(c.earth_targets) ||
        push!(lines, "mapped to an earth reference without a declaration: " * join(c.earth_targets, ", "))
    isempty(c.undisposed_extra) ||
        push!(lines, "candidate node without a reference or a disposition: " * join(c.undisposed_extra, ", "))
    for (node, err) in c.over
        push!(lines, "node $node differs by $(round(err; sigdigits=4)) V")
    end
    c.compared == 0 && push!(lines, "no node was compared")
    worst = isnan(c.worst_error) ? "none" :
            "$(round(c.worst_error; sigdigits=4)) V at $(c.worst_node)"
    push!(lines, "$(c.required) required, $(c.compared) compared, " *
                 "$(length(c.excluded)) excluded, $(length(c.unverified)) candidate " *
                 "node(s) without a reference; worst error $worst")
    return join(lines, "; ")
end

"""
    node_voltages(names, volts; rename=identity) -> Dict{String,ComplexF64}

Pair node names with their voltages, as OpenDSS returns them in two arrays.
Arrays of different length are refused rather than truncated by `zip`, and two
names that `rename` sends to one node are refused by `collect_node_voltages`.
"""
function node_voltages(names, volts; rename=identity)::Dict{String,ComplexF64}
    length(names) == length(volts) || error(
        "$(length(names)) node names for $(length(volts)) voltages; the pairing would be wrong")
    return collect_node_voltages(rename(String(n)) => v for (n, v) in zip(names, volts))
end

"""
    collect_node_voltages(pairs) -> Dict{String,ComplexF64}

Build a node-voltage dictionary and refuse two entries of the same name.
Folding case, or writing the neutral as node 4, can send two terminals to one
name; the second would otherwise silently replace the first.
"""
function collect_node_voltages(pairs)::Dict{String,ComplexF64}
    volts = Dict{String,ComplexF64}()
    for (node, value) in pairs
        haskey(volts, node) &&
            error("two terminals map to the node name $node; the comparison would lose one")
        volts[node] = value
    end
    return volts
end

end # load-once guard

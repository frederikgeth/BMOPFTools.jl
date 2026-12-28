# io/powerio_findings.jl
#
# PowerIO conversion diagnostics → BMOPFTools `Finding`s.
#
# `from_dss` and `to_dss` each hand a network across the PowerIO boundary and
# get back a list of everything the conversion could not carry. Those arrive as
# powerio diagnostics; this is where they become the same `Finding` records
# every analysis and validation pass in this package produces, so a fidelity
# loss reads the same way as a data quality problem found in the dict.

# powerio's severity ladder (powerio-diag) onto this package's three levels.
# `fatal` is an error that ended the operation; `debug` is an info nobody
# normally prints.
const _POWERIO_SEVERITY = Dict{String,Severity}(
    "debug"   => INFO,
    "info"    => INFO,
    "remark"  => INFO,
    "note"    => INFO,
    "warning" => WARNING,
    "error"   => ERROR,
    "fatal"   => ERROR,
)

# Severity for a diagnostic that carries none. PowerIO.jl reports a handle's
# retained findings as `CODE: message` lines alone, and only the conversion
# entry points carry the record behind the line, so a line-only diagnostic has
# no severity to read and is taken as a fidelity loss.
const _POWERIO_SEVERITY_DEFAULT = WARNING

# Severity name → value, for reading back the records written into `_meta`.
const _SEVERITY_BY_NAME = Dict(string(s) => s for s in (ERROR, WARNING, INFO))

# A powerio diagnostic code: `NAMESPACE.SCOPE.SPECIFIC`, uppercase, no colon.
# Used to decide whether a line's prefix really is a code before splitting it
# off, so an uncoded line keeps its whole text as the message.
const _POWERIO_CODE_RE = r"^[A-Z][A-Z0-9_]*(\.[A-Z][A-Z0-9_]*)+$"

# Code for a diagnostic that arrived without one of its own. Nothing powerio
# 0.9 emits takes this path.
const _POWERIO_UNCODED = "W.PROV.POWERIO_UNCODED"

# Collections a powerio element path can name. `transformer` is here even
# though it is not a component collection (it is subtype-keyed) because the
# writer's transformer diagnostics are the ones that carry a path at all.
const _POWERIO_ELEMENT_CLASSES = Set{String}((COMPONENT_COLLECTIONS...,
    "transformer", "linecode", "wire_data", "line_geometry", "time_series"))

# Unstructured diagnostics still start their message with the component class
# and id (`load ld1: ...`, `voltage source src: ...`). Longest labels come
# first so a multiword class is not mistaken for its first word.
const _POWERIO_MESSAGE_CLASSES = sort!(
    [replace(class, "_" => " ") => class for class in _POWERIO_ELEMENT_CLASSES];
    by=pair -> -length(first(pair)))
push!(_POWERIO_MESSAGE_CLASSES, "dc line" => "dc_branch")

"""
    _split_powerio_line(line) -> (code, message)

Split a powerio diagnostic line at the first `": "`. The code matches
`NAMESPACE.SCOPE.SPECIFIC` and carries no colon of its own, so the first
separator is the right one. A line whose prefix is not a code keeps its whole
text as the message and reports an empty code.
"""
function _split_powerio_line(line::AbstractString)::Tuple{String,String}
    r = findfirst(": ", line)
    r === nothing && return ("", String(line))
    code = String(line[1:prevind(line, first(r))])
    occursin(_POWERIO_CODE_RE, code) || return ("", String(line))
    return (code, String(line[nextind(line, last(r)):end]))
end

"""
    _powerio_element(path, fold_ids) -> (component_type, component_id)

Resolve a powerio `element_path` to a component this package can address. The
writer spells its paths `"<class> <name>"` (`"transformer reg1"`); the reader
uses JSON pointers (`"/transformer/delta_wye/t1/r_series"`). `fold_ids`
lower-cases the name for the `from_dss` direction, where every identifier was
case folded on ingest.
"""
function _powerio_element(path, fold_ids::Bool)::Tuple{Symbol,Union{String,Nothing}}
    path isa AbstractString || return (:network, nothing)
    text = String(path)
    if startswith(text, "/")
        parts = split(text, '/'; keepempty=false)
        isempty(parts) && return (:network, nothing)
        class = replace(String(parts[1]), "~1" => "/", "~0" => "~")
        class == "dc_line" && (class = "dc_branch")
        class in _POWERIO_ELEMENT_CLASSES || return (:network, nothing)
        id_index = class == "transformer" ? 3 : 2
        length(parts) >= id_index || return (:network, nothing)
        name = replace(String(parts[id_index]), "~1" => "/", "~0" => "~")
        isempty(name) && return (:network, nothing)
        return (Symbol(class), fold_ids ? lowercase(name) : name)
    end

    parts = split(text, ' '; limit=2)
    length(parts) == 2 || return (:network, nothing)
    class, name = String(parts[1]), String(parts[2])
    (class in _POWERIO_ELEMENT_CLASSES && !isempty(name)) ||
        return (:network, nothing)
    return (Symbol(class), fold_ids ? lowercase(name) : name)
end

function _powerio_message_element(message::AbstractString,
                                  fold_ids::Bool)::Tuple{Symbol,Union{String,Nothing}}
    head = first(split(String(message), ": "; limit=2))
    for (label, class) in _POWERIO_MESSAGE_CLASSES
        prefix = label * " "
        startswith(head, prefix) || continue
        name = strip(chopprefix(head, prefix))
        # A sentence (`load x has two adjacent coils. …`) has no colon after the name.
        sentence = head == message ? match(r"^(\S+) has ", name) : nothing
        sentence === nothing || (name = sentence[1])
        isempty(name) && return (:network, nothing)
        return (Symbol(class), fold_ids ? lowercase(name) : name)
    end
    return (:network, nothing)
end

# One diagnostic, normalized to the fields this package reads. Handles both
# shapes PowerIO.jl returns: a `Diagnostic`, which forwards its record's fields
# as properties of the line it renders as, and a bare line, which carries a
# code and a message and nothing else.
function _powerio_fields(d)
    hasproperty(d, :code) || return (_split_powerio_line(String(d))...,
                                     nothing, nothing, nothing)
    prop(name) = hasproperty(d, name) && getproperty(d, name) !== nothing ? String(getproperty(d, name)) : nothing
    path = something(prop(:element_path), prop(:target), "")
    return (String(d.code), something(prop(:message), ""),
            prop(:severity), isempty(path) ? nothing : path, prop(:stage))
end

"""
    _powerio_diagnostic_records(diagnostics; fold_ids=false,
        infer_message_elements=true) -> Vector{Dict{String,Any}}

Fold a conversion's diagnostics into one JSON-serializable record per
`(code, severity, component type)` class, ordered by that key. The powerio code
is kept verbatim.

Set `infer_message_elements=false` for failure evidence: only explicit
structured targets/element lists supply component locators. Successful intake
retains its existing legacy message-attribution behavior by default.

Structured aggregates retain their bounded element lists and field associations.
`count` counts source diagnostics contributing to a class; `source_records`
identifies them within the intake. A mixed-class aggregate contributes to more
than one class, so summary totals must deduplicate those references. Omitted
upstream elements remain explicitly unattributed, never guessed.
"""
function _powerio_diagnostic_records(diagnostics;
                                     fold_ids::Bool=false,
                                     infer_message_elements::Bool=true)::Vector{Dict{String,Any}}
    isempty(diagnostics) && return Dict{String,Any}[]

    grouped = Dict{Tuple{String,String,String},Dict{String,Any}}()
    for (source_record, d) in enumerate(diagnostics)
        code, msg, sev, path, stage = _powerio_fields(d)
        isempty(code) && (code = _POWERIO_UNCODED)
        mapped_severity = string(get(_POWERIO_SEVERITY,
            sev === nothing ? "" : lowercase(sev), _POWERIO_SEVERITY_DEFAULT))
        details = hasproperty(d, :details) ? d.details : nothing
        aggregate = details isa AbstractDict && haskey(details, "field") &&
                    get(details, "elements", nothing) isa AbstractVector
        locators = aggregate ? String.(details["elements"]) : [path]
        by_class = Dict{String,Vector{Tuple{Union{String,Nothing},Union{String,Nothing}}}}()
        for locator in locators
            ctype, cid = _powerio_element(locator, fold_ids)
            if cid === nothing && (infer_message_elements || locator !== nothing)
                ctype, cid = _powerio_message_element(
                    locator === nothing ? msg : locator * ": " * msg, fold_ids)
            end
            element = cid === nothing ? locator : "$(ctype) $cid"
            push!(get!(by_class, string(ctype), []), (cid, element))
        end
        incomplete = aggregate && (get(details, "elements_truncated", false) ||
            get(details, "count", length(locators)) != length(locators) || isempty(locators))
        incomplete && get!(by_class, "network", [])
        for (ctype, elements) in by_class
            key = (code, mapped_severity, ctype)
            g = get!(grouped, key) do
                Dict{String,Any}("code" => code, "severity" => mapped_severity,
                    "component_type" => ctype, "source_records" => Int[],
                    "messages" => String[], "elements" => String[], "attributions" => Any[])
            end
            push!(g["source_records"], source_record)
            length(g["messages"]) < 5 && msg ∉ g["messages"] && push!(g["messages"], msg)
            for (_, element) in elements
                element === nothing || element in g["elements"] || push!(g["elements"], element)
            end
            if aggregate
                push!(g["attributions"], Dict{String,Any}(
                    "source_record" => source_record, "field" => details["field"],
                    "elements" => [element for (_, element) in elements if element !== nothing],
                    # This is the total in the source aggregate, not a per-class count.
                    "source_element_count" => get(details, "count", length(locators)),
                    "elements_truncated" => incomplete,
                ))
            end
            if incomplete
                g["attribution_complete"] = false
            end
            stage === nothing || (g["stage"] = stage)
        end
    end
    records = Dict{String,Any}[]
    for key in sort!(collect(keys(grouped)))
        g = grouped[key]
        g["source_records"] = sort!(unique(g["source_records"]))
        n = g["count"] = length(g["source_records"])
        elements = sort!(g["elements"])
        if length(elements) == 1 && get(g, "attribution_complete", true)
            _, cid = _powerio_element(only(elements), false)
            cid === nothing || (g["component_id"] = cid)
        end
        isempty(elements) && delete!(g, "elements")
        isempty(g["attributions"]) && delete!(g, "attributions")
        msgs = g["messages"]
        g["message"] = n == 1 ? first(msgs) : "$n occurrences, e.g. $(first(msgs))"
        n == 1 && delete!(g, "messages")
        push!(records, g)
    end
    return records
end

# The ungrouped upstream record, with owned JSON-safe containers. Shared by
# successful intake provenance and failure evidence; no locators are inferred.
function _powerio_diagnostic_to_dict(d::PowerIO.Diagnostic)
    return Dict{String,Any}(
        "code" => d.code, "severity" => string(d.severity),
        "message" => d.message, "target" => d.target,
        "details" => deepcopy(d.details), "id" => d.id,
        "suggested_action" => d.suggested_action, "related" => copy(d.related),
        "spans" => [Dict("source" => s.source, "byte_start" => s.byte_start,
                         "byte_end" => s.byte_end) for s in d.spans],
    )
end

"""
    powerio_findings(net::Dict{String,Any}; section=:provenance) -> Vector{Finding}
    powerio_findings(records::AbstractVector; section=:provenance) -> Vector{Finding}

The PowerIO conversion diagnostics of a network as [`Finding`](@ref)s: one per
diagnostic class, carrying powerio's own code verbatim, its message, and its
severity mapped onto this package's three levels.

For a network, the records read come from `_meta["powerio_diagnostics"]`, which
[`from_dss`](@ref) writes at ingest and which survives a `write_bmopf` /
`parse_bmopf` round trip under `meta.provenance`. A network that never crossed
the PowerIO boundary yields nothing. [`analyze`](@ref) calls this, so the
findings are already in the [`SummaryReport`](@ref); call it directly to read
them off a network without running the analysis passes.

A powerio diagnostic that carries no severity of its own — the `CODE: message`
lines a handle retains, as opposed to the records the conversion entry points
return — is taken as a `WARNING`.
"""
function powerio_findings(net::Dict{String,Any};
                          section::Symbol=:provenance)::Vector{Finding}
    records = get(get(net, "_meta", Dict{String,Any}()), "powerio_diagnostics", nothing)
    records isa AbstractVector || return Finding[]
    return powerio_findings(records; section=section)
end

function powerio_findings(records::AbstractVector;
                          section::Symbol=:provenance)::Vector{Finding}
    findings = Finding[]
    for r in records
        r isa AbstractDict || continue
        sev = get(_SEVERITY_BY_NAME, String(get(r, "severity", "WARNING")),
                  _POWERIO_SEVERITY_DEFAULT)
        ctype = Symbol(get(r, "component_type", "network"))
        cid   = get(r, "component_id", nothing)
        detail = Dict{String,Any}(k => v for (k, v) in r
                                  if k ∉ ("code", "severity", "message",
                                          "component_type", "component_id"))
        push!(findings, Finding(sev, String(get(r, "code", _POWERIO_UNCODED)),
                                section, ctype,
                                cid isa AbstractString ? String(cid) : nothing,
                                String(get(r, "message", "")),
                                isempty(detail) ? nothing : detail))
    end
    return findings
end

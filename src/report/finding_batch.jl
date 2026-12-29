# report/finding_batch.jl
#
# Many Findings of one code, stored as one entry.
#
# A code raised on most components of a large case costs a message string and a
# detail dictionary per component, although only a few are ever read. A pass that
# expects this collects the component ids and a small evidence record each, and
# hands them over with `_push_batch!`. The message and detail of a component are
# created when it is read.
#
# Inside `analyze` a batch travels through the Finding list as one entry, which
# `_consolidate_findings` turns into the usual roll-up, or into per-component
# Findings below the roll-up threshold. Outside `analyze`, a pass called on its
# own returns per-component Findings as before.

"""
    _FindingBatch(ids, evidence, describe)

The `by_component` table of a roll-up: component id => record with `"message"`
and `"detail"`. A record is built each time it is read, by
`describe(id, evidence[k])`, which returns `(message, detail)`. `describe` must
not refer to the network, because the report would then keep the network alive.
`ids` must not repeat.
"""
struct _FindingBatch{E,F} <: AbstractDict{String,Any}
    ids::Vector{String}
    evidence::E
    describe::F
    order::Vector{Int32}    # ids[order] is sorted
end
_FindingBatch(ids, evidence, describe) =
    _FindingBatch(copy(ids), _trimmed(evidence), describe, Vector{Int32}(sortperm(ids)))

# A copy without the spare capacity a growing vector leaves behind.
_trimmed(v::Vector) = copy(v)
_trimmed(r::Ragged) = Ragged(copy(r.ptr), copy(r.val))

Base.length(b::_FindingBatch) = length(b.ids)

function _batch_record(b::_FindingBatch, k::Integer)
    message, detail = b.describe(b.ids[k], b.evidence[k])
    Dict{String,Any}("message" => message, "detail" => detail)
end

function _batch_position(b::_FindingBatch, id)
    id isa AbstractString || return 0
    at = searchsortedfirst(b.order, id; lt=(k, x) -> b.ids[k] < x)
    at <= length(b) && b.ids[b.order[at]] == id ? Int(b.order[at]) : 0
end

Base.haskey(b::_FindingBatch, id) = _batch_position(b, id) > 0
Base.get(b::_FindingBatch, id, default) = get(() -> default, b, id)
function Base.get(default::Base.Callable, b::_FindingBatch, id)
    k = _batch_position(b, id)
    k > 0 ? _batch_record(b, k) : default()
end
function Base.iterate(b::_FindingBatch, at::Int=1)
    at > length(b) && return nothing
    k = b.order[at]
    (Pair{String,Any}(b.ids[k], _batch_record(b, k)), at + 1)
end

_finding_batch(f::Finding) = f.detail === nothing || f.component_id !== nothing ? nothing :
    (b = get(f.detail, "by_component", nothing); b isa _FindingBatch ? b : nothing)

# The Findings a batch stands for, in the order the pass raised them.
_batch_findings(f::Finding, b::_FindingBatch) = Finding[
    Finding(f.severity, f.code, f.section, f.component_type, b.ids[k],
            b.describe(b.ids[k], b.evidence[k])...) for k in eachindex(b.ids)]

# Set by `analyze`, whose consolidation step understands batches. A pass called
# directly may open an analysis memo of its own, so the memo is not the signal.
const _FINDING_BATCH_KEY = :BMOPFTools_finding_batches
_with_finding_batches(f) = task_local_storage(f, _FINDING_BATCH_KEY, true)
_accepts_finding_batches() = get(task_local_storage(), _FINDING_BATCH_KEY, false)

function _push_batch!(findings::Vector{Finding}, severity, code, section, component_type,
                      ids::Vector{String}, evidence, describe)
    isempty(ids) && return findings
    batch = _FindingBatch(ids, evidence, describe)
    f = Finding(severity, code, section, component_type, nothing, "",
                Dict{String,Any}("by_component" => batch))
    _accepts_finding_batches() ? push!(findings, f) : append!(findings, _batch_findings(f, batch))
end

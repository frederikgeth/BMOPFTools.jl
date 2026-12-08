# Per-run memo for whole-network indices.
#
# Several analysis helpers are called once per component (transformer, winding,
# earthing zone) but derive an index from the whole network: the terminal-role
# sets, the connection records, the source phase relations. Recomputing those
# per component made `analyze` cost grow with components × network size.
#
# `analyze` opens a memo for the duration of the run. Inside it, `_memoized`
# computes each (tag, network) entry once and returns the stored value; outside
# it, `_memoized` simply calls the function, so direct callers see no change.
# The key holds the network by identity, so a different or copied dict gets its
# own entry. Analysis passes read the network and never mutate it, and callers
# must treat a memoized value as read-only.
#
# The memo lives in task-local storage so concurrent analyses on different
# tasks do not share entries.

const _ANALYSIS_MEMO_KEY = :BMOPFTools_analysis_memo

"""
    _with_analysis_memo(f)

Run `f()` with a per-run memo active. A nested call reuses the outer memo.
"""
function _with_analysis_memo(f)
    haskey(task_local_storage(), _ANALYSIS_MEMO_KEY) && return f()
    task_local_storage(f, _ANALYSIS_MEMO_KEY, IdDict{Any,Any}())
end

"True while a per-run memo is active on this task."
_analysis_memo_active() = haskey(task_local_storage(), _ANALYSIS_MEMO_KEY)

"""
    _memoized(f, tag::Symbol, net)

Return `f()`, computed once per `(tag, net)` while a memo is active.
"""
function _memoized(f, tag::Symbol, net)
    memo = get(task_local_storage(), _ANALYSIS_MEMO_KEY, nothing)
    memo === nothing && return f()
    per_net = get!(() -> IdDict{Symbol,Any}(), memo, net)
    get!(f, per_net, tag)
end

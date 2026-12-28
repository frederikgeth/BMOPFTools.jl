# validation/solution_inputs.jl
#
# What the solution checks read, brought into one known form before any check
# runs. A case held in memory and a result from any solver can carry values the
# checks cannot use: a string or `nothing` where a number belongs, a record that
# is not a dictionary, a limit that is NaN. Two rules hold for all of them:
#
#   - no such value raises an exception, because the checks only ever see
#     dictionaries keyed by strings and `Float64` numbers;
#   - no such value reads as a pass, because each one is noted as an unassessed
#     row (`W.SOL.CHECK_UNASSESSED`), with its location.
#
# `solution_check` still guards its body: an exception that gets past this layer
# leaves every check unassessed (`evaluation_error`).
#
# This file also holds the two questions about a result as a whole: what its
# solver status claims, and whether each of its records belongs to the case.

# (check id, reason, location) of a row that was not assessed.
const _UnassessedRow = Tuple{String,String,String}

# ── result ───────────────────────────────────────────────────────────────────

# The blocks of a result that describe the operating point, with the number of
# identifier levels above the record that holds the numbers:
# bus => terminal => {vr, vi}, capacitor => {terminals, q}, losses = {p_loss}.
const _RESULT_RECORD_DEPTH = Dict{String,Int}("bus" => 2, "ground" => 2, "slack_injections" => 2,
    "line" => 2, "switch" => 2, "load" => 2, "generator" => 2, "ibr" => 2, "voltage_source" => 2,
    "transformer" => 2, "capacitor" => 1, "dc_bus" => 2, "dc_branch" => 2,
    "losses" => 0, "custom_injection" => 0)

# Numeric fields of those records (docs/src/results.md). Other fields are
# annotations, which no check reads.
const _RESULT_NUMBERS = Set(["vr", "vi", "vm", "va", "cg_r", "cg_i", "cgm", "cs_r", "cs_i", "cs_mag",
    "cr_fr", "ci_fr", "cm_fr", "cr_to", "ci_to", "cm_to", "cr", "ci", "cm", "crd", "cid", "pd", "qd",
    "crg", "cig", "cri", "cii", "pg", "qg", "ps", "qs", "s", "s_max", "q", "p", "v_dc", "i_dc",
    "p_dc", "p_loss", "q_loss", "p_loss_dc", "s_through"])

# Fields of a transformer record beside its windings. The winding reader
# validates a reported tap itself (`_xfmr_at_solved_tap`).
const _RESULT_TRANSFORMER_TAP = ("tap", "tap_ratio", "tap_binding")

# Other blocks a result may carry (docs/src/results.md). None is a record of the
# operating point. `extras` is free for the producer's own data.
const _RESULT_OTHER_BLOCKS = ("modeled_volt_watt", "modeled_volt_var", "droop_relaxation",
    "droop_law_residual", "complementarity", "opt_profile", "marginal_prices", "duals",
    "global_bound", "operability", "next_steps", "check", "provenance", "initialisation",
    "voltage_floor", "extras")

# Blocks read as id => key => row whose rows are evidence about the controller
# model or the start values, not the operating point.
const _RESULT_ROW_BLOCKS = ("modeled_volt_watt", "modeled_volt_var", "droop_relaxation", "initialisation")

_is_absent(x) = x === nothing || x === missing
_string_keys(d::AbstractDict) = Dict{String,Any}(string(k) => v for (k, v) in d)

# A reported number, or `nothing` for a value that is not one. A non-finite
# number stays: `E.SOL.NAN_IN_RESULT` reports it.
_reported_number(x) = x isa Real && !(x isa Bool) ? try Float64(x) catch; nothing end : nothing

_finite_number(x) = (n = _reported_number(x); n !== nothing && isfinite(n) ? n : nothing)
# A solver status as `MOI` spells it, or `nothing` for a value that names none.
function _status_name(x)
    x isa Union{AbstractString,Symbol,Enum} || return nothing
    name = uppercase(strip(string(x)))
    return isempty(name) ? nothing : name
end

"""
    _readable_result(result) -> (readable, malformed)

A copy of `result` in which every record of the operating point is a
`Dict{String,Any}` and every numeric field a `Float64`. An absent value
(`nothing`, `missing`) is left out. A value of another kind is left out too, and
its path is listed in `malformed`. Statuses are trimmed and in upper case. The other blocks are shared, not copied.
"""
function _readable_result(result::AbstractDict)
    out = _string_keys(result)
    malformed = String[]
    for (block, depth) in _RESULT_RECORD_DEPTH
        haskey(out, block) || continue
        record = _readable_record(out[block], block, depth, block == "transformer", malformed)
        record === nothing ? delete!(out, block) : (out[block] = record)
    end
    for block in _RESULT_ROW_BLOCKS
        rows = get(out, block, nothing)
        rows isa AbstractDict || (delete!(out, block); continue)
        # A start value that is not a number is not one of the point's values.
        read_row(row) = block == "initialisation" ?
            filter(kv -> _reported_number(last(kv)) !== nothing, _string_keys(row)) : _string_keys(row)
        out[block] = Dict{String,Any}(string(id) => Dict{String,Any}(string(k) => read_row(row)
            for (k, row) in rec if row isa AbstractDict) for (id, rec) in rows if rec isa AbstractDict)
    end
    # What the result says of itself. A statement in another type is not ignored:
    # it is malformed, so the verdict cannot pass on it.
    for (key, read) in (("termination_status", _status_name), ("primal_status", _status_name),
                        ("feasible", x -> x isa Bool ? x : nothing), ("result_count", x -> _finite_number(x) === nothing ? nothing : x))
        value = pop!(out, key, nothing)
        _is_absent(value) && continue
        statement = read(value)
        statement === nothing ? push!(malformed, key) : (out[key] = statement)
    end
    return out, sort!(malformed)
end

function _readable_record(node, path, depth, is_transformer, malformed)
    _is_absent(node) && return nothing
    node isa AbstractDict || (push!(malformed, path); return nothing)
    out = Dict{String,Any}()
    for (k, v) in node
        key = string(k); where = "$path.$key"
        if is_transformer && key in _RESULT_TRANSFORMER_TAP
            _is_absent(v) || (out[key] = v)
        elseif _is_absent(v)
            continue
        elseif depth > 0 || v isa AbstractDict && !(key in _RESULT_NUMBERS)
            record = _readable_record(v, where, depth - 1, is_transformer, malformed)
            record === nothing || (out[key] = record)
        elseif key in _RESULT_NUMBERS
            number = _reported_number(v)
            number === nothing ? push!(malformed, where) : (out[key] = number)
        else
            out[key] = v
        end
    end
    return out
end

# ── solver status ────────────────────────────────────────────────────────────

# Termination statuses, as `solve_opf` writes them (the names of
# `MOI.TerminationStatusCode`), by what they say about the returned point. The
# statuses that claim a solution, and those that report an infeasible or
# unbounded problem, are the ones `solve_guidance.jl` lists.
const _STATUS_FAILED = ("ALMOST_DUAL_INFEASIBLE", "OPTIMIZE_NOT_CALLED", "NUMERICAL_ERROR",
    "INVALID_MODEL", "INVALID_OPTION", "OTHER_ERROR")
const _STATUS_STOPPED_EARLY = ("ITERATION_LIMIT", "TIME_LIMIT", "NODE_LIMIT", "SOLUTION_LIMIT",
    "MEMORY_LIMIT", "OBJECTIVE_LIMIT", "OTHER_LIMIT", "SLOW_PROGRESS", "INTERRUPTED")

"""
    _solver_status_class(termination_status) -> Symbol

What a reported termination status says about the point beside it. This is the
only place where the solution checks interpret a status:

- `:solution`: the solver reports a solution, possibly to reduced accuracy;
- `:not_a_solution`: it reports an infeasible or unbounded problem, iterates
  that diverged (`NORM_LIMIT`), or an error;
- `:stopped_early`: it stopped at a limit, so only its primal status says
  whether the point is acceptable;
- `:not_reported`: no status, or the `"UNKNOWN"` an exchange file writes for one;
- `:unrecognized`: any other string, treated as `:stopped_early`.
"""
function _solver_status_class(status)
    (_is_absent(status) || status == "UNKNOWN") && return :not_reported
    status in _SOLVE_SUCCESS_STATUSES && return :solution
    status in _STATUS_STOPPED_EARLY && return :stopped_early
    (status in _STATUS_FAILED || status in _SOLVE_INFEASIBLE_STATUSES ||
     status in _SOLVE_UNBOUNDED_STATUSES) && return :not_a_solution
    return :unrecognized
end

# How the result describes its own point: whether there is a candidate to check,
# whether the solver claims it feasible, and, when the result itself says that the
# point is not a solution, the statement that says so (`disclaimer`).
function _solver_claim(result)
    status = get(result, "termination_status", nothing)
    primal = get(result, "primal_status", nothing)
    class = _solver_status_class(status)
    count = get(result, "result_count", nothing)
    # Without any status the values are all there is to go by.
    unstated = class === :not_reported && primal === nothing
    acceptable = primal === nothing ? class === :solution : primal in _FEASIBLE_PRIMAL_STATUSES
    has_candidate = acceptable || primal == "INFEASIBLE_POINT" || (unstated && !isempty(_record(result, "bus")))
    disclaimer = class === :not_a_solution ? "termination_status = $status" :
        !acceptable && !unstated ? (primal === nothing ? "termination_status = $status" : "primal_status = $primal") :
        get(result, "feasible", nothing) === false ? "feasible = false" :
        count !== nothing && count < 1 ? "result_count = $count" : nothing
    return (; status=something(status, "UNKNOWN"), primal, class, has_candidate, acceptable, unstated, disclaimer)
end

# ── records that are not in the case ─────────────────────────────────────────

"""
    _records_not_in_case(net, result, xfmr_units) -> Vector{String}

The paths of the records of a readable `result` that the case has no counterpart
for: an element, terminal, coil or winding it does not declare, an earth current
at a terminal it does not earth, or a block of element records the profiler does
not know. No check reads them, so whatever they claim is unchecked.
"""
function _records_not_in_case(net, result, xfmr_units)
    foreign = String[]
    labels = _neutral_labels(net); roles = _terminal_roles(net)
    names(x, key) = Set{String}(string(t) for t in _case_list(x, key))
    declared(bus) = names(_record(_record(net, "bus"), bus), "terminal_names")
    earthed = Set{_Node}(_resid_earthed_terminals(net, roles))
    # `keys_of(id, element)` gives the keys the record may have, or `nothing`
    # where the case does not say (another check reports that element).
    function compare(block, elements, keys_of)
        for (id, rec) in _record(result, block)
            rec isa AbstractDict && !isempty(rec) || continue
            element = get(elements, id, nothing)
            if element === nothing
                push!(foreign, "$block.$id"); continue
            end
            allowed = keys_of(id, element)
            allowed === nothing && continue
            for (key, sub) in rec
                sub isa AbstractDict && !isempty(sub) && !(key in allowed) && push!(foreign, "$block.$id.$key")
            end
        end
    end
    buses = _record(net, "bus")
    compare("bus", buses, (id, _) -> declared(id))
    compare("slack_injections", buses, (id, _) -> declared(id))
    compare("ground", buses, (id, _) -> Set(t for (b, t) in earthed if b == id))
    compare("line", _record(net, "line"), (_, x) -> union(names(x, "terminal_map_from"), ("ground", "loss")))
    compare("switch", _record(net, "switch"), (_, x) -> names(x, "terminal_map_from"))
    for (family, key, _, _, _) in _RESID_DEVICE_FIELDS
        compare(key, _record(net, key), function (_, x)
            coils = _resid_expected_coils(family, x, _resid_coils(family, x, net, labels, roles))
            coils === nothing && return nothing
            allowed = Set{String}(first(c) for c in coils)
            return family === :ibr && haskey(x, "dc_bus") ? push!(allowed, "dc_port") : allowed
        end)
    end
    compare("capacitor", _record(net, "capacitor"), (_, _) -> ("terminals",))
    for (id, rec) in _record(result, "capacitor")
        element = get(_record(net, "capacitor"), id, nothing)
        element === nothing && continue
        for t in keys(_record(rec, "terminals"))
            t in names(element, "terminal_map") || push!(foreign, "capacitor.$id.terminals.$t")
        end
    end
    compare("dc_bus", _record(net, "dc_bus"), (_, x) -> names(x, "terminal_names"))
    compare("dc_branch", _record(net, "dc_branch"),
            (_, x) -> union(Set(string.(eachindex(_case_list(x, "terminal_map_from")))), ("loss",)))
    units = Dict(u.id => u for u in xfmr_units)
    compare("transformer", units, (_, u) -> u.states === nothing ? nothing :
        union(Set{String}(s.winding.side for s in u.states), ("ground", "loss")))
    for (id, unit) in units
        unit.states === nothing && continue
        rec = _record(_record(result, "transformer"), id)
        for side in Set(s.winding.side for s in unit.states), (k, leaf) in _record(rec, side)
            leaf isa AbstractDict && !isempty(leaf) || continue
            any(s -> s.winding.side == side && string(s.winding.k) == k, unit.states) ||
                push!(foreign, "transformer.$id.$side.$k")
        end
    end
    # A block of records under a name the profiler does not know, such as the
    # devices of a custom formulation. A scalar is an annotation.
    for (block, value) in result
        (haskey(_RESULT_RECORD_DEPTH, block) || block in _RESULT_OTHER_BLOCKS) && continue
        value isa AbstractDict && any(v -> v isa AbstractDict && !isempty(v), values(value)) && push!(foreign, block)
    end
    return sort!(foreign)
end

const _FOREIGN_RECORD_EXAMPLES = 20

function _check_records_in_case!(findings, net, result, xfmr_units)
    foreign = _records_not_in_case(net, result, xfmr_units)
    isempty(foreign) && return foreign
    n = length(foreign)
    push!(findings, Finding(WARNING, "W.SOL.RECORD_NOT_IN_CASE", :solution, :network, nothing,
        "$n record(s) of the result have no counterpart in the case, so no check reads them: " *
        join(foreign[1:min(end, 3)], ", ") * (n > 3 ? ", …" : "") *
        ". Check that the result belongs to this case.",
        Dict{String,Any}("n_records" => n, "records" => foreign[1:min(end, _FOREIGN_RECORD_EXAMPLES)])))
    return foreign
end

# ── case ─────────────────────────────────────────────────────────────────────

const _CASE_COLLECTIONS = ("bus", "voltage_source", "linecode", "line", "switch", "load", "generator",
    "ibr", "shunt", "capacitor", "control_profile", "dc_bus", "dc_branch", "dc_grounding")
# Their records enter Kirchhoff's current law, so it is incomplete without them.
# The fields that place a record in the network: identifiers, and lists of them.
const _CASE_NAME_FIELDS = ("bus", "bus_from", "bus_to", "dc_bus", "linecode", "control_profile", "topology",
    "configuration")
const _CASE_NAME_LISTS = ("terminal_names", "perfectly_grounded_terminals", "terminal_map",
    "terminal_map_from", "terminal_map_to", "dc_terminal_map")
const _CASE_KCL_COLLECTIONS = ("bus", "voltage_source", "linecode", "line", "switch", "load",
    "generator", "ibr", "shunt", "capacitor", "transformer")

const _CASE_SETPOINTS = ("v_magnitude", "v_angle")
_is_numbers(v) = _is_absent(v) || _is_number(v) || v isa AbstractVector && all(_is_number, v)

# The first field of `record` that should name something and does not, or nothing.
function _unreadable_name(record)
    for field in _CASE_NAME_FIELDS
        value = get(record, field, nothing)
        _is_absent(value) || value isa Union{AbstractString,Symbol} || return field
    end
    for field in _CASE_NAME_LISTS
        value = get(record, field, nothing)
        _is_absent(value) || value isa AbstractVector && all(x -> x isa AbstractString, value) || return field
    end
    return nothing
end

# The limits that `solution_check` compares, with the value that means "no
# limit". The transformer ratings are read by `_xfmr_rating_entries`, and the
# angle bounds of a line by their own rule.
const _CASE_LIMITS = (
    ("bus", (("v_min", -Inf), ("v_max", Inf), ("vpn_min", -Inf), ("vpn_max", Inf), ("vpp_min", -Inf),
        ("vpp_max", Inf), ("vn_max", Inf), ("vpos_min", -Inf), ("vpos_max", Inf), ("vneg_max", Inf), ("vzero_max", Inf),
        ("vuf_max", Inf), ("lvur_max", Inf), ("pvur_max", Inf), ("va_diff_min", -Inf), ("va_diff_max", Inf))),
    ("line", (("i_max", Inf), ("s_max", Inf))),
    ("linecode", (("i_max", Inf), ("s_max", Inf))),
    ("switch", (("i_max", Inf), ("s_max", Inf))),
    ("generator", (("p_min", -Inf), ("p_max", Inf), ("q_min", -Inf), ("q_max", Inf), ("s_max", Inf), ("i_max", Inf))),
    ("ibr", (("p_min", -Inf), ("p_max", Inf), ("q_min", -Inf), ("q_max", Inf), ("s_max", Inf), ("i_max", Inf))),
    ("dc_bus", (("v_dc_min", -Inf), ("v_dc_max", Inf), ("vdc_ln_min", -Inf), ("vdc_ln_max", Inf),
        ("vdc_ll_min", -Inf), ("vdc_ll_max", Inf))),
    ("dc_branch", (("i_max", Inf), ("p_max", Inf))),
)

# A declared limit that a comparison can use: a number, or the infinity that
# means "no limit".
_usable_limit(x, none) = x isa Real && !(x isa Bool) && !isnan(x) && (isfinite(x) || x == none)

# A vector field of a case record; anything else reads as empty.
_case_list(record, key) = (v = record isa AbstractDict ? get(record, key, nothing) : nothing;
                           v isa AbstractVector ? v : Any[])
# A numeric field of a case record, one entry per element, as `Float64`. An
# entry that is not a finite number is NaN, which every reader treats as "not
# assessed"; an absent field is empty.
_case_numbers(record, key) = (v = get(record, key, nothing); _is_absent(v) ? Float64[] :
    v isa AbstractVector ? Float64[_evidence(x) for x in v] : [_evidence(v)])
# The power setpoints of a load. An infinite entry stays: it is a requirement that
# no result meets, not a value that could not be read.
_load_setpoints(record, key) = (v = get(record, key, nothing); _is_absent(v) ? Float64[] :
    Float64[something(_reported_number(x), NaN) for x in (v isa AbstractVector ? v : [v])])
# A limit field, whose infinities are meaningful. Its unusable entries were
# replaced by `_readable_case`.
_case_limits(record, key) = (v = get(record, key, nothing); _is_absent(v) ? Float64[] :
    v isa AbstractVector ? Float64[x for x in v] : [Float64(v)])

"""
    _readable_case(net) -> (readable, unassessed, incomplete)

A copy of the case `net` whose collections and records are `Dict{String,Any}`
and whose limits are usable numbers. A collection or record that is not a
dictionary, or whose bus or terminals are not names, is left out, and a limit entry that is not a number, is NaN, or is
infinite in the direction that means no value would satisfy it is replaced by
"no limit"; each is listed in `unassessed`. `incomplete` says whether a record
left out carries current, so that Kirchhoff's current law cannot be evaluated.
Records without a change are shared.
"""
function _readable_case(net::AbstractDict)
    out = _string_keys(net)
    unassessed = _UnassessedRow[]
    # Refused everywhere else, so not read as "no limit" here; the null is dropped below.
    for (id, field) in sort!(_null_limit_arrays(net))
        push!(unassessed, ("declared_bounds_and_ratings", "unusable_limit", "bus '$id' $field"))
    end
    incomplete = false
    function unreadable(collection, where)
        push!(unassessed, ("declared_bounds_and_ratings", "unreadable_case_record", where))
        incomplete |= collection in _CASE_KCL_COLLECTIONS
    end
    function read_collection(raw, collection, where)
        _is_absent(raw) && return nothing
        raw isa AbstractDict || (unreadable(collection, where); return nothing)
        records = Dict{String,Any}()
        for (id, r) in raw
            if !(r isa AbstractDict)
                unreadable(collection, "$where '$id'"); continue
            end
            record = r isa Dict{String,Any} ? r : _string_keys(r)
            any(_is_absent, values(record)) && (record = _without_absent(record))
            # A setpoint that is not a number is NaN, which the source check reports.
            if collection == "voltage_source" && any(f -> !_is_numbers(get(record, f, nothing)), _CASE_SETPOINTS)
                record = merge(record, Dict{String,Any}(f => _case_numbers(record, f)
                                                        for f in _CASE_SETPOINTS if haskey(record, f)))
            end
            field = _unreadable_name(record)
            field === nothing ? (records[string(id)] = record) : unreadable(collection, "$where '$id' $field")
        end
        return records
    end
    for collection in _CASE_COLLECTIONS
        haskey(out, collection) || continue
        records = read_collection(out[collection], collection, collection)
        records === nothing ? delete!(out, collection) : (out[collection] = records)
    end
    get(out, "_meta", nothing) isa AbstractDict || delete!(out, "_meta")
    if haskey(out, "transformer")
        families = out["transformer"]
        if families isa AbstractDict
            kept = Dict{String,Any}()
            for (subtype, sub) in families
                records = read_collection(sub, "transformer", "transformer $subtype")
                records === nothing || (kept[string(subtype)] = records)
            end
            out["transformer"] = kept
        else
            _is_absent(families) || unreadable("transformer", "transformer")
            delete!(out, "transformer")
        end
    end
    for (collection, fields) in _CASE_LIMITS
        records = get(out, collection, nothing)
        records isa AbstractDict || continue
        cleaned = Dict{String,Any}()
        for (id, record) in records, (field, none) in fields
            value = get(record, field, nothing)
            bad, usable = _usable_limits(value, field, none)
            isempty(bad) && continue
            get!(() -> copy(record), cleaned, id)[field] = usable
            for entry in bad, owner in _limit_owners(out, collection, id, field, entry)
                push!(unassessed, ("declared_bounds_and_ratings", "unusable_limit", "$owner $field$entry"))
            end
        end
        isempty(cleaned) || (out[collection] = merge(Dict{String,Any}(records), cleaned))
    end
    return out, unassessed, incomplete
end

# A record without its null fields, which state nothing. The null of `s_max` is
# kept for the rule in `_usable_limits`.
_without_absent(record) = filter(kv -> !_is_absent(last(kv)) || first(kv) == "s_max" && last(kv) === nothing, record)

# The entries of a limit that cannot be used, as `"[k]"` or `""` for a whole
# field, and the field without them. A null field declares no limit, except
# `s_max`, whose null is refused; a null entry of `s_max` or of a voltage limit
# array means "no limit" (`io/unlimited_ratings.jl`).
function _usable_limits(value, field, none)
    _is_absent(value) && return field == "s_max" && value !== nothing ? ([""], none) : (String[], value)
    value isa AbstractVector || return _usable_limit(value, none) ? (String[], value) : ([""], none)
    ok(x) = _usable_limit(x, none) || (haskey(_NO_LIMIT_VALUE, field) && x === nothing)
    bad = ["[$k]" for (k, x) in enumerate(value) if !ok(x)]
    return bad, isempty(bad) ? value : Any[_usable_limit(x, none) ? x : none for x in value]
end

# Who an unusable limit belongs to. A linecode limits nothing itself: it counts
# once for every line that takes the entry from it.
function _limit_owners(net, collection, id, field, entry)
    collection == "linecode" || return ["$collection '$id'"]
    k = entry == "" ? 1 : parse(Int, entry[2:end-1])
    return ["line '$lid' (linecode '$id')" for (lid, line) in _record(net, "line")
            if get(line, "linecode", nothing) == id && k <= length(_case_list(line, "terminal_map_from")) &&
               _limit_entry(get(line, field, nothing), k) === nothing]
end
_limit_entry(v, k) = v isa AbstractVector ? get(v, k, nothing) : _is_absent(v) ? nothing : v

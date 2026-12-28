# io/solution_exchange.jl
#
# The OPF solution exchange file (format `BMOPFTools.opf_solution/1`, schema
# `schemas/opf-solution.schema.json`): one solution of a case as a solver
# claims it, in strict JSON, bound to the case by its fingerprint. It is the
# analogue of a QPLIB `.sol` file for multiconductor OPF, so that a solution
# from any solver can be stored, exchanged and checked against its case with
# `profile_solution`.
#
# The file separates what a checker needs from what it can recompute:
#
#   primal    the minimal primal point: terminal voltages, device coil
#             currents, switch and earth currents, line end currents,
#             transformer winding currents and free taps, DC voltages and
#             currents. Every circuit equation the profiler checks reads only
#             these values and the case.
#   derived   everything else the result dictionary carries (magnitudes,
#             device powers, losses, capacitor records, the optimization
#             profile), in the result's own layout. Optional.
#
# A reader merges `derived` over `primal` and gets the result dictionary
# back. Strict JSON: an unavailable value is `null`, never a NaN or Infinity
# token, and every float is written as the shortest decimal that reads back
# to the same Float64 (io/strict_json.jl reads it so), so a round trip is
# exact.

const _SOLUTION_FORMAT = "BMOPFTools.opf_solution/1"
const _SOLUTION_SCHEMA_PATH = joinpath(dirname(dirname(@__DIR__)), "schemas",
                                       "opf-solution.schema.json")
const _SOLUTION_SCHEMA = Ref{Any}(nothing)

# Primal leaf fields of the families keyed component id → key → record.
const _PRIMAL_LEAF_FIELDS = Dict{String,Tuple{Vararg{String}}}(
    "bus" => ("vr", "vi"),
    "line" => ("cr_fr", "ci_fr", "cr_to", "ci_to"),
    "switch" => ("cr", "ci"),
    "ground" => ("cg_r", "cg_i"),
    "load" => ("crd", "cid"),
    "generator" => ("crg", "cig"),
    "ibr" => ("cri", "cii"),
    "voltage_source" => ("cr", "ci"),
    "dc_bus" => ("v_dc",),
    "dc_branch" => ("i_dc",),
)
const _PRIMAL_TRANSFORMER_SCALARS = ("tap", "tap_ratio")
const _PRIMAL_TRANSFORMER_WINDING = r"^(fr|to|w[1-9][0-9]*)$"
const _PRIMAL_FAMILIES = (sort!(collect(keys(_PRIMAL_LEAF_FIELDS)))..., "transformer")

# Result keys that the envelope holds, not the primal or derived blocks.
const _SOLUTION_ENVELOPE_KEYS = ("termination_status", "primal_status", "result_count",
    "feasible", "objective", "solve_time", "provenance", "duals", "global_bound",
    "operability")
const _SOLUTION_PROVENANCE_KEYS = ("format", "package", "case_sha256", "case_hash_method",
    "t_index", "problem", "objective", "solver")
const _FEASIBLE_PRIMAL_STATUSES = ("FEASIBLE_POINT", "NEARLY_FEASIBLE_POINT",
                                   "ALMOST_FEASIBLE_POINT")

function _solution_schema()
    if _SOLUTION_SCHEMA[] === nothing
        _SOLUTION_SCHEMA[] = JSONSchema.Schema(read(_SOLUTION_SCHEMA_PATH, String))
    end
    return _SOLUTION_SCHEMA[]
end

# A value as strict JSON stores it: non-finite numbers and `missing` become
# `nothing` (null), other numbers Int or Float64, symbols strings, tuples
# arrays. Float64 conversion of a Float32 or a Rational is exact or the
# nearest double; Float64 values pass through unchanged.
function _strict_json_value(x)
    x === nothing && return nothing
    x === missing && return nothing
    x isa Bool && return x
    x isa Integer && return Int(x)
    x isa Real && return isfinite(x) ? Float64(x) : nothing
    x isa Union{AbstractString,Symbol,AbstractChar} && return string(x)
    x isa AbstractDict && return Dict{String,Any}(string(k) => _strict_json_value(v) for (k, v) in x)
    x isa Union{AbstractVector,Tuple} && return Any[_strict_json_value(v) for v in x]
    return string(x)
end

_plain_dict(x) = x isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in x) : x

# Split one family block of the result into its primal and derived parts.
function _split_family(family::String, block::AbstractDict)
    primal = Dict{String,Any}(); derived = Dict{String,Any}()
    for (id, rec) in block
        id = string(id)
        if !(rec isa AbstractDict)
            derived[id] = rec
            continue
        end
        p = Dict{String,Any}(); d = Dict{String,Any}()
        if family == "transformer"
            for (key, value) in rec
                key = string(key)
                if key in _PRIMAL_TRANSFORMER_SCALARS
                    p[key] = value
                elseif occursin(_PRIMAL_TRANSFORMER_WINDING, key) && value isa AbstractDict
                    pw = Dict{String,Any}(); dw = Dict{String,Any}()
                    for (k, leg) in value
                        _split_leaf!(pw, dw, string(k), leg, ("cr", "ci"))
                    end
                    p[key] = pw
                    isempty(dw) || (d[key] = dw)
                else
                    d[key] = value
                end
            end
        else
            for (key, leaf) in rec
                _split_leaf!(p, d, string(key), leaf, _PRIMAL_LEAF_FIELDS[family])
            end
        end
        primal[id] = p
        isempty(d) || (derived[id] = d)
    end
    return primal, derived
end

# A record whose fields include the primal fields goes to the primal block
# (those fields only, each present, null when absent); its other fields, and
# any record without primal fields (a line's `ground` or `loss` entry), go to
# the derived block.
function _split_leaf!(p, d, key, leaf, fields)
    if leaf isa AbstractDict && any(f -> haskey(leaf, f), fields)
        p[key] = Dict{String,Any}(f => get(leaf, f, nothing) for f in fields)
        rest = Dict{String,Any}(string(k) => v for (k, v) in leaf if !(string(k) in fields))
        isempty(rest) || (d[key] = rest)
    else
        d[key] = leaf
    end
end

function _first_nonfinite(node, path)
    if node === nothing
        return path
    elseif node isa Real && !(node isa Bool)
        return isfinite(node) ? nothing : path
    elseif node isa AbstractDict
        for k in sort!(collect(keys(node)); by=string)
            hit = _first_nonfinite(node[k], "$path.$k")
            hit === nothing || return hit
        end
    elseif node isa AbstractVector
        for (i, v) in enumerate(node)
            hit = _first_nonfinite(v, "$path[$i]")
            hit === nothing || return hit
        end
    end
    return nothing
end

"""
    solution_document(result; case=nothing, t_index=1, problem="opf",
                      solver_version=nothing, tolerances=nothing) -> Dict{String,Any}

Convert a result dictionary to an OPF solution exchange document (format
`BMOPFTools.opf_solution/1`), the dictionary that [`write_solution`](@ref)
writes as JSON. The document is validated against
`schemas/opf-solution.schema.json`.

The case fingerprint is read from `result["provenance"]`, which
[`solve_opf`](@ref) writes. For a result without provenance, such as one
from another solver read with [`read_result`](@ref), pass the case it was
solved on as `case` (and `t_index` for a time-series case); the fingerprint
is then computed from it, and `problem` names the problem solved.
`solver_version` and `tolerances` (a dictionary of named tolerances the
producer states) are recorded under `producer`.

Throws an `ArgumentError` when the result claims a feasible point and a
primal value is missing or not finite, and when the result already names
another case than `case` or a case that cannot be confirmed to be `case`. A
result bound with the older fingerprint method `BMOPFTools.case_sha256/2` is
accepted when it matches `case` under that method, and is written with the
current one; without `case`, the recorded fingerprint and method are kept.
"""
function solution_document(result::AbstractDict; case::Union{AbstractDict,Nothing}=nothing,
                           t_index::Integer=1, problem::AbstractString="opf",
                           solver_version::Union{AbstractString,Nothing}=nothing,
                           tolerances::Union{AbstractDict,Nothing}=nothing)::Dict{String,Any}
    prov = get(result, "provenance", nothing)
    prov = prov isa AbstractDict ? _plain_dict(prov) : Dict{String,Any}()
    bound = get(result, "global_bound", nothing)
    if case !== nothing
        snap = is_timeseries(case) ? get_snapshot(case, t_index) : case
        fingerprint = case_sha256(snap)
        recorded = get(prov, "case_sha256", nothing)
        if recorded !== nothing
            outcome, reason = _compare_fingerprint(snap, recorded,
                get(prov, "case_hash_method", nothing), fingerprint)
            outcome === :unconfirmed && throw(ArgumentError(
                "in the result's provenance, $reason; solve the case again to bind a result to it"))
            outcome === :differs && throw(ArgumentError(
                "the result's provenance names case $recorded, not the case supplied ($fingerprint)"))
            # The bound of the same solve names the case by the same fingerprint.
            if bound isa AbstractDict && get(bound, "case_sha256", nothing) == recorded
                bound = _plain_dict(bound)
                bound["case_sha256"] = fingerprint
            end
        end
        prov["case_sha256"] = fingerprint
        prov["case_hash_method"] = _CASE_FINGERPRINT_METHOD
        prov["t_index"] = Int(t_index)
    end
    get(prov, "case_sha256", nothing) isa AbstractString || throw(ArgumentError(
        "the result carries no case fingerprint (provenance.case_sha256); pass the case " *
        "it was solved on as `case`"))

    primal_status = get(result, "primal_status", nothing)
    feasible = get(result, "feasible", nothing)
    feasible isa Bool || (feasible = primal_status in _FEASIBLE_PRIMAL_STATUSES)
    solver = _plain_dict(get(prov, "solver", Dict{String,Any}()))
    solver isa AbstractDict || (solver = Dict{String,Any}())
    options = get(solver, "options", Dict{String,Any}())
    package = get(prov, "package", nothing)

    producer = Dict{String,Any}(
        "package" => package isa AbstractDict ?
            Dict{String,Any}("name" => get(package, "name", nothing),
                             "version" => get(package, "version", nothing)) :
            Dict{String,Any}("name" => nothing, "version" => nothing),
        "solver" => Dict{String,Any}("name" => get(solver, "name", nothing),
            "version" => something(solver_version, get(solver, "version", nothing), Some(nothing)),
            "options" => options isa AbstractDict ? options : Dict{String,Any}()),
        "tolerances" => something(tolerances, get(solver, "tolerances", nothing),
                                  Dict{String,Any}()),
        "settings" => Dict{String,Any}(string(k) => v for (k, v) in prov
                                       if !(string(k) in _SOLUTION_PROVENANCE_KEYS)),
    )
    haskey(result, "solve_time") && (producer["solve_time_s"] = result["solve_time"])

    primal = Dict{String,Any}(); derived = Dict{String,Any}()
    for (key, value) in result
        key = string(key)
        key in _SOLUTION_ENVELOPE_KEYS && continue
        if key in _PRIMAL_FAMILIES && value isa AbstractDict
            p, d = _split_family(key, value)
            primal[key] = p
            isempty(d) || (derived[key] = d)
        else
            derived[key] = value
        end
    end
    haskey(primal, "bus") || (primal["bus"] = Dict{String,Any}())

    doc = Dict{String,Any}(
        "format" => _SOLUTION_FORMAT,
        "case" => Dict{String,Any}("sha256" => prov["case_sha256"],
            "hash_method" => get(prov, "case_hash_method", nothing),
            "t_index" => get(prov, "t_index", 1)),
        "problem" => string(get(prov, "problem", problem)),
        "objective" => Dict{String,Any}("kind" => get(prov, "objective", nothing),
                                        "value" => get(result, "objective", nothing)),
        "producer" => producer,
        "writer" => Dict{String,Any}("name" => "BMOPFTools", "version" => _BMOPFTOOLS_VERSION),
        "claim" => Dict{String,Any}(
            "termination_status" => string(get(result, "termination_status", "UNKNOWN")),
            "primal_status" => primal_status === nothing ? nothing : string(primal_status),
            "result_count" => get(result, "result_count", nothing),
            "feasible" => feasible),
        "primal" => primal,
    )
    isempty(derived) || (doc["derived"] = derived)
    haskey(result, "duals") && (doc["duals"] = result["duals"])
    haskey(result, "global_bound") &&
        (doc["evidence"] = Dict{String,Any}("global_bound" => bound))

    # Checked before the non-finite values become null, so that a NaN in a
    # claimed-feasible point is refused rather than written as unavailable.
    if feasible
        hit = _first_nonfinite(primal, "primal")
        hit === nothing || throw(ArgumentError(
            "the result claims a feasible point, but the primal value at $hit is " *
            "missing or not finite"))
    end
    doc = _strict_json_value(doc)
    _validate_solution_document(doc)
    return doc
end

function _validate_solution_document(doc)
    doc isa AbstractDict || throw(ArgumentError("an OPF solution file is a JSON object"))
    format = get(doc, "format", nothing)
    if format != _SOLUTION_FORMAT
        hint = format === nothing ?
            " (a file without a format field may be a result written by write_result; read it with read_result)" : ""
        throw(ArgumentError("not an OPF solution file of format $_SOLUTION_FORMAT: " *
                            "format is $(repr(format))$hint"))
    end
    issue = JSONSchema.validate(_solution_schema(), doc)
    issue === nothing || throw(ArgumentError(
        "the OPF solution file does not conform to schemas/opf-solution.schema.json: " *
        first(sprint(show, issue), 2000)))
    if get(doc["claim"], "feasible", false) === true
        hit = _first_nonfinite(doc["primal"], "primal")
        hit === nothing || throw(ArgumentError(
            "the OPF solution file claims a feasible point, but the primal value at $hit is null"))
    end
    return doc
end

"""
    write_solution(result, dest; indent=2, kwargs...)

Write a result dictionary as an OPF solution exchange file (format
`BMOPFTools.opf_solution/1`, schema `schemas/opf-solution.schema.json`):
strict JSON, with `null` for every unavailable value and every float written
so that it reads back to the same Float64. `dest` is a path or an `IO`.
The keyword arguments are those of [`solution_document`](@ref); pass
`case=net` for a result that carries no provenance. Read the file back with
[`read_solution`](@ref).

The file is evidence for [`profile_solution`](@ref) to check against the
case, not a certificate.
"""
function write_solution(result::AbstractDict, io::IO; indent::Union{Int,Nothing}=2, kwargs...)
    doc = solution_document(result; kwargs...)
    _write_strict_json(io, doc, indent, 0)
    println(io)
    return nothing
end

# Strict JSON writer for a document of `_strict_json_value` values. Object
# keys are sorted, so the same solution always gives the same bytes. A float
# is written as Julia's shortest round-trip decimal (`repr`), which keeps
# the sign of -0.0 and always has a fraction or exponent, so it reads back
# as the same Float64, never as an integer.
function _write_strict_json(io::IO, x, indent, level)
    if x === nothing
        print(io, "null")
    elseif x isa Bool
        print(io, x ? "true" : "false")
    elseif x isa Int
        print(io, x)
    elseif x isa Float64
        isfinite(x) || throw(ArgumentError("strict JSON has no $(x) value"))
        print(io, repr(x))
    elseif x isa String
        JSON3.write(io, x)
    elseif x isa AbstractDict
        isempty(x) && return print(io, "{}")
        print(io, '{')
        for (i, k) in enumerate(sort!(collect(keys(x))))
            i > 1 && print(io, ',')
            _strict_json_newline(io, indent, level + 1)
            JSON3.write(io, k)
            print(io, indent === nothing ? ":" : ": ")
            _write_strict_json(io, x[k], indent, level + 1)
        end
        _strict_json_newline(io, indent, level)
        print(io, '}')
    elseif x isa AbstractVector
        isempty(x) && return print(io, "[]")
        print(io, '[')
        for (i, v) in enumerate(x)
            i > 1 && print(io, ',')
            _strict_json_newline(io, indent, level + 1)
            _write_strict_json(io, v, indent, level + 1)
        end
        _strict_json_newline(io, indent, level)
        print(io, ']')
    else
        throw(ArgumentError("cannot write a $(typeof(x)) as strict JSON"))
    end
    return nothing
end

_strict_json_newline(io, indent, level) =
    indent === nothing || print(io, '\n', ' '^(indent * level))

function write_solution(result::AbstractDict, path::AbstractString; kwargs...)
    open(io -> write_solution(result, io; kwargs...), path, "w")
end

"""
    read_solution(src; from_string=false, case=nothing) -> Dict{String,Any}

Read an OPF solution exchange file (format `BMOPFTools.opf_solution/1`) into
a result dictionary that [`profile_solution`](@ref) accepts. `src` is a path,
an `IO`, or the JSON text itself with `from_string=true`.

The file must be strict JSON (a `NaN` or `Infinity` token is refused) and
conform to `schemas/opf-solution.schema.json`; a file that claims a feasible
point must give every primal value as a finite number. An unavailable value
(`null`) reads as `nothing`.

The result has the layout of [`solve_opf`](@ref)'s result: the `derived`
block is merged over the `primal` block, and `result["provenance"]` holds
the case fingerprint. A file with only its primal block reads to a result
without magnitudes, powers or losses; `profile_solution` computes what it
needs from the primal point and reports the checks of supplied derived
values as not assessed.

With `case`, the case fingerprint in the file must equal that of `case`
(at the file's `t_index`), or an `ArgumentError` is thrown. A fingerprint made
with the older method `BMOPFTools.case_sha256/2` is compared under that method.
"""
function read_solution(io::IO; case::Union{AbstractDict,Nothing}=nothing)::Dict{String,Any}
    _result_from_solution(_parse_solution_text(read(io, String)); case)
end

function read_solution(src::AbstractString; from_string::Bool=false,
                       case::Union{AbstractDict,Nothing}=nothing)::Dict{String,Any}
    text = from_string ? String(src) : read(src, String)
    _result_from_solution(_parse_solution_text(text); case)
end

function _parse_solution_text(text::AbstractString)
    # Strict: NaN and Infinity tokens and duplicate keys are errors, and a
    # number with a fraction or exponent reads as the Float64 it denotes.
    doc = try
        _strict_json_parse(text)
    catch err
        err isa ArgumentError || rethrow()
        throw(ArgumentError("an OPF solution file must be strict JSON: " * err.msg))
    end
    return _validate_solution_document(doc)
end

function _merge_solution_blocks!(into::Dict{String,Any}, from::AbstractDict)
    for (k, v) in from
        k = string(k)
        if v isa AbstractDict && get(into, k, nothing) isa AbstractDict
            into[k] = _merge_solution_blocks!(_plain_dict(into[k]), v)
        else
            into[k] = v
        end
    end
    return into
end

function _result_from_solution(doc::AbstractDict; case=nothing)
    c = doc["case"]
    if case !== nothing
        t = Int(c["t_index"])
        snap = is_timeseries(case) ? get_snapshot(case, t) : case
        fingerprint = case_sha256(snap)
        outcome, reason = _compare_fingerprint(snap, c["sha256"], c["hash_method"], fingerprint)
        outcome === :unconfirmed && throw(ArgumentError("in the solution file, $reason"))
        outcome === :differs && throw(ArgumentError(
            "the solution belongs to case $(c["sha256"]), not to the case supplied " *
            "($fingerprint, snapshot $t)"))
    end
    claim = doc["claim"]; producer = doc["producer"]
    result = Dict{String,Any}()
    _merge_solution_blocks!(result, doc["primal"])
    haskey(doc, "derived") && _merge_solution_blocks!(result, doc["derived"])
    result["termination_status"] = claim["termination_status"]
    result["primal_status"] = claim["primal_status"]
    get(claim, "result_count", nothing) === nothing || (result["result_count"] = claim["result_count"])
    result["feasible"] = claim["feasible"]
    result["objective"] = doc["objective"]["value"]
    haskey(producer, "solve_time_s") && (result["solve_time"] = producer["solve_time_s"])

    solver = Dict{String,Any}("name" => get(producer["solver"], "name", nothing),
        "options" => get(producer["solver"], "options", Dict{String,Any}()))
    version = get(producer["solver"], "version", nothing)
    version === nothing || (solver["version"] = version)
    tolerances = get(producer, "tolerances", Dict{String,Any}())
    isempty(tolerances) || (solver["tolerances"] = tolerances)
    prov = Dict{String,Any}(
        "format" => _RESULT_FORMAT,
        "package" => producer["package"],
        "case_sha256" => c["sha256"],
        "case_hash_method" => c["hash_method"],
        "t_index" => c["t_index"],
        "problem" => doc["problem"],
        "objective" => doc["objective"]["kind"],
        "solver" => solver,
    )
    for (k, v) in get(producer, "settings", Dict{String,Any}())
        haskey(prov, k) || (prov[k] = v)
    end
    result["provenance"] = prov
    haskey(doc, "duals") && (result["duals"] = doc["duals"])
    evidence = get(doc, "evidence", Dict{String,Any}())
    haskey(evidence, "global_bound") && (result["global_bound"] = evidence["global_bound"])
    return result
end

"""
    read_solution_or_result(path) -> Dict{String,Any}

Read a solver result from `path`: an OPF solution exchange file (a JSON
object whose `format` is `BMOPFTools.opf_solution/1`) with
[`read_solution`](@ref), any other JSON object with [`read_result`](@ref).
This is what the `verify-solution` command and the `bmopf_verify_solution`
tool use.
"""
function read_solution_or_result(path::AbstractString)::Dict{String,Any}
    text = read(path, String)
    parsed = read_result(text; from_string=true)
    # Only the top-level format field decides. An exchange file is then read
    # again by the strict reader, so a malformed one is an error, not a
    # fallback to the lenient result reader.
    format = get(parsed, "format", nothing)
    if format isa AbstractString && startswith(format, "BMOPFTools.opf_solution/")
        return read_solution(text; from_string=true)
    end
    return parsed
end

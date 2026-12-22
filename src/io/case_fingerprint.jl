# io/case_fingerprint.jl
#
# A SHA-256 fingerprint of a case, used to bind a result to the case it was
# solved on. The fingerprint depends on the JSON content only: it is the same
# for a network dict in memory and for the same case after `write_bmopf` and
# `parse_bmopf`, whatever the container and number types.
#
#   object   keys sorted by their UTF-8 bytes
#   array    elements in order
#   number   the shortest text that reads back to the same Float64 (so 1 and
#            1.0 agree), with negative zero written as zero, because
#            `parse_bmopf` reads the JSON number `-0.0` as the integer 0;
#            NaN and ±Inf by name (`write_bmopf` refuses them)
#   string   length-prefixed, so no escaping is needed
#   literal  `true`, `false`, `null` (`nothing` and `missing`)
#   other    the JSON value that `write_bmopf` stores for it
#
# The fingerprint is taken of the case as `parse_bmopf` returns it:
#
#   - the top-level `meta` block (source, license, export time) and the
#     top-level tool-private `_meta` block are left out;
#   - legacy fields and numeric terminal names are normalized first, on a
#     copy, as `parse_bmopf` and every solve do;
#   - the bus field `neutral_terminal`, which the parser derives and
#     `write_bmopf` strips, is left out;
#   - `terminal_conventions` is the explicit block `write_bmopf` writes,
#     including the roles it infers for a case that declared none.
#
# Every other key is hashed, at every depth: component identifiers are case
# content, whatever characters they start with. A key whose value is `null`
# is content too, so it differs from an absent key.
#
# The number after the slash changes whenever the same case can hash
# differently. Fingerprints made with different methods are never compared.
const _CASE_FINGERPRINT_METHOD = "BMOPFTools.case_sha256/3"

# Why a fingerprint recorded with `method` cannot be compared with one made
# here, or `nothing` when it can. `method` is `nothing` when none is recorded.
function _fingerprint_method_problem(method)
    method == _CASE_FINGERPRINT_METHOD && return nothing
    method === nothing && return "no method is recorded for the case fingerprint"
    return "the case fingerprint was made with $(repr(method)), not " *
           "$(repr(_CASE_FINGERPRINT_METHOD)), so it cannot be compared with this case"
end

# Layout version of the result dictionary (`result["provenance"]["format"]`).
const _RESULT_FORMAT = "BMOPFTools.opf_result/1"

function _fingerprint_write(io::IO, value)
    if value === nothing || value === missing
        write(io, "null")
    elseif value isa Bool
        write(io, value ? "true" : "false")
    elseif value isa Real
        write(io, 'n', repr(_fingerprint_float(value)), ';')
    elseif value isa Union{AbstractString,Symbol,AbstractChar}
        text = string(value)
        write(io, 's', string(ncodeunits(text)), ':', text)
    elseif value isa AbstractDict
        entries = sort!([(string(k), v) for (k, v) in value];
                        by=entry -> codeunits(entry[1]))
        write(io, '{')
        for (key, item) in entries
            _fingerprint_write(io, key)
            _fingerprint_write(io, item)
        end
        write(io, '}')
    elseif value isa Union{AbstractVector,Tuple}
        write(io, '[')
        foreach(item -> _fingerprint_write(io, item), value)
        write(io, ']')
    else
        _fingerprint_write(io, _json_value(value))
    end
    return io
end

# The Float64 a stored number reads back as. The writer prints a float of
# another width as the shortest decimal of its own type, so `0.1f0` is stored as
# 0.1, which is not `Float64(0.1f0)`.
function _fingerprint_float(value::Real)::Float64
    x = value isa AbstractFloat && !(value isa Float64) ?
        parse(Float64, string(value)) : Float64(value)
    return iszero(x) ? 0.0 : x
end

# Any other value (a matrix, set, named tuple, date, ...) as the JSON value it
# is stored as; as text when it has no JSON form.
function _json_value(value)
    try
        return JSON3.read(JSON3.write(value; allow_inf=true); allow_inf=true)
    catch err
        err isa InterruptException && rethrow()
        return string(value)
    end
end

"""
    BMOPFTools.case_sha256(net) -> String

SHA-256 fingerprint (64 hex digits) of a case's JSON content, taken of the
case as [`parse_bmopf`](@ref) returns it after [`write_bmopf`](@ref), without
the descriptive `meta` block. The case passed to a solve and the same case
written and parsed again have the same fingerprint, whatever the container and
number types; negative zero counts as zero. A solve records the fingerprint of
the snapshot it solved in `result["provenance"]["case_sha256"]`, with the
method that made it in `case_hash_method`, and [`profile_solution`](@ref)
compares it with the case it is given. Fingerprints made with different
methods cannot be compared.

One kind of case is outside this rule: an in-memory dict with numeric terminal
names (`[1, 2, 3, 4]`) and no `terminal_conventions`. `parse_bmopf` and the
solves read terminal 4 as the neutral, but `write_bmopf` stores such a dict with
4 as a phase, so the stored case is a different one. Parse it before use.

Equal fingerprints mean equal case content. Different fingerprints mean that
some field differs, including a field that no equation reads, such as a name
or a coordinate.
"""
function case_sha256(net::AbstractDict)::String
    io = IOBuffer()
    _fingerprint_write(io, _fingerprint_case(net))
    bytes2hex(SHA.sha256(take!(io)))
end

function _fingerprint_case(net::AbstractDict)
    content = Dict{String,Any}(string(k) => v for (k, v) in net if !(string(k) in ("meta", "_meta")))
    # A case that cannot be normalized cannot be parsed or solved either; it is
    # hashed as it stands, and other checks report the problem.
    case = try
        _normalize_bmopf!(_copy_for_normalization(content))
    catch err
        err isa InterruptException && rethrow()
        _copy_for_normalization(content)
    end
    delete!(case, "_meta")
    buses = get(case, "bus", nothing)
    buses isa Dict && (case["bus"] = _strip_derived_bus_fields(buses; include_coordinates=true))
    # A case whose terminal roles cannot be resolved keeps its own block.
    roles = try
        _terminal_conventions_dict(case)
    catch err
        err isa InterruptException && rethrow()
        nothing
    end
    roles === nothing || (case["terminal_conventions"] = roles)
    return case
end

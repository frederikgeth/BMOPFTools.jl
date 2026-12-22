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
#   literal  `true`, `false`, `null`
#
# The fingerprint is taken of the case as `parse_bmopf` would return it:
#
#   - the top-level `meta` block (source, license, export time) and the
#     top-level tool-private `_meta` block are left out;
#   - every value is first replaced by the JSON value it is stored as, on a
#     copy, and then legacy fields and numeric terminal names are normalized
#     as `parse_bmopf` does;
#   - the bus field `neutral_terminal`, which `write_bmopf` strips, is left out
#     where it is the neutral the terminal names and roles already give. A
#     field that says otherwise changes what a solve does, so it is hashed;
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

# Hash text of a value made by `_json_value`.
function _fingerprint_write(io::IO, value)
    if value === nothing
        write(io, "null")
    elseif value isa Bool
        write(io, value ? "true" : "false")
    elseif value isa Real
        # Normalization can compute a negative zero (a core shunt with negative
        # `b`), so the sign is dropped here and not only in `_json_real`.
        write(io, 'n', repr(iszero(value) ? 0.0 : Float64(value)), ';')
    elseif value isa AbstractDict
        write(io, '{')
        for key in sort!(collect(keys(value)); by=codeunits)
            _fingerprint_write(io, key)
            _fingerprint_write(io, value[key])
        end
        write(io, '}')
    elseif value isa AbstractVector
        write(io, '[')
        foreach(item -> _fingerprint_write(io, item), value)
        write(io, ']')
    else
        write(io, 's', string(ncodeunits(value)), ':', value)
    end
    return io
end

# The value `write_bmopf` → `parse_bmopf` gives back for `value`, as a
# `Dict{String,Any}`, `Vector{Any}`, `String`, number, `Bool` or `nothing`.
# Nothing is shared with `value`.
function _json_value(value)
    value === nothing || value === missing ? nothing :
    value isa Bool ? value :
    value isa Real ? _json_real(value) :
    value isa Union{AbstractString,Symbol,AbstractChar} ? String(string(value)) :
    value isa AbstractDict ? Dict{String,Any}(string(k) => _json_value(v) for (k, v) in value) :
    value isa Union{AbstractVector,Tuple} ? Any[_json_value(v) for v in value] :
    _json_value_of_other(value)
end

# The writer prints a narrow float as the shortest decimal of its own type, so
# `0.1f0` is stored as 0.1, which is not `Float64(0.1f0)`. The reader returns
# a number with an integral value as an integer; past 2^53 the two types hash
# alike and the float is kept.
function _json_real(value::Real)
    value isa Integer && return value
    x = value isa Union{Float16,Float32} ? parse(Float64, string(value)) : Float64(value)
    return isinteger(x) && abs(x) <= 2.0^53 ? Int64(x) : x
end

# A matrix, set, named tuple, date, ...: through the JSON writer, or as text
# when it has no JSON form.
function _json_value_of_other(value)
    stored = try
        JSON3.read(JSON3.write(value; allow_inf=true); allow_inf=true)
    catch err
        err isa InterruptException && rethrow()
        string(value)
    end
    return _json_value(stored)
end

"""
    BMOPFTools.case_sha256(net) -> String

SHA-256 fingerprint (64 hex digits) of a case's JSON content, without the
descriptive `meta` block. A case that [`parse_bmopf`](@ref) or
[`from_dss`](@ref) returned keeps its fingerprint when it is written with
[`write_bmopf`](@ref) (with its default options) and parsed again, whatever the
container and number types; negative zero counts as zero. A solve records the
fingerprint of the snapshot it solved in
`result["provenance"]["case_sha256"]`, with the method that made it in
`case_hash_method`, and [`profile_solution`](@ref) compares it with the case it
is given. Fingerprints made with different methods cannot be compared.

`write_bmopf` changes some cases, and then the stored case is another case with
another fingerprint. It loses the neutral of a dict without
`terminal_conventions` whose terminal names are numbers or whose bus records
have `Symbol` keys, and a `neutral_terminal` that differs from the neutral the
terminal names and roles give (also when a JSON file sets that field). To keep
such a case and its results together, use string keys and terminal names and
declare the neutral in `terminal_conventions`. A time-series case with
`Float32` data can also change, because a snapshot scales the values before
they are hashed: convert the data to `Float64`.

Equal fingerprints mean equal case content, as `parse_bmopf` reads it.
Different fingerprints mean that some field differs, including a field that no
equation reads, such as a name or a coordinate.
"""
function case_sha256(net::AbstractDict)::String
    io = IOBuffer()
    _fingerprint_write(io, _fingerprint_case(net))
    bytes2hex(SHA.sha256(take!(io)))
end

function _fingerprint_case(net::AbstractDict)
    content = Dict{Any,Any}(k => v for (k, v) in net if !(string(k) in ("meta", "_meta")))
    # A case that cannot be normalized cannot be parsed or solved either; it is
    # hashed as it stands, and other checks report the problem.
    case = try
        _normalize_bmopf!(_json_value(content))
    catch err
        err isa InterruptException && rethrow()
        _json_value(content)
    end
    delete!(case, "_meta")
    # A case whose terminal roles cannot be resolved keeps its own block.
    roles = try
        _terminal_roles(case)
    catch err
        err isa InterruptException && rethrow()
        nothing
    end
    buses = get(case, "bus", nothing)
    if buses isa Dict
        for bus in values(buses)
            bus isa Dict && _drop_derived_neutral!(bus, roles)
        end
    end
    roles === nothing || (case["terminal_conventions"] = _terminal_conventions_dict(case))
    return case
end

function _drop_derived_neutral!(bus::Dict, roles)
    haskey(bus, "neutral_terminal") || return bus
    names = get(bus, "terminal_names", nothing)
    names isa AbstractVector || (names = Any[])
    derived = roles === nothing || roles.inferred ? _neutral_terminal(names) :
        _neutral_terminal(names, roles.neutral)
    bus["neutral_terminal"] == derived && delete!(bus, "neutral_terminal")
    return bus
end

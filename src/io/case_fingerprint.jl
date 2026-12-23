# io/case_fingerprint.jl
#
# A SHA-256 fingerprint of a case, used to bind a result to the case it was
# solved on. The fingerprint depends on the JSON content only: it is the same
# for a network dict in memory and for the same case after `write_bmopf` and
# `parse_bmopf`, whatever the container and number types.
#
#   object   keys sorted by their UTF-8 bytes
#   number   the shortest text that reads back to the same Float64
#            (so 1 and 1.0 agree); NaN and ±Inf by name
#   string   length-prefixed, so no escaping is needed
#   other    `true`, `false`, `null`
#
# The fingerprint is taken of the case as `write_bmopf` would store it, so a
# case built in memory and the same case written and parsed again agree:
#
#   - the top-level `meta` block (source, license, export time) and the
#     top-level tool-private `_meta` block are left out;
#   - the bus field `neutral_terminal`, which the parser derives and
#     `write_bmopf` strips, is left out;
#   - an `s_max` entry of `Inf` is hashed as the `null` that `write_bmopf` stores;
#   - `terminal_conventions` is the explicit block `write_bmopf` writes,
#     including the roles it infers for a case that declared none.
#
# Every other key is hashed, at every depth: component identifiers are case
# content, whatever characters they start with.
const _CASE_FINGERPRINT_METHOD = "BMOPFTools.case_sha256/2"

# Layout version of the result dictionary (`result["provenance"]["format"]`).
const _RESULT_FORMAT = "BMOPFTools.opf_result/1"

function _fingerprint_write(io::IO, value)
    if value === nothing || value === missing
        write(io, "null")
    elseif value isa Bool
        write(io, value ? "true" : "false")
    elseif value isa Real
        write(io, 'n', repr(Float64(value)), ';')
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
        _fingerprint_write(io, string(value))
    end
    return io
end

"""
    BMOPFTools.case_sha256(net) -> String

SHA-256 fingerprint (64 hex digits) of a case's JSON content, taken of the
case as [`write_bmopf`](@ref) stores it, without the descriptive `meta` block.
The case passed to a solve and the same case written and parsed again have
the same fingerprint, whatever the container and number types. A solve records
the fingerprint of the snapshot it solved in
`result["provenance"]["case_sha256"]`, and [`profile_solution`](@ref) compares
it with the case it is given.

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
    out = Dict{String,Any}(string(k) => v for (k, v) in _s_max_inf_to_null(net) if !(string(k) in ("meta", "_meta")))
    buses = get(net, "bus", nothing)
    buses isa Dict && (out["bus"] = _strip_derived_bus_fields(buses; include_coordinates=true))
    if net isa Dict{String,Any}
        # A case whose terminal roles cannot be resolved keeps its own block;
        # other checks report the problem.
        roles = try
            _terminal_conventions_dict(net)
        catch err
            err isa InterruptException && rethrow()
            nothing
        end
        roles === nothing || (out["terminal_conventions"] = roles)
    end
    return out
end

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
# Keys that begin with an underscore are working data that the package adds
# to a parsed network (materialized terminal roles, caches) and are skipped at
# every level. The top-level `meta` block (source, license, export time) is
# descriptive and is skipped too, so that a new export time does not make a
# new case. For a time series, the fingerprint is that of one snapshot.

const _CASE_FINGERPRINT_METHOD = "BMOPFTools.case_sha256/1"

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
        entries = sort!([(string(k), v) for (k, v) in value if !startswith(string(k), "_")];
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

SHA-256 fingerprint (64 hex digits) of a case's JSON content, without its
top-level `meta` block. Parsing the same file twice gives the same
fingerprint, whatever the container and number types. A solve records the
fingerprint of the snapshot it solved in `result["provenance"]["case_sha256"]`,
and [`profile_solution`](@ref) compares it with the case it is given.

Equal fingerprints mean equal case content. Different fingerprints mean that
some field differs, including a field that no equation reads, such as a name
or a coordinate. [`write_bmopf`](@ref) writes terminal roles out explicitly, so
a case built in memory and its exported file have different fingerprints:
solve the case you store.
"""
function case_sha256(net::AbstractDict)::String
    io = IOBuffer()
    _fingerprint_write(io, Dict{String,Any}(string(k) => v for (k, v) in net if string(k) != "meta"))
    bytes2hex(SHA.sha256(take!(io)))
end

# io/strict_json.jl
#
# A strict JSON (RFC 8259) reader for exchange files. JSON3 reads a number
# with an integral value as an integer whatever its text ("1.0" and "-0.0"
# both become Int 0 or 1) and keeps the last of duplicate object keys. An
# exchange file needs the reverse: a number written with a fraction or an
# exponent is a Float64, read with correct rounding, so that a float written
# as its shortest round-trip decimal reads back to the same bits, -0.0
# included; and a duplicated key is an error, not a silent choice.
#
#   object   Dict{String,Any}; duplicate keys are an error
#   array    Vector{Any}
#   number   Int when the text has no fraction or exponent and fits Int64,
#            Float64 otherwise; NaN, Infinity and leading zeros are errors
#   string   String, with every escape of RFC 8259
#   literal  true, false, null (nothing)

struct _StrictJSONReader
    s::Vector{UInt8}
end

_strict_json_fail(pos, what) =
    throw(ArgumentError("invalid strict JSON at byte $pos: $what"))

function _strict_json_parse(text::AbstractString)
    r = _StrictJSONReader(Vector{UInt8}(codeunits(String(text))))
    pos = _sj_skip(r, 1)
    value, pos = _sj_value(r, pos, 0)
    pos = _sj_skip(r, pos)
    pos <= length(r.s) && _strict_json_fail(pos, "unexpected text after the value")
    return value
end

function _sj_skip(r, pos)
    s = r.s
    while pos <= length(s) && (s[pos] == UInt8(' ') || s[pos] == UInt8('\n') ||
                               s[pos] == UInt8('\r') || s[pos] == UInt8('\t'))
        pos += 1
    end
    return pos
end

const _SJ_MAX_DEPTH = 512

function _sj_value(r, pos, depth)
    depth > _SJ_MAX_DEPTH && _strict_json_fail(pos, "nesting deeper than $_SJ_MAX_DEPTH")
    s = r.s
    pos > length(s) && _strict_json_fail(pos, "unexpected end of input")
    c = s[pos]
    if c == UInt8('{')
        return _sj_object(r, pos + 1, depth)
    elseif c == UInt8('[')
        return _sj_array(r, pos + 1, depth)
    elseif c == UInt8('"')
        return _sj_string(r, pos + 1)
    elseif c == UInt8('-') || UInt8('0') <= c <= UInt8('9')
        return _sj_number(r, pos)
    end
    for (word, value) in (("true", true), ("false", false), ("null", nothing))
        n = ncodeunits(word)
        if pos + n - 1 <= length(s) && view(s, pos:pos+n-1) == codeunits(word)
            return value, pos + n
        end
    end
    _strict_json_fail(pos, "unexpected character '$(Char(c))'")
end

function _sj_object(r, pos, depth)
    out = Dict{String,Any}()
    pos = _sj_skip(r, pos)
    pos <= length(r.s) && r.s[pos] == UInt8('}') && return out, pos + 1
    while true
        pos <= length(r.s) && r.s[pos] == UInt8('"') ||
            _strict_json_fail(pos, "expected an object key")
        keypos = pos
        key, pos = _sj_string(r, pos + 1)
        haskey(out, key) && _strict_json_fail(keypos, "duplicate object key $(repr(key))")
        pos = _sj_skip(r, pos)
        pos <= length(r.s) && r.s[pos] == UInt8(':') || _strict_json_fail(pos, "expected ':'")
        value, pos = _sj_value(r, _sj_skip(r, pos + 1), depth + 1)
        out[key] = value
        pos = _sj_skip(r, pos)
        pos > length(r.s) && _strict_json_fail(pos, "unterminated object")
        c = r.s[pos]
        c == UInt8('}') && return out, pos + 1
        c == UInt8(',') || _strict_json_fail(pos, "expected ',' or '}'")
        pos = _sj_skip(r, pos + 1)
    end
end

function _sj_array(r, pos, depth)
    out = Any[]
    pos = _sj_skip(r, pos)
    pos <= length(r.s) && r.s[pos] == UInt8(']') && return out, pos + 1
    while true
        value, pos = _sj_value(r, pos, depth + 1)
        push!(out, value)
        pos = _sj_skip(r, pos)
        pos > length(r.s) && _strict_json_fail(pos, "unterminated array")
        c = r.s[pos]
        c == UInt8(']') && return out, pos + 1
        c == UInt8(',') || _strict_json_fail(pos, "expected ',' or ']'")
        pos = _sj_skip(r, pos + 1)
    end
end

function _sj_hex4(r, pos)
    pos + 3 <= length(r.s) || _strict_json_fail(pos, "truncated \\u escape")
    v = tryparse(UInt16, String(r.s[pos:pos+3]); base=16)
    v === nothing && _strict_json_fail(pos, "invalid \\u escape")
    return v
end

function _sj_string(r, pos)
    s = r.s
    start = pos
    # Fast path: no escapes.
    while pos <= length(s) && s[pos] != UInt8('"') && s[pos] != UInt8('\\')
        s[pos] < 0x20 && _strict_json_fail(pos, "control character in a string")
        pos += 1
    end
    pos > length(s) && _strict_json_fail(start, "unterminated string")
    if s[pos] == UInt8('"')
        str = String(s[start:pos-1])
        isvalid(str) || _strict_json_fail(start, "invalid UTF-8 in a string")
        return str, pos + 1
    end
    io = IOBuffer()
    write(io, view(s, start:pos-1))
    while true
        pos > length(s) && _strict_json_fail(start, "unterminated string")
        c = s[pos]
        if c == UInt8('"')
            str = String(take!(io))
            isvalid(str) || _strict_json_fail(start, "invalid UTF-8 in a string")
            return str, pos + 1
        elseif c == UInt8('\\')
            pos + 1 <= length(s) || _strict_json_fail(pos, "truncated escape")
            e = s[pos+1]
            if e == UInt8('u')
                u = _sj_hex4(r, pos + 2); pos += 6
                if 0xd800 <= u <= 0xdbff
                    (pos + 1 <= length(s) && s[pos] == UInt8('\\') && s[pos+1] == UInt8('u')) ||
                        _strict_json_fail(pos, "unpaired surrogate")
                    lo = _sj_hex4(r, pos + 2); pos += 6
                    0xdc00 <= lo <= 0xdfff || _strict_json_fail(pos, "unpaired surrogate")
                    print(io, Char(0x10000 + ((UInt32(u) - 0xd800) << 10) + (UInt32(lo) - 0xdc00)))
                else
                    0xdc00 <= u <= 0xdfff && _strict_json_fail(pos, "unpaired surrogate")
                    print(io, Char(u))
                end
                continue
            end
            ch = e == UInt8('"') ? '"' : e == UInt8('\\') ? '\\' : e == UInt8('/') ? '/' :
                 e == UInt8('b') ? '\b' : e == UInt8('f') ? '\f' : e == UInt8('n') ? '\n' :
                 e == UInt8('r') ? '\r' : e == UInt8('t') ? '\t' :
                 _strict_json_fail(pos, "invalid escape")
            print(io, ch); pos += 2
        else
            c < 0x20 && _strict_json_fail(pos, "control character in a string")
            write(io, c); pos += 1
        end
    end
end

function _sj_number(r, pos)
    s = r.s
    start = pos
    isdigit_(i) = i <= length(s) && UInt8('0') <= s[i] <= UInt8('9')
    s[pos] == UInt8('-') && (pos += 1)
    isdigit_(pos) || _strict_json_fail(start, "invalid number")
    if s[pos] == UInt8('0')
        pos += 1
        isdigit_(pos) && _strict_json_fail(start, "leading zero in a number")
    else
        while isdigit_(pos); pos += 1; end
    end
    integral = true
    if pos <= length(s) && s[pos] == UInt8('.')
        integral = false; pos += 1
        isdigit_(pos) || _strict_json_fail(start, "invalid fraction")
        while isdigit_(pos); pos += 1; end
    end
    if pos <= length(s) && (s[pos] == UInt8('e') || s[pos] == UInt8('E'))
        integral = false; pos += 1
        pos <= length(s) && (s[pos] == UInt8('+') || s[pos] == UInt8('-')) && (pos += 1)
        isdigit_(pos) || _strict_json_fail(start, "invalid exponent")
        while isdigit_(pos); pos += 1; end
    end
    text = String(s[start:pos-1])
    if integral
        v = tryparse(Int, text)
        v === nothing || return v, pos
    end
    v = parse(Float64, text)
    isfinite(v) || _strict_json_fail(start, "number out of the Float64 range")
    return v, pos
end

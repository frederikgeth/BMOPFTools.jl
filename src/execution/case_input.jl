# execution/case_input.jl — read a case file for the JSON execution adapters.
#
# The CLI and MCP adapters accept either a BMOPF JSON document or an OpenDSS
# deck. Both reduce to the same in-memory network, so every execution operation
# runs unchanged. An OpenDSS deck pulls in other files (`redirect`, `compile`,
# load-shape and coordinate files) that `from_dss` reads itself; the adapters
# list them first so they can check them against an allowlist and record their
# hashes.

"""
    _execution_case_format(path) -> Symbol

`:dss` for a `.dss` file (case-insensitive), otherwise `:bmopf`.
"""
_execution_case_format(path::AbstractString) =
    lowercase(splitext(path)[2]) == ".dss" ? :dss : :bmopf

# Commands whose argument is a file. `redirect` and `compile` name further
# OpenDSS scripts, which are scanned in turn.
const _DSS_SCRIPT_COMMANDS = ("redirect", "compile")
const _DSS_DATA_COMMANDS = ("buscoords", "latlongcoords")
# Properties whose value is a data file, e.g. `mult=(file=shape.csv)`.
const _DSS_FILE_PROPERTY = r"(?i)\b(?:file|sngfile|dblfile|csvfile)\s*=\s*"

function _dss_strip_comments(text::AbstractString)
    text = replace(text, r"/\*.*?\*/"s => " ")
    lines = String[]
    for line in eachline(IOBuffer(text))
        cut = findfirst(r"!|//", line)
        push!(lines, cut === nothing ? line : line[1:prevind(line, first(cut))])
    end
    lines
end

# One OpenDSS argument starting at `start`: quoted with "", '', () or [], or a
# bare token ending at whitespace or a closing bracket.
function _dss_argument(line::AbstractString, start::Int)
    start > lastindex(line) && return nothing
    closing = Dict('"' => '"', '\'' => '\'', '(' => ')', '[' => ']')
    first_char = line[start]
    if haskey(closing, first_char)
        stop = findnext(==(closing[first_char]), line, nextind(line, start))
        stop === nothing && return nothing
        value = strip(line[nextind(line, start):prevind(line, stop)])
    else
        stop = findnext(c -> isspace(c) || c in (')', ']'), line, start)
        value = stop === nothing ? line[start:end] : line[start:prevind(line, stop)]
    end
    isempty(value) ? nothing : String(value)
end

# (target, is_script) pairs referenced by one OpenDSS file.
function _dss_file_references(text::AbstractString)
    references = Tuple{String,Bool}[]
    for line in _dss_strip_comments(text)
        command = match(r"^\s*([A-Za-z]+)\s+(?:file\s*=\s*)?"i, line)
        if command !== nothing
            name = lowercase(command.captures[1])
            if name in _DSS_SCRIPT_COMMANDS || name in _DSS_DATA_COMMANDS
                target = _dss_argument(line, command.offset + length(command.match))
                target === nothing ||
                    push!(references, (target, name in _DSS_SCRIPT_COMMANDS))
                name in _DSS_SCRIPT_COMMANDS && continue
            end
        end
        for property in eachmatch(_DSS_FILE_PROPERTY, line)
            target = _dss_argument(line, property.offset + length(property.match))
            target === nothing || push!(references, (target, false))
        end
    end
    references
end

"""
    _dss_referenced_files(master; follow=Returns(true)) -> Vector{String}

Real paths of the existing files an OpenDSS deck refers to, in discovery
order, excluding `master` itself: scripts named by `redirect`/`compile`
(scanned recursively), coordinate files, and `file=`-style data files.
Relative references resolve against the directory of the file that contains
them. This is a lexical scan, not an OpenDSS interpreter. It does not follow
`cd` or `set datapath`; neither does PowerIO's reader, which resolves each
include against the file that names it (a test pins this agreement, on which
the MCP allowlist check relies). References to files that do not exist are
skipped.

A referenced script is opened and scanned only when `follow(path)` is true
for its real path; it is still listed. The MCP adapter passes its allowlist
here so that a script outside the allowed roots is refused without being read.
"""
function _dss_referenced_files(master::AbstractString; follow=Returns(true))::Vector{String}
    root = realpath(master)
    seen = Set{String}([root])
    found = String[]
    pending = [root]
    while !isempty(pending)
        file = popfirst!(pending)
        text = try
            read(file, String)
        catch
            continue
        end
        for (target, is_script) in _dss_file_references(text)
            candidate = isabspath(target) ? target : joinpath(dirname(file), target)
            isfile(candidate) || continue
            resolved = realpath(candidate)
            resolved in seen && continue
            push!(seen, resolved)
            push!(found, resolved)
            is_script && follow(resolved) && push!(pending, resolved)
        end
    end
    found
end

"""
    _execution_case_references(path) -> Vector{String}

Files besides `path` that reading the case will open: the OpenDSS references
for a `.dss` deck, nothing for BMOPF JSON.
"""
_execution_case_references(path::AbstractString; follow=Returns(true)) =
    _execution_case_format(path) == :dss ? _dss_referenced_files(path; follow) : String[]

"""
    _execution_load_case(path; name=nothing) -> Dict{String,Any}

Read a case for the execution adapters: [`from_dss`](@ref) for a `.dss` deck
(named `name`, by default the file name without extension, so the result does
not depend on the working directory) and [`parse_bmopf`](@ref) otherwise.
"""
function _execution_load_case(path::AbstractString;
                              name::Union{AbstractString,Nothing}=nothing)
    if _execution_case_format(path) == :dss
        return from_dss(path; name=something(name, splitext(basename(path))[1]))
    end
    parse_bmopf(path)
end

"""
    _execution_error_summary(exception) -> (code, message)

Stable error code and one-line message for an adapter failure. A failed
OpenDSS conversion reports PowerIO's code and its failure diagnostics (for
example `READ.DSS.INCLUDE_REFUSED` when an include leaves the deck's
directory), which a bare first line would hide.
"""
function _execution_error_summary(exception)
    if exception isa DSSConversionError
        cause = exception.cause
        diagnostics = vcat(exception.reader_diagnostics, cause.diagnostics)
        details = String[]
        for diagnostic in diagnostics
            diagnostic.code == cause.code && continue
            line = string(diagnostic.code, ": ", first(diagnostic.message, 300))
            line in details || push!(details, line)
            length(details) == 5 && break
        end
        message = "OpenDSS conversion failed at $(exception.stage) for " *
            "$(repr(exception.source_path)): $(cause.code): $(first(cause.message, 300))"
        isempty(details) || (message *= " | " * join(details, " | "))
        return "dss_conversion_error", message
    end
    code = exception isa UnknownFindingCode ? "unknown_finding_code" : "execution_error"
    code, first(split(sprint(showerror, exception), '\n'))
end

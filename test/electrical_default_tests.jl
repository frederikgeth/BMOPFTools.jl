# A tripwire on silent electrical defaults in the package code.
#
# `get(line, "length", 1.0)` turns an absent field into a specific device, and
# the solve then reports success. Such a default is right only when the
# specification defines it, or when a check refuses the record elsewhere. This
# test lists every read of that form in `src/` and `ext/` and compares the
# list with the reviewed one in test/electrical_defaults.toml. A read that is
# not listed fails the test; a listed read that is gone only warns, so that
# removing a default never blocks a pull request.
#
# What is counted: a call of `get`, `get!` or `pop!` with a key and a default,
# with or without a module name in front,
#
#   * whose key is a string, a quoted symbol or `Symbol("...")` that names an
#     electrical field. The fields are the property names of the bundled schema
#     without the non-electrical ones below, plus the fields the package reads
#     beyond the schema (EXTENSION_FIELDS). A field added to the schema is
#     therefore covered until someone lists it as non-electrical; a field from
#     elsewhere must be added by hand. An interpolated part of a key matches any
#     text: "r_series_$side" is listed as `r_series_*`.
#   * whose default stands for a value. `nothing`, `missing`, `NaN`, empty
#     collections and the display markers "", "?" and "—" say that the field is
#     absent, and are left to the code that receives them. Another field as the
#     default, as in `get(w, "r_dc", get(w, "r_ac", nothing))`, is a value, and
#     so is any function call other than an empty `Dict()`, `Set()` or `Vector()`.
#
# The code is parsed, so comments and strings do not count. It is a tripwire,
# not a proof. It does not see
#
#   * a key held in a variable (`for f in fields; get(x, f, 0.0)`);
#   * a default applied by other means: `something(get(x, "length", nothing),
#     1.0)`, `haskey(x, "length") ? x["length"] : 1.0`, `get(x, "length") do`,
#     `get.(xs, "length", 1.0)`, or a helper function that takes the field name;
#   * an empty vector that later code pads with zeros or reads as "no limit",
#     or an empty string that a later comparison reads as one of the choices:
#     `get(x, "configuration", "") == "DELTA"` treats an absent field as WYE;
#   * a field outside the schema that is not in EXTENSION_FIELDS, and the fields
#     of a solution, such as `vr` or `p_loss`;
#   * whether a listed default is right: that is the reviewer's judgment, and
#     the `reason` records it.

using JSON3
using TOML

const ELECTRICAL_DEFAULTS_FILE = joinpath(@__DIR__, "electrical_defaults.toml")

# Schema properties that are not electrical quantities or connections of a
# device: collections and nested objects, bus and library references, costs,
# time series, and provenance.
const NON_ELECTRICAL_FIELDS = Set([
    "bus", "capacitor", "conductors", "control_profile", "dc_branch", "dc_bus",
    "dc_grounding", "dc_load", "dc_source", "generator", "ibr", "line",
    "line_geometry", "linecode", "load", "no_load_shunt",
    "resistance_temperatures", "shunt", "switch", "terminal_conventions",
    "transformer", "voltage_source", "windings", "wire_data",
    "bus_from", "bus_to", "dc_bus_from", "dc_bus_to",
    "cost", "time", "time_series", "values",
    "\$schema", "authors", "case_study_generator", "created", "data_sources",
    "defaults_applied", "derivation", "description", "doi", "email", "extras",
    "format", "license", "meta", "method", "modified", "name", "orcid",
    "provenance", "source", "title", "tool", "tool_version", "url", "version"])

# Electrical fields the package reads that the bundled schema does not define.
const EXTENSION_FIELDS = [
    # Accepted in a case.
    "lvur_max", "pvur_max", "va_diff_max", "va_diff_min", "va_nom",
    # The neutral grounding of a transformer winding as PowerIO writes it.
    "r_neutral", "x_neutral",
    # Device records of the OpenDSS and PowerModelsDistribution conversions.
    "clock", "cmag", "conn", "leadlag", "noloadloss", "phases", "r_pct", "rs",
    "rw", "sm_nom", "sm_ub", "vm_nom", "xsc",
    # The transformer type library and the edits of the upstream supply.
    "c_factor", "i0", "i0_percent", "lv_configuration", "p0", "p0_W", "pk", "pk_W",
    "s_rating_kVA", "s_sc_VA", "uk", "uk_half_percent", "uk_percent"]

# The property names of a JSON schema, and its property patterns.
function _schema_fields!(names, patterns, node)
    if node isa AbstractDict
        for (key, value) in node
            if String(key) == "properties"
                union!(names, String.(keys(value)))
            elseif String(key) == "patternProperties"
                union!(patterns, String.(keys(value)))
            end
            _schema_fields!(names, patterns, value)
        end
    elseif node isa AbstractVector
        foreach(value -> _schema_fields!(names, patterns, value), node)
    end
    return names, patterns
end

# The text of a literal key, with `*` for an interpolated part, or `nothing`.
_key_text(key) = nothing
_key_text(key::String) = key
_key_text(key::QuoteNode) = key.value isa Symbol ? String(key.value) : nothing
function _key_text(key::Expr)
    key.head === :string && return join(part isa String ? part : "*" for part in key.args)
    key.head === :call && length(key.args) == 2 && key.args[1] === :Symbol && return _key_text(key.args[2])
    return nothing
end

# `fields` are names and `patterns` regular expressions such as
# `^R_series_\d+_\d+$`. A key with `*` is matched against the names and one
# instance of each pattern (`R_series_1_1`).
function _is_electrical(key, fields, patterns)
    key in fields && return true
    any(p -> occursin(Regex(p), key), patterns) && return true
    occursin('*', key) || return false
    glob = Regex("^" * join(("\\Q$part\\E" for part in split(key, '*')), ".+") * "\$")
    instances = (replace(strip(p, ['^', '$']), "\\d+" => "1", "[0-9]+" => "1") for p in patterns)
    return any(name -> occursin(glob, name), fields) || any(name -> occursin(glob, name), instances)
end

# Whether a default says "absent" instead of standing for a value.
_says_absent(default) = default isa AbstractString && default in ("", "?", "—") ||
    default in (:nothing, :missing, :NaN)
_says_absent(default::Expr) =
    default.head in (:vect, :tuple) && isempty(default.args) ||    # [], ()
    default.head === :ref && length(default.args) == 1 ||          # Float64[]
    default.head === :call && length(default.args) == 1 &&         # Dict()
        _is_container(default.args[1])
# `Dict` or `Dict{String,Any}`. Any other call may return a value.
_is_container(f) = f in (:Dict, :Set, :Vector)
_is_container(f::Expr) = f.head === :curly && _is_container(f.args[1])

_default_text(default) = default isa Union{Expr,Symbol} ? string(default) : repr(default)

# `get`, `get!` or `pop!`, also qualified by a module.
_is_get(f) = f in (:get, :get!, :pop!)
_is_get(f::Expr) = f.head === :. && length(f.args) == 2 && f.args[2] isa QuoteNode && _is_get(f.args[2].value)

# Append `(field, default, line)` for every counted read in a parsed file.
function _electrical_defaults!(found, ex, fields, patterns, line=Ref(0))
    ex isa Expr || return found
    if ex.head === :call && length(ex.args) == 4 && _is_get(ex.args[1])
        key, default = _key_text(ex.args[3]), ex.args[4]
        if key !== nothing && !_says_absent(default) && _is_electrical(key, fields, patterns)
            push!(found, (key, _default_text(default), line[]))
        end
    end
    for arg in ex.args
        arg isa LineNumberNode && (line[] = arg.line)
        _electrical_defaults!(found, arg, fields, patterns, line)
    end
    return found
end

# The reads that exceed their listed number, as `read => (found, listed)`.
_exceeding(found, listed) =
    Dict(read => (n, get(listed, read, 0)) for (read, n) in found if n > get(listed, read, 0))

# The text to add to the list for `n` reads: an entry that still needs its
# reason, or the line for an entry that exists.
function _listing(field, value, file, n, listed)
    any(((f, v, _),) -> f == field && v == value, keys(listed)) &&
        return "under the entry for this field and value: \"$file\" = $n"
    entry = Dict("field" => field, "value" => value, "reason" => "", "reads" => Dict(file => n))
    return sprint(io -> TOML.print(io, Dict("default" => [entry]); sorted=true))
end

@testset "Electrical defaults" begin
    root = pkgdir(BMOPFTools)
    names, patterns = _schema_fields!(Set{String}(), Set{String}(),
        JSON3.read(read(joinpath(root, "src", "validation", "schemas", "draft_bmopf_schema.json"), String)))
    # A renamed schema field must not leave a dead exclusion behind.
    @test issubset(NON_ELECTRICAL_FIELDS, names)
    # Fails if the schema can no longer be read as above.
    @test issubset(["length", "s_rating", "tap", "v_nom", "terminal_map"], names)
    fields = union(setdiff(names, NON_ELECTRICAL_FIELDS), EXTENSION_FIELDS)

    listed = Dict{NTuple{3,String},Int}()
    for entry in TOML.parsefile(ELECTRICAL_DEFAULTS_FILE)["default"]
        @test !isempty(strip(entry["reason"])) && !occursin('\n', entry["reason"])
        for (file, n) in entry["reads"]
            read = (entry["field"], entry["value"], file)
            @test !haskey(listed, read) && n > 0
            listed[read] = n
        end
    end

    found = Dict{NTuple{3,String},Int}()
    lines = Dict{NTuple{3,String},Vector{Int}}()
    for top in ("src", "ext"), (dir, _, files) in walkdir(joinpath(root, top)), file in files
        endswith(file, ".jl") || continue
        path = joinpath(dir, file)
        name = replace(relpath(path, root), '\\' => '/')
        parsed = Meta.parseall(read(path, String); filename=path)
        for (field, value, line) in _electrical_defaults!([], parsed, fields, patterns)
            key = (field, value, name)
            found[key] = get(found, key, 0) + 1
            push!(get!(lines, key, Int[]), line)
        end
    end

    for (key, (n, reviewed)) in sort!(collect(_exceeding(found, listed)))
        field, value, file = key
        @error "A silent electrical default was added. Refuse the absent field, or raise a " *
               "Finding. If the specification defines the default, list the read in " *
               "test/electrical_defaults.toml with the reason:\n" *
               _listing(field, value, file, n, listed) field value file lines=join(lines[key], ", ") found=n reviewed
    end
    @test isempty(_exceeding(found, listed))
    removed = _exceeding(listed, found)
    isempty(removed) || @warn "Listed electrical defaults are gone. Remove them from " *
        "test/electrical_defaults.toml, or lower their number." removed

    # The scanner on known input.
    scan(source) = [(field, value) for (field, value, _) in
                    _electrical_defaults!([], Meta.parseall(source), fields, patterns)]
    @test scan("get(line, \"length\", 1.0)") == [("length", "1.0")]
    @test scan("get!(line, :length, 0)") == [("length", "0")]
    @test scan("Base.get(x, \"tap\", (1.0))") == [("tap", "1.0")]
    @test scan("get(w, \"configuration\", \"WYE\")") == [("configuration", "\"WYE\"")]
    @test scan("get(lc, \"R_series_2_3\", 0.0)") == [("R_series_2_3", "0.0")]
    @test scan("get(x, \"r_series_\$side\", 0.0)") == [("r_series_*", "0.0")]
    @test scan("get(xsc, \"\$(i)_\$(j)\", 0.0)") == [("*_*", "0.0")]
    @test scan("get(w, \"r_dc\", get(w, \"r_ac\", nothing))") == [("r_dc", "get(w, \"r_ac\", nothing)")]
    @test scan("get(w, \"r_dc\", get(w, \"r_ac\", 0.0))") ==
          [("r_dc", "get(w, \"r_ac\", 0.0)"), ("r_ac", "0.0")]
    @test scan("pop!(x, \"length\", 1.0); BMOPFTools.get(x, Symbol(\"length\"), 1.0)") ==
          [("length", "1.0"), ("length", "1.0")]
    @test scan("get(x, \"length\", default_length())") == [("length", "default_length()")]
    @test scan("get(w, \"r_neutral\", 0.0)") == [("r_neutral", "0.0")]
    # Absence markers, non-electrical fields, comments and strings.
    @test isempty(scan("get(x, \"length\", nothing); get(x, \"tap\", NaN); get(x, \"p_nom\", Float64[])"))
    @test isempty(scan("get(x, \"topology\", \"—\"); get(x, \"x_sc\", Dict{String,Any}()); get(x, \"s_max\", [])"))
    @test isempty(scan("get(x, \"name\", \"unnamed\"); get(counts, key, 0)"))
    @test isempty(scan("# get(x, \"length\", 1.0)\ny = \"get(x, :length, 1.0)\""))
    # A new default value, a new file and one more read of a listed default fail.
    reviewed = Dict(("length", "1.0", "src/a.jl") => 1)
    @test isempty(_exceeding(reviewed, reviewed))
    @test length(_exceeding(Dict(("length", "0.0", "src/a.jl") => 1), reviewed)) == 1
    @test length(_exceeding(Dict(("length", "1.0", "src/b.jl") => 1), reviewed)) == 1
    @test length(_exceeding(Dict(("length", "1.0", "src/a.jl") => 2), reviewed)) == 1
    # The suggested entry can be pasted, and fails until it has a reason.
    entry = only(TOML.parse(_listing("configuration", "\"WYE\"", "src/a.jl", 2, reviewed))["default"])
    @test entry == Dict("field" => "configuration", "value" => "\"WYE\"", "reason" => "",
                        "reads" => Dict("src/a.jl" => 2))
    @test occursin("\"src/b.jl\" = 1", _listing("length", "1.0", "src/b.jl", 1, reviewed))
end

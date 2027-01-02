# config.jl
#
# Centralized, user-tunable thresholds for the analysis, validation, and
# augmentation passes. Defaults live in `config/default.toml` (shipped with
# the package) and are loaded once at load time into `_DEFAULT_CONFIG`.
#
# Each entry point that consumes thresholds takes a `config=` keyword that
# defaults to `_DEFAULT_CONFIG`; callers can pass a merged override built with
# `load_config`. This mirrors the existing `domain_rules_check(thresholds=...)`
# pattern, just sourced from a file instead of an inline `const Dict`.
#
# The packaged defaults are also the schema: a user file may only set keys
# that the defaults declare, with a value of the same kind. See
# `_config_problems`.

import TOML

# Absolute path to the shipped default configuration.
const _DEFAULT_CONFIG_PATH = normpath(joinpath(@__DIR__, "..", "config", "default.toml"))
# The defaults are parsed at precompile time; recompile when the file changes.
include_dependency(_DEFAULT_CONFIG_PATH)

"""
    _deep_merge(base, override) -> Dict

Recursively merge `override` onto `base`. Nested `AbstractDict`s are merged
key-by-key; any other value in `override` replaces the one in `base`. Neither
input is mutated.
"""
function _deep_merge(base::AbstractDict, override::AbstractDict)
    out = Dict{String,Any}(string(k) => v for (k, v) in base)
    for (k, v) in override
        k = string(k)
        if v isa AbstractDict && get(out, k, nothing) isa AbstractDict
            out[k] = _deep_merge(out[k], v)
        else
            out[k] = v
        end
    end
    out
end

# ---------------------------------------------------------------------------
# Schema check against the packaged defaults
# ---------------------------------------------------------------------------

# Tables whose keys are user-defined names (a new smart-IBR region, say). Their
# contents are passed through unchecked; the consuming pass validates them.
const _CONFIG_OPEN_TABLES = ("augment.smart_ibr.regions", "provenance.earthing.profiles")

# Optional subtables absent from the defaults. The key is the subtable's name,
# the value a function of the parent path that says whether it may appear there
# and returns the template its keys and kinds are checked against.
# `operational.feeder_length.<band>.multi_boundary` takes the band's own keys.
function _config_optional_template(parent::String, name::String, parent_template::AbstractDict)
    if name == "multi_boundary" && startswith(parent, "operational.feeder_length.")
        return Dict{String,Any}(k => v for (k, v) in parent_template if !(v isa AbstractDict))
    end
    nothing
end

# Keys that earlier releases read and this one ignores. A user file that still
# sets one gets a warning, not an error, so a full copy of an old default file
# keeps loading. The value says why the key no longer has an effect.
const _CONFIG_RETIRED_KEYS = Dict{String,String}(
    # PSK-000002: finite earthing impedances stay finite in earthing reports.
    "provenance.grounding.earth_solid_ohm" =>
        "finite earthing impedances are reported as finite and protective-earthing systems are not classified",
    "provenance.grounding.earth_isolated_ohm" =>
        "finite earthing impedances are reported as finite and protective-earthing systems are not classified",
    "provenance.dss_defaults.emergamps" =>
        "emergamps does not reach i_max, so no OpenDSS-default fingerprint matches it",
)

_config_path(parent::String, key) = isempty(parent) ? string(key) : string(parent, ".", key)

# The kind a value has for schema purposes. Integers and floats are distinct so
# a count cannot silently become fractional; an integer is accepted where the
# default is a float (TOML users write `1000` for `1000.0`).
function _config_kind(v)
    v isa Bool && return :bool
    v isa Integer && return :integer
    v isa Real && return :float
    v isa AbstractString && return :string
    v isa AbstractDict && return :table
    v isa AbstractVector && return :array
    :other
end

_config_article(kind::Symbol) = kind in (:integer, :array, :other) ? "an $(kind)" : "a $(kind)"

# Whether a value fits a default of kind `expected`. An integer is accepted
# where the default is a float, and an integer-valued float (`25.0`) where it is
# an integer, as JSON Schema's "integer" type does; `_config_normalize` stores
# both in the default's kind.
function _config_value_ok(expected::Symbol, v)
    got = _config_kind(v)
    expected == got && return true
    expected == :float && got == :integer && return true
    expected == :integer && got == :float && _config_integral_float(v) && return true
    false
end

_config_integral_float(v) =
    v isa AbstractFloat && isfinite(v) && isinteger(v) && typemin(Int) <= v <= typemax(Int)

# Levenshtein distance, used only to suggest a close key name.
function _config_edit_distance(a::AbstractString, b::AbstractString)
    a, b = collect(a), collect(b)
    prev = collect(0:length(b))
    for i in eachindex(a)
        cur = similar(prev); cur[1] = i
        for j in eachindex(b)
            cur[j+1] = min(prev[j+1] + 1, cur[j] + 1, prev[j] + (a[i] == b[j] ? 0 : 1))
        end
        prev = cur
    end
    prev[end]
end

function _config_suggestion(key::String, candidates)
    best, dist = nothing, typemax(Int)
    for c in candidates
        d = _config_edit_distance(lowercase(key), lowercase(c))
        d < dist && ((best, dist) = (c, d))
    end
    best !== nothing && dist <= max(2, length(key) ÷ 3) ? " (did you mean `$best`?)" : ""
end

"""
    _config_problems(cfg, template=_PACKAGED_DEFAULTS) -> (problems, retired)

Compare a configuration with the packaged defaults. `problems` lists, as
strings naming the dotted key path, every key the defaults do not declare and
every value whose kind (bool, integer, float, string, array, table) differs
from the default. `retired` lists the dotted paths of keys in
`_CONFIG_RETIRED_KEYS` that `cfg` sets. Keys the defaults declare but `cfg`
omits are not problems: a partial file is merged over the defaults.
"""
function _config_problems(cfg::AbstractDict, template::AbstractDict=_PACKAGED_DEFAULTS)
    problems, retired = String[], String[]
    _config_walk!(problems, retired, cfg, template, "")
    problems, retired
end

function _config_walk!(problems, retired, cfg::AbstractDict, template::AbstractDict, parent::String)
    for (k, v) in cfg
        key = string(k)
        path = _config_path(parent, key)
        if haskey(_CONFIG_RETIRED_KEYS, path)
            push!(retired, path)
            continue
        end
        expected = get(template, key, nothing)
        if expected === nothing
            sub = v isa AbstractDict ? _config_optional_template(parent, key, template) : nothing
            if sub !== nothing
                _config_walk!(problems, retired, v, sub, path)
            elseif v isa AbstractDict && _config_only_retired(v, path)
                _config_walk!(problems, retired, v, Dict{String,Any}(), path)
            else
                push!(problems, "unknown key `$path`" *
                                _config_suggestion(key, keys(template)))
            end
            continue
        end
        ek, gk = _config_kind(expected), _config_kind(v)
        if !_config_value_ok(ek, v)
            push!(problems, "`$path` must be $(_config_article(ek)), got $(_config_article(gk)) ($(repr(v)))")
        elseif ek == :table
            path in _CONFIG_OPEN_TABLES && continue
            _config_walk!(problems, retired, v, expected, path)
        elseif ek == :array
            _config_check_array!(problems, v, expected, path)
        end
    end
end

# A table that exists only to hold retired keys (`[provenance.grounding]`).
_config_only_retired(t::AbstractDict, path::String) =
    !isempty(t) && all(haskey(_CONFIG_RETIRED_KEYS, _config_path(path, k)) for k in keys(t))

# Keys whose empty default holds strings; config/reference.toml marks the same
# keys `items = "string"` (checked by test/config_schema_tests.jl).
const _CONFIG_STRING_ARRAYS = ("provenance.transformer_reference.series",
                               "provenance.conductor_reference.series",
                               "augment.transformer_snap.series",
                               "augment.conductor_snap.series")

# Array elements take the kind of the default's elements; an empty default
# holds numbers (`augment.voltage_snap.levels`) unless listed above.
function _config_check_array!(problems, v::AbstractVector, expected::AbstractVector, path::String)
    ek = !isempty(expected) ? _config_kind(first(expected)) :
         path in _CONFIG_STRING_ARRAYS ? :string : :float
    for (i, x) in enumerate(v)
        gk = _config_kind(x)
        _config_value_ok(ek, x) && continue
        push!(problems, "`$path[$i]` must be $(_config_article(ek)), got $(_config_article(gk)) ($(repr(x)))")
        return
    end
end

function _config_throw(problems, source)
    isempty(problems) && return
    throw(ArgumentError("invalid BMOPFTools configuration$(source):\n  - " *
                        join(problems, "\n  - ") *
                        "\nThe packaged defaults in config/default.toml list every key and its kind."))
end

function _config_warn_retired(retired, source)
    isempty(retired) && return
    for path in sort!(unique(retired))
        @warn "load_config: `$path`$(source) no longer has an effect and is ignored: " *
              _CONFIG_RETIRED_KEYS[path] * "."
    end
end

# Drop retired keys (and tables left empty by that) so they never reach a pass.
function _config_strip_retired(cfg::AbstractDict, parent::String="")
    out = Dict{String,Any}()
    for (k, v) in cfg
        path = _config_path(parent, k)
        haskey(_CONFIG_RETIRED_KEYS, path) && continue
        if v isa AbstractDict && !(path in _CONFIG_OPEN_TABLES)
            sub = _config_strip_retired(v, path)
            (isempty(sub) && !isempty(v)) && continue
            out[string(k)] = sub
        else
            out[string(k)] = v
        end
    end
    out
end

# Integers written where the default is a float become floats, and
# integer-valued floats written where the default is an integer become
# integers, so the merged configuration (and its fingerprint) does not depend
# on how a number was typed.
function _config_normalize(cfg::AbstractDict, template::AbstractDict)
    out = Dict{String,Any}()
    for (k, v) in cfg
        key = string(k)
        t = get(template, key, nothing)
        out[key] = if v isa AbstractDict && t isa AbstractDict
            _config_normalize(v, t)
        elseif v isa Integer && !(v isa Bool) && t isa AbstractFloat
            Float64(v)
        elseif t isa Integer && !(t isa Bool) && _config_integral_float(v)
            Int(v)
        elseif v isa AbstractVector && t isa AbstractVector && (isempty(t) || first(t) isa AbstractFloat)
            Any[x isa Integer && !(x isa Bool) ? Float64(x) : x for x in v]
        else
            v
        end
    end
    out
end

"""
    load_config(path=nothing) -> Dict{String,Any}

Load a BMOPFTools threshold configuration.

With no argument, returns a fresh copy of the shipped defaults. With a `path`
to a user TOML file, the file is parsed and deep-merged *over* the defaults, so
the file need only specify the keys it wants to change.

The packaged defaults are also the schema. A key the defaults do not declare,
or a value of a different kind (bool, integer, float, string, array, table),
throws an `ArgumentError` that names every offending key by its dotted path.
An integer is accepted where the default is a float, and an integer-valued
float such as `25.0` where it is an integer; each is stored in the default's
kind. Keys that earlier releases
read and this one ignores are dropped with a warning.

Every key, its default, kind, unit and the Findings it decides are listed in
the [configuration reference](@ref config-reference); the same information is
in `schemas/config.schema.json`.

The returned dict is sectioned exactly like `config/default.toml`
(`["domain_rules"]`, `["thermal"]`, `["provenance"]["dss_defaults"]`, …) and is
suitable to pass to any entry point's `config=` keyword:

    cfg = load_config("my_lv_feeder.toml")
    report = analyze(net; config=cfg)
"""
function load_config(path::Union{AbstractString,Nothing}=nothing)::Dict{String,Any}
    defaults = TOML.parsefile(_DEFAULT_CONFIG_PATH)
    path === nothing && return defaults
    isfile(path) || throw(ArgumentError("config file not found: $path"))
    user = TOML.parsefile(path)
    problems, retired = _config_problems(user, defaults)
    _config_throw(problems, " in $path")
    _config_warn_retired(retired, " in $path")
    merged = _deep_merge(defaults, _config_normalize(_config_strip_retired(user), defaults))
    _solution_tolerances(merged)    # throws on a negative or non-finite tolerance
    _config_check_regions(merged)
    merged
end

# Loaded once at package load. Treated as read-only; callers that need
# different values pass an override built with `load_config`.
const _DEFAULT_CONFIG = load_config()

# An untouched copy of the packaged defaults, the reference for schema checks
# and for the overrides recorded in a report (callers can mutate
# `_DEFAULT_CONFIG` itself, since it is an ordinary Dict).
const _PACKAGED_DEFAULTS = load_config()

"""
    _check_config(cfg) -> nothing

Schema-check a configuration passed to an entry point as a Dict (for example
one built with `load_config()` and then edited in code). Throws the same
`ArgumentError` as [`load_config`](@ref) for unknown keys and wrong kinds;
retired keys warn.
"""
function _check_config(cfg::AbstractDict)
    cfg === _DEFAULT_CONFIG && return nothing
    problems, retired = _config_problems(cfg)
    _config_throw(problems, "")
    _config_warn_retired(retired, "")
    _config_check_regions(cfg)
    nothing
end

# ---------------------------------------------------------------------------
# Recording the configuration a report used
# ---------------------------------------------------------------------------

# Deterministic JSON text: keys sorted at every level, numbers as JSON3 writes
# them. TOML allows `inf` and `nan`, which JSON cannot hold; they are written
# as the strings "Inf", "-Inf" and "NaN" (see `_config_jsonable`).
function _config_canonical(io::IO, v)
    if v isa AbstractDict
        print(io, '{')
        for (i, k) in enumerate(sort!(collect(string.(keys(v)))))
            i > 1 && print(io, ',')
            JSON3.write(io, k); print(io, ':')
            _config_canonical(io, v[k])
        end
        print(io, '}')
    elseif v isa AbstractVector
        print(io, '[')
        for (i, x) in enumerate(v)
            i > 1 && print(io, ',')
            _config_canonical(io, x)
        end
        print(io, ']')
    else
        JSON3.write(io, _config_jsonable(v))
    end
end

# A JSON-ready copy: non-finite floats become "Inf", "-Inf" or "NaN".
_config_jsonable(v::AbstractFloat) = isfinite(v) ? v : string(v)
_config_jsonable(v::AbstractDict) = Dict{String,Any}(string(k) => _config_jsonable(x) for (k, x) in v)
_config_jsonable(v::AbstractVector) = Any[_config_jsonable(x) for x in v]
_config_jsonable(v) = v

# Hash of the configuration in its normalized kinds, so `1` and `1.0` written
# for a float default (in a file or in code) give the same fingerprint.
_config_sha256(cfg::AbstractDict) =
    bytes2hex(SHA.sha256(sprint(_config_canonical, _config_normalize(cfg, _PACKAGED_DEFAULTS))))

# Dotted path => value for every leaf of `cfg` that differs from `ref` or that
# `ref` lacks. Open tables are compared as whole values.
function _config_overrides!(out::Dict{String,Any}, cfg::AbstractDict, ref, parent::String)
    for (k, v) in cfg
        path = _config_path(parent, k)
        r = ref isa AbstractDict ? get(ref, string(k), missing) : missing
        if v isa AbstractDict && r isa AbstractDict && !(path in _CONFIG_OPEN_TABLES)
            _config_overrides!(out, v, r, path)
        elseif r === missing || !isequal(_config_normalize_leaf(v), _config_normalize_leaf(r))
            out[path] = _config_jsonable(v)
        end
    end
    out
end

_config_normalize_leaf(v) = v isa Integer && !(v isa Bool) ? Float64(v) :
    v isa AbstractVector ? Any[_config_normalize_leaf(x) for x in v] : v

"""
    _config_record(cfg) -> Dict{String,Any}

The record of a configuration stored in `report.results[:config]`:

- `"overrides"`: dotted key path => value for every setting that differs from
  the packaged defaults (empty when the defaults were used); a non-finite
  number appears as the string `"Inf"`, `"-Inf"` or `"NaN"`;
- `"sha256"`: SHA-256 of the canonical JSON of the full configuration;
- `"defaults_sha256"`: the same for the packaged defaults, so two reports can
  be compared without the files.

Together with the package version this reproduces the thresholds behind a report.
"""
function _config_record(cfg::AbstractDict)
    cfg = _config_section(cfg)      # with the defaults that a partial dict leaves out
    Dict{String,Any}(
        "overrides" => _config_overrides!(Dict{String,Any}(), cfg, _PACKAGED_DEFAULTS, ""),
        "sha256" => _config_sha256(cfg),
        "defaults_sha256" => _CONFIG_DEFAULTS_SHA256,
    )
end

const _CONFIG_DEFAULTS_SHA256 = _config_sha256(_PACKAGED_DEFAULTS)

"""
    _config_section(cfg, path...) -> Dict{String,Any}

The table at `path` of `cfg`, merged over the same table of the packaged
defaults. A pass reads its thresholds through this, so a partial dict (a
`thresholds=` argument naming only the keys a caller changes, or a config that
predates a section) still finds every key, and each default is written once,
in `config/default.toml`. The result is a fresh copy: changing it, at any
depth, leaves the packaged defaults and `cfg` untouched. A value on the path
that is not a table throws an `ArgumentError` that names it: the defaults would
hide the mistake. Keys inside the table are not checked here; `_check_config`
does that at the entry points.
"""
function _config_section(cfg::AbstractDict, path::AbstractString...)
    base = _PACKAGED_DEFAULTS
    for p in path
        base = base[p]
    end
    given = cfg
    for (k, p) in enumerate(path)
        haskey(given, p) || return deepcopy(base)
        given = given[p]
        given isa AbstractDict || throw(ArgumentError("invalid BMOPFTools configuration:\n  - " *
            "`$(join(path[1:k], "."))` must be a table, got $(repr(given))"))
    end
    # `_deep_merge` shares the tables it does not override, so copy.
    deepcopy(_deep_merge(base, given))
end

"""
    _config_check_numbers(section, prefix; counts=(), nonnegative=(), at_least_one=(), fractions=())

Range-check numeric keys of a section that `_config_problems` has already
kind-checked: `counts` must be integers >= 1, `nonnegative` finite and >= 0,
`at_least_one` finite and >= 1, `fractions` finite in [0, 1]. Throws one
`ArgumentError` naming every offending key by its dotted path under `prefix`.
"""
function _config_check_numbers(sec::AbstractDict, prefix::AbstractString;
                               counts=(), nonnegative=(), at_least_one=(), fractions=())
    bad = String[]
    num(v) = v isa Real && !(v isa Bool) && isfinite(v)
    for k in counts
        v = sec[k]; v isa Integer && !(v isa Bool) && v >= 1 || push!(bad, "`$prefix.$k` must be an integer of at least 1, got $(repr(v))")
    end
    for k in nonnegative
        v = sec[k]; num(v) && v >= 0 || push!(bad, "`$prefix.$k` must be a finite number of at least 0, got $(repr(v))")
    end
    for k in at_least_one
        v = sec[k]; num(v) && v >= 1 || push!(bad, "`$prefix.$k` must be a finite number of at least 1, got $(repr(v))")
    end
    for k in fractions
        v = sec[k]; num(v) && 0 <= v <= 1 || push!(bad, "`$prefix.$k` must be a finite number in [0, 1], got $(repr(v))")
    end
    isempty(bad) || throw(ArgumentError("invalid BMOPFTools configuration:\n  - " * join(bad, "\n  - ")))
    sec
end

# A two-letter country code with an optional suffix, in capitals, or "".
function _config_check_country(value, path::AbstractString)
    value isa AbstractString || throw(ArgumentError(
        "invalid BMOPFTools configuration:\n  - `$path` must be a string; got $(repr(value))"))
    code = uppercase(strip(value))
    isempty(code) || occursin(r"^[A-Z]{2}(-.+)?$", code) || throw(ArgumentError(
        "invalid BMOPFTools configuration:\n  - `$path` must be a two-letter code such as \"AU\" or \"GB\", " *
        "optionally with a suffix as in \"GB-NGED\", or empty; got $(repr(value))"))
    code
end

# The region codes whose form is checked when a configuration is read.
function _config_check_regions(cfg::AbstractDict)
    prov = get(cfg, "provenance", Dict{String,Any}())
    _config_check_country(get(prov, "region", ""), "provenance.region")
    _config_check_country(get(get(prov, "load_placement", Dict{String,Any}()), "region", ""),
                          "provenance.load_placement.region")
    nothing
end

# The region a regional check uses, in capitals, and where it comes from:
#
#   "check"   the check's own table, `provenance.<check>.region`
#   "off"     that key is "none": the check is off whatever the shared region is
#   "shared"  `provenance.region`
#   "unset"   neither names a region
#
# The passes read their region here, so that a direct call of a pass and a call
# through `analyze` agree.
function _effective_region(cfg::AbstractDict, check::AbstractString)
    prov = get(cfg, "provenance", nothing)
    prov isa AbstractDict || return (region="", source="unset")
    section = get(prov, check, nothing)
    given = section isa AbstractDict ? get(section, "region", "") : ""
    given isa AbstractString || throw(ArgumentError("invalid BMOPFTools configuration:\n  - " *
        "`provenance.$check.region` must be a string; got $(repr(given))"))
    own = uppercase(strip(given))
    own == "NONE" && return (region="", source="off")
    isempty(own) || return (region=own, source="check")
    shared = _config_check_country(get(prov, "region", ""), "provenance.region")
    isempty(shared) ? (region="", source="unset") : (region=shared, source="shared")
end

# A check's own key names a region that `check` has no data for.
_no_region_data(check, region, available) = throw(ArgumentError(
    "`provenance.$check.region`: no reference data for region $(repr(region)); regions with data: " *
    "$(join(available, ", ")). A region within one of these works too, and \"none\" turns the check off."))

# `config` with `region` as the shared region; the caller's dictionary is not changed.
function _config_with_region(config::AbstractDict, region::AbstractString)
    code = _config_check_country(region, "region")
    prov = get(config, "provenance", Dict{String,Any}())
    given = _config_check_country(get(prov, "region", ""), "provenance.region")
    isempty(given) || _canonical_region(given) == _canonical_region(code) || throw(ArgumentError(
        "`region = $(repr(region))` contradicts `provenance.region = $(repr(given))` of the configuration"))
    isempty(code) && return config
    out = Dict{String,Any}(string(k) => v for (k, v) in config)
    out["provenance"] = Dict{String,Any}(string(k) => v for (k, v) in prov)
    out["provenance"]["region"] = code
    out
end

# Convenience section accessors — used as default keyword values so each pass
# stays decoupled from the file layout. Each merges over the packaged defaults,
# so a configuration built by hand may leave out any table or key.
_domain_thresholds(cfg=_DEFAULT_CONFIG) = _config_section(cfg, "domain_rules")
_thermal_cfg(cfg=_DEFAULT_CONFIG)       = _config_section(cfg, "thermal")

# Numeric keys of the `[solution]` section, merged over the packaged defaults
# so that a partial dict still finds every key. Each must be a finite
# non-negative number; `_check_config` has already rejected unknown keys and
# wrong kinds at the entry point.
function _solution_tolerances(cfg::AbstractDict=_DEFAULT_CONFIG)::Dict{String,Float64}
    section = _config_section(cfg, "solution")
    out = Dict{String,Float64}()
    for (k, v) in section
        v isa Bool && continue      # switches are read by `_solution_switch`
        v isa AbstractDict && continue  # subsections such as [solution.operability]
        v isa Real && isfinite(v) && v >= 0 || throw(ArgumentError(
            "invalid BMOPFTools configuration:\n  - `solution.$k` must be a " *
            "finite number of at least 0, got $(repr(v))"))
        out[k] = Float64(v)
    end
    return out
end

# A Boolean switch of the `[solution]` section, with the packaged default.
function _solution_switch(cfg::AbstractDict, key::String)::Bool
    value = _config_section(cfg, "solution")[key]
    value isa Bool || throw(ArgumentError(
        "invalid BMOPFTools configuration:\n  - `solution.$key` must be true or false, got $(repr(value))"))
    return value
end

_feeder_length_cfg(cfg=_DEFAULT_CONFIG) = _config_section(cfg, "operational", "feeder_length")
_dss_defaults_cfg(cfg=_DEFAULT_CONFIG)  = _config_section(cfg, "provenance", "dss_defaults")
_switch_like_cfg(cfg=_DEFAULT_CONFIG)   = _config_section(cfg, "provenance", "switch_like")
_transformer_reference_cfg(cfg=_DEFAULT_CONFIG) = _config_section(cfg, "provenance", "transformer_reference")
_conductor_reference_cfg(cfg=_DEFAULT_CONFIG) = _config_section(cfg, "provenance", "conductor_reference")
_earthing_cfg(cfg=_DEFAULT_CONFIG)      = _config_section(cfg, "provenance", "earthing")
_voltage_snap_cfg(cfg=_DEFAULT_CONFIG)  = _config_section(cfg, "augment", "voltage_snap")
_smart_ibr_cfg(cfg=_DEFAULT_CONFIG)     = _config_section(cfg, "augment", "smart_ibr")
_placement_cfg(cfg=_DEFAULT_CONFIG) = _config_section(cfg, "augment", "placement")

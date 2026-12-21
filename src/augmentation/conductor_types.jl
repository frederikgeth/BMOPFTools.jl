# augmentation/conductor_types.jl
#
# Standard overhead conductors: the loader for data/conductor_types.toml (or a
# utility's own catalogue in the same format). A conductor is one construction
# of a conductor standard; its ampacities are rating-table rows, each column
# carrying the conditions it holds under. This file only reads and derives;
# `conductor_wire_data` returns a `wire_data` entry but writes nothing into a
# case.

const _CONDUCTOR_TYPES_PATH =
    normpath(joinpath(@__DIR__, "..", "..", "data", "conductor_types.toml"))
const _CONDUCTOR_TYPES_SCHEMA = "bmopf-conductor-types/1"
const _CONDUCTOR_TABLES = Dict{String,Any}()

# A quantity may be given in the unit its source prints it in; each alternative
# names its factor to SI. A conductor gives at most one alternative per quantity.
const _KFT = 304.8
const _MILE = 1609.344
const _CONDUCTOR_UNITS = (
    area       = ("area_mm2" => 1e-6, "area_in2" => 0.0254^2),
    area_al    = ("area_aluminium_mm2" => 1e-6, "area_aluminium_in2" => 0.0254^2),
    area_steel = ("area_steel_mm2" => 1e-6,),
    diameter   = ("diameter_mm" => 1e-3, "diameter_in" => 0.0254),
    r_dc_20C   = ("r_dc_20C_ohm_per_km" => 1e-3, "r_dc_20C_ohm_per_kft" => 1 / _KFT),
    r_ac       = ("r_ac_ohm_per_km" => 1e-3, "r_ac_ohm_per_kft" => 1 / _KFT,
                  "r_ac_ohm_per_mile" => 1 / _MILE),
    gmr        = ("gmr_mm" => 1e-3, "gmr_ft" => 0.3048),
    xa         = ("xa_ohm_per_km" => 1e-3, "xa_ohm_per_kft" => 1 / _KFT),
)
const _CONDUCTOR_VALUE_FIELDS = (
    "stranding", "r_ac_temperature_C", "alpha_20_per_C",
    (first(p) for alts in _CONDUCTOR_UNITS for p in alts)...)

# The SI value of `quantity` from whichever unit alternative the entry carries.
function _conductor_si(c::AbstractDict, quantity::Symbol)
    for (field, factor) in getfield(_CONDUCTOR_UNITS, quantity)
        haskey(c, field) && return factor * Float64(c[field])
    end
    nothing
end

function _conductor_unit_problems(raw)
    p = String[]
    for c in get(raw, "conductor", Any[])
        id = get(c, "id", "<no id>")
        for q in keys(_CONDUCTOR_UNITS)
            n = count(f -> haskey(c, first(f)), getfield(_CONDUCTOR_UNITS, q))
            n > 1 && push!(p, "conductor '$id' gives $q in more than one unit")
        end
        _conductor_si(c, :diameter) === nothing && push!(p, "conductor '$id' has no diameter")
        haskey(c, "code") || push!(p, "conductor '$id' has no code")
        _conductor_si(c, :r_ac) === nothing || haskey(c, "r_ac_temperature_C") ||
            push!(p, "conductor '$id' gives an AC resistance without its temperature")
    end
    p
end
const _RATING_VALUE_FIELDS = ("amps", "max_conductor_C")

# Rating rows and tables: each row names a known conductor and table once and
# gives only columns the table defines. A maximum conductor temperature comes
# from the row or the column, or is absent where the source states none.
function _conductor_rating_problems(raw)
    p = String[]
    tables = get(raw, "rating_table", Dict{String,Any}())
    sources = get(raw, "sources", Dict{String,Any}())
    for (k, t) in tables
        get(t, "source", nothing) in keys(sources) ||
            push!(p, "rating_table '$k' names unknown source $(repr(get(t, "source", nothing)))")
        haskey(t, "region") || push!(p, "rating_table '$k' has no region")
        get(t, "columns", nothing) isa AbstractDict && !isempty(t["columns"]) ||
            push!(p, "rating_table '$k' has no columns")
    end
    cids = Set(get(c, "id", nothing) for c in get(raw, "conductor", Any[]))
    seen = Set{Tuple{Any,Any}}()
    for (i, r) in enumerate(get(raw, "rating", Any[]))
        label = "rating $i ($(get(r, "conductor", "?")), $(get(r, "table", "?")))"
        get(r, "conductor", nothing) in cids || push!(p, "$label names an unknown conductor")
        key = (get(r, "conductor", nothing), get(r, "table", nothing))
        key in seen && push!(p, "$label repeats a conductor and table")
        push!(seen, key)
        t = get(tables, get(r, "table", ""), nothing)
        t === nothing && (push!(p, "$label names an unknown rating table"); continue)
        cols = get(t, "columns", Dict{String,Any}())
        amps = get(r, "amps", nothing)
        amps isa AbstractDict && !isempty(amps) || (push!(p, "$label has no amps"); continue)
        for (c, a) in amps
            haskey(cols, c) || push!(p, "$label gives column '$c', which the table does not define")
            a isa Real && a > 0 || push!(p, "$label column '$c' is not a positive current")
        end
        _type_provenance_problems!(p, raw, label, r, _RATING_VALUE_FIELDS)
    end
    p
end

function _conductor_library(path::AbstractString)
    _read_type_library(path; schema = _CONDUCTOR_TYPES_SCHEMA, entry_key = "conductor",
                       value_fields = _CONDUCTOR_VALUE_FIELDS,
                       extra_problems = raw -> vcat(_conductor_unit_problems(raw),
                                                    _conductor_rating_problems(raw)))
end

_opt(x, scale = 1.0) = x === nothing ? nothing : scale * Float64(x)

# Parsed catalogue: conductors by id and rating rows by conductor id. Cached
# per path; a user catalogue is read once per session.
function _conductor_type_table(path::AbstractString = _CONDUCTOR_TYPES_PATH)
    key = abspath(path)
    haskey(_CONDUCTOR_TABLES, key) && return _CONDUCTOR_TABLES[key]
    lib = _conductor_library(path)
    conductors = Dict{String,Any}()
    for c in lib.entries
        sr = lib.series[c["series"]]
        d = _conductor_si(c, :diameter)
        conductors[c["id"]] = (
            id = c["id"], series = c["series"], region = sr["region"],
            standard = get(sr, "standard", nothing), family = get(sr, "family", nothing),
            frequency_Hz = _opt(get(sr, "frequency_Hz", nothing)),
            code = c["code"], aliases = String.(get(c, "aliases", String[])),
            size = get(c, "size", nothing), stranding = get(c, "stranding", nothing),
            area_m2 = _conductor_si(c, :area),
            area_aluminium_m2 = _conductor_si(c, :area_al),
            area_steel_m2 = _conductor_si(c, :area_steel),
            diameter_m = d, radius_m = d / 2,
            r_dc_20C = _conductor_si(c, :r_dc_20C),
            r_ac = _conductor_si(c, :r_ac),
            r_ac_temperature_C = _opt(get(c, "r_ac_temperature_C", nothing)),
            gmr_m = _conductor_si(c, :gmr),
            xa = _conductor_si(c, :xa),
            alpha_20 = _opt(get(c, "alpha_20_per_C", nothing)),
            note = get(c, "note", nothing),
            provenance = _type_provenance(lib, c))
    end
    tables = get(lib.raw, "rating_table", Dict{String,Any}())
    ratings = Dict{String,Vector{Any}}()
    for r in get(lib.raw, "rating", Any[])
        t = tables[r["table"]]
        basis = _type_basis(lib, r["provenance"]["amps"])
        for (col, a) in sort!(collect(r["amps"]); by = first)
            cond = t["columns"][col]
            tmax = haskey(r, "max_conductor_C") ? Float64(r["max_conductor_C"]) :
                   _opt(get(cond, "max_conductor_C", nothing))
            push!(get!(ratings, r["conductor"], Any[]), (
                table = r["table"], column = col, region = t["region"],
                i_max = Float64(a), max_conductor_C = tmax,
                duty = get(cond, "duty", nothing),
                conditions = Dict{String,Any}(cond),
                provenance = basis))
        end
    end
    _CONDUCTOR_TABLES[key] = (conductors = conductors, ratings = ratings,
                              tables = tables, library = lib)
end

_conductor_lib_path(library) = library === nothing ? _CONDUCTOR_TYPES_PATH : String(library)

_conductor_names(c) = uppercase.(vcat(c.code, c.aliases))

"""
    conductor_types(; region=nothing, series=nothing, code=nothing,
                    library=nothing) -> Vector{String}

Ids of the standard overhead conductors in `data/conductor_types.toml`, sorted,
optionally filtered by `region` (a conductor for `"AU"` applies in `"AU-QLD"`),
`series` (for example `"AU-AAC1350"`) and `code` (the code name or an alias,
case-insensitive, such as `"moon"`). `library` names another catalogue in the
same format, such as a utility's own standard conductors.

See [`conductor_type`](@ref) for what a conductor holds and
[`conductor_ratings`](@ref) for its ampacities.
"""
function conductor_types(; region=nothing, series=nothing, code=nothing, library=nothing)
    t = _conductor_type_table(_conductor_lib_path(library)).conductors
    keep(c) = (region === nothing || _type_region_applies(c.region, String(region))) &&
              (series === nothing || c.series == series) &&
              (code === nothing || uppercase(String(code)) in _conductor_names(c))
    sort!([id for (id, c) in t if keep(c)])
end

"""
    conductor_type(id; library=nothing) -> NamedTuple

One standard overhead conductor: a construction of a conductor standard, such
as AS/NZS 1531 AAC 1350 "Moon". Fields, in SI units:

- `id`, `series`, `region`, `standard`, `family`, `frequency_Hz` (of the AC
  resistance and `xa`);
- `code`, `aliases` (other spellings found in sources and network data),
  `size` (the AWG or kcmil designation of North American conductors),
  `stranding`;
- `area_m2`, `area_aluminium_m2`, `area_steel_m2`, `diameter_m`, `radius_m`;
- `r_dc_20C`, the DC resistance at 20 °C [Ω/m]; `r_ac`, the AC resistance
  [Ω/m] at `r_ac_temperature_C`, including skin effect and, for
  steel-reinforced conductors, core magnetization;
- `gmr_m`, the geometric mean radius; `xa`, the inductive reactance to
  0.3048 m at `frequency_Hz` [Ω/m], as the source prints it;
- `alpha_20`, the temperature coefficient of resistance at 20 °C [1/°C];
- each `nothing` where no source or assumption gives it; `note` where the
  catalogue omits a value a source prints inconsistently;
- `provenance`, a `Dict` from catalogue field name to its basis
  `(kind, key, grade, text, url)`.

A conductor's ampacity depends on the weather and the allowed temperature, so
it is not a field here: see [`conductor_ratings`](@ref).

# Example
```julia
c = conductor_type("AU-AAC1350-MOON")
c.r_ac * 1e3, c.gmr_m * 1e3        # Ω/km at 75 °C, mm
c.provenance["gmr_mm"].text
```
"""
function conductor_type(id::Union{AbstractString,Symbol}; library=nothing)
    t = _conductor_type_table(_conductor_lib_path(library)).conductors
    key = String(id)
    haskey(t, key) && return t[key]
    byname = [k for (k, c) in t if uppercase(key) in _conductor_names(c)]
    throw(ArgumentError("unknown conductor '$key'" *
        (isempty(byname) ? "; see conductor_types()" :
         "; that code name is conductor $(join(sort!(byname), ", "))")))
end

"""
    conductor_ratings(id; region=nothing, table=nothing, duty=nothing,
                      library=nothing) -> Vector{NamedTuple}

The published ampacities of conductor `id`, one per rating-table column, each
`(table, column, region, i_max, max_conductor_C, duty, conditions, provenance)`:
`i_max` in A, `max_conductor_C` and `duty` `nothing` where the source states none, `conditions` the column's stated conditions (`ambient_C`,
`wind_m_per_s`, `wind_angle_deg`, `solar_direct_W_per_m2`, `emissivity`, ...;
a condition the source does not state is absent), `provenance` the source of
the currents. Optionally filtered by `region` (tables whose region applies
there), `table` and `duty` (`"normal"` or `"emergency"`).

A rating holds only under its conditions: choose the column that describes the
network (climate, season, normal or emergency duty) rather than the largest
current.

# Example
```julia
r = conductor_ratings("AU-AAC1350-MOON"; table = "ergon_stnw3361", duty = "normal")
[(x.column, x.i_max) for x in r]
```
"""
function conductor_ratings(id::Union{AbstractString,Symbol}; region=nothing, table=nothing,
                           duty=nothing, library=nothing)
    t = _conductor_type_table(_conductor_lib_path(library))
    conductor_type(id; library)   # unknown ids throw
    rs = get(t.ratings, String(id), Any[])
    filter(r -> (region === nothing || _type_region_applies(r.region, String(region))) &&
                (table === nothing || r.table == table) &&
                (duty === nothing || r.duty == duty), rs)
end

"""
    conductor_wire_data(id; rating=nothing, library=nothing) -> Dict{String,Any}

A `wire_data` entry for conductor `id`, for a `line_geometry` that
[`compile_linecode`](@ref) turns into a linecode: `kind = "overhead"`, `r_ac`
at `temperature_ref` with `alpha_20` (so a geometry's `temperature` rescales
it), `r_dc`, `gmr` and `radius`, in SI. Fields the catalogue does not give are
left out, so the engine's cross-defaults apply and are recorded (for example
the solid-round GMR of a steel conductor).

`rating = (table, column)` also sets `i_max` to that published rating; with
no rating the entry has no current limit. The entry carries no provenance of
its own: record `conductor_type(id).provenance` with the case.

# Example
```julia
net["wire_data"]["moon"] = conductor_wire_data("AU-AAC1350-MOON";
    rating = ("ergon_stnw3361", "south_coastal_summer_noon_normal"))
```
"""
function conductor_wire_data(id::Union{AbstractString,Symbol}; rating=nothing, library=nothing)
    c = conductor_type(id; library)
    w = Dict{String,Any}("kind" => "overhead", "radius" => c.radius_m)
    if c.r_ac !== nothing
        w["r_ac"] = c.r_ac
        c.r_ac_temperature_C === nothing || (w["temperature_ref"] = c.r_ac_temperature_C)
    end
    c.r_dc_20C === nothing || (w["r_dc"] = c.r_dc_20C)
    c.gmr_m === nothing || (w["gmr"] = c.gmr_m)
    c.alpha_20 === nothing || (w["alpha_20"] = c.alpha_20)
    if rating !== nothing
        tab, col = rating
        rs = conductor_ratings(id; table = String(tab), library)
        i = findfirst(r -> r.column == String(col), rs)
        i === nothing && throw(ArgumentError(
            "conductor '$(c.id)' has no rating '$col' in table '$tab'; " *
            "its columns there: $(join([r.column for r in rs], ", "))"))
        w["i_max"] = rs[i].i_max
    end
    w
end

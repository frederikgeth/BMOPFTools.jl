# augmentation/conductor_types.jl
#
# Standard overhead conductors: the loader for data/conductor_types.toml (or a
# utility's own catalog in the same format). A conductor is one construction
# of a conductor standard, held as primitive data (stranding, materials,
# diameter, DC resistance); its ampacities are rating-table rows, each column
# carrying the conditions it holds under. Impedances are not catalog data:
# `conductor_parameters` derives them with the calculation layer in
# lineconstants/stranded.jl. This file only reads and derives;
# `conductor_wire_data` returns a `wire_data` entry but writes nothing into a
# case.

const _CONDUCTOR_TYPES_PATH =
    normpath(joinpath(@__DIR__, "..", "..", "data", "conductor_types.toml"))
const _CONDUCTOR_TYPES_SCHEMA = "bmopf-conductor-types/2"
const _CONDUCTOR_TABLES = Dict{String,Any}()

# A quantity may be given in the unit its source prints it in; each alternative
# names its factor to SI. A conductor gives at most one alternative per quantity.
const _KFT = 304.8
const _MILE = 1609.344
const _CONDUCTOR_UNITS = (
    area       = ("area_mm2" => 1e-6, "area_in2" => 0.0254^2),
    area_al    = ("area_aluminum_mm2" => 1e-6, "area_aluminum_in2" => 0.0254^2),
    area_steel = ("area_steel_mm2" => 1e-6,),
    diameter   = ("diameter_mm" => 1e-3, "diameter_in" => 0.0254),
    r_dc_20C   = ("r_dc_20C_ohm_per_km" => 1e-3, "r_dc_20C_ohm_per_kft" => 1 / _KFT),
)
const _CONDUCTOR_VALUE_FIELDS = (
    "stranding", "alpha_20_per_C",
    (first(p) for alts in _CONDUCTOR_UNITS for p in alts)...)
# Published impedances belong to the calculation layer's test oracles, not to
# a catalog of primitive data; schema 1 carried them.
const _CONDUCTOR_IMPEDANCE_FIELDS = (
    "r_ac_ohm_per_km", "r_ac_ohm_per_kft", "r_ac_ohm_per_mile", "r_ac_temperature_C",
    "gmr_mm", "gmr_ft", "xa_ohm_per_km", "xa_ohm_per_kft")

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
        haskey(c, "code") || push!(p, "conductor '$id' has no code")
        for f in _CONDUCTOR_IMPEDANCE_FIELDS
            haskey(c, f) && push!(p, "conductor '$id' carries '$f': impedances are " *
                "derived by the calculation layer, not stored (published values go " *
                "to its test oracles)")
        end
        s = get(c, "stranding", nothing)
        if !(s isa AbstractString)
            push!(p, "conductor '$id' has no stranding")
        else
            try
                _parse_stranding(s)
                _conductor_si(c, :diameter) === nothing && _stranding_diameter(s) === nothing &&
                    push!(p, "conductor '$id' has no diameter and its stranding '$s' fixes none")
            catch e
                e isa ArgumentError || rethrow()
                push!(p, "conductor '$id': $(e.msg)")
            end
        end
    end
    p
end

# Materials and the series that name them; a table's assumed conditions.
function _conductor_material_problems(raw)
    p = String[]
    mats = get(raw, "materials", Dict{String,Any}())
    for (k, m) in mats
        haskey(m, "description") || push!(p, "material '$k' has no description")
        get(m, "magnetic", nothing) isa Bool || push!(p, "material '$k' has no magnetic = true|false")
    end
    for s in get(raw, "series", Any[])
        sid = get(s, "id", "<no id>")
        get(s, "conductor_material", nothing) in keys(mats) ||
            push!(p, "series '$sid' names unknown conductor_material $(repr(get(s, "conductor_material", nothing)))")
        haskey(s, "core_material") && !(s["core_material"] in keys(mats)) &&
            push!(p, "series '$sid' names unknown core_material $(repr(s["core_material"]))")
    end
    for (k, t) in get(raw, "rating_table", Dict{String,Any}())
        haskey(t, "conditions_basis") && !_type_ref_ok(raw, t["conditions_basis"]) &&
            push!(p, "rating_table '$k' names an unresolvable conditions_basis $(repr(t["conditions_basis"]))")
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
                                                    _conductor_material_problems(raw),
                                                    _conductor_rating_problems(raw)))
end

_opt(x, scale = 1.0) = x === nothing ? nothing : scale * Float64(x)

# Parsed catalog: conductors by id and rating rows by conductor id. Cached
# per path; a user catalog is read once per session.
function _conductor_type_table(path::AbstractString = _CONDUCTOR_TYPES_PATH)
    # Keyed by modification time too, so that a user's catalog edited during a
    # session is read again.
    key = "$(abspath(path))|$(mtime(path))"
    haskey(_CONDUCTOR_TABLES, key) && return _CONDUCTOR_TABLES[key]
    lib = _conductor_library(path)
    conductors = Dict{String,Any}()
    mats = get(lib.raw, "materials", Dict{String,Any}())
    for c in lib.entries
        sr = lib.series[c["series"]]
        d = _conductor_si(c, :diameter)
        derived = d === nothing
        derived && (d = _stranding_diameter(c["stranding"]))
        core = get(sr, "core_material", nothing)
        conductors[c["id"]] = (
            id = c["id"], series = c["series"], region = sr["region"],
            standard = get(sr, "standard", nothing), family = get(sr, "family", nothing),
            frequency_Hz = _opt(get(sr, "frequency_Hz", nothing)),
            code = c["code"], aliases = String.(get(c, "aliases", String[])),
            size = get(c, "size", nothing), stranding = c["stranding"],
            conductor_material = sr["conductor_material"], core_material = core,
            magnetic = mats[sr["conductor_material"]]["magnetic"],
            area_m2 = _conductor_si(c, :area),
            area_aluminum_m2 = _conductor_si(c, :area_al),
            area_steel_m2 = _conductor_si(c, :area_steel),
            diameter_m = d, radius_m = d / 2, diameter_from_stranding = derived,
            r_dc_20C = _conductor_si(c, :r_dc_20C),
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
                conditions_basis = haskey(t, "conditions_basis") ?
                    _type_basis(lib, t["conditions_basis"]) : nothing,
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
case-insensitive, such as `"moon"`). `library` names another catalog in the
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
as AS/NZS 1531 AAC 1350 "Moon", as primitive data. Fields, in SI units:

- `id`, `series`, `region`, `standard`, `family`, `frequency_Hz` (the
  network frequency of the standard's region);
- `code`, `aliases` (other spellings found in sources and network data),
  `size` (an AWG, kcmil or square-inch designation), `stranding` (as printed:
  `"7/4.75"` in mm, `"26x0.1013 + 7x0.0788"` in inches, core after `+`);
- `conductor_material`, `core_material` (keys of the catalog's materials;
  `core_material` `nothing` for a homogeneous conductor), `magnetic` (the
  conducting wires are steel);
- `area_m2`, `area_aluminum_m2`, `area_steel_m2`, `diameter_m`, `radius_m`;
  `diameter_from_stranding` is `true` where no source prints the diameter
  and it is the stranding's;
- `r_dc_20C`, the DC resistance at 20 °C [Ω/m]; `alpha_20`, its temperature
  coefficient [1/°C];
- each `nothing` where no source or assumption gives it; `note` where the
  catalog explains an omission or a conversion;
- `provenance`, a `Dict` from catalog field name to its basis
  `(kind, key, grade, text, url)`.

The catalog holds no impedance: [`conductor_parameters`](@ref) derives the
GMR and AC resistance from these fields. A conductor's ampacity depends on the
weather and the allowed temperature, so it is not a field here either: see
[`conductor_ratings`](@ref).

# Example
```julia
c = conductor_type("AU-AAC1350-MOON")
c.stranding, c.r_dc_20C * 1e3      # "7/4.75", Ω/km
c.provenance["r_dc_20C_ohm_per_km"].text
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
`(table, column, region, i_max, max_conductor_C, duty, conditions,
conditions_basis, provenance)`: `i_max` in A, `max_conductor_C` and `duty`
`nothing` where the source states none, `conditions` the column's conditions
(`ambient_C`, `wind_m_per_s`, `wind_angle_deg`, `solar_direct_W_per_m2`,
`emissivity`, ...; a condition the source does not state is absent),
`conditions_basis` `nothing` where the source states the conditions or the
assumption that supplies them, `provenance` the source of the currents. Optionally filtered by `region` (tables whose region applies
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
    conductor_parameters(id; temperature_C=20, frequency_Hz=nothing,
                         core_magnetization=:decline, library=nothing) -> NamedTuple

The series parameters of conductor `id` derived from its primitive data by
the calculation layer ([`stranded_conductor_parameters`](@ref)): `gmr` [m]
from the stranding, and `r_dc`, `r_ac` [Ω/m] at `temperature_C` and
`frequency_Hz` (default: the conductor's series frequency), with the model
name and `caveats`. `gmr` and `r_ac` are `nothing` outside the model's
domain, with the reason in `caveats`: steel conducting wires, a core sharing
its layer with aluminum wires, and what core magnetization changes in a
steel-cored conductor with one or three aluminum layers unless
`core_magnetization = :neglect`.

# Example
```julia
p = conductor_parameters("AU-AAC1350-MOON"; temperature_C = 75)
p.gmr * 1e3, p.r_ac * 1e3          # mm, Ω/km
```
"""
function conductor_parameters(id::Union{AbstractString,Symbol}; temperature_C::Real = 20.0,
                              frequency_Hz = nothing, core_magnetization::Symbol = :decline,
                              library = nothing)
    c = conductor_type(id; library)
    f = frequency_Hz === nothing ? c.frequency_Hz : Float64(frequency_Hz)
    f === nothing && throw(ArgumentError("conductor '$(c.id)': its series gives no frequency; pass frequency_Hz"))
    stranded_conductor_parameters(c.stranding, c.diameter_m, c.r_dc_20C;
        alpha_20 = c.alpha_20, temperature_C, frequency_Hz = f,
        magnetic = c.magnetic, core_magnetization)
end

"""
    conductor_wire_data(id; rating=nothing, temperature_C=20,
                        core_magnetization=:decline, library=nothing) -> Dict{String,Any}

A `wire_data` entry for conductor `id`, for a `line_geometry` that
[`compile_linecode`](@ref) turns into a linecode: `kind = "overhead"`, `r_dc`,
`radius`, `alpha_20`, and the `gmr` and `r_ac` (at `temperature_ref =
temperature_C`, the series frequency) that [`conductor_parameters`](@ref)
derives. Where the model declines a value it is left out, so the engine's
cross-default applies and is recorded in the linecode's derivation (for
example the solid-round GMR of a steel conductor). A geometry's own
`temperature` rescales `r_ac` with `alpha_20`.

Where the model declines the AC resistance (single-layer ACSR, steel wires),
the entry has no `r_ac` and no `temperature_ref`: the engine then takes
1.02 `r_dc` at 20 °C, and `temperature_C` has no effect unless the geometry
sets its own `temperature`. A conductor without a temperature coefficient
gets `r_ac` at 20 °C and `temperature_ref = 20`, whatever `temperature_C` is.

`rating = (table, column)` also sets `i_max` to that published rating; with
no rating the entry has no current limit. The entry carries no provenance of
its own: record `conductor_type(id).provenance` and the parameters' `model`
with the case.

# Example
```julia
net["wire_data"]["moon"] = conductor_wire_data("AU-AAC1350-MOON";
    rating = ("ergon_stnw3361", "south_coastal_summer_noon_normal"))
```
"""
function conductor_wire_data(id::Union{AbstractString,Symbol}; rating = nothing,
                             temperature_C::Real = 20.0, core_magnetization::Symbol = :decline,
                             library = nothing)
    c = conductor_type(id; library)
    p = conductor_parameters(id; temperature_C, core_magnetization, library)
    w = Dict{String,Any}("kind" => "overhead", "radius" => c.radius_m)
    c.r_dc_20C === nothing || (w["r_dc"] = c.r_dc_20C)
    c.alpha_20 === nothing || (w["alpha_20"] = c.alpha_20)
    if p.r_ac !== nothing
        w["r_ac"] = p.r_ac
        w["temperature_ref"] = p.temperature_C
    end
    p.gmr === nothing || (w["gmr"] = p.gmr)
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

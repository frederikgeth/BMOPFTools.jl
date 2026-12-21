# augmentation/transformer_types.jl
#
# Reference distribution-transformer units: the loader for
# data/transformer_types.toml. Each unit is one rating of a reference unit that
# a utility specification, a utility publication or a regulation class defines;
# every parameter names its source or a labeled assumption. This file only
# reads and derives; it writes nothing into a case.

const _TRANSFORMER_TYPES_PATH =
    normpath(joinpath(@__DIR__, "..", "..", "data", "transformer_types.toml"))
const _TRANSFORMER_TYPES = Ref{Any}(nothing)

# Resolve a provenance reference ("source:<key>" or "assumption:<key>") to a
# NamedTuple carrying the citation or the stated assumption.
function _xfmr_type_basis(ref::AbstractString, raw)
    kind, key = split(ref, ":"; limit=2)
    if kind == "source"
        s = raw["sources"][key]
        return (kind = :source, key = String(key), grade = s["grade"],
                text = s["citation"], url = get(s, "url", nothing))
    elseif kind == "assumption"
        a = raw["assumptions"][key]
        return (kind = :assumption, key = String(key), grade = "C",
                text = a["statement"], url = nothing)
    end
    throw(ArgumentError("transformer_types.toml: unknown provenance kind in '$ref'"))
end

function _transformer_type_table()
    _TRANSFORMER_TYPES[] === nothing || return _TRANSFORMER_TYPES[]
    raw = TOML.parsefile(_TRANSFORMER_TYPES_PATH)
    series = Dict(s["id"] => s for s in raw["series"])
    table = Dict{String,Any}()
    for u in raw["unit"]
        sr = series[u["series"]]
        S = 1e3 * Float64(u["s_rating_kVA"])
        uk = Float64(u["uk_percent"]) / 100
        pk = haskey(u, "pk_W") ? Float64(u["pk_W"]) : nothing
        p0 = haskey(u, "p0_W") ? Float64(u["p0_W"]) : nothing
        r = pk === nothing ? nothing : pk / S
        x = r === nothing ? nothing : sqrt(max(uk^2 - r^2, 0.0))
        tp = get(u, "taps", nothing)
        taps = tp === nothing ? nothing : (
            kind = tp["kind"],
            tap_min = 1 + Float64(tp["range_percent"][1]) / 100,
            tap_max = 1 + Float64(tp["range_percent"][2]) / 100,
            step = Float64(tp["step_percent"]) / 100,
            positions = Int(tp["positions"]))
        prov = Dict{String,Any}(k => _xfmr_type_basis(v, raw) for (k, v) in u["provenance"])
        table[u["id"]] = (
            id = u["id"], series = u["series"], region = sr["region"],
            frequency_Hz = Float64(sr["frequency_Hz"]),
            phases = Int(u["phases"]), subtype = u["subtype"],
            vector_group = u["vector_group"], s_rating_VA = S,
            ratios_V = [(Float64(p[1]), Float64(p[2])) for p in u["ratios_V"]],
            uk_pu = uk, r_pu = r, x_pu = x,
            uk_half_pu = haskey(u, "uk_half_percent") ? Float64(u["uk_half_percent"]) / 100 : nothing,
            p0_W = p0, pk_W = pk,
            i0_pu = haskey(u, "i0_percent") ? Float64(u["i0_percent"]) / 100 : nothing,
            taps = taps, mounting = get(u, "mounting", nothing),
            lv_configuration = get(u, "lv_configuration", nothing),
            mv_connection = haskey(u, "mv_connection") ? String.(u["mv_connection"]) : nothing,
            provenance = prov)
    end
    _TRANSFORMER_TYPES[] = table
end

"""
    transformer_units(; series=nothing, region=nothing, subtype=nothing,
                      phases=nothing) -> Vector{String}

Ids of the reference distribution-transformer units in
`data/transformer_types.toml`, sorted, optionally filtered by `series` (for
example `"AU-QLD"`, `"UK-ENWL"`, `"EU-548-T2"`, `"NA-1P-CT"`), `region`
(`"AU-QLD"`, `"AU-WA"`, `"UK"`, `"EU"`, `"US"`), BMOPF transformer `subtype` and number of
`phases`. See [`transformer_unit`](@ref) for what a unit holds and the
[reference-unit table](@ref transformer-unit-reference) for every unit and its
sources.
"""
function transformer_units(; series=nothing, region=nothing, subtype=nothing,
                           phases=nothing)
    t = _transformer_type_table()
    keep(u) = (series === nothing || u.series == series) &&
              (region === nothing || u.region == region) &&
              (subtype === nothing || u.subtype == subtype) &&
              (phases === nothing || u.phases == phases)
    sort!([id for (id, u) in t if keep(u)])
end

"""
    transformer_unit(id) -> NamedTuple

One reference distribution-transformer unit: a single rating of a unit that a
utility specification, a utility publication or a regulation class defines.
No unit is defined by a manufacturer's
document, and parameters are never interpolated between units. Fields, in SI
units and per unit of the unit's own rating:

- `id`, `series`, `region`, `frequency_Hz`;
- `phases`, `subtype` (the BMOPF transformer subtype it matches),
  `vector_group` (IEC symbol; `"Dyn"` when the clock number is not defined,
  `""` for single-phase units);
- `s_rating_VA`; `ratios_V`, the rated (primary, secondary) voltage pairs the
  unit is offered at with the same parameters (line-to-line for three-phase
  units);
- `uk_pu`, the short-circuit impedance at rated current on the principal tap;
  `r_pu = pk_W / s_rating_VA` and `x_pu = √(uk_pu² − r_pu²)`, or `nothing`
  without a load loss;
- `uk_half_pu` (`center_tap` units only), the impedance from the primary to one
  half of the secondary with the other half open, on the unit's rating at the
  half-winding voltage;
- `p0_W`, `pk_W`, the no-load loss and the load loss at rated current (at the
  source's reference temperature, 75 °C under IEC 60076-1); `i0_pu`, the
  no-load current at rated voltage, whose reactive part is
  `√(i0_pu² − (p0_W / s_rating_VA)²)`; each `nothing` where no source or
  assumption gives it;
- `taps`, the off-circuit tap range as `(kind, tap_min, tap_max, step,
  positions)` ratios on the primary winding, or `nothing`;
- `mounting`, `lv_configuration`, `mv_connection` where stated;
- `provenance`, a `Dict` from field name to its basis `(kind, key, grade,
  text, url)`: `kind` is `:source` (a value read in that source) or
  `:assumption` (a labeled working assumption, grade `"C"`).

A unit describes a plausible real transformer, not the one installed in a
given network.

# Example
```julia
u = transformer_unit("AU-QLD-3P-Dyn11-433V-315kVA")
u.uk_pu, u.r_pu, u.x_pu / u.r_pu
u.provenance["uk_percent"].text
```
"""
function transformer_unit(id::Union{AbstractString,Symbol})
    t = _transformer_type_table()
    key = String(id)
    haskey(t, key) && return t[key]
    close = [k for k in keys(t) if startswith(k, first(split(key, "-")))]
    throw(ArgumentError("unknown transformer unit '$key'" *
        (isempty(close) ? "; see transformer_units()" :
         "; units of that region start with $(first(split(key, "-")))-, see transformer_units()")))
end

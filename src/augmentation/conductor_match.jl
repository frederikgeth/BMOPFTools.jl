# augmentation/conductor_match.jl
#
# Match a case's linecode or wire_data entry to the standard conductors of
# data/conductor_types.toml. Read-only: nothing here writes into a case. The
# analysis check (analysis/provenance/conductor_reference.jl) and the snap
# pass (augmentation/conductor_snap.jl) use it.
#
# The name is the evidence that identifies a conductor: linecode and wire
# names often carry the code ("MOON", "Oak_AL3", "ACSR_DOG"). The resistance
# only confirms or contradicts a name: a resistance band holds conductors of
# several materials and constructions, so it never identifies one alone.

# Single-layer ACSR: core magnetization raises the AC resistance above the
# nonmagnetic value the calculation layer can give, by up to 17 % in the
# published values kept as test oracles (Prysmian Australia, 6/1 ACSR/GZ at
# 75 C). A band that rests on the DC resistance alone is widened by this much
# at its upper end.
const _CONDUCTOR_MAGNETIZED_R_ALLOWANCE = 0.20

# Temperature coefficients at 20 C [1/C] of the conducting metals the catalog
# holds, from cadmium copper (0.0031) to the composite ACSR/GZ value (0.0042),
# with a small margin. A conductor of a user's catalog without a coefficient
# gets the widest band these allow, not one that stays at 20 C.
const _CONDUCTOR_ALPHA_RANGE = (0.0030, 0.0045)

const _CONDUCTOR_MATCH_KINDS = ("linecode", "wire_data")

# Upper-case alphanumeric tokens of a name, and the name with every separator
# removed.
_conductor_tokens(s) = [t for t in split(uppercase(String(s)), r"[^A-Z0-9]+") if !isempty(t)]
_conductor_compact(s) = replace(uppercase(String(s)), r"[^A-Z0-9]" => "")

# A conductor's code or alias names an element when it equals the whole name
# (separators ignored), or when the code is one word of at least three letters
# and the name has it as a token ("MOON_3PH", "oak-al3"). A short or numeric
# code ("0.1 HDC", "243-AL1/39-ST1A") must be the whole name: as a token it
# would match unrelated numbers.
function _conductor_name_matches(c, name)
    compact = _conductor_compact(name)
    tokens = _conductor_tokens(name)
    for code in (c.code, c.aliases...)
        cc = _conductor_compact(code)
        isempty(cc) && continue
        cc == compact && return true
        occursin(r"^[A-Z]{3,}$", cc) && cc in tokens && return true
    end
    false
end

# The resistance band [Ω/m] a conductor can show between two temperatures, or
# `nothing` when it has no DC resistance. The lower end is the DC resistance
# at the low temperature; the upper end the derived AC resistance at the high
# temperature (the DC resistance with the magnetization allowance where the
# calculation layer declines it). Without a temperature coefficient the layer
# leaves its resistances at 20 C, and `_CONDUCTOR_ALPHA_RANGE` corrects them.
function _conductor_r_band(id, t_lo, t_hi, frequency; library = nothing)
    c = conductor_type(id; library)
    c.r_dc_20C === nothing && return nothing
    lo = conductor_parameters(id; temperature_C = t_lo, frequency_Hz = frequency, library)
    hi = conductor_parameters(id; temperature_C = t_hi, frequency_Hz = frequency, library)
    upper = hi.r_ac !== nothing ? hi.r_ac : hi.r_dc * (1 + _CONDUCTOR_MAGNETIZED_R_ALLOWANCE)
    c.alpha_20 === nothing || return (lo.r_dc, upper)
    f(t) = [1 + a * (t - 20) for a in _CONDUCTOR_ALPHA_RANGE]
    (lo.r_dc * minimum(f(t_lo)), upper * maximum(f(t_hi)))
end

# The conductor resistances [Ω/m] an element shows, and why none can be read.
# For a linecode of two or more conductors, each conductor's resistance is its
# self resistance less the median mutual resistance: Carson's earth return
# adds the same term to every entry, and a sequence linecode's
# diagonal-minus-off-diagonal is its positive-sequence resistance. A
# one-conductor linecode's resistance includes an unknown earth return.
function _conductor_element_resistances(kind, el)
    if kind == "linecode"
        R = _pattern_keys_to_matrix(el, "R_series_")
        R === nothing && return (r = Float64[], reason = "the linecode has no resistance matrix")
        n = size(R, 1)
        n == 1 && return (r = Float64[],
            reason = "a one-conductor linecode's resistance includes the earth return")
        off = sort!([R[i, j] for i in 1:n for j in 1:n if i != j])
        m = off[(length(off) + 1) ÷ 2]
        return (r = [R[i, i] - m for i in 1:n], reason = nothing)
    end
    # The engine reads r_ac at temperature_ref, and r_dc only as the 1.02 r_dc
    # fallback when r_ac is absent (lineconstants/wire.jl); conductor_wire_data
    # writes r_dc at 20 C next to an r_ac at temperature_ref.
    r = get(el, "r_ac", nothing)
    r isa Real || (r = get(el, "r_dc", nothing))
    r isa Real && r > 0 || return (r = Float64[], reason = "the wire has no r_dc or r_ac")
    (r = [Float64(r)], reason = nothing)
end

_conductor_regions(library) =
    sort!(unique([c.region for c in values(_conductor_type_table(_conductor_lib_path(library)).conductors)]))

function _conductor_pool(; region, series = nothing, library = nothing)
    region isa AbstractString && !isempty(region) || throw(ArgumentError(
        "a region is required to match standard conductors; regions of the catalog: " *
        join(_conductor_regions(library), ", ")))
    ids = conductor_types(; region = String(region), library)
    isempty(ids) && throw(ArgumentError("no standard conductor applies in region '$region'; " *
        "regions of the catalog: $(join(_conductor_regions(library), ", "))"))
    order = series === nothing ? String[] :
            series isa AbstractString ? [String(series)] : String.(collect(series))
    known = unique([conductor_type(i; library).series for i in ids])
    for s in order
        s in known || throw(ArgumentError("unknown series '$s' in region $region; one of " *
                                          join(sort(known), ", ")))
    end
    isempty(order) || filter!(i -> conductor_type(i; library).series in order, ids)
    (region = String(region), ids = ids, library = library, bands = Dict{String,Any}())
end

"""
    match_conductor_type(net, kind, id; region, series=nothing,
                         temperature_range_C=(20, 90), resistance_rtol=0.05,
                         library=nothing) -> NamedTuple

Match `net[kind][id]`, a `"linecode"` or a `"wire_data"` entry, to the
[standard conductors](@ref conductor-type-reference) that apply in `region`.
Reads the case; writes nothing.

The element's id, and its `name` field where it has one, identify a
conductor when they carry its code or an alias: the whole name equals the
code (separators ignored), or a code of one word of three or more letters
appears as a word of the name (`"MOON_3ph"` names Moon; `"0.1 HDC"` must be
the whole name). `series` (a name or a vector of names) restricts the
candidates. Many code names are ordinary words (Ant, Dog, Elm, Rose), so a
linecode named after a street or a feeder can name a conductor by accident;
its resistance then usually contradicts the name, and the result is
`:inconsistent`, not `:unnamed`.

The resistance then confirms or contradicts the name; it never identifies a
conductor alone. A conductor's band runs from its DC resistance at the low
end of `temperature_range_C` to its derived AC resistance at the high end
([`conductor_parameters`](@ref)), widened by `resistance_rtol`. Where the
conductor has no temperature coefficient, the band allows for any from 0.0030
to 0.0045 /°C. Where the calculation layer declines the AC resistance
(magnetized ACSR cores), the
upper end is the DC resistance plus 20 %, the largest excess of a published
single-layer ACSR resistance over the nonmagnetic value. A linecode's
conductor resistances are read as self less median mutual resistance, which
cancels Carson's earth return (and is the positive-sequence resistance of a
sequence linecode); a one-conductor linecode's resistance is not compared. A
`wire_data` entry's `r_dc` (or else `r_ac`) is compared at its
`temperature_ref` (default 20 °C).

The catalog holds bare overhead conductors, so a `wire_data` entry of another
`kind` (a cable) is never matched.

Returns `(status, conductor, reason, named, fitting, conductors_fit)`:

- `:matched`: the name identifies one conductor and its band holds one of
  the element's resistances (or no resistance can be compared, and `reason`
  says so); `conductor` is its id.
- `:inconsistent`: the name identifies conductors, but no band holds the
  resistance; `reason` gives the bands.
- `:ambiguous`: the name identifies several conductors that the resistance
  does not separate (for example AL3 and AL5 "Oak" in a linecode whose
  resistance fits both); pass `series`.
- `:inapplicable`: the name identifies conductors, but the `wire_data` entry
  is a cable.
- `:unnamed`: the name identifies no conductor.

`named` lists the conductors the name identifies; `fitting` the conductors of
the region whose band holds one of the element's resistances, empty when no
resistance can be compared. `conductors_fit` is for a `:matched` element: one
`Bool` per conductor of the element, whether its resistance lies in the
matched conductor's band. A `false` marks a conductor of another size, usually
a reduced neutral. It is empty when no resistance can be compared.

# Example
```julia
m = match_conductor_type(net, "linecode", "moon_3ph"; region = "AU-QLD")
m.status, m.conductor
```
"""
function match_conductor_type(net::AbstractDict, kind::AbstractString, id::AbstractString;
                              region, series = nothing, temperature_range_C = (20.0, 90.0),
                              resistance_rtol::Real = 0.05, library = nothing)
    kind in _CONDUCTOR_MATCH_KINDS ||
        throw(ArgumentError("kind must be one of $(join(_CONDUCTOR_MATCH_KINDS, ", ")), got '$kind'"))
    coll = get(net, kind, nothing)
    el = coll isa AbstractDict ? get(coll, id, nothing) : nothing
    el isa AbstractDict || throw(ArgumentError("no $kind '$id'"))
    pool = _conductor_pool(; region, series, library)
    _match_conductor(net, String(kind), String(id), el, pool;
                     temperature_range_C, resistance_rtol)
end

function _match_conductor(net, kind, id, el, pool; temperature_range_C = (20.0, 90.0),
                          resistance_rtol = 0.05)
    t_lo, t_hi = Float64.(Tuple(temperature_range_C))
    t_lo <= t_hi || throw(ArgumentError("temperature_range_C must be increasing, got $temperature_range_C"))
    0 <= resistance_rtol < 1 || throw(ArgumentError("resistance_rtol must be in [0, 1), got $resistance_rtol"))
    result(status, c, reason, named, fitting, conductors_fit = Bool[]) =
        (status = status, conductor = c, reason = reason, named = named, fitting = fitting,
         conductors_fit = conductors_fit)
    lib = pool.library
    names = [id]
    nm = get(el, "name", nothing)
    nm isa AbstractString && !isempty(nm) && nm != id && push!(names, nm)
    named = [c for c in pool.ids
             if any(n -> _conductor_name_matches(conductor_type(c; library = lib), n), names)]

    wire_kind = kind == "wire_data" ? get(el, "kind", "overhead") : "overhead"
    wire_kind == "overhead" || return isempty(named) ?
        result(:unnamed, nothing, "the name identifies no standard conductor of region $(pool.region)",
               named, String[]) :
        result(:inapplicable, nothing, "the name identifies $(join(named, ", ")), a bare overhead " *
               "conductor, but the wire's kind is '$wire_kind'", named, String[])

    # A wire's resistance (r_ac, or r_dc without one) is read at its own
    # reference temperature.
    if kind == "wire_data"
        t = get(el, "temperature_ref", 20.0)
        t isa Real && (t_lo = t_hi = Float64(t))
    end
    rs = _conductor_element_resistances(kind, el)
    f = _case_frequency(net)
    band(c) = get!(pool.bands, "$c|$t_lo|$t_hi|$f") do
        cf = f === nothing ? conductor_type(c; library = lib).frequency_Hz : f
        _conductor_r_band(c, t_lo, t_hi, cf; library = lib)
    end
    # true, false, or missing (the conductor has no DC resistance).
    each_fits(c) = (b = band(c); b === nothing ? nothing :
                    Bool[b[1] * (1 - resistance_rtol) <= r <= b[2] * (1 + resistance_rtol) for r in rs.r])
    fits(c) = (v = each_fits(c); v === nothing ? missing : any(v))
    comparable = !isempty(rs.r)
    fitting = comparable ? [c for c in pool.ids if fits(c) === true] : String[]

    if isempty(named)
        return result(:unnamed, nothing,
            "the name identifies no standard conductor of region $(pool.region)" *
            (comparable ? "" : "; $(rs.reason)"), named, fitting)
    end
    ok = comparable ? [c for c in named if fits(c) !== false] : named
    if isempty(ok)
        bands = join(["$c $(round(1e3 * band(c)[1]; sigdigits = 3))–" *
                      "$(round(1e3 * band(c)[2]; sigdigits = 3)) Ω/km" for c in named], ", ")
        return result(:inconsistent, nothing,
            "the name identifies $(join(named, ", ")), but the resistance " *
            "$(join(round.(1e3 .* rs.r; sigdigits = 3), ", ")) Ω/km lies outside " *
            "every band ($bands, widened by $(round(100resistance_rtol; digits = 1)) %)",
            named, fitting)
    end
    length(ok) == 1 && return result(:matched, only(ok),
        comparable ? "" : "matched by name only: $(rs.reason)", named, fitting,
        something(comparable ? each_fits(only(ok)) : nothing, Bool[]))
    result(:ambiguous, nothing, "the name identifies several standard conductors that " *
           (comparable ? "the resistance does not separate" : "no resistance separates") *
           ": $(join(ok, ", "))", named, fitting)
end

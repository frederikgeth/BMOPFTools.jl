# Thermal limit inference pass.
#
# Infers a heuristic i_max for linecodes that lack it: recover the resistance of
# each conductor from the series-resistance matrix, match it to a conductor
# size, and look up an ampacity. This is a SYNTHETIC ESTIMATE, not a standards
# lookup: a resistance does not identify a conductor's material, construction or
# installation method.
#
# The diagonal of the matrix is not the conductor's resistance. Carson's earth
# return adds ωμ₀/8 to every entry (0.0493 mΩ/m at 50 Hz, 0.0592 mΩ/m at 60 Hz),
# and a reduced neutral or cable screen changes the entries again.
# `_thermal_conductor_resistance` takes the common part out, or declines.
#
# A conductor of higher resistance than the first, such as a reduced neutral, is
# rated from its own resistance where the matrix shows it
# (`_thermal_own_resistances`). Where it does not, every conductor gets the first
# one's rating and the record says so. No conductor is rated above the first.
#
# Only linecodes whose provenance confidence is at or above
# recipe.thermal_min_confidence are processed.  This prevents assigning
# ratings derived from a fictitious sequence-impedance matrix.

# ── Heuristic conductor size → ampacity lookup table ────────────────────────
# Resistance columns: maximum DC resistance at 20 °C of a class 2 (stranded)
# conductor of an insulated cable, IEC 60228:2004, plain annealed copper and
# aluminum. IEC 60228 covers cable conductors, not bare overhead ones. The
# standard's own tables were not read. The values are those of two catalogs
# that reproduce them: Cembre, General Catalogue 16, p. 205 (copper and
# aluminum), and LAPP, Technical table T11 (copper, citing DIN EN 60228 table 2);
# the copper columns agree at every size below.
#
# Ampacity columns: working values with NO traceable source and no stated
# conditions (temperatures, soil, depth, grouping, wind, sun). They are not
# values of IEC 60364-5-52 or of a conductor catalog. `nothing` marks sizes not
# commonly overhead.
const _THERMAL_SIZE_TABLE = [
    # r20 Cu, r20 Al [mΩ/m], section [mm²], "underground" [A], "overhead" [A]
    (4.61,   nothing, 4,    34,  nothing),
    (3.08,   nothing, 6,    41,  nothing),
    (1.83,   3.08,    10,   57,  70),
    (1.15,   1.91,    16,   76,  95),
    (0.727,  1.20,    25,  104, 130),
    (0.524,  0.868,   35,  134, 160),
    (0.387,  0.641,   50,  170, 200),
    (0.268,  0.443,   70,  220, 260),
    (0.193,  0.320,   95,  277, 320),
    (0.153,  0.253,   120, 326, 375),
    (0.124,  0.206,   150, 386, 430),
    (0.0991, 0.164,   185, 451, 490),
    (0.0754, 0.125,   240, 541, 600),
]
const _THERMAL_RESISTANCE_SOURCE =
    "class 2 maximum DC resistance at 20 C, IEC 60228:2004 as reproduced in " *
    "manufacturers' catalogs (standard not read)"
const _THERMAL_AMPACITY_SOURCE = "untraced working value; rating conditions not stated"

# 15 % relative tolerance (default) for matching a conductor resistance.
# Sourced from config/default.toml [thermal].tolerance.
const _THERMAL_TOLERANCE = Float64(_thermal_cfg()["tolerance"])

# Provenance rule tag for thermal fills: a heuristic estimate, not a
# standards-conformant ampacity (see the header comment).
const _THERMAL_RULE = "heuristic_ampacity_estimate"

# Confidence ordering for threshold comparison
const _CONFIDENCE_ORDER = Dict(:low => 1, :medium => 2, :high => 3)

function _confidence_ok(c::Symbol, min_c::Symbol)::Bool
    get(_CONFIDENCE_ORDER, c, 0) >= get(_CONFIDENCE_ORDER, min_c, 0)
end

"""
    _linecode_confidence(classification::String) -> Symbol

Map a provenance linecode classification string to a confidence level for
thermal inference.
"""
function _linecode_confidence(classification::String)::Symbol
    classification == "distinct"        && return :high
    classification == "near_balanced"   && return :medium
    return :low   # exactly_balanced, decoupled, or unknown
end

# ── Conductor resistance from a series-resistance matrix ────────────────────

# Mutual resistances this close to ωμ₀/8 identify Carson's earth return. The
# term varies with height, spacing and soil in the `deri` and `full_carson`
# models: for conductors 6 to 12 m high it falls at most 3 % below ωμ₀/8 over
# 100 Ω·m and at most 9 % over 10 Ω·m. The 50 Hz and 60 Hz terms are 20 % apart.
const _EARTH_TERM_RTOL = 0.10
# Mutual resistances below this fraction of the largest self resistance are zero
# (the decoupled test of `_classify_balance`), and spreads below the second one
# are uniform (its near_balanced test).
const _ZERO_MUTUAL_RTOL = 1e-6
const _UNIFORM_MUTUAL_RTOL = 1e-2
# Self resistances of a reduced matrix within this spread are read as equal
# phase conductors, which averaging over the phases assumes.
const _EQUAL_CONDUCTOR_RTOL = 0.10
# Temperature coefficient at 20 °C of annealed copper (IEC 60028) [1/K].
# Aluminum's 0.00403 gives a resistance 0.5 % lower at 90 °C.
const _THERMAL_ALPHA_20 = 0.00393

# Carson's earth-return resistance [Ω/m], common to every matrix entry.
_earth_return_resistance(f) = 2pi * f * _MU0 / 8

"""
    _thermal_conductor_resistance(net, lc) -> NamedTuple

Resistance [Ω/m] of the first conductor of linecode `lc`, with the resistance
of the common return taken out of its self resistance. `own` holds the same for
every conductor, or is `nothing` where the matrix does not show them.

`r` is `nothing` when it cannot be recovered; `reason` is then a stable code and
`note` its text. `cap` is the highest confidence the recovery supports: `:low`
when the origin of the mutual resistances is not known. `basis` says what was
recognized:

- `"recorded_earth_return"`: `derivation` names an earth-return model and
  frequency of `compile_linecode`, with nothing reduced.
- `"earth_return"`: every mutual resistance is within 10 % of `ωμ₀/8`, at the
  linecode's or the case's frequency, or at 50 or 60 Hz when neither is stated.
- `"no_mutual_resistance"`: all mutual resistances are zero, so the self
  resistance is used as given.
- `"recorded_neutral_reduction"`: `kron_reduce_neutrals` recorded the reduction.
- `"uniform_mutual"`: one mutual resistance (within 1 % of the self resistance),
  not explained by the earth. Self minus mutual is the positive-sequence
  resistance of a sequence-derived matrix.
- `"nonuniform_mutual"`: probably a reduced neutral or screen; unrecorded.
- `"recorded_screen_reduction"`: `compile_linecode` recorded reduced cable screens.

With `upper_bound`, `r` is the mean self minus the mean mutual resistance, an
upper bound on the resistance of equal conductors: eliminating passive
conductors from an earth-return matrix whose mutual impedances differ only in
reactance adds `δᵀ Re(Z_ee⁻¹) δ ≥ 0`, with `δ` the spread of the mutual
reactances to the eliminated conductors. The spread is small for a neutral. It
is large for a cable's own screen, whose losses then count as the conductor's.
"""
function _thermal_conductor_resistance(net::AbstractDict, lc::AbstractDict)
    declined(reason, note) = (; r = nothing, common = nothing, basis = nothing, cap = :low,
                                frequency = nothing, upper_bound = false, own = nothing,
                                reason, note)
    R = _pattern_keys_to_matrix(lc, "R_series_")
    n = size(R, 1)
    all(isfinite, R) || return declined("nonfinite_resistance", "the resistance matrix is not finite")

    d = get(lc, "derivation", nothing)
    d isa AbstractDict || (d = Dict{String,Any}())
    f_rec = get(d, "frequency", nothing)
    f_rec = _positive_number(f_rec) ? Float64(f_rec) : nothing
    screens = !isempty(something(get(d, "shields_reduced", nothing), ()))
    neutral = haskey(d, "kron_reduction") || get(lc, "source", nothing) == "kron_reduction"
    recorded = get(d, "method", nothing) in _EARTH_MODELS && f_rec !== nothing &&
               !screens && !neutral

    recovered(r, common, basis, cap; f = nothing, upper_bound = false, own = nothing) =
        r > 0 ? (; r, common, basis, cap, frequency = f, upper_bound, own, reason = nothing,
                   note = "") :
        declined("nonpositive_difference",
                 "the self resistance does not exceed the resistance of the common return")

    if n == 1
        recorded && return recovered(R[1, 1] - _earth_return_resistance(f_rec),
            _earth_return_resistance(f_rec), "recorded_earth_return", :high; f = f_rec)
        return declined("one_conductor", "a one-conductor matrix does not show whether its " *
                        "resistance includes an earth return")
    end

    mutual = [(R[i, j] + R[j, i]) / 2 for i in 1:n for j in i+1:n]
    selfs  = [R[i, i] for i in 1:n]
    scale  = maximum(selfs)
    commons = [sum((R[k, j] + R[j, k]) / 2 for j in 1:n if j != k) / (n - 1) for k in 1:n]
    common = commons[1]
    own = _thermal_own_resistances(selfs, commons)
    maximum(abs, mutual) <= _ZERO_MUTUAL_RTOL * scale &&
        return recovered(R[1, 1], 0.0, "no_mutual_resistance", :high; own = selfs)
    minimum(mutual) > 0 ||
        return declined("mutual_sign", "some mutual resistances are zero or negative and others " *
                        "are not, so there is no common return to take out")
    recorded && return recovered(R[1, 1] - common, common, "recorded_earth_return", :high;
                                 f = f_rec, own)

    if !screens && !neutral
        f_case = f_rec === nothing ? _case_frequency(net) : f_rec
        for f in (f_case === nothing ? (50.0, 60.0) : (f_case,))
            e = _earth_return_resistance(f)
            all(m -> abs(m - e) <= _EARTH_TERM_RTOL * e, mutual) &&
                return recovered(R[1, 1] - common, common, "earth_return", :high; f, own)
        end
    end

    # Reduced, sequence-derived or not recognized: average over the phases.
    uniform = maximum(mutual) - minimum(mutual) <= _UNIFORM_MUTUAL_RTOL * scale
    if scale - minimum(selfs) > _EQUAL_CONDUCTOR_RTOL * scale
        uniform && !screens && !neutral &&
            return recovered(R[1, 1] - common, common, "uniform_mutual", :low; own)
        return declined("unequal_conductors", "the mutual resistances are not uniform and the self " *
                        "resistances differ by more than $(round(Int, 100_EQUAL_CONDUCTOR_RTOL)) %, " *
                        "so the conductors cannot be averaged")
    end
    m = sum(mutual) / length(mutual)
    basis, cap = neutral && !screens ? ("recorded_neutral_reduction", :high) :
                 screens ? ("recorded_screen_reduction", :low) :
                 uniform ? ("uniform_mutual", :low) : ("nonuniform_mutual", :low)
    recovered(sum(selfs) / n - m, m, basis, cap; upper_bound = true)
end

# Every conductor's self resistance less its mean mutual resistance [Ω/m]. The
# return term differs between conductors with their height. A difference from the
# first conductor below `_EARTH_TERM_RTOL` times that conductor's mean mutual
# resistance is therefore not read as a different conductor.
function _thermal_own_resistances(selfs, commons)
    r = selfs .- commons
    return [abs(x - r[1]) <= _EARTH_TERM_RTOL * commons[1] ? r[1] : x for x in r]
end

# The recorded temperature [°C] of every resistance of a compiled linecode, or
# nothing. compile_linecode writes it only when it holds for all of them.
function _linecode_temperature(lc::AbstractDict)
    d = get(lc, "derivation", nothing)
    t = d isa AbstractDict ? get(d, "temperature", nothing) : nothing
    t isa Real && !(t isa Bool) && isfinite(t) && 1 + _THERMAL_ALPHA_20 * (t - 20) > 0 ?
        Float64(t) : nothing
end

"""
    _lookup_ampacity(r_ohm_per_m, conductor_type; tolerance) -> NamedTuple or nothing

Heuristic table entry nearest to a conductor resistance at 20 °C [Ω/m]:
`(mm2, aluminum_mm2, ampacity, note)`, or `nothing` if no copper size lies
within `tolerance`. `mm2` is the copper section, whose row gives the ampacity;
`aluminum_mm2` is the aluminum section of about the same resistance, or
`nothing`. The resistance does not say which of the two the conductor is.
"""
function _lookup_ampacity(r_ohm_per_m::Float64, conductor_type::Symbol;
                          tolerance::Float64=_THERMAL_TOLERANCE)
    r = r_ohm_per_m * 1000.0   # mΩ/m
    function nearest(col)
        rows = [row for row in _THERMAL_SIZE_TABLE if row[col] !== nothing]
        rel, k = findmin(row -> abs(r - row[col]) / row[col], rows)
        rel <= tolerance ? (rows[k], rel) : nothing
    end
    cu = nearest(1)
    cu === nothing && return nothing
    (r_tab, _, mm2, amp_ug, amp_oh), δ = cu
    amp = conductor_type == :overhead ? amp_oh : amp_ug
    amp === nothing && return nothing
    al = nearest(2)
    al_mm2 = al === nothing ? nothing : al[1][3]

    note = "$(round(r, digits=4)) mΩ/m matched to $(mm2) mm² copper " *
           "(table: $(r_tab) mΩ/m, Δ=$(round(δ*100, digits=1))%)" *
           (al_mm2 === nothing ? "" : " or $(al_mm2) mm² aluminum") *
           "; heuristic $(conductor_type) ampacity, conditions not stated"
    (; mm2, aluminum_mm2 = al_mm2, ampacity = Float64(amp), note)
end

"""
    _thermal_conductor_rating(r_20, first, conductor_type; tolerance) -> NamedTuple

Heuristic rating `(ampacity, mm2, limited, note)` of a conductor of resistance `r_20`
[Ω/m at 20 °C] beside a first conductor matched to `first`. A resistance between
two table rows takes the smaller section, and one above the table the smallest
section, so that a conductor known to be thinner does not keep the first one's
rating. The ampacity never exceeds the first conductor's; `limited` says that this
cap applied, and `mm2` is the matched section in either case.
"""
function _thermal_conductor_rating(r_20::Float64, first, conductor_type::Symbol;
                                   tolerance::Float64)
    match = _lookup_ampacity(r_20, conductor_type; tolerance)
    if match === nothing
        r = r_20 * 1000.0   # mΩ/m
        rated = [(; r = row[1], mm2 = row[3], amp = row[conductor_type == :overhead ? 5 : 4])
                 for row in _THERMAL_SIZE_TABLE]
        filter!(row -> row.amp !== nothing, rated)
        k = findlast(row -> row.r >= r, rated)      # rows run from thin to thick
        row = rated[something(k, 1)]
        match = (; row.mm2, ampacity = Float64(row.amp),
                 note = "$(round(r, digits=4)) mΩ/m matches no rated row; taken as $(row.mm2) mm² " *
                        "copper, the " * (k === nothing ? "smallest section rated" :
                                          "next smaller section"))
    end
    limited = match.ampacity > first.ampacity
    return (; ampacity = min(match.ampacity, first.ampacity), match.mm2, limited,
            note = match.note * (limited ? "; limited to the rating of conductor 1" : ""))
end

# ── Current-scale hints ─────────────────────────────────────────────────────
# An inferred rating that is good enough to scale currents but not to bind as a
# thermal limit. Linecodes, lines and switches have closed schemas, so hints
# live in the free-form provenance block, keyed by component kind and id:
#   meta.provenance.current_scale_hints[kind][id] =
#       {"i_scale_A" => [A per conductor], "rule", "note", "enforced" => false}
# zonal_ampacity_bases reads them when a branch has no i_max or s_max.

const _CURRENT_INFERENCE_MODES = (:enforce, :scale_only)

function _check_current_inference_mode(mode::Symbol, label::AbstractString)
    mode in _CURRENT_INFERENCE_MODES || throw(ArgumentError(
        "$label must be :enforce or :scale_only, got :$mode"))
    return mode
end

function _write_current_scale_hint!(net::Dict{String,Any}, kind::AbstractString,
                                    id::AbstractString, values::Vector{Float64},
                                    rule::AbstractString, note::AbstractString)
    meta = get!(net, "meta", Dict{String,Any}())
    provenance = get!(meta, "provenance", Dict{String,Any}())
    hints = get!(provenance, "current_scale_hints", Dict{String,Any}())
    get!(hints, String(kind), Dict{String,Any}())[String(id)] = Dict{String,Any}(
        "i_scale_A" => values, "rule" => String(rule), "note" => String(note),
        "enforced" => false)
    return nothing
end

function _apply_thermal!(net′::Dict{String,Any},
                          entries::Vector{TransformEntry},
                          r::AugmentationRecipe,
                          linecode_classifications::Dict{String,String};
                          config::Dict=_DEFAULT_CONFIG,
                          findings::Vector{Finding}=Finding[])
    r.apply_thermal || return
    scale_only = _check_current_inference_mode(r.thermal_mode, "thermal_mode") ==
                 :scale_only
    field = scale_only ? "current_scale_hint" : "i_max"
    # Read the tolerance from the per-call config (a module-load-time constant
    # would silently ignore an augment_case(...; config=) override).
    tolerance = Float64(_thermal_cfg(config)["tolerance"])

    linecodes = get(net′, "linecode", Dict())
    unresolved = Dict{String,Any}()

    for (lcid, lc) in linecodes
        lc isa Dict || continue
        haskey(lc, "i_max") && continue   # already present — never overwrite

        # Determine confidence from provenance classification
        cls        = get(linecode_classifications, lcid, "unknown")
        confidence = _linecode_confidence(cls)
        _confidence_ok(confidence, r.thermal_min_confidence) || begin
            push!(entries, TransformEntry(
                :linecode, lcid, field, nothing, nothing,
                _THERMAL_RULE, confidence,
                "skipped: confidence $(confidence) below threshold " *
                "$(r.thermal_min_confidence) (classification: $(cls))"))
            continue
        end

        # Read R₁₁ — must be present and positive
        r11 = get(lc, "R_series_1_1", nothing)
        (r11 isa Number && r11 > 0) || begin
            push!(entries, TransformEntry(
                :linecode, lcid, field, nothing, nothing,
                _THERMAL_RULE, confidence,
                "skipped: R_series_1_1 absent or non-positive"))
            continue
        end

        # Take the common return (earth, neutral) out of the self resistance.
        rec = _thermal_conductor_resistance(net′, lc)
        if rec.r === nothing || !_confidence_ok(rec.cap, r.thermal_min_confidence)
            reason, why = rec.r === nothing ? (rec.reason, rec.note) :
                ("unidentified_common_return", "the origin of the mutual resistances is not " *
                 "recorded and they are not Carson's earth return, so the recovered " *
                 "$(round(rec.r*1000, digits=4)) mΩ/m has confidence low, below threshold " *
                 "$(r.thermal_min_confidence)")
            unresolved[lcid] = Dict{String,Any}("reason" => reason, "note" => why)
            push!(entries, TransformEntry(
                :linecode, lcid, field, nothing, nothing, _THERMAL_RULE, :low,
                "skipped: conductor resistance not resolved ($reason): $why"))
            continue
        end
        # The table is at 20 °C; correct only a temperature the linecode records.
        t = _linecode_temperature(lc)
        r_20 = t === nothing ? rec.r : rec.r / (1 + _THERMAL_ALPHA_20 * (t - 20))

        result = _lookup_ampacity(r_20, r.conductor_type; tolerance)
        if result === nothing
            push!(entries, TransformEntry(
                :linecode, lcid, field, nothing, nothing,
                _THERMAL_RULE, confidence,
                "skipped: conductor resistance $(round(r_20*1000, digits=4)) mΩ/m " *
                "($(rec.basis)) outside lookup range (no match within " *
                "$(round(tolerance*100))%)"))
            continue
        end

        ampacity = result.ampacity
        note = "R₁₁=$(round(Float64(r11)*1000, digits=4)) mΩ/m less common " *
               "$(round(rec.common*1000, digits=4)) mΩ/m ($(rec.basis))" *
               (rec.upper_bound ? ", phase average, upper bound" : "") *
               (t === nothing ? "" : ", corrected from $t °C to 20 °C") * ": " * result.note

        # Count conductors from R_series matrix keys
        n_cond = _count_conductors(lc)
        i_max_vec = fill(ampacity, n_cond)
        # Rate every other conductor from its own resistance, where it is known.
        own_20 = rec.own === nothing ? nothing : rec.own .* (r_20 / rec.r)
        separated = own_20 !== nothing && length(own_20) == n_cond && all(>(0), own_20)
        sections = fill(result.mm2, n_cond)
        limited = Int[]     # conductors held at the first one's rating
        if separated
            for k in 2:n_cond
                own_20[k] == own_20[1] && continue
                q = _thermal_conductor_rating(own_20[k], result, r.conductor_type; tolerance)
                i_max_vec[k], sections[k] = q.ampacity, q.mm2
                q.limited && push!(limited, k)
                note *= "; conductor $k: $(q.note)"
            end
        elseif n_cond > 1
            note *= "; low confidence for conductors 2 to $n_cond, which get the rating of " *
                    "conductor 1 because the matrix does not show their own resistance"
        end

        scale_only || (lc["i_max"] = i_max_vec)
        # Linecodes have a closed schema; persist audit data in the declared
        # free-form provenance block instead of adding a non-schema field.
        meta = get!(net′, "meta", Dict{String,Any}())
        provenance = get!(meta, "provenance", Dict{String,Any}())
        estimates = get!(provenance, "thermal_estimates", Dict{String,Any}())
        estimates[lcid] = Dict{String,Any}(
            "rule" => _THERMAL_RULE, "confidence" => "heuristic",
            "impedance_classification" => cls, "r11_ohm_per_m" => Float64(r11),
            "resistance_basis" => rec.basis,
            "common_return_ohm_per_m" => rec.common,
            "conductor_resistance_ohm_per_m" => rec.r,
            "conductor_resistance_is_upper_bound" => rec.upper_bound,
            "matched_resistance_20C_ohm_per_m" => r_20,
            "temperature_corrected" => t !== nothing,
            "ac_dc_ratio_corrected" => false,
            "copper_section_mm2" => result.mm2,
            "resistance_table" => _THERMAL_RESISTANCE_SOURCE,
            "ampacity_table" => _THERMAL_AMPACITY_SOURCE,
            "conductor_type_assumption" => string(r.conductor_type),
            "equal_conductor_ratings_assumed" => !separated && n_cond > 1,
            "conductor_rating_confidence" =>
                rec.cap !== :low && (separated || n_cond == 1) ? "heuristic" : "low",
            "copper_sections_mm2" => sections,
            "conductors_limited_to_first_rating" => limited,
            "material_and_installation_verified" => false,
            "enforced" => !scale_only,
            (scale_only ? "i_scale_A" : "i_max_A") => i_max_vec)
        rec.frequency === nothing || (estimates[lcid]["frequency_Hz"] = rec.frequency)
        t === nothing || (estimates[lcid]["temperature_C"] = t)
        separated && (estimates[lcid]["matched_resistances_20C_ohm_per_m"] = own_20)
        result.aluminum_mm2 === nothing ||
            (estimates[lcid]["aluminum_section_mm2"] = result.aluminum_mm2)
        scale_only && _write_current_scale_hint!(net′, "linecode", lcid,
            i_max_vec, _THERMAL_RULE, note)
        push!(entries, TransformEntry(
            :linecode, lcid, field, nothing, i_max_vec,
            _THERMAL_RULE, :heuristic,
            scale_only ? note * "; recorded as a scale hint, not enforced" : note))
    end

    if !isempty(unresolved)
        ids = sort!(collect(keys(unresolved)))
        push!(findings, Finding(INFO, "I.PROV.CONDUCTOR_RESISTANCE_UNRESOLVED",
            :provenance, :linecode, nothing,
            "No current rating was estimated for $(length(ids)) linecode(s) " *
            "($(join(first(ids, 5), ", "))$(length(ids) > 5 ? ", …" : "")): the conductor's " *
            "own resistance could not be separated from a common return at the requested " *
            "confidence. Give i_max, or record the derivation of the matrix.",
            Dict{String,Any}("linecodes" => ids, "by_linecode" => unresolved)))
    end
    return
end

"""
    _apply_power_to_current!(net′, entries, r, bus_voltage_map) -> nothing

Opt-in conversion of per-conductor apparent-power limits into equivalent current
limits. For every line/switch that carries `s_max` but **no** `i_max`, and whose
from-bus has a resolvable phase-to-ground reference voltage `v_ref`, write
`i_max[k] = s_max[k] / v_ref` (the standard `I ≈ S/V` per conductor). Current is
the preferred thermal representation for lines/switches (no voltage-reference
ambiguity, no neutral degeneracy); the conversion is exact only at `v_ref`.

Transformers are deliberately excluded — their kVA nameplate stays canonical.
Each write is recorded as a `TransformEntry`; nothing is overwritten.
"""
function _apply_power_to_current!(net′::Dict{String,Any},
                                  entries::Vector{TransformEntry},
                                  r::AugmentationRecipe,
                                  bus_voltage_map::Dict)
    r.apply_power_to_current || return
    buses = get(net′, "bus", Dict())
    for (ctype, csym) in (("line", :line), ("switch", :switch))
        for (id, el) in get(net′, ctype, Dict())
            el isa Dict || continue
            haskey(el, "i_max") && continue            # current already present
            s = get(el, "s_max", nothing)
            # An unlimited entry has no equivalent current: s_max stays as it is.
            (s isa AbstractVector && !isempty(s) && all(isfinite, s)) || continue
            bus = get(el, "bus_from", nothing)
            bus isa AbstractString || continue
            v_nom = get(bus_voltage_map, bus, nothing)
            v_nom isa Number || continue
            v_ref = _v_declared(get(buses, bus, Dict{String,Any}()), Float64(v_nom), r)
            (v_ref isa Number && v_ref > 0.0) || continue
            i_max_vec = [Float64(sk) / Float64(v_ref) for sk in s]
            el["i_max"] = i_max_vec
            push!(entries, TransformEntry(
                csym, id, "i_max", nothing, i_max_vec,
                "power_to_current (I = S/v_ref)", :medium,
                "converted per-conductor s_max=$(Float64.(s)) VA to i_max via " *
                "v_ref=$(round(Float64(v_ref), digits=1)) V (exact only at v_ref); " *
                "current is the preferred thermal representation for $(ctype)s"))
        end
    end
    return
end

"""Count conductors in a linecode from the R_series diagonal keys."""
function _count_conductors(lc::Dict{String,Any})::Int
    n = 0
    for k in keys(lc)
        m = match(r"^R_series_(\d+)_\1$", k)
        m === nothing && continue
        idx = parse(Int, m.captures[1])
        n = max(n, idx)
    end
    n == 0 ? 1 : n   # fallback to 1 if no diagonal keys found
end

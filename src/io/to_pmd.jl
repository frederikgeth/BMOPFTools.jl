"""
    to_pmd(net::Dict{String,Any}; frequency=nothing, sbase=1e6) -> Dict{String,Any}

Convert a BMOPF network dict to a PowerModelsDistribution (PMD) ENGINEERING
model dictionary.

Enumerations are written as strings (`"ENGINEERING"`, `"WYE"`, `"POWER"`), since
BMOPFTools does not depend on PMD. Convert them to PMD's enums before calling
`transform_data_model`. The other fields that PMD requires are in the export.

# Keyword arguments
- `frequency`: system frequency [Hz] written to `settings.base_frequency`. By
  default the network's `meta.frequency`, or 50 Hz when the network states none.
  A value given here takes precedence. An `ArgumentError` is thrown when the value used is
  not a positive number.
- `sbase`: power base [W] written to `settings.sbase_default` (default 1e6).

# Key reverse mappings
- BMOPF `terminal_names` string arrays → PMD `terminals` int arrays, per bus: the
  phases are 1, 2 and 3, and the neutral of the bus is 4, whatever its name. The
  grounded return `n_ref` of [`from_dss`](@ref) is 4 on a bus without another
  neutral, and otherwise a grounded terminal 5, which PMD accepts only with
  `kron_reduce=false`. An `ArgumentError` is thrown for other names and for two
  terminals of a bus that would get one number
- BMOPF `terminal_map_*` string arrays → PMD `f_connections`/`t_connections` int arrays
- BMOPF voltage values in V → PMD in p.u. (requires settings voltage base)
- BMOPF power values in W/var → PMD scaled by `power_scale_factor`
- BMOPF `v_angle` in radians → PMD `va` in degrees
- BMOPF `open_switch` bool → PMD `state` (0=OPEN, 1=CLOSED)
- BMOPF pattern keys (`R_series_1_1`, `G_1_1`, ...) → PMD matrices
- BMOPF line and linecode shunts `G_*`, `B_*` in S (per meter for a linecode) →
  PMD `g_*`, `b_*`, which PMD multiplies by `2π * base_frequency / 1e9`. Both are
  divided by that factor, so the values hold only at the exported frequency
- BMOPF `v_min`/`v_max`, one per phase, and `vn_max` → PMD `vm_lb`/`vm_ub`, one per terminal
- BMOPF `vpn_*` and `vpp_*` → PMD `vm_pair_lb`/`vm_pair_ub`, which only its formulations
  with an explicit neutral read
- BMOPF `i_max` and `s_max` of a line, linecode or switch → PMD `cm_ub` and `sm_ub`; line
  `va_diff_*` → `vad_lb`/`vad_ub`; `p_*` and `q_*` of a generator or source → `pg_*` and `qg_*`
- BMOPF load `model` → PMD `POWER`, `CURRENT`, `IMPEDANCE`, `ZIP` or
  `EXPONENTIAL`, with `v_nom` as `vm_nom`. An `ArgumentError` is thrown for a
  voltage-dependent load that one PMD load cannot represent: `v_nom` or ZIP
  fractions that differ between coils, or a negative exponent
- BMOPF transformer `r_neutral_*`, `x_neutral_*` → a PMD shunt at the winding's
  neutral terminal, or a grounded terminal when both are zero
- BMOPF transformer `v_nom_*` → PMD `vm_nom` unchanged: both are line-to-line
  for a three-phase winding, wye or delta
- A wye winding whose terminal map names no neutral → a grounded terminal as its last
  connection, since its coils return to earth and PMD needs the return as a terminal
- BMOPF `center_tap` and `n_winding` units → one PMD transformer with three or more
  windings. A transformer that PMD cannot represent is left out with a warning that says why.
  An `ArgumentError` is thrown when units of two subtypes have one name

# Notes
- A limit that is set but has no counterpart in PMD's optimization is not exported. One
  warning for each limit field names the elements.
- A `settings` dict is always included in the output. Its `vbases_default` holds
  the largest phase voltage magnitude of each voltage source, at the source bus.
- If the BMOPF net contains `_pmd` sub-dicts (carried through from a PMD
  ENGINEERING source), those fields are merged back into the PMD component.
"""
function to_pmd(net::Dict{String,Any};
                frequency::Union{Nothing,Real}=nothing, sbase::Real=1e6)::Dict{String,Any}
    stated = _core_shunt_owners(net)
    stated_net = _with_core_shunts(_checked_limits(net))
    net = _with_earth_returns(stated_net)
    eng = Dict{String,Any}()

    # PMD requires this marker
    eng["data_model"] = "ENGINEERING"   # caller should set to PMD Enum if using PMD directly

    # settings — use defaults if not derivable from BMOPF
    eng["settings"] = _infer_settings(net; frequency, sbase)
    vscale = eng["settings"]["voltage_scale_factor"]
    pscale = eng["settings"]["power_scale_factor"]
    shunt_factor = 1e9 / (2π * eng["settings"]["base_frequency"])

    get(net, "name", nothing) !== nothing && (eng["name"] = net["name"])

    # Build reverse terminal map: per bus, name → int
    terminal_int_map = _build_terminal_int_map(net)

    held = _pmd_source_held_terminals(net, terminal_int_map)
    haskey(net, "bus") &&
        (eng["bus"] = Dict(id => _bus_to_pmd(b, terminal_int_map[id], vscale, id, get(held, id, Int[]))
                           for (id, b) in net["bus"]))

    haskey(net, "line") &&
        (eng["line"] = Dict(id => _line_to_pmd(l, terminal_int_map, shunt_factor)
                            for (id, l) in net["line"]))

    haskey(net, "linecode") &&
        (eng["linecode"] = Dict(id => _linecode_to_pmd(lc, shunt_factor)
                                for (id, lc) in net["linecode"]))

    haskey(net, "voltage_source") &&
        (eng["voltage_source"] = Dict(id => _voltage_source_to_pmd(vs, terminal_int_map, vscale, pscale, id)
                                      for (id, vs) in net["voltage_source"]))
    for vs in values(get(eng, "voltage_source", Dict()))
        _ground_source_neutral!(eng, vs)
    end

    haskey(net, "load") &&
        (eng["load"] = Dict(id => _load_to_pmd(l, terminal_int_map, pscale, vscale, id)
                            for (id, l) in net["load"]))

    exponential = sort!([id for (id, l) in get(eng, "load", Dict()) if get(l, "model", nothing) == "EXPONENTIAL"])
    isempty(exponential) || @warn "to_pmd: $(length(exponential)) load(s) exported with " *
        "PMD's EXPONENTIAL model ($(join(first(exponential, 5), ", "))$(length(exponential) > 5 ? ", …" : "")). " *
        "PMD 0.16's transform_data_model passes the exponents on only with " *
        "eng2math_passthrough = Dict(\"load\" => [\"alpha\", \"beta\"])."

    haskey(net, "generator") &&
        (eng["generator"] = Dict(id => _generator_to_pmd(g, terminal_int_map, pscale)
                                 for (id, g) in net["generator"]))

    haskey(net, "shunt") &&
        (eng["shunt"] = Dict(id => _shunt_to_pmd(s, terminal_int_map)
                             for (id, s) in net["shunt"]))

    haskey(net, "switch") &&
        (eng["switch"] = Dict(id => _switch_to_pmd(sw, terminal_int_map)
                              for (id, sw) in net["switch"]))

    haskey(net, "transformer") &&
        (eng["transformer"] = _transformers_to_pmd(net["transformer"], terminal_int_map, vscale, pscale; net))
    # A skipped unit takes its core branch with it.
    for (shunt, id) in _core_shunt_owners(net)
        (haskey(stated, shunt) || haskey(eng["transformer"], id)) && continue
        delete!(eng["shunt"], shunt)
        isempty(eng["shunt"]) && delete!(eng, "shunt")
    end
    _ground_winding_neutrals!(eng, stated_net, terminal_int_map)

    # Capacitors are not mapped to PMD yet (they could become PMD shunts); skip
    # with a warning rather than emit a malformed element.
    for cid in keys(get(net, "capacitor", Dict()))
        @warn "to_pmd: skipping capacitor '$cid' — PMD capacitor mapping not implemented."
    end
    _warn_tables_not_exported(net)
    _warn_limits_not_exported(stated_net, eng)

    haskey(net, "time_series") &&
        (eng["time_series"] = deepcopy(net["time_series"]))

    eng
end

# ---------------------------------------------------------------------------
# Internal helpers
# ---------------------------------------------------------------------------

# Tables that need no warning in `_warn_tables_not_exported`: exported above, skipped
# above with a warning for each element, or holding no equipment.
const _PMD_TABLES_ACCOUNTED_FOR = (
    "bus", "line", "linecode", "voltage_source", "load", "generator", "shunt", "switch",
    "transformer", "time_series", "capacitor",
    "name", "meta", "extras", "terminal_conventions", "control_profile", "line_geometry", "wire_data")

"""
    _warn_tables_not_exported(net)

Warn once for each other table of `net` with elements in it, such as `ibr` and the DC
tables. A table that is not in the schema counts too, so that equipment added to the
data model later is not lost silently.
"""
function _warn_tables_not_exported(net::Dict{String,Any})
    for table in sort!(collect(keys(net)))
        (table in _PMD_TABLES_ACCOUNTED_FOR || startswith(table, "_")) && continue
        elements = net[table]
        elements isa AbstractDict && !isempty(elements) && all(e -> e isa AbstractDict, values(elements)) || continue
        ids = sort!(string.(collect(keys(elements))))
        @warn "to_pmd: skipping $(length(ids)) element(s) of table '$table' " *
              "($(join(first(ids, 5), ", "))$(length(ids) > 5 ? ", …" : "")) — not mapped to PMD, " *
              "so PMD solves the network without them."
    end
end

# The limits that the export leaves out: table, fields, and why. PMD's fields and
# optimization are those of version 0.16.
const _PMD_LIMITS_NOT_EXPORTED = (
    ("bus", ("vpos_min", "vpos_max", "vneg_max", "vzero_max", "vuf_max", "lvur_max", "pvur_max"),
     "PMD's optimization has no limit on sequence voltages or unbalance"),
    ("bus", ("va_diff_min", "va_diff_max"), "PMD has no limit on the angle between the phases of a bus"),
    ("generator", ("i_max", "s_max"), "PMD limits only the active and reactive power of a generator"),
    ("transformer", ("s_rating",),
     "it is exported as the power base only. BMOPF also limits the power of each coil by it, which PMD cannot state"),
    ("transformer", ("i_max_from", "i_max_to", "i_max"), "PMD does not limit the current of a winding"),
    ("transformer", ("s_max",), "PMD has one power limit for the whole unit, not one per winding"),
    ("transformer", ("tap_min", "tap_max", "tap_ratio_min", "tap_ratio_max"),
     "the export holds every tap at its stored value"))

# Whether a limit, a number or an array of them, restricts anything.
_pmd_restricts(v) = v isa AbstractVector ? any(_pmd_restricts, v) : v isa Real && isfinite(v)

function _pmd_lost_limit(table, subtype, d::AbstractDict, field)
    table == "transformer" || return _pmd_restricts(get(d, field, nothing))
    startswith(field, "tap") && return haskey(d, field) && !isempty(_free_taps(subtype, d))
    if subtype in WINDING_LIST_SUBTYPES     # limits are per winding, and `s_rating` is none
        return field in ("i_max", "s_max") && any(w -> w isa AbstractDict && _pmd_restricts(get(w, field, nothing)),
                                                  get(d, "windings", []))
    end
    _pmd_restricts(get(d, field, nothing)) && (field != "s_rating" || d[field] > 0)
end

"""
    _warn_limits_not_exported(net, eng)

Warn once for each limit field that is set and that the export leaves out. A limit without
effect, such as `Inf`, is not counted, nor is one of an element that is not exported.
Two limits of a line are exported, but some PMD formulations do not apply them as stated,
so each has a warning of its own.
"""
function _warn_limits_not_exported(net::Dict{String,Any}, eng::Dict{String,Any})
    report(ids, table="line") = (sort!(ids); "$(length(ids)) $table(s) ($(join(first(ids, 5), ", "))$(length(ids) > 5 ? ", …" : ""))")
    for (table, fields, reason) in _PMD_LIMITS_NOT_EXPORTED, field in fields
        groups = table == "transformer" ? get(net, table, Dict()) : Dict("" => get(net, table, Dict()))
        ids = [string(id) for (subtype, units) in groups if units isa AbstractDict for (id, d) in units
               if d isa AbstractDict && haskey(get(eng, table, Dict()), id) && _pmd_lost_limit(table, subtype, d, field)]
        isempty(ids) || @warn "to_pmd: limit `$field` not exported for $(report(ids, table)) — $reason."
    end
    angles = [string(id) for (id, l) in get(eng, "line", Dict()) if haskey(l, "vad_lb")]
    isempty(angles) || @warn "to_pmd: angle limits `va_diff_min` and `va_diff_max` of $(report(angles)) exported " *
        "as `vad_lb` and `vad_ub`, which PMD 0.16 enforces only in its formulations without an explicit neutral."
    codes = get(eng, "linecode", Dict())
    rating_of(l) = haskey(l, "sm_ub") ? l : get(codes, get(l, "linecode", ""), Dict())
    rated = [string(id) for (id, l) in get(eng, "line", Dict()) if _pmd_restricts(get(rating_of(l), "sm_ub", nothing))]
    isempty(rated) || @warn "to_pmd: power limit `s_max` of $(report(rated)) exported as `sm_ub`, which PMD 0.16 " *
        "enforces with `ACRENPowerModel` and without an explicit neutral. `IVRENPowerModel` computes the power with the " *
        "voltage of another bus."
end

# Written when neither the caller nor the network states a frequency.
const _PMD_FALLBACK_FREQUENCY_HZ = 50.0

function _pmd_base_frequency(net::Dict{String,Any}, requested)
    meta = get(net, "meta", nothing)
    stated = meta isa AbstractDict ? get(meta, "frequency", nothing) : nothing
    f, source = requested !== nothing ? (requested, "the `frequency` keyword") :
                (stated, "`meta.frequency`")
    f === nothing && return _PMD_FALLBACK_FREQUENCY_HZ
    _positive_number(f) || throw(ArgumentError(
        "to_pmd: $source is $(repr(f)); the system frequency must be a positive number in Hz."))
    Float64(f)
end

# PMD derives the voltage base of every bus from these seeds and the
# transformer ratios. Its bases are phase-to-ground, as `v_magnitude` is.
function _pmd_vbases_default(net::Dict{String,Any}, vscale::Real)
    vbases = Dict{String,Any}()
    for (_, vs) in get(net, "voltage_source", Dict())
        vm = Float64[v for v in get(vs, "v_magnitude", Any[]) if _positive_number(v)]
        isempty(vm) && continue
        bus = vs["bus"]
        vbases[bus] = max(get(vbases, bus, 0.0), maximum(vm) / vscale)
    end
    vbases
end

function _infer_settings(net::Dict{String,Any};
                         frequency::Union{Nothing,Real}=nothing, sbase::Real=1e6)::Dict{String,Any}
    vscale = 1.0                         # BMOPF is in SI (V), PMD default kV → use 1.0
    Dict{String,Any}(
        "voltage_scale_factor" => vscale,
        "power_scale_factor"   => 1.0,   # BMOPF is in SI (W), adjust if needed
        "base_frequency"       => _pmd_base_frequency(net, frequency),
        "sbase_default"        => Float64(sbase),
        "vbases_default"       => _pmd_vbases_default(net, vscale)
    )
end

"""
Build a map: bus_id => Dict(terminal_name => terminal_int), see `_bus_terminal_ints`.
"""
function _build_terminal_int_map(net::Dict{String,Any})::Dict{String,Dict{String,Int}}
    roles = _index_roles(net)   # `nothing` for a malformed declaration: names alone decide
    Dict{String,Dict{String,Int}}(id => _bus_terminal_ints(bus, id, roles)
                                  for (id, bus) in get(net, "bus", Dict()))
end

# The number that the neutral terminal gets in the export.
const _PMD_NEUTRAL = 4
# The number of the grounded return `n_ref` on a bus that also has a neutral.
const _PMD_GROUNDED_REFERENCE = 5

"""
Convert a BMOPF terminal name to a PMD integer terminal id.

The TF spec allows arbitrary terminal-name conventions (Table 11); the
common ones are supported here: OpenDSS numeric ("1","2","3","4"),
letter phases ("a","b","c","n", any case), and IEC 60445 ("L1","L2",
"L3","N"). Genuinely unknown names raise an informative error rather
than silently mis-mapping.
"""
const _TERMINAL_NAME_TO_INT = Dict{String,Int}(
    "1" => 1, "2" => 2, "3" => 3, "4" => 4, "n" => 4,
    "a" => 1, "b" => 2, "c" => 3,
    "l1" => 1, "l2" => 2, "l3" => 3)

function _terminal_name_to_int(name::String)::Int
    t = get(_TERMINAL_NAME_TO_INT, lowercase(name), nothing)
    t === nothing && throw(ArgumentError(
        "Unsupported terminal name '$name' — supported conventions: " *
        "\"1\"..\"4\", \"a\"/\"b\"/\"c\"/\"n\", \"L1\"/\"L2\"/\"L3\"/\"N\", and for a neutral " *
        "the `neutral_terminal` of its bus or the case's `terminal_conventions`."))
    t
end

"""
    _bus_terminal_ints(bus, id, roles) -> Dict{String,Int}

PMD terminal numbers of one bus. The neutral is the terminal that the case declares,
or the one the naming convention gives, and becomes $(_PMD_NEUTRAL). The
grounded return `n_ref` is that neutral only where the bus has no other. Next to a
conductor neutral it stays a terminal of its own, $(_PMD_GROUNDED_REFERENCE): the
conductor may float, and joining the two would ground it.
"""
function _bus_terminal_ints(bus::Dict{String,Any}, id, roles)::Dict{String,Int}
    names = unique(String[string(t) for t in get(bus, "terminal_names", String[])])
    others = filter(!=(_GROUNDED_REFERENCE_LABEL), names)
    neutral = roles === nothing ? nothing : _declared_bus_neutral(roles, bus)
    if !(neutral in others)
        labels = roles === nothing ? () : roles.neutral
        k = findfirst(in(labels), others)
        neutral = k === nothing ? nothing : others[k]
    end
    ints = Dict{String,Int}(t => t == neutral ? _PMD_NEUTRAL : _terminal_name_to_int(t) for t in others)
    if length(others) < length(names)
        if !(_PMD_NEUTRAL in values(ints))
            ints[_GROUNDED_REFERENCE_LABEL] = _PMD_NEUTRAL
        elseif _is_grounded_reference(bus, _GROUNDED_REFERENCE_LABEL)
            ints[_GROUNDED_REFERENCE_LABEL] = _PMD_GROUNDED_REFERENCE
        else
            throw(ArgumentError("to_pmd: bus '$id' has a neutral and a terminal " *
                "'$_GROUNDED_REFERENCE_LABEL' that is not in `perfectly_grounded_terminals`. " *
                "Ground it, or rename it if it is a conductor."))
        end
    end
    if !allunique(values(ints))
        shared = sort!([t for (t, n) in ints if count(==(n), values(ints)) > 1])
        throw(ArgumentError("to_pmd: terminals $(join(repr.(shared), ", ")) of bus '$id' " *
            "would share a PMD terminal number, which would connect them."))
    end
    ints
end

function _terminal_map_to_connections(tmap::Vector, bus_id::String,
                                       terminal_int_map::Dict)::Vector{Int}
    bus_map = get(terminal_int_map, bus_id, Dict{String,Int}())
    # A name that the bus does not list is read by the naming convention.
    Int[get(() -> _terminal_name_to_int(string(t)), bus_map, string(t)) for t in tmap]
end

"""
    _terminal_voltage_limits(b, field, terminals, neutral, id) -> Vector{Float64}

One limit per entry of `terminals`, as PMD expects, from the BMOPF array `field`,
which has one entry per phase terminal in the same order. The neutral and a separate
grounded return get `neutral`. An array may also have an entry for such a return. The
entry has no effect at 0 V.
Accepts a scalar for robustness.
"""
function _terminal_voltage_limits(b, field::AbstractString, terminals, neutral, id)
    v = b[field]
    phases = filter(<(_PMD_NEUTRAL), terminals)
    limited = filter(!=(_PMD_NEUTRAL), terminals)
    values = v isa AbstractVector ? Float64.(v) : fill(Float64(v), length(phases))
    length(values) == length(limited) || (limited = phases)
    length(values) == length(limited) || throw(ArgumentError(
        "to_pmd: bus '$id' has $(length(values)) entries in `$field` for $(length(phases)) phase terminal(s)."))
    limit = Dict(zip(limited, values))
    Float64[t < _PMD_NEUTRAL ? limit[t] : neutral for t in terminals]
end

"""
    _pmd_source_held_terminals(net, terminal_int_map) -> Dict{String,Vector{Int}}

Per bus, the PMD numbers of the phase terminals whose voltage a source sets.
"""
function _pmd_source_held_terminals(net::Dict{String,Any}, terminal_int_map::Dict)
    held = Dict{String,Vector{Int}}()
    for vs in values(get(net, "voltage_source", Dict()))
        ints = _terminal_map_to_connections(get(vs, "terminal_map", String[]), vs["bus"], terminal_int_map)
        append!(get!(held, vs["bus"], Int[]), filter(<(_PMD_NEUTRAL), ints))
    end
    held
end

"""
    _pair_voltage_limits_to_pmd!(pmd, b, vscale, id, held)

Write the limits of bus `b` on the voltage between two terminals, `vpn_*` and `vpp_*`, as
PMD's `vm_pair_lb` and `vm_pair_ub`: a list of `(terminal, terminal, limit)`. Only
PMD's models with an explicit neutral read them. The BMOPF arrays follow the phases, and
the pairs `i < j` of phases, in the order of `terminal_names`. An array may also have
entries for a separate grounded return, which are matched to that terminal. A voltage
that a source sets (`held`) has no limit.
"""
function _pair_voltage_limits_to_pmd!(pmd::Dict{String,Any}, b, vscale::Real, id, held)
    terminals = pmd["terminals"]
    conductors = filter(!=(_PMD_NEUTRAL), terminals)
    phases = filter(<(_PMD_NEUTRAL), terminals)
    to_neutral(ts) = [(t, _PMD_NEUTRAL) for t in ts]
    to_phase(ts) = [(ts[i], ts[j]) for i in eachindex(ts) for j in i+1:length(ts)]
    for (bound, key, none) in (("min", "vm_pair_lb", -Inf), ("max", "vm_pair_ub", Inf))
        pairs = Tuple{Int,Int,Float64}[]
        for (kind, among) in (("vpn", to_neutral), ("vpp", to_phase))
            field = "$(kind)_$bound"
            _limits_something(b, field) || continue
            # Without a neutral there is no such voltage.
            kind == "vpn" && !(_PMD_NEUTRAL in terminals) && continue
            v = b[field]
            found = among(conductors)
            (v isa Real || length(v) != length(found)) && (found = among(phases))
            v isa Real && (v = fill(v, length(found)))
            length(v) == length(found) || throw(ArgumentError("to_pmd: bus '$id' has $(length(v)) entries " *
                "in `$field` for $(length(found)) pair(s) of terminals."))
            for ((s, t), limit) in zip(found, v)
                (Float64(limit) == none || s in held || t in held) && continue
                push!(pairs, (s, t, Float64(limit) / vscale))
            end
        end
        isempty(pairs) || (pmd[key] = pairs)
    end
    pmd
end

function _bus_to_pmd(b::Dict{String,Any}, ints::Dict{String,Int}, vscale::Real, id,
                     held=Int[])::Dict{String,Any}
    pmd = _merge_pmd_extra(Dict{String,Any}(), b)
    tnames = get(b, "terminal_names", String[])
    terminals = pmd["terminals"] = Int[ints[t] for t in tnames]

    # PMD reads these three of every bus, also of one without a grounded terminal.
    grounded = Int[get(() -> _terminal_name_to_int(t), ints, t)
                   for t in get(b, "perfectly_grounded_terminals", String[])]
    if !isempty(grounded) || !haskey(pmd, "grounded")
        pmd["grounded"] = grounded
        pmd["rg"] = zeros(length(grounded))
        pmd["xg"] = zeros(length(grounded))
    else
        # `grounded` from `_pmd`: a ground without a stated impedance is solid.
        for key in ("rg", "xg")
            n = length(pmd["grounded"])
            length(get!(pmd, key, zeros(n))) == n || throw(ArgumentError(
                "to_pmd: bus '$id' has $n entries in `grounded` of `_pmd`, but $(length(pmd[key])) in `$key`."))
        end
    end

    # An entry without a limit is -Inf or Inf here (`_checked_limits`).
    _limits_something(b, "v_min") && (pmd["vm_lb"] =
        max.(_terminal_voltage_limits(b, "v_min", terminals, 0.0, id), 0.0) ./ vscale)
    _limits_something(b, "v_max") && (pmd["vm_ub"] =
        _terminal_voltage_limits(b, "v_max", terminals, Inf, id) ./ vscale)
    # A source holds the neutral of its bus at 0 V.
    vn_max = get(b, "vn_max", nothing)
    k = findfirst(==(_PMD_NEUTRAL), terminals)
    if vn_max isa Real && isfinite(vn_max) && k !== nothing && isempty(held) && !(_PMD_NEUTRAL in pmd["grounded"])
        get!(pmd, "vm_ub", fill(Inf, length(terminals)))[k] = vn_max / vscale
    end
    _pair_voltage_limits_to_pmd!(pmd, b, vscale, id, held)

    pmd["status"] = "ENABLED"
    pmd
end

const _PMD_LINE_MATRICES = (("rs", "R_series_"), ("xs", "X_series_"),
    ("g_fr", "G_from_"), ("g_to", "G_to_"), ("b_fr", "B_from_"), ("b_to", "B_to_"))

"""
    _line_matrices_to_pmd!(pmd, d, shunt_factor)

Write the six matrices of a line or linecode `d`. PMD requires all of them, so an
absent one is written as zeros, which is what it means in BMOPF.

PMD's transform multiplies both shunt matrices, conductance too, by
`2π * base_frequency * length / 1e9`, so a susceptance is a capacitance in nF there
(PMD's manual states siemens/meter/Hz). `shunt_factor` is `1e9 / (2π * base_frequency)`.
"""
function _line_matrices_to_pmd!(pmd::Dict{String,Any}, d::Dict{String,Any}, shunt_factor::Real)
    for (key, prefix) in _PMD_LINE_MATRICES
        mat = _pattern_keys_to_matrix(d, prefix)
        mat === nothing || (pmd[key] = key in ("rs", "xs") ? mat : mat .* shunt_factor)
    end
    n = maximum((size(pmd[key], 1) for (key, _) in _PMD_LINE_MATRICES if haskey(pmd, key)); init=0)
    n == 0 && return pmd
    for (key, _) in _PMD_LINE_MATRICES
        mat = get(pmd, key, zeros(0, 0))
        m = size(mat, 1)
        m == n && continue
        pmd[key] = zeros(n, n)
        pmd[key][1:m, 1:m] = mat
    end
    pmd
end

function _line_to_pmd(l::Dict{String,Any},
                       terminal_int_map::Dict, shunt_factor::Real)::Dict{String,Any}
    pmd = _merge_pmd_extra(Dict{String,Any}(), l)
    pmd["f_bus"]  = l["bus_from"]
    pmd["t_bus"]  = l["bus_to"]

    if _line_has_inline_z(l)
        # inline ABSOLUTE matrices [Ω, S]: PMD lines are per-length × length,
        # so export with length 1 carrying the section totals exactly. The
        # BMOPF length (if any) is descriptive and must NOT be exported — it
        # would rescale the impedance downstream.
        pmd["length"] = 1.0
        _line_matrices_to_pmd!(pmd, l, shunt_factor)
    else
        pmd["length"] = get(l, "length", 1.0)
        haskey(l, "linecode") && (pmd["linecode"] = l["linecode"])
    end

    pmd["f_connections"] = _terminal_map_to_connections(
        get(l, "terminal_map_from", String[]), l["bus_from"], terminal_int_map)
    pmd["t_connections"] = _terminal_map_to_connections(
        get(l, "terminal_map_to", String[]), l["bus_to"], terminal_int_map)

    # A rating of the line takes the place of its linecode's, in PMD as in BMOPF.
    _conductor_ratings_to_pmd!(pmd, l, length(pmd["f_connections"]))
    # Both limit the angle at the from side minus that at the to side, in radians here.
    # BMOPF requires both ends of the range. PMD eliminates the neutral before it reads them.
    window = [get(l, field, nothing) for field in ("va_diff_min", "va_diff_max")]
    if all(_pmd_restricts, window)
        pmd["vad_lb"], pmd["vad_ub"] = (fill(rad2deg(Float64(v)), length(pmd["f_connections"])) for v in window)
    end

    pmd["status"] = "ENABLED"
    pmd
end

"""
    _conductor_ratings_to_pmd!(pmd, d, n)

Write the ratings `i_max` and `s_max` of a line or switch `d` with `n` conductors as
PMD's `cm_ub` and `sm_ub`. Both models limit the total current, and the power from
each conductor to ground, at both ends. A conductor without an entry is unlimited.
"""
function _conductor_ratings_to_pmd!(pmd::Dict{String,Any}, d::Dict{String,Any}, n::Int)
    for (field, key) in (("i_max", "cm_ub"), ("s_max", "sm_ub"))
        v = get(d, field, nothing)
        v isa Union{Real,AbstractVector} || continue
        pmd[key] = [k <= length(v) && v[k] !== nothing ? Float64(v[k]) : Inf for k in 1:n]
    end
    pmd
end

function _linecode_to_pmd(lc::Dict{String,Any}, shunt_factor::Real)::Dict{String,Any}
    pmd = _merge_pmd_extra(Dict{String,Any}(), lc)
    _line_matrices_to_pmd!(pmd, lc, shunt_factor)

    haskey(lc, "i_max") && (pmd["cm_ub"] = lc["i_max"])
    haskey(lc, "s_max") && (pmd["sm_ub"] = lc["s_max"])
    pmd
end

function _voltage_source_to_pmd(vs::Dict{String,Any},
                                  terminal_int_map::Dict,
                                  vscale::Real, pscale::Real, id)::Dict{String,Any}
    pmd = _merge_pmd_extra(Dict{String,Any}(), vs)
    pmd["bus"] = vs["bus"]
    pmd["connections"] = _terminal_map_to_connections(
        get(vs, "terminal_map", String[]), vs["bus"], terminal_int_map)

    haskey(vs, "v_magnitude") &&
        (pmd["vm"] = Float64.(vs["v_magnitude"]) ./ vscale)
    # radians → degrees
    haskey(vs, "v_angle") &&
        (pmd["va"] = Float64.(vs["v_angle"]) .* (180.0 / π))

    # PMD lists the neutral of a source last, with a voltage of zero (its Kron
    # reduction needs the entry). BMOPF holds that neutral at 0 V too, and with it a
    # separate grounded return, so the neutral stands for both.
    connections = pmd["connections"]
    phases = findall(<(_PMD_NEUTRAL), connections)
    pmd["connections"] = [connections[phases]; _PMD_NEUTRAL]
    for k in setdiff(eachindex(connections), phases)
        length(get(pmd, "vm", ())) >= k && !iszero(pmd["vm"][k]) && throw(ArgumentError(
            "to_pmd: voltage source '$id' holds its neutral at $(pmd["vm"][k]) V; PMD holds it at 0 V."))
    end
    # One limit per phase, on the power between the phase and the neutral.
    for (field, key, none) in (("p_min", "pg_lb", -Inf), ("p_max", "pg_ub", Inf),
                               ("q_min", "qg_lb", -Inf), ("q_max", "qg_ub", Inf))
        v = get(vs, field, nothing)
        v isa AbstractVector && any(x -> x isa Real && isfinite(x), v) || continue
        pmd[key] = [k <= length(v) ? Float64(v[k]) / pscale : none for k in eachindex(phases)]
    end
    for key in ("vm", "va")
        v = get(pmd, key, ())
        # One value per connection, or per phase where the neutral's is left out.
        if length(v) == length(connections)
            pmd[key] = [v[phases]; 0.0]
        elseif length(v) == length(phases)
            pmd[key] = [v; 0.0]
        end
    end

    pmd["status"] = "ENABLED"
    pmd
end

"""
    _ground_source_neutral!(eng, vs)

Give the bus of the exported source `vs` a solidly grounded neutral, which is how
BMOPF models every source: the return current and the charging current of the
network reach the source through earth. Without `grounded`, PMD would require the
neutral conductors to carry all of it.

The source's terminals are also moved to the front of the bus, since PMD applies
`vm[i]` of the source to the i-th terminal of its bus.
"""
function _ground_source_neutral!(eng::Dict{String,Any}, vs::Dict{String,Any})
    bus = get(get(eng, "bus", Dict()), vs["bus"], nothing)
    bus === nothing && return
    if !(_PMD_NEUTRAL in bus["terminals"])
        for (key, neutral) in (("terminals", _PMD_NEUTRAL), ("vm_lb", 0.0), ("vm_ub", Inf))
            haskey(bus, key) && (bus[key] = [bus[key]; neutral])
        end
    end
    if !(_PMD_NEUTRAL in bus["grounded"])
        for (key, neutral) in (("grounded", _PMD_NEUTRAL), ("rg", 0.0), ("xg", 0.0))
            bus[key] = [bus[key]; neutral]
        end
    end
    position = Dict(t => i for (i, t) in enumerate(vs["connections"]))
    order = sortperm([get(position, t, typemax(Int)) for t in bus["terminals"]])
    for key in ("terminals", "vm_lb", "vm_ub")
        haskey(bus, key) && (bus[key] = bus[key][order])
    end
end

function _load_to_pmd(l::Dict{String,Any},
                       terminal_int_map::Dict,
                       pscale::Real, vscale::Real, id)::Dict{String,Any}
    pmd = _merge_pmd_extra(Dict{String,Any}(), l)
    pmd["bus"] = l["bus"]
    # PMD has no SINGLE_PHASE enum — 2-terminal loads are wye there
    cfg = get(l, "configuration", "WYE")
    pmd["configuration"] = cfg == "SINGLE_PHASE" ? "WYE" : cfg
    pmd["connections"]   = _terminal_map_to_connections(
        get(l, "terminal_map", String[]), l["bus"], terminal_int_map)

    haskey(l, "p_nom") && (pmd["pd_nom"] = Float64.(l["p_nom"]) ./ pscale)
    haskey(l, "q_nom") && (pmd["qd_nom"] = Float64.(l["q_nom"]) ./ pscale)

    # A `_pmd` model stands only when the BMOPF load states none.
    (haskey(l, "model") || !haskey(pmd, "model")) && _load_model_to_pmd!(pmd, l, vscale, id)
    get!(pmd, "dispatchable", "NO")
    get!(pmd, "source_id", "load.$id")

    haskey(l, "time_series") && (pmd["time_series"] = l["time_series"])
    pmd["status"] = "ENABLED"
    pmd
end

"""
    _load_model_to_pmd!(pmd, l, vscale, id)

Write the voltage dependence of BMOPF load `l` to the PMD load `pmd`.

Both models scale `p_nom`/`q_nom` of a coil by a function of the coil voltage
over its nominal voltage, and both take that voltage phase-to-neutral for a wye
coil and line-to-line for a delta coil, so `v_nom` is PMD's `vm_nom`. PMD has one
`vm_nom` and one set of ZIP fractions per load. Values that differ between the
coils are refused: dropping the difference would change the load.
"""
function _load_model_to_pmd!(pmd::Dict{String,Any}, l::Dict{String,Any}, vscale::Real, id)
    model = string(get(l, "model", "constant_power"))
    model in _LOAD_COMPONENT_MODELS || throw(ArgumentError(
        "to_pmd: load '$id' has model \"$model\"; supported models are " *
        join(_LOAD_COMPONENT_MODELS, ", ") * "."))
    coils = 1:length(get(l, "p_nom", Float64[]))

    if model == "constant_power"
        pmd["model"] = "POWER"
        # No effect on a constant-power load, but PMD's transform reads the field.
        # Without one value for the load it is 1, PMD's own default.
        v_nom = get(l, "v_nom", nothing)
        if v_nom !== nothing && !isempty(coils)
            v = [_ybl_vnom_k(l, k) for k in coils]
            allequal(v) && (pmd["vm_nom"] = v[1] / vscale)
        end
        get!(pmd, "vm_nom", 1.0)
        return pmd
    end
    isempty(coils) && return pmd

    uniform(values, field) = allequal(values) ? first(values) : throw(ArgumentError(
        "to_pmd: load '$id' ($model): `$field` differs between coils ($(collect(values))), " *
        "which one PMD load cannot represent. Split it into single-phase loads."))
    pmd["vm_nom"] = uniform([_ybl_vnom_k(l, k) for k in coils], "v_nom") / vscale

    if model == "constant_current"
        pmd["model"] = "CURRENT"
    elseif model == "constant_impedance"
        pmd["model"] = "IMPEDANCE"
    elseif model == "zip"
        p = uniform([_ybl_zip_coeffs(l, "alpha_z", "alpha_i", "alpha_p", k) for k in coils], "alpha_z/i/p")
        q = uniform([_ybl_zip_coeffs(l, "beta_z", "beta_i", "beta_p", k) for k in coils], "beta_z/i/p")
        pmd["model"] = "ZIP"
        pmd["zipv"] = Float64[p..., q..., 0.0]   # the last entry is the cutoff voltage: none
    else
        _exponential_load_to_pmd!(pmd, [_ybl_coeff_k(l, "gamma_p", k) for k in coils],
                                  [_ybl_coeff_k(l, "gamma_q", k) for k in coils], id)
    end
    pmd
end

# Exponents 0, 1 and 2 are PMD's constant-power, constant-current and
# constant-impedance parts, which every PMD formulation supports. They are
# written that way when all coils share them.
function _exponential_load_to_pmd!(pmd, gamma_p::Vector{Float64}, gamma_q::Vector{Float64}, id)
    if allequal(gamma_p) && allequal(gamma_q) && all(in((0.0, 1.0, 2.0)), (gamma_p[1], gamma_q[1]))
        gp, gq = gamma_p[1], gamma_q[1]
        if gp == gq
            pmd["model"] = gp == 0 ? "POWER" : gp == 1 ? "CURRENT" : "IMPEDANCE"
        else
            pmd["model"] = "ZIP"
            pmd["zipv"] = Float64[gp == 2, gp == 1, gp == 0, gq == 2, gq == 1, gq == 0, 0.0]
        end
        return pmd
    end
    all(>=(0), gamma_p) && all(>=(0), gamma_q) || throw(ArgumentError(
        "to_pmd: load '$id' has a negative exponent (gamma_p = $gamma_p, gamma_q = $gamma_q); " *
        "PMD accepts only exponents of zero or more."))
    pmd["model"] = "EXPONENTIAL"
    # PMD documents `pd_exp`/`qd_exp`; its solver reads `alpha`/`beta`.
    pmd["pd_exp"] = pmd["alpha"] = gamma_p
    pmd["qd_exp"] = pmd["beta"] = gamma_q
    pmd
end

function _generator_to_pmd(g::Dict{String,Any},
                             terminal_int_map::Dict,
                             pscale::Real)::Dict{String,Any}
    pmd = _merge_pmd_extra(Dict{String,Any}(), g)
    pmd["bus"]           = g["bus"]
    pmd["configuration"] = get(g, "configuration", "WYE")
    pmd["connections"]   = _terminal_map_to_connections(
        get(g, "terminal_map", String[]), g["bus"], terminal_int_map)

    for (bmopf_k, pmd_k) in (("p_min","pg_lb"), ("p_max","pg_ub"),
                               ("q_min","qg_lb"), ("q_max","qg_ub"))
        haskey(g, bmopf_k) && (pmd[pmd_k] = Float64.(g[bmopf_k]) ./ pscale)
    end

    haskey(g, "time_series") && (pmd["time_series"] = g["time_series"])
    pmd["status"] = "ENABLED"
    pmd
end

function _shunt_to_pmd(s::Dict{String,Any},
                        terminal_int_map::Dict)::Dict{String,Any}
    pmd = _merge_pmd_extra(Dict{String,Any}(), s)
    pmd["bus"]         = s["bus"]
    pmd["connections"] = _terminal_map_to_connections(
        get(s, "terminal_map", String[]), s["bus"], terminal_int_map)

    gs = _pattern_keys_to_matrix(s, "G_")
    bs = _pattern_keys_to_matrix(s, "B_")
    gs !== nothing && (pmd["gs"] = gs)
    bs !== nothing && (pmd["bs"] = bs)
    # PMD reads `bs` of every shunt.
    haskey(pmd, "gs") && get!(pmd, "bs", zero(pmd["gs"]))

    pmd["status"] = "ENABLED"
    pmd
end

function _switch_to_pmd(sw::Dict{String,Any},
                         terminal_int_map::Dict)::Dict{String,Any}
    pmd = _merge_pmd_extra(Dict{String,Any}(), sw)
    pmd["f_bus"] = sw["bus_from"]
    pmd["t_bus"] = sw["bus_to"]
    pmd["state"] = get(sw, "open_switch", false) ? 0 : 1

    pmd["f_connections"] = _terminal_map_to_connections(
        get(sw, "terminal_map_from", String[]), sw["bus_from"], terminal_int_map)
    pmd["t_connections"] = _terminal_map_to_connections(
        get(sw, "terminal_map_to", String[]), sw["bus_to"], terminal_int_map)

    _conductor_ratings_to_pmd!(pmd, sw, length(pmd["f_connections"]))
    pmd["status"] = "ENABLED"
    pmd
end

function _transformers_to_pmd(xfmr_dict::Dict{String,Any},
                                terminal_int_map::Dict,
                                vscale::Real, pscale::Real; net=Dict{String,Any}())::Dict{String,Any}
    result = Dict{String,Any}()
    for (subtype, subtypes_dict) in xfmr_dict
        subtypes_dict isa Dict || continue
        for (id, xfmr) in subtypes_dict
            haskey(result, id) && throw(ArgumentError("to_pmd: two transformers of different " *
                "subtypes are named '$id', and PMD has one table for all. Rename one."))
            pmd_xfmr = if subtype == "center_tap" || subtype in WINDING_LIST_SUBTYPES
                _wound_unit_to_pmd(xfmr, subtype, terminal_int_map, vscale, pscale)
            else
                labels = Tuple(_pmd_side_neutral_labels(net, xfmr, side) for side in ("from", "to"))
                obstacle = _two_winding_obstacle(net, xfmr, subtype, labels)
                obstacle === nothing ? _transformer_to_pmd(xfmr, subtype, terminal_int_map, vscale, pscale;
                                                           neutral_labels=labels) : obstacle
            end
            if pmd_xfmr isa String
                @warn "to_pmd: skipping $subtype transformer '$id' — $pmd_xfmr. " *
                      "PMD solves the network without it."
                continue
            end
            get!(pmd_xfmr, "source_id", "transformer.$id")
            result[id] = pmd_xfmr
        end
    end
    result
end

# A winding may end on the grounded return of a bus whose own neutral is another terminal.
_pmd_side_neutral_labels(net, xfmr, side) =
    union(_pmd_winding_neutral_labels(net, get(xfmr, "bus_$side", "")), (_GROUNDED_REFERENCE_LABEL,))

# The sides of a two-winding unit with wye coils in PMD. Those of a delta have no neutral.
_pmd_wye_sides(subtype) = subtype == "wye_delta" ? ("from",) : subtype == "delta_wye" ? ("to",) :
    subtype in ("single_phase", "single_phase_autotransformer") ? ("from", "to") : ()

# Whether the coils of a wye side return to earth because its map names no return. A
# two-terminal map of a single-phase unit is one coil from the first to the second terminal.
_returns_to_earth(tmap, subtype, labels) = !isempty(tmap) && _neutral_pos(tmap, labels) === nothing &&
    !(length(tmap) == 2 && subtype in ("single_phase", "single_phase_autotransformer"))

# Whether terminal `t` is at 0 V: grounded, or the neutral of a source's bus.
function _held_at_earth(net, bus_id, t, ints)
    string(t) in string.(get(net["bus"][bus_id], "perfectly_grounded_terminals", String[])) ||
        get(ints, string(t), 0) == _PMD_NEUTRAL &&
        any(vs -> get(vs, "bus", nothing) == bus_id, values(get(net, "voltage_source", Dict())))
end

"""
    _with_earth_returns(net)

`net` with the earth return of each transformer winding as a terminal. In BMOPF a wye
winding whose terminal map names no neutral has its star point at earth. PMD has no such
winding: it takes the last connection of any wye winding as the return, so without one it
would use the last phase. The winding gets the neutral of its bus if that is at 0 V, and
else a grounded `n_ref`, which is added to the bus. `net` itself is returned when there is
no such winding, and is never changed.

A winding is left as it is, for the caller to refuse, if its bus has an `n_ref` that
is not grounded.
"""
function _with_earth_returns(net::Dict{String,Any})
    windings = Tuple{Vector{Any},String,String}[]   # path of the unit or winding, field, bus
    for (subtype, units) in get(net, "transformer", Dict()), (id, unit) in (units isa AbstractDict ? units : ())
        unit isa AbstractDict || continue
        if subtype in WINDING_LIST_SUBTYPES
            for (k, w) in enumerate(get(unit, "windings", []))
                w isa AbstractDict && get(w, "configuration", nothing) == "WYE" || continue
                phases, neutral = _nw_phase_terminals(String.(get(w, "terminal_map", String[])))
                isempty(phases) || neutral !== nothing ||
                    push!(windings, (["transformer", subtype, id, "windings", k], "terminal_map", get(w, "bus", "")))
            end
        else
            for side in _pmd_wye_sides(subtype)
                _returns_to_earth(get(unit, "terminal_map_$side", String[]), subtype, _pmd_side_neutral_labels(net, unit, side)) &&
                    push!(windings, (["transformer", subtype, id], "terminal_map_$side", get(unit, "bus_$side", "")))
            end
        end
    end
    filter!(((_, _, bus),) -> haskey(get(net, "bus", Dict()), bus), windings)
    isempty(windings) && return net

    roles = _index_roles(net)
    net = deepcopy(net)
    returns = Dict{String,Union{String,Nothing}}()
    for (path, field, bus_id) in windings
        earth = get!(() -> _earth_terminal!(net, bus_id, roles), returns, bus_id)
        earth === nothing && continue
        winding = foldl(getindex, path; init=net)
        winding[field] = [winding[field]; earth]
    end
    return net
end

# A terminal of the bus at 0 V, added as `n_ref` if there is none, or `nothing`.
function _earth_terminal!(net, bus_id, roles)
    bus = net["bus"][bus_id]
    ints = _bus_terminal_ints(bus, bus_id, roles)
    neutral = findfirst(==(_PMD_NEUTRAL), ints)
    neutral !== nothing && _held_at_earth(net, bus_id, neutral, ints) && return neutral
    earth = _GROUNDED_REFERENCE_LABEL
    haskey(ints, earth) && return _is_grounded_reference(bus, earth) ? earth : nothing
    # Limits to a neutral have no effect in BMOPF on a bus without one.
    neutral === nothing && foreach(field -> delete!(bus, field), ("vpn_min", "vpn_max"))
    for field in ("terminal_names", "perfectly_grounded_terminals")
        bus[field] = [get(bus, field, String[]); earth]
    end
    return earth
end

"""
    _two_winding_obstacle(net, xfmr, subtype, labels) -> Union{String,Nothing}

Why PMD cannot represent a unit of two windings, or `nothing`. `labels` are the neutral
labels of the from and the to side.
"""
function _two_winding_obstacle(net, xfmr, subtype, labels)
    subtype == "open_delta_regulator" && return "its two coils are between phases and its third " *
        "phase passes straight through, and PMD 0.16 has no such unit"
    for (side, names) in zip(("from", "to"), labels)
        side in _pmd_wye_sides(subtype) && _returns_to_earth(get(xfmr, "terminal_map_$side", String[]), subtype, names) &&
            return "the coils of its $side side return to earth, which PMD needs as a terminal, and " *
                "the `$_GROUNDED_REFERENCE_LABEL` of the bus is not grounded"
    end
    delta = subtype == "wye_delta" ? "to" : subtype == "delta_wye" ? "from" : nothing
    delta === nothing || length(get(xfmr, "terminal_map_$delta", String[])) == 3 ||
        return "its delta side does not have three phases, which PMD 0.16 needs"
    if subtype == "single_phase_autotransformer"
        roles = _index_roles(net)
        at_earth = map(("from", "to")) do side
            bus, tmap = get(xfmr, "bus_$side", ""), get(xfmr, "terminal_map_$side", String[])
            length(tmap) == 2 && haskey(get(net, "bus", Dict()), bus) &&
                _held_at_earth(net, bus, tmap[2], _bus_terminal_ints(net["bus"][bus], bus, roles))
        end
        all(at_earth) || return "a regulator joins the second terminals of its two sides, here " *
            "$(repr(last(xfmr["terminal_map_from"]))) and $(repr(last(xfmr["terminal_map_to"]))), and " *
            "PMD's transformer isolates them. Only a regulator with both at 0 V is exported"
    end
    return nothing
end

# One winding of `_wound_unit_to_pmd`. `connections` and `polarity` are written so that PMD
# couples the same coils as BMOPF. `v` is the coil voltage in V, `r` the resistance of a
# coil in Ω at that voltage, and `tap` the multiplier of the winding's turns.
const _PmdWinding = @NamedTuple{bus::String, connections::Vector{Int}, delta::Bool, polarity::Int,
                                v::Float64, r::Float64, tap::Float64}

"""
    _wound_unit_to_pmd(xfmr, subtype, terminal_int_map, vscale, pscale) -> Union{Dict{String,Any},String}

A `center_tap` or `n_winding` unit as one PMD transformer with a list of windings, or the
reason why PMD cannot represent it.

PMD builds the unit that BMOPF and OpenDSS define: one ideal coupling per winding to a
common internal voltage, the resistance of each winding, and a leakage network with the
given reactance between every pair of windings. The bases are:

- `vm_nom` is √n times the coil voltage for a wye winding of n coils, and the coil
  voltage for a delta winding. Both then mean the same internal voltage;
- `rw` and `xsc` are per unit of n·v²/S, for n coils of voltage v and the rating S of the
  unit: each winding's own voltage for `rw`, and that of winding 1 for `xsc`, which lists
  the pairs (1,2), (1,3), …, (2,3), …;
- `noloadloss` and `cmag` are per unit of S/(n·v²) at winding 2, where the branch sits in
  PMD as in OpenDSS and BMOPF, and v includes the tap of winding 2. A capacitive branch
  has a negative `cmag`.

Every winding gets the same `sm_nom`, since it is only a base here.
"""
function _wound_unit_to_pmd(xfmr::Dict{String,Any}, subtype::String, terminal_int_map::Dict,
                            vscale::Real, pscale::Real)::Union{Dict{String,Any},String}
    s = get(xfmr, "s_rating", nothing)
    _positive_number(s) || return "its `s_rating` is not a positive number, and PMD's impedances are per unit of it"
    parts = try
        (subtype == "center_tap" ? _center_tap_windings : _n_winding_windings)(xfmr, terminal_int_map)
    catch err
        err isa ArgumentError || rethrow()
        return err.msg
    end
    parts isa String && return parts
    windings, x, g, b = parts
    n = length(windings)
    all(w -> isfinite(w.v) && w.v > 0, windings) || return "a winding has no positive nominal voltage"
    all(w -> isfinite(w.r), windings) && all(isfinite, x) && isfinite(g) && isfinite(b) ||
        return "an impedance or admittance is not a finite number"
    coils = w -> w.delta ? length(w.connections) : length(w.connections) - 1
    allequal(coils.(windings)) || return "its windings have different numbers of coils"
    m = coils(windings[1])

    # PMD inverts the leakage matrix of the reactances alone, which is singular when a
    # combination of windings has no leakage. It handles the unit without any reactance.
    leakage = [i == j ? x[1, i+1] : (x[1, i+1] + x[1, j+1] - x[i+1, j+1]) / 2 for i in 1:n-1, j in 1:n-1]
    all(iszero, leakage) || rank(leakage; rtol=_PMD_LEAKAGE_RANK_RTOL) == n - 1 || return "its " *
        "short-circuit reactances leave a combination of windings without leakage, and PMD 0.16 inverts their matrix"

    # PMD 0.16 takes a polarity of -1 on winding 3 for a center-tapped unit that its own
    # OpenDSS reader wrote. It then sets start angles for two terminals at the bus and at all
    # buses it feeds, in a loop that does not end if lines form a cycle. Reversing all
    # windings changes no voltage or current outside the unit.
    flip = n >= 3 && windings[3].polarity == -1 ? -1 : 1
    zbase = [m * w.v^2 / s for w in windings]

    pmd = _merge_pmd_extra(Dict{String,Any}(), xfmr)
    pmd["bus"] = [w.bus for w in windings]
    pmd["connections"] = [w.connections for w in windings]
    pmd["configuration"] = [w.delta ? "DELTA" : "WYE" for w in windings]
    pmd["polarity"] = [flip * w.polarity for w in windings]
    pmd["vm_nom"] = [(w.delta ? 1.0 : sqrt(m)) * w.v / vscale for w in windings]
    pmd["sm_nom"] = fill(s / pscale, n)
    pmd["rw"] = [w.r / z for (w, z) in zip(windings, zbase)]
    pmd["xsc"] = [x[i, j] / zbase[1] for i in 1:n for j in i+1:n]
    z_core = zbase[2] * windings[2].tap^2
    pmd["noloadloss"] = g * z_core
    pmd["cmag"] = iszero(b) ? 0.0 : -b * z_core
    pmd["tm_set"] = [fill(w.tap, m) for w in windings]
    pmd["tm_fix"] = [fill(true, m) for _ in windings]
    pmd["status"] = "ENABLED"
    pmd
end

# A leakage matrix whose smallest singular value is below this share of its largest is
# singular: the value is a few rounding errors of the entries, which come from a few
# sums of data in double precision. `_nw_ideal_modes` tests the same share.
const _PMD_LEAKAGE_RANK_RTOL = 1e-10

# The windings, reactances between each pair (Ω on a coil of winding 1) and core branch
# (S on a coil of winding 2) of a split-phase unit, or the reason why it has none.
function _center_tap_windings(xfmr::Dict{String,Any}, terminal_int_map::Dict)
    from, to = get(xfmr, "terminal_map_from", []), get(xfmr, "terminal_map_to", [])
    length(from) == 2 && length(to) == 3 || return "it needs two terminals on the from side and three on the to side"
    f = _terminal_map_to_connections(from, xfmr["bus_from"], terminal_int_map)
    leg1, center, leg2 = _terminal_map_to_connections(to, xfmr["bus_to"], terminal_int_map)
    v1, v2 = (v isa Real ? Float64(v) : NaN for v in (get(xfmr, "v_nom_from", nothing), get(xfmr, "v_nom_to", nothing)))
    z1, (z2, z3) = _xfmr_series_ohms(xfmr, "from"), _center_tap_leg_ohms(xfmr)
    # The star of leakages, referred to winding 1.
    arms = [imag(z1), imag(z2) * (v1 / v2)^2, imag(z3) * (v1 / v2)^2]
    x = [i == j ? 0.0 : arms[i] + arms[j] for i in 1:3, j in 1:3]
    # The second leg runs from the center to its terminal. PMD wants the return of a coil
    # last, also where that is the center, so the coil is listed backwards and reversed.
    windings = _PmdWinding[
        (bus=xfmr["bus_from"], connections=f, delta=false, polarity=1, v=v1, r=real(z1), tap=_xfmr_tap_mult(xfmr)),
        (bus=xfmr["bus_to"], connections=[leg1, center], delta=false, polarity=1, v=v2, r=real(z2), tap=1.0),
        (bus=xfmr["bus_to"], connections=[leg2, center], delta=false, polarity=-1, v=v2, r=real(z3), tap=1.0)]
    (windings, x, Float64(get(xfmr, "g_no_load", 0.0)), Float64(get(xfmr, "b_no_load", 0.0)))
end

# The same for a unit with a list of windings.
function _n_winding_windings(xfmr::Dict{String,Any}, terminal_int_map::Dict)
    ws = _nw_windings(xfmr)
    length(ws) >= 2 || return "it lists fewer than two windings"
    _check_nw_couplings("its data are incomplete", xfmr)
    isempty(_xfmr_neutral_grounding_issues(xfmr, "n_winding")) ||
        return "it states a neutral impedance, which an n_winding unit does not model"
    raw = xfmr["windings"]
    tap_fields = ("tap", "tap_min", "tap_max", "tap_ratio_min", "tap_ratio_max")
    if haskey(xfmr, "tap_ratio") || any(haskey(d, k) for d in (xfmr, raw...) for k in tap_fields)
        return "it has a tap of the whole unit or a tap range; only a fixed `tap_ratio` of a winding is exported"
    end
    windings = _PmdWinding[]
    for (k, w) in enumerate(ws)
        _nw_native_map(w.terminal_map) || return "winding $k: $_NW_MAP_DOMAIN"
        phases, neutral = _nw_phase_terminals(w.terminal_map)
        delta = w.connection == "DELTA"
        w.connection in ("WYE", "DELTA") || return "winding $k has configuration \"$(w.connection)\""
        delta && length(phases) != 3 && return "delta winding $k does not have three phases"
        delta || neutral !== nothing ||
            return "wye winding $k has no neutral terminal, which PMD needs"
        c = _terminal_map_to_connections(delta ? phases : [phases; neutral], w.bus, terminal_int_map)
        polarity = 1
        if delta && w.delta_roll < 0
            # PMD joins coil k to terminals k and k+1, here they are k and k-1.
            c, polarity = c[[3, 1, 2]], -1
        elseif length(c) == 2 && c[1] == _PMD_NEUTRAL
            # PMD wants the neutral last.
            c, polarity = reverse(c), -1
        end
        tap = get(raw[k], "tap_ratio", 1.0)
        _positive_number(tap) || return "the `tap_ratio` of winding $k is not a positive number"
        push!(windings, (bus=w.bus, connections=c, delta=delta, polarity=polarity,
                         v=w.v_nom, r=w.r_winding, tap=Float64(tap)))
    end
    n = length(ws)
    x = [i == j ? 0.0 : Float64(xfmr["x_sc"]["$(min(i, j))_$(max(i, j))"]) for i in 1:n, j in 1:n]
    (windings, x, Float64(get(xfmr, "g_no_load", 0.0)), Float64(get(xfmr, "b_no_load", 0.0)))
end

"""
    _with_core_shunts(net)

`net` with the core branches that PMD's transformer cannot hold as shunts at the
terminals of the excited coils, which is where BMOPF has them. `net` itself is returned when there
is none, and is never changed. These branches are:

- a `no_load_shunt`, as in `parse_bmopf`. A network built in memory can still have one;
- that of a unit without series impedance. PMD 0.16 attaches the branch to a line of
  the unit's internal network, and that network has no line then;
- that of a regulator, which is at the from side. PMD has it at winding 2;
- that of a unit without a rating or voltage to state it per unit.
"""
function _with_core_shunts(net::Dict{String,Any})
    units = [(subtype, id) for (subtype, table) in get(net, "transformer", Dict()) if table isa AbstractDict
             for (id, unit) in table if unit isa AbstractDict && _core_needs_shunt(unit, subtype)]
    isempty(units) && return net
    net = deepcopy(net)
    for (subtype, id) in units
        unit = net["transformer"][subtype][id]
        haskey(unit, "no_load_shunt") && continue
        # `no_load_shunt` is per coil. These fields are the total of the coils, except for
        # an n_winding unit and an open-delta regulator.
        coils = subtype in ("wye_delta", "delta_wye") ? 3 : subtype != "single_phase" ? 1 :
            length(_xfmr_winding_pairs(get(unit, "terminal_map_to", String[]), _pmd_side_neutral_labels(net, unit, "to")))
        g, b = (Float64(pop!(unit, k, 0.0)) / coils for k in ("g_no_load", "b_no_load"))
        unit["no_load_shunt"] = Dict{String,Any}("winding" => subtype in _REGULATOR_SUBTYPES ? 1 : 2, "g" => g, "b" => b)
    end
    _materialize_transformer_core_shunts!(net)
end

const _REGULATOR_SUBTYPES = ("single_phase_autotransformer", "open_delta_regulator")

function _core_needs_shunt(unit, subtype)
    haskey(unit, "no_load_shunt") && return true
    set(d, k) = (v = get(d, k, nothing); v isa Real && !iszero(v))
    set(unit, "g_no_load") || set(unit, "b_no_load") || return false
    subtype in _REGULATOR_SUBTYPES && return true
    if subtype in WINDING_LIST_SUBTYPES
        return !any(w -> w isa AbstractDict && set(w, "r_winding"), get(unit, "windings", [])) &&
               !any(x -> !(x isa Real) || !iszero(x), values(get(unit, "x_sc", Dict())))
    end
    all(k -> _positive_number(get(unit, k, nothing)), ("s_rating", "v_nom_to")) || return true
    !any(k -> set(unit, k), keys(unit) ∩ _SERIES_IMPEDANCE_FIELDS)
end

const _SERIES_IMPEDANCE_FIELDS = ["$(q)_series$(side)" for q in ("r", "x") for side in ("", "_from", "_to", "_to_2")]

"""
    _ground_winding_neutrals!(eng, net, terminal_int_map)

Write the internal neutral grounding of the exported transformers
(`r/x_neutral_*`, OpenDSS `rneut`/`xneut`) as a shunt at the terminal where the
winding neutral sits, which is the branch that BMOPF has there. A zero impedance
grounds the terminal. The `rg` and `xg` of a PMD bus are not used for a finite one:
PMD 0.16 converts them to a shunt without a status, on which its solve stops.
"""
function _ground_winding_neutrals!(eng::Dict{String,Any}, net::Dict{String,Any}, terminal_int_map::Dict)
    for (subtype, units) in get(net, "transformer", Dict()), (id, xfmr) in (units isa Dict ? units : ())
        # A skipped unit has a warning of its own, and an n_winding unit no such branch.
        haskey(get(eng, "transformer", Dict()), id) && !(subtype in WINDING_LIST_SUBTYPES) || continue
        for side in ("from", "to")
            fields = [k for k in ("r_neutral_$side", "x_neutral_$side") if haskey(xfmr, k)]
            isempty(fields) && continue
            labels = _pmd_side_neutral_labels(net, xfmr, side)
            tmap = get(xfmr, "terminal_map_$side", String[])
            k = subtype == "center_tap" ? 2 :   # the return of the coil, and the center
                subtype == "single_phase" ? _xfmr_return_pos(tmap, labels) : _neutral_pos(tmap, labels)
            bus = get(get(eng, "bus", Dict()), get(xfmr, "bus_$side", ""), nothing)
            if bus === nothing || !all(f -> xfmr[f] isa Real, fields) ||
               any(issue -> issue.side == side, _xfmr_neutral_grounding_issues(xfmr, subtype, labels))
                @warn "to_pmd: transformer '$id' fields $(join(fields, ", ")) (internal winding " *
                      "neutral grounding, OpenDSS rneut/xneut) dropped — the winding has no " *
                      "neutral terminal to ground, or the subtype has no such branch."
                continue
            end
            # Without a neutral terminal a solid ground changes nothing in BMOPF.
            k === nothing && continue
            t = only(_terminal_map_to_connections([tmap[k]], xfmr["bus_$side"], terminal_int_map))
            y = _xfmr_neutral_grounding(xfmr, side)
            if y === :solid
                any(((g, r, x),) -> g == t && iszero(r) && iszero(x),
                    zip(bus["grounded"], bus["rg"], bus["xg"])) && continue
                bus["grounded"] = [bus["grounded"]; t]
                bus["rg"] = [bus["rg"]; 0.0]
                bus["xg"] = [bus["xg"]; 0.0]
            else
                key = "$(id)_neutral_$side"
                shunts = get!(eng, "shunt", Dict{String,Any}())
                haskey(shunts, key) && throw(ArgumentError("to_pmd: shunt '$key' has the name " *
                    "needed for the neutral grounding of transformer '$id'. Rename the shunt."))
                shunts[key] = Dict{String,Any}("bus" => xfmr["bus_$side"], "connections" => [t],
                    "gs" => fill(real(y), 1, 1), "bs" => fill(imag(y), 1, 1), "status" => "ENABLED")
            end
        end
    end
end

_pmd_two_coil_bank(xfmr, subtype, neutral_labels) = subtype == "single_phase" &&
    length(_xfmr_winding_pairs(get(xfmr, "terminal_map_to", String[]), neutral_labels)) == 2

function _transformer_to_pmd(xfmr::Dict{String,Any}, subtype::String,
                               terminal_int_map::Dict,
                               vscale::Real, pscale::Real;
                               neutral_labels)::Dict{String,Any}
    pmd = _merge_pmd_extra(Dict{String,Any}(), xfmr)
    bus_from = get(xfmr, "bus_from", "")
    bus_to   = get(xfmr, "bus_to",   "")

    pmd["bus"] = [bus_from, bus_to]
    pmd["configuration"] = subtype in ("wye_delta",) ? ["WYE","DELTA"] :
                           subtype in ("delta_wye",) ? ["DELTA","WYE"] :
                           ["WYE","WYE"]

    f_conn = _terminal_map_to_connections(
        get(xfmr, "terminal_map_from", String[]), bus_from, terminal_int_map)
    t_conn = _terminal_map_to_connections(
        get(xfmr, "terminal_map_to", String[]), bus_to, terminal_int_map)
    # PMD takes the last connection of a wye winding as its return. A map of two terminals
    # is one coil, which is listed in that order already.
    for (side, conn, labels) in zip(("from", "to"), (f_conn, t_conn), neutral_labels)
        k = _neutral_pos(get(xfmr, "terminal_map_$side", String[]), labels)
        side in _pmd_wye_sides(subtype) && length(conn) > 2 && k !== nothing && push!(conn, popat!(conn, k))
    end
    neutral_labels = last(neutral_labels)
    pmd["connections"] = [f_conn, t_conn]
    pmd["polarity"] = [1, 1]
    if subtype == "delta_wye" && length(t_conn) == 4
        # BMOPF couples wye coil k to the delta pair (k, k-1), so that the wye
        # side lags by 30° in positive sequence. PMD couples it to (k, k+1).
        # Listing the wye phases one place on and reversing the polarity gives
        # the BMOPF pairing; PMD's OpenDSS reader writes this unit the same way.
        pmd["connections"][2] = [t_conn[[2, 3, 1]]; t_conn[4]]
        pmd["polarity"] = [1, -1]
    end

    # PMD `vm_nom` follows OpenDSS `kv`, as `v_nom_*` does: line-to-line for a
    # three-phase winding, wye or delta, and the coil voltage for a single coil.
    # PMD's wye coil voltage is then `vm_nom` times an internal voltage of 1/√3,
    # and its loss model takes `vm_nom`²/`sm_nom` as the base of each coil.
    # Both are consistent when `vm_nom` is √n times the coil voltage for n wye
    # coils. A two-coil bank rated at V_LL has coils at V_LL/√3, so its
    # `vm_nom` is √(2/3) of the rating on both sides.
    vm_scale = _pmd_two_coil_bank(xfmr, subtype, neutral_labels) ? sqrt(2 / 3) : 1.0
    if haskey(xfmr, "v_nom_from") && haskey(xfmr, "v_nom_to")
        pmd["vm_nom"] = [xfmr["v_nom_from"] * vm_scale / vscale, xfmr["v_nom_to"] * vm_scale / vscale]
    end
    haskey(xfmr, "s_rating") &&
        (pmd["sm_nom"] = [xfmr["s_rating"] / pscale, xfmr["s_rating"] / pscale])

    # BMOPF series impedances are Ω; PMD `rw`/`xsc` are per-unit on the
    # winding base. All multi-winding subtypes carry per-winding _from/_to
    # (has_r2/has_x2). A legacy single wye-side r_series/x_series (has_r1/
    # has_x1) on wye_delta/delta_wye is still inverted with an even split.
    # An absent field of one winding is 0 ohm, as in the engine.
    has_r2 = haskey(xfmr, "r_series_from") || haskey(xfmr, "r_series_to")
    has_x2 = haskey(xfmr, "x_series_from") || haskey(xfmr, "x_series_to")
    has_r1 = haskey(xfmr, "r_series")
    has_x1 = haskey(xfmr, "x_series")
    if has_r1 || has_x1 || has_r2 || has_x2
        if haskey(xfmr, "v_nom_from") && haskey(xfmr, "v_nom_to") &&
           haskey(xfmr, "s_rating") && Float64(xfmr["s_rating"]) > 0
            s = Float64(xfmr["s_rating"])
            if subtype in ("wye_delta", "delta_wye") && (has_r1 || has_x1)
                v_nom_wye = subtype == "wye_delta" ? Float64(xfmr["v_nom_from"]) :
                                                     Float64(xfmr["v_nom_to"])
                z_base = v_nom_wye^2 / s
                # inverse of from_pmd lumping: split the total evenly
                has_r1 && (pmd["rw"] = fill(Float64(xfmr["r_series"]) / z_base / 2, 2))
                has_x1 && (pmd["xsc"] = [Float64(xfmr["x_series"]) / z_base])
            else
                z_base_from = (Float64(xfmr["v_nom_from"]) * vm_scale)^2 / s
                z_base_to   = (Float64(xfmr["v_nom_to"]) * vm_scale)^2   / s
                has_r2 && (pmd["rw"] = [Float64(get(xfmr, "r_series_from", 0.0)) / z_base_from,
                                        Float64(get(xfmr, "r_series_to", 0.0))   / z_base_to])
                # inverse of the even split in from_pmd: pair total = sum of halves
                has_x2 && (pmd["xsc"] = [Float64(get(xfmr, "x_series_from", 0.0)) / z_base_from +
                                         Float64(get(xfmr, "x_series_to", 0.0))   / z_base_to])
            end
        else
            @warn "Transformer: cannot convert r_series/x_series (Ω) to PMD p.u. — " *
                  "missing v_nom or s_rating. Winding impedance omitted."
        end
    end

    # Core branch: the total admittance of the coils of winding 2 in S, on the voltage of
    # one coil. PMD has `noloadloss` and `cmag` there too, per unit of the rating;
    # an inductive branch has a negative susceptance and a positive `cmag`. A branch that
    # PMD's transformer cannot hold is a shunt by now (`_with_core_shunts`).
    if haskey(xfmr, "g_no_load") || haskey(xfmr, "b_no_load")
        v_coil = Float64(xfmr["v_nom_to"]) / _legacy_excitation_voltage_divisor(xfmr, subtype, neutral_labels)
        y_base = Float64(xfmr["s_rating"]) / v_coil^2
        b = Float64(get(xfmr, "b_no_load", 0.0))
        pmd["noloadloss"] = Float64(get(xfmr, "g_no_load", 0.0)) / y_base
        pmd["cmag"] = iszero(b) ? 0.0 : -b / y_base
    end

    # Fixed off-nominal tap: BMOPF `tap` multiplies the from-side ratio
    # (N_eff = (v_nom_from/v_nom_to)·tap) — PMD's per-winding tm_set carries
    # the same convention, so a fixed tap round-trips exactly.
    tap = get(xfmr, "tap", nothing)
    ncoil(conf, conn) = max(conf == "DELTA" ? length(conn) : length(conn) - 1, 1)
    coils = ncoil.(pmd["configuration"], pmd["connections"])
    if tap isa Number || !haskey(pmd, "tm_set")
        pmd["tm_set"] = [fill(tap isa Number ? Float64(tap) : 1.0, coils[1]), ones(coils[2])]
    end
    get!(pmd, "tm_fix", fill.(true, coils))
    # A unit that states no series impedance or core branch has none.
    get!(pmd, "rw", zeros(2))
    get!(pmd, "xsc", zeros(1))
    get!(pmd, "noloadloss", 0.0)
    get!(pmd, "cmag", 0.0)
    tr = get(xfmr, "tap_ratio", nothing)
    if tr !== nothing && !(tr isa Number && isapprox(Float64(tr), 1.0))
        @warn "to_pmd: regulator `tap_ratio` dropped — the $(subtype) subtype " *
              "is exported as a plain two-winding transformer at nominal ratio."
    end

    pmd["status"] = "ENABLED"
    pmd
end

# ---------------------------------------------------------------------------
# Shared utilities
# ---------------------------------------------------------------------------

"""
Reconstruct an n×n matrix from flat pattern keys, e.g. "R_series_1_1" → rs[1,1].
Returns `nothing` if no matching keys found.

For symmetric matrices stored in upper-triangular shorthand (only `i_j` with i≤j
present), the missing lower-triangle entry `i_j` is filled from `j_i` automatically.
Full storage always takes precedence: if both `i_j` and `j_i` are present, `i_j` is used.
"""
function _pattern_keys_to_matrix(d::Dict{String}, prefix::String)
    n = 0
    for k in keys(d)
        i, j, _ = _matrix_key_indices(k, prefix)
        n = max(n, i, j)
    end
    n == 0 && return nothing

    mat = zeros(n, n)
    stored = falses(n, n)
    for (k, v) in d
        i, j, canonical = _matrix_key_indices(k, prefix)
        (canonical && i > 0 && j > 0) || continue
        mat[i,j] = Float64(v)
        stored[i,j] = true
    end
    # BMOPF stores symmetric matrices upper-triangular only
    for i in 1:n, j in 1:n
        !stored[i,j] && stored[j,i] && (mat[i,j] = mat[j,i])
    end
    mat
end

# `(i, j, canonical)` of a matrix key "<prefix>i_j", or `(0, 0, false)` for any
# other key. An index with a leading zero ("01") is not canonical: it counts
# towards the matrix size, but its value is not read. This runs for every key
# of every line and linecode, so it reads the bytes without allocating.
function _matrix_key_indices(k::String, prefix::String)
    none = (0, 0, false)
    startswith(k, prefix) || return none
    i, p, canonical_i = _read_index(k, ncodeunits(prefix) + 1)
    (p == 0 || p > ncodeunits(k) || codeunit(k, p) != UInt8('_')) && return none
    j, p, canonical_j = _read_index(k, p + 1)
    p == ncodeunits(k) + 1 || return none
    # Only now is `k` known to be a matrix key: a long digit run in any other
    # key is not an error.
    (i < 0 || j < 0) && throw(OverflowError("matrix index out of range in key $(repr(k))"))
    (i, j, canonical_i && canonical_j)
end

# The decimal integer that starts at byte `start` of `k` (-1 if it does not fit
# an `Int`), the position after it (0 if there is no digit), and whether it has
# no leading zero.
function _read_index(k::String, start::Int)
    value = 0
    p = start
    while p <= ncodeunits(k) && UInt8('0') <= codeunit(k, p) <= UInt8('9')
        digit = Int(codeunit(k, p) - UInt8('0'))
        value = value < 0 || value > (typemax(Int) - digit) ÷ 10 ? -1 : 10 * value + digit
        p += 1
    end
    p == start && return (0, 0, false)
    (value, p, p == start + 1 || codeunit(k, start) != UInt8('0'))
end

"""
Merge any `_pmd` extra fields back into the PMD component dict. They are copied, since
the export is edited afterwards and must not change the caller's network.
"""
function _merge_pmd_extra(pmd::Dict{String,Any}, bmopf::Dict{String,Any})::Dict{String,Any}
    extra = get(bmopf, "_pmd", nothing)
    extra isa Dict || return pmd
    for (k, v) in extra
        pmd[k] = deepcopy(v)
    end
    pmd
end

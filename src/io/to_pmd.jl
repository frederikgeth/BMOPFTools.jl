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
- BMOPF `v_min`/`v_max`, one per phase → PMD `vm_lb`/`vm_ub`, one per terminal
- BMOPF load `model` → PMD `POWER`, `CURRENT`, `IMPEDANCE`, `ZIP` or
  `EXPONENTIAL`, with `v_nom` as `vm_nom`. An `ArgumentError` is thrown for a
  voltage-dependent load that one PMD load cannot represent: `v_nom` or ZIP
  fractions that differ between coils, or a negative exponent
- BMOPF transformer `r_neutral_*`, `x_neutral_*` → a PMD shunt at the winding's
  neutral terminal, or a grounded terminal when both are zero
- BMOPF transformer `v_nom_*` → PMD `vm_nom` unchanged: both are line-to-line
  for a three-phase winding, wye or delta

# Notes
- A `settings` dict is always included in the output. Its `vbases_default` holds
  the largest phase voltage magnitude of each voltage source, at the source bus.
- If the BMOPF net contains `_pmd` sub-dicts (carried through from a PMD
  ENGINEERING source), those fields are merged back into the PMD component.
"""
function to_pmd(net::Dict{String,Any};
                frequency::Union{Nothing,Real}=nothing, sbase::Real=1e6)::Dict{String,Any}
    net = _checked_limits(net)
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

    haskey(net, "bus") &&
        (eng["bus"] = Dict(id => _bus_to_pmd(b, terminal_int_map[id], vscale, id)
                           for (id, b) in net["bus"]))

    haskey(net, "line") &&
        (eng["line"] = Dict(id => _line_to_pmd(l, terminal_int_map, shunt_factor)
                            for (id, l) in net["line"]))

    haskey(net, "linecode") &&
        (eng["linecode"] = Dict(id => _linecode_to_pmd(lc, shunt_factor)
                                for (id, lc) in net["linecode"]))

    haskey(net, "voltage_source") &&
        (eng["voltage_source"] = Dict(id => _voltage_source_to_pmd(vs, terminal_int_map, vscale, id)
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
    _ground_winding_neutrals!(eng, net, terminal_int_map)

    # Capacitors are not mapped to PMD yet (they could become PMD shunts); skip
    # with a warning rather than emit a malformed element.
    for cid in keys(get(net, "capacitor", Dict()))
        @warn "to_pmd: skipping capacitor '$cid' — PMD capacitor mapping not implemented."
    end
    _warn_tables_not_exported(net)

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
grounded return get `neutral`. The OPF counts such a return as a phase, so an array
with an entry for it is accepted too; the entry has no effect at 0 V.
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

function _bus_to_pmd(b::Dict{String,Any}, ints::Dict{String,Int}, vscale::Real, id)::Dict{String,Any}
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

    pmd["status"] = "ENABLED"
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
                                  vscale::Real, id)::Dict{String,Any}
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

    haskey(sw, "i_max") && (pmd["cm_ub"] = sw["i_max"])
    pmd["status"] = "ENABLED"
    pmd
end

function _transformers_to_pmd(xfmr_dict::Dict{String,Any},
                                terminal_int_map::Dict,
                                vscale::Real, pscale::Real; net=Dict{String,Any}())::Dict{String,Any}
    result = Dict{String,Any}()
    for (subtype, subtypes_dict) in xfmr_dict
        subtypes_dict isa Dict || continue
        if subtype in WINDING_LIST_SUBTYPES
            # PowerModelsDistribution has no general n-winding transformer; skip
            # these rather than emit a malformed two-winding object.
            for id in keys(subtypes_dict)
                @warn "to_pmd: skipping n_winding transformer '$id' — " *
                      "PMD has no general n-winding transformer model."
            end
            continue
        end
        if subtype == "center_tap"
            # A split-phase transformer needs PMD's 3-winding representation;
            # a 2-winding WYE-WYE with a 3-terminal secondary is malformed.
            # Skip rather than emit an element PMD cannot interpret.
            for id in keys(subtypes_dict)
                @warn "to_pmd: skipping center_tap transformer '$id' — the " *
                      "split-phase (3-winding) PMD mapping is not implemented; " *
                      "exporting it as a 2-winding WYE-WYE would be malformed."
            end
            continue
        end
        for (id, xfmr) in subtypes_dict
            labels = _pmd_side_neutral_labels(net, xfmr, "to")
            pmd_xfmr = _transformer_to_pmd(xfmr, subtype, terminal_int_map, vscale, pscale; neutral_labels=labels)
            get!(pmd_xfmr, "source_id", "transformer.$id")
            result[id] = pmd_xfmr
        end
    end
    result
end

# A winding may end on the grounded return of a bus whose own neutral is another terminal.
_pmd_side_neutral_labels(net, xfmr, side) =
    union(_pmd_winding_neutral_labels(net, get(xfmr, "bus_$side", "")), (_GROUNDED_REFERENCE_LABEL,))

"""
    _ground_winding_neutrals!(eng, net, terminal_int_map)

Write the internal neutral grounding of the exported two-winding transformers
(`r/x_neutral_*`, OpenDSS `rneut`/`xneut`) as a shunt at the terminal where the
winding neutral sits, which is the branch that BMOPF has there. A zero impedance
grounds the terminal. The `rg` and `xg` of a PMD bus are not used for a finite one:
PMD 0.16 converts them to a shunt without a status, on which its solve stops.
"""
function _ground_winding_neutrals!(eng::Dict{String,Any}, net::Dict{String,Any}, terminal_int_map::Dict)
    for (subtype, units) in get(net, "transformer", Dict()), (id, xfmr) in (units isa Dict ? units : ())
        # These are not exported, with a warning of their own.
        (subtype == "center_tap" || subtype in WINDING_LIST_SUBTYPES) && continue
        for side in ("from", "to")
            fields = [k for k in ("r_neutral_$side", "x_neutral_$side") if haskey(xfmr, k)]
            isempty(fields) && continue
            labels = _pmd_side_neutral_labels(net, xfmr, side)
            tmap = get(xfmr, "terminal_map_$side", String[])
            k = subtype == "single_phase" ? _xfmr_return_pos(tmap, labels) : _neutral_pos(tmap, labels)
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
                               neutral_labels=Set(["n", "N", "4"]))::Dict{String,Any}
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

    # No-load branch: BMOPF g_no_load/b_no_load (S) → PMD noloadloss/cmag
    # (both dimensionless, relative to s_rating). Legacy g/b are the total
    # admittance across winding 2's coils, so use the TO coil voltage, not the
    # primary voltage base. A three-phase wye bank uses V_LL/√3; delta uses V_LL.
    has_g = haskey(xfmr, "g_no_load")
    has_b = haskey(xfmr, "b_no_load")
    # Regulator legacy shunts retain their separate FROM-winding convention.
    regulator = subtype in ("single_phase_autotransformer", "open_delta_regulator")
    voltage_key = regulator ? "v_nom_from" : "v_nom_to"
    if (has_g || has_b) &&
       haskey(xfmr, voltage_key) && haskey(xfmr, "s_rating") &&
       Float64(xfmr["s_rating"]) > 0
        vt    = Float64(xfmr[voltage_key])
        s     = Float64(xfmr["s_rating"])
        v_stamp = vt / _legacy_excitation_voltage_divisor(xfmr, subtype, neutral_labels)
        if regulator
            n_from_ph = count(t -> t != "n" && t != _GROUNDED_REFERENCE_LABEL, Vector{String}(get(xfmr, "terminal_map_from", String[])))
            v_stamp = n_from_ph >= 3 ? vt / sqrt(3) : vt
        end
        y_base = s / v_stamp^2
        G = has_g ? Float64(xfmr["g_no_load"]) : 0.0
        B = has_b ? Float64(xfmr["b_no_load"]) : 0.0
        pmd["noloadloss"] = G / y_base
        # cmag is the magnetizing susceptance only — matching from_dss's
        # recovery convention (g_no_load ← noloadloss, b_no_load ← cmag).
        # Including G here (the old sqrt(G²+B²)) double-counted the core loss
        # as magnetizing current after a DSS round trip, where B is 0.
        pmd["cmag"]       = abs(B) / y_base
    elseif has_g || has_b
        @warn "Transformer: cannot convert g_no_load/b_no_load to PMD — " *
              "missing $voltage_key or s_rating. No-load branch omitted."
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
    # Free-tap bounds and per-winding current limits have no faithful PMD
    # counterpart in this exporter — warn instead of dropping silently.
    for k in ("tap_min", "tap_max")
        haskey(xfmr, k) && @warn "to_pmd: transformer field `$k` dropped — " *
            "free-tap bounds are not mapped to PMD (tm_lb/tm_ub not emitted)."
    end
    for k in ("i_max_from", "i_max_to")
        haskey(xfmr, k) && @warn "to_pmd: transformer field `$k` dropped — " *
            "PMD has no per-winding current limit on the ENGINEERING transformer."
    end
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

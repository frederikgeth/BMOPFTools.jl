# result_tables.jl — tabular views of a power-flow or OPF result.
#
# Each function returns a column table: a NamedTuple of equal-length vectors.
# That is a Tables.jl table without a dependency on Tables.jl, so
# `DataFrame(bus_voltage_table(net, result))`, `CSV.write` and the other
# Tables.jl sinks accept it directly. Absent bounds and ratings are `missing`,
# never 0 or Inf, so "no limit declared" stays apart from "a limit of zero".
# Units are SI, as in the result dictionary.

const _TableFloat = Union{Float64,Missing}

_table_float(x) = x isa Real ? Float64(x) : missing
_table_at(v, k) = v isa AbstractVector && 1 <= k <= length(v) ? _table_float(v[k]) : missing

# A declared bound or rating: `missing` when absent or not finite, since the
# OPF treats a non-finite bound as no bound.
_table_limit(x) = (y = _table_float(x); y === missing || !isfinite(y) ? missing : y)
_table_limit_at(v, k) = v isa AbstractVector && 1 <= k <= length(v) ? _table_limit(v[k]) : missing

# Terminals whose voltage the OPF fixes, so that it applies no voltage bound
# to them: those a voltage source drives.
function _table_source_fixed(net)
    fixed = Set{Tuple{String,String}}()
    for (_, vs) in get(net, "voltage_source", Dict{String,Any}())
        vs isa AbstractDict || continue
        bus = get(vs, "bus", nothing)
        bus isa AbstractString || continue
        for t in get(vs, "terminal_map", String[])
            push!(fixed, (String(bus), string(t)))
        end
    end
    return fixed
end

# Terminal role of `t` on `bus` under the case's resolved conventions.
function _table_role(roles::TerminalRoles, bus, t::AbstractString)
    _is_grounded_reference(bus, t) && return "earth"
    t == _declared_bus_neutral(roles, bus) && return "neutral"
    t in roles.earth && return "earth"
    t in roles.neutral && return "neutral"
    return "phase"
end

function _table_result_section(result::AbstractDict, key::String; required::Bool=false)
    section = get(result, key, nothing)
    section isa AbstractDict && return section
    required && throw(ArgumentError("the result has no \"$key\" entry; pass a " *
                                    "result of solve_opf or solve_pf"))
    return Dict{String,Any}()
end

"""
    bus_voltage_table(net, result) -> NamedTuple of vectors

One row per bus terminal of a [`solve_opf`](@ref) or [`solve_pf`](@ref) result,
with the terminal's voltage and the bounds `net` declares for it. The return
value is a Tables.jl column table, so `DataFrame(bus_voltage_table(net, r))`
works when DataFrames is loaded.

Columns:
- `bus`, `terminal`, `role`: the role is `"phase"`, `"neutral"` or `"earth"`,
  from the case's terminal conventions;
- `vm` (V), `va` (rad): phase to ground, as in `result["bus"]`;
- `v_min`, `v_max` (V): the phase-to-ground bounds of a phase terminal; on a
  neutral row, `v_max` is the bus's `vn_max`;
- `vpn` (V): the phase-to-neutral magnitude of a phase terminal on a bus with a
  neutral, and `vpn_min`, `vpn_max` (V) its bounds;
- `margin` (V): the smallest distance from the row's `vm` or `vpn` to any of
  the bounds above that the OPF applies, negative when one is violated.

A bound that the case does not declare, or declares as non-finite, and a
quantity that does not apply to the row, are `missing`. Bounds are matched to
terminals as the OPF matches them: the per-phase arrays are indexed over the
bus's terminals other than its neutral and the earth labels, in declaration
order. A terminal that a voltage source drives, or that is perfectly grounded,
keeps its declared bounds in the table, but they do not enter `margin`, because the
OPF applies no bound to a voltage that is fixed. The phase-to-neutral bounds of a
grounded phase do enter it when the neutral is not grounded. Phase-to-phase, sequence and unbalance bounds are not
included; [`profile_solution`](@ref) checks all of them.

Rows are ordered by bus identifier and then by the bus's `terminal_names`.
Terminals that are absent from `result["bus"]` are skipped.
"""
function bus_voltage_table(net::Dict{String,Any}, result::AbstractDict)
    _reject_null_limit_arrays(net)
    roles = _terminal_roles(net)
    fixed = _table_source_fixed(net)
    grounded = _grounded_terminals(net, roles)
    res_bus = _table_result_section(result, "bus"; required=true)
    cols = (bus=String[], terminal=String[], role=String[], vm=_TableFloat[],
            va=_TableFloat[], v_min=_TableFloat[], v_max=_TableFloat[],
            vpn=_TableFloat[], vpn_min=_TableFloat[], vpn_max=_TableFloat[],
            margin=_TableFloat[])
    buses = get(net, "bus", Dict{String,Any}())
    for bid in sort!(collect(keys(buses)))
        bus = buses[bid]
        bus isa AbstractDict || continue
        rb = get(res_bus, bid, nothing)
        rb isa AbstractDict || continue
        names = [string(t) for t in get(bus, "terminal_names", String[])]
        role = Dict(t => _table_role(roles, bus, t) for t in names)
        neutral = _declared_bus_neutral(roles, bus)
        # The OPF's per-phase index: every terminal but the neutral and the
        # earth labels (ext/BMOPFOpfExt/bus.jl), whatever its role.
        phases = [t for t in names if t != neutral && !(t in roles.earth)]
        vn = neutral !== nothing && haskey(rb, neutral) ?
             complex(rb[neutral]["vr"], rb[neutral]["vi"]) : nothing
        for t in names
            r = get(rb, t, nothing)
            r isa AbstractDict || continue
            k = findfirst(==(t), phases)
            vm = _table_float(get(r, "vm", missing))
            if k === nothing
                v_min = missing
                v_max = t == neutral ? _table_limit(get(bus, "vn_max", missing)) : missing
                vpn = vpn_min = vpn_max = missing
            else
                v_min = _table_limit_at(get(bus, "v_min", nothing), k)
                v_max = _table_limit_at(get(bus, "v_max", nothing), k)
                vpn = vn === nothing ? missing : abs(complex(r["vr"], r["vi"]) - vn)
                vpn_min = vpn === missing ? missing : _table_limit_at(get(bus, "vpn_min", nothing), k)
                vpn_max = vpn === missing ? missing : _table_limit_at(get(bus, "vpn_max", nothing), k)
            end
            margin = missing
            source_set = (bid, t) in fixed && !((bid, t) in grounded)
            source_set || for (x, ref, lo, hi) in ((vm, nothing, v_min, v_max), (vpn, neutral, vpn_min, vpn_max))
                (x === missing || _held_by_grounding(grounded, bid, t, ref)) && continue
                lo === missing || (margin = margin === missing ? x - lo : min(margin, x - lo))
                hi === missing || (margin = margin === missing ? hi - x : min(margin, hi - x))
            end
            push!(cols.bus, bid); push!(cols.terminal, t); push!(cols.role, role[t])
            push!(cols.vm, vm); push!(cols.va, _table_float(get(r, "va", missing)))
            push!(cols.v_min, v_min); push!(cols.v_max, v_max); push!(cols.vpn, vpn)
            push!(cols.vpn_min, vpn_min); push!(cols.vpn_max, vpn_max)
            push!(cols.margin, margin)
        end
    end
    return cols
end

# Current rating of conductor `k` of a line: line override, then linecode.
function _table_line_i_max(net, line, k)
    v = get(line, "i_max", nothing)
    if v === nothing
        lc = get(get(net, "linecode", Dict{String,Any}()), get(line, "linecode", ""), nothing)
        v = lc isa AbstractDict ? get(lc, "i_max", nothing) : nothing
    end
    return _table_limit_at(v, k)
end

"""
    branch_current_table(net, result) -> NamedTuple of vectors

One row per conductor end of every line and switch in a [`solve_opf`](@ref) or
[`solve_pf`](@ref) result, with its current and declared current rating. The
return value is a Tables.jl column table.

Columns:
- `type` (`"line"` or `"switch"`), `id`, `terminal` (the from-side terminal
  name that keys the result), `side` (`"from"` or `"to"`);
- `cm` (A): the total current at that end, as in `result["line"]` (`cm_fr`,
  `cm_to`) and `result["switch"]` (`cm`, from side only, since a switch is
  lossless);
- `i_max` (A): the conductor's current rating, from the line's `i_max`, else
  its linecode's, else the switch's `i_max`;
- `loading`: `cm / i_max`, so 1.0 is at the rating.

A rating that the case does not declare is `missing`, and so is the loading.
Apparent-power ratings (`s_max`) are not included, and transformers are not
listed: their result is indexed by winding position, and
[`profile_solution`](@ref) reports their coil loading.

Rows are ordered by type, identifier, conductor and side.
"""
function branch_current_table(net::Dict{String,Any}, result::AbstractDict)
    cols = (type=String[], id=String[], terminal=String[], side=String[],
            cm=_TableFloat[], i_max=_TableFloat[], loading=_TableFloat[])
    function add!(type, id, t, side, cm, i_max)
        push!(cols.type, type); push!(cols.id, id); push!(cols.terminal, t)
        push!(cols.side, side); push!(cols.cm, cm); push!(cols.i_max, i_max)
        push!(cols.loading, cm === missing || i_max === missing || iszero(i_max) ?
              missing : cm / i_max)
    end
    res_line = _table_result_section(result, "line")
    lines = get(net, "line", Dict{String,Any}())
    for id in sort!(collect(keys(lines)))
        line = lines[id]
        rl = get(res_line, id, nothing)
        (line isa AbstractDict && rl isa AbstractDict) || continue
        for (k, t) in enumerate(string.(get(line, "terminal_map_from", String[])))
            r = get(rl, t, nothing)
            r isa AbstractDict || continue
            i_max = _table_line_i_max(net, line, k)
            add!("line", id, t, "from", _table_float(get(r, "cm_fr", missing)), i_max)
            add!("line", id, t, "to", _table_float(get(r, "cm_to", missing)), i_max)
        end
    end
    res_sw = _table_result_section(result, "switch")
    switches = get(net, "switch", Dict{String,Any}())
    for id in sort!(collect(keys(switches)))
        sw = switches[id]
        rs = get(res_sw, id, nothing)
        (sw isa AbstractDict && rs isa AbstractDict) || continue
        for (k, t) in enumerate(string.(get(sw, "terminal_map_from", String[])))
            r = get(rs, t, nothing)
            r isa AbstractDict || continue
            add!("switch", id, t, "from", _table_float(get(r, "cm", missing)),
                 _table_limit_at(get(sw, "i_max", nothing), k))
        end
    end
    return cols
end

"""
    device_power_table(net, result) -> NamedTuple of vectors

One row per coil of every load, generator and IBR (inverter-based resource) in
a [`solve_opf`](@ref) or [`solve_pf`](@ref) result. The return value is a
Tables.jl column table.

Columns:
- `type` (`"load"`, `"generator"` or `"ibr"`), `id`, `bus`, `terminal` (the
  key of the device's result entry; see the OPF result reference for how each
  device type is keyed);
- `p` (W), `q` (var): the device's power on that coil, in the device's own
  sign convention, which `convention` names: `"consumed"` for loads (`pd`,
  `qd`), `"produced"` for generators and IBRs (`pg`, `qg`).

Rows are ordered by type, identifier and terminal.
"""
function device_power_table(net::Dict{String,Any}, result::AbstractDict)
    cols = (type=String[], id=String[], bus=String[], terminal=String[],
            p=_TableFloat[], q=_TableFloat[], convention=String[])
    for (type, pk, qk, convention) in (("load", "pd", "qd", "consumed"),
                                       ("generator", "pg", "qg", "produced"),
                                       ("ibr", "pg", "qg", "produced"))
        section = _table_result_section(result, type)
        devices = get(net, type, Dict{String,Any}())
        for id in sort!(collect(keys(devices)))
            dev = devices[id]
            rd = get(section, id, nothing)
            (dev isa AbstractDict && rd isa AbstractDict) || continue
            for t in sort!([k for (k, v) in rd if v isa AbstractDict && haskey(v, pk)])
                push!(cols.type, type); push!(cols.id, id)
                push!(cols.bus, string(get(dev, "bus", ""))); push!(cols.terminal, t)
                push!(cols.p, _table_float(rd[t][pk])); push!(cols.q, _table_float(get(rd[t], qk, missing)))
                push!(cols.convention, convention)
            end
        end
    end
    return cols
end

# ── Plot-ready views ─────────────────────────────────────────────────────────
# The recipes that draw them are in the RecipesBase extension
# (`ext/BMOPFRecipesBaseExt.jl`). Without it, each view still holds a column
# table that any plotting package can use.

# Shortest declared-length distance (m) from the nearest voltage-source bus to
# every bus reachable over lines, closed switches and transformers. A line
# weighs its declared `length` (0 when absent); switches and transformer
# windings weigh nothing.
function _distance_from_sources(net::Dict{String,Any})
    adj = Dict{String,Vector{Tuple{String,Float64}}}()
    function link!(a, b, w)
        (a isa AbstractString && b isa AbstractString && a != b) || return
        push!(get!(adj, a, Tuple{String,Float64}[]), (b, w))
        push!(get!(adj, b, Tuple{String,Float64}[]), (a, w))
    end
    for (_, l) in get(net, "line", Dict{String,Any}())
        l isa AbstractDict || continue
        len = get(l, "length", nothing)
        link!(get(l, "bus_from", nothing), get(l, "bus_to", nothing),
              len isa Real && isfinite(len) && len >= 0 ? Float64(len) : 0.0)
    end
    for (_, sw) in get(net, "switch", Dict{String,Any}())
        sw isa AbstractDict || continue
        get(sw, "open_switch", false) === true && continue
        link!(get(sw, "bus_from", nothing), get(sw, "bus_to", nothing), 0.0)
    end
    xfmr = get(net, "transformer", Dict{String,Any}())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa AbstractDict || continue
        for (_, t) in sub
            t isa AbstractDict || continue
            if subtype in WINDING_LIST_SUBTYPES
                ws = _nw_windings(t)
                for j in 2:length(ws)
                    link!(ws[1].bus, ws[j].bus, 0.0)
                end
            else
                link!(get(t, "bus_from", nothing), get(t, "bus_to", nothing), 0.0)
            end
        end
    end
    dist = Dict{String,Float64}()
    frontier = Tuple{Float64,String}[]   # binary min-heap on distance
    for (_, vs) in get(net, "voltage_source", Dict{String,Any}())
        vs isa AbstractDict && get(vs, "bus", nothing) isa AbstractString &&
            _heap_push!(frontier, (0.0, String(vs["bus"])))
    end
    while !isempty(frontier)
        d, bus = _heap_pop!(frontier)
        haskey(dist, bus) && continue
        dist[bus] = d
        for (nb, w) in get(adj, bus, Tuple{String,Float64}[])
            haskey(dist, nb) || _heap_push!(frontier, (d + w, nb))
        end
    end
    return dist
end

# A minimal binary min-heap on a vector, so the search above stays
# O(E log E) without a DataStructures dependency.
function _heap_push!(h::Vector, x)
    push!(h, x)
    i = length(h)
    while i > 1
        p = i >> 1
        h[p] <= h[i] && break
        h[p], h[i] = h[i], h[p]
        i = p
    end
    return h
end

function _heap_pop!(h::Vector)
    top = h[1]
    last = pop!(h)
    isempty(h) && return top
    h[1] = last
    i, n = 1, length(h)
    while true
        l, r = 2i, 2i + 1
        m = i
        l <= n && h[l] < h[m] && (m = l)
        r <= n && h[r] < h[m] && (m = r)
        m == i && break
        h[i], h[m] = h[m], h[i]
        i = m
    end
    return top
end

"""
    VoltageProfile

The per-phase voltage profile of a result, as [`voltage_profile`](@ref)
returns it. `table` is a Tables.jl column table with one row per phase
terminal of every bus that has a distance from a source:

- `bus`, `terminal`;
- `distance` (m): the shortest sum of declared line lengths from a
  voltage-source bus, with switches and transformers counted as zero length;
- `v` (V): the phase-to-neutral magnitude on a bus with a neutral, else the
  phase-to-ground magnitude, as `basis` says (`"phase_to_neutral"` or
  `"phase_to_ground"`);
- `v_min`, `v_max` (V): the declared bounds on that same quantity (`vpn_min`,
  `vpn_max` or `v_min`, `v_max`), `missing` when absent.

With RecipesBase loaded (for example through Plots.jl), `plot(profile)` draws
`v` against `distance`, one series per terminal label, with the bounds as
markers.
"""
struct VoltageProfile
    table::NamedTuple
end

"""
    voltage_profile(net, result) -> VoltageProfile

The per-phase voltage profile of a [`solve_opf`](@ref) or [`solve_pf`](@ref)
result against electrical distance from the source, built from
[`bus_voltage_table`](@ref). See [`VoltageProfile`](@ref) for the columns.

The distance is the shortest path over declared line lengths, so on a meshed
network it is one of several possible distances, and lines whose impedance is
given as totals rather than per length contribute whatever `length` they
declare. Buses not connected to a voltage source are left out.
"""
function voltage_profile(net::Dict{String,Any}, result::AbstractDict)
    buses = bus_voltage_table(net, result)
    dist = _distance_from_sources(net)
    cols = (bus=String[], terminal=String[], distance=Float64[], v=_TableFloat[],
            v_min=_TableFloat[], v_max=_TableFloat[], basis=String[])
    for i in eachindex(buses.bus)
        buses.role[i] == "phase" || continue
        d = get(dist, buses.bus[i], nothing)
        d === nothing && continue
        pn = buses.vpn[i] !== missing
        push!(cols.bus, buses.bus[i]); push!(cols.terminal, buses.terminal[i])
        push!(cols.distance, d)
        push!(cols.v, pn ? buses.vpn[i] : buses.vm[i])
        push!(cols.v_min, pn ? buses.vpn_min[i] : buses.v_min[i])
        push!(cols.v_max, pn ? buses.vpn_max[i] : buses.v_max[i])
        push!(cols.basis, pn ? "phase_to_neutral" : "phase_to_ground")
    end
    return VoltageProfile(cols)
end

"""
    ConductorLoading

The current loading of rated conductor ends, as [`conductor_loading`](@ref)
returns it.

- `table`: the rows of [`branch_current_table`](@ref) that have a rating,
  sorted by `loading`, highest first;
- `unrated`: `"type id terminal"` labels of the conductors without a declared
  current rating, which are not in `table` and are not plotted.

With RecipesBase loaded, `plot(loading)` draws the sorted loadings as bars,
with a line at 1.0 (the rating). Up to 40 bars are labeled `id terminal side`;
past that, the bar order is the row order of `table`.
"""
struct ConductorLoading
    table::NamedTuple
    unrated::Vector{String}
end

"""
    conductor_loading(net, result) -> ConductorLoading

The current loading of every rated line and switch conductor end in a
[`solve_opf`](@ref) or [`solve_pf`](@ref) result, sorted highest first, plus
the list of conductors that have no rating. See [`ConductorLoading`](@ref).
"""
function conductor_loading(net::Dict{String,Any}, result::AbstractDict)
    t = branch_current_table(net, result)
    rated = [i for i in eachindex(t.loading) if t.loading[i] !== missing]
    sort!(rated; by=i -> t.loading[i], rev=true)
    table = NamedTuple{keys(t)}(Tuple(col[rated] for col in values(t)))
    unrated = unique(["$(t.type[i]) $(t.id[i]) $(t.terminal[i])"
                      for i in eachindex(t.loading) if t.loading[i] === missing])
    return ConductorLoading(table, unrated)
end

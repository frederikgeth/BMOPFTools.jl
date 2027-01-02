# io/to_dss.jl
#
# BMOPF → OpenDSS conversion via the PowerIO.jl package
# (eigenergy/PowerIO.jl, which binds the `powerio` Rust engine in-process).
#
# This is the inverse of `from_dss`: it hands a BMOPF network dict to PowerIO's
# DSS writer and returns the generated OpenDSS text. The goal at this stage is
# *valid* OpenDSS (parseable, solveable), not byte-for-byte or power-flow
# validated fidelity — PowerIO's fidelity-loss warnings are surfaced so callers
# can see what the DSS writer had to assume or could not represent.

"""
    to_dss(net::Dict{String,Any}; name=nothing, allow_unverified_ratings=false) -> (dss_text, warnings)

Convert a BMOPF network dict to OpenDSS text using
[PowerIO.jl](https://github.com/eigenergy/PowerIO.jl), returning the generated
DSS string and a vector of fidelity-loss warnings.

The dict is serialized to BMOPF JSON (via [`write_bmopf`](@ref)) and handed to
PowerIO's DSS writer. Every element uses one node number per terminal: phases a, b and
c are nodes `.1`, `.2` and `.3`, on a lateral too, the neutral of a bus is `.4`, and a
perfectly grounded terminal is `.0`. The phase of a terminal with another name is taken
from the order of the source and the lines that join it; `W.EXPORT.DSS_NODE_ASSIGNED`
lists the terminals for which neither shows it. Merged polyphase sources are re-expanded
as needed by the writer. The neutral of a voltage-source bus is written as node `.0` too,
whether or not the bus lists it as perfectly grounded, because the solvers hold it at 0 V.

A regulator (`single_phase_autotransformer`, `open_delta_regulator`) has no rated voltage,
which OpenDSS needs. It gets the nominal voltage that the case gives its coils. Where the
case does not determine one, the export is refused with
`W.EXPORT.DSS_VOLTAGE_UNDETERMINED`; a regulator that no source feeds is only reported.
The conductor that a regulator carries straight through (the neutral, or the common phase)
is written as a line of 0.1 mΩ, `link_<id>`, because the windings of an OpenDSS transformer
are isolated. It is left out where both ends are perfectly grounded or the case already has
such a conductor.

`i_max` is written as the OpenDSS normal rating `normamps`. An emergency rating
recorded by [`from_dss`](@ref) is written back as `emergamps` if the line still
has the normal rating it was imported with; otherwise OpenDSS uses its default.
OpenDSS has one rating per line, so of an `i_max` that differs between conductors
only the first entry is written. A smaller neutral loses its limit in the deck,
and the export is refused unless `allow_unverified_ratings=true`.

This is the inverse of [`from_dss`](@ref). It produces valid OpenDSS but does
not (yet) guarantee that a `from_dss → to_dss` round trip reproduces the
original file byte-for-byte or that the regenerated network solves identically
in OpenDSS — inspect `warnings` for anything the writer could not represent.

# Arguments
- `net`: a BMOPF network dict (as returned by `from_dss` or `parse_bmopf`).
- `name`: optional network name to write instead of `net["name"]`. The input
  dict is not mutated.
- `findings`: optional `Vector{Finding}` to append the writer's findings to,
  carrying powerio's own diagnostic code and severity. The returned warnings
  are the same list as the `CODE: message` lines it renders as. The package
  admission Finding includes an `indeterminate` status and changed declarations.
- `allow_unverified_ratings`: opt in to power-flow verification exports when the
  conservative identity-correspondence check cannot establish rating retention.
  Default `false`. Equivalent circuits, dynamic controls,
  DC networks, and failed re-imports require opt-in. A successful declaration
  check does not certify electrical equivalence or OPF feasible sets.

# Conversion warnings
PowerIO diagnostics and the package's `W.EXPORT.DSS_RATING_UNVERIFIED` warning
are returned as the second element. Opting in does not establish preservation.
PowerIO 0.11.9 and earlier introduced 600 A limits on unrated equivalent-circuit
branches ([powerio#762](https://github.com/eigenergy/powerio/issues/762), repaired
in 0.11.10). Equivalent circuits still change component correspondence, so keep
BMOPF JSON authoritative for OPF and Tellegen; opted-in DSS exports are for
independent power-flow verification, with the returned fidelity warnings inspected.

# Errors
- `ArgumentError` with `W.EXPORT.DSS_RATING_UNVERIFIED` unless the static AC
  re-import retains component/terminal correspondence and declared bounds/ratings,
  or the caller explicitly opts in. File exports refuse before touching `path`.
- `ArgumentError` with `W.EXPORT.DSS_VOLTAGE_UNDETERMINED` if the case does not determine
  the rated voltage of a regulator that a source feeds. `allow_unverified_ratings` does not
  lift it.
- `ErrorException` if PowerIO produces no DSS output (writer failure).

# Example
```julia
net = from_dss("test/data/pf_comparison/pf_3ph_line.dss")
dss_text, warnings = to_dss(net; allow_unverified_ratings=true)
isempty(warnings) || @warn "DSS writer fidelity losses" warnings
```
"""
function to_dss(net::Dict{String,Any};
                name::Union{AbstractString,Nothing}=nothing,
                findings::Union{Vector{Finding},Nothing}=nothing,
                allow_unverified_ratings::Bool=false
                )::Tuple{String,Vector{String}}

    # Serialize to BMOPF JSON without mutating the caller's dict. write_bmopf
    # persists tool provenance and retains optional bus coordinate extensions.
    src = net
    if !isnothing(name)
        src = copy(net)          # shallow copy: we only replace the top-level name
        src["name"] = name
    end
    # Like the solvers, hold the neutral of a source bus at earth.
    src = _ground_source_neutrals(_materialize_inline_lines_for_export(src))
    # One number per terminal for every element (dss_nodes.jl).
    nodes = _dss_node_map(src)
    src = _neutral_last(src, nodes)

    # PowerIO copies a draft constant power factor to OpenDSS unchanged, but the
    # two have opposite signs (see `_reverse_power_factor_sign`).
    emitted = src
    if get(src, "control_profile", nothing) isa AbstractDict
        emitted = copy(src)
        emitted["control_profile"], _ = _reverse_power_factor_sign(src["control_profile"])
    end

    # The nominal of a source bus goes into `basekv` and `pu` of its Vsource.
    nominals = _export_source_nominals(src)
    if !isempty(nominals.buses)
        emitted === src && (emitted = copy(src))
        emitted["bus"] = Dict{String,Any}(id => id in nominals.buses ?
            filter(field -> first(field) != "v_declared", bus) : bus for (id, bus) in src["bus"])
    end

    # Regulators have no rated voltage of their own (dss_regulator_voltages.jl).
    regulators = _dss_regulator_voltages(src, nodes)
    # Nor does a deck join their two sides (dss_regulator_links.jl).
    links = _dss_regulator_links(src)
    undetermined = _dss_regulator_voltage_finding(regulators.undecided)
    if undetermined !== nothing && any(_dss_rating_matters, regulators.undecided)
        findings === nothing || push!(findings, undetermined)
        throw(ArgumentError(undetermined.code * ": " * undetermined.message))
    end

    io = IOBuffer()
    write_bmopf(_state_dss_bands!(_with_dss_nodes(_with_dss_links(emitted, links.bonds), nodes), regulators.bands), io)
    json = String(take!(io))

    # PowerIO reads the BMOPF JSON and writes OpenDSS text, reporting every
    # fidelity loss its writer had to make.
    module_ = PowerIO.parse(IOBuffer(json); format="bmopf", name="network.bmopf.json")
    emission = PowerIO.emit(module_, "dss")
    dss_text = _write_dss_neutral_connections(_restore_dss_export_fidelity(
        _write_dss_source_nominals(_write_dss_normal_ratings(emission.text), nominals.pairs), src), nodes)
    # `write_bmopf` writes this package's draft dialect, which PowerIO 0.12 reads
    # through its legacy-draft path and flags once with READ.BMOPF.SCHEMA_LEGACY.
    # Every export carries it by construction and it names no fidelity loss, so
    # it is not reported; the OpenDSS cross-checks verify the legacy read.
    # Nor is the loss of a voltage band that was only stated to PowerIO above.
    diagnostics = filter(d -> d.code != "READ.BMOPF.SCHEMA_LEGACY" && !_is_stated_band(d, regulators.bands, src),
                         vcat(module_.diagnostics, emission.diagnostics))
    warnings_list = _powerio_diagnostic_line.(diagnostics)

    if isempty(dss_text)
        throw(ErrorException("PowerIO produced no DSS output"))
    end

    # The export direction reads component ids straight out of the caller's
    # dict, so unlike `from_dss` there is no case folding to mirror here.
    findings === nothing ||
        append!(findings, powerio_findings(_powerio_diagnostic_records(diagnostics)))

    for f in (_dss_node_finding(nodes), undetermined, _dss_regulator_link_finding(links.omitted))
        f === nothing && continue
        findings === nothing || push!(findings, f)
        push!(warnings_list, f.code * ": " * f.message)
    end

    # Compare declarations only under identity component correspondence, and the
    # terminal correspondence of the node numbers written above. Equivalent circuits
    # need an explicit recovery map; never infer one from ids or voltages.
    # PSK-000007: terminal behavior does not certify decision limits.
    evidence = _dss_rating_evidence(src, dss_text, nodes)
    if evidence["status"] != "passed"
        message = "DSS rating preservation is unverified; use " *
            "allow_unverified_ratings=true only for power-flow verification. " *
            "Keep BMOPF JSON authoritative for OPF and Tellegen (powerio#762)."
        f = Finding(WARNING, "W.EXPORT.DSS_RATING_UNVERIFIED", :provenance,
                    :network, nothing, message, evidence)
        findings === nothing || push!(findings, f)
        allow_unverified_ratings || throw(ArgumentError(f.code * ": " * message))
        push!(warnings_list, f.code * ": " * message)
    end
    dss_text, collect(String, warnings_list)
end

"""
    to_dss(net::Dict{String,Any}, path::AbstractString; name=nothing, allow_unverified_ratings=false) -> warnings

Convert a BMOPF network dict to OpenDSS and write the result to `path`,
returning the vector of fidelity-loss warnings (see the two-argument
[`to_dss`](@ref) for details).

# Example
```julia
net = from_dss(joinpath(pkgdir(BMOPFTools), "test", "data", "pf_comparison", "pf_1ph_line.dss"))
warnings = to_dss(net, "roundtrip/Master.dss"; allow_unverified_ratings=true)
```
"""
function to_dss(net::Dict{String,Any}, path::AbstractString;
                name::Union{AbstractString,Nothing}=nothing,
                findings::Union{Vector{Finding},Nothing}=nothing,
                allow_unverified_ratings::Bool=false)::Vector{String}
    dss_text, warnings_list = to_dss(net; name=name, findings=findings,
                                     allow_unverified_ratings=allow_unverified_ratings)
    mkpath(dirname(abspath(path)))
    open(path, "w") do io
        write(io, dss_text)
    end
    warnings_list
end

"""
    _ground_source_neutrals(net) -> net

Add the terminals that the solvers hold at 0 V because a voltage source is on their bus
([`_source_neutral_terminals`](@ref)) to `perfectly_grounded_terminals`, on a copy. A deck
has no such rule: without the entry, the neutral has no connection to earth there. A
terminal that a source sets to another voltage is left as it is; the solvers refuse that
case. `net` itself is returned when nothing is added.
"""
function _ground_source_neutrals(net::Dict{String,Any})
    roles, buses = _terminal_roles(net), _table(net, "bus")
    live = Set{Tuple{String,String}}()
    for source in _records(_table(net, "voltage_source"))
        bus, labels = string(get(source, "bus", "")), _labels(get(source, "terminal_map", nothing))
        volts = get(source, "v_magnitude", nothing)
        volts isa AbstractVector || continue    # reported later, as is an entry that is no number
        foreach((t, v) -> v isa Real && !iszero(v) && push!(live, (bus, t)), labels, volts)
    end
    added = Dict{String,Any}()
    for id in Set(string(get(source, "bus", "")) for source in _records(_table(net, "voltage_source")))
        bus = get(buses, id, nothing)
        bus isa AbstractDict || continue
        listed = _labels(get(bus, "perfectly_grounded_terminals", nothing))
        more = filter(t -> !(t in listed) && !((id, t) in live), _source_neutral_terminals(roles, bus))
        isempty(more) || (added[id] = merge(bus, Dict{String,Any}("perfectly_grounded_terminals" => vcat(listed, more))))
    end
    return isempty(added) ? net : merge(net, Dict{String,Any}("bus" => merge(buses, added)))
end

"""
Rewrite lines carrying inline ABSOLUTE impedance matrices (Ω, S) into an
equivalent linecode-referencing form for exporters that only know the
per-length convention (PowerIO's DSS writer): a synthetic per-meter linecode
holding the section totals with `length = 1.0`. Numerically lossless — the
1 m length carries the totals exactly; the descriptive BMOPF `length` (if
any) is dropped from the export because it would rescale the impedance.
Returns the input unchanged when no inline lines are present.
"""
function _materialize_inline_lines_for_export(net::Dict{String,Any})::Dict{String,Any}
    any(l isa Dict && _line_has_inline_z(l)
        for (_, l) in get(net, "line", Dict())) || return net

    out = deepcopy(net)
    linecodes = get!(out, "linecode", Dict{String,Any}())
    matrix_key = r"^(R_series|X_series|G_from|G_to|B_from|B_to)_\d+_\d+$"
    for (lid, l) in get(out, "line", Dict())
        l isa Dict && _line_has_inline_z(l) || continue
        lcid = "_inline_$(lid)"
        lc = Dict{String,Any}(k => v for (k, v) in l
                              if match(matrix_key, k) !== nothing)
        haskey(l, "i_max") && (lc["i_max"] = l["i_max"])
        linecodes[lcid] = lc
        for k in collect(keys(l))
            match(matrix_key, k) === nothing || delete!(l, k)
        end
        l["linecode"] = lcid
        l["length"]   = 1.0
    end
    out
end

# The buses with a voltage source that declare a nominal, and the pairs
# `(set-point, nominal)` of all source terminals. The nominal is the resolved one
# (`source_nominal.jl`), declared or not: `basekv` is read back as declared, so any
# other value would change the levels and bounds of the case.
function _export_source_nominals(net)
    buses, pairs = Set{String}(), Tuple{Float64,Float64}[]
    for s in _source_nominals(net)
        _declared_nominal(net, s.bus) === nothing || push!(buses, s.bus)
        iszero(s.nominal) && continue
        for v in abs.(Float64.(net["voltage_source"][s.source]["v_magnitude"]))
            iszero(v) || push!(pairs, (v, s.nominal))
        end
    end
    (; buses, pairs)
end

# PowerIO writes the set-point of a source as `basekv` with `pu=1`: one
# three-phase `Vsource`, or one per terminal. Read back, that would declare the
# set-point as the nominal. Write the nominal as `basekv` and the set-point as `pu`
# of it. The writer may fold or rename the bus, so a `Vsource` is recognized by its
# set-point; one that sources of different nominals share is left as it is.
#
# OpenDSS turns `mvasc3` and `mvasc1` into ohms with `basekv`^2, so they are scaled
# with it. `z1` and `r1` are ohms. A `Vsource` that states its impedance in neither
# way is left as it is: its ohms would change with `basekv`.
function _write_dss_source_nominals(text, pairs)
    all(((v, nominal),) -> v == nominal, pairs) && return text
    pattern = r"^(New (?:Circuit|Vsource)\.\S+ phases=([13]) .*?)basekv=(\S+) pu=1(?=\s)(.*)$"mi
    replace(text, pattern => function (line)
        m = match(pattern, line)
        per_phase = 1000 / (m[2] == "3" ? sqrt(3) : 1.0)
        setpoint = parse(Float64, m[3]) * per_phase
        nominals = unique(nominal for (v, nominal) in pairs if isapprox(v, setpoint))
        length(nominals) == 1 && !isapprox(setpoint, only(nominals)) || return String(line)
        occursin(r"\s(mvasc3|z1|r1)="i, m[4]) || return String(line)
        nominal = only(nominals)
        rest = replace(m[4], r"(?<=\s)(mvasc[13])=(\S+)"i => function (field)
            name, value = split(field, '=')
            "$name=$(parse(Float64, value) * (nominal / setpoint)^2)"
        end)
        "$(m[1])basekv=$(nominal / per_phase) pu=$(setpoint / nominal)$rest"
    end)
end

# PowerIO 0.11.1 drops exponential parameters and writes multi-winding %R
# using individual ratings. Explicit DSS edits preserve the source quantities
# restored on intake (#333/#356); caller data and PMD export are untouched.
function _restore_dss_export_fidelity(text, net)
    commands = String[]
    object_name(kind,id) = begin
        any(c -> c in ('"','\n','\r'), string(id)) && throw(ArgumentError(
            "DSS fidelity edit cannot safely quote component identifier $id"))
        "\"$kind.$id\""
    end
    for (id,load) in get(net,"load",Dict())
        get(load,"model","") == "exponential" || continue
        function exponent(field)
            v=get(load,field,[0.0]); v=v isa AbstractVector ? v : [v]
            !isempty(v) && all(x -> x isa Real && isfinite(x) && x==first(v),v) ||
                throw(ArgumentError("DSS load $id requires one finite $field shared by its phases"))
            Float64(first(v))
        end
        push!(commands,"Edit $(object_name("Load",id)) model=4 CVRwatts=$(exponent("gamma_p")) CVRvars=$(exponent("gamma_q"))")
    end
    for (id,t) in get(get(net,"transformer",Dict()),"n_winding",Dict())
        windings=get(t,"windings",[]); isempty(windings) && continue
        base=get(first(windings),"s_rating",get(t,"s_rating",nothing))
        base isa Real && isfinite(base) && base>0 || continue
        # BMOPF n-winding v_nom is already the physical COIL voltage.
        for (k,w) in enumerate(windings)
            own=get(w,"s_rating",base)
            own==base && continue
            voltage=get(w,"v_nom",nothing); resistance=get(w,"r_winding",nothing)
            tm=get(w,"terminal_map",String[])
            phases=length(_phase_positions(tm,_neutral_labels(net)))
            phases in (1,3) && voltage isa Real && voltage>0 && resistance isa Real ||
                throw(ArgumentError("DSS transformer $id winding $k has no supported resistance base"))
            percent=100*resistance*base/(phases*voltage^2)
            isfinite(percent) && percent>=0 || throw(ArgumentError("Invalid DSS winding resistance"))
            push!(commands,"Edit $(object_name("Transformer",id)) wdg=$k %r=$percent")
        end
    end
    for (id,t) in get(get(net,"transformer",Dict()),"center_tap",Dict())
        # PowerIO writes the leg-1 arm for both half-windings. Restore winding 3
        # from the star arms: x_jk = x_j + x_k and %r_k, in percent on the
        # winding-1 power base, the inverse of the from_dss leg recovery.
        any(k -> haskey(t,k), ("r_series_to_2","x_series_to_2")) || continue
        z1 = _xfmr_series_ohms(t,"from")
        z2, z3 = _center_tap_leg_ohms(t)
        z3 == z2 && continue
        base=get(t,"s_rating",nothing); vf=get(t,"v_nom_from",nothing); vt=get(t,"v_nom_to",nothing)
        all(v -> v isa Real && isfinite(v) && v>0, (base,vf,vt)) || throw(ArgumentError(
            "DSS center_tap $id with unequal legs needs positive s_rating and nominal voltages"))
        pct(z,v) = 100*z*base/v^2
        p1, p2, p3 = pct(z1,vf), pct(z2,vt), pct(z3,vt)
        push!(commands,"Edit $(object_name("Transformer",id)) wdg=3 %r=$(real(p3)) " *
              "xht=$(imag(p1)+imag(p3)) xlt=$(imag(p2)+imag(p3))")
    end
    for (id, emergamps) in _dss_emergency_rating_edits(net)
        push!(commands, "Edit $(object_name("Line", id)) emergamps=$emergamps")
    end
    isempty(commands) && return text
    # PowerIO's emitted deck ends in Solve. Insert before it so no stale-law
    # power flow is needed to obtain the corrected deck's solution.
    pattern=r"(?im)^solve\s*$"
    occursin(pattern,text) || throw(ArgumentError("DSS writer omitted its final Solve command"))
    replace(text,pattern=>join(commands,"\n")*"\nSolve")
end

_is_zero_shunt(shunt) = shunt isa AbstractDict &&
    all(v -> v isa Real && iszero(v), (v for (k, v) in shunt if occursin(r"^[GB]_\d+_\d+$", k)))

# This deliberately narrow declaration check makes no electrical-equivalence or
# OPF-feasibility claim. Added/deleted/relabeled components or terminals are
# indeterminate, even when their power-flow equivalent circuit is understood.
# Compare all declared bounds/ratings recursively, including winding ratings;
# resolve linecode i_max on the source before comparing with emitted line limits.
function _dss_rating_signature(net)
    signature = Dict{String,Any}()
    correspondence = Set(["bus", "bus_from", "bus_to", "terminal_map",
        "terminal_map_from", "terminal_map_to", "terminal_names", "neutral_terminal",
        "perfectly_grounded_terminals", "configuration", "windings", "open_switch"])
    function project(x)
        x isa AbstractVector && return project.(x)
        x isa AbstractDict || return x
        Dict{String,Any}(k => project(v) for (k,v) in x if
            (k in correspondence || occursin(r"(^|_)(min|max|rating|limits)($|_)", k)) &&
            # A materialized "no neutral" marker is not a declaration.
            !(k == "neutral_terminal" && v === nothing))
    end
    for kind in (COMPONENT_COLLECTIONS..., "transformer")
        collection = get(net, kind, Dict())
        if kind == "transformer"
            signature[kind] = Dict(st => Dict(id => project(c) for (id,c) in bank)
                                   for (st,bank) in collection if !isempty(bank))
        else
            # A shunt without admittance carries no current and no rating, and the writer
            # leaves it out: the core of a transformer without no-load data is one.
            signature[kind] = Dict(id => project(c) for (id,c) in collection if
                !(kind == "shunt" && _is_zero_shunt(c)))
        end
    end
    for (id,line) in get(net, "line", Dict())
        code = get(get(net, "linecode", Dict()), get(line, "linecode", ""), Dict())
        # Line-local limits override the code, matching the solver convention.
        for field in ("i_max", "s_max")
            value = get(line, field, nothing)
            value === nothing && (value = get(code, field, nothing))
            value === nothing || (signature["line"][id][field] = deepcopy(value))
        end
    end
    signature
end

# The limits of a bus with one entry per phase, and with one per pair of phases.
const _BUS_PHASE_LIMITS = ("v_min", "v_max", "vpn_min", "vpn_max")
const _BUS_PAIR_LIMITS = ("vpp_min", "vpp_max")

# State the terminals and limits of every bus in `signature` by terminal. The order in
# which a bus lists its terminals says only which entry of a limit is whose. The map of a
# component is not touched: its order assigns conductors, polarity and matrix entries.
# `roles` and `neutrals` are those of the exported case for both networks.
function _key_bus_limits_by_terminal!(signature, net, roles, neutrals)
    for (id, bus) in get(net, "bus", Dict())
        bus isa AbstractDict || continue
        stated = signature["bus"][id]
        listed = get(bus, "terminal_names", nothing)
        listed isa AbstractVector && allunique(listed) || continue
        phases = _bus_phase_terminals(roles, bus, get(neutrals, id, nothing))
        pairs = [join(sort([phases[i], phases[j]]), "-")
                 for i in eachindex(phases) for j in i+1:length(phases)]
        for (fields, owners) in ((_BUS_PHASE_LIMITS, phases), (_BUS_PAIR_LIMITS, pairs)), field in fields
            limit = get(stated, field, nothing)
            limit isa AbstractVector || continue
            # An array of another length has no owner for each entry, so its meaning
            # depends on the listed order, which then stays part of the comparison.
            stated[field] = length(limit) == length(owners) ? Dict{String,Any}(zip(owners, limit)) :
                Dict{String,Any}("terminal_names" => listed, "entries" => limit)
        end
        for field in ("terminal_names", "perfectly_grounded_terminals")
            get(stated, field, nothing) isa AbstractVector && (stated[field] = sort(string.(stated[field])))
        end
    end
    signature
end

# The declarations of `net` that `target`, with the same labels, does not repeat.
function _dss_rating_changes(net, target)
    before, after = _dss_rating_signature(net), _dss_rating_signature(target)
    # `from_dss` states the neutral of every bus; the exported case may leave it to the
    # roles of its labels.
    roles = _terminal_roles(net)
    neutrals = Dict(id => _declared_bus_neutral(roles, bus) for (id, bus) in get(net, "bus", Dict()))
    for (id, neutral) in neutrals
        neutral === nothing || (before["bus"][id]["neutral_terminal"] = neutral)
    end
    _key_bus_limits_by_terminal!(before, net, roles, neutrals)
    _key_bus_limits_by_terminal!(after, target, roles, neutrals)
    changes = Dict{String,Any}[]
    function compare(a, b, path)
        if a isa AbstractDict && b isa AbstractDict
            for key in sort!(collect(union(keys(a), keys(b))))
                child = isempty(path) ? key : path * "." * key
                if !haskey(a,key) || !haskey(b,key)
                    push!(changes, Dict("path"=>child, "before"=>get(a,key,nothing),
                                        "after"=>get(b,key,nothing)))
                else
                    compare(a[key], b[key], child)
                end
            end
        elseif !isequal(a,b)
            push!(changes, Dict("path"=>path, "before"=>a, "after"=>b))
        end
    end
    compare(before, after, "")
    changes
end

function _dss_rating_evidence(net, text, nodes=_dss_node_map(net))
    detail = Dict{String,Any}(
        "status" => "indeterminate", "knowledge_ids" => ["PSK-000007"],
        "domain" => "identity component and terminal correspondence; declared bounds and effective line current ratings",
        "upstream_issue" => "https://github.com/eigenergy/powerio/issues/762",
        "powerio_version" => string(pkgversion(PowerIO)),
        "unassessed_dimensions" => ["electrical_equivalence", "opf_feasible_set", "objectives"])
    # Dynamic controls/DC paths are outside this static AC declaration domain.
    unsupported = [k for k in ("control_profile", "time_series", "dc_bus", "dc_branch",
        "dc_grounding", "dc_load", "dc_source") if !isempty(get(net,k,Dict()))]
    if !isempty(unsupported)
        detail["reason"] = "outside_static_ac_domain"
        detail["unsupported_collections"] = unsupported
        return detail
    end
    target = try
        mktempdir() do dir
            path = joinpath(dir, "rating-check.dss")
            write(path, text)
            # Admission evidence is returned below; avoid a second, noisy copy of
            # the re-import's console diagnostics during every export.
            with_logger(NullLogger()) do
                _restore_dss_labels!(from_dss(path), nodes)
            end
        end
    catch err
        err isa InterruptException && rethrow()
        detail["reason"] = "reimport_failed"
        detail["error_type"] = string(typeof(err))
        return detail
    end
    changes = _dss_rating_changes(net, target)
    detail["changes"] = changes
    detail["reason"] = isempty(changes) ? "identical_rating_declarations" : "declarations_or_correspondence_changed"
    detail["status"] = isempty(changes) ? "passed" : "indeterminate"
    detail
end

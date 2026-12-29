# validation/integrity.jl
#
# Structural integrity and degeneracy checks, motivated by the pitfalls in
# Geth et al., "Considerations and design goals for unbalanced optimal power
# flow benchmarks", EPSR 235 (2024) 110646:
#   §5.1.1 small nonzero impedances  → low-impedance line detection
#   §5.1.2 padding is inefficient    → zero row/col + dimension consistency
#   §5.1.4 Kron tracking             → wye loads without a neutral
#   §5.1.5 deficient datasets        → voltage reference per galvanic island
#   §3     symmetry/degeneracy       → identical generator costs
# plus referential integrity (dangling bus/linecode/terminal references).
# The voltage-reference evidence lives in validation/voltage_reference.jl.

"""
    integrity_check(net, findings) -> Dict{String,Any}

Structural integrity checks:

- **Referential integrity**: every `bus`/`bus_from`/`bus_to` exists; every
  line's `linecode` exists; every terminal-map entry is a terminal of the
  referenced bus (this also enforces that nodal elements never connect
  directly to ground).
- **Dimension consistency**: line terminal-map arity vs linecode matrix
  size; `i_max` vector length vs conductor count; load setpoint length vs
  configuration; source `v_magnitude`/`v_angle` lengths vs terminal map.
- **Padded matrices**: all-zero row/column pairs in linecode impedances.
- **Galvanic islands**: transformer windings are galvanic separations; each
  island needs a voltage reference (source, perfect grounding, or a
  grounding shunt) or its voltages are defined only up to a shift.
- **Wye without neutral**: wye-configured loads/generators at buses with no
  identifiable neutral imply an undeclared ground return.
- **Low-impedance lines**: lines far below the network's typical series
  impedance — model them as (lossless) switches instead.
- **Generator cost symmetry**: identical cost vectors create dispatch
  degeneracy (any split between them is optimal).
"""
function integrity_check(net::Dict{String,Any},
                          findings::Vector{Finding};
                          config::AbstractDict=_DEFAULT_CONFIG)::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> integrity_check(net, findings; config=config))
    net = _null_to_no_limit(net)
    icfg = _config_check_numbers(_config_section(config, "integrity"), "integrity";
        counts=("low_impedance_min_lines",), nonnegative=("low_impedance_rel_median",))
    result = Dict{String,Any}()
    buses = get(net, "bus", Dict())
    busset = Set(keys(buses))
    n_ref_issues = 0

    check_bus_ref(comp_type, id, bus) = begin
        if !(bus in busset)
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.UNKNOWN_BUS", :integrity,
                Symbol(comp_type), id,
                "$comp_type '$id' references unknown bus '$bus'.",
                Dict{String,Any}("bus" => bus)))
            return false
        end
        true
    end

    check_tmap(comp_type, id, bus, tm; field="terminal_map") = begin
        _index_strings(tm) || return
        b = get(buses,bus,nothing)
        b isa AbstractDict || return
        names = get(b,"terminal_names",nothing)
        # Schema/indexing evidence owns malformed terminal declarations. A
        # reference cannot be declared missing when the target set is unknown.
        _index_strings(names) || return
        declared = Set(names)
        bad = [t for t in tm if !(t in declared)]
        if !isempty(bad)
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.UNKNOWN_TERMINAL", :integrity,
                Symbol(comp_type), id,
                "$comp_type '$id' $field references terminal(s) " *
                "$(bad) not defined at bus '$bus'.",
                Dict{String,Any}("bus" => bus, "terminals" => bad, "field" => field)))
        end
    end

    # Shared raw endpoint traversal retains original winding indices and handles
    # malformed maps without invoking numeric transformer conversion helpers.
    n_ref_issues += _check_connection_references!(net, findings)

    # Grounding references are bus-terminal references too. Keep their errors
    # under the integrity owner rather than duplicating them as role warnings.
    for id in sort!(collect(keys(buses)))
        bus = buses[id]
        bus isa AbstractDict || continue
        grounds = get(bus,"perfectly_grounded_terminals",nothing)
        if grounds !== nothing && _terminal_labels(grounds) === nothing
            n_ref_issues += 1
            _grounded_list_shape!(findings, id)
            continue
        end
        check_tmap("bus", id, id, something(grounds, String[]); field="perfectly_grounded_terminals")
    end

    # --- referential integrity: nodal elements ---
    for comp_type in ("load", "generator", "shunt", "voltage_source", "ibr")
        for (id, c) in get(net, comp_type, Dict())
            c isa Dict || continue
            b = get(c, "bus", nothing)
            b isa AbstractString && check_bus_ref(comp_type, id, b) &&
                check_tmap(comp_type, id, b, get(c, "terminal_map", String[]))
        end
    end

    # --- ibr → control_profile references ---
    profiles = get(net, "control_profile", Dict())
    for (id, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        cp = get(inv, "control_profile", nothing)
        if cp isa AbstractString && !haskey(profiles, cp)
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.UNKNOWN_CONTROL_PROFILE", :integrity,
                :ibr, id,
                "IBR '$id' references unknown control_profile '$cp'.",
                Dict{String,Any}("control_profile" => cp)))
        end

        vref = get(inv, "voltage_aggregation", nothing)
        if vref !== nothing && !(vref isa AbstractString &&
                                 uppercase(String(vref)) in ("PER_PHASE", "AVERAGE"))
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.VOLTAGE_AGGREGATION_INVALID", :integrity,
                :ibr, id,
                "IBR '$id' has voltage_aggregation = $(repr(vref)); expected \"PER_PHASE\" or \"AVERAGE\".",
                Dict{String,Any}("voltage_aggregation" => vref)))
        end

        _check_volt_watt_base!(findings, id, inv, profiles)
        _check_ibr_priority!(findings, id, inv, profiles, net)
        _check_ibr_droop_device!(findings, id, inv, profiles, net)
        _check_dc_droop_coefficient!(findings, id, inv)
    end

    # --- control_profile droop-law consistency ---
    for (cp_id, cp) in profiles
        cp isa Dict || continue
        _check_droop_profile!(findings, cp_id, cp)
    end

    # --- DC network referential integrity ---
    #   dc_bus refs resolve; DC terminal maps resolve to dc_bus.terminal_names;
    #   each connected DC island (dc_buses joined by dc_branches) is referenced
    #   by at least one dc_grounding (perfect or resistive), else signed DC
    #   voltages float — the DC analog of E.INT.NO_VOLTAGE_REFERENCE.
    dc_buses  = get(net, "dc_bus", Dict())
    dc_busset = Set(keys(dc_buses))
    dc_term_set(b) = Set(string.(get(get(dc_buses, b, Dict()),
                                     "terminal_names", String[])))

    check_dc_bus_ref(comp_type, id, b) = begin
        if !(b in dc_busset)
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.UNKNOWN_DC_BUS", :integrity,
                Symbol(comp_type), id,
                "$comp_type '$id' references unknown dc_bus '$b'.",
                Dict{String,Any}("dc_bus" => b)))
            return false
        end
        true
    end

    check_dc_tmap(comp_type, id, b, tm) = begin
        bad = [t for t in string.(tm) if !(t in dc_term_set(b))]
        if !isempty(bad)
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.UNKNOWN_DC_TERMINAL", :integrity,
                Symbol(comp_type), id,
                "$comp_type '$id' DC terminal map references terminal(s) " *
                "$(bad) not defined at dc_bus '$b'.",
                Dict{String,Any}("dc_bus" => b, "terminals" => bad)))
        end
    end

    # IBR DC ports
    for (id, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        b = get(inv, "dc_bus", nothing)
        b isa AbstractString || continue
        check_dc_bus_ref("ibr", id, b) &&
            check_dc_tmap("ibr", id, b, get(inv, "dc_terminal_map", String[]))
    end
    # DC loads / sources
    for comp_type in ("dc_load", "dc_source")
        for (id, c) in get(net, comp_type, Dict())
            c isa Dict || continue
            b = get(c, "dc_bus", nothing)
            b isa AbstractString || continue
            check_dc_bus_ref(comp_type, id, b) &&
                check_dc_tmap(comp_type, id, b, get(c, "terminal_map", String[]))
        end
    end
    # DC grounding
    for (id, g) in get(net, "dc_grounding", Dict())
        g isa Dict || continue
        b = get(g, "dc_bus", nothing)
        b isa AbstractString || continue
        if check_dc_bus_ref("dc_grounding", id, b)
            t = get(g, "terminal", nothing)
            t isa AbstractString && check_dc_tmap("dc_grounding", id, b, [t])
        end
    end
    # DC branches (both ends)
    for (id, br) in get(net, "dc_branch", Dict())
        br isa Dict || continue
        for (busfield, tmfield) in (("dc_bus_from", "terminal_map_from"),
                                    ("dc_bus_to",   "terminal_map_to"))
            b = get(br, busfield, nothing)
            b isa AbstractString || continue
            check_dc_bus_ref("dc_branch", id, b) &&
                check_dc_tmap("dc_branch", id, b, get(br, tmfield, String[]))
        end
    end

    # Connected DC networks (dc_buses joined by dc_branches): each needs a path
    # to earth and, as reported here, a converter that regulates its voltage.
    if !isempty(dc_busset)
        # Voltage reference, per group of terminals whose voltages are tied
        # whatever the currents. A group with no anchor and no relation that
        # could supply one floats (error); a group whose reference depends on a
        # power port's current or a droop slope is indeterminate until there is
        # operating-point evidence (warning). Shared topology helpers.
        for group in _dc_reference_groups(net)
            group.status == :anchored && continue
            group_buses = sort!(unique(first.(group.terminals)))
            names = ["$(b).$(t)" for (b, t) in group.terminals]
            if group.status == :floating
                push!(findings, Finding(ERROR, "E.INT.NO_DC_VOLTAGE_REFERENCE", :integrity,
                    :network, nothing,
                    "DC terminals $(join(names, ", ")) are tied to each other but to " *
                    "nothing that fixes or could fix a voltage to earth (no grounding, " *
                    "no voltage fixed by equal v_dc_min and v_dc_max, no V converter " *
                    "port to earth, and no power port or droop converter that could " *
                    "relate them to one), so their voltages to earth float.",
                    Dict{String,Any}("dc_buses" => group_buses, "terminals" => names)))
            else
                push!(findings, Finding(WARNING, "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE",
                    :integrity, :network, nothing,
                    "DC terminals $(join(names, ", ")) have no grounding, fixed voltage " *
                    "or V converter port to earth. Their voltages to earth can only be " *
                    "fixed through $(join(group.depends_on, ", ")): a constant-power " *
                    "port (U·I = P) fixes a voltage only while it carries current, and " *
                    "at zero power it holds U = 0 only if a current is forced through " *
                    "it; a droop converter does only where its law has a slope (not in " *
                    "its dead band or at a power limit); a dc_branch p_max does only in " *
                    "a model that enforces it (solve_opf, not solve_pf, which drops " *
                    "branch limits). Whether they do depends on the " *
                    "operating point; ground the network or add a voltage master if " *
                    "the reference is meant to be certain.",
                    Dict{String,Any}("dc_buses" => group_buses, "terminals" => names,
                        "depends_on" => group.depends_on)))
            end
        end

        # DC-voltage regulation: a network with no converter on V or droop
        # control has nothing that holds its voltage when a power changes. That
        # is a warning, not an error: a resistive network of constant-power
        # devices can still have a determined operating point (staged
        # converter.md, section 6). Known limitation: a droop converter in its
        # dead band or at a power limit does not regulate either, yet silences
        # this warning; that depends on the operating point, not the data.
        controlled = Set{String}()
        for (_, inv) in get(net, "ibr", Dict())
            inv isa Dict && haskey(inv, "dc_bus") || continue
            String(get(inv, "dc_control", "P")) in ("V", "droop") || continue
            b = get(inv, "dc_bus", "")
            b isa AbstractString && push!(controlled, String(b))
        end
        for members in _dc_networks(net)
            any(in(controlled), members) && continue
            push!(findings, Finding(WARNING, "W.INT.DC_NO_VOLTAGE_REGULATION", :integrity,
                :network, nothing,
                "DC network of $(length(members)) dc_bus(es) has no converter on " *
                "DC-voltage control (dc_control = \"V\" or \"droop\"), so nothing " *
                "regulates its voltage: the operating point, if any, follows from " *
                "the constant powers and the conductor losses, and moves with every " *
                "change of power. Designate a voltage master or droop converter if " *
                "the voltage is meant to be held: $(join(members, ", ")).",
                Dict{String,Any}("dc_buses" => members)))
        end
    end

    # --- wire_data / line_geometry references ---
    wire_ids = Set(keys(get(net, "wire_data", Dict())))
    for (id, geo) in get(net, "line_geometry", Dict())
        geo isa Dict || continue
        conds = get(geo, "conductors", nothing)
        conds isa AbstractVector || continue
        for (k, c) in enumerate(conds)
            c isa Dict || continue
            w = get(c, "wire_data", nothing)
            if w isa AbstractString && !(w in wire_ids)
                n_ref_issues += 1
                push!(findings, Finding(ERROR, "E.INT.UNKNOWN_WIRE_DATA", :integrity,
                    :line_geometry, id,
                    "line_geometry '$id' conductor $k references unknown " *
                    "wire_data '$w'.",
                    Dict{String,Any}("wire_data" => w, "conductor" => k)))
            end
        end
    end
    geo_ids = Set(keys(get(net, "line_geometry", Dict())))
    for (id, lc) in get(net, "linecode", Dict())
        lc isa Dict || continue
        g = get(lc, "line_geometry", nothing)
        if g isa AbstractString && !(g in geo_ids)
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.UNKNOWN_LINE_GEOMETRY", :integrity,
                :linecode, id,
                "Linecode '$id' references unknown line_geometry '$g'.",
                Dict{String,Any}("line_geometry" => g)))
        end
    end

    # --- linecode references + dimension consistency ---
    linecodes = get(net, "linecode", Dict())
    lc_dims = Dict{String,Int}()
    for (id, lc) in linecodes
        lc isa Dict || continue
        R = _pattern_keys_to_matrix(lc, "R_series_")
        R isa AbstractMatrix && (lc_dims[id] = size(R, 1))
    end

    n_dim_issues = 0

    n_dim_issues += _check_device_dimensions!(net, findings)

    z_tot = Dict{String,Float64}()   # per-line total series impedance proxy
    for (id, l) in get(net, "line", Dict())
        l isa Dict || continue
        lcid = get(l, "linecode", nothing)
        has_inline = _line_has_inline_z(l)

        # exactly one impedance source: linecode XOR inline absolute matrices
        if (lcid isa AbstractString) == has_inline
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.LINE_IMPEDANCE_SOURCE",
                :integrity, :line, id,
                has_inline ?
                    "Line '$id' has BOTH a linecode reference and inline " *
                    "R_series_/X_series_ matrices — ambiguous; a line carries " *
                    "exactly one impedance source." :
                    "Line '$id' has NO impedance source — provide either a " *
                    "`linecode` (+ `length`) or inline absolute " *
                    "R_series_/X_series_ matrices [Ω].",
                Dict{String,Any}("linecode" => lcid, "inline" => has_inline)))
            has_inline && continue
        end

        if has_inline
            # inline ABSOLUTE matrices: dimension check + direct z_tot (no ×length)
            R = _pattern_keys_to_matrix(l, "R_series_")
            X = _pattern_keys_to_matrix(l, "X_series_")
            R isa AbstractMatrix || continue
            n = size(R, 1)
            tmf=get(l,"terminal_map_from",nothing); tmt=get(l,"terminal_map_to",nothing)
            (_index_strings(tmf) && _index_strings(tmt)) || continue
            nf=length(tmf); nt=length(tmt)
            if nf != n || nt != n
                n_ref_issues += 1
                push!(findings, Finding(ERROR, "E.INT.LINE_DIM_MISMATCH", :integrity,
                    :line, id,
                    "Line '$id' has terminal maps of length ($nf, $nt) but its " *
                    "inline impedance matrix is $n×$n. Matrix row k is the " *
                    "impedance seen by terminal-map entry k, so the counts must " *
                    "match exactly; there is no meaningful truncation.",
                    merge(_line_connection_evidence(net,id,l),Dict{String,Any}("n" => n, "from" => nf, "to" => nt))))
            end
            z_tot[id] = maximum(hypot(R[i, i],
                                X isa AbstractMatrix && size(X) == size(R) ?
                                    X[i, i] : 0.0) for i in 1:n)
            continue
        end

        lcid isa AbstractString || continue
        if !haskey(linecodes, lcid)
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.UNKNOWN_LINECODE", :integrity,
                :line, id,
                "Line '$id' references unknown linecode '$lcid'.",
                Dict{String,Any}("linecode" => lcid)))
            continue
        end
        haskey(lc_dims, lcid) || continue
        n = lc_dims[lcid]
        tmf=get(l,"terminal_map_from",nothing); tmt=get(l,"terminal_map_to",nothing)
        (_index_strings(tmf) && _index_strings(tmt)) || continue
        nf=length(tmf); nt=length(tmt)
        if nf != n || nt != n
            n_ref_issues += 1
            push!(findings, Finding(ERROR, "E.INT.LINE_DIM_MISMATCH", :integrity,
                :line, id,
                "Line '$id' has terminal maps of length ($nf, $nt) but its " *
                "linecode '$lcid' is $n×$n. Matrix row k is the impedance seen " *
                "by terminal-map entry k, so the counts must match exactly — a " *
                "$n-conductor linecode belongs on a $n-terminal line. Silently " *
                "truncating to the shorter length (as some tools do) drops " *
                "conductors and mutual coupling, or misaligns matrix rows with " *
                "terminal roles, producing plausible-but-wrong results.",
                merge(_line_connection_evidence(net,id,l),Dict{String,Any}("linecode" => lcid, "n" => n,
                                 "from" => nf, "to" => nt))))
        end
        # total series impedance proxy: max self-resistance+reactance × length
        lc = linecodes[lcid]
        R = _linecode_matrix(lc, :R_series_)
        X = _linecode_matrix(lc, :X_series_)
        if R isa AbstractMatrix
            len = _line_length_m(l)
            zd = maximum(hypot(R[i, i],
                               X isa AbstractMatrix && size(X) == size(R) ?
                                   X[i, i] : 0.0) for i in 1:size(R, 1))
            z_tot[id] = zd * len
        end
    end

    # i_max / s_max length vs conductor count (both are per-conductor)
    lc_s_max_reported = Set{String}()
    for (id, lc) in linecodes
        lc isa Dict || continue
        haskey(lc_dims, id) || continue
        for field in ("i_max", "s_max")
            v = get(lc, field, field == "s_max" ? missing : nothing)
            if field == "s_max"
                issue = _s_max_shape_issue(v, lc_dims[id]; empty_is_absent=false)
                issue === nothing && continue
                n_dim_issues += 1
                push!(lc_s_max_reported, id)
                push!(findings, _branch_s_max_finding(:linecode, id, "Linecode '$id'",
                    v, issue, lc_dims[id], "a line that takes its s_max from this linecode"))
            elseif v isa AbstractVector && length(v) != lc_dims[id]
                n_dim_issues += 1
                push!(findings, Finding(WARNING, "W.INT.DIM_MISMATCH", :integrity,
                    :linecode, id,
                    "Linecode '$id': $field has $(length(v)) entries but the " *
                    "impedance matrix is $(lc_dims[id])×$(lc_dims[id]).",
                    Dict{String,Any}("field" => field)))
            end
        end
    end

    # A line's own s_max, or the one it takes from its linecode, and a switch's:
    # one entry per conductor. The linecode is reported above when its own matrix
    # gives the dimension; a ratings-only linecode has none. Unequal terminal maps
    # have their own Findings and give no expected length.
    for (kind, label) in (("line", "Line"), ("switch", "Switch")),
            (id, c) in get(net, kind, Dict())
        c isa Dict || continue
        tmf = get(c, "terminal_map_from", nothing); tmt = get(c, "terminal_map_to", nothing)
        _index_strings(tmf) && _index_strings(tmt) && length(tmf) == length(tmt) || continue
        v = get(c, "s_max", missing)
        owner = "$label '$id'"
        lcid = kind == "line" ? get(c, "linecode", nothing) : nothing
        if v === missing && lcid isa AbstractString && !(lcid in lc_s_max_reported) &&
                get(linecodes, lcid, nothing) isa Dict
            v = get(linecodes[lcid], "s_max", missing)
            owner *= ", linecode '$lcid'"
        end
        issue = _s_max_shape_issue(v, length(tmf); empty_is_absent=false)
        issue === nothing && continue
        n_dim_issues += 1
        push!(findings, _branch_s_max_finding(Symbol(kind), id, owner,
            v, issue, length(tmf), "the $kind"))
    end

    # padded matrices: all-zero row+column pairs in R and X
    padded = String[]
    for (id, lc) in linecodes
        lc isa Dict || continue
        R = _pattern_keys_to_matrix(lc, "R_series_")
        R isa AbstractMatrix || continue
        n = size(R, 1)
        n > 1 || continue
        X = _pattern_keys_to_matrix(lc, "X_series_")
        Xm = (X isa AbstractMatrix && size(X) == size(R)) ? X : zeros(n, n)
        for i in 1:n
            row_zero = all(R[i, j] == 0 && Xm[i, j] == 0 for j in 1:n)
            col_zero = all(R[j, i] == 0 && Xm[j, i] == 0 for j in 1:n)
            if row_zero && col_zero
                push!(padded, id)
                break
            end
        end
    end
    if !isempty(padded)
        n_dim_issues += length(padded)
        push!(findings, Finding(WARNING, "W.INT.PADDED_MATRIX", :integrity,
            :linecode, nothing,
            "$(length(padded)) linecode(s) contain all-zero row/column pairs " *
            "— padded conductors slow NLP solvers substantially; shrink the " *
            "matrix and use terminal maps: $(join(sort(padded), ", ")).",
            Dict{String,Any}("linecodes" => sort(padded))))
    end

    # --- galvanic islands: voltage reference required per island ---
    src_buses = Set(get(vs, "bus", "") for (_, vs) in get(net, "voltage_source", Dict()))
    # One body of reference evidence for both tests below: a perfectly
    # grounded terminal, a source, a shunt or stamped line-shunt row to earth,
    # a transformer neutral impedance, a load written against earth with
    # nonzero demand. An island is referenced when one of its buses carries
    # such a tie; each conductor group then needs one of its own.
    reference = _conductor_reference(net)
    grounded_buses = reference.earthed_buses

    islands = _galvanic_islands(net)
    unreferenced = Vector{Vector{String}}()
    for comp in islands
        has_ref = any(b -> b in src_buses || b in grounded_buses, comp)
        has_ref || push!(unreferenced, comp)
    end
    result["n_galvanic_islands"]  = length(islands)
    result["n_without_reference"] = length(unreferenced)
    for comp in unreferenced
        push!(findings, Finding(ERROR, "E.INT.NO_VOLTAGE_REFERENCE", :integrity,
            :network, nothing,
            "Galvanic island of $(length(comp)) bus(es) has no voltage " *
            "reference (no source, perfect grounding, grounding shunt, line " *
            "shunt admittance, transformer neutral impedance, or load written " *
            "against earth) — " *
            "voltages are defined only up to a shift (rank-deficient): " *
            "$(join(comp, ", ")).",
            Dict{String,Any}("buses" => comp, "scope" => "island")))
    end

    # An island can hold a reference that does not reach every conductor: an
    # earth shunt on a separately carried neutral leaves delta-connected phases
    # free to shift together. Each conductor group needs its own tie.
    floating_buses = Set{String}(b for comp in unreferenced for b in comp)
    groups = [g for g in reference.groups
              if !all(n -> n[1] in floating_buses, g)]
    result["n_unreferenced_conductor_groups"] = length(groups)
    for g in groups
        group_buses = sort!(unique!([n[1] for n in g]))
        labels = ["$(n[1]).$(n[2])" for n in g]
        push!(findings, Finding(ERROR, "E.INT.NO_VOLTAGE_REFERENCE", :integrity,
            :network, nothing,
            "A group of $(length(g)) conductor terminal(s) on $(length(group_buses)) bus(es) " *
            "has no tie to the voltage reference, although its island has one elsewhere: no " *
            "element connects these conductors to the earthed ones, so they can shift " *
            "together (rank-deficient): $(join(first(labels, 8), ", "))" *
            "$(length(labels) > 8 ? ", …" : "").",
            Dict{String,Any}("buses" => group_buses, "scope" => "conductor_group",
                "terminals" => [Dict{String,Any}("bus" => n[1], "terminal" => n[2]) for n in g])))
    end

    # --- MVDC embedding: converters must land in a referenced AC system ---
    # An MVDC/LVDC subsystem is expected to be embedded within a referenced AC
    # network: every converter's AC bus should sit in an AC galvanic island that
    # carries its own AC voltage reference (source / grounding). A converter whose
    # AC bus is energized ONLY through the DC link — the dangling case
    # "AC system — converter — dc line — converter — bare bus" — is flagged,
    # unless that island hosts a grid-forming converter (which can set the AC
    # reference itself).
    if !isempty(dc_busset)
        island_of = Dict{String,Int}()
        for (i, comp) in enumerate(islands), b in comp
            island_of[b] = i
        end
        referenced = Set(i for (i, comp) in enumerate(islands)
                         if any(b -> b in src_buses || b in grounded_buses, comp))
        # AC islands made referenceable by a grid-forming converter.
        for (_, inv) in get(net, "ibr", Dict())
            inv isa Dict && get(inv, "grid_forming", false) === true || continue
            ab = get(inv, "bus", nothing)
            ab isa AbstractString && haskey(island_of, ab) &&
                push!(referenced, island_of[ab])
        end
        for (id, inv) in get(net, "ibr", Dict())
            inv isa Dict && haskey(inv, "dc_bus") || continue
            ab = get(inv, "bus", nothing)
            ab isa AbstractString && haskey(island_of, ab) || continue
            island_of[ab] in referenced && continue
            push!(findings, Finding(WARNING, "W.INT.DC_FED_AC_ISLAND", :integrity,
                :ibr, id,
                "Converter '$id' feeds AC bus '$ab', whose AC island has no AC " *
                "voltage reference (no source/grounding) and no grid-forming " *
                "converter — it is energized only through the MVDC link " *
                "(dangling / not embedded in a referenced AC system). If this is " *
                "an intentional DC-fed feeder, mark a converter grid_forming.",
                Dict{String,Any}("bus" => ab)))
        end
    end

    # --- wye without neutral ---
    # Decided from the device map with the helper the solver uses: when the map
    # holds no neutral-role terminal, each coil is applied between its phase
    # terminal and the 0 V reference. Whether the bus has a neutral does not
    # change that; it only changes what the reader should check.
    #
    # With a malformed `terminal_conventions` block the roles are indeterminate
    # and nothing is concluded here; `E.CONV.DECLARATION_INVALID` reports the
    # declaration and `W.INT.DEVICE_INDEXING_UNASSESSED` the affected devices.
    case_roles = _index_roles(net)
    neutral_of = Dict(id => _index_bus_neutral(net,id,case_roles) for id in keys(buses))
    neutral_labels = case_roles === nothing ? Set{String}() : case_roles.neutral
    for comp_type in ("load", "generator")
        case_roles === nothing && break
        for (id, c) in get(net, comp_type, Dict())
            c isa Dict || continue
            get(c, "configuration", "") == "WYE" || continue
            b = get(c, "bus", nothing)
            b isa AbstractString && b in busset || continue
            tm = get(c, "terminal_map", nothing)
            _index_strings(tm) && !isempty(tm) || continue
            _neutral_pos(tm, neutral_labels) === nothing || continue
            names = get(buses[b], "terminal_names", String[])
            bus_neutrals = names isa AbstractVector ?
                sort!([string(t) for t in names if string(t) in neutral_labels]) : String[]
            where = isempty(bus_neutrals) ?
                "at bus '$b', which has no neutral terminal" :
                "with no neutral in its terminal map, although bus '$b' has " *
                    "$(join(bus_neutrals, ", "))"
            push!(findings, Finding(WARNING, "W.INT.WYE_WITHOUT_NEUTRAL",
                :integrity, Symbol(comp_type), id,
                "$comp_type '$id' is wye-configured $where. The solver then " *
                "applies each coil between its phase terminal and the 0 V " *
                "reference. Confirm which connection was intended: an " *
                "earth-referenced or neutral-reduced wye (as modeled), a wye " *
                "whose star point is a terminal (add it to the map), or a " *
                "delta device (use DELTA).",
                Dict{String,Any}("bus" => b, "terminal_map" => string.(tm),
                    "bus_neutral_terminals" => bus_neutrals,
                    "modeled_reference" => "phase_to_reference")))
        end
    end

    # --- floating load/generator terminals ---
    # A phase terminal that only appears in a load/generator terminal_map but
    # has no branch (line, switch, or transformer) on the same bus is physically
    # floating: KCL reduces to 0=0 there and the voltage variable is decoupled
    # from the rest of the network.  Neutrals are excluded (they are often
    # grounded implicitly).  Terminals at voltage-source buses are also excluded
    # (the source pins the voltage regardless of branch wiring).
    source_buses = Set(get(vs, "bus", "") for (_, vs) in get(net, "voltage_source", Dict())
                       if vs isa Dict)

    # Build bus → Set{terminal} wired by at least one branch end
    branch_terminals = Dict{String, Set{String}}()
    for comp_type in ("line", "switch")
        for (_, c) in get(net, comp_type, Dict())
            c isa Dict || continue
            for (bus_field, tm_field) in (("bus_from","terminal_map_from"),
                                           ("bus_to",  "terminal_map_to"))
                b  = get(c, bus_field, nothing)
                tm = get(c, tm_field,  nothing)
                b isa AbstractString && tm isa AbstractVector || continue
                s = get!(branch_terminals, b, Set{String}())
                for t in tm; push!(s, string(t)); end
            end
        end
    end
    xfmr_sub = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr_sub, subtype, nothing)
        sub isa Dict || continue
        for (_, c) in sub
            c isa Dict || continue
            if subtype in WINDING_LIST_SUBTYPES
                # Winding terminals wire their buses too; omitting them made
                # n-winding-fed buses look like they had floating/unused terminals.
                for w in (get(c, "windings", nothing) isa AbstractVector ? c["windings"] : Any[])
                    w isa AbstractDict || continue
                    b  = get(w, "bus", nothing)
                    tm = get(w, "terminal_map", nothing)
                    b isa AbstractString && tm isa AbstractVector || continue
                    s = get!(branch_terminals, b, Set{String}())
                    for t in tm; push!(s, string(t)); end
                end
                continue
            end
            for (bus_field, tm_field) in (("bus_from","terminal_map_from"),
                                           ("bus_to",  "terminal_map_to"))
                b  = get(c, bus_field, nothing)
                tm = get(c, tm_field,  nothing)
                b isa AbstractString && tm isa AbstractVector || continue
                s = get!(branch_terminals, b, Set{String}())
                for t in tm; push!(s, string(t)); end
            end
        end
    end

    n_floating = 0
    for comp_type in ("load", "generator", "ibr")
        for (id, c) in get(net, comp_type, Dict())
            c isa Dict || continue
            b = get(c, "bus", nothing)
            b isa AbstractString || continue
            b in source_buses && continue
            neutral = get(neutral_of, b, nothing)
            wired   = get(branch_terminals, b, Set{String}())
            raw_tm = get(c, "terminal_map", String[])
            _index_strings(raw_tm) || continue
            tm = string.(raw_tm)
            floating = [t for t in tm
                        if t != neutral &&
                           !(t in wired)]
            isempty(floating) && continue
            n_floating += 1
            push!(findings, Finding(WARNING, "W.INT.FLOATING_LOAD_TERMINAL",
                :integrity, Symbol(comp_type), id,
                "$comp_type '$id' at bus '$b' has phase terminal(s) $floating " *
                "that are not wired by any branch — the voltage at those " *
                "terminals is decoupled from the network (floating), making " *
                "KCL trivially satisfied and the load constraint degenerate.",
                Dict{String,Any}("bus" => b, "terminals" => floating)))
        end
    end
    result["n_floating_load_terminals"] = n_floating

    # --- unused bus terminals ---
    # A terminal declared in terminal_names but not referenced by any component
    # at that bus (branch end or nodal element) adds a free voltage variable
    # with no KCL constraint — pure numeric overhead and almost always a
    # conversion artifact or copy-paste error.
    # Voltage-source buses are excluded: the source pins every declared terminal
    # so unused declarations are harmless there.
    connected = _connected_terminals(net)

    n_unused_bus_terminals = 0
    for (bus_id, bus) in buses
        bus isa Dict || continue
        bus_id in source_buses && continue
        declared = Set(string.(get(bus, "terminal_names", String[])))
        unused   = sort([t for t in declared if !((bus_id, t) in connected)])
        isempty(unused) && continue
        n_unused_bus_terminals += 1
        push!(findings, Finding(WARNING, "W.INT.UNUSED_BUS_TERMINAL",
            :integrity, :bus, bus_id,
            "Bus '$bus_id' declares terminal(s) $unused in terminal_names " *
            "that are not referenced by any component at that bus — these " *
            "are free voltage variables with no KCL constraint; remove them " *
            "from terminal_names or verify the connection is not missing.",
            Dict{String,Any}("bus" => bus_id, "terminals" => unused)))
    end
    result["n_unused_bus_terminals"] = n_unused_bus_terminals

    # --- low-impedance lines + spread ---
    if length(z_tot) >= icfg["low_impedance_min_lines"]
        vals = collect(values(z_tot))
        med = median(vals)
        zmin, zmax = extrema(vals)
        result["impedance_spread"] = zmin > 0 ? zmax / zmin : Inf
        rel = icfg["low_impedance_rel_median"]
        low = sort([id for (id, z) in z_tot if z < rel * med])
        if !isempty(low)
            push!(findings, Finding(WARNING, "W.INT.LOW_IMPEDANCE_LINE",
                :integrity, :line, nothing,
                "$(length(low)) line(s) have total series impedance below " *
                "$(rel)× the network median — they degrade NLP conditioning; " *
                "model them as lossless switches: $(join(low, ", ")).",
                Dict{String,Any}("lines" => low)))
        end
        result["n_low_impedance_lines"] = length(low)
    end

    # --- generator cost symmetry ---
    cost_groups = Dict{String,Vector{String}}()
    for (id, g) in get(net, "generator", Dict())
        g isa Dict || continue
        haskey(g, "cost") || continue
        c = g["cost"]
        _index_numbers(c) || continue # shape finding above owns malformed costs
        key = c isa AbstractVector ? join(Float64.(c), ",") : string(Float64(c))
        push!(get!(cost_groups, key, String[]), id)
    end
    dup_groups = [sort(ids) for (_, ids) in cost_groups if length(ids) > 1]
    if !isempty(dup_groups)
        push!(findings, Finding(INFO, "I.INT.UNIFORM_GEN_COST", :integrity,
            :generator, nothing,
            "$(length(dup_groups)) group(s) of generators share identical " *
            "costs — dispatch between them is degenerate (any split is " *
            "optimal); diversify costs for benchmark use.",
            Dict{String,Any}("groups" => dup_groups)))
    end

    _power_factor_config_check!(net, findings)
    result["n_reference_issues"] = n_ref_issues
    result["n_dimension_issues"] = n_dim_issues
    _check_ideal_topology!(net, findings)
    _check_undetermined_winding_nodes!(net, findings)

    result
end

# Relative singular-value floor below which a mode of the local passive block
# counts as free. A structural null mode (an unexcited zig-zag) sits at
# roundoff, about 1e-16 of the largest singular value; a 1 % magnetizing
# branch on a 4 % leakage unit lifts it to about 1e-3. 1e-9 separates the two
# by six orders on either side.
const _WINDING_NODE_NULL_RTOL = 1e-9

"""
    _check_undetermined_winding_nodes!(net, findings)

Report terminals that only transformer windings, shunts and capacitors reach
(no line, switch, load, generator, IBR or source, and not perfectly grounded),
when a voltage pattern over them changes no current in any of those elements:
nothing in the case then fixes those voltages. The usual instance is the
midpoints of a zig-zag winding without a magnetizing branch, whose
common-mode voltage is free (`W.INT.UNDETERMINED_WINDING_NODE`). The test is
exact for the passive elements: the columns of their summed primitive
admittance over the terminals are checked for a null vector. A group with an
ideal (bordered) unit is not judged.
"""
function _transformer_record_nodes(x)
    out = _Node[]
    for (bk, tk) in (("bus_from", "terminal_map_from"), ("bus_to", "terminal_map_to"))
        b = get(x, bk, nothing); tm = get(x, tk, nothing)
        b isa AbstractString && tm isa AbstractVector && append!(out, [(b, string(t)) for t in tm])
    end
    for w in (ws = get(x, "windings", nothing); ws isa AbstractVector ? ws : ())
        w isa AbstractDict || continue
        b = get(w, "bus", nothing); tm = get(w, "terminal_map", nothing)
        b isa AbstractString && tm isa AbstractVector && append!(out, [(b, string(t)) for t in tm])
    end
    out
end

function _check_undetermined_winding_nodes!(net, findings)
    xfmrs = get(net, "transformer", Dict())
    xfmrs isa AbstractDict && !isempty(xfmrs) || return nothing
    winding = Set{_Node}(); anchored = Set{_Node}()
    touch!(set, bus, tm) = tm isa AbstractVector && bus isa AbstractString &&
        foreach(t -> push!(set, (string(bus), string(t))), tm)
    for comp_type in ("load", "generator", "voltage_source", "ibr"), (_, c) in get(net, comp_type, Dict())
        c isa AbstractDict && touch!(anchored, get(c, "bus", nothing), get(c, "terminal_map", nothing))
    end
    for comp_type in ("line", "switch"), (_, c) in get(net, comp_type, Dict())
        c isa AbstractDict || continue
        touch!(anchored, get(c, "bus_from", nothing), get(c, "terminal_map_from", nothing))
        touch!(anchored, get(c, "bus_to", nothing), get(c, "terminal_map_to", nothing))
    end
    for (b, bus) in get(net, "bus", Dict())
        bus isa AbstractDict && touch!(anchored, b, get(bus, "perfectly_grounded_terminals", nothing))
    end
    # Passive elements that can carry the free mode, with their nodes.
    elements = Tuple{String,String,String,Any}[]   # (kind, subtype, id, record)
    for (subtype, sub) in xfmrs
        sub isa AbstractDict || continue
        for (id, x) in sub
            x isa AbstractDict || continue
            push!(elements, ("transformer", string(subtype), string(id), x))
            touch!(winding, get(x, "bus_from", nothing), get(x, "terminal_map_from", nothing))
            touch!(winding, get(x, "bus_to", nothing), get(x, "terminal_map_to", nothing))
            for w in (ws = get(x, "windings", nothing); ws isa AbstractVector ? ws : ())
                w isa AbstractDict && touch!(winding, get(w, "bus", nothing), get(w, "terminal_map", nothing))
            end
        end
    end
    candidates = setdiff(winding, anchored)
    isempty(candidates) && return nothing
    nlabels = _cap_neutral_labels(net)
    for comp_type in ("shunt", "capacitor"), (id, c) in get(net, comp_type, Dict())
        c isa AbstractDict && push!(elements, (comp_type, "", string(id), c))
    end
    nodes_of(e) = try
        kind, subtype, _, x = e
        kind == "shunt" ? first(_shunt_yprim(x)) :
        kind == "capacitor" ? first(_capacitor_yprim(x; neutral_labels=nlabels)) :
        _transformer_record_nodes(x)
    catch
        _Node[]
    end
    touching = [e for e in elements if any(in(candidates), nodes_of(e))]
    # Group the candidate terminals that share an element.
    uf = Dict{_Node,_Node}(n => n for n in candidates)
    root(n) = (p = uf[n]; p == n ? n : (uf[n] = root(p)))
    for e in touching
        ns = [n for n in nodes_of(e) if n in candidates]
        for k in 2:length(ns); uf[root(ns[k])] = root(ns[1]); end
    end
    groups = Dict{_Node,Vector{_Node}}()
    for n in candidates; push!(get!(groups, root(n), _Node[]), n); end
    for group in values(groups)
        members = Set(group)
        blocks = Tuple{Vector{_Node},Matrix{ComplexF64}}[]
        judged = true
        for e in touching
            any(in(members), nodes_of(e)) || continue
            kind, subtype, _, x = e
            blk = try
                kind == "shunt" ? _shunt_yprim(x) :
                kind == "capacitor" ? _capacitor_yprim(x; neutral_labels=nlabels) :
                subtype == "n_winding" ? nwinding_yprim(x) :
                    transformer_yprim(x, subtype; neutral_labels=nlabels)
            catch err
                err isa ArgumentError || rethrow()
                judged = false; break
            end
            push!(blocks, (Vector{_Node}([(string(a), string(b)) for (a, b) in blk[1]]), Matrix{ComplexF64}(blk[2])))
        end
        judged || continue
        rows = unique!(vcat((b[1] for b in blocks)...))
        index = Dict(n => k for (k, n) in enumerate(rows))
        Y = zeros(ComplexF64, length(rows), length(rows))
        for (ns, B) in blocks, i in eachindex(ns), j in eachindex(ns)
            Y[index[ns[i]], index[ns[j]]] += B[i, j]
        end
        cols = sort!([n for n in group if haskey(index, n)])
        isempty(cols) && continue
        F = svd(Y[:, [index[n] for n in cols]])
        scale = maximum(abs, Y)
        (iszero(scale) || minimum(F.S) <= _WINDING_NODE_NULL_RTOL * scale) || continue
        # Report the terminals the free voltage pattern moves.
        free = abs.(F.V[:, argmin(F.S)])
        cols = cols[free .> _WINDING_NODE_NULL_RTOL * maximum(free)]
        units = sort!(unique([e[3] for e in touching if e[1] == "transformer" &&
                              any(in(members), nodes_of(e))]))
        buses = sort!(unique(first.(cols)))
        push!(findings, Finding(WARNING, "W.INT.UNDETERMINED_WINDING_NODE", :integrity,
            :transformer, first(units),
            "Terminal(s) $(join(["$b.$t" for (b, t) in cols], ", ")) are reached only by " *
            "transformer windings ($(join(units, ", "))), and a voltage pattern over them " *
            "changes no current: nothing fixes their voltage. Give one of the units a " *
            "magnetizing branch (no_load_shunt), or connect the terminals.",
            Dict{String,Any}("terminals" => [[b, t] for (b, t) in cols],
                             "buses" => buses, "transformers" => units)))
    end
    nothing
end

# Validate a control_profile's Volt-var / Volt-watt droop sub-objects: shape and
# monotonicity of the breakpoint encoding, sign conventions, mutual exclusivity
# with constant-PF, and the option subset the OPF builder currently supports.
function _check_droop_profile!(findings::Vector{Finding}, cp_id, cp::Dict)
    has_pf = get(cp, "power_factor", nothing) isa Dict
    vv = get(cp, "volt_var",  nothing)
    vw = get(cp, "volt_watt", nothing)
    for (law, obj) in (("volt_var", vv), ("volt_watt", vw))
        obj === nothing || obj isa Dict || push!(findings, Finding(ERROR,
            "E.INT.DROOP_UNSUPPORTED", :integrity, :control_profile, cp_id,
            "$law in '$cp_id' must be an object.", Dict{String,Any}("fields" => [law])))
    end

    if has_pf && (vv isa Dict || vw isa Dict)
        push!(findings, Finding(ERROR, "E.INT.CONTROL_PROFILE_CONFLICT", :integrity,
            :control_profile, cp_id,
            "control_profile '$cp_id' declares both power_factor and Volt-var/" *
            "Volt-watt; these are mutually exclusive.",
            Dict{String,Any}()))
    end

    _strictly_increasing(xs) =
        length(xs) >= 2 && all(xs[i+1] > xs[i] for i in 1:length(xs)-1)

    if vv isa Dict
        bps = Float64.(get(vv, "breakpoints", Float64[]))
        ql  = Float64.(get(vv, "q_limits",    Float64[]))
        if length(bps) != 4 || length(ql) != 2
            push!(findings, Finding(ERROR, "E.INT.VOLT_VAR_SHAPE", :integrity,
                :control_profile, cp_id,
                "volt_var in '$cp_id' needs 4 breakpoints and 2 q_limits; got " *
                "$(length(bps)) and $(length(ql)).", Dict{String,Any}()))
        else
            _strictly_increasing(bps) || push!(findings, Finding(ERROR,
                "E.INT.VOLT_VAR_BREAKPOINTS", :integrity, :control_profile, cp_id,
                "volt_var breakpoints in '$cp_id' must be strictly increasing.",
                Dict{String,Any}()))
            (ql[1] <= 0 <= ql[2]) || _push_volt_var_qlimits!(findings, cp_id, ql)
        end
        _check_droop_options!(findings, cp_id, "volt_var", vv,
            "q_unit", "VA_FRACTION", "q_ref", ("VAR_MAX",))
        gates = [f for f in ("p_min_for_q", "p_min_for_q_max") if haskey(vv, f)]
        isempty(gates) || push!(findings, Finding(ERROR,
            "E.INT.DROOP_UNSUPPORTED", :integrity, :control_profile, cp_id,
            "volt_var in '$cp_id': $(join(gates, " and ")) not yet supported: the " *
            "active-power gates on reactive output are not modeled, and the OPF refuses " *
            "the case. Remove the field(s) to model the curve without them.",
            Dict{String,Any}("fields" => gates)))
    end

    if vw isa Dict
        bps = Float64.(get(vw, "breakpoints", Float64[]))
        pl  = Float64.(get(vw, "p_limits",    Float64[]))
        if length(bps) != 2 || length(pl) != 2
            push!(findings, Finding(ERROR, "E.INT.VOLT_WATT_SHAPE", :integrity,
                :control_profile, cp_id,
                "volt_watt in '$cp_id' needs 2 breakpoints and 2 p_limits; got " *
                "$(length(bps)) and $(length(pl)).", Dict{String,Any}()))
        else
            _strictly_increasing(bps) || push!(findings, Finding(ERROR,
                "E.INT.VOLT_WATT_BREAKPOINTS", :integrity, :control_profile, cp_id,
                "volt_watt breakpoints in '$cp_id' must be strictly increasing.",
                Dict{String,Any}()))
            (0 <= pl[1] <= pl[2] <= 1) || push!(findings, Finding(WARNING,
                "W.INT.VOLT_WATT_PLIMITS", :integrity, :control_profile, cp_id,
                "volt_watt p_limits in '$cp_id' expected [p_low, p_high] with " *
                "0 ≤ p_low ≤ p_high ≤ 1; got $(pl)." *
                (pl[1] > pl[2] ? " Reversed entries give a ceiling that rises with the voltage." : ""),
                Dict{String,Any}("p_low" => pl[1], "p_high" => pl[2])))
        end
        _check_droop_options!(findings, cp_id, "volt_watt", vw,
            "p_unit", "VA_FRACTION", "p_ref", ("S_MAX", "P_MAX", "P_AVAILABLE"))
    end
end

# The Volt-var curve runs [q_inject, 0, 0, q_absorb] over its four breakpoints,
# so a wrong sign makes one sloped segment rise with the voltage: the low-voltage
# one when q_inject < 0, the high-voltage one when q_absorb > 0. The curve is
# still well defined and the builder accepts it.
function _push_volt_var_qlimits!(findings::Vector{Finding}, cp_id, ql)
    q_absorb, q_inject = ql
    rising = String[]; effects = String[]
    if q_inject < 0
        push!(rising, "low_voltage")
        push!(effects, "absorbs reactive power at low voltage")
    end
    if q_absorb > 0
        push!(rising, "high_voltage")
        push!(effects, "injects reactive power at high voltage")
    end
    consequence = isempty(rising) ? "" :
        " The device $(join(effects, " and ")), so its reactive power rises with the " *
        "voltage there and reinforces a voltage deviation instead of opposing it."
    fix = length(rising) == 2 ? " Swap the two entries." :
        " Check the signs and the order of the entries."
    push!(findings, Finding(WARNING, "W.INT.VOLT_VAR_QLIMITS", :integrity,
        :control_profile, cp_id,
        "volt_var q_limits in '$cp_id' expected [q_absorb, q_inject] with " *
        "q_absorb ≤ 0 ≤ q_inject; got $(ql)." * consequence * fix,
        Dict{String,Any}("q_absorb" => q_absorb, "q_inject" => q_inject,
                         "rising_segments" => rising)))
    nothing
end

# A DC V-P droop P = dc_p_ref + (v − dc_v_set)/dc_droop needs a positive, finite
# coefficient; the builder refuses any other. The schema accepts zero and does
# not require the field. Without a dc_bus there is no DC port and no droop.
function _check_dc_droop_coefficient!(findings::Vector{Finding}, id, inv::Dict)
    get(inv, "dc_bus", nothing) === nothing && return nothing
    get(inv, "dc_control", nothing) == "droop" || return nothing
    k = get(inv, "dc_droop", nothing)
    k isa Real && !(k isa Bool) && isfinite(k) && k > 0 && return nothing
    push!(findings, Finding(ERROR, "E.INT.DC_DROOP_COEFFICIENT", :integrity, :ibr, id,
        "IBR '$id' has dc_control = \"droop\" but " *
        (k === nothing ? "declares no dc_droop" : "dc_droop = $(repr(k))") *
        ", so its droop has no usable slope and the OPF refuses the case. Set " *
        "dc_droop to a positive value in V/W, or choose another dc_control.",
        Dict{String,Any}("ibr" => String(id), "dc_droop" => k)))
    nothing
end

# A device whose active Volt-watt law selects a base the device does not
# declare (`s_max` for `S_MAX`, the default; `p_max` for `P_MAX`; `p_avail` for
# `P_AVAILABLE`) gets a zero base in the builder and in solution_check
# (`_ibr_droop_base`): the cap is P ≤ 0 and the device cannot generate. Report
# it as an error, since the model is then not what the data intends. Whether
# the curve is active is decided by the builder's own resolvers
# (`_ibr_active_laws`, `_volt_watt_spec`): a THREE_LEG device carries no droop,
# a power factor drops the curves (E.INT.CONTROL_PROFILE_CONFLICT), and a curve
# with an unsupported shape or option is refused (E.INT.VOLT_WATT_SHAPE,
# E.INT.DROOP_UNSUPPORTED), so none of these is checked here.
function _check_volt_watt_base!(findings::Vector{Finding}, id, inv::Dict, profiles)
    cp_id = get(inv, "control_profile", nothing)
    cp_id isa AbstractString || return nothing
    profiles isa AbstractDict || return nothing
    spec = try
        laws = _ibr_active_laws(inv, profiles)
        laws.volt_watt === nothing ? nothing : first(_volt_watt_spec(laws.volt_watt))
    catch e
        # Malformed values are reported by their own shape and type checks.
        e isa Union{ArgumentError,MethodError,InexactError} || rethrow()
        nothing
    end
    spec === nothing && return nothing
    ref = String(spec.ref)
    field = _volt_watt_base_field(ref)
    value = get(inv, field, nothing)
    number(x) = x isa Real && !(x isa Bool)
    declared = field == "p_avail" ? number(value) :
        number(value) || (value isa AbstractVector && !isempty(value))
    if declared
        # A negative base inverts the curve: the cap rises with the voltage.
        # Non-finite and nonnumeric entries belong to the shape and type checks.
        entries = value isa AbstractVector ? collect(value) : [value]
        negative = [k for (k, x) in enumerate(entries) if number(x) && x < 0]
        isempty(negative) && return nothing
        push!(findings, Finding(ERROR, "E.INT.VOLT_WATT_BASE_NEGATIVE", :integrity, :ibr, id,
            "IBR '$id' uses control_profile '$cp_id', whose volt_watt selects p_ref = " *
            "\"$ref\", but $field has negative entries at $(negative): the Volt-watt " *
            "curve caps generation, and a negative base inverts it into a ceiling that " *
            "rises with the voltage. A charging-only device has no meaningful Volt-watt " *
            "curtailment; remove the curve or use a nonnegative base.",
            Dict{String,Any}("ibr" => String(id), "control_profile" => String(cp_id),
                             "p_ref" => ref, "field" => field, "value" => value,
                             "negative_entries" => negative)))
        return nothing
    end
    hint = field == "p_max" ? " Declare p_max, or derive it from p_avail or s_max with augment_case." :
        " Declare $field."
    push!(findings, Finding(ERROR, "E.INT.VOLT_WATT_BASE_MISSING", :integrity, :ibr, id,
        "IBR '$id' uses control_profile '$cp_id', whose volt_watt selects p_ref = " *
        "\"$ref\", but the IBR declares no $field: the Volt-watt base is zero and the " *
        "cap is P ≤ 0." * hint,
        Dict{String,Any}("ibr" => String(id), "control_profile" => String(cp_id),
                         "p_ref" => ref, "missing_field" => field)))
    nothing
end

# A droop the profile states correctly but this device cannot carry; the builder
# refuses it by the same rule (`_ibr_control_refusal`).
function _check_ibr_droop_device!(findings::Vector{Finding}, id, inv::Dict, profiles, net)
    cp_id = get(inv, "control_profile", nothing)
    cp = cp_id isa AbstractString ? get(profiles, cp_id, nothing) : nothing
    cp isa AbstractDict || return nothing
    curves = [law => cp[law] for law in ("volt_var", "volt_watt") if get(cp, law, nothing) isa Dict]
    isempty(curves) && return nothing
    issue = try
        _ibr_droop_device_issue(inv, curves, _neutral_labels(net))
    catch e
        # Malformed terminal maps are reported by their own checks.
        e isa Union{ArgumentError,MethodError} || rethrow()
        nothing
    end
    issue === nothing || push!(findings, Finding(ERROR, "E.INT.DROOP_UNSUPPORTED",
        :integrity, :ibr, id,
        "IBR '$id' uses control_profile '$cp_id': $issue. The OPF refuses the case.",
        Dict{String,Any}("ibr" => String(id), "control_profile" => String(cp_id),
                         "topology" => get(inv, "topology", "FOUR_LEG"))))
    return nothing
end

# Report option values outside the subset the OPF builder supports; the builder
# refuses them (`_ibr_control_refusal`). `ref_ok` lists the accepted values of
# the ref field, the default first.
function _check_droop_options!(findings, cp_id, law, obj,
                               unit_field, unit_ok, ref_field, ref_ok)
    vref = get(obj, "voltage_reference", "PN_PER_PHASE")
    vref in _VOLTAGE_REFERENCE_VALUES || push!(findings, Finding(ERROR,
        "E.INT.DROOP_UNSUPPORTED", :integrity, :control_profile, cp_id,
        "$law in '$cp_id': voltage_reference '$vref' is not a valid " *
        "voltage_reference_type value.", Dict{String,Any}()))
    unit = get(obj, unit_field, unit_ok)
    unit == unit_ok || push!(findings, Finding(ERROR,
        "E.INT.DROOP_UNSUPPORTED", :integrity, :control_profile, cp_id,
        "$law in '$cp_id': $unit_field '$unit' not yet supported (only $unit_ok).",
        Dict{String,Any}()))
    rv = get(obj, ref_field, first(ref_ok))
    rv in ref_ok || push!(findings, Finding(ERROR,
        "E.INT.DROOP_UNSUPPORTED", :integrity, :control_profile, cp_id,
        "$law in '$cp_id': $ref_field '$rv' not yet supported (only $(join(ref_ok, ", "))).",
        Dict{String,Any}()))
end

# What to change on the switch or line that closes a loop through a regulator bond.
function _ideal_loop_bond_remedy(net, loop, fixable)
    maps = _terminal_list(get(net[loop.element][loop.id], "terminal_map_from", String[]))
    leave_out = length(maps) == 1 ? "remove the $(loop.element), which has no other conductor" :
        "leave conductor $(loop.conductor) ($(loop.from[2])–$(loop.to[2])) out of the terminal " *
        "maps of $(loop.element) '$(loop.id)'"
    impedance = loop.element == "line" ? "give the conductor its series impedance" :
        "replace the switch by a line with its impedance"
    fixable &&
        return " Run `fix_case`, or $leave_out: no other voltage or current changes. To keep " *
               "the conductor, $impedance."
    return " Either $leave_out, or $impedance. `fix_case` does not choose, because the " *
           "choice can change other currents: something else is connected within the loop, " *
           "or the conductor has mutual impedance or a shunt."
end

"""
    _check_ideal_topology!(net, findings)

Report ideal-coupling defects that leave a model without a unique solution, or
with no solution at all, before any model is built: loops of ideal conductors
(AC and DC) and contradictory DC voltage references. The OPF builders raise on
exactly what these detectors return (`src/validation/ideal_topology.jl`).
"""
function _check_ideal_topology!(net::Dict{String,Any}, findings::Vector{Finding})
    # Collections that are not objects are a schema defect reported elsewhere.
    all(k -> get(net, k, Dict()) isa AbstractDict,
        ("bus", "line", "switch", "dc_bus", "dc_branch", "dc_grounding", "ibr")) ||
        return nothing
    ac_references = _ac_reference_terminals(net)
    loops = _ac_ideal_loops(net)
    # The repairs of `fix_case`, with the regulator bonds each relies on.
    removable = Dict((c.element, c.id, c.conductor) => c.bonds
                     for c in _ac_redundant_ideal_conductors(net, loops))
    for loop in loops
        between = loop.from in ac_references && loop.to in ac_references
        relies_on = get(removable, (loop.element, loop.id, loop.conductor), nothing)
        fixable = relies_on !== nothing
        earthed = fixable && isempty(relies_on)
        is_xfmr = loop.kind === :winding
        text = if loop.kind === :bond
            "transformer '$(loop.id)' is a regulator whose bond joins " *
            "$(loop.from[1]).$(loop.from[2]) to $(loop.to[1]).$(loop.to[2]), and voltage " *
            "sources hold both terminals: the bond repeats data or contradicts it, and " *
            "its current is undetermined. Keep one voltage reference."
        elseif is_xfmr
            "transformer '$(loop.id)' winding $(loop.conductor) is ideal (zero leakage " *
            "impedance) and its voltage relation between $(loop.from[1]).$(loop.from[2]) " *
            "and $(loop.to[1]).$(loop.to[2]) is already implied by other ideal elements " *
            "or fixed voltages: another ideal transformer in parallel, a closed switch " *
            "or zero-impedance line across it, or fixed voltages on both sides. The " *
            "current through it is undetermined; supply its leakage impedance or " *
            "remove the parallel ideal path."
        else
            "$(loop.element) '$(loop.id)' conductor $(loop.conductor) closes a loop of " *
            "ideal (zero-impedance) conductors between $(loop.from[1]).$(loop.from[2]) " *
            "and $(loop.to[1]).$(loop.to[2])" *
            (between ?
                ": both terminals are held at a fixed voltage (perfect grounds or source " *
                "terminals), so the conductor's voltage relation only repeats data, and " *
                "the loop closes through the earth or the source, where the injection " *
                "is free." :
                ": its voltage relation is implied by the others and a current can " *
                "circulate around the loop undetermined.") *
            (earthed ? " Both ends are earthed, so the conductor is redundant; " *
                       "`fix_case` removes it." : "")
        end
        if loop.kind !== :bond && !earthed && !isempty(loop.bonds)
            text *= _ideal_loop_bond_note(loop.bonds)
            is_xfmr || (text *= _ideal_loop_bond_remedy(net, loop, fixable))
        end
        push!(findings, Finding(ERROR, "E.INT.IDEAL_LOOP", :integrity,
            Symbol(loop.element), loop.id, text,
            Dict{String,Any}("element"=>loop.element, "conductor"=>loop.conductor,
                "bus_from"=>loop.from[1], "terminal_from"=>loop.from[2],
                "bus_to"=>loop.to[1], "terminal_to"=>loop.to[2],
                "between_references"=>between,
                "closes_through_reference"=>
                    (loop.from in ac_references || loop.to in ac_references),
                "regulator_bonds"=>loop.bonds,
                "removable_by_fix_case"=>fixable,
                "remedy"=>earthed ? "remove_earthed_ideal_conductor" :
                    fixable ? "remove_conductor_that_repeats_regulator_bond" :
                    is_xfmr ? "supply_transformer_leakage_impedance" :
                    (between && !fixable) ? "keep_one_voltage_reference_or_supply_impedance" :
                    "remove_redundant_ideal_conductor_or_supply_impedance")))
    end
    haskey(net, "dc_bus") || return nothing
    dc_grounded = _dc_grounded_terminals(net)
    for loop in _dc_ideal_loops(net)
        push!(findings, Finding(ERROR, "E.INT.DC_IDEAL_LOOP", :integrity,
            :dc_branch, loop.branch,
            "dc_branch '$(loop.branch)' conductor $(loop.conductor) closes a loop of " *
            "ideal (zero-resistance) DC conductors between $(loop.from[1]).$(loop.from[2]) " *
            "and $(loop.to[1]).$(loop.to[2]): its voltage relation is implied by the " *
            "others and a current can circulate around the loop undetermined.",
            Dict{String,Any}("conductor"=>loop.conductor,
                "dc_bus_from"=>loop.from[1], "terminal_from"=>loop.from[2],
                "dc_bus_to"=>loop.to[1], "terminal_to"=>loop.to[2],
                "closes_through_reference"=>
                    (loop.from in dc_grounded || loop.to in dc_grounded),
                "remedy"=>"remove_redundant_ideal_conductor_or_supply_resistance")))
    end
    for conflict in _dc_reference_conflicts(net)
        master = conflict.kind == :voltage_master
        conductor = conflict.kind == :ideal_conductor
        pair = conflict.kind == :exact_pair_bound
        push!(findings, Finding(ERROR, "E.INT.DC_REFERENCE_CONFLICT", :integrity,
            master ? :ibr : conductor ? :dc_branch : :dc_bus,
            master ? conflict.owner : conductor ? String(first(split(conflict.owner, "."))) :
                conflict.from[1],
            (master ?
                "IBR '$(conflict.owner)' (dc_control=\"V\") sets $(conflict.stated) V " *
                "across its DC port" :
             conductor ?
                "Ideal dc_branch conductor $(conflict.owner) holds its two ends at one voltage" :
             pair ?
                "The exact $(conflict.owner) sets $(conflict.stated) V" :
                "DC terminal $(conflict.owner) is fixed at $(conflict.stated) V") *
            ", but the voltage references already in the case (terminals fixed by " *
            "grounding or equal bounds, ideal conductors, other voltage masters) fix " *
            "that difference at $(conflict.implied) V.",
            Dict{String,Any}("kind"=>String(conflict.kind), "owner"=>conflict.owner,
                "stated_V"=>conflict.stated, "implied_V"=>conflict.implied,
                "dc_bus"=>conflict.from[1], "terminal"=>conflict.from[2])))
    end
    # Dependent voltage masters: their references agree (else the conflict
    # above), so the OPF stamps one, but the DC side fixes only the sum of
    # their port currents. A master whose active power is a fixed setpoint in
    # the data takes no part in the split.
    conflicted = Set(c.owner for c in _dc_reference_conflicts(net) if c.kind == :voltage_master)
    p_fixed(inv) = let lo = get(inv, "p_min", nothing), hi = get(inv, "p_max", nothing)
        lo isa AbstractVector && hi isa AbstractVector && !isempty(lo) &&
            length(lo) == length(hi) && all(x -> x isa Real, lo) &&
            all(x -> x isa Real, hi) && all(lo .== hi)
    end
    for loop in _dc_voltage_master_loops(net;
            free=(id, inv) -> !(id in conflicted) && !p_fixed(inv))
        port = loop.to == _DC_EARTH ? "$(loop.from[1]).$(loop.from[2]) to earth" :
            "$(loop.from[1]).$(loop.from[2]) to $(loop.to[1]).$(loop.to[2])"
        push!(findings, Finding(INFO, "I.INT.DC_DEPENDENT_VOLTAGE_MASTER", :integrity,
            :ibr, loop.ibr,
            "IBR '$(loop.ibr)' (dc_control=\"V\") holds its DC port ($port) at a " *
            "voltage that other voltage masters already fix. The OPF stamps the " *
            "reference once, but the masters' currents are not all determined: " *
            (loop.parallel ?
                "it is in parallel with another master on the same two DC nodes " *
                "(a shared port, an ideal tie or perfect groundings), so their net " *
                "current is determined and its split between them is not." :
                "it closes a ring of masters through different DC nodes, so a " *
                "current can circulate around the ring undetermined.") *
            " solve_opf lets the objective choose; solve_pf asks for a fixed " *
            "active power on one of them.",
            Dict{String,Any}("dc_bus_from"=>loop.from[1], "terminal_from"=>loop.from[2],
                "dc_bus_to"=>loop.to[1], "terminal_to"=>loop.to[2],
                "earth_return"=>loop.to == _DC_EARTH,
                "configuration"=>loop.parallel ? "parallel" : "ring",
                "remedy"=>"fix_active_power_on_one_master_or_use_droop")))
    end
    return nothing
end

# Only reactive power priority is modeled: a reactive law keeps its Q and the
# rating reduces P. A profile that declares ACTIVE priority (Q clipped at the
# rating) is refused, by this check and by the builder. The evidence says,
# per coil, whether the two priorities would give the same law over the
# declared voltage window (`_volt_var_capability_status`, `priority_neutral`).
function _check_ibr_priority!(findings::Vector{Finding}, id, inv::Dict, profiles, net)
    cp_id = get(inv, "control_profile", nothing)
    cp_id isa AbstractString || return nothing
    cp = get(profiles, cp_id, nothing)
    cp isa AbstractDict || return nothing
    _control_priority(cp) === :ACTIVE || return nothing
    neutral = try
        # The minimum-power-factor policy changes which active powers carry
        # the curve, so it enters the comparison as it enters the builder.
        policies = first(_power_factor_config_check!(net, Finding[]))
        rules = _ibr_control_rules(inv, profiles, _neutral_labels(net),
                                   get(policies, String(id), nothing))
        if rules.volt_var === nothing
            nothing
        else
            ranges = _ibr_power_ranges(rules)
            map(1:rules.n_coils) do k
                w, applies = _ibr_coil_droop_window(net, inv, k, rules.volt_var)
                _ibr_volt_var_capability_status(rules, k, w; current_applies=applies,
                                                ranges=ranges).priority_neutral
            end
        end
    catch e
        e isa Union{ArgumentError,MethodError,InexactError,KeyError,BoundsError} || rethrow()
        nothing
    end
    equivalent = neutral !== nothing && all(==(true), neutral)
    push!(findings, Finding(ERROR, "E.INT.IBR_PRIORITY_UNSUPPORTED", :integrity, :ibr, id,
        "IBR '$id' uses control_profile '$cp_id', which declares priority = \"ACTIVE\" " *
        "(reactive power clipped at the rating). Only reactive power priority is " *
        "modeled, and the OPF refuses the case." *
        (equivalent ? " Over the declared voltage window no admissible active power " *
                      "conflicts with the Volt-var curve, so declaring \"REACTIVE\" " *
                      "gives the same law." : ""),
        Dict{String,Any}("ibr" => String(id), "control_profile" => String(cp_id),
                         "priority" => "ACTIVE",
                         "priority_neutral_per_coil" => neutral,
                         "equivalent_under_reactive" => equivalent)))
    return nothing
end

# The `(bus, terminal)` pairs that a record of the case connects to, or that are
# perfectly grounded: such a terminal is pinned to zero volts and is a declared
# reference, whether or not a component uses it. Nothing fixes the voltage of any
# other terminal.
function _connected_terminals(net)
    out = Set{Tuple{String,String}}()
    function add!(bus, map)
        bus isa AbstractString && map isa AbstractVector || return
        foreach(t -> push!(out, (String(bus), string(t))), map)
    end
    ends!(c) = (add!(get(c, "bus_from", nothing), get(c, "terminal_map_from", nothing));
                add!(get(c, "bus_to", nothing), get(c, "terminal_map_to", nothing)))
    foreach(family -> foreach(ends!, _records(_table(net, family))), ("line", "switch"))
    transformers = _table(net, "transformer")
    for subtype in TRANSFORMER_SUBTYPES, unit in _records(_table(transformers, subtype))
        if subtype in WINDING_LIST_SUBTYPES
            windings = get(unit, "windings", nothing)
            foreach(w -> w isa AbstractDict && add!(get(w, "bus", nothing), get(w, "terminal_map", nothing)),
                    windings isa AbstractVector ? windings : ())
        else
            ends!(unit)
        end
    end
    for family in ("load", "generator", "shunt", "voltage_source", "ibr", "capacitor"), c in _records(_table(net, family))
        add!(get(c, "bus", nothing), get(c, "terminal_map", nothing))
    end
    for (id, bus) in _table(net, "bus")
        bus isa AbstractDict && add!(string(id), get(bus, "perfectly_grounded_terminals", nothing))
    end
    out
end

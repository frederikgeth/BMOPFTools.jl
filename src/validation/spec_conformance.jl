# validation/spec_conformance.jl
#
# Conformance checks against the IEEE Task Force data model specification
# ("Mathematical Model and Data Model for Up-To-Four-Wire Distribution
# System OPF") that the JSON Schema cannot express, plus benchmark-readiness
# assessment with augmentation suggestions.

# Spec §3.4 / Table 4: required terminal-map arity per load configuration
const _CONFIG_ARITY = Dict{String,Int}(
    "SINGLE_PHASE" => 2,   # between any two nodes
    "WYE"          => 4,   # three phases + midpoint return
    "DELTA"        => 3
)

# IBR extension §3.6': required terminal-map arity per topology
const _IBR_ARITY = Dict{String,Int}(
    "SINGLE_PHASE" => 2,   # two terminals p, q
    "THREE_LEG"    => 3,   # phases a, b, c (no neutral current)
    "FOUR_LEG"     => 4    # phases a, b, c, n
)

const _PRIME_MOVER_VALUES = ("PV", "BATTERY", "GENERIC", "STATCOM", "DSTATCOM")

# Spec §4.2: terminal-map arities (from, to) per transformer subtype
const _XFMR_ARITY = Dict{String,Tuple{Int,Int}}(
    "single_phase" => (2, 2),
    "center_tap"   => (2, 3),
    "wye_delta"    => (4, 3),
    "delta_wye"    => (3, 4),
    "single_phase_autotransformer" => (2, 2),  # phase + shared neutral, both sides
    "open_delta_regulator"         => (4, 4)   # 3 phases + neutral, both sides
)

"""
    spec_conformance_check(net, findings) -> Dict{String,Any}

Check conformance with the TF data model beyond what the JSON Schema can
express:

- exactly one voltage source (spec Eq. 17);
- load/generator configuration strings and configuration ↔ terminal-map
  arity consistency (SINGLE_PHASE = 2, WYE = 4, DELTA = 3 terminals);
- transformer terminal-map arities per subtype;
- linecode impedance matrices stored with all n² entries (spec §4.1.1
  row-first format) rather than upper-triangular shorthand.
"""
function spec_conformance_check(net::Dict{String,Any},
                                 findings::Vector{Finding})::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> spec_conformance_check(net, findings))
    result = Dict{String,Any}()
    n_issues = 0

    # --- terminal identifiers were non-string in the source file ---
    tc = get(get(net, "_meta", Dict()), "terminal_coercions", nothing)
    if tc isa Dict
        n_issues += 1
        push!(findings, Finding(WARNING, "W.SPEC.TERMINAL_TYPES", :spec,
            :network, nothing,
            "$(tc["n"]) terminal identifier(s) in the source file were not " *
            "strings (spec requires strings); coerced at parse via " *
            "$(tc["mode"] == "aliases" ? "the 1→\"1\", 2→\"2\", 3→\"3\", 4→\"n\" convention" :
              "verbatim decimal strings (exotic terminals present — supply an explicit terminal_aliases mapping if this is wrong)").",
            Dict{String,Any}("n" => tc["n"], "mode" => tc["mode"])))
    end

    # --- exactly one voltage source ---
    n_src = length(get(net, "voltage_source", Dict()))
    result["n_voltage_sources"] = n_src
    if n_src != 1
        n_issues += 1
        push!(findings, Finding(WARNING, "W.SPEC.N_SOURCES", :spec,
            :voltage_source, nothing,
            "Spec requires exactly one voltage source; found $n_src.",
            Dict{String,Any}("n" => n_src)))
    end

    # --- nodal element configuration / arity / semantic terminal checks ---
    buses = get(net, "bus", Dict())
    case_roles = _index_roles(net)
    bus_neutral(bid) = begin
        b = get(buses, bid, nothing)
        b isa Dict && case_roles !== nothing ?
            _table_bus_neutral(_index_neutral_table(net,case_roles),net,bid) : nothing
    end

    for (id,c) in get(net,"voltage_source",Dict())
        c isa Dict || continue
        cfg=get(c,"configuration","WYE")
        if !(cfg in ("WYE","SINGLE_PHASE"))
            n_issues+=1
            push!(findings,Finding(WARNING,"W.SPEC.BAD_CONFIG",:spec,:voltage_source,id,
                "Voltage source '$id': native references support WYE or SINGLE_PHASE.",
                _index_evidence(_device_index_context(net,"voltage_source",id,c;roles=case_roles))))
        end
    end

    tables = _topology_tables(net)
    plain = _plain_nodes(tables, case_roles)
    for (kind, table) in ((:load, tables.load), (:generator, tables.generator))
        comp_type = String(kind)
        for (i, id) in enumerate(table.id)
            _has_sound_configuration(tables, plain, kind, table, i) && continue
            c = net[comp_type][id]
            c isa Dict || continue
            cfg = get(c, "configuration", nothing)
            cfg isa AbstractString || continue
            if !(cfg in keys(_CONFIG_ARITY))
                n_issues += 1
                push!(findings, Finding(WARNING, "W.SPEC.BAD_CONFIG", :spec,
                    Symbol(comp_type), id,
                    "$comp_type '$id' has configuration '$cfg' — spec allows " *
                    "SINGLE_PHASE, WYE, DELTA.", nothing))
                continue
            end
            arity = _CONFIG_ARITY[cfg]
            raw_tm = get(c, "terminal_map", String[])
            tm = _index_strings(raw_tm) ? string.(raw_tm) : String[]
            if length(tm) != arity
                n_issues += 1
                push!(findings, Finding(WARNING, "W.SPEC.CONFIG_ARITY", :spec,
                    Symbol(comp_type), id,
                    "$comp_type '$id': configuration $cfg requires $arity " *
                    "terminal(s), terminal_map has $(length(tm)).",
                    merge(_index_evidence(_device_index_context(net,comp_type,id,c;roles=case_roles)),
                        Dict{String,Any}("configuration"=>cfg,"arity"=>length(tm),
                            "field"=>"terminal_map","expected_lengths"=>[arity],
                            "indexing_domain"=>"connection_terminals","observed_shape"=>_index_shape(raw_tm)))))
                continue   # semantic checks below assume correct arity
            end

            # --- duplicate terminals ---
            if length(unique(tm)) < length(tm)
                dups = [t for t in unique(tm) if count(==(t), tm) > 1]
                n_issues += 1
                push!(findings, Finding(ERROR, "E.SPEC.DUPLICATE_TERMINAL", :spec,
                    Symbol(comp_type), id,
                    "$comp_type '$id' has duplicate terminal(s) in terminal_map " *
                    "$(tm): $(join(dups, ", ")).",
                    Dict{String,Any}("terminal_map" => tm, "duplicates" => dups)))
            end

            ctx = _device_index_context(net,comp_type,id,c;roles=case_roles)
            ctx.reason === nothing || continue
            bid = get(c, "bus", nothing)
            nn  = bid isa AbstractString ? bus_neutral(bid) : nothing
            # A device may select the distinct grounded node-0 return even
            # when the bus also carries a conductor neutral. Use its map.
            mapped_neutral=_neutral_terminal(tm,case_roles.neutral)
            mapped_neutral===nothing || (nn=mapped_neutral)

            # --- semantic checks per configuration ---
            if cfg == "SINGLE_PHASE" && nn !== nothing
                t1, t2 = tm[1], tm[2]
                if t1 != nn && t2 != nn
                    # both phase conductors — phase-to-phase (delta) single-phase
                    push!(findings, Finding(INFO, "I.SPEC.LOAD_PHASE_TO_PHASE", :spec,
                        Symbol(comp_type), id,
                        "$comp_type '$id' (SINGLE_PHASE) connects terminals " *
                        "'$t1' and '$t2', neither of which is the neutral '$nn' of " *
                        "bus '$bid' -- this is a phase-to-phase (delta-connected) " *
                        "single-phase element.",
                        Dict{String,Any}("bus" => bid, "terminals" => tm,
                                         "neutral" => nn)))
                end
                # Reversing the two terminals reverses the current convention;
                # it does not turn the return into an extra indexed coil.
            end

            if cfg == "WYE" && nn !== nothing
                phase_tms = filter(!=(nn),tm)
                neutral_tm = tm[end]
                if !(nn in tm)
                    n_issues += 1
                    push!(findings, Finding(ERROR, "E.SPEC.WYE_MISSING_NEUTRAL", :spec,
                        Symbol(comp_type), id,
                        "$comp_type '$id' (WYE) omits neutral '$nn' of bus '$bid'.",
                        merge(_index_evidence(ctx),Dict{String,Any}("neutral"=>nn,"last_terminal"=>neutral_tm))))
                end
                dups_phase = [t for t in unique(phase_tms) if count(==(t), phase_tms) > 1]
                if !isempty(dups_phase)
                    n_issues += 1
                    push!(findings, Finding(ERROR, "E.SPEC.WYE_DUPLICATE_PHASE", :spec,
                        Symbol(comp_type), id,
                        "$comp_type '$id' (WYE) has duplicate phase terminal(s): " *
                        "$(join(dups_phase, ", ")).",
                        Dict{String,Any}("terminal_map" => tm,
                                         "duplicates" => dups_phase)))
                end
            end

            if cfg == "DELTA" && nn !== nothing
                neutral_in_delta = filter(t -> t == nn, tm)
                if !isempty(neutral_in_delta)
                    n_issues += 1
                    push!(findings, Finding(ERROR, "E.SPEC.DELTA_HAS_NEUTRAL", :spec,
                        Symbol(comp_type), id,
                        "$comp_type '$id' (DELTA) has neutral terminal '$nn' in " *
                        "terminal_map $(tm) -- delta elements must connect phase-to-phase only.",
                        merge(_index_evidence(ctx),Dict{String,Any}("neutral"=>nn))))
                end
                phase_tms = filter(t -> t != nn, tm)
                dups_phase = [t for t in unique(phase_tms) if count(==(t), phase_tms) > 1]
                if !isempty(dups_phase)
                    n_issues += 1
                    push!(findings, Finding(ERROR, "E.SPEC.DELTA_DUPLICATE_PHASE", :spec,
                        Symbol(comp_type), id,
                        "$comp_type '$id' (DELTA) has duplicate phase terminal(s): " *
                        join(dups_phase, ", ") * ".",
                        Dict{String,Any}("terminal_map" => tm,
                                         "duplicates" => dups_phase)))
                end
            end
        end
    end

    # --- capacitor banks: configuration, arity, q_rated length, v_nom ---
    for (id, c) in get(net, "capacitor", Dict())
        c isa Dict || continue
        cfg = get(c, "configuration", nothing)
        tm  = Vector{String}(string.(get(c, "terminal_map", String[])))
        if !(cfg isa AbstractString && haskey(_CONFIG_ARITY, cfg))
            n_issues += 1
            push!(findings, Finding(WARNING, "W.SPEC.BAD_CONFIG", :spec,
                :capacitor, id,
                "capacitor '$id' has configuration '$(cfg)' — spec allows " *
                "SINGLE_PHASE, WYE, DELTA.", nothing))
        end
        # The builders read an absent configuration as WYE and refuse an unknown
        # one, so the checks below apply to the former only.
        cfg = haskey(c, "configuration") ? cfg : "WYE"
        cfg isa AbstractString && haskey(_CONFIG_ARITY, cfg) || continue
        # A WYE map without a neutral is a star grounded at earth, as for WYE loads
        # and generators (`_cap_bmatrix`): every terminal is a phase. It is a
        # modeled shape with a Finding of its own, so its terminal count is not an
        # arity defect.
        cap_nlabels = _cap_neutral_labels(net)
        cap_np = cap_nlabels === nothing ? _neutral_pos(tm) : _neutral_pos(tm, cap_nlabels)
        no_neutral = cfg == "WYE" && cap_np === nothing && !isempty(tm)
        if no_neutral
            n_issues += 1
            push!(findings, Finding(WARNING, "W.SPEC.CAP_WYE_NO_NEUTRAL", :spec,
                :capacitor, id,
                "WYE capacitor '$id' has no neutral in terminal_map $(tm). The " *
                "solver places each element between its terminal and earth (a " *
                "solidly grounded star). Confirm that this is intended; for a star " *
                "point that is a conductor or floats, add that terminal to the map " *
                "and declare it as a neutral.",
                Dict{String,Any}("terminal_map" => tm,
                    "modeled_reference" => "phase_to_reference")))
        elseif length(tm) != _CONFIG_ARITY[cfg]
            n_issues += 1
            push!(findings, Finding(WARNING, "W.SPEC.CONFIG_ARITY", :spec,
                :capacitor, id,
                "capacitor '$id': configuration $cfg requires $(_CONFIG_ARITY[cfg]) " *
                "terminal(s), terminal_map has $(length(tm)).",
                Dict{String,Any}("configuration" => cfg, "arity" => length(tm))))
        end
        # The checks below hold for any terminal count, because the builders also
        # model reduced maps (a phase pair in DELTA, one or two phases in WYE).
        if length(unique(tm)) < length(tm)
            dups = [t for t in unique(tm) if count(==(t), tm) > 1]
            n_issues += 1
            push!(findings, Finding(ERROR, "E.SPEC.DUPLICATE_TERMINAL", :spec,
                :capacitor, id,
                "capacitor '$id' has duplicate terminal(s): " * join(dups, ", ") * ".",
                Dict{String,Any}("terminal_map" => tm, "duplicates" => dups)))
        end
        # q_rated length: one entry per element that `_cap_bmatrix` stamps.
        nq_expected = cfg == "SINGLE_PHASE" ? 1 :
                      cfg == "DELTA"        ? (length(tm) == 2 ? 1 : length(tm)) :
                      no_neutral            ? length(tm) : length(tm) - 1
        q = get(c, "q_rated", nothing)
        if !isempty(tm) && q isa AbstractVector && length(q) != nq_expected
            n_issues += 1
            push!(findings, Finding(WARNING, "W.SPEC.CAP_QRATED_LENGTH", :spec,
                :capacitor, id,
                no_neutral ? "capacitor '$id': " * _cap_no_neutral_length_message(tm, length(q)) *
                    " The OPF, power flow and Ybus refuse the bank." :
                "capacitor '$id' ($cfg): q_rated has $(length(q)) entries, " *
                "expected $nq_expected.",
                Dict{String,Any}("configuration" => cfg, "n" => length(q),
                    "expected" => nq_expected)))
        end
        vr = get(c, "v_nom", nothing)
        if vr isa Real && !(vr > 0)
            n_issues += 1
            push!(findings, Finding(ERROR, "E.SPEC.CAP_VRATED", :spec,
                :capacitor, id,
                "capacitor '$id' has non-positive v_nom ($vr).", nothing))
        end
        # q_rated must be non-negative: a capacitor delivers Q = B·V² with B ≥ 0.
        # A negative entry is an inductor/reactor masquerading as a capacitor and
        # is not a valid capacitor bank — block it.
        if q isa AbstractVector && any(x -> x isa Real && x < 0, q)
            n_issues += 1
            push!(findings, Finding(ERROR, "E.SPEC.CAP_NEGATIVE_Q", :spec,
                :capacitor, id,
                "capacitor '$id' has negative q_rated entries ($(q)) — a capacitor " *
                "bank has non-negative susceptance (Q = B·V², B ≥ 0). A reactor " *
                "should be modeled as a `shunt` with negative B, not a capacitor.",
                Dict{String,Any}("q_rated" => q)))
        end
    end

    # Raw branch/winding traversal: shape/reference ownership stays in integrity.
    # --- shunts: matrix entries must index the terminal map ---
    # The OPF and the admittance builders read entry (i, j) only for
    # i, j <= length(terminal_map); an entry beyond the map is dropped.
    for (id, sh) in get(net, "shunt", Dict())
        sh isa AbstractDict || continue
        n = length(get(sh, "terminal_map", String[]))
        # The model reads only the canonical key `G_i_j`/`B_i_j` with
        # 1 <= i, j <= n (`_pattern_keys_to_matrix`); a key like `G_01_1` or
        # `G_0_1` is never read, whatever the map size.
        outside = sort!([String(k) for (k, v) in sh
            if !_is_entry_within(String(k), n) && (m = match(r"^[GB]_(\d+)_(\d+)$", String(k))) !== nothing &&
               v isa Real && !iszero(v) &&
               (let i = parse(Int, m[1]), j = parse(Int, m[2])
                    max(i, j) > n || min(i, j) < 1 ||
                        String(k) != string(k[1], "_", i, "_", j)
                end)])
        isempty(outside) && continue
        n_issues += 1
        push!(findings, Finding(WARNING, "W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP", :spec,
            :shunt, id,
            "shunt '$id' has nonzero matrix entries beyond its $n-terminal map " *
            "(" * join(outside, ", ") * "); the model drops them.",
            Dict{String,Any}("n_terminals" => n, "entries" => outside)))
    end

    n_issues += _check_connection_maps!(net, findings)

    # --- IBR topology / prime-mover / arity (IBR extension §3.6') ---
    n_inv_issues = 0
    for (id, c) in get(net, "ibr", Dict())
        c isa Dict || continue
        topo = get(c, "topology", nothing)
        pm   = get(c, "prime_mover", nothing)

        if pm isa AbstractString && !(pm in _PRIME_MOVER_VALUES)
            n_inv_issues += 1
            push!(findings, Finding(WARNING, "W.SPEC.INV_PRIME_MOVER", :spec,
                :ibr, id,
                "IBR '$id' has prime_mover '$pm' — spec allows " *
                "PV, BATTERY, GENERIC, STATCOM, DSTATCOM.", nothing))
        end

        if !(topo isa AbstractString) || !haskey(_IBR_ARITY, topo)
            n_inv_issues += 1
            push!(findings, Finding(WARNING, "W.SPEC.INV_TOPOLOGY", :spec,
                :ibr, id,
                "IBR '$id' has topology '$(topo)' — spec allows " *
                "SINGLE_PHASE, THREE_LEG, FOUR_LEG.", nothing))
            continue   # arity check below needs a known topology
        end

        arity = _IBR_ARITY[topo]
        raw_tm = get(c, "terminal_map", String[])
        tm = _index_strings(raw_tm) ? string.(raw_tm) : String[]
        if length(tm) != arity
            n_inv_issues += 1
            push!(findings, Finding(WARNING, "W.SPEC.INV_TMAP_ARITY", :spec,
                :ibr, id,
                "IBR '$id': topology $topo requires $arity terminal(s), " *
                "terminal_map has $(length(tm))." *
                (topo == "THREE_LEG" && length(tm) == 2 ?
                 " It is built as one line-to-line coil across the pair." : ""),
                merge(_index_evidence(_device_index_context(net,"ibr",id,c;roles=case_roles)),
                    Dict{String,Any}("arity"=>length(tm),"field"=>"terminal_map",
                        "expected_lengths"=>[arity],"indexing_domain"=>"connection_terminals",
                        "observed_shape"=>_index_shape(raw_tm)))))
        end
        if length(unique(tm)) < length(tm)
            dups = [t for t in unique(tm) if count(==(t), tm) > 1]
            n_inv_issues += 1
            push!(findings, Finding(ERROR, "E.SPEC.DUPLICATE_TERMINAL", :spec,
                :ibr, id,
                "IBR '$id' has duplicate terminal(s) in terminal_map " *
                "$(tm): $(join(dups, ", ")).",
                Dict{String,Any}("terminal_map" => tm, "duplicates" => dups)))
        end
    end
    result["n_ibr_issues"] = n_inv_issues
    n_issues += n_inv_issues

    # --- terminal map conventions ---
    _check_terminal_map_conventions!(net, findings, result)

    # --- linecode matrix storage: full row-first vs upper-triangular ---
    triangular = String[]
    for (id, lc) in get(net, "linecode", Dict())
        lc isa Dict || continue
        for prefix in ("R_series_", "X_series_")
            entries = Set{Tuple{Int,Int}}()
            n = 0
            for k in keys(lc)
                startswith(k, prefix) || continue
                m = match(r"^(\d+)_(\d+)$", k[length(prefix)+1:end])
                m === nothing && continue
                i, j = parse(Int, m[1]), parse(Int, m[2])
                push!(entries, (i, j))
                n = max(n, i, j)
            end
            n == 0 && continue
            # triangular shorthand: some entries missing, but every missing
            # (i,j) has its transpose present
            mirrored = all(((i, j) in entries) || ((j, i) in entries)
                           for i in 1:n, j in 1:n)
            if length(entries) < n^2 && mirrored
                push!(triangular, id)
                break
            end
        end
    end
    unique!(triangular)
    if !isempty(triangular)
        push!(findings, Finding(INFO, "I.SPEC.MATRIX_TRIANGULAR", :spec,
            :linecode, nothing,
            "$(length(triangular)) linecode(s) store impedance matrices " *
            "upper-triangular; spec §4.1.1 defines full row-first storage: " *
            "$(join(sort(triangular), ", ")).",
            Dict{String,Any}("linecodes" => sort(triangular))))
    end
    result["n_triangular_linecodes"] = length(triangular)
    result["n_conformance_issues"]   = n_issues

    # --- DC network structural conformance ---
    _check_dc_conformance!(net, findings)

    result
end

# ---------------------------------------------------------------------------
# Terminal map convention checks
# ---------------------------------------------------------------------------
#
# Nodal role checks use the same context as the dimension checks. Single-phase
# pairs may be reversed; WYE/FOUR_LEG resolve their neutral independently of map
# position. THREE_LEG cannot carry neutral, and FOUR_LEG needs a neutral return.
# E.TMAP.PHASE_TO_NEUTRAL retains the all-neutral/repeated-neutral misuse class.
# E.TMAP.DEVICE_ROLES covers unsupported earth conductors or a missing IBR return.
# Branch/winding role rules live in connection_maps.jl; informational order
# diagnostics below are retained independently of semantic validity.
#
#  I.TMAP.CROSS_PHASE_LINE — terminal_map_from != terminal_map_to on a line
#    or switch, implying cross-phase / transposed wiring.
#
#  I.TMAP.PERMUTED_ORDER — the terminal map entries appear in a different
#    relative order than they do in the bus's terminal_names (permuted
#    connection). Phase subsetting is fine; only ordering is flagged.
#    Transformers are exempt.

#
# Elements that the columns clear are skipped; the others are judged on their records.

# Whether a load or generator has a known configuration (or none) and a terminal map
# that suits it: different terminals of the right number, with the neutral where the
# configuration needs one.
function _has_sound_configuration(t::NetworkTables, plain, kind, table, i)
    _is_shown_in_full(t, kind, i, ("configuration",)) || return false
    configuration = table.configuration[i]
    configuration === nothing && return true
    _is_resolved(t, kind, "terminal_map", table.bus, table.terminal_map, i) || return false
    nodes = table.terminal_map[i]
    _all_plain(plain, nodes) && allunique(nodes) &&
        length(nodes) == get(_CONFIG_ARITY, configuration, 0) || return false
    return length(nodes) - _n_phases(plain, nodes) == (configuration == "DELTA" ? 0 : 1)
end

# Node numbers follow the order of `terminal_names`, so a map without repetitions is in
# that order when its numbers increase.
_is_in_bus_order(t::NetworkTables, bus, nodes) =
    _is_shown_in_full(t, :bus, bus, ("terminal_names",)) && issorted(nodes; lt=<=)

function _has_sound_map(t::NetworkTables, plain, kind, table, i)
    _is_resolved(t, kind, "terminal_map", table.bus, table.terminal_map, i) || return false
    nodes = table.terminal_map[i]
    _is_in_bus_order(t, table.bus[i], nodes) || return false
    kind === :shunt && return true
    _all_plain(plain, nodes) || return false
    n_neutral = length(nodes) - _n_phases(plain, nodes)
    return n_neutral == 0 ||
        n_neutral == 1 && length(nodes) > 1 && table.configuration[i] != "DELTA"
end

function _joins_equal_labels(t::NetworkTables, kind, table, i)
    _is_resolved(t, kind, "terminal_map_from", table.bus_from, table.terminal_map_from, i) &&
        _is_resolved(t, kind, "terminal_map_to", table.bus_to, table.terminal_map_to, i) || return false
    from, to = table.terminal_map_from[i], table.terminal_map_to[i]
    code = t.node.terminal.code
    return length(from) == length(to) && all(k -> code[from[k]] == code[to[k]], eachindex(from)) &&
        _is_in_bus_order(t, table.bus_from[i], from) && _is_in_bus_order(t, table.bus_to[i], to)
end

# Whether `key` is the entry `G_i_j` or `B_i_j` of a matrix with `n` rows.
function _is_entry_within(key::String, n)
    i, j, canonical = _matrix_key_indices(key, startswith(key, "G") ? "G_" : "B_")
    return canonical && 1 <= i <= n && 1 <= j <= n
end

function _check_terminal_map_conventions!(net, findings, result)
    buses = get(net, "bus", Dict())
    case_roles = _index_roles(net)
    t = _topology_tables(net)
    plain = _plain_nodes(t, case_roles)

    # Helper: neutral terminal name for a bus (nothing if not identified)
    bus_neutral(bid) = begin
        b = get(buses, bid, nothing)
        b isa Dict && case_roles !== nothing ?
            _table_bus_neutral(_index_neutral_table(net,case_roles),net,bid) : nothing
    end

    # Helper: relative order of terminals as they appear in terminal_names
    # Returns true if `tm` entries appear in the same relative order as in
    # `terminal_names` (subsequence check, ignoring elements not in tm).
    function _ordered_subsequence(tm, terminal_names)
        # Filter terminal_names to only those appearing in tm, then check
        # if that filtered list equals tm.
        tm_set = Set(tm)
        filtered = [t for t in terminal_names if t in tm_set]
        filtered == tm
    end

    n_phase_neutral = 0
    n_cross_phase   = 0
    n_permuted      = 0

    # ── Nodal elements ───────────────────────────────────────────────────────
    # Shunts are exempt from the "all entries neutral" check: a shunt whose
    # terminal_map is purely ["n"] is a neutral-to-ground admittance (NER/
    # grounding impedance), which is a standard and legitimate earthing model.
    for (kind, table) in ((:load,t.load), (:generator,t.generator), (:shunt,t.shunt),
                          (:voltage_source,t.voltage_source), (:ibr,t.ibr))
        comp_type=String(kind)
        for (i,id) in enumerate(table.id)
            kind!==:ibr && _has_sound_map(t,plain,kind,table,i) && continue
            c=net[comp_type][id]
            c isa Dict || continue
            bid=get(c,"bus",nothing); bid isa AbstractString || continue
            tm=get(c,"terminal_map",String[]); _index_strings(tm) || continue
            isempty(tm) && continue
            ctx=_device_index_context(net,comp_type,id,c;roles=case_roles)
            roles=ctx.roles
            if ctx.reason=="unsupported_earth_conductor" && comp_type!="shunt"
                push!(findings,Finding(ERROR,"E.TMAP.DEVICE_ROLES",:spec,Symbol(comp_type),id,
                    "$comp_type '$id': this device model does not support an earth conductor.",_index_evidence(ctx)))
            elseif ctx.reason===nothing
                nn=bus_neutral(bid); cfg=get(c,"configuration",nothing)
                topo=get(c,"topology",nothing)
                neutral_positions=findall(==("neutral"),roles)
                if comp_type=="ibr" && topo=="FOUR_LEG" && length(neutral_positions)!=1
                    push!(findings,Finding(ERROR,"E.TMAP.DEVICE_ROLES",:spec,:ibr,id,
                        "IBR '$id': FOUR_LEG requires one identified neutral return.",
                        merge(_index_evidence(ctx),Dict{String,Any}("reason"=>"four_leg_neutral_required"))))
                end
                # A two-terminal single-phase coil accepts either orientation.
                # WYE/FOUR_LEG phase arrays follow map order with neutral removed.
                # Retain DELTA's historical TMAP finding as well as its existing
                # configuration-specific finding for stable-code consumers.
                bad = if comp_type=="shunt"
                    Int[]
                elseif cfg=="DELTA"
                    neutral_positions
                elseif all(==("neutral"),roles)
                    neutral_positions
                elseif comp_type=="ibr" && topo=="THREE_LEG"
                    neutral_positions
                elseif length(neutral_positions)>1
                    neutral_positions[1:end-1]
                else
                    Int[]
                end
                if !isempty(bad)
                    n_phase_neutral+=1
                    push!(findings,Finding(ERROR,"E.TMAP.PHASE_TO_NEUTRAL",:spec,Symbol(comp_type),id,
                        "$comp_type '$id': neutral occupies an unsupported device position.",
                        merge(_index_evidence(ctx),Dict{String,Any}("neutral"=>nn,"positions"=>bad,
                            "indexing_domain"=>"connection_terminals"))))
                end
            end
            b=get(buses,bid,nothing); b isa Dict || continue
            tn=get(b,"terminal_names",String[]); _index_strings(tn) || continue
            if !_ordered_subsequence(tm,tn)
                n_permuted+=1
                push!(findings,Finding(INFO,"I.TMAP.PERMUTED_ORDER",:spec,Symbol(comp_type),id,
                    "$comp_type '$id': terminal_map order differs from bus '$bid'.",
                    merge(_index_evidence(ctx),Dict{String,Any}("terminal_names"=>tn))))
            end
        end
    end

    # ── Lines and switches ────────────────────────────────────────────────────
    for (kind, table) in ((:line, t.line), (:switch, t.switch))
        comp_type = String(kind)
        for (i, id) in enumerate(table.id)
            _joins_equal_labels(t, kind, table, i) && continue
            c = net[comp_type][id]
            c isa Dict || continue

            tmf=get(c,"terminal_map_from",nothing); tmt=get(c,"terminal_map_to",nothing)
            (_index_strings(tmf) && _index_strings(tmt)) || continue

            # Cross-phase check
            if !isempty(tmf) && !isempty(tmt) && tmf != tmt
                n_cross_phase += 1
                push!(findings, Finding(INFO, "I.TMAP.CROSS_PHASE_LINE", :spec,
                    Symbol(comp_type), id,
                    "$comp_type '$id' has different from/to terminal maps " *
                    "(from=$tmf, to=$tmt) — implies cross-phase or transposed " *
                    "wiring, which is rare in distribution networks.",
                    Dict{String,Any}("terminal_map_from" => tmf,
                                     "terminal_map_to"   => tmt)))
            end

            # Ordering check on each end against bus terminal_names
            for (tm, bus_key) in ((tmf, "bus_from"), (tmt, "bus_to"))
                bid = get(c, bus_key, nothing)
                bid isa AbstractString || continue
                b = get(buses, bid, nothing)
                b isa Dict || continue
                tn = get(b, "terminal_names", String[])
                _index_strings(tn) || continue
                (isempty(tn) || isempty(tm)) && continue
                if !_ordered_subsequence(tm, tn)
                    n_permuted += 1
                    push!(findings, Finding(INFO, "I.TMAP.PERMUTED_ORDER", :spec,
                        Symbol(comp_type), id,
                        "$comp_type '$id' terminal map $tm is a permutation of " *
                        "the expected order from bus '$bid' terminal_names $tn.",
                        Dict{String,Any}("bus" => bid, "terminal_map" => tm,
                                         "terminal_names" => tn)))
                end
            end
        end
    end

    result["n_phase_to_neutral"] = count(f -> f.code=="E.TMAP.PHASE_TO_NEUTRAL" && f.section==:spec, findings)
    result["n_cross_phase_lines"] = n_cross_phase
    result["n_permuted_terminal_maps"] = n_permuted
end

"""
    benchmark_readiness_check(net, findings) -> Dict{String,Any}

Assess whether the case defines a non-trivial, well-posed OPF benchmark per
the TF spec (generation-cost objective, Eq. 135), and list the augmentation
steps needed to make it one. Also flags degeneracy risks that could cause
primal non-uniqueness or flat objective directions.
"""
function benchmark_readiness_check(net::Dict{String,Any},
                                    findings::Vector{Finding})::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> benchmark_readiness_check(net, findings))
    net = _with_readable_numbers(net)
    result = Dict{String,Any}()
    suggestions = String[]

    # --- objective well-posedness ---
    # The voltage source is the network's priced current slack; a generator with
    # a cost is dispatchable generation. The objective is well-posed if either
    # carries a cost. (Legacy `_slack` generators are still recognized.)
    gens = get(net, "generator", Dict())
    with_cost = [id for (id, g) in gens if g isa Dict && haskey(g, "cost")]
    non_slack = [id for id in with_cost if !get(gens[id], "_slack", false)]
    srcs = get(net, "voltage_source", Dict())
    src_with_cost = [id for (id, vs) in srcs if vs isa Dict && haskey(vs, "cost")]
    has_slack_cost = !isempty(src_with_cost) ||
                     any(id -> get(gens[id], "_slack", false), with_cost)
    # IBRs (inverter-based resources) are dispatchable DERs too. A STATCOM-type
    # IBR has no active source, but it can still be a priced/dispatchable Q
    # resource; here we only count IBRs that contribute active capacity so the
    # "only slack — dispatch is trivial" suggestion clears once a real DER fleet
    # (e.g. a PV IBR fleet) exists.
    ibrs = get(net, "ibr", Dict())
    ibr_dispatch = [id for (id, inv) in ibrs
                    if inv isa Dict &&
                       !(get(inv, "prime_mover", nothing) in ("STATCOM", "DSTATCOM"))]
    result["n_generators"]        = length(gens)
    result["n_ibrs"]              = length(ibrs)
    result["n_with_cost"]         = length(with_cost)
    result["objective_wellposed"] = !isempty(with_cost) || !isempty(src_with_cost)
    # "Only slack generation" = the objective is well-posed but the only priced
    # element is the slack source and there is no dispatchable DER fleet —
    # dispatch is trivial (loss minimization).
    result["only_slack_generation"] =
        result["objective_wellposed"] && isempty(non_slack) &&
        isempty(ibr_dispatch) && has_slack_cost

    if !result["objective_wellposed"]
        push!(suggestions,
            "no priced slack or generator — the generation-cost objective is " *
            "degenerate; add a cost to the voltage source at the source bus " *
            "(augment_case does this by default) or dispatchable DERs")
    elseif isempty(non_slack) && isempty(ibr_dispatch)
        push!(suggestions,
            "only slack generation — dispatch is trivial (loss minimization); " *
            "add dispatchable DERs with diverse costs and p/q bounds")
    end

    # --- voltage bound coverage, incl. the spec's richer bound types ---
    buses = get(net, "bus", Dict())
    case_roles = _index_roles(net)
    n_buses = length(buses)
    n_vb   = count(b -> haskey(b, "v_min")    || haskey(b, "v_max"),    values(buses))
    n_vpn  = count(b -> haskey(b, "vpn_min")  || haskey(b, "vpn_max"),  values(buses))
    n_vpp  = count(b -> haskey(b, "vpp_min")  || haskey(b, "vpp_max"),  values(buses))
    n_vpos = count(b -> haskey(b, "vpos_min") || haskey(b, "vpos_max"), values(buses))
    n_any  = count(_has_voltage_magnitude_bound, values(buses))
    result["pct_v_bounds"]   = n_buses > 0 ? round(100.0 * n_vb / n_buses, digits=1) : 0.0
    result["pct_voltage_magnitude_bounds"] =
        n_buses > 0 ? round(100.0 * n_any / n_buses, digits=1) : 0.0
    result["n_vpn_bounds"]   = n_vpn
    result["n_vpp_bounds"]   = n_vpp
    result["n_vpos_bounds"]  = n_vpos

    # Phase-to-neutral, phase-to-phase and positive-sequence bounds also
    # constrain voltage magnitude; only a case with none of them is unconstrained.
    if n_buses > 0 && n_any == 0
        push!(suggestions,
            "no voltage magnitude bounds on any bus — voltage is " *
            "unconstrained; add v_min/v_max (phase-to-ground)")
    end
    if n_buses > 0 && n_vpos == 0 && n_vpn == 0
        push!(suggestions,
            "no phase-to-neutral or sequence voltage bounds (vpn_*/vpos_*) — " *
            "sequence bounds also improve solver robustness for 4-wire OPF")
    end

    # --- thermal limit coverage ---
    lines     = get(net, "line", Dict())
    linecodes = get(net, "linecode", Dict())
    n_lines = length(lines)
    n_thermal = count(lines) do (_, l)
        lc = get(linecodes, string(get(l, "linecode", "")), Dict())
        haskey(l, "i_max") || haskey(l, "s_max") ||
        haskey(lc, "i_max") || haskey(lc, "s_max")
    end
    result["pct_thermal_limits"] = n_lines > 0 ?
        round(100.0 * n_thermal / n_lines, digits=1) : 0.0
    if n_lines > 0 && n_thermal < n_lines
        push!(suggestions,
            "$(n_lines - n_thermal) of $n_lines lines lack thermal limits — " *
            "add i_max/s_max (e.g. correlated with conductor cross-section)")
    end

    result["suggestions"] = suggestions
    if !isempty(suggestions)
        push!(findings, Finding(INFO, "I.BENCH.AUGMENTATION", :benchmark,
            :network, nothing,
            "Case needs augmentation to be a non-trivial OPF benchmark: " *
            join(suggestions, "; ") * ".",
            Dict{String,Any}("suggestions" => suggestions)))
    end

    # ── Degeneracy risk flags ────────────────────────────────────────────────

    # Helper: is a generator dispatchable (p_min strictly below p_max on at
    # least one phase)?
    function _is_dispatchable(g)
        g isa Dict || return false
        pmn = Float64.(get(g, "p_min", Float64[]))
        pmx = Float64.(get(g, "p_max", Float64[]))
        isempty(pmx) && return false
        any(i -> length(pmn) >= i && pmx[i] - pmn[i] > 0.0, eachindex(pmx))
    end

    # (1) Generators with no degrees of freedom (p_min == p_max on every phase)
    no_dof = String[]
    for (id, g) in gens
        g isa Dict || continue
        pmn = Float64.(get(g, "p_min", Float64[]))
        pmx = Float64.(get(g, "p_max", Float64[]))
        isempty(pmx) && continue
        n_ph = length(pmx)
        if all(i -> length(pmn) >= i && pmx[i] ≈ pmn[i], 1:n_ph)
            push!(no_dof, id)
        end
    end
    result["n_gen_no_dof"] = length(no_dof)
    if !isempty(no_dof)
        push!(findings, Finding(WARNING, "W.BENCH.GEN_NO_DOF", :benchmark,
            :generator, nothing,
            "$(length(no_dof)) generator(s) have p_min ≈ p_max on all phases — " *
            "fixed output, not dispatchable: $(join(sort(no_dof), ", ")).",
            Dict{String,Any}("generators" => sort(no_dof))))
    end

    # (2) Zero direct cost is a screening signal, not a feasible flat direction.
    zero_cost = String[]
    for (id, g) in gens
        g isa Dict || continue
        _is_dispatchable(g) || continue   # fixed generators can't move anyway
        cost = Float64.(get(g, "cost", Float64[]))
        if !isempty(cost) && all(c -> c ≈ 0.0, cost)
            push!(zero_cost, id)
        end
    end
    result["n_gen_zero_cost"] = length(zero_cost)
    if !isempty(zero_cost)
        push!(findings, Finding(WARNING, "W.BENCH.GEN_ZERO_COST", :benchmark,
            :generator, nothing,
            "$(length(zero_cost)) dispatchable generator(s) have cost = 0 — " *
            "check dispatch sensitivity; zero direct cost alone does not establish non-uniqueness: " *
            "$(join(sort(zero_cost), ", ")).",
            Dict{String,Any}("generators" => sort(zero_cost))))
    end

    # (3) Same-cost dispatchable generators on the same bus or one hop away
    #     (screening only: network losses and constraints can distinguish dispatch)
    bus_adj = Dict{String,Set{String}}()
    for (_, l) in lines
        f = get(l, "bus_from", nothing); t = get(l, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) || continue
        push!(get!(bus_adj, f, Set{String}()), t)
        push!(get!(bus_adj, t, Set{String}()), f)
    end
    for (_, sw) in get(net, "switch", Dict())
        get(sw, "open_switch", false) && continue
        f = get(sw, "bus_from", nothing); t = get(sw, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) || continue
        push!(get!(bus_adj, f, Set{String}()), t)
        push!(get!(bus_adj, t, Set{String}()), f)
    end

    disp_gens = [(id, g) for (id, g) in gens if g isa Dict && _is_dispatchable(g)]
    same_cost_pairs = Tuple{String,String,Float64}[]
    # Generators by bus, so that each one is compared only with those on its own
    # and adjacent buses, not with every other generator of the network.
    gens_at = Dict{Any,Vector{Int}}()
    for (i, (_, g)) in enumerate(disp_gens)
        push!(get!(gens_at, get(g, "bus", ""), Int[]), i)
    end
    function later_neighbors(i)
        bus = get(disp_gens[i][2], "bus", "")
        js = filter(>(i), gens_at[bus])
        for nb in get(bus_adj, bus, ())
            nb == bus || append!(js, Iterators.filter(>(i), get(gens_at, nb, ())))
        end
        sort!(js)
    end
    for i in eachindex(disp_gens), j in later_neighbors(i)
        id_a, ga = disp_gens[i]
        id_b, gb = disp_gens[j]
        cost_a = Float64.(get(ga, "cost", Float64[]))
        cost_b = Float64.(get(gb, "cost", Float64[]))
        (isempty(cost_a) || isempty(cost_b)) && continue
        # Compare first (representative) cost coefficient
        abs(cost_a[1] - cost_b[1]) > 1e-12 * max(abs(cost_a[1]), 1.0) && continue
        push!(same_cost_pairs, (id_a, id_b, cost_a[1]))
    end
    result["n_same_cost_gen_pairs"] = length(same_cost_pairs)
    if !isempty(same_cost_pairs)
        pair_strs = ["($a, $b)" for (a, b, _) in same_cost_pairs]
        push!(findings, Finding(WARNING, "W.BENCH.GEN_DEGENERATE_COST", :benchmark,
            :generator, nothing,
            "$(length(same_cost_pairs)) pair(s) of dispatchable generators share " *
            "the same cost and are electrically close (same bus or one hop) — " *
            "check for interchangeable controls; non-uniqueness is not established: $(join(pair_strs, ", ")).",
            Dict{String,Any}("pairs" => [[a, b] for (a, b, _) in same_cost_pairs])))
    end

    # (4) Loads with zero p_nom entries
    zero_pnom_loads = String[]
    for (id, l) in get(net, "load", Dict())
        l isa Dict || continue
        pnom = Float64.(get(l, "p_nom", Float64[]))
        if !isempty(pnom) && all(p -> p ≈ 0.0, pnom)
            push!(zero_pnom_loads, id)
        end
    end
    result["n_loads_zero_pnom"] = length(zero_pnom_loads)
    if !isempty(zero_pnom_loads)
        push!(findings, Finding(INFO, "I.BENCH.LOAD_ZERO_PNOM", :benchmark,
            :load, nothing,
            "$(length(zero_pnom_loads)) load(s) have p_nom = 0 on all phases — " *
            "these loads impose no real power demand: " *
            "$(join(sort(zero_pnom_loads), ", ")).",
            Dict{String,Any}("loads" => sort(zero_pnom_loads))))
    end

    result
end

# Structural conformance for the DC network objects (dc_bus / dc_branch /
# dc_terminal_map). DC voltage is signed-vs-earth; a dc_bus carries 1, 2, or 3
# wires (monopole / monopole+return / bipole). A dc_branch is a 1/2/3-conductor
# link whose from/to terminal maps and per-conductor resistance must agree in
# length and resolve to terminals not exceeding either endpoint's wire count.
function _check_dc_conformance!(net::Dict{String,Any}, findings::Vector{Finding})
    dc_buses = get(net, "dc_bus", Dict())
    nwire(b) = length(get(get(dc_buses, b, Dict()), "terminal_names", String[]))

    dup_check(comp_type, id, tm) = begin
        tm = Vector{String}(string.(tm))
        if length(unique(tm)) < length(tm)
            dups = [t for t in unique(tm) if count(==(t), tm) > 1]
            push!(findings, Finding(ERROR, "E.SPEC.DUPLICATE_DC_TERMINAL", :spec,
                Symbol(comp_type), id,
                "$comp_type '$id' has duplicate terminal(s) in a DC terminal map " *
                "$(tm): $(join(dups, ", ")).",
                Dict{String,Any}("terminal_map" => tm, "duplicates" => dups)))
        end
    end

    for (id, b) in dc_buses
        b isa Dict || continue
        n = length(get(b, "terminal_names", String[]))
        if !(n in (1, 2, 3))
            push!(findings, Finding(ERROR, "E.SPEC.DC_BUS_ARITY", :spec,
                :dc_bus, id,
                "dc_bus '$id' has $n terminal(s); a DC bus must have 1 " *
                "(monopole/earth return), 2 (pole+return), or 3 (bipole) wires.",
                Dict{String,Any}("arity" => n)))
        end
    end

    for (id, br) in get(net, "dc_branch", Dict())
        br isa Dict || continue
        tmf = Vector{String}(string.(get(br, "terminal_map_from", String[])))
        tmt = Vector{String}(string.(get(br, "terminal_map_to",   String[])))
        r   = get(br, "r", nothing)
        rlen = r isa AbstractVector ? length(r) : (r === nothing ? -1 : 1)
        if length(tmf) != length(tmt)
            push!(findings, Finding(ERROR, "E.SPEC.DC_BRANCH_ARITY", :spec,
                :dc_branch, id,
                "dc_branch '$id': terminal_map_from ($(length(tmf))) and " *
                "terminal_map_to ($(length(tmt))) must have equal length.",
                Dict{String,Any}("from" => length(tmf), "to" => length(tmt))))
        elseif rlen >= 0 && rlen != length(tmf)
            push!(findings, Finding(ERROR, "E.SPEC.DC_BRANCH_R_DIM", :spec,
                :dc_branch, id,
                "dc_branch '$id': r has $rlen entry(ies) but the branch has " *
                "$(length(tmf)) conductor(s).",
                Dict{String,Any}("r_len" => rlen, "conductors" => length(tmf))))
        end
        dup_check("dc_branch", id, tmf)
        dup_check("dc_branch", id, tmt)
    end

    for (id, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        haskey(inv, "dc_bus") || continue
        b  = get(inv, "dc_bus", nothing)
        tm = Vector{String}(string.(get(inv, "dc_terminal_map", String[])))
        if isempty(tm)
            push!(findings, Finding(ERROR, "E.SPEC.DC_PORT_MISSING_MAP", :spec,
                :ibr, id,
                "IBR '$id' references dc_bus '$b' but has no dc_terminal_map.",
                Dict{String,Any}("dc_bus" => b)))
        elseif b isa AbstractString && nwire(b) > 0 && length(tm) > nwire(b)
            push!(findings, Finding(ERROR, "E.SPEC.DC_PORT_ARITY", :spec,
                :ibr, id,
                "IBR '$id' DC port spans $(length(tm)) terminal(s) but dc_bus " *
                "'$b' has only $(nwire(b)) wire(s).",
                Dict{String,Any}("port" => length(tm), "wires" => nwire(b))))
        end
        dup_check("ibr", id, tm)
    end
end

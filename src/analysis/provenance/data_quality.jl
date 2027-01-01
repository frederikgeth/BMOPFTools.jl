# Data quality checks: shunt signs, voltage bound consistency/redundancy/overlap,
# i_max completeness, OpenDSS default fingerprints, and regulator patterns.

# ---------------------------------------------------------------------------
# Bus shunt sign/definiteness checks
# ---------------------------------------------------------------------------

"""
Sign/definiteness checks on bus-shunt admittance matrices: reciprocity and
G-block passivity. The B block carries no sign constraint (grounding
reactors are negative, capacitor banks positive), only symmetry.
"""
function _check_bus_shunts(net::Dict{String,Any}, findings::Vector{Finding})
    for (id, s) in get(net, "shunt", Dict())
        s isa Dict || continue
        for (prefix, isG) in (("G_", true), ("B_", false))
            M = _pattern_keys_to_matrix(s, prefix)
            M isa AbstractMatrix && _all_finite(M) || continue
            scaleM = max(maximum(abs.(M)), 1e-300)
            if maximum(abs.(M - transpose(M))) / scaleM > 1e-6
                push!(findings, Finding(ERROR, "E.PROV.NONRECIPROCAL",
                    :provenance, :shunt, id,
                    "Shunt '$id' $(prefix)block is not symmetric — violates " *
                    "reciprocity (note: a delta capacitor bank's admittance is " *
                    "Y·(M∆)ᵀM∆, which is symmetric).", nothing))
            end
            if isG
                if _is_negative_conductance(M)
                    push!(findings, Finding(WARNING, "W.PROV.NEGATIVE_G",
                        :provenance, :shunt, id,
                        "Shunt '$id' conductance block is not positive " *
                        "semidefinite; the OPF uses it as given, and the " *
                        "shunt can generate power.",
                        nothing))
                end
            end
        end
    end
end

# ---------------------------------------------------------------------------
# Capacitor-bank detection
# ---------------------------------------------------------------------------
# A fixed capacitor bank, when carried as a generic `shunt`, is a purely
# capacitive admittance: no conductance (G ≈ 0) and a positive susceptance
# (`B = ωC > 0`; a reactor would be negative). Flag such shunts so they can be
# promoted to a first-class `capacitor` (nameplate q_rated/v_nom), optionally
# via the `apply_shunt_to_capacitor` fix pass.
function _check_capacitor_like_shunts(net::Dict{String,Any},
                                      findings::Vector{Finding})::Dict{String,Any}
    affected = String[]
    for (id, s) in get(net, "shunt", Dict())
        s isa Dict || continue
        B = _pattern_keys_to_matrix(s, "B_")
        B isa AbstractMatrix || continue
        G = _pattern_keys_to_matrix(s, "G_")
        bscale = max(maximum(abs, B), 1e-30)
        gmax   = G isa AbstractMatrix ? maximum(abs, G) : 0.0
        bdiag  = [B[i, i] for i in 1:size(B, 1)]
        # No conductance, and every diagonal susceptance strictly positive
        # (capacitive). Mixed/inductive banks (any negative diagonal) are excluded.
        (gmax <= 1e-9 * bscale && all(x -> x > 1e-12 * bscale, bdiag)) || continue
        push!(affected, id)
        push!(findings, Finding(INFO, "I.PROV.SHUNT_LIKELY_CAPACITOR", :provenance,
            :shunt, id,
            "Shunt '$id' is purely capacitive (no conductance, positive diagonal " *
            "susceptance) — it looks like a fixed capacitor bank. Consider modeling " *
            "it as a first-class `capacitor` (nameplate q_rated/v_nom); the fix " *
            "recipe can convert phase-to-ground banks automatically with " *
            "`FixRecipe(apply_shunt_to_capacitor = true)`.",
            Dict{String,Any}("b_diag" => bdiag, "g_max" => gmax)))
    end
    Dict{String,Any}("n" => length(affected), "ids" => affected)
end

# Mirror of the capacitor check: a shunt with no conductance (G ≈ 0) and a
# strictly NEGATIVE diagonal susceptance is a reactor (B = −1/ωL < 0) carried as
# a generic admittance. Surfacing it keeps the asset identity explicit (a reactor
# is a distinct device from a capacitor or a generic shunt).
function _check_reactor_like_shunts(net::Dict{String,Any},
                                    findings::Vector{Finding})::Dict{String,Any}
    affected = String[]
    for (id, s) in get(net, "shunt", Dict())
        s isa Dict || continue
        B = _pattern_keys_to_matrix(s, "B_")
        B isa AbstractMatrix || continue
        G = _pattern_keys_to_matrix(s, "G_")
        bscale = max(maximum(abs, B), 1e-30)
        gmax   = G isa AbstractMatrix ? maximum(abs, G) : 0.0
        bdiag  = [B[i, i] for i in 1:size(B, 1)]
        (gmax <= 1e-9 * bscale && all(x -> x < -1e-12 * bscale, bdiag)) || continue
        push!(affected, id)
        push!(findings, Finding(INFO, "I.PROV.SHUNT_LIKELY_REACTOR", :provenance,
            :shunt, id,
            "Shunt '$id' is purely inductive (no conductance, negative diagonal " *
            "susceptance) — it looks like a shunt reactor, a distinct asset from a " *
            "capacitor bank or a generic shunt. Keep its identity explicit and " *
            "verify the sign convention.",
            Dict{String,Any}("b_diag" => bdiag, "g_max" => gmax)))
    end
    Dict{String,Any}("n" => length(affected), "ids" => affected)
end

# A `line` whose two endpoint buses are assigned different nominal voltage levels
# cannot physically be a line — a line does not change voltage level. It is a
# transformer that was elided into the per-unit line model (textbook "the
# transformer disappears in per-unit"), or a data error. `bus_voltage_map` comes
# from `voltage_level_analysis`; a level ratio beyond `tol` (default 5 %) flags.
# A neutral-only line (for example, a primary-to-secondary neutral bond) carries
# no phase conductor, so its endpoint levels do not make it an elided transformer.
function _check_line_voltage_level_bridges(net::Dict{String,Any},
                                           findings::Vector{Finding},
                                           bus_voltage_map::AbstractDict;
                                           tol::Float64 = 0.05)::Dict{String,Any}
    affected = String[]
    roles = _index_roles(net)
    for (id, l) in get(net, "line", Dict())
        l isa Dict || continue
        _neutral_only_branch(l, roles) && continue
        bf = get(l, "bus_from", nothing); bt = get(l, "bus_to", nothing)
        (bf isa AbstractString && bt isa AbstractString) || continue
        vf = get(bus_voltage_map, string(bf), nothing)
        vt = get(bus_voltage_map, string(bt), nothing)
        (vf isa Number && vt isa Number && vf > 0 && vt > 0) || continue
        ratio = max(vf / vt, vt / vf)
        ratio > 1 + tol || continue
        push!(affected, id)
        push!(findings, Finding(WARNING, "W.PROV.LINE_BRIDGES_VOLTAGE_LEVELS",
            :provenance, :line, id,
            "Line '$id' joins buses at different nominal voltages " *
            "($(round(Float64(vf), digits=1)) V and $(round(Float64(vt), digits=1)) V, " *
            "ratio $(round(ratio, digits=2)):1). A line does not change voltage " *
            "level — this is a transformer elided into the per-unit line model, or " *
            "a data error. Model it as a `transformer`.",
            Dict{String,Any}("bus_from" => string(bf), "bus_to" => string(bt),
                             "v_from" => Float64(vf), "v_to" => Float64(vt))))
    end
    Dict{String,Any}("n" => length(affected), "ids" => affected)
end

# ---------------------------------------------------------------------------
# Voltage bound checks
# ---------------------------------------------------------------------------

function _check_bus_voltage_bound_redundancy(net::Dict{String,Any},
                                              findings::Vector{Finding})::Dict{String,Any}
    affected = String[]
    for (bid, bus) in get(net, "bus", Dict())
        has_ground = get(bus, "v_min",   nothing) !== nothing ||
                     get(bus, "v_max",   nothing) !== nothing
        has_pn     = get(bus, "vpn_min", nothing) !== nothing ||
                     get(bus, "vpn_max", nothing) !== nothing
        (has_ground && has_pn) || continue

        grounded_set = Set(string.(get(bus, "perfectly_grounded_terminals", String[])))
        nt = _neutral_terminal(bus)
        (nt !== nothing && nt in grounded_set) || continue

        push!(affected, bid)
        push!(findings, Finding(WARNING, "W.PROV.REDUNDANT_VOLTAGE_BOUNDS",
            :provenance, :bus, bid,
            "Bus '$bid' has both phase-to-ground (`v_min`/`v_max`) and " *
            "phase-to-neutral (`vpn_min`/`vpn_max`) voltage bounds, but its " *
            "neutral terminal '$nt' is perfectly grounded — the two sets of " *
            "bounds are equivalent. Remove one to avoid duplicate constraints.",
            Dict{String,Any}("neutral_terminal" => nt)))
    end
    Dict{String,Any}("n" => length(affected), "ids" => affected)
end

function _check_i_max_completeness(net::Dict{String,Any},
                                    findings::Vector{Finding})::Dict{String,Any}
    linecodes  = get(net, "linecode", Dict())

    # Lines: a thermal limit may sit on the LINE (i_max / s_max, which override
    # the linecode) or on the LINECODE (i_max / s_max), matching the OPF's
    # precedence. The branch is only unprotected when none of the four is present.
    # Element-level effective value: the line's field if set, else the linecode's.
    _eff(line, lc, key) = begin
        v = get(line, key, nothing)
        v !== nothing ? v : (lc === nothing ? nothing : get(lc, key, nothing))
    end
    incomplete_lines = String[]
    absent_lines     = String[]
    for (lid, line) in get(net, "line", Dict())
        lcid  = get(line, "linecode", nothing)
        lc    = lcid === nothing ? nothing : get(linecodes, lcid, nothing)
        i_max = _eff(line, lc, "i_max")
        s_max = _eff(line, lc, "s_max")
        if i_max === nothing && s_max === nothing
            push!(absent_lines, lid)   # no thermal limit anywhere on this branch
            continue
        end

        # Per-conductor completeness applies to the effective i_max (a scalar
        # applies to every conductor); an s_max-only branch is limited by its
        # apparent-power cap and is not flagged here.
        n_fr = length(get(line, "terminal_map_from", String[]))
        n_to = length(get(line, "terminal_map_to",   String[]))
        n_c  = min(n_fr, n_to)
        i_max isa AbstractVector && length(i_max) < n_c && push!(incomplete_lines, lid)
    end
    if !isempty(incomplete_lines)
        push!(findings, Finding(WARNING, "W.PROV.I_MAX_INCOMPLETE",
            :provenance, :line, nothing,
            "$(length(incomplete_lines)) line(s) have fewer `i_max` entries in their " *
            "linecode than conductors — current limits will not be enforced on " *
            "all conductors (the neutral conductor may be unprotected).",
            Dict{String,Any}("lines" => incomplete_lines)))
    end
    if !isempty(absent_lines)
        push!(findings, Finding(WARNING, "W.PROV.I_MAX_ABSENT",
            :provenance, :line, nothing,
            "$(length(absent_lines)) line(s) have no `i_max` or `s_max` on the line " *
            "or its linecode (or no linecode at all) — their series current is left " *
            "entirely unconstrained in the OPF, so no thermal limit is enforced on the branch. " *
            "They also give no current scale for zonal scaling (unless a scale hint is " *
            "recorded) and no current bound for a global lower bound.",
            Dict{String,Any}("lines" => absent_lines)))
    end

    # Switches: i_max / s_max are on the switch element itself.
    incomplete_switches = String[]
    absent_switches     = String[]
    for (sid, sw) in get(net, "switch", Dict())
        sw isa Dict || continue
        i_max = get(sw, "i_max", nothing)
        s_max = get(sw, "s_max", nothing)
        if i_max === nothing && s_max === nothing
            # An open switch carries zero current by construction, so a missing
            # limit only leaves a *closed* switch unprotected.
            get(sw, "open_switch", false) || push!(absent_switches, sid)
            continue
        end

        n_fr = length(get(sw, "terminal_map_from", String[]))
        n_to = length(get(sw, "terminal_map_to",   String[]))
        n_c  = min(n_fr, n_to)
        i_max isa AbstractVector && length(i_max) < n_c && push!(incomplete_switches, sid)
    end
    if !isempty(incomplete_switches)
        push!(findings, Finding(WARNING, "W.PROV.I_MAX_INCOMPLETE_SWITCH",
            :provenance, :switch, nothing,
            "$(length(incomplete_switches)) switch(es) have fewer `i_max` entries " *
            "than conductors — current limits will not be enforced on all conductors.",
            Dict{String,Any}("switches" => incomplete_switches)))
    end
    if !isempty(absent_switches)
        push!(findings, Finding(WARNING, "W.PROV.I_MAX_ABSENT_SWITCH",
            :provenance, :switch, nothing,
            "$(length(absent_switches)) closed switch(es) have no `i_max` or `s_max` " *
            "— their current is left entirely unconstrained in the OPF, so no thermal " *
            "limit is enforced on the branch. They also give no current scale for zonal " *
            "scaling (unless a scale hint is recorded) and no current bound for a " *
            "global lower bound.",
            Dict{String,Any}("switches" => absent_switches)))
    end

    # Transformers: i_max_from / i_max_to are per-winding, indexed by conductor.
    # Expected lengths: len(terminal_map_from) and len(terminal_map_to) respectively.
    incomplete_xfmr = String[]
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(get(net, "transformer", Dict()), subtype, nothing)
        sub isa Dict || continue
        for (tid, xfmr) in sub
            xfmr isa Dict || continue
            n_fr = length(get(xfmr, "terminal_map_from", String[]))
            n_to = length(get(xfmr, "terminal_map_to",   String[]))
            i_fr = get(xfmr, "i_max_from", nothing)
            i_to = get(xfmr, "i_max_to",   nothing)
            fr_short = i_fr !== nothing && length(i_fr) < n_fr
            to_short = i_to !== nothing && length(i_to) < n_to
            (fr_short || to_short) && push!(incomplete_xfmr, "$subtype/$tid")
        end
    end
    if !isempty(incomplete_xfmr)
        push!(findings, Finding(WARNING, "W.PROV.I_MAX_INCOMPLETE_XFMR",
            :provenance, :transformer, nothing,
            "$(length(incomplete_xfmr)) transformer(s) have fewer `i_max_from` or " *
            "`i_max_to` entries than conductors — current limits will not be enforced " *
            "on all conductors.",
            Dict{String,Any}("transformers" => incomplete_xfmr)))
    end

    n_total = length(incomplete_lines) + length(incomplete_switches) + length(incomplete_xfmr) +
              length(absent_lines) + length(absent_switches)
    Dict{String,Any}(
        "n"                  => n_total,
        "lines"              => incomplete_lines,
        "switches"           => incomplete_switches,
        "transformers"       => incomplete_xfmr,
        "absent_lines"       => absent_lines,
        "absent_switches"    => absent_switches,
    )
end

function _check_bus_voltage_bound_consistency(net::Dict{String,Any},
                                               findings::Vector{Finding})::Dict{String,Any}
    affected = String[]
    bound_pairs = [("v_min", "v_max"), ("vpn_min", "vpn_max"),
                   ("vpp_min", "vpp_max"), ("vpos_min", "vpos_max"),
                   ("va_diff_min", "va_diff_max")]
    for (bid, bus) in get(net, "bus", Dict())
        issues = String[]
        for (lo, hi) in bound_pairs
            vlo = get(bus, lo, nothing)
            vhi = get(bus, hi, nothing)
            if vlo !== nothing && vhi !== nothing
                vlo_v = vlo isa AbstractVector ? Float64.(vlo) : [Float64(vlo)]
                vhi_v = vhi isa AbstractVector ? Float64.(vhi) : [Float64(vhi)]
                if any(lo_i > hi_i for (lo_i, hi_i) in zip(vlo_v, vhi_v))
                    push!(issues, "$lo ($vlo) > $hi ($vhi)")
                end
            end
        end
        if !isempty(issues)
            push!(affected, bid)
            push!(findings, Finding(ERROR, "E.PROV.INCONSISTENT_BOUNDS",
                :provenance, :bus, bid,
                "Bus '$bid' has voltage bounds where min > max — the OPF will be " *
                "infeasible: " * join(issues, "; ") * ".",
                Dict{String,Any}("issues" => issues)))
        end
    end
    Dict{String,Any}("n" => length(affected), "ids" => affected)
end

function _check_bus_voltage_bound_applicability(net::Dict{String,Any},
                                                 findings::Vector{Finding})::Dict{String,Any}
    affected = String[]
    earth = _earth_labels(net)
    for (bid, bus) in get(net, "bus", Dict())
        all_terms    = string.(get(bus, "terminal_names", String[]))
        nt           = _neutral_terminal(bus)
        has_neutral  = nt !== nothing
        # A grounded phase keeps its entry in the arrays, as in the OPF build.
        n_phase      = count(t -> t != nt && !(t in earth), all_terms)

        issues = String[]
        if !has_neutral && (haskey(bus, "vpn_min") || haskey(bus, "vpn_max"))
            push!(issues, "vpn_min/vpn_max requires a neutral terminal")
        end
        if !has_neutral && haskey(bus, "vn_max")
            push!(issues, "vn_max requires a neutral terminal")
        end
        has_seq = any(k -> haskey(bus, k),
                      ("vpos_min", "vpos_max", "vneg_max", "vzero_max",
                       "lvur_max", "pvur_max"))
        if has_seq && n_phase != 3
            push!(issues, "sequence and unbalance-rate bounds (vpos/vneg/vzero/lvur/pvur) " *
                          "require exactly 3 phase " *
                          "terminals (found $n_phase)")
        end
        if n_phase < 2 && (haskey(bus, "vpp_min") || haskey(bus, "vpp_max"))
            push!(issues, "vpp_min/vpp_max requires at least 2 phase terminals")
        end
        if n_phase < 2 && (haskey(bus, "va_diff_min") || haskey(bus, "va_diff_max"))
            push!(issues, "va_diff_min/va_diff_max (bus) requires at least 2 phase terminals")
        end
        # va_diff bounds are encoded as tan(·)·c ≤ s ≤ tan(·)·c, which is only a
        # faithful angle bound while the centered deviation stays inside
        # (−π/2, π/2). A window edge at or beyond π/2 crosses the tangent
        # singularity and silently inverts/aliases the constraint.
        for field in ("va_diff_min", "va_diff_max")
            v = get(bus, field, nothing)
            if v isa Number && abs(Float64(v)) >= π/2
                push!(issues, "$field=$(v) rad has magnitude ≥ π/2; the tangent " *
                              "angle-difference encoding is only valid within (−π/2, π/2)")
            end
        end
        # Array-length checks: va_nom and vpn_* must have length n_phase; vpp_*
        # must have length n_phase*(n_phase-1)/2.
        n_pairs = n_phase * (n_phase - 1) ÷ 2
        let v = get(bus, "va_nom", nothing)
            if v isa AbstractVector && length(v) != n_phase
                push!(issues, "va_nom has length $(length(v)), expected n_phase=$n_phase")
            end
        end
        for field in ("vpn_min", "vpn_max")
            v = get(bus, field, nothing)
            if v isa AbstractVector && length(v) != n_phase
                push!(issues, "$field has length $(length(v)), expected n_phase=$n_phase")
            end
        end
        for field in ("vpp_min", "vpp_max")
            v = get(bus, field, nothing)
            if v isa AbstractVector && length(v) != n_pairs
                push!(issues, "$field has length $(length(v)), expected n_pairs=$n_pairs")
            end
        end
        if !isempty(issues)
            push!(affected, bid)
            push!(findings, Finding(WARNING, "W.PROV.INAPPLICABLE_VOLTAGE_BOUNDS",
                :provenance, :bus, bid,
                "Bus '$bid' has voltage bounds that cannot be enforced and will be " *
                "silently ignored in the OPF: " * join(issues, "; ") * ".",
                Dict{String,Any}("issues" => issues)))
        end
    end
    Dict{String,Any}("n" => length(affected), "ids" => affected)
end

function _check_bus_voltage_bound_overlap(net::Dict{String,Any},
                                           findings::Vector{Finding})::Dict{String,Any}
    bound_groups = [
        ("phase-to-ground",      ["v_min",     "v_max"]),
        ("phase-to-neutral",     ["vpn_min",   "vpn_max"]),
        ("phase-to-phase",       ["vpp_min",   "vpp_max"]),
        ("positive-sequence",    ["vpos_min",  "vpos_max"]),
        ("negative-sequence",    ["vneg_max"]),
        ("zero-sequence",        ["vzero_max"]),
        ("neutral-to-ground",    ["vn_max"]),
        ("intra-bus-angle",      ["va_diff_min", "va_diff_max"]),
    ]
    affected = String[]
    groups = UInt8[]    # bit g is set when bound group g is present on the bus
    for (bid, bus) in get(net, "bus", Dict())
        present = 0x00
        for (g, (_, keys)) in enumerate(bound_groups)
            any(k -> haskey(bus, k), keys) && (present |= 0x01 << (g - 1))
        end
        count_ones(present) <= 1 && continue
        push!(affected, bid); push!(groups, present)
    end
    labels = first.(bound_groups)
    _push_batch!(findings, INFO, "I.PROV.OVERLAPPING_VOLTAGE_BOUNDS", :provenance, :bus,
                 affected, groups, (bid, present) -> begin
        active = [labels[g] for g in eachindex(labels) if !iszero(present & (0x01 << (g - 1)))]
        ("Bus '$bid' has $(length(active)) voltage bound types active " *
         "($(join(active, ", "))) — all are enforced simultaneously, which is " *
         "valid but adds constraints and may slow the solver.",
         Dict{String,Any}("bound_types" => active))
    end)
    Dict{String,Any}("n" => length(affected), "ids" => affected)
end

# ---------------------------------------------------------------------------
# Voltage-source phase-sequence / arrangement
# ---------------------------------------------------------------------------
# Classify every polyphase voltage source's stored `v_angle` and flag the
# arrangements that are degenerate or likely modeling errors. Unlike the
# ingest-time merge guard (`_phase_sequence_class`), this runs on EVERY source,
# including ones that arrived already-polyphase. Zero-, negative-sequence and
# incoherent rotations are flagged; valid positive-sequence (≈120° a→b→c),
# split-phase (≈180°) and two-phase (≈90°) supplies are recorded but not flagged
# on their own (a 180°/90° supply is legitimate — its consistency with downstream
# phase counts is checked separately in connectivity).
function _check_voltage_source_sequence(net::Dict{String,Any},
                                        findings::Vector{Finding})::Dict{String,Any}
    affected = String[]
    arrangements = Dict{String,String}()
    is_return = _return_label_predicate(net)
    for (sid, vs) in get(net, "voltage_source", Dict())
        vs isa Dict || continue
        tm  = Vector{String}(string.(get(vs, "terminal_map", String[])))
        va  = Float64.(get(vs, "v_angle", Float64[]))
        nt  = _neutral_terminal(tm)
        # Phase angles, returns dropped, aligned to v_angle.
        angs = Float64[]; labels = String[]
        for (k, t) in enumerate(tm)
            is_return(t, nt) && continue
            k <= length(va) && (push!(angs, va[k]); push!(labels, t))
        end
        # The rotation is that of the phases a, b, c, in whatever order the map lists them.
        ranks = _source_phase_ranks(labels)
        ranks === nothing || (angs = angs[sortperm(ranks)])
        length(angs) >= 2 || continue   # single-phase: no rotation to classify
        all(isfinite, angs) || continue

        arr = _phase_separation_class(angs)
        arrangements[sid] = string(arr)
        deg = round.(rad2deg.(angs); digits=1)

        code, msg = if arr === :zero
            ("W.PROV.SOURCE_ZERO_SEQUENCE",
             "Voltage source '$sid' has a zero-sequence angle profile " *
             "(v_angle ≈ $(deg)°): all phases share one angle — not a valid " *
             "positive-sequence supply. Fix the source angles and use positive-" *
             "sequence initialization + va_diff/sequence bounds, or expect " *
             "convergence failure (cf. PSCC-2026 Table VI).")
        elseif arr === :negative
            ("W.PROV.SOURCE_NEGATIVE_SEQUENCE",
             "Voltage source '$sid' has a negative-sequence angle profile " *
             "(v_angle ≈ $(deg)°): rotation is reversed vs the a→b→c phase " *
             "labels — likely a phase-labeling error. Verify the source, and " *
             "match voltage initialization to the intended rotation. Positive " *
             "sequence is a→b→c, so the buses it feeds cannot meet an unbalance limit.")
        elseif arr === :incoherent
            ("W.PROV.SOURCE_INCOHERENT_ROTATION",
             "Voltage source '$sid' has an incoherent angle profile " *
             "(v_angle ≈ $(deg)°): the per-phase separations are not a " *
             "consistent ±120°, 90° or 180° set. Verify the source angles.")
        else
            ("", "")   # :positive / :anti_phase / :quadrature — valid, no finding
        end
        isempty(code) && continue
        push!(affected, sid)
        push!(findings, Finding(WARNING, code, :provenance, :voltage_source, sid, msg,
            Dict{String,Any}("v_angle_deg" => deg, "arrangement" => string(arr))))
    end
    Dict{String,Any}("n" => length(affected), "ids" => affected,
                     "arrangements" => arrangements)
end

# ---------------------------------------------------------------------------
# Voltage source pinned on an LV busbar
# ---------------------------------------------------------------------------
# A voltage source is ideal: the bus it sits on is an infinite bus. When that
# bus is low voltage and its galvanic section (lines and closed switches)
# supplies loads, the supply transformer is not in the case. Pinning a busbar
# can be the intended boundary (a measured busbar voltage), so this is a hint
# naming the two scenario edits that model what lies upstream. A source the
# edits would not move is not reported: not three-phase, unresolved roles, or
# already behind an impedance (a tagged Thevenin line as from_dss imports an
# OpenDSS Vsource, or a previous source-moving edit).
function _check_source_at_lv_busbar(net::Dict{String,Any}, findings::Vector{Finding},
                                    vl::AbstractDict)::Dict{String,Any}
    vmap = get(vl, "bus_voltage_map", Dict())
    buses = get(net, "bus", Dict())
    roles = _index_roles(net)
    adj = Dict{String,Vector{String}}()
    for kind in ("line", "switch"), (_, c) in get(net, kind, Dict())
        c isa AbstractDict || continue
        kind == "switch" && get(c, "open_switch", false) === true && continue
        a, b = get(c, "bus_from", nothing), get(c, "bus_to", nothing)
        a isa AbstractString && b isa AbstractString || continue
        push!(get!(adj, a, String[]), b); push!(get!(adj, b, String[]), a)
    end
    loads_at = Dict{String,Int}()
    for (_, ld) in get(net, "load", Dict())
        b = ld isa AbstractDict ? get(ld, "bus", nothing) : nothing
        b isa AbstractString && (loads_at[b] = get(loads_at, b, 0) + 1)
    end
    ids = String[]
    for (sid, vs) in sort!(collect(get(net, "voltage_source", Dict())); by=first)
        vs isa AbstractDict || continue
        bid = get(vs, "bus", nothing)
        bid isa AbstractString && haskey(buses, bid) || continue
        v = get(vmap, bid, nothing)
        v isa Real && _voltage_band(v) == "LV" || continue
        # The edits' own eligibility: three-phase, resolved roles, and no
        # impedance behind the source yet (provenance or a tagged Thevenin line).
        _, _, reason = _srcmove_eligibility(net, sid, vs, roles)
        reason === nothing || continue
        seen = Set([bid]); queue = [bid]; n_loads = 0
        while !isempty(queue)
            b = popfirst!(queue)
            n_loads += get(loads_at, b, 0)
            for nb in get(adj, b, String[])
                nb in seen || (push!(seen, nb); push!(queue, nb))
            end
        end
        n_loads > 0 || continue
        push!(ids, sid)
        push!(findings, Finding(INFO, "I.PROV.SOURCE_AT_LV_BUSBAR", :provenance,
            :voltage_source, sid,
            "Voltage source '$sid' pins LV bus '$bid', which supplies $n_loads load(s) " *
            "through lines and switches: the busbar has no transformer drop, rating or " *
            "unbalance of its own. If the busbar voltage is not a measured boundary, " *
            "UpstreamSupplyEdit adds the supply transformer and SourceImpedanceEdit the " *
            "grid strength.",
            Dict{String,Any}("bus" => bid, "v_nom" => Float64(v), "n_loads" => n_loads)))
    end
    Dict{String,Any}("n" => length(ids), "ids" => ids)
end

# ---------------------------------------------------------------------------
# OpenDSS default fingerprints
# ---------------------------------------------------------------------------
# When a .dss file omits a property, OpenDSS substitutes a documented default.
# After conversion these look like deliberate data — except the values are
# very specific (mostly US/60 Hz flavored) and essentially never coincide
# with real engineering values elsewhere. Matching them flags fields the
# original modeler most likely never set.

# Line and source fingerprints are read per call from [provenance.dss_defaults]
# (line_z1/z0_ohm_per_kft, source_mvasc3, source_x1r1); Ω/kft → Ω/m below.
const _FT_PER_KFT_M = 304.8
# Defaults from config/default.toml [provenance.dss_defaults].
const _DSS_NORMAMPS   = Float64(_dss_defaults_cfg()["normamps"])
const _DSS_XHL_PU     = Float64(_dss_defaults_cfg()["xhl_pu"])   # xhl = 7 %
const _DSS_RW_PU      = Float64(_dss_defaults_cfg()["rw_pu"])    # %r = 0.2 per winding, two windings
const _DSS_PF_TAN     = tan(acos(Float64(_dss_defaults_cfg()["pf"])))
const _DSS_KV_LL      = (Float64(_dss_defaults_cfg()["basekv_v"]),
                         Float64(_dss_defaults_cfg()["kv_v"]))   # basekv / kv defaults (V, LL)

# total per-unit series impedance of a transformer on its own rating base
function _xfmr_pu(t::Dict{String,Any}, subtype::String)
    s  = get(t, "s_rating", nothing)
    vf = get(t, "v_nom_from", nothing)
    vt = get(t, "v_nom_to",   nothing)
    (s === nothing || vf === nothing || vt === nothing) && return nothing
    s, vf, vt = Float64(s), Float64(vf), Float64(vt)
    (s > 0 && vf > 0 && vt > 0) || return nothing
    if subtype in ("wye_delta", "delta_wye") &&
            (haskey(t, "r_series") || haskey(t, "x_series"))
        # Legacy lumped leakage is stated on the wye winding. Parsed current
        # models migrate it to explicit winding-local from/to fields below.
        v_wye = subtype == "wye_delta" ? vf : vt
        zb = v_wye^2 / s
        r = haskey(t, "r_series") ? Float64(t["r_series"]) / zb : nothing
        x = haskey(t, "x_series") ? Float64(t["x_series"]) / zb : nothing
        return (r, x)
    else
        zbf, zbt = vf^2 / s, vt^2 / s
        r = haskey(t, "r_series_from") && haskey(t, "r_series_to") ?
            Float64(t["r_series_from"]) / zbf + Float64(t["r_series_to"]) / zbt :
            nothing
        x = haskey(t, "x_series_from") && haskey(t, "x_series_to") ?
            Float64(t["x_series_from"]) / zbf + Float64(t["x_series_to"]) / zbt :
            nothing
        return (r, x)
    end
end

# Coerce a `_pmd`-carried matrix (Matrix, nested vectors, or flat row-major
# vector) into a square Float64 matrix; symmetric inputs make orientation moot
function _as_square(x)
    x isa AbstractMatrix && return Float64.(x)
    if x isa AbstractVector
        isempty(x) && return nothing
        if x[1] isa AbstractVector
            return _to_matrix(x)
        end
        n = isqrt(length(x))
        n * n == length(x) || return nothing
        return reshape(Float64.(x), n, n)
    end
    nothing
end

# Whether q/p equals `ratio` on every phase with positive demand, and there is one.
function _has_reactive_ratio(p, q, ratio)
    found = false; equal = true
    for i in eachindex(p)
        pp = Float64(p[i])::Float64
        pp > 0 || continue
        found = true
        equal &= isapprox(Float64(q[i])::Float64 / pp, ratio; rtol=1e-3)
    end
    return found && equal
end

function _check_opendss_defaults(net::Dict{String,Any},
                                  findings::Vector{Finding},
                                  lc_result::Dict{String,Any};
                                  cfg::AbstractDict=_dss_defaults_cfg())::Dict{String,Any}
    res = Dict{String,Any}()
    n_hits = 0
    # Fingerprints come from the call's configuration ([provenance.dss_defaults]),
    # falling back to the packaged value key by key.
    # A malformed user value (a string, a non-finite number) falls back to the
    # packaged one rather than aborting the analysis.
    _f(key, default) = (v = get(cfg, key, default);
        v isa Real && !(v isa Bool) && isfinite(v) ? Float64(v) : Float64(default))
    dss_normamps = _f("normamps", _DSS_NORMAMPS)
    dss_xhl_pu   = _f("xhl_pu", _DSS_XHL_PU)
    dss_rw_pu    = _f("rw_pu", _DSS_RW_PU)
    dss_pf       = _f("pf", _dss_defaults_cfg()["pf"])
    0 < dss_pf <= 1 || (dss_pf = Float64(_dss_defaults_cfg()["pf"]))
    dss_pf_tan   = tan(acos(dss_pf))
    dss_kv_ll    = (_f("basekv_v", _DSS_KV_LL[1]), _f("kv_v", _DSS_KV_LL[2]))
    # Same contract for the line, source and length fingerprints: a value of
    # the wrong shape or range falls back to the packaged one.
    pkg = _PACKAGED_DEFAULTS["provenance"]["dss_defaults"]
    _pair(key) = (v = get(cfg, key, nothing);
        v isa AbstractVector && length(v) == 2 &&
            all(x -> x isa Real && !(x isa Bool) && isfinite(x) && x >= 0, v) ?
            complex(Float64(v[1]), Float64(v[2])) : complex(Float64(pkg[key][1]), Float64(pkg[key][2])))
    _ranged(key, ok) = (v = _f(key, pkg[key]); ok(v) ? v : Float64(pkg[key]))
    dss_z1 = _pair("line_z1_ohm_per_kft") / _FT_PER_KFT_M
    dss_z0 = _pair("line_z0_ohm_per_kft") / _FT_PER_KFT_M
    dss_mvasc3 = _ranged("source_mvasc3", >(0))
    dss_x1r1 = _ranged("source_x1r1", >=(0))
    len_norm_share = _ranged("length_normalized_share", v -> 0 <= v <= 1)
    len_leak_share = _ranged("length_leak_share_max", v -> 0 <= v <= 1)

    # --- default line constants (via recovered sequence parameters) ---
    dz = String[]
    for (id, e) in get(lc_result, "by_linecode", Dict())
        haskey(e, "z1") || continue
        z1 = complex(e["z1"]["r"], e["z1"]["x"])
        z0 = complex(e["z0"]["r"], e["z0"]["x"])
        if isapprox(z1, dss_z1; rtol=1e-3) &&
           isapprox(z0, dss_z0; rtol=1e-3)
            push!(dz, id)
        end
    end
    if !isempty(dz)
        n_hits += length(dz)
        push!(findings, Finding(WARNING, "W.PROV.DSS_DEFAULT_Z", :provenance,
            :linecode, nothing,
            "$(length(dz)) linecode(s) match the OpenDSS default line constants " *
            "(r1=0.058, x1=0.1206, r0=0.1784, x0=0.4047 Ω/kft — a fictitious " *
            "60 Hz overhead line); the source files likely omitted impedance " *
            "data: $(join(sort(dz), ", ")).",
            Dict{String,Any}("linecodes" => sort(dz))))
    end
    res["default_z_linecodes"] = sort(dz)

    # --- default ampacity (normamps, 400 A unless configured) ---
    amp_hits = String[]
    for ct in ("linecode", "line", "switch")
        for (id, c) in get(net, ct, Dict())
            c isa Dict || continue
            v = get(c, "i_max", nothing)
            v === nothing && continue
            vals = v isa AbstractVector ? Float64.(v) : [Float64(v)]
            # i_max is normamps. `from_dss` imports it only where the deck states
            # it, so from there a 400 was written out, by hand or by an exporter;
            # other converters fill in the default. emergamps (600) does not
            # reach i_max, and 600 A is a common genuine rating: match 400 only.
            any(==(dss_normamps), vals) && push!(amp_hits, "$ct/$id")
        end
    end
    if !isempty(amp_hits)
        n_hits += length(amp_hits)
        push!(findings, Finding(INFO, "I.PROV.DSS_DEFAULT_AMPS", :provenance,
            :linecode, nothing,
            "$(length(amp_hits)) component(s) have i_max exactly " *
            "$(isinteger(dss_normamps) ? Int(dss_normamps) : dss_normamps) A " *
            "— the OpenDSS normamps default; ratings were likely never " *
            "engineered.",
            Dict{String,Any}("components" => sort(amp_hits))))
    end

    # --- transformer defaults (xhl = 7 %, %r = 0.2/winding) ---
    xfmr_hits = String[]
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(get(net, "transformer", Dict()), subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            pu = _xfmr_pu(t, subtype)
            pu === nothing && continue
            r_pu, x_pu = pu
            hit_x = x_pu !== nothing && isapprox(x_pu, dss_xhl_pu; rtol=1e-3)
            hit_r = r_pu !== nothing && isapprox(r_pu, dss_rw_pu;  rtol=1e-3)
            (hit_x || hit_r) && push!(xfmr_hits,
                "$id ($(hit_x ? "xhl=7%" : "")$(hit_x && hit_r ? ", " : "")$(hit_r ? "%r=0.2" : ""))")
        end
    end
    if !isempty(xfmr_hits)
        n_hits += length(xfmr_hits)
        push!(findings, Finding(INFO, "I.PROV.DSS_DEFAULT_XFMR", :provenance,
            :transformer, nothing,
            "$(length(xfmr_hits)) transformer(s) have impedance matching the " *
            "OpenDSS defaults — likely unspecified in the source: " *
            "$(join(sort(xfmr_hits), "; ")).",
            Dict{String,Any}("transformers" => sort(xfmr_hits))))
    end

    # --- default load power factor (pf = 0.88) ---
    pf_hits = String[]
    for (id, l) in get(net, "load", Dict())
        l isa Dict || continue
        p = get(l, "p_nom", nothing); q = get(l, "q_nom", nothing)
        (p isa AbstractVector && q isa AbstractVector &&
         length(p) == length(q) && !isempty(p)) || continue
        _has_reactive_ratio(p, q, dss_pf_tan) && push!(pf_hits, id)
    end
    if !isempty(pf_hits)
        n_hits += length(pf_hits)
        push!(findings, Finding(INFO, "I.PROV.DSS_DEFAULT_PF", :provenance,
            :load, nothing,
            "$(length(pf_hits)) load(s) have power factor exactly $(dss_pf) — the " *
            "OpenDSS default; reactive demand was likely never specified.",
            Dict{String,Any}("loads" => sort(pf_hits))))
    end

    # --- default voltages (basekv 115, kv 12.47) ---
    kv_hits = String[]
    kv_matched = Float64[]          # the configured fingerprint each hit matched (V, line-to-line)
    # `basekv` is a nominal: the set-point is `pu` times it.
    source_nominals = _source_nominals(net)
    for s in source_nominals
        for kv in dss_kv_ll
            isapprox(s.nominal, kv / sqrt(3); rtol=1e-4) || continue
            push!(kv_hits, "voltage_source/$(s.source)"); push!(kv_matched, kv)
            break
        end
    end
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(get(net, "transformer", Dict()), subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            for f in ("v_nom_from", "v_nom_to")
                v = get(t, f, nothing)
                v === nothing && continue
                for kv in dss_kv_ll
                    isapprox(Float64(v), kv; rtol=1e-4) || continue
                    push!(kv_hits, "transformer/$id ($f)"); push!(kv_matched, kv)
                    break
                end
            end
        end
    end
    # --- default source impedance (MVAsc3 = 2000, X1R1 = 4) ---
    srcz_hits = String[]
    for (id, vs) in get(net, "voltage_source", Dict())
        pmd = get(vs, "_pmd", nothing)
        pmd isa Dict || continue
        Rs = _as_square(get(pmd, "rs", nothing))
        Xs = _as_square(get(pmd, "xs", nothing))
        (Rs isa AbstractMatrix && Xs isa AbstractMatrix &&
         size(Rs) == size(Xs) && size(Rs, 1) >= 3) || continue
        nominal = findfirst(s -> s.source == string(id), source_nominals)
        nominal === nothing && continue
        kV_LL = source_nominals[nominal].nominal * sqrt(3)
        Z = complex.(Rs, Xs)[1:3, 1:3]
        zs = (Z[1,1] + Z[2,2] + Z[3,3]) / 3
        zm = (Z[1,2] + Z[1,3] + Z[2,3]) / 3
        z1 = zs - zm
        zmag_def = kV_LL^2 / (dss_mvasc3 * 1e6)     # |Z1| at the default MVAsc3
        r1_def = zmag_def / sqrt(1 + dss_x1r1^2)    # split by the default X1/R1
        z1_def = complex(r1_def, dss_x1r1 * r1_def)
        isapprox(z1, z1_def; rtol=5e-2) && push!(srcz_hits, id)
    end
    if !isempty(srcz_hits)
        n_hits += length(srcz_hits)
        push!(findings, Finding(WARNING, "W.PROV.DSS_DEFAULT_SOURCE_Z",
            :provenance, :voltage_source, nothing,
            "$(length(srcz_hits)) voltage source(s) have Thévenin impedance " *
            "matching the OpenDSS default (MVAsc3=$(dss_mvasc3), X1R1=$(dss_x1r1)) — the fault " *
            "level is fictitious; the source files likely omitted it: " *
            "$(join(sort(srcz_hits), ", ")).",
            Dict{String,Any}("sources" => sort(srcz_hits))))
    end

    # --- default lengths (1.0): scattered = leak, universal = convention ---
    # Lines with inline ABSOLUTE matrices are excluded: their length is
    # descriptive and never scales the impedance, so a length of 1.0 (or no
    # length) is meaningless there. Networks flagged length_normalized are
    # candidates for conversion to inline matrices — the sanctioned
    # representation of "total impedance with a fictitious 1 m length".
    lens = [Float64(get(l, "length", NaN))
            for (_, l) in get(net, "line", Dict())
            if l isa Dict && haskey(l, "length") && !_line_has_inline_z(l)]
    n_one = count(==(1.0), lens)
    res["length_normalized"] = length(lens) >= 3 && n_one / length(lens) >= len_norm_share
    # A length that cannot be read is NaN. It may be 1.0 too, so it counts against "scattered".
    n_maybe_one = n_one + count(isnan, lens)
    if n_one > 0 && !res["length_normalized"] && n_maybe_one / max(length(lens), 1) <= len_leak_share
        n_hits += n_one
        push!(findings, Finding(INFO, "I.PROV.DSS_DEFAULT_LENGTH", :provenance,
            :line, nothing,
            "$n_one of $(length(lens)) line(s) have length exactly 1.0 among " *
            "otherwise varied lengths — the OpenDSS default; these lengths " *
            "were likely never set. If the linecode values are actually " *
            "section totals, move them to inline absolute matrices on the " *
            "line instead.",
            nothing))
    end

    # --- default voltages, decided last ---
    # The OpenDSS defaults (115 kV and 12.47 kV unless reconfigured) are also
    # real system voltages, so the value alone says nothing about where it came
    # from. It becomes a default fingerprint only with a reason to suspect
    # OpenDSS: the case records an OpenDSS import, or another OpenDSS default
    # was matched above.
    kv_reason = _has_opendss_lineage(net) ? "opendss_lineage" :
        n_hits > 0 ? "other_default_fingerprint" : nothing
    matched_v = sort!(unique(kv_matched))
    res["default_voltage_matches"] = sort(kv_hits)
    res["default_voltage_matched_v"] = matched_v
    res["default_voltage_reported"] = !isempty(kv_hits) && kv_reason !== nothing
    if !isempty(kv_hits) && kv_reason !== nothing
        n_hits += length(kv_hits)
        shown = join(["$(round(v / 1000; sigdigits=5)) kV" for v in matched_v], " / ")
        push!(findings, Finding(INFO, "I.PROV.DSS_DEFAULT_KV", :provenance,
            :network, nothing,
            "$(length(kv_hits)) component(s) sit exactly at a configured OpenDSS " *
            "default voltage ($shown line-to-line). A default can coincide with " *
            "a real system voltage, so confirm the value was set deliberately: " *
            "$(join(sort(kv_hits), ", ")).",
            Dict{String,Any}("components" => sort(kv_hits),
                             "matched_voltage_v" => matched_v,
                             "fingerprint_voltage_v" => collect(dss_kv_ll),
                             "corroboration" => kv_reason)))
    end

    res["n_default_hits"] = n_hits
    res
end

# Whether the case records an OpenDSS import, from what `from_dss` keeps:
# the PowerIO source format, the source path, or the OpenDSS ground-reference
# record. Absence is not evidence of another origin.
function _has_opendss_lineage(net)::Bool
    m = get(net, "_meta", nothing)
    m isa AbstractDict || return false
    meta = get(m, "powerio_source_metadata", nothing)
    meta isa AbstractDict &&
        occursin("dss", lowercase(string(get(meta, "source_format", "")))) && return true
    path = get(m, "powerio_source", nothing)
    path isa AbstractString && endswith(lowercase(path), ".dss") && return true
    haskey(m, "opendss_ground_references")
end

# ---------------------------------------------------------------------------
# Switch-like line detection
# ---------------------------------------------------------------------------

# Threshold for "effectively zero" series impedance.
# Per-unit-length: < 1e-6 Ω/m on every diagonal entry.
# Effective (Z * length): < 1e-4 Ω total on every diagonal entry.
# Defaults from config/default.toml [provenance.switch_like].
const _SWITCH_LIKE_Z_PER_M  = Float64(_switch_like_cfg()["z_per_m"])   # Ω/m
const _SWITCH_LIKE_Z_TOTAL  = Float64(_switch_like_cfg()["z_total"])   # Ω

"""
    _check_switch_like_lines(net, findings) -> Dict{String,Any}

Flag lines whose series impedance is so small they are functionally switches.
Two independent conditions are checked for each line that references a linecode:

1. **Per-unit-length** — every diagonal entry of R and X (per meter) is below
   `$_SWITCH_LIKE_Z_PER_M` Ω/m. Catches very low-impedance linecodes regardless
   of line length.
2. **Effective total** — every diagonal entry of R·length and X·length is below
   `$_SWITCH_LIKE_Z_TOTAL` Ω. Catches short lines with otherwise normal impedance.

A line meeting either condition gets an `I.PROV.LINE_SWITCH_LIKE` info finding.
"""
function _check_switch_like_lines(net::Dict{String,Any},
                                   findings::Vector{Finding};
                                   cfg::AbstractDict=_switch_like_cfg())::Dict{String,Any}
    _z(key, default) = (v = get(cfg, key, default);
        v isa Real && !(v isa Bool) && isfinite(v) ? Float64(v) : Float64(default))
    z_per_m = _z("z_per_m", _SWITCH_LIKE_Z_PER_M)
    z_total = _z("z_total", _SWITCH_LIKE_Z_TOTAL)
    linecodes = get(net, "linecode", Dict())
    hits = Dict{String, Vector{String}}()   # line_id => reasons

    for (lid, line) in get(net, "line", Dict())
        line isa Dict || continue
        reasons = String[]

        if _line_has_inline_z(line)
            # inline ABSOLUTE matrices [Ω]: only the total-impedance condition
            # applies (there is no per-meter representation to test)
            R = _pattern_keys_to_matrix(line, "R_series_")
            X = _pattern_keys_to_matrix(line, "X_series_")
            (R isa AbstractMatrix) || continue
            n = size(R, 1)
            Xm = (X isa AbstractMatrix && size(X) == size(R)) ? X :
                  zeros(Float64, n, n)
            diag_r = [abs(R[k,k]) for k in 1:n]
            diag_x = [abs(Xm[k,k]) for k in 1:n]
            if all(<(z_total), diag_r) &&
               all(<(z_total), diag_x)
                push!(reasons, "inline total impedance < $(z_total) Ω on all diagonals")
            end
            isempty(reasons) || (hits[lid] = reasons)
            continue
        end

        lcid = get(line, "linecode", nothing)
        lcid === nothing && continue
        lc = get(linecodes, lcid, nothing)
        lc === nothing && continue

        R = _linecode_matrix(lc, :R_series_)
        X = _linecode_matrix(lc, :X_series_)
        (R isa AbstractMatrix) || continue
        n = size(R, 1)
        Xm = (X isa AbstractMatrix && size(X) == size(R)) ? X :
              zeros(Float64, n, n)

        # Condition 1: per-unit-length impedance
        diag_r = [abs(R[k,k]) for k in 1:n]
        diag_x = [abs(Xm[k,k]) for k in 1:n]
        if all(<(z_per_m), diag_r) && all(<(z_per_m), diag_x)
            push!(reasons, "linecode impedance < $(z_per_m) Ω/m on all diagonals")
        end

        # Condition 2: effective total impedance (R * length, X * length)
        len = get(line, "length", nothing)
        if len !== nothing
            len_f = Float64(len)
            if all(<(z_total), diag_r .* len_f) &&
               all(<(z_total), diag_x .* len_f)
                push!(reasons, "effective impedance (Z·length) < $(z_total) Ω on all diagonals")
            end
        end

        isempty(reasons) && continue
        hits[lid] = reasons
    end

    lines = get(net, "line", Dict())
    for (lid, reasons) in sort(collect(hits), by = x -> x[1])
        lcid = get(get(lines, lid, Dict()), "linecode", nothing)
        push!(findings, Finding(INFO, "I.PROV.LINE_SWITCH_LIKE", :provenance,
            :line, lid,
            "Line '$lid' has near-zero series impedance and may be modeled " *
            "more accurately as a switch: $(join(reasons, "; ")).",
            Dict{String,Any}("linecode" => lcid, "reasons" => reasons)))
    end

    Dict{String,Any}("n" => length(hits), "ids" => sort(collect(keys(hits))))
end

# ---------------------------------------------------------------------------
# Regulator / autotransformer encodings
# ---------------------------------------------------------------------------
# OpenDSS has no first-class regulator branch: modelers encode them either as
# a near-1:1 wye transformer (+RegControl), or — per the EPRI autotransformer
# guidance — as two windings on the SAME bus (common + ~10% series winding,
# kVA rated at the series winding) with a negligible-impedance jumper.
# from_dss does not convert either form into the data model's regulator
# subtypes (single_phase_autotransformer, open_delta_regulator), so these
# patterns deserve a flag: a controllable device has been frozen into (or
# hidden inside) an ordinary fixed-tap transformer.

function _check_regulator_patterns(net::Dict{String,Any},
                                    findings::Vector{Finding},
                                    vl::Dict{String,Any})
    vmap = get(vl, "bus_voltage_map", Dict())
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            f = get(t, "bus_from", nothing); b = get(t, "bus_to", nothing)
            evidence = String[]

            # Pattern B: explicit autotransformer — windings on one bus
            if f isa AbstractString && f == b
                push!(evidence, "both windings on bus '$f' (explicit " *
                                "autotransformer encoding)")
            end

            # Pattern A: near-1:1 regulator transformer (never delta-coupled)
            vf = get(t, "v_nom_from", nothing); vt = get(t, "v_nom_to", nothing)
            if isempty(evidence) && subtype == "single_phase" &&
               vf !== nothing && vt !== nothing && Float64(vf) > 0
                ratio = Float64(vt) / Float64(vf)
                if 0.85 <= ratio <= 1.176
                    corroborating = String[]
                    uf = get(vmap, f, nothing); ut = get(vmap, b, nothing)
                    if uf !== nothing && ut !== nothing &&
                       abs(uf - ut) / max(uf, 1.0) < 0.05
                        push!(corroborating, "connects buses at the same voltage level")
                    end
                    pu = _xfmr_pu(t, subtype)
                    if pu !== nothing && pu[2] !== nothing && pu[2] < 0.005
                        push!(corroborating,
                              "very low impedance (x≈$(round(pu[2]*100, sigdigits=2)) %)")
                    end
                    tm = get(get(t, "_pmd", Dict()), "tm_set", nothing)
                    if tm !== nothing &&
                       any(any(abs(Float64(x) - 1.0) > 1e-6 for x in w)
                           for w in tm if w isa AbstractVector)
                        push!(corroborating, "non-unity tap setting")
                    end
                    if !isempty(corroborating)
                        push!(evidence,
                              "near-unity ratio ($(round(ratio, digits=3))); " *
                              join(corroborating, "; "))
                    end
                end
            end

            if !isempty(evidence)
                push!(findings, Finding(WARNING, "W.PROV.REGULATOR_PATTERN",
                    :provenance, :transformer, id,
                    "transformer ($subtype) '$id' looks like a voltage " *
                    "regulator/autotransformer encoding: $(join(evidence, "; ")). " *
                    "It is modeled as an ordinary fixed-tap transformer, not as " *
                    "a regulator subtype (single_phase_autotransformer, " *
                    "open_delta_regulator) — verify whether a fixed-tap snapshot " *
                    "is intended; the control capability is otherwise silently lost.",
                    Dict{String,Any}("evidence" => evidence)))
            end
        end
    end
end

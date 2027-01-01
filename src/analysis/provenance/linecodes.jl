# Linecode impedance classification.
#
# Classifies each linecode's series impedance matrix by balance structure
# (decoupled / exactly_balanced / near_balanced / distinct), checks
# reciprocity and passivity of Z, and flags shunt admittance sign issues.
# Reports three-wire matrix-signature candidates separately from production history.

function _classify_linecodes(net::Dict{String,Any},
                              findings::Vector{Finding})::Dict{String,Any}
    linecodes = get(net, "linecode", Dict())
    by_lc = Dict{String,Any}()
    verdict_counts = Dict{String,Int}()
    seq_ids   = String[]
    dec_ids   = String[]

    for (id, lc) in linecodes
        lc isa Dict || continue
        R = _pattern_keys_to_matrix(lc, "R_series_")
        R === nothing && continue
        X = _pattern_keys_to_matrix(lc, "X_series_")
        n = size(R, 1)
        Xm = (X isa AbstractMatrix && size(X) == size(R)) ? X : zeros(n, n)

        entry = Dict{String,Any}("n_conductors" => n)
        if !(_all_finite(R) && _all_finite(X))
            # The schema check reports the entry that cannot be read.
            merge!(entry, Dict{String,Any}("verdict" => "unassessed", "balance_status" => "indeterminate",
                "balance_reason" => "unreadable_matrix_entry"))
            _check_shunt_blocks!(findings, id, :linecode, lc)
            verdict_counts["unassessed"] = get(verdict_counts, "unassessed", 0) + 1
            by_lc[id] = entry
            continue
        end

        # Reciprocity: the impedance matrix of a passive line is symmetric
        scale = max(maximum(abs.(R)), maximum(abs.(Xm)), 1e-300)
        asym  = max(maximum(abs.(R - transpose(R))),
                    maximum(abs.(Xm - transpose(Xm)))) / scale
        entry["reciprocity_error"] = asym
        if asym > 1e-6
            push!(findings, Finding(ERROR, "E.PROV.NONRECIPROCAL", :provenance,
                :linecode, id,
                "Linecode '$id' impedance matrix is not symmetric (relative " *
                "asymmetry $(round(asym, sigdigits=3))) — violates reciprocity; " *
                "likely data corruption.",
                Dict{String,Any}("asymmetry" => asym)))
        end

        # Passivity: a physical line has a positive semidefinite R block. The
        # equations hold for any finite R and the OPF solves it as given, so
        # this is a warning.
        ev = _resistance_eigenvalues(R)
        entry["r_eig_min"] = minimum(ev)
        if _is_nonpassive(ev)
            push!(findings, Finding(WARNING, "W.PROV.NONPASSIVE", :provenance,
                :linecode, id,
                "Linecode '$id' resistance matrix has a negative eigenvalue " *
                "($(round(minimum(ev), sigdigits=3))) — non-passive; the OPF " *
                "uses it as given, and the line can generate power.",
                Dict{String,Any}("r_eigenvalues" => collect(ev))))
        end

        # X block: series reactance is inductive at power frequency —
        # positive diagonals, and the inductance matrix is PSD (energy
        # argument). Both properties survive Kron reduction (Schur
        # complements of sectorial matrices stay sectorial).
        if X isa AbstractMatrix && size(X) == size(R)
            xdiag = [Xm[i, i] for i in 1:n]
            bad = [i for i in 1:n if xdiag[i] <= 0]
            if !isempty(bad)
                push!(findings, Finding(WARNING, "W.PROV.X_NONINDUCTIVE",
                    :provenance, :linecode, id,
                    "Linecode '$id' has non-positive series self-reactance on " *
                    "diagonal entr$(length(bad) == 1 ? "y" : "ies") $(bad) — " *
                    "likely a sign flip or X/B confusion.",
                    Dict{String,Any}("entries" => bad)))
            end
            evx = eigvals(Symmetric((Xm + transpose(Xm)) / 2))
            entry["x_eig_min"] = minimum(evx)
            if minimum(evx) < -1e-9 * max(maximum(abs.(evx)), 1e-12)
                push!(findings, Finding(WARNING, "W.PROV.X_NOT_PSD",
                    :provenance, :linecode, id,
                    "Linecode '$id' reactance matrix has a negative eigenvalue " *
                    "($(round(minimum(evx), sigdigits=3))) — the implied " *
                    "inductance matrix is not physically realizable.",
                    Dict{String,Any}("x_eigenvalues" => collect(evx))))
            end
        end

        # Mutual resistance sign (soft): Carson's earth-return term makes
        # off-diagonal R positive for lines parameterized from geometry
        if n >= 2
            negm = [(i, j) for i in 1:n for j in i+1:n if R[i, j] < -1e-12]
            if !isempty(negm)
                entry["negative_mutual_r"] = negm
                push!(findings, Finding(INFO, "I.PROV.NEGATIVE_MUTUAL_R",
                    :provenance, :linecode, id,
                    "Linecode '$id' has negative mutual resistance entr" *
                    "$(length(negm) == 1 ? "y" : "ies") $(negm) — unusual; " *
                    "Carson-derived matrices have positive mutuals.",
                    Dict{String,Any}("entries" => negm)))
            end
            # Carson fingerprint: report mutual-R statistics
            muts = [R[i, j] for i in 1:n for j in i+1:n]
            entry["mutual_r_mean"]   = sum(muts) / length(muts)
            entry["mutual_r_spread"] = maximum(muts) - minimum(muts)
        end

        # Shunt admittance blocks: G must be passive (PSD, nonneg diag);
        # B comes from the Maxwell capacitance matrix — nonneg diagonals,
        # non-positive off-diagonals, PSD. Same gates apply to inline lines.
        _check_shunt_blocks!(findings, id, :linecode, lc)

        # Balance classification on the phase block (conductors 1–3)
        if n >= 3 && X isa AbstractMatrix && size(X) == size(R)
            entry["balance_status"] = "assessed"
            Zfull = complex.(R, X)
            Z = Zfull[1:3, 1:3]
            entry["phase_block_only"] = n > 3
            entry["additional_conductor_coupling_ratio"] = n > 3 ?
                max(maximum(abs, Zfull[1:3, 4:n]), maximum(abs, Zfull[4:n, 1:3])) /
                    max(maximum(abs, Z), 1e-300) : nothing
            verdict, detail = _classify_balance(Z)
            merge!(entry, detail)
            entry["phase_self_uniform"] = detail["diag_spread"] < 1e-6
            entry["verdict"] = verdict
            source_equivalent = _is_source_equivalent_linecode(lc)
            source_equivalent && (entry["source_equivalent"] = true)
            verdict == "exactly_balanced" && !source_equivalent && push!(seq_ids, id)
            # Coupling and self-term uniformity are separate observations. Keep
            # feedback for unequal diagonal blocks without changing the verdict.
            detail["mutual_to_self_ratio"] < 1e-6 && !source_equivalent && push!(dec_ids, id)
        else
            entry["verdict"] = n >= 3 ? "unassessed" : "not_applicable"
            entry["balance_status"] = n >= 3 ? "indeterminate" : "inapplicable"
            entry["balance_reason"] = n >= 3 ? "missing_or_incompatible_X_matrix" : "requires_three_conductor_block"
        end

        # π-model topology (series / Γ / symmetric-π / asymmetric-π). The
        # case-study-level classification and callouts live in
        # `_classify_line_models`; here we just record the per-linecode verdict.
        _has_readable_shunts(lc) && (entry["pi_model"] = first(_pi_topology(lc)))

        verdict_counts[entry["verdict"]] = get(verdict_counts, entry["verdict"], 0) + 1
        by_lc[id] = entry
    end

    if !isempty(seq_ids)
        observations = Dict{String,Any}(
            "signature" => "equal_self_equal_mutual", "linecodes" => sort(seq_ids),
            "relative_tolerance" => 1e-9,
            "by_linecode" => Dict(id => Dict(k => by_lc[id][k] for k in
                ("diag_spread", "offdiag_spread", "z1", "z0", "n_conductors",
                 "phase_block_only", "additional_conductor_coupling_ratio")) for id in seq_ids))
        push!(findings, Finding(INFO, "I.PROV.SEQ_DERIVED", :provenance,
            :linecode, nothing, _seq_message(seq_ids, by_lc),
            Dict{String,Any}("linecodes" => sort(seq_ids), "evidence_kind" => "observed_series_structure",
                "history_status" => "unverified", "sequence_applicability" => "unassessed",
                "knowledge_ids" => ["PSK-000009"],
                "interpretation" => _finding_interpretation("I.PROV.SEQ_DERIVED", observations))))
    end
    if !isempty(dec_ids)
        observations = Dict{String,Any}(
            "signature" => "negligible_series_coupling", "linecodes" => sort(dec_ids),
            "relative_tolerance" => 1e-6,
            "by_linecode" => Dict(id => Dict(k => by_lc[id][k] for k in
                ("diag_spread", "mutual_to_self_ratio", "phase_self_uniform", "n_conductors", "phase_block_only",
                 "additional_conductor_coupling_ratio")) for id in dec_ids))
        push!(findings, Finding(INFO, "I.PROV.DECOUPLED_PHASES", :provenance,
            :linecode, nothing, _decoupled_message(dec_ids, by_lc),
            Dict{String,Any}("linecodes" => sort(dec_ids), "evidence_kind" => "observed_series_structure",
                "history_status" => "unverified", "sequence_applicability" => "unassessed",
                "knowledge_ids" => ["PSK-000009"],
                "interpretation" => _finding_interpretation("I.PROV.DECOUPLED_PHASES", observations))))
    end
    Dict{String,Any}("by_linecode" => by_lc, "verdict_counts" => verdict_counts)
end

# ---------------------------------------------------------------------------
# π-model topology classification
# ---------------------------------------------------------------------------
# A line (or its linecode template) is stored as a two-sided nominal-π: a
# series impedance Z with a shunt admittance half-block Y_from at the from-end
# and Y_to at the to-end (Y = G + jB). Which of those blocks are populated, and
# whether the two ends are equal, determines the *model topology*:
#
#   series         — no shunt on either end. Pure series impedance. The default
#                    and expected model for LV / short-cable distribution, where
#                    line charging is negligible.
#   symmetric_pi   — shunt on both ends and Y_from ≈ Y_to. The canonical
#                    nominal-π: a uniform reciprocal line splits its total
#                    charging equally between the two terminals. Expected once
#                    charging matters (longer MV/HV overhead, underground cable).
#   asymmetric_pi  — shunt on both ends but Y_from ≠ Y_to. Suspicious: a uniform
#                    line has a symmetric split, so unequal halves usually mean
#                    a network-reduction artifact or a data error.
#   gamma          — shunt on exactly one end (a Γ-section). A legitimate
#                    deliberate lumping of the charging at one terminal, but it
#                    breaks the physical from/to symmetry — worth confirming.
#
# The four blocks are the schema keys G_from/G_to/B_from/B_to; presence is
# tested as "any stored entry is non-zero" (all-zero keys count as absent,
# matching how the model consumes them).

const _PI_SHUNT_PREFIXES = ("G_from_", "G_to_", "B_from_", "B_to_")

_has_readable_shunts(elem) = all(p -> _all_finite(_pattern_keys_to_matrix(elem, p)), _PI_SHUNT_PREFIXES)

_block_nonzero(M) = M isa AbstractMatrix && any(!=(0.0), M)

# Fetch a shunt block as an n×n matrix, zero-padded/truncated to n conductors
# (zeros when the block is absent). Used to compare from/to blocks of possibly
# differing declared dimension on the same footing.
function _block_as(elem::Dict, prefix::AbstractString, n::Int)
    M = _pattern_keys_to_matrix(elem, prefix)
    M isa AbstractMatrix || return zeros(n, n)
    size(M, 1) == n && return M
    Z = zeros(n, n)
    k = min(n, size(M, 1))
    Z[1:k, 1:k] .= M[1:k, 1:k]
    Z
end

"""
    _pi_topology(elem) -> (model::String, detail::Dict)

Classify the π-model topology of one impedance-bearing element — a linecode
template or an inline line — into `"series"`, `"gamma"`, `"symmetric_pi"`, or
`"asymmetric_pi"`. `detail` reports the from/to admittance mismatch, whether a
shunt conductance (dielectric loss) is present, and, for a Γ-section, which
end carries the shunt.
"""
function _pi_topology(elem::Dict)
    Gf = _pattern_keys_to_matrix(elem, "G_from_")
    Gt = _pattern_keys_to_matrix(elem, "G_to_")
    Bf = _pattern_keys_to_matrix(elem, "B_from_")
    Bt = _pattern_keys_to_matrix(elem, "B_to_")

    fr_present = _block_nonzero(Gf) || _block_nonzero(Bf)
    to_present = _block_nonzero(Gt) || _block_nonzero(Bt)
    has_conductance = _block_nonzero(Gf) || _block_nonzero(Gt)

    detail = Dict{String,Any}("has_shunt_conductance" => has_conductance)

    if !fr_present && !to_present
        return ("series", detail)
    elseif fr_present ⊻ to_present
        detail["shunt_end"] = fr_present ? "from" : "to"
        return ("gamma", detail)
    end

    # Both ends carry a shunt — compare Y_from against Y_to on a common size.
    n = maximum(size(M, 1) for M in (Gf, Gt, Bf, Bt) if M isa AbstractMatrix)
    Yf = complex.(_block_as(elem, "G_from_", n), _block_as(elem, "B_from_", n))
    Yt = complex.(_block_as(elem, "G_to_", n),   _block_as(elem, "B_to_", n))
    scale = max(maximum(abs.(Yf)), maximum(abs.(Yt)), 1e-300)
    asym  = maximum(abs.(Yf - Yt)) / scale
    detail["fromto_asymmetry"] = asym
    (asym < 1e-6 ? "symmetric_pi" : "asymmetric_pi", detail)
end

_check_shunt_blocks!(findings, id, ctype, elem) = foreach(_PI_SHUNT_PREFIXES) do prefix
    _check_shunt_block_physics!(findings, id, ctype, prefix, _pattern_keys_to_matrix(elem, prefix))
end

# Shared physics gates for one shunt admittance block, reported against either a
# linecode template or an inline line (`ctype`). A physical G block is passive
# (PSD, non-negative diagonals); the equations hold for any finite G and the OPF
# solves it as given, so a violation is a warning. B blocks come from the Maxwell capacitance matrix
# (PSD, non-negative diagonals, non-positive off-diagonals). Reciprocity (block
# symmetry) is required of both.
function _check_shunt_block_physics!(findings::Vector{Finding}, id,
                                     ctype::Symbol, prefix::AbstractString, M)
    M isa AbstractMatrix && _all_finite(M) || return
    label = uppercasefirst(String(ctype))
    nm = size(M, 1)
    scaleM = max(maximum(abs.(M)), 1e-300)
    if maximum(abs.(M - transpose(M))) / scaleM > 1e-6
        push!(findings, Finding(ERROR, "E.PROV.NONRECIPROCAL", :provenance,
            ctype, id,
            "$label '$id' $(prefix)block is not symmetric — violates reciprocity.",
            nothing))
    end
    if startswith(prefix, "G_")
        if _is_negative_conductance(M)
            push!(findings, Finding(WARNING, "W.PROV.NEGATIVE_G", :provenance,
                ctype, id,
                "$label '$id' $(prefix)conductance block is not positive " *
                "semidefinite; the OPF uses it as given, and the shunt can " *
                "generate power.", nothing))
        end
    else
        evb = eigvals(Symmetric((M + transpose(M)) / 2))
        bad_diag = any(M[i, i] < -1e-9 * scaleM for i in 1:nm)
        bad_eig  = minimum(evb) < -1e-9 * max(maximum(abs.(evb)), 1e-12)
        pos_off  = any(M[i, j] > 1e-9 * scaleM
                       for i in 1:nm for j in 1:nm if i != j)
        if bad_diag || bad_eig
            # PSD and nonnegative diagonals are invariant (capacitance matrix
            # energy argument, preserved by Schur complements)
            push!(findings, Finding(WARNING, "W.PROV.B_SIGN", :provenance,
                ctype, id,
                "$label '$id' $(prefix)susceptance block is not positive " *
                "semidefinite / has negative diagonals — not a physical " *
                "capacitance matrix.", nothing))
        elseif pos_off
            # An exact Maxwell matrix has off-diagonals ≤ 0, and grounding,
            # floating (Kron), bundling and transposition averaging preserve
            # that. A positive mutual with PSD intact therefore comes from how
            # the matrix was computed or entered: the thin-wire potential-
            # coefficient approximation for thick, closely spaced conductors
            # (multicore and aerial bundled cables: positive mutual between
            # diagonally opposite cores), sequence data with C0 > C1, or a
            # sign-convention mix-up. INFO: the matrix stays passive.
            push!(findings, Finding(INFO, "I.PROV.B_OFFDIAG", :provenance,
                ctype, id,
                "$label '$id' $(prefix)block has positive mutual susceptance " *
                "— deviates from the Maxwell sign pattern, which exact " *
                "electrostatics and its reductions preserve; typical of a " *
                "thin-wire calculation for closely spaced cable cores, " *
                "sequence data with C0 > C1, or a sign-convention mix-up.",
                nothing))
        end
    end
end

"""
    _classify_line_models(net, findings) -> Dict

Classify every impedance-bearing element (linecode templates and inline lines)
by π-model topology, and audit the case study for model consistency.

Per element it emits a `W.PROV.ASYMMETRIC_PI` warning for unequal shunt halves,
an `I.PROV.GAMMA_SECTION` note for one-sided shunts, and an
`I.PROV.SHUNT_CONDUCTANCE` note for a modeled dielectric loss (unusual in
distribution). At the case-study level it emits `I.PROV.LINE_MODEL_UNIFORM`
when a single model is used throughout, or `I.PROV.LINE_MODEL_MIXED` when the
network mixes topologies (legitimate for series-short / π-long feeders, but
worth a consistency review).
"""
function _classify_line_models(net::Dict{String,Any},
                               findings::Vector{Finding})::Dict{String,Any}
    # Collect the impedance *definitions*: every linecode, plus every line that
    # carries inline absolute matrices (a line with a `linecode` ref inherits
    # that template's topology and is not double-counted).
    elems = Tuple{Symbol,String,Dict{String,Any}}[]
    for (id, lc) in get(net, "linecode", Dict())
        lc isa Dict || continue
        _pattern_keys_to_matrix(lc, "R_series_") === nothing && continue
        push!(elems, (:linecode, id, lc))
    end
    for (id, l) in get(net, "line", Dict())
        (l isa Dict && _line_has_inline_z(l)) || continue
        push!(elems, (:line, id, l))
    end
    # A shunt that cannot be read leaves the model of its element open, and with it
    # whether the whole case uses one model.
    n_defined = length(elems)
    filter!(((_, _, elem),) -> _has_readable_shunts(elem), elems)
    isempty(elems) && return Dict{String,Any}()

    _label = Dict("series" => "pure series impedance",
                  "symmetric_pi" => "symmetric π",
                  "asymmetric_pi" => "asymmetric π",
                  "gamma" => "Γ (one-sided shunt)")

    by_element = Dict{String,Any}()
    counts = Dict{String,Int}("series" => 0, "gamma" => 0,
                              "symmetric_pi" => 0, "asymmetric_pi" => 0)
    asym_ids = String[]; gamma_ids = String[]; cond_ids = String[]

    for (ctype, id, elem) in elems
        model, detail = _pi_topology(elem)
        counts[model] += 1
        key = "$(ctype):$(id)"
        by_element[key] = merge(
            Dict{String,Any}("model" => model, "component_type" => String(ctype)),
            detail)
        label = uppercasefirst(String(ctype))

        if model == "asymmetric_pi"
            push!(asym_ids, key)
            push!(findings, Finding(WARNING, "W.PROV.ASYMMETRIC_PI", :provenance,
                ctype, id,
                "$label '$id' is an asymmetric π-section: its from-side and " *
                "to-side shunt admittances differ (relative mismatch " *
                "$(round(get(detail, "fromto_asymmetry", 0.0), sigdigits=3))). A " *
                "uniform reciprocal line splits its shunt charging equally " *
                "between both ends; unequal halves usually indicate a " *
                "network-reduction artifact or a data error.", detail))
        elseif model == "gamma"
            push!(gamma_ids, key)
            push!(findings, Finding(INFO, "I.PROV.GAMMA_SECTION", :provenance,
                ctype, id,
                "$label '$id' is a Γ-section: shunt admittance is present only " *
                "on the $(get(detail, "shunt_end", "?"))-side, the other end is " *
                "a pure series connection. Valid as a deliberate lumping of " *
                "charging at one terminal, but it breaks the from/to symmetry " *
                "of a physical line — confirm it is intended.", detail))
        end

        if get(detail, "has_shunt_conductance", false) && model != "series"
            push!(cond_ids, key)
            push!(findings, Finding(INFO, "I.PROV.SHUNT_CONDUCTANCE", :provenance,
                ctype, id,
                "$label '$id' carries a non-zero shunt conductance " *
                "(G_from/G_to) — dielectric-loss / leakage current is modeled. " *
                "This is unusual in distribution networks, where the line shunt " *
                "is normally purely capacitive; confirm it is not an X/B or " *
                "units confusion.", detail))
        end
    end

    present = [m for m in ("series", "symmetric_pi", "asymmetric_pi", "gamma")
               if counts[m] > 0]
    total = sum(values(counts))
    breakdown = join(["$(counts[m]) × $(_label[m])" for m in present], ", ")

    if length(present) == 1 && length(elems) < n_defined
        # No statement about every definition.
    elseif length(present) == 1
        m = present[1]
        note = m == "series" ?
            "Shunt charging is neglected network-wide — expected for LV / " *
            "short-cable networks, but worth confirming for feeders with long " *
            "MV/HV overhead or underground-cable sections." :
               m == "symmetric_pi" ?
            "Every branch carries a symmetric π shunt — line charging is " *
            "represented consistently across the network." :
            "Note this is an unusual choice as a network-wide model (see the " *
            "per-element findings)."
        push!(findings, Finding(INFO, "I.PROV.LINE_MODEL_UNIFORM", :provenance,
            :linecode, nothing,
            "All $total line-model definition(s) use a single, consistent " *
            "model: $(_label[m]). $note",
            Dict{String,Any}("counts" => counts)))
    else
        push!(findings, Finding(INFO, "I.PROV.LINE_MODEL_MIXED", :provenance,
            :linecode, nothing,
            "The case study mixes $(length(present)) line models across " *
            "$total definition(s): $breakdown. A series/π mix is legitimate " *
            "when short spurs are modeled as series impedance and long trunks " *
            "as π-sections, but a mix should be reviewed for consistency — " *
            "especially any asymmetric-π or Γ members.",
            Dict{String,Any}("counts" => counts)))
    end

    Dict{String,Any}("by_element" => by_element, "counts" => counts,
                     "asymmetric_pi" => sort(asym_ids),
                     "gamma" => sort(gamma_ids),
                     "shunt_conductance" => sort(cond_ids))
end

"""
Classify the 3×3 phase block of a complex series impedance matrix.
Spreads are normalized by the largest self-impedance magnitude so that
deviations that are negligible relative to the self term don't block a
balanced verdict.
"""
function _classify_balance(Z::AbstractMatrix)
    d = [Z[1,1], Z[2,2], Z[3,3]]
    o = [Z[i,j] for i in 1:3 for j in 1:3 if i != j]
    dscale = max(maximum(abs.(d)), 1e-300)

    diag_spread = maximum(abs(d[i] - d[j]) for i in 1:3 for j in i+1:3) / dscale
    off_spread  = maximum(abs(a - b) for a in o for b in o) / dscale
    mutual_ratio = maximum(abs.(o)) / dscale

    detail = Dict{String,Any}(
        "diag_spread"          => diag_spread,
        "offdiag_spread"       => off_spread,
        "mutual_to_self_ratio" => mutual_ratio
    )

    verdict = if mutual_ratio < 1e-6 && diag_spread < 1e-6
        "decoupled"
    elseif diag_spread < 1e-9 && off_spread < 1e-9
        "exactly_balanced"
    elseif diag_spread < 1e-2 && off_spread < 1e-2
        "near_balanced"
    else
        "distinct"
    end

    if verdict in ("exactly_balanced", "near_balanced")
        zs = sum(d) / 3
        zm = sum(o) / length(o)
        z1 = zs - zm
        z0 = zs + 2zm
        detail["z1"] = Dict{String,Any}("r" => real(z1), "x" => imag(z1))
        detail["z0"] = Dict{String,Any}("r" => real(z0), "x" => imag(z0))
        detail["z0_z1_ratio"] = abs(z0) / max(abs(z1), 1e-300)
    end

    (verdict, detail)
end

# Exploratory candidates remain separate from declared history and applicability.
# PSK-000008 / PSK-000009 scope the independent scientific checks.
# Phase-to-neutral transformation pattern (PSK-000008, PSK-000009): self terms
# uniform within this relative spread, and mutual/self resistance within this of
# one half. Recorded in each linecode's detail and used by the test, so the two
# cannot drift apart. A pattern definition, not a user-tunable threshold.
const _PN_STRUCTURE_RTOL = 0.01
const _PN_MUTUAL_RATIO_ATOL = 0.06

function _classify_impedance_transformation(net::Dict{String,Any},
                                             findings::Vector{Finding},
                                             lc_result::Dict{String,Any};
                                             voltage_levels=nothing)::Dict{String,Any}
    classified = Dict{String,String}(); evidence = Dict{String,Any}()
    for (id, lc) in sort!(collect(get(net, "linecode", Dict())), by=first)
        lc isa AbstractDict || continue
        get(get(get(lc_result, "by_linecode", Dict()), id, Dict()), "n_conductors", 0) == 3 || continue
        R = _pattern_keys_to_matrix(lc, "R_series_")
        X = _pattern_keys_to_matrix(lc, "X_series_")
        valid = R isa AbstractMatrix && X isa AbstractMatrix && size(R) == size(X) == (3, 3) &&
            all(isfinite, R) && all(isfinite, X)
        nonzero = valid && (any(!iszero, R) || any(!iszero, X))
        detail = Dict{String,Any}("status" => valid ? "assessed" : "indeterminate",
            "reason" => !valid ? "missing_or_invalid_R_X_matrices" : nonzero ? nothing : "zero_series_matrix",
            "candidate" => nothing, "history_status" => haskey(lc, "derivation") ? "declared_unverified" : "unknown",
            "declared_derivation" => get(lc, "derivation", nothing),
            "verified_transformation" => false, "knowledge_ids" => ["PSK-000008", "PSK-000009"],
            "structure_rtol" => _PN_STRUCTURE_RTOL, "mutual_ratio_atol" => _PN_MUTUAL_RATIO_ATOL,
            "uniformity_measure" => "max_pairwise_spread_over_max_abs_self")
        candidate = "unknown"
        if valid
            function spread(M)
                self = [M[i,i] for i in 1:3]
                mutual = [M[i,j] for i in 1:3 for j in 1:3 if i != j]
                max(maximum(self)-minimum(self), maximum(mutual)-minimum(mutual)) / max(maximum(abs, self), 1e-300)
            end
            rspread, xspread = spread(R), spread(X)
            self = sum(R[i,i] for i in 1:3)/3
            ratio = self > 0 ? sum(R[i,j] for i in 1:3 for j in 1:3 if i != j)/6/self : nothing
            # The Schur correction subtracts from the original mutuals and can
            # cancel them. A diagonal result suggests a per-phase model, but
            # does not identify or exclude an earlier reduction.
            Z3 = complex.(R, X)
            coupling = maximum(abs(Z3[i,j]) for i in 1:3 for j in 1:3 if i != j) /
                max(maximum(abs(Z3[i,i]) for i in 1:3), 1e-300)
            detail["phase_coupling_ratio"] = coupling
            if ratio !== nothing && abs(ratio-0.5) < _PN_MUTUAL_RATIO_ATOL && rspread < _PN_STRUCTURE_RTOL
                candidate = xspread < _PN_STRUCTURE_RTOL ? "modified_phase_to_neutral" : "phase_to_neutral"
            elseif nonzero && coupling < 1e-6
                detail["reason"] = "negligible_phase_coupling_origin_unresolved"
            elseif nonzero
                candidate = "kron_reduced"
            end
            detail["candidate"] = candidate == "unknown" ? nothing : candidate
            detail["R_uniformity_residual"] = rspread; detail["X_uniformity_residual"] = xspread
            detail["R_mutual_self_ratio"] = ratio
        end
        classified[id] = candidate; evidence[id] = detail
    end
    isempty(classified) && return Dict{String,Any}()
    vl = voltage_levels === nothing ? _voltage_levels(net) : voltage_levels
    use_context = _linecode_use_context(net, vl)
    for (id, detail) in evidence
        detail["supporting_context"] = get(use_context, id, Dict{String,Any}())
    end
    by_type = Dict{String,Vector{String}}()
    for id in sort!(collect(keys(classified)))
        push!(get!(by_type, classified[id], String[]), id)
    end
    balance = get(lc_result, "by_linecode", Dict())
    for (candidate, code) in (("kron_reduced", "I.PROV.IMPEDANCE_TRANSFORM_KR"),
                              ("phase_to_neutral", "I.PROV.IMPEDANCE_TRANSFORM_PN"),
                              ("modified_phase_to_neutral", "I.PROV.IMPEDANCE_TRANSFORM_MPN"))
        all_ids = get(by_type, candidate, String[])
        for id in all_ids
            _is_source_equivalent_linecode(net["linecode"][id]) &&
                (evidence[id]["finding_suppressed"] = "source_thevenin_equivalent")
        end
        ids = filter(id -> !haskey(evidence[id], "finding_suppressed"), all_ids)
        isempty(ids) && continue
        context = Dict(id => evidence[id]["supporting_context"] for id in ids)
        balanced = filter(id -> get(get(balance, id, Dict()), "verdict", nothing) == "exactly_balanced", ids)
        observations = Dict{String,Any}(
            "candidate" => candidate, "linecodes" => ids,
            "basis" => candidate == "kron_reduced" ? "PN_MPN_patterns_not_matched" : "matrix_pattern",
            "also_exactly_balanced" => balanced,
            "by_linecode" => Dict(id => merge(Dict{String,Any}(k => evidence[id][k] for k in
                ("R_uniformity_residual", "X_uniformity_residual", "R_mutual_self_ratio",
                 "structure_rtol", "mutual_ratio_atol")),
                Dict{String,Any}("pattern_comparison" => _transform_pattern_comparison(evidence[id]))) for id in ids))
        push!(findings, Finding(INFO, code, :provenance, :linecode, nothing,
            _transform_message(candidate, ids, context, balanced),
            Dict{String,Any}("transform_type" => candidate, "linecodes" => ids,
                "evidence_kind" => "heuristic_candidate", "history_verified" => false,
                "knowledge_ids" => ["PSK-000008", "PSK-000009"],
                "interpretation" => _finding_interpretation(code, observations; supporting_context=context))))
    end
    Dict{String,Any}("classification_version" => "2", "by_linecode" => classified, "by_type" => by_type,
        "legacy_projection" => "deprecated_candidate_names_with_explicit_unknown",
        "evidence_by_linecode" => evidence)
end

# Compare one linecode's matrix statistics with the phase-to-neutral reference
# patterns, so a reader sees how close the matrix is to each named pattern.
function _transform_pattern_comparison(detail)
    ratio = get(detail, "R_mutual_self_ratio", nothing)
    rres = get(detail, "R_uniformity_residual", nothing); xres = get(detail, "X_uniformity_residual", nothing)
    rtol = detail["structure_rtol"]; atol = detail["mutual_ratio_atol"]
    rres === nothing && return Dict{String,Any}("criteria" => Any[], "summary" => "matrix statistics unavailable")
    criteria = Any[
        Dict{String,Any}("quantity" => "R_mutual_self_ratio", "value" => ratio, "reference" => 0.5,
            "tolerance" => atol, "required_by" => ["phase_to_neutral", "modified_phase_to_neutral"],
            "met" => ratio !== nothing && abs(ratio - 0.5) < atol),
        Dict{String,Any}("quantity" => "R_uniformity_residual", "value" => rres, "below" => rtol,
            "required_by" => ["phase_to_neutral", "modified_phase_to_neutral"], "met" => rres < rtol),
        Dict{String,Any}("quantity" => "X_uniformity_residual", "value" => xres, "below" => rtol,
            "required_by" => ["modified_phase_to_neutral"], "met" => xres < rtol)]
    fmt(x) = x === nothing ? "undefined" : string(round(x; sigdigits=2))
    summary = "R mutual/self $(fmt(ratio)) (phase-to-neutral patterns need 0.5 ± $atol); " *
        "R uniformity residual $(fmt(rres)) (need < $rtol); " *
        "X uniformity residual $(fmt(xres)) (modified phase-to-neutral needs < $rtol)"
    Dict{String,Any}("criteria" => criteria, "summary" => summary)
end

function _transform_message(candidate, ids, context, balanced)
    n = length(ids); list = join(ids, ", ")
    if candidate == "phase_to_neutral"
        return "$n three-wire linecode(s) look like a phase-to-neutral equivalent (uniform R, mutual ≈ ½ self, X varies): " *
            "neutral resistance folded into the phases. That is exact only for a single-grounded neutral with no current " *
            "to earth. Compare with the source four-wire and grounding data: $list."
    elseif candidate == "modified_phase_to_neutral"
        return "$n three-wire linecode(s) look like a modified phase-to-neutral equivalent (uniform R and X, R mutual ≈ ½ self): " *
            "neutral resistance folded in and reactance symmetrized. Check the earth-current assumptions and actual geometry: $list."
    end
    kinds = [_kron_context_kind(context[id]) for id in ids]
    n_lv = count(==("lv_without_neutral"), kinds)
    n_unused = count(==("unused"), kinds)
    n_mv = count(==("mv_hv_only"), kinds)
    n_other_lv = count(==("lv_with_neutral"), kinds)
    n_delta = count(k -> k in ("lv_delta_fed", "native_three_wire"), kinds)
    n_unknown = count(id -> _kron_context_kind(context[id]) == "unassessed" ||
        get(context[id], "n_unassessed_lines", 0) > 0, ids)
    parts = ["$n three-wire linecode(s) match neither phase-to-neutral pattern: a weak hint of Kron reduction."]
    if n_lv > 0
        push!(parts, "$n_lv of $n are used on LV lines without a represented neutral; review possible neutral rise.")
    elseif n_unknown > 0 || n_other_lv > 0
        push!(parts, "Use is mixed, unassessed or LV with a represented neutral; inspect voltage and conductor data.")
    elseif n_delta > 0
        push!(parts, "LV use is on delta-fed levels, which are three-wire by construction (any other use is " *
            "known MV/HV), so this is context only.")
    elseif n_mv > 0
        push!(parts, "Known MV/HV use only; three-wire is normal there, so this is context only.")
    end
    n_lv > 0 && n_unknown > 0 && push!(parts, "$n_unknown have mixed/unassessed use.")
    n_unused > 0 && push!(parts, "$n_unused are not used by any line.")
    isempty(balanced) || push!(parts, "$(length(balanced)) also match I.PROV.SEQ_DERIVED.")
    join(parts, " ") * " Check the original conductor data: $list."
end

# Messages carry the likely meaning, why it matters and one check (about 300
# characters before the id list). Scope caveats live in the interpretation.
function _seq_message(ids, by_lc)
    ids = sort(ids); n = length(ids); list = join(ids, ", ")
    nx = count(id -> by_lc[id]["phase_block_only"], ids); n3 = n - nx
    if nx == 0
        "$n linecode(s) have equal self and equal mutual phase impedances, usually from sequence values (r1, x1, r0, x0) " *
            "or a transposition assumption. Then the lines add no geometric unbalance and any return path is folded into Z0. " *
            "Check the source data: $list."
    elseif n3 == 0
        "$n linecode(s) have a balanced phase block and an explicit extra conductor. Sequence input materialized by a " *
            "converter, separately supplied neutral parameters, transposition or physical symmetry can explain this. " *
            "Inspect that conductor's coupling and grounding: $list."
    else
        "$n linecode(s) have equal self and equal mutual phase impedances: $n3 three-wire (likely sequence values or " *
            "transposition) and $nx with an explicit extra conductor (possibly sequence-built or symmetric). " *
            "Check the source data: $list."
    end
end

function _decoupled_message(ids, by_lc)
    ids = sort(ids); n = length(ids)
    nu = count(id -> _uncoupled_extra(by_lc[id]), ids)
    extra = nu > 0 ? " $nu keep an extra conductor with no coupling to the phases (a placeholder neutral?)." : ""
    nn = count(id -> !by_lc[id]["phase_self_uniform"], ids)
    effect = nn == 0 ? "For their nearly uniform phase blocks, Z0 ≈ Z1; review the return path." :
        "$nn have unequal self terms, so sequence networks may still couple."
    "$n linecode(s) have negligible mutual phase coupling, suggesting independent per-phase data. " *
        "$effect$extra Check coordinates and source parameters: $(join(ids, ", "))."
end

# ---------------------------------------------------------------------------
# Geometry cross-check: linecodes that carry a `line_geometry` back-reference
# are re-derived from the geometry and compared to their stored matrices.
# Catches stale hand-edits and geometry changes that were not recompiled
# (analogous to the transformer Yprim cross-check gate).
# ---------------------------------------------------------------------------

function _crosscheck_geometry_linecodes(net::Dict{String,Any},
                                        findings::Vector{Finding})::Dict{String,Any}
    checked = String[]
    mismatched = String[]
    for (id, lc) in get(net, "linecode", Dict())
        lc isa Dict || continue
        gid = get(lc, "line_geometry", nothing)
        gid isa AbstractString || continue
        haskey(get(net, "line_geometry", Dict()), gid) || continue  # E.INT covers this
        # Values that cannot be read neither match the geometry nor contradict it.
        isempty(_unreadable_numbers("linecode", lc)) || continue

        tmp = Dict{String,Any}(
            "wire_data"     => get(net, "wire_data", Dict{String,Any}()),
            "line_geometry" => get(net, "line_geometry", Dict{String,Any}()),
            "linecode"      => Dict{String,Any}())
        derived = try
            compile_linecode(tmp, String(gid))
            tmp["linecode"][gid]
        catch err
            push!(findings, Finding(WARNING, "W.PROV.GEOMETRY_UNCOMPILABLE",
                :provenance, :linecode, id,
                "Linecode '$id' references line_geometry '$gid' which fails " *
                "to compile: $(sprint(showerror, err))"))
            continue
        end
        push!(checked, id)

        worst = 0.0
        for prefix in ("R_series_", "X_series_", "B_from_", "B_to_")
            A = _pattern_keys_to_matrix(lc,      prefix)
            D = _pattern_keys_to_matrix(derived, prefix)
            A === nothing && D === nothing && continue
            n = D === nothing ? size(A, 1) : size(D, 1)
            Am = A === nothing ? zeros(n, n) : A
            Dm = D === nothing ? zeros(n, n) : D
            if size(Am) != size(Dm)
                worst = Inf
                continue
            end
            scale = max(maximum(abs.(Am)), maximum(abs.(Dm)), 1e-300)
            worst = max(worst, maximum(abs.(Am - Dm)) / scale)
        end
        # The derivation fixes more than the four matrices. It produces no
        # shunt conductance, and it carries the wire ratings into `i_max`: a
        # linecode that kept an old rating after its wire was re-rated is
        # stale in the field the thermal limits are read from.
        fields = String[]
        worst > 1e-6 && push!(fields, "matrices")
        for prefix in ("G_from_", "G_to_")
            G = _pattern_keys_to_matrix(lc, prefix)
            if G !== nothing && any(!iszero, G)
                push!(fields, prefix * "*")
                worst = max(worst, 1.0)
            end
        end
        rated = get(derived, "i_max", nothing)
        if rated isa AbstractVector
            stored = get(lc, "i_max", nothing)
            same = stored isa AbstractVector && length(stored) == length(rated) &&
                all(x -> x isa Real, stored) &&
                all(isapprox(Float64(stored[k]), Float64(rated[k]); rtol=1e-6)
                    for k in eachindex(rated))
            if !same
                push!(fields, "i_max")
                dev = stored isa AbstractVector && length(stored) == length(rated) &&
                      all(x -> x isa Real, stored) ?
                      maximum(abs(Float64(stored[k]) - Float64(rated[k])) /
                              max(abs(Float64(rated[k])), 1e-300) for k in eachindex(rated)) : Inf
                worst = max(worst, dev)
            end
        end
        if !isempty(fields)
            push!(mismatched, id)
            push!(findings, Finding(WARNING, "W.PROV.GEOMETRY_MISMATCH",
                :provenance, :linecode, id,
                "Linecode '$id' does not match a re-derivation from its " *
                "line_geometry '$gid' in $(join(fields, ", ")) (worst relative " *
                "deviation $(round(worst, sigdigits=3))) — the stored values are " *
                "stale or hand-edited; recompile with " *
                "compile_linecode(net, \"$gid\"; force=true) or drop the " *
                "back-reference.",
                Dict{String,Any}("line_geometry" => gid,
                                 "relative_deviation" => worst,
                                 "fields" => fields)))
        end
    end
    Dict{String,Any}("n_checked" => length(checked),
                     "checked" => sort(checked),
                     "mismatched" => sort(mismatched))
end

# ---------------------------------------------------------------------------
# Inline absolute line matrices — the same physics gates as linecodes
# (reciprocity, passivity, inductive reactance), reported on the line.
# ---------------------------------------------------------------------------

# Eigenvalues of the symmetric part of a resistance matrix, and whether one is
# negative beyond rounding.
_resistance_eigenvalues(R) = eigvals(Symmetric((R + transpose(R)) / 2))
_is_nonpassive(ev) = minimum(ev) < -1e-9 * max(maximum(abs.(ev)), 1e-12)

# Whether a conductance block has a negative diagonal or a negative eigenvalue
# beyond rounding (`W.PROV.NEGATIVE_G`).
_is_negative_conductance(G) =
    any(G[i, i] < -1e-12 for i in 1:size(G, 1)) ||
    _is_nonpassive(eigvals(Symmetric((G + transpose(G)) / 2)))

# Whether the series resistance or a shunt conductance a line is solved with,
# inline or from its linecode, is non-passive (`W.PROV.NONPASSIVE`,
# `W.PROV.NEGATIVE_G`).
function _line_is_nonpassive(net, line)
    line isa AbstractDict || return false
    owner = _line_has_inline_z(line) ? line :
        get(get(net, "linecode", Dict()), get(line, "linecode", nothing), nothing)
    owner isa AbstractDict || return false
    R = _pattern_keys_to_matrix(owner, "R_series_")
    R isa AbstractMatrix && all(isfinite, R) &&
        _is_nonpassive(_resistance_eigenvalues(R)) && return true
    return any(("G_from_", "G_to_")) do prefix
        G = _pattern_keys_to_matrix(owner, prefix)
        G isa AbstractMatrix && all(isfinite, G) && _is_negative_conductance(G)
    end
end

function _check_inline_line_matrices(net::Dict{String,Any},
                                     findings::Vector{Finding})::Dict{String,Any}
    checked = String[]
    for (id, l) in get(net, "line", Dict())
        l isa Dict && _line_has_inline_z(l) || continue
        R = _pattern_keys_to_matrix(l, "R_series_")
        R === nothing && continue
        X = _pattern_keys_to_matrix(l, "X_series_")
        if !(_all_finite(R) && _all_finite(X))
            _check_shunt_blocks!(findings, id, :line, l)
            continue
        end
        push!(checked, id)
        n = size(R, 1)
        Xm = (X isa AbstractMatrix && size(X) == size(R)) ? X : zeros(n, n)

        scale = max(maximum(abs.(R)), maximum(abs.(Xm)), 1e-300)
        asym  = max(maximum(abs.(R - transpose(R))),
                    maximum(abs.(Xm - transpose(Xm)))) / scale
        if asym > 1e-6
            push!(findings, Finding(ERROR, "E.PROV.NONRECIPROCAL", :provenance,
                :line, id,
                "Line '$id' inline impedance matrix is not symmetric " *
                "(relative asymmetry $(round(asym, sigdigits=3))) — violates " *
                "reciprocity; likely data corruption.",
                Dict{String,Any}("asymmetry" => asym)))
        end

        ev = _resistance_eigenvalues(R)
        if _is_nonpassive(ev)
            push!(findings, Finding(WARNING, "W.PROV.NONPASSIVE", :provenance,
                :line, id,
                "Line '$id' inline resistance matrix has a negative " *
                "eigenvalue ($(round(minimum(ev), sigdigits=3))) — non-passive; " *
                "the OPF uses it as given, and the line can generate power.",
                Dict{String,Any}("r_eigenvalues" => collect(ev))))
        end

        if X isa AbstractMatrix && size(X) == size(R)
            bad = [i for i in 1:n if Xm[i, i] <= 0]
            if !isempty(bad)
                push!(findings, Finding(WARNING, "W.PROV.X_NONINDUCTIVE",
                    :provenance, :line, id,
                    "Line '$id' inline matrix has non-positive series " *
                    "self-reactance on diagonal entr" *
                    "$(length(bad) == 1 ? "y" : "ies") $(bad).",
                    Dict{String,Any}("entries" => bad)))
            end
            evx = eigvals(Symmetric((Xm + transpose(Xm)) / 2))
            if minimum(evx) < -1e-9 * max(maximum(abs.(evx)), 1e-12)
                push!(findings, Finding(WARNING, "W.PROV.X_NOT_PSD",
                    :provenance, :line, id,
                    "Line '$id' inline reactance matrix has a negative " *
                    "eigenvalue ($(round(minimum(evx), sigdigits=3))) — the " *
                    "implied inductance matrix is not physically realizable.",
                    Dict{String,Any}("x_eigenvalues" => collect(evx))))
            end
        end

        # Inline lines can carry their own π-shunt blocks — same physics gates
        # as a linecode template (reciprocity, G passivity, B Maxwell sign).
        _check_shunt_blocks!(findings, id, :line, l)
    end
    Dict{String,Any}("n_checked" => length(checked), "checked" => sort(checked))
end

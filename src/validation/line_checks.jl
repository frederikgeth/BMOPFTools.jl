# validation/line_checks.jl
#
# The integrity checks of lines, line codes and switches: one impedance source per line,
# no conductor with mutual but without self impedance, matrices and limits with one entry
# per conductor, and padded matrices. The columns of
# `NetworkTables` clear the lines and switches without a fault, and the others are judged
# on their records, as in `node_use.jl`. Line codes are few and are read from records.

_linecode_dicts(net) = [(id, lc) for (id, lc) in get(net, "linecode", Dict()) if lc isa Dict]

# The largest self impedance of a matrix pair; an X of another size does not count.
_largest_self_impedance(R, X) = maximum(
    hypot(R[k, k], X isa AbstractMatrix && size(X) == size(R) ? X[k, k] : 0.0) for k in axes(R, 1))

"""
    _check_line_impedances!(net, findings) -> (n_issues, code_sizes, z)

Check that each line has exactly one impedance source, with one row per conductor.
`code_sizes` holds the number of conductors of each line code with a resistance matrix,
and `z` pairs of a line id and its largest self impedance (Ω), for the lines that have one.
"""
function _check_line_impedances!(net, findings)
    t = _topology_tables(net)
    before = length(findings)
    code_sizes = Dict{String,Int}()
    for (id, lc) in _linecode_dicts(net)
        R = _linecode_matrix(lc, :R_series_)
        R isa AbstractMatrix && (code_sizes[id] = size(R, 1))
    end
    # Conductors and largest self impedance of each row of the impedance table.
    blocks = [isempty(R) ? (0, NaN) : (size(R, 1), _largest_self_impedance(R, t.impedance.X_series[r]))
              for (r, R) in ((r, t.impedance.R_series[r]) for r in eachindex(t.impedance.id))]
    z = Tuple{String,Float64}[]
    for (i, id) in enumerate(t.line.id)
        row = _sound_impedance_row(t, i)
        n, z_self = row == 0 ? (0, NaN) : blocks[row]
        if row != 0 && n == 0
            continue                                    # a line code without a matrix
        elseif row != 0 && length(t.line.terminal_map_from[i]) == n == length(t.line.terminal_map_to[i])
            len = t.line.length[i]
            push!(z, (id, row == t.line.inline[i] || !isdeclared(len) ? z_self : z_self * len))
        else
            line = net["line"][id]
            z_line = line isa Dict ? _judge_line_impedance!(findings, net, id, line, code_sizes) : nothing
            z_line === nothing || push!(z, (id, z_line))
        end
    end
    return (; n_issues=length(findings) - before, code_sizes, z)
end

# The row of the impedance table of a line with one readable source and no fault, or 0.
function _sound_impedance_row(t::NetworkTables, i)
    inline, code = t.line.inline[i], t.line.linecode[i]
    row = max(inline, code)
    min(inline, code) == 0 && row != 0 || return Int32(0)
    (haskey(t.extras, (:line, Int32(i))) || haskey(t.extras, (:impedance, row))) && return Int32(0)
    if inline != 0
        # The entry `1_1` marks a line with impedances of its own.
        R = t.impedance.R_series[row]
        !isempty(R) && !iszero(R[1, 1]) || return Int32(0)
    end
    return row
end

# Judge one line on its record. Returns its largest self impedance, or `nothing`.
function _judge_line_impedance!(findings, net, id, line, code_sizes)
    code = get(line, "linecode", nothing)
    has_inline = _line_has_inline_z(line)
    # exactly one impedance source: linecode XOR inline absolute matrices
    if (code isa AbstractString) == has_inline
        push!(findings, Finding(ERROR, "E.INT.LINE_IMPEDANCE_SOURCE",
            :integrity, :line, id,
            has_inline ?
                "Line '$id' has BOTH a linecode reference and inline " *
                "R_series_/X_series_ matrices — ambiguous; a line carries " *
                "exactly one impedance source." :
                "Line '$id' has NO impedance source — provide either a " *
                "`linecode` (+ `length`) or inline absolute " *
                "R_series_/X_series_ matrices [Ω].",
            Dict{String,Any}("linecode" => code, "inline" => has_inline)))
        return nothing
    end
    if has_inline
        # ABSOLUTE matrices, not scaled by the length
        R = _pattern_keys_to_matrix(line, "R_series_")
        X = _pattern_keys_to_matrix(line, "X_series_")
        R isa AbstractMatrix || return nothing
        scale = 1.0
    else
        linecodes = get(net, "linecode", Dict())
        if !haskey(linecodes, code)
            push!(findings, Finding(ERROR, "E.INT.UNKNOWN_LINECODE", :integrity,
                :line, id,
                "Line '$id' references unknown linecode '$code'.",
                Dict{String,Any}("linecode" => code)))
            return nothing
        end
        haskey(code_sizes, code) || return nothing
        R = _linecode_matrix(linecodes[code], :R_series_)
        X = _linecode_matrix(linecodes[code], :X_series_)
        scale = _line_length_m(line)
    end
    n = size(R, 1)
    from = get(line, "terminal_map_from", nothing); to = get(line, "terminal_map_to", nothing)
    _index_strings(from) && _index_strings(to) || return nothing
    if length(from) != n || length(to) != n
        counts = Dict{String,Any}("n" => n, "from" => length(from), "to" => length(to))
        has_inline || (counts["linecode"] = code)
        push!(findings, Finding(ERROR, "E.INT.LINE_DIM_MISMATCH", :integrity, :line, id,
            "Line '$id' has terminal maps of length ($(length(from)), $(length(to))) but its " *
            (has_inline ?
                "inline impedance matrix is $n×$n. Matrix row k is the " *
                "impedance seen by terminal-map entry k, so the counts must " *
                "match exactly; there is no meaningful truncation." :
                "linecode '$code' is $n×$n. Matrix row k is the impedance seen " *
                "by terminal-map entry k, so the counts must match exactly — a " *
                "$n-conductor linecode belongs on a $n-terminal line. Silently " *
                "truncating to the shorter length (as some tools do) drops " *
                "conductors and mutual coupling, or misaligns matrix rows with " *
                "terminal roles, producing plausible-but-wrong results."),
            merge(_line_connection_evidence(net, id, line), counts)))
    end
    z_self = _largest_self_impedance(R, X) * scale
    return isfinite(z_self) ? z_self : nothing
end

"""
    _zero_self_couplings(is_zero, n) -> Vector{@NamedTuple{conductor::Int, mutuals::Vector{Int}}}

The conductors of an `n`-conductor series impedance matrix whose self-impedance is zero
while their row has a nonzero mutual impedance, each with the columns of those entries.
`is_zero(k, j)` says whether entry `(k, j)` is zero. Validation and the OPF builder share
this rule (`E.INT.ZERO_SELF_IMPEDANCE`). A row of zeros is an ideal conductor and is not
among them.
"""
function _zero_self_couplings(is_zero, n)
    found = @NamedTuple{conductor::Int, mutuals::Vector{Int}}[]
    for k in 1:n
        is_zero(k, k) || continue
        mutuals = [j for j in 1:n if !is_zero(k, j)]
        isempty(mutuals) || push!(found, (; conductor=k, mutuals))
    end
    return found
end

const _ZERO_SELF_IMPEDANCE_REASON =
    "The voltage along such a conductor does not depend on its own current, so between " *
    "two terminals held at one voltage (two earthed neutrals, for example) the model is " *
    "singular or forces the currents of the other conductors. A real conductor has a " *
    "self-impedance: supply it, or clear the whole row and column for an ideal conductor."

# The lines named in the evidence of one linecode; `n_lines` counts them all.
const _ZERO_SELF_LINE_WITNESSES = 20

# Whether a row of the impedance table may have a zero self-impedance. Matrices of
# different sizes are left to the record.
function _may_have_zero_self(R, X)
    isempty(R) && isempty(X) && return false
    isempty(R) || isempty(X) || size(R) == size(X) || return true
    M = isempty(R) ? X : R
    return any(k -> iszero(M[k, k]) && (isempty(R) || isempty(X) || iszero(X[k, k])), axes(M, 1))
end

# Report the linecodes that lines use, and the lines with matrices of their own, in which
# a conductor has a zero self-impedance and a nonzero mutual impedance. Judges the matrix
# the OPF would build with: a linecode no line uses, or one used at zero length only, does
# not reach the model.
function _check_zero_self_impedances!(net, findings)
    t = _topology_tables(net)
    linecodes = get(net, "linecode", Dict())
    suspect = [_may_have_zero_self(t.impedance.R_series[r], t.impedance.X_series[r])
               for r in eachindex(t.impedance.id)]
    users = Dict{String,Vector{String}}()                   # linecode => its lines
    for (i, id) in enumerate(t.line.id)
        row, _, faulty = _line_source(t, net, i)
        faulty === nothing && (row == 0 || !suspect[row]) && continue
        line = net["line"][id]; line isa Dict{String,Any} || continue
        Z = _unless_malformed(() -> first(_line_z_complex(line, linecodes)))
        Z === nothing && continue
        couplings = _zero_self_couplings((k, j) -> iszero(Z[k, j]), size(Z, 1))
        isempty(couplings) && continue
        if _line_has_inline_z(line)
            push!(findings, _zero_self_finding(:line, id, Z, couplings, "Ω", [id]))
        else
            push!(get!(users, line["linecode"], String[]), id)
        end
    end
    for code in sort!(collect(keys(users)))
        # Per meter, as the linecode declares it: a line without a length is 1 m long.
        Z = first(_line_z_complex(Dict{String,Any}("linecode" => code), linecodes))
        couplings = _zero_self_couplings((k, j) -> iszero(Z[k, j]), size(Z, 1))
        push!(findings, _zero_self_finding(:linecode, code, Z, couplings, "Ω/m", sort!(users[code])))
    end
    return nothing
end

function _zero_self_finding(kind, id, Z, couplings, unit, lines)
    entries = [Dict{String,Any}("conductor" => c.conductor, "mutual_entries" =>
                   [Dict{String,Any}("row" => c.conductor, "column" => j,
                        "r" => real(Z[c.conductor, j]), "x" => imag(Z[c.conductor, j]))
                    for j in c.mutuals]) for c in couplings]
    owner = kind === :line ? "Line '$id' (inline matrices)" : "Linecode '$id'"
    named = join(("conductor $(c.conductor) (mutual to $(join(c.mutuals, ", ")))" for c in couplings), "; ")
    return Finding(ERROR, "E.INT.ZERO_SELF_IMPEDANCE", :integrity, kind, id,
        "$owner has zero series self-impedance but nonzero mutual impedance on $named. " *
        _ZERO_SELF_IMPEDANCE_REASON,
        Dict{String,Any}("conductors" => entries, "unit" => unit, "n_lines" => length(lines),
            "lines" => first(lines, _ZERO_SELF_LINE_WITNESSES)))
end

"""
    _check_branch_limit_sizes!(net, findings, code_sizes) -> Int

Check that `i_max` and `s_max` of line codes, and `s_max` of lines and switches, have one
entry per conductor. Returns the number of issues.
"""
function _check_branch_limit_sizes!(net, findings, code_sizes)
    before = length(findings)
    reported = Set{String}()        # line codes with a wrong `s_max`
    for (id, lc) in _linecode_dicts(net)
        haskey(code_sizes, id) || continue
        n = code_sizes[id]
        i_max = get(lc, "i_max", nothing)
        if i_max isa AbstractVector && length(i_max) != n
            push!(findings, Finding(WARNING, "W.INT.DIM_MISMATCH", :integrity,
                :linecode, id,
                "Linecode '$id': i_max has $(length(i_max)) entries but the " *
                "impedance matrix is $n×$n.",
                Dict{String,Any}("field" => "i_max")))
        end
        s_max = get(lc, "s_max", missing)
        issue = _s_max_shape_issue(s_max, n; empty_is_absent=false)
        issue === nothing && continue
        push!(reported, id)
        push!(findings, _branch_s_max_finding(:linecode, id, "Linecode '$id'",
            s_max, issue, n, "a line that takes its s_max from this linecode"))
    end
    t = _topology_tables(net)
    for (kind, table) in ((:line, t.line), (:switch, t.switch)), i in eachindex(table.id)
        _has_sized_s_max(t, kind, table, i) ||
            _judge_branch_s_max!(findings, net, kind, table.id[i], reported)
    end
    return length(findings) - before
end

function _has_sized_s_max(t::NetworkTables, kind, table, i)
    haskey(t.extras, (kind, Int32(i))) && return false
    n = length(table.terminal_map_from[i])
    n == length(table.terminal_map_to[i]) || return true    # these have a Finding of their own
    own = length(table.s_max[i])
    own == 0 && kind === :line || return own in (0, n)
    row = table.linecode[i]
    return row == 0 || !haskey(t.extras, (:impedance, row)) && length(t.impedance.s_max[row]) in (0, n)
end

# A line's own `s_max`, or the one it takes from its linecode, and a switch's. The
# linecode is reported itself when its own matrix gives the dimension; a ratings-only
# linecode has none. Unequal terminal maps give no expected length.
function _judge_branch_s_max!(findings, net, kind, id, reported)
    record = net[String(kind)][id]
    record isa Dict || return
    from = get(record, "terminal_map_from", nothing); to = get(record, "terminal_map_to", nothing)
    _index_strings(from) && _index_strings(to) && length(from) == length(to) || return
    s_max = get(record, "s_max", missing)
    owner = kind === :line ? "Line '$id'" : "Switch '$id'"
    code = kind === :line ? get(record, "linecode", nothing) : nothing
    if s_max === missing && code isa AbstractString && !(code in reported)
        lc = get(get(net, "linecode", Dict()), code, nothing)
        if lc isa Dict
            s_max = get(lc, "s_max", missing)
            owner *= ", linecode '$code'"
        end
    end
    issue = _s_max_shape_issue(s_max, length(from); empty_is_absent=false)
    issue === nothing || push!(findings,
        _branch_s_max_finding(kind, id, owner, s_max, issue, length(from), "the $kind"))
    return
end

# Line codes with an all-zero row and column in both R and X. Returns their number.
function _check_padded_matrices!(net, findings)
    padded = String[]
    for (id, lc) in _linecode_dicts(net)
        R = _linecode_matrix(lc, :R_series_)
        R isa AbstractMatrix && size(R, 1) > 1 || continue
        X = _linecode_matrix(lc, :X_series_)
        same_size = X isa AbstractMatrix && size(X) == size(R)
        zero_at(i, j) = iszero(R[i, j]) && (!same_size || iszero(X[i, j]))
        any(i -> all(j -> zero_at(i, j) && zero_at(j, i), axes(R, 1)), axes(R, 1)) && push!(padded, id)
    end
    isempty(padded) && return 0
    sort!(padded)
    push!(findings, Finding(WARNING, "W.INT.PADDED_MATRIX", :integrity,
        :linecode, nothing,
        "$(length(padded)) linecode(s) contain all-zero row/column pairs " *
        "— padded conductors slow NLP solvers substantially; shrink the " *
        "matrix and use terminal maps: $(join(padded, ", ")).",
        Dict{String,Any}("linecodes" => padded)))
    return length(padded)
end

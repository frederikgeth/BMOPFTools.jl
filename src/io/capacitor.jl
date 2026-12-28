# io/capacitor.jl
#
# Fixed (nameplate-rated) shunt capacitor banks.
#
# A capacitor is a constant susceptance B = q_rated / v_nom² (per phase for
# WYE, per pair for DELTA, single for SINGLE_PHASE) that delivers the
# voltage-dependent reactive power Q = B·V². It is electrically a
# connection-aware shunt, so the OPF compiles it to a terminal-space susceptance
# matrix and reuses the standard shunt current injection. No decision variables
# (fixed); controllable/smooth capacitors are a future extension.
#
# Data shape (subtype-less top-level `capacitor`):
#   bus, terminal_map, configuration ∈ {WYE, SINGLE_PHASE, DELTA},
#   q_rated :: Vector  (var; per phase for WYE, per pair for DELTA, length 1 for
#                       SINGLE_PHASE), v_nom :: Number (V).
#
# `v_nom` is phase-to-neutral for WYE/SINGLE_PHASE and line-to-line for DELTA.

"""
    _cap_susceptances(cap; owner="Capacitor") -> Vector{Float64}

Per-unit-of-configuration susceptances `B = q_rated ./ v_nom²` (S), in whatever
units the dict currently holds (SI, or per-unit after `_pu_scale_capacitors!`).
`owner` starts the error messages.
"""
function _cap_susceptances(cap::Dict{String,Any}; owner="Capacitor")::Vector{Float64}
    q = Float64.(get(cap, "q_rated", Float64[]))
    # `v_nom` has no meaningful default. A fallback of 1.0 would be one volt in
    # an SI model and one per-unit voltage in a per-unit model — two different
    # capacitors from the same record — so a missing value is rejected, as it
    # is for voltage-dependent loads.
    haskey(cap, "v_nom") || throw(ArgumentError(
        "$owner requires v_nom: the susceptance B = q_rated / v_nom² " *
        "cannot be formed without the nominal voltage the rating refers to."))
    v = Float64(cap["v_nom"])
    # B = q_rated / v_nom² is undefined at v_nom ≤ 0. Silently zeroing the
    # susceptance masks a data error as a no-op capacitor; reject it instead.
    v > 0.0 || error("$owner requires a strictly positive v_nom (got $v); " *
        "the susceptance B = q_rated / v_nom² is undefined at zero.")
    q ./ v^2
end

"""
    _cap_neutral_labels(net) -> Union{Set{String},Nothing}

The neutral labels a capacitor's WYE neutral is resolved with: the declared
`terminal_conventions` neutral labels when the case declares them (they are
authoritative), otherwise `nothing`, which selects the naming convention. A
malformed declaration also gives `nothing`; validation reports it separately.
"""
function _cap_neutral_labels(net)
    net isa Dict{String,Any} && haskey(net, "terminal_conventions") || return nothing
    roles = try _terminal_roles(net) catch; return nothing end
    roles.inferred ? nothing : roles.neutral
end

_cap_no_neutral_length_message(tm, n) =
    "no terminal of the WYE terminal_map $(tm) is a neutral, so each gets its " *
    "own element to earth and q_rated needs $(length(tm)) entries, got $n. " *
    "Declare the star point as a neutral in terminal_conventions, or give one " *
    "rating per phase."

"""
    _cap_bmatrix(cap; neutral_labels=nothing, name=nothing) -> (terminals, B)

Assemble the terminal-space susceptance matrix `B` (S, imaginary admittance) for
a capacitor, in the order of its `terminal_map`. Each elementary capacitor across
terminals `(p, q)` adds the reciprocal 2-node stamp `b·[[1,-1],[-1,1]]`:

- **WYE** — one stamp per phase, between that phase and the neutral. Without a
  neutral in the map the star point is earth, as for a WYE load or generator:
  each phase gets `b` on its diagonal and nothing else (a solidly grounded star);
- **SINGLE_PHASE** — one stamp between the two terminals;
- **DELTA** — one stamp per phase pair `(k, k%n+1)`; a two-terminal map is ONE
  pair, as for DELTA loads and generators (walking it cyclically would stamp
  the same pair twice and double the bank).

The WYE neutral is found with `neutral_labels`, the case's resolved neutral
labels (`_cap_neutral_labels(net)`), so a declared `terminal_conventions`
neutral is honored; with `nothing` it falls back to the naming convention. When no
terminal of the map is a neutral, `q_rated` must have one entry per terminal: a
shorter vector (`["1","2","3","4"]` with three ratings) means that one of them was
meant as the star point, and the bank is refused rather than earthed. A missing
`configuration` reads as WYE; any other unrecognized value raises an
`ArgumentError` instead of silently becoming WYE. `name` is the bank's id, for
the error messages.

The result is symmetric and feeds the existing shunt current injector (with
`G = nothing`).
"""
function _cap_bmatrix(cap::Dict{String,Any}; neutral_labels=nothing, name=nothing)
    owner = name === nothing ? "Capacitor" : "Capacitor '$name'"
    tm  = Vector{String}(string.(get(cap, "terminal_map", String[])))
    cfg = uppercase(string(get(cap, "configuration", "WYE")))
    cfg in ("WYE", "DELTA", "SINGLE_PHASE") || throw(ArgumentError(
        "$owner: configuration must be WYE, DELTA or SINGLE_PHASE " *
        "(got $(repr(get(cap, "configuration", nothing))))."))
    n   = length(tm)
    B   = zeros(Float64, n, n)
    susc = _cap_susceptances(cap; owner)
    isempty(tm) && return (tm, B)

    stamp!(i, j, b) = begin
        B[i, i] += b; B[j, j] += b; B[i, j] -= b; B[j, i] -= b
    end

    if cfg == "DELTA"
        # Across each phase pair (cyclic). q_rated[k] ↔ pair (k, k%n+1); a
        # two-terminal bank is the single pair (1, 2).
        for k in 1:(n == 2 ? 1 : n)
            b = k <= length(susc) ? susc[k] : 0.0
            stamp!(k, (k % n) + 1, b)
        end
    elseif cfg == "SINGLE_PHASE"
        n >= 2 && stamp!(1, 2, isempty(susc) ? 0.0 : susc[1])
    else  # WYE
        np  = neutral_labels === nothing ? _neutral_pos(tm) : _neutral_pos(tm, neutral_labels)
        phs = neutral_labels === nothing ? _phase_positions(tm) : _phase_positions(tm, neutral_labels)
        if np === nothing   # star point at earth
            length(susc) == length(phs) || throw(ArgumentError("$owner: " *
                _cap_no_neutral_length_message(tm, length(susc))))
            for (b, p) in zip(susc, phs)
                B[p, p] += b
            end
            return (tm, B)
        end
        for (k, p) in enumerate(phs)
            b = k <= length(susc) ? susc[k] : 0.0
            stamp!(p, np, b)
        end
    end
    (tm, B)
end

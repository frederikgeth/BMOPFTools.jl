# Helpers for extracting network data into OPF-ready structures.
# All values remain in SI units: Ω, V, A, W, var.

# Re-export the matrix builder from the parent package internals.
const _pkm = BMOPFTools._pattern_keys_to_matrix

"""
    _bus_terminals(net) -> Dict{String, Vector{String}}

Map each bus id to its ordered list of terminal names.
"""
function _bus_terminals(net::Dict{String,Any})
    bt = Dict{String,Vector{String}}()
    for (bid, bus) in get(net, "bus", Dict())
        bt[bid] = Vector{String}(get(bus, "terminal_names", String[]))
    end
    bt
end

"""
    _grounded_terminals(net) -> Set{Tuple{String,String}}

Set of (bus_id, terminal) pairs that are perfectly grounded (vr=vi=0).

Includes:
  - terminals declared in a bus's `perfectly_grounded_terminals`,
  - the **neutral terminal of every voltage-source bus**, which the source
    pins to 0 V as the system ground reference (see `_add_source_constraints!`),
    and
  - every transformer return terminal grounded through an explicit zero
    neutral impedance (`r/x_neutral_* = 0`), a solid ground.

All kinds are V=0 references AND physical earth connections, so both must get a
free ground-injection current (`cr_gnd`) and a KCL equation. Omitting the source
neutral here is what previously left an earth-return circuit with no return path:
the source neutral could only return `-Σcr_src` (rigidly the phase-slack sum), so
current that had to flow phase→earth→source-ground was forced to zero.
"""
function _grounded_terminals(net::Dict{String,Any})
    grounded = Set{Tuple{String,String}}()
    for (bid, bus) in get(net, "bus", Dict())
        for t in get(bus, "perfectly_grounded_terminals", String[])
            push!(grounded, (bid, string(t)))
        end
    end
    # Source-bus neutrals are pinned to 0 by the source; treat them as grounded
    # so they receive a ground-injection current and KCL like any other ground.
    #
    # "The neutral" follows the case's declared terminal roles: a conductor that
    # `terminal_conventions` declares a phase is never grounded here because of
    # its name (`_declared_bus_neutral`).
    buses = get(net, "bus", Dict())
    roles = BMOPFTools._terminal_roles(net)
    for (_, vs) in get(net, "voltage_source", Dict())
        bus = get(vs, "bus", "")
        nt  = BMOPFTools._declared_bus_neutral(roles, get(buses, bus, nothing))
        nt === nothing || push!(grounded, (bus, string(nt)))
    end
    # A transformer neutral with an explicit zero grounding impedance
    # (`r/x_neutral_* = 0`) is solidly grounded: V = 0 with a free earth current,
    # the z → 0 limit of the grounding branch.
    union!(grounded, BMOPFTools._transformer_solid_neutral_terminals(net))
    grounded
end

"""
    _line_z_matrix(line, linecodes) -> (R::Matrix, X::Matrix, n::Int)

Return the total series impedance matrices (Ω) for a line and the number
of conductors, from the line's single impedance source:

- inline absolute matrices on the line (`R_series_i_j` [Ω]) — used as-is,
  never scaled by `length`;
- otherwise the referenced linecode (Ω/m) × `length`.

Returns (nothing, nothing, 0) if neither source is present.
"""
function _line_z_matrix(line::Dict{String,Any}, linecodes::AbstractDict)
    if BMOPFTools._line_has_inline_z(line)
        R = _pkm(line, "R_series_")   # Ω, total for the section
        X = _pkm(line, "X_series_")
        R === nothing && (R = zeros(size(X)...))
        X === nothing && (X = zeros(size(R)...))
        _validate_line_z(R, X)
        return (R, X, size(R, 1))
    end

    lcid = get(line, "linecode", nothing)
    lcid === nothing && return (nothing, nothing, 0)
    lc = get(linecodes, lcid, nothing)
    lc === nothing && return (nothing, nothing, 0)

    R_pm = _pkm(lc, "R_series_")   # Ω/m
    X_pm = _pkm(lc, "X_series_")   # Ω/m
    len  = Float64(get(line, "length", 1.0))  # m
    isfinite(len) && len >= 0 || throw(ArgumentError("Line length must be finite and nonnegative."))
    R_pm === nothing && X_pm === nothing && return (nothing, nothing, 0)

    # A lossless linecode may declare only X. Infer the conductor dimension
    # from the matrix that exists, just as for inline impedances above.
    R_pm === nothing && (R_pm = X_pm === nothing ? zeros(1,1) : zeros(size(X_pm)...))
    X_pm === nothing && (X_pm = zeros(size(R_pm)...))

    n = size(R_pm, 1)
    R, X = R_pm .* len, X_pm .* len
    _validate_line_z(R, X)
    (R, X, n)
end

function _validate_line_z(R, X)
    size(R) == size(X) && size(R,1) == size(R,2) || throw(ArgumentError(
        "Line resistance and reactance matrices must be square and have identical dimensions."))
    all(isfinite, R) && all(isfinite, X) || throw(ArgumentError(
        "Line impedance coefficients must be finite."))
end

# These helpers live in BMOPFTools core; alias locally for convenience.
const _neutral_pos      = BMOPFTools._neutral_pos
const _phase_positions  = BMOPFTools._phase_positions
const _xfmr_turns_ratio = BMOPFTools._xfmr_turns_ratio

# Branch indexing shared by generator allocation, constraints, cost, and results.
# A two-terminal SINGLE_PHASE device is one coil, including phase-to-phase and
# reversed terminal maps. DELTA uses the next terminal as each coil's reference.
#
# A two-terminal DELTA map is ONE coil across that pair, as for loads
# (`_delta_load_coils`). Walking it cyclically would stamp a second,
# anti-parallel coil on the same two terminals and count the unit twice.
function _generator_positions(tm, cfg, nlabels)
    cfg == "SINGLE_PHASE" && length(tm) == 2 && return ([1], 2)
    cfg == "DELTA" && return (length(tm) == 2 ? [1] : collect(eachindex(tm)), nothing)
    return (_phase_positions(tm, nlabels), _neutral_pos(tm, nlabels))
end

"""
    _validate_generator_geometry(gid, gen, net, nlabels)

Reject generator records whose coil geometry or bound vectors do not describe
the device the model would build.

- A DELTA generator has two or three distinct **phase** terminals. A neutral is
  not a delta coil endpoint; accepting one would close a fictitious coil through
  the neutral conductor.
- A supplied `p_min`/`p_max`/`q_min`/`q_max` vector has one entry per coil. A
  shorter vector would leave the trailing coils as free, unbounded injections.
"""
function _validate_generator_geometry(gid, gen, net, nlabels)
    tm  = Vector{String}(get(gen, "terminal_map", String[]))
    cfg = get(gen, "configuration", "WYE")
    fail(message) = throw(ArgumentError("Generator '$gid': $message"))
    if cfg == "DELTA"
        length(tm) in (2, 3) && length(unique(tm)) == length(tm) ||
            fail("DELTA requires two or three distinct phase terminals.")
        bus = get(get(net, "bus", Dict()), get(gen, "bus", ""), Dict{String,Any}())
        neutral = BMOPFTools._neutral_terminal(bus)
        any(t -> t in nlabels || t == neutral, tm) &&
            fail("DELTA requires phase terminals only; a neutral is not a coil endpoint.")
    end
    cfg in ("WYE", "SINGLE_PHASE", "DELTA") || return nothing
    ncoils = length(first(_generator_positions(tm, cfg, nlabels)))
    for field in ("p_min", "p_max", "q_min", "q_max")
        values = get(gen, field, nothing)
        values isa AbstractVector || continue
        (isempty(values) || length(values) == ncoils) || fail(
            "$field has $(length(values)) entries but the device has $ncoils " *
            "coil(s); supply one entry per coil.")
    end
    _check_s_max_shape("Generator '$gid'", get(gen, "s_max", missing), ncoils, "coil";
                       empty_is_absent=true)
    return nothing
end

# Refuse an `s_max` whose length is not the element's coil or conductor count. A
# short vector used to leave the trailing entries unlimited, and a scalar limited
# the first one only. Validation reports the same cases (W.INT.DIM_MISMATCH).
# `value` is `missing` for an absent field; `nothing` is an explicit null.
function _check_s_max_shape(owner, value, n, unit; empty_is_absent::Bool)
    issue = BMOPFTools._s_max_shape_issue(value, n; empty_is_absent)
    issue === nothing && return nothing
    throw(ArgumentError(BMOPFTools._s_max_shape_message(owner, issue, n, unit)))
end

"""
    _source_fixed_terminals(net) -> Set{Tuple{String,String}}

Collect all (bus_id, terminal) pairs whose voltage is fixed by a voltage source.
These must be excluded from voltage bound constraints.
"""
function _source_fixed_terminals(net::Dict{String,Any})
    fixed = Set{Tuple{String,String}}()
    for (_, vs) in get(net, "voltage_source", Dict())
        bus = get(vs, "bus", "")
        for t in Vector{String}(get(vs, "terminal_map", String[]))
            push!(fixed, (bus, t))
        end
    end
    fixed
end


"""
    _line_pi_shunt(line, linecodes) -> (G_fr, B_fr, G_to, B_to)

Return the total from- and to-side shunt admittance matrices (S) for a line.
Inline lines carry absolute G/B fields [S] used as-is; linecode lines take
the per-meter fields (S/m) scaled by `length`.
Returns (nothing, nothing, nothing, nothing) when no shunt fields are present.
"""
function _line_pi_shunt(line::Dict{String,Any}, linecodes::AbstractDict)
    if BMOPFTools._line_has_inline_z(line)
        G_fr = _pkm(line, "G_from_"); B_fr = _pkm(line, "B_from_")
        G_to = _pkm(line, "G_to_");   B_to = _pkm(line, "B_to_")
        any(!isnothing, (G_fr, B_fr, G_to, B_to)) ||
            return nothing, nothing, nothing, nothing
        return G_fr, B_fr, G_to, B_to      # already section totals [S]
    end

    lcid = get(line, "linecode", nothing)
    lcid === nothing && return nothing, nothing, nothing, nothing
    lc = get(linecodes, lcid, nothing)
    lc === nothing && return nothing, nothing, nothing, nothing

    G_fr = _pkm(lc, "G_from_")
    B_fr = _pkm(lc, "B_from_")
    G_to = _pkm(lc, "G_to_")
    B_to = _pkm(lc, "B_to_")

    any(!isnothing, (G_fr, B_fr, G_to, B_to)) || return nothing, nothing, nothing, nothing

    len = Float64(get(line, "length", 1.0))
    G_fr !== nothing && (G_fr = G_fr .* len)
    B_fr !== nothing && (B_fr = B_fr .* len)
    G_to !== nothing && (G_to = G_to .* len)
    B_to !== nothing && (B_to = B_to .* len)
    G_fr, B_fr, G_to, B_to
end

# Squared magnitudes and reciprocal-square row scaling must both be representable.
function _check_square_scale(value::Real, name)
    v = Float64(value)
    isfinite(v) && v > 0 && isfinite(v^2) && v^2 > 0 && isfinite(inv(v)^2) && inv(v)^2 > 0 ||
        throw(ArgumentError("$name is outside the representable squared-magnitude domain; rescale the model."))
    return v
end

# Magnitude caps share one domain: nothing/+Inf means no cap; zero is exact.
# Signed P/Q boxes and signed DC voltages are intentionally not magnitude caps.
function _magnitude_limit(value; name="magnitude limit", allow_infinite=true)
    value === nothing && return nothing
    value isa Real && !isnan(value) && value >= 0 || throw(ArgumentError(
        "$name must be a nonnegative real magnitude, got $value."))
    # After the checks above the only uncapped value is +Inf; validation uses
    # the same predicate to decide whether a cap is stamped.
    if !BMOPFTools._magnitude_cap_is_finite(value)
        allow_infinite && return nothing
        throw(ArgumentError("$name must be finite."))
    end
    v = Float64(value)
    isfinite(v) || throw(ArgumentError("$name is outside the Float64 domain."))
    iszero(value) || _check_square_scale(v, name)
    return v
end

const _MAGNITUDE_CAP_FIELDS = ("i_max", "i_max_from", "i_max_to", "s_max",
    "v_max", "vpn_max", "vpp_max", "vn_max", "vpos_max", "vneg_max", "vzero_max", "vuf_max",
    "lvur_max", "pvur_max")
const _MAGNITUDE_LOWER_FIELDS = ("v_min", "vpn_min", "vpp_min", "vpos_min")
function _validate_magnitude_fields(device, owner)
    for field in (_MAGNITUDE_CAP_FIELDS..., _MAGNITUDE_LOWER_FIELDS...)
        values = get(device, field, nothing)
        values === nothing && continue
        for value in (values isa AbstractVector ? values : (values,))
            value === nothing && throw(ArgumentError("$owner.$field entries must be real magnitudes."))
            # The entry of an array of lower limits that means "no limit".
            values isa AbstractVector && value == get(BMOPFTools._NO_LIMIT_VALUE, field, NaN) && continue
            _magnitude_limit(value; name="$owner.$field",
                allow_infinite=field in _MAGNITUDE_CAP_FIELDS)
        end
    end
    # A nameplate can also define impedance/per-unit bases; it is not an
    # infinity sentinel. Omit it when the supported transformer recipe is unrated.
    if haskey(device, "s_rating")
        rating = _magnitude_limit(device["s_rating"]; name="$owner.s_rating", allow_infinite=false)
        rating !== nothing && rating > 0 || throw(ArgumentError("$owner.s_rating must be strictly positive when supplied."))
    end
    return nothing
end

"""
    _limit_current_box!(cr, ci, ilim)

Tighten a rectangular current variable pair with a box bound implied by the
magnitude limit `|c| ≤ ilim`. Since `cr² + ci² ≤ ilim²` forces both
`|cr| ≤ ilim` and `|ci| ≤ ilim`, the box `[-ilim, ilim]` on each component is a
valid (looser) bound that is redundant with the second-order cone but helps the
NLP solver by bounding the variables from the start.

Only valid when `ilim` limits the *variable itself*. Do **not** apply it where
the thermal limit is on a series+shunt expression (lines, and the from-side of a
transformer with a no-load shunt): there the variable can exceed `ilim` when the
shunt current opposes it.

`cr`/`ci` must be `VariableRef`s. No-op for an absent/infinite or zero `ilim`;
zero radii are enforced by `_soc_norm!` component equalities.
"""
function _limit_current_box!(cr::JuMP.VariableRef, ci::JuMP.VariableRef, ilim::Union{Real,Nothing})
    # A zero radius is already represented by component equalities in
    # _soc_norm!. Equal lower/upper bounds would duplicate those equalities
    # after the solver removes fixed variables.
    ilim = _magnitude_limit(ilim)
    (ilim === nothing || iszero(ilim)) && return
    for v in (cr, ci)
        JuMP.has_lower_bound(v) ? JuMP.set_lower_bound(v, max(JuMP.lower_bound(v), -ilim)) :
                                  JuMP.set_lower_bound(v, -ilim)
        JuMP.has_upper_bound(v) ? JuMP.set_upper_bound(v, min(JuMP.upper_bound(v), ilim)) :
                                  JuMP.set_upper_bound(v, ilim)
    end
    return
end

"""
    _soc_norm!(model, a, b, lim)   /   _soc_norm!(model, a, lim)

Add the magnitude cone `a² + b² ≤ lim²` (or `a² ≤ lim²`) in the NORMALIZED form
`(a/lim)² + (b/lim)² ≤ 1`, so the constraint function is O(1) regardless of the
per-unit base. Current and power limits become tiny at a large `s_base` (per-unit
currents ~1e-3, cone values ~1e-6), and Ipopt's absolute `constr_viol_tol`
(1e-4) then tolerates gross relative violations — a limit that should force
infeasibility is silently accepted. The normalized form is exactly
equivalent (same feasible set) for `lim > 0`. For `lim == 0`, use component
equalities: the squared inequality has zero gradient at every feasible point.
The zero-radius result is a scalar equality or a vector equality ConstraintRef
(with a vector-valued dual), or `nothing` when both components are literal zero.
Absent/+Inf caps return `nothing`; negative/NaN caps raise `ArgumentError`.
"""
function _soc_norm!(model, a, b, lim::Union{Real,Nothing})
    lim = _magnitude_limit(lim)
    lim === nothing && return nothing
    iszero(lim) && return _zero_components!(model, a, b)
    cref = @constraint(model, (a / lim)^2 + (b / lim)^2 <= 1.0)
    # Recorded so that the cone's dual can be turned into a sensitivity to its
    # limit (`opf_physical_dual`); the row itself no longer carries `lim`.
    get!(() -> Dict{Any,Float64}(), model.ext, _CONE_LIMITS_KEY)[JuMP.index(cref)] =
        Float64(lim)
    return cref
end

const _CONE_LIMITS_KEY = :BMOPFToolsConeLimits
_soc_norm!(model, a, lim::Union{Real,Nothing}) = _soc_norm!(model, a, 0.0, lim)

"""Enforce exact zero components without a degenerate squared norm row.

Keep a single constraint handle for semantic registration. Literal zero
and identically zero polynomial components need no row; no tolerance is used
to discard a nonzero expression. A parameter currently equal to zero remains
symbolic and is retained.
"""
function _zero_components!(model, components...)
    terms = [x for x in components if !_is_structural_zero(x)]
    isempty(terms) && return nothing
    length(terms) == 1 && return @constraint(model, terms[1] == 0)
    # Keep existing variables in an affine equality. A VectorOfVariables in
    # Zeros can select MOI's variable-elimination bridge, which cannot accept
    # their warm starts (e.g. THREE_LEG with i_max == 0). The affine form has
    # identical zero-component semantics and preserves the variables/starts.
    terms = [x isa JuMP.VariableRef ? 1.0 * x : x for x in terms]
    return @constraint(model, terms in MOI.Zeros(length(terms)))
end

# Inspect expression structure, never a mutable parameter's current value.
_is_structural_zero(x) = x isa Union{Real,JuMP.AffExpr,JuMP.QuadExpr} && iszero(x)

"Magnitude start from fixed values or voltage starts; nominal fallback if unset."
function _magnitude_start(dvr, dvi, nominal)
    sv(v) = JuMP.is_fixed(v) ? JuMP.fix_value(v) : something(JuMP.start_value(v), 0.0)
    mag = hypot(JuMP.value(sv, dvr), JuMP.value(sv, dvi))
    return isfinite(mag) && mag > 0 ? mag : nominal
end

"""
    _neutral_current_limit!(model, cr_terms, ci_terms, ilim)

Cap the magnitude of a WYE/FOUR_LEG device's **neutral-conductor** current at
`ilim` [A]. The neutral return current is the negative sum of the device's phase
currents, so its magnitude limit is the second-order cone

    (Σ_k cr_k)² + (Σ_k ci_k)² ≤ ilim² .

`cr_terms`/`ci_terms` are the per-phase rectangular current variables. This makes
`i_max` per **conductor** (phases + neutral) for star-connected devices, matching
the per-conductor `i_max` already carried by lines and switches. No-op for a
absent or infinite `ilim`; invalid caps are rejected.
"""
function _neutral_current_limit!(model, cr_terms, ci_terms, ilim::Union{Real,Nothing})
    ilim = _magnitude_limit(ilim)
    ilim === nothing && return nothing
    cr_n = @expression(model, sum(cr_terms))
    ci_n = @expression(model, sum(ci_terms))
    return _soc_norm!(model, cr_n, ci_n, ilim)
end

"""
    _apparent_power_limit!(model, vr_k, vi_k, cr_k, ci_k, slim; base_name)

Cap the apparent power `S = V ∘ conj(I)` flowing through one conductor at `slim`
[VA]. With the rectangular voltage `V = vr_k + j·vi_k` and current
`I = cr_k + j·ci_k`,

    P = vr_k·cr_k + vi_k·ci_k,   Q = vi_k·cr_k − vr_k·ci_k,   P² + Q² ≤ slim² .

Auxiliary `P`/`Q` variables keep the model quadratic (the raw expression is
bilinear voltage×current). The voltage reference is whatever `vr_k`/`vi_k` the
caller supplies — ground-referenced (node voltage) for a line/switch conductor,
or the coil voltage for a transformer winding. Note the well-known degeneracy:
for a neutral conductor referenced to a grounded node `V ≈ 0`, so this cap is
vacuous even as `I` overheats the conductor — a current limit is preferred there
(see `W.DOM.POWER_LIMIT_NEUTRAL`). No-op for an absent/+Inf `slim`; negative/NaN caps are rejected.

`vr_k`/`vi_k`/`cr_k`/`ci_k` may be `VariableRef`s or `AffExpr`s.

When a `ledger` dict and `key` are supplied, the auxiliaries and the limit are
recorded as `ledger[key] = (p_v, q_v, slim)` so the result writer can report both
the solved coil apparent power (`|S| = √(P²+Q²)`) and its cap — the exact
quantities this cone constrains, with no post-solve coil-voltage reconstruction.
Returns `(p_v, q_v)` (or `nothing` when the limit is skipped).
"""
# `model.ext` key: when `true`, `_apparent_power_limit!` builds the coil power
# for reporting and adds no cap. `build_pf!` sets it.
const _RATINGS_REPORT_ONLY = :bmopf_ratings_report_only

function _apparent_power_limit!(model, vr_k, vi_k, cr_k, ci_k, slim::Union{Real,Nothing};
                                base_name::AbstractString="s",
                                ledger=nothing, key=nothing,
                                register_constraint=nothing)
    slim = _magnitude_limit(slim)
    slim === nothing && return nothing
    p_v = @variable(model, base_name = "p_$(base_name)")
    q_v = @variable(model, base_name = "q_$(base_name)")
    # Start the auxiliaries ON their defining equalities. Left at zero they
    # make every power-link row start violated by the element's full loading
    # (every rated transformer, in the power flow too, where the rows are built
    # for the report).
    start(x) = x isa Real ? Float64(x) : JuMP.value(
        v -> JuMP.is_fixed(v) ? JuMP.fix_value(v) : something(JuMP.start_value(v), 0.0), x)
    v0r, v0i, c0r, c0i = start(vr_k), start(vi_k), start(cr_k), start(ci_k)
    p0 = v0r*c0r + v0i*c0i; q0 = v0i*c0r - v0r*c0i
    isfinite(p0) && JuMP.set_start_value(p_v, p0)
    isfinite(q0) && JuMP.set_start_value(q_v, q0)
    p_link = @constraint(model, p_v == vr_k*cr_k + vi_k*ci_k)
    q_link = @constraint(model, q_v == vi_k*cr_k - vr_k*ci_k)
    # A power flow reports ratings instead of imposing them
    # (`_RATINGS_REPORT_ONLY`): the auxiliaries and the ledger entry stay, so
    # the result still carries the loading against its rating.
    report_only = get(model.ext, _RATINGS_REPORT_ONLY, false) === true
    circle = report_only ? nothing : _soc_norm!(model, p_v, q_v, slim)
    if register_constraint !== nothing
        register_constraint(:power_link_p, p_link)
        register_constraint(:power_link_q, q_link)
        circle === nothing || register_constraint(:apparent_power_circle, circle)
    end
    ledger !== nothing && key !== nothing && (ledger[key] = (p_v, q_v, Float64(slim)))
    return (p_v, q_v)
end

"""
    _terminal_vmax_to_ground(bus, terminal, grounded) -> Union{Float64,Nothing}

Sound upper bound on the **to-ground** voltage magnitude `|V_{bus,terminal}|`,
or `nothing` when no hard bound can be derived from the bus data. Used to bound
line shunt-current contributions (which are linear in the to-ground voltage
variables), so it must never over-tighten.

Sources, in order of preference:
- a perfectly grounded terminal → `0`;
- phase-to-ground bound `v_max[k]` for the terminal's phase index `k` → `v_max[k]`;
- phase-to-neutral bound `vpn_max[k]` with a perfectly grounded neutral
  (so `|V_n| = 0`) → `vpn_max[k]`;
- `vpn_max[k]` plus a neutral-to-ground bound `vn_max` (floating neutral) →
  `vpn_max[k] + vn_max`  (triangle inequality `|V_p| ≤ |V_p − V_n| + |V_n|`);
- the neutral terminal itself with only `vn_max` → `vn_max`.

Returns `nothing` if none of these apply (e.g. the ENWL benchmark, which carries
only `vpn_max` on a floating neutral): the caller then leaves the variable free.
"""
function _terminal_vmax_to_ground(bus::Dict{String,Any}, terminal::String,
                                  grounded::Set{Tuple{String,String}}, bid::String;
                                  earth=Set{String}())
    (bid, terminal) in grounded && return 0.0

    neutral = BMOPFTools._neutral_terminal(bus)
    vn_max  = get(bus, "vn_max", nothing)

    # Neutral terminal: only vn_max can bound it to ground (phase-to-ground
    # v_max/vpn_max do not apply to the neutral).
    if neutral !== nothing && terminal == neutral
        return vn_max === nothing ? nothing : Float64(vn_max)
    end

    # Phase terminal: find its index among the phase terminals (terminal_names
    # order, neutral excluded). v_min/v_max and vpn_max are per-phase arrays.
    phase_terms = [t for t in get(bus, "terminal_names", String[])
                   if t != neutral && !(t in earth)]
    k = findfirst(==(terminal), phase_terms)
    k === nothing && return nothing

    # Phase-to-ground bound is the direct, sound to-ground cap.
    v_max = get(bus, "v_max", nothing)
    if v_max isa AbstractVector && k <= length(v_max) && isfinite(v_max[k])
        return Float64(v_max[k])
    end

    # Otherwise fall back to the phase-to-neutral bound plus a neutral cap.
    vpn_max = get(bus, "vpn_max", nothing)
    (vpn_max === nothing || neutral === nothing) && return nothing
    (k > length(vpn_max)) && return nothing
    vpn = Float64(vpn_max[k])
    isfinite(vpn) || return nothing      # no limit on this phase

    if (bid, neutral) in grounded
        return vpn                       # |V_n| = 0
    elseif vn_max !== nothing
        return vpn + Float64(vn_max)     # |V_p| ≤ |V_p − V_n| + |V_n|
    end
    return nothing                       # floating neutral, no vn_max → unbounded
end

"""
    _line_shunt_row_bound(G, B, vmax, k, n) -> Union{Float64,Nothing}

Upper bound on the magnitude of the π-shunt current injected into conductor `k`,
`|I_sh,k| = |Σ_j (G_kj + jB_kj)·V_j| ≤ Σ_j √(G_kj² + B_kj²)·V^max_j`.

`vmax[j]` is the to-ground voltage cap for from-terminal `j` (from
`_terminal_vmax_to_ground`); `nothing` means terminal `j` is unbounded. Returns
`nothing` if any `j` with a nonzero admittance entry has an unknown cap — then
the row's shunt contribution is unbounded and no series-current box is sound.
A row with no shunt (all entries zero) returns `0.0`.
"""
function _line_shunt_row_bound(G::Union{Matrix{Float64},Nothing},
                               B::Union{Matrix{Float64},Nothing},
                               vmax::Vector{Union{Float64,Nothing}},
                               k::Int, n::Int)
    (G === nothing && B === nothing) && return 0.0
    acc = 0.0
    for j in 1:n
        g_kj = (G !== nothing && k <= size(G,1) && j <= size(G,2)) ? G[k,j] : 0.0
        b_kj = (B !== nothing && k <= size(B,1) && j <= size(B,2)) ? B[k,j] : 0.0
        (iszero(g_kj) && iszero(b_kj)) && continue
        vj = vmax[j]
        vj === nothing && return nothing   # admittance feeds from an unbounded node
        acc += hypot(g_kj, b_kj) * vj
    end
    return acc
end

# Shared by line (θ_from − θ_to) and centered bus (θ_j − θ_k − Δ)
# angle limits. Static data only: never infer equality from a parameter value.
function _angle_window(lo, hi, owner)
    (lo === nothing || hi === nothing) && throw(ArgumentError(
        "$owner: supply both va_diff_min and va_diff_max; one-sided angle windows are unsupported."))
    for bound in (lo, hi)
        (bound isa Real && isfinite(bound) && -pi/2 < bound < pi/2) ||
            throw(ArgumentError("$owner: angle bounds must be finite scalars strictly within (-pi/2, pi/2)."))
    end
    lo <= hi || throw(ArgumentError("$owner: va_diff_min exceeds va_diff_max."))
    lower, upper = Float64(lo), Float64(hi)
    (-pi/2 < lower <= upper < pi/2 && (lo == hi || lower < upper)) ||
        throw(ArgumentError("$owner: angle window cannot be represented faithfully in Float64."))
    return lower, upper
end

"""
    _angle_window_constraints!(model, s, c, lo, hi)

Stamp a validated window for `arg(c + im*s)` with bounded coefficients.
Multiplying each tangent row by its positive `cos(bound)` preserves feasibility
without coefficients that diverge near ±π/2. Duals correspond to these scaled
rows. Equal endpoints use one equality and a half-plane guard to exclude the
antipodal solution; a strict interval already implies that guard. The origin
remains feasible: an angle constraint cannot define an angle at zero voltage.
"""
function _angle_window_constraints!(model, s, c, lo, hi)
    if lo == hi
        return (equality=@constraint(model, cos(lo)*s - sin(lo)*c == 0),
                domain=@constraint(model, c >= 0))
    end
    return (lower=@constraint(model, sin(lo)*c - cos(lo)*s <= 0),
            upper=@constraint(model, cos(hi)*s - sin(hi)*c <= 0))
end

# Terminal roles for DELTA load geometry, computed once per pass over the loads
# (`_index_roles` scans every bus terminal). `nothing` when there is no DELTA
# load, in which case the value is never used.
function _delta_load_roles(net)
    any(l -> l isa AbstractDict &&
            uppercase(string(get(l, "configuration", "WYE"))) == "DELTA",
        values(get(net, "load", Dict()))) || return nothing
    return BMOPFTools._index_roles(net)
end

"""
    _box_constraints!(model, expr, lo, hi; scale=nothing)

Stamp `lo <= expr <= hi`; `nothing` omits a side. Equal finite static endpoints
use one equality instead of a zero-width pair of inequalities. That pair has no
strictly feasible interior and fixes only the difference of its two multipliers,
so an interior-point solve takes ill-conditioned steps there and can leave the
intended power-flow root. Static data only: a parameter or expression bound keeps
both rows, because a re-solve may move the endpoints apart.

Every row is divided by a positive row scale σ and stamped as
`expr/σ ≥ lo/σ`, `expr/σ ≤ hi/σ` or `expr/σ == lo/σ`. σ is `scale` when that is
positive and finite, else the largest magnitude among the row's own finite
static bounds, else 1. An interior-point solver relaxes every inequality bound by an
absolute amount: Ipopt's `bound_relax_factor` widens a bound `b` by
`1e-8·max(1, |b|)`. On an unscaled per-unit power row that is `1e-8·s_base`
watts past a zero bound, and `1e-8/|b|` relative past a bound below one per
unit, which grows with the power base. With σ the relaxation is `1e-8·σ` in
model units, a fixed fraction of the device's own ratings, and an absolute
feasibility tolerance on the equality is likewise relative to them. Pass the
same `scale` for the P and Q rows of one coil: the global bound proves a
coil-current box from the identity `P² + Q² = (f1² + f2²)|c|²`, which it checks
on the stored coefficients of the two rows, so they must be scaled alike. σ is recorded with the row
(`_row_scale`), so that dual conversions recover the dual of the unscaled row.
"""
function _box_constraints!(model, expr, lo, hi; scale=nothing)
    σ = scale isa Real && isfinite(scale) && scale > 0 ? Float64(scale) :
        _bound_row_scale(lo, hi)
    if lo isa Real && hi isa Real && isfinite(lo) && lo == hi
        return (equality=_record_row_scale!(model,
            @constraint(model, expr / σ == lo / σ), σ),)
    end
    lower = lo === nothing ? (;) :
        (lower=_record_row_scale!(model, @constraint(model, expr / σ >= lo / σ), σ),)
    upper = hi === nothing ? (;) :
        (upper=_record_row_scale!(model, @constraint(model, expr / σ <= hi / σ), σ),)
    return merge(lower, upper)
end

"""
    _bound_row_scale(bounds...) -> Float64

The largest magnitude among the finite static (`Real`) entries of `bounds`, or
`1.0` when there is none. A parameter or expression bound may move on a
re-solve, so it never sets a row scale.
"""
function _bound_row_scale(bounds...)
    σ = 0.0
    for b in bounds
        b isa Real && isfinite(b) && (σ = max(σ, abs(Float64(b))))
    end
    return σ > 0 ? σ : 1.0
end

"""
    _power_row_scale(limits, ratings, cap) -> Float64

The row scale σ shared by the P and Q bound rows of a device or coil (see
`_box_constraints!`). `limits` are its static P and Q limits, `ratings` its
`s_max` entries and `cap` is `_UNBOXED_RATING_CAP_VA` in the units of both.

A bound row is only as exact as `1e-8·σ`, and a case can use a very large
`s_max` for "no limit". A rating therefore sets σ only while it is comparable
to the P and Q limits: one above `_RATING_SCALE_RATIO` times the largest of
them is left out, as if it were absent. When every limit is zero or absent
there is nothing to compare with, and the rating counts up to `cap`.
"""
function _power_row_scale(limits, ratings, cap)
    largest(values) = maximum((abs(Float64(v)) for v in values if v isa Real && isfinite(v));
                              init=0.0)
    σ = largest(limits)
    if σ > 0
        return max(σ, largest(r for r in ratings if r isa Real && r <= _RATING_SCALE_RATIO * σ))
    end
    r = min(largest(ratings), cap)
    return r > 0 ? r : 1.0
end

# With Ipopt's default bound relaxation of 1e-8 the error of a bound row stays
# below 1e-8 · 100 = 1e-6 of the device's largest P or Q limit.
const _RATING_SCALE_RATIO = 100.0
# 1 MVA: the same relaxation is then at most 0.01 W.
const _UNBOXED_RATING_CAP_VA = 1e6

"`_UNBOXED_RATING_CAP_VA` in the working power units of `bus` (VA without a context)."
_unboxed_rating_cap(ctx, bus) = ctx === nothing ? _UNBOXED_RATING_CAP_VA :
    _UNBOXED_RATING_CAP_VA / _working_power_to_physical(ctx, 1.0, bus)

const _ROW_SCALES_KEY = :BMOPFToolsRowScales

# Record the positive divisor σ a row was stamped with (`expr/σ ≤ b/σ`); σ = 1
# is the default and is not stored.
function _record_row_scale!(model, cref, σ::Float64)
    σ == 1.0 && return cref
    get!(() -> Dict{Any,Float64}(), model.ext, _ROW_SCALES_KEY)[JuMP.index(cref)] = σ
    return cref
end

"The divisor σ recorded for a row by `_record_row_scale!`, or `1.0`."
function _row_scale(model, cref)
    scales = get(model.ext, _ROW_SCALES_KEY, nothing)
    scales === nothing && return 1.0
    return get(scales, JuMP.index(cref), 1.0)
end

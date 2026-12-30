# Snapshot of a formulated OPF as a QCQP, and a box valid for every feasible
# point (issue #590). Internal: no public bound is computed here.
#
# The snapshot reads the finalized JuMP model's STORED coefficients and treats
# them as exact real numbers. Nothing is rescaled, substituted or merged. The
# functions are read from the backend as raw MathOptInterface functions, not
# through JuMP's expressions: converting to an expression sums repeated terms
# in Float64 and halves MOI's diagonal quadratic coefficients, and either can
# round (−2⁵³ − 1 + 2⁵³ loses the −1; half the smallest subnormal is 0).
# (The backend stores an objective as given, and combines the repeated terms
# of a constraint function itself when it stores one.)
# Repeated monomials are combined in exact rational arithmetic; a row or
# objective whose combined coefficient is not a Float64 is refused
# (`:inexact_coefficient`), never rounded.
#
# - fixed variables stay variables, with their `x == value` row kept as an exact
#   affine equality (no rounded `coefficient * fixed_value` products);
# - each row is `lo <= poly(x) <= hi`, where `poly` carries the stored
#   constant separately, so moving it to the right-hand side is never rounded;
# - quadratic terms keep JuMP's monomial convention: an entry `Q[i, j] = c`
#   (i <= j) is the coefficient of the monomial x_i x_j, so x_i^2 has
#   coefficient Q[i, i] and the Hessian is 2Q[i, i] on the diagonal and Q[i, j]
#   off it. Both conversions are exact (multiplication by 2).
#
# Rows the later lower-bound proof cannot handle are listed as refusals with a
# stable reason symbol; the snapshot does not throw on them.
#
# The box (`_qcqp_box`) is the intersection of:
# 1. explicit variable bounds and fixings;
# 2. for each quadratic `<=` row, the bounds implied by an EXACT rational LDLᵀ
#    of its stored quadratic form (a proof that the form is a nonnegative sum
#    of squares of linear forms, read off the stored coefficients; nearly-PSD
#    forms are refused, see the false-box regression in the tests). A row
#    with a linear part q(x) + aᵀx ≤ h is used once aᵀx is boxed, with the
#    right-hand side h − min_box(aᵀx);
# 3. interval propagation over affine rows and the linear-form bounds of 2,
#    with outward widening for floating-point rounding;
# 4. the coil-current and magnitude-definition implications (sections below),
#    evaluated in rational arithmetic and rounded up once.
#
# The rounding widening in 3 is an allowance (a γₙ-style bound),
# not an outward-rounded enclosure: see the issue's verified-arithmetic backlog.

# ── Polynomial rows ─────────────────────────────────────────────────────────

"""Quadratic monomials as triplets `(i, j, c)` with `i <= j`: the coefficient
of x_i x_j. Kept as triplets, not an n×n sparse matrix, so that a row costs
memory in its own terms only (a CSC matrix stores n + 1 column pointers)."""
struct _QTriplets
    I::Vector{Int}
    J::Vector{Int}
    V::Vector{Float64}
    n::Int
end

_QTriplets(n::Int) = _QTriplets(Int[], Int[], Float64[], n)
SparseArrays.findnz(q::_QTriplets) = (q.I, q.J, q.V)
SparseArrays.nnz(q::_QTriplets) = length(q.V)
SparseArrays.nonzeros(q::_QTriplets) = q.V
function Base.getindex(q::_QTriplets, i::Integer, j::Integer)
    v = 0.0
    for k in eachindex(q.V)
        q.I[k] == i && q.J[k] == j && (v += q.V[k])
    end
    return v
end

"""Quadratic polynomial `constant + aᵀx + Σ_{i≤j} Q[i,j] x_i x_j` over the
snapshot's variables, in JuMP's stored monomial convention."""
struct _QcqpPoly
    constant::Float64
    a::SparseArrays.SparseVector{Float64,Int}
    # Upper triangular (i <= j); empty for affine rows.
    Q::_QTriplets
end

_QcqpPoly(c, a, Q::SparseArrays.SparseMatrixCSC) =
    _QcqpPoly(c, a, _QTriplets(SparseArrays.findnz(Q)..., size(Q, 1)))

_is_affine(p::_QcqpPoly) = SparseArrays.nnz(p.Q) == 0

"""Hessian of the polynomial (symmetric): 2Q on the diagonal, Q off it. Exact."""
function _poly_hessian(p::_QcqpPoly)
    Q = SparseArrays.sparse(p.Q.I, p.Q.J, p.Q.V, p.Q.n, p.Q.n)
    return Q + Q'   # diagonal doubles, off-diagonal mirrors: both exact
end

function _poly_value(p::_QcqpPoly, x::AbstractVector)
    v = p.constant + LinearAlgebra.dot(p.a, x)
    Q = p.Q
    for k in eachindex(Q.V)
        v += Q.V[k] * x[Q.I[k]] * x[Q.J[k]]
    end
    return v
end

# Variables pinned to a single value by a stored fixing row (x == v).
function _pinned(snap)
    pinned = falses(length(snap.variables))
    for r in snap.rows
        r.kind == :variable && r.lo == r.hi &&
            (pinned[only(SparseArrays.nonzeroinds(r.poly.a))] = true)
    end
    return pinned
end

"""
Scale that turns a row violation into a normalized one: the norm of the row's
gradient over the variables that are not pinned by a fixing row. A pinned
variable cannot move to repair the row, so a large coefficient on it (a
grounding admittance on a neutral fixed at zero, say) must not make a real
violation look small. A row whose variables are all pinned (a fixing row
itself) uses its full gradient.
"""
function _violation_scale(p::_QcqpPoly, x::AbstractVector, pinned::AbstractVector{Bool})
    g = _poly_gradient(p, x)
    free = sum((v^2 for (j, v) in g if !pinned[j]); init=0.0)
    free > 0 && return sqrt(free)
    return sqrt(sum(abs2, values(g); init=0.0))
end

# Absolute error a rounded product or quotient can add through underflow (the
# smallest subnormal): fl(a∘b) = (a∘b)(1 + δ) + η with |η| ≤ _ETA. A term that
# underflows gets no relative allowance at all, so every allowance adds this.
const _ETA = nextfloat(0.0)

"""
    _float_down(q) / _float_up(q)

The largest Float64 not above (smallest not below) the rational `q`; ∓Inf
beyond the range. `Float64(q, RoundDown)` goes through a BigFloat of the
caller's ambient precision and rounds twice, so at low precision it can land
on the wrong side of `q` (1//3 at 24 bits gives a value above 1/3). Here a
candidate is computed in integer arithmetic and its side is then checked
against `q` itself in exact arithmetic. No BigFloat is used and no global
state is read or changed (`setprecision` is shared between tasks on Julia
1.10), so the result is the same under any precision setting and under
concurrent calls.
"""
function _float_down(q::Rational{BigInt})
    iszero(q) && return 0.0
    # A candidate within a few ulps: ⌊q·2^s⌋ with about 64 significant bits,
    # converted to Float64 and scaled back.
    e = ndigits(abs(numerator(q)); base=2) - ndigits(denominator(q); base=2)
    s = 64 - e
    t = s >= 0 ? fld(numerator(q) << s, denominator(q)) :
                 fld(numerator(q), denominator(q) << (-s))
    f = ldexp(Float64(t), -s)
    f == Inf && (f = floatmax(Float64))
    # Exact postcondition: f ≤ q < nextfloat(f).
    while f > -Inf && Rational{BigInt}(f) > q
        f = prevfloat(f)
    end
    while true
        g = nextfloat(f)
        (isfinite(g) && Rational{BigInt}(g) <= q) || break
        f = g
    end
    return f
end
_float_up(q::Rational{BigInt}) = -_float_down(-q)

# Exact value of the polynomial at a Float64 point (a rational), converting only
# the coordinates it uses.
function _exact_poly_value(p::_QcqpPoly, x::AbstractVector{Float64})
    Rq = Rational{BigInt}
    v = Rq(p.constant)
    for (j, a) in zip(SparseArrays.nonzeroinds(p.a), SparseArrays.nonzeros(p.a))
        v += Rq(a) * Rq(x[j])
    end
    Q = p.Q
    for k in eachindex(Q.V)
        v += Rq(Q.V[k]) * Rq(x[Q.I[k]]) * Rq(x[Q.J[k]])
    end
    return v
end

# The candidate's objective, evaluated exactly and rounded up: an upper bound on
# its true objective, so that "objective < verified lower bound" is a proof.
_candidate_objective_up(p::_QcqpPoly, x) =
    all(isfinite, x) ? _float_up(_exact_poly_value(p, x)) : _poly_value(p, x)

# Sparse gradient of the polynomial at x, as a Dict from variable to entry.
function _poly_gradient(p::_QcqpPoly, x::AbstractVector)
    g = Dict{Int,Float64}()
    for (j, a) in zip(SparseArrays.nonzeroinds(p.a), SparseArrays.nonzeros(p.a))
        g[j] = get(g, j, 0.0) + a
    end
    Q = p.Q
    for k in eachindex(Q.V)
        i, j, c = Q.I[k], Q.J[k], Q.V[k]
        if i == j
            g[i] = get(g, i, 0.0) + 2c * x[i]
        else
            g[i] = get(g, i, 0.0) + c * x[j]
            g[j] = get(g, j, 0.0) + c * x[i]
        end
    end
    return g
end

"""One stored constraint row (or one component of a vector row):
`lo <= poly(x) <= hi`, with `lo == hi` for equalities."""
struct _QcqpRow
    id::String
    kind::Symbol         # :affine, :quadratic, :variable, :vector_affine
    ref::Any             # JuMP ConstraintRef (not serialized)
    component::Int       # component of a vector row, 0 for scalar rows
    lo::Float64
    hi::Float64
    poly::_QcqpPoly
    value::Union{Nothing,Float64}  # poly at the candidate
    dual::Union{Nothing,Float64}   # JuMP dual (sign convention of JuMP)
end

_is_equality(r::_QcqpRow) = r.lo == r.hi

"""Snapshot of a solved (or merely finalized) JuMP model as a QCQP."""
struct _QcqpSnapshot
    variables::Vector{JuMP.VariableRef}
    names::Vector{String}
    families::Vector{Symbol}
    index::Dict{JuMP.VariableRef,Int}
    objective::Union{Nothing,_QcqpPoly}
    rows::Vector{_QcqpRow}
    refusals::Vector{NamedTuple{(:id, :reason),Tuple{String,Symbol}}}
    primal::Union{Nothing,Vector{Float64}}
    has_duals::Bool
    provenance::Dict{String,Any}
end

# ── Snapshot construction ──────────────────────────────────────────────────

const _QCQP_SUPPORTED_SCALAR_SETS = Union{
    MOI.EqualTo{Float64},MOI.GreaterThan{Float64},
    MOI.LessThan{Float64},MOI.Interval{Float64}}

_set_bounds(s::MOI.EqualTo{Float64}) = (s.value, s.value)
_set_bounds(s::MOI.GreaterThan{Float64}) = (s.lower, Inf)
_set_bounds(s::MOI.LessThan{Float64}) = (-Inf, s.upper)
_set_bounds(s::MOI.Interval{Float64}) = (s.lower, s.upper)

# Sorted sparse vector built with the raw constructor (`sparsevec(I, V, n)`
# hits an ambiguous `Vector(::Vector{Int})` method under some package
# combinations in the test environment). Repeated indices are summed in
# Float64, so it is for hand-made polynomials only: intake combines repeated
# terms exactly (`_combine_terms`).
function _sparse_vector(I::Vector{Int}, V::Vector{Float64}, n::Int)
    p = sortperm(I)
    Is, Vs = Int[], Float64[]
    for k in p
        if !isempty(Is) && Is[end] == I[k]
            Vs[end] += V[k]
        else
            push!(Is, I[k]); push!(Vs, V[k])
        end
    end
    return SparseArrays.SparseVector(n, Is, Vs)
end

"""
    _combine_terms(keys, values, halved) -> (keys, values) or a reason symbol

Combine the stored coefficients of repeated monomials exactly. `halved(k)`
says that the monomial's coefficient is half the stored one (MOI stores twice
the coefficient of x_i² on the diagonal). Returns the monomials sorted by key
with exact-zero results dropped, or `:nonfinite` / `:inexact` when a stored
coefficient is not finite or a combined coefficient is not a Float64.
"""
function _combine_terms(ks::Vector{K}, vs::Vector{Float64}, halved) where {K}
    all(isfinite, vs) || return :nonfinite
    # Most rows store each monomial once: then there is nothing to add up, and
    # no dictionary is needed.
    order = issorted(ks) ? eachindex(ks) : sortperm(ks)
    if !any(i -> ks[order[i]] == ks[order[i-1]], 2:length(ks))
        once_k = sizehint!(K[], length(ks))
        once_v = sizehint!(Float64[], length(ks))
        for i in order
            v = vs[i]
            if halved(ks[i])
                h = v / 2
                2h == v || return :inexact       # only a subnormal can lose its last bit
                v = h
            end
            v == 0 && continue
            push!(once_k, ks[i])
            push!(once_v, v)
        end
        return once_k, once_v
    end
    acc = Dict{K,Float64}()
    exact = Dict{K,Rational{BigInt}}()     # monomials that occur more than once
    for (k, v) in zip(ks, vs)
        if haskey(exact, k)
            exact[k] += Rational{BigInt}(v)
        elseif haskey(acc, k)
            exact[k] = Rational{BigInt}(pop!(acc, k)) + Rational{BigInt}(v)
        else
            acc[k] = v
        end
    end
    for (k, q) in exact
        _exactly_float(q) || return :inexact
        acc[k] = _float_down(q)
    end
    out_k = K[]
    out_v = Float64[]
    for k in sort!(collect(keys(acc)))
        v = acc[k]
        if halved(k)
            h = v / 2
            2h == v || return :inexact       # only a subnormal can lose its last bit
            v = h
        end
        v == 0 && continue
        push!(out_k, k)
        push!(out_v, v)
    end
    return out_k, out_v
end

const _QCQP_SCALAR_FUNCTIONS = Union{MOI.VariableIndex,
    MOI.ScalarAffineFunction{Float64},MOI.ScalarQuadraticFunction{Float64}}

"""
    _poly_from_moi(f, vidx, n, none=_QTriplets(n)) -> (poly, :ok) or (nothing, reason)

The polynomial of a raw MOI scalar function, with every coefficient exactly
the stored one. MOI's quadratic part is ½xᵀQx: a diagonal term with
coefficient c is (c/2)·x_i², an off-diagonal term is c·x_i·x_j. `none` is the
empty quadratic part, which rows without one share.
"""
function _poly_from_moi(f, vidx::Dict{MOI.VariableIndex,Int}, n::Int, none=_QTriplets(n))
    if f isa MOI.VariableIndex
        return _QcqpPoly(0.0, SparseArrays.SparseVector(n, [vidx[f]], [1.0]), none), :ok
    end
    isfinite(f.constant) || return nothing, :nonfinite
    aff = f isa MOI.ScalarQuadraticFunction ? f.affine_terms : f.terms
    a = _combine_terms([vidx[t.variable] for t in aff], Float64[t.coefficient for t in aff],
                       _ -> false)
    a isa Symbol && return nothing, a
    Q = none
    if f isa MOI.ScalarQuadraticFunction
        q = _combine_terms([minmax(vidx[t.variable_1], vidx[t.variable_2]) for t in f.quadratic_terms],
                           Float64[t.coefficient for t in f.quadratic_terms], k -> k[1] == k[2])
        q isa Symbol && return nothing, q
        Q = _QTriplets(first.(q[1]), last.(q[1]), q[2], n)
    end
    return _QcqpPoly(f.constant, SparseArrays.SparseVector(n, a[1], a[2]), Q), :ok
end

# Component polynomials of a raw MOI vector affine function.
function _polys_from_moi(f::MOI.VectorAffineFunction{Float64}, vidx, n::Int, none=_QTriplets(n))
    m = length(f.constants)
    ks = [Int[] for _ in 1:m]
    vs = [Float64[] for _ in 1:m]
    for t in f.terms
        push!(ks[t.output_index], vidx[t.scalar_term.variable])
        push!(vs[t.output_index], t.scalar_term.coefficient)
    end
    return map(1:m) do i
        isfinite(f.constants[i]) || return (nothing, :nonfinite)
        a = _combine_terms(ks[i], vs[i], _ -> false)
        a isa Symbol && return (nothing, a)
        (_QcqpPoly(f.constants[i], SparseArrays.SparseVector(n, a[1], a[2]), none), :ok)
    end
end

_intake_reason(st::Symbol) = st === :inexact ? :inexact_coefficient : :nonfinite_coefficient

"""Reverse map from live JuMP objects to their registered semantic keys."""
function _qcqp_identities(objects)
    ids = Dict{Any,String}()
    for (key, obj) in objects
        obj isa Union{JuMP.VariableRef,JuMP.ConstraintRef} || continue
        ids[obj] = string(key.family, key.index)
    end
    return ids
end

function _qcqp_variable_families(objects)
    fam = Dict{JuMP.VariableRef,Symbol}()
    for (key, obj) in objects
        obj isa JuMP.VariableRef && (fam[obj] = key.family)
    end
    return fam
end

# A name's leading token up to the first '_' is a fallback family label.
function _name_family(s::AbstractString)
    isempty(s) && return :unnamed
    k = findfirst('_', s)
    return Symbol(k === nothing ? s : s[1:prevind(s, k)])
end

"""
    _qcqp_snapshot(ctx::OpfContext) / _qcqp_snapshot(model; identities, families)

Read the stored QCQP from a finalized JuMP model. Records unsupported rows,
objectives and variable domains as refusals instead of throwing.
"""
_qcqp_snapshot(ctx::OpfContext) = _qcqp_snapshot(ctx.model;
    identities=_qcqp_identities(ctx.objects),
    families=_qcqp_variable_families(ctx.objects))

function _qcqp_snapshot(model::JuMP.Model;
                        identities::AbstractDict=Dict{Any,String}(),
                        families::AbstractDict=Dict{JuMP.VariableRef,Symbol}())
    vars = JuMP.all_variables(model)
    n = length(vars)
    index = Dict(v => i for (i, v) in enumerate(vars))
    names = [let s = JuMP.name(v); isempty(s) ? "x[$i]" : s end
             for (i, v) in enumerate(vars)]
    fams = [get(families, v, _name_family(JuMP.name(v))) for v in vars]
    refusals = NamedTuple{(:id, :reason),Tuple{String,Symbol}}[]
    refuse!(id, reason) = push!(refusals, (id=String(id), reason=reason))

    has_values = JuMP.has_values(model)
    primal = has_values ? JuMP.value.(vars) : nothing
    has_duals = JuMP.has_duals(model)

    for v in vars
        JuMP.is_parameter(v) && refuse!(names[index[v]], :parameter)
    end
    if JuMP.nonlinear_model(model) !== nothing
        refuse!("legacy_nonlinear", :legacy_nonlinear)
    end
    # Model attributes set directly on the backend can change the problem the
    # solver sees without appearing in JuMP's constraint lists: an MOI
    # NLPBlock (nonlinear rows or a nonlinear objective), for instance. Only
    # the attributes whose meaning the snapshot reads are allowed.
    attrs = try
        MOI.get(JuMP.backend(model), MOI.ListOfModelAttributesSet())
    catch
        nothing
    end
    if attrs === nothing
        refuse!("model_attributes", :unreadable_model_attributes)
    else
        for attr in attrs
            attr isa Union{MOI.ObjectiveSense,MOI.ObjectiveFunction,MOI.Name} && continue
            refuse!(string("model_attribute:", nameof(typeof(attr))),
                    attr isa MOI.NLPBlock ? :nonlinear_block : :unsupported_model_attribute)
        end
    end

    # Functions are read raw from the backend (see the file header).
    backend = JuMP.backend(model)
    vidx = Dict{MOI.VariableIndex,Int}(JuMP.index(v) => i for (i, v) in enumerate(vars))
    sense = JuMP.objective_sense(model)
    objective = nothing
    FT = MOI.get(backend, MOI.ObjectiveFunctionType())
    if sense != MOI.MIN_SENSE
        refuse!("objective", sense == MOI.MAX_SENSE ? :maximization : :feasibility_sense)
    elseif FT <: _QCQP_SCALAR_FUNCTIONS
        objective, st = _poly_from_moi(MOI.get(backend, MOI.ObjectiveFunction{FT}()), vidx, n)
        objective === nothing && refuse!("objective", _intake_reason(st))
    else
        refuse!("objective", :unsupported_objective)
    end

    rows = _QcqpRow[]
    none = _QTriplets(n)
    for (F, S) in JuMP.list_of_constraint_types(model)
        _qcqp_rows!(rows, refuse!, F, S, JuMP.all_constraints(model, F, S), backend,
                    identities, vidx, n, none, primal, has_duals)
    end

    # Row identities must be unique (they key the partition); disambiguate a
    # repeated registration deterministically.
    seen = sizehint!(Dict{String,Int}(), length(rows))
    for (k, r) in enumerate(rows)
        c = seen[r.id] = get(seen, r.id, 0) + 1
        c > 1 && (rows[k] = _QcqpRow(string(r.id, "~", c), r.kind, r.ref, r.component,
                                     r.lo, r.hi, r.poly, r.value, r.dual))
    end

    provenance = Dict{String,Any}(
        "termination_status" => string(JuMP.termination_status(model)),
        "primal_status" => string(JuMP.primal_status(model)),
        "dual_status" => string(JuMP.dual_status(model)),
        "objective_value" => has_values ? JuMP.objective_value(model) : nothing,
        "n_variables" => n,
        "n_rows" => length(rows),
        "coefficient_hash" => _qcqp_hash(objective, rows, n, refusals),
    )
    return _QcqpSnapshot(vars, names, fams, index, objective, rows, refusals,
                         primal, has_duals, provenance)
end

# The rows of one constraint type. A function of its own so that the loop is
# compiled for the type of the constraints.
function _qcqp_rows!(rows, refuse!, ::Type{F}, ::Type{S}, cons::Vector, backend, identities,
                     vidx, n::Int, none, primal, has_duals::Bool) where {F,S}
    scalar_ok = F <: Union{JuMP.VariableRef,JuMP.AffExpr,JuMP.QuadExpr} &&
                S <: _QCQP_SUPPORTED_SCALAR_SETS
    vector_ok = F <: AbstractVector{JuMP.AffExpr} && S <: MOI.Zeros
    for (k, c) in enumerate(cons)
        id = get(identities, c, nothing)
        id === nothing &&
            (id = string("unregistered:", nameof(F), "-in-", nameof(S), "[", k, "]"))
        if !(scalar_ok || vector_ok)
            reason = F <: JuMP.VariableRef && S <: Union{MOI.Integer,MOI.ZeroOne} ?
                         :integer_variable :
                     F <: JuMP.VariableRef && S <: MOI.Parameter ? :parameter :
                     F <: JuMP.NonlinearExpr ? :nonlinear :
                     :unsupported_constraint
            reason == :parameter || refuse!(id, reason)
            continue
        end
        ci = JuMP.index(c)
        func = MOI.get(backend, MOI.ConstraintFunction(), ci)
        set = MOI.get(backend, MOI.ConstraintSet(), ci)
        if scalar_ok
            lo, hi = _set_bounds(set)
            p, st = func isa _QCQP_SCALAR_FUNCTIONS ? _poly_from_moi(func, vidx, n, none) :
                                                      (nothing, :nonfinite)
            if p === nothing
                refuse!(id, _intake_reason(st))
                continue
            end
            if isnan(lo) || isnan(hi)
                refuse!(id, :nonfinite_coefficient)
                continue
            end
            # Only −Inf on the lower side and +Inf on the upper side mean
            # "absent". A lower side of +Inf, an upper side of −Inf, or
            # lo > hi admits no point at all: the row proves infeasibility
            # and is classified, not silently dropped.
            if lo == Inf || hi == -Inf || lo > hi
                refuse!(id, :impossible_bounds)
                continue
            end
            kind = F <: JuMP.VariableRef ? :variable :
                   (_is_affine(p) ? :affine : :quadratic)
            val = primal === nothing ? nothing : _poly_value(p, primal)
            y = has_duals ? Float64(JuMP.dual(c)) : nothing
            push!(rows, _QcqpRow(id, kind, c, 0, lo, hi, p, val, y))
        else
            ys = has_duals ? Float64.(JuMP.dual(c)) : nothing
            polys = func isa MOI.VectorAffineFunction{Float64} ?
                _polys_from_moi(func, vidx, n, none) : nothing
            if polys === nothing
                refuse!(id, :unsupported_constraint)
                continue
            end
            for (m, (p, st)) in enumerate(polys)
                rid = string(id, "#", m)
                p === nothing && (refuse!(rid, _intake_reason(st)); continue)
                val = primal === nothing ? nothing : _poly_value(p, primal)
                push!(rows, _QcqpRow(rid, :vector_affine, c, m, 0.0, 0.0, p, val,
                                     ys === nothing ? nothing : ys[m]))
            end
        end
    end
    return rows
end

# Hash of every stored coefficient, row bound and row identity: detects a model
# (or parameter value) that changed after the snapshot was taken.
# A growing byte buffer. Writing one number to an `IOBuffer` allocates.
mutable struct _HashBytes
    bytes::Vector{UInt8}
    n::Int
end
_HashBytes() = _HashBytes(Vector{UInt8}(undef, 1 << 16), 0)
_room!(b::_HashBytes, k::Int) =
    b.n + k > length(b.bytes) && resize!(b.bytes, max(2 * length(b.bytes), b.n + k))
_put!(b::_HashBytes, x::UInt8) = (_room!(b, 1); b.bytes[b.n += 1] = x; nothing)
function _put!(b::_HashBytes, x::Union{Int64,Float64})
    _room!(b, 8)
    u = reinterpret(UInt64, x)
    for k in 1:8                     # little-endian on every machine
        b.bytes[b.n+k] = (u >> (8 * (k - 1))) % UInt8
    end
    b.n += 8
    return nothing
end
function _put!(b::_HashBytes, s::String)
    k = ncodeunits(s)
    _room!(b, k)
    copyto!(b.bytes, b.n + 1, codeunits(s), 1, k)
    b.n += k
    return nothing
end

# Hash of the stored model: a framed byte stream (format version, dimensions,
# then per record a tag, the lengths of every variable-length field, and the
# fields), so that two different models cannot produce the same stream by
# shifting bytes between fields (issue #590 review: an affine and a quadratic
# objective on the same variables collided without framing).
function _qcqp_hash(objective, rows, n::Int, refusals=())
    out = _HashBytes()
    putint(x) = _put!(out, Int64(x))
    putstr(t) = (putint(ncodeunits(t)); _put!(out, t))
    function put(p::_QcqpPoly)
        _put!(out, UInt8('P'))
        _put!(out, p.constant)
        ai, av = SparseArrays.nonzeroinds(p.a), SparseArrays.nonzeros(p.a)
        putint(length(ai))
        for (i, v) in zip(ai, av)
            putint(i); _put!(out, v)
        end
        I, J, V = SparseArrays.findnz(p.Q)
        putint(length(V))
        for (i, j, v) in zip(I, J, V)
            putint(i); putint(j); _put!(out, v)
        end
    end
    putstr("bmopf-qcqp-hash-v2")
    putint(n)
    putint(length(rows))
    if objective === nothing
        _put!(out, UInt8('N'))
    else
        _put!(out, UInt8('O'))
        put(objective)
    end
    for r in rows
        _put!(out, UInt8('R'))
        putstr(r.id)
        putstr(string(r.kind))
        putint(r.component)
        _put!(out, r.lo); _put!(out, r.hi)
        put(r.poly)
    end
    putint(length(refusals))
    for f in refusals
        putstr(f.id); putstr(string(f.reason))
    end
    return bytes2hex(SHA.sha256(resize!(out.bytes, out.n)))
end

# ── Exact sum-of-squares decomposition of a quadratic form ────────────────

"""
    _exact_sos(Q, vars) -> (d, L) or (nothing, reason)

Exact rational LDLᵀ of the symmetric form `xᵀCx = Σ_{i≤j} Q[i,j] x_i x_j`
restricted to the variables `vars`, with diagonal pivoting. Succeeds only when
the stored form is positive semidefinite IN EXACT ARITHMETIC; returns pivots
`d_k > 0` and the columns `L[:, k]` (rationals) with `xᵀCx = Σ d_k (L[:,k]ᵀx)²`.
"""
function _exact_sos(Q, vars::Vector{Int})
    k = length(vars)
    T = Rational{BigInt}
    C = zeros(T, k, k)
    pos = Dict(v => i for (i, v) in enumerate(vars))
    I, J, V = SparseArrays.findnz(Q)
    for (i, j, c) in zip(I, J, V)
        a, b = pos[i], pos[j]
        if a == b
            C[a, a] += T(c)
        else
            h = T(c) / 2
            C[a, b] += h
            C[b, a] += h
        end
    end
    ds = T[]
    Ls = Vector{Vector{T}}()
    remaining = collect(1:k)
    while !isempty(remaining)
        # Largest remaining diagonal pivot (exact comparison).
        p = remaining[argmax([C[i, i] for i in remaining])]
        piv = C[p, p]
        # Eliminating a variable only lowers the other diagonals, so one
        # negative diagonal already settles the outcome.
        if any(i -> C[i, i] < 0, remaining)
            return nothing, :not_psd
        elseif piv == 0
            # PSD with a zero diagonal forces the remaining block to vanish.
            all(iszero(C[i, j]) for i in remaining, j in remaining) ||
                return nothing, :not_psd
            break
        end
        # Only the variables coupled to the pivot change. The forms of a
        # network model are sparse, and exact arithmetic on zeros is not free.
        filter!(!=(p), remaining)
        coupled = [i for i in remaining if !iszero(C[i, p])]
        l = zeros(T, k)
        l[p] = one(T)
        for i in coupled
            l[i] = C[i, p] / piv
        end
        push!(ds, piv)
        push!(Ls, l)
        for (n, i) in enumerate(coupled), j in view(coupled, 1:n)
            C[i, j] -= l[i] * C[j, p]
            C[j, i] = C[i, j]
        end
    end
    return ds, Ls
end

# Smallest Float64 r ≥ 0 with r² ≥ x, for a nonnegative rational x (Inf when
# the root, not x, is beyond the Float64 range: x = 2¹²⁰⁰ has the root 2⁶⁰⁰):
# an upper bound on sqrt(x). The candidate comes
# from an integer square root; the postcondition r² ≥ x is then enforced in
# exact rational arithmetic, so nothing depends on BigFloat or on global state.
function _sqrt_up(x::Rational{BigInt})
    x < 0 && throw(DomainError(x, "square root of a negative rational"))
    iszero(x) && return 0.0
    # A candidate within a few ulps: the integer square root of ⌊x·4^k⌋ with
    # about 64 significant bits, scaled back by 2^k. (A Float64 square root of
    # the rounded radicand can be far off for a subnormal x.)
    e = ndigits(numerator(x); base=2) - ndigits(denominator(x); base=2)
    k = cld(128 - e, 2)
    v = k >= 0 ? fld(numerator(x) << (2k), denominator(x)) :
                 fld(numerator(x), denominator(x) << (-2k))
    r = ldexp(Float64(isqrt(v)), -k)
    isfinite(r) || return Inf
    while Rational{BigInt}(r)^2 < x
        r = nextfloat(r)
        isfinite(r) || return Inf
    end
    while true
        p = prevfloat(r)
        (p >= 0 && Rational{BigInt}(p)^2 >= x) || break
        r = p
    end
    return r
end

_exactly_float(x::Rational{BigInt}) = (f = _float_down(x); isfinite(f) && Rational{BigInt}(f) == x)

# ── Box ─────────────────────────────────────────────────────────────────────

"""Box valid for every point that satisfies the snapshot's supported rows."""
struct _QcqpBox
    lo::Vector{Float64}
    hi::Vector{Float64}
    lo_source::Vector{String}
    hi_source::Vector{String}
    explicit::BitVector              # both sides finite from explicit bounds alone
    forms::Vector{NamedTuple}        # derived interval rows on linear forms
    sos::Dict{Symbol,Int}            # quadratic-row outcomes by reason
    sweeps::Int
end

_boxed(b::_QcqpBox) = isfinite.(b.lo) .& isfinite.(b.hi)

function _tighten!(lo, hi, los, his, j, l, h, src; rtol=1e-12)
    changed = false
    if l > lo[j] + rtol * max(1.0, abs(l))
        lo[j] = l; los[j] = src; changed = true
    end
    if h < hi[j] - rtol * max(1.0, abs(h))
        hi[j] = h; his[j] = src; changed = true
    end
    return changed
end

"""
    _qcqp_box(snap; max_sweeps=50) -> _QcqpBox

Explicit bounds, exact quadratic-form implications and outward affine
propagation (see the file header). Every side carries the id of the row that
last tightened it.
"""
function _qcqp_box(snap::_QcqpSnapshot; max_sweeps::Int=50, exact::Bool=false)
    n = length(snap.variables)
    lo = fill(-Inf, n)
    hi = fill(Inf, n)
    los = fill("", n)
    his = fill("", n)
    for r in snap.rows
        r.kind == :variable || continue
        j = only(SparseArrays.nonzeroinds(r.poly.a))
        _tighten!(lo, hi, los, his, j, r.lo, r.hi, r.id; rtol=0.0)
    end
    explicit = isfinite.(lo) .& isfinite.(hi)

    # Interval rows Σ a_j x_j ∈ [l, h] used by propagation: the affine rows
    # (constant moved into the bounds, with its rounding covered below) and the
    # linear forms proved by the exact SOS step.
    # With `exact`, each row also keeps its bounds as exact rationals and
    # propagation is done in rational arithmetic, rounded outward once per side.
    props = NamedTuple{(:id, :idx, :coef, :l, :h, :rhs_err, :lq, :hq),
                       Tuple{String,Vector{Int},Vector{Float64},Float64,Float64,Float64,
                             Union{Nothing,Rational{BigInt}},Union{Nothing,Rational{BigInt}}}}[]
    forms = NamedTuple[]
    sos = Dict{Symbol,Int}()
    linear_sos = NamedTuple[]
    shapes = Dict{Tuple{Vector{Int},Vector{Int},Vector{Float64}},_SosShape}()
    for r in snap.rows
        if r.kind in (:affine, :vector_affine)
            c = r.poly.constant
            l, h = r.lo - c, r.hi - c
            fin(x) = isfinite(x) ? abs(x) : 0.0
            err = 2 * eps() * (fin(r.lo) + fin(r.hi) + abs(c))
            Rq = Rational{BigInt}
            push!(props, (id=r.id, idx=SparseArrays.nonzeroinds(r.poly.a),
                          coef=SparseArrays.nonzeros(r.poly.a), l=l, h=h,
                          rhs_err=err,
                          lq=exact && isfinite(r.lo) ? Rq(r.lo) - Rq(c) : nothing,
                          hq=exact && isfinite(r.hi) ? Rq(r.hi) - Rq(c) : nothing))
        elseif r.kind == :quadratic
            isfinite(r.hi) || continue                 # only `<=` sides imply boxes
            vars = sort!(unique!(vcat(SparseArrays.findnz(r.poly.Q)[1:2]...)))
            if length(vars) > 12
                sos[:too_large] = get(sos, :too_large, 0) + 1
                continue
            end
            shape = _sos_shape!(shapes, r.poly.Q, vars)
            if shape.reason != :ok
                sos[shape.reason] = get(sos, shape.reason, 0) + 1
                continue
            end
            if SparseArrays.nnz(r.poly.a) > 0
                # q(x) + aᵀx + c ≤ hi: the right-hand side of q depends on the
                # box of aᵀx, so these rows are applied between propagation
                # rounds (`_linear_sos_boxes!`).
                push!(linear_sos, (id=r.id, shape=shape, vars=vars,
                                   aidx=SparseArrays.nonzeroinds(r.poly.a),
                                   acoef=SparseArrays.nonzeros(r.poly.a),
                                   hi=r.hi, constant=r.poly.constant))
                continue
            end
            # The radii depend on the form and the two numbers only.
            radii = get!(shape.radii, (r.hi, r.poly.constant)) do
                _sos_radii(shape, Rational{BigInt}(r.hi) - Rational{BigInt}(r.poly.constant))
            end
            if radii === nothing
                sos[:empty_row] = get(sos, :empty_row, 0) + 1
                continue
            end
            key, _ = _apply_sos!(lo, hi, los, his, props, forms, r.id, shape, radii, vars, exact)
            sos[key] = get(sos, key, 0) + 1
        end
    end

    sweeps = 0
    coils = Dict{Symbol,Int}()
    linear_stats = Dict{Symbol,Int}()
    magnitudes = Dict{Symbol,Int}()
    # Propagation, then the coil-current and magnitude-definition
    # implications (which need voltage boxes), then propagation again; a second
    # pass of both picks up boxes the first propagation produced.
    # Propagating a row reads and writes only the bounds of its own variables,
    # so a row is skipped while none of them can have moved since it was last
    # evaluated: the evaluation would change nothing. `moved[j]` and
    # `evaluated[k]` count row evaluations.
    round = 0
    tick = 0
    moved = zeros(Int, n)
    while true
        round += 1
        # The other implications of the previous round may have moved any
        # bound and added rows: evaluate every row again.
        tick, sweeps = _propagate_rows!(lo, hi, los, his, props, moved, tick, sweeps,
                                        max_sweeps, exact)
        # The coil and magnitude implications run in the first two rounds.
        # The rows with a linear part run in every round, because each is
        # applied once and may box the linear part of another (a chain of
        # allowances): the loop ends when a round applies none that changes a
        # box, after at most one round per such row beyond the second.
        coil_changed = round <= 2 &&
            _coil_current_boxes!(lo, hi, los, his, snap, coils; exact=exact)
        magnitude_changed = round <= 2 &&
            _magnitude_boxes!(lo, hi, los, his, snap, magnitudes)
        linear_changed = _linear_sos_boxes!(lo, hi, los, his, props, forms, linear_sos,
                                            linear_stats, exact)
        (coil_changed || magnitude_changed || linear_changed) || break
    end
    for (k, v) in linear_stats
        sos[Symbol("linear_terms_", k)] = v
    end
    for (k, v) in coils
        sos[Symbol("coil_", k)] = v
    end
    for (k, v) in magnitudes
        sos[Symbol("magnitude_", k)] = v
    end
    return _QcqpBox(lo, hi, los, his, BitVector(explicit), forms, sos, sweeps)
end

# Sweeps over the propagation rows until none changes a bound or `max_sweeps`
# is reached; every row is evaluated at least once.
function _propagate_rows!(lo, hi, los, his, props, moved::Vector{Int}, tick::Int, sweeps::Int,
                          max_sweeps::Int, exact::Bool)
    evaluated = zeros(Int, length(props))
    work = (Float64[], Float64[])
    changed = true
    while changed && sweeps < max_sweeps
        changed = false
        sweeps += 1
        for (k, p) in enumerate(props)
            seen = evaluated[k]
            stale = false
            for j in p.idx
                moved[j] < seen || (stale = true; break)
            end
            stale || continue
            tick += 1
            evaluated[k] = tick
            row_changed = exact ? _propagate_row_exact!(lo, hi, los, his, p) :
                                  _propagate_row!(lo, hi, los, his, p, work)
            if row_changed
                for j in p.idx
                    moved[j] = tick
                end
                changed = true
            end
        end
    end
    return tick, sweeps
end

# The exact sum of squares Σ_k d_k (L_kᵀx)² of a quadratic form, up to the names
# of its variables. Network models repeat few forms many times, so one is
# computed per distinct set of coefficients and positions. For each k, `nz` are
# the positions with a nonzero coefficient and `coef` the coefficients, or
# `nothing` when one is not a Float64. `radii` holds results of `_sos_radii` by
# (upper bound, constant) of the row. `reason` is `:ok` or why there is no sum.
struct _SosShape
    reason::Symbol
    ds::Vector{Rational{BigInt}}
    nz::Vector{Vector{Int}}
    coef::Vector{Union{Nothing,Vector{Float64}}}
    radii::Dict{Tuple{Float64,Float64},Union{Nothing,Vector{Float64}}}
end

function _sos_shape!(shapes, Q, vars::Vector{Int})
    I, J, V = SparseArrays.findnz(Q)
    at(v) = searchsortedfirst(vars, v)
    key = (map(at, I), map(at, J), V)
    return get!(shapes, key) do
        k = length(vars)
        ds, Ls = _exact_sos(_QTriplets(key[1], key[2], V, k), collect(1:k))
        radii = Dict{Tuple{Float64,Float64},Union{Nothing,Vector{Float64}}}()
        ds === nothing && return _SosShape(Ls, Rational{BigInt}[], Vector{Int}[], [], radii)
        nz = [findall(!iszero, L) for L in Ls]
        coef = Union{Nothing,Vector{Float64}}[
            all(_exactly_float, L) ? _float_down.(L[z]) : nothing for (L, z) in zip(Ls, nz)]
        _SosShape(:ok, ds, nz, coef, radii)
    end
end

# Upper bounds sqrt(rhs/d_k), rounded up, for an exact right-hand side; `nothing`
# when it is negative. Not evaluated (NaN) where the form cannot be used.
_sos_radii(shape::_SosShape, rhs::Rational{BigInt}) = rhs < 0 ? nothing :
    Float64[c === nothing ? NaN : _sqrt_up(rhs / d) for (d, c) in zip(shape.ds, shape.coef)]

# The boxes and linear-form bounds implied by Σ_k d_k (L_kᵀx)² ≤ rhs (an exact
# SOS of a row's quadratic form, `rhs` exact): |L_kᵀx| ≤ sqrt(rhs/d_k) for
# each k, rounded up (`radii`, from `_sos_radii`). A one-variable form tightens that variable's box; a
# longer one is added to `props` (and `forms`) for propagation. Returns the
# outcome (`:proved`, `:inexact_form` when a form's coefficients are not
# Float64 numbers, `:radius_overflow`) and whether a box changed.
function _apply_sos!(lo, hi, los, his, props, forms, id, shape::_SosShape,
                     radii::Vector{Float64}, vars, exact)
    proved = true
    overflow = false
    changed = false
    for (nz, coef, radius) in zip(shape.nz, shape.coef, radii)
        if coef === nothing
            proved = false
            continue
        end
        # A radius beyond the Float64 range bounds nothing.
        if !isfinite(radius)
            overflow = true
            continue
        end
        idx = vars[nz]
        if length(idx) == 1
            # |s·x| ≤ radius ⇒ |x| ≤ radius/|s|, rounded up exactly.
            t = abs(coef[1]) == 1 ? radius :
                _float_up(Rational{BigInt}(radius) / abs(Rational{BigInt}(coef[1])))
            changed |= _tighten!(lo, hi, los, his, idx[1], -t, t, id; rtol=0.0)
        else
            push!(forms, (id=id, idx=idx, coef=coef, radius=radius))
            push!(props, (id=id, idx=idx, coef=coef, l=-radius, h=radius,
                          rhs_err=0.0,
                          lq=exact ? -Rational{BigInt}(radius) : nothing,
                          hq=exact ? Rational{BigInt}(radius) : nothing))
            changed = true
        end
    end
    return (overflow ? :radius_overflow : proved ? :proved : :inexact_form), changed
end

# Quadratic `<=` rows with a linear part, q(x) + aᵀx + c ≤ hi with q an exact
# SOS: on the box, q(x) ≤ hi − c − min_box(aᵀx), evaluated exactly. A row is
# applied once, at the first round where every variable of aᵀx is boxed (its
# right-hand side can still shrink later, which is not used: one form per
# row keeps the propagation rows bounded). The caller repeats the rounds
# until none applies a row that changes a box, so a row left over has a
# linear part that the final box does not bound. `stats` counts `:proved`,
# `:empty_row` (the right-hand side is negative on the box), `:unboxed`
# (the linear part was never boxed) and the `_apply_sos!` outcomes.
function _linear_sos_boxes!(lo, hi, los, his, props, forms, rows, stats, exact)
    Rq = Rational{BigInt}
    changed = false
    bump!(k) = (stats[k] = get(stats, k, 0) + 1)
    remaining = NamedTuple[]
    for r in rows
        if !all(j -> isfinite(lo[j]) && isfinite(hi[j]), r.aidx)
            push!(remaining, r)
            continue
        end
        m = zero(Rq)                               # exact min of aᵀx over the box
        for (j, a) in zip(r.aidx, r.acoef)
            m += a > 0 ? Rq(a) * Rq(lo[j]) : Rq(a) * Rq(hi[j])
        end
        rhs = Rq(r.hi) - Rq(r.constant) - m
        if rhs < 0
            bump!(:empty_row)
            continue
        end
        key, ch = _apply_sos!(lo, hi, los, his, props, forms, r.id, r.shape,
                              _sos_radii(r.shape, rhs), r.vars, exact)
        bump!(key)
        changed |= ch
    end
    empty!(rows); append!(rows, remaining)
    isempty(rows) ? delete!(stats, :unboxed) : (stats[:unboxed] = length(rows))
    return changed
end

# ── Coil-current implication ───────────────────────────────────────────────
#
# A device coil's power rows are bilinear: P = f1·c1 + f2·c2 and
# Q = h1·c1 + h2·c2, with (c1, c2) the coil current and f, h linear forms in
# the voltages. When (h1, h2) = s·(f2, −f1) exactly (s = ±1, compared on the
# stored Float64 coefficients), then for every point
#     P² + Q² = (f1² + f2²)(c1² + c2²),
# so |c|² ≤ (max P² + max Q²) / min(f1² + f2²). The minimum of f1² + f2² comes
# either from a `>=` row whose stored quadratic form is exactly κ(f1f1ᵀ + f2f2ᵀ)
# once variables boxed to [0, 0] are dropped (exact rational comparison), or
# from the interval boxes of f1 and f2 (fixed source voltages). Nothing is
# inferred from device metadata: the identity is checked on the stored rows.

# Size-2 vertex covers {c1, c2} of a bilinear row's product graph in which
# every product touches exactly one of c1, c2.
function _bilinear_covers(edges::Vector{Tuple{Int,Int}})
    covers = Set{Tuple{Int,Int}}()
    isempty(edges) && return covers
    adjacent(u, v) = any(e -> (e[1] == u && e[2] == v) || (e[1] == v && e[2] == u), edges)
    for c1 in edges[1]
        rest = [e for e in edges if e[1] != c1 && e[2] != c1]
        isempty(rest) && continue
        for c2 in rest[1]
            all(e -> e[1] == c2 || e[2] == c2, rest) || continue
            adjacent(c1, c2) && continue
            push!(covers, c1 < c2 ? (c1, c2) : (c2, c1))
        end
    end
    return covers
end

# Linear form of the coefficient of variable `c` in the bilinear edges.
function _coefficient_form(edges, coefs, c)
    f = Dict{Int,Float64}()
    for ((i, j), v) in zip(edges, coefs)
        i == c && (f[j] = get(f, j, 0.0) + v)
        j == c && (f[i] = get(f, i, 0.0) + v)
    end
    return f
end

_form_equal(f, g, s) = length(f) == length(g) &&
    all(k -> haskey(g, k) && g[k] == s * f[k], keys(f))

# Lower bound on f² for a linear form over the box: (distance of its interval
# from zero)², rounded down. Zero when the interval contains zero.
function _form_mignitude_sq(f, lo, hi)
    l = 0.0; h = 0.0; mag = 0.0
    for (j, a) in f
        u, v = a > 0 ? (a * lo[j], a * hi[j]) : (a * hi[j], a * lo[j])
        (isfinite(u) && isfinite(v)) || return 0.0
        l += u; h += v; mag += abs(u) + abs(v)
    end
    w = (length(f) + 3) * eps() * mag + (length(f) + 1) * _ETA
    l -= w; h += w
    m = l > 0 ? l : (h < 0 ? -h : 0.0)
    return m == 0 ? 0.0 : max(0.0, prevfloat(prevfloat(m * m)))
end

# Exact (f over the box) mignitude squared: the squared distance of the form's
# exact interval from zero, as a rational.
function _form_mignitude_sq_exact(f, lo, hi)
    Rq = Rational{BigInt}
    l = zero(Rq); h = zero(Rq)
    for (j, a) in f
        (isfinite(lo[j]) && isfinite(hi[j])) || return zero(Rq)
        u, v = a > 0 ? (Rq(a) * Rq(lo[j]), Rq(a) * Rq(hi[j])) :
                       (Rq(a) * Rq(hi[j]), Rq(a) * Rq(lo[j]))
        l += u; h += v
    end
    return l > 0 ? l^2 : (h < 0 ? h^2 : zero(Rq))
end

function _coil_current_boxes!(lo, hi, los, his, snap::_QcqpSnapshot, stats;
                              exact::Bool=false)
    zeroed(j) = lo[j] == 0.0 && hi[j] == 0.0
    Rq = Rational{BigInt}
    bump!(k) = (stats[k] = get(stats, k, 0) + 1)

    # Bilinear rows grouped by identical stored products; their row intervals
    # intersect (an upper and a lower row on the same expression).
    groups = Dict{Vector{Tuple{Int,Int,Float64}},Int}()    # products => position
    gedges = Tuple{Vector{Tuple{Int,Int}},Vector{Float64}}[]
    grange = NTuple{2,Float64}[]                           # [l, h] of each group
    # Rows that can give a voltage floor, by their live variables. Their exact
    # forms are evaluated on demand, on the box as it is now: the loop at the end
    # changes it.
    ge_rows = Dict{Vector{Int},Vector{_QcqpRow}}()
    lo0, hi0 = copy(lo), copy(hi)
    zeroed0(j) = lo0[j] == 0.0 && hi0[j] == 0.0
    for r in snap.rows
        r.kind == :quadratic || continue
        p = r.poly
        linear_live = any(j -> !zeroed(j), SparseArrays.nonzeroinds(p.a))
        I, J, V = SparseArrays.findnz(p.Q)
        diag_live = any(k -> I[k] == J[k] && !zeroed(I[k]), eachindex(I))
        if isfinite(r.lo) && diag_live
            # Candidate voltage lower-bound row.
            vars = Int[]
            for (i, j) in zip(I, J)
                (zeroed(i) || zeroed(j)) || push!(vars, i, j)
            end
            push!(get!(() -> _QcqpRow[], ge_rows, sort!(unique!(vars))), r)
        end
        (diag_live || linear_live) && continue
        edges = [(i, j) for (i, j, v) in zip(I, J, V) if i != j]
        isempty(edges) && continue
        g = get!(groups, collect(zip(I, J, V))) do
            push!(gedges, (edges, [v for (i, j, v) in zip(I, J, V) if i != j]))
            push!(grange, (-Inf, Inf))
            length(gedges)
        end
        # lo − constant and hi − constant, rounded outward (exact when the
        # stored constant is zero, the usual case).
        c = p.constant
        lq = !isfinite(r.lo) ? -Inf : c == 0 ? r.lo : _float_down(Rq(r.lo) - Rq(c))
        hq = !isfinite(r.hi) ? Inf : c == 0 ? r.hi : _float_up(Rq(r.hi) - Rq(c))
        grange[g] = (max(grange[g][1], lq), min(grange[g][2], hq))
    end

    # A floor q(v) + aᵀx + c ≥ lo with a live linear part (an allowance) still
    # bounds q from below on the box: q(v) ≥ lo − c − max_box(aᵀx), evaluated
    # exactly; `nothing` while a variable of aᵀx is unboxed. Returns the live
    # quadratic form and its lower bound.
    function floor_row(r)
        p = r.poly
        shift = zero(Rq)
        for (j, a) in zip(SparseArrays.nonzeroinds(p.a), SparseArrays.nonzeros(p.a))
            zeroed0(j) && continue
            (isfinite(lo0[j]) && isfinite(hi0[j])) || return nothing
            shift += a > 0 ? Rq(a) * Rq(hi0[j]) : Rq(a) * Rq(lo0[j])
        end
        live = Dict{Tuple{Int,Int},Rq}()
        for (i, j, v) in zip(SparseArrays.findnz(p.Q)...)
            (zeroed0(i) || zeroed0(j)) && continue
            live[(i, j)] = get(live, (i, j), Rq(0)) + Rq(v)
        end
        return live, Rq(r.lo) - Rq(p.constant) - shift
    end

    bycover = Dict{Tuple{Int,Int},Vector{Int}}()
    for (k, (edges, _)) in enumerate(gedges)
        all(isfinite, grange[k]) || continue
        for cv in _bilinear_covers(edges)
            push!(get!(() -> Int[], bycover, cv), k)
        end
    end

    changed = false
    for (cv, keys_) in bycover
        c1, c2 = cv
        # Nothing to gain if both are already boxed.
        (isfinite(lo[c1]) && isfinite(hi[c1]) && isfinite(lo[c2]) && isfinite(hi[c2])) && continue
        length(keys_) >= 2 || continue
        forms = Dict(k => (_coefficient_form(gedges[k]..., c1),
                           _coefficient_form(gedges[k]..., c2)) for k in keys_)
        done = false
        for a in 1:length(keys_), b in a+1:length(keys_)
            done && break
            ka, kb = keys_[a], keys_[b]
            f1, f2 = forms[ka]
            h1, h2 = forms[kb]
            ok = any(s -> _form_equal(f2, h1, s) && _form_equal(f1, h2, -s), (1.0, -1.0))
            ok || continue
            bump!(:identity)
            # min(f1² + f2²): from a matching `>=` row, or from the boxes.
            Fmin = exact ? _form_mignitude_sq_exact(f1, lo, hi) + _form_mignitude_sq_exact(f2, lo, hi) :
                   Rq(_form_mignitude_sq(f1, lo, hi)) + Rq(_form_mignitude_sq(f2, lo, hi))
            source = "box"
            l1 = Dict(k => Rq(v) for (k, v) in f1 if !zeroed(k) && v != 0)
            l2 = Dict(k => Rq(v) for (k, v) in f2 if !zeroed(k) && v != 0)
            gvars = sort!(unique!(vcat(collect(keys(l1)), collect(keys(l2)))))
            G = Dict{Tuple{Int,Int},Rq}()
            for (x, i) in enumerate(gvars), j in gvars[x:end]
                v = i == j ? get(l1, i, Rq(0))^2 + get(l2, i, Rq(0))^2 :
                    2 * (get(l1, i, Rq(0)) * get(l1, j, Rq(0)) + get(l2, i, Rq(0)) * get(l2, j, Rq(0)))
                v == 0 || (G[(i, j)] = v)
            end
            for r in get(ge_rows, gvars, _QcqpRow[])
                floored = floor_row(r)
                floored === nothing && continue
                live, rhs = floored
                (isempty(G) || keys(live) != keys(G)) && continue
                k0 = first(keys(G))
                κ = live[k0] / G[k0]
                κ > 0 || continue
                all(k -> live[k] == κ * G[k], keys(G)) || continue
                cand = rhs / κ
                if cand > Fmin
                    Fmin = cand
                    source = r.id
                end
            end
            Fmin > 0 || (bump!(:no_voltage_floor); continue)
            ga, gb = grange[ka], grange[kb]
            S2 = max(Rq(ga[1])^2, Rq(ga[2])^2) + max(Rq(gb[1])^2, Rq(gb[2])^2)
            radius = _sqrt_up(S2 / Fmin)
            src = string("coil(", source, ")")
            changed |= _tighten!(lo, hi, los, his, c1, -radius, radius, src)
            changed |= _tighten!(lo, hi, los, his, c2, -radius, radius, src)
            bump!(:proved)
            done = true
        end
    end
    return changed
end

# ── Magnitude-definition implication ───────────────────────────────────────
#
# A monitored voltage magnitude is an auxiliary variable u defined by one
# equality row c·u² + G(x) + k = b, in which u occurs in no other monomial and
# the row has no live linear part (the engine's `u² == dvr² + dvi²`). Then
#     u² = (b − k)/c + H(x)/|c|,   H = −sign(c)·G,
# so every feasible point has u² ≤ (b − k)/c + (max H)/|c|. The maximum of H
# comes from a `<=` row whose stored live form is exactly κ·H (κ > 0, exact
# rational comparison; the bus magnitude caps vpn_max, v_max), or, when H is
# proved a nonnegative sum of squares Σ d_k (L_kᵀx)², from the boxes of the
# forms L_k. Hence |u| ≤ √(…), rounded up exactly. Variables boxed to [0, 0]
# (grounded terminals) are dropped from every form before the comparison.
# Everything is evaluated in rational arithmetic, so the same rule serves the
# estimate and the verified box.

function _live_quadratic_form(p::_QcqpPoly, zeroed)
    Rq = Rational{BigInt}
    live = Dict{Tuple{Int,Int},Rq}()
    I, J, V = SparseArrays.findnz(p.Q)
    for (i, j, v) in zip(I, J, V)
        (zeroed(i) || zeroed(j)) && continue
        s = get(live, (i, j), Rq(0)) + Rq(v)
        iszero(s) ? delete!(live, (i, j)) : (live[(i, j)] = s)
    end
    return live
end

_form_variables(form) =
    sort!(unique!(vcat([k[1] for k in keys(form)], [k[2] for k in keys(form)])))

function _magnitude_boxes!(lo, hi, los, his, snap::_QcqpSnapshot, stats)
    Rq = Rational{BigInt}
    zeroed(j) = lo[j] == 0.0 && hi[j] == 0.0
    bump!(k) = (stats[k] = get(stats, k, 0) + 1)
    live_linear(p) = any(j -> !zeroed(j), SparseArrays.nonzeroinds(p.a))

    # Cheap screen before any rational arithmetic: a defining row needs an
    # unboxed variable that occurs only as a square (bilinear rows have none).
    function screened(r)
        (r.kind == :quadratic && r.lo == r.hi && isfinite(r.lo)) || return false
        live_linear(r.poly) && return false
        I, J, _ = SparseArrays.findnz(r.poly.Q)
        return any(k -> I[k] == J[k] && !(isfinite(lo[I[k]]) && isfinite(hi[I[k]])) &&
                        !any(m -> I[m] != J[m] && (I[m] == I[k] || J[m] == I[k]), eachindex(I)),
                   eachindex(I))
    end
    candidates = filter(screened, snap.rows)
    isempty(candidates) && return false

    # Upper-bounded quadratic rows without a live linear part, by variable set.
    caps = Dict{Vector{Int},Vector{Tuple{Dict{Tuple{Int,Int},Rq},Rq,String}}}()
    for r in snap.rows
        (r.kind == :quadratic && isfinite(r.hi) && !live_linear(r.poly)) || continue
        live = _live_quadratic_form(r.poly, zeroed)
        isempty(live) && continue
        push!(get!(caps, _form_variables(live),
                   Tuple{Dict{Tuple{Int,Int},Rq},Rq,String}[]),
              (live, Rq(r.hi) - Rq(r.poly.constant), r.id))
    end

    changed = false
    for r in candidates
        form = _live_quadratic_form(r.poly, zeroed)
        crossed = Set{Int}()
        for (i, j) in keys(form)
            i == j || (push!(crossed, i); push!(crossed, j))
        end
        for ((i, j), c) in form
            (i == j && !(i in crossed)) || continue
            u = i
            (isfinite(lo[u]) && isfinite(hi[u])) && continue
            σ = sign(c)
            H = Dict(k => -σ * v for (k, v) in form if k != (u, u))
            rhs0 = (Rq(r.lo) - Rq(r.poly.constant)) / c
            Hmax = isempty(H) ? Rq(0) : nothing
            source = isempty(H) ? r.id : ""
            if !isempty(H)
                vars = _form_variables(H)
                for (live, rhs, rid) in get(caps, vars, ())
                    keys(live) == keys(H) || continue
                    k0 = first(keys(H))
                    κ = live[k0] / H[k0]
                    (κ > 0 && all(k -> live[k] == κ * H[k], keys(H))) || continue
                    cand = rhs / κ
                    if Hmax === nothing || cand < Hmax
                        Hmax, source = cand, rid
                    end
                end
                if length(vars) <= 12
                    q = _QTriplets([k[1] for k in keys(H)], [k[2] for k in keys(H)],
                                   Float64[_float_down(v) for v in values(H)], length(lo))
                    # H's entries are negated stored coefficients: exact Float64.
                    ds, Ls = all(_exactly_float, values(H)) ? _exact_sos(q, vars) :
                             (nothing, :inexact_form)
                    if ds !== nothing && all(j -> isfinite(lo[j]) && isfinite(hi[j]), vars)
                        cand = Rq(0)
                        for (d, L) in zip(ds, Ls)
                            l = Rq(0); h = Rq(0)
                            for (x, j) in enumerate(vars)
                                a = L[x]
                                iszero(a) && continue
                                u1, u2 = a * Rq(lo[j]), a * Rq(hi[j])
                                l += min(u1, u2); h += max(u1, u2)
                            end
                            cand += d * max(l^2, h^2)
                        end
                        if Hmax === nothing || cand < Hmax
                            Hmax, source = cand, "box"
                        end
                    end
                end
            end
            Hmax === nothing && (bump!(:unbounded); continue)
            M = rhs0 + Hmax / abs(c)
            M < 0 && (bump!(:empty_row); continue)
            t = _sqrt_up(M)
            isfinite(t) || (bump!(:out_of_range); continue)
            changed |= _tighten!(lo, hi, los, his, u, -t, t,
                                 string("magnitude(", r.id, ";", source, ")"))
            bump!(:proved)
        end
    end
    return changed
end

# Exact interval propagation: the same implication evaluated in rational
# arithmetic from the current Float64 box, each new side rounded outward
# (down for a lower side, up for an upper side). No allowance is needed.
function _propagate_row_exact!(lo, hi, los, his, p)
    Rq = Rational{BigInt}
    idx, coef = p.idx, p.coef
    m = length(idx)
    m == 0 && return false
    tmin = Vector{Union{Nothing,Rq}}(undef, m)
    tmax = Vector{Union{Nothing,Rq}}(undef, m)
    smin = zero(Rq); smax = zero(Rq); nmin = 0; nmax = 0
    for (q, (j, a)) in enumerate(zip(idx, coef))
        aq = Rq(a)
        lj = isfinite(lo[j]) ? aq * Rq(lo[j]) : nothing
        hj = isfinite(hi[j]) ? aq * Rq(hi[j]) : nothing
        u, v = a > 0 ? (lj, hj) : (hj, lj)
        tmin[q], tmax[q] = u, v
        u === nothing ? (nmin += 1) : (smin += u)
        v === nothing ? (nmax += 1) : (smax += v)
    end
    changed = false
    for (q, (j, a)) in enumerate(zip(idx, coef))
        omin = nmin - (tmin[q] === nothing) > 0 ? nothing :
               smin - something(tmin[q], zero(Rq))
        omax = nmax - (tmax[q] === nothing) > 0 ? nothing :
               smax - something(tmax[q], zero(Rq))
        # a_j x_j ∈ [l − omax, h − omin]
        tl = (p.lq === nothing || omax === nothing) ? nothing : p.lq - omax
        th = (p.hq === nothing || omin === nothing) ? nothing : p.hq - omin
        aq = Rq(a)
        xl, xh = a > 0 ? (tl === nothing ? nothing : tl / aq, th === nothing ? nothing : th / aq) :
                         (th === nothing ? nothing : th / aq, tl === nothing ? nothing : tl / aq)
        fl = xl === nothing ? -Inf : _float_down(xl)
        fh = xh === nothing ? Inf : _float_up(xh)
        changed |= _tighten!(lo, hi, los, his, j, fl, fh, p.id)
    end
    return changed
end

# Interval propagation of one row Σ a_k x_k ∈ [l, h] onto each of its
# variables, widened outward by a rounding allowance (γ_{m+3}·S + (m+2)η)/|a_j|
# with S the magnitude sum of the terms involved and η the underflow unit.
function _propagate_row!(lo, hi, los, his, p, work=(Float64[], Float64[]))
    idx, coef = p.idx, p.coef
    m = length(idx)
    m == 0 && return false
    # Range of each term a_k x_k and the totals over finite terms.
    tmin, tmax = resize!(work[1], m), resize!(work[2], m)
    ninf_min = 0; ninf_max = 0
    smin = 0.0; smax = 0.0; mag = 0.0
    for (q, (j, a)) in enumerate(zip(idx, coef))
        u, v = a > 0 ? (a * lo[j], a * hi[j]) : (a * hi[j], a * lo[j])
        tmin[q], tmax[q] = u, v
        isfinite(u) ? (smin += u; mag += abs(u)) : (ninf_min += 1)
        isfinite(v) ? (smax += v; mag += abs(v)) : (ninf_max += 1)
    end
    changed = false
    γ = (m + 3) * eps()
    for (q, (j, a)) in enumerate(zip(idx, coef))
        # Range of the other terms.
        omin = ninf_min - !isfinite(tmin[q]) > 0 ? -Inf :
               smin - (isfinite(tmin[q]) ? tmin[q] : 0.0)
        omax = ninf_max - !isfinite(tmax[q]) > 0 ? Inf :
               smax - (isfinite(tmax[q]) ? tmax[q] : 0.0)
        # a_j x_j ∈ [l - omax, h - omin]
        tl = p.l - omax
        th = p.h - omin
        # Each product a_k x_k can also lose up to _ETA to underflow, which the
        # relative allowance does not see (η·1.5 rounds to 2η): add it per
        # term before dividing by a_j.
        err = γ * (mag + abs(p.l) * isfinite(p.l) + abs(p.h) * isfinite(p.h)) + p.rhs_err +
              (m + 2) * _ETA
        if a > 0
            xl, xh = tl / a, th / a
        else
            xl, xh = th / a, tl / a
        end
        w = err / abs(a)
        xl = isfinite(xl) ? prevfloat(xl - w - eps() * abs(xl)) : xl
        xh = isfinite(xh) ? nextfloat(xh + w + eps() * abs(xh)) : xh
        changed |= _tighten!(lo, hi, los, his, j, xl, xh, p.id)
    end
    return changed
end

# ── Partition and coverage ─────────────────────────────────────────────────

"""
    _qcqp_partition(snap, box; coverage=false) -> NamedTuple

Affine-equality matrix `A x = b` (scalar affine, vector components, fixings),
and a proposed basic/nonbasic split from a sparse QR (rows scaled to unit
max-norm, unboxed columns ordered first so that they become basic where the
rows allow). Proposal only: the lower-bound proof verifies the block it uses.

With `coverage = true` it also returns `unavoidable_unboxed`, the unboxed
coordinates that no split can make basic (one more sparse QR); otherwise that
field is `nothing`.

Before the split, a free variable that occurs in exactly one row, an affine
equality, and nowhere else (no bound, no other row, not in the objective) is
eliminated together with that row, repeatedly. That row can always be
satisfied by the variable, so dropping both is an exact projection of the
feasible set (earth currents at grounded terminals are the common case).

A basic column whose pivot is below `_GB_SMALL_PIVOT` makes the basic block
close to singular. When the first factorization has one, the columns are
selected again with that value as the rank tolerance, and the second basis is
kept if it has the same rank and leaves no more unboxed columns nonbasic
(`pivot_tolerance` then holds the value). Otherwise the first basis stays and
`small_pivots` lists the columns with their pivots.
"""
function _qcqp_partition(snap::_QcqpSnapshot, box::_QcqpBox; coverage::Bool=false)
    n = length(snap.variables)
    eqs = [r for r in snap.rows if _is_equality(r) && _is_affine(r.poly)]
    boxed = _boxed(box)

    # Occurrence counts over every row and the objective.
    occurs = zeros(Int, n)
    rows_of = [Int[] for _ in 1:n]
    eqpos = Dict{String,Int}(r.id => k for (k, r) in enumerate(eqs))
    for r in snap.rows
        vs = _poly_vars(r.poly)
        k = get(eqpos, r.id, 0)
        for j in vs
            occurs[j] += 1
            k > 0 && push!(rows_of[j], k)
        end
    end
    if snap.objective !== nothing
        for j in _poly_vars(snap.objective)
            occurs[j] += 1
        end
    end
    dropped = falses(length(eqs))
    eliminated = Int[]
    queue = [j for j in 1:n if !boxed[j] && occurs[j] == 1 && length(rows_of[j]) == 1]
    while !isempty(queue)
        j = pop!(queue)
        (occurs[j] == 1 && length(rows_of[j]) == 1) || continue
        k = only(rows_of[j])
        dropped[k] && continue
        dropped[k] = true
        push!(eliminated, j)
        for i in _poly_vars(eqs[k].poly)
            occurs[i] -= 1
            filter!(!=(k), rows_of[i])
            i != j && !boxed[i] && occurs[i] == 1 && length(rows_of[i]) == 1 &&
                push!(queue, i)
        end
    end
    sort!(eliminated)
    kept = [r for (k, r) in enumerate(eqs) if !dropped[k]]

    I, J, V = Int[], Int[], Float64[]
    b = Float64[]
    for (i, r) in enumerate(kept)
        for (j, a) in zip(SparseArrays.nonzeroinds(r.poly.a), SparseArrays.nonzeros(r.poly.a))
            push!(I, i); push!(J, j); push!(V, a)
        end
        push!(b, r.lo - r.poly.constant)
    end
    A = SparseArrays.sparse(I, J, V, length(kept), n)
    active = setdiff(1:n, eliminated)
    pivot_tol = nothing          # SPQR's default rank tolerance unless raised below
    qrs = Dict{String,Any}[]     # each factorization: ordering, tolerance, rank, seconds
    function basic_columns(As, order, ordering; tol=nothing)
        t = time()
        out = _qr_basic_columns(As, order, ordering; tol=tol)
        push!(qrs, Dict{String,Any}(
            "ordering" => ordering == SparseArrays.SPQR.ORDERING_FIXED ? "grouped" : "default",
            "tolerance" => tol, "rank" => out[1], "seconds" => time() - t))
        return out
    end
    order = vcat(filter(j -> !boxed[j], active), filter(j -> boxed[j], active))
    if size(A, 1) == 0
        basic = Int[]
        pivots = Float64[]
        nonbasic = copy(active)
        rk = 0
    else
        scale = 1 ./ _row_maxabs(A)
        As = SparseArrays.spdiagm(0 => scale) * A[:, order]
        # A fill-reducing ordering first (cheap at feeder scale); if it leaves
        # an unboxed column nonbasic, retry in an order that puts the unboxed
        # columns first and is fill-reducing within each group (`grouped`,
        # formed once; the order of the columns themselves gives a fill that
        # can make the factorization take hours on a large model).
        rk, basic, pivots = basic_columns(As, order, SparseArrays.SPQR.ORDERING_DEFAULT)
        grouped = nothing
        function grouped_columns(; tol=nothing)
            if grouped === nothing
                nunboxed = count(j -> !boxed[j], order)
                g = _gb_grouped_column_order(As, nunboxed)
                grouped = (As[:, g], order[g])
            end
            return basic_columns(grouped..., SparseArrays.SPQR.ORDERING_FIXED; tol=tol)
        end
        if any(j -> !boxed[j], setdiff(active, basic))
            rk, basic, pivots = grouped_columns()
        end
        # A basis with a small pivot is close to singular. Factorize again
        # with those pivots treated as zero, so that a later column takes the
        # row instead, and keep that basis when it loses nothing: the same
        # rank, and no more unboxed columns left nonbasic.
        if any(<(_GB_SMALL_PIVOT), pivots)
            unboxed_out(cols) = count(j -> !boxed[j], setdiff(active, cols))
            for ordering in (:default, :grouped)
                rk2, basic2, pivots2 = ordering === :default ?
                    basic_columns(As, order, SparseArrays.SPQR.ORDERING_DEFAULT; tol=_GB_SMALL_PIVOT) :
                    grouped_columns(; tol=_GB_SMALL_PIVOT)
                if rk2 == rk && unboxed_out(basic2) <= unboxed_out(basic)
                    basic, pivots, pivot_tol = basic2, pivots2, _GB_SMALL_PIVOT
                    break
                end
            end
        end
        nonbasic = sort(setdiff(active, basic))
    end
    small = sort!([(pivot=p, column=j) for (j, p) in zip(basic, pivots) if p < _GB_SMALL_PIVOT];
                  by=t -> t.pivot)
    unboxed = filter(j -> !boxed[j], active)
    # Unboxed coordinates that no partition can make basic: the rank
    # deficiency of the unboxed columns. A diagnostic of the coverage report
    # only, and a sparse QR of its own, so the bound does not compute it.
    unboxed_rank = !coverage ? nothing :
        isempty(unboxed) || size(A, 1) == 0 ? 0 :
        _gb_one_blas_thread(() -> LinearAlgebra.rank(LinearAlgebra.qr(A[:, unboxed])))
    x0 = snap.primal
    Rw = if all(boxed[nonbasic])
        x0 === nothing ? nothing :
            sqrt(sum((max(abs(box.lo[j] - x0[j]), abs(box.hi[j] - x0[j]))^2
                      for j in nonbasic); init=0.0))
    else
        Inf
    end
    return (A=A, b=b, rows=[r.id for r in kept], rank=rk,
            nullity=length(active) - rk, active=active,
            basic=basic, nonbasic=nonbasic, small_pivots=small, pivot_tolerance=pivot_tol,
            factorizations=qrs,
            eliminated=eliminated,
            eliminated_rows=[r.id for (k, r) in enumerate(eqs) if dropped[k]],
            unboxed_nonbasic=[j for j in nonbasic if !boxed[j]],
            unavoidable_unboxed=unboxed_rank === nothing ? nothing :
                                length(unboxed) - unboxed_rank,
            radius=Rw)
end

# Largest |entry| of each row of a CSC matrix in one pass over its nonzeros
# (`A[i, :]` costs O(nnz) per row on CSC storage); 1.0 for an empty row.
function _row_maxabs(A::SparseArrays.SparseMatrixCSC)
    m = zeros(size(A, 1))
    rows = SparseArrays.rowvals(A)
    vals = SparseArrays.nonzeros(A)
    for k in eachindex(vals)
        m[rows[k]] = max(m[rows[k]], abs(vals[k]))
    end
    m[m .== 0] .= 1.0
    return m
end

"""
A pivot of the partition's sparse QR below this value marks its column as
unfit for the basis: the partition factorizes again with this value as the
rank tolerance, and reports the columns (`small_pivots`) where it has to keep
them. The rows are scaled to unit max-norm first, so a
pivot is relative to the largest coefficient of its row: below 1e-6 the
column is independent of the columns before it only through coefficients six
orders smaller than that. SPQR's own rank tolerance is far lower (about
20·(m + n)·eps times the largest column norm), so such a column still counts
toward the rank and becomes basic, although the basic block it gives is
singular to working precision. On the two 3,410-bus MV/LV models where this
was measured, 1e-6 separates two groups: pivots of 1e-10 to 1e-8 on columns
tied to the rest only through line-charging terms, and a smallest pivot of
about 1e-2 once those columns are left out of the basis.
"""
const _GB_SMALL_PIVOT = 1e-6

# Column order for a sparse QR of `As` that keeps its first `nfirst` columns
# ahead of the rest and orders each of the two groups to reduce fill: the
# constrained COLAMD of SuiteSparse (CCOLAMD, through CHOLMOD) on the rows of
# Asᵀ, i.e. on AsᵀAs. The QR then runs with the order fixed. Falls back to
# the columns' own order if CHOLMOD reports a failure.
function _gb_grouped_column_order(As::SparseArrays.SparseMatrixCSC, nfirst::Int)
    n = size(As, 2)
    (n == 0 || size(As, 1) == 0) && return collect(1:n)
    At = SparseArrays.CHOLMOD.Sparse(SparseArrays.sparse(As'))
    cmember = [j <= nfirst ? 0 : 1 for j in 1:n]
    perm = Vector{Int}(undef, n)
    ok = SparseArrays.LibSuiteSparse.cholmod_l_ccolamd(At, C_NULL, 0, cmember, perm,
                                                        SparseArrays.CHOLMOD.getcommon(Int))
    ok == 1 || return collect(1:n)
    perm .+= 1
    # CCOLAMD keeps the constraint sets in order; checked, since the QR's
    # preference for the first group depends on it.
    (isperm(perm) && all(q -> perm[q] <= nfirst, 1:nfirst)) || return collect(1:n)
    return perm
end

# Runs `f` with BLAS on one thread and restores the previous thread count,
# also when `f` throws. The sparse QR (SPQR) calls BLAS on many small frontal
# matrices. With threaded OpenBLAS the fixed-order factorization of a
# 53,902 × 57,386 block did not finish in hours in a process that had solved
# the OPF before, and took 77 s on one thread (issue #730). The thread count
# is a process-wide setting: BLAS calls of other tasks run on one thread
# while `f` runs.
function _gb_one_blas_thread(f)
    n = LinearAlgebra.BLAS.get_num_threads()
    n == 1 && return f()
    LinearAlgebra.BLAS.set_num_threads(1)
    try
        return f()
    finally
        LinearAlgebra.BLAS.set_num_threads(n)
    end
end

# Basic columns of a sparse QR. SPQR keeps rank-deficient columns in place and
# returns a "squeezed" staircase R: the basic columns are the leading entries
# of its first `rank` rows, mapped through the column permutation. Returned
# sorted, with the magnitude of each one's pivot (its leading entry of R).
# `tol` replaces SPQR's rank tolerance: a column whose remaining 2-norm is at
# most `tol` is treated as dependent on the columns before it.
function _qr_basic_columns(As, order, ordering; tol=nothing)
    F = _gb_one_blas_thread() do
        tol === nothing ? LinearAlgebra.qr(As; ordering=ordering) :
                          LinearAlgebra.qr(As; ordering=ordering, tol=tol)
    end
    rk = LinearAlgebra.rank(F)
    perm = isempty(F.pcol) ? order : order[F.pcol]
    Rt = SparseArrays.sparse(F.R')
    lead = [minimum(SparseArrays.rowvals(Rt)[SparseArrays.nzrange(Rt, k)]) for k in 1:rk]
    pivots = [abs(Rt[lead[k], k]) for k in 1:rk]
    p = sortperm(perm[lead])
    return rk, perm[lead][p], pivots[p]
end

# Independent rows of `A[:, J]`, from a sparse QR of its transpose after row
# and column equilibration (unscaled KCL rows with large coefficients fool
# the rank decision). Returns the numerical rank and that many row indices,
# sorted. A proposal: the caller verifies the block it builds from them.
function _gb_independent_rows(A, J)
    AJ = A[:, J]
    rs = 1 ./ _row_maxabs(AJ)
    AJ = SparseArrays.spdiagm(0 => rs) * AJ
    cs = [let v = AJ[:, q].nzval; isempty(v) ? 1.0 : 1 / maximum(abs, v) end
          for q in 1:size(AJ, 2)]
    AJt = SparseArrays.sparse((AJ * SparseArrays.spdiagm(0 => cs))')
    # Fill-reducing ordering; no preference needed.
    Fr = _gb_one_blas_thread(() -> LinearAlgebra.qr(AJt))
    rk = LinearAlgebra.rank(Fr)
    Rt = SparseArrays.sparse(Fr.R')
    perm = isempty(Fr.pcol) ? collect(1:size(AJt, 2)) : Fr.pcol
    lead = [minimum(SparseArrays.rowvals(Rt)[SparseArrays.nzrange(Rt, q)]) for q in 1:rk]
    return rk, sort(perm[lead])
end

function _poly_vars(p::_QcqpPoly)
    I, J, _ = SparseArrays.findnz(p.Q)
    return unique!(vcat(SparseArrays.nonzeroinds(p.a), I, J))
end

"""
    _qcqp_coverage(snap; box=_qcqp_box(snap)) -> Dict{String,Any}

Deterministic summary of explicit and derived box coverage, the proposed
partition and what remains unboxed, by variable family.
"""
function _qcqp_coverage(snap::_QcqpSnapshot; box::_QcqpBox=_qcqp_box(snap))
    part = _qcqp_partition(snap, box; coverage=true)
    boxed = _boxed(box)
    count_by(f, js) = (d = Dict{String,Int}();
        for j in js; k = string(f[j]); d[k] = get(d, k, 0) + 1; end; d)
    rows_by_kind = Dict{String,Int}()
    for r in snap.rows
        k = string(r.kind, _is_equality(r) ? "_eq" :
                   (isfinite(r.lo) && isfinite(r.hi) ? "_interval" :
                    (isfinite(r.hi) ? "_le" : "_ge")))
        rows_by_kind[k] = get(rows_by_kind, k, 0) + 1
    end
    refusal_counts = Dict{String,Int}()
    for x in snap.refusals
        refusal_counts[string(x.reason)] = get(refusal_counts, string(x.reason), 0) + 1
    end
    n = length(snap.variables)
    return Dict{String,Any}(
        "n_variables" => n,
        "rows_by_kind" => rows_by_kind,
        "refusals" => refusal_counts,
        "explicitly_boxed" => count(box.explicit),
        "boxed" => count(boxed),
        "half_boxed" => count(j -> isfinite(box.lo[j]) ⊻ isfinite(box.hi[j]), 1:n),
        "unboxed" => n - count(boxed),
        "unboxed_by_family" => count_by(snap.families, findall(!, boxed)),
        "derived_forms" => length(box.forms),
        "quadratic_box_rows" => Dict(string(k) => v for (k, v) in box.sos),
        "propagation_sweeps" => box.sweeps,
        "equality_rows" => size(part.A, 1),
        "rank" => part.rank,
        "nullity" => part.nullity,
        "eliminated_slacks" => length(part.eliminated),
        "unboxed_nonbasic" => length(part.unboxed_nonbasic),
        "unboxed_nonbasic_by_family" => count_by(snap.families, part.unboxed_nonbasic),
        "unboxed_nonbasic_examples" => [snap.names[j] for j in first(part.unboxed_nonbasic, 10)],
        "unavoidable_unboxed" => part.unavoidable_unboxed,
        "radius" => part.radius === nothing ? nothing :
                    (isfinite(part.radius) ? part.radius : "Inf"),
    )
end

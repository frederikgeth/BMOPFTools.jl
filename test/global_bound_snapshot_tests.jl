# QCQP snapshot and box coverage for the OPF global lower bound (issue #590).
#
# Internal extension code: no public API yet. Expected values are hand-derived
# from the stored JuMP coefficients (monomial convention), from closed-form
# interval arithmetic, or from the case data (voltage caps), never from the
# code under test.

using JuMP, Random
import SHA
using LinearAlgebra: Diagonal
using SparseArrays: nonzeroinds, nonzeros, findnz, spzeros, sparse

const _GBX = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

# The box widening is a few ulps per propagation step (outward rounding
# allowance γ_{m+3}·magnitude): a derived side may sit this far, relatively,
# outside the exact interval, and must never sit inside it.
const GB_BOX_WIDEN_RTOL = 1e-12

# Ipopt's default `bound_relax_factor`: a candidate solved with default options
# may sit this far, relatively, outside a bound (and so outside a box side).
const GB_IPOPT_BOUND_RELAX = 1e-8

_gb_row(snap, ref) = only(r for r in snap.rows if r.ref == ref)
# Store a raw MOI objective on the backend (JuMP's own setter would first
# convert it to an expression).
function _gb_set_objective!(m, f)
    MOI.set(backend(m), MOI.ObjectiveSense(), MOI.MIN_SENSE)
    MOI.set(backend(m), MOI.ObjectiveFunction{typeof(f)}(), f)
    return m
end
_gb_idx(snap, v) = snap.index[v]
_gb_contains(lo, hi, l, h) = lo <= l && hi >= h
_gb_close_outside(lo, hi, l, h) =
    _gb_contains(lo, hi, l, h) &&
    l - lo <= GB_BOX_WIDEN_RTOL * max(1.0, abs(l)) &&
    hi - h <= GB_BOX_WIDEN_RTOL * max(1.0, abs(h))

@testset "Global bound snapshot: stored coefficients" begin
    m = Model()
    @variable(m, x)
    @variable(m, y)
    # 2x² + 3xy + y + 4 ≤ 10: JuMP moves the constant to the set (≤ 6).
    c = @constraint(m, 2x^2 + 3x * y + y + 4 <= 10)
    @objective(m, Min, x)
    snap = _GBX._qcqp_snapshot(m)
    r = _gb_row(snap, c)
    ix, iy = _gb_idx(snap, x), _gb_idx(snap, y)
    @test r.kind == :quadratic
    @test r.hi == 6.0 && r.lo == -Inf
    @test r.poly.Q[ix, ix] == 2.0                       # monomial x²
    @test r.poly.Q[min(ix, iy), max(ix, iy)] == 3.0     # monomial xy, upper triangle
    @test r.poly.a[iy] == 1.0
    # Hessian: 2·2 on the diagonal, 3 off it.
    H = _GBX._poly_hessian(r.poly)
    @test H[ix, ix] == 4.0 && H[ix, iy] == 3.0 && H[iy, ix] == 3.0 && H[iy, iy] == 0.0
    # 2·1 + 3·1·2 + 2 = 10 at (1, 2), so poly (without the moved constant) is 10.
    @test _GBX._poly_value(r.poly, [ix == 1 ? 1.0 : 2.0, ix == 1 ? 2.0 : 1.0]) == 10.0
    @test isempty(snap.refusals)
    @test snap.primal === nothing && !snap.has_duals
end

@testset "Global bound snapshot: fixings, intervals and vector rows" begin
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @variable(m, z)
    fix(z, 3.0)
    c1 = @constraint(m, -1 <= x + 2y <= 5)
    c2 = @constraint(m, [x - y, x + z - 4] in MOI.Zeros(2))
    c3 = @constraint(m, x * z == 6)   # mixed term with a fixed variable, kept exact
    @objective(m, Min, x)
    snap = _GBX._qcqp_snapshot(m)
    @test isempty(snap.refusals)
    # The fixed variable stays a variable, with its exact equality row.
    fz = only(r for r in snap.rows if r.kind == :variable)
    @test fz.lo == fz.hi == 3.0
    @test only(nonzeroinds(fz.poly.a)) == _gb_idx(snap, z)
    r1 = _gb_row(snap, c1)
    @test (r1.lo, r1.hi) == (-1.0, 5.0)
    vec = [r for r in snap.rows if r.ref == c2]
    @test length(vec) == 2 && [r.component for r in vec] == [1, 2]
    @test all(r -> r.kind == :vector_affine && r.lo == r.hi == 0.0, vec)
    # Vector rows keep their constants in the polynomial: x + z - 4.
    @test vec[2].poly.constant == -4.0
    r3 = _gb_row(snap, c3)
    @test r3.kind == :quadratic && r3.lo == r3.hi == 6.0
    ix, iz = _gb_idx(snap, x), _gb_idx(snap, z)
    @test r3.poly.Q[min(ix, iz), max(ix, iz)] == 1.0
end

@testset "Global bound snapshot: refusals at intake" begin
    m = Model()
    @variable(m, x, Int)
    @variable(m, p in Parameter(2.0))
    @constraint(m, sin(x) <= 0.5)
    @objective(m, Max, x)
    snap = _GBX._qcqp_snapshot(m)
    reasons = Set(r.reason for r in snap.refusals)
    @test :integer_variable in reasons
    @test :parameter in reasons
    @test :nonlinear in reasons
    @test :maximization in reasons
    @test snap.objective === nothing

    m2 = Model()
    @variable(m2, x)
    @objective(m2, Min, x^3)
    @test :unsupported_objective in Set(r.reason for r in _GBX._qcqp_snapshot(m2).refusals)

    # JuMP itself rejects non-finite coefficients when building expressions,
    # so one is stored through the backend.
    m3 = Model()
    @variable(m3, x)
    _gb_set_objective!(m3, MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(Inf, index(x))], 0.0))
    snap3 = _GBX._qcqp_snapshot(m3)
    @test snap3.objective === nothing
    @test :nonfinite_coefficient in Set(r.reason for r in snap3.refusals)
end

@testset "Global bound snapshot: stored coefficients are read exactly (review)" begin
    # Expected values are hand-derived exact sums. The backend keeps repeated
    # terms as stored; converting to a JuMP expression would add them in
    # Float64: −2⁵³ − 1 + 2⁵³ is exactly −1, and Float64 addition gives 0.
    big = 2.0^53
    T = MOI.ScalarAffineTerm
    m = Model()
    @variable(m, x == 1)
    @variable(m, 0 <= y <= 1)
    xi, yi = index(x), index(y)
    # A stored zero coefficient on y is dropped: it contributes nothing.
    _gb_set_objective!(m, MOI.ScalarAffineFunction(T.([-big, -1.0, big, 0.0], [xi, xi, xi, yi]), 0.0))
    snap = _GBX._qcqp_snapshot(m)
    @test isempty(snap.refusals)
    ix = _gb_idx(snap, x)
    @test nonzeroinds(snap.objective.a) == [ix] && nonzeros(snap.objective.a) == [-1.0]
    # The objective at the only feasible x, in exact rationals: −1.
    @test _GBX._exact_poly_value(snap.objective, [1.0, 0.0]) == -1

    # A repeated term whose exact sum is not a Float64 (1 + 2⁻⁶⁰) is refused,
    # never rounded.
    m = Model()
    @variable(m, x)
    _gb_set_objective!(m, MOI.ScalarAffineFunction(T.([1.0, 2.0^-60], [index(x), index(x)]), 0.0))
    snap = _GBX._qcqp_snapshot(m)
    @test snap.objective === nothing
    @test :inexact_coefficient in Set(r.reason for r in snap.refusals)

    # MOI stores twice the coefficient of x² on the diagonal. Halving is exact
    # except for an odd subnormal: half the smallest subnormal is not a Float64.
    tiny = nextfloat(0.0)
    quad(c) = (mq = Model(); @variable(mq, z); zi = index(z);
        _gb_set_objective!(mq, MOI.ScalarQuadraticFunction(
            [MOI.ScalarQuadraticTerm(c, zi, zi)], T{Float64}[], 0.0));
        _GBX._qcqp_snapshot(mq))
    @test quad(3.0).objective.Q[1, 1] == 1.5
    @test quad(2tiny).objective.Q[1, 1] == tiny
    lost = quad(tiny)
    @test lost.objective === nothing
    @test :inexact_coefficient in Set(r.reason for r in lost.refusals)

    # Constraint rows: the backend combines the repeated terms of a constraint
    # function when it stores it, so the stored row is already canonical, but
    # it keeps the diagonal coefficient as given. The same halving rule holds.
    row(c) = (mr = Model(); @variable(mr, z); zi = index(z);
        MOI.add_constraint(backend(mr), MOI.ScalarQuadraticFunction(
            [MOI.ScalarQuadraticTerm(c, zi, zi)], T{Float64}[], 0.0), MOI.LessThan(1.0));
        @objective(mr, Min, z);
        _GBX._qcqp_snapshot(mr))
    @test only(r for r in row(3.0).rows if r.kind == :quadratic).poly.Q[1, 1] == 1.5
    lost = row(tiny)
    @test !any(r -> r.kind == :quadratic, lost.rows)
    @test :inexact_coefficient in Set(r.reason for r in lost.refusals)
end

@testset "Global bound snapshot: hashed byte stream" begin
    # The documented stream, written out by hand: min 2x + 3x² subject to
    # x + y ≤ 4 and x ≥ −1.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    lim = @constraint(m, x + y <= 4)
    flo = @constraint(m, 1.0 * x >= -1)
    @objective(m, Min, 2x + 3x^2)
    snap = _GBX._qcqp_snapshot(m; identities=Dict{Any,String}(lim => "limit", flo => "floor"))
    io = IOBuffer()
    int(v) = write(io, htol(Int64(v)))
    flt(v) = write(io, htol(reinterpret(UInt64, Float64(v))))
    str(t) = (int(ncodeunits(t)); write(io, t))
    str("bmopf-qcqp-hash-v2"); int(2); int(2)
    write(io, 'O'); write(io, 'P'); flt(0); int(1); int(1); flt(2); int(1); int(1); int(1); flt(3)
    for r in snap.rows
        write(io, 'R'); str(r.id); str("affine"); int(0)
        n, lo, hi = r.id == "limit" ? (2, -Inf, 4) : (1, -1, Inf)
        flt(lo); flt(hi); write(io, 'P'); flt(0); int(n)
        for i in 1:n; int(i); flt(1); end
        int(0)
    end
    int(0)
    @test sort([r.id for r in snap.rows]) == ["floor", "limit"]
    @test snap.provenance["coefficient_hash"] == bytes2hex(SHA.sha256(take!(io)))
end

@testset "Global bound snapshot: terms that occur once and repeated terms agree" begin
    # The same polynomial with each term stored once, out of order, and with one
    # term split in two parts that add up exactly.
    halved(k) = k[1] == k[2]
    once = _GBX._combine_terms([(2, 3), (1, 1), (1, 2), (2, 2)], [5.0, 4.0, 0.0, -6.0], halved)
    split = _GBX._combine_terms([(2, 3), (1, 1), (2, 3), (1, 2), (2, 2)],
                                [2.0, 4.0, 3.0, 0.0, -6.0], halved)
    @test once == split == ([(1, 1), (2, 2), (2, 3)], [2.0, -3.0, 5.0])
    @test _GBX._combine_terms([1, 2], [1.0, NaN], _ -> false) == :nonfinite
    # Half the smallest subnormal is not a Float64.
    tiny = nextfloat(0.0)
    @test _GBX._combine_terms([(1, 1)], [tiny], halved) == :inexact
    @test _GBX._combine_terms([(1, 2)], [tiny], halved) == ([(1, 2)], [tiny])
end

@testset "Global bound box: rows of one form with different variables and limits" begin
    # Rows with the same coefficients share one exact decomposition; each keeps
    # its own variables and limit. x² + 4y² ≤ L gives |x| ≤ √L and |y| ≤ √L/2.
    m = Model()
    @variable(m, v[1:7])
    @constraint(m, v[1]^2 + 4v[2]^2 <= 4)
    @constraint(m, v[3]^2 + 4v[4]^2 <= 16)
    @constraint(m, v[3]^2 + 4v[4]^2 <= 36)
    @constraint(m, 4v[5]^2 + v[6]^2 - 1 <= 0)
    @constraint(m, v[7]^2 <= -1)
    @objective(m, Min, sum(v))
    box = _GBX._qcqp_box(_GBX._qcqp_snapshot(m))
    @test box.hi[1:6] == [2, 1, 4, 2, 0.5, 1]
    @test box.lo[1:6] == -box.hi[1:6]
    @test box.hi[7] == Inf
    @test box.sos[:proved] == 4 && box.sos[:empty_row] == 1
end

@testset "Global bound snapshot: deterministic hash" begin
    function build(coef)
        m = Model()
        @variable(m, x)
        @variable(m, y)
        @constraint(m, x^2 + coef * x * y <= 1)
        @objective(m, Min, x + y)
        m
    end
    h(m) = _GBX._qcqp_snapshot(m).provenance["coefficient_hash"]
    @test h(build(0.5)) == h(build(0.5))
    @test h(build(0.5)) != h(build(nextfloat(0.5)))
end

@testset "Global bound box: exact quadratic-form implications" begin
    # x² + y² ≤ 4 implies |x|, |y| ≤ 2.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @constraint(m, x^2 + y^2 <= 4)
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    for v in (x, y)
        j = _gb_idx(snap, v)
        @test _gb_close_outside(box.lo[j], box.hi[j], -2.0, 2.0)
    end
    @test box.sos[:proved] == 1

    # (x - y)² + z² ≤ 1 with y ∈ [0, 1]: the form x - y is bounded by 1, so
    # x ∈ [-1, 2]; z ∈ [-1, 1].
    m = Model()
    @variable(m, x)
    @variable(m, 0 <= y <= 1)
    @variable(m, z)
    @constraint(m, (x - y)^2 + z^2 <= 1)
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    jx, jz = _gb_idx(snap, x), _gb_idx(snap, z)
    @test length(box.forms) == 1
    @test _gb_close_outside(box.lo[jx], box.hi[jx], -1.0, 2.0)
    @test _gb_close_outside(box.lo[jz], box.hi[jz], -1.0, 1.0)

    # An indefinite form implies nothing.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @constraint(m, x * y <= 1)
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    @test all(isinf, box.lo) && all(isinf, box.hi)
    @test box.sos[:not_psd] == 1
end

@testset "Global bound box: quadratic rows with a linear part" begin
    # x² + y² ≤ 1 + t is a limit with an allowance t. On t ∈ [tlo, thi] the
    # form is at most 1 + thi, so |x|, |y| ≤ √(1 + thi); the row is used once
    # t is boxed, including a box t only gets from propagation.
    function allowance(; t_box=(0.0, 3.0), t_from_row=false, rhs=1.0)
        m = Model()
        @variable(m, x)
        @variable(m, y)
        @variable(m, t)
        if t_from_row
            @variable(m, 0 <= s <= 3)
            @constraint(m, t == s)          # t is boxed only by propagation
        elseif t_box !== nothing
            set_lower_bound(t, t_box[1]); set_upper_bound(t, t_box[2])
        end
        @constraint(m, x^2 + y^2 - t <= rhs)
        return m, x, y, t
    end
    for t_from_row in (false, true)
        m, x, y, _ = allowance(; t_from_row)
        snap = _GBX._qcqp_snapshot(m)
        for exact in (false, true)
            box = _GBX._qcqp_box(snap; exact)
            for v in (x, y)
                j = _gb_idx(snap, v)
                @test _gb_close_outside(box.lo[j], box.hi[j], -2.0, 2.0)
            end
            @test box.sos[:linear_terms_proved] == 1
            @test !haskey(box.sos, :linear_terms_unboxed)
        end
    end
    # A negative allowance tightens: t ∈ [−3/4, −1/2] gives x² + y² ≤ 1/2.
    m, x, _, _ = allowance(; t_box=(-0.75, -0.5))
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    @test _gb_close_outside(box.lo[_gb_idx(snap, x)], box.hi[_gb_idx(snap, x)],
                            -sqrt(0.5), sqrt(0.5))
    # Boundary: a right-hand side of exactly zero on the box fixes x and y
    # at zero.
    m, x, y, _ = allowance(; t_box=(-1.0, -1.0))
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap; exact=true)
    for v in (x, y)
        @test box.lo[_gb_idx(snap, v)] == 0 && box.hi[_gb_idx(snap, v)] == 0
    end
    # Negative: an unboxed allowance bounds nothing.
    m, x, y, _ = allowance(; t_box=nothing)
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    @test isinf(box.hi[_gb_idx(snap, x)]) && isinf(box.hi[_gb_idx(snap, y)])
    @test box.sos[:linear_terms_unboxed] == 1
    # A right-hand side negative everywhere on the box proves nothing (the
    # row is infeasible there; the box does not claim it).
    m, x, _, _ = allowance(; t_box=(-3.0, -2.0))
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    @test isinf(box.hi[_gb_idx(snap, x)])
    @test box.sos[:linear_terms_empty_row] == 1
    # A chain of allowances, declared so that each row's linear part is boxed
    # only by the row after it: s ∈ [0, 9] gives t² ≤ 9, then x² + y² ≤ 1 + 3,
    # then z² ≤ 2. Every row is applied, whatever the number of links.
    m = Model()
    @variable(m, x); @variable(m, y); @variable(m, z); @variable(m, t)
    @variable(m, 0 <= s <= 9)
    @constraint(m, z^2 - x <= 0)
    @constraint(m, x^2 + y^2 - t <= 1)
    @constraint(m, t^2 - s <= 0)
    snap = _GBX._qcqp_snapshot(m)
    for exact in (false, true)
        box = _GBX._qcqp_box(snap; exact)
        @test _gb_close_outside(box.lo[_gb_idx(snap, t)], box.hi[_gb_idx(snap, t)], -3.0, 3.0)
        @test _gb_close_outside(box.lo[_gb_idx(snap, x)], box.hi[_gb_idx(snap, x)], -2.0, 2.0)
        @test _gb_close_outside(box.lo[_gb_idx(snap, z)], box.hi[_gb_idx(snap, z)],
                                -sqrt(2.0), sqrt(2.0))
        @test box.sos[:linear_terms_proved] == 3
        @test !haskey(box.sos, :linear_terms_unboxed)
    end
end

@testset "Global bound box: false-box regression" begin
    # (x + y)² + (x + a·y)² ≤ 1 with a = prevfloat(1.0). JuMP stores the
    # expanded monomials; by hand: x²: 2, xy: 2 + 2a = 4 - 2^-52 rounded to 4
    # in Float64, y²: 1 + a² = 2 - 2^-52 (a² = 1 - 2^-52 + 2^-106 rounds to
    # 1 - 2^-52). The stored form is then indefinite (det = 2(2 - 2^-52) - 4 < 0).
    a = prevfloat(1.0)
    m = Model()
    @variable(m, x)
    @variable(m, y)
    c = @constraint(m, (x + y)^2 + (x + a * y)^2 <= 1)
    snap = _GBX._qcqp_snapshot(m)
    r = _gb_row(snap, c)
    ix, iy = _gb_idx(snap, x), _gb_idx(snap, y)
    @test r.poly.Q[ix, ix] == 2.0
    @test r.poly.Q[min(ix, iy), max(ix, iy)] == 4.0
    @test r.poly.Q[iy, iy] == 2.0 - 2.0^-52
    # The witness x = -y = -2^54 satisfies the STORED row in exact arithmetic
    # while |x + a·y| = 2, so the intended |x + a·y| ≤ 1 is false for it.
    Rq = Rational{BigInt}
    wx, wy = Rq(-big(2)^54), Rq(big(2)^54)
    stored = Rq(r.poly.Q[ix, ix]) * wx^2 +
             Rq(r.poly.Q[min(ix, iy), max(ix, iy)]) * wx * wy +
             Rq(r.poly.Q[iy, iy]) * wy^2
    @test stored == -Rq(big(2)^56)
    @test stored <= Rq(r.hi)
    @test abs(wx + Rq(a) * wy) == 2
    # So no box may be derived from it.
    box = _GBX._qcqp_box(snap)
    @test all(isinf, box.lo) && all(isinf, box.hi)
    @test box.sos[:not_psd] == 1
    @test isempty(box.forms)
end

@testset "Global bound box: affine propagation" begin
    # x + y == 3 with y ∈ [0, 1] gives x ∈ [2, 3]; then 2x - w == 0 gives
    # w ∈ [4, 6].
    m = Model()
    @variable(m, x)
    @variable(m, 0 <= y <= 1)
    @variable(m, w)
    @constraint(m, x + y == 3)
    @constraint(m, 2x - w == 0)
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    jx, jw = _gb_idx(snap, x), _gb_idx(snap, w)
    @test _gb_close_outside(box.lo[jx], box.hi[jx], 2.0, 3.0)
    @test _gb_close_outside(box.lo[jw], box.hi[jw], 4.0, 6.0)
    @test !box.explicit[jx] && box.explicit[_gb_idx(snap, y)]
    @test !isempty(box.lo_source[jw])
end

@testset "Global bound box: underflow cannot exclude a feasible point (review)" begin
    # η is the smallest positive Float64. With x = 3/2 fixed, the row
    # ηx + ηy ≤ η says y ≤ −1/2 exactly, so (3/2, −1/2) is feasible (by hand:
    # 3η/2 − η/2 = η). In Float64, η·(3/2) rounds to 2η: without an absolute
    # underflow allowance the propagation derived y ≤ −1 + 3·2⁻⁵³ and cut the
    # point off.
    η = nextfloat(0.0)
    m = Model()
    @variable(m, x == 1.5)
    @variable(m, -1 <= y <= 1)
    @constraint(m, η * x + η * y <= η)
    @objective(m, Min, -y)
    snap = _GBX._qcqp_snapshot(m)
    iy = _gb_idx(snap, y)
    box = _GBX._qcqp_box(snap)
    @test box.lo[iy] <= -0.5 <= box.hi[iy]
    # The exact propagation gives the row's bound itself.
    @test _GBX._qcqp_box(snap; exact=true).hi[iy] == -0.5
end

@testset "Global bound: outward rounding does not depend on BigFloat precision (review)" begin
    # `Float64(q, RoundDown)` rounds through a BigFloat of the ambient
    # precision; at 24 bits it returns a value above 1/3. The conversions used
    # for every reported side are checked against the rational itself.
    Q = Rational{BigInt}
    third = Q(1, 3)
    for precision in (24, 53, 256)
        setprecision(BigFloat, precision) do
            d, u = _GBX._float_down(third), _GBX._float_up(third)
            @test Q(d) < third < Q(u) && u == nextfloat(d)
            @test _GBX._float_down(-third) == -u
            # Exactly representable values are returned unchanged.
            @test _GBX._float_down(Q(0.1)) == 0.1 == _GBX._float_up(Q(0.1))
            # Range ends: beyond floatmax, and below the smallest subnormal.
            big = 2 * Q(floatmax(Float64))
            @test _GBX._float_down(big) == floatmax(Float64) && _GBX._float_up(big) == Inf
            @test _GBX._float_down(-big) == -Inf
            tiny = Q(nextfloat(0.0)) / 2
            @test _GBX._float_down(tiny) == 0.0 && _GBX._float_up(tiny) == nextfloat(0.0)
            # A box side from exact propagation: 3z = 1 gives z = 1/3, enclosed.
            m = Model()
            @variable(m, -1 <= z <= 1)
            @constraint(m, 3z == 1)
            @objective(m, Min, z)
            snap = _GBX._qcqp_snapshot(m)
            box = _GBX._qcqp_box(snap; exact=true)
            @test Q(box.lo[1]) <= third <= Q(box.hi[1])
            @test box.hi[1] == nextfloat(box.lo[1])
        end
    end
end

@testset "Global bound box: square roots enclose, at any precision and concurrently (review)" begin
    Q = Rational{BigInt}
    # The radius r of a proved bound must satisfy r² ≥ q exactly, and be the
    # smallest such Float64 (the one below it must fail).
    for precision in (24, 42, 256)
        setprecision(BigFloat, precision) do
            for q in (Q(2), Q(1, 3), Q(nextfloat(0.0)) / 3, Q(floatmax(Float64)), Q(10)^300)
                r = _GBX._sqrt_up(q)
                @test Q(r)^2 >= q
                @test Q(prevfloat(r))^2 < q
            end
            @test _GBX._sqrt_up(Q(0)) == 0.0
            @test _GBX._sqrt_up(Q(floatmax(Float64))^3) == Inf     # no finite radius
        end
    end

    # min −x s.t. x² ≤ 2. The Float64 point 1.414213562373095 is feasible (its
    # exact square is below 2), so every box must contain it. Built from many
    # tasks at once under a low ambient precision: on Julia 1.10
    # `setprecision(f, BigFloat, p)` changes a setting shared between tasks, and
    # a box built while another task restored it came out too small. The
    # builders must not read or change that setting.
    m = Model()
    @variable(m, x)
    @constraint(m, x^2 <= 2)
    @objective(m, Min, -x)
    snap = _GBX._qcqp_snapshot(m)
    feasible = 1.414213562373095
    @test Q(feasible)^2 < 2
    before = precision(BigFloat)
    setprecision(BigFloat, 42)
    try
        serial = _GBX._qcqp_box(snap; exact=true).hi[1]
        his = Vector{Float64}(undef, 512)
        @sync for i in eachindex(his)
            Threads.@spawn (his[i] = _GBX._qcqp_box(snap; exact=true).hi[1])
        end
        @test all(h -> Q(h)^2 >= 2, his)
        @test all(>=(feasible), his)
        @test all(==(serial), his)
        @test precision(BigFloat) == 42
    finally
        setprecision(BigFloat, before)
    end
end

@testset "Global bound box: a radius is finite whenever the root is (review)" begin
    Q = Rational{BigInt}
    # The square 2¹²⁰⁰ is beyond the Float64 range; its root 2⁶⁰⁰ is not.
    @test _GBX._sqrt_up(Q(big(2)^1200)) == 2.0^600           # exact power of two
    @test _GBX._sqrt_up(Q(big(2)^2046)) == 2.0^1023
    @test _GBX._sqrt_up(Q(big(2)^2048)) == Inf               # root 2¹⁰²⁴ > floatmax
    @test _GBX._sqrt_up(Q(floatmax(Float64))^2 + 1) == Inf   # just past floatmax

    # 2⁻⁶⁰⁰x² ≤ 2⁶⁰⁰ is x² ≤ 2¹²⁰⁰, so |x| ≤ 2⁶⁰⁰ (by hand). The box used to
    # throw a DivideError on the infinite radius.
    m = Model()
    @variable(m, x)
    @constraint(m, 2.0^-600 * x^2 <= 2.0^600)
    @objective(m, Min, x)
    box = _GBX._qcqp_box(_GBX._qcqp_snapshot(m))
    @test box.lo == [-2.0^600] && box.hi == [2.0^600]        # exact powers of two

    # A root beyond the range bounds nothing and does not throw:
    # 2⁻¹⁰⁰⁰x² ≤ 2¹⁰²⁰ gives |x| ≤ 2¹⁰¹⁰ (finite), while 2⁻¹⁰⁶⁰x² ≤ 2¹⁰⁰⁰
    # gives 2¹⁰³⁰, above floatmax (< 2¹⁰²⁴). Each model has one quadratic
    # row, so the row statistics hold exactly one count.
    for (c, r, bound, outcome) in ((2.0^-1000, 2.0^1020, 2.0^1010, :proved),
                                   (2.0^-1060, 2.0^1000, Inf, :radius_overflow))
        m = Model()
        @variable(m, x)
        @constraint(m, c * x^2 <= r)
        @objective(m, Min, x)
        box = _GBX._qcqp_box(_GBX._qcqp_snapshot(m))
        @test box.lo == [-bound] && box.hi == [bound]
        @test box.sos == Dict(outcome => 1)
    end
end

@testset "Global bound partition: unboxed columns made basic" begin
    # u + v == x with x boxed and u, v free: one of u, v can be basic, the
    # other must stay nonbasic and unboxed, so the radius is infinite.
    m = Model()
    @variable(m, 0 <= x <= 1)
    @variable(m, u)
    @variable(m, v)
    @constraint(m, u + v - x == 0)
    @constraint(m, u * v <= 1)    # u and v also occur here: neither is a free slack
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    part = _GBX._qcqp_partition(snap, box; coverage=true)
    @test part.rank == 1 && part.nullity == 2
    @test part.unavoidable_unboxed == 1
    # The bound does not ask for the diagnostic, and the split is the same.
    fast = _GBX._qcqp_partition(snap, box)
    @test fast.unavoidable_unboxed === nothing
    @test fast.basic == part.basic && fast.nonbasic == part.nonbasic
    @test length(part.unboxed_nonbasic) == 1
    @test _gb_idx(snap, x) in part.nonbasic
    @test part.radius == Inf
end

@testset "Global bound partition: the grouped retry makes an unboxed column basic" begin
    # u − x_i == 0 for i = 1..8 with the x_i boxed and u not: u is in every
    # row, each x_i in one, so the fill-reducing first QR takes the sparse
    # x_i as the basis and leaves u nonbasic. The retry orders u first and
    # each group for fill, and must make u basic at the same rank.
    m = Model()
    @variable(m, 0 <= x[1:8] <= 1)
    @variable(m, u)
    for i in 1:8
        @constraint(m, u - x[i] == 0)
    end
    @constraint(m, u * x[1] <= 1)        # u is no free slack
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    ju = _gb_idx(snap, u)
    box.lo[ju], box.hi[ju] = -Inf, Inf   # keep u unboxed (propagation boxes it)
    part = _GBX._qcqp_partition(snap, box)
    @test [f["ordering"] for f in part.factorizations] == ["default", "grouped"]
    @test part.rank == 8
    @test ju in part.basic
    @test all(f -> f["rank"] == 8 && f["seconds"] >= 0, part.factorizations)

    # The order itself: a permutation that keeps the first group first, also
    # when that group is everything or nothing.
    A = sparse([Float64(i * j % 7 == 0) for i in 1:40, j in 1:60])
    for nfirst in (0, 7, 60)
        p = _GBX._gb_grouped_column_order(A, nfirst)
        @test isperm(p) && length(p) == 60
        @test all(q -> p[q] <= nfirst, 1:nfirst)
    end
    @test _GBX._gb_grouped_column_order(spzeros(0, 5), 2) == 1:5
end

@testset "Global bound snapshot: engine model (radial3_vmax, SI)" begin
    net = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", "radial3_vmax.json"))
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit=false)
    set_silent(opf_model(ctx))
    optimize_opf!(ctx)
    snap = _GBX._qcqp_snapshot(ctx)
    @test isempty(snap.refusals)
    @test snap.has_duals && snap.primal !== nothing
    # The default build is a pure QCQP: no nonlinear rows.
    @test all(r -> r.kind in (:affine, :quadratic, :variable, :vector_affine), snap.rows)
    # Identities are deterministic across rebuilds.
    ctx2 = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit=false)
    enforce_kcl!(ctx2)
    snap2 = _GBX._qcqp_snapshot(ctx2)
    @test [r.id for r in snap.rows] == [r.id for r in snap2.rows]
    @test snap.provenance["coefficient_hash"] == snap2.provenance["coefficient_hash"]

    # Box against the case data: every phase terminal at b2/b3 has a 1030 V
    # phase-to-ground cap, so the derived box is no wider than the disk's
    # bounding interval [-1030, 1030] V (plus its widening). Propagation
    # through the line equations may make it tighter. It must contain the
    # candidate, a feasible point up to the solver's tolerance.
    box = _GBX._qcqp_box(snap)
    vmax = 1030.0
    widen = GB_BOX_WIDEN_RTOL * vmax
    for bus in ("b2", "b3"), part in ("vr", "vi")
        j = findfirst(==("$(part)_$(bus)_1"), snap.names)
        @test j !== nothing
        @test -vmax - widen <= box.lo[j] && box.hi[j] <= vmax + widen
    end
    xs = snap.primal
    @test all(box.lo .- GB_IPOPT_BOUND_RELAX .* max.(1.0, abs.(box.lo)) .<= xs .<=
              box.hi .+ GB_IPOPT_BOUND_RELAX .* max.(1.0, abs.(box.hi)))
    cov = _GBX._qcqp_coverage(snap; box=box)
    @test cov["n_variables"] == length(snap.variables)
    @test cov["boxed"] + cov["unboxed"] == cov["n_variables"]
end

@testset "Global bound box: coil-power implication" begin
    # P = vr·cr + vi·ci ∈ [-1, 1], Q = vi·cr − vr·ci ∈ [-1, 1] and
    # vr² + vi² ≥ 1/4 give |c|² = (P² + Q²)/(vr² + vi²) ≤ 2/(1/4) = 8.
    function coil_model(; qcoef=1.0, floor_form=:matching)
        m = Model()
        @variable(m, -2 <= vr <= 2)
        @variable(m, -2 <= vi <= 2)
        @variable(m, cr)
        @variable(m, ci)
        @constraint(m, -1 <= vr * cr + vi * ci <= 1)
        @constraint(m, -1 <= qcoef * vi * cr - vr * ci <= 1)
        if floor_form == :matching
            @constraint(m, vr^2 + vi^2 >= 0.25)
        else
            @constraint(m, vr^2 + 2vi^2 >= 0.25)   # not proportional to vr² + vi²
        end
        @objective(m, Min, vr)
        return m, cr, ci
    end
    m, cr, ci = coil_model()
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    r8 = sqrt(8.0)
    for v in (cr, ci)
        j = _gb_idx(snap, v)
        @test _gb_close_outside(box.lo[j], box.hi[j], -r8, r8)
        @test startswith(box.hi_source[j], "coil(")
    end
    @test box.sos[:coil_proved] == 1

    # A Q coefficient one ulp off breaks the identity P² + Q² = |V|²|I|²:
    # nothing may be derived.
    m, cr, ci = coil_model(qcoef=nextfloat(1.0))
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    @test isinf(box.hi[_gb_idx(snap, cr)]) && isinf(box.hi[_gb_idx(snap, ci)])
    @test !haskey(box.sos, :coil_proved)

    # A voltage floor on a different form gives no lower bound on vr² + vi²,
    # and the voltage boxes contain zero: no current box.
    m, cr, ci = coil_model(floor_form=:other)
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    @test isinf(box.hi[_gb_idx(snap, cr)])
    @test box.sos[:coil_no_voltage_floor] >= 1
end

@testset "Global bound box: coil-power implication with an allowance on the floor" begin
    # The coil model of the previous set, with its voltage floor relaxed by an
    # allowance: vr² + vi² + t ≥ 1/2 with t ∈ [0, 1/4] still gives
    # vr² + vi² ≥ 1/4, so |c|² ≤ 2/(1/4) = 8. With t unboxed it gives
    # nothing.
    function coil_allowance(t_boxed)
        m = Model()
        @variable(m, -2 <= vr <= 2)
        @variable(m, -2 <= vi <= 2)
        @variable(m, cr)
        @variable(m, ci)
        @variable(m, t)
        t_boxed && (set_lower_bound(t, 0.0); set_upper_bound(t, 0.25))
        @constraint(m, -1 <= vr * cr + vi * ci <= 1)
        @constraint(m, -1 <= vi * cr - vr * ci <= 1)
        @constraint(m, vr^2 + vi^2 + t >= 0.5)
        @objective(m, Min, vr)
        return m, cr, ci
    end
    m, cr, ci = coil_allowance(true)
    snap = _GBX._qcqp_snapshot(m)
    r8 = sqrt(8.0)
    for exact in (false, true)
        box = _GBX._qcqp_box(snap; exact)
        for v in (cr, ci)
            j = _gb_idx(snap, v)
            @test _gb_close_outside(box.lo[j], box.hi[j], -r8, r8)
        end
        @test box.sos[:coil_proved] == 1
    end
    m, cr, _ = coil_allowance(false)
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    @test isinf(box.hi[_gb_idx(snap, cr)])
    @test box.sos[:coil_no_voltage_floor] >= 1
end

@testset "Global bound box: magnitude-definition implication" begin
    # Smallest Float64 whose square is ≥ x, computed independently of the code
    # under test by stepping from a correctly rounded BigFloat root.
    function sqrt_up_ref(x::Rational)
        r = Float64(sqrt(big(x)), RoundUp)
        while Rational{BigInt}(prevfloat(r))^2 >= x
            r = prevfloat(r)
        end
        return r
    end
    magnitude(box, snap, u) = (j = _gb_idx(snap, u); (box.lo[j], box.hi[j], box.hi_source[j]))

    # From the boxes: x ∈ [-3, 4], y ∈ [-1, 2] give u² = x² + y² ≤ 16 + 4.
    m = Model()
    @variable(m, -3 <= x <= 4); @variable(m, -1 <= y <= 2); @variable(m, u >= 0)
    @constraint(m, u^2 == x^2 + y^2)
    @objective(m, Min, x)
    snap = _GBX._qcqp_snapshot(m)
    for exact in (false, true)
        box = _GBX._qcqp_box(snap; exact=exact)
        lo, hi, src = magnitude(box, snap, u)
        @test hi == sqrt_up_ref(20 // 1)
        @test lo == 0.0                              # the explicit bound is tighter
        @test startswith(src, "magnitude(") && endswith(src, ";box)")
        @test box.sos[:magnitude_proved] >= 1
    end

    # From a matching cap row: x, y, z free, (x − z)² + y² ≤ 25 (stored scaled
    # by 2) gives |u| ≤ 5 exactly. A grounded terminal (n fixed to 0) is dropped
    # from both forms before they are compared.
    for scale in (1.0, 2.0)
        m = Model()
        @variable(m, x); @variable(m, y); @variable(m, z); @variable(m, n == 0.0)
        @variable(m, u >= 0)
        @constraint(m, u^2 == (x - z)^2 + y^2 + (x - n)^2 - x^2 + 2 * x * n)
        @constraint(m, scale * ((x - z)^2 + y^2) <= scale * 25)
        @objective(m, Min, x)
        snap = _GBX._qcqp_snapshot(m)
        box = _GBX._qcqp_box(snap)
        lo, hi, src = magnitude(box, snap, u)
        @test hi == 5.0
        @test !endswith(src, ";box)")                # the cap row, not the boxes
    end

    # Rows that do not define a magnitude give nothing.
    m = Model()
    @variable(m, -3 <= x <= 4); @variable(m, -1 <= y <= 2)
    @variable(m, u1 >= 0); @variable(m, u2 >= 0); @variable(m, u3 >= 0)
    @constraint(m, u1^2 == x^2 - y^2)             # remainder not PSD, no cap
    @constraint(m, u2^2 + u2 * x == x^2 + y^2)    # u2 in a cross term
    @constraint(m, u3^2 + x == y^2)               # live linear part
    @objective(m, Min, x)
    snap = _GBX._qcqp_snapshot(m)
    box = _GBX._qcqp_box(snap)
    for v in (u1, u2, u3)
        @test isinf(box.hi[_gb_idx(snap, v)])
    end
    @test box.sos[:magnitude_unbounded] >= 1
end

@testset "Global bound box: IBR monitored magnitudes are boxed (engine)" begin
    # A single-phase PV builds a monitored magnitude only for a quantity that
    # one of its curves reads: none without a control profile, and here one
    # phase-to-ground (Volt-var) and one phase-to-neutral (Volt-watt). The
    # neutral at b2 is perfectly grounded, so the two are the same magnitude
    # and share one variable and one definition row. The phase-to-ground cap
    # of 245 V bounds it by 245 V, and the global bound stays applicable.
    function pv_case(; caps=true, profile=true)
        net = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", "fourwire2_vmax.json"))
        caps || delete!(net["bus"]["b2"], "v_max")
        net["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}(
            "bus" => "b2", "terminal_map" => ["1", "n"], "topology" => "SINGLE_PHASE",
            "prime_mover" => "PV", "s_max" => [5000.0], "p_min" => [0.0],
            "p_max" => [4000.0], "q_min" => [-2000.0], "q_max" => [2000.0], "cost" => [0.0]))
        if profile
            net["control_profile"] = Dict{String,Any}("vvw" => Dict{String,Any}(
                "volt_var" => Dict{String,Any}("voltage_reference" => "PG_PER_PHASE",
                    "breakpoints" => [207.0, 220.0, 240.0, 258.0],
                    "q_limits" => [-0.60, 0.44], "q_unit" => "VA_FRACTION",
                    "q_ref" => "VAR_MAX"),
                "volt_watt" => Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
                    "breakpoints" => [253.0, 260.0], "p_limits" => [1.0, 0.2])))
            net["ibr"]["pv"]["control_profile"] = "vvw"
        end
        return net
    end
    function solve_tight(net; kwargs...)
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit=false, kwargs...)
        for (k, v) in SOLVER_TIGHT
            set_attribute(opf_model(ctx), k, v)
        end
        optimize_opf!(ctx)
        return ctx
    end
    magnitude_key(ref) = opf_ibr_voltage_magnitude_key("pv", 1; reference=ref,
                                                       controller=:single)
    n_definitions(snap) =
        count(r -> occursin("bus_voltage_magnitude_definition", r.id), snap.rows)
    vmax = 245.0
    ctx = solve_tight(pv_case(); droop_encoding=:convex_hull)
    snap = _GBX._qcqp_snapshot(ctx)
    box = _GBX._qcqp_box(snap)
    @test n_definitions(snap) == 1
    @test opf_object(ctx, magnitude_key(:single_pg)) ===
          opf_object(ctx, magnitude_key(:single_diff))
    for ref in (:single_pg, :single_diff)
        j = _gb_idx(snap, opf_object(ctx, magnitude_key(ref)))
        @test box.hi[j] == vmax
        @test startswith(box.hi_source[j], "magnitude(")
    end
    b = BMOPFTools.bound_opf_global_optimum(ctx)
    @test b.status == :bounded

    # Without a control profile nothing reads a magnitude: no variable, no
    # definition row, no registered object.
    plain = solve_tight(pv_case(profile=false))
    registered = Set(opf_object_keys(plain; kind=:variable))
    @test !(magnitude_key(:single_pg) in registered)
    @test !(magnitude_key(:single_diff) in registered)
    plain_snap = _GBX._qcqp_snapshot(plain)
    @test n_definitions(plain_snap) == 0
    @test length(plain_snap.variables) == length(snap.variables) - 1
    @test BMOPFTools.bound_opf_global_optimum(plain).status == :bounded

    # Without the caps no finite magnitude follows from the stored rows, so a
    # magnitude stays unboxed. The two built here (the engine's `umag_var`,
    # added through the model hook so that no curve row reads them) occur in
    # no affine row, only in their definition u² = |V|², so each one's block
    # of the reduced Hessian is the 1×1 curvature −2y of that row's
    # multiplier y. The solver's y is roundoff (about 1e-17, either sign), so
    # the outcome is fixed here by supplying the multipliers: the solver's,
    # with y on the two definitions replaced.
    # y = 0: zero curvature, not positive definite, so the bound refuses
    # rather than guess a radius. y = −1/1000: curvature 1/500 > 0, a benign
    # unboxed block, accepted; weak duality holds for any multiplier, so the
    # bound stays below the candidate's objective.
    definitions = ConstraintRef[]
    function add_magnitudes!(c)
        vr, vi = c.vars[:vr], c.vars[:vi]
        keep!(cref) = push!(definitions, cref)
        _GBX.umag_var(opf_model(c), vr[("b2", "1")], vi[("b2", "1")]; on_definition=keep!)
        _GBX.umag_var(opf_model(c), vr[("b2", "1")] - vr[("b2", "n")],
                      vi[("b2", "1")] - vi[("b2", "n")]; on_definition=keep!)
    end
    ctx = solve_tight(pv_case(caps=false, profile=false); model_hook! = add_magnitudes!)
    snap = _GBX._qcqp_snapshot(ctx)
    defs = [findfirst(r -> r.ref == c, snap.rows) for c in definitions]
    @test length(defs) == 2 && all(!isnothing, defs)
    ys0 = [r.dual === nothing || !isfinite(r.dual) ? 0.0 : r.dual for r in snap.rows]
    with_def(y) = (ys = copy(ys0); ys[defs] .= y; ys)
    b = BMOPFTools.bound_opf_global_optimum(ctx; multipliers=with_def(0.0))
    @test b.status == :indeterminate
    f = only(x for x in b.findings if x.code == "W.GLOBAL.UNBOXED_COORDINATE")
    @test !isempty(f.detail["variables"])          # the first refused block
    b = BMOPFTools.bound_opf_global_optimum(ctx; multipliers=with_def(-1e-3))
    @test b.status == :bounded
    @test length(b.diagnostics["unboxed_nonbasic_accepted"]) == 2
    @test b.lower_bound <= b.candidate_objective
    @test !any(x -> x.code == "W.GLOBAL.UNBOXED_COORDINATE", b.findings)
end

@testset "Global bound snapshot: memory scales with row terms" begin
    # A row's quadratic part is stored as its own triplets. An n×n sparse
    # matrix per row would cost n + 1 column pointers each: here
    # 4000 rows × 20001 × 8 bytes ≈ 640 MB, against a few MB in triplets.
    n = 20_000
    m = Model()
    @variable(m, x[1:n])
    for i in 1:4000
        @constraint(m, x[i]^2 + x[i+1]^2 <= 1)
    end
    @objective(m, Min, x[1])
    snap = _GBX._qcqp_snapshot(m)
    # Bound from the content: 4000 rows of 2 monomials and a few hundred bytes
    # of identity each, far below one n-length pointer array per row.
    @test Base.summarysize(snap.rows) < 4000 * 8 * (n + 1) ÷ 20
end

@testset "Global bound box: exact sum of squares of sparse forms" begin
    # Small integer forms, for which positive semidefiniteness is decided
    # exactly by the principal minors (all of them nonnegative), and the
    # decomposition is checked by expanding it in rational arithmetic.
    rng = Random.MersenneTwister(20261224)
    Rq = Rational{BigInt}
    # Determinant by Laplace expansion along the first row.
    det(A, rows, cols) = isempty(rows) ? 1 :
        sum((-1)^(c + 1) * A[rows[1], cols[c]] *
            det(A, rows[2:end], cols[setdiff(1:end, c)]) for c in eachindex(cols))
    outcomes = Dict(true => 0, false => 0)
    for _ in 1:300
        k = rand(rng, 1:5)
        # A Gram matrix of sparse integer vectors, sometimes shifted down.
        G = rand(rng, [-1, 0, 0, 0, 1, 2], rand(rng, 1:k), k)
        C = G' * G
        rand(rng, Bool) && (C -= Matrix(Diagonal(rand(rng, [0, 0, 1], k))))
        subsets = ([i for i in 1:k if isodd(s >> (i - 1))] for s in 1:(2^k - 1))
        psd = all(S -> det(C, S, S) >= 0, subsets)
        outcomes[psd] += 1
        # Stored form: monomial coefficients in the upper triangle.
        vars = sort!(Random.shuffle(rng, 1:9)[1:k])
        Q = spzeros(9, 9)
        for i in 1:k, j in i:k
            C[i, j] == 0 || (Q[vars[i], vars[j]] = i == j ? C[i, i] : 2 * C[i, j])
        end
        ds, Ls = _GBX._exact_sos(Q, vars)
        if psd
            @test all(>(0), ds)
            back = zeros(Rq, k, k)
            for (d, L) in zip(ds, Ls)
                back += d * L * L'
            end
            @test back == C
        else
            @test ds === nothing && Ls === :not_psd
        end
    end
    @test min(outcomes[true], outcomes[false]) > 50
end

@testset "Global bound box: propagation reaches rows whose bounds move later" begin
    # x₁ ∈ [0, 1] and xᵢ₊₁ = xᵢ + 1, with the rows stored from the last to the
    # first: each sweep moves one more variable, so a row has to be evaluated
    # again long after its first evaluation. Exact box: xᵢ ∈ [i − 1, i].
    n = 20
    m = Model()
    @variable(m, x[1:n])
    set_lower_bound(x[1], 0.0); set_upper_bound(x[1], 1.0)
    for i in (n - 1):-1:1
        @constraint(m, x[i+1] - x[i] == 1)
    end
    snap = _GBX._qcqp_snapshot(m)
    for exact in (false, true)
        box = _GBX._qcqp_box(snap; exact)
        for i in 1:n
            j = _gb_idx(snap, x[i])
            @test _gb_close_outside(box.lo[j], box.hi[j], i - 1.0, Float64(i))
        end
        # One sweep per link, and the last one that finds nothing to move.
        @test box.sweeps == n
    end

    # A box that only the quadratic row with a linear part can give, after
    # the first propagation: x² + y ≤ 4 with y = w ∈ [0, 1] gives |x| ≤ 2,
    # and then z = x + 1 ∈ [−1, 3] through a row already evaluated.
    m = Model()
    @variable(m, z); @variable(m, x); @variable(m, y); @variable(m, 0 <= w <= 1)
    @constraint(m, z - x == 1)
    @constraint(m, y - w == 0)
    @constraint(m, x^2 + y <= 4)
    snap = _GBX._qcqp_snapshot(m)
    for exact in (false, true)
        box = _GBX._qcqp_box(snap; exact)
        j = _gb_idx(snap, z)
        @test _gb_close_outside(box.lo[j], box.hi[j], -1.0, 3.0)
    end
end

# Droop curves restricted to a voltage window, and Volt-var demand against an
# IBR coil's capability.
#
# Expected values are closed forms written here from the curve geometry and
# the limit definitions (Pythagoras for the circles, tan φ for the minimum
# power factor), not outputs of the code under test. The AS/NZS 4777.2:2020
# Australia A curves are the data: Volt-var 207/220/240/258 V to
# +44/0/0/-60 % of the rating, Volt-watt 253/260 V to 100/20 %.

import Random

const DW_VV_U = [207.0, 220.0, 240.0, 258.0]
const DW_VV_Q = [0.44, 0.0, 0.0, -0.60]
const DW_VW_U = [253.0, 260.0]
const DW_VW_P = [1.0, 0.2]
# Statutory phase-to-neutral window in Australia, 230 V +10 % / -6 %.
const DW_LO, DW_HI = 216.2, 253.0
# Absolute tolerance on hull rows evaluated against the curve, for the random
# integer curves below (|u| ≤ 45, |y| ≤ 5): each row's slope and intercept are
# rounded outward by a few ulps, so a·u + b can sit about 1e-13 off the curve.
const DW_ROW_ATOL = 1e-10
# The capability status counts a residual as binding above 1e-9 times the
# device scale; the grid oracle uses the same threshold.
const DW_STATUS_REL_THRESHOLD = 1e-9

@testset "Droop window restriction" begin
    @testset "Volt-var equality on the statutory window" begin
        r = droop_window_restriction(DW_VV_U, DW_VV_Q, DW_LO, DW_HI; law=:equality)
        @test [k.knot for k in r.kept] == [220.0, 240.0]
        # Flat into falling turns the slope down (concave), falling into flat
        # turns it up (convex).
        @test [k.kink for k in r.kept] == [:convex, :concave]
        @test all(k -> k.needs_encoding, r.kept)
        @test [(k.knot, k.side, k.kink) for k in r.pruned] ==
              [(207.0, :below, :concave), (258.0, :above, :convex)]
        @test r.pruned[1].distance ≈ DW_LO - 207.0 rtol=RTOL_IDENTITY
        @test r.pruned[2].distance ≈ 258.0 - DW_HI rtol=RTOL_IDENTITY
        @test r.class === :nonconvex
        @test r.pieces === nothing
    end

    @testset "Volt-watt cap: concave knot is linear rows, convex knot decides" begin
        # Both knots at or above the upper limit: the cap is flat on the window.
        r = droop_window_restriction(DW_VW_U, DW_VW_P, DW_LO, DW_HI; law=:cap)
        @test isempty(r.kept)
        @test [(k.knot, k.kink) for k in r.pruned] == [(253.0, :concave), (260.0, :convex)]
        @test r.pruned[1].distance == 0.0          # knot on the window edge, exactly
        @test r.class === :affine
        @test r.pieces.upper == [(0.0, 1.0)]
        @test isempty(r.pieces.lower)

        # Window up to 258 V: the concave knot at 253 V is inside, the convex
        # knot at 260 V is not. The cap is the minimum of two lines.
        r = droop_window_restriction(DW_VW_U, DW_VW_P, DW_LO, 258.0; law=:cap)
        @test [(k.knot, k.kink, k.needs_encoding) for k in r.kept] == [(253.0, :concave, false)]
        @test r.class === :convex
        @test length(r.pieces.upper) == 2
        cap(u) = u <= 253.0 ? 1.0 : 1.0 - 0.8 * (u - 253.0) / 7.0
        rows(u) = minimum(a * u + b for (a, b) in r.pieces.upper)
        Rq = Rational{BigInt}
        exact_cap(u) = u <= 253 ? Rq(1) : 1 - Rq(4, 5) * (u - Rq(253)) / 7
        for u in (DW_LO, 240.0, 253.0, 255.5, 258.0)
            @test rows(u) ≈ cap(u) rtol=RTOL_IDENTITY
            # Outward rounding contains the cap, exactly.
            @test minimum(Rq(a) * Rq(u) + Rq(b) for (a, b) in r.pieces.upper) >= exact_cap(Rq(u))
        end

        # Window past 260 V: the convex knot is inside and needs an encoding.
        r = droop_window_restriction(DW_VW_U, DW_VW_P, DW_LO, 262.0; law=:cap)
        @test [(k.knot, k.needs_encoding) for k in r.kept] == [(253.0, false), (260.0, true)]
        @test r.class === :nonconvex
        @test r.pieces === nothing
    end

    @testset "floor: charging cap as a lower bound" begin
        # Charging limited to 20 % at 207 V and 100 % from 215 V, written as a
        # floor P ≥ -g(U) on the charging rating.
        xs, ys = [207.0, 215.0], [-0.2, -1.0]
        r = droop_window_restriction(xs, ys, DW_LO, DW_HI; law=:floor)
        @test r.class === :affine
        @test r.pieces.lower == [(0.0, -1.0)]
        r = droop_window_restriction(xs, ys, 210.0, DW_HI; law=:floor)
        @test [(k.knot, k.kink, k.needs_encoding) for k in r.kept] == [(215.0, :convex, false)]
        @test r.class === :convex
        @test length(r.pieces.lower) == 2
        r = droop_window_restriction(xs, ys, 200.0, DW_HI; law=:floor)
        @test [(k.knot, k.needs_encoding) for k in r.kept] == [(207.0, true), (215.0, false)]
        @test r.class === :nonconvex
    end

    @testset "margin keeps knots whose smoothing reaches the window" begin
        # 258 V is 5 V above the window.
        r = droop_window_restriction(DW_VV_U, DW_VV_Q, DW_LO, DW_HI; law=:equality, margin=4.0)
        @test [k.knot for k in r.kept] == [220.0, 240.0]
        r = droop_window_restriction(DW_VV_U, DW_VV_Q, DW_LO, DW_HI; law=:equality, margin=5.0)
        @test [k.knot for k in r.kept] == [220.0, 240.0]      # distance == margin prunes
        r = droop_window_restriction(DW_VV_U, DW_VV_Q, DW_LO, DW_HI; law=:equality, margin=6.0)
        @test [k.knot for k in r.kept] == [220.0, 240.0, 258.0]
    end

    @testset "affine law and collinear breakpoints" begin
        # The clamped tails make 0 and 2 knots; 1 joins collinear segments and
        # is not one.
        r = droop_window_restriction([0.0, 1.0, 2.0], [0.0, 1.0, 2.0], -1.0, 3.0; law=:equality)
        @test [k.knot for k in r.kept] == [0.0, 2.0]
        @test isempty(r.pruned)
        @test r.class === :nonconvex
        # Restricted to [0.5, 1.5] the law is the line y = u on both sides.
        r = droop_window_restriction([0.0, 1.0, 2.0], [0.0, 1.0, 2.0], 0.5, 1.5; law=:equality)
        @test r.class === :affine
        @test length(r.pieces.upper) == 1 && length(r.pieces.lower) == 1
        a, b = only(r.pieces.upper)
        @test a ≈ 1.0 rtol=RTOL_IDENTITY
    end

    @testset "invalid input" begin
        @test_throws ArgumentError droop_window_restriction(DW_VV_U, DW_VV_Q, DW_LO, DW_HI; law=:max)
        @test_throws ArgumentError droop_window_restriction(DW_VV_U, DW_VV_Q, DW_HI, DW_LO)
        @test_throws ArgumentError droop_window_restriction(DW_VV_U, DW_VV_Q, -Inf, DW_HI)
        @test_throws ArgumentError droop_window_restriction(DW_VV_U, DW_VV_Q, DW_LO, DW_HI; margin=-1.0)
        @test_throws ArgumentError droop_window_restriction([220.0, 210.0], [0.0, 1.0], DW_LO, DW_HI)
    end
end

@testset "Volt-var demand against coil capability" begin
    B = BMOPFTools
    s = 5250.0                                   # VA, a 5.25 kVA unit
    qs = B._volt_var_ordinates([-0.60, 0.44], s)
    @test qs == [0.44s, 0.0, 0.0, -0.60s]
    q253 = -0.60s * (253.0 - 240.0) / (258.0 - 240.0)   # var, curve at the upper limit
    status(window, p; q=(-s, s), imax=Inf, minpf=nothing, ca=false) =
        B._volt_var_capability_status(DW_VV_U, qs, window, p, q, s, imax, minpf;
                                      current_applies=ca)

    @testset "reactive priority suffices when P can drop" begin
        r = status((DW_LO, DW_HI), (0.0, s))
        @test r.status === :reactive_exact
        @test r.priority_neutral === false       # at P = s any nonzero Q needs curtailment
        # p_max = 0.8 s and |Q| ≤ 0.6 s: 0.8² + 0.6² = 1, the circle is just met.
        r = status((200.0, 262.0), (0.0, 0.8s))
        @test r.status === :reactive_exact
        @test r.priority_neutral === true
    end

    @testset "pinned P at the rating" begin
        r = status((DW_LO, DW_HI), (s, s))
        @test r.status === :implied_voltage_limit
        @test r.limit === :s_max
        @test r.witness == DW_HI
        @test r.excess ≈ hypot(s, q253) - s rtol=RTOL_IDENTITY
        @test r.priority_neutral === false
    end

    @testset "reactive box narrower than the curve" begin
        r = status((DW_LO, DW_HI), (0.0, s); q=(-0.3s, 0.3s))
        @test r.status === :implied_voltage_limit
        @test r.limit === :q_min
        @test r.witness == DW_HI
        @test r.excess ≈ abs(q253) - 0.3s rtol=RTOL_IDENTITY
    end

    @testset "minimum power factor at night" begin
        tanφ = sqrt(1 - 0.9^2) / 0.9
        r = status((DW_LO, DW_HI), (0.0, 0.0); minpf=0.9)
        @test r.status === :implied_voltage_limit
        @test r.limit === :min_pf
        @test r.excess ≈ abs(q253) / tanφ rtol=RTOL_IDENTITY
        # With daylight headroom the wedge is met by raising P.
        @test status((DW_LO, DW_HI), (0.0, s); minpf=0.9).status === :reactive_exact
    end

    @testset "current limit at low voltage" begin
        i_rated = s / 230.0                      # A
        r = status((DW_LO, DW_HI), (0.0, s); imax=i_rated, ca=true)
        @test r.status === :reactive_exact       # 0.94 s available at 216.2 V
        r = status((180.0, DW_HI), (0.0, s); imax=0.5i_rated, ca=true)
        @test r.status === :implied_voltage_limit
        @test r.limit === :i_max
        @test r.witness == 180.0
        @test r.excess ≈ 0.44s - 180.0 * 0.5i_rated rtol=RTOL_IDENTITY
    end

    @testset "indeterminate cases" begin
        i_rated = s / 230.0
        @test status((DW_LO, DW_HI), (0.0, s); imax=i_rated).reason === :current_limit_other_quantity
        @test status(nothing, (0.0, s); imax=i_rated, ca=true).reason === :no_window
        @test status((0.0, DW_HI), (0.0, s); imax=i_rated, ca=true).reason === :no_lower_voltage_bound
        @test status((DW_LO, DW_HI), (1.0, 0.0)).reason === :empty_power_range
        r = status(nothing, (0.0, s))            # no current limit: the curve range decides
        @test r.status === :reactive_exact
        @test r.priority_neutral === false
    end

    @testset "read from an IBR record" begin
        profile = Dict("vv" => Dict("volt_var" => Dict(
            "breakpoints" => DW_VV_U, "q_limits" => [-0.60, 0.44],
            "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX")))
        ibr(; kw...) = merge(Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "n"],
            "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [s],
            "control_profile" => "vv"), Dict{String,Any}(string(k) => v for (k, v) in kw))
        nl = Set(["n"])
        rules(inv) = B._ibr_control_rules(inv, profile, nl, nothing)
        r = B._ibr_volt_var_capability_status(rules(ibr(p_min=[0.0], p_max=[s])), 1, (DW_LO, DW_HI))
        @test r.status === :reactive_exact
        r = B._ibr_volt_var_capability_status(rules(ibr(p_min=[s], p_max=[s])), 1, (DW_LO, DW_HI))
        @test r.status === :implied_voltage_limit && r.limit === :s_max
        # SINGLE_PHASE has one current: the tighter of two entries applies.
        r = B._ibr_volt_var_capability_status(rules(ibr(p_min=[0.0], p_max=[s],
            i_max=[s / 230.0, 0.5s / 230.0])), 1, (180.0, DW_HI); current_applies=true)
        @test r.limit === :i_max
        @test r.excess ≈ 0.44s - 180.0 * 0.5s / 230.0 rtol=RTOL_IDENTITY
        # THREE_LEG carries no droop.
        tl = ibr(topology="THREE_LEG", terminal_map=["a", "b", "c"], s_max=[s, s, s])
        @test B._ibr_volt_var_capability_status(rules(tl), 1, (DW_LO, DW_HI)).status === :no_volt_var
    end
end

@testset "Droop window restriction: edge cases" begin
    # The builder widens a window by one ulp on each side. The 253 V
    # volt-watt knot is then inside by one ulp: still a concave knot, so the
    # cap stays convex (two rows) and the rows still contain the cap.
    lo, hi = prevfloat(DW_LO), nextfloat(DW_HI)
    r = droop_window_restriction(DW_VW_U, DW_VW_P, lo, hi; law=:cap)
    @test [(k.knot, k.kink, k.needs_encoding) for k in r.kept] == [(253.0, :concave, false)]
    @test r.class === :convex
    # Containment is exact: check it in rational arithmetic on the stored rows.
    Rq = Rational{BigInt}
    for u in Rq.((lo, 240.0, DW_HI, hi))
        cap = u <= 253 ? Rq(1) : 1 - Rq(4, 5) * (u - Rq(253)) / 7
        @test minimum(Rq(a) * u + Rq(b) for (a, b) in r.pieces.upper) >= cap
    end
    # A degenerate window is a point; the law there is a constant.
    r = droop_window_restriction(DW_VV_U, DW_VV_Q, 230.0, 230.0; law=:equality)
    @test r.class === :affine
    @test r.pieces.upper == [(0.0, 0.0)] && r.pieces.lower == [(0.0, 0.0)]
    # A window inside the saturated tail: every knot below it.
    r = droop_window_restriction(DW_VV_U, DW_VV_Q, 260.0, 270.0; law=:equality)
    @test r.class === :affine
    @test all(k -> k.side === :below, r.pruned) && length(r.pruned) == 4
    @test only(r.pieces.upper) == (0.0, -0.6) && only(r.pieces.lower) == (0.0, -0.6)
end

@testset "Droop window restriction: properties against direct evaluation" begin
    # Random curves on integer data (exact in Float64), random windows. The
    # oracle is direct evaluation of the clamped curve; it does not use the
    # hinge decomposition or the hull.
    rng = Random.Xoshiro(20261210)
    clamped(xs, ys, u) = u <= xs[1] ? ys[1] : u >= xs[end] ? ys[end] :
        (k = searchsortedlast(xs, u); ys[k] + (ys[k+1] - ys[k]) * (u - xs[k]) / (xs[k+1] - xs[k]))
    for trial in 1:300
        n = rand(rng, 2:6)
        xs = sort!(unique!(Float64.(rand(rng, 0:40, n + 4))))[1:min(n, end)]
        length(xs) >= 2 || continue
        ys = Float64.(rand(rng, -5:5, length(xs)))
        lo, hi = minmax(Float64(rand(rng, -5:45)), Float64(rand(rng, -5:45)))
        law = rand(rng, (:cap, :floor, :equality))
        r = droop_window_restriction(xs, ys, lo, hi; law=law)
        # Kinks: slope changes, with flat tails, from exact integer data.
        slopes = vcat(0.0, diff(ys) ./ diff(xs), 0.0)
        kinks = [(xs[i], slopes[i+1] > slopes[i] ? :convex : :concave)
                 for i in eachindex(xs) if slopes[i+1] != slopes[i]]
        @test sort([(k.knot, k.kink) for k in vcat(r.kept, r.pruned)]) == sort(kinks)
        @test all(k -> lo < k.knot < hi, r.kept)
        @test all(k -> (k.side === :below ? k.knot <= lo : k.knot >= hi), r.pruned)
        # Class against the shape on a grid: a cap is convex exactly when the
        # curve is concave on the window (no convex kink strictly inside).
        inside = [k for (x, k) in kinks if lo < x < hi]
        expected = isempty(inside) ? :affine :
            law === :cap ? (all(==(:concave), inside) ? :convex : :nonconvex) :
            law === :floor ? (all(==(:convex), inside) ? :convex : :nonconvex) : :nonconvex
        @test r.class === expected
        if r.pieces !== nothing
            for u in range(lo, hi; length=41)
                f = clamped(xs, ys, u)
                isempty(r.pieces.upper) ||
                    @test minimum(a * u + b for (a, b) in r.pieces.upper) ≈ f atol=DW_ROW_ATOL rtol=RTOL_IDENTITY
                isempty(r.pieces.lower) ||
                    @test maximum(a * u + b for (a, b) in r.pieces.lower) ≈ f atol=DW_ROW_ATOL rtol=RTOL_IDENTITY
            end
        end
    end
end

@testset "Volt-var capability status: edge cases" begin
    B = BMOPFTools
    s = 5250.0
    qs = B._volt_var_ordinates([-0.60, 0.44], s)
    q253 = -0.60s * (253.0 - 240.0) / (258.0 - 240.0)
    st(p; minpf=nothing, q=(-s, s), xs=DW_VV_U, ys=qs, window=(DW_LO, DW_HI)) =
        B._volt_var_capability_status(xs, ys, window, p, q, s, Inf, minpf)
    # Unity minimum power factor: no reactive power at all, outside the deadband.
    r = st((0.0, s); minpf=1.0)
    @test r.status === :implied_voltage_limit && r.limit === :min_pf
    @test r.excess ≈ abs(q253) rtol=RTOL_IDENTITY          # var
    @test st((0.0, s); minpf=1.0, window=(222.0, 238.0)).status === :reactive_exact
    # A shared DC bus leaves P unbounded: reactive priority can reach P = 0,
    # but the circle binds at |P| = s, so the priority matters.
    r = st((-Inf, Inf))
    @test r.status === :reactive_exact && r.priority_neutral === false
    # A battery that must charge at least half its rating.
    r = st((-s, -0.5s))
    @test r.status === :reactive_exact                     # 0.5² + 0.433² < 1
    r = st((-s, -0.95s))
    @test r.status === :implied_voltage_limit && r.limit === :s_max
    @test r.excess ≈ hypot(0.95s, q253) - s rtol=RTOL_IDENTITY
    # Reversed q-limits (absorb at low voltage, W.INT.VOLT_VAR_QLIMITS): the
    # check reads the curve as declared.
    rev = B._volt_var_ordinates([0.44, -0.60], s)
    @test rev == [-0.60s, 0.0, 0.0, 0.44s]
    r = st((s, s); ys=rev)
    # The upper ramp now rises to +44 % at 258 V; at 253 V it gives 13/18 of that.
    @test r.limit === :s_max && r.witness == DW_HI
    @test r.excess ≈ hypot(s, 0.44s * (253.0 - 240.0) / 18.0) - s rtol=RTOL_IDENTITY
end

@testset "Volt-var capability status: properties against a voltage grid" begin
    # Random curves, windows, ranges and limits. The oracle evaluates every
    # limit on a dense grid with its own code. A grid can only miss a maximum,
    # never invent one, so the status's excess must be at least the grid's;
    # and since the grid contains the breakpoints, where the status claims the
    # maximum is, the two must agree.
    B = BMOPFTools
    rng = Random.Xoshiro(10122026)
    for trial in 1:300
        s = 1000.0
        xs = sort!(200.0 .+ 60.0 .* rand(rng, 4))
        ys = s .* (2 .* rand(rng, 4) .- 1) .* 0.8
        lo, hi = minmax(195.0 + 70rand(rng), 195.0 + 70rand(rng))
        p_lo = rand(rng, (0.0, -s, 0.3s, s)); p_hi = max(p_lo, rand(rng, (0.0, 0.5s, s)))
        q = rand(rng, ((-s, s), (-0.4s, 0.5s)))
        imax = rand(rng, (Inf, s / 230, 0.6s / 230))
        minpf = rand(rng, (nothing, 0.9, 0.95))
        r = B._volt_var_capability_status(xs, ys, (lo, hi), (p_lo, p_hi), q, s, imax,
                                          minpf; current_applies=true)
        t = minpf === nothing ? Inf : sqrt(1 - minpf^2) / minpf
        p0 = clamp(0.0, p_lo, p_hi)
        function worst(u)
            Q = B._clamped_pwl(xs, ys, u)
            P = isfinite(t) ? max(p0, abs(Q) / t) : p0
            res = [Q - q[2], q[1] - Q, P - p_hi, hypot(P, Q) - s]
            isfinite(imax) && push!(res, hypot(P, Q) - u * imax)
            maximum(res)
        end
        grid = sort!(vcat(collect(range(lo, hi; length=2001)), filter(x -> lo < x < hi, xs)))
        oracle = maximum(worst, grid)
        tol = DW_STATUS_REL_THRESHOLD * s                    # VA
        if oracle <= tol
            @test r.status === :reactive_exact
        else
            @test r.status === :implied_voltage_limit
            @test r.excess ≈ oracle rtol=RTOL_IDENTITY
        end
    end
end

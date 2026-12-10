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
        # The class and the rows describe the exact law on the window, not the
        # knots kept for smoothing: on [250, 252] V the cap is flat at 1, even
        # when a 2 V band keeps the 253 V knot.
        r = droop_window_restriction(DW_VW_U, DW_VW_P, 250.0, 252.0; law=:cap, margin=2.0)
        @test [k.knot for k in r.kept] == [253.0]
        @test r.class === :affine
        @test r.pieces.upper == [(0.0, 1.0)]
        r = droop_window_restriction(DW_VV_U, DW_VV_Q, DW_LO, DW_HI; law=:equality, margin=6.0)
        @test r.class === :nonconvex                    # 220 and 240 are inside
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
        # P must be s; the circle leaves at most √(s² − Q²): the gap in W.
        @test r.excess ≈ s - sqrt(s^2 - q253^2) rtol=RTOL_IDENTITY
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
        # The volt-watt cap enters the interval. At 258 V the curve asks for
        # -60 % of s; a minimum power factor of 0.8 then needs P ≥ 0.8 s, but
        # the cap is 1 - 0.8·5/7 of s.
        both = deepcopy(profile)
        both["vv"]["volt_watt"] = Dict("breakpoints" => DW_VW_U, "p_limits" => [0.2, 1.0],
            "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX")
        rules2(inv; pf=nothing) = B._ibr_control_rules(inv, both, nl,
            pf === nothing ? nothing : (pf_min=pf,))
        r = B._ibr_volt_var_capability_status(rules2(ibr(p_min=[0.0], p_max=[s]); pf=0.8),
                                              1, (DW_LO, 258.0))
        @test r.status === :implied_voltage_limit && r.limit === :volt_watt
        @test r.witness == 258.0
        @test r.excess ≈ 0.6s / 0.75 - s * (1 - 0.8 * 5 / 7) rtol=RTOL_IDENTITY
        # A volt-watt law on another voltage leaves its cap at the volt-var
        # voltage unknown.
        both["vv"]["volt_watt"]["voltage_reference"] = "PG_PER_PHASE"
        r = B._ibr_volt_var_capability_status(rules2(ibr(p_min=[0.0], p_max=[s])), 1, (DW_LO, DW_HI))
        @test r.status === :indeterminate && r.reason === :volt_watt_other_quantity
    end
end

@testset "Active-power interval: which limit binds" begin
    B = BMOPFTools
    s = 1.0                                       # per unit of the rating
    vvq(U) = B._clamped_pwl(DW_VV_U, [0.44, 0.0, 0.0, -0.60], U)
    vwp(U) = B._clamped_pwl(DW_VW_U, DW_VW_P, U)
    F(U; p=(0.0, s), imax=Inf, t=Inf, cap=vwp(U)) =
        B._volt_var_active_interval(vvq(U), U, p, (-s, s), s, imax, t, cap)
    # AS/NZS 4777.2:2020 Appendix G.2.2, reactive priority: at 254.4 V the
    # volt-watt cap (84 %) is below the circle's room √(1 - 0.48²) = 87.7 %;
    # at 207 V the circle binds, √(1 - 0.44²) = 89.8 %, and the cap is 100 %.
    r = F(254.4)
    @test r.hi_kind === :volt_watt
    @test r.hi ≈ 1 - 0.8 * 1.4 / 7 rtol=RTOL_IDENTITY
    r = F(207.0)
    @test r.hi_kind === :s_max
    @test r.hi ≈ sqrt(1 - 0.44^2) rtol=RTOL_IDENTITY
    # In the deadband the rating itself (p_max = s) and the circle coincide;
    # with p_max below the rating the box binds.
    @test F(230.0; p=(0.0, 0.9)).hi_kind === :p_box
    # A current limit rated at 230 V binds below 230 V and gives way to the
    # apparent-power circle above it.
    i = s / 230
    @test F(220.0; imax=i).hi_kind === :i_max
    @test F(220.0; imax=i).hi ≈ 220i rtol=RTOL_IDENTITY          # Q = 0 at 220 V
    @test F(235.0; imax=i, p=(0.0, 1.1), cap=Inf).hi_kind === :s_max
    # Charging: the circle bounds P from below.
    r = F(250.0; p=(-s, 0.0))
    @test r.lo_kind === :s_max
    @test r.lo ≈ -sqrt(1 - (0.6 * 10 / 18)^2) rtol=RTOL_IDENTITY
    # A minimum power factor raises the lower end: |Q|/tanφ.
    r = F(250.0; t=0.75)
    @test r.lo_kind === :min_pf
    @test r.lo ≈ (0.6 * 10 / 18) / 0.75 rtol=RTOL_IDENTITY
    # Empty: |Q| beyond a current circle at low voltage (excess in var).
    r = F(207.0; imax=0.3s / 207)
    @test r.limit === :i_max
    @test r.excess ≈ 0.44 - 0.3 rtol=RTOL_IDENTITY
end

@testset "Priority neutrality: both directions" begin
    B = BMOPFTools
    s = 100.0
    qs = B._volt_var_ordinates([-0.60, 0.44], s)
    st(window, p; minpf=nothing, vw=nothing) =
        B._volt_var_capability_status(DW_VV_U, qs, window, p, (-s, s), s, Inf, minpf; vw=vw)
    # Q = 44 var below 207 V. Under a 0.8 minimum power factor P = 0 cannot
    # carry it (P ≥ 58.7 W is needed), so not every P in [0, 70] W works,
    # although reactive priority can raise P to 58.7 W.
    r = st((200.0, 207.0), (0.0, 70.0); minpf=0.8)
    @test r.status === :reactive_exact && r.priority_neutral === false
    # Charging between 10 and 70 W: √(70² + 44²) = 82.7 VA < 100 VA, so every
    # P in the interval carries the curve.
    r = st((200.0, 207.0), (-70.0, -10.0))
    @test r.status === :reactive_exact && r.priority_neutral === true
    # Up to 90 W: √(90² + 44²) = 100.2 VA, just beyond the rating.
    @test st((200.0, 207.0), (0.0, 90.0)).priority_neutral === false
    # The volt-watt cap shrinks the dispatch interval. On 255–258 V it allows
    # at most 77.1 W at 255 V (Q = -50 var, 91.9 VA) down to 42.9 W at 258 V
    # (Q = -60 var, 73.7 VA): every admissible P carries the curve.
    vw = (DW_VW_U, [s, 0.2s])
    @test st((255.0, 258.0), (0.0, s); vw=vw).priority_neutral === true
    # Without a window every voltage counts, including the volt-watt ramp
    # beyond the last volt-var knot. Absorbing at most 30 %, a 0.6 minimum
    # power factor (tanφ = 4/3) needs P ≥ 0.225 s, which the cap allows at
    # 258 V (0.43 s) but not at 260 V (0.2 s).
    qs30 = B._volt_var_ordinates([-0.30, 0.44], s)
    r = B._volt_var_capability_status(DW_VV_U, qs30, nothing, (0.0, s), (-s, s), s, Inf, 0.6;
                                      vw=vw)
    @test r.status === :implied_voltage_limit && r.limit === :volt_watt
    @test r.witness == 260.0
    @test r.excess ≈ 0.3s / (4 / 3) - 0.2s rtol=RTOL_IDENTITY
    # From 250 V the cap is still 100 W at 253 V, where Q = -43.3 var:
    # √(100² + 43.3²) = 109 VA.
    @test st((250.0, 258.0), (0.0, s); vw=vw).priority_neutral === false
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
    # Charging at least 0.95 s, the circle allows charging at most √(s² − Q²).
    @test r.excess ≈ 0.95s - sqrt(s^2 - q253^2) rtol=RTOL_IDENTITY
    # Reversed q-limits (absorb at low voltage, W.INT.VOLT_VAR_QLIMITS): the
    # check reads the curve as declared.
    rev = B._volt_var_ordinates([0.44, -0.60], s)
    @test rev == [-0.60s, 0.0, 0.0, 0.44s]
    r = st((s, s); ys=rev)
    # The upper ramp now rises to +44 % at 258 V; at 253 V it gives 13/18 of that.
    @test r.limit === :s_max && r.witness == DW_HI
    @test r.excess ≈ s - sqrt(s^2 - (0.44s * (253.0 - 240.0) / 18.0)^2) rtol=RTOL_IDENTITY
end

@testset "Volt-var capability status: properties against a brute-force oracle" begin
    # Random curves, windows, ranges, limits and volt-watt caps. The oracle
    # samples voltages and active powers and checks every row directly with
    # its own code: it uses neither the interval formula nor the endpoint
    # argument. A trial is compared only where the oracle's answer is clear
    # of its own sampling resolution.
    B = BMOPFTools
    rng = Random.Xoshiro(10122026)
    s = 1000.0
    decided = Dict(:followable => 0, :not_followable => 0, :neutral => 0, :not_neutral => 0)
    for trial in 1:200
        xs = sort!(200.0 .+ 60.0 .* rand(rng, 4))
        ys = s .* (2 .* rand(rng, 4) .- 1) .* 0.8
        lo, hi = minmax(195.0 + 70rand(rng), 195.0 + 70rand(rng))
        p_lo = rand(rng, (0.0, -s, -0.4s, 0.1s)); p_hi = max(p_lo, rand(rng, (0.0, 0.3s, 0.5s, s)))
        q = rand(rng, ((-s, s), (-0.4s, 0.5s)))
        imax = rand(rng, (Inf, s / 230, 0.6s / 230))
        minpf = rand(rng, (nothing, nothing, 0.9))
        vw = rand(rng, Bool) ? (sort!(240.0 .+ 20.0 .* rand(rng, 2)), [s, 0.2s]) : nothing
        r = B._volt_var_capability_status(xs, ys, (lo, hi), (p_lo, p_hi), q, s, imax,
                                          minpf; current_applies=true, vw=vw)
        t = minpf === nothing ? Inf : sqrt(1 - minpf^2) / minpf
        cap(U) = vw === nothing ? Inf : B._clamped_pwl(vw[1], vw[2], U)
        # Smallest slack of the rows that involve Q (reactive box, circles,
        # minimum power factor) at (U, P), and of every row.
        function reactive_slack(U, P)
            Q = B._clamped_pwl(xs, ys, U)
            sl = min(q[2] - Q, Q - q[1], s - hypot(P, Q))
            isfinite(imax) && (sl = min(sl, U * imax - hypot(P, Q)))
            isfinite(t) && (sl = min(sl, t * P - abs(Q)))
            sl
        end
        slack(U, P) = min(reactive_slack(U, P), P - p_lo, p_hi - P, cap(U) - P)
        Us = range(lo, hi; length=61)
        Ps(a, b) = range(max(a, -s), min(b, s); length=201)
        # Followable: at every U some P has all slacks ≥ 0.
        best(U) = maximum(P -> slack(U, P), Ps(p_lo, p_hi))
        follow = minimum(best, Us)
        # Neutral: at every U every P of the dispatch interval [p_lo,
        # min(p_hi, cap)] has the reactive-side slacks ≥ 0.
        function worst_dispatch(U)
            top = min(p_hi, cap(U))
            top < p_lo && return Inf
            minimum(P -> reactive_slack(U, P), Ps(p_lo, top))
        end
        neutral = minimum(worst_dispatch, Us)
        resolution = 0.02s
        if follow > resolution
            decided[:followable] += 1
            @test r.status === :reactive_exact
        elseif follow < -resolution
            decided[:not_followable] += 1
            @test r.status === :implied_voltage_limit
        end
        if neutral > resolution && follow > resolution
            decided[:neutral] += 1
            @test r.priority_neutral === true
        elseif neutral < -resolution
            decided[:not_neutral] += 1
            @test r.priority_neutral === false
        end
    end
    # Every branch was exercised.
    @test all(>(0), values(decided))
end

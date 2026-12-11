@testset "Piecewise-linear function API" begin
    xs = [253.0, 260.0]
    ys = [1.0, 0.2]

    @testset "exact numeric evaluation" begin
        @test piecewise_linear_value(250.0, xs, ys) == 1.0
        @test piecewise_linear_value(253.0, xs, ys) == 1.0
        @test piecewise_linear_value(256.5, xs, ys) ≈ 0.6 rtol=1e-12
        @test piecewise_linear_value(260.0, xs, ys) ≈ 0.2 rtol=1e-12
        @test piecewise_linear_value(265.0, xs, ys) ≈ 0.2 rtol=1e-12

        deadband_xs = [207.0, 220.0, 240.0, 258.0]
        deadband_ys = [0.44, 0.0, 0.0, -0.60]
        @test piecewise_linear_value(230.0, deadband_xs, deadband_ys) ≈ 0.0 atol=1e-14
    end

    @testset "smooth numeric evaluation" begin
        for u in (250.0, 256.5, 265.0)
            @test piecewise_linear_value(u, xs, ys; epsilon=1e-6) ≈
                  piecewise_linear_value(u, xs, ys) atol=1e-6
        end

        # Stable StatsFuns evaluation must remain finite even when |z/ε| is
        # far beyond the range at which a literal exp(z/ε) would overflow.
        @test isfinite(piecewise_linear_value(1.0e6, xs, ys; epsilon=1e-9))
        @test isfinite(piecewise_linear_value(-1.0e6, xs, ys; epsilon=1e-9))
    end

    @testset "Swish numeric evaluation" begin
        for u in (250.0, 256.5, 265.0)
            @test piecewise_linear_value(
                u, xs, ys; epsilon=1e-6, encoding=:swish) ≈
                piecewise_linear_value(
                    u, xs, ys; epsilon=1e-6, encoding=:softplus) atol=2e-6
        end

        # Swish remains finite when z/epsilon is far outside the exponential
        # range, and its signed negative tail is intentional.
        @test isfinite(piecewise_linear_value(
            -1.0e6, xs, ys; epsilon=1e-9, encoding=:swish))
        @test isfinite(piecewise_linear_value(
            1.0e6, xs, ys; epsilon=1e-9, encoding=:swish))
        @test piecewise_linear_value(
            251.7215, xs, ys; epsilon=1.0, encoding=:swish) > 1.0
    end

    @testset "validation" begin
        @test_throws ArgumentError piecewise_linear_value(1.0, [0.0], [1.0])
        @test_throws ArgumentError piecewise_linear_value(
            1.0, [0.0, 1.0], [1.0])
        @test_throws ArgumentError piecewise_linear_value(
            1.0, [0.0, 0.0], [1.0, 2.0])
        @test_throws ArgumentError piecewise_linear_value(
            1.0, [0.0, Inf], [1.0, 2.0])
        @test_throws ArgumentError piecewise_linear_value(
            1.0, [0.0, 1.0], [1.0, NaN])
        @test_throws ArgumentError piecewise_linear_value(
            Inf, [0.0, 1.0], [1.0, 2.0])
        @test_throws ArgumentError piecewise_linear_value(
            1.0, [0.0, 1.0], [1.0, 2.0]; epsilon=0.0)
        @test_throws ArgumentError piecewise_linear_value(
            1.0, [0.0, 1.0], [1.0, 2.0]; epsilon=Inf)
        @test_throws ArgumentError piecewise_linear_value(
            1.0, [0.0, 1.0], [1.0, 2.0]; epsilon=0.1, encoding=:unknown)
    end

    # AS/NZS 4777.2 volt-var curve (q in fraction of rating against volts).
    vv_xs = [207.0, 220.0, 240.0, 258.0]
    vv_ys = [0.44, 0.0, 0.0, -0.60]

    @testset "quadratic-spline numeric evaluation" begin
        # Closed form, independent of the implementation: for smoothing ε the
        # spline hinge has transition half-width Δ = 4ε·ln 2, chosen so that its
        # peak error Δ/4 equals softplus' ε·ln 2.
        halfwidth(ε) = 4ε * log(2)

        # Exact outside the transition bands: the same value as the kinked
        # curve, deadband and saturation included (a hinge returns 0 or z
        # there, so the two evaluations perform the same operations). With
        # ε = 0.5 V the bands are ±1.39 V around 207, 220, 240 and 258 V.
        eps = 0.5
        for u in (200.0, 205.0, 209.0, 218.0, 222.0, 230.0, 238.0, 242.0, 256.0, 260.0, 270.0)
            @test piecewise_linear_value(u, vv_xs, vv_ys; epsilon=eps,
                                         encoding=:quadratic_spline) ==
                  piecewise_linear_value(u, vv_xs, vv_ys)
        end

        # Comparable to softplus: at a knot both hinges equal ε·ln 2. Volt-watt
        # at 253 V with ε = 1 V gives 1 − (0.8/7)·ln 2 for the spline. Softplus
        # differs only by the tail of the 260 V hinge, 7 V away, which the
        # spline does not have: (0.8/7)·ln(1 + e^(−7)).
        spline = piecewise_linear_value(253.0, xs, ys; epsilon=1.0,
                                        encoding=:quadratic_spline)
        @test spline ≈ 1.0 - (0.8 / 7) * log(2) rtol=RTOL_IDENTITY
        @test piecewise_linear_value(253.0, xs, ys; epsilon=1.0) ≈
              spline + (0.8 / 7) * log1p(exp(-7.0)) rtol=RTOL_IDENTITY

        # One-sided error 0 ≤ h − max(0, z) ≤ ε·ln 2 for a single hinge (curve
        # 0 → 1 on [0, 1], so f = max(0,u) − max(0,u−1)), attained at z = 0.
        eps = 0.1
        for u in range(-0.5, 0.5; length=101)
            e = piecewise_linear_value(u, [0.0, 1.0], [0.0, 1.0]; epsilon=eps,
                                       encoding=:quadratic_spline) - max(0.0, u)
            @test e >= 0.0
            @test e <= eps * log(2) * (1 + RTOL_IDENTITY)
        end
        @test piecewise_linear_value(0.0, [0.0, 1.0], [0.0, 1.0]; epsilon=eps,
                                     encoding=:quadratic_spline) ≈ eps * log(2) rtol=RTOL_IDENTITY

        # Continuous at the band edges: the quadratic meets 0 at z = −Δ and z at
        # z = +Δ.
        h(z) = piecewise_linear_value(z, [0.0, 1.0], [0.0, 1.0]; epsilon=eps,
                                      encoding=:quadratic_spline)
        Δ = halfwidth(eps)
        @test h(-Δ) == 0.0
        @test h(Δ) ≈ Δ rtol=RTOL_IDENTITY

        # Neighboring transition bands must not overlap: the closest volt-var
        # knots are 13 V apart (207–220), so 2Δ ≤ 13 V, i.e. ε ≤ 13/(8 ln 2).
        εmax = 13 / (8 * log(2))
        @test isfinite(piecewise_linear_value(213.5, vv_xs, vv_ys; epsilon=0.99εmax,
                                              encoding=:quadratic_spline))
        @test_throws ArgumentError piecewise_linear_value(
            213.5, vv_xs, vv_ys; epsilon=1.01εmax, encoding=:quadratic_spline)
    end

    @testset "cubic-spline numeric evaluation" begin
        # Two closed forms, independent of the implementation's branches. For
        # smoothing ε the cubic hinge has half-width Δ = 6ε·ln 2, so that its
        # peak error Δ/6 equals softplus' ε·ln 2. (1) The cubic B-spline
        # identity h(z) = [(z+Δ)³₊ − 2z³₊ + (z−Δ)³₊]/(6Δ²), with derivatives
        # obtained by differentiating it term by term. (2) The convolution of
        # max(0, ·) with the triangular density (Δ − |t|)/Δ² on [−Δ, Δ],
        # integrated by Simpson's rule between the integrand's breakpoints:
        # the integrand is a cubic there, which Simpson integrates exactly.
        halfwidth(ε) = 6ε * log(2)
        p(x, k) = max(0.0, x)^k
        bspline(z, Δ) = (p(z + Δ, 3) - 2p(z, 3) + p(z - Δ, 3)) / (6Δ^2)
        bspline_d1(z, Δ) = (p(z + Δ, 2) - 2p(z, 2) + p(z - Δ, 2)) / (2Δ^2)
        bspline_d2(z, Δ) = (p(z + Δ, 1) - 2p(z, 1) + p(z - Δ, 1)) / Δ^2
        function convolved(z, Δ)
            g(t) = max(0.0, z - t) * (Δ - abs(t)) / Δ^2
            cuts = sort!(unique!(vcat([-Δ, 0.0, Δ], filter(t -> -Δ < t < Δ, [z]))))
            return sum((b - a) / 6 * (g(a) + 4g((a + b) / 2) + g(b))
                       for (a, b) in zip(cuts[1:end-1], cuts[2:end]))
        end
        unit(z, eps) = piecewise_linear_value(z, [0.0, 1.0], [0.0, 1.0];
                                              epsilon=eps, encoding=:cubic_spline)
        # One hinge on [0, 1] is max(0,u) − max(0,u−1); with ε = 0.1 the
        # bands (±0.416) do not overlap, so on [−0.5, 0.5] only the first acts.
        eps = 0.1
        Δ = halfwidth(eps)
        for z in range(-0.5, 0.5; length=201)
            @test unit(z, eps) ≈ bspline(z, Δ) atol=RTOL_IDENTITY
            @test unit(z, eps) ≈ convolved(z, Δ) atol=RTOL_IDENTITY
            # The derivatives used by the registered operator: continuous
            # through −Δ, 0 and Δ, because the B-spline forms are.
            @test BMOPFTools._cubic_hinge_d1(z, Δ) ≈ bspline_d1(z, Δ) atol=RTOL_IDENTITY
            @test BMOPFTools._cubic_hinge_d2(z, Δ) ≈ bspline_d2(z, Δ) atol=RTOL_IDENTITY
            # One-sided error 0 ≤ h − max(0, z) ≤ ε·ln 2.
            e = unit(z, eps) - max(0.0, z)
            @test e >= 0.0
            @test e <= eps * log(2) * (1 + RTOL_IDENTITY)
        end
        # Peak error ε·ln 2 at the knot, the same as softplus and the
        # quadratic spline; the second derivative peaks there at 1/Δ.
        @test unit(0.0, eps) ≈ eps * log(2) rtol=RTOL_IDENTITY
        @test unit(0.0, eps) ≈ piecewise_linear_value(0.0, [0.0, 1.0], [0.0, 1.0];
            epsilon=eps, encoding=:quadratic_spline) rtol=RTOL_IDENTITY
        @test BMOPFTools._cubic_hinge_d2(0.0, Δ) ≈ 1 / Δ rtol=RTOL_IDENTITY
        # At the band edges the hinge, its slope and its curvature meet the
        # kinked hinge: second derivative zero on both sides.
        @test unit(-Δ, eps) == 0.0
        @test unit(Δ, eps) ≈ Δ rtol=RTOL_IDENTITY
        @test BMOPFTools._cubic_hinge_d2(-Δ, Δ) == 0.0
        @test BMOPFTools._cubic_hinge_d2(Δ, Δ) == 0.0

        # Exact outside the bands of the volt-var curve (±2.08 V at ε = 0.5 V),
        # and inside the wider cubic band where the quadratic spline is
        # already exact (1.5 V from 240 V: quadratic band ±1.39 V).
        for u in (200.0, 204.0, 210.0, 217.0, 223.0, 230.0, 237.0, 243.0, 255.0, 261.0, 270.0)
            @test piecewise_linear_value(u, vv_xs, vv_ys; epsilon=eps * 5,
                                         encoding=:cubic_spline) ==
                  piecewise_linear_value(u, vv_xs, vv_ys)
        end
        @test piecewise_linear_value(241.5, vv_xs, vv_ys; epsilon=0.5,
                                     encoding=:quadratic_spline) ==
              piecewise_linear_value(241.5, vv_xs, vv_ys)
        @test piecewise_linear_value(241.5, vv_xs, vv_ys; epsilon=0.5,
                                     encoding=:cubic_spline) !=
              piecewise_linear_value(241.5, vv_xs, vv_ys)

        # Bands must not overlap: 2Δ ≤ 13 V for the volt-var curve, i.e.
        # ε ≤ 13/(12 ln 2), a tighter limit than the quadratic spline's.
        εmax = 13 / (12 * log(2))
        @test isfinite(piecewise_linear_value(213.5, vv_xs, vv_ys; epsilon=0.99εmax,
                                              encoding=:cubic_spline))
        @test_throws ArgumentError piecewise_linear_value(
            213.5, vv_xs, vv_ys; epsilon=1.01εmax, encoding=:cubic_spline)
        @test isfinite(piecewise_linear_value(213.5, vv_xs, vv_ys; epsilon=1.01εmax,
                                              encoding=:quadratic_spline))
    end

    @testset "convex hull over a voltage interval" begin
        R = Rational{BigInt}
        f_exact(x) = piecewise_linear_value(x, vv_xs, vv_ys)
        # Every piece is on the correct side of every vertex, checked exactly,
        # and passes through its own vertices up to the outward rounding of
        # one slope and one intercept (a few ulps of the largest term).
        HULL_ROUNDING_RTOL = 16 * eps(1.0)
        function check_pieces(pieces, vertices, side)
            for (k, (a, b)) in enumerate(pieces)
                for (x, y) in vertices
                    gap = R(a) * R(x) + R(b) - R(y)
                    @test side === :upper ? gap >= 0 : gap <= 0
                end
                for (x, y) in vertices[k:k+1]
                    @test a * x + b ≈ y atol=HULL_ROUNDING_RTOL * max(abs(a * x), abs(b), 1.0)
                end
            end
        end

        # AS/NZS volt-var over the operating box [207, 258] V. Hand-derived:
        # the concave envelope skips the knot (220, 0), which lies below the
        # chord from (207, .44) to (240, 0); the convex envelope skips (240, 0),
        # which lies above the chord from (220, 0) to (258, −.6).
        hull = piecewise_linear_hull(vv_xs, vv_ys, 207.0, 258.0)
        @test hull.upper_vertices == [(207.0, 0.44), (240.0, 0.0), (258.0, -0.60)]
        @test hull.lower_vertices == [(207.0, 0.44), (220.0, 0.0), (258.0, -0.60)]
        check_pieces(hull.upper, hull.upper_vertices, :upper)
        check_pieces(hull.lower, hull.lower_vertices, :lower)
        # The curve lies inside: lower(x) ≤ f(x) ≤ upper(x) on the box.
        for x in range(207.0, 258.0; length=103)
            y = f_exact(x)
            tol = HULL_ROUNDING_RTOL * 300
            @test y <= minimum(a * x + b for (a, b) in hull.upper) + tol
            @test y >= maximum(a * x + b for (a, b) in hull.lower) - tol
        end

        # Volt-watt is concave on [207, 258] V: its upper hull IS the curve.
        vw = piecewise_linear_hull(xs, ys, 207.0, 258.0)
        @test vw.upper_vertices[1:2] == [(207.0, 1.0), (253.0, 1.0)]
        @test vw.upper_vertices[3][2] ≈ 1.0 - 0.8 * 5 / 7 rtol=RTOL_IDENTITY
        for x in range(207.0, 258.0; length=52)
            @test minimum(a * x + b for (a, b) in vw.upper) ≈
                  piecewise_linear_value(x, xs, ys) atol=HULL_ROUNDING_RTOL * 300
        end

        # Inside one linear segment the hull is that segment (exact relaxation).
        seg = piecewise_linear_hull(vv_xs, vv_ys, 242.0, 250.0)
        @test length(seg.upper) == 1 && length(seg.lower) == 1
        @test seg.upper[1][1] ≈ -0.6 / 18 rtol=RTOL_IDENTITY
        @test seg.lower[1][1] ≈ -0.6 / 18 rtol=RTOL_IDENTITY
        # Beyond the last breakpoint the curve is flat at −0.6.
        flat = piecewise_linear_hull(vv_xs, vv_ys, 260.0, 270.0)
        @test flat.upper == [(0.0, -0.6)] && flat.lower == [(0.0, -0.6)]
        # A degenerate interval is a single point.
        pt = piecewise_linear_hull(vv_xs, vv_ys, 230.0, 230.0)
        @test pt.upper == [(0.0, 0.0)] && pt.lower == [(0.0, 0.0)]
        @test pt.upper_vertices == [(230.0, 0.0)]
        # A point on a ramp: f(1) = 1/3 is not a Float64, so the two sides must
        # round apart, the upper piece at or above 1/3 and the lower at or below
        # (review regression: both used to be the nearest Float64, below 1/3).
        ramp = piecewise_linear_hull([0.0, 3.0], [0.0, 1.0], 1.0, 1.0)
        @test R(ramp.upper[1][2]) >= 1 // 3
        @test R(ramp.lower[1][2]) <= 1 // 3
        @test ramp.upper[1][2] == nextfloat(ramp.lower[1][2])
        @test ramp.upper[1][1] == 0.0 && ramp.lower[1][1] == 0.0

        @test_throws ArgumentError piecewise_linear_hull(vv_xs, vv_ys, 258.0, 207.0)
        @test_throws ArgumentError piecewise_linear_hull(vv_xs, vv_ys, -Inf, 207.0)
        @test_throws ArgumentError piecewise_linear_hull([1.0, 1.0], [0.0, 1.0], 0.0, 2.0)
    end

    @testset "staged OPF expression and operator cache" begin
        if !_HAS_JUMP_IPOPT
            @test_skip "JuMP/Ipopt not in load path — skipping expression tests"
        else
            net = Dict{String,Any}(
                "bus" => Dict{String,Any}(
                    "b" => Dict{String,Any}(
                        "terminal_names" => ["1", "n"],
                        "perfectly_grounded_terminals" => ["n"],
                    ),
                ),
            )

            epsilon = 0.05
            for mode in (:user_defined, :builtin)
                ctx = initialize_opf_model(net; per_unit=false, softplus=mode)
                model = opf_model(ctx)
                input = JuMP.@variable(model)

                expr = opf_piecewise_linear_expression(
                    ctx, input, xs, ys; epsilon=epsilon)
                observed = JuMP.value(_ -> 256.5, expr)
                expected = piecewise_linear_value(
                    256.5, xs, ys; epsilon=epsilon)
                @test observed ≈ expected rtol=1e-12

                # Repeating an epsilon reuses one operator; a new epsilon adds
                # one. This is the scaling-critical behavior of the context API.
                opf_piecewise_linear_expression(
                    ctx, input, [0.0, 1.0], [0.0, 1.0]; epsilon=epsilon)
                @test length(ctx.relu_ops) == 1
                opf_piecewise_linear_expression(
                    ctx, input, [0.0, 1.0], [0.0, 1.0]; epsilon=0.1)
                @test length(ctx.relu_ops) == 2

                @test_throws ArgumentError opf_piecewise_linear_expression(
                    ctx, input, xs, ys; epsilon=0.0)
                @test_throws ArgumentError opf_piecewise_linear_expression(
                    ctx, input, [1.0, 1.0], ys; epsilon=epsilon)
            end

            function contains_head(expr, head::Symbol)
                expr isa JuMP.GenericNonlinearExpr &&
                    (expr.head == head || any(
                        arg -> contains_head(arg, head), expr.args))
            end

            # `kcl_guard=false`: this context exists to inspect the emitted
            # expression and to hand it to a backend, not to model a network,
            # so the guard would fire before the solver is ever reached.
            # No optimizer: Ipopt would refuse the `logistic` node at build.
            swish_ctx = initialize_opf_model(
                net; per_unit=false, softplus=:swish, kcl_guard=false, optimizer=nothing)
            opfext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
            swish_input = JuMP.@variable(opf_model(swish_ctx))
            swish_expr = opf_piecewise_linear_expression(
                swish_ctx, swish_input, xs, ys; epsilon=epsilon)
            @test contains_head(swish_expr, :logistic)
            @test swish_ctx.relu_ops[epsilon] isa opfext.BuiltinSwish
            swish_provenance = opf_research_provenance(swish_ctx)
            @test swish_provenance["smoothing"]["softplus_mode"] == "swish"
            @test swish_provenance["smoothing"]["uses_native_logistic"] == true
            @test piecewise_linear_value(
                256.5, xs, ys; epsilon=epsilon, encoding=:swish) ≈
                  opfext.curve_value_smooth(
                      1.0, ((-0.8 / 7, 253.0), (0.8 / 7, 260.0)),
                      256.5, epsilon; encoding=:swish) rtol=1e-12

            @test_throws ArgumentError initialize_opf_model(
                net; per_unit=false, softplus=:unknown)

            # The `:logistic` operator head is deliberately backend-specific:
            # it is not one of MOI's default univariate operators, so a solver
            # that does not advertise it must reject the model outright rather
            # than silently solving something else. Pin that contract on the
            # default (Ipopt) backend — Gurobi's accepting path is covered by
            # `test/gurobi_engine_tests.jl`.
            @test !(:logistic in JuMP.MOI.Nonlinear.DEFAULT_UNIVARIATE_OPERATORS)
            let m = opf_model(swish_ctx)
                JuMP.@objective(m, Min, swish_expr)
                JuMP.set_optimizer(m, Ipopt.Optimizer)
                JuMP.set_silent(m)
                @test_throws JuMP.MOI.UnsupportedNonlinearOperator JuMP.optimize!(m)
            end

            flat_ctx = initialize_opf_model(net; per_unit=false)
            flat_input = JuMP.@variable(opf_model(flat_ctx))
            flat = opf_piecewise_linear_expression(
                flat_ctx, flat_input, [0.0, 1.0], [2.0, 2.0]; epsilon=0.1)
            @test flat == 2.0
            @test isempty(flat_ctx.relu_ops)
        end
    end
end

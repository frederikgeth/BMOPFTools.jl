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
        # Exact outside the transition bands: the same value as the kinked
        # curve, deadband and saturation included (a hinge returns 0 or z
        # there, so the two evaluations perform the same operations).
        eps = 2.0
        for u in (200.0, 205.0, 209.0, 218.0, 222.0, 230.0, 238.0, 242.0, 256.0, 260.0, 270.0)
            @test piecewise_linear_value(u, vv_xs, vv_ys; epsilon=eps,
                                         encoding=:quadratic_spline) ==
                  piecewise_linear_value(u, vv_xs, vv_ys)
        end

        # At a knot the hinge equals epsilon/4 (closed form (0 + ε)²/(4ε)):
        # volt-watt at 253 V with ε = 1 V gives 1 − (0.8/7)·(1/4).
        @test piecewise_linear_value(253.0, xs, ys; epsilon=1.0,
                                     encoding=:quadratic_spline) ≈
              1.0 - (0.8 / 7) / 4 rtol=RTOL_IDENTITY

        # One-sided error 0 ≤ h − max(0, z) ≤ ε/4 for a single hinge
        # (curve 0 → 1 on [0, 1], so f = max(0,u) − max(0,u−1)); the ε/4
        # comparison is exact in binary for ε = 1/4.
        eps = 0.25
        for u in range(-0.5, 0.5; length=101)
            e = piecewise_linear_value(u, [0.0, 1.0], [0.0, 1.0]; epsilon=eps,
                                       encoding=:quadratic_spline) - max(0.0, u)
            @test 0.0 <= e <= eps / 4
        end

        # Continuous at the band edges: the quadratic meets 0 at z = −ε and z at
        # z = +ε.
        h(z) = piecewise_linear_value(z, [0.0, 1.0], [0.0, 1.0]; epsilon=eps,
                                      encoding=:quadratic_spline)
        @test h(-eps) == 0.0
        @test h(eps) == eps

        # Neighboring transition bands must not overlap: the closest volt-var
        # knots are 13 V apart (207–220), so ε = 6.5 V is the largest width.
        @test isfinite(piecewise_linear_value(213.5, vv_xs, vv_ys; epsilon=6.5,
                                              encoding=:quadratic_spline))
        @test_throws ArgumentError piecewise_linear_value(
            213.5, vv_xs, vv_ys; epsilon=nextfloat(6.5), encoding=:quadratic_spline)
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
            swish_ctx = initialize_opf_model(
                net; per_unit=false, softplus=:swish, kcl_guard=false)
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

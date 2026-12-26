# Volt-var / Volt-watt droop encodings in the OPF and power flow
# (`droop_encoding = :quadratic_spline` and `:cubic_spline`).
#
# Expected values are closed forms of the AS/NZS 4777.2 curves at a stiff
# source, evaluated here independently of the implementation: a single
# inverter at the source bus sees exactly the source voltage, so its Q (or its
# volt-watt cap) is the curve evaluated at that voltage.

using Test, BMOPFTools, JuMP, Ipopt, JSON3

# A stiff single-bus case: source at `voltage`, one PV unit behind it.
function droop_net(; voltage, topology="SINGLE_PHASE", p=0.0, vw=true, vv=true)
    net = JSON3.read(read(joinpath(@__DIR__, "data", "pf_ibr_droop",
                                  "rating_base.json"), String), Dict{String,Any})
    phases = topology == "SINGLE_PHASE" ? ["a"] : ["a", "b", "c"]
    net["bus"]["b"]["terminal_names"] = vcat(phases, ["n"])
    source = net["voltage_source"]["source"]
    source["terminal_map"] = phases
    source["v_magnitude"] = fill(voltage, length(phases))
    source["v_angle"] = length(phases) == 1 ? [0.0] : [0.0, -2pi/3, 2pi/3]
    inv = net["ibr"]["pv"]
    inv["topology"] = topology
    inv["terminal_map"] = vcat(phases, ["n"])
    for (field, value) in (("p_min", p), ("p_max", p), ("s_max", 6000.0))
        inv[field] = fill(value, length(phases))
    end
    delete!(inv, "i_max")
    vv || delete!(net["control_profile"]["aus_a"], "volt_var")
    vw || delete!(net["control_profile"]["aus_a"], "volt_watt")
    return net
end

# Independent hinges. The engine's smoothing ε is relative to the mean
# breakpoint of each curve (documented `volt_var_watt_eps` semantics); the
# spline's transition half-width is 4·ln2·ε.
const DROOP_REL_EPS = 2e-3
droop_abs_eps(bps) = DROOP_REL_EPS * sum(bps) / length(bps)
function spline_hinge(z, ε)
    w = 4 * log(2) * ε
    z <= -w ? 0.0 : (z >= w ? z : (z + w)^2 / (4w))
end
# The cubic spline's transition half-width is 6·ln2·ε (same peak error).
function cubic_hinge(z, ε)
    w = 6 * log(2) * ε
    z <= -w ? 0.0 : z >= w ? z : z <= 0 ? (z + w)^3 / (6w^2) : z + (w - z)^3 / (6w^2)
end
softplus_hinge(z, ε) = max(z, 0.0) + ε * log1p(exp(-abs(z) / ε))
const VV_BPS = (207.0, 220.0, 240.0, 258.0)
const VW_BPS = (253.0, 260.0)
volt_var(U, h) = (ε = droop_abs_eps(VV_BPS);
    6000 * (0.44 - 0.44/13 * (h(U - 207, ε) - h(U - 220, ε)) -
                    0.6/18 * (h(U - 240, ε) - h(U - 258, ε))))
volt_watt_cap(U, h) = (ε = droop_abs_eps(VW_BPS);
    6000 * (1 - 0.8/7 * (h(U - 253, ε) - h(U - 260, ε))))

# Ipopt converges to 1e-10 on per-unit rows of order one, which is about 1e-6
# VA on the 6 kVA unit; 1e-3 W/var is a margin of three orders of magnitude.
const DROOP_ENCODING_ATOL_VA = 1e-3
const DROOP_SOLVER = ("tol" => 1e-10, "constr_viol_tol" => 1e-10,
                      "bound_relax_factor" => 0.0, "print_level" => 0)

@testset "Droop encodings: softplus error of a Volt-watt cap (PSK-000013)" begin
    # The table of docs/src/relu_softplus_encoding.md, §6, by hand for the AS/NZS
    # ramp (253 V, 1) to (260 V, 0.2): ε = 2e-3 · 256.5 = 0.513 V, slope 0.8/7 per
    # volt, and hinge error ε·log(1 + exp(−|z|/ε)).
    ε = 2e-3 * (253 + 260) / 2
    e(z) = ε * log(1 + exp(-abs(z) / ε))
    difference(U) = 0.8 / 7 * (e(U - 260) - e(U - 253))
    curve(U) = clamp(1 - 0.8 / 7 * (U - 253), 0.2, 1.0)
    # The printed table has three decimals.
    for (U, cap) in ((253.0, 0.959), (256.5, 0.6), (260.0, 0.241), (261.0, 0.208), (262.0, 0.201))
        @test round(curve(U) + difference(U); digits=3) == cap
        @test piecewise_linear_value(U, [253.0, 260.0], [1.0, 0.2]; epsilon=ε) ≈
              curve(U) + difference(U) rtol=RTOL_IDENTITY
    end
    # The cap is tighter than the curve at the start of the ramp and looser at the end.
    @test difference(253.0) < 0 < difference(260.0)

    # The OPF applies this cap: at a stiff 260 V a 6 kVA unit that maximizes its
    # export reaches 0.24064 of its rating, not the curve's 0.2.
    @test curve(260.0) + difference(260.0) ≈ 0.24064 atol=5e-6      # printed digits
    for per_unit in (true, false)
        net = droop_net(; voltage=260.0, vv=false)
        merge!(net["ibr"]["pv"], Dict{String,Any}("p_min" => [0.0], "p_max" => [6000.0],
                                                  "q_min" => [0.0], "q_max" => [0.0]))
        net["voltage_source"]["source"]["cost"] = [1.0]   # maximize export
        result = solve_opf(net; per_unit, solver_options=DROOP_SOLVER)
        @test result["termination_status"] in SOLVED_STATUSES
        @test result["ibr"]["pv"]["a"]["pg"] ≈ 6000 * (curve(260.0) + difference(260.0)) atol=DROOP_ENCODING_ATOL_VA
    end

    # The error at 260 V is proportional to ε up to about volt_var_watt_eps = 5e-3
    # and falls behind beyond it.
    at_260(eps) = (ε′ = eps * 256.5; 0.8 / 7 * (ε′ * log(2) - ε′ * log(1 + exp(-7 / ε′))))
    linear(eps) = at_260(2e-3) * eps / 2e-3
    @test at_260(2e-3) ≈ difference(260.0) rtol=RTOL_IDENTITY
    @test 0.99 * linear(5e-3) < at_260(5e-3) < linear(5e-3)
    @test round(at_260(2e-4); digits=3) == 0.004
    @test round(at_260(2e-2); digits=3) == 0.273 && round(linear(2e-2); digits=3) == 0.406
end

@testset "Droop encodings: quadratic spline (PSK-000013)" begin
    @testset "Volt-var in the power flow, against the closed form" begin
        # 230 V: deadband, 250 V: on the absorbing slope beyond the bands (the
        # spline is the kinked curve there), 240.5 V: inside the 240 V band.
        for topology in ("SINGLE_PHASE", "FOUR_LEG"), per_unit in (false, true),
            voltage in (230.0, 250.0, 240.5)
            net = droop_net(; voltage, topology, vw=false)
            result = solve_pf(net; per_unit, droop_encoding=:quadratic_spline,
                              solver_options=DROOP_SOLVER)
            @test result["termination_status"] in SOLVED_STATUSES
            expected = volt_var(voltage, spline_hinge)
            for phase in net["voltage_source"]["source"]["terminal_map"]
                @test result["ibr"]["pv"][phase]["qg"] ≈ expected atol=DROOP_ENCODING_ATOL_VA
            end
        end
        # The closed form itself: on the slope the spline is the kinked curve,
        # −0.6/18 · 10 V of 6 kVA; inside the band it differs from softplus
        # by more than the solver tolerance, so the encodings are told apart.
        @test volt_var(250.0, spline_hinge) ≈ -2000.0 rtol=RTOL_IDENTITY
        @test abs(volt_var(240.5, spline_hinge) - volt_var(240.5, softplus_hinge)) >
              1000 * DROOP_ENCODING_ATOL_VA
        net = droop_net(; voltage=240.5, vw=false)
        softplus = solve_pf(net; solver_options=DROOP_SOLVER)
        @test softplus["ibr"]["pv"]["a"]["qg"] ≈ volt_var(240.5, softplus_hinge) atol=DROOP_ENCODING_ATOL_VA
    end

    @testset "Volt-watt cap in the OPF is exact outside the bands" begin
        # At 255 V the unit is 2 V above the 253 V knot and 5 V below 260 V,
        # outside both spline bands (half-width 4·ln2·0.513 V = 1.42 V): the
        # cap is the kinked value 6000·(1 − 0.8/7·2). Softplus keeps a tail.
        U = 255.0
        kinked = 6000 * (1 - 0.8 / 7 * 2)
        @test volt_watt_cap(U, spline_hinge) ≈ kinked rtol=RTOL_IDENTITY
        @test abs(volt_watt_cap(U, softplus_hinge) - kinked) > 1000 * DROOP_ENCODING_ATOL_VA
        for (encoding, softplus, expected) in (
                (:quadratic_spline, :user_defined, kinked),
                (:quadratic_spline, :builtin, kinked),
                (:softplus, :user_defined, volt_watt_cap(U, softplus_hinge)))
            net = droop_net(; voltage=U, vv=false)
            inv = net["ibr"]["pv"]
            inv["p_min"] = [0.0]; inv["p_max"] = [6000.0]
            inv["q_min"] = [0.0]; inv["q_max"] = [0.0]
            net["voltage_source"]["source"]["cost"] = [1.0]   # maximize export
            result = solve_opf(net; droop_encoding=encoding, softplus,
                               solver_options=DROOP_SOLVER)
            @test result["termination_status"] in SOLVED_STATUSES
            @test result["ibr"]["pv"]["a"]["pg"] ≈ expected atol=DROOP_ENCODING_ATOL_VA
            row = result["modeled_volt_watt"]["pv"]["1"]
            @test row["mode"] == (encoding === :quadratic_spline ? "quadratic_spline" :
                                  string(softplus))
            # The solution check reconstructs the modeled cap from the
            # serialized evidence alone.
            @test BMOPFTools._modeled_volt_watt_cap(row, U) ≈ expected atol=DROOP_ENCODING_ATOL_VA
            restored = JSON3.read(JSON3.write(result), Dict{String,Any})
            @test restored["modeled_volt_watt"] == result["modeled_volt_watt"]
        end
    end

    @testset "Provenance records the encoding" begin
        net = droop_net(; voltage=250.0, vw=false)
        ctx = build_opf_model(net; droop_encoding=:quadratic_spline, kcl_guard=false)
        smoothing = opf_research_provenance(ctx)["smoothing"]
        @test smoothing["droop_encoding"] == "quadratic_spline"
        @test smoothing["softplus_mode"] == "user_defined"
        ctx = build_opf_model(net; kcl_guard=false)
        @test opf_research_provenance(ctx)["smoothing"]["droop_encoding"] == "softplus"
        ctx = build_opf_model(net; softplus=:swish, kcl_guard=false, optimizer=nothing)
        @test opf_research_provenance(ctx)["smoothing"]["droop_encoding"] == "swish"
    end

    @testset "Swish is refused up front without a native logistic" begin
        # Ipopt lists its nonlinear operators, and `:logistic` is not among
        # them: the build is refused, not left to fail in MOI's parser.
        net = droop_net(; voltage=250.0, vw=false)
        @test !(:logistic in JuMP.MOI.get(JuMP.Model(Ipopt.Optimizer),
                                          JuMP.MOI.ListOfSupportedNonlinearOperators()))
        for encoding_kw in ((droop_encoding=:swish,), (softplus=:swish,))
            @test_throws ArgumentError solve_pf(net; encoding_kw...)
            @test_throws ArgumentError solve_opf(net; encoding_kw...)
            @test_throws ArgumentError build_opf_model(net; kcl_guard=false, encoding_kw...)
        end
        # With no optimizer attached the backend is unknown, so the build is
        # allowed (the expression keeps its `logistic` node).
        ctx = build_opf_model(net; droop_encoding=:swish, kcl_guard=false, optimizer=nothing)
        @test opf_research_provenance(ctx)["smoothing"]["uses_native_logistic"]
        # Curves without a smooth hinge are unaffected.
        @test solve_opf(droop_net(; voltage=250.0, vw=false, vv=false);
                        droop_encoding=:swish)["termination_status"] in SOLVED_STATUSES
    end

    @testset "Invalid encodings and overlapping bands are refused" begin
        net = droop_net(; voltage=250.0)
        @test_throws ArgumentError build_opf_model(net; droop_encoding=:unknown,
                                                   kcl_guard=false)
        @test_throws ArgumentError build_opf_model(net; softplus=:swish,
            droop_encoding=:quadratic_spline, kcl_guard=false)
        # Bands must not overlap: 2·4·ln2·ε at most the closest knot spacing.
        # Volt-var knots are 13 V apart (ε ≤ 2.344 V, 1.0136 % of the
        # 231.25 V mean breakpoint); volt-watt knots 7 V apart (ε ≤ 1.262 V,
        # 0.4921 % of 256.5 V). Each is checked on its own curve.
        for (vv, vw, ok, bad) in ((true, false, 0.0100, 0.0103),
                                  (false, true, 0.0049, 0.0050))
            net = droop_net(; voltage=250.0, vv, vw)
            @test_throws ArgumentError build_opf_model(net;
                droop_encoding=:quadratic_spline, volt_var_watt_eps=bad, kcl_guard=false)
            ctx = build_opf_model(net; droop_encoding=:quadratic_spline,
                                  volt_var_watt_eps=ok, kcl_guard=false)
            @test opf_research_provenance(ctx)["smoothing"]["droop_encoding"] ==
                  "quadratic_spline"
        end
    end

    @testset "Live breakpoints keep the spline spacing (review)" begin
        # The volt-watt knots are 253 and 260 V; the second is supplied as a
        # JuMP parameter. With ε = 0.2 % of the 256.5 V mean breakpoint the
        # spline half-width is 4·ln2·0.513 V = 1.42 V, so knots closer than
        # 2.84 V must be refused at build and kept apart on later updates.
        key = OpfCoefficientKey(:controller, :control_profile, "aus_a",
                                :volt_watt_breakpoints, 2)
        function live_case(value; encoding)
            net = droop_net(; voltage=255.0, vv=false)
            inv = net["ibr"]["pv"]
            inv["p_min"] = [0.0]; inv["p_max"] = [6000.0]
            inv["q_min"] = [0.0]; inv["q_max"] = [0.0]
            net["voltage_source"]["source"]["cost"] = [1.0]
            model = JuMP.Model(Ipopt.Optimizer)
            set_silent(model)
            knot = JuMP.@variable(model, set=JuMP.Parameter(value), base_name="vw_knot_2")
            spec = OpfBuildSpec(coefficient_providers=Dict(
                key => OpfCoefficientProvider(:SplineSpacing, (ctx, k, default) -> knot)))
            ctx = build_opf_model(net; model, per_unit=false, build_spec=spec,
                                  droop_encoding=encoding)
            return ctx, knot
        end
        # Too close at build: the spline refuses, softplus (no band) accepts.
        @test_throws ArgumentError live_case(253.5; encoding=:quadratic_spline)
        ctx, _ = live_case(253.5; encoding=:softplus)
        @test ctx isa Any
        # Accepted at the nominal spacing, then an update across the 2.84 V
        # threshold makes the solve infeasible rather than changing the curve.
        ctx, knot = live_case(260.0; encoding=:quadratic_spline)
        optimize_opf!(ctx)
        @test string(termination_status(opf_model(ctx))) in SOLVED_STATUSES
        JuMP.set_parameter_value(knot, 255.0)          # 2.0 V from 253 V
        JuMP.optimize!(opf_model(ctx))
        @test !(string(termination_status(opf_model(ctx))) in SOLVED_STATUSES)
        JuMP.set_parameter_value(knot, 256.0)          # 3.0 V: spacing restored
        JuMP.optimize!(opf_model(ctx))
        @test string(termination_status(opf_model(ctx))) in SOLVED_STATUSES
    end

    @testset "The global bound refuses the spline's nonlinear rows" begin
        net = droop_net(; voltage=250.0, vw=false)
        ctx = build_opf_model(net; droop_encoding=:quadratic_spline,
                              optimizer=Ipopt.Optimizer)
        set_silent(opf_model(ctx))
        optimize_opf!(ctx)
        b = BMOPFTools.bound_opf_global_optimum(ctx)
        @test b.status == :inapplicable
        @test any(f -> f.code == "I.GLOBAL.NOT_APPLICABLE", b.findings)
    end
end

@testset "Droop encodings: cubic spline (PSK-000013)" begin
    @testset "Cubic: volt-var in the power flow, against the closed form" begin
        # At the default ε = 0.2 % of the 231.25 V mean breakpoint (0.4625 V)
        # the cubic band is ±6·ln2·0.4625 V = ±1.92 V. 230 V: deadband; 250 V:
        # on the slope beyond the bands; 241 V: inside the 240 V band.
        for topology in ("SINGLE_PHASE", "FOUR_LEG"), per_unit in (false, true),
            voltage in (230.0, 250.0, 241.0)
            net = droop_net(; voltage, topology, vw=false)
            result = solve_pf(net; per_unit, droop_encoding=:cubic_spline,
                              solver_options=DROOP_SOLVER)
            @test result["termination_status"] in SOLVED_STATUSES
            expected = volt_var(voltage, cubic_hinge)
            for phase in net["voltage_source"]["source"]["terminal_map"]
                @test result["ibr"]["pv"][phase]["qg"] ≈ expected atol=DROOP_ENCODING_ATOL_VA
            end
        end
        # On the slope the cubic is the kinked curve; inside the band it
        # differs from both the quadratic spline and softplus by more than the
        # solver tolerance, so the three encodings are told apart.
        @test volt_var(250.0, cubic_hinge) ≈ -2000.0 rtol=RTOL_IDENTITY
        @test abs(volt_var(241.0, cubic_hinge) - volt_var(241.0, spline_hinge)) >
              1000 * DROOP_ENCODING_ATOL_VA
        @test abs(volt_var(241.0, cubic_hinge) - volt_var(241.0, softplus_hinge)) >
              1000 * DROOP_ENCODING_ATOL_VA
    end

    @testset "Cubic: volt-watt cap in the OPF is exact outside the bands" begin
        # At 255.5 V the unit is 2.5 V above the 253 V knot and 4.5 V below
        # 260 V, outside both cubic bands (half-width 6·ln2·0.513 V = 2.13 V):
        # the cap is the kinked value 6000·(1 − 0.8/7·2.5).
        U = 255.5
        kinked = 6000 * (1 - 0.8 / 7 * 2.5)
        @test volt_watt_cap(U, cubic_hinge) ≈ kinked rtol=RTOL_IDENTITY
        for softplus in (:user_defined, :builtin)
            net = droop_net(; voltage=U, vv=false)
            inv = net["ibr"]["pv"]
            inv["p_min"] = [0.0]; inv["p_max"] = [6000.0]
            inv["q_min"] = [0.0]; inv["q_max"] = [0.0]
            net["voltage_source"]["source"]["cost"] = [1.0]   # maximize export
            result = solve_opf(net; droop_encoding=:cubic_spline, softplus,
                               solver_options=DROOP_SOLVER)
            @test result["termination_status"] in SOLVED_STATUSES
            @test result["ibr"]["pv"]["a"]["pg"] ≈ kinked atol=DROOP_ENCODING_ATOL_VA
            row = result["modeled_volt_watt"]["pv"]["1"]
            @test row["mode"] == "cubic_spline"
            @test BMOPFTools._modeled_volt_watt_cap(row, U) ≈ kinked atol=DROOP_ENCODING_ATOL_VA
            # Inside a band the reconstruction follows the cubic closed form.
            @test BMOPFTools._modeled_volt_watt_cap(row, 254.0) ≈
                  volt_watt_cap(254.0, cubic_hinge) atol=DROOP_ENCODING_ATOL_VA
            restored = JSON3.read(JSON3.write(result), Dict{String,Any})
            @test restored["modeled_volt_watt"] == result["modeled_volt_watt"]
        end
    end

    @testset "Provenance and sensitivity qualifications record the encoding" begin
        net = droop_net(; voltage=250.0, vw=false)
        for (softplus, mode) in ((:user_defined, "user_defined"), (:builtin, "builtin"))
            ctx = build_opf_model(net; droop_encoding=:cubic_spline, softplus,
                                  kcl_guard=false)
            smoothing = opf_research_provenance(ctx)["smoothing"]
            @test smoothing["droop_encoding"] == "cubic_spline"
            @test smoothing["softplus_mode"] == mode
        end
        # A solved model's differentiability report states the smoothness.
        ctx = build_opf_model(net; droop_encoding=:cubic_spline,
                              optimizer=Ipopt.Optimizer)
        set_silent(opf_model(ctx))
        optimize_opf!(ctx)
        report = opf_differentiability_report(ctx)
        @test any(q -> occursin("cubic-spline", q) &&
                       occursin("twice continuously differentiable", q),
                  report.qualifications)
    end

    @testset "Invalid combinations and overlapping bands are refused" begin
        net = droop_net(; voltage=250.0)
        @test_throws ArgumentError build_opf_model(net; softplus=:swish,
            droop_encoding=:cubic_spline, kcl_guard=false)
        # Bands must not overlap: 2·6·ln2·ε at most the closest knot spacing.
        # Volt-var knots are 13 V apart (ε ≤ 1.563 V, 0.6759 % of 231.25 V);
        # volt-watt knots 7 V apart (ε ≤ 0.8416 V, 0.3281 % of 256.5 V).
        for (vv, vw, ok, bad) in ((true, false, 0.0067, 0.0068),
                                  (false, true, 0.0032, 0.0033))
            net = droop_net(; voltage=250.0, vv, vw)
            @test_throws ArgumentError build_opf_model(net;
                droop_encoding=:cubic_spline, volt_var_watt_eps=bad, kcl_guard=false)
            ctx = build_opf_model(net; droop_encoding=:cubic_spline,
                                  volt_var_watt_eps=ok, kcl_guard=false)
            @test opf_research_provenance(ctx)["smoothing"]["droop_encoding"] ==
                  "cubic_spline"
        end
    end

    @testset "Live breakpoints keep the cubic spacing" begin
        # Cubic half-width at ε = 0.513 V is 2.13 V: knots closer than 4.27 V
        # are refused at build (3 V passes the quadratic's 2.84 V) and kept
        # apart on later updates.
        key = OpfCoefficientKey(:controller, :control_profile, "aus_a",
                                :volt_watt_breakpoints, 2)
        function live_case(value; encoding)
            net = droop_net(; voltage=255.5, vv=false)
            inv = net["ibr"]["pv"]
            inv["p_min"] = [0.0]; inv["p_max"] = [6000.0]
            inv["q_min"] = [0.0]; inv["q_max"] = [0.0]
            net["voltage_source"]["source"]["cost"] = [1.0]
            model = JuMP.Model(Ipopt.Optimizer)
            set_silent(model)
            knot = JuMP.@variable(model, set=JuMP.Parameter(value), base_name="vw_knot_2")
            spec = OpfBuildSpec(coefficient_providers=Dict(
                key => OpfCoefficientProvider(:CubicSpacing, (ctx, k, default) -> knot)))
            ctx = build_opf_model(net; model, per_unit=false, build_spec=spec,
                                  droop_encoding=encoding)
            return ctx, knot
        end
        @test_throws ArgumentError live_case(256.0; encoding=:cubic_spline)
        ctx, _ = live_case(256.0; encoding=:quadratic_spline)
        @test ctx isa Any
        ctx, knot = live_case(260.0; encoding=:cubic_spline)
        optimize_opf!(ctx)
        @test string(termination_status(opf_model(ctx))) in SOLVED_STATUSES
        JuMP.set_parameter_value(knot, 257.0)          # 4.0 V from 253 V
        JuMP.optimize!(opf_model(ctx))
        @test !(string(termination_status(opf_model(ctx))) in SOLVED_STATUSES)
        JuMP.set_parameter_value(knot, 258.0)          # 5.0 V: spacing restored
        JuMP.optimize!(opf_model(ctx))
        @test string(termination_status(opf_model(ctx))) in SOLVED_STATUSES
    end

    @testset "The global bound refuses the cubic's nonlinear rows" begin
        net = droop_net(; voltage=250.0, vw=false)
        ctx = build_opf_model(net; droop_encoding=:cubic_spline,
                              optimizer=Ipopt.Optimizer)
        set_silent(opf_model(ctx))
        optimize_opf!(ctx)
        b = BMOPFTools.bound_opf_global_optimum(ctx)
        @test b.status == :inapplicable
        @test any(f -> f.code == "I.GLOBAL.NOT_APPLICABLE", b.findings)
    end
end

# Two buses: the source fixes `src`; the PV unit sits at `b`, behind a short
# line, where the phase-to-neutral limits [207, 258] V give the hull its
# voltage window (a source-fixed terminal carries no limit row).
function hull_net(; voltage, vv=true, vw=true, limits=true, p=(0.0, 0.0), q=nothing,
                  window=(207.0, 258.0))
    lc = Dict{String,Any}()
    for i in 1:2, j in 1:2
        lc["R_series_$(i)_$(j)"] = i == j ? 2.5e-4 : 5e-5
        lc["X_series_$(i)_$(j)"] = i == j ? 2.5e-4 : 1e-4
    end
    bus_b = Dict{String,Any}("terminal_names" => ["a", "n"],
                             "perfectly_grounded_terminals" => ["n"])
    limits && (bus_b["vpn_min"] = [window[1]]; bus_b["vpn_max"] = [window[2]])
    profile = Dict{String,Any}()
    vv && (profile["volt_var"] = Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
        "breakpoints" => [207.0, 220.0, 240.0, 258.0], "q_limits" => [-0.6, 0.44],
        "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX"))
    vw && (profile["volt_watt"] = Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
        "breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0],
        "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX"))
    inv = Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "n"],
        "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [6000.0],
        "p_min" => [p[1]], "p_max" => [p[2]], "control_profile" => "aus_a")
    q === nothing || (inv["q_min"] = [q[1]]; inv["q_max"] = [q[2]])
    return Dict{String,Any}(
        "bus" => Dict{String,Any}("src" => Dict{String,Any}("terminal_names" => ["a", "n"],
                                     "perfectly_grounded_terminals" => ["n"]),
                                  "b" => bus_b),
        "voltage_source" => Dict{String,Any}("source" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["a"], "v_magnitude" => [voltage], "v_angle" => [0.0],
            "cost" => [1.0])),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src",
            "bus_to" => "b", "terminal_map_from" => ["a", "n"],
            "terminal_map_to" => ["a", "n"], "linecode" => "lc", "length" => 10.0)),
        "ibr" => Dict{String,Any}("pv" => inv),
        "control_profile" => Dict{String,Any}("aus_a" => profile))
end

# Reactive power of the unit, as a model object, for objectives that probe the
# relaxed set from both sides.
pv_q(ctx) = opf_object(ctx, opf_ibr_power_key("pv", 1; component=:reactive))

@testset "Droop encodings: convex hull (PSK-000013)" begin
    @testset "Volt-watt: the hull is exact on the window (concave curve)" begin
        # Over [207, 258] V the volt-watt curve is concave (its 260 V corner
        # lies above the window), so its hypograph hull is the curve itself.
        for per_unit in (false, true)
            net = hull_net(; voltage=255.0, vv=false, p=(0.0, 6000.0), q=(0.0, 0.0))
            result = solve_opf(net; per_unit, droop_encoding=:convex_hull,
                               solver_options=DROOP_SOLVER)
            @test result["termination_status"] in SOLVED_STATUSES
            row = result["droop_relaxation"]["pv"]["1"]["volt_watt"]
            U = row["monitored_voltage_V"]
            # The window is the limit rows' [207, 258] V, widened by one ulp
            # (the stored row is U² ≤ fl(hi²)).
            @test row["voltage_window_V"] ≈ [207.0, 258.0] rtol=RTOL_IDENTITY
            @test 253.0 < U < 258.0
            # Closed form of the cap on the ramp, at the solved voltage.
            @test result["ibr"]["pv"]["a"]["pg"] ≈ 6000 * (1 - 0.8/7 * (U - 253)) atol=DROOP_ENCODING_ATOL_VA
            @test row["excess_W"] <= DROOP_ENCODING_ATOL_VA
            restored = JSON3.read(JSON3.write(result), Dict{String,Any})
            @test restored["droop_relaxation"] == result["droop_relaxation"]
        end
        # The hull model is a QCQP: the global lower bound accepts it.
        net = hull_net(; voltage=255.0, vv=false, p=(0.0, 6000.0), q=(0.0, 0.0))
        ctx = build_opf_model(net; droop_encoding=:convex_hull, per_unit=false)
        for (k, v) in SOLVER_TIGHT
            set_attribute(opf_model(ctx), k, v)
        end
        optimize_opf!(ctx)
        @test BMOPFTools.bound_opf_global_optimum(ctx).status == :bounded
    end

    @testset "Volt-var: both envelopes, probed from each side" begin
        # Hand-derived envelopes of the AS/NZS volt-var curve over [207, 258] V:
        # upper (207, .44)–(240, 0)–(258, −.6), lower (207, .44)–(220, 0)–(258, −.6).
        # Near 230 V, maximizing Q reaches the upper piece .44·(240 − U)/33 and
        # minimizing reaches the lower piece −.6·(U − 220)/38, both of 6 kVA;
        # the exact law there is the deadband, Q = 0.
        for (sense, envelope) in ((:max, U -> 6000 * 0.44 * (240 - U) / 33),
                                  (:min, U -> -6000 * 0.6 * (U - 220) / 38))
            net = hull_net(; voltage=230.0, vw=false)
            result = solve_opf(net; droop_encoding=:convex_hull, solver_options=DROOP_SOLVER,
                model_hook! = ctx -> sense === :max ?
                    @objective(opf_model(ctx), Max, pv_q(ctx)) :
                    @objective(opf_model(ctx), Min, pv_q(ctx)))
            @test result["termination_status"] in SOLVED_STATUSES
            row = result["droop_relaxation"]["pv"]["1"]["volt_var"]
            U = row["monitored_voltage_V"]
            @test 220.0 < U < 240.0
            q = result["ibr"]["pv"]["a"]["qg"]
            @test q ≈ envelope(U) atol=DROOP_ENCODING_ATOL_VA
            @test row["law_q_var"] ≈ 0.0 atol=DROOP_ENCODING_ATOL_VA      # deadband
            @test row["deviation_var"] ≈ q atol=DROOP_ENCODING_ATOL_VA
        end
    end

    @testset "Without a voltage limit the hull is the curve's range" begin
        for (sense, expected) in ((:max, 6000 * 0.44), (:min, -6000 * 0.6))
            net = hull_net(; voltage=230.0, vw=false, limits=false)
            result = @test_logs (:warn, r"no voltage limit") match_mode=:any solve_opf(
                net; droop_encoding=:convex_hull, solver_options=DROOP_SOLVER,
                model_hook! = ctx -> sense === :max ?
                    @objective(opf_model(ctx), Max, pv_q(ctx)) :
                    @objective(opf_model(ctx), Min, pv_q(ctx)))
            @test result["ibr"]["pv"]["a"]["qg"] ≈ expected atol=DROOP_ENCODING_ATOL_VA
            @test result["droop_relaxation"]["pv"]["1"]["volt_var"]["voltage_window_V"] === nothing
        end
    end

    @testset "Stored hull rows contain the declared law exactly (review)" begin
        # Read the rows back from the model snapshot (the coefficients as
        # stored) and check every vertex of the DECLARED curve, in exact
        # rationals: the SI breakpoints scaled by the bus voltage base, the
        # ordinates as written in the profile, the 6 kVA rating scaled by the
        # power base. Review witness: window 220–240 V, U = 240 V, Q = 0.
        R = Rational{BigInt}
        VV = (R.([207.0, 220.0, 240.0, 258.0]), R.([0.44, 0.0, 0.0, -0.60]))
        VW = (R.([253.0, 260.0]), R.([1.0, 0.2]))
        function declared(curve, x)        # exact, clamped, in SI volts
            xs, ys = curve
            x <= xs[1] && return ys[1]
            x >= xs[end] && return ys[end]
            k = searchsortedlast(xs, x)
            ys[k] + (ys[k+1] - ys[k]) * (x - xs[k]) / (xs[k+1] - xs[k])
        end
        for per_unit in (false, true), window in ((220.0, 240.0), (207.0, 258.0), (230.0, 250.0))
            net = hull_net(; voltage=230.0, window, p=(0.0, 6000.0))
            ctx = build_opf_model(net; droop_encoding=:convex_hull, per_unit,
                                  optimizer=Ipopt.Optimizer)
            enforce_kcl!(ctx)
            snap = Base.get_extension(BMOPFTools, :BMOPFOpfExt)._qcqp_snapshot(ctx)
            bases = opf_coordinate_bases(ctx, "b")
            vb, sb = R(bases.voltage), R(bases.power)
            u = opf_object(ctx, opf_ibr_voltage_magnitude_key("pv", 1;
                           reference=:single_diff, controller=:single))
            iu = snap.index[u]
            for (curve, families) in ((VV, (:ibr_q_volt_var_hull_upper, :ibr_q_volt_var_hull_lower)),
                                      (VW, (:ibr_p_volt_watt_hull,)))
                # Declared vertices inside the window, in model units.
                xs = sort!(unique!(vcat(R(window[1]), R(window[2]),
                                        filter(x -> window[1] < x < window[2], curve[1]))))
                verts = [(x / vb, declared(curve, x) * R(6000) / sb) for x in xs]
                for family in families, key in opf_object_keys(ctx; kind=:constraint)
                    key.family == family || continue
                    row = only(r for r in snap.rows if r.ref == opf_object(ctx, key))
                    α = R(row.poly.a[iu])                 # stored coefficient of U
                    c = R(row.poly.constant)
                    for (U, Y) in verts
                        # The row reads Y + α·U + c ∈ [lo, hi] at a declared vertex.
                        lhs = Y + α * U + c
                        isfinite(row.hi) && @test lhs <= R(row.hi)
                        isfinite(row.lo) && @test lhs >= R(row.lo)
                    end
                end
            end
        end
    end

    @testset "Provenance and refusals" begin
        net = hull_net(; voltage=230.0)
        ctx = build_opf_model(net; droop_encoding=:convex_hull, kcl_guard=false)
        smoothing = opf_research_provenance(ctx)["smoothing"]
        @test smoothing["droop_encoding"] == "convex_hull"
        @test smoothing["softplus_mode"] == "not_used"
        # A set does not determine a power flow.
        @test_throws ArgumentError solve_pf(net; droop_encoding=:convex_hull)
        # Curves without a hull encoding are refused, not silently smoothed.
        @test_throws ArgumentError opf_piecewise_linear_expression(
            ctx, JuMP.@variable(opf_model(ctx)), [0.0, 1.0], [0.0, 1.0]; epsilon=0.1)
    end
end

# A three-phase four-wire feeder (230 V phase-to-neutral, 398 V phase-to-phase)
# with an inverter at `b` monitoring phase-to-phase voltage, and the bus's
# phase-to-phase limits as the hull window: pairs (a,b), (a,c), (b,c).
const PP_BPS = [360.0, 380.0, 415.0, 445.0]
function pp_net(; topology="SINGLE_PHASE", vpp_min=fill(350.0, 3), vpp_max=[440.0, 445.0, 450.0])
    lc = Dict{String,Any}()
    for i in 1:4, j in 1:4
        lc["R_series_$(i)_$(j)"] = i == j ? 2.5e-4 : 5e-5
        lc["X_series_$(i)_$(j)"] = i == j ? 2.5e-4 : 1e-4
    end
    terms = ["a", "b", "c", "n"]
    single = topology == "SINGLE_PHASE"
    inv = Dict{String,Any}("bus" => "b", "terminal_map" => single ? ["a", "b"] : terms,
        "topology" => topology, "prime_mover" => "PV", "control_profile" => "pp",
        "s_max" => fill(6000.0, single ? 1 : 3), "p_min" => fill(0.0, single ? 1 : 3),
        "p_max" => fill(0.0, single ? 1 : 3))
    return Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("terminal_names" => terms, "perfectly_grounded_terminals" => ["n"]),
            "b" => Dict{String,Any}("terminal_names" => terms, "perfectly_grounded_terminals" => ["n"],
                                    "vpp_min" => vpp_min, "vpp_max" => vpp_max)),
        "voltage_source" => Dict{String,Any}("source" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(230.0, 3),
            "v_angle" => [0.0, -2pi/3, 2pi/3], "cost" => fill(1.0, 3))),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src", "bus_to" => "b",
            "terminal_map_from" => terms, "terminal_map_to" => terms, "linecode" => "lc",
            "length" => 10.0)),
        "ibr" => Dict{String,Any}("pv" => inv),
        "control_profile" => Dict{String,Any}("pp" => Dict{String,Any}(
            "volt_var" => Dict{String,Any}("voltage_reference" => "PP_PER_PHASE",
                "breakpoints" => PP_BPS, "q_limits" => [-0.6, 0.44],
                "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX"))))
end

# The DC converter case of the DC network tests: vM pins the DC bus at
# `v_master`; vD runs droop around 800 V with 0.001 V/W, p_ref 3 kW, ±8 kW,
# on a pole bounded to [v_min, v_max].
function dc_droop_net(; v_master=800.0, droop=0.001, p_ref=3000.0, v_min=600.0, v_max=1000.0)
    parse_bmopf("""
    {"bus":{
        "f1":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"],"v_min":[210.0],"v_max":[250.0]},
        "f2":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"],"v_min":[210.0],"v_max":[250.0]}},
     "voltage_source":{
        "s1":{"bus":"f1","terminal_map":["a","n"],"v_magnitude":[230.0,0.0],"v_angle":[0.0,0.0],"cost":[1.0]},
        "s2":{"bus":"f2","terminal_map":["a","n"],"v_magnitude":[230.0,0.0],"v_angle":[0.0,0.0],"cost":[1.0]}},
     "ibr":{
        "vM":{"bus":"f1","terminal_map":["a","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC","s_max":[20000.0],
              "dc_bus":"dcA","dc_terminal_map":["p","m"],"dc_control":"V","dc_v_set":$(v_master)},
        "vD":{"bus":"f2","terminal_map":["a","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC","s_max":[8000.0],
              "dc_bus":"dcA","dc_terminal_map":["p","m"],"dc_control":"droop",
              "dc_v_set":800.0,"dc_droop":$(droop),"dc_p_ref":$(p_ref)}},
     "dc_bus":{"dcA":{"terminal_names":["p","m"],"pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
                      "v_dc_min":[$(v_min),0.0],"v_dc_max":[$(v_max),0.0]}},
     "dc_grounding":{"g":{"dc_bus":"dcA","terminal":"m","r":0.0}}}
    """; from_string=true)
end

# Check stored rows (read back from the snapshot) against declared vertices
# (U, Y) in exact rationals: Y + Σ a_v·x_v + c within the row's sides, where
# the vertex sets the variables in `point` (variable => value).
function check_rows_contain(ctx, families, verts)
    snap = Base.get_extension(BMOPFTools, :BMOPFOpfExt)._qcqp_snapshot(ctx)
    R = Rational{BigInt}
    n = 0
    for key in opf_object_keys(ctx; kind=:constraint)
        key.family in families || continue
        row = only(r for r in snap.rows if r.ref == opf_object(ctx, key))
        for (point, Y) in verts
            lhs = Y + R(row.poly.constant) +
                  sum(R(row.poly.a[snap.index[v]]) * x for (v, x) in point)
            isfinite(row.hi) && @test lhs <= R(row.hi)
            isfinite(row.lo) && @test lhs >= R(row.lo)
            n += 1
        end
    end
    return n
end

@testset "Droop encodings: hull windows and DC droop (PSK-000013)" begin
    @testset "Phase-to-phase input: the window comes from vpp" begin
        # Hand-derived hull of the curve (360, .44)–(380, 0)–(415, 0)–(445, −.6)
        # over the (a,b) window [350, 440] V: upper (350,.44)–(360,.44)–(415,0)–
        # (440,−.5), lower (350,.44)–(380,0)–(440,−.5). Near 398 V the upper
        # piece is .44 − .008·(U − 360) and the lower −.5·(U − 380)/60.
        for (sense, envelope) in ((:max, U -> 6000 * (0.44 - 0.008 * (U - 360))),
                                  (:min, U -> -6000 * 0.5 * (U - 380) / 60))
            result = solve_opf(pp_net(); droop_encoding=:convex_hull, solver_options=DROOP_SOLVER,
                model_hook! = ctx -> sense === :max ?
                    @objective(opf_model(ctx), Max, pv_q(ctx)) :
                    @objective(opf_model(ctx), Min, pv_q(ctx)))
            @test result["termination_status"] in SOLVED_STATUSES
            row = result["droop_relaxation"]["pv"]["1"]["volt_var"]
            @test row["voltage_window_V"] ≈ [350.0, 440.0] rtol=RTOL_IDENTITY
            U = row["monitored_voltage_V"]
            @test 380.0 < U < 415.0
            @test result["ibr"]["pv"]["a"]["qg"] ≈ envelope(U) atol=DROOP_ENCODING_ATOL_VA
        end
        # The stored rows contain the declared curve at its vertices in the
        # window, exactly, in SI and per unit.
        R = Rational{BigInt}
        ys = R.([0.44, 0.0, 0.0, -0.6]); xs = R.(PP_BPS)
        f(x) = x <= xs[1] ? ys[1] : x >= xs[end] ? ys[end] :
               (k = searchsortedlast(xs, x); ys[k] + (ys[k+1] - ys[k]) * (x - xs[k]) / (xs[k+1] - xs[k]))
        for per_unit in (false, true)
            ctx = build_opf_model(pp_net(); droop_encoding=:convex_hull, per_unit,
                                  optimizer=Ipopt.Optimizer)
            enforce_kcl!(ctx)
            bases = opf_coordinate_bases(ctx, "b")
            vb, sb = R(bases.voltage), R(bases.power)
            u = opf_object(ctx, opf_ibr_voltage_magnitude_key("pv", 1;
                           reference=:single_diff, controller=:single))
            verts = [([u => x / vb], f(x) * R(6000) / sb) for x in R.([350.0, 360.0, 380.0, 415.0, 440.0])]
            @test check_rows_contain(ctx, (:ibr_q_volt_var_hull_upper, :ibr_q_volt_var_hull_lower), verts) > 0
        end
        # A four-leg unit monitors (a,b), (b,c), (c,a): pair indices 1, 3, 2.
        result = solve_opf(pp_net(; topology="FOUR_LEG"); droop_encoding=:convex_hull,
                           solver_options=DROOP_SOLVER)
        @test result["termination_status"] in SOLVED_STATUSES
        his = [result["droop_relaxation"]["pv"][string(k)]["volt_var"]["voltage_window_V"][2] for k in 1:3]
        @test his ≈ [440.0, 450.0, 445.0] rtol=RTOL_IDENTITY
    end

    @testset "DC converter droop: hull of the V–P characteristic" begin
        # Breakpoints from the data: 789 V (P_lo = −8 kW), 800 V (p_ref 3 kW),
        # 805 V (P_hi = 8 kW). Over the port window [600, 1000] V (the pole's
        # v_dc bounds, metallic return at 0) the upper envelope runs
        # (600, −8000)–(805, 8000)–(1000, 8000) and the lower one
        # (600, −8000)–(789, −8000)–(1000, 8000). With the master pinning
        # 800 V, maximizing and minimizing vD's AC power reach them.
        pD(ctx) = opf_object(ctx, opf_ibr_power_key("vD", 1))
        for (sense, expected) in ((:max, -8000 + 16000 * 200 / 205),
                                  (:min, -8000 + 16000 * 11 / 211))
            result = solve_opf(dc_droop_net(); droop_encoding=:convex_hull,
                solver_options=DROOP_SOLVER,
                model_hook! = ctx -> sense === :max ?
                    @objective(opf_model(ctx), Max, pD(ctx)) :
                    @objective(opf_model(ctx), Min, pD(ctx)))
            @test result["termination_status"] in SOLVED_STATUSES
            @test result["ibr"]["vD"]["a"]["pg"] ≈ expected atol=DROOP_ENCODING_ATOL_VA
            row = result["droop_relaxation"]["vD"]["dc"]
            @test row["port_voltage_V"] ≈ 800.0 rtol=RTOL_IDENTITY
            @test row["voltage_window_V"] ≈ [600.0, 1000.0] rtol=RTOL_IDENTITY
            @test row["law_p_W"] ≈ 3000.0 atol=DROOP_ENCODING_ATOL_VA
            @test row["deviation_W"] ≈ expected - 3000.0 atol=DROOP_ENCODING_ATOL_VA
        end
        # The stored rows contain the declared characteristic exactly (SI).
        R = Rational{BigInt}
        ctx = build_opf_model(dc_droop_net(); droop_encoding=:convex_hull, per_unit=false,
                              optimizer=Ipopt.Optimizer)
        enforce_kcl!(ctx)
        vp = opf_object(ctx, opf_dc_voltage_key("dcA", "p"))
        vm = opf_object(ctx, opf_dc_voltage_key("dcA", "m"))
        verts = [([vp => R(U), vm => R(0)], R(P)) for (U, P) in
                 ((600, -8000), (789, -8000), (800, 3000), (805, 8000), (1000, 8000))]
        @test check_rows_contain(ctx, (:dc_converter_droop_hull_upper,
                                       :dc_converter_droop_hull_lower), verts) > 0
        # A saturation knot 0.2 mV beyond the setpoint (p_ref 0.2 W short of
        # 8 kW, 1e-6 V/W) is distinct in the declared data, so at 820 V the
        # law is saturated at 8 kW in every scaling. Maximizing vD's power
        # reaches it; dropping the knot would cap the hull at p_ref (review).
        for per_unit in (false, true)
            result = solve_opf(dc_droop_net(; v_master=820.0, droop=1e-6, p_ref=7999.8);
                per_unit, droop_encoding=:convex_hull, solver_options=DROOP_SOLVER,
                model_hook! = ctx -> @objective(opf_model(ctx), Max, pD(ctx)))
            @test result["termination_status"] in SOLVED_STATUSES
            @test result["ibr"]["vD"]["a"]["pg"] ≈ 8000.0 atol=DROOP_ENCODING_ATOL_VA
            row = result["droop_relaxation"]["vD"]["dc"]
            @test row["law_p_W"] ≈ 8000.0 atol=DROOP_ENCODING_ATOL_VA
            @test abs(row["deviation_W"]) <= DROOP_ENCODING_ATOL_VA
        end
        # A window inside one segment: on [799, 801] V with 1/1024 V/W the law
        # is the line P = 3000 + 1024·(U − 800), so the hull is that line, one
        # equality (exactly representable in SI), not two dependent rows.
        ctx = build_opf_model(dc_droop_net(; droop=1/1024, v_min=799.0, v_max=801.0);
                              droop_encoding=:convex_hull, per_unit=false,
                              optimizer=Ipopt.Optimizer)
        enforce_kcl!(ctx)
        families = Set(k.family for k in opf_object_keys(ctx; kind=:constraint))
        @test :dc_converter_droop_hull_equality in families
        @test !(:dc_converter_droop_hull_upper in families)
        @test !(:dc_converter_droop_hull_lower in families)
        vp = opf_object(ctx, opf_dc_voltage_key("dcA", "p"))
        vm = opf_object(ctx, opf_dc_voltage_key("dcA", "m"))
        verts = [([vp => R(U), vm => R(0)], R(3000) + 1024 * (R(U) - 800)) for U in (799, 801)]
        @test check_rows_contain(ctx, (:dc_converter_droop_hull_equality,), verts) == 2
        # A solver exit without a candidate keeps its status; the deviation
        # evidence is unavailable (NaN) rather than an error (review).
        no_solution() = begin
            mock = JuMP.MOI.Utilities.MockOptimizer(
                JuMP.MOI.Utilities.UniversalFallback(JuMP.MOI.Utilities.Model{Float64}()))
            JuMP.MOI.Utilities.set_mock_optimize!(mock, m -> begin
                JuMP.MOI.Utilities.mock_optimize!(m, JuMP.MOI.TIME_LIMIT)
                JuMP.MOI.set(m, JuMP.MOI.SolveTimeSec(), 0.0)
            end)
            mock
        end
        result = solve_opf(dc_droop_net(); droop_encoding=:convex_hull, optimizer=no_solution)
        @test result["termination_status"] == "TIME_LIMIT"
        @test result["primal_status"] == "NO_SOLUTION"
        @test isnan(result["droop_relaxation"]["vD"]["dc"]["deviation_W"])
        # The same for volt-var: a [225, 235] V window lies inside the 220–240 V
        # deadband, where Q = 0, so the hull is the single equality Q = 0.
        for per_unit in (false, true)
            ctx = build_opf_model(hull_net(; voltage=230.0, vw=false, window=(225.0, 235.0));
                                  droop_encoding=:convex_hull, per_unit,
                                  optimizer=Ipopt.Optimizer)
            families = Set(k.family for k in opf_object_keys(ctx; kind=:constraint))
            @test :ibr_q_volt_var_hull_equality in families
            @test !(:ibr_q_volt_var_hull_upper in families)
            @test !(:ibr_q_volt_var_hull_lower in families)
        end
        # Smooth encodings keep the equality law; custom curves stay refused.
        ctx = build_opf_model(dc_droop_net(); kcl_guard=false)
        @test OpfModelKey(:constraint, :dc_converter_droop, "vD") in
              Set(opf_object_keys(ctx; kind=:constraint))
    end
end

# A unit with no available power whose terminal voltage lies in the Volt-var
# deadband: under a spline encoding its P and Q are pinned at exactly zero and
# Ipopt drives its current to tiny nonzero values. The droop rows were once
# written on the bilinear power expression, and MOI's forward-over-reverse
# Hessian of the three-factor product `-vr·ci` divides by `ci`; near ci = 1e-46
# that put entries near 1e30 on the Hessian and Ipopt's step computation
# failed (538-bus ENWL evening snapshots). See test/data/droop_flat_region.
const FLAT_REGION_NET = joinpath(@__DIR__, "data", "droop_flat_region",
                                 "zero_output_ibr.json")

# The products of variables in a constraint's function: a quadratic
# sub-expression, or a `*` node with two non-constant factors.
function variable_products(cref)
    products = Any[]
    function walk(f)
        if f isa JuMP.GenericQuadExpr
            isempty(f.terms) || push!(products, f)
        elseif f isa JuMP.GenericNonlinearExpr
            f.head === :* && count(a -> !(a isa Real), f.args) >= 2 &&
                push!(products, f)
            foreach(walk, f.args)
        end
    end
    walk(JuMP.constraint_object(cref).func)
    return products
end

# Solver-side values of the model's variables, as the NLP oracle indexes them.
function solved_point(model)
    x = zeros(JuMP.num_variables(model))
    for v in JuMP.all_variables(model)
        x[JuMP.optimizer_index(v).value] = JuMP.value(v)
    end
    return x
end

# Sum of the constraint Hessians (σ = 0, every multiplier 1) at `x`, from the
# solver's own NLP oracle.
function constraint_hessian_sum(opt, x)
    rows = maximum(first.(JuMP.MOI.jacobian_structure(opt)))
    hs = JuMP.MOI.hessian_lagrangian_structure(opt)
    hv = zeros(length(hs))
    JuMP.MOI.eval_hessian_lagrangian(opt, hv, x, 0.0, ones(rows))
    return hv
end

@testset "Droop encodings: zero-output unit in a flat region (PSK-000013)" begin
    for encoding in (:quadratic_spline, :cubic_spline), per_unit in (true, false)
        captured = Ref{Any}()
        result = solve_opf(parse_bmopf(FLAT_REGION_NET); droop_encoding=encoding,
                           per_unit, model_hook! = ctx -> (captured[] = ctx),
                           solver_options=SOLVER_TIGHT_HINGE)
        @test result["termination_status"] in SOLVED_STATUSES
        ctx = captured[]
        model = opf_model(ctx)

        # The droop rows of the dark unit hold no product of two variables.
        for family in (:ibr_q_volt_var, :ibr_p_volt_watt)
            key = OpfModelKey(:constraint, family, ("pv_dark", 1))
            @test isempty(variable_products(opf_object(ctx, key)))
        end

        # Every row is affine or bilinear in the unit's current, so the
        # constraint Hessian cannot depend on it. Move the current from 1e-3
        # to 1e-40 (in model units) at the solved voltages and compare.
        opt = JuMP.unsafe_backend(model)
        x = solved_point(model)
        current = [JuMP.optimizer_index(opf_object(ctx,
                       opf_ibr_current_key("pv_dark", 1; component))).value
                   for component in (:real, :imag)]
        at(magnitude) = (y = copy(x); y[current] .= magnitude; y)
        @test constraint_hessian_sum(opt, at(1e-40)) ≈
              constraint_hessian_sum(opt, at(1e-3)) rtol=RTOL_IDENTITY
    end
end

# The DC counterpart: a converter under DC droop with p_ref = 0 whose port
# voltage lies in the droop deadband, so a spline encoding pins its AC power at
# exactly zero and its AC current goes to zero. The droop row was once written
# on the bilinear AC power Σ v·i, the same three-factor product as the IBR rows
# above. See test/data/droop_flat_region.
const FLAT_REGION_DC_NET = joinpath(@__DIR__, "data", "droop_flat_region",
                                    "zero_output_dc_converter.json")

@testset "Droop encodings: zero-output DC converter in a flat region (PSK-000013)" begin
    for encoding in (:quadratic_spline, :cubic_spline), per_unit in (true, false)
        captured = Ref{Any}()
        result = solve_opf(parse_bmopf(FLAT_REGION_DC_NET); droop_encoding=encoding,
                           per_unit, model_hook! = ctx -> (captured[] = ctx),
                           solver_options=SOLVER_TIGHT_HINGE)
        @test result["termination_status"] in SOLVED_STATUSES
        ctx = captured[]
        model = opf_model(ctx)
        # The witness holds: the droop converter sits in the deadband at zero
        # AC power.
        @test result["ibr"]["vD"]["a"]["pg"] ≈ 0.0 atol=DROOP_ENCODING_ATOL_VA

        # The droop row holds no product of two variables.
        droop = opf_object(ctx, OpfModelKey(:constraint, :dc_converter_droop, "vD"))
        @test isempty(variable_products(droop))

        # Every row is affine or bilinear in the converter's AC current, so the
        # constraint Hessian cannot depend on it. Move the current from 1e-3 to
        # 1e-40 (in model units) at the solved voltages and compare.
        opt = JuMP.unsafe_backend(model)
        x = solved_point(model)
        current = [JuMP.optimizer_index(opf_object(ctx,
                       opf_ibr_current_key("vD", 1; component))).value
                   for component in (:real, :imag)]
        at(magnitude) = (y = copy(x); y[current] .= magnitude; y)
        @test constraint_hessian_sum(opt, at(1e-40)) ≈
              constraint_hessian_sum(opt, at(1e-3)) rtol=RTOL_IDENTITY
    end
end

# ─────────────────────────────────────────────────────────────────────────────
# droop_encoding = :complementarity: the exact law as complementarity pairs.
# These checks need no complementarity solver; the closed-form solves are in
# test/pounce_droop_complementarity_tests.jl (run with POUNCE).
# ─────────────────────────────────────────────────────────────────────────────

# A backend that accepts every constraint type (MOI's UniversalFallback), so the
# model can be built and inspected; it never solves.
function complements_mock()
    mock = JuMP.MOI.Utilities.MockOptimizer(
        JuMP.MOI.Utilities.UniversalFallback(JuMP.MOI.Utilities.Model{Float64}()))
    JuMP.MOI.Utilities.set_mock_optimize!(mock, m -> begin
        JuMP.MOI.Utilities.mock_optimize!(m, JuMP.MOI.TIME_LIMIT)
        JuMP.MOI.set(m, JuMP.MOI.SolveTimeSec(), 0.0)
    end)
    return mock
end
n_complements(ctx) = JuMP.num_constraints(opf_model(ctx),
    Vector{JuMP.AffExpr}, JuMP.MOI.Complements)

@testset "Droop encoding: complementarity (PSK-000013)" begin
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

    @testset "encoding resolution" begin
        @test ext._resolve_droop_encoding(:user_defined, :complementarity) ==
              (:complementarity, :complementarity)
        @test ext._resolve_droop_encoding(:builtin, :complementarity) ==
              (:complementarity, :complementarity)
        @test_throws ArgumentError ext._resolve_droop_encoding(:swish, :complementarity)
        @test_throws ArgumentError ext._resolve_droop_encoding(:user_defined, :exact)
    end

    @testset "refused on a backend without native Complements" begin
        # Ipopt has no Complements support and MOI has no bridge to one.
        @test_throws ArgumentError solve_pf(droop_net(; voltage=250.0, vw=false);
                                            droop_encoding=:complementarity)
        @test_throws ArgumentError solve_opf(droop_net(; voltage=255.0, vv=false);
                                             droop_encoding=:complementarity)
    end

    @testset "one pair per distinct knot; a cap pairs only convex knots" begin
        # Volt-var 207/220/240/258 V: four knots, each a slope change, so four
        # pairs. Volt-watt 253/260 V: the slope falls at 253 V (concave kink,
        # an epigraph row) and returns to zero at 260 V (convex kink, a pair).
        for (vv, vw, pairs, epi) in ((true, false, 4, 0), (false, true, 1, 1),
                                     (true, true, 5, 1)),
            topology in ("SINGLE_PHASE", "FOUR_LEG"), per_unit in (false, true)
            phases = topology == "SINGLE_PHASE" ? 1 : 3
            ctx = build_opf_model(droop_net(; voltage=230.0, topology, vv, vw);
                                  droop_encoding=:complementarity, per_unit,
                                  optimizer=complements_mock)
            @test n_complements(ctx) == phases * pairs
            smoothing = opf_research_provenance(ctx)["smoothing"]
            @test smoothing["complementarity_pairs"] == phases * pairs
            @test smoothing["epigraph_hinges"] == phases * epi
            @test smoothing["droop_encoding"] == "complementarity"
            @test smoothing["volt_var_watt_relative_epsilon"] === nothing
            @test smoothing["registered_softplus_operators"] == 0
        end
        # Smooth encodings emit no pairs.
        ctx = build_opf_model(droop_net(; voltage=230.0); optimizer=complements_mock)
        @test n_complements(ctx) == 0
        # DC converter droop (no deadband): the saturated line has two kinks.
        ctx = build_opf_model(dc_droop_net(); droop_encoding=:complementarity,
                              optimizer=complements_mock, kcl_guard=false)
        @test n_complements(ctx) == 2
    end

    @testset "hinges are registered under model keys" begin
        # Volt-var 207/220/240/258 V: pairs k = 1..4. Volt-watt 253/260 V:
        # k = 1 is the concave kink (epigraph row), k = 2 the convex one (pair).
        ctx = build_opf_model(droop_net(; voltage=230.0); droop_encoding=:complementarity,
                              optimizer=complements_mock)
        keys_c = Set(opf_object_keys(ctx; kind=:constraint))
        keys_v = Set(opf_object_keys(ctx; kind=:variable))
        for k in 1:4
            @test OpfModelKey(:constraint, :ibr_q_volt_var_hinge, ("pv", 1, k)) in keys_c
            @test OpfModelKey(:variable, :ibr_volt_var_hinge, ("pv", 1, k)) in keys_v
        end
        @test OpfModelKey(:constraint, :ibr_p_volt_watt_hinge_epigraph, ("pv", 1, 1)) in keys_c
        @test OpfModelKey(:constraint, :ibr_p_volt_watt_hinge, ("pv", 1, 2)) in keys_c
        @test !(OpfModelKey(:constraint, :ibr_p_volt_watt_hinge, ("pv", 1, 1)) in keys_c)
        @test OpfModelKey(:variable, :ibr_volt_watt_hinge, ("pv", 1, 1)) in keys_v
        # The registered pair is the model's Complements constraint.
        pair = opf_object(ctx, OpfModelKey(:constraint, :ibr_q_volt_var_hinge, ("pv", 1, 1)))
        @test JuMP.constraint_object(pair).set isa JuMP.MOI.Complements
        ctx = build_opf_model(dc_droop_net(); droop_encoding=:complementarity,
                              optimizer=complements_mock, kcl_guard=false)
        @test Set(k.index for k in opf_object_keys(ctx; kind=:constraint)
                  if k.family === :dc_converter_droop_hinge) == Set([("vD", 1), ("vD", 2)])
        # Smooth encodings register no hinges.
        ctx = build_opf_model(droop_net(; voltage=230.0); optimizer=complements_mock)
        @test !any(k -> occursin("hinge", String(k.family)), opf_object_keys(ctx))
    end

    @testset "certificate findings" begin
        check(block) = (f = BMOPFTools.Finding[]; out = Dict{String,Any}();
                        BMOPFTools._check_complementarity(
                            Dict{String,Any}("complementarity" => block, "result_count" => 1),
                            f, out); (Set(x.code for x in f), out))
        cert(c) = Dict{String,Any}("n_pairs" => 4, "n_biactive" => 0, "biactive_pairs" => Any[],
            "solver_certificate" => c === nothing ? nothing :
                Dict{String,Any}("solver" => "POUNCE", "certificate" => c))
        codes, out = check(cert("S"))
        @test isempty(codes)
        @test out["complementarity_certificate"] == "S"
        @test first(check(cert("W"))) == Set(["W.SOL.COMPLEMENTARITY_WEAK"])
        for c in ("none", "not_searched", "absent", nothing)
            @test first(check(cert(c))) == Set(["W.SOL.COMPLEMENTARITY_UNCERTIFIED"])
        end
        biactive = cert("S"); biactive["n_biactive"] = 2
        @test first(check(biactive)) == Set(["I.SOL.COMPLEMENTARITY_BIACTIVE"])
        # No pairs (any other encoding): nothing to report.
        @test isempty(first(check(Dict{String,Any}())))
    end

    @testset "law evidence without a primal point is NaN" begin
        result = solve_pf(droop_net(; voltage=250.0, vw=false);
                          droop_encoding=:complementarity, optimizer=complements_mock)
        @test result["termination_status"] == "TIME_LIMIT"
        row = result["droop_law_residual"]["pv"]["1"]["volt_var"]
        @test isnan(row["deviation_var"])
        @test result["droop_relaxation"] == Dict{String,Any}()
        # Without a point no pair is judged biactive; the mock gives no certificate.
        @test result["complementarity"]["n_pairs"] == 4
        @test result["complementarity"]["n_biactive"] === nothing
        @test result["complementarity"]["solver_certificate"] === nothing
    end

    @testset "modeled Volt-watt cap is the kinked curve" begin
        # 6 kVA, 100 % below 253 V falling to 20 % at 260 V: slope 4800/7 W/V.
        a = 4800 / 7
        row = Dict{String,Any}("units" => "SI", "mode" => "complementarity",
            "epsilon_V" => nothing, "baseline_W" => 6000.0,
            "hinges" => [Dict("slope_W_per_V" => -a, "breakpoint_V" => 253.0),
                         Dict("slope_W_per_V" => a, "breakpoint_V" => 260.0)])
        @test BMOPFTools._modeled_volt_watt_cap(row, 250.0) == 6000.0
        @test BMOPFTools._modeled_volt_watt_cap(row, 255.0) ≈ 6000 - 2a rtol=RTOL_IDENTITY
        @test BMOPFTools._modeled_volt_watt_cap(row, 265.0) ≈ 1200.0 rtol=RTOL_IDENTITY
        # A smooth mode still needs its smoothing width.
        row["mode"] = "user_defined"
        @test BMOPFTools._modeled_volt_watt_cap(row, 255.0) === nothing
    end
end

# Volt-var / Volt-watt droop encodings in the OPF and power flow
# (`droop_encoding = :quadratic_spline`).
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
        ctx = build_opf_model(net; softplus=:swish, kcl_guard=false)
        @test opf_research_provenance(ctx)["smoothing"]["droop_encoding"] == "swish"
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

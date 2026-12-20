# Line and phase voltage unbalance rate limits (`lvur_max`, `pvur_max`).
#
# Both bound max_k |m_k − m̄| / m̄ over unsquared magnitudes: the three
# line-to-line magnitudes (LVUR) or the three phase magnitudes (PVUR). The
# expected ratios below are computed here from the solved phasors with the
# definition written out, not read from the model.

const _URX = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

@testset "Voltage unbalance rate limits (LVUR, PVUR)" begin
    # Under SOLVER_TIGHT the six linear rows hold to about 1e-11 on per-unit
    # magnitudes near 1, so a binding limit is met to far better than 1e-6
    # relative; the same bound covers SI against per unit.
    LIMIT_RTOL = 1e-6
    # A ratio forced to zero: the rows' residual, ~1e-11, times a margin.
    ZERO_RATIO_ATOL = 1e-8

    # An unbalanced 4-wire feeder with a per-phase STATCOM at b1, whose three
    # independent reactive injections can move each phase magnitude. Neutral
    # at b1 floats unless `grounded_b1`.
    function feeder(; grounded_b1=true, limits=Dict{String,Any}(), profile=false,
                     smax=4000.0)
        g = grounded_b1 ? "\"perfectly_grounded_terminals\":[\"n\"]," : ""
        vv = profile ? ",\"control_profile\":\"vv\"" : ""
        net = parse_bmopf("""
         {"bus":{
           "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                  "v_min":[180.0,180.0,180.0],"v_max":[280.0,280.0,280.0]},
           "b1": {"terminal_names":["1","2","3","n"],$(g)
                  "v_min":[180.0,180.0,180.0],"v_max":[280.0,280.0,280.0]}},
          "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3","n"],
              "v_magnitude":[230.0,230.0,230.0],
              "v_angle":[0.0,-2.0944,2.0944],"cost":[1.0,1.0,1.0]}},
          "linecode":{"lc":{"R_series_1_1":0.08,"R_series_2_2":0.08,"R_series_3_3":0.08,
                            "R_series_4_4":0.08,
                            "X_series_1_1":0.04,"X_series_2_2":0.04,"X_series_3_3":0.04,
                            "X_series_4_4":0.04}},
          "line":{"l1":{"bus_from":"src","bus_to":"b1",
              "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],
              "linecode":"lc","length":1.0}},
          "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],
              "configuration":"WYE","p_nom":[6000.0,1000.0,500.0],
              "q_nom":[1500.0,200.0,100.0]}},
          "control_profile":{"vv":{"volt_var":{"voltage_reference":"PG_PER_PHASE",
              "breakpoints":[207.0,220.0,240.0,258.0],"q_limits":[-0.60,0.44],
              "q_unit":"VA_FRACTION","q_ref":"VAR_MAX"}}},
          "ibr":{"st":{"bus":"b1","terminal_map":["1","2","3","n"],
              "topology":"FOUR_LEG","prime_mover":"STATCOM",
              "s_max":[$(smax),$(smax),$(smax)],"p_max":[0.0,0.0,0.0],"p_min":[0.0,0.0,0.0],
              "cost":[0.0,0.0,0.0]$(vv)}}}
         """; from_string=true)
        merge!(net["bus"]["b1"], limits)
        return net
    end

    function solve(net; per_unit=true)
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit)
        for (k, v) in SOLVER_TIGHT
            set_attribute(opf_model(ctx), k, v)
        end
        optimize_opf!(ctx)
        return ctx, extract_result(ctx)
    end
    solved(ctx) = string(JuMP.termination_status(opf_model(ctx))) in SOLVED_STATUSES

    phasor(res, t) = complex(res["bus"]["b1"][t]["vr"], res["bus"]["b1"][t]["vi"])
    rate(ms) = (m̄ = sum(ms) / 3; maximum(abs.(ms .- m̄)) / m̄)
    function pvur(res; ref="n")
        un = phasor(res, ref)
        rate([abs(phasor(res, t) - un) for t in ("1", "2", "3")])
    end
    lvur(res) = rate([abs(phasor(res, a) - phasor(res, b))
                      for (a, b) in (("1", "2"), ("2", "3"), ("3", "1"))])

    ctx0, res0 = solve(feeder())
    @test solved(ctx0)
    pvur0 = pvur(res0); lvur0 = lvur(res0)
    obj0 = JuMP.objective_value(opf_model(ctx0))
    @test pvur0 > 1e-3 && lvur0 > 1e-3            # genuinely unbalanced

    @testset "a limit below the free optimum binds (PVUR, LVUR; SI and per unit)" begin
        for (field, f, r0) in (("pvur_max", pvur, pvur0), ("lvur_max", lvur, lvur0))
            limit = r0 / 2
            for pu in (true, false)
                ctx, res = solve(feeder(limits=Dict{String,Any}(field => limit)); per_unit=pu)
                @test solved(ctx)
                @test f(res) ≈ limit rtol=LIMIT_RTOL
                @test JuMP.objective_value(opf_model(ctx)) >= obj0
            end
        end
    end

    # The default feeder grounds the neutral at b1. With a floating neutral
    # PVUR is phase-to-neutral, a different number from the phase-to-ground
    # ratio, and the limit binds on that one.
    @testset "floating neutral: a PVUR limit binds on phase-to-neutral" begin
        _, free = solve(feeder(grounded_b1=false))
        limit = pvur(free) / 2
        for pu in (true, false)
            net = feeder(grounded_b1=false, limits=Dict{String,Any}("pvur_max" => limit))
            ctx, res = solve(net; per_unit=pu)
            @test solved(ctx)
            @test pvur(res) ≈ limit rtol=LIMIT_RTOL
            # The phase-to-ground ratio is not the bounded quantity.
            pg = rate([abs(phasor(res, t)) for t in ("1", "2", "3")])
            @test abs(pg - limit) > 1e-2 * limit
            findings = Finding[]
            BMOPFTools.solution_check(net, res, findings)
            @test !any(f -> f.code == "E.SOL.VOLT_VIOLATION", findings)
            @test only(f for f in findings if f.code == "I.SOL.VOLT_ACTIVE" &&
                       get(f.detail, "flavour", "") == "pvur").detail["value"] ≈
                  pvur(res) rtol=RTOL_IDENTITY
        end
    end

    @testset "a limit above the free optimum changes nothing" begin
        ctx, res = solve(feeder(limits=Dict{String,Any}(
            "pvur_max" => 2 * pvur0, "lvur_max" => 2 * lvur0)))
        @test solved(ctx)
        @test JuMP.objective_value(opf_model(ctx)) ≈ obj0 rtol=LIMIT_RTOL
        @test pvur(res) ≈ pvur0 rtol=LIMIT_RTOL
    end

    # Equal magnitudes need more reactive authority than the 4 kVA unit has
    # (that case is locally infeasible); 20 kVA per phase reaches them.
    @testset "pvur_max = 0 forces equal phase magnitudes" begin
        ctx, res = solve(feeder(limits=Dict{String,Any}("pvur_max" => 0.0), smax=20_000.0))
        @test solved(ctx)
        @test pvur(res) ≈ 0.0 atol=ZERO_RATIO_ATOL
    end

    @testset "lvur_max = 0 forces equal line magnitudes" begin
        ctx, res = solve(feeder(limits=Dict{String,Any}("lvur_max" => 0.0), smax=20_000.0))
        @test solved(ctx)
        @test lvur(res) ≈ 0.0 atol=ZERO_RATIO_ATOL
    end

    @testset "rows and magnitudes: six rows per limit, shared magnitudes" begin
        built(net) = build_opf_model(net; per_unit=true, add_objective=false)
        rows(ctx, family) = count(k -> k.family == family, opf_object_keys(ctx; kind=:constraint))
        nmag(ctx) = _URX._n_terminal_voltage_magnitudes(ctx)

        ctx = built(feeder(limits=Dict{String,Any}("lvur_max" => 0.02, "pvur_max" => 0.02)))
        for fam in (:bus_line_voltage_unbalance, :bus_phase_voltage_unbalance)
            @test rows(ctx, Symbol(fam, :_upper)) == 3
            @test rows(ctx, Symbol(fam, :_lower)) == 3
        end
        @test nmag(ctx) == 6                       # three line, three phase
        # A grounded neutral: PVUR's magnitudes are phase-to-ground, and a
        # phase-to-ground volt-var monitor on the same bus shares them.
        @test nmag(built(feeder(limits=Dict{String,Any}("pvur_max" => 0.02),
                                profile=true))) == 3
        # A floating neutral: PVUR is phase-to-neutral; LVUR never involves it.
        floating = built(feeder(grounded_b1=false,
            limits=Dict{String,Any}("lvur_max" => 0.02, "pvur_max" => 0.02)))
        idx = [k.index for k in opf_object_keys(floating; kind=:variable)
               if k.family == :bus_voltage_magnitude]
        @test sort(idx) == sort([("b1", "1", "2"), ("b1", "2", "3"), ("b1", "1", "3"),
                                 ("b1", "1", "n"), ("b1", "2", "n"), ("b1", "3", "n")])
        # No limit, no rows and no magnitudes.
        plain = built(feeder())
        @test rows(plain, :bus_line_voltage_unbalance_upper) == 0
        @test nmag(plain) == 0
    end

    @testset "floating neutral: PVUR is phase-to-neutral" begin
        ctx, res = solve(feeder(grounded_b1=false,
                                limits=Dict{String,Any}("pvur_max" => 0.0), smax=20_000.0))
        @test solved(ctx)
        @test pvur(res; ref="n") ≈ 0.0 atol=ZERO_RATIO_ATOL
    end

    # The OPF skips the limit on such a bus through the same phase selection
    # (`_sequence_phase_terminals`, `length == 3`); this checks the report.
    @testset "outside the three-phase domain: reported by the domain rules" begin
        net = feeder(limits=Dict{String,Any}("lvur_max" => 0.02, "pvur_max" => 0.02))
        # Make b1 two-phase in the bus data; the domain rules read only that.
        b = net["bus"]["b1"]
        b["terminal_names"] = ["1", "2", "n"]
        b["v_min"] = b["v_min"][1:2]; b["v_max"] = b["v_max"][1:2]
        found = Finding[]
        domain_rules_check(net, found)
        f = only(x for x in found if x.code == "W.DOM.BUS_LIMIT_NOT_APPLICABLE")
        @test sort(f.detail["fields"]) == ["lvur_max", "pvur_max"]
    end

    @testset "negative limit is refused" begin
        @test_throws ArgumentError build_opf_model(
            feeder(limits=Dict{String,Any}("pvur_max" => -0.01)); per_unit=true)
    end

    @testset "the post-solve verifier agrees with the solved point" begin
        net = feeder(limits=Dict{String,Any}("pvur_max" => pvur0 / 2))
        ctx, res = solve(net)
        findings = Finding[]
        BMOPFTools.solution_check(net, res, findings)
        active = [f for f in findings if f.code == "I.SOL.VOLT_ACTIVE" &&
                  get(f.detail, "flavour", "") == "pvur"]
        @test length(active) == 1
        @test only(active).detail["value"] ≈ pvur(res) rtol=RTOL_IDENTITY
        @test !any(f -> f.code == "E.SOL.VOLT_VIOLATION", findings)
    end

    @testset "physical duals of the rows agree across unit modes" begin
        # A binding PVUR row's dual in physical units (per volt of the row) is
        # the same number from an SI and a per-unit solve. Measured agreement
        # 2e-9 relative under SOLVER_TIGHT; the 1e-6 bound leaves margin.
        net = feeder(limits=Dict{String,Any}("pvur_max" => pvur0 / 2))
        ctx_pu, _ = solve(net; per_unit=true)
        ctx_si, _ = solve(net; per_unit=false)
        binding = 0
        for key in opf_object_keys(ctx_si; kind=:constraint)
            startswith(string(key.family), "bus_phase_voltage_unbalance") || continue
            d_si = opf_physical_dual(ctx_si, key)
            @test d_si.row_unit == :V
            abs(d_si.value) > 1e-9 || continue
            binding += 1
            @test opf_physical_dual(ctx_pu, key).value ≈ d_si.value rtol=LIMIT_RTOL
        end
        @test binding >= 1
    end

    @testset "without a build context the limit builds its own magnitudes" begin
        # `_add_bus_limit_constraints!` on a bare model has no cache to draw
        # from: it adds three unshared magnitudes and the same six rows.
        net = feeder(limits=Dict{String,Any}("pvur_max" => 0.02))
        ctx = build_opf_model(net; per_unit=true, add_objective=false)
        model = opf_model(ctx)
        n_umag() = count(v -> startswith(JuMP.name(v), "umag"), JuMP.all_variables(model))
        n_rows() = JuMP.num_constraints(model, JuMP.AffExpr, JuMP.MOI.LessThan{Float64}) +
                   JuMP.num_constraints(model, JuMP.AffExpr, JuMP.MOI.GreaterThan{Float64})
        umag0 = n_umag(); rows0 = n_rows()
        @test umag0 == 3
        _URX._add_bus_limit_constraints!(model, ctx.net, ctx.bus_terminals,
                                         ctx.grounded, ctx.vars)
        @test n_umag() == umag0 + 3
        @test n_rows() == rows0 + 6
        @test _URX._n_terminal_voltage_magnitudes(ctx) == 3   # the cache is untouched
    end

    @testset "multiperiod: each period has its own magnitudes and meets the limit" begin
        limit = pvur0 / 2
        heavy = feeder(limits=Dict{String,Any}("pvur_max" => limit))
        light = feeder(limits=Dict{String,Any}("pvur_max" => limit))
        light["load"]["ld"]["p_nom"] = [3000.0, 1000.0, 500.0]
        r = solve_multiperiod_opf([heavy, light]; optimizer=Ipopt.Optimizer,
                                  duration_hours=1.0, solver_options=SOLVER_TIGHT)
        @test r["termination_status"] in SOLVED_STATUSES
        ratios = [pvur(p) for p in r["periods"]]
        @test ratios[1] ≈ limit rtol=LIMIT_RTOL            # binds under the heavy load
        @test all(<=(limit * (1 + LIMIT_RTOL)), ratios)
    end

    @testset "global bound: the rows are affine and accepted" begin
        ctx, _ = solve(feeder(limits=Dict{String,Any}("pvur_max" => pvur0 / 2));
                       per_unit=false)
        b = BMOPFTools.bound_opf_global_optimum(ctx)
        @test b.status == :bounded
        @test b.lower_bound <= b.candidate_objective
    end

    @testset "opf_report_lvur / opf_report_pvur" begin
        # The reports read the solved phasors; the expected values are the
        # ratios written out above from extract_result, in both unit modes,
        # on a floating-neutral bus (PVUR phase-to-neutral) and a grounded one.
        for grounded in (true, false), pu in (true, false)
            ctx, res = solve(feeder(grounded_b1=grounded); per_unit=pu)
            @test solved(ctx)
            @test opf_report_pvur(ctx, "b1"; percent=false) ≈ pvur(res) rtol=RTOL_IDENTITY
            @test opf_report_lvur(ctx, "b1"; percent=false) ≈ lvur(res) rtol=RTOL_IDENTITY
            @test opf_report_lvur(ctx, "b1") ≈ 100 * lvur(res) rtol=RTOL_IDENTITY
            @test opf_report_pvur(ctx, "b1") > 0.1      # percent, genuinely unbalanced
        end
        ctx, _ = solve(feeder())
        @test_throws ArgumentError opf_report_pvur(ctx, "no-such-bus")
    end
end


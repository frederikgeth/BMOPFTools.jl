# Volt-var / Volt-watt droop tests.
#
# Included from runtests.jl when JuMP and Ipopt are in the load path.
#
# Coverage:
#   - the ReLU-sum encoding (breakpoints_to_triples + smooth/exact evaluation),
#     reproducing the canonical two-triple Volt-watt example;
#   - the OPF builder: a Volt-watt cap that curtails P at high voltage and a
#     Volt-var equality that drives Q onto the curve, each verified to bind to
#     the smooth curve value at the solved voltage;
#   - SI / per-unit invariance of the droop;
#   - refusal of control settings the engine cannot apply (THREE_LEG droop,
#     unsupported options, conflicts, unknown profiles);
#   - integrity validation of the droop sub-objects and config-driven defaults.

# Reach into the extension module for the (JuMP-independent) encoding helpers.
const _OPFEXT = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

@testset "Volt-var / Volt-watt" begin

    # ─────────────────────────────────────────────────────────────────────────
    # Encoding: ReLU-sum reproduces the canonical Volt-watt characteristic
    # (100 % below 253 V dropping to 20 % at 260 V).
    # ─────────────────────────────────────────────────────────────────────────
    @testset "encoding — breakpoints_to_triples" begin
        base, tr = _OPFEXT.breakpoints_to_triples([253.0, 260.0], [1.0, 0.2])
        @test base ≈ 1.0
        @test length(tr) == 2
        # Two triples: (−0.8/7, 253) and (+0.8/7, 260), matching the write-up.
        @test tr[1][1] ≈ -0.8/7   rtol=1e-9
        @test tr[1][2] == 253.0
        @test tr[2][1] ≈  0.8/7   rtol=1e-9
        @test tr[2][2] == 260.0

        # Exact (kinked) evaluation: flat clamps + the linear ramp between.
        @test _OPFEXT.curve_value_exact(base, tr, 250.0) ≈ 1.0
        @test _OPFEXT.curve_value_exact(base, tr, 253.0) ≈ 1.0
        @test _OPFEXT.curve_value_exact(base, tr, 256.5) ≈ 0.6   rtol=1e-9
        @test _OPFEXT.curve_value_exact(base, tr, 260.0) ≈ 0.2   rtol=1e-9
        @test _OPFEXT.curve_value_exact(base, tr, 265.0) ≈ 0.2

        # Strictly-increasing requirement.
        @test_throws ArgumentError _OPFEXT.breakpoints_to_triples([260.0, 253.0], [1.0, 0.2])
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Encoding: hinges that share a knot are merged into one carrying the slope
    # change. Expected triples are derived by hand from the breakpoints; the
    # reference curve is plain clamped linear interpolation written here.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "encoding — shared knots merge" begin
        function clamped_interp(xs, ys, u)
            u <= xs[1] && return ys[1]
            u >= xs[end] && return ys[end]
            i = findlast(x -> x <= u, xs)
            return ys[i] + (ys[i+1] - ys[i]) * (u - xs[i]) / (xs[i+1] - xs[i])
        end

        # Volt-var without a deadband: slopes −0.44/20 and −0.60/18 meet at 240 V.
        xs, ys = [220.0, 240.0, 258.0], [0.44, 0.0, -0.60]
        s1, s2 = -0.44 / 20, -0.60 / 18
        base, tr = _OPFEXT.breakpoints_to_triples(xs, ys)
        @test base == 0.44
        @test length(tr) == 3                       # not 4: one triple per knot
        @test [x for (_, x) in tr] == xs
        @test tr[1][1] ≈ s1        rtol=RTOL_IDENTITY
        @test tr[2][1] ≈ s2 - s1   rtol=RTOL_IDENTITY
        @test tr[3][1] ≈ -s2       rtol=RTOL_IDENTITY
        for u in range(200.0, 270.0; length=141)
            @test _OPFEXT.curve_value_exact(base, tr, u) ≈ clamped_interp(xs, ys, u) atol=RTOL_IDENTITY
        end

        # The merge leaves every smooth surrogate unchanged: compare with the
        # unmerged two-terms-per-segment form, written out by hand.
        unmerged = [(s1, 220.0), (-s1, 240.0), (s2, 240.0), (-s2, 258.0)]
        for enc in (:softplus, :swish, :quadratic_spline), u in (225.0, 239.5, 240.0, 241.0, 255.0)
            @test _OPFEXT.curve_value_smooth(base, tr, u, 0.5; encoding=enc) ≈
                  _OPFEXT.curve_value_smooth(base, unmerged, u, 0.5; encoding=enc) atol=RTOL_IDENTITY
        end

        # Collinear neighbors: the slope change at the middle knot is exactly
        # zero, so that hinge is dropped and the line is two hinges.
        base, tr = _OPFEXT.breakpoints_to_triples([0.0, 1.0, 2.0], [0.0, 1.0, 2.0])
        @test tr == [(1.0, 0.0), (-1.0, 2.0)]
        @test _OPFEXT.curve_value_exact(base, tr, 1.5) == 1.5
        @test _OPFEXT.curve_value_exact(base, tr, 3.0) == 2.0

        # Boundary: a deadband separates the sloped segments, so nothing merges
        # and the four knots keep one triple each.
        base, tr = _OPFEXT.breakpoints_to_triples([207.0, 220.0, 240.0, 258.0],
                                                  [0.44, 0.0, 0.0, -0.60])
        @test [x for (_, x) in tr] == [207.0, 220.0, 240.0, 258.0]

        # The public evaluator uses the same merged hinges.
        for u in (215.0, 230.0, 249.0, 260.0)
            @test BMOPFTools.piecewise_linear_value(u, xs, ys) ≈ clamped_interp(xs, ys, u) atol=RTOL_IDENTITY
        end
    end

    @testset "encoding — smooth → exact as ε → 0" begin
        base, tr = _OPFEXT.breakpoints_to_triples([207.0, 220.0, 240.0, 258.0],
                                                  [0.44, 0.0, 0.0, -0.60])
        for u in (210.0, 230.0, 250.0, 258.0)
            @test _OPFEXT.curve_value_smooth(base, tr, u, 1e-4) ≈
                  _OPFEXT.curve_value_exact(base, tr, u)   atol=2e-3
        end
    end

    @testset "encoding — Swish approximation error" begin
        # Swish underestimates ReLU *everywhere* (z·σ(z/ε) ≤ max(z,0) for all
        # z), unlike softplus which overestimates it everywhere. The extremum
        # of the signed error is ≈ -0.2785ε and is attained on BOTH sides, at
        # z ≈ ±1.2785ε — compare softplus's one-sided +ε·log(2) at z = 0.
        ε = 1.0
        relu(z) = max(z, 0.0)
        errs = [_OPFEXT._swish_value(z, ε) - relu(z)
                for z in range(-8.0, 8.0; length=40001)]
        @test maximum(errs) ≤ 0.0
        @test minimum(errs) ≈ -0.2784645 atol=1e-6

        for peak_t in (-1.27846, 1.27846)
            @test _OPFEXT._swish_value(peak_t, ε) - relu(peak_t) ≈
                  -0.2784645 atol=2e-4
        end

        @test _OPFEXT._swish_value(-1.0e6, 1e-9) == -0.0
        @test isfinite(_OPFEXT._swish_value(1.0e6, 1e-9))

        # A hinge sum with mixed-sign slopes turns that uniform underestimate
        # into a curve *overshoot*: the negative-slope hinge contributes
        # -a·(negative error) > 0 just below the breakpoint.
        @test _OPFEXT.curve_value_smooth(
            1.0, ((-0.8 / 7, 253.0), (0.8 / 7, 260.0)),
            253.0 - 1.27846, 1.0; encoding=:swish) > 1.0

        @test_throws ArgumentError _OPFEXT.curve_value_smooth(
            1.0, ((-0.8 / 7, 253.0),), 253.0, 1.0; encoding=:unknown)
        # Validation does not depend on there being any hinge to evaluate.
        @test_throws ArgumentError _OPFEXT.curve_value_smooth(
            1.0, (), 253.0, 1.0; encoding=:unknown)
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Volt-watt: at a stiff high terminal voltage the active-power cap curtails
    # the IBR well below p_max, binding exactly to the smooth curve.
    # ─────────────────────────────────────────────────────────────────────────
    _volt_watt_net(vsrc) = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
                   "v_min":[200.0],"v_max":[280.0]},
            "b1": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
                   "v_min":[200.0],"v_max":[280.0]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
             "v_magnitude":[$(vsrc)],"v_angle":[0.0],"cost":[1.0]}},
         "linecode":{"lc":{"R_series_1_1":0.01}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1",
             "terminal_map_from":["1"],"terminal_map_to":["1"],
             "linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","n"],
             "configuration":"SINGLE_PHASE","p_nom":[100.0],"q_nom":[0.0]}},
         "control_profile":{"vw":{"volt_watt":{
             "voltage_reference":"PN_PER_PHASE",
             "breakpoints":[253.0,260.0],"p_limits":[0.20,1.00],
             "p_unit":"VA_FRACTION","p_ref":"S_MAX"}}},
         "ibr":{"pv1":{"bus":"b1","terminal_map":["1","n"],
             "topology":"SINGLE_PHASE","prime_mover":"PV",
             "s_max":[3000.0],"p_max":[3000.0],"p_min":[0.0],
             "q_min":[0.0],"q_max":[0.0],
             "control_profile":"vw","cost":[0.1]}}}
        """; from_string=true)

    @testset "volt_watt — curtailment binds to curve" begin
        net = _volt_watt_net(260.0)
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")

        vm  = res["bus"]["b1"]["1"]["vm"]
        pg  = res["ibr"]["pv1"]["1"]["pg"]

        # Reconstruct the cap the builder applies at the solved voltage.
        base, tr = _OPFEXT.breakpoints_to_triples([253.0, 260.0], [1.0, 0.2])
        ε   = 2e-3 * (253.0 + 260.0) / 2
        cap = 3000.0 * _OPFEXT.curve_value_smooth(base, tr, vm, ε)

        @test pg ≈ cap        atol = 5.0        # P binds to the curtailment cap
        @test pg < 0.4 * 3000.0                  # substantially curtailed
        @test vm > 253.0                         # droop region is active
    end

    @testset "volt_watt — SI / per-unit invariance" begin
        net = _volt_watt_net(260.0)
        pg_si = solve_opf(net; per_unit=false)["ibr"]["pv1"]["1"]["pg"]
        pg_pu = solve_opf(net; per_unit=true)["ibr"]["pv1"]["1"]["pg"]
        @test pg_si ≈ pg_pu   rtol = 1e-3
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Volt-var: a resistive line decouples Q from voltage, so the terminal sits
    # at the (stiff) source voltage and Q is driven onto the curve.
    # ─────────────────────────────────────────────────────────────────────────
    _volt_var_net(vsrc) = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
                   "v_min":[200.0],"v_max":[280.0]},
            "b1": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
                   "v_min":[200.0],"v_max":[280.0]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
             "v_magnitude":[$(vsrc)],"v_angle":[0.0],"cost":[1.0]}},
         "linecode":{"lc":{"R_series_1_1":0.02}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1",
             "terminal_map_from":["1"],"terminal_map_to":["1"],
             "linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","n"],
             "configuration":"SINGLE_PHASE","p_nom":[200.0],"q_nom":[0.0]}},
         "control_profile":{"vv":{"volt_var":{
             "voltage_reference":"PN_PER_PHASE",
             "breakpoints":[207.0,220.0,240.0,258.0],"q_limits":[-0.60,0.44],
             "q_unit":"VA_FRACTION","q_ref":"VAR_MAX"}}},
         "ibr":{"pv1":{"bus":"b1","terminal_map":["1","n"],
             "topology":"SINGLE_PHASE","prime_mover":"PV",
             "s_max":[3000.0],"p_max":[0.0],"p_min":[0.0],
             "control_profile":"vv","cost":[0.1]}}}
        """; from_string=true)

    @testset "volt-var — semantic IBR auxiliaries are registered" begin
        # These are a public, stable description of the auxiliary quantities
        # used by the native nonlinear formulation.  Consumers such as
        # NLPDiagnostics must not need to inspect ctx.vars or expression names.
        ctx = build_opf_model(_volt_var_net(258.0);
                              per_unit=true, add_objective=false)
        registered = Set(opf_object_keys(ctx; kind=:variable))
        p_key = opf_ibr_power_key("pv1", 1)
        q_key = opf_ibr_power_key("pv1", 1; component=:reactive)
        pg_key = opf_ibr_voltage_magnitude_key(
            "pv1", 1; reference=:single_pg, controller=:single)
        diff_key = opf_ibr_voltage_magnitude_key(
            "pv1", 1; reference=:single_diff, controller=:single)

        @test p_key in registered
        @test q_key in registered
        # The curve monitors the phase-to-neutral voltage, so only that
        # magnitude is built: a magnitude no curve reads has no variable.
        @test diff_key in registered
        @test !(pg_key in registered)
        @test all(opf_object(ctx, key) isa JuMP.VariableRef
                  for key in (p_key, q_key, diff_key))
        @test opf_neutral_labels(ctx) == Set(["n"])

        # Power auxiliaries are part of the semantic registry even when an
        # inverter omits its optional apparent-power rating.
        no_rating = _volt_var_net(258.0)
        delete!(no_rating["ibr"]["pv1"], "s_max")
        no_rating_ctx = build_opf_model(no_rating;
                                        per_unit=true, add_objective=false)
        @test opf_object(no_rating_ctx, p_key) isa JuMP.VariableRef
        @test opf_object(no_rating_ctx, q_key) isa JuMP.VariableRef

        # Declared terminal conventions must be visible through the public
        # context adapter, not only through the fallback "n" convention.
        declared = _volt_var_net(258.0)
        for bus in values(declared["bus"])
            bus["terminal_names"] = [t == "n" ? "ret" : t
                                      for t in bus["terminal_names"]]
            bus["perfectly_grounded_terminals"] = [t == "n" ? "ret" : t
                                                    for t in get(bus,
                                                        "perfectly_grounded_terminals",
                                                        String[])]
        end
        declared["load"]["ld"]["terminal_map"] = ["1", "ret"]
        declared["ibr"]["pv1"]["terminal_map"] = ["1", "ret"]
        declared["terminal_conventions"] = Dict{String,Any}(
            "phase" => ["1"], "neutral" => ["ret"], "earth" => String[])
        declared_ctx = build_opf_model(declared;
                                       per_unit=true, add_objective=false)
        @test opf_neutral_labels(declared_ctx) == Set(["ret"])
    end

    @testset "volt_var — Q follows the droop curve (absorb at high V)" begin
        # per_unit improves conditioning when active power is pinned to zero.
        net = _volt_var_net(258.0)
        res = solve_opf(net; per_unit=true)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")

        vm = res["bus"]["b1"]["1"]["vm"]
        qg = res["ibr"]["pv1"]["1"]["qg"]

        base, tr = _OPFEXT.breakpoints_to_triples([207.0, 220.0, 240.0, 258.0],
                                                  [0.44, 0.0, 0.0, -0.60])
        ε  = 2e-3 * (207.0 + 220.0 + 240.0 + 258.0) / 4
        q_expected = 3000.0 * _OPFEXT.curve_value_smooth(base, tr, vm, ε)

        @test qg ≈ q_expected   atol = 5.0       # Q binds to the curve
        @test qg < -1000.0                       # absorbing near V4
    end

    @testset "volt_var — deadband gives ≈ 0 reactive power" begin
        net = _volt_var_net(230.0)               # between V2=220 and V3=240
        res = solve_opf(net; per_unit=true)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        @test abs(res["ibr"]["pv1"]["1"]["qg"]) < 30.0
    end

    # ─────────────────────────────────────────────────────────────────────────
    # FOUR_LEG voltage_aggregation: PER_PHASE feeds each phase its own magnitude;
    # AVERAGE feeds every phase the mean of the phase magnitudes. An unbalanced
    # source puts the three phases at different voltages, so the two modes are
    # distinguishable: PER_PHASE gives three different Q values, AVERAGE gives
    # the same Q on all phases (equal s_max ⇒ equal droop base).
    # ─────────────────────────────────────────────────────────────────────────
    _volt_var_4leg_net(vref) = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                   "v_min":[200.0,200.0,200.0],"v_max":[280.0,280.0,280.0]},
            "b1": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                   "v_min":[200.0,200.0,200.0],"v_max":[280.0,280.0,280.0]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
             "v_magnitude":[243.0,250.0,257.0],
             "v_angle":[0.0,-2.0944,2.0944],"cost":[1.0,1.0,1.0]}},
         "linecode":{"lc":{"R_series_1_1":0.02,"R_series_2_2":0.02,"R_series_3_3":0.02}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1",
             "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],
             "linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],
             "configuration":"WYE","p_nom":[200.0,200.0,200.0],"q_nom":[0.0,0.0,0.0]}},
         "control_profile":{"vv":{"volt_var":{
             "voltage_reference":"PN_PER_PHASE",
             "breakpoints":[207.0,220.0,240.0,258.0],"q_limits":[-0.60,0.44],
             "q_unit":"VA_FRACTION","q_ref":"VAR_MAX"}}},
         "ibr":{"pv1":{"bus":"b1","terminal_map":["1","2","3","n"],
             "topology":"FOUR_LEG","prime_mover":"PV","voltage_aggregation":"$(vref)",
             "s_max":[3000.0,3000.0,3000.0],"p_max":[0.0,0.0,0.0],"p_min":[0.0,0.0,0.0],
             "control_profile":"vv","cost":[0.1,0.1,0.1]}}}
        """; from_string=true)

    _vv_curve_si(u) = begin
        base, tr = _OPFEXT.breakpoints_to_triples([207.0, 220.0, 240.0, 258.0],
                                                  [0.44, 0.0, 0.0, -0.60])
        ε = 2e-3 * (207.0 + 220.0 + 240.0 + 258.0) / 4
        3000.0 * _OPFEXT.curve_value_smooth(base, tr, u, ε)
    end

    @testset "voltage_aggregation=PER_PHASE — each phase sees its own magnitude" begin
        res = solve_opf(_volt_var_4leg_net("PER_PHASE"); per_unit=true)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")

        invr = res["ibr"]["pv1"]
        for ph in ("1", "2", "3")
            vm = res["bus"]["b1"][ph]["vm"]
            @test invr[ph]["qg"] ≈ _vv_curve_si(vm)   atol = 10.0
        end
        # Unbalanced voltages ⇒ the per-phase Q values genuinely differ.
        qs = [invr[ph]["qg"] for ph in ("1", "2", "3")]
        @test maximum(qs) - minimum(qs) > 100.0

        ctx = build_opf_model(_volt_var_4leg_net("PER_PHASE");
                              per_unit=true, add_objective=false)
        for phase in 1:3
            key = opf_ibr_voltage_magnitude_key(
                "pv1", phase; reference=:pn, controller=:volt_var)
            @test opf_object(ctx, key) isa JuMP.VariableRef
        end
    end

    @testset "voltage_aggregation=AVERAGE — all phases see the mean magnitude" begin
        res = solve_opf(_volt_var_4leg_net("AVERAGE"); per_unit=true)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")

        invr = res["ibr"]["pv1"]
        u_avg = sum(res["bus"]["b1"][ph]["vm"] for ph in ("1", "2", "3")) / 3
        q_expected = _vv_curve_si(u_avg)
        for ph in ("1", "2", "3")
            @test invr[ph]["qg"] ≈ q_expected   atol = 10.0
        end
        # Equal droop base + shared reference ⇒ equal Q across phases.
        qs = [invr[ph]["qg"] for ph in ("1", "2", "3")]
        @test maximum(qs) - minimum(qs) < 10.0

        ctx = build_opf_model(_volt_var_4leg_net("AVERAGE");
                              per_unit=true, add_objective=false)
        for phase in 1:3
            phase_key = opf_ibr_voltage_magnitude_key(
                "pv1", phase; reference=:pn, controller=:volt_var)
            average_key = opf_ibr_voltage_magnitude_key(
                "pv1", phase; reference=:pn_averaged, controller=:volt_var)
            @test opf_object(ctx, phase_key) isa JuMP.VariableRef
            @test opf_object(ctx, average_key) isa JuMP.AbstractJuMPScalar
        end
    end

    @testset "voltage_aggregation=AVERAGE on SINGLE_PHASE — warns, no effect" begin
        net = _volt_var_net(258.0)
        net["ibr"]["pv1"]["voltage_aggregation"] = "AVERAGE"
        res = @test_logs (:warn,) match_mode=:any solve_opf(net; per_unit=true)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # Behavior identical to PER_PHASE: Q still binds to the curve.
        vm = res["bus"]["b1"]["1"]["vm"]
        @test res["ibr"]["pv1"]["1"]["qg"] ≈ _vv_curve_si(vm)   atol = 10.0
    end

    # ─────────────────────────────────────────────────────────────────────────
    # voltage_reference enum: quantity (PN/PG/PP) × aggregation (per-phase/avg).
    # ─────────────────────────────────────────────────────────────────────────
    @testset "voltage_reference — enum split" begin
        @test _OPFEXT._split_voltage_reference("PN_PER_PHASE") == (:PN, false)
        @test _OPFEXT._split_voltage_reference("PG_PER_PHASE") == (:PG, false)
        @test _OPFEXT._split_voltage_reference("PP_PER_PHASE") == (:PP, false)
        @test _OPFEXT._split_voltage_reference("PN_AVERAGED")  == (:PN, true)
        @test _OPFEXT._split_voltage_reference("PG_AVERAGED")  == (:PG, true)
        @test _OPFEXT._split_voltage_reference("PP_AVERAGED")  == (:PP, true)
        @test_throws ArgumentError _OPFEXT._split_voltage_reference("BOGUS")
    end

    @testset "enum _AVERAGED suffix drives aggregation (no legacy voltage_aggregation)" begin
        net = _volt_var_4leg_net("PER_PHASE")
        delete!(net["ibr"]["pv1"], "voltage_aggregation")       # let the enum decide
        net["control_profile"]["vv"]["volt_var"]["voltage_reference"] = "PN_AVERAGED"
        res = solve_opf(net; per_unit=true)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        qs = [res["ibr"]["pv1"][ph]["qg"] for ph in ("1", "2", "3")]
        @test maximum(qs) - minimum(qs) < 10.0          # averaged ⇒ equal Q
    end

    # A displaced (ungrounded) neutral makes PG (|V_φ|) and PN (|V_φ − V_n|)
    # genuinely different references, so the volt-var solution must differ.
    _vv_4leg_disp(quantity) = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                   "v_min":[200.0,200.0,200.0],"v_max":[290.0,290.0,290.0]},
            "b1": {"terminal_names":["1","2","3","n"],
                   "v_min":[200.0,200.0,200.0],"v_max":[290.0,290.0,290.0],"vn_max":40.0}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
             "v_magnitude":[255.0,255.0,255.0],
             "v_angle":[0.0,-2.0944,2.0944],"cost":[1.0,1.0,1.0]}},
         "linecode":{"lc":{"R_series_1_1":0.05,"R_series_2_2":0.05,
                           "R_series_3_3":0.05,"R_series_4_4":0.05}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1",
             "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],
             "linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],
             "configuration":"WYE","p_nom":[4000.0,0.0,0.0],"q_nom":[0.0,0.0,0.0]}},
         "control_profile":{"vv":{"volt_var":{
             "voltage_reference":"$(quantity)",
             "breakpoints":[207.0,220.0,240.0,258.0],"q_limits":[-0.60,0.44],
             "q_unit":"VA_FRACTION","q_ref":"VAR_MAX"}}},
         "ibr":{"pv1":{"bus":"b1","terminal_map":["1","2","3","n"],
             "topology":"FOUR_LEG","prime_mover":"PV",
             "s_max":[3000.0,3000.0,3000.0],"p_max":[0.0,0.0,0.0],"p_min":[0.0,0.0,0.0],
             "control_profile":"vv","cost":[0.1,0.1,0.1]}}}
        """; from_string=true)

    @testset "PG vs PN differ when the neutral is displaced" begin
        qvec(quantity) = begin
            res = solve_opf(_vv_4leg_disp(quantity); per_unit=true)
            @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
            [res["ibr"]["pv1"][ph]["qg"] for ph in ("1", "2", "3")]
        end
        # PG monitors |V_φ|, PN monitors |V_φ − V_n|; a displaced neutral makes the
        # per-phase droop responses differ even if the totals happen to coincide.
        q_pg = qvec("PG_PER_PHASE")
        q_pn = qvec("PN_PER_PHASE")
        @test maximum(abs.(q_pg .- q_pn)) > 30.0
    end

    # ─────────────────────────────────────────────────────────────────────────
    # THREE_LEG: droop unsupported — the build is refused.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "THREE_LEG — droop refused" begin
        net = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["1","2","3"],
                   "v_min":[390.0,390.0,390.0],"v_max":[460.0,460.0,460.0]},
            "b1": {"terminal_names":["1","2","3"],
                   "v_min":[390.0,390.0,390.0],"v_max":[460.0,460.0,460.0]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
             "v_magnitude":[400.0,400.0,400.0],
             "v_angle":[0.0,-2.0944,2.0944],"cost":[1.0,1.0,1.0]}},
         "linecode":{"lc":{"R_series_1_1":0.01,"R_series_2_2":0.01,"R_series_3_3":0.01}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1",
             "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],
             "linecode":"lc","length":10.0}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","2","3"],
             "configuration":"DELTA",
             "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]}},
         "control_profile":{"vv":{"volt_var":{
             "voltage_reference":"PN_PER_PHASE",
             "breakpoints":[207.0,220.0,240.0,258.0],"q_limits":[-0.60,0.44],
             "q_unit":"VA_FRACTION","q_ref":"VAR_MAX"}}},
         "ibr":{"pv1":{"bus":"b1","terminal_map":["1","2","3"],
             "topology":"THREE_LEG","prime_mover":"PV",
             "s_max":[3000.0,3000.0,3000.0],
             "p_max":[2000.0,2000.0,2000.0],"p_min":[0.0,0.0,0.0],
             "q_min":[-1000.0,-1000.0,-1000.0],"q_max":[1000.0,1000.0,1000.0],
             "control_profile":"vv","cost":[0.1,0.1,0.1]}}}
        """; from_string=true)

        @test_throws ArgumentError solve_opf(net)
        delete!(net["ibr"]["pv1"], "control_profile")      # the same device without the droop
        @test solve_opf(net)["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    end

    # ─────────────────────────────────────────────────────────────────────────
    # A control the engine cannot apply as declared stops the build, and
    # validation reports the code the message names.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "unsupported control settings are refused" begin
        D = Dict{String,Any}
        vw() = D("breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0])
        integrity(net) = (f = Finding[]; BMOPFTools.integrity_check(net, f); f)
        four(change!) = (net = _volt_var_4leg_net("PER_PHASE"); change!(net); net)
        vv!(field, value) = four(n -> n["control_profile"]["vv"]["volt_var"][field] = value)
        vw!(field, value) = four(n -> n["control_profile"]["vv"] =
            D("volt_watt" => merge(vw(), D(field => value))))
        one_phase(ref) = four() do n
            merge!(n["ibr"]["pv1"], D("terminal_map" => ["1", "n"], "s_max" => [3000.0],
                "p_min" => [0.0], "p_max" => [0.0]))
            n["control_profile"]["vv"]["volt_var"]["voltage_reference"] = ref
        end
        unsupported = "E.INT.DROOP_UNSUPPORTED"
        refused = (
            (vv!("breakpoints", [207.0, 220.0, 240.0]), "E.INT.VOLT_VAR_SHAPE", "4 breakpoints"),
            (vv!("q_limits", [0.44]), "E.INT.VOLT_VAR_SHAPE", "2 q_limits"),
            (vv!("q_unit", "VAR"), unsupported, "q_unit"),
            (vv!("q_ref", "VAR_AVAILABLE"), unsupported, "q_ref"),
            (vv!("p_min_for_q", 0.1), unsupported, "p_min_for_q"),
            (vv!("voltage_reference", "BOGUS"), unsupported, "BOGUS"),
            (vw!("p_limits", [1.0]), "E.INT.VOLT_WATT_SHAPE", "2 p_limits"),
            (vw!("p_unit", "W"), unsupported, "p_unit"),
            (vw!("p_ref", "P_RATED"), unsupported, "P_RATED"),
            (four(n -> n["control_profile"]["vv"]["volt_var"] = "curve"), unsupported, "object"),
            (four(n -> n["control_profile"]["vv"]["power_factor"] = D("pf" => 0.95)),
             "E.INT.CONTROL_PROFILE_CONFLICT", "power_factor"),
            (four(n -> n["control_profile"]["vv"] = D("volt_var" => n["control_profile"]["vv"]["volt_var"],
                "volt_watt" => vw(), "power_factor" => D("pf" => 0.95))),
             "E.INT.CONTROL_PROFILE_CONFLICT", "volt_var"),
            # The laws the data model only reserves a name for, alone or beside
            # a law that is modeled.
            ((four(n -> n["control_profile"]["vv"] = D(law => D("x" => 1.0))),
              "E.INT.CONTROL_LAW_UNSUPPORTED", law) for law in ("watt_var", "watt_pf",
              "power_sharing", "sequence_current_limits", "droop", "gfm_voltage"))...,
            (four(n -> n["control_profile"]["vv"]["watt_var"] = D("x" => 1.0)),
             "E.INT.CONTROL_LAW_UNSUPPORTED", "watt_var"),
            (four(n -> n["ibr"]["pv1"]["control_profile"] = "missing"),
             "E.INT.UNKNOWN_CONTROL_PROFILE", "missing"),
            (four(n -> n["ibr"]["pv1"]["voltage_aggregation"] = "MEAN"),
             "E.INT.VOLTAGE_AGGREGATION_INVALID", "MEAN"),
            (one_phase("PP_PER_PHASE"), unsupported, "two phases"),
        )
        for (net, code, word) in refused, per_unit in (false, true)
            err = try build_opf_model(net; per_unit); nothing catch e; e end
            @test err isa ArgumentError
            err isa ArgumentError &&
                @test all(w -> occursin(w, err.msg), ("'pv1'", code, word))
            @test any(f -> f.code == code && f.severity == ERROR, integrity(net))
        end
        # solve_pf names the control setting, not a free reactive power.
        err = try solve_pf(vv!("q_unit", "VAR")); nothing catch e; e end
        @test err isa ArgumentError && occursin("q_unit", err.msg)

        # Still accepted: the unchanged case, a bad profile that no IBR uses, a
        # phase-to-neutral reference on one phase, and explicit default options.
        accepted = (four(identity),
            four(n -> n["control_profile"]["unused"] = D("volt_var" => D("q_unit" => "VAR"))),
            one_phase("PN_PER_PHASE"),
            (vw!("p_ref", ref) for ref in ("S_MAX", "P_MAX"))...)
        for net in accepted
            @test (build_opf_model(net); true)
            @test !any(f -> f.component_type == :ibr && f.code == unsupported, integrity(net))
        end
    end

    @testset "PN reference without a neutral terminal is the coil voltage" begin
        # The coils of a FOUR_LEG unit with no neutral terminal return to the
        # 0 V reference, so PN and PG name the same voltage.
        qg_atol = 1.0   # var on a 3 kVA coil; the law is an equality at the solution
        q(ref) = begin
            net = _volt_var_4leg_net("PER_PHASE")
            net["ibr"]["pv1"]["terminal_map"] = ["1", "2", "3"]
            net["control_profile"]["vv"]["volt_var"]["voltage_reference"] = ref
            res = solve_opf(net; per_unit=true)
            @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
            [(res["ibr"]["pv1"][p]["qg"], _vv_curve_si(res["bus"]["b1"][p]["vm"]))
             for p in ("1", "2", "3")]
        end
        for ref in ("PN_PER_PHASE", "PG_PER_PHASE"), (qg, curve) in q(ref)
            @test qg ≈ curve atol = qg_atol
        end
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Validation: droop sub-object integrity checks.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "validation — integrity checks" begin
        conflict = parse_bmopf("""
        {"bus":{"b":{"terminal_names":["1","n"]}},
         "control_profile":{"cp":{"power_factor":{"pf":0.95},
             "volt_var":{"breakpoints":[207.0,220.0,240.0,258.0],
                         "q_limits":[-0.6,0.44],"q_unit":"VA_FRACTION","q_ref":"VAR_MAX"}}}}
        """; from_string=true)
        f = Finding[]
        BMOPFTools.integrity_check(conflict, f)
        @test any(x -> x.code == "E.INT.CONTROL_PROFILE_CONFLICT", f)

        badshape = parse_bmopf("""
        {"bus":{"b":{"terminal_names":["1","n"]}},
         "control_profile":{"cp":{
             "volt_var":{"breakpoints":[207.0,220.0,240.0],
                         "q_limits":[-0.6,0.44],"q_unit":"VA_FRACTION","q_ref":"VAR_MAX"}}}}
        """; from_string=true)
        f = Finding[]
        BMOPFTools.integrity_check(badshape, f)
        @test any(x -> x.code == "E.INT.VOLT_VAR_SHAPE", f)

        unsupported = parse_bmopf("""
        {"bus":{"b":{"terminal_names":["1","n"]}},
         "control_profile":{"cp":{
             "volt_var":{"breakpoints":[207.0,220.0,240.0,258.0],
                         "q_limits":[-0.6,0.44],"q_unit":"VA_FRACTION",
                         "q_ref":"VAR_AVAILABLE"}}}}
        """; from_string=true)
        f = Finding[]
        BMOPFTools.integrity_check(unsupported, f)
        @test any(x -> x.code == "E.INT.DROOP_UNSUPPORTED", f)

        bad_vref = parse_bmopf("""
        {"bus":{"b":{"terminal_names":["1","2","3","n"]}},
         "ibr":{"pv1":{"bus":"b","terminal_map":["1","2","3","n"],
             "topology":"FOUR_LEG","prime_mover":"PV","voltage_aggregation":"MEDIAN",
             "s_max":[3000.0,3000.0,3000.0]}}}
        """; from_string=true)
        f = Finding[]
        BMOPFTools.integrity_check(bad_vref, f)
        @test any(x -> x.code == "E.INT.VOLTAGE_AGGREGATION_INVALID", f)
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Augmentation: config-driven regional defaults fill a blank sub-object.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "augmentation — Queensland defaults" begin
        cfg = deepcopy(BMOPFTools.load_config())
        cfg["augment"]["smart_ibr"]["enabled"] = true
        cfg["augment"]["smart_ibr"]["region"]  = "Aus_A"

        # No source reaches the bus, so its nominal voltage is declared.
        net = parse_bmopf("""
        {"bus":{"b":{"terminal_names":["1","n"],"v_declared":230.0}},
         "control_profile":{"qld":{"volt_var":{},"volt_watt":{}}},
         "ibr":{"pv1":{"bus":"b","terminal_map":["1","n"],
             "topology":"SINGLE_PHASE","prime_mover":"PV","s_max":[3000.0],
             "control_profile":"qld"}}}
        """; from_string=true)

        net′, _ = augment_case(net; config=cfg, recipe=AugmentationRecipe(
            apply_v_bounds=false, apply_vpn_bounds=false, apply_vpp_bounds=false,
            apply_vneg_bounds=false, apply_thermal=false, apply_q_bounds=false,
            apply_slack_generator=false, apply_ibr=false))

        vv = net′["control_profile"]["qld"]["volt_var"]
        vw = net′["control_profile"]["qld"]["volt_watt"]
        @test vv["breakpoints"] == [207.0, 220.0, 240.0, 258.0]
        @test vv["q_limits"]    == [-0.60, 0.44]
        @test vw["breakpoints"] == [253.0, 260.0]
        @test vw["p_limits"]    == [0.20, 1.00]
    end

end  # @testset "Volt-var / Volt-watt"

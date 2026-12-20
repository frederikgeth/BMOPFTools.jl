# Shared terminal-voltage magnitude variables (ext/BMOPFOpfExt/voltage_magnitude.jl).
#
# Every model part that needs an unsquared voltage magnitude |U_t − U_ref| as a
# variable (IBR volt-var/volt-watt monitors, the constant-current part of a
# voltage-dependent load) draws it from one per-context cache. These tests
# check the structure (how many magnitude variables and definition rows a
# model carries) and that a shared variable still equals the magnitude of the
# solved phasors and still drives each law that reads it.

const _VMCX = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

@testset "Shared terminal-voltage magnitudes" begin
    # Residual of a magnitude definition u² == |ΔU|² at a point solved with
    # SOLVER_TIGHT_HINGE (constraint violation 1e-9 on the scaled problem):
    # 1e-6 V is three orders of magnitude above it at 230 V.
    MAG_ATOL_V = 1e-6
    # The load-law row P == p_nom·u/v_nom holds to the same residual; relative
    # to a 100 W coil that is far below 1e-8.
    LAW_RTOL = 1e-8

    # A 4-wire feeder: grounded source, one line with a neutral conductor, and
    # bus b1 whose neutral floats unless `grounded_b1`. IBRs are FOUR_LEG units
    # with a volt-var curve monitoring `vref`; `load_model` sets the WYE load's
    # law. The `vpn_min` floor at b1 is what puts a constant-current load on
    # its magnitude variable (without a stamped floor it uses a log lift).
    function case(; vrefs=["PN_PER_PHASE"], grounded_b1=false,
                  load_model="constant_power")
        b1_ground = grounded_b1 ? "\"perfectly_grounded_terminals\":[\"n\"]," : ""
        profiles = join(("\"vv$i\":{\"volt_var\":{\"voltage_reference\":\"$v\"," *
            "\"breakpoints\":[207.0,220.0,240.0,258.0],\"q_limits\":[-0.60,0.44]," *
            "\"q_unit\":\"VA_FRACTION\",\"q_ref\":\"VAR_MAX\"}}"
            for (i, v) in enumerate(vrefs)), ",")
        ibrs = join(("\"pv$i\":{\"bus\":\"b1\",\"terminal_map\":[\"1\",\"2\",\"3\",\"n\"]," *
            "\"topology\":\"FOUR_LEG\",\"prime_mover\":\"PV\"," *
            "\"s_max\":[3000.0,3000.0,3000.0],\"p_max\":[0.0,0.0,0.0],\"p_min\":[0.0,0.0,0.0]," *
            "\"control_profile\":\"vv$i\",\"cost\":[0.1,0.1,0.1]}"
            for i in eachindex(vrefs)), ",")
        law = load_model == "constant_current" ?
            ",\"model\":\"constant_current\",\"v_nom\":[230.0]" : ""
        parse_bmopf("""
            {"bus":{
                "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                       "v_min":[200.0,200.0,200.0],"v_max":[280.0,280.0,280.0]},
                "b1": {"terminal_names":["1","2","3","n"],$(b1_ground)
                       "v_min":[200.0,200.0,200.0],"v_max":[280.0,280.0,280.0],
                       "vpn_min":[190.0,190.0,190.0]}},
             "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3","n"],
                 "v_magnitude":[243.0,250.0,257.0],
                 "v_angle":[0.0,-2.0944,2.0944],"cost":[1.0,1.0,1.0]}},
             "linecode":{"lc":{"R_series_1_1":0.02,"R_series_2_2":0.02,
                 "R_series_3_3":0.02,"R_series_4_4":0.02}},
             "line":{"l1":{"bus_from":"src","bus_to":"b1",
                 "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],
                 "linecode":"lc","length":1.0}},
             "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],
                 "configuration":"WYE","p_nom":[300.0,200.0,100.0],
                 "q_nom":[0.0,0.0,0.0]$(law)}},
             "control_profile":{$(profiles)},
             "ibr":{$(ibrs)}}
            """; from_string=true)
    end

    built(net) = build_opf_model(net; per_unit=true, add_objective=false)
    n_magnitudes(ctx) = _VMCX._n_terminal_voltage_magnitudes(ctx)
    n_definitions(ctx) = count(k -> k.family == :bus_voltage_magnitude_definition,
                               opf_object_keys(ctx; kind=:constraint))
    n_umag(ctx) = count(v -> startswith(JuMP.name(v), "umag"),
                        JuMP.all_variables(opf_model(ctx)))

    @testset "one IBR: one magnitude per monitored phase" begin
        for vref in ("PN_PER_PHASE", "PG_PER_PHASE", "PP_PER_PHASE")
            ctx = built(case(vrefs=[vref]))
            @test n_magnitudes(ctx) == 3
            @test n_definitions(ctx) == 3
            @test n_umag(ctx) == 3
        end
    end

    @testset "two IBRs at one bus with the same monitor share" begin
        ctx = built(case(vrefs=["PN_PER_PHASE", "PN_PER_PHASE"]))
        @test n_magnitudes(ctx) == 3
        @test n_definitions(ctx) == 3
        for phase in 1:3
            u1 = opf_object(ctx, opf_ibr_voltage_magnitude_key(
                "pv1", phase; reference=:pn, controller=:volt_var))
            u2 = opf_object(ctx, opf_ibr_voltage_magnitude_key(
                "pv2", phase; reference=:pn, controller=:volt_var))
            @test u1 === u2
        end
        # Different monitored quantities do not share.
        ctx = built(case(vrefs=["PN_PER_PHASE", "PP_PER_PHASE"]))
        @test n_magnitudes(ctx) == 6
    end

    @testset "a grounded reference is earth: PN and PG share" begin
        ctx = built(case(vrefs=["PN_PER_PHASE", "PG_PER_PHASE"], grounded_b1=true))
        @test n_magnitudes(ctx) == 3
        floating = built(case(vrefs=["PN_PER_PHASE", "PG_PER_PHASE"]))
        @test n_magnitudes(floating) == 6
    end

    @testset "pair order does not matter" begin
        ctx = built(case())
        u = _VMCX._terminal_voltage_magnitude!(ctx, "b1", "2", "1")
        @test u === _VMCX._terminal_voltage_magnitude!(ctx, "b1", "1", "2")
        @test _VMCX._terminal_magnitude_index(ctx, "b1", "2", "1") == ("b1", "1", "2")
        @test_throws ArgumentError _VMCX._terminal_voltage_magnitude!(ctx, "b1", "1", "1")
    end

    @testset "a constant-current load coil shares with a PN monitor" begin
        ctx = built(case(vrefs=["PN_PER_PHASE"], load_model="constant_current"))
        @test n_magnitudes(ctx) == 3
        keys_c = Set(opf_object_keys(ctx; kind=:constraint))
        for k in 1:3
            s = opf_object(ctx, OpfModelKey(:variable, :load_voltage_magnitude, ("ld", k)))
            u = opf_object(ctx, opf_ibr_voltage_magnitude_key(
                "pv1", k; reference=:pn, controller=:volt_var))
            @test s === u
            @test OpfModelKey(:constraint, :load_voltage_magnitude_definition, ("ld", k)) ∉ keys_c
            @test OpfModelKey(:constraint, :load_voltage_magnitude_lower_bound, ("ld", k)) in keys_c
            # The start of the shared magnitude agrees with the start of the
            # load's squared magnitude, which is the same number squared.
            W = opf_object(ctx, OpfModelKey(:variable, :load_voltage_squared, ("ld", k)))
            @test JuMP.start_value(s)^2 ≈ JuMP.start_value(W) rtol=RTOL_IDENTITY
        end
        # Without an IBR the load still builds exactly its three magnitudes.
        net = case(load_model="constant_current")
        delete!(net, "ibr"); delete!(net, "control_profile")
        @test n_magnitudes(built(net)) == 3
    end

    @testset "shared magnitudes solve to the phasor magnitudes and drive both laws" begin
        net = case(vrefs=["PN_PER_PHASE"], load_model="constant_current")
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit=false)
        for (k, v) in SOLVER_TIGHT_HINGE
            set_attribute(opf_model(ctx), k, v)
        end
        optimize_opf!(ctx)
        @test string(JuMP.termination_status(opf_model(ctx))) in SOLVED_STATUSES
        res = extract_result(ctx)
        un = complex(res["bus"]["b1"]["n"]["vr"], res["bus"]["b1"]["n"]["vi"])
        for (k, t) in enumerate(("1", "2", "3"))
            ut = complex(res["bus"]["b1"][t]["vr"], res["bus"]["b1"][t]["vi"])
            mag = abs(ut - un)
            u = opf_object(ctx, opf_ibr_voltage_magnitude_key(
                "pv1", k; reference=:pn, controller=:volt_var))
            @test JuMP.value(u) ≈ mag atol=MAG_ATOL_V
            # Constant-current law: P = p_nom · |ΔU| / v_nom, from the phasors.
            p_nom = net["load"]["ld"]["p_nom"][k]
            @test res["load"]["ld"][t]["pd"] ≈ p_nom * mag / 230.0 rtol=LAW_RTOL
        end
    end
end

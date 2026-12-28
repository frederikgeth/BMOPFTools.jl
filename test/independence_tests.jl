# Independence of input, solve and result extraction (issue #553).
#
# Included from the OpenDSS block of runtests.jl, after opendss_oracle_helpers.jl,
# so JuMP, Ipopt and OpenDSSDirect are present.

include(joinpath(@__DIR__, "roundtrip_helpers.jl"))
#
# Two questions. First, what does each of three voltage comparisons between a
# hand-built network, the imported deck and OpenDSS show, and what can it not
# show? Second, what can the solution checker reconstruct on its own from a
# result, and what does it take on trust?

# ─────────────────────────────────────────────────────────────────────────────
# Fault injection into a solved result: what profile_solution detects.
#
# One fault at a time is injected into the result of a three-phase feeder and
# the new warning or error Findings are recorded. This is a characterization
# of the checks this feeder exercises: constant-power load against nameplate,
# the network balance from reported injections and losses, bounds, and
# internal phasor consistency. The checker also reconstructs some relations
# from the solved voltages (voltage-dependent load laws, shunt power, the
# volt-watt cap, DC branch Ohm's law) that this feeder does not exercise. It
# also recomputes the nodal current balance, the line end currents and the
# device power S = V·conj(I) from the case (issue #566), so the five faults
# that once passed undetected are now caught, each by the checks that read
# the edited quantity.
#
# Every injection must change the result: an edit whose target field is
# missing raises instead of passing as "not detected".
# ─────────────────────────────────────────────────────────────────────────────
@testset "Solution checker: which injected faults it detects (#553)" begin
    begin
        net = parse_bmopf("""
        {"bus":{"src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
                "b":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                     "v_min":[200.0,200.0,200.0],"v_max":[250.0,250.0,250.0]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],"v_magnitude":[230.0,230.0,230.0],
             "v_angle":[0.0,-2.0943951023931953,2.0943951023931953]}},
         "linecode":{"lc":{"R_series_1_1":0.1,"R_series_2_2":0.1,"R_series_3_3":0.1,
                           "X_series_1_1":0.05,"X_series_2_2":0.05,"X_series_3_3":0.05}},
         "line":{"l":{"bus_from":"src","bus_to":"b","terminal_map_from":["1","2","3"],
                      "terminal_map_to":["1","2","3"],"linecode":"lc","length":1.0,
                      "i_max":[200.0,200.0,200.0]}},
         "load":{"ld":{"bus":"b","terminal_map":["1","2","3","n"],"configuration":"WYE",
                       "p_nom":[10000.0,8000.0,6000.0],"q_nom":[2000.0,1500.0,1000.0]}}}
        """; from_string=true)
        res = solve_opf(net; solver_options=SOLVER_TIGHT)
        @test res["termination_status"] in SOLVED_STATUSES
        flagged(r) = Set(f.code for f in profile_solution(net, r).findings if f.severity != BMOPFTools.INFO)
        @test isempty(flagged(res))     # the clean result raises nothing

        function inject(edit!)
            r = deepcopy(res); edit!(r)
            r == res && error("the injected edit left the result unchanged")
            return flagged(r)
        end
        function scale!(d, keys, f)
            for k in keys
                haskey(d, k) || error("injected field '$k' is missing from the result")
                d[k] *= f
            end
        end

        # Detected.
        kcl = "E.SOL.KCL_RESIDUAL"; branch = "E.SOL.BRANCH_CURRENT_RESIDUAL"
        power = "E.SOL.DEVICE_POWER_RESIDUAL"
        # A missing load is missing evidence: the nodal balance leaves its
        # terminals unassessed and the aggregate balance is not assessed,
        # rather than read with the load as zero. The second code names the
        # nodal-balance rows left unassessed.
        @test inject(r -> delete!(r["load"], "ld")) ==
              Set(["W.SOL.INCOMPLETE_RESULT", "W.SOL.CHECK_UNASSESSED"])
        @test inject(r -> (r["load"]["ld"]["1"]["pd"] += 1000; r["load"]["ld"]["2"]["pd"] -= 1000)) ==
              Set(["E.SOL.LOAD_RESIDUAL", power])
        @test inject(r -> (r["bus"]["b"]["1"]["vr"] *= 1.02)) ==
              Set(["E.SOL.PHASOR_INCONSISTENT", kcl, branch, power])
        @test inject(r -> (r["losses"]["p_loss"] += 500)) == Set(["E.SOL.POWER_BALANCE"])

        # Faults in quantities the checker once took on trust. A line current
        # is read by the line check, and its magnitude by the throughput row of
        # the device power, which a changed sign leaves alone; a voltage by all
        # three; a load current by the nodal balance and the device power.
        @test inject(r -> scale!(r["line"]["l"]["1"], ("cr_fr", "ci_fr", "cr_to", "ci_to"), -1)) ==
              Set([branch])
        @test inject(r -> ((b = r["bus"]["b"]); (b["1"], b["2"]) = (b["2"], b["1"]))) ==
              Set([kcl, branch, power])
        @test inject(r -> scale!(r["bus"]["b"]["1"], ("vr", "vi", "vm"), 1.02)) ==
              Set([kcl, branch, power])
        @test inject(r -> scale!(r["load"]["ld"]["1"], ("crd", "cid"), 1.1)) == Set([kcl, power])
        @test inject(r -> scale!(r["line"]["l"]["1"], ("cr_fr", "ci_fr", "cm_fr"), 1.1)) ==
              Set([branch, power])
    end
end

# ─────────────────────────────────────────────────────────────────────────────
# Load-law reconstruction for DELTA loads (#566).
#
# A delta coil sits line to line, from terminal k to terminal k+1 cyclically
# (one coil across the pair for a two-terminal delta). The checker once
# evaluated the load law at the phase-to-ground voltage, so tightly solved
# delta ZIP and constant-impedance loads raised false E.SOL.LOAD_MODEL_RESIDUAL
# warnings (pd ≈ 7770 W against a "model" 2606 W). The closed-form
# constant-impedance law p = p_nom·|V_k − V_k+1|²/v_nom², evaluated here from
# the solved bus voltages, is the independent evidence that the engine is
# right; the checker must agree with it, and must still flag a tampered coil.
# ─────────────────────────────────────────────────────────────────────────────
@testset "Solution checker: delta load-law reconstruction (#566)" begin
    # SOLVER_TIGHT closes the load-law constraints to about 1e-11 in per-unit;
    # 1e-8 relative leaves margin for the per-unit-to-SI scaling.
    DELTA_LAW_RTOL = 1e-8
    # Tamper size: far above the checker's 1 W residual threshold.
    DELTA_TAMPER_W = 100.0
    v_nom = 230.0 * sqrt(3)
    zip_coeffs = "\"alpha_z\":0.3,\"alpha_i\":0.3,\"alpha_p\":0.4," *
                 "\"beta_z\":0.5,\"beta_i\":0.2,\"beta_p\":0.3,"
    function delta_net(model, coeffs)
        parse_bmopf("""
        {"bus":{"src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
                "b":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],"v_magnitude":[230.0,230.0,230.0],
             "v_angle":[0.0,-2.0943951023931953,2.0943951023931953]}},
         "linecode":{"lc":{"R_series_1_1":0.1,"R_series_2_2":0.1,"R_series_3_3":0.1,
                           "X_series_1_1":0.05,"X_series_2_2":0.05,"X_series_3_3":0.05}},
         "line":{"l":{"bus_from":"src","bus_to":"b","terminal_map_from":["1","2","3"],
                      "terminal_map_to":["1","2","3"],"linecode":"lc","length":1.0}},
         "load":{"d3":{"bus":"b","terminal_map":["1","2","3"],"configuration":"DELTA",
                       "model":"$model",$coeffs "v_nom":$v_nom,
                       "p_nom":[8000.0,6000.0,4000.0],"q_nom":[1500.0,1000.0,500.0]},
                 "d2":{"bus":"b","terminal_map":["2","3"],"configuration":"DELTA",
                       "model":"$model",$coeffs "v_nom":$v_nom,
                       "p_nom":[3000.0],"q_nom":[600.0]}}}
        """; from_string=true)
    end
    model_warnings(net, r) =
        [f for f in profile_solution(net, r).findings if f.code == "E.SOL.LOAD_MODEL_RESIDUAL"]

    for (model, coeffs) in (("constant_impedance", ""), ("zip", zip_coeffs))
        @testset "$model" begin
            net = delta_net(model, coeffs)
            res = solve_opf(net; solver_options=SOLVER_TIGHT)
            @test res["termination_status"] in SOLVED_STATUSES

            if model == "constant_impedance"
                # Closed-form law per coil, from the solved line-to-line voltages.
                V(t) = complex(res["bus"]["b"][t]["vr"], res["bus"]["b"][t]["vi"])
                coils = (("d3", "1", "2", 8000.0), ("d3", "2", "3", 6000.0),
                         ("d3", "3", "1", 4000.0), ("d2", "2", "3", 3000.0))
                for (lid, tp, tn, p0) in coils
                    @test isapprox(res["load"][lid][tp]["pd"],
                                   p0 * abs2(V(tp) - V(tn)) / v_nom^2; rtol=DELTA_LAW_RTOL)
                end
            end

            # Positive: no false warning for three- or two-terminal delta coils.
            @test isempty(model_warnings(net, res))

            # Negative: one tampered delta coil is flagged, and only that coil.
            for (lid, t) in (("d3", "2"), ("d2", "2"))
                r = deepcopy(res)
                r["load"][lid][t]["pd"] += DELTA_TAMPER_W
                w = model_warnings(net, r)
                @test length(w) == 1
                @test w[1].component_id == lid && w[1].detail["terminal"] == t
            end

            # Null coil endpoint: the second terminal of the two-terminal
            # delta coil d2 (2 → 3) reads `nothing`, as JSON null restores it.
            # The checker reports an incomplete result instead of throwing.
            r = deepcopy(res)
            r["bus"]["b"]["3"]["vr"] = nothing
            rep = profile_solution(net, r)
            @test "W.SOL.INCOMPLETE_RESULT" in Set(f.code for f in rep.findings)
        end
    end
end

# ─────────────────────────────────────────────────────────────────────────────
# Attribution: native network, imported deck, and OpenDSS.
#
# For each deck there is a BMOPF network written by hand from the same
# specification as the deck (native), and the deck imported with from_dss
# (import). The three pairwise comparisons differ in what their sides share:
#
#   native against OpenDSS   only the specification; no conversion involved
#   import against native    the solver; differs by the conversion of the deck
#   import against OpenDSS   the deck itself
#
# Measured on these five decks: the import agrees with OpenDSS within 5.3e-6 V
# (1.1e-7 relative), the native networks within 0.025 V (1.4e-5 relative). The
# native residual sits at the source bus: OpenDSS's `model=ideal` keeps a
# µΩ-scale source impedance, which the importer reproduces as an internal
# source branch and the hand-built networks omit, so the native networks are
# not exactly the circuit of the deck.
#
# These are node-voltage comparisons on five fixtures. They show agreement of
# voltages there; they do not show that the conversion is exact (a field the
# fixtures do not exercise, or one that leaves the voltages unchanged, is not
# tested), and a difference in one pairing cannot be attributed to the physics
# or the conversion alone, since differences can compensate.
# ─────────────────────────────────────────────────────────────────────────────
const IMPORT_ODS_ATOL_V = 1e-4     # V: 19 times the worst observed (5.3e-6 V)
const IMPORT_ODS_RTOL = 1e-6       # 9 times the worst observed (1.1e-7)

@testset "Attribution: native, imported and OpenDSS solutions (#553)" begin
    begin
        decks = (("pf_3ph_line", _net_3ph_line), ("pf_zip_3ph", _net_zip_3ph),
                 ("pf_delta_load", _net_delta_load), ("pf_1ph_xfmr", _net_1ph_xfmr),
                 ("pf_dy_xfmr", _net_dy_xfmr))
        @testset "$deck" for (deck, native) in decks
            path = joinpath(_PF_CMP_DIR, deck * ".dss")
            V_ods = _ods_volts(path)
            V_native, slack = _bmopf_volts(native())
            @test slack < 1e-3   # A
            imported = from_dss(path)
            res = solve_feasibility_opf(imported; optimizer=Ipopt.Optimizer)
            @test res["termination_status"] in SOLVED_STATUSES
            V_import = result_volts(res)
            # The importer's own auxiliary nodes and its earthed terminals have
            # no counterpart in the native network or in OpenDSS.
            extra = vcat(export_auxiliary_nodes(V_import), grounded_nodes(imported))

            physics = compare_node_voltages(V_ods, V_native;
                atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL)
            conversion = compare_node_voltages(V_native, V_import;
                atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL, extra)
            together = compare_node_voltages(V_ods, V_import;
                atol=IMPORT_ODS_ATOL_V, rtol=IMPORT_ODS_RTOL, extra)
            for (name, c) in (("physics", physics), ("conversion", conversion), ("together", together))
                voltage_comparison_ok(c) || @warn "$deck $name: $(describe(c))"
                @test voltage_comparison_ok(c)
            end
            # Observed: the import is the closer of the two to OpenDSS. It
            # carries the source impedance that the native network omits.
            @test together.worst_error <= physics.worst_error
        end
    end
end

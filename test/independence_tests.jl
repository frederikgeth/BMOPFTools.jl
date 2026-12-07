# Independence of input, solve and result extraction (issue #553).
#
# Included from the OpenDSS block of runtests.jl, after opendss_oracle_helpers.jl,
# so JuMP, Ipopt and OpenDSSDirect are present.

include(joinpath(@__DIR__, "roundtrip_helpers.jl"))
#
# Two questions. First, when a comparison with OpenDSS passes or fails, which
# part is responsible: the network physics, the conversion of the deck, or the
# reading of the result? Second, what can the solution checker reconstruct on
# its own from a result, and what does it take on trust?

# ─────────────────────────────────────────────────────────────────────────────
# Fault injection into a solved result: what profile_solution detects.
#
# One fault at a time is injected into the result of a three-phase feeder and
# the new warning or error Findings are recorded. This is a characterization:
# the checker compares reported scalars (load power against nameplate, the
# network balance from reported injections and losses, bounds, internal phasor
# consistency) and does not re-derive quantities from the physics, so five of
# the faults pass undetected. Issue #566 proposes the reconstructions that
# would catch them; when it lands, these expectations change.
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
            r = deepcopy(res); edit!(r); return flagged(r)
        end
        scale!(d, keys, f) = foreach(k -> haskey(d, k) && (d[k] *= f), keys)

        # Detected.
        @test inject(r -> delete!(r["load"], "ld")) ==
              Set(["W.SOL.INCOMPLETE_RESULT", "W.SOL.POWER_BALANCE"])
        @test inject(r -> (r["load"]["ld"]["1"]["pd"] += 1000; r["load"]["ld"]["2"]["pd"] -= 1000)) ==
              Set(["W.SOL.LOAD_RESIDUAL"])
        @test inject(r -> (r["bus"]["b"]["1"]["vr"] *= 1.02)) == Set(["E.SOL.PHASOR_INCONSISTENT"])
        @test inject(r -> (r["losses"]["p_loss"] += 500)) == Set(["W.SOL.POWER_BALANCE"])

        # Not detected: the checker takes these quantities on trust (#566).
        @test isempty(inject(r -> scale!(r["line"]["l"]["1"], ("cr_fr", "ci_fr", "cr_to", "ci_to"), -1)))
        @test isempty(inject(r -> ((b = r["bus"]["b"]); (b["1"], b["2"]) = (b["2"], b["1"]))))
        @test isempty(inject(r -> scale!(r["bus"]["b"]["1"], ("vr", "vi", "vm"), 1.02)))
        @test isempty(inject(r -> scale!(r["load"]["ld"]["1"], ("crd", "cid"), 1.1)))
        @test isempty(inject(r -> scale!(r["line"]["l"]["1"], ("cr_fr", "ci_fr", "cm_fr"), 1.1)))
    end
end

# ─────────────────────────────────────────────────────────────────────────────
# Attribution: native network, imported deck, and OpenDSS.
#
# For each deck there is a BMOPF network written by hand from the same
# specification as the deck (native), and the deck imported with from_dss
# (import). Comparing the three pairwise separates what each comparison tests:
#
#   native against OpenDSS   the network physics, with no conversion involved
#   import against native    the conversion of the deck
#   import against OpenDSS   physics and conversion together
#
# Measured on these decks: the import agrees with OpenDSS within 5.3e-6 V
# (1.1e-7 relative), the native networks within 0.025 V (1.4e-5 relative). The
# native residual sits at the source bus: OpenDSS's `model=ideal` keeps a
# µΩ-scale source impedance, which the importer reproduces as an internal
# source branch and the hand-built networks omit. What the native comparison
# shares with OpenDSS is only the specification; the import shares the deck
# itself, so an error in reading the deck would reach both of its sides.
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
            # The import is the closer of the two to OpenDSS: it carries the
            # source impedance that the native network omits.
            @test together.worst_error <= physics.worst_error
        end
    end
end

# Transformer winding-neutral grounding `r/x_neutral_*` (OpenDSS rneut/xneut):
# absent fields stamp no branch, an explicit zero impedance is a solid ground
# (issue #725). The expected values come from the z → 0 limit of the
# grounding branch, V = z·I → 0 with the earth current finite, checked against
# a solve at a tiny finite impedance, and from OpenDSS where its Yprim states it.

using Test, BMOPFTools
include(joinpath(@__DIR__, "voltage_comparison.jl"))

# A grounding impedance this small leaves the grounded terminal at
# |z·I| ≤ 1e-9 Ω · 30 A = 3e-8 V (the earth current here is under 30 A), so the
# finite-z solve and the solid-ground solve agree to well inside this bound.
const NEUTRAL_LIMIT_Z_OHM = 1e-9
const NEUTRAL_LIMIT_ATOL_V = 1e-6

@testset "transformer neutral grounding: absent, finite, solid" begin

    @testset "helper reads absent, finite and zero" begin
        @test BMOPFTools._xfmr_neutral_grounding(Dict{String,Any}(), "to") === nothing
        @test BMOPFTools._xfmr_neutral_grounding(
            Dict{String,Any}("r_neutral_to" => 0.0, "x_neutral_to" => 0.0), "to") === :solid
        # A present field with its partner absent reads the partner as zero.
        @test BMOPFTools._xfmr_neutral_grounding(
            Dict{String,Any}("x_neutral_from" => 0.0), "from") === :solid
        @test BMOPFTools._xfmr_neutral_grounding(
            Dict{String,Any}("r_neutral_from" => 0.0), "to") === nothing
        yn = BMOPFTools._xfmr_neutral_grounding(
            Dict{String,Any}("r_neutral_to" => 3.0, "x_neutral_to" => 4.0), "to")
        @test yn isa Complex
        # 1/(3 + 4j) = (3 − 4j)/25, closed form.
        @test isapprox(yn, complex(3 / 25, -4 / 25); rtol=RTOL_IDENTITY)
    end

    # The issue's case: a single_phase unit whose secondary is polarity
    # reversed, ["n","p"] (dotted at the neutral), so its return terminal is `p`.
    # Bus `t` is earthed only by a 0.2 S shunt at `n`.
    function net_reversed(neutral)
        fields = neutral === nothing ? "" :
            ""","r_neutral_to":$(neutral[1]),"x_neutral_to":$(neutral[2])"""
        parse_bmopf("""
        {"bus":{"s":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"]},
                "t":{"terminal_names":["p","n"]}},
         "voltage_source":{"src":{"bus":"s","terminal_map":["a","n"],
             "v_magnitude":[230.0],"v_angle":[0.0]}},
         "shunt":{"sh":{"bus":"t","terminal_map":["n"],"G_1_1":0.2,"B_1_1":0.0}},
         "transformer":{"single_phase":{"xf":{"bus_from":"s","bus_to":"t",
             "terminal_map_from":["a","n"],"terminal_map_to":["n","p"],
             "v_nom_from":230.0,"v_nom_to":115.0,
             "r_series_from":0.05,"x_series_from":0.1$fields}}},
         "load":{"ld":{"bus":"t","terminal_map":["p","n"],"configuration":"SINGLE_PHASE",
             "p_nom":[200.0],"q_nom":[50.0]}}}
        """; from_string=true)
    end
    vt(r, t) = complex(r["bus"]["t"][t]["vr"], r["bus"]["t"][t]["vi"])

    if _HAS_JUMP_IPOPT
        @testset "single_phase: explicit zero is the z → 0 limit" begin
            solve(net) = solve_feasibility_opf(net; per_unit=false,
                optimizer=JuMP.optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...))
            r0 = solve(net_reversed((0.0, 0.0)))
            rz = solve(net_reversed((NEUTRAL_LIMIT_Z_OHM, 0.0)))
            @test r0["termination_status"] in SOLVED_STATUSES
            @test rz["termination_status"] in SOLVED_STATUSES
            for t in ("p", "n")
                @test isapprox(vt(r0, t), vt(rz, t); atol=NEUTRAL_LIMIT_ATOL_V)
            end
            # The return terminal `p` is solidly earthed.
            @test abs(vt(r0, "p")) <= NEUTRAL_LIMIT_ATOL_V
            # Absent fields: no branch, so `p` is not earthed by the unit and
            # carries the coil voltage away from the shunt-earthed `n`.
            ra = solve(net_reversed(nothing))
            @test ra["termination_status"] in SOLVED_STATUSES
            @test abs(vt(ra, "p")) > 100.0
        end

        @testset "single_phase: solid ground registers as a perfect ground" begin
            ctx = build_opf_model(net_reversed((0.0, 0.0)); per_unit=false,
                                  add_objective=false)
            keys = Set(opf_object_keys(ctx))
            @test OpfModelKey(:constraint, :ground_voltage_real, ("t", "p")) in keys
            @test opf_ground_current_key("t", "p") in keys
            ctx_a = build_opf_model(net_reversed(nothing); per_unit=false,
                                    add_objective=false)
            @test !(opf_ground_current_key("t", "p") in Set(opf_object_keys(ctx_a)))
        end
    end

    # delta_wye with the LV wye neutral earthed only through the unit.
    function net_dy(; wye=nothing, delta=nothing)
        f(side, z) = z === nothing ? "" :
            ""","r_neutral_$side":$(z[1]),"x_neutral_$side":$(z[2])"""
        parse_bmopf("""
        {"bus":{"hv":{"terminal_names":["1","2","3"]},
                "lv":{"terminal_names":["1","2","3","n"]}},
         "voltage_source":{"src":{"bus":"hv","terminal_map":["1","2","3"],
             "v_magnitude":[6350.0,6350.0,6350.0],"v_angle":[0.0,-2.0943951,2.0943951]}},
         "transformer":{"delta_wye":{"t1":{"bus_from":"hv","bus_to":"lv",
             "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3","n"],
             "v_nom_from":11000.0,"v_nom_to":415.0,
             "r_series_from":2.42,"x_series_from":4.84,"r_series_to":0.0034,"x_series_to":0.0069$(f("to", wye))$(f("from", delta))}}},
         "load":{"ld1":{"bus":"lv","terminal_map":["1","n"],"configuration":"WYE","p_nom":[30000.0],"q_nom":[10000.0]},
                 "ld2":{"bus":"lv","terminal_map":["2","n"],"configuration":"WYE","p_nom":[10000.0],"q_nom":[3000.0]}}}
        """; from_string=true)
    end

    if _HAS_JUMP_IPOPT
        @testset "delta_wye: explicit zero is the z → 0 limit" begin
            solve(net) = solve_feasibility_opf(net; per_unit=false,
                optimizer=JuMP.optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...))
            r0 = solve(net_dy(wye=(0.0, 0.0)))
            rz = solve(net_dy(wye=(NEUTRAL_LIMIT_Z_OHM, 0.0)))
            @test r0["termination_status"] in SOLVED_STATUSES
            @test rz["termination_status"] in SOLVED_STATUSES
            vl(r, t) = complex(r["bus"]["lv"][t]["vr"], r["bus"]["lv"][t]["vi"])
            for t in ("1", "2", "3", "n")
                @test isapprox(vl(r0, t), vl(rz, t); atol=NEUTRAL_LIMIT_ATOL_V)
            end
            @test abs(vl(r0, "n")) <= NEUTRAL_LIMIT_ATOL_V
        end

        @testset "delta_wye: delta-side zero is accepted, finite refused" begin
            # A delta winding has no star point, so a zero there grounds
            # nothing (OpenDSS ignores rneut on it); a finite branch is refused.
            @test build_opf_model(net_dy(delta=(0.0, 0.0)); per_unit=false,
                                  add_objective=false) isa Any
            @test_throws ArgumentError build_opf_model(
                net_dy(delta=(2.0, 1.0)); per_unit=false, add_objective=false)
        end
    end

    @testset "Ybus: a solid neutral collapses onto earth" begin
        # No loads or sources: the passive Ybus of the unit alone.
        net0 = net_dy(wye=(0.0, 0.0)); delete!(net0, "load")
        @test ybus_passive(net0).index[("lv", "n")] == 0
        netz = net_dy(wye=(2.0, 1.0)); delete!(netz, "load")
        rz = ybus_passive(netz)
        k = rz.index[("lv", "n")]
        @test k > 0
        neta = net_dy(); delete!(neta, "load")
        ra = ybus_passive(neta)
        # The finite branch adds exactly y_n = 1/(2 + j) on the neutral diagonal.
        @test isapprox(rz.Y[k, k] - ra.Y[ra.index[("lv", "n")], ra.index[("lv", "n")]],
                       inv(complex(2.0, 1.0)); rtol=RTOL_IDENTITY)
    end

    @testset "grounding analysis counts a solid neutral as earthed" begin
        earth = BMOPFTools._transformer_neutral_earthing(net_dy(wye=(0.0, 0.0)))
        @test earth[("lv", "n")] == 0.0
        @test BMOPFTools._transformer_solid_neutral_terminals(net_dy(wye=(0.0, 0.0))) ==
              Set([("lv", "n")])
        @test isempty(BMOPFTools._transformer_neutral_earthing(net_dy()))
        @test isempty(BMOPFTools._transformer_solid_neutral_terminals(net_dy(wye=(2.0, 1.0))))
        @test BMOPFTools._grounding_internal(net_dy(wye=(0.0, 0.0)), "lv")
        @test !BMOPFTools._grounding_internal(net_dy(), "lv")
    end

    # OpenDSS oracle: rneut = xneut = 0 on the wye winding of a Dy unit whose
    # LV neutral has no other earth path. OpenDSS stamps 1e6 S there, so its
    # lv.4 sits at I_n/1e6 S, far inside the oracle tolerance.
    if _HAS_ODS && _HAS_JUMP_IPOPT
        @testset "delta_wye rneut = 0 agrees with OpenDSS" begin
            deck = joinpath(@__DIR__, "data", "transformer_neutral_grounding",
                            "dy_rneut_zero.dss")
            net = from_dss(deck)
            xf = only(values(net["transformer"]["delta_wye"]))
            @test BMOPFTools._xfmr_neutral_grounding(xf, "to") === :solid
            D = OpenDSSDirect
            D.dss("Clear"); D.dss("Redirect \"$deck\"")
            @test D.Solution.Converged()
            native = node_voltages(D.Circuit.AllNodeNames(), D.Circuit.AllBusVolts();
                                   rename=lowercase)
            lv = Dict("lv.$k" => native["lv.$k"] for k in 1:4)
            labels = Dict("1" => "a", "2" => "b", "3" => "c", "4" => "n")
            for pu in (false, true)
                result = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit=pu)
                @test result["termination_status"] in SOLVED_STATUSES
                cand = Dict("lv.$k" => complex(result["bus"]["lv"][labels[k]]["vr"],
                                               result["bus"]["lv"][labels[k]]["vi"])
                            for k in ("1", "2", "3", "4"))
                cmp = compare_node_voltages(lv, cand; atol=ORACLE_PF_ATOL_V,
                                            rtol=ORACLE_PF_RTOL)
                voltage_comparison_ok(cmp) || @warn "rneut=0 (pu=$pu): $(describe(cmp))"
                @test voltage_comparison_ok(cmp)
                @test abs(cand["lv.4"]) <= ORACLE_PF_ATOL_V
            end
        end
    end

    # single_phase L-N unit; the LV neutral is labeled `nl` and declared as the
    # case's neutral, so the OPF and the Ybus must both find it by role.
    function net_sp(nl; to=nothing, from=nothing, from_map=["a", "b"])
        x = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
            "v_nom_from" => 11000.0, "v_nom_to" => 230.0,
            "terminal_map_from" => from_map, "terminal_map_to" => ["a", nl],
            "r_series_from" => 1.0, "x_series_from" => 5.0,
            "r_series_to" => 0.001, "x_series_to" => 0.004)
        to === nothing || (x["r_neutral_to"] = to[1]; x["x_neutral_to"] = to[2])
        from === nothing || (x["r_neutral_from"] = from[1]; x["x_neutral_from"] = from[2])
        Dict{String,Any}(
            "bus" => Dict{String,Any}("hv" => Dict{String,Any}("terminal_names" => ["a", "b"]),
                                      "lv" => Dict{String,Any}("terminal_names" => ["a", nl])),
            "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}("t" => x)),
            "terminal_conventions" => Dict{String,Any}("phase" => ["a", "b"],
                                                       "neutral" => [nl], "earth" => String[]))
    end

    @testset "Ybus grounds the declared neutral, whatever its label" begin
        # Closed form: the branch adds y_n = 1/(R_n + jX_n) on the diagonal of
        # the LV return terminal and nothing else. Before, a neutral labeled
        # "4" was not found by name and the branch was dropped.
        yn = inv(complex(2.0, 1.0))
        for nl in ("n", "4")
            rz = ybus_passive(net_sp(nl; to=(2.0, 1.0)))
            ra = ybus_passive(net_sp(nl))
            k = rz.index[("lv", nl)]
            D = Matrix(rz.Y) .- Matrix(ra.Y)
            @test isapprox(D[k, k], yn; rtol=RTOL_IDENTITY)
            D[k, k] = 0
            @test iszero(D)
        end
    end

    @testset "one rule refuses an ungroundable neutral impedance" begin
        dom(net) = (f = Finding[]; domain_rules_check(net, f);
                    filter(x -> x.code == "E.DOM.XFMR_NEUTRAL_UNSUPPORTED", f))
        nodemand(net) = (delete!(net, "load"); net)
        # A finite impedance on a side with no neutral (an L-L from coil) and on
        # a delta side: validation reports it, and the OPF build and the passive
        # Ybus both refuse it.
        for (net, reason) in ((net_sp("n"; from=(2.0, 0.0)), "no_neutral_terminal"),
                              (nodemand(net_dy(delta=(2.0, 1.0))), "delta_side"))
            hit = only(dom(net))
            @test hit.detail["reason"] == reason
            @test hit.detail["side"] == "from"
            if _HAS_JUMP_IPOPT
                @test_throws ArgumentError build_opf_model(net; per_unit=false, add_objective=false)
            end
            @test_throws ArgumentError ybus_passive(net)
        end
        # A zero there grounds nothing and is accepted by all three.
        for net in (net_sp("n"; from=(0.0, 0.0)), nodemand(net_dy(delta=(0.0, 0.0))))
            @test isempty(dom(net))
            @test ybus_passive(net) isa Any
        end
        # A regulator has no grounding branch at all.
        reg = BMOPFTools._xfmr_neutral_grounding_issues(
            Dict{String,Any}("r_neutral_from" => 0.0), "single_phase_autotransformer")
        @test only(reg).reason === :unsupported_subtype
    end

    # OpenDSS oracle for an imported n_winding unit: winding 2 grounded through
    # rneut = 5 Ω, winding 3 solidly. from_dss lifts both to explicit network
    # groundings; before, the passive Ybus refused the case and the OPF left
    # both neutrals floating. A phase-to-earth load on each bus drives earth
    # current through the grounding, so lv1.4 sits near 12 V in OpenDSS.
    @testset "imported n_winding rneut becomes an explicit grounding" begin
        deck = joinpath(@__DIR__, "data", "transformer_neutral_grounding",
                        "three_winding_rneut.dss")
        net = from_dss(deck)
        xf = only(values(net["transformer"]["n_winding"]))
        @test all(w -> !haskey(w, "r_neutral") && !haskey(w, "x_neutral"), xf["windings"])
        sh = net["shunt"]["powerio_neutral_t3_w2"]
        @test sh["bus"] == "lv1" && sh["terminal_map"] == ["n"]
        @test isapprox(complex(sh["G_1_1"], sh["B_1_1"]), inv(complex(5.0, 0.0)); rtol=RTOL_IDENTITY)
        @test "n" in net["bus"]["lv2"]["perfectly_grounded_terminals"]
        rules = Set(r["rule"] for r in net["_meta"]["powerio_intake_repairs"])
        @test "dss_rneut_to_grounding_shunt" in rules && "dss_rneut_to_perfect_ground" in rules
        @test ybus_passive(net) isa Any
        # Put the field back: every tool refuses it, with one Finding.
        bad = deepcopy(net)
        bad["transformer"]["n_winding"]["t3"]["windings"][2]["r_neutral"] = 5.0
        f = Finding[]; domain_rules_check(bad, f)
        hit = only(filter(x -> x.code == "E.DOM.XFMR_NEUTRAL_UNSUPPORTED", f))
        @test hit.detail["side"] == "winding 2" && hit.detail["reason"] == "unsupported_subtype"
        @test_throws ArgumentError ybus_passive(bad)
        if _HAS_ODS && _HAS_JUMP_IPOPT
            @test_throws ArgumentError build_opf_model(bad; per_unit=false, add_objective=false)
            D = OpenDSSDirect
            D.dss("Clear"); D.dss("Redirect \"$deck\"")
            @test D.Solution.Converged()
            native = node_voltages(D.Circuit.AllNodeNames(), D.Circuit.AllBusVolts();
                                   rename=lowercase)
            labels = Dict("1" => "a", "2" => "b", "3" => "c", "4" => "n")
            ref = Dict("$b.$k" => native["$b.$k"] for b in ("lv1", "lv2") for k in 1:4)
            # The finite grounding carries earth current: a visible shift.
            @test abs(ref["lv1.4"]) > 100 * ORACLE_PF_ATOL_V
            for pu in (false, true)
                result = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit=pu)
                @test result["termination_status"] in SOLVED_STATUSES
                cand = Dict("$b.$k" => complex(result["bus"][b][labels[k]]["vr"],
                                                result["bus"][b][labels[k]]["vi"])
                            for b in ("lv1", "lv2") for k in ("1", "2", "3", "4"))
                cmp = compare_node_voltages(ref, cand; atol=ORACLE_PF_ATOL_V,
                                            rtol=ORACLE_PF_RTOL)
                voltage_comparison_ok(cmp) || @warn "n_winding rneut (pu=$pu): $(describe(cmp))"
                @test voltage_comparison_ok(cmp)
            end
        end
    end

    # A two-terminal wye winding (lv.1.4) is one coil, and OpenDSS stamps rneut
    # on its second conductor, the neutral: from_dss lifts it as for a
    # three-phase winding. On a delta winding OpenDSS ignores rneut.
    @testset "single-phase n_winding rneut becomes an explicit grounding" begin
        deck = joinpath(@__DIR__, "data", "transformer_neutral_grounding",
                        "single_phase_nwinding_rneut.dss")
        net = from_dss(deck)
        xf = only(values(net["transformer"]["n_winding"]))
        @test [w["terminal_map"] for w in xf["windings"]][2:3] == [["a", "n"], ["a", "n"]]
        @test all(w -> !haskey(w, "r_neutral") && !haskey(w, "x_neutral"), xf["windings"])
        sh = net["shunt"]["powerio_neutral_t1_w2"]
        @test sh["bus"] == "lv1" && sh["terminal_map"] == ["n"]
        @test isapprox(complex(sh["G_1_1"], sh["B_1_1"]), inv(complex(5.0, 1.0)); rtol=RTOL_IDENTITY)
        @test "n" in net["bus"]["lv2"]["perfectly_grounded_terminals"]
        @test !("n" in get(net["bus"]["lv1"], "perfectly_grounded_terminals", String[]))
        if _HAS_ODS && _HAS_JUMP_IPOPT
            D = OpenDSSDirect
            D.dss("Clear"); D.dss("Redirect \"$deck\"")
            @test D.Solution.Converged()
            native = node_voltages(D.Circuit.AllNodeNames(), D.Circuit.AllBusVolts();
                                   rename=lowercase)
            labels = Dict("1" => "a", "4" => "n")
            ref = Dict("$b.$k" => native["$b.$k"] for b in ("lv1", "lv2") for k in ("1", "4"))
            # The finite grounding carries earth current: a visible shift.
            @test abs(ref["lv1.4"]) > 100 * ORACLE_PF_ATOL_V
            for pu in (false, true)
                result = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit=pu)
                @test result["termination_status"] in SOLVED_STATUSES
                cand = Dict("$b.$k" => complex(result["bus"][b][labels[k]]["vr"],
                                                result["bus"][b][labels[k]]["vi"])
                            for b in ("lv1", "lv2") for k in ("1", "4"))
                cmp = compare_node_voltages(ref, cand; atol=ORACLE_PF_ATOL_V,
                                            rtol=ORACLE_PF_RTOL)
                voltage_comparison_ok(cmp) || @warn "1-ph n_winding rneut (pu=$pu): $(describe(cmp))"
                @test voltage_comparison_ok(cmp)
            end
        end
        # The same coil wired phase to phase as a delta winding has no neutral:
        # the fields are dropped and nothing is grounded.
        dnet = deepcopy(net)
        dx = only(values(dnet["transformer"]["n_winding"]))
        w2 = dx["windings"][2]
        w2["configuration"] = "DELTA"; w2["r_neutral"] = 5.0; w2["x_neutral"] = 1.0
        delete!(dnet["shunt"], "powerio_neutral_t1_w2")
        empty!(dnet["_meta"]["powerio_intake_repairs"])
        BMOPFTools._lift_transformer_neutral_grounding!(dnet)
        @test !haskey(w2, "r_neutral") && !haskey(w2, "x_neutral")
        @test !haskey(dnet["shunt"], "powerio_neutral_t1_w2")
        @test only(dnet["_meta"]["powerio_intake_repairs"])["rule"] == "dss_rneut_dropped_no_neutral"
    end

    @testset "serialization keeps an explicit zero" begin
        net = net_dy(wye=(0.0, 0.0))
        path = tempname() * ".json"
        write_bmopf(net, path)
        back = parse_bmopf(path)
        xf = back["transformer"]["delta_wye"]["t1"]
        @test haskey(xf, "r_neutral_to") && haskey(xf, "x_neutral_to")
        @test BMOPFTools._xfmr_neutral_grounding(xf, "to") === :solid
        rm(path; force=true)
    end
end

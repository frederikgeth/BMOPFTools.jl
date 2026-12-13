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

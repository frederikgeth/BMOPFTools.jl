# solve_guidance_tests.jl
#
# The `next_steps` that `solve_opf` and `solve_pf` attach to a result whose
# termination status is not a success, and the optional pre-solve `check`.
# The status mapping and the check are tested without a solver; a gated block
# runs them through real solves. Expected values come from the documented
# mapping (docs/src/results.md) and from cases whose outcome is known by
# construction: a voltage floor above the feeder's achievable voltage
# (infeasible), and swapped voltage bounds (E.PRE.VBOUND_CONFLICT).

# A 230 V single-phase feeder with two 2 kW loads on 0.4 Ω segments, as in
# docs/src/tutorial_infeasibility.md. Its end voltage is about 219 V, so a
# 207 V floor solves and a 222 V floor is infeasible.
_guidance_feeder(v_min; v_max=253.0) = parse_bmopf("""
{"bus":{
    "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
    "b1": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
           "v_min":[$(v_min)],"v_max":[$(v_max)]},
    "b2": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
           "v_min":[$(v_min)],"v_max":[$(v_max)]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
     "v_magnitude":[230.0],"v_angle":[0.0]}},
 "linecode":{"lc":{"R_series_1_1":0.4,"X_series_1_1":0.08}},
 "line":{"l1":{"bus_from":"src","bus_to":"b1",
     "terminal_map_from":["1"],"terminal_map_to":["1"],"linecode":"lc","length":1.0},
         "l2":{"bus_from":"b1","bus_to":"b2",
     "terminal_map_from":["1"],"terminal_map_to":["1"],"linecode":"lc","length":1.0}},
 "load":{"ld1":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[2000.0],"q_nom":[0.0]},
         "ld2":{"bus":"b2","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[2000.0],"q_nom":[0.0]}}}
"""; from_string=true)

const _INFEASIBLE_STEP_IDS = ["preflight", "feasibility_opf", "diagnose"]
const _NUMERICAL_STEP_IDS = ["numerics", "solver_settings", "preflight",
                             "feasibility_opf", "diagnose"]

@testset "Solve guidance: next steps and pre-solve check" begin
    @testset "status mapping" begin
        for status in ("OPTIMAL", "LOCALLY_SOLVED", "ALMOST_OPTIMAL", "ALMOST_LOCALLY_SOLVED")
            @test BMOPFTools._solve_next_steps(status) === nothing
        end
        for status in ("INFEASIBLE", "LOCALLY_INFEASIBLE", "ALMOST_INFEASIBLE",
                       "INFEASIBLE_OR_UNBOUNDED")
            @test [s["id"] for s in BMOPFTools._solve_next_steps(status)] == _INFEASIBLE_STEP_IDS
        end
        for status in ("ITERATION_LIMIT", "TIME_LIMIT", "NUMERICAL_ERROR", "OTHER_ERROR")
            @test [s["id"] for s in BMOPFTools._solve_next_steps(status)] == _NUMERICAL_STEP_IDS
        end
        for status in ("DUAL_INFEASIBLE", "NORM_LIMIT")
            @test [s["id"] for s in BMOPFTools._solve_next_steps(status)] ==
                  ["unbounded", "numerics", "solver_settings"]
        end
        steps = BMOPFTools._solve_next_steps("LOCALLY_INFEASIBLE")
        @test all(s -> Set(keys(s)) == Set(["id", "text", "page", "url"]), steps)
        # Every step names a documentation page that exists, and its published URL.
        for status in ("LOCALLY_INFEASIBLE", "ITERATION_LIMIT", "DUAL_INFEASIBLE"),
            step in BMOPFTools._solve_next_steps(status)
            @test isfile(joinpath(pkgdir(BMOPFTools), "docs", "src", step["page"]))
            @test step["url"] == "https://frederikgeth.github.io/BMOPFTools.jl/dev/" *
                                 replace(step["page"], ".md" => "/")
        end
        # Each call returns fresh records, so editing one result leaves the next alone.
        steps[1]["id"] = "edited"
        @test BMOPFTools._solve_next_steps("LOCALLY_INFEASIBLE")[1]["id"] == "preflight"
    end

    @testset "pre-solve check without a solver" begin
        clean = _guidance_feeder(207.0)
        swapped = _guidance_feeder(253.0; v_max=207.0)
        @test BMOPFTools._pre_solve_check(clean, :none, 1, "solve_opf") === nothing
        @test BMOPFTools._pre_solve_check(swapped, :none, 1, "solve_opf") === nothing
        @test_throws ArgumentError BMOPFTools._pre_solve_check(clean, :strict, 1, "solve_opf")

        passed = BMOPFTools._pre_solve_check(clean, :error, 1, "solve_opf")
        @test passed["mode"] == "error"
        @test isempty(passed["error_codes"]) && isempty(passed["errors"])

        warned = @test_logs (:warn, r"solving anyway") match_mode=:any BMOPFTools._pre_solve_check(
            swapped, :warn, 1, "solve_opf")
        @test warned["mode"] == "warn"
        @test "E.PRE.VBOUND_CONFLICT" in warned["error_codes"]
        # Both load buses carry the swapped pair, so each raises the conflict.
        recs = [e for e in warned["errors"] if e["code"] == "E.PRE.VBOUND_CONFLICT"]
        @test Set(e["component_id"] for e in recs) == Set(["b1", "b2"])
        @test all(e -> e["component_type"] isa String, recs)

        # The configuration reaches analyze: analyze validates it like a TOML
        # file, so an unknown key throws, and a valid one is accepted.
        bad = deepcopy(load_config()); bad["not_a_setting"] = 1
        @test_throws ArgumentError BMOPFTools._pre_solve_check(clean, :warn, 1, "solve_opf"; config=bad)
        @test isempty(BMOPFTools._pre_solve_check(clean, :error, 1, "solve_opf";
                                                  config=load_config())["error_codes"])

        err = try
            BMOPFTools._pre_solve_check(swapped, :error, 1, "solve_pf")
            nothing
        catch e
            e
        end
        @test err isa CaseCheckError
        @test err.caller == "solve_pf"
        @test "E.PRE.VBOUND_CONFLICT" in [f.code for f in err.findings]
        @test all(f -> f.severity == ERROR, err.findings)
        @test occursin("E.PRE.VBOUND_CONFLICT", sprint(showerror, err))
    end

    if _HAS_JUMP_IPOPT
        opt = JuMP.optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "sb" => "yes")

        @testset "solve_opf attaches next steps only when the solve fails" begin
            ok = solve_opf(_guidance_feeder(207.0); optimizer=opt)
            @test ok["termination_status"] in SOLVED_STATUSES
            @test !haskey(ok, "next_steps")
            @test !haskey(ok, "check")

            bad = solve_opf(_guidance_feeder(222.0); optimizer=opt)
            @test bad["termination_status"] == "LOCALLY_INFEASIBLE"
            @test [s["id"] for s in bad["next_steps"]] == _INFEASIBLE_STEP_IDS

            limited = solve_opf(_guidance_feeder(207.0); optimizer=opt,
                                solver_options=("max_iter" => 1,))
            @test limited["termination_status"] == "ITERATION_LIMIT"
            @test [s["id"] for s in limited["next_steps"]] == _NUMERICAL_STEP_IDS
        end

        @testset "solve_pf attaches next steps on failure" begin
            ok = solve_pf(_guidance_feeder(207.0); optimizer=opt)
            @test ok["termination_status"] in SOLVED_STATUSES
            @test !haskey(ok, "next_steps")
            limited = solve_pf(_guidance_feeder(207.0); optimizer=opt,
                               solver_options=("max_iter" => 1,))
            @test limited["termination_status"] == "ITERATION_LIMIT"
            @test [s["id"] for s in limited["next_steps"]] == _NUMERICAL_STEP_IDS
        end

        @testset "solve_feasibility_opf does not point at itself" begin
            fopf = solve_feasibility_opf(_guidance_feeder(222.0); optimizer=opt)
            @test !haskey(fopf, "next_steps")
        end

        @testset "check keyword on solve_opf and solve_pf" begin
            swapped = _guidance_feeder(253.0; v_max=207.0)
            @test_throws CaseCheckError solve_opf(swapped; optimizer=opt, check=:error)
            @test_throws CaseCheckError solve_pf(swapped; optimizer=opt, check=:error)
            @test_throws ArgumentError solve_opf(swapped; optimizer=opt, check=:strict)

            warned = @test_logs (:warn, r"solving anyway") match_mode=:any solve_opf(
                swapped; optimizer=opt, check=:warn)
            @test "E.PRE.VBOUND_CONFLICT" in warned["check"]["error_codes"]
            @test haskey(warned, "termination_status")

            checked = solve_opf(_guidance_feeder(222.0); optimizer=opt, check=:error)
            @test isempty(checked["check"]["error_codes"])
            @test checked["termination_status"] == "LOCALLY_INFEASIBLE"
            @test haskey(checked, "next_steps")

            bad = deepcopy(load_config()); bad["not_a_setting"] = 1
            @test_throws ArgumentError solve_opf(swapped; optimizer=opt, check=:warn, check_config=bad)
            @test_throws ArgumentError solve_pf(swapped; optimizer=opt, check=:warn, check_config=bad)

            pf_checked = solve_pf(_guidance_feeder(207.0); optimizer=opt, check=:warn)
            @test pf_checked["check"]["mode"] == "warn"
            @test isempty(pf_checked["check"]["error_codes"])
        end
    end
end

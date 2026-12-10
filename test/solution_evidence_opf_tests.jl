# What a solve records for `profile_solution`: the provenance block that binds
# a result to its case, the multiplier screens, and the optional global lower
# bound. These need a solver; the checks themselves are tested without one in
# `solution_residual_tests.jl`.

@testset "Solution evidence recorded by a solve" begin
    path = joinpath(@__DIR__, "data", "case_development", "feeder.json")
    net = parse_bmopf(path)
    options = collect(SOLVER_TIGHT)
    result = solve_opf(net; optimizer=Ipopt.Optimizer, solver_options=options)

    @testset "provenance" begin
        prov = result["provenance"]
        @test prov["format"] == BMOPFTools._RESULT_FORMAT
        @test prov["case_sha256"] == BMOPFTools.case_sha256(parse_bmopf(path))
        @test prov["objective"] == "generation_cost"
        @test prov["problem"] == "opf"
        @test prov["solver"]["name"] == "Ipopt"
        @test prov["solver"]["options"]["tol"] == Dict(options)["tol"]
        @test prov["per_unit"] === true
        # A hook can replace the objective, so the default is no longer claimed.
        hooked = solve_opf(net; optimizer=Ipopt.Optimizer, solver_options=options,
                           model_hook! = ctx -> nothing)
        @test hooked["provenance"]["objective"] == "custom"
        @test solve_pf(net; optimizer=Ipopt.Optimizer,
                       solver_options=options)["provenance"]["objective"] == "power_flow"
        # The block survives the JSON round trip of a stored result.
        io = IOBuffer(); write_result(result, io)
        @test read_result(String(take!(io)); from_string=true)["provenance"] == prov
    end

    @testset "a solved case passes the recomputed checks" begin
        for per_unit in (true, false)
            r = solve_opf(net; optimizer=Ipopt.Optimizer, solver_options=options, per_unit)
            v = profile_solution(net, r).results[:verdict]
            @test v["status"] == "checks_passed"
            @test v["feasibility"]["worst"]["kcl_status"] == "passed"
            @test v["feasibility"]["worst"]["line_current_status"] == "passed"
            @test v["objective"]["status"] == "passed"
            @test v["case_binding"]["status"] == "matched"
            @test isempty(v["coverage"]["partial"])
        end
        # The same result against a case with another impedance fails
        # Kirchhoff's current law and is reported as unbound from that case.
        other = parse_bmopf(path)
        code = first(values(other["linecode"]))
        for key in collect(keys(code))
            startswith(key, "R_series") && (code[key] = 2 * code[key])
        end
        report = profile_solution(other, result)
        codes = Set(f.code for f in report.findings)
        @test issubset(["E.SOL.KCL_RESIDUAL", "E.SOL.BRANCH_CURRENT_RESIDUAL",
                        "W.SOL.CASE_MISMATCH"], codes)
        @test report.results[:verdict]["status"] == "failed"
    end

    @testset "multiplier screens" begin
        profile = result["opt_profile"]
        @test profile["n_dual_sign_violations"] == 0
        @test profile["n_multiplier_rows_screened"] > 0
        # The products of multiplier and slack are bounded by the barrier
        # parameter at termination, far below the reporting threshold.
        @test 0 <= profile["complementarity_gap_relative"] <
              BMOPFTools._solution_tolerances()["complementarity_rtol"]
    end

    @testset "optional global lower bound" begin
        @test !haskey(result, "global_bound")
        bounded = solve_opf(net; optimizer=Ipopt.Optimizer, solver_options=options,
                            global_bound=true)
        block = bounded["global_bound"]
        @test block["status"] == "bounded" && block["rigor"] == "estimate"
        # The block describes this solve, and a lower bound cannot lie above
        # the objective of the solver's point by more than the gap tolerance.
        objective = bounded["objective"]
        @test isapprox(block["solver_objective"], objective; rtol=RTOL_IDENTITY)
        @test block["lower_bound"] <= objective + GLOBAL_OPTIMALITY_GAP_ATOL +
                                      GLOBAL_OPTIMALITY_GAP_RTOL * abs(objective)
        optimality = profile_solution(net, bounded).results[:verdict]["optimality"]
        @test optimality["tier"] == "gap_estimate"
        @test optimality["global_bound"]["consistent_with_result"] === true
        @test optimality["global_bound"]["gap_closed"] === true
        @test_throws ArgumentError solve_opf(net; optimizer=Ipopt.Optimizer,
                                             global_bound=:certified)
    end
end

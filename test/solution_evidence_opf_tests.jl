# What a solve records for `profile_solution`: the provenance block that binds
# a result to its case, the multiplier screens, and the optional global lower
# bound. These need a solver; the checks themselves are tested without one in
# `solution_residual_tests.jl`.

using JSON3
using JSONSchema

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
            report = profile_solution(net, r)
            v = report.results[:verdict]
            @test v["status"] == "checks_passed"
            outcome(id) = only(filter(c -> c["id"] == id, v["checks"]))["outcome"]
            # Every terminal balance, earthed neutrals included, closes.
            @test outcome("terminal_kcl") == "passed"
            @test outcome("line_end_currents") == "passed"
            @test outcome("device_power") == "passed"
            nodal = report.results[:solution]["equation_residuals"]["nodal_balance"]
            @test nodal["n_assessed"] == nodal["n_rows"]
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

    @testset "a regulator's bonded neutral shares one earth balance" begin
        # The secondary neutral has no earth connection of its own; the
        # regulator's shared-neutral bond ties it to the earthed source
        # neutral. The two form one row, closed by the source's earth current.
        rnet = parse_bmopf("""
        {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
                "reg":{"terminal_names":["1","n"],"perfectly_grounded_terminals":[]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","n"],"v_magnitude":[2400.0],"v_angle":[0.0]}},
         "transformer":{"single_phase_autotransformer":{"r1":{"bus_from":"src","bus_to":"reg",
             "terminal_map_from":["1","n"],"terminal_map_to":["1","n"],"tap_ratio":1.05,
             "regulator_type":"B","s_rating":500000.0,"r_series_from":0.5,"x_series_from":0.0}}},
         "load":{"ld":{"bus":"reg","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
             "p_nom":[50000.0],"q_nom":[0.0]}}}
        """; from_string=true)
        r = solve_opf(rnet; optimizer=Ipopt.Optimizer, solver_options=options)
        report = profile_solution(rnet, r)
        nodal = report.results[:solution]["equation_residuals"]["nodal_balance"]
        @test report.results[:verdict]["status"] == "checks_passed"
        @test nodal["n_assessed"] == nodal["n_rows"]
        @test nodal["n_reduced_nodes"] == 1
    end

    @testset "multiplier screens" begin
        # The slack of an interval row is taken on the side the multiplier's
        # sign selects: a multiplier pointing at the far bound is not
        # complementary even when the value sits on the near one.
        ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
        box = JuMP.MOI.Interval(0.0, 10.0)
        @test ext._dual_side_slack(0.0, box, 1.0) == 0.0
        @test ext._dual_side_slack(0.0, box, -1.0) == 10.0
        @test ext._dual_side_slack(10.0, box, 1.0) == 10.0
        @test ext._dual_side_slack(5.0, box, 0.0) == 0.0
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
        @test block["case_sha256"] == bounded["provenance"]["case_sha256"]
        optimality = profile_solution(net, bounded).results[:verdict]["optimality"]
        @test optimality["tier"] == "estimated_bound"
        @test all(==("passed"), values(optimality["global_bound"]["reader_checks"]))
        @test optimality["global_bound"]["outcome"] == "closed"
        @test_throws ArgumentError solve_opf(net; optimizer=Ipopt.Optimizer,
                                             global_bound=:certified)
    end

    @testset "exchange file round trip" begin
        full = solve_opf(net; optimizer=Ipopt.Optimizer, solver_options=options,
                         global_bound=true, duals=true)
        text = sprint(io -> write_solution(full, io))
        doc = JSON3.read(text)
        schema = JSONSchema.Schema(read(joinpath(pkgdir(BMOPFTools), "schemas",
                                                 "opf-solution.schema.json"), String))
        @test JSONSchema.validate(schema, doc) === nothing
        @test haskey(doc, :duals) && haskey(doc.evidence, :global_bound)
        @test !occursin("NaN", text) && !occursin("Infinity", text)
        back = read_solution(text; from_string=true)
        # Every leaf of the result comes back with its type and value: a float
        # bit for bit (the sign of -0.0 included), an integer as an integer.
        # Strict JSON has no NaN, Inf or missing; those come back as nothing.
        mismatches = String[]
        function same(a, b, path)
            if a isa AbstractDict
                b isa AbstractDict && Set(string.(keys(a))) == Set(keys(b)) ||
                    return push!(mismatches, path)
                for (k, v) in a; same(v, b[string(k)], "$path.$k"); end
            elseif a isa Union{AbstractVector,Tuple}
                b isa AbstractVector && length(a) == length(b) || return push!(mismatches, path)
                for (i, v) in enumerate(a); same(v, b[i], "$path[$i]"); end
            elseif a === nothing || a === missing || (a isa AbstractFloat && !isfinite(a))
                b === nothing || push!(mismatches, path)
            elseif a isa Union{Symbol,AbstractString}
                b == string(a) || push!(mismatches, path)
            elseif a isa Bool || a isa Integer
                typeof(b) == typeof(a) && b == a || push!(mismatches, path)
            elseif a isa AbstractFloat
                b isa Float64 && isequal(b, Float64(a)) || push!(mismatches, path)
            else
                push!(mismatches, path)
            end
        end
        same(full, back, "result")
        @test isempty(mismatches)
        # The read-back result profiles as the result itself does.
        direct = profile_solution(net, full).results[:verdict]
        from_file = profile_solution(net, back).results[:verdict]
        @test from_file["status"] == direct["status"] == "checks_passed"
        @test from_file["summary"] == direct["summary"]
        @test from_file["optimality"]["tier"] == direct["optimality"]["tier"]
        @test from_file["case_binding"]["status"] == "matched"
    end
end

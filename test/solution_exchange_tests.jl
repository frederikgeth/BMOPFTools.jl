# The OPF solution exchange file (format BMOPFTools.opf_solution/1): schema
# conformance and rejection, a hand-written third-party file with only its
# primal block, case binding, and the verification adapters. No solver is
# used; the round trip of a solved case is in `solution_evidence_opf_tests.jl`.
#
# The case is the two-bus feeder of `solution_residual_tests.jl`: a 1,000 V
# source feeds a constant-power load P through a resistance R, single phase,
# with the return earthed at both ends. Kirchhoff's current law at the load,
# (V_s − V) / R = P / V, has the high-voltage root
# V = (V_s + √(V_s² − 4RP)) / 2, the current is I = P / V, and the
# generation-cost objective at c per kWh is c · V_s · I / 1000. The earth
# current (from earth into the terminal) is −I at the load and +I at the
# source. A voltage error δ at the load leaves a residual δ/R in the balance.

using JSON3
using JSONSchema
using SHA

const SX_VS = 1000.0     # V
const SX_R = 0.5         # Ω
const SX_P = 100e3       # W
const SX_COST = 0.2      # currency per kWh

sx_net(; p=SX_P) = parse_bmopf("""
{"name":"sx_two_bus",
 "bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "load":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[$(SX_VS)],
     "v_angle":[0.0],"cost":[$(SX_COST)]}},
 "linecode":{"lc":{"R_series_1_1":$(SX_R),"X_series_1_1":0.0}},
 "line":{"l1":{"bus_from":"src","bus_to":"load","terminal_map_from":["1"],"terminal_map_to":["1"],
     "linecode":"lc","length":1.0}},
 "load":{"ld":{"bus":"load","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[$(p)],"q_nom":[0.0]}}}
"""; from_string=true)

sx_root() = (SX_VS + sqrt(SX_VS^2 - 4 * SX_R * SX_P)) / 2

# A third-party file written by hand: only the primal block, from the closed
# form. `repr` writes each Float64 as its shortest round-trip decimal.
function sx_minimal_text(net; dv=0.0, feasible=true, vi_load="0.0", extra_primal="")
    V = sx_root(); I = SX_P / V
    r(x) = repr(Float64(x))
    """
    {"format": "BMOPFTools.opf_solution/1",
     "case": {"sha256": "$(BMOPFTools.case_sha256(net))",
              "hash_method": "BMOPFTools.case_sha256/3", "t_index": 1},
     "problem": "opf",
     "objective": {"kind": "generation_cost", "value": $(r(SX_COST * SX_VS * I / 1000))},
     "producer": {"package": {"name": "HandWritten", "version": "1"},
                  "solver": {"name": "closed form", "version": null, "options": {}},
                  "tolerances": {"constr_viol_tol": 1.0e-9}},
     "claim": {"termination_status": "LOCALLY_SOLVED", "primal_status": "FEASIBLE_POINT",
               "result_count": 1, "feasible": $(feasible)},
     "primal": {
       "bus": {"src": {"1": {"vr": $(r(SX_VS)), "vi": 0.0}, "n": {"vr": 0.0, "vi": 0.0}},
               "load": {"1": {"vr": $(r(V + dv)), "vi": $(vi_load)}, "n": {"vr": 0.0, "vi": 0.0}}},
       "line": {"l1": {"1": {"cr_fr": $(r(I)), "ci_fr": 0.0, "cr_to": $(r(-I)), "ci_to": 0.0}}},
       "load": {"ld": {"1": {"crd": $(r(I)), "cid": 0.0}}},
       "voltage_source": {"vs": {"1": {"cr": $(r(I)), "ci": 0.0}}},
       "ground": {"src": {"n": {"cg_r": $(r(I)), "cg_i": 0.0}},
                  "load": {"n": {"cg_r": $(r(-I)), "cg_i": 0.0}}}$(extra_primal)
     }}
    """
end

sx_text(result) = sprint(io -> write_solution(result, io))
sx_check(report, id) = only(filter(c -> c["id"] == id, report.results[:verdict]["checks"]))
sx_codes(report) = Set(f.code for f in report.findings)

@testset "OPF solution exchange file" begin
    net = sx_net()
    V = sx_root(); I = SX_P / V
    schema = JSONSchema.Schema(read(joinpath(pkgdir(BMOPFTools), "schemas",
                                             "opf-solution.schema.json"), String))

    @testset "a hand-written minimal-primal file profiles" begin
        text = sx_minimal_text(net)
        @test JSONSchema.validate(schema, JSON3.read(text)) === nothing
        result = read_solution(text; from_string=true)
        # The primal values read back exactly as written.
        @test result["bus"]["load"]["1"]["vr"] === V
        @test result["line"]["l1"]["1"]["cr_to"] === -I
        @test !haskey(result, "losses") && !haskey(result["load"]["ld"]["1"], "pd")
        @test result["provenance"]["case_sha256"] == BMOPFTools.case_sha256(net)
        @test result["provenance"]["solver"]["tolerances"]["constr_viol_tol"] == 1e-9

        report = profile_solution(net, result)
        v = report.results[:verdict]
        @test v["status"] == "checks_passed"
        @test v["case_binding"]["status"] == "matched"
        for id in ("terminal_kcl", "line_end_currents", "load_setpoints_and_models",
                   "declared_bounds_and_ratings", "result_consistency")
            @test sx_check(report, id)["outcome"] == "passed"
        end
        # The objective is recomputed from the power derived from the primal
        # point, so a wrong objective claim still fails.
        @test v["objective"]["status"] == "passed"
        @test isapprox(v["objective"]["recomputed"], SX_COST * SX_VS * I / 1000;
                       rtol=RTOL_IDENTITY)
        # Checks of supplied derived values have nothing to compare.
        device = sx_check(report, "device_power")
        @test device["outcome"] == "not_assessed"
        @test device["rows_assessed"] == 0 && device["rows_expected"] == 2
        balance = sx_check(report, "aggregate_power_balance")
        @test balance["outcome"] == "not_assessed"
        @test occursin("losses.p_loss", balance["reason"])
        @test "device_power" in v["coverage"]["unassessed"]
        @test !("W.SOL.INCOMPLETE_RESULT" in sx_codes(report))
        sol = report.results[:solution]
        @test sort(sol["derived_from_primal"]) == sort(["load.ld.1.pd", "load.ld.1.qd",
            "voltage_source.vs.1.ps", "voltage_source.vs.1.qs"])
        @test sol["derived_not_supplied"] == ["losses.p_loss", "losses.q_loss"]

        # A wrong primal point fails, it is not left unassessed: a voltage
        # error of 0.5 V at the load leaves 1 A in the balance.
        bad = profile_solution(net, read_solution(sx_minimal_text(net; dv=0.5); from_string=true))
        @test bad.results[:verdict]["status"] == "failed"
        @test sx_check(bad, "terminal_kcl")["outcome"] == "failed"
        @test "E.SOL.KCL_RESIDUAL" in sx_codes(bad)

        # A wrong objective claim fails the objective check.
        wrong = replace(text, "\"value\": $(repr(SX_COST * SX_VS * I / 1000))" => "\"value\": 1.0")
        @test wrong != text
        @test profile_solution(net, read_solution(wrong; from_string=true)
                               ).results[:verdict]["objective"]["status"] == "failed"
    end

    @testset "schema and strict JSON rejection" begin
        good = sx_minimal_text(net)
        rejects(text) = (@test_throws ArgumentError read_solution(text; from_string=true))
        # Not strict JSON.
        rejects(replace(good, "\"cid\": 0.0" => "\"cid\": NaN"))
        rejects(replace(good, "\"cid\": 0.0" => "\"cid\": Infinity"))
        rejects(replace(good, "\"cid\": 0.0" => "\"cid\": 0.0, \"cid\": 1.0"))
        rejects(good * "{}")
        rejects(replace(good, "\"cid\": 0.0" => "\"cid\": 00"))
        # Envelope.
        rejects(replace(good, "BMOPFTools.opf_solution/1" => "BMOPFTools.opf_solution/2"))
        rejects(replace(good, "\"t_index\": 1" => "\"t_index\": 0"))
        rejects(replace(good, "\"sha256\": \"" => "\"sha256\": \"X"))
        rejects(replace(good, "\"problem\": \"opf\"," => ""))
        rejects(replace(good, "\"feasible\": true" => "\"feasible\": \"yes\""))
        # Primal block: a missing field, an unknown field, a wrong type.
        rejects(replace(good, ", \"cid\": 0.0" => ""))
        rejects(replace(good, "\"cid\": 0.0" => "\"cid\": 0.0, \"pd\": 1.0"))
        rejects(replace(good, "\"cid\": 0.0" => "\"cid\": \"0\""))
        rejects(sx_minimal_text(net; extra_primal=", \"capacitor\": {}"))
        # A feasible claim with an unavailable primal value.
        null_vi = sx_minimal_text(net; vi_load="null")
        rejects(null_vi)
        # The same value is acceptable when the point is not claimed feasible.
        infeasible = read_solution(sx_minimal_text(net; vi_load="null", feasible=false);
                                   from_string=true)
        @test infeasible["bus"]["load"]["1"]["vi"] === nothing
        @test infeasible["feasible"] === false
        # Optional blocks keep their declared layout.
        rejects(replace(good, "\"primal\": {" =>
            "\"duals\": {\"schema\": \"other\", \"status\": \"assessed\"}, \"primal\": {"))
        rejects(replace(good, "\"primal\": {" =>
            "\"evidence\": {\"global_bound\": {\"status\": \"ok\"}}, \"primal\": {"))
        # A result file is not an exchange file.
        @test_throws ArgumentError read_solution("{\"bus\": {}}"; from_string=true)
    end

    @testset "the writer" begin
        result = read_solution(sx_minimal_text(net); from_string=true)
        io = IOBuffer(); write_solution(result, io)
        text = String(take!(io))
        @test !occursin("NaN", text) && !occursin("Infinity", text)
        @test read_solution(text; from_string=true) == result
        # The bytes are deterministic: writing the read-back result again
        # gives the same file.
        io2 = IOBuffer(); write_solution(read_solution(text; from_string=true), io2)
        @test String(take!(io2)) == text
        # Negative zero and integral floats keep their type and sign.
        result["bus"]["src"]["n"]["vi"] = -0.0
        result["ground"]["src"]["n"]["cg_i"] = 2.0
        back = read_solution(sx_text(result); from_string=true)
        @test back["bus"]["src"]["n"]["vi"] === -0.0
        @test back["ground"]["src"]["n"]["cg_i"] === 2.0
        # A NaN in a claimed-feasible primal point is refused.
        nan = deepcopy(result); nan["load"]["ld"]["1"]["crd"] = NaN
        @test_throws ArgumentError sx_text(nan)
        # Without a feasible claim it is written as unavailable.
        nan["feasible"] = false; nan["primal_status"] = "INFEASIBLE_POINT"
        @test read_solution(sx_text(nan); from_string=true
                            )["load"]["ld"]["1"]["crd"] === nothing
        # Non-finite derived values are written as null.
        result["losses"] = Dict{String,Any}("p_loss" => NaN, "q_loss" => 0.0)
        @test read_solution(sx_text(result); from_string=true
                            )["losses"]["p_loss"] === nothing
        # A result without provenance needs its case.
        bare = deepcopy(result); delete!(bare, "provenance")
        @test_throws ArgumentError solution_document(bare)
        doc = solution_document(bare; case=net, tolerances=Dict("tol" => 1e-8))
        @test doc["case"]["sha256"] == BMOPFTools.case_sha256(net)
        @test doc["producer"]["tolerances"]["tol"] == 1e-8
        # `problem` names the problem of a result that does not say it.
        @test doc["problem"] == "opf"
        @test solution_document(bare; case=net, problem="power_flow")["problem"] == "power_flow"
        @test_throws ArgumentError solution_document(result; case=sx_net(p=50e3))
    end

    @testset "case binding" begin
        other = sx_net(p=50e3)
        text = sx_minimal_text(net)
        @test BMOPFTools.case_sha256(other) != BMOPFTools.case_sha256(net)
        # The reader refuses a file of another case when given the case.
        @test read_solution(text; from_string=true, case=net) isa Dict
        @test_throws ArgumentError read_solution(text; from_string=true, case=other)
        # The profiler reports the mismatch.
        report = profile_solution(other, read_solution(text; from_string=true))
        @test report.results[:verdict]["case_binding"]["status"] == "mismatch"
        @test "W.SOL.CASE_MISMATCH" in sx_codes(report)
    end

    @testset "verification adapters read the file" begin
        mktempdir() do dir
            sol = joinpath(dir, "two_bus.sol.json")
            write(sol, sx_minimal_text(net))
            case_path = joinpath(dir, "case.json")
            write_bmopf(net, case_path)
            stored = parse_bmopf(case_path)
            @test BMOPFTools.case_sha256(stored) == BMOPFTools.case_sha256(net)

            @test profile_solution(stored, sol).results[:verdict]["status"] == "checks_passed"
            response = execute_solution_verification(stored, sol)
            @test response["status"] == "completed"
            @test response["result"]["results"]["verdict"]["status"] == "checks_passed"
            response_schema = JSONSchema.Schema(JSON3.read(read(joinpath(pkgdir(BMOPFTools),
                "schemas", "execution-response.schema.json"), String)))
            @test JSONSchema.validate(response_schema, JSON3.read(JSON3.write(response))) === nothing

            # A result written by write_result is still read by the lenient reader.
            res = joinpath(dir, "result.json")
            write_result(read_solution(sol), res)
            @test read_solution_or_result(res) == read_result(res)
            @test read_solution_or_result(sol) == read_solution(sol)
            # A malformed exchange file is an error, not read leniently.
            broken = joinpath(dir, "broken.sol.json")
            write(broken, replace(sx_minimal_text(stored), ", \"cid\": 0.0" => ""))
            @test_throws ArgumentError read_solution_or_result(broken)

            cli = Module(:SolutionExchangeCLI)
            Base.include(cli, joinpath(pkgdir(BMOPFTools), "scripts", "bmopf_cli.jl"))
            out = IOBuffer(); err = IOBuffer()
            code = Base.invokelatest(cli.main, ["verify-solution", "--case", case_path, "--result", sol];
                            out=out, err=err)
            @test code == 0
            parsed = JSON3.read(String(take!(out)))
            @test parsed.status == "completed"
            @test parsed.result.results.verdict.status == "checks_passed"
            @test parsed.inputs[2].sha256 == bytes2hex(sha256(read(sol)))
            out = IOBuffer(); err = IOBuffer()
            @test Base.invokelatest(cli.main, ["verify-solution", "--case", case_path, "--result", broken];
                           out=out, err=err) == 1
            @test JSON3.read(String(take!(out))).status == "error"
        end
    end
end

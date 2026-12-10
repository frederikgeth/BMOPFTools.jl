# Circuit-equation residuals, objective recomputation, case binding and the
# verdict block of `profile_solution`. No solver is used: every result is
# written by hand from a closed form, so the expected values do not come from
# the code under test or from an optimization.
#
# The case is the two-bus feeder of `two_bus_feasibility_tests.jl`: a 1,000 V
# source feeds a constant-power load P through a resistance R, single phase,
# with the return earthed at both ends. Kirchhoff's current law at the load,
#
#     (V_s − V) / R = P / V,
#
# has the high-voltage root V = (V_s + √(V_s² − 4RP)) / 2 and the current
# I = P / V. The source is priced at c per kWh, so the generation-cost
# objective is c · V_s · I / 1000.
#
# A voltage error δ at the load changes the current that the line draws from
# each of its ends by δ / R, which is therefore the expected residual of both
# the nodal balance and the line end currents.

using JSON3
using JSONSchema

const SR_VS = 1000.0     # V
const SR_R = 0.5         # Ω
const SR_P = 100e3       # W
const SR_COST = 0.2      # currency per kWh
# The residual δ/R is a difference of two currents of about V_s/R = 2 kA, so
# its relative rounding error is about eps · (V_s/R) / (δ/R) = eps · V_s / δ,
# which is 1e-10 at the smallest δ used here (about 1 mV).
const SR_RESIDUAL_RTOL = 1e-8

sr_net() = parse_bmopf("""
{"name":"sr_two_bus",
 "bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "load":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[$(SR_VS)],
     "v_angle":[0.0],"cost":[$(SR_COST)]}},
 "linecode":{"lc":{"R_series_1_1":$(SR_R),"X_series_1_1":0.0}},
 "line":{"l1":{"bus_from":"src","bus_to":"load","terminal_map_from":["1"],"terminal_map_to":["1"],
     "linecode":"lc","length":1.0}},
 "load":{"ld":{"bus":"load","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[$(SR_P)],"q_nom":[0.0]}}}
"""; from_string=true)

sr_root() = (SR_VS + sqrt(SR_VS^2 - 4 * SR_R * SR_P)) / 2

# The closed-form operating point as a result dictionary. `dv` shifts the
# reported load voltage, `di` the reported from-end line current.
function sr_result(net; dv=0.0, di=0.0, objective=nothing, provenance=true)
    V = sr_root(); I = SR_P / V
    phasor(v) = Dict{String,Any}("vr" => v, "vi" => 0.0, "vm" => abs(v), "va" => 0.0)
    earth() = Dict{String,Any}("cg_r" => 0.0, "cg_i" => 0.0, "cgm" => 0.0)
    result = Dict{String,Any}(
        "termination_status" => "LOCALLY_SOLVED", "primal_status" => "FEASIBLE_POINT",
        "result_count" => 1, "feasible" => true, "solve_time" => 0.0,
        "objective" => something(objective, SR_COST * SR_VS * I / 1000),
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("1" => phasor(SR_VS), "n" => phasor(0.0)),
            "load" => Dict{String,Any}("1" => phasor(V + dv), "n" => phasor(0.0))),
        "line" => Dict{String,Any}("l1" => Dict{String,Any}("1" => Dict{String,Any}(
            "cr_fr" => I + di, "ci_fr" => 0.0, "cr_to" => -I, "ci_to" => 0.0,
            "cm_fr" => abs(I + di), "cm_to" => I))),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}("1" => Dict{String,Any}(
            "crd" => I, "cid" => 0.0, "pd" => SR_P, "qd" => 0.0))),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("1" => Dict{String,Any}(
            "cr" => I, "ci" => 0.0, "cm" => I, "ps" => SR_VS * I, "qs" => 0.0))),
        "ground" => Dict{String,Any}("src" => Dict{String,Any}("n" => earth()),
                                     "load" => Dict{String,Any}("n" => earth())),
        "losses" => Dict{String,Any}("p_loss" => SR_R * I^2, "q_loss" => 0.0, "p_loss_dc" => 0.0),
    )
    provenance && (result["provenance"] = Dict{String,Any}(
        "format" => BMOPFTools._RESULT_FORMAT,
        "case_sha256" => BMOPFTools.case_sha256(net),
        "case_hash_method" => BMOPFTools._CASE_FINGERPRINT_METHOD,
        "t_index" => 1, "objective" => "generation_cost"))
    return result
end

sr_codes(report) = Set(f.code for f in report.findings)

@testset "Solution equation residuals and verdict" begin
    net = sr_net()
    tol = BMOPFTools._solution_tolerances()
    V = sr_root(); I = SR_P / V

    @testset "closed-form point passes every assessed check" begin
        report = profile_solution(net, sr_result(net))
        v = report.results[:verdict]
        @test v["status"] == "checks_passed"
        @test isempty(v["feasibility"]["failing_codes"])
        @test v["feasibility"]["worst"]["kcl_status"] == "passed"
        @test v["feasibility"]["worst"]["line_current_status"] == "passed"
        @test v["feasibility"]["worst"]["kcl_tolerance_ratio"] < 1
        @test v["objective"]["status"] == "passed"
        @test v["case_binding"]["status"] == "matched"
        @test v["optimality"]["tier"] == "none"
        @test issubset(["terminal_kcl", "line_end_currents", "objective_value"],
                       v["coverage"]["assessed"])
        @test "global_optimality" in v["coverage"]["unassessed"]
        @test v["tolerances"] == tol
        nodal = report.results[:solution]["equation_residuals"]["nodal_balance"]
        # Two rows: the phase terminal of each bus; both neutrals are earthed.
        @test nodal["n_rows"] == 2 && nodal["n_assessed"] == 2 && nodal["n_failed"] == 0
    end

    @testset "a voltage error δ gives the residual δ/R" begin
        # 20 mV is ten times the error the default tolerance accepts on this
        # 0.5 Ω line (see the boundary test); 0.5 V is a gross error.
        for dv in (0.02, 0.5)
            report = profile_solution(net, sr_result(net; dv))
            residuals = report.results[:solution]["equation_residuals"]
            for key in ("nodal_balance", "line_currents")
                @test isapprox(residuals[key]["max_residual_A"], dv / SR_R; rtol=SR_RESIDUAL_RTOL)
                @test residuals[key]["status"] == "failed"
                @test residuals[key]["n_failed"] == 2
            end
            @test issubset(["E.SOL.KCL_RESIDUAL", "E.SOL.BRANCH_CURRENT_RESIDUAL"], sr_codes(report))
            @test report.results[:verdict]["status"] == "failed"
            @test "E.SOL.KCL_RESIDUAL" in report.results[:verdict]["feasibility"]["failing_codes"]
        end
    end

    @testset "the tolerance boundary" begin
        # At the load terminal the currents that meet are V_s/R and V/R through
        # the line and I into the load, so the tolerance is
        # kcl_abs + kcl_rtol · (V_s/R + V/R + I). A voltage error of half that
        # tolerance times R passes, twice it fails.
        limit = tol["kcl_abs"] + tol["kcl_rtol"] * (SR_VS / SR_R + V / SR_R + I)
        dv_below = 0.5 * limit * SR_R
        ratio_below = (dv_below / SR_R) / (tol["kcl_abs"] +
            tol["kcl_rtol"] * (SR_VS / SR_R + (V + dv_below) / SR_R + I))
        below = profile_solution(net, sr_result(net; dv=dv_below))
        above = profile_solution(net, sr_result(net; dv=2 * limit * SR_R))
        nodal(r) = r.results[:solution]["equation_residuals"]["nodal_balance"]
        @test nodal(below)["status"] == "passed"
        @test isapprox(nodal(below)["max_tolerance_ratio"], ratio_below; rtol=SR_RESIDUAL_RTOL)
        @test !("E.SOL.KCL_RESIDUAL" in sr_codes(below))
        @test nodal(above)["status"] == "failed"
        @test "E.SOL.KCL_RESIDUAL" in sr_codes(above)

        # A caller's tolerance moves the boundary; the value is echoed.
        cfg = load_config(); cfg["solution"]["kcl_rtol"] = 10 * tol["kcl_rtol"]
        cfg["solution"]["branch_current_rtol"] = 10 * tol["branch_current_rtol"]
        relaxed = profile_solution(net, sr_result(net; dv=2 * limit * SR_R); config=cfg)
        @test nodal(relaxed)["status"] == "passed"
        @test relaxed.results[:verdict]["tolerances"]["kcl_rtol"] == 10 * tol["kcl_rtol"]
        @test relaxed.results[:verdict]["status"] == "checks_passed"
    end

    @testset "a line current error Δ gives the residual Δ" begin
        report = profile_solution(net, sr_result(net; di=0.25))
        lines = report.results[:solution]["equation_residuals"]["line_currents"]
        @test isapprox(lines["max_residual_A"], 0.25; rtol=SR_RESIDUAL_RTOL)
        @test lines["n_failed"] == 1
        @test lines["worst"][1]["line"] == "l1" && lines["worst"][1]["side"] == "fr"
        # The nodal balance does not read line currents, so it still passes.
        @test report.results[:solution]["equation_residuals"]["nodal_balance"]["status"] == "passed"
        @test "E.SOL.BRANCH_CURRENT_RESIDUAL" in sr_codes(report)
        @test !("E.SOL.KCL_RESIDUAL" in sr_codes(report))
    end

    @testset "unassessed rows are counted, not passed" begin
        result = sr_result(net)
        delete!(result["load"], "ld")
        report = profile_solution(net, result)
        nodal = report.results[:solution]["equation_residuals"]["nodal_balance"]
        @test nodal["unassessed_by_reason"] == Dict("missing_device_current" => 1)
        @test nodal["n_assessed"] == 1
        @test "terminal_kcl" in report.results[:verdict]["coverage"]["partial"]
        @test !("E.SOL.KCL_RESIDUAL" in sr_codes(report))

        # The engine earths a source-bus neutral that the case does not
        # declare grounded. Its earth current closes the balance there and
        # equals the phase current I; a result without it leaves that
        # terminal unassessed.
        floating = sr_net()
        delete!(floating["bus"]["src"], "perfectly_grounded_terminals")
        result = sr_result(floating)
        result["ground"]["src"]["n"] = Dict{String,Any}("cg_r" => I, "cg_i" => 0.0, "cgm" => I)
        nodal = profile_solution(floating, result).results[:solution]["equation_residuals"]["nodal_balance"]
        @test nodal["status"] == "passed" && nodal["n_rows"] == 3 && nodal["n_assessed"] == 3
        delete!(result, "ground")
        nodal = profile_solution(floating, result).results[:solution]["equation_residuals"]["nodal_balance"]
        @test nodal["unassessed_by_reason"] == Dict("earth_current_not_reported" => 1)
        @test nodal["status"] == "passed" && nodal["n_failed"] == 0

        result = sr_result(net)
        result["custom_injection"] = Dict{String,Any}("dev" => Dict{String,Any}("p" => 1.0, "q" => 0.0))
        report = profile_solution(net, result)
        @test report.results[:solution]["equation_residuals"]["nodal_balance"]["status"] == "not_assessed"
        @test "terminal_kcl" in report.results[:verdict]["coverage"]["unassessed"]
    end

    @testset "reported objective" begin
        expected = SR_COST * SR_VS * I / 1000
        passed = profile_solution(net, sr_result(net)).results[:verdict]["objective"]
        @test isapprox(passed["recomputed"], expected; rtol=RTOL_IDENTITY)
        wrong = profile_solution(net, sr_result(net; objective=1.01 * expected))
        @test wrong.results[:verdict]["objective"]["status"] == "failed"
        @test "E.SOL.OBJECTIVE_MISMATCH" in sr_codes(wrong)
        @test wrong.results[:verdict]["status"] == "failed"

        custom = sr_result(net; objective=1.01 * expected)
        custom["provenance"]["objective"] = "custom"
        report = profile_solution(net, custom)
        @test report.results[:verdict]["objective"]["status"] == "not_assessed"
        @test !("E.SOL.OBJECTIVE_MISMATCH" in sr_codes(report))
        @test !("objective_value" in report.results[:verdict]["coverage"]["assessed"])

        unknown = profile_solution(net, sr_result(net; provenance=false))
        @test unknown.results[:verdict]["objective"]["status"] == "not_assessed"
    end

    @testset "case binding" begin
        h = BMOPFTools.case_sha256(net)
        @test occursin(r"^[0-9a-f]{64}$", h)
        @test BMOPFTools.case_sha256(sr_net()) == h
        # Number and container types, key order and the meta block do not matter.
        other = sr_net()
        other["meta"] = Dict{String,Any}("created" => "2026-01-01T00:00:00Z")
        other["load"]["ld"]["p_nom"] = Any[Int(SR_P)]
        other["linecode"]["lc"]["R_series_1_1"] = Float32(SR_R)
        @test BMOPFTools.case_sha256(other) == h
        # Content does.
        changed = sr_net(); changed["load"]["ld"]["p_nom"] = [SR_P + 1]
        @test BMOPFTools.case_sha256(changed) != h

        report = profile_solution(changed, sr_result(net))
        binding = report.results[:verdict]["case_binding"]
        @test binding["status"] == "mismatch"
        @test binding["recorded_case_sha256"] == h
        @test "W.SOL.CASE_MISMATCH" in sr_codes(report)

        unbound = profile_solution(net, sr_result(net; provenance=false))
        @test unbound.results[:verdict]["case_binding"]["status"] == "unbound"
        @test !("W.SOL.CASE_MISMATCH" in sr_codes(unbound))
    end

    @testset "residual warnings fail the verdict" begin
        # The same operating point against a case whose load setpoint is
        # lower: a circuit solution that does not meet the setpoint. The
        # setpoint residual keeps its WARNING severity and fails the verdict.
        lower = sr_net()
        lower["load"]["ld"]["p_nom"] = [SR_P - 10 * tol["load_residual_abs"]]
        report = profile_solution(lower, sr_result(lower))
        @test isempty(errors(report))
        @test report.results[:verdict]["status"] == "failed"
        @test report.results[:verdict]["feasibility"]["failing_codes"] == ["W.SOL.LOAD_RESIDUAL"]
        @test occursin("W.SOL.LOAD_RESIDUAL", report.results[:verdict]["summary"])
    end

    @testset "device power against V·conj(I)" begin
        # A reported load power that differs from V·I by ΔP has that residual.
        result = sr_result(net)
        result["load"]["ld"]["1"]["pd"] += 25.0
        report = profile_solution(net, result)
        device = report.results[:solution]["equation_residuals"]["device_power"]
        @test device["status"] == "failed" && device["n_failed"] == 1
        @test isapprox(device["max_residual_VA"], 25.0; rtol=SR_RESIDUAL_RTOL)
        @test device["worst"][1]["component"] == "load"
        @test "E.SOL.DEVICE_POWER_RESIDUAL" in sr_codes(report)
        clean = profile_solution(net, sr_result(net)).results[:solution]["equation_residuals"]["device_power"]
        # Two coils: the load and the source.
        @test clean["status"] == "passed" && clean["n_rows"] == 2
    end

    @testset "equation checks can be switched off" begin
        cfg = load_config(); cfg["solution"]["equation_residuals"] = false
        report = profile_solution(net, sr_result(net; dv=0.5); config=cfg)
        @test !("E.SOL.KCL_RESIDUAL" in sr_codes(report))
        @test issubset(["terminal_kcl", "line_end_currents", "device_power_from_voltage_and_current"],
                       report.results[:verdict]["coverage"]["unassessed"])
        @test report.results[:verdict]["feasibility"]["worst"]["kcl_status"] == "not_assessed"
        cfg["solution"]["equation_residuals"] = 1
        @test_throws ArgumentError profile_solution(net, sr_result(net); config=cfg)
    end

    @testset "optimality evidence tiers" begin
        expected = SR_COST * SR_VS * I / 1000
        bound(rigor, lower; status="bounded", solver_objective=expected) = Dict{String,Any}(
            "status" => status, "rigor" => rigor, "reason" => "",
            "lower_bound" => lower, "candidate_objective" => expected,
            "solver_objective" => solver_objective,
            "candidate_gap" => lower === nothing ? nothing : expected - lower,
            "candidate_gap_relative" => lower === nothing ? nothing : (expected - lower) / expected,
            "min_reduced_eigenvalue" => 1.0, "terms" => Dict{String,Any}(),
            "diagnostics" => Dict{String,Any}("bound_source" => "lagrangian"),
            "findings" => Any[Dict{String,Any}("code" => "I.GLOBAL.NEGATIVE_CURVATURE",
                "severity" => "INFO", "message" => "negative curvature", "detail" => nothing)])
        evidence(block) = begin
            result = sr_result(net); result["global_bound"] = block
            report = profile_solution(net, result)
            report.results[:verdict]["optimality"], sr_codes(report)
        end
        closed, codes = evidence(bound("estimate", expected))
        @test closed["tier"] == "gap_estimate"
        @test closed["global_bound"]["gap_closed"] === true
        @test issubset(["I.SOL.GLOBAL_BOUND", "I.GLOBAL.NEGATIVE_CURVATURE"], codes)
        open_gap, _ = evidence(bound("estimate", 0.5 * expected))
        @test open_gap["tier"] == "gap_estimate"
        @test open_gap["global_bound"]["gap_closed"] === false
        @test isapprox(open_gap["global_bound"]["candidate_gap_relative"], 0.5; rtol=RTOL_IDENTITY)
        verified, _ = evidence(bound("verified", expected))
        @test verified["tier"] == "verified_bound"
        # A block without a bound, or one that describes another result, is
        # not evidence for this one.
        refused, codes = evidence(bound("estimate", nothing; status="indeterminate"))
        @test refused["tier"] == "none"
        @test !("I.SOL.GLOBAL_BOUND" in codes)
        foreign, codes = evidence(bound("estimate", expected; solver_objective=2 * expected))
        @test foreign["tier"] == "none"
        @test foreign["global_bound"]["consistent_with_result"] === false
        @test !("I.SOL.GLOBAL_BOUND" in codes)
        # The verdict of the feasibility checks does not depend on the tier.
        result = sr_result(net; dv=0.5); result["global_bound"] = bound("verified", expected)
        @test profile_solution(net, result).results[:verdict]["status"] == "failed"
    end

    @testset "multiplier screens" begin
        result = sr_result(net)
        result["opt_profile"] = Dict{String,Any}("has_duals" => true, "n_active" => 0,
            "n_unassessed_inequalities" => 0, "strict_complementarity" => true,
            "n_dual_sign_violations" => 2,
            "complementarity_gap_relative" => 10 * tol["complementarity_rtol"],
            "complementarity_gap" => 1.0)
        report = profile_solution(net, result)
        @test issubset(["W.SOL.MULTIPLIER_SIGN", "I.SOL.MULTIPLIER_COMPLEMENTARITY"], sr_codes(report))
        @test report.results[:verdict]["optimality"]["tier"] == "local_screens"
        @test report.results[:verdict]["optimality"]["multipliers"]["stationarity"] == "not_assessed"
        # Optimality-side evidence does not change the feasibility verdict.
        @test report.results[:verdict]["status"] == "checks_passed"
        result["opt_profile"]["n_dual_sign_violations"] = 0
        result["opt_profile"]["complementarity_gap_relative"] = 0.1 * tol["complementarity_rtol"]
        quiet = sr_codes(profile_solution(net, result))
        @test !("W.SOL.MULTIPLIER_SIGN" in quiet) && !("I.SOL.MULTIPLIER_COMPLEMENTARITY" in quiet)
    end

    @testset "tolerance configuration is validated" begin
        cfg = load_config(); cfg["solution"]["kcl_rtol"] = -1.0
        @test_throws ArgumentError profile_solution(net, sr_result(net); config=cfg)
        cfg = load_config(); cfg["solution"]["no_such_tolerance"] = 1.0
        @test_throws ArgumentError profile_solution(net, sr_result(net); config=cfg)
        # A partial table is completed from the defaults.
        partial = Dict{String,Any}("solution" => Dict{String,Any}("power_balance_abs" => 5.0))
        merged = BMOPFTools._solution_tolerances(partial)
        @test merged["power_balance_abs"] == 5.0
        @test merged["kcl_rtol"] == tol["kcl_rtol"]
    end

    @testset "serialization" begin
        schema = JSONSchema.Schema(JSON3.read(read(joinpath(@__DIR__, "..", "schemas",
            "execution-response.schema.json"), String), Dict{String,Any}))
        for result in (sr_result(net), sr_result(net; dv=0.5), sr_result(net; provenance=false))
            response = execute_solution_verification(net, result)
            encoded = JSON3.read(JSON3.write(response), Dict{String,Any})
            @test JSONSchema.validate(schema, encoded) === nothing
            verdict = encoded["result"]["results"]["verdict"]
            @test verdict["status"] in ("checks_passed", "failed", "indeterminate")
            @test response["request"]["parameters"]["max_list_items"] == 100
        end
        # Bounding shortens long collections, never the Finding list or the verdict.
        @test execute_solution_verification(net, sr_result(net); max_list_items=1)["result"]["results"]["verdict"] ==
              execute_solution_verification(net, sr_result(net); max_list_items=0)["result"]["results"]["verdict"]
        full = execute_solution_verification(net, sr_result(net); max_list_items=0)
        bounded = execute_solution_verification(net, sr_result(net); max_list_items=1)
        @test !haskey(full["result"], "truncations")
        @test !isempty(bounded["result"]["truncations"])
        @test length(bounded["result"]["findings"]) == length(full["result"]["findings"])
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(bounded), Dict{String,Any})) === nothing
        @test_throws ArgumentError execute_solution_verification(net, sr_result(net); max_list_items=-1)

        io = IOBuffer(); render_solution(profile_solution(net, sr_result(net)), io)
        text = String(take!(io))
        @test occursin("## Verdict", text)
        @test findfirst("## Verdict", text).start < findfirst("## 1. Solution Summary", text).start
    end
end

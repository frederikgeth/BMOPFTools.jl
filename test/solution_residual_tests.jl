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
# objective is c · V_s · I / 1000. The return current I flows to earth at the
# load neutral and back from earth at the source neutral, so the earth
# current (from earth into the terminal) is −I at the load and +I at the
# source.
#
# A voltage error δ at the load changes the current that the line draws from
# each of its ends by δ / R, which is therefore the expected residual of both
# the nodal balance and the line end currents.

using JSON3
using JSONSchema
using Random: MersenneTwister

@isdefined(synthetic_feeder) || include("synthetic_feeder.jl")

const SR_VS = 1000.0     # V
const SR_R = 0.5         # Ω
const SR_P = 100e3       # W
const SR_COST = 0.2      # currency per kWh
# The residual δ/R is a difference of two currents of about V_s/R = 2 kA, so
# its relative rounding error is about eps · (V_s/R) / (δ/R) = eps · V_s / δ,
# which is 1e-10 at the smallest δ used here (about 1 mV).
const SR_RESIDUAL_RTOL = 1e-8

sr_net(; switch=false) = parse_bmopf(switch ? """
{"name":"sr_two_bus_switch",
 "bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "mid":{"terminal_names":["1"]},
        "load":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[$(SR_VS)],
     "v_angle":[0.0],"cost":[$(SR_COST)]}},
 "linecode":{"lc":{"R_series_1_1":$(SR_R),"X_series_1_1":0.0}},
 "line":{"l1":{"bus_from":"src","bus_to":"mid","terminal_map_from":["1"],"terminal_map_to":["1"],
     "linecode":"lc","length":1.0}},
 "switch":{"s1":{"bus_from":"mid","bus_to":"load","terminal_map_from":["1"],"terminal_map_to":["1"]}},
 "load":{"ld":{"bus":"load","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[$(SR_P)],"q_nom":[0.0]}}}
""" : """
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
# reported load voltage, `di` the reported from-end line current. With
# `switch=true` the line ends at bus `mid`, which a closed switch ties to the
# load bus.
function sr_result(net; dv=0.0, di=0.0, objective=nothing, provenance=true, switch=false)
    V = sr_root(); I = SR_P / V
    phasor(v) = Dict{String,Any}("vr" => v, "vi" => 0.0, "vm" => abs(v), "va" => 0.0)
    earth(c) = Dict{String,Any}("cg_r" => c, "cg_i" => 0.0, "cgm" => abs(c))
    far = switch ? "mid" : "load"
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
        "ground" => Dict{String,Any}("src" => Dict{String,Any}("n" => earth(I)),
                                     "load" => Dict{String,Any}("n" => earth(-I))),
        "losses" => Dict{String,Any}("p_loss" => SR_R * I^2, "q_loss" => 0.0, "p_loss_dc" => 0.0),
    )
    if switch
        result["bus"]["mid"] = Dict{String,Any}("1" => phasor(V + dv))
        result["switch"] = Dict{String,Any}("s1" => Dict{String,Any}("1" =>
            Dict{String,Any}("cr" => I, "ci" => 0.0, "cm" => I)))
    end
    provenance && (result["provenance"] = Dict{String,Any}(
        "format" => BMOPFTools._RESULT_FORMAT,
        "case_sha256" => BMOPFTools.case_sha256(net),
        "case_hash_method" => BMOPFTools._CASE_FINGERPRINT_METHOD,
        "t_index" => 1, "objective" => "generation_cost"))
    return result
end

sr_codes(report) = Set(f.code for f in report.findings)
sr_check(report, id) = only(filter(c -> c["id"] == id, report.results[:verdict]["checks"]))
sr_residuals(report, key) = report.results[:solution]["equation_residuals"][key]

@testset "Solution equation residuals and verdict" begin
    net = sr_net()
    tol = BMOPFTools._solution_tolerances()
    V = sr_root(); I = SR_P / V

    @testset "closed-form point passes every assessed check" begin
        report = profile_solution(net, sr_result(net))
        v = report.results[:verdict]
        @test v["status"] == "checks_passed"
        @test v["feasibility"]["status"] == "checks_passed"
        @test isempty(v["feasibility"]["failing_codes"]) && isempty(v["headline"])
        for id in ("terminal_kcl", "line_end_currents", "device_power")
            @test sr_check(report, id)["outcome"] == "passed"
            @test sr_check(report, id)["rows_assessed"] == sr_check(report, id)["rows_expected"]
        end
        @test sr_check(report, "ideal_connections")["applicability"] == "not_applicable"
        @test sr_check(report, "objective_value")["outcome"] == "passed"
        @test v["objective"]["status"] == "passed"
        @test v["case_binding"]["status"] == "matched"
        @test v["optimality"]["tier"] == "none"
        @test issubset(["terminal_kcl", "line_end_currents", "device_power", "objective_value"],
                       v["coverage"]["assessed"])
        @test "global_optimality" in v["coverage"]["unassessed"]
        @test v["tolerances"] == tol
        nodal = sr_residuals(report, "nodal_balance")
        # Four rows: both phase terminals and both earthed neutrals.
        @test nodal["n_rows"] == 4 && nodal["n_assessed"] == 4 && nodal["n_failed"] == 0
        @test nodal["n_reduced_nodes"] == 0
        @test occursin("4 of 4 terminal balances assessed", v["summary"])
    end

    @testset "a voltage error δ gives the residual δ/R" begin
        # 20 mV is ten times the error the default tolerance accepts on this
        # 0.5 Ω line (see the boundary test); 0.5 V is a gross error.
        for dv in (0.02, 0.5)
            report = profile_solution(net, sr_result(net; dv))
            for key in ("nodal_balance", "line_currents")
                summary = sr_residuals(report, key)
                @test isapprox(summary["max_residual"], dv / SR_R; rtol=SR_RESIDUAL_RTOL)
                @test summary["status"] == "failed" && summary["n_failed"] == 2
                @test summary["unit"] == "A"
            end
            @test issubset(["E.SOL.KCL_RESIDUAL", "E.SOL.BRANCH_CURRENT_RESIDUAL"], sr_codes(report))
            @test report.results[:verdict]["status"] == "failed"
            @test "E.SOL.KCL_RESIDUAL" in report.results[:verdict]["feasibility"]["failing_codes"]
            # The worst row of the record carries its own residual and tolerance.
            w = sr_check(report, "terminal_kcl")["worst"]
            @test w["tolerance_ratio"] ≈ w["residual"] / w["tolerance"] rtol=RTOL_IDENTITY
        end
    end

    @testset "the tolerance boundary" begin
        # At the load phase terminal the row adds the two line terms V_s/R and
        # V/R and the load current I, so the tolerance is
        # kcl_abs + kcl_rtol · (V_s/R + V/R + I). A voltage error of half that
        # tolerance times R passes, twice it fails.
        limit = tol["kcl_abs"] + tol["kcl_rtol"] * (SR_VS / SR_R + V / SR_R + I)
        dv_below = 0.5 * limit * SR_R
        ratio_below = (dv_below / SR_R) / (tol["kcl_abs"] +
            tol["kcl_rtol"] * (SR_VS / SR_R + (V + dv_below) / SR_R + I))
        below = profile_solution(net, sr_result(net; dv=dv_below))
        above = profile_solution(net, sr_result(net; dv=2 * limit * SR_R))
        nodal(r) = sr_residuals(r, "nodal_balance")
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

        # An engineering cap below the numerical tolerance fails the same row.
        cfg["solution"]["current_residual_max_A"] = 0.1 * limit
        capped = profile_solution(net, sr_result(net; dv=dv_below); config=cfg)
        @test nodal(capped)["status"] == "failed"
        @test nodal(capped)["worst"][1]["tolerance"] == 0.1 * limit
    end

    @testset "a line current error Δ gives the residual Δ" begin
        report = profile_solution(net, sr_result(net; di=0.25))
        lines = sr_residuals(report, "line_currents")
        @test isapprox(lines["max_residual"], 0.25; rtol=SR_RESIDUAL_RTOL)
        @test lines["n_failed"] == 1
        @test lines["worst"][1]["line"] == "l1" && lines["worst"][1]["side"] == "fr"
        # The nodal balance does not read line currents, so it still passes.
        @test sr_residuals(report, "nodal_balance")["status"] == "passed"
        @test "E.SOL.BRANCH_CURRENT_RESIDUAL" in sr_codes(report)
        @test !("E.SOL.KCL_RESIDUAL" in sr_codes(report))
    end

    @testset "earth currents close the balance at earthed terminals" begin
        # A perfectly grounded terminal has its own row, closed by the earth
        # current. An earth current of 1 MA fails it.
        result = sr_result(net)
        result["ground"]["load"]["n"]["cg_r"] = 1e6; result["ground"]["load"]["n"]["cgm"] = 1e6
        report = profile_solution(net, result)
        nodal = sr_residuals(report, "nodal_balance")
        @test nodal["status"] == "failed" && nodal["n_failed"] == 1
        @test nodal["worst"][1]["bus"] == "load" && nodal["worst"][1]["terminal"] == "n"
        @test isapprox(nodal["worst"][1]["residual"], 1e6 + I; rtol=SR_RESIDUAL_RTOL)
        # A missing earth current is missing evidence: indeterminate.
        result = sr_result(net); delete!(result["ground"]["load"], "n")
        report = profile_solution(net, result)
        @test sr_residuals(report, "nodal_balance")["unassessed_by_reason"] == Dict("missing_earth_current" => 1)
        @test sr_check(report, "terminal_kcl")["outcome"] == "indeterminate"
        @test report.results[:verdict]["status"] == "indeterminate"

        # The engine earths a source-bus neutral that the case does not
        # declare grounded; its earth current closes the balance there too.
        floating = sr_net()
        delete!(floating["bus"]["src"], "perfectly_grounded_terminals")
        nodal = sr_residuals(profile_solution(floating, sr_result(floating)), "nodal_balance")
        @test nodal["status"] == "passed" && nodal["n_assessed"] == 4
    end

    @testset "closed switches: one row per side and equal voltages" begin
        snet = sr_net(switch=true)
        report = profile_solution(snet, sr_result(snet; switch=true))
        @test report.results[:verdict]["status"] == "checks_passed"
        nodal = sr_residuals(report, "nodal_balance")
        # The switch is not merged: mid and load keep their own rows.
        @test nodal["n_rows"] == 5 && nodal["n_assessed"] == 5 && nodal["n_reduced_nodes"] == 0
        @test sr_check(report, "ideal_connections")["outcome"] == "passed"

        # 947 V on one side, 500 V on the other.
        result = sr_result(snet; switch=true)
        result["bus"]["mid"]["1"]["vr"] = 500.0; result["bus"]["mid"]["1"]["vm"] = 500.0
        report = profile_solution(snet, result)
        conn = sr_residuals(report, "ideal_connections")
        @test conn["status"] == "failed"
        @test isapprox(conn["max_residual"], V - 500.0; rtol=SR_RESIDUAL_RTOL)
        @test "E.SOL.CONNECTION_VOLTAGE_RESIDUAL" in sr_codes(report)
        @test report.results[:verdict]["status"] == "failed"

        # A switch current that does not match the line current fails the
        # balance on both of its sides.
        result = sr_result(snet; switch=true)
        result["switch"]["s1"]["1"]["cr"] = 2I; result["switch"]["s1"]["1"]["cm"] = 2I
        nodal = sr_residuals(profile_solution(snet, result), "nodal_balance")
        @test nodal["n_failed"] == 2
        @test Set(r["bus"] for r in nodal["worst"] if r["failed"]) == Set(["mid", "load"])
        # A missing switch current leaves both sides unassessed.
        result = sr_result(snet; switch=true); delete!(result["switch"]["s1"], "1")
        nodal = sr_residuals(profile_solution(snet, result), "nodal_balance")
        @test nodal["unassessed_by_reason"] == Dict("missing_switch_current" => 2)
    end

    @testset "an open switch carries no current" begin
        # The closed-switch fixture with only the switch state changed: the
        # reported current still supplies the load through an open switch.
        # Both ends see the same current, so the nodal balance closes; the
        # switch equation does not.
        snet = sr_net(switch=true); snet["switch"]["s1"]["open_switch"] = true
        report = profile_solution(snet, sr_result(snet; switch=true))
        open_sw = sr_residuals(report, "open_switches")
        @test open_sw["status"] == "failed" && open_sw["n_failed"] == 1
        @test isapprox(open_sw["max_residual"], I; rtol=RTOL_IDENTITY)
        @test "E.SOL.OPEN_SWITCH_CURRENT" in sr_codes(report)
        @test report.results[:verdict]["status"] == "failed"
        # An open switch is not an ideal connection: its voltages may differ.
        @test sr_check(report, "ideal_connections")["applicability"] == "not_applicable"
        # The closed switch has no open-switch rows.
        closed = profile_solution(sr_net(switch=true), sr_result(sr_net(switch=true); switch=true))
        @test sr_check(closed, "open_switches")["applicability"] == "not_applicable"
    end

    @testset "elastic slack currents are not part of the physical balance" begin
        # The switch removed from case and result, and the gap bridged by two
        # slack currents of a feasibility OPF. The current I flows from the
        # line into bus mid, so the slack there takes it out (−I) and the slack
        # at the load bus puts it back (+I).
        gap = sr_net(switch=true); delete!(gap, "switch")
        result = sr_result(gap; switch=true); delete!(result, "switch")
        slack(c) = Dict{String,Any}("cs_r" => c, "cs_i" => 0.0, "cs_mag" => abs(c))
        result["slack_injections"] = Dict{String,Any}(
            "mid" => Dict{String,Any}("1" => slack(-I)), "load" => Dict{String,Any}("1" => slack(I)))
        report = profile_solution(gap, result)
        nodal = sr_residuals(report, "nodal_balance")
        @test nodal["status"] == "failed" && nodal["n_failed"] == 2
        @test isapprox(nodal["max_residual"], I; rtol=RTOL_IDENTITY)
        relaxed = nodal["relaxed_model"]
        @test relaxed["status"] == "passed"
        @test isapprox(relaxed["total_slack_magnitude_A"], sqrt(2) * I; rtol=RTOL_IDENTITY)
        @test report.results[:verdict]["status"] == "failed"
        # Without the slack records the physical balance is the same.
        delete!(result, "slack_injections")
        same = sr_residuals(profile_solution(gap, result), "nodal_balance")
        @test same["n_failed"] == 2 && !haskey(same, "relaxed_model")
    end

    @testset "current magnitudes follow the rectangular current" begin
        rated = sr_net(); rated["line"]["l1"]["i_max"] = [50.0]
        result = sr_result(rated)
        result["line"]["l1"]["1"]["cm_fr"] = 0.0; result["line"]["l1"]["1"]["cm_to"] = 0.0
        report = profile_solution(rated, result)
        codes = sr_codes(report)
        @test issubset(["E.SOL.CURRENT_MAGNITUDE_INCONSISTENT", "E.SOL.THERMAL_VIOLATION"], codes)
        thermal = filter(f -> f.code == "E.SOL.THERMAL_VIOLATION", report.findings)
        @test length(thermal) == 2
        @test all(f -> isapprox(get(f.detail, "cm_fr", get(f.detail, "cm_to", NaN)), I;
                                rtol=RTOL_IDENTITY), thermal)
        @test report.results[:verdict]["status"] == "failed"
        @test any(h -> occursin("i_max", h), report.results[:verdict]["headline"])
        # The derived magnitude is enough: a result without cm is complete.
        result = sr_result(rated)
        delete!(result["line"]["l1"]["1"], "cm_fr"); delete!(result["line"]["l1"]["1"], "cm_to")
        report = profile_solution(rated, result)
        @test !("W.SOL.INCOMPLETE_RESULT" in sr_codes(report))
        @test "E.SOL.THERMAL_VIOLATION" in sr_codes(report)
    end

    @testset "missing evidence makes feasibility indeterminate" begin
        result = sr_result(net)
        for k in ("cr_fr", "ci_fr", "cr_to", "ci_to")
            delete!(result["line"]["l1"]["1"], k)
        end
        report = profile_solution(net, result)
        @test sr_check(report, "line_end_currents")["outcome"] == "indeterminate"
        @test sr_check(report, "line_end_currents")["rows_assessed"] == 0
        @test report.results[:verdict]["feasibility"]["status"] == "indeterminate"
        @test report.results[:verdict]["status"] == "indeterminate"

        result = sr_result(net); delete!(result["load"], "ld")
        report = profile_solution(net, result)
        nodal = sr_residuals(report, "nodal_balance")
        @test nodal["unassessed_by_reason"] == Dict("missing_device_current" => 2)
        @test "terminal_kcl" in report.results[:verdict]["coverage"]["partial"]
        @test report.results[:verdict]["status"] == "indeterminate"
        # Each record says what it did: rows are counted from the case, and a
        # check that could not run is not reported as passed.
        device = sr_check(report, "device_power")
        @test device["rows_expected"] == 2 && device["rows_assessed"] == 1
        @test device["outcome"] == "indeterminate"
        @test sr_check(report, "aggregate_power_balance")["outcome"] == "indeterminate"
        @test sr_check(report, "load_setpoints_and_models")["outcome"] == "indeterminate"
        @test report.results[:solution]["power_balance_assessed"] === false
        # An AC-only case has nothing for the DC check.
        @test sr_check(report, "dc_network")["applicability"] == "not_applicable"

        # A custom formulation's devices carry currents the result does not
        # report: no terminal balance can be assessed, so none has passed.
        result = sr_result(net)
        result["custom_injection"] = Dict{String,Any}("dev" => Dict{String,Any}("p" => 1.0, "q" => 0.0))
        report = profile_solution(net, result)
        @test sr_check(report, "terminal_kcl")["outcome"] == "indeterminate"
        @test "terminal_kcl" in report.results[:verdict]["coverage"]["partial"]
        @test report.results[:verdict]["status"] == "indeterminate"
    end

    @testset "reported objective is decided apart from feasibility" begin
        expected = SR_COST * SR_VS * I / 1000
        passed = profile_solution(net, sr_result(net)).results[:verdict]["objective"]
        @test isapprox(passed["recomputed"], expected; rtol=RTOL_IDENTITY)
        wrong = profile_solution(net, sr_result(net; objective=1.01 * expected))
        v = wrong.results[:verdict]
        @test v["objective"]["status"] == "failed"
        @test "E.SOL.OBJECTIVE_MISMATCH" in sr_codes(wrong)
        @test v["feasibility"]["status"] == "checks_passed"
        @test isempty(v["feasibility"]["failing_codes"])
        @test v["status"] == "failed"
        @test wrong.results[:solution]["verification_status"] == "checks_passed"

        custom = sr_result(net; objective=1.01 * expected)
        custom["provenance"]["objective"] = "custom"
        report = profile_solution(net, custom)
        @test report.results[:verdict]["objective"]["status"] == "not_assessed"
        @test !("E.SOL.OBJECTIVE_MISMATCH" in sr_codes(report))
        @test "objective_value" in report.results[:verdict]["coverage"]["unassessed"]

        unknown = profile_solution(net, sr_result(net; provenance=false))
        @test unknown.results[:verdict]["objective"]["status"] == "not_assessed"
    end

    @testset "case binding and the fingerprint" begin
        h = BMOPFTools.case_sha256(net)
        @test occursin(r"^[0-9a-f]{64}$", h)
        @test BMOPFTools.case_sha256(sr_net()) == h
        # Number and container types, key order and the meta block do not matter.
        other = sr_net()
        other["meta"] = Dict{String,Any}("created" => "2026-01-01T00:00:00Z")
        other["load"]["ld"]["p_nom"] = Any[Int(SR_P)]
        other["linecode"]["lc"]["R_series_1_1"] = Float32(SR_R)
        @test BMOPFTools.case_sha256(other) == h
        # Content does, including a component whose identifier starts with an
        # underscore.
        changed = sr_net(); changed["load"]["ld"]["p_nom"] = [SR_P + 1]
        @test BMOPFTools.case_sha256(changed) != h
        extra = sr_net(); extra["load"]["_extra"] = deepcopy(extra["load"]["ld"])
        @test BMOPFTools.case_sha256(extra) != h
        # The case and the same case written and parsed again agree.
        io = IOBuffer(); write_bmopf(net, io)
        stored = parse_bmopf(String(take!(io)); from_string=true)
        @test BMOPFTools.case_sha256(stored) == h
        @test profile_solution(stored, sr_result(net)).results[:verdict]["case_binding"]["status"] == "matched"

        report = profile_solution(changed, sr_result(net))
        binding = report.results[:verdict]["case_binding"]
        @test binding["status"] == "mismatch"
        @test binding["recorded_case_sha256"] == h
        @test "W.SOL.CASE_MISMATCH" in sr_codes(report)
        @test profile_solution(extra, sr_result(net)).results[:verdict]["case_binding"]["status"] == "mismatch"

        unbound = profile_solution(net, sr_result(net; provenance=false))
        @test unbound.results[:verdict]["case_binding"]["status"] == "unbound"
        @test !("W.SOL.CASE_MISMATCH" in sr_codes(unbound))
    end

    @testset "failed residual checks are errors and fail the verdict" begin
        # The same operating point against a case whose load setpoint is
        # lower: a circuit solution that does not meet the setpoint. The
        # setpoint residual is an ERROR and fails the verdict.
        lower = sr_net()
        lower["load"]["ld"]["p_nom"] = [SR_P - 10 * (tol["load_residual_abs"] + tol["load_residual_rtol"] * SR_P)]
        report = profile_solution(lower, sr_result(lower))
        @test [f.code for f in errors(report)] == ["E.SOL.LOAD_RESIDUAL"]
        @test report.results[:verdict]["status"] == "failed"
        @test report.results[:verdict]["feasibility"]["failing_codes"] == ["E.SOL.LOAD_RESIDUAL"]
        @test sr_check(report, "load_setpoints_and_models")["outcome"] == "failed"
    end

    @testset "device power against V·conj(I)" begin
        result = sr_result(net)
        result["load"]["ld"]["1"]["pd"] += 25.0
        report = profile_solution(net, result)
        device = sr_residuals(report, "device_power")
        @test device["status"] == "failed" && device["n_failed"] == 1
        @test isapprox(device["max_residual"], 25.0; rtol=SR_RESIDUAL_RTOL)
        @test device["unit"] == "VA" && device["worst"][1]["component"] == "load"
        @test "E.SOL.DEVICE_POWER_RESIDUAL" in sr_codes(report)
        clean = sr_residuals(profile_solution(net, sr_result(net)), "device_power")
        # Two coils: the load and the source.
        @test clean["status"] == "passed" && clean["n_rows"] == 2
    end

    @testset "equation checks can be switched off" begin
        cfg = load_config(); cfg["solution"]["equation_residuals"] = false
        report = profile_solution(net, sr_result(net; dv=0.5); config=cfg)
        @test !("E.SOL.KCL_RESIDUAL" in sr_codes(report))
        for id in ("terminal_kcl", "ideal_connections", "open_switches", "line_end_currents", "device_power")
            @test sr_check(report, id)["applicability"] == "disabled"
            @test id in report.results[:verdict]["coverage"]["disabled"]
        end
        # A disabled check is not missing evidence.
        @test report.results[:verdict]["feasibility"]["status"] != "indeterminate"
        cfg["solution"]["equation_residuals"] = 1
        @test_throws ArgumentError profile_solution(net, sr_result(net); config=cfg)
    end

    @testset "global lower bound: reader checks and outcomes" begin
        expected = SR_COST * SR_VS * I / 1000
        h = BMOPFTools.case_sha256(net)
        function block(rigor, lower; status="bounded", solver_objective=expected,
                       candidate=expected, gap=nothing, case=h)
            gap = gap === nothing && lower !== nothing ? candidate - lower : gap
            Dict{String,Any}(
                "status" => status, "rigor" => rigor, "reason" => "",
                "lower_bound" => lower, "candidate_objective" => candidate,
                "solver_objective" => solver_objective, "candidate_gap" => gap,
                "candidate_gap_relative" => gap === nothing ? nothing : gap / abs(candidate),
                "min_reduced_eigenvalue" => 1.0, "terms" => Dict{String,Any}(),
                "diagnostics" => Dict{String,Any}("bound_source" => "lagrangian"),
                "case_sha256" => case,
                "findings" => Any[Dict{String,Any}("code" => "I.GLOBAL.NEGATIVE_CURVATURE",
                    "severity" => "INFO", "message" => "negative curvature", "detail" => nothing)])
        end
        evidence(b) = begin
            result = sr_result(net); result["global_bound"] = b
            report = profile_solution(net, result)
            report.results[:verdict]["optimality"], sr_codes(report)
        end
        closed, codes = evidence(block("estimate", expected))
        @test closed["tier"] == "estimated_bound"
        @test closed["global_bound"]["outcome"] == "closed"
        @test all(==("passed"), values(closed["global_bound"]["reader_checks"]))
        @test issubset(["I.SOL.GLOBAL_BOUND", "I.GLOBAL.NEGATIVE_CURVATURE"], codes)
        open_gap, _ = evidence(block("estimate", 0.5 * expected))
        @test open_gap["global_bound"]["outcome"] == "open"
        @test isapprox(open_gap["global_bound"]["candidate_gap_relative"], 0.5; rtol=RTOL_IDENTITY)
        verified, _ = evidence(block("verified", expected))
        @test verified["tier"] == "producer_verified_bound"
        @test verified["global_bound"]["producer_rigor"] == "verified"

        # The review's counterexample: a lower bound far above the objective,
        # an inconsistent gap and no solver objective.
        bad = block("verified", 1e6; solver_objective=nothing, gap=-2.0)
        rejected, codes = evidence(bad)
        @test rejected["tier"] == "none"
        @test rejected["global_bound"]["outcome"] == "rejected"
        @test rejected["global_bound"]["reader_checks"]["gap_arithmetic"] == "failed"
        @test rejected["global_bound"]["reader_checks"]["objective_identity"] == "missing"
        @test "W.SOL.GLOBAL_BOUND_REJECTED" in codes && !("I.SOL.GLOBAL_BOUND" in codes)
        # Another case, or another result's objective, is rejected too.
        foreign, _ = evidence(block("estimate", expected; case="0"^64))
        @test foreign["global_bound"]["reader_checks"]["case_identity"] == "failed"
        @test foreign["global_bound"]["outcome"] == "rejected"
        # A result whose own two fingerprints agree, profiled against another
        # case: the bound is checked against the case being profiled.
        changed = sr_net(); changed["load"]["ld"]["p_nom"] = [SR_P - 0.5]
        result = sr_result(net); result["global_bound"] = block("estimate", expected)
        report = profile_solution(changed, result)
        @test report.results[:verdict]["case_binding"]["status"] == "mismatch"
        @test report.results[:verdict]["optimality"]["global_bound"]["reader_checks"]["case_identity"] == "failed"
        @test report.results[:verdict]["optimality"]["tier"] == "none"
        other, _ = evidence(block("estimate", expected; solver_objective=2expected, candidate=2expected))
        @test other["global_bound"]["reader_checks"]["objective_identity"] == "failed"
        # A consistent bound above the candidate's objective is its own
        # outcome: evidence against the candidate's feasibility, not closure.
        above, codes = evidence(block("verified", 1.5 * expected))
        @test above["global_bound"]["outcome"] == "above_candidate"
        @test above["tier"] == "none"
        @test "W.SOL.GLOBAL_BOUND_ABOVE_CANDIDATE" in codes && !("I.SOL.GLOBAL_BOUND" in codes)
        # A block without a bound is not evidence.
        refused, codes = evidence(block("estimate", nothing; status="indeterminate"))
        @test refused["tier"] == "none" && refused["global_bound"]["outcome"] == "not_bounded"
        # The feasibility verdict does not depend on the tier.
        result = sr_result(net; dv=0.5); result["global_bound"] = block("verified", expected)
        @test profile_solution(net, result).results[:verdict]["feasibility"]["status"] == "failed"
    end

    @testset "global lower bound: gap tolerance at any sign (#894)" begin
        # closed ⇔ |f − LB| ≤ A + ρ·max(|f|, |LB|). All numbers are dyadic, so the
        # boundary cases below meet the tolerance exactly, by hand:
        # ρ = 1/16 and a larger magnitude of 16 give the tolerance 1 + A.
        A = 2.0^-10
        h = BMOPFTools.case_sha256(net)
        schema = JSONSchema.Schema(JSON3.read(read(joinpath(@__DIR__, "..", "schemas",
            "execution-response.schema.json"), String), Dict{String,Any}))
        function outcome(f, lower; fraction=2.0^-4, relative=nothing, abs_tol=A)
            cfg = load_config()
            cfg["solution"]["global_gap_rtol"] = fraction
            cfg["solution"]["global_gap_abs"] = abs_tol
            result = sr_result(net; objective=f)
            result["global_bound"] = Dict{String,Any}(
                "status" => "bounded", "rigor" => "estimate", "reason" => "",
                "lower_bound" => lower, "candidate_objective" => f, "solver_objective" => f,
                "candidate_gap" => f - lower, "candidate_gap_relative" => relative,
                "diagnostics" => Dict{String,Any}("gap_box_fraction" => 0.5),
                "case_sha256" => h, "findings" => Any[])
            # Null and numeric ratios both survive the JSON interface.
            response = JSON3.read(JSON3.write(execute_solution_verification(net, result)), Dict{String,Any})
            @test JSONSchema.validate(schema, response) === nothing
            report = profile_solution(net, result; config=cfg)
            return report.results[:verdict]["optimality"]["global_bound"], report
        end
        for (f, lower, expected) in (
                # positive, |f| the larger
                (16.0, 15.0 - A, "closed"), (16.0, prevfloat(15.0 - A), "open"),
                # negative, |LB| the larger
                (-15.0 + A, -16.0, "closed"), (nextfloat(-15.0 + A), -16.0, "open"),
                # a bound above the candidate, same tolerance on the other side
                (15.0 - A, 16.0, "closed"), (prevfloat(15.0 - A), 16.0, "above_candidate"),
                (-16.0, -15.0 + A, "closed"), (-16.0, nextfloat(-15.0 + A), "above_candidate"),
                # zero and sign-changing: only the absolute part can close these
                (0.0, 0.0, "closed"), (0.0, -A, "closed"), (0.0, -2A, "open"),
                (A / 2, -A / 2, "closed"), (A, -A, "open"), (1.0, -1.0, "open"),
                (A, 0.0, "closed"), (2A, 0.0, "open"))
            gb, _ = outcome(f, lower)
            @test gb["outcome"] == expected
            @test gb["gap_tolerance"] == A + 2.0^-4 * max(abs(f), abs(lower))
            @test gb["gap_atol"] == A && gb["gap_rtol"] == 2.0^-4
            @test gb["gap_box_fraction"] == 0.5
        end
        # At f = 0 with ρ = 1/2 the tolerance is A + |LB|/2, met exactly at 2A.
        @test outcome(0.0, -2A; fraction=0.5)[1]["outcome"] == "closed"
        @test outcome(0.0, prevfloat(-2A); fraction=0.5)[1]["outcome"] == "open"

        # The relative gap is (f − LB)/max(|f|, |LB|), and undefined where both
        # magnitudes are within A of zero.
        for (f, lower, relative) in ((16.0, 15.0, 1 / 16), (-15.0, -16.0, 1 / 16), (1.0, -1.0, 2.0),
                                     (0.0, -1.0, 1.0), (1.0, 0.0, 1.0), (15.0, 16.0, -1 / 16),
                                     (A, -A, nothing), (0.0, 0.0, nothing), (2A, 0.0, 1.0))
            gb, report = outcome(f, lower)
            @test gb["candidate_gap_relative"] === relative
            finding = filter(x -> x.code == "I.SOL.GLOBAL_BOUND", report.findings)
            gb["outcome"] == "above_candidate" ||
                @test occursin("%", only(finding).message) == (relative !== nothing)
        end
        # With no absolute part, only an exact zero leaves the ratio undefined.
        @test outcome(0.0, 0.0; abs_tol=0.0)[1]["candidate_gap_relative"] === nothing
        @test outcome(0.0, 0.0; abs_tol=0.0)[1]["outcome"] == "closed"
        @test outcome(A, -A; abs_tol=0.0)[1]["candidate_gap_relative"] === 2.0

        # The reader check takes the ratio to max(|f|, |LB|), the ratio to |f| of
        # results written before that, and none; any other ratio is rejected.
        for (relative, status) in ((1 / 16, "passed"), (1 / 15, "passed"), (nothing, "passed"),
                                   (1 / 14, "failed"), (0.0, "failed"))
            gb, _ = outcome(-15.0, -16.0; relative)
            @test gb["reader_checks"]["gap_arithmetic"] == status
        end
    end

    @testset "multiplier screens" begin
        result = sr_result(net)
        result["opt_profile"] = Dict{String,Any}("has_duals" => true, "n_active" => 0,
            "n_unassessed_inequalities" => 0, "strict_complementarity" => true,
            "n_dual_sign_violations" => 2, "n_multiplier_rows_screened" => 7,
            "complementarity_gap_relative" => 10 * tol["complementarity_rtol"],
            "complementarity_gap" => 1.0)
        report = profile_solution(net, result)
        @test issubset(["W.SOL.MULTIPLIER_SIGN", "I.SOL.MULTIPLIER_COMPLEMENTARITY"], sr_codes(report))
        multipliers = report.results[:verdict]["optimality"]["multipliers"]
        @test report.results[:verdict]["optimality"]["tier"] == "local_screens"
        @test multipliers["stationarity"] == "not_assessed"
        @test multipliers["n_rows_screened"] == 7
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
        # A file with a negative or non-finite tolerance is refused when it is
        # read, as the keywords of `bound_opf_global_optimum` are; zero is valid.
        for key in ("global_gap_abs", "global_gap_rtol", "objective_abs"), value in ("-1.0", "nan", "inf", "0.0")
            mktempdir() do dir
                path = joinpath(dir, "config.toml")
                write(path, "[solution]\n$key = $value\n")
                if value == "0.0"
                    @test load_config(path)["solution"][key] == 0.0
                else
                    err = try load_config(path) catch e; e end
                    @test err isa ArgumentError && occursin("solution.$key", err.msg)
                end
            end
            cfg = load_config(); cfg["solution"][key] = -1.0
            @test_throws ArgumentError profile_solution(net, sr_result(net); config=cfg)
        end
        # A partial table is completed from the defaults.
        partial = Dict{String,Any}("solution" => Dict{String,Any}("power_balance_abs" => 5.0))
        merged = BMOPFTools._solution_tolerances(partial)
        @test merged["power_balance_abs"] == 5.0
        @test merged["kcl_rtol"] == tol["kcl_rtol"]
    end

    @testset "serialization" begin
        schema_json = JSON3.read(read(joinpath(@__DIR__, "..", "schemas",
            "execution-response.schema.json"), String), Dict{String,Any})
        schema = JSONSchema.Schema(schema_json)
        snet = sr_net(switch=true)
        for (case, result) in ((net, sr_result(net)), (net, sr_result(net; dv=0.5)),
                               (net, sr_result(net; provenance=false)),
                               (snet, sr_result(snet; switch=true)))
            response = execute_solution_verification(case, result)
            encoded = JSON3.read(JSON3.write(response), Dict{String,Any})
            @test JSONSchema.validate(schema, encoded) === nothing
            verdict = encoded["result"]["results"]["verdict"]
            @test verdict["status"] in ("checks_passed", "failed", "indeterminate")
            @test response["request"]["parameters"]["max_list_items"] == 100
        end
        # The schema rejects a malformed verdict.
        good = JSON3.read(JSON3.write(execute_solution_verification(net, sr_result(net))), Dict{String,Any})
        mutate(f) = (r = deepcopy(good); f(r["result"]["results"]["verdict"]); r)
        @test JSONSchema.validate(schema, mutate(v -> v["optimality"]["tier"] = "certified")) !== nothing
        @test JSONSchema.validate(schema, mutate(v -> delete!(v["checks"][1], "outcome"))) !== nothing
        @test JSONSchema.validate(schema, mutate(v -> v["checks"][1]["outcome"] = "ok")) !== nothing
        @test JSONSchema.validate(schema, mutate(v -> v["checks"][1]["extra"] = 1)) !== nothing
        @test JSONSchema.validate(schema, mutate(v -> v["feasibility"]["status"] = "passed")) !== nothing
        # Bounding shortens long collections, never the Finding list or the verdict.
        full = execute_solution_verification(net, sr_result(net); max_list_items=0)
        bounded = execute_solution_verification(net, sr_result(net); max_list_items=1)
        @test bounded["result"]["results"]["verdict"] == full["result"]["results"]["verdict"]
        @test !haskey(full["result"], "truncations")
        @test !isempty(bounded["result"]["truncations"])
        @test length(bounded["result"]["findings"]) == length(full["result"]["findings"])
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(bounded), Dict{String,Any})) === nothing
        @test_throws ArgumentError execute_solution_verification(net, sr_result(net); max_list_items=-1)

        io = IOBuffer(); render_solution(profile_solution(net, sr_result(net; dv=0.5)), io)
        text = String(take!(io))
        @test occursin("## Verdict", text)
        @test findfirst("## Verdict", text).start < findfirst("## 1. Solution Summary", text).start
        # One row per check, the worst location with its own residual and tolerance.
        w = sr_check(profile_solution(net, sr_result(net; dv=0.5)), "terminal_kcl")["worst"]
        @test occursin(w["location"], text)
        @test !occursin("| Assessed checks |", text)
    end

    @testset "lines read from the tables and from their records agree" begin
        # The line check reads a sound case from its tables and any other from the
        # records of the lines (`line_yprim`): two ways to the admittance of a line.
        # The voltages and currents are random, so every row has a large residual.
        B = BMOPFTools
        rng = MersenneTwister(1)
        net = parse_bmopf(JSON3.write(synthetic_feeder(3)); from_string=true)
        pair(re, im, scale) = Dict{String,Any}(re => scale * randn(rng), im => scale * randn(rng))
        result = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED",
            "bus" => Dict{String,Any}(id => Dict{String,Any}(t => pair("vr", "vi", SR_VS) for t in bus["terminal_names"])
                                      for (id, bus) in net["bus"]),
            "line" => Dict{String,Any}(id => merge!(Dict{String,Any}(
                    t => merge(pair("cr_fr", "ci_fr", 1.0), pair("cr_to", "ci_to", 1.0)) for t in line["terminal_map_from"]),
                Dict{String,Any}("ground" => pair("cg_r", "cg_i", 1.0),
                                 "loss" => merge(pair("p_loss", "q_loss", 1.0), Dict{String,Any}("s_through" => 1.0))))
                for (id, line) in net["line"]))
        network = B._SolvedNetwork(net, result, B._transformer_winding_states(net, result))
        checked(network) = (derived = B._DerivedRows();
            (B._line_current_residuals(net, result, B.Finding[], tol, network; derived), derived))
        (tables, of_tables), (records, of_records) = checked(network), checked(nothing)
        @test tables["n_rows"] == tables["n_failed"] == sum(l -> 2length(l["terminal_map_from"]), values(net["line"]))
        @test length(of_tables.currents) == length(net["line"])
        @test length(of_tables.powers) == 2length(net["line"])
        rows(summary, derived) = [summary["worst"]; [B._row_record(r, "") for r in [derived.currents; derived.powers]]]
        for (a, b) in zip(rows(tables, of_tables), rows(records, of_records))
            @test a["location"] == b["location"]
            @test a["residual"] ≈ b["residual"] rtol=SR_RESIDUAL_RTOL
            @test a["scale"] ≈ b["scale"] rtol=SR_RESIDUAL_RTOL
            @test a["tolerance"] ≈ b["tolerance"] rtol=SR_RESIDUAL_RTOL
        end

        # A line that cannot be read costs its own row, not those of the others.
        first(values(net["line"]))["linecode"] = "unknown"
        faulty = profile_solution(net, result).results[:solution]["equation_residuals"]
        unread = length(first(values(net["line"]))["terminal_map_from"])
        @test faulty["line_currents"]["unassessed_by_reason"] == Dict("line_primitive_unavailable" => 1)
        @test faulty["line_currents"]["n_assessed"] == tables["n_rows"] - 2unread
        @test faulty["nodal_balance"]["status"] == "not_assessed"
    end

    @testset "the worst rows are those of a full sort" begin
        B = BMOPFTools
        # Tolerance 1, so the residual is the ratio. An undefined comparison comes last,
        # and equal rows keep their order.
        residuals = [2.0, 0.5, NaN, 3.0, 2.0, 0.0, 0.0, 9.0, 1.0, Inf, 4.0, 0.5, 5.0]
        rows = [B._ResidRow(() -> ("row $i", Dict{String,Any}("i" => i)), x, 1.0, 1.0) for (i, x) in enumerate(residuals)]
        worst = B._worst_rows(rows, "A")
        @test [r["i"] for r in worst] == [10, 8, 13, 11, 4, 1, 5, 9, 2, 12]
        @test [r["failed"] for r in worst] == [fill(true, 7); fill(false, 3)]
        @test B._worst_rows(rows[3:3], "A")[1]["failed"]
        @test B._worst_rows(B._ResidRow[], "A") == []
    end
end

# What a current balance can show where a very low impedance meets a terminal. The
# expected limits are worked out by hand; no solver is used.
#
# An ideal 1,000 V source feeds a load of 99,999 W through 1 µΩ, single phase with
# the return earthed at both ends. The load voltage is V = 1,000 − 1e-4 V, for which
# (V_s − V)/R = 100 A and V · 100 A = 99,999.99 W; the load is set to that power.
#
# At the source terminal the two admittance terms are V_s/R + V/R ≈ 2e9 A, so a
# residual fails only above 1e-6 · 2e9 = 2,000 A. The physical currents there are the
# line's 100 A and the source's 100 A, so one passes only up to 1e-3 · 200 = 0.2 A.

@isdefined(ns_test_agreement) || include("network_solution_tests.jl")

const CR_VS = 1000.0
const CR_I = 100.0

# The case at the line current `I`, and its result with the source supplying
# `extra` more than the line takes. Its power and the earth current that
# returns it are consistent with that current, so only the balance at the source
# terminal is wrong.
function cr_case(; I=CR_I, R=1e-6, extra=0.0)
    V = CR_VS - R * I
    net = parse_bmopf("""
    {"name":"stub","bus":{
        "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "load":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[$CR_VS],"v_angle":[0.0]}},
     "linecode":{"lc":{"R_series_1_1":$R,"X_series_1_1":0.0}},
     "line":{"l1":{"bus_from":"src","bus_to":"load","terminal_map_from":["1"],"terminal_map_to":["1"],
         "linecode":"lc","length":1.0}},
     "load":{"ld":{"bus":"load","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
         "p_nom":[$(V * I)],"q_nom":[0.0]}}}"""; from_string=true)
    volt(v) = Dict{String,Any}("vr" => v, "vi" => 0.0)
    earth(c) = Dict{String,Any}("n" => Dict{String,Any}("cg_r" => c, "cg_i" => 0.0))
    one(; kw...) = Dict{String,Any}("1" => Dict{String,Any}(string(k) => v for (k, v) in kw))
    Is = I + extra
    result = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED", "primal_status" => "FEASIBLE_POINT",
        "result_count" => 1, "feasible" => true,
        "bus" => Dict{String,Any}("src" => Dict{String,Any}("1" => volt(CR_VS), "n" => volt(0.0)),
                                  "load" => Dict{String,Any}("1" => volt(V), "n" => volt(0.0))),
        "line" => Dict{String,Any}("l1" => one(cr_fr=I, ci_fr=0.0, cr_to=-I, ci_to=0.0)),
        "load" => Dict{String,Any}("ld" => one(crd=I, cid=0.0, pd=V * I, qd=0.0)),
        "voltage_source" => Dict{String,Any}("vs" => one(cr=Is, ci=0.0, ps=CR_VS * Is, qs=0.0)),
        "ground" => Dict{String,Any}("src" => earth(Is), "load" => earth(-I)))
    return net, result
end

function cr_balance(net, result; solution...)
    cfg = load_config()
    foreach(((k, v),) -> cfg["solution"][string(k)] = v, solution)
    report = profile_solution(net, result; config=cfg)
    summary = report.results[:solution]["equation_residuals"]["nodal_balance"]
    return report.results[:verdict]["status"], summary, report
end

@testset "current residuals at a very low impedance" begin
    open_row = "voltages_do_not_resolve_current"

    @testset "a wrong current does not pass" begin
        @test cr_balance(cr_case()...)[1] == "checks_passed"
        # Below 0.2 A passes, above 2,000 A fails, and between them the row is open.
        @test cr_balance(cr_case(; extra=0.19)...)[1] == "checks_passed"
        # The result states no loss totals, so the aggregate power balance does not help.
        for extra in (0.21, 3.0, 1900.0)
            status, summary, report = cr_balance(cr_case(; extra)...)
            @test status == "indeterminate"
            @test summary["status"] == "passed" && summary["n_unassessed"] == 1
            @test summary["unassessed_by_reason"] == Dict(open_row => 1)
            row = only(summary["worst_unresolved"])
            @test (row["bus"], row["terminal"], row["failed"]) == ("src", "1", false)
            @test any(f -> f.code == "W.SOL.CHECK_UNASSESSED" && f.detail["reason"] == open_row, report.findings)
            @test !any(f -> f.code == "E.SOL.KCL_RESIDUAL", report.findings)
        end
        status, summary, report = cr_balance(cr_case(; extra=2100.0)...)
        @test status == "failed" && summary["n_failed"] == 1
        @test any(f -> f.code == "E.SOL.KCL_RESIDUAL", report.findings)
    end

    @testset "a reported line current is judged in the same way" begin
        net, result = cr_case()
        result["line"]["l1"]["1"]["cr_fr"] = 1.03 * CR_I
        status, _, report = cr_balance(net, result)
        lines = report.results[:solution]["equation_residuals"]["line_currents"]
        @test status == "indeterminate" && lines["unassessed_by_reason"] == Dict(open_row => 1)
        # At 0.1 Ω the voltages resolve the current: 1e-6 · 2e4 A = 0.02 A, and 3 A fails.
        net, result = cr_case(; R=0.1)
        @test cr_balance(net, result)[1] == "checks_passed"
        result["line"]["l1"]["1"]["cr_fr"] = 1.03 * CR_I
        status, _, report = cr_balance(net, result)
        @test status == "failed"
        @test any(f -> f.code == "E.SOL.BRANCH_CURRENT_RESIDUAL", report.findings)
    end

    @testset "an unloaded conductor has the absolute resolution" begin
        @test cr_balance(cr_case(; I=0.0)...)[1] == "checks_passed"
        @test cr_balance(cr_case(; I=0.0, extra=0.9e-3)...)[1] == "checks_passed"
        @test cr_balance(cr_case(; I=0.0, extra=1.1e-3)...)[1] == "indeterminate"
    end

    @testset "the settings move the boundary" begin
        wrong = cr_case(; extra=0.9)
        @test cr_balance(wrong...; current_resolution_rtol=1e-2)[1] == "checks_passed"     # 2 A
        @test cr_balance(wrong...; current_resolution_A=1.0)[1] == "checks_passed"
        @test cr_balance(wrong...; kcl_abs=1.0)[1] == "checks_passed"
        # Trusted voltages: 1e-10 · 2e9 A = 0.2 A is then the failure limit.
        @test cr_balance(wrong...; kcl_rtol=1e-10)[2]["status"] == "failed"
        @test cr_balance(wrong...; current_residual_max_A=0.5)[2]["status"] == "failed"
    end

    @testset "the table-based check agrees" begin
        for extra in (0.0, 0.19, 0.21, 2100.0)
            net, result = cr_case(; extra)
            checks = ns_test_agreement(net, NSB.NetworkTables(net), result)
            @test NSB.check_status(checks.nodal_balance) ===
                  (extra < 0.2 ? :passed : extra < 2000 ? :indeterminate : :failed)
        end
    end
end

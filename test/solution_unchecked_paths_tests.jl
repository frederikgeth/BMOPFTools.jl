# Nothing unchecked reads as passed: the solver's own status, limits that are
# not usable numbers, reported values that no circuit equation reads, records
# that are not in the case, malformed values, and checks switched off by
# configuration. No solver is used. The base case and its closed-form operating
# point are `sr_net` and `sr_result` of `solution_residual_tests.jl`; what a
# test adds to them is in closed form too, so every unmodified result is a true
# circuit solution.

using JSON3
using JSONSchema

const SUP_CAP_V = 1000.0     # V, rating voltage of the capacitor, equal to the source voltage
const SUP_CAP_Q = 1000.0     # var

# A capacitor at the source bus draws jQ/V_s, which the source supplies: its
# reactive power is −Q, and the earth current of the bus does not change.
function _sup_add_capacitor!(net, result)
    i = SUP_CAP_Q / SUP_CAP_V
    net["capacitor"] = Dict{String,Any}("c" => Dict{String,Any}("bus" => "src", "terminal_map" => ["1", "n"],
        "configuration" => "SINGLE_PHASE", "q_rated" => [SUP_CAP_Q], "v_nom" => SUP_CAP_V))
    current(x) = Dict{String,Any}("cr" => 0.0, "ci" => x, "cm" => abs(x))
    result["capacitor"] = Dict{String,Any}("c" => Dict{String,Any}("q" => SUP_CAP_Q,
        "terminals" => Dict{String,Any}("1" => current(i), "n" => current(-i))))
    source = result["voltage_source"]["vs"]["1"]
    merge!(source, Dict{String,Any}("ci" => i, "cm" => hypot(source["cr"], i), "qs" => -SUP_CAP_Q))
end

# The derived values of the line, which has no shunt: no current into earth, a
# loss of R I², and |V||I| summed over its two ends.
function _sup_add_line_values!(net, result)
    V = sr_root(); I = SR_P / V
    merge!(result["line"]["l1"], Dict{String,Any}(
        "ground" => Dict{String,Any}("cg_r" => 0.0, "cg_i" => 0.0, "cgm" => 0.0),
        "loss" => Dict{String,Any}("p_loss" => SR_R * I^2, "q_loss" => 0.0, "s_through" => (SR_VS + V) * I)))
end

# A generator that produces nothing, and a DC bus nothing connects to.
function _sup_add_generator!(net, result)
    net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "load", "terminal_map" => ["1", "n"],
        "configuration" => "SINGLE_PHASE", "p_min" => [0.0], "p_max" => [1.0], "q_min" => [0.0], "q_max" => [0.0]))
    result["generator"] = Dict{String,Any}("g" => Dict{String,Any}("1" => Dict{String,Any}(
        "crg" => 0.0, "cig" => 0.0, "pg" => 0.0, "qg" => 0.0)))
end
function _sup_add_dc_bus!(net, result)
    net["dc_bus"] = Dict{String,Any}("d" => Dict{String,Any}("terminal_names" => ["p"],
        "v_dc_min" => [0.0], "v_dc_max" => [800.0]))
    result["dc_bus"] = Dict{String,Any}("d" => Dict{String,Any}("p" => Dict{String,Any}("v_dc" => 700.0)))
end

# A bus that nothing connects to, whose neutral floats at a stated voltage.
const SUP_NEUTRAL_V = 5.0     # V
function _sup_add_floating_bus!(net, result)
    net["bus"]["iso"] = Dict{String,Any}("terminal_names" => ["1", "n"], "neutral_terminal" => "n",
        "vn_max" => 2 * SUP_NEUTRAL_V)
    phasor(v) = Dict{String,Any}("vr" => v, "vi" => 0.0, "vm" => v, "va" => 0.0)
    result["bus"]["iso"] = Dict{String,Any}("1" => phasor(SR_VS), "n" => phasor(SUP_NEUTRAL_V))
end

function _sup_case(changes...)
    net = sr_net(); result = sr_result(net)
    delete!(result, "provenance")      # the case it names changes
    foreach(change! -> change!(net, result), changes)
    return net, result
end
_sup_verdict(report) = report.results[:verdict]["feasibility"]["status"]
_sup_findings(report, code) = filter(f -> f.code == code, report.findings)

# One value of a result or a case, replaced along `path`.
_sup_set(target::Symbol, value, path...) = (net, result) -> begin
    record = target === :net ? net : result
    foldl(getindex, path[1:end-1]; init=record)[path[end]] = value
end

@testset "Unchecked paths to checks_passed (#958)" begin
    @testset "valid results still pass" begin
        for changes in ((), (_sup_add_capacitor!,), (_sup_add_line_values!,), (_sup_add_generator!,),
                        (_sup_add_dc_bus!,), (_sup_add_capacitor!, _sup_add_line_values!, _sup_add_generator!))
            report = profile_solution(_sup_case(changes...)...)
            @test _sup_verdict(report) == "checks_passed"
            @test isempty(errors(report))
        end
        # The derived rows are there: two capacitor currents and one earth current.
        report = profile_solution(_sup_case(_sup_add_capacitor!, _sup_add_line_values!)...)
        @test sr_check(report, "derived_currents")["rows_assessed"] == 3
        # A result that does not supply them has no such row.
        report = profile_solution(_sup_case()...)
        @test sr_check(report, "derived_currents")["applicability"] == "not_applicable"
    end

    @testset "solver status" begin
        class = BMOPFTools._solver_status_class
        not_a_solution = ("INFEASIBLE", "LOCALLY_INFEASIBLE", "ALMOST_INFEASIBLE", "INFEASIBLE_OR_UNBOUNDED",
            "DUAL_INFEASIBLE", "ALMOST_DUAL_INFEASIBLE", "OPTIMIZE_NOT_CALLED", "NUMERICAL_ERROR",
            "INVALID_MODEL", "INVALID_OPTION", "OTHER_ERROR", "NORM_LIMIT")
        stopped = ("ITERATION_LIMIT", "TIME_LIMIT", "NODE_LIMIT", "SOLUTION_LIMIT", "MEMORY_LIMIT",
            "OBJECTIVE_LIMIT", "OTHER_LIMIT", "SLOW_PROGRESS", "INTERRUPTED")
        solved = ("OPTIMAL", "LOCALLY_SOLVED", "ALMOST_OPTIMAL", "ALMOST_LOCALLY_SOLVED")
        @test all(s -> class(s) === :solution, solved)
        @test all(s -> class(s) === :not_a_solution, not_a_solution)
        @test all(s -> class(s) === :stopped_early, stopped)
        @test class(nothing) === class("UNKNOWN") === :not_reported
        @test class("CONVERGED") === :unrecognized

        function status_case(; kw...)
            net, result = _sup_case()
            for (key, value) in kw
                value === nothing ? delete!(result, string(key)) : (result[string(key)] = value)
            end
            return profile_solution(net, result)
        end
        capped(report) = begin
            f = only(_sup_findings(report, "W.SOL.STATUS_NOT_A_SOLUTION"))
            record = sr_check(report, "solver_status")
            f.severity == WARNING && record["outcome"] == "indeterminate" &&
                record["finding_codes"] == [f.code] && _sup_verdict(report) == "indeterminate"
        end
        open_(report) = isempty(_sup_findings(report, "W.SOL.STATUS_NOT_A_SOLUTION")) &&
            _sup_verdict(report) == "checks_passed"
        for status in not_a_solution
            @test capped(status_case(termination_status=status))
        end
        for status in (stopped..., "CONVERGED")
            @test open_(status_case(termination_status=status))        # an acceptable point was kept
            @test capped(status_case(termination_status=status, primal_status="INFEASIBLE_POINT"))
        end
        for status in solved
            @test open_(status_case(termination_status=status))
            @test open_(status_case(termination_status=status, primal_status=nothing))
            @test capped(status_case(termination_status=status, primal_status="INFEASIBLE_POINT"))
        end
        # The finding names what the result says.
        f = only(_sup_findings(status_case(termination_status="LOCALLY_INFEASIBLE"), "W.SOL.STATUS_NOT_A_SOLUTION"))
        @test f.detail["termination_status"] == "LOCALLY_INFEASIBLE"
        @test f.detail["status_class"] == "not_a_solution"
        # An absent status is recorded, not held against the values.
        for (termination, primal) in ((nothing, nothing), ("UNKNOWN", nothing), (nothing, "FEASIBLE_POINT"))
            report = status_case(termination_status=termination, primal_status=primal)
            @test open_(report)
            @test report.results[:solution]["termination_status"] == "UNKNOWN"
        end
        # The status list of the solve guidance and this one agree.
        @test all(s -> class(s) === :not_a_solution,
                  (BMOPFTools._SOLVE_UNBOUNDED_STATUSES..., BMOPFTools._SOLVE_INFEASIBLE_STATUSES...))
        # Spelling does not hide a status.
        for status in ("locally_infeasible", " LOCALLY_INFEASIBLE ", :Locally_Infeasible)
            @test capped(status_case(termination_status=status))
        end
        @test capped(status_case(primal_status="infeasible_point"))
        @test open_(status_case(termination_status=" locally_solved", primal_status="feasible_point"))
        # A statement of another type is malformed, not ignored.
        for (key, value) in ((:termination_status, ["LOCALLY_INFEASIBLE"]), (:termination_status, 123),
                (:termination_status, " "), (:primal_status, true), (:feasible, "false"), (:feasible, 0),
                (:result_count, "0"), (:result_count, NaN), (:result_count, true))
            report = status_case(; key => value)
            @test _sup_verdict(report) == "indeterminate"
            f = only(_sup_findings(report, "W.SOL.CHECK_UNASSESSED"))
            @test f.detail["reason"] == "malformed_result_value"
            @test f.detail["checks"]["result_consistency"]["rows"] == [string(key)]
        end
        @test capped(status_case(feasible=false))
        @test capped(status_case(result_count=0))
        # A failed check stays failed.
        net, result = _sup_case()
        result["termination_status"] = "LOCALLY_INFEASIBLE"
        merge!(result["bus"]["load"]["1"], Dict{String,Any}("vr" => 1.0, "vm" => 1.0))
        @test _sup_verdict(profile_solution(net, result)) == "failed"
    end

    @testset "limits that are not usable numbers" begin
        # (what builds the element, collection, id, field, value that means no limit)
        none(net, result) = nothing
        limits = ((none, "bus", "load", "v_max", Inf), (none, "bus", "load", "v_min", -Inf),
            (none, "bus", "load", "vpn_max", Inf),
            (_sup_add_floating_bus!, "bus", "iso", "vn_max", Inf),
            (none, "line", "l1", "i_max", Inf), (none, "line", "l1", "s_max", Inf),
            (none, "linecode", "lc", "i_max", Inf), (none, "linecode", "lc", "s_max", Inf),
            (_sup_add_generator!, "generator", "g", "p_max", Inf),
            (_sup_add_generator!, "generator", "g", "p_min", -Inf),
            (_sup_add_generator!, "generator", "g", "q_max", Inf),
            (_sup_add_generator!, "generator", "g", "s_max", Inf),
            (_sup_add_generator!, "generator", "g", "i_max", Inf),
            (_sup_add_dc_bus!, "dc_bus", "d", "v_dc_max", Inf), (_sup_add_dc_bus!, "dc_bus", "d", "v_dc_min", -Inf))
        for (add!, collection, id, field, unlimited) in limits
            check(value) = profile_solution(_sup_case(add!, _sup_set(:net, value, collection, id, field))...)
            @testset "$collection $field" begin
                @test _sup_verdict(check([unlimited])) == "checks_passed"
                for bad in ([NaN], [-unlimited], Any["400"], Any[true])
                    report = check(bad)
                    @test _sup_verdict(report) == "indeterminate"
                    f = only(_sup_findings(report, "W.SOL.CHECK_UNASSESSED"))
                    @test f.detail["reason"] == "unusable_limit"
                    @test occursin("$field[1]", first(f.detail["checks"]["declared_bounds_and_ratings"]["rows"]))
                end
            end
        end
        # A linecode limit that the line overrides, or that no line uses, limits nothing.
        report = profile_solution(_sup_case(_sup_set(:net, [NaN], "linecode", "lc", "i_max"),
                                            _sup_set(:net, [1e6], "line", "l1", "i_max"))...)
        @test _sup_verdict(report) == "checks_passed"
        # The usable entries of a limit are still compared.
        report = profile_solution(_sup_case(_sup_set(:net, NaN, "bus", "load", "v_max"),
                                            _sup_set(:net, [1.0], "line", "l1", "i_max"))...)
        @test _sup_verdict(report) == "failed"
        @test "E.SOL.THERMAL_VIOLATION" in sr_codes(report)
        # The neutral voltage against its limit.
        for (limit, verdict, code) in ((2SUP_NEUTRAL_V, "checks_passed", nothing), (0.5SUP_NEUTRAL_V, "failed", "E.SOL.VOLT_VIOLATION"),
                                       (SUP_NEUTRAL_V, "checks_passed", "I.SOL.VOLT_ACTIVE"))
            report = profile_solution(_sup_case(_sup_add_floating_bus!, _sup_set(:net, limit, "bus", "iso", "vn_max"))...)
            @test _sup_verdict(report) == verdict
            details = [f.detail for f in report.findings if f.code == code]
            @test length(details) == (code === nothing ? 0 : 1)
            @test all(d -> d["flavour"] == "vn" && d["bound_max"] == limit && d["vm"] == SUP_NEUTRAL_V, details)
        end
        # A setpoint of the source is the reference of another check.
        for field in ("v_magnitude", "v_angle")
            report = profile_solution(_sup_case(_sup_set(:net, [NaN], "voltage_source", "vs", field))...)
            @test "incomplete_source_setpoint" in
                  [f.detail["reason"] for f in _sup_findings(report, "W.SOL.CHECK_UNASSESSED")]
            @test _sup_verdict(report) == "indeterminate"
        end
    end

    @testset "reported values that no circuit equation reads" begin
        terminal(t) = ("capacitor", "c", "terminals", t)
        wrong = (
            # what is reported, the wrong value, the check that fails, its code
            (_sup_add_capacitor!, 1e6, (terminal("1")..., "cr"), "result_consistency", "E.SOL.CURRENT_MAGNITUDE_INCONSISTENT"),
            (_sup_add_capacitor!, Dict{String,Any}("cr" => 1e6, "ci" => 0.0), terminal("1"),
             "derived_currents", "E.SOL.BRANCH_CURRENT_RESIDUAL"),
            (_sup_add_capacitor!, Dict{String,Any}("cm" => 1e6), terminal("n"),
             "derived_currents", "E.SOL.BRANCH_CURRENT_RESIDUAL"),
            (_sup_add_line_values!, Dict{String,Any}("cg_r" => 1e6, "cg_i" => 0.0), ("line", "l1", "ground"),
             "derived_currents", "E.SOL.BRANCH_CURRENT_RESIDUAL"),
            (_sup_add_line_values!, Dict{String,Any}("cg_r" => 0.0, "cg_i" => 0.0, "cgm" => 1e6),
             ("line", "l1", "ground"), "result_consistency", "E.SOL.CURRENT_MAGNITUDE_INCONSISTENT"),
            (_sup_add_line_values!, 1e9, ("line", "l1", "loss", "p_loss"), "device_power", "E.SOL.DEVICE_POWER_RESIDUAL"),
            (_sup_add_line_values!, 1e9, ("line", "l1", "loss", "q_loss"), "device_power", "E.SOL.DEVICE_POWER_RESIDUAL"),
            (_sup_add_line_values!, 1e9, ("line", "l1", "loss", "s_through"), "device_power", "E.SOL.DEVICE_POWER_RESIDUAL"),
            ((_, _) -> nothing, 1.0, ("bus", "load", "1", "va"), "result_consistency", "E.SOL.PHASOR_INCONSISTENT"),
            ((_, result) -> (result["slack_injections"] = Dict{String,Any}("load" => Dict{String,Any}("1" =>
                 Dict{String,Any}("cs_r" => 0.0, "cs_i" => 0.0)))),
             Dict{String,Any}("cs_r" => 1e6, "cs_i" => 0.0), ("slack_injections", "load", "1"),
             "terminal_kcl", "E.SOL.KCL_RESIDUAL"),
            ((_, result) -> (result["slack_injections"] = Dict{String,Any}("load" => Dict{String,Any}("1" =>
                 Dict{String,Any}("cs_r" => 0.0, "cs_i" => 0.0, "cs_mag" => 0.0)))),
             1e6, ("slack_injections", "load", "1", "cs_mag"),
             "result_consistency", "E.SOL.CURRENT_MAGNITUDE_INCONSISTENT"),
        )
        for (add!, value, path, check, code) in wrong
            @test _sup_verdict(profile_solution(_sup_case(add!)...)) == "checks_passed"
            report = profile_solution(_sup_case(add!, _sup_set(:result, value, path...))...)
            @test _sup_verdict(report) == "failed"
            @test sr_check(report, check)["outcome"] == "failed"
            @test code in sr_check(report, check)["finding_codes"]
        end
        # The boundary: the tolerance of a current, on either side of it.
        current = SUP_CAP_Q / SUP_CAP_V
        row = first(filter(r -> occursin("terminal '1'", r["location"]),
            sr_residuals(profile_solution(_sup_case(_sup_add_capacitor!)...), "derived_currents")["worst"]))
        for (factor, verdict) in ((0.5, "checks_passed"), (2.0, "failed"))
            stated = Dict{String,Any}("cr" => 0.0, "ci" => current + factor * row["tolerance"])
            @test _sup_verdict(profile_solution(_sup_case(_sup_add_capacitor!,
                _sup_set(:result, stated, terminal("1")...))...)) == verdict
        end
        # A loss is held to the voltage error it can hide, not to the tolerance
        # of the large admittance-voltage products behind the currents. The bound
        # for this resistive line, in closed form: each end contributes
        # |V|(|I| + |I|) to first order times a relative voltage error of rtol.
        V = sr_root(); I = SR_P / V
        rtol = BMOPFTools._solution_tolerances()["device_power_rtol"]
        limit = 1e-3 + rtol * 2 * (SR_VS + V) * I
        loss = SR_R * I^2
        @test limit < 0.01 * loss                       # a 1 % error is caught
        for (stated, verdict) in ((loss + 0.5limit, "checks_passed"), (loss - 0.5limit, "checks_passed"),
                                  (loss + 1.5limit, "failed"), (loss - 1.5limit, "failed"), (1.01loss, "failed"))
            @test _sup_verdict(profile_solution(_sup_case(_sup_add_line_values!,
                _sup_set(:result, stated, "line", "l1", "loss", "p_loss"))...)) == verdict
        end
        # Seven significant digits are enough for every row to pass.
        rounded(x) = x isa AbstractDict ? Dict{String,Any}(k => rounded(v) for (k, v) in x) :
            x isa AbstractFloat ? round(x; sigdigits=7) : x
        net, result = _sup_case(_sup_add_line_values!)
        @test _sup_verdict(profile_solution(net, rounded(result))) == "checks_passed"
        # Half a current is not a statement that can be compared.
        report = profile_solution(_sup_case(_sup_add_capacitor!,
            _sup_set(:result, Dict{String,Any}("ci" => current), terminal("1")...))...)
        @test _sup_verdict(report) == "indeterminate"
        @test only(_sup_findings(report, "W.SOL.CHECK_UNASSESSED")).detail["reason"] == "unreadable_derived_value"
    end

    @testset "records that are not in the case" begin
        record() = Dict{String,Any}("vr" => 1.0, "vi" => 0.0)
        extra = (("line", "ghost") => Dict{String,Any}("1" => Dict{String,Any}("cr_fr" => 1.0, "ci_fr" => 0.0)),
            ("bus", "ghost") => Dict{String,Any}("1" => record()),
            ("bus", "load", "7") => record(),
            ("line", "l1", "7") => Dict{String,Any}("cr_fr" => 1.0, "ci_fr" => 0.0),
            ("load", "ld", "7") => Dict{String,Any}("pd" => 1.0, "qd" => 0.0),
            ("ground", "load", "1") => Dict{String,Any}("cg_r" => 0.0, "cg_i" => 0.0),
            ("switch",) => Dict{String,Any}("s9" => Dict{String,Any}("1" => Dict{String,Any}("cr" => 0.0, "ci" => 0.0))),
            ("battery",) => Dict{String,Any}("b1" => Dict{String,Any}("p" => 1.0)))
        for (path, value) in extra
            report = profile_solution(_sup_case(_sup_set(:result, value, path...))...)
            @test _sup_verdict(report) == "indeterminate"
            f = only(_sup_findings(report, "W.SOL.RECORD_NOT_IN_CASE"))
            @test f.severity == WARNING && f.detail["n_records"] == 1
            @test startswith(only(f.detail["records"]), join(path, "."))
            @test f.code in sr_check(report, "result_consistency")["finding_codes"]
        end
        # Annotations are not records, and an empty block claims nothing.
        for value in (Dict{String,Any}(), Dict{String,Any}("note" => 1.0), "text", 3.0, nothing)
            report = profile_solution(_sup_case(_sup_set(:result, value, "battery"))...)
            @test _sup_verdict(report) == "checks_passed"
        end
        report = profile_solution(_sup_case(_sup_set(:result,
            Dict{String,Any}("b1" => Dict{String,Any}("p" => 1.0)), "extras"))...)
        @test _sup_verdict(report) == "checks_passed"
    end

    @testset "malformed values" begin
        reason_of(report) = Set(f.detail["reason"] for f in _sup_findings(report, "W.SOL.CHECK_UNASSESSED"))
        for value in ("900", true, Any[], Dict{String,Any}("x" => 1), :a),
            path in (("bus", "load", "1", "vr"), ("voltage_source", "vs", "1", "ps"), ("line", "l1", "1", "cm_fr"),
                     ("load", "ld", "1", "pd"), ("losses", "p_loss"))
            report = profile_solution(_sup_case(_sup_set(:net, [2000.0], "bus", "load", "v_max"),
                                                _sup_set(:result, value, path...))...)
            @test _sup_verdict(report) == "indeterminate"
            @test "malformed_result_value" in reason_of(report)
        end
        # A missing component is missing evidence, not a malformed one.
        for value in (nothing, missing), path in (("bus", "load", "1", "vr"), ("load", "ld", "1", "pd"))
            report = profile_solution(_sup_case(_sup_set(:result, value, path...))...)
            @test _sup_verdict(report) == "indeterminate"
            @test !("malformed_result_value" in reason_of(report))
        end
        # Records and collections that are not dictionaries, in the result and in the case.
        for value in (7, "x", Any[1]), path in (("bus",), ("line",), ("line", "l1"), ("load", "ld", "1"))
            report = profile_solution(_sup_case(_sup_set(:result, value, path...))...)
            @test _sup_verdict(report) == "indeterminate"
            @test "malformed_result_value" in reason_of(report)
        end
        for value in (7, "x", Any[1]), path in (("line",), ("line", "l1"), ("load",), ("load", "ld"),
                ("bus", "load"), ("voltage_source",), ("line", "l1", "bus_to"), ("line", "l1", "terminal_map_from"))
            value == "x" && path[end] == "bus_to" && continue      # a name, although of no bus
            net, result = _sup_case(_sup_set(:net, value, path...))
            report = profile_solution(net, result)
            @test _sup_verdict(report) == "indeterminate"
            @test "unreadable_case_record" in reason_of(report)
            # The current law is not blamed for a record that could not be read.
            @test !("E.SOL.KCL_RESIDUAL" in sr_codes(report))
        end
        # No result meets an infinite setpoint, whereas one that is not a number
        # cannot be compared with anything.
        for (value, verdict) in ((Inf, "failed"), (-Inf, "failed"), (NaN, "indeterminate"), ("5e3", "indeterminate")),
            field in ("p_nom", "q_nom")
            report = profile_solution(_sup_case(_sup_set(:net, Any[value], "load", "ld", field))...)
            @test _sup_verdict(report) == verdict
            @test ("E.SOL.LOAD_RESIDUAL" in sr_codes(report)) == (verdict == "failed")
        end
        # The nominal voltage of the source is inferred from the loads and the
        # set-point (#970); neither has to be readable for the profile to finish.
        for (value, path) in ((Any["x"], ("voltage_source", "vs", "v_magnitude")),
                              (Any[nothing], ("voltage_source", "vs", "v_magnitude")),
                              (7, ("load", "ld", "terminal_map")))
            report = profile_solution(_sup_case(_sup_set(:net, value, path...))...)
            @test _sup_verdict(report) == "indeterminate"
            @test report.results[:voltage_zones]["n_zones"] >= 1
        end
        # What the readers do not foresee: the checks are open, with the error.
        net, result = _sup_case(_sup_set(:net, Any["x"], "bus", "load", "vuf_max"))
        report = profile_solution(net, result)
        @test _sup_verdict(report) == "indeterminate"
        # The caller's dictionaries are not changed.
        net, result = _sup_case(_sup_set(:net, [NaN], "bus", "load", "v_max"),
                                _sup_set(:result, "900", "bus", "load", "1", "vm"))
        profile_solution(net, result)
        @test isnan(only(net["bus"]["load"]["v_max"])) && result["bus"]["load"]["1"]["vm"] == "900"
    end

    @testset "the summary counts disabled checks" begin
        config = deepcopy(BMOPFTools._DEFAULT_CONFIG)
        config["solution"]["equation_residuals"] = false
        verdict = profile_solution(_sup_case()...; config).results[:verdict]
        n = count(c -> c["applicability"] == "disabled", verdict["checks"])
        @test n == length(BMOPFTools._SOL_EQUATION_CHECKS)
        @test occursin("all assessed checks pass ($n checks disabled)", verdict["summary"])
        @test !occursin("disabled", profile_solution(_sup_case()...).results[:verdict]["summary"])
    end

    @testset "serialization" begin
        schema = JSONSchema.Schema(JSON3.read(read(joinpath(@__DIR__, "..", "schemas",
            "execution-response.schema.json"), String), Dict{String,Any}))
        cases = (
            ("W.SOL.STATUS_NOT_A_SOLUTION", _sup_case(_sup_set(:result, "LOCALLY_INFEASIBLE", "termination_status"))),
            ("W.SOL.CHECK_UNASSESSED", _sup_case(_sup_set(:net, [NaN], "bus", "load", "v_max"))),
            ("W.SOL.CHECK_UNASSESSED", _sup_case(_sup_set(:result, "900", "bus", "load", "1", "vr"))),
            ("W.SOL.RECORD_NOT_IN_CASE", _sup_case(_sup_set(:result,
                Dict{String,Any}("1" => Dict{String,Any}("vr" => 1.0, "vi" => 0.0)), "bus", "ghost"))),
            ("E.SOL.BRANCH_CURRENT_RESIDUAL", _sup_case(_sup_add_capacitor!, _sup_set(:result,
                Dict{String,Any}("cr" => 1e6, "ci" => 0.0), "capacitor", "c", "terminals", "1"))))
        for (code, (net, result)) in cases
            report = profile_solution(net, result)
            body = JSON3.read(JSON3.write(execute_solution_verification(net, result)), Dict{String,Any})
            @test JSONSchema.validate(schema, body) === nothing
            @test body["result"]["results"]["verdict"]["status"] == _sup_verdict(report) != "checks_passed"
            details(findings) = [JSON3.read(JSON3.write(f), Dict{String,Any}) for f in findings]
            @test details(f["detail"] for f in body["result"]["findings"] if f["code"] == code) ==
                  details(f.detail for f in _sup_findings(report, code)) != []
            @test occursin(code, sprint(io -> render_solution(report, io)))
        end
    end
end

# Bus voltage limits at a grounded terminal (issue #990). The OPF, the feasibility
# OPF, the validation and the solution check must skip the same limits: those on a
# quantity that the grounding alone fixes. Expected voltages come from the grounding
# (0 V) or from the same limit stated through another field, whose rows are separate.

@testset "Limits at a grounded terminal" begin
    # Source phase 1 feeds terminal `fed` of bus b over 1 Ω. A cheap generator between
    # `fed` and the grounded terminal `earthed` exports until a limit stops it. `fed`
    # solves near 1095 V without one: V = 1000 + R·I with 100 kW at V.
    function feeder(; fed="1", earthed=["2"], limits...)
        bus = Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
                               "perfectly_grounded_terminals" => earthed)
        for (field, value) in limits
            bus[string(field)] = value
        end
        Dict{String,Any}(
            "bus" => Dict{String,Any}("b" => bus, "src" => Dict{String,Any}(
                "terminal_names" => ["1", "n"], "perfectly_grounded_terminals" => ["n"])),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
                "terminal_map" => ["1"], "v_magnitude" => [1000.0], "v_angle" => [0.0], "cost" => [1.0])),
            "linecode" => Dict{String,Any}("lc" => Dict{String,Any}("R_series_1_1" => 1.0)),
            "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src", "bus_to" => "b",
                "terminal_map_from" => ["1"], "terminal_map_to" => [fed], "linecode" => "lc", "length" => 1.0)),
            "generator" => Dict{String,Any}("g" => Dict{String,Any}("bus" => "b",
                "terminal_map" => [fed, first(earthed)], "configuration" => "SINGLE_PHASE",
                "p_min" => [0.0], "p_max" => [1.0e5], "q_min" => [0.0], "q_max" => [0.0], "cost" => [0.0])))
    end
    modes = [(solve, per_unit) for solve in (solve_opf, solve_feasibility_opf) for per_unit in (true, false)]
    codes(findings) = Set(f.code for f in findings)
    domain(net) = (f = Finding[]; domain_rules_check(net, f); f)
    held_findings(net) = [f for f in domain(net) if f.code == "W.DOM.BUS_LIMIT_NOT_APPLICABLE" &&
                          f.detail["reason"] == "lower_limit_on_voltage_held_at_zero"]
    solved(r) = r["termination_status"] in SOLVED_STATUSES
    magnitude(r, t) = hypot(r["bus"]["b"][t]["vr"], r["bus"]["b"][t]["vi"])
    listed(report) = Set((x["bus"], get(x, "terminal", get(x, "pair", "")), x["fields"], x["reason"])
                         for x in report.results[:solution]["inapplicable_limits"])
    # Phases 2 and 3 and the neutral are grounded; only the entries on phase 1 and the
    # pairs with it can bind, and they are loose.
    all_grounded = ["2", "3", "n"]
    zero, no_angle = "voltage_held_at_zero", "angle_of_zero_voltage"

    @testset "$name: skipped by the solve, not applicable in the check" for (name, limits, entries) in (
            ("v_min", (; v_min=[900.0, 900.0, 900.0]),
                [("b", "2", ["v_min"], zero), ("b", "3", ["v_min"], zero)]),
            ("v_max", (; v_max=[1200.0, 1200.0, 1200.0]),
                [("b", "2", ["v_max"], zero), ("b", "3", ["v_max"], zero)]),
            ("vpn", (; vpn_min=[900.0, 900.0, 900.0], vpn_max=[1200.0, 1200.0, 1200.0]),
                [("b", "2", ["vpn_min", "vpn_max"], zero), ("b", "3", ["vpn_min", "vpn_max"], zero)]),
            ("vpp", (; vpp_min=[900.0, 900.0, 900.0]), [("b", "2-3", ["vpp_min"], zero)]),
            ("vn_max", (; vn_max=0.0), [("b", "n", ["vn_max"], zero)]),
            ("va_diff", (; va_diff_min=0.1, va_diff_max=0.5),
                [("b", p, ["va_diff_min", "va_diff_max"], no_angle) for p in ("1-2", "1-3", "2-3")]),
            ("no limit", (; v_min=[900.0, nothing, -Inf], vpp_max=[1200.0, 1200.0, Inf]), []))
        net = feeder(; earthed=all_grounded, limits...)
        for (solve, per_unit) in modes
            result = solve(net; per_unit)
            @test solved(result)
            report = profile_solution(net, result)
            @test isempty(intersect(codes(report.findings), ("E.SOL.VOLT_VIOLATION", "E.SOL.ANGLE_VIOLATION",
                "W.SOL.CHECK_UNASSESSED", "W.SOL.LIMIT_UNASSESSED")))
            @test report.results[:verdict]["status"] == "checks_passed"
            @test listed(report) == Set(entries)
            @test length(report.results[:solution]["inapplicable_limits"]) == length(entries)
        end
    end

    @testset "$name: a limit with one grounded end is enforced" for (name, fed, earthed, pair, single) in (
            ("vpp", "1", ["2", "3", "n"], (; vpp_max=[1050.0, Inf, Inf]), (; v_max=[1050.0, Inf, Inf])),
            ("vpn", "n", ["1", "2", "3"], (; vpn_max=[1050.0, Inf, Inf]), (; vn_max=1050.0)))
        free = feeder(; fed, earthed)
        net = feeder(; fed, earthed, pair...)
        reference = feeder(; fed, earthed, single...)
        for per_unit in (true, false)
            unlimited = solve_opf(free; per_unit)
            @test magnitude(unlimited, fed) > 1080
            result = solve_opf(net; per_unit)
            expected = solve_opf(reference; per_unit)
            @test solved(result) && solved(expected)
            @test magnitude(result, fed) ≈ 1050 rtol = RTOL_BASE_INVARIANCE_AT_LIMIT
            @test result["objective"] ≈ expected["objective"] rtol = RTOL_BASE_INVARIANCE_AT_LIMIT
            report = profile_solution(net, result)
            @test report.results[:verdict]["status"] == "checks_passed"
            @test isempty(listed(report))
            # The check judges the limit on a point that ignores it.
            @test "E.SOL.VOLT_VIOLATION" in codes(profile_solution(net, unlimited).findings)
            @test magnitude(solve_feasibility_opf(net; per_unit), fed) <= 1050 * (1 + RTOL_BASE_INVARIANCE_AT_LIMIT)
        end
        @test isempty(held_findings(net))
    end

    @testset "a nonzero voltage on a grounded terminal still fails" begin
        net = feeder(; earthed=all_grounded, v_min=[900.0, 900.0, 900.0])
        result = solve_opf(net)
        merge!(result["bus"]["b"]["2"], Dict("vr" => 950.0, "vi" => 0.0, "vm" => 950.0))
        report = profile_solution(net, result)
        @test "E.SOL.REFERENCE_VIOLATION" in codes(report.findings)
        @test report.results[:verdict]["status"] == "failed"
    end

    @testset "validation Finding" begin
        # Positive: one Finding per bus, naming each terminal and limit.
        net = feeder(; earthed=all_grounded, v_min=[900.0, 900.0, 0.0], vpn_min=[900.0, 0.0, 800.0],
                     vpp_min=[900.0, 900.0, 700.0])
        f = only(held_findings(net))
        @test f.severity == BMOPFTools.WARNING && f.component_id == "b"
        @test f.detail["fields"] == ["v_min", "vpn_min", "vpp_min"]
        @test [(x["field"], x["terminals"], x["limit"]) for x in f.detail["entries"]] ==
            [("v_min", ["2"], 900.0), ("vpn_min", ["3", "n"], 800.0), ("vpp_min", ["2", "3"], 700.0)]
        @test JSON3.read(JSON3.write(f.detail), Dict{String,Any})["entries"] == f.detail["entries"]
        # Boundary: the smallest positive limit is reported, zero is not.
        @test length(held_findings(feeder(; v_min=[0.0, nextfloat(0.0), 0.0]))) == 1
        @test isempty(held_findings(feeder(; v_min=[900.0, 0.0, 900.0])))
        # Negative: limits that hold trivially, mean "no limit", or have a free end.
        for limits in ((; v_max=[1.0, 1.0, 1.0]), (; v_min=[900.0, nothing, -Inf]), (; vn_max=1.0),
                       (; vpn_min=[900.0, 900.0, 900.0]), (; vpp_min=[900.0, 900.0, 900.0]))
            @test isempty(held_findings(feeder(; limits...)))
        end
        # An array of the wrong length has no terminal to name.
        @test isempty(held_findings(feeder(; v_min=fill(900.0, 4))))
    end

    @testset "one definition of grounded" begin
        # The neutral of a source bus is held at 0 V although no field lists it.
        net = feeder()
        delete!(net["bus"]["src"], "perfectly_grounded_terminals")
        net["bus"]["src"]["vn_max"] = 5.0
        @test BMOPFTools._grounded_terminal_reasons(net) ==
            Dict(("b", "2") => "perfectly_grounded_terminals", ("src", "n") => "source_bus_neutral")
        for (solve, per_unit) in modes
            report = profile_solution(net, solve(net; per_unit))
            @test listed(report) == Set([("src", "n", ["vn_max"], zero)])
        end
        # So is a phase-to-neutral voltage there when the phase is grounded too.
        two = feeder()
        two["bus"]["src"] = Dict{String,Any}("terminal_names" => ["1", "2", "n"],
            "perfectly_grounded_terminals" => ["2"], "vpn_min" => [900.0, 900.0])
        entry = only(only(held_findings(two)).detail["entries"])
        @test entry["terminals"] == ["2", "n"]
        @test entry["grounded_by"] == ["perfectly_grounded_terminals", "source_bus_neutral"]
    end

    @testset "other readers of the limits" begin
        net = feeder(; fed="n", earthed=["1", "2", "3"], v_min=[900.0, 0.0, 0.0], vpn_max=[1200.0, Inf, Inf])
        result = solve_opf(net)
        table = bus_voltage_table(net, result)
        row = only(i for i in eachindex(table.bus) if table.bus[i] == "b" && table.terminal[i] == "1")
        @test table.margin[row] ≈ 1200 - magnitude(result, "n") rtol = RTOL_IDENTITY
        # A grounded phase keeps its place in the arrays, so nothing is inapplicable.
        pair = feeder(; vpp_min=[900.0, 900.0, 0.0], vpn_min=[900.0, 0.0, 0.0])
        @test !("W.PROV.INAPPLICABLE_VOLTAGE_BOUNDS" in codes(analyze(pair).findings))
    end
end

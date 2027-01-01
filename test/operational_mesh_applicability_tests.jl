using Test, BMOPFTools, JSON3

@testset "transformer downstream-load applicability" begin
    fixture = joinpath(@__DIR__, "fixtures", "parallel_transformer_load.json")
    net = parse_bmopf(fixture)
    findings = Finding[]
    result = operational_analysis(net, findings)
    @test length(result["transformer_utilisation"]) == 2
    for u in result["transformer_utilisation"]
        @test u["estimate_status"] == "indeterminate"
        @test u["indeterminate_reason"] == "parallel_path"
        @test u["utilisation_pct"] === nothing
    end
    @test !any(f -> f.code == "W.OPS.XFMR_OVERLOADED", findings)

    bridge = deepcopy(net)
    delete!(bridge["transformer"]["single_phase"], "t2")
    bridge_findings = Finding[]
    bridge_result = operational_analysis(bridge, bridge_findings)
    @test only(bridge_result["transformer_utilisation"])["estimate_status"] == "radial_component"
    @test only(filter(f -> f.code == "W.OPS.XFMR_OVERLOADED", bridge_findings)).component_id == "t1"
    @test only(bridge_result["transformer_utilisation"])["comparison_basis"] == "nominal_demand_to_nameplate"
    @test only(filter(f -> f.code == "W.OPS.XFMR_OVERLOADED", bridge_findings)).detail["modeled_limit_compliance"] == "unassessed"

    bridge["load"]["load"]["p_nom"] = [90.0]
    boundary_findings = Finding[]
    operational_analysis(bridge, boundary_findings)
    @test !any(f -> f.code == "W.OPS.XFMR_OVERLOADED", boundary_findings)
    decoded = JSON3.read(JSON3.write(BMOPFTools._jsonable(result)))
    @test all(u -> u.estimate_status == "indeterminate" && u.utilisation_pct === nothing,
              decoded.transformer_utilisation)

    # The alternate transformer path can also make one LV endpoint appear
    # closer to a source by hop count. That is not evidence of reversed wiring.
    oriented_mesh = deepcopy(net)
    oriented_mesh["bus"]["mv1"] = Dict{String,Any}("terminal_names" => ["1", "n"])
    oriented_mesh["bus"]["mv2"] = Dict{String,Any}("terminal_names" => ["1", "n"])
    oriented_mesh["line"] = Dict{String,Any}(
        "m1" => Dict{String,Any}("bus_from" => "mv", "bus_to" => "mv1"),
        "m2" => Dict{String,Any}("bus_from" => "mv1", "bus_to" => "mv2"))
    oriented_mesh["transformer"]["single_phase"]["t2"]["bus_from"] = "mv2"
    orientation_findings = Finding[]
    domain_rules_check(oriented_mesh, orientation_findings)
    @test !any(f -> f.code in ("W.DOM.XFMR_REVERSED", "W.DOM.XFMR_STEP_UP") &&
                   f.component_id == "t2", orientation_findings)
end

# Which side of a transformer is downstream. The field names do not say: the
# answer has to be the same when `bus_from` and `bus_to` trade places.

_ds_bus() = Dict{String,Any}("terminal_names" => ["a", "n"])
_ds_line(a, b) = Dict{String,Any}("bus_from" => a, "bus_to" => b,
    "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"])
_ds_load(bus, p, q) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "n"],
    "configuration" => "SINGLE_PHASE", "p_nom" => [p], "q_nom" => [q])
_ds_source(bus) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a"],
    "v_magnitude" => [1000.0], "v_angle" => [0.0])

# src --line-- mv --t1-- lv --line-- end, with loads on both sides of t1.
function _ds_feeder()
    Dict{String,Any}(
        "bus" => Dict{String,Any}(b => _ds_bus() for b in ("src", "mv", "lv", "end")),
        "voltage_source" => Dict{String,Any}("s" => _ds_source("src")),
        "line" => Dict{String,Any}("l1" => _ds_line("src", "mv"), "l2" => _ds_line("lv", "end")),
        "load" => Dict{String,Any}("near" => _ds_load("mv", 9000.0, 3000.0),
            "a" => _ds_load("lv", 30.0, 40.0), "b" => _ds_load("end", 60.0, 0.0)),
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}(
            "t1" => Dict{String,Any}("bus_from" => "mv", "bus_to" => "lv",
                "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
                "v_nom_from" => 1000.0, "v_nom_to" => 230.0, "s_rating" => 100.0))))
end

function _ds_reverse!(net)
    t = net["transformer"]["single_phase"]["t1"]
    for name in ("bus", "terminal_map", "v_nom")
        t["$(name)_from"], t["$(name)_to"] = t["$(name)_to"], t["$(name)_from"]
    end
    net
end

function _ds_run(net)
    findings = Finding[]
    row = only(operational_analysis(net, findings)["transformer_utilisation"])
    row, filter(f -> f.code == "W.OPS.XFMR_OVERLOADED", findings)
end

function _ds_indeterminate(net, reason)
    row, warnings = _ds_run(net)
    @test row["estimate_status"] == "indeterminate"
    @test row["indeterminate_reason"] == reason
    @test row["s_load_va"] === nothing
    @test row["utilisation_pct"] === nothing
    @test row["downstream_generation_capacity_w"] === nothing
    @test isempty(row["downstream_sides"]) && isempty(row["downstream_buses"])
    @test isempty(warnings)
end

@testset "transformer downstream side comes from the network" begin
    # Beyond t1: |30 + 40j| + |60| = 50 + 60 = 110 VA on a 100 VA nameplate.
    @testset "same estimate in either orientation" begin
        for (net, side) in ((_ds_feeder(), "to"), (_ds_reverse!(_ds_feeder()), "from"))
            row, warnings = _ds_run(net)
            @test row["estimate_status"] == "radial_component"
            @test row["indeterminate_reason"] === nothing
            @test row["s_load_va"] ≈ 110.0 rtol=RTOL_IDENTITY
            @test row["utilisation_pct"] ≈ 110.0 rtol=RTOL_IDENTITY
            @test row["downstream_sides"] == [side]
            @test row["downstream_buses"] == ["lv"]
            @test row["source_kinds"] == ["voltage_source"]
            detail = only(warnings).detail
            @test detail["utilisation_pct"] ≈ 110.0 rtol=RTOL_IDENTITY
            @test detail["downstream_sides"] == [side]
            decoded = JSON3.read(JSON3.write(BMOPFTools._jsonable(row)))
            @test decoded.downstream_sides == [side]
            @test decoded.downstream_buses == ["lv"]
            @test decoded.estimate_status == "radial_component"
            @test decoded.indeterminate_reason === nothing
        end
    end

    @testset "generation step-up unit" begin
        # Only PV beyond t1: the 9.5 kVA load at mv is on the source side.
        for reverse in (false, true)
            net = _ds_feeder()
            delete!(net["load"], "a"); delete!(net["load"], "b")
            net["ibr"] = Dict{String,Any}(
                "pv" => Dict{String,Any}("bus" => "end", "p_max" => [250.0]),
                "sc" => Dict{String,Any}("bus" => "end", "prime_mover" => "STATCOM", "s_max" => [70.0]))
            net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "lv", "p_max" => [50.0]),
                "far" => Dict{String,Any}("bus" => "mv", "p_max" => [999.0]))
            reverse && _ds_reverse!(net)
            row, warnings = _ds_run(net)
            @test row["estimate_status"] == "radial_component"
            @test iszero(row["s_load_va"])   # sentinel: no load beyond t1
            # 250 W of PV and a 50 W generator; a STATCOM has no active power.
            @test row["downstream_generation_capacity_w"] ≈ 300.0 rtol=RTOL_IDENTITY
            @test isempty(warnings)
        end
    end

    @testset "local generation is not subtracted from demand" begin
        net = _ds_feeder()
        net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "lv", "p_max" => [90.0]))
        row, warnings = _ds_run(net)
        @test row["utilisation_pct"] ≈ 110.0 rtol=RTOL_IDENTITY
        @test only(warnings).detail["downstream_generation_capacity_w"] ≈ 90.0 rtol=RTOL_IDENTITY
    end

    @testset "supplying units orient a part without a voltage source" begin
        # The OPF accepts an island fed by a unit whose power can move. `pinned`
        # has equal lower and upper limits, so it does not supply. The solvers do
        # not model `grid_forming`, so the flag changes neither case (#885).
        free = Dict{String,Any}("bus" => "src", "p_max" => [500.0])
        pinned = Dict{String,Any}("bus" => "src", "p_min" => [500.0], "p_max" => [500.0],
            "q_min" => [0.0], "q_max" => [0.0])
        forming(unit) = merge(unit, Dict{String,Any}("grid_forming" => true))
        function island(family, unit)
            net = _ds_feeder(); empty!(net["voltage_source"])
            net[family] = Dict{String,Any}("u" => deepcopy(unit))
            net
        end
        for (family, unit) in (("generator", free), ("ibr", free), ("ibr", forming(free))),
                orient! in (identity, _ds_reverse!)
            row, warnings = _ds_run(orient!(island(family, unit)))
            @test row["utilisation_pct"] ≈ 110.0 rtol=RTOL_IDENTITY
            @test row["source_kinds"] == [family]
            @test row["downstream_buses"] == ["lv"]
            @test only(warnings).detail["source_kinds"] == [family]
        end
        for unit in (pinned, merge(free, Dict{String,Any}("p_min" => ["x"])))
            _ds_indeterminate(island("generator", unit), "no_source")
        end
        for unit in (pinned, forming(pinned))
            _ds_indeterminate(island("ibr", unit), "no_source")
        end
        # Supplying units on both sides: no side is known to be downstream.
        both = island("generator", free)
        both["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}("bus" => "end", "p_max" => [50.0]))
        _ds_indeterminate(both, "multiple_sources")
        # A voltage source elsewhere in the same part takes precedence over them.
        both["voltage_source"]["s"] = _ds_source("mv")
        row, _ = _ds_run(both)
        @test row["source_kinds"] == ["voltage_source"]
        @test row["utilisation_pct"] ≈ 110.0 rtol=RTOL_IDENTITY
        # A voltage source in another, disconnected part does not.
        apart = island("generator", free)
        apart["bus"]["far"] = _ds_bus(); apart["voltage_source"]["s"] = _ds_source("far")
        @test first(_ds_run(apart))["source_kinds"] == ["generator"]
    end

    @testset "assessment ledger counts estimates and reasons" begin
        function entry(net)
            ledger = BMOPFTools._assessment_coverage(
                Dict{Symbol,Any}(:operational => operational_analysis(net, Finding[])))
            only(filter(c -> c["check"] == "nominal_transformer_demand", ledger["checks"]))
        end
        # t1 is radial; t2 and t3 are parallel units to a further bus.
        net = _ds_feeder()
        net["bus"]["x"] = _ds_bus()
        units = net["transformer"]["single_phase"]
        for id in ("t2", "t3")
            units[id] = merge(units["t1"], Dict{String,Any}("bus_to" => "x"))
        end
        e = entry(net)
        @test e["n_entities"] == 3
        @test e["status_counts"]["assessed"] == 1
        @test e["status_counts"]["indeterminate"] == 2
        @test e["reason_counts"] == Dict("parallel_path" => 2)
        @test e["status"] == "indeterminate"
        @test entry(_ds_feeder())["status"] == "assessed"
        empty!(net["transformer"])
        @test entry(net)["status"] == "inapplicable"
    end

    @testset "indeterminate cases" begin
        for orient! in (identity, _ds_reverse!)
            mesh = _ds_feeder(); mesh["line"]["tie"] = _ds_line("src", "end")
            _ds_indeterminate(orient!(mesh), "parallel_path")
            tie = _ds_feeder(); tie["voltage_source"]["s2"] = _ds_source("end")
            _ds_indeterminate(orient!(tie), "multiple_sources")
            dead = _ds_feeder(); empty!(dead["voltage_source"])
            _ds_indeterminate(orient!(dead), "no_source")
            island = _ds_feeder(); delete!(island["line"], "l1")
            _ds_indeterminate(orient!(island), "no_source")
        end
        loop = _ds_feeder(); loop["transformer"]["single_phase"]["t1"]["bus_to"] = "mv"
        _ds_indeterminate(loop, "same_bus")
        # An open tie is not a path: the radial estimate stands.
        net = _ds_feeder()
        net["switch"] = Dict{String,Any}("tie" => merge(_ds_line("src", "end"),
            Dict{String,Any}("open_switch" => true)))
        @test first(_ds_run(net))["estimate_status"] == "radial_component"
    end

    @testset "n_winding: the source winding can be any winding" begin
        # Windings at mv, lv and x; 110 VA beyond lv and 25 VA at x.
        function three_winding(order)
            net = _ds_feeder()
            net["bus"]["x"] = _ds_bus()
            net["load"]["x"] = _ds_load("x", 15.0, 20.0)
            net["transformer"] = Dict{String,Any}("n_winding" => Dict{String,Any}("t1" =>
                Dict{String,Any}("s_rating" => 100.0, "x_sc" => Dict{String,Any}(
                        "1_2" => 0.1, "1_3" => 0.1, "2_3" => 0.1),
                    "windings" => [Dict{String,Any}("bus" => b, "terminal_map" => ["a", "n"],
                        "configuration" => "WYE", "v_nom" => 230.0, "r_winding" => 0.0) for b in order])))
            net
        end
        for (order, sides) in ((("mv", "lv", "x"), ["winding_2", "winding_3"]),
                               (("lv", "mv", "x"), ["winding_1", "winding_3"]),
                               (("x", "lv", "mv"), ["winding_1", "winding_2"]))
            row, warnings = _ds_run(three_winding(order))
            @test row["downstream_sides"] == sides
            @test row["downstream_buses"] == ["lv", "x"]
            @test row["utilisation_pct"] ≈ 135.0 rtol=RTOL_IDENTITY
            @test length(warnings) == 1
        end
        # Two downstream windings joined beyond the unit: one part, counted once.
        joined = three_winding(("mv", "lv", "x")); joined["line"]["j"] = _ds_line("end", "x")
        @test first(_ds_run(joined))["s_load_va"] ≈ 135.0 rtol=RTOL_IDENTITY
        mesh = three_winding(("mv", "lv", "x")); mesh["line"]["j"] = _ds_line("mv", "x")
        _ds_indeterminate(mesh, "parallel_path")
        fed = three_winding(("mv", "lv", "x")); fed["voltage_source"]["s2"] = _ds_source("x")
        _ds_indeterminate(fed, "multiple_sources")
        # A second source on two joined windings: the reason must not depend on
        # which source the search visits first, that is on the source ids.
        for k in 1:20
            both = three_winding(("mv", "lv", "x")); both["line"]["j"] = _ds_line("end", "x")
            both["voltage_source"] = Dict{String,Any}("s$k" => _ds_source("src"), "r$k" => _ds_source("x"))
            _ds_indeterminate(both, "multiple_sources")
        end
    end

    @testset "report lists estimates and reasons" begin
        net = _ds_feeder()
        net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "lv", "p_max" => [90.0]))
        mesh = _ds_feeder(); mesh["line"]["tie"] = _ds_line("src", "end")
        for markdown in (true, false), (case, text) in ((net, "110"), (mesh, "parallel path"))
            report = (results=Dict{Symbol,Any}(:operational => operational_analysis(case, Finding[])),)
            out = sprint(io -> BMOPFTools._render_nameplate_estimates(report, io; markdown))
            @test occursin("t1", out) && occursin(text, out)
            @test occursin("generation capacity downstream", out) == (case === net)
        end
    end
end

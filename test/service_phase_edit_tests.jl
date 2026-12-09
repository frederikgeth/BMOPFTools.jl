# ServicePhaseEdit (#414). Expected values follow from the operation's
# definition: the principal submatrix over the kept conductors, summed phase
# powers, and the documented assignment rules on a fixture whose topology and
# demands are chosen here.
using Test, BMOPFTools, JSON3

# Distinct entries for every index pair, so a wrong slice is visible.
function _sp_linecode(n)
    lc = Dict{String,Any}("i_max" => [100.0 + k for k in 1:n])
    for i in 1:n, j in 1:n
        lc["R_series_$(i)_$(j)"] = i == j ? 1e-3 * (5 + i) : 1e-4 * (i + j + 10 * min(i, j))
        lc["X_series_$(i)_$(j)"] = i == j ? 2e-4 * (5 + i) : 1e-5 * (i + j + 10 * min(i, j))
    end
    lc
end

# s (source) ─ p ─┬─ c1  single-phase service, phase 1, 300 VA
#                 ├─ c2  single-phase service, phase 1, 900 VA
#                 ├─ c3  three-phase service, 3 × 400 W
#                 └─ c4  three-phase service, unequal phases
function _sp_net()
    b(names; kw...) = Dict{String,Any}("terminal_names" => names, (string(k) => v for (k, v) in kw)...)
    line(f, t, tm, lc, len) = Dict{String,Any}("bus_from" => f, "bus_to" => t,
        "terminal_map_from" => tm, "terminal_map_to" => tm, "linecode" => lc, "length" => len)
    load(bus, tm, p, q) = Dict{String,Any}("bus" => bus, "terminal_map" => tm,
        "configuration" => "WYE", "model" => "constant_power", "p_nom" => p, "q_nom" => q,
        "v_nom" => fill(230.0, length(p)))
    tm4 = ["1", "2", "3", "n"]
    Dict{String,Any}("name" => "services",
        "bus" => Dict{String,Any}("s" => b(tm4; perfectly_grounded_terminals=["n"]),
            "p" => b(tm4), "c1" => b(["1", "n"]), "c2" => b(["1", "n"]),
            "c3" => b(tm4; vpn_min=[207.0, 208.0, 209.0], vpn_max=[253.0, 254.0, 255.0],
                      vpp_min=[360.0, 360.0, 360.0], vuf_max=0.02),
            "c4" => b(tm4)),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => [230.0, 230.0, 230.0],
            "v_angle" => [0.0, -2pi/3, 2pi/3])),
        "linecode" => Dict{String,Any}("lc4" => _sp_linecode(4), "lc2" => _sp_linecode(2)),
        "line" => Dict{String,Any}("main" => line("s", "p", tm4, "lc4", 200.0),
            "l1" => line("p", "c1", ["1", "n"], "lc2", 30.0),
            "l2" => line("p", "c2", ["1", "n"], "lc2", 30.0),
            "l3" => line("p", "c3", tm4, "lc4", 40.0),
            "l4" => line("p", "c4", tm4, "lc4", 50.0)),
        "load" => Dict{String,Any}("d1" => load("c1", ["1", "n"], [300.0], [0.0]),
            "d2" => load("c2", ["1", "n"], [900.0], [0.0]),
            "d3" => load("c3", tm4, [400.0, 400.0, 400.0], [40.0, 40.0, 40.0]),
            "d4" => load("c4", tm4, [100.0, 200.0, 300.0], [10.0, 20.0, 30.0])))
end

@testset "Scenario edits: single-phase services" begin
    @testset "collapse keeps the principal submatrix and sums the phase powers" begin
        net = _sp_net()
        hash0 = BMOPFTools._case_hash(net)
        out, mf = apply_scenario(net, [ServicePhaseEdit(services=["l3"], operation=:collapse,
                                                        phase=Dict("l3" => "3"))])
        @test BMOPFTools._case_hash(net) == hash0
        l = out["line"]["l3"]
        @test l["terminal_map_from"] == ["3", "n"] && l["terminal_map_to"] == ["3", "n"]
        lc = out["linecode"][l["linecode"]]
        orig = net["linecode"]["lc4"]
        for (a, i) in enumerate((3, 4)), (b, j) in enumerate((3, 4)), pre in ("R_series_", "X_series_")
            @test lc["$(pre)$(a)_$(b)"] == orig["$(pre)$(i)_$(j)"]
        end
        @test !haskey(lc, "R_series_3_3") && lc["i_max"] == [103.0, 104.0]
        @test out["linecode"]["lc4"] == orig            # shared original untouched
        @test out["line"]["main"]["linecode"] == "lc4" && out["line"]["l4"]["linecode"] == "lc4"
        d = out["load"]["d3"]
        @test d["terminal_map"] == ["3", "n"] && d["p_nom"] == [1200.0] && d["q_nom"] == [120.0]
        @test d["v_nom"] == [230.0]
        bus = out["bus"]["c3"]
        @test bus["terminal_names"] == ["3", "n"]
        @test bus["vpn_min"] == [209.0] && bus["vpn_max"] == [255.0]
        @test !haskey(bus, "vpp_min") && !haskey(bus, "vuf_max")
        @test out["bus"]["c4"] == net["bus"]["c4"]       # unselected service untouched
        @test all(e -> e.rule == "scenario_service_collapse", mf.entries)
        @test any(e -> occursin("not Kron", e.note), mf.entries)
    end

    @testset "rephase changes only the parent-side phase terminal" begin
        net = _sp_net()
        out, mf = apply_scenario(net, [ServicePhaseEdit(services=["l2"], operation=:rephase,
                                                        phase=Dict("l2" => "2"))])
        @test out["line"]["l2"]["terminal_map_from"] == ["2", "n"]
        @test out["line"]["l2"]["terminal_map_to"] == ["1", "n"]   # leaf keeps its labels
        @test out["line"]["l2"]["linecode"] == "lc2"
        @test out["bus"]["c2"] == net["bus"]["c2"] && out["load"]["d2"] == net["load"]["d2"]
        e = only(mf.entries)
        @test (e.component_id, e.field, e.rule) == ("l2", "terminal_map_from", "scenario_service_rephase")
        same, mfs = apply_scenario(out, [ServicePhaseEdit(services=["l2"], operation=:rephase,
                                                          phase=Dict("l2" => "2"))])
        @test isempty(mfs.entries)
    end

    @testset "assignment rules" begin
        net = _sp_net()
        # Round robin over the two single-phase services in breadth-first order (c1, c2).
        rr, _ = apply_scenario(net, [ServicePhaseEdit(services=:all, operation=:rephase, assign=:round_robin)])
        @test rr["line"]["l1"]["terminal_map_from"][1] == "1"
        @test rr["line"]["l2"]["terminal_map_from"][1] == "2"
        # Greedy: 900 VA first to phase 1 (tie broken by terminal order), 300 VA to phase 2.
        g, mfg = apply_scenario(net, [ServicePhaseEdit(services=:all, operation=:rephase, assign=:balance_greedy)])
        @test g["line"]["l2"]["terminal_map_from"][1] == "1"
        @test g["line"]["l1"]["terminal_map_from"][1] == "2"
        # Seeded: reproducible, recorded, and drawn from [0, 1).
        a, mfa = apply_scenario(net, [ServicePhaseEdit(services=:all, operation=:collapse, assign=:seeded_uniform, seed=1)])
        b, mfb = apply_scenario(net, [ServicePhaseEdit(services=:all, operation=:collapse, assign=:seeded_uniform, seed=1)])
        @test a["line"] == b["line"] && a["load"] == b["load"]
        @test [e.note for e in mfa.entries] == [e.note for e in mfb.entries]
        choices = only(mfa.recipe.selections)["choices"]
        @test [c["line"] for c in choices] == ["l3", "l4"]
        @test all(c -> 0 <= c["draw"] < 1 && c["assign"] == "seeded_uniform", choices)
        @test choices == only(mfb.recipe.selections)["choices"]
        chosen(seed) = [apply_scenario(net, [ServicePhaseEdit(; services=:all, operation=:collapse,
            assign=:seeded_uniform, seed)])[1]["line"][id]["terminal_map_from"][1] for id in ("l3", "l4")]
        @test length(unique(chosen.(1:6))) > 1        # the seed matters
    end

    @testset "terminal relabeling gives the same result (PSK-000012)" begin
        net = _sp_net()
        rename = Dict("1" => "A", "2" => "B", "3" => "C", "n" => "N")
        rl(v) = [rename[x] for x in v]
        relab = deepcopy(net)
        for b in values(relab["bus"])
            b["terminal_names"] = rl(b["terminal_names"])
            haskey(b, "perfectly_grounded_terminals") && (b["perfectly_grounded_terminals"] = rl(b["perfectly_grounded_terminals"]))
        end
        for l in values(relab["line"]); l["terminal_map_from"] = rl(l["terminal_map_from"]); l["terminal_map_to"] = rl(l["terminal_map_to"]); end
        for l in values(relab["load"]); l["terminal_map"] = rl(l["terminal_map"]); end
        relab["voltage_source"]["grid"]["terminal_map"] = rl(relab["voltage_source"]["grid"]["terminal_map"])
        relab["terminal_conventions"] = Dict{String,Any}("phase" => ["A", "B", "C"], "neutral" => ["N"], "earth" => String[])
        o1, _ = apply_scenario(net, [ServicePhaseEdit(services=["l4"], operation=:collapse, phase=Dict("l4" => "2"))])
        o2, _ = apply_scenario(relab, [ServicePhaseEdit(services=["l4"], operation=:collapse, phase=Dict("l4" => "B"))])
        @test o2["line"]["l4"]["terminal_map_from"] == ["B", "N"]
        @test o2["linecode"][o2["line"]["l4"]["linecode"]] == o1["linecode"][o1["line"]["l4"]["linecode"]]
        @test o2["load"]["d4"]["p_nom"] == o1["load"]["d4"]["p_nom"] == [600.0]
    end

    @testset "ineligible services" begin
        net = _sp_net()
        @test_throws ArgumentError apply_scenario(net, [ServicePhaseEdit(services=["main"],
            operation=:collapse, phase=Dict("main" => "1"))])              # not a leaf
        @test_throws ArgumentError apply_scenario(net, [ServicePhaseEdit(services=["l1"],
            operation=:collapse, phase=Dict("l1" => "1"))])                # already single-phase
        @test_throws ArgumentError apply_scenario(net, [ServicePhaseEdit(services=["l3"],
            operation=:rephase, phase=Dict("l3" => "1"))])                 # not single-phase
        @test_throws ArgumentError apply_scenario(net, [ServicePhaseEdit(services=["l3"],
            operation=:collapse, phase=Dict("l3" => "n"))])                # not a parent phase
        # Equipment that cannot follow a collapse.
        for (label, mutate!) in (
                ("delta load", n -> n["load"]["dd"] = Dict{String,Any}("bus" => "c3",
                    "terminal_map" => ["1", "2", "3"], "configuration" => "DELTA",
                    "p_nom" => [1.0, 1.0, 1.0], "q_nom" => [0.0, 0.0, 0.0])),
                ("three-phase IBR", n -> n["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}(
                    "bus" => "c3", "terminal_map" => ["1", "2", "3", "n"]))),
                ("unequal law", n -> merge!(n["load"]["d3"], Dict{String,Any}("model" => "zip",
                    "alpha_z" => [1.0, 0.0, 0.0], "alpha_i" => [0.0, 1.0, 0.0], "alpha_p" => [0.0, 0.0, 1.0],
                    "beta_z" => [1.0, 1.0, 1.0], "beta_i" => [0.0, 0.0, 0.0], "beta_p" => [0.0, 0.0, 0.0]))),
                ("geometry linecode", n -> n["linecode"]["lc4"]["line_geometry"] = "g1"),
                ("time series", n -> n["line"]["l3"]["time_series"] = Dict{String,Any}("length" => "x")))
            bad = _sp_net(); mutate!(bad)
            @test_throws ArgumentError apply_scenario(bad, [ServicePhaseEdit(services=["l3"],
                operation=:collapse, phase=Dict("l3" => "1"))])
            _, mf = apply_scenario(bad, [ServicePhaseEdit(services=:all, operation=:collapse, assign=:round_robin)])
            @test any(f -> f.component_id == "l3" && f.code == "I.SCENARIO.EXCLUDED", mf.edit_findings)
        end
        # A rejected service leaves no partial change.
        bad = _sp_net(); bad["load"]["dd"] = Dict{String,Any}("bus" => "c3",
            "terminal_map" => ["1", "2", "3"], "configuration" => "DELTA",
            "p_nom" => [1.0, 1.0, 1.0], "q_nom" => [0.0, 0.0, 0.0])
        out, mf = apply_scenario(bad, [ServicePhaseEdit(services=:all, operation=:collapse, assign=:round_robin)])
        @test out["line"]["l3"] == bad["line"]["l3"] && out["bus"]["c3"] == bad["bus"]["c3"]
        @test !any(e -> e.component_id in ("l3", "c3", "d3"), mf.entries)
    end

    @testset "malformed edits" begin
        net = _sp_net()
        for e in (ServicePhaseEdit(services=:all, operation=:split, assign=:round_robin),
                  ServicePhaseEdit(services=:all, operation=:collapse),
                  ServicePhaseEdit(operation=:collapse, assign=:round_robin, phase=Dict("l3" => "1")),
                  ServicePhaseEdit(services=:all, operation=:collapse, assign=:random),
                  ServicePhaseEdit(services=:all, operation=:collapse, assign=:seeded_uniform),
                  ServicePhaseEdit(services=:all, operation=:collapse, assign=:round_robin, seed=3),
                  ServicePhaseEdit(services=String[], operation=:collapse, assign=:round_robin),
                  ServicePhaseEdit(services=["l3", "l3"], operation=:collapse, assign=:round_robin),
                  ServicePhaseEdit(services=["nope"], operation=:collapse, assign=:round_robin),
                  ServicePhaseEdit(services=["l3"], operation=:collapse, phase=Dict("l4" => "1")),
                  ServicePhaseEdit(services=:some, operation=:collapse, assign=:round_robin))
            @test_throws ArgumentError apply_scenario(net, [e])
        end
    end

    @testset "preview, round trip, composition with grounding" begin
        net = _sp_net()
        edits = [GroundingEdit(buses=["c3"], impedance=10.0),
                 ServicePhaseEdit(services=["l3"], operation=:collapse, phase=Dict("l3" => "2"))]
        p = preview_scenario(net, edits; name="svc")
        out, mf = apply_scenario(net, edits; name="svc")
        key(e) = (e.component_id, e.field, e.old_value, e.new_value)
        @test key.(p.entries) == key.(mf.entries)
        @test out["shunt"]["gnd_c3_n"]["terminal_map"] == ["n"]    # the MEN shunt stays on the neutral
        path = tempname() * ".json"
        write_bmopf(out, path)
        back = parse_bmopf(path)
        @test back["line"]["l3"]["terminal_map_to"] == ["2", "n"]
        @test back["linecode"][back["line"]["l3"]["linecode"]]["R_series_2_2"] == net["linecode"]["lc4"]["R_series_4_4"]
        rm(path)
        d = JSON3.read(JSON3.write(manifest_to_dict(mf)))
        @test d["recipe"]["parameters"]["edits"][2]["type"] == "ServicePhaseEdit"
    end

    @testset "usability: selection, phase keys, structured choices" begin
        net = _sp_net()
        @test_throws ArgumentError ServicePhaseEdit(operation=:collapse, assign=:round_robin)  # no default selection
        # The phase Dict's keys are the selection; a typo is an error, not a silent skip.
        out, mf = apply_scenario(net, ServicePhaseEdit(operation=:rephase, phase=Dict("l1" => "3")))
        @test out["line"]["l1"]["terminal_map_from"] == ["3", "n"]
        @test out["line"]["l2"] == net["line"]["l2"]
        @test_throws ArgumentError apply_scenario(net, ServicePhaseEdit(operation=:rephase,
                                                                        phase=Dict("l9" => "3")))
        @test_throws ArgumentError apply_scenario(net, ServicePhaseEdit(operation=:rephase,
                                                                        phase=Dict("l3" => "3")))
        # A service left on its phase is still recorded as a choice.
        _, mfs = apply_scenario(net, ServicePhaseEdit(operation=:rephase, phase=Dict("l1" => "1")))
        @test isempty(mfs.entries)
        c = only(only(mfs.recipe.selections)["choices"])
        @test c == Dict{String,Any}("line" => "l1", "phase" => "1", "assign" => "explicit")
        # Greedy records its running totals.
        _, mfg = apply_scenario(net, ServicePhaseEdit(services=:all, operation=:rephase,
                                                      assign=:balance_greedy))
        g = only(mfg.recipe.selections)["choices"]
        @test Dict(x["line"] => x["demand_VA"] for x in g) == Dict("l1" => 300.0, "l2" => 900.0)
        # Distinct reasons, all reported at once.
        bad = _sp_net(); bad["line"]["l3"]["linecode"] = "nope"
        bad["load"]["d4"]["p_nom"] = [1.0, 2.0]
        err = try apply_scenario(bad, ServicePhaseEdit(services=["l3", "l4"], operation=:collapse,
                                                       assign=:round_robin)); nothing
        catch ex; ex end
        @test err isa ArgumentError && occursin("missing_linecode", err.msg) && occursin("malformed_load", err.msg)
    end
end

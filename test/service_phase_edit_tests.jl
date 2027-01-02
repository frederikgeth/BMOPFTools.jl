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
                      vpp_min=[360.0, 360.0, 360.0], vuf_max=0.02,
                      lvur_max=0.03, pvur_max=0.03),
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
        out, mf = apply_scenario(net, [ServicePhaseEdit(line_ids=["l3"], operation=:collapse,
                                                        phase_by_line=Dict("l3" => "3"))])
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
        @test !haskey(bus, "lvur_max") && !haskey(bus, "pvur_max")
        @test out["bus"]["c4"] == net["bus"]["c4"]       # unselected service untouched
        @test all(e -> e.rule == "scenario_service_collapse", mf.entries)
        @test any(e -> occursin("not Kron", e.note), mf.entries)
    end

    @testset "rephase changes only the parent-side phase terminal" begin
        net = _sp_net()
        out, mf = apply_scenario(net, [ServicePhaseEdit(line_ids=["l2"], operation=:rephase,
                                                        phase_by_line=Dict("l2" => "2"))])
        @test out["line"]["l2"]["terminal_map_from"] == ["2", "n"]
        @test out["line"]["l2"]["terminal_map_to"] == ["1", "n"]   # leaf keeps its labels
        @test out["line"]["l2"]["linecode"] == "lc2"
        @test out["bus"]["c2"] == net["bus"]["c2"] && out["load"]["d2"] == net["load"]["d2"]
        e = only(mf.entries)
        @test (e.component_id, e.field, e.rule) == ("l2", "terminal_map_from", "scenario_service_rephase")
        same, mfs = apply_scenario(out, [ServicePhaseEdit(line_ids=["l2"], operation=:rephase,
                                                          phase_by_line=Dict("l2" => "2"))])
        @test isempty(mfs.entries)
    end

    @testset "assignment rules" begin
        net = _sp_net()
        # Round robin over the two single-phase services in breadth-first order (c1, c2).
        rr, _ = apply_scenario(net, [ServicePhaseEdit(line_ids=:all, operation=:rephase, assign=:round_robin)])
        @test rr["line"]["l1"]["terminal_map_from"][1] == "1"
        @test rr["line"]["l2"]["terminal_map_from"][1] == "2"
        # Greedy: 900 VA first to phase 1 (tie broken by terminal order), 300 VA to phase 2.
        g, mfg = apply_scenario(net, [ServicePhaseEdit(line_ids=:all, operation=:rephase, assign=:balance_greedy)])
        @test g["line"]["l2"]["terminal_map_from"][1] == "1"
        @test g["line"]["l1"]["terminal_map_from"][1] == "2"
        # Seeded: reproducible, recorded, and drawn from [0, 1).
        a, mfa = apply_scenario(net, [ServicePhaseEdit(line_ids=:all, operation=:collapse, assign=:seeded_uniform, seed=1)])
        b, mfb = apply_scenario(net, [ServicePhaseEdit(line_ids=:all, operation=:collapse, assign=:seeded_uniform, seed=1)])
        @test a["line"] == b["line"] && a["load"] == b["load"]
        @test [e.note for e in mfa.entries] == [e.note for e in mfb.entries]
        choices = only(mfa.edit_selections)["choices"]
        @test [c["line"] for c in choices] == ["l3", "l4"]
        @test all(c -> 0 <= c["draw"] < 1 && c["assign"] == "seeded_uniform", choices)
        @test choices == only(mfb.edit_selections)["choices"]
        chosen(seed) = [apply_scenario(net, [ServicePhaseEdit(; line_ids=:all, operation=:collapse,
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
        o1, _ = apply_scenario(net, [ServicePhaseEdit(line_ids=["l4"], operation=:collapse, phase_by_line=Dict("l4" => "2"))])
        o2, _ = apply_scenario(relab, [ServicePhaseEdit(line_ids=["l4"], operation=:collapse, phase_by_line=Dict("l4" => "B"))])
        @test o2["line"]["l4"]["terminal_map_from"] == ["B", "N"]
        @test o2["linecode"][o2["line"]["l4"]["linecode"]] == o1["linecode"][o1["line"]["l4"]["linecode"]]
        @test o2["load"]["d4"]["p_nom"] == o1["load"]["d4"]["p_nom"] == [600.0]
    end

    @testset "ineligible services" begin
        net = _sp_net()
        @test_throws ArgumentError apply_scenario(net, [ServicePhaseEdit(line_ids=["main"],
            operation=:collapse, phase_by_line=Dict("main" => "1"))])              # not a leaf
        @test_throws ArgumentError apply_scenario(net, [ServicePhaseEdit(line_ids=["l1"],
            operation=:collapse, phase_by_line=Dict("l1" => "1"))])                # already single-phase
        @test_throws ArgumentError apply_scenario(net, [ServicePhaseEdit(line_ids=["l3"],
            operation=:rephase, phase_by_line=Dict("l3" => "1"))])                 # not single-phase
        @test_throws ArgumentError apply_scenario(net, [ServicePhaseEdit(line_ids=["l3"],
            operation=:collapse, phase_by_line=Dict("l3" => "n"))])                # not a parent phase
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
            @test_throws ArgumentError apply_scenario(bad, [ServicePhaseEdit(line_ids=["l3"],
                operation=:collapse, phase_by_line=Dict("l3" => "1"))])
            _, mf = apply_scenario(bad, [ServicePhaseEdit(line_ids=:all, operation=:collapse, assign=:round_robin)])
            @test any(f -> f.component_id == "l3" && f.code == "I.SCENARIO.EXCLUDED", mf.edit_findings)
        end
        # A rejected service leaves no partial change.
        bad = _sp_net(); bad["load"]["dd"] = Dict{String,Any}("bus" => "c3",
            "terminal_map" => ["1", "2", "3"], "configuration" => "DELTA",
            "p_nom" => [1.0, 1.0, 1.0], "q_nom" => [0.0, 0.0, 0.0])
        out, mf = apply_scenario(bad, [ServicePhaseEdit(line_ids=:all, operation=:collapse, assign=:round_robin)])
        @test out["line"]["l3"] == bad["line"]["l3"] && out["bus"]["c3"] == bad["bus"]["c3"]
        @test !any(e -> e.component_id in ("l3", "c3", "d3"), mf.entries)
    end

    @testset "malformed edits" begin
        net = _sp_net()
        for e in (ServicePhaseEdit(line_ids=:all, operation=:split, assign=:round_robin),
                  ServicePhaseEdit(line_ids=:all, operation=:collapse),
                  ServicePhaseEdit(operation=:collapse, assign=:round_robin, phase_by_line=Dict("l3" => "1")),
                  ServicePhaseEdit(line_ids=:all, operation=:collapse, assign=:random),
                  ServicePhaseEdit(line_ids=:all, operation=:collapse, assign=:seeded_uniform),
                  ServicePhaseEdit(line_ids=:all, operation=:collapse, assign=:round_robin, seed=3),
                  ServicePhaseEdit(line_ids=String[], operation=:collapse, assign=:round_robin),
                  ServicePhaseEdit(line_ids=["l3", "l3"], operation=:collapse, assign=:round_robin),
                  ServicePhaseEdit(line_ids=["nope"], operation=:collapse, assign=:round_robin),
                  ServicePhaseEdit(line_ids=["l3"], operation=:collapse, phase_by_line=Dict("l4" => "1")),
                  ServicePhaseEdit(line_ids=:some, operation=:collapse, assign=:round_robin))
            @test_throws ArgumentError apply_scenario(net, [e])
        end
    end

    @testset "preview, round trip, composition with grounding" begin
        net = _sp_net()
        edits = [GroundingEdit(bus_ids=["c3"], impedance=10.0),
                 ServicePhaseEdit(line_ids=["l3"], operation=:collapse, phase_by_line=Dict("l3" => "2"))]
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
        out, mf = apply_scenario(net, ServicePhaseEdit(operation=:rephase, phase_by_line=Dict("l1" => "3")))
        @test out["line"]["l1"]["terminal_map_from"] == ["3", "n"]
        @test out["line"]["l2"] == net["line"]["l2"]
        @test_throws ArgumentError apply_scenario(net, ServicePhaseEdit(operation=:rephase,
                                                                        phase_by_line=Dict("l9" => "3")))
        @test_throws ArgumentError apply_scenario(net, ServicePhaseEdit(operation=:rephase,
                                                                        phase_by_line=Dict("l3" => "3")))
        # A service left on its phase is still recorded as a choice.
        _, mfs = apply_scenario(net, ServicePhaseEdit(operation=:rephase, phase_by_line=Dict("l1" => "1")))
        @test isempty(mfs.entries)
        c = only(only(mfs.edit_selections)["choices"])
        @test c == Dict{String,Any}("line" => "l1", "phase" => "1", "assign" => "explicit")
        # Greedy records its running totals.
        _, mfg = apply_scenario(net, ServicePhaseEdit(line_ids=:all, operation=:rephase,
                                                      assign=:balance_greedy))
        g = only(mfg.edit_selections)["choices"]
        @test Dict(x["line"] => x["demand_VA"] for x in g) == Dict("l1" => 300.0, "l2" => 900.0)
        # Distinct reasons, all reported at once.
        bad = _sp_net(); bad["line"]["l3"]["linecode"] = "nope"
        bad["load"]["d4"]["p_nom"] = [1.0, 2.0]
        err = try apply_scenario(bad, ServicePhaseEdit(line_ids=["l3", "l4"], operation=:collapse,
                                                       assign=:round_robin)); nothing
        catch ex; ex end
        @test err isa ArgumentError && occursin("missing_linecode", err.msg) && occursin("malformed_load", err.msg)
    end

    @testset "review: references, matrix reindex, eligibility before assignment" begin
        # An open tie switch at the leaf still references its terminals.
        net = _sp_net()
        net["bus"]["other"] = Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"])
        net["switch"] = Dict{String,Any}("tie" => Dict{String,Any}("bus_from" => "c3", "bus_to" => "other",
            "terminal_map_from" => ["2", "n"], "terminal_map_to" => ["2", "n"], "open_switch" => true))
        err = try apply_scenario(net, ServicePhaseEdit(phase_by_line=Dict("l3" => "3"), operation=:collapse)); nothing
        catch ex; ex end
        @test err isa ArgumentError && occursin("terminal_referenced", err.msg)
        # Keeping phase 2 leaves the switch's terminals in place: allowed.
        ok, _ = apply_scenario(net, ServicePhaseEdit(phase_by_line=Dict("l3" => "2"), operation=:collapse))
        @test ok["bus"]["c3"]["terminal_names"] == ["2", "n"]
        # Inline line matrices are reindexed completely, shunt terms included.
        inl = _sp_net()
        l3 = inl["line"]["l3"]; delete!(l3, "linecode")
        for i in 1:4, j in 1:4, pre in ("R_series_", "X_series_")
            l3["$(pre)$(i)_$(j)"] = inl["linecode"]["lc4"]["$(pre)$(i)_$(j)"] * l3["length"]
        end
        for i in 1:4
            l3["G_from_$(i)_$(i)"] = 1e-6 * i; l3["B_from_$(i)_$(i)"] = 2e-6 * i
        end
        out, _ = apply_scenario(inl, ServicePhaseEdit(phase_by_line=Dict("l3" => "3"), operation=:collapse))
        o = out["line"]["l3"]
        @test o["G_from_1_1"] == 3e-6 && o["G_from_2_2"] == 4e-6 && o["B_from_1_1"] == 6e-6
        @test o["R_series_1_2"] == l3["R_series_3_4"] && o["R_series_2_2"] == l3["R_series_4_4"]
        @test !any(k -> occursin(r"_[34]_|_[34]$", k), keys(o))
        # Eligibility first: an ineligible 900 VA service takes no phase in the
        # greedy totals, so the eligible 300 VA one goes to phase 1.
        g = _sp_net(); g["line"]["l2"]["time_series"] = Dict{String,Any}("length" => "x")
        out, mfg = apply_scenario(g, ServicePhaseEdit(line_ids=:all, operation=:rephase, assign=:balance_greedy))
        @test out["line"]["l1"]["terminal_map_from"][1] == "1"
        @test only(only(mfg.edit_selections)["choices"])["line"] == "l1"
        # A collapse restricted by equipment picks among the phases it supports.
        eq = _sp_net()
        eq["load"]["pn2"] = Dict{String,Any}("bus" => "c4", "terminal_map" => ["1", "2"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [10.0], "q_nom" => [0.0])
        @test_throws ArgumentError apply_scenario(eq, ServicePhaseEdit(phase_by_line=Dict("l4" => "1"),
                                                                      operation=:collapse))
    end

    @testset "review 3: parallel supply paths; composition with augment_case" begin
        # A single-phase transformer in parallel with the service line: two supply paths.
        tx = _sp_net()
        tx["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}("tp" => Dict{String,Any}(
            "bus_from" => "p", "bus_to" => "c2", "terminal_map_from" => ["1", "n"],
            "terminal_map_to" => ["1", "n"])))
        err = try apply_scenario(tx, ServicePhaseEdit(phase_by_line=Dict("l2" => "2"), operation=:rephase)); nothing
        catch ex; ex end
        @test err isa ArgumentError && occursin("not_leaf_service", err.msg)
        # A parallel line: also two supply paths.
        pl = _sp_net(); pl["line"]["l2b"] = deepcopy(pl["line"]["l2"])
        @test_throws ArgumentError apply_scenario(pl, ServicePhaseEdit(phase_by_line=Dict("l2" => "2"),
                                                                      operation=:rephase))
        # augment_case with angle-difference bounds, then a collapse: the
        # surviving phase keeps its nominal angle; pair angle bounds go.
        aug, _ = augment_case(_sp_net(); recipe=AugmentationRecipe(apply_va_diff_bounds=true))
        @test length(aug["bus"]["c3"]["va_nom"]) == 3 && haskey(aug["bus"]["c3"], "va_diff_min")
        out, _ = apply_scenario(aug, ServicePhaseEdit(phase_by_line=Dict("l3" => "2"), operation=:collapse))
        b = out["bus"]["c3"]
        @test b["va_nom"] == [aug["bus"]["c3"]["va_nom"][2]]
        @test !haskey(b, "va_diff_min") && !haskey(b, "va_diff_max")
        @test all(k -> !(get(b, k, nothing) isa AbstractVector) || length(b[k]) == 1,
                  ("v_min", "v_max", "vpn_min", "vpn_max", "va_nom"))
    end

    # Everything that refers to a removed terminal of the leaf bus must stop the
    # collapse, whichever table holds it; the same record on the kept phase, or on
    # another bus, must not.
    @testset "each kind of record at the leaf bus is seen" begin
        rec(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
        put!(net, path, id, r) = (t = net; for k in path; t = get!(() -> Dict{String,Any}(), t, k); end; t[id] = r)
        at(kind) = (net, b, tm) -> put!(net, [kind], "x", rec(bus=b, terminal_map=tm))
        cases = [("terminal_referenced", (net, b, tm) -> put!(net, ["switch"], "x", rec(bus_from=b, bus_to="p",
                     open_switch=true, terminal_map_from=tm, terminal_map_to=tm))),
                 ("terminal_referenced", (net, b, tm) -> put!(net, ["switch"], "x", rec(bus_from="p", bus_to=b,
                     open_switch=true, terminal_map_from=tm, terminal_map_to=tm))),
                 (("multi_phase_equipment", at(k)) for k in ("generator", "ibr", "capacitor", "shunt"))...]
        edit = ServicePhaseEdit(line_ids=["l3"], operation=:collapse, phase_by_line=Dict("l3" => "3"))
        for (reason, add!) in cases
            blocked = _sp_net(); add!(blocked, "c3", ["1", "n"])
            err = try apply_scenario(blocked, edit); nothing catch e; e end
            @test err isa ArgumentError && occursin(reason, err.msg)
            for (b, tm) in (("c3", ["3", "n"]), ("c4", ["1", "n"]))
                free = _sp_net(); add!(free, b, tm)
                out, _ = apply_scenario(free, edit)
                @test out["bus"]["c3"]["terminal_names"] == ["3", "n"]
            end
        end
        # A transformer or a source makes the bus no leaf, so the index is read directly.
        net = _sp_net()
        put!(net, ["transformer", "single_phase"], "t", rec(bus_from="c3", bus_to="c4",
            terminal_map_from=["1", "n"], terminal_map_to=["2", "n"]))
        put!(net, ["transformer", "n_winding"], "w", rec(windings=[rec(bus="c1", terminal_map=["1", "n"]),
            rec(bus="c2", terminal_map=["1", "n"])]))
        ix = BMOPFTools._ServiceBusIndex(net)
        @test ("", ["1", "n"]) in ix.branch_ends["c3"] && ("", ["2", "n"]) in ix.branch_ends["c4"]
        @test ("", ["1", "n"]) in ix.branch_ends["c1"] && ("", ["1", "n"]) in ix.branch_ends["c2"]
        @test ("l3", ["1", "2", "3", "n"]) in ix.branch_ends["c3"]
        @test ix.sources["s"] == [["1", "2", "3"]]
    end
end

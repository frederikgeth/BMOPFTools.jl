# result_tables_tests.jl
#
# Tabular and plot-ready views of a result: bus_voltage_table,
# branch_current_table, device_power_table, voltage_profile and
# conductor_loading, plus the RecipesBase recipes. A hand-built result with
# round numbers checks each column against arithmetic done in the test; a gated
# solve of the bundled four-bus feeder checks row coverage and the identities
# vm = |vr + j vi| and loading = cm / i_max against the result dictionary.

const _TABLE_NET_JSON = """
{"bus":{
   "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
   "b1": {"terminal_names":["1","n"],"v_min":[200.0],"v_max":[250.0],
          "vpn_min":[210.0],"vn_max":5.0},
   "b2": {"terminal_names":["1","n"]},
   "far":{"terminal_names":["1","n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
     "v_magnitude":[230.0],"v_angle":[0.0]}},
 "linecode":{"lc":{"R_series_1_1":0.0004,"X_series_1_1":0.0001,
                   "R_series_2_2":0.0004,"X_series_2_2":0.0001,"i_max":[50.0]}},
 "line":{"l1":{"bus_from":"src","bus_to":"b1","terminal_map_from":["1","n"],
               "terminal_map_to":["1","n"],"linecode":"lc","length":100.0},
         "l2":{"bus_from":"b2","bus_to":"far","terminal_map_from":["1","n"],
               "terminal_map_to":["1","n"],"linecode":"lc","length":30.0,
               "i_max":[40.0, 20.0]}},
 "switch":{"s1":{"bus_from":"b1","bus_to":"b2","terminal_map_from":["1","n"],
                 "terminal_map_to":["1","n"]}},
 "load":{"ld":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
               "p_nom":[1000.0],"q_nom":[0.0]}},
 "generator":{"g":{"bus":"far","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                   "p_min":[0.0],"p_max":[500.0],"q_min":[0.0],"q_max":[0.0]}}}
"""

_tv(vr, vi) = Dict{String,Any}("vr" => vr, "vi" => vi, "vm" => hypot(vr, vi), "va" => atan(vi, vr))

# Round numbers chosen by hand: b1 terminal 1 at 220 V with its neutral at 3 V,
# so vpn = 217 V; the margins and loadings below follow by subtraction and
# division.
const _TABLE_RESULT = Dict{String,Any}(
    "termination_status" => "LOCALLY_SOLVED",
    "bus" => Dict{String,Any}(
        "src" => Dict{String,Any}("1" => _tv(230.0, 0.0), "n" => _tv(0.0, 0.0)),
        "b1"  => Dict{String,Any}("1" => _tv(220.0, 0.0), "n" => _tv(3.0, 0.0)),
        "b2"  => Dict{String,Any}("1" => _tv(220.0, 0.0), "n" => _tv(3.0, 0.0)),
        "far" => Dict{String,Any}("1" => _tv(221.0, 0.0), "n" => _tv(2.0, 0.0))),
    "line" => Dict{String,Any}(
        "l1" => Dict{String,Any}("1" => Dict{String,Any}("cm_fr" => 40.0, "cm_to" => 39.0),
                                 "n" => Dict{String,Any}("cm_fr" => 10.0, "cm_to" => 10.0)),
        "l2" => Dict{String,Any}("1" => Dict{String,Any}("cm_fr" => 2.0, "cm_to" => 2.0),
                                 "n" => Dict{String,Any}("cm_fr" => 5.0, "cm_to" => 5.0))),
    "switch" => Dict{String,Any}(
        "s1" => Dict{String,Any}("1" => Dict{String,Any}("cm" => 2.0),
                                 "n" => Dict{String,Any}("cm" => 0.5))),
    "load" => Dict{String,Any}("ld" => Dict{String,Any}(
        "1" => Dict{String,Any}("pd" => 1000.0, "qd" => 0.0))),
    "generator" => Dict{String,Any}("g" => Dict{String,Any}(
        "1" => Dict{String,Any}("pg" => 400.0, "qg" => 0.0))))

_row(t, i) = NamedTuple{keys(t)}(Tuple(col[i] for col in values(t)))
_rows(t) = [_row(t, i) for i in eachindex(first(values(t)))]
_find(t; kw...) = only(r for r in _rows(t) if all(getfield(r, k) == v for (k, v) in kw))

@testset "Result tables and plot views" begin
    net = parse_bmopf(_TABLE_NET_JSON; from_string=true)

    @testset "bus_voltage_table" begin
        t = bus_voltage_table(net, _TABLE_RESULT)
        @test t isa NamedTuple && all(c -> c isa AbstractVector, values(t))
        @test length(unique(length.(values(t)))) == 1
        @test length(t.bus) == 8                       # four buses × two terminals
        @test t.bus == ["b1", "b1", "b2", "b2", "far", "far", "src", "src"]

        r = _find(t; bus="b1", terminal="1")
        @test r.role == "phase"
        @test r.vm == 220.0
        @test r.v_min == 200.0 && r.v_max == 250.0
        @test r.vpn == 217.0                            # |220 − 3|
        @test r.vpn_min == 210.0 && r.vpn_max === missing
        @test r.margin == 7.0                           # min(220−200, 250−220, 217−210)

        n = _find(t; bus="b1", terminal="n")
        @test n.role == "neutral"
        @test n.v_max == 5.0                            # vn_max
        @test n.v_min === missing && n.vpn === missing
        @test n.margin == 2.0                           # 5 − 3

        free = _find(t; bus="b2", terminal="1")         # no bounds declared
        @test free.v_min === missing && free.v_max === missing && free.margin === missing

        # A grounded "n" is still a conductor neutral; only the node-0 return
        # label "n_ref" is the earth reference.
        @test _find(t; bus="src", terminal="n").role == "neutral"
        grounded = deepcopy(net)
        grounded["bus"]["src"]["terminal_names"] = ["1", "n_ref"]
        grounded["bus"]["src"]["perfectly_grounded_terminals"] = ["n_ref"]
        res_ref = deepcopy(_TABLE_RESULT)
        res_ref["bus"]["src"] = Dict{String,Any}("1" => _tv(230.0, 0.0), "n_ref" => _tv(0.0, 0.0))
        @test _find(bus_voltage_table(grounded, res_ref); bus="src", terminal="n_ref").role == "earth"
        @test_throws ArgumentError bus_voltage_table(net, Dict{String,Any}())

        # Bounds follow the OPF's indexing: every terminal but the neutral and
        # the earth labels. A non-finite bound is no bound, and a terminal the
        # OPF fixes (a source terminal, a grounded one) has no margin.
        edge = deepcopy(net)
        edge["bus"]["b1"]["v_max"] = [Inf]
        edge["bus"]["b1"]["vpn_min"] = [Inf]
        edge["bus"]["src"]["v_min"] = [235.0]
        te = bus_voltage_table(edge, _TABLE_RESULT)
        e1 = _find(te; bus="b1", terminal="1")
        @test e1.v_max === missing && e1.vpn_min === missing
        @test e1.margin == 20.0                        # only v_min = 200 V remains
        s1 = _find(te; bus="src", terminal="1")
        @test s1.v_min == 235.0                         # declared, shown
        @test s1.margin === missing                     # source-fixed: not applied
    end

    @testset "branch_current_table" begin
        t = branch_current_table(net, _TABLE_RESULT)
        @test length(t.id) == 2 * 2 * 2 + 2             # two lines × two conductors × two ends, one switch × two conductors
        r = _find(t; type="line", id="l1", terminal="1", side="from")
        @test r.cm == 40.0 && r.i_max == 50.0           # linecode rating
        @test r.loading == 0.8
        @test _find(t; type="line", id="l1", terminal="1", side="to").loading == 39.0 / 50.0
        # The linecode rates one conductor only: the neutral has no rating.
        rn = _find(t; type="line", id="l1", terminal="n", side="from")
        @test rn.i_max === missing && rn.loading === missing
        # A line override wins over the linecode, per conductor.
        @test _find(t; type="line", id="l2", terminal="n", side="to").loading == 5.0 / 20.0
        sw = _find(t; type="switch", id="s1", terminal="1")
        @test sw.side == "from" && sw.cm == 2.0 && sw.i_max === missing
    end

    @testset "device_power_table" begin
        t = device_power_table(net, _TABLE_RESULT)
        @test t.type == ["load", "generator"]
        @test _find(t; type="load").p == 1000.0
        @test _find(t; type="load").convention == "consumed"
        g = _find(t; type="generator")
        @test g.p == 400.0 && g.bus == "far" && g.convention == "produced"
    end

    @testset "voltage_profile" begin
        p = voltage_profile(net, _TABLE_RESULT)
        @test p isa VoltageProfile
        t = p.table
        @test Set(t.bus) == Set(["src", "b1", "b2", "far"])
        @test all(==("1"), t.terminal)                  # phase terminals only
        d = Dict(zip(t.bus, t.distance))
        @test d["src"] == 0.0 && d["b1"] == 100.0
        @test d["b2"] == 100.0                          # a closed switch adds no length
        @test d["far"] == 130.0
        b1 = _find(t; bus="b1")
        @test b1.basis == "phase_to_neutral" && b1.v == 217.0
        @test b1.v_min == 210.0 && b1.v_max === missing # the vpn bounds, not v_min/v_max

        opened = deepcopy(net)
        opened["switch"]["s1"]["open_switch"] = true
        @test Set(voltage_profile(opened, _TABLE_RESULT).table.bus) == Set(["src", "b1"])
    end

    @testset "distance search" begin
        # A ladder with a shortcut: the search must take the shorter route, so
        # it checks the heap order rather than insertion order.
        h = Tuple{Float64,String}[]
        for x in [(5.0, "e"), (1.0, "a"), (3.0, "c"), (2.0, "b"), (4.0, "d"), (0.5, "z")]
            BMOPFTools._heap_push!(h, x)
        end
        @test [BMOPFTools._heap_pop!(h)[2] for _ in 1:6] == ["z", "a", "b", "c", "d", "e"]
        mesh = deepcopy(net)
        mesh["line"]["short"] = Dict{String,Any}("bus_from" => "src", "bus_to" => "far",
            "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
            "linecode" => "lc", "length" => 10.0)
        d = BMOPFTools._distance_from_sources(mesh)
        # far by the 10 m shortcut; b2 30 m on from far; b1 across the closed
        # switch from b2 (0 m), shorter than its own 100 m line.
        @test d["far"] == 10.0 && d["b2"] == 10.0 + 30.0 && d["b1"] == 10.0 + 30.0
    end

    @testset "conductor_loading" begin
        c = conductor_loading(net, _TABLE_RESULT)
        @test c isa ConductorLoading
        @test issorted(c.table.loading; rev=true)
        @test first(c.table.loading) == 0.8
        @test all(!ismissing, c.table.loading)
        @test Set(c.unrated) == Set(["line l1 n", "switch s1 1", "switch s1 n"])
    end

    if _HAS_RECIPESBASE
        @testset "plot recipes" begin
            p = voltage_profile(net, _TABLE_RESULT)
            series = RecipesBase.apply_recipe(Dict{Symbol,Any}(), p)
            # one marker series for terminal "1" and one for the bounds present (v_min only)
            @test length(series) == 2
            @test series[1].plotattributes[:label] == "terminal 1"
            @test series[1].args[1] == p.table.distance
            @test series[1].args[2] == p.table.v
            @test series[2].plotattributes[:markershape] == :hline
            # Terminals differ by marker shape, not by color alone.
            three = VoltageProfile((; terminal=["1", "2", "3"], distance=zeros(3),
                                      v=fill(230.0, 3), basis=fill("phase_to_neutral", 3),
                                      v_min=fill(missing, 3), v_max=fill(missing, 3)))
            shapes = [s.plotattributes[:markershape]
                      for s in RecipesBase.apply_recipe(Dict{Symbol,Any}(), three)]
            @test length(shapes) == 3 && allunique(shapes)

            c = conductor_loading(net, _TABLE_RESULT)
            bars = RecipesBase.apply_recipe(Dict{Symbol,Any}(), c)
            @test length(bars) == 2
            @test bars[1].plotattributes[:seriestype] == :bar
            @test bars[1].args[2] == c.table.loading
            @test bars[2].plotattributes[:seriestype] == :hline && bars[2].args[1] == [1.0]
            # The axis leaves room above the rating line, and each bar is named.
            @test bars[1].plotattributes[:ylims] == (0.0, 1.1)
            ticks = bars[1].plotattributes[:xticks]
            @test ticks[1] == 1:length(c.table.loading)
            @test ticks[2][1] == "l1 1 from"
        end
    end

    if _HAS_JUMP_IPOPT
        @testset "on a solved feeder" begin
            feeder = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data",
                                          "case_development", "feeder.json"))
            opt = JuMP.optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "sb" => "yes")
            res = solve_opf(feeder; optimizer=opt)
            @test res["termination_status"] in SOLVED_STATUSES

            t = bus_voltage_table(feeder, res)
            @test length(t.bus) == sum(length(b["terminal_names"]) for b in values(feeder["bus"]))
            for r in _rows(t)
                v = res["bus"][r.bus][r.terminal]
                @test isapprox(r.vm, hypot(v["vr"], v["vi"]); rtol=RTOL_IDENTITY)
            end
            # `joint` declares no bounds, so its phase rows have no margin.
            @test all(r -> r.margin === missing, (r for r in _rows(t) if r.bus == "joint"))

            b = branch_current_table(feeder, res)
            @test length(b.id) == 3 * 4 * 2             # three lines × four conductors × two ends
            for r in _rows(b)
                @test r.i_max == (r.terminal == "n" ? 60.0 : 90.0)
                @test isapprox(r.loading, r.cm / r.i_max; rtol=RTOL_IDENTITY)
            end

            p = voltage_profile(feeder, res).table
            d = Dict(zip(p.bus, p.distance))
            @test d == Dict("source" => 0.0, "near" => 80.0, "joint" => 140.0, "far" => 200.0)
            @test length(p.bus) == 4 * 3                # four buses × three phases

            @test length(device_power_table(feeder, res).id) == 2 * 3
        end
    end
end

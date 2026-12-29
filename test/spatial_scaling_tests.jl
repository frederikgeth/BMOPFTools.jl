# The parts of the geographic checks that count sound elements instead of describing each:
# lengths with nothing to report, the bus graph, and the devices a review item lists.
# Expected values are worked out by hand on buses along a straight line.

const _SG = BMOPFTools
const SPATIAL_DOUBLING_BOUND = 2.5

_sg_record(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
_sg_branch(from, to; kw...) = _sg_record(; bus_from=from, bus_to=to, terminal_map_from=Any["1"],
    terminal_map_to=Any["1"], kw...)
# Buses at the given positions in meters on the x axis.
_sg_net(positions) = Dict{String,Any}(
    "meta" => _sg_record(crs=_sg_record(type="cartesian", name="site", units="m")),
    "bus" => Dict{String,Any}(id => _sg_record(x=x, y=0.0, terminal_names=Any["1"]) for (id, x) in positions),
    "line" => Dict{String,Any}())
_sg_report(net) = _SG._spatial_analysis(net, Dict{String,Any}(); config=load_config())

@testset "geographic checks without a record per element" begin
    @testset "lines with nothing to report are counted" begin
        net = _sg_net(["a" => 0.0, "b" => 100.0])
        net["line"] = Dict{String,Any}(
            "equal" => _sg_branch("a", "b"; length=100.0),
            "sag" => _sg_branch("a", "b"; length=103.0),
            "short" => _sg_branch("a", "b"; length=40.0),
            "missing" => _sg_branch("a", "b"),
            "surveyed" => _sg_branch("a", "b"; length=100.0, meta=_sg_record(physical_length_m=100.0)),
            "nowhere" => _sg_branch("a", "z"; length=100.0))
        report = _sg_report(net)["length_context"]
        chord = report["comparison_status_counts"]["chord_check"]
        @test report["n_lines"] == 6
        @test chord["passed"] == 3              # equal, sag, surveyed
        @test chord["failed"] == 1              # short
        @test chord["indeterminate"] == 2       # missing has no length, nowhere no distance
        @test all(sum(values(c)) == 6 for c in values(report["comparison_status_counts"]))
    end

    @testset "a line without a record is one whose record says nothing" begin
        th = _SG._SPATIAL_DEFAULT_THRESHOLDS
        for length in (nothing, "x", -1.0, 0.0, 1.0, 50.0, 94.0, 95.0, 99.0, 100.0, 101.0, 300.0, 1e3, 1e6),
            chord in (nothing, 0.0, 1.0, 100.0), meta in (nothing, Dict{String,Any}())
            line = _sg_branch("a", "b"; length=length)
            meta === nothing || (line["meta"] = meta)
            _SG._has_plain_length(line, _SG._spatial_length(length), chord, th) || continue
            record = _SG._spatial_line_context("l", line, chord, "indeterminate", th)
            @test isempty(record["contexts"])
            @test record["comparison_length_m"] == length
            @test record["chord_check"]["status"] == (chord === nothing ? "indeterminate" : "passed")
            @test all(record[k]["status"] == "inapplicable" for k in
                      ("route_length_check", "physical_route_check", "declared_physical_check"))
        end
    end

    @testset "the bus graph" begin
        net = _sg_net(["a" => 0.0, "b" => 1.0, "c" => 2.0, "d" => 3.0, "e" => 4.0, "f" => 5.0])
        net["line"] = Dict{String,Any}("ab" => _sg_branch("a", "b"), "loop" => _sg_branch("a", "a"),
            "away" => _sg_branch("a", "z"), "null" => nothing)
        net["switch"] = Dict{String,Any}("bc" => _sg_branch("b", "c"; open_switch=nothing),
            "cd" => _sg_branch("c", "d"; open_switch=true), "de" => _sg_branch("d", "e"; open_switch=false))
        net["transformer"] = Dict{String,Any}("n_winding" => Dict{String,Any}("t" => _sg_record(
            windings=Any[_sg_record(bus=b, terminal_map=Any["1"]) for b in ("e", "f", "e")])))
        net["load"] = Dict{String,Any}("l1" => _sg_record(bus="b"), "l2" => _sg_record(bus="b"),
            "l3" => _sg_record(bus="z"))
        graph = _SG._SpatialGraph(net, Dict("b" => "LV"), 1)
        @test [b.kind for b in graph.branches] == [:line, :switch, :switch, :switch, :transformer]
        @test graph.n_invalid == 3              # loop, away and null
        contexts = Dict(id => _SG._bus_context(graph, id) for id in keys(net["bus"]))
        # An open switch joins nothing; one of unknown state joins only possibly.
        @test Dict(id => c["certain_component"] for (id, c) in contexts) ==
              Dict("a" => "a", "b" => "a", "c" => "c", "d" => "d", "e" => "d", "f" => "d")
        @test Dict(id => c["possible_component"] for (id, c) in contexts) ==
              Dict("a" => "a", "b" => "a", "c" => "a", "d" => "d", "e" => "d", "f" => "d")
        b = contexts["b"]
        @test b["voltage_tier"] == "LV"
        @test b["attachments"] == Dict("load" => 2)
        @test b["n_incident_branches"] == 2
        @test only(b["incident_branches"])["component_id"] == "ab"
        @test b["incident_branches_truncated"]
        transformer = only(contexts["f"]["incident_branches"])
        @test transformer["kind"] == "transformer:n_winding"
        @test [p["bus"] for p in transformer["ports"]] == ["e", "f", "e"]
        @test contexts["e"]["n_incident_branches"] == 2     # the transformer counts once
    end

    @testset "a sound line costs no record, whatever the size of the network" begin
        # A straight feeder with one bus every 100 m and a load at each. All lengths agree
        # with the distances, so nothing is reported.
        function feeder(n)
            net = _sg_net([string(k; pad=5) => 100.0k for k in 1:n])
            for k in 2:n
                a, b = string(k - 1; pad=5), string(k; pad=5)
                net["line"][b] = _sg_branch(a, b; length=100.0)
            end
            net["load"] = Dict{String,Any}(id => _sg_record(bus=id, terminal_map=Any["1"]) for id in keys(net["bus"]))
            return net
        end
        allocated(net) = (_sg_report(net); @allocated _sg_report(net))
        small, large = feeder(1000), feeder(2000)
        @test _sg_report(large)["length_context"]["comparison_status_counts"]["chord_check"]["passed"] == 1999
        # Twice the network, about twice the allocations; the rest is for growing vectors.
        @test allocated(large) <= SPATIAL_DOUBLING_BOUND * allocated(small)
        # A faulty length costs the record of its line and of nothing else.
        one, all_faulty = deepcopy(small), deepcopy(small)
        one["line"]["00500"]["length"] = 40.0
        foreach(l -> l["length"] = 40.0, values(all_faulty["line"]))
        extra(net) = allocated(net) - allocated(small)
        @test extra(one) <= extra(all_faulty) / 100
    end

    @testset "a review item lists the devices of its own buses" begin
        net = _sg_net(["a" => 0.0, "b" => 100.0, "c" => 200.0])
        net["line"] = Dict{String,Any}("ab" => _sg_branch("a", "b"; length=100.0),
            "bc" => _sg_branch("b", "c"; length=100.0), "ac" => _sg_branch("a", "c"; length=200.0))
        net["load"] = Dict{String,Any}("mid" => _sg_record(bus="b", terminal_map=Any["1"]))
        items = _sg_report(net)["cleanup_review"]["items"]
        evidence = only(i for i in items if i["code"] == "S.DIRECT_ALONGSIDE_SERIES_PATH")["interpretation_evidence"]
        middle = only(evidence["intermediate_buses"])
        @test middle["bus_id"] == "b"
        @test only(middle["attachments"])["component_id"] == "mid"
        # The lengths agree with the distances, and the evidence still gives them.
        @test evidence["direct"]["length_context"]["declared_length_m"] == 200.0
        @test [s["length_context"]["declared_length_m"] for s in evidence["series"]] == [100.0, 100.0]
    end
end

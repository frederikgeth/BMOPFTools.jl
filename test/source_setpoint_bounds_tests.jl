# test/source_setpoint_bounds_tests.jl
#
# W.PRE.SOURCE_VOLTAGE_OOB and W.DOM.SOURCE_V_NEAR_BOUND compare a source's
# setpoint with the bus bound of the terminal it fixes, whatever the order of
# the source's terminal map. Every expected outcome is read off the case by
# hand; the permutation cases use the invariance itself: reordering the
# entries of a source together with its map does not change the network.

using Test, BMOPFTools, JSON3

const _SSB_OOB = "W.PRE.SOURCE_VOLTAGE_OOB"
const _SSB_NEAR = "W.DOM.SOURCE_V_NEAR_BOUND"

_ssb_bus(names; kw...) = merge(Dict{String,Any}("terminal_names" => collect(names)),
    Dict{String,Any}(string(k) => v for (k, v) in kw))
_ssb_source(map, vm; bus="src") = Dict{String,Any}("bus" => bus,
    "terminal_map" => collect(map), "v_magnitude" => collect(Float64, vm),
    "v_angle" => zeros(length(vm)))
_ssb_net(bus, source) = Dict{String,Any}(
    "bus" => Dict{String,Any}("src" => bus),
    "voltage_source" => Dict{String,Any}("vs" => source))

function _ssb_run(pass, net, code)
    findings = Finding[]
    result = pass(net, findings)
    filter(f -> f.code == code, findings), result
end
_ssb_oob(net) = first(_ssb_run(infeasibility_preflight, net, _SSB_OOB))
_ssb_near(net) = first(_ssb_run(domain_rules_check, net, _SSB_NEAR))
_ssb_section(net) = infeasibility_preflight(net, Finding[])["source_setpoints"]
_ssb_terminals(findings) = [f.detail["terminal"] for f in findings]

# All orders of a vector.
_ssb_orders(v) = length(v) <= 1 ? [collect(v)] :
    [vcat(v[i], rest) for i in eachindex(v) for rest in _ssb_orders(vcat(v[1:i-1], v[i+1:end]))]

@testset "Source setpoints against bus bounds, by terminal" begin
    abcn = ("a", "b", "c", "n")

    @testset "the neutral's 0 V is not a phase voltage" begin
        source = _ssb_source(abcn, (230, 230, 230, 0))
        for vmin in (216.0, fill(216.0, 3))
            net = _ssb_net(_ssb_bus(abcn; v_min=vmin), source)
            @test isempty(_ssb_oob(net))
            @test _ssb_section(net)["n_unassessed"] == 0
        end
        # A scalar still applies to every phase terminal.
        net = _ssb_net(_ssb_bus(abcn; v_min=231.0), source)
        @test _ssb_terminals(_ssb_oob(net)) == ["a", "b", "c"]
        # 230 V is mid-band in [200, 260]; the neutral's 0 V is not "near v_min",
        # also when the source lists its neutral first.
        for s in (source, _ssb_source(("n", "a", "b", "c"), (0, 230, 230, 230)))
            net = _ssb_net(_ssb_bus(abcn; v_min=fill(200.0, 3), v_max=fill(260.0, 3)), s)
            @test isempty(_ssb_near(net))
        end
    end

    @testset "neutral found from its role, not its name or position" begin
        # Neutral first in the bus and labeled "4": bounds still cover 1, 2, 3.
        net = _ssb_net(_ssb_bus(("4", "1", "2", "3"); v_min=[216.0, 231.0, 216.0]),
                       _ssb_source(("1", "2", "3", "4"), (230, 230, 230, 0)))
        net["terminal_conventions"] = Dict{String,Any}(
            "phase" => ["1", "2", "3"], "neutral" => ["4"], "earth" => String[])
        @test _ssb_terminals(_ssb_oob(net)) == ["2"]
        # A protective-earth terminal has no bound entry either.
        net = _ssb_net(_ssb_bus(("pe", "a", "b", "n"); v_max=[240.0, 229.0]),
                       _ssb_source(("a", "b", "n", "pe"), (230, 230, 0, 0)))
        net["terminal_conventions"] = Dict{String,Any}(
            "phase" => ["a", "b"], "neutral" => ["n"], "earth" => ["pe"])
        @test _ssb_terminals(_ssb_oob(net)) == ["b"]
        # The `neutral_terminal` field of a bus names its neutral as well.
        net = _ssb_net(_ssb_bus(("1", "2", "4"); neutral_terminal="4", v_min=[216.0, 231.0]),
                       _ssb_source(("4", "2", "1"), (0, 230, 230)))
        @test _ssb_terminals(_ssb_oob(net)) == ["2"]
        # A second neutral-role terminal has its own entry in a bound vector, as
        # in the OPF build; a scalar phase limit does not reach it.
        two = ("a", "b", "n", "N")
        source = _ssb_source(two, (230, 230, 0, 0))
        @test _ssb_terminals(_ssb_oob(_ssb_net(_ssb_bus(two; v_min=[216.0, 216.0, 1.0]), source))) == ["N"]
        @test isempty(_ssb_oob(_ssb_net(_ssb_bus(two; v_min=216.0), source)))
        # 0 V on that neutral is its normal value, not one near its lower bound.
        @test isempty(_ssb_near(_ssb_net(
            _ssb_bus(two; v_min=[200.0, 200.0, 0.0], v_max=[260.0, 260.0, 10.0]), source)))
    end

    @testset "source map order does not matter" begin
        vm = Dict("a" => 230.0, "b" => 235.0, "c" => 240.0, "n" => 0.0)
        # Only b breaks its own limit. By map position, [c, a, b] would compare
        # 240, 230, 235 with 230, 234, 240 and name the wrong conductor.
        bad = _ssb_bus(abcn; v_max=[230.0, 234.0, 240.0])
        good = _ssb_bus(abcn; v_min=[230.0, 235.0, 240.0], v_max=[230.0, 235.0, 240.0])
        details = map(_ssb_orders(collect(abcn))) do order
            source = _ssb_source(order, [vm[t] for t in order])
            @test isempty(_ssb_oob(_ssb_net(good, source)))   # setpoint equal to both limits
            only(_ssb_oob(_ssb_net(bad, source))).detail
        end
        @test length(details) == 24
        @test allequal(details)
        @test details[1]["terminal"] == "b"
        @test details[1]["phase"] == 2
        @test details[1]["vm"] == 235.0
        @test details[1]["v_max"] == 234.0
        @test details[1]["v_min"] === nothing

        # Same case for the margin check: only c (240 of [200, 241]) is within
        # 5 % of its band; a and b sit mid-band.
        near = _ssb_bus(abcn; v_min=fill(200.0, 3), v_max=[260.0, 270.0, 241.0])
        for order in _ssb_orders(collect(abcn))
            source = _ssb_source(order, [vm[t] for t in order])
            f = only(_ssb_near(_ssb_net(near, source)))
            @test (f.detail["terminal"], f.detail["phase"], f.detail["bound"]) == ("c", 3, 241.0)
        end
    end

    @testset "sources on some of the bus terminals" begin
        bus = _ssb_bus(abcn; v_min=[240.0, 216.0, 231.0])
        found(map, vm) = [(f.detail["terminal"], f.detail["phase"])
                          for f in _ssb_oob(_ssb_net(bus, _ssb_source(map, vm)))]
        @test isempty(found(("b",), (230,)))
        @test found(("c",), (230,)) == [("c", 3)]
        @test isempty(found(("b", "n"), (230, 0)))
        @test found(("c", "b"), (230, 230)) == [("c", 3)]
        @test found(("c", "a", "n"), (230, 230, 0)) == [("a", 1), ("c", 3)]
        # v_magnitude may omit a trailing grounded neutral.
        @test found(("c", "a", "n"), (230, 250)) == [("c", 3)]
    end

    @testset "what cannot be matched is listed, not guessed" begin
        reasons(net) = sort([u["reason"] for u in _ssb_section(net)["unassessed"]])
        integrity(net) = [f.code for f in first(_ssb_run(integrity_check, net, "W.INT.DIM_MISMATCH"))]
        good = _ssb_source(abcn, (230, 230, 230, 0))
        # One bound entry per terminal instead of per phase: refused by the OPF.
        net = _ssb_net(_ssb_bus(abcn; v_min=[231.0, 216.0, 216.0, 0.0], v_max=fill(229.0, 3)), good)
        @test reasons(net) == ["v_min_length_mismatch"]
        @test _ssb_terminals(_ssb_oob(net)) == ["a", "b", "c"]   # v_max is still compared
        @test !isempty(integrity(net))
        net = _ssb_net(_ssb_bus(abcn; v_min=[231.0]), good)
        @test reasons(net) == ["v_min_length_mismatch"]
        @test isempty(_ssb_oob(net))
        @test !isempty(integrity(net))

        bus = _ssb_bus(abcn; v_min=fill(231.0, 3))
        @test reasons(_ssb_net(bus, _ssb_source(("a", "z"), (230, 230)))) == ["terminal_not_on_bus"]
        @test reasons(_ssb_net(bus, _ssb_source(("a",), (230, 230)))) ==
              ["v_magnitude_longer_than_terminal_map"]
        @test reasons(_ssb_net(bus, _ssb_source(abcn, (230,)))) ==
              ["v_magnitude_shorter_than_terminal_map"]
        @test reasons(_ssb_net(bus, _ssb_source(("a", "n"), (NaN, 0)))) == ["v_magnitude_not_finite"]
        @test reasons(_ssb_net(bus, _ssb_source(("a",), (230,); bus="gone"))) == ["unknown_bus"]
        @test reasons(_ssb_net(_ssb_bus(abcn; v_max=["x", "y", "z"]), good)) == ["v_max_not_numeric"]
        net = _ssb_net(_ssb_bus(abcn; v_max=[229.0, NaN, 260.0]), good)
        @test reasons(net) == ["v_max_has_nan"]
        @test _ssb_terminals(_ssb_oob(net)) == ["a"]
        # An omitted trailing neutral needs no setpoint.
        @test isempty(reasons(_ssb_net(bus, _ssb_source(abcn, (240, 240, 240)))))
        source = _ssb_source(("a",), (230,)); delete!(source, "v_magnitude")
        @test reasons(_ssb_net(bus, source)) == ["v_magnitude_missing"]
        source = _ssb_source(("a",), (230,)); delete!(source, "terminal_map")
        @test reasons(_ssb_net(bus, source)) == ["terminal_map_missing_or_malformed"]

        net = _ssb_net(bus, good)
        @test _ssb_section(net)["status"] == "assessed"
        net["terminal_conventions"] = "abc"
        section = _ssb_section(net)
        @test section["status"] == "not_assessed"
        @test section["reason"] == "terminal_roles_unresolved"
        @test isempty(_ssb_near(net))
    end

    @testset "neighbor bounds follow the branch's terminal maps" begin
        # The line lands source terminals a, b, c on the neighbor's z, x, y.
        # Bounds are in the neighbor's order x, y, z; only z (fed by a) is near
        # a bound: 230 V against [200, 231].
        net = _ssb_net(_ssb_bus(("a", "b", "c")), _ssb_source(("a", "b", "c"), (230, 230, 230)))
        net["bus"]["nb"] = _ssb_bus(("x", "y", "z");
            v_min=fill(200.0, 3), v_max=[260.0, 260.0, 231.0])
        for (from, to, tf, tt) in (("src", "nb", ["a", "b", "c"], ["z", "x", "y"]),
                                   ("nb", "src", ["x", "y", "z"], ["b", "c", "a"]))
            net["line"] = Dict{String,Any}("l" => Dict{String,Any}("bus_from" => from,
                "bus_to" => to, "terminal_map_from" => tf, "terminal_map_to" => tt))
            f = only(_ssb_near(net))
            @test (f.detail["bus"], f.detail["terminal"], f.detail["phase"]) == ("nb", "z", 3)
        end
        # A single-phase tap that does not carry a reaches no tight bound.
        net["line"]["l"] = Dict{String,Any}("bus_from" => "src", "bus_to" => "nb",
            "terminal_map_from" => ["b"], "terminal_map_to" => ["x"])
        @test isempty(_ssb_near(net))
    end

    @testset "evidence serializes" begin
        net = _ssb_net(_ssb_bus(abcn; v_max=[260.0, 229.0, 260.0]),
                       _ssb_source(("c", "a", "b"), (230, 230, 230)))
        f = only(_ssb_oob(net))
        @test f.severity == WARNING
        @test (f.component_type, f.component_id) == (:voltage_source, "vs")
        detail = JSON3.read(JSON3.write(BMOPFTools._finding_to_json(f)), Dict{String,Any})["detail"]
        @test detail == Dict{String,Any}("source" => "vs", "bus" => "src", "terminal" => "b",
            "phase" => 2, "vm" => 230.0, "v_min" => nothing, "v_max" => 229.0)
        section = JSON3.read(JSON3.write(_ssb_section(net)), Dict{String,Any})
        @test section["violations"] == [detail]
    end
end

# The checks of terminal roles, terminal maps and terminal usage on the network tables.
# Expected values are worked out by hand on a source bus "s" and a load bus "x", both
# with the terminals a, b, c and n, joined by one line. Each case makes one edit.

const _TR = BMOPFTools

_tr_record(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
_tr_branch(from=["a", "b", "c", "n"], to=from) = _tr_record(bus_from="s", bus_to="x",
    terminal_map_from=Any[from...], terminal_map_to=Any[to...])
_tr_device(map, configuration=nothing) = (d = _tr_record(bus="x", terminal_map=Any[string(t) for t in map]);
    configuration === nothing || (d["configuration"] = configuration); d)

_tr_net() = _tr_record(
    terminal_conventions=_tr_record(phase=Any["a", "b", "c"], neutral=Any["n"], earth=Any[]),
    bus=_tr_record(s=_tr_record(terminal_names=Any["a", "b", "c", "n"]),
                   x=_tr_record(terminal_names=Any["a", "b", "c", "n"])),
    line=_tr_record(l=_tr_branch()),
    voltage_source=_tr_record(v=_tr_record(bus="s", terminal_map=Any["a", "b", "c", "n"])),
    load=_tr_record(d=_tr_device("abcn", "WYE")),
    shunt=_tr_record(h=_tr_record(bus="x", terminal_map=Any["n"], G_1_1=0.1)))

function _tr_edited(edit!)
    net = _tr_net(); edit!(net); net
end
function _tr_codes(edit!)
    findings = _TR.Finding[]
    _TR.spec_conformance_check(_tr_edited(edit!), findings)
    sort!([(f.code, f.component_id) for f in findings])
end
function _tr_usage(edit!; kw...)
    findings = _TR.Finding[]
    result = _TR._check_terminal_conventions(_tr_edited(edit!), findings, Ref(0); kw...)
    result, findings
end

@testset "Terminal roles and maps on the tables" begin
    load(map, configuration=nothing) = n -> n["load"]["d"] = _tr_device(map, configuration)

    @testset "maps that suit their configuration raise nothing" begin
        @test isempty(_tr_codes(identity))
        for (map, configuration) in (("an", "SINGLE_PHASE"), ("abc", "DELTA"), ("abcn", "WYE"),
                                     ("ab", nothing), ("a", nothing))
            @test isempty(_tr_codes(load(map, configuration)))
        end
        # The neutral alone is a legitimate shunt, and a subset of phases a legitimate line.
        @test isempty(_tr_codes(n -> n["line"]["l"] = _tr_branch(["a", "n"])))
    end

    @testset "loads" begin
        order = ("I.TMAP.PERMUTED_ORDER", "d")
        misplaced = ("E.TMAP.PHASE_TO_NEUTRAL", "d")
        arity = ("W.SPEC.CONFIG_ARITY", "d")
        @test _tr_codes(load("na", "SINGLE_PHASE")) == [order]
        @test _tr_codes(load("ab", "SINGLE_PHASE")) == [("I.SPEC.LOAD_PHASE_TO_PHASE", "d")]
        @test _tr_codes(load("abc", "WYE")) == [arity]
        @test _tr_codes(load("abn", "DELTA")) == [("E.SPEC.DELTA_HAS_NEUTRAL", "d"), misplaced]
        @test _tr_codes(load("n")) == [misplaced]
        @test _tr_codes(load("aa", "SINGLE_PHASE")) ==
            [("E.SPEC.DUPLICATE_TERMINAL", "d"), ("I.SPEC.LOAD_PHASE_TO_PHASE", "d"), order]
        @test _tr_codes(load("abcn", "STAR")) == [("W.SPEC.BAD_CONFIG", "d")]
        # An earth conductor in the map.
        earthed(n) = (n["terminal_conventions"]["earth"] = Any["n"]; n["terminal_conventions"]["neutral"] = Any[])
        @test ("E.TMAP.DEVICE_ROLES", "d") in _tr_codes(earthed)
    end

    @testset "lines, switches and shunts" begin
        line(from, to) = n -> n["line"]["l"] = _tr_branch(from, to)
        crossed = ("I.TMAP.CROSS_PHASE_LINE", "l"); order = ("I.TMAP.PERMUTED_ORDER", "l")
        joined = ("E.TMAP.PHASE_TO_NEUTRAL", "l")
        # A phase on another phase is transposed wiring; on the neutral it is an error.
        @test _tr_codes(line(["a", "b"], ["b", "c"])) == [crossed]
        @test _tr_codes(line(["a", "b"], ["b", "a"])) == [crossed, order]
        @test _tr_codes(line(["a", "b"], ["a", "n"])) == [joined, crossed]
        @test _tr_codes(line(["b", "a"], ["b", "a"])) == [order, order]     # both ends
        @test _tr_codes(n -> n["switch"] = _tr_record(w=_tr_branch(["a"], ["n"]))) ==
            [("E.TMAP.PHASE_TO_NEUTRAL", "w"), ("I.TMAP.CROSS_PHASE_LINE", "w")]
        # A label without a role leaves the connection unassessed at that end.
        extra(n) = (push!(n["bus"]["x"]["terminal_names"], "q"); line(["a"], ["q"])(n))
        @test _tr_codes(extra) == [crossed, ("W.TMAP.CONNECTION_UNASSESSED", "l")]

        # A shunt entry counts when the map covers it and its key is canonical.
        entry(key, value) = n -> n["shunt"]["h"][key] = value
        outside = [("W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP", "h")]
        for key in ("B_1_2", "G_2_2", "G_0_0", "G_01_1", "B_0_1")
            @test _tr_codes(entry(key, 1.0)) == outside
            @test isempty(_tr_codes(entry(key, 0.0)))
        end
        @test isempty(_tr_codes(entry("B_1_1", 1.0)))
        @test _tr_codes(n -> n["shunt"]["h"]["terminal_map"] = Any["b", "a"]) == [("I.TMAP.PERMUTED_ORDER", "h")]
    end

    @testset "terminal usage" begin
        # 8 bus terminals; 8 line, 4 source, 4 load and 1 shunt references.
        result, findings = _tr_usage(identity)
        summary = result["usage_summary"]
        @test summary["by_reference_status"] == Dict("declared" => 8, "resolved" => 17)
        @test summary["by_component_type"] ==
            Dict("bus" => 8, "line" => 8, "voltage_source" => 4, "load" => 4, "shunt" => 1)
        @test summary["n_references"] == 25
        @test isempty(findings) && isempty(result["unused_labels"])
        # Resolved references first, by path: line before load.
        paths(r) = [w["path"] for w in r["usage_witnesses"]]
        @test paths(first(_tr_usage(identity; witness_limit=9))) ==
            [["/line/l/terminal_map_$side/$k" for side in ("from", "to") for k in 0:3]; "/load/d/terminal_map/0"]
        @test paths(first(_tr_usage(identity; witness_limit=18)))[end] == "/bus/s/terminal_names/0"

        # A bus names two of its own terminals: resolved references, and the first by path.
        named(n) = merge!(n["bus"]["x"], _tr_record(neutral_terminal="n", perfectly_grounded_terminals=Any["n"]))
        result, findings = _tr_usage(named; witness_limit=3)
        @test result["usage_summary"]["by_reference_status"] == Dict("declared" => 8, "resolved" => 19)
        @test paths(result) == ["/bus/x/neutral_terminal", "/bus/x/perfectly_grounded_terminals/0",
                                "/line/l/terminal_map_from/0"]
        @test isempty(findings)

        # One wrong terminal and one wrong bus; the other references of both elements count.
        result, _ = _tr_usage(n -> (n["load"]["d"]["terminal_map"][1] = "z"; n["shunt"]["h"]["bus"] = "gone"); witness_limit=2)
        @test result["usage_summary"]["by_reference_status"] ==
            Dict("declared" => 8, "resolved" => 15, "unknown_terminal" => 1, "unknown_bus" => 1)
        @test paths(result) == ["/shunt/h/terminal_map/0", "/load/d/terminal_map/0"]

        # Terminal names that are not all strings leave the references to that bus open.
        result, _ = _tr_usage(n -> n["bus"]["x"]["terminal_names"][4] = 4)
        @test result["status"] == "indeterminate"
        @test result["unassessed_paths"] == ["/bus/x/terminal_names"]
        @test result["usage_summary"]["by_reference_status"] == Dict("declared" => 7, "resolved" => 8, "unassessed" => 9)
        # So does a bus block that is not an object.
        result, _ = _tr_usage(n -> n["bus"] = nothing)
        @test "/bus" in result["unassessed_paths"] && result["status"] == "indeterminate"

        # A label in no role list: once per bus, line end, source and load.
        _, findings = _tr_usage(n -> filter!(!=("c"), n["terminal_conventions"]["phase"]))
        detail = only(findings).detail
        @test (only(findings).code, detail["labels"], detail["buses"], detail["n_usage"]) ==
            ("W.CONV.TERMINAL_UNCLASSIFIED", ["c"], ["s", "x"], 6)
    end

    @testset "the neutral that a bus names" begin
        conflict(edit!) = [f.detail["reason"] for f in last(_tr_usage(edit!)) if f.code == "E.CONV.BUS_ROLE_CONFLICT"]
        names(neutral) = n -> n["bus"]["x"]["neutral_terminal"] = neutral
        @test isempty(conflict(names("n")))
        @test conflict(names("a")) == ["not_declared_neutral"]
        @test conflict(names("z")) == ["unknown_terminal"]
        @test conflict(names(nothing)) == ["metadata_shape"]        # the bus has a neutral
        three_wire(n) = n["bus"]["y"] = _tr_record(terminal_names=Any["a", "b"], neutral_terminal=nothing)
        @test isempty(conflict(three_wire))
        two(n) = (push!(n["bus"]["x"]["terminal_names"], "m"); push!(n["terminal_conventions"]["neutral"], "m"))
        @test [f.component_id for f in last(_tr_usage(two)) if f.code == "W.CONV.MULTIPLE_NEUTRALS"] == ["x"]
    end
end

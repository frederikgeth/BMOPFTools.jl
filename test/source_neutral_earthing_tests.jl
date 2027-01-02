# The earthing evidence of `analyze` for the neutral of a voltage-source bus. The solvers
# hold it at 0 V whether or not the bus lists it in `perfectly_grounded_terminals`, so a
# neutral section that reaches it is not floating. Expected values follow from which buses
# a case joins, or come from the same case with the neutral listed.

using JSON3

const _NE = Dict{String,Any}
const _NE_NAMES = ["a", "b", "c", "n"]
_ne_bus(names=_NE_NAMES; listed=String[]) = _NE("terminal_names" => names, "perfectly_grounded_terminals" => listed)
function _ne_line(from, to, map)
    line = _NE("bus_from" => from, "bus_to" => to, "terminal_map_from" => map, "terminal_map_to" => map, "length" => 1.0)
    for k in eachindex(map)
        line["R_series_$(k)_$k"], line["X_series_$(k)_$k"] = 0.1, 0.1
    end
    return line
end
_ne_load(bus, map=["a", "n"]) = _NE("bus" => bus, "terminal_map" => map, "configuration" => "SINGLE_PHASE",
    "p_nom" => [1e3], "q_nom" => [3e2])
# A source at `s`, listing its phases only, a four-wire line to `m`, and a load there.
function _ne_case(names=_NE_NAMES; listed=String[], load=names[[1, 4]], conventions=true)
    net = _NE("bus" => _NE("s" => _ne_bus(names; listed), "m" => _ne_bus(names)),
        "voltage_source" => _NE("v" => _NE("bus" => "s", "terminal_map" => names[1:3],
            "v_magnitude" => fill(230.0, 3), "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "line" => _NE("x" => _ne_line("s", "m", names)), "load" => _NE("l" => _ne_load("m", load)))
    conventions && (net["terminal_conventions"] = _NE("phase" => names[1:3], "neutral" => [names[4]], "earth" => String[]))
    return net
end
# Two more buses `p` and `q` with a neutral of their own, behind a three-wire line.
function _ne_second_section(net)
    net["bus"]["p"], net["bus"]["q"] = _ne_bus(), _ne_bus()
    net["line"]["y"], net["line"]["z"] = _ne_line("m", "p", ["a", "b", "c"]), _ne_line("p", "q", _NE_NAMES)
    net["load"]["k"] = _ne_load("q")
    return net
end
# The same two buses behind an isolating transformer.
function _ne_transformer(net)
    delete!(_ne_second_section(net)["line"], "y")
    net["transformer"] = _NE("single_phase" => _NE("t" => _NE("bus_from" => "m", "bus_to" => "p",
        "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"], "v_nom_from" => 230.0, "v_nom_to" => 230.0,
        "s_rating" => 1e4, "r_series_from" => 0.1, "x_series_from" => 0.1)))
    return net
end

const _NE_CODES = ("E.PROV.FLOATING_NEUTRAL", "W.PROV.FLOATING_NEUTRAL", "W.PROV.IMPLICIT_GROUNDING",
    "W.PROV.NEUTRAL_EARTH_RETURN_ONLY", "I.PROV.WYE_NEUTRAL_UNGROUNDED", "I.PROV.KRON_REDUCIBLE", "E.INT.NO_VOLTAGE_REFERENCE")
_ne_findings(net) = [f for f in analyze(net).findings if f.code in _NE_CODES]
_ne_codes(net) = [f.code for f in _ne_findings(net)]
_ne_grounding(net) = analyze(net).results[:provenance]["grounding"]

@testset "Source neutral in the earthing evidence" begin
    @testset "a section that reaches the source is not floating" begin
        for load in (["a", "n"], ["a", "b"])          # the neutral used and unused
            net, listed = _ne_case(; load), _ne_case(; load, listed=["n"])
            before = deepcopy(net)
            @test isempty(_ne_findings(net))
            @test net == before
            grounding = _ne_grounding(net)
            @test grounding["n_floating"] == 0 && isempty(grounding["floating_components"])
            @test grounding["n_grounding_points"] == 1 && grounding["n_neutral_components"] == 1
            @test isequal(grounding, _ne_grounding(listed))
            zones(x) = analyze(x).results[:provenance]["earthing_zones"]
            @test isequal(zones(net), zones(listed))
            @test [(e["bus"], e["impedance_ohm"]) for e in only(zones(net))["neutral_earths"]] == [("s", 0.0)]
        end
    end

    @testset "another section without a source still is" begin
        for build in (_ne_second_section, _ne_transformer)
            found = [f for f in _ne_findings(build(_ne_case())) if endswith(f.code, "FLOATING_NEUTRAL")]
            @test only(found).code == "E.PROV.FLOATING_NEUTRAL"
            @test only(found).detail["buses"] == ["p", "q"] && only(found).detail["used"]
            @test _ne_grounding(build(_ne_case()))["floating_components"] == [["p", "q"]]
        end
        unused = _ne_second_section(_ne_case())
        unused["load"]["k"] = _ne_load("q", ["a", "b"])
        # Nothing ties that neutral to earth, so it also has no voltage reference.
        @test sort(_ne_codes(unused)) == ["E.INT.NO_VOLTAGE_REFERENCE", "W.PROV.FLOATING_NEUTRAL"]
    end

    @testset "a source bus without a neutral holds none" begin
        net = _ne_second_section(_ne_case(load=["a", "b"]))
        net["bus"]["s"] = _ne_bus(["a", "b", "c"])
        net["line"]["x"] = _ne_line("s", "m", ["a", "b", "c"])
        found = [(f.code, f.detail["buses"]) for f in _ne_findings(net) if endswith(f.code, "FLOATING_NEUTRAL")]
        @test sort(found) == [("E.PROV.FLOATING_NEUTRAL", ["p", "q"]), ("W.PROV.FLOATING_NEUTRAL", ["m"])]
    end

    @testset "numbered terminals" begin
        numbers = ["1", "2", "3", "4"]
        @test isempty(_ne_findings(_ne_case(numbers)))
        @test _ne_grounding(_ne_case(numbers))["n_grounding_points"] == 1
        # Without declared roles "4" is no neutral, for the solvers either, so nothing
        # holds it: no grounding point is counted, and it has no reference to earth.
        plain = _ne_case(numbers; conventions=false, load=["1", "2"])
        @test _ne_grounding(plain)["n_grounding_points"] == 0
        @test "E.INT.NO_VOLTAGE_REFERENCE" in _ne_codes(plain)
    end

    @testset "no branch carries a neutral" begin
        net = _ne_case()
        net["line"]["x"] = _ne_line("s", "m", ["a", "b", "c"])
        found = only(f for f in _ne_findings(net) if f.code == "W.PROV.IMPLICIT_GROUNDING")
        net["load"]["k"] = _ne_load("s")
        again = only(f for f in _ne_findings(net) if f.code == "W.PROV.IMPLICIT_GROUNDING")
        @test found.detail["buses"] == again.detail["buses"] == ["m"]
        delete!(net["load"], "l")
        @test !("W.PROV.IMPLICIT_GROUNDING" in _ne_codes(net))
    end

    @testset "the star point of a winding at the source" begin
        net = _ne_case()
        net["bus"]["d"] = _ne_bus(["a", "b", "c"])
        unit(bus) = _NE("wye_delta" => _NE("t" => _NE("bus_from" => bus, "bus_to" => "d",
            "terminal_map_from" => _NE_NAMES, "terminal_map_to" => ["a", "b", "c"], "v_nom_from" => 400.0,
            "v_nom_to" => 400.0, "s_rating" => 1e4, "r_series_from" => 0.1, "x_series_from" => 0.1)))
        net["transformer"] = unit("s")
        @test !("I.PROV.WYE_NEUTRAL_UNGROUNDED" in _ne_codes(net))
        net["transformer"] = unit("m")
        @test only(f for f in _ne_findings(net) if f.code == "I.PROV.WYE_NEUTRAL_UNGROUNDED").detail["bus"] == "m"
    end

    @testset "what the case lists stays visible" begin
        # Kron reduction treats only a listed neutral as an exact ground.
        net = _ne_case()
        net["bus"]["m"]["perfectly_grounded_terminals"] = ["n"]
        @test !("I.PROV.KRON_REDUCIBLE" in _ne_codes(net)) && !_ne_grounding(net)["all_perfectly_grounded"]
        net["bus"]["s"]["perfectly_grounded_terminals"] = ["n"]
        @test "I.PROV.KRON_REDUCIBLE" in _ne_codes(net) && _ne_grounding(net)["all_perfectly_grounded"]
        # The earth point says that the source holds it.
        points = analyze(_ne_case()).results[:provenance]["earth_points"]["points"]
        source = only(only(p for p in points if p["bus"] == "s")["sources"])
        @test source["kind"] == "voltage_source" && source["pinned_neutral"]
    end

    @testset "tables and JSON" begin
        for net in (_ne_case(), _ne_second_section(_ne_case()), _ne_transformer(_ne_case()))
            net = parse_bmopf(JSON3.write(net); from_string=true)
            function run(input)
                findings = Finding[]
                grounding = BMOPFTools._with_analysis_memo(() ->
                    BMOPFTools._grounding_analysis(BMOPFTools._earthing(input), findings))
                return grounding, [(f.code, f.message, f.detail) for f in findings]
            end
            tables = BMOPFTools.NetworkTables(net)
            @test isequal(run(net), run(tables))
            grounding = _ne_grounding(net)
            @test JSON3.read(JSON3.write(grounding), Dict{String,Any}) == grounding
        end
    end

    if _HAS_JUMP_IPOPT
        @testset "solve_pf holds the neutral at 0 V" begin
            for net in (_ne_case(), _ne_case(["1", "2", "3", "4"]))
                result = solve_pf(net; optimizer=Ipopt.Optimizer)
                @test result["termination_status"] in SOLVED_STATUSES
                held = result["bus"]["s"][net["bus"]["s"]["terminal_names"][4]]
                @test hypot(held["vr"], held["vi"]) <= ORACLE_PF_ATOL_V
            end
            # Where the finding stays, the solver has no way back for the load current.
            for net in (_ne_second_section(_ne_case()), _ne_case(["1", "2", "3", "4"]; conventions=false))
                @test_throws ArgumentError solve_pf(net; optimizer=Ipopt.Optimizer)
            end
        end
    end
end

# The neutral of a voltage-source bus in the deck of `to_dss`. The solvers hold it at 0 V
# whether or not the bus lists it in `perfectly_grounded_terminals`; the deck must ground
# it. The comparison with OpenDSS is in dss_source_neutral_opendss_tests.jl, which uses the
# cases of this file. `_RL` and the `_rl_*` builders are in dss_regulator_links_tests.jl.

# Four terminals, the neutral last, with the roles declared.
_sn_case(names, buses, sources, records) = merge(_RL("bus" => _RL(buses), "voltage_source" => _RL(sources),
    "terminal_conventions" => _RL("phase" => names[1:3], "neutral" => names[4:end], "earth" => String[])), records)
_sn_source(bus, map, rank=eachindex(map)) = _RL("bus" => bus, "terminal_map" => map, "cost" => fill(1.0, length(map)),
    "v_magnitude" => fill(7200.0, length(map)), "v_angle" => [(0.0, -2pi / 3, 2pi / 3)[k] for k in rank])
# A line with coupled conductors, in Ω.
function _sn_line(from, to, map)
    line = merge(_rl_line(from, to, "", 0.0), _RL("terminal_map_from" => map, "terminal_map_to" => map))
    for i in eachindex(map), j in eachindex(map)
        line["R_series_$(i)_$j"], line["X_series_$(i)_$j"] = i == j ? (0.3, 0.2) : (0.05, 0.1)
    end
    return line
end
_sn_load(bus, map) = _RL("bus" => bus, "terminal_map" => map, "configuration" => "WYE",
    "p_nom" => [3e5, 1e5, 5e4], "q_nom" => [1e5, 3e4, 2e4])

const _SN_NAMES = ["a", "b", "c", "n"]
# An unbalanced wye load behind a four-wire line. `listed` and `load_end` are the grounded
# terminals at the source and at the load.
_sn_four_wire(names=_SN_NAMES; listed=String[], load_end=String[], records=_RL()) =
    _sn_case(names, ["s" => _rl_bus(names, listed), "m" => _rl_bus(names, load_end)],
        ["v" => _sn_source("s", names[1:3])], merge(_RL("line" => _RL("x" => _sn_line("s", "m", names)),
            "load" => _RL("l" => _sn_load("m", names[1:4]))), records))
_sn_shunt(ohm) = _RL("shunt" => _RL("g" => _RL("bus" => "s", "terminal_map" => ["n"], "G_1_1" => 1 / ohm, "B_1_1" => 0.0)))
# The source sets its neutral to 0 V itself.
function _sn_neutral_in_source()
    net = _sn_four_wire()
    source = net["voltage_source"]["v"]
    source["terminal_map"] = copy(_SN_NAMES)
    foreach(field -> push!(source[field], 0.0), ("v_magnitude", "v_angle"))
    push!(source["cost"], 1.0)
    return net
end
_sn_two_sources() = _sn_case(_SN_NAMES, [b => _rl_bus(_SN_NAMES) for b in ("s", "z", "m")],
    ["v" => _sn_source("s", ["a", "b", "c"]), "w" => _sn_source("z", ["a", "b", "c"])],
    _RL("line" => _RL("x" => _sn_line("s", "m", _SN_NAMES), "y" => _sn_line("z", "m", _SN_NAMES)),
        "load" => _RL("l" => _sn_load("m", _SN_NAMES))))
function _sn_two_on_one_bus()
    net = _sn_four_wire()
    net["voltage_source"] = _RL("v" => _sn_source("s", ["a"]), "w" => _sn_source("s", ["b", "c"], 2:3))
    return net
end
_sn_regulator(load_end=String[]) = _sn_case(_SN_NAMES, ["s" => _rl_bus(_SN_NAMES), "m" => _rl_bus(["a", "n"], load_end)],
    ["v" => _sn_source("s", ["a", "b", "c"])],
    _RL("transformer" => _RL("single_phase_autotransformer" => _RL("r" => _rl_unit("s", "m", ["a", "n"]))),
        "load" => _RL("l" => _rl_load("m", ["a", "n"]))))
_sn_no_neutral() = _sn_case(["a", "b", "c"], [b => _rl_bus(["a", "b", "c"]) for b in ("s", "m")],
    ["v" => _sn_source("s", ["a", "b", "c"])], _RL("line" => _RL("x" => _sn_line("s", "m", ["a", "b", "c"])),
        "load" => _RL("l" => merge(_sn_load("m", ["a", "b", "c"]), _RL("configuration" => "DELTA")))))

@testset "to_dss grounds the neutral of a source bus" begin
    text(net) = first(_rl_export(net))
    source_nodes(net) = match(r"^New Line\.x bus1=(\S+)"m, text(net))[1]
    listed = text(_sn_four_wire(listed=["n"]))
    @test text(_sn_four_wire()) == listed
    @test source_nodes(_sn_four_wire()) == "s.1.2.3.0"
    # The neutral of a bus without a source stays a conductor.
    @test occursin("bus2=m.1.2.3.4", listed)
    @test text(_sn_neutral_in_source()) == listed
    for names in (["1", "2", "3", "4"], ["a", "b", "c", "w0"])
        @test source_nodes(_sn_four_wire(names)) == "s.1.2.3.0"
    end
    # Every neutral of the bus, as the solvers fix each of them.
    @test source_nodes(_sn_four_wire([_SN_NAMES; "n2"])) == "s.1.2.3.0.0"
    # A label that the case declares a phase is not one.
    net = _sn_four_wire()
    net["terminal_conventions"] = _RL("phase" => _SN_NAMES, "neutral" => String[], "earth" => String[])
    @test source_nodes(net) != "s.1.2.3.0"
    # The regulator bond has an earthed end at the source, and here at the load as well.
    @test length(_rl_links(text(_sn_regulator()))) == 1
    @test isempty(_rl_links(text(_sn_regulator(["n"]))))
end

@testset "a source bus with nothing to ground is not copied" begin
    ground = BMOPFTools._ground_source_neutrals
    for net in (_sn_four_wire(listed=["n"]), _sn_no_neutral(), _RL("bus" => _RL()), _RL())
        @test ground(net) === net
    end
    # A terminal that a source holds at another voltage, which the solvers refuse.
    net = _sn_neutral_in_source()
    net["voltage_source"]["v"]["v_magnitude"][4] = 10.0
    @test ground(net) === net
    # A source without a bus of the case.
    net = _sn_four_wire()
    net["voltage_source"]["w"] = _sn_source("elsewhere", ["a"])
    @test ground(net)["bus"]["s"]["perfectly_grounded_terminals"] == ["n"]
    @test !haskey(ground(net)["bus"], "elsewhere")
    @test isempty(net["bus"]["s"]["perfectly_grounded_terminals"])
end

@testset "to_dss accepts or refuses an unlisted source neutral like a listed one" begin
    # The rating check passes for this deck. Its source bus has node 0 as its neutral.
    net = _quiet(() -> from_dss(joinpath(@__DIR__, "data", "transformer_interoperability", "delta_wye.dss")))
    bus = net["bus"][only(values(net["voltage_source"]))["bus"]]
    expected, _ = _quiet(() -> to_dss(net))
    @test bus["perfectly_grounded_terminals"] == ["n_ref"]
    empty!(bus["perfectly_grounded_terminals"])
    @test first(_quiet(() -> to_dss(net))) == expected
end

@testset "a field that cannot be read is left to the checks that report it" begin
    ground = BMOPFTools._ground_source_neutrals
    message(net) = try
        _quiet(() -> to_dss(net; allow_unverified_ratings=true))
        ""
    catch err
        sprint(showerror, err)
    end
    for volts in (nothing, Any[nothing], Any[nothing, 7200.0, 7200.0], "7200", missing)
        net = _sn_four_wire()
        net["voltage_source"]["v"]["v_magnitude"] = volts
        @test ground(net)["bus"]["s"]["perfectly_grounded_terminals"] == ["n"]
    end
    net = _sn_four_wire()
    net["voltage_source"]["v"]["v_magnitude"] = nothing
    incomplete = message(net)
    @test occursin("source v has incomplete voltage constraints", incomplete)
    delete!(net["voltage_source"]["v"], "v_magnitude")
    @test message(net) == incomplete

    # The same for a line beside a regulator, and for the buses of a regulator.
    net = _sn_regulator()
    net["line"] = _RL("x" => _sn_line("m", "k", ["a", "n"]))
    net["bus"]["k"] = _rl_bus(["a", "n"])
    net["line"]["x"]["R_series_1_1"] = nothing
    @test occursin("READINESS.MATRIX.NONFINITE", message(net))
    net = _sn_regulator()
    delete!(net["bus"]["m"], "terminal_names")
    @test occursin("READINESS.BUS.TERMINALS_EMPTY", message(net))
end

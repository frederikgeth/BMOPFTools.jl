# Which regulators get a straight-through conductor in the deck of `to_dss`, and how it is
# named (src/io/dss_regulator_links.jl). The comparison with OpenDSS and `solve_pf` is in
# dss_regulator_links_opendss_tests.jl, which uses the cases of this file.

const _RL = Dict{String,Any}
_rl_bus(terminals, grounded=String[]) = _RL("terminal_names" => terminals, "perfectly_grounded_terminals" => grounded)
_rl_unit(from, to, map; kw...) = merge(_RL("bus_from" => from, "bus_to" => to, "terminal_map_from" => map,
    "terminal_map_to" => map, "s_rating" => 5e5, "regulator_type" => "B", "tap_ratio" => 1.05,
    "r_series_from" => 0.1, "x_series_from" => 1.0), _RL(string(k) => v for (k, v) in kw))
_rl_load(bus, map, p=3e5) = _RL("bus" => bus, "terminal_map" => map, "configuration" => "SINGLE_PHASE",
    "p_nom" => [p], "q_nom" => [p / 3])
_rl_line(from, to, t, ohm) = _RL("bus_from" => from, "bus_to" => to, "terminal_map_from" => [t],
    "terminal_map_to" => [t], "length" => 1.0, "R_series_1_1" => ohm, "X_series_1_1" => 0.0)

# A 7.2 kV source at `s`, with its neutral earthed, and regulators between `s`, `m` and `k`.
function _rl_case(buses, units, loads; subtype="single_phase_autotransformer", lines=_RL())
    net = _RL("bus" => merge(_RL("s" => _rl_bus(["a", "b", "c", "n"], ["n"])), _RL(buses)),
        "terminal_conventions" => _RL("phase" => ["a", "b", "c"], "neutral" => ["n"], "earth" => String[]),
        "voltage_source" => _RL("v" => _RL("bus" => "s", "terminal_map" => ["a", "b", "c"], "cost" => fill(1.0, 3),
            "v_magnitude" => fill(7200.0, 3), "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "transformer" => _RL(subtype => _RL(units)), "load" => _RL(loads))
    isempty(lines) || (net["line"] = _RL(lines))
    return net
end
# One regulator with its load, on the terminals `map`.
_rl_single(map; grounded=String[], kw...) =
    _rl_case(["m" => _rl_bus(sort(map), grounded)], ["r" => _rl_unit("s", "m", map)], ["l" => _rl_load("m", map)]; kw...)
_rl_open_delta(connection) = _rl_case(["m" => _rl_bus(["a", "b", "c"])],
    ["r" => _rl_unit("s", "m", ["a", "b", "c"]; connection, tap_ratio=[1.05, 1.025])],
    ["l" => _rl_load("m", ["a", "b"]), "k" => _rl_load("m", ["c", "b"], 1e5)]; subtype="open_delta_regulator")
# Two units to neutral on one neutral bushing. `second` is the regulated side of the second.
_rl_bank(second) = _rl_case(["m" => _rl_bus(["a", "b", "n"])],
    ["p" => _rl_unit("s", "m", ["a", "n"]), "q" => _rl_unit("s", "m", ["b", "n"]; terminal_map_to=second)],
    ["l" => _rl_load("m", ["a", "n"]), "k" => _rl_load("m", ["b", "n"], 1e5)])
_rl_series(map) = _rl_case(["m" => _rl_bus(copy(map)), "k" => _rl_bus(copy(map))],
    ["r" => _rl_unit("s", "m", map), "z" => _rl_unit("m", "k", map; tap_ratio=0.98)], ["l" => _rl_load("k", map)])

# Each link of a deck as `name => (from, to)`.
_rl_links(text) = Dict(m[1] => (m[2], m[3]) for m in
    eachmatch(r"^New Line\.(\S+) bus1=(\S+) bus2=(\S+) .*linecode=regulator_link\S* "m, text))
function _rl_export(net)
    before, findings = deepcopy(net), Finding[]
    text, warnings = to_dss(net; allow_unverified_ratings=true, findings)
    @test net == before
    return text, findings, warnings
end

@testset "to_dss exports the straight-through conductor of a regulator" begin
    links(net) = _rl_links(first(_rl_export(net)))
    # The bond is at the second terminal of the map, in either order of the phases.
    @test links(_rl_single(["a", "b"])) == Dict("link_r" => ("s.2", "m.2"))
    @test links(_rl_single(["b", "a"])) == Dict("link_r" => ("s.1", "m.1"))
    @test links(_rl_single(["a", "n"])) == Dict("link_r" => ("s.0", "m.4"))
    # The phase that both units of an open delta are connected to.
    for (connection, shared) in ("ABBC" => "2", "BCAC" => "3", "CABA" => "1")
        @test links(_rl_open_delta(connection)) == Dict("link_r" => ("s.$shared", "m.$shared"))
    end
    @test links(_rl_series(["a", "b"])) == Dict("link_r" => ("s.2", "m.2"), "link_z" => ("m.2", "k.2"))
    # One for the units that share a bushing, and none between two earthed terminals.
    @test links(_rl_bank(["b", "n"])) == links(_rl_bank(["b"])) == Dict("link_p" => ("s.0", "m.4"))
    @test isempty(links(_rl_single(["a", "n"]; grounded=["n"])))
end

@testset "a conductor of the case takes the place of the regulator link" begin
    links(lines) = _rl_links(first(_rl_export(_rl_single(["a", "b"]; lines))))
    @test isempty(links(["y" => _rl_line("m", "s", "b", 1e-3)]))
    # The bond shorts a line with a real impedance, and one on the other phase is a bypass.
    @test haskey(links(["y" => _rl_line("s", "m", "b", 0.5)]), "link_r")
    @test haskey(links(["y" => _rl_line("s", "m", "a", 1e-3)]), "link_r")
    for (open_switch, count) in (false => 0, true => 1)
        net = _rl_single(["a", "b"])
        net["switch"] = _RL("w" => _RL("bus_from" => "s", "bus_to" => "m", "terminal_map_from" => ["b"],
            "terminal_map_to" => ["b"], "open_switch" => open_switch))
        @test length(_rl_links(first(_rl_export(net)))) == count
    end
end

@testset "the name of a regulator link is free in the deck" begin
    # OpenDSS ignores case, and PowerIO writes a space as an underscore.
    net = _rl_single(["a", "b"]; lines=["LINK_R" => _rl_line("s", "m", "a", 0.5), "link r_2" => _rl_line("s", "m", "a", 0.5)])
    net["linecode"] = _RL("Regulator_Link" => _RL("R_series_1_1" => 1.0, "X_series_1_1" => 1.0))
    # Two units of different subtypes with one id.
    net["bus"]["k"] = _rl_bus(["a", "b", "c"])
    net["transformer"]["open_delta_regulator"] = _RL("r" => _rl_unit("s", "k", ["a", "b", "c"]; connection="ABBC"))
    text, _, _ = _rl_export(net)
    @test Set(keys(_rl_links(text))) == Set(["link_r_3", "link_r_4"])
    for kind in ("Line", "Linecode")
        names = [lowercase(m[1]) for m in eachmatch(Regex("^New $kind\\.(\\S+)", "m"), text)]
        @test allunique(names)
    end
end

@testset "a regulator link that the case does not define is reported" begin
    # The neutral listed first: the solvers refuse the unit, and PowerIO writes it.
    net = _rl_single(["a", "n"])
    for side in ("from", "to")
        net["transformer"]["single_phase_autotransformer"]["r"]["terminal_map_$side"] = ["n", "a"]
    end
    text, findings, warnings = _rl_export(net)
    @test isempty(_rl_links(text))
    finding = only(filter(f -> f.code == "W.EXPORT.DSS_LINK_OMITTED", findings))
    @test finding.severity == WARNING
    @test finding.detail == Dict("units" => [Dict("subtype" => "single_phase_autotransformer", "id" => "r")])
    @test JSON3.read(JSON3.write(finding.detail), Dict{String,Any}) == finding.detail
    @test count(startswith("W.EXPORT.DSS_LINK_OMITTED: "), warnings) == 1
    _, findings, _ = _rl_export(_rl_single(["a", "n"]))
    @test !any(f -> f.code == "W.EXPORT.DSS_LINK_OMITTED", findings)
end

@testset "the rated voltage behind another regulator and of a coil to earth" begin
    kvs(net) = Dict(m[1] => 1000 .* parse.(Float64, split(m[2], ", "))
        for m in eachmatch(r"^New Transformer\.(\S+) .*?kvs=\(([^)]*)\)"m, first(_rl_export(net))))
    # √3 × 7200 V between two phases, and 7200 V to earth, which one terminal spans.
    @test all(v -> v ≈ fill(7200.0 * sqrt(3), 2), values(kvs(_rl_series(["a", "b"]))))
    @test all(v -> v ≈ fill(7200.0, 2), values(kvs(_rl_bank(["b"]))))
end

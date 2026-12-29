# The earthing analyses on `NetworkTables`. Expected values are worked out by hand on
# small cases, follow from the number of copies of a tiled network, or come from the
# same case read the other way (dictionary against tables).

using Random: MersenneTwister, shuffle

@isdefined(tile) || include("network_tables_tiling.jl")

const _ET = BMOPFTools

# Everything the earthing analyses give for a dictionary or tables.
function _et_run(input)
    findings = Finding[]
    results = _ET._with_analysis_memo() do
        levels = voltage_level_analysis(input, Finding[])
        e = _ET._earthing(input)
        systems = Dict{String,Any}[]
        grounding = _ET._grounding_analysis(e, findings)
        _ET._check_ungrounded_wye_neutrals(e, findings)
        zones = _ET._earthing_zones(e, levels; neutral_systems=systems)
        points = _ET._earth_points(e, levels)
        _ET._check_earth_magnitudes!(findings, e, points)
        (; grounding, zones, systems, points)
    end
    return results, [(f.code, f.component_id, f.message, f.detail) for f in findings]
end

# Buses "1", "2" and "3" with phase a and neutral n, a 230 V source at bus 1 on phase a,
# lines 1-2 of 100 m and 2-3 of 200 m with a neutral of 0.4 + 0.3j mΩ/m, and a 10 Ω and
# a 40 Ω electrode at buses 1 and 3.
function _et_net()
    record(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
    map() = Any["a", "n"]
    line(a, b, length) = record(bus_from=a, bus_to=b, terminal_map_from=map(), terminal_map_to=map(),
                                linecode="c", length=length)
    Dict{String,Any}(
        "bus" => Dict{String,Any}(b => record(terminal_names=map()) for b in ("1", "2", "3")),
        "voltage_source" => Dict{String,Any}("s" => record(bus="1", terminal_map=Any["a"],
            v_magnitude=Any[230.0], v_angle=Any[0.0])),
        "linecode" => Dict{String,Any}("c" => record(R_series_1_1=4e-4, R_series_2_2=4e-4,
            X_series_1_1=3e-4, X_series_2_2=3e-4)),
        "line" => Dict{String,Any}("l1" => line("1", "2", 100.0), "l2" => line("2", "3", 200.0)),
        "shunt" => Dict{String,Any}("e1" => record(bus="1", terminal_map=Any["n"], G_1_1=0.1),
                                    "e3" => record(bus="3", terminal_map=Any["n"], G_1_1=0.025)))
end
_et_point(result, bus, terminal="n") =
    only(p for p in result.points["points"] if p["bus"] == bus && p["terminal"] == terminal)

@testset "Earthing on NetworkTables" begin
    @testset "a dictionary and its tables give the same result" begin
        compared = 0; tied = 0; finite = 0
        for (dir, _, files) in walkdir(joinpath(@__DIR__, "data")), file in filter(endswith(".json"), files)
            tables = nothing
            try
                net = parse_bmopf(joinpath(dir, file))
                length(net["bus"]) <= 40 || continue
                tables = _ET.NetworkTables(net)
            catch
                continue            # not a case, or one that the tables refuse
            end
            a, b = _et_run(_ET.to_dict(tables)), _et_run(tables)
            isequal(a, b) || @info "differs" file
            @test isequal(a, b)
            compared += 1
            points = first(a).points["points"]
            tied += !isempty(points)
            finite += any(p -> p["kind"] == "finite", points)
        end
        # The data hold enough cases for the comparison to mean something.
        @test compared > 50 && tied > 40 && finite >= 5
    end

    @testset "the result does not depend on the order of the dictionaries" begin
        reordered(rng, x) = x
        reordered(rng, x::Dict) = (out = Dict{String,Any}(); sizehint!(out, 4length(x) + 40);
            foreach(k -> out[k] = reordered(rng, x[k]), shuffle(rng, sort!(collect(keys(x))))); out)
        rng = MersenneTwister(3)
        for name in ("au_men_four_wire", "na_mgn_split_phase")
            path = joinpath(@__DIR__, "data", "profiler_systems", name * ".json")
            net = parse_bmopf(path)
            expected = _et_run(net)
            for _ in 1:3
                @test isequal(_et_run(reordered(rng, net)), expected)
            end
        end
    end

    @testset "copies of a network" begin
        base = _ET.NetworkTables(parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "au_men_four_wire.json")))
        one, _ = _et_run(base)
        four, _ = _et_run(tile(base, 4; ties=0))
        @test length(four.points["points"]) == 4length(one.points["points"])
        @test length(four.points["sections"]) == 4length(one.points["sections"])
        @test length(four.zones) == 4length(one.zones)
        for key in ("n_buses_with_neutral", "n_grounding_points", "n_neutral_components", "n_neutral_branches")
            @test four.grounding[key] == 4one.grounding[key]
        end
        shares(r) = sort!([s["earth_return_share"] for s in r.points["sections"] if s["earth_return_share"] !== nothing])
        @test !isempty(shares(one))
        @test shares(four) ≈ repeat(shares(one); inner=4) rtol = RTOL_IDENTITY
        for (role, spread) in one.points["by_role"]
            @test four.points["by_role"][role]["n"] == 4spread["n"]
            @test four.points["by_role"][role]["max_ohm"] ≈ spread["max_ohm"] rtol = RTOL_IDENTITY
        end
    end

    @testset "impedances and paths" begin
        path = 300 * 5e-4               # |0.4 + 0.3j| mΩ/m = 0.5 mΩ/m
        for input in (_et_net(), _ET.NetworkTables(_et_net()))
            result, _ = _et_run(input)
            @test _et_point(result, "1")["kind"] == "perfect"       # a source holds its neutral
            p = _et_point(result, "3")
            @test p["impedance_ohm"] ≈ 40 rtol = RTOL_IDENTITY
            @test p["nearest_earth_path_ohm"] ≈ path rtol = RTOL_IDENTITY
            @test p["conductor_ratio"] ≈ 40 / path rtol = RTOL_IDENTITY
            @test result.grounding["n_neutral_components"] == 1
        end

        # The bus between 1 and 3 is not declared; the conductor passes through it.
        net = _et_net()
        delete!(net["bus"], "2")
        @test _et_point(first(_et_run(net)), "3")["nearest_earth_path_ohm"] ≈ path rtol = RTOL_IDENTITY

        # Matrices written on a line are totals, not per meter.
        net = _et_net()
        net["line"]["l2"] = merge!(delete!(net["line"]["l2"], "linecode"), Dict{String,Any}(
            "R_series_1_1" => 1.0, "R_series_2_2" => 3.0, "X_series_1_1" => 1.0, "X_series_2_2" => 4.0))
        for input in (net, _ET.NetworkTables(net))
            @test _et_point(first(_et_run(input)), "3")["nearest_earth_path_ohm"] ≈ 5 + 100 * 5e-4 rtol = RTOL_IDENTITY
        end
    end

    @testset "faulty data" begin
        section(net) = only(first(_et_run(net)).points["sections"])
        @test section(_et_net())["impedance_complete"]
        for damage! in (net -> net["line"]["l2"]["length"] = "long",
                        net -> net["line"]["l2"]["length"] = -1.0,
                        net -> net["line"]["l2"]["linecode"] = "absent",
                        net -> net["linecode"]["c"]["R_series_1_1"] = "x",
                        net -> net["linecode"]["c"]["X_series_2_2"] = NaN)
            net = _et_net(); damage!(net)
            @test !section(net)["impedance_complete"]
            @test section(net)["earth_return_status"] == "impedance_unknown"
        end

        # A fault in an entry beyond the terminal map does not hide the electrode.
        net = _et_net()
        net["shunt"]["e3"]["G_2_2"] = "x"
        @test _et_point(first(_et_run(net)), "3")["impedance_ohm"] ≈ 40 rtol = RTOL_IDENTITY
        # An electrode that cannot be read is no earth.
        net["shunt"]["e3"]["G_1_1"] = "x"
        @test [p["bus"] for p in first(_et_run(net)).points["points"]] == ["1"]

        # A terminal map that is not a list of names no longer stops the analysis, which
        # reports it.
        for bad in ("x", nothing, 0, Dict{String,Any}())
            net = _et_net()
            net["line"]["l2"]["terminal_map_to"] = bad
            @test first(_et_run(net)).grounding["n_neutral_branches"] == 1
            findings = Finding[]
            integrity_check(net, findings)
            @test any(f -> f.code == "E.INT.CONNECTION_SHAPE" && f.component_id == "l2", findings)
        end

        # A terminal grounded twice is one tie.
        net = _et_net()
        net["bus"]["3"]["perfectly_grounded_terminals"] = Any["n", "n"]
        @test [s["kind"] for s in _et_point(first(_et_run(net)), "3")["sources"]] == ["bus", "shunt"]
    end
end

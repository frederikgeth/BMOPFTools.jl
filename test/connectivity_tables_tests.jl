# The connectivity pass on `NetworkTables`. Expected values are worked out by hand on
# small cases, follow from the number of copies of a tiled network, or come from the
# same case read the other way (dictionary against tables).

using JSON3
using Random: MersenneTwister, shuffle

@isdefined(synthetic_feeder) || include("synthetic_feeder.jl")
@isdefined(tile) || include("network_tables_tiling.jl")

const _CT = BMOPFTools

_ct_finding(f) = (f.code, f.component_type, f.component_id, f.message, f.detail)
function _ct_run(input; kw...)
    findings = Finding[]
    result = connectivity_analysis(input, findings; kw...)
    delete!(result, "spatial")
    return result, _ct_finding.(findings)
end

# The same case with every dictionary filled in another order.
_ct_reordered(rng, x) = x
_ct_reordered(rng, x::Vector) = Any[_ct_reordered(rng, v) for v in x]
_ct_reordered(rng, x::Dict) = (out = Dict{String,Any}(); sizehint!(out, 4length(x) + 40);
    foreach(k -> out[k] = _ct_reordered(rng, x[k]), shuffle(rng, sort!(collect(keys(x))))); out)

# Buses 1-2-3 in a row on phase a and neutral n, a source at 1 and a load at 3.
function _ct_net()
    bus() = Dict{String,Any}("terminal_names" => Any["a", "n"])
    line(f, t) = Dict{String,Any}("bus_from" => f, "bus_to" => t,
        "terminal_map_from" => Any["a", "n"], "terminal_map_to" => Any["a", "n"])
    Dict{String,Any}("bus" => Dict{String,Any}("1" => bus(), "2" => bus(), "3" => bus()),
        "line" => Dict{String,Any}("l12" => line("1", "2"), "l23" => line("2", "3")),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "1",
            "terminal_map" => Any["a", "n"], "v_magnitude" => Any[230.0, 0.0], "v_angle" => Any[0.0, 0.0])),
        "load" => Dict{String,Any}("d" => Dict{String,Any}("bus" => "3", "terminal_map" => Any["a", "n"])))
end

@testset "Connectivity on NetworkTables" begin
    fixture(parts...) = parse_bmopf(joinpath(@__DIR__, "data", parts...))
    levels(net) = voltage_level_analysis(net, Finding[])

    @testset "a dictionary and its tables give the same result" begin
        compared = 0
        for (dir, _, files) in walkdir(joinpath(@__DIR__, "data")), file in filter(endswith(".json"), files)
            net = tables = nothing
            try
                net = parse_bmopf(joinpath(dir, file))
                length(net["bus"]) <= 40 || continue
                tables = _CT.NetworkTables(net)
            catch
                continue            # not a case, or one that the tables refuse
            end
            # The tables write every matrix entry and number in one form, so the
            # dictionary to compare with is the one they stand for.
            case = _CT.to_dict(tables)
            vl = levels(case)
            a, b = _ct_run(case; voltage_levels=vl), _ct_run(tables; voltage_levels=vl)
            isequal(a, b) || @info "differs" file
            @test isequal(a, b)
            compared += 1
        end
        @test compared > 50
    end

    @testset "a high-leg bank on an undeclared bus" begin
        net = fixture("profiler_systems", "na_high_leg_open_delta.json")
        # A second service like the first, on a bus that the case does not declare.
        for units in values(net["transformer"]), (id, unit) in collect(units)
            units[id * "_2"] = merge(deepcopy(unit), Dict{String,Any}("bus_to" => "undeclared"))
        end
        result, findings = _ct_run(net)
        @test result["n_split_phase_zones"] == 1
        zone = only(f for f in findings if f[1] == "I.PROV.SPLIT_PHASE_ZONE")
        @test zone[5]["high_leg"] == ["c"] && zone[5]["center_tap"] == "lighting"
    end

    @testset "a one-terminal shunt with further matrix entries" begin
        # Only `G_1_1` can act on the one terminal, so bus 3 has a neutral earth and
        # nothing else, whatever the other entries hold.
        for extra in (0.1, "x")
            net = _ct_net()
            net["load"]["d"]["bus"] = "2"
            net["shunt"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "3",
                "terminal_map" => Any["n"], "G_1_1" => 0.1, "B_1_1" => 0.0, "G_2_2" => extra))
            result, findings = _ct_run(net)
            @test result["dangling_earthed_buses"] == ["3"]
            @test "W.CONN.DANGLING_EARTHED" in first.(findings)
        end
    end

    @testset "the result does not depend on the order of the dictionaries" begin
        rng = MersenneTwister(3)
        for net in (synthetic_feeder(30), fixture("transformer_interoperability", "wye_delta.json"), _ct_net())
            net = _CT.to_dict(_CT.NetworkTables(net))
            expected = _ct_run(net)
            for _ in 1:3
                @test isequal(_ct_run(_ct_reordered(rng, net)), expected)
            end
        end
        # Two ends are equally far from the source: the first by name is reported.
        net = _ct_net()
        net["bus"]["0"] = deepcopy(net["bus"]["3"])
        net["line"]["l20"] = merge(net["line"]["l23"], Dict{String,Any}("bus_to" => "0"))
        @test first(_ct_run(net))["longest_path_buses"] == ["1", "2", "0"]
    end

    @testset "copies of a network" begin
        base = _CT.NetworkTables(synthetic_feeder(12))
        one, _ = _ct_run(base)
        apart, findings = _ct_run(tile(base, 4; ties=0))
        whole(r) = r["structure"]["whole_network"]
        paths(r) = r["structure"]["conductor_paths"]
        @test one["n_components"] == 1 && apart["n_components"] == 4
        @test any(f -> f[1] == "E.CONN.DISCONNECTED", findings)
        for key in ("n_buses", "n_physical_edges", "cycle_rank", "parallel_excess")
            @test whole(apart)[key] == 4whole(one)[key]
        end
        for key in ("n_bus_terminals", "n_mapped_conductor_edges", "n_path_components", "n_boundary_components")
            @test paths(apart)[key] == 4paths(one)[key]
        end
        @test length(apart["zones"]) == 4length(one["zones"])
        # Two tie lines for each of the three joins: one connects, one closes a loop.
        joined, _ = _ct_run(tile(base, 4; ties=2))
        @test joined["n_components"] == 1
        @test whole(joined)["cycle_rank"] == 4whole(one)["cycle_rank"] + 3
    end

    @testset "what is not on the tables is said" begin
        net = _ct_net()
        @test !haskey(connectivity_analysis(_CT.NetworkTables(net), Finding[]), "spatial")
        net["bus"]["1"]["longitude"] = 150.0; net["bus"]["1"]["latitude"] = -35.0
        spatial = connectivity_analysis(_CT.NetworkTables(net), Finding[])["spatial"]
        @test spatial["reason"] == "not_available_on_tables" && !spatial["analysis_performed"]
    end

    @testset "a tolerant reading keeps what it cannot store" begin
        net = _ct_net()
        net["line"]["l12"]["bus_to"] = "gone"
        net["line"]["l23"]["terminal_map_to"] = Any["a", "x"]
        net["load"]["d"] = "not an object"
        net["bus"]["2"]["terminal_names"] = Any["a", "a"]
        net["voltage_source"]["s"]["v_angle"] = "0"
        @test_throws ArgumentError _CT._read_network(net)
        t = _CT._read_network(net; tolerant=true)
        @test t.line.bus_to == [0, 3] && t.line.bus_from == [1, 2]
        @test t.line.terminal_map_to[1] == [0, 0]
        @test t.line.terminal_map_to[2] == [first(_CT.bus_nodes(t, 3)), 0]
        @test length(_CT.bus_nodes(t, 2)) == 1
        @test t.load.bus == [0]
        @test isempty(t.voltage_source.v_angle[1])
        @test _CT._given(t, :line, 1, "bus_to") == "gone"
        @test _CT._given(t, :line, 2, "terminal_map_to") == ["a", "x"]
        @test _CT._given(t, :voltage_source, 1, "v_angle") == "0"
        @test _CT._bus_name(t, :line, 1, "bus_to", t.line.bus_to[1]) == "gone"
        @test _CT._bus_name(t, :line, 1, "bus_from", t.line.bus_from[1]) == "1"
        # Every kind of column gives way in the same reading.
        bad = Dict{String,Any}("bus" => 3, "line" => Any[], "transformer" => Dict{String,Any}(
            "magic" => Dict{String,Any}(), "n_winding" => Dict{String,Any}("t" => Dict{String,Any}("windings" => Any[1]))),
            "shunt" => Dict{String,Any}("h" => Dict{String,Any}("G_1_1" => "x", "terminal_map" => 4)),
            "switch" => Dict{String,Any}("w" => Dict{String,Any}("open_switch" => "no", "i_max" => Any[nothing])),
            "dc_bus" => Dict{String,Any}("d" => Dict{String,Any}("pole" => 1)), "terminal_conventions" => 7)
        t = _CT._read_network(bad; tolerant=true)
        @test isempty(t.bus.id) && isempty(t.line.id) && isempty(t.winding.bus)
        @test t.switch.open_switch[1] === nothing && isempty(t.switch.i_max[1]) && isempty(t.shunt.G[1])
    end

    @testset "faulty cases are assessed as far as they go" begin
        # Line l23 names a bus that does not exist: buses 1-2 and 3 are apart, and the
        # load at 3 has no path to the source.
        net = _ct_net()
        net["line"]["l23"]["bus_to"] = "gone"
        result, findings = _ct_run(net)
        @test result["n_components"] == 2 && result["components"] == [["1", "2"], ["3"]]
        @test result["switch_scenarios"]["assessment"]["skipped_branch_ids"] == ["line:l23"]
        @test result["structure"]["conductor_paths"]["n_load_terminals_without_boundary"] == 2

        # A line from an undeclared bus to itself is still a self-loop.
        net["line"]["l23"]["bus_from"] = "gone"
        _, findings = _ct_run(net)
        @test only(f for f in findings if f[1] == "E.CONN.SELF_LOOP")[5] == Dict("bus" => "gone")

        # An open switch to an undeclared bus: that end is isolated, bus 1 is not.
        net = _ct_net()
        net["switch"] = Dict{String,Any}("w" => Dict{String,Any}("bus_from" => "1", "bus_to" => "gone",
            "open_switch" => true))
        result, _ = _ct_run(net)
        @test result["open_switch_isolated_buses"] == ["gone"]
        @test result["switch_scenarios"]["status"] == "indeterminate"

        # The state of a switch is not guessed, but an absent one means closed.
        net = _ct_net()
        net["switch"] = Dict{String,Any}("w" => Dict{String,Any}("bus_from" => "1", "bus_to" => "2"))
        @test length(_CT._galvanic_zones(net)) == 1
        net["switch"]["w"]["open_switch"] = "false"
        @test_throws ArgumentError _CT._galvanic_zones(net)
        # With the voltage levels given; the pass that computes them fails on it too.
        @test_throws ArgumentError _ct_run(net; voltage_levels=Dict{String,Any}())

        # A bus without a list of terminals still belongs to its zone.
        for bad in (nothing, "a", Any["a", 4.5])
            net = _ct_net(); net["bus"]["2"]["terminal_names"] = bad
            @test _CT._galvanic_zones(net) == [Set(["1", "2", "3"])]
        end

        # An element that is not an object is left out. (The voltage levels are given,
        # because the pass that computes them cannot read such a case.)
        net = _ct_net(); net["line"]["l23"] = "broken"
        @test first(_ct_run(net; voltage_levels=Dict{String,Any}()))["n_components"] == 2
    end

    @testset "one line rebuilt from the tables" begin
        net = _CT.to_dict(_CT.NetworkTables(synthetic_feeder(12)))
        net["line"][first(sort!(collect(keys(net["line"]))))]["note"] = "kept"
        inline = last(sort!(collect(keys(net["line"]))))
        merge!(net["line"][inline], Dict{String,Any}("R_series_1_1" => 1.0, "X_series_1_1" => 2.0))
        t = _CT.NetworkTables(net)
        whole = _CT.to_dict(t)["line"]
        @test all(_CT._write_line(t, i) == whole[id] for (i, id) in enumerate(t.line.id))
        @test haskey(whole[inline], "R_series_1_1")
    end
end

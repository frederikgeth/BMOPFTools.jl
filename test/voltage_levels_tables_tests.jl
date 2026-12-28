# The voltage-level pass on `NetworkTables`. Expected values are worked out by hand on
# small cases, follow from the number of copies of a tiled network, or come from the
# same case read the other way (dictionary against tables).

using Random: MersenneTwister, shuffle

@isdefined(synthetic_feeder) || include("synthetic_feeder.jl")
@isdefined(tile) || include("network_tables_tiling.jl")

const _VT = BMOPFTools

function _vt_run(input)
    findings = Finding[]
    result = voltage_level_analysis(input, findings)
    return result, [(f.code, f.component_type, f.component_id, f.message, f.detail) for f in findings]
end

# Buses "1", "2" and "3" with phase a and neutral n; a 230 V source at bus 1, whose
# nominal is declared, and one line for each pair in `lines`.
function _vt_net(lines...)
    record(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
    map = Any["a", "n"]
    Dict{String,Any}(
        "bus" => Dict{String,Any}("1" => record(terminal_names=map, v_declared=230.0),
            "2" => record(terminal_names=map), "3" => record(terminal_names=map)),
        "voltage_source" => Dict{String,Any}("s" => record(bus="1", terminal_map=map,
            v_magnitude=Any[240.0, 0.0], v_angle=Any[0.0, 0.0])),
        "line" => Dict{String,Any}("l$k" => record(bus_from=a, bus_to=b, terminal_map_from=map, terminal_map_to=map)
            for (k, (a, b)) in enumerate(lines)))
end

@testset "Voltage levels on NetworkTables" begin
    @testset "a dictionary and its tables give the same result" begin
        compared = 0
        for (dir, _, files) in walkdir(joinpath(@__DIR__, "data")), file in filter(endswith(".json"), files)
            tables = nothing
            try
                net = parse_bmopf(joinpath(dir, file))
                length(net["bus"]) <= 40 || continue
                tables = _VT.NetworkTables(net)
            catch
                continue            # not a case, or one that the tables refuse
            end
            a, b = _vt_run(_VT.to_dict(tables)), _vt_run(tables)
            isequal(a, b) || @info "differs" file
            @test isequal(a, b)
            compared += 1
        end
        @test compared > 50
    end

    @testset "the result does not depend on the order of the dictionaries" begin
        reordered(rng, x) = x
        reordered(rng, x::Dict) = (out = Dict{String,Any}(); sizehint!(out, 4length(x) + 40);
            foreach(k -> out[k] = reordered(rng, x[k]), shuffle(rng, sort!(collect(keys(x))))); out)
        rng = MersenneTwister(5)
        net = _VT.to_dict(_VT.NetworkTables(synthetic_feeder(30)))
        expected = _vt_run(net)
        for _ in 1:3
            @test isequal(_vt_run(reordered(rng, net)), expected)
        end
        level = only(values(first(_vt_run(_vt_net(("1", "2"), ("2", "3"))))["levels"]))
        @test level["buses"] == ["1", "2", "3"] && level["lines"] == ["l1", "l2"]
        @test level["nominal_v"] == 230.0
    end

    @testset "copies of a network" begin
        base = _VT.NetworkTables(synthetic_feeder(12))
        one, _ = _vt_run(base)
        for ties in (0, 2)
            four, findings = _vt_run(tile(base, 4; ties))
            @test isempty(findings) && isempty(four["unassigned_buses"])
            @test keys(four["levels"]) == keys(one["levels"])
            for (label, level) in one["levels"]
                @test four["levels"][label]["nominal_v"] ≈ level["nominal_v"] rtol = RTOL_IDENTITY
                @test four["levels"][label]["n_buses"] == 4level["n_buses"]
                @test four["levels"][label]["n_loads"] == 4level["n_loads"]
            end
            @test length(four["transformer_transitions"]) == 4length(one["transformer_transitions"])
        end
    end

    @testset "undeclared names still join what they touch" begin
        # The bus between 1 and 3 is not declared; the level passes through it.
        result, _ = _vt_run(_vt_net(("1", "gone"), ("gone", "3")))
        @test result["bus_voltage_map"] == Dict("1" => 230.0, "gone" => 230.0, "3" => 230.0)
        @test result["unassigned_buses"] == ["2"]
        @test only(values(result["levels"]))["lines"] == ["l1", "l2"]

        # The same for a conductor: bus 2 has no terminal x, and two lines meet there.
        net = _vt_net(("1", "2"), ("2", "3"))
        net["line"]["l1"]["terminal_map_to"] = Any["x", "n"]
        net["line"]["l2"]["terminal_map_from"] = Any["x", "n"]
        context = _VT._WindingContext(net)
        @test context.conductor("1", "a") == context.conductor("3", "a") == context.conductor("2", "x")
        @test context.conductor("1", "a") != context.conductor("2", "a")
        @test context.conductor("1", "a") != context.conductor("1", "n")
        @test context.service("1") == context.service("3")
        # A name that nothing mentions stands for itself.
        @test context.conductor("4", "a") == ("4", "a") && context.service("4") == "4"

        # A neutral bond joins the neutrals but not the services.
        net = _vt_net(("1", "2"))
        net["line"]["l1"]["terminal_map_from"] = net["line"]["l1"]["terminal_map_to"] = Any["n"]
        context = _VT._WindingContext(net)
        @test context.conductor("1", "n") == context.conductor("2", "n")
        @test context.service("1") != context.service("2")
    end

    @testset "a switch state is not guessed" begin
        net = _vt_net(("1", "2"))
        net["switch"] = Dict{String,Any}("w" => merge(net["line"]["l1"],
            Dict{String,Any}("bus_from" => "2", "bus_to" => "3", "open_switch" => true)))
        @test first(_vt_run(net))["unassigned_buses"] == ["3"]
        net["switch"]["w"]["open_switch"] = false
        @test isempty(first(_vt_run(net))["unassigned_buses"])
        net["switch"]["w"]["open_switch"] = "false"
        @test_throws ArgumentError _vt_run(net)
    end

    @testset "an earthed phase of a faulty bus counts" begin
        # Two wires of a delta service: v_nom counts per phase conductor only while no
        # phase is earthed. The bus lists a terminal that is not a name.
        net = _vt_net(("1", "2"))
        net["terminal_conventions"] = Dict{String,Any}("phase" => Any["a", "b"], "neutral" => Any["n"])
        map = Any["a", "b"]
        net["bus"]["2"]["terminal_names"] = Any["a", "b", "n"]
        net["bus"]["3"]["terminal_names"] = Any["a", "b", "n"]
        net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}("t" => Dict{String,Any}(
            "bus_from" => "2", "bus_to" => "3", "terminal_map_from" => Any["a", "n"], "terminal_map_to" => map,
            "v_nom_from" => 230.0, "v_nom_to" => 400.0)))
        earthed() = _VT._WindingContext(net).earthed_services
        @test isempty(earthed())
        net["bus"]["3"]["perfectly_grounded_terminals"] = Any["b"]
        @test earthed() == Set(["3"])
        net["bus"]["3"]["perfectly_grounded_terminals"] = Any["b", "absent"]
        @test earthed() == Set(["3"])
    end
end

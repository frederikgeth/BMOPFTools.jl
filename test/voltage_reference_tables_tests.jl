# The evidence of a voltage reference on `NetworkTables`. Expected values are worked out
# by hand on small cases, follow from the number of copies of a tiled network, or come
# from the same case read the other way (dictionary against tables).

using Random: MersenneTwister, shuffle

@isdefined(tile) || include("network_tables_tiling.jl")

const _VT = BMOPFTools

# The evidence with names, in an order of its own.
function _vt_named(ties)
    ev = _VT._ReferenceEvidence(ties)
    groups = sort!([sort!(g) for g in values(_VT._ds_groups(ev.conductors))])
    coils = sort!([(string(c.kind), c.id, c.from, something(c.to, ("", ""))) for c in ev.power_coils])
    return (; groups, earthed=sort!(collect(ev.earthed)), coils)
end
_vt_all(input) = (tp = _VT._topology(input);
    [_vt_named(_VT._reference_ties(tp; for_multipliers)) for for_multipliers in (false, true)])
_vt_groups(input) = _VT._conductor_reference(input).groups

_vt_record(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
_vt_bus(names...; grounded=Any[]) =
    _vt_record(terminal_names=Any[names...], perfectly_grounded_terminals=grounded)

# Two buses with terminals a, b and n. `line` joins a and b; n is declared but unused.
function _vt_net(; linecode...)
    code = _vt_record(; R_series_1_1=1e-3, R_series_2_2=1e-3, linecode...)
    Dict{String,Any}("bus" => Dict{String,Any}(b => _vt_bus("a", "b", "n") for b in ("x", "y")),
        "linecode" => Dict{String,Any}("c" => code),
        "line" => Dict{String,Any}("l" => _vt_record(bus_from="x", bus_to="y", linecode="c", length=50.0,
            terminal_map_from=Any["a", "b"], terminal_map_to=Any["a", "b"])))
end
_vt_with(net, kind, record) = (net = deepcopy(net); net[kind] = Dict{String,Any}("e" => record); net)

@testset "Voltage reference on NetworkTables" begin
    phase(k) = [("x", k), ("y", k)]

    @testset "a dictionary and its tables give the same evidence" begin
        compared = 0; with_coils = 0
        for (dir, _, files) in walkdir(joinpath(@__DIR__, "data")), file in filter(endswith(".json"), files)
            tables = nothing
            try
                net = parse_bmopf(joinpath(dir, file))
                length(net["bus"]) <= 40 || continue
                tables = _VT.NetworkTables(net)
            catch
                continue            # not a case, or one that the tables refuse
            end
            a, b = _vt_all(_VT.to_dict(tables)), _vt_all(tables)
            isequal(a, b) || @info "differs" file
            @test isequal(a, b)
            compared += 1
            with_coils += !isempty(last(a).coils)
        end
        # The data hold enough cases for the comparison to mean something.
        @test compared > 50 && with_coils > 20
    end

    @testset "a configuration in lower case" begin
        # A delta load earths nothing, however its configuration is spelled.
        net = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "it_delta_island_unreferenced.json"))
        expected = _vt_all(net)
        foreach(load -> load["configuration"] = "delta", values(net["load"]))
        @test isequal(_vt_all(net), expected)
        findings = Finding[]
        _VT.integrity_check(net, findings)
        @test count(f -> f.code == "E.INT.NO_VOLTAGE_REFERENCE", findings) == 1
    end

    @testset "the evidence does not depend on the order of the dictionaries" begin
        reordered(rng, x) = x
        reordered(rng, x::Dict) = (out = Dict{String,Any}(); sizehint!(out, 4length(x) + 40);
            foreach(k -> out[k] = reordered(rng, x[k]), shuffle(rng, sort!(collect(keys(x))))); out)
        rng = MersenneTwister(5)
        for name in ("au_men_four_wire", "na_mgn_split_phase", "it_delta_island_unreferenced")
            net = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", name * ".json"))
            expected = _vt_all(net)
            for _ in 1:3
                @test isequal(_vt_all(reordered(rng, net)), expected)
            end
        end
    end

    @testset "copies of a network" begin
        read(name) = _VT.NetworkTables(parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", name * ".json")))
        base = read("au_men_four_wire")
        one, four = _VT._conductor_reference(base), _VT._conductor_reference(tile(base, 4; ties=0))
        @test isempty(one.groups) && isempty(four.groups)
        @test length(four.earthed_buses) == 4length(one.earthed_buses) > 0
        floating = read("it_delta_island_unreferenced")
        one, four = _vt_groups(floating), _vt_groups(tile(floating, 4; ties=0))
        @test !isempty(one) && sort!(length.(four)) == sort!(repeat(length.(one), 4))
    end

    @testset "lines and switches" begin
        net = _vt_net()
        # Each conductor is a group; the unused terminal n is none.
        for input in (net, _VT.NetworkTables(net))
            @test _vt_groups(input) == [phase("a"), phase("b")]
        end
        grounded = deepcopy(net)
        grounded["bus"]["y"]["perfectly_grounded_terminals"] = Any["a"]
        @test _vt_groups(grounded) == [phase("b")]
        @test _VT._conductor_reference(grounded).earthed_buses == Set(["y"])

        # A capacitance between the conductors joins them and earths nothing; one to earth
        # earths its conductor at that end of the line.
        mutual = _vt_net(B_from_1_1=1e-9, B_from_1_2=-1e-9, B_from_2_2=1e-9)
        @test _vt_groups(mutual) == [[phase("a"); phase("b")] |> sort]
        single = _vt_net(B_to_1_1=1e-9)
        @test _vt_groups(single) == [phase("b")]
        @test _VT._conductor_reference(single).earthed_buses == Set(["y"])
        # A line without length has no capacitance.
        single["line"]["l"]["length"] = 0.0
        @test _vt_groups(single) == [phase("a"), phase("b")]
        # Lines that share a code but carry fewer conductors read less of it.
        narrow = _vt_net(B_from_2_2=1e-9)
        narrow["line"]["m"] = merge(narrow["line"]["l"], _vt_record(
            terminal_map_from=Any["n"], terminal_map_to=Any["n"]))
        @test _vt_groups(narrow) == [phase("a"), phase("n")]

        switch(state) = _vt_with(delete!(_vt_net(), "line"), "switch", _vt_record(bus_from="x",
            bus_to="y", terminal_map_from=Any["a"], terminal_map_to=Any["b"], open_switch=state))
        @test _vt_groups(switch(false)) == [[("x", "a"), ("y", "b")]]
        @test isempty(_vt_groups(switch(true)))

        # A conductor through a bus that the case does not declare.
        through = _vt_net()
        through["line"]["m"] = merge(through["line"]["l"], _vt_record(bus_from="y", bus_to="z"))
        @test _vt_groups(through) == [[phase("a"); ("z", "a")], [phase("b"); ("z", "b")]]
    end

    @testset "elements at one bus" begin
        net = _vt_net()
        element(kind; kw...) = _vt_with(net, kind, _vt_record(; bus="x", kw...))
        joined = [sort!([phase("a"); phase("b")])]
        for (expected, input) in (
                joined => element("load"; terminal_map=Any["a", "b"], configuration="SINGLE_PHASE",
                                  p_nom=Any[10.0], q_nom=Any[0.0]),
                [phase("a"), phase("b")] => element("load"; terminal_map=Any["a", "b"],
                                  configuration="SINGLE_PHASE", p_nom=Any[0.0], q_nom=Any[0.0]),
                # Without a neutral each coil returns to earth; the second has no demand.
                [phase("b")] => element("load"; terminal_map=Any["a", "b"], configuration="WYE",
                                  p_nom=Any[10.0, 0.0], q_nom=Any[0.0, 0.0]),
                [phase("a")] => element("shunt"; terminal_map=Any["b"], G_1_1=0.1),
                joined => element("shunt"; terminal_map=Any["a", "b"], G_1_1=0.1, G_1_2=-0.1, G_2_2=0.1),
                joined => element("capacitor"; terminal_map=Any["a", "b"], configuration="SINGLE_PHASE",
                                  q_rated=Any[1e3], v_nom=400.0),
                # A dispatch range ties two terminals but holds none to earth.
                joined => element("generator"; terminal_map=Any["a", "b"], configuration="SINGLE_PHASE",
                                  p_min=Any[0.0], p_max=Any[5.0], q_min=Any[0.0], q_max=Any[0.0]),
                [phase("a"), phase("b")] => element("generator"; terminal_map=Any["a"],
                                  configuration="SINGLE_PHASE", p_min=Any[0.0], p_max=Any[5.0],
                                  q_min=Any[0.0], q_max=Any[0.0]),
                [phase("b")] => element("voltage_source"; terminal_map=Any["a"], v_magnitude=Any[230.0],
                                  v_angle=Any[0.0]))
            @test _vt_groups(input) == expected
            @test _vt_groups(_VT.NetworkTables(input)) == expected
        end
    end

    @testset "faulty data" begin
        capacitive() = _vt_net(B_to_1_1=1e-9)
        # The conductors still join; an impedance that cannot be read earths nothing.
        for damage! in (net -> net["line"]["l"]["length"] = "long",
                        net -> net["line"]["l"]["length"] = -1.0,
                        net -> net["line"]["l"]["linecode"] = "absent",
                        net -> net["linecode"]["c"]["B_to_1_1"] = "x",
                        net -> net["linecode"]["c"]["R_series_1_1"] = "x")
            net = capacitive(); damage!(net)
            @test _vt_groups(net) == [phase("a"), phase("b")]
        end
        for bad in ("x", nothing, 0, Dict{String,Any}())
            net = capacitive(); net["line"]["l"]["terminal_map_to"] = bad
            @test isempty(_vt_groups(net))
        end
        # An integer label is a fault here: parsing would have turned it into a name.
        net = capacitive(); net["line"]["l"]["terminal_map_to"] = Any[1, 2]
        @test isempty(_vt_groups(net))
        # Nor does a grounded terminal that is not in a list earth anything. This is reported.
        for (bad, reported) in (("a", true), (Any[Any["a"]], true), (nothing, false), (Any["a"], false))
            net = _vt_net(); net["bus"]["x"]["perfectly_grounded_terminals"] = bad
            findings = _VT.Finding[]
            _VT.integrity_check(net, findings)
            shape = filter(f -> f.code == "E.INT.CONNECTION_SHAPE", findings)
            @test length(shape) == reported
            @test all(f -> f.component_type === :bus && f.component_id == "x" &&
                           f.detail["field"] == "perfectly_grounded_terminals", shape)
        end
        # A demand that is not a list of numbers is no evidence of current.
        load(p) = _vt_with(_vt_net(), "load", _vt_record(bus="x", terminal_map=Any["a", "b"],
            configuration="SINGLE_PHASE", p_nom=p, q_nom=Any[0.0]))
        @test length(_vt_groups(load("x"))) == length(_vt_groups(load(Any[NaN]))) == 2
        @test length(_vt_groups(load(Any[1.0]))) == 1
    end
end

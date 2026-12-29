# The integrity checks that follow from which elements use a terminal: broken
# references, floating and unused terminals, wye devices without a neutral and winding
# terminals that nothing fixes. Expected values are worked out by hand on a source bus
# "s" that feeds a load on bus "x" over one line, with one edit per case.

using Random: MersenneTwister, shuffle

const _NU = BMOPFTools

_nu_record(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
_nu_bus(names...; kw...) = _nu_record(; terminal_names=Any[names...], kw...)
_nu_line(; kw...) = _nu_record(; bus_from="s", bus_to="x", linecode="c", length=10.0,
    terminal_map_from=Any["a", "n"], terminal_map_to=Any["a", "n"], kw...)

function _nu_net()
    _nu_record(bus=_nu_record(s=_nu_bus("a", "n"), x=_nu_bus("a", "n")),
        linecode=_nu_record(c=_nu_record(R_series_1_1=1e-3, R_series_2_2=1e-3)),
        line=_nu_record(l=_nu_line()),
        voltage_source=_nu_record(v=_nu_record(bus="s", terminal_map=Any["a", "n"],
            v_magnitude=[230.0, 0.0], v_angle=[0.0, 0.0])),
        load=_nu_record(d=_nu_record(bus="x", terminal_map=Any["a", "n"], configuration="SINGLE_PHASE",
            p_nom=[1e3], q_nom=[0.0])))
end

const _NU_CODES = ("E.INT.UNKNOWN_BUS", "E.INT.UNKNOWN_TERMINAL", "E.INT.CONNECTION_SHAPE",
    "E.INT.SWITCH_DIM_MISMATCH", "W.INT.FLOATING_LOAD_TERMINAL", "W.INT.UNUSED_BUS_TERMINAL",
    "W.INT.WYE_WITHOUT_NEUTRAL", "W.INT.UNDETERMINED_WINDING_NODE")

# The Findings of these checks after `edit!`, and the result record.
function _nu_check(edit!, net=_nu_net())
    edit!(net)
    findings = _NU.Finding[]
    result = _NU.integrity_check(net, findings)
    sort!(filter!(f -> f.code in _NU_CODES, findings); by=f -> (f.code, string(f.component_id))), result
end
_nu_codes(edit!) = [(f.code, f.component_id) for f in first(_nu_check(edit!))]

@testset "Integrity checks of terminal use" begin
    @testset "a sound case raises nothing" begin
        findings, result = _nu_check(identity)
        @test isempty(findings)
        @test result["n_reference_issues"] == 0
        @test result["n_floating_load_terminals"] == 0
        @test result["n_unused_bus_terminals"] == 0
    end

    @testset "references" begin
        findings, result = _nu_check(n -> n["load"]["d"]["bus"] = "z")
        @test ("E.INT.UNKNOWN_BUS", "d") in [(f.code, f.component_id) for f in findings]
        @test result["n_reference_issues"] == 1

        # The terminal of the load is unknown; both ends of the line are sound.
        findings, _ = _nu_check(n -> n["load"]["d"]["terminal_map"] = Any["a", "q"])
        broken = only(filter(f -> f.code == "E.INT.UNKNOWN_TERMINAL", findings))
        @test broken.detail["terminals"] == ["q"] && broken.component_type == :load

        # Both ends of a line are judged: an unknown bus at one, a terminal at the other.
        codes = _nu_codes(n -> n["line"]["l"] = _nu_line(bus_from="z", terminal_map_to=Any["a", "q"]))
        @test ("E.INT.UNKNOWN_BUS", "l") in codes && ("E.INT.UNKNOWN_TERMINAL", "l") in codes

        @test ("E.INT.UNKNOWN_TERMINAL", "x") in
            _nu_codes(n -> n["bus"]["x"]["perfectly_grounded_terminals"] = Any["q"])
        @test ("E.INT.CONNECTION_SHAPE", "l") in _nu_codes(n -> delete!(n["line"]["l"], "terminal_map_to"))
        @test ("E.INT.CONNECTION_SHAPE", "l") in _nu_codes(n -> n["line"]["l"]["bus_to"] = 3)
        @test ("E.INT.CONNECTION_SHAPE", "l") in _nu_codes(n -> n["line"]["l"] = "x")
        # Integers become names when a case is parsed. In a case that was not, they are a fault.
        integers(n) = (n["bus"]["x"] = _nu_bus("1", "2"); n["line"]["l"]["terminal_map_to"] = Any[1, 2])
        @test ("E.INT.CONNECTION_SHAPE", "l") in _nu_codes(integers)
        @test _nu_codes(n -> n["switch"] = _nu_record(w=_nu_record(bus_from="s", bus_to="x",
            terminal_map_from=Any["a", "n"], terminal_map_to=Any["a"]))) == [("E.INT.SWITCH_DIM_MISMATCH", "w")]
        # The target set is unknown here, so nothing is concluded about its terminals.
        for bad in ("x", Any[1.0], nothing)
            @test !any(c -> c[1] == "E.INT.UNKNOWN_TERMINAL",
                _nu_codes(n -> n["bus"]["x"]["terminal_names"] = bad))
        end
    end

    @testset "a grounded terminal may be given as an integer" begin
        # Both buses earth terminal 4 and a four-pole switch joins them, so the current of
        # its fourth pole is not determined. The label is the integer 4 or its name.
        poles = Any["1", "2", "3", "4"]
        function net_(label)
            bus() = _nu_bus(poles...; perfectly_grounded_terminals=Any[label])
            _nu_record(bus=_nu_record(s=bus(), x=bus()),
                switch=_nu_record(sw=_nu_record(bus_from="s", bus_to="x", open_switch=false,
                    terminal_map_from=copy(poles), terminal_map_to=copy(poles))),
                voltage_source=_nu_record(v=_nu_record(bus="s", terminal_map=copy(poles),
                    v_magnitude=[230.0, 230.0, 230.0, 0.0], v_angle=[0.0, -2pi / 3, 2pi / 3, 0.0])))
        end
        for label in (4, "4")
            findings = _NU.Finding[]
            _NU.integrity_check(net_(label), findings)
            @test count(f -> f.code == "E.INT.IDEAL_LOOP", findings) == 1
            fixed, _ = fix_case(net_(label))
            @test fixed["switch"]["sw"]["terminal_map_from"] == ["1", "2", "3"]
        end
    end

    @testset "floating terminals" begin
        only_neutral = _nu_line(terminal_map_from=Any["n"], terminal_map_to=Any["n"])
        findings, result = _nu_check(n -> n["line"]["l"] = only_neutral)
        @test only(findings).code == "W.INT.FLOATING_LOAD_TERMINAL"
        @test only(findings).detail == Dict{String,Any}("bus" => "x", "terminals" => ["a"])
        @test result["n_floating_load_terminals"] == 1
        # A neutral that no branch reaches does not count, and an open switch is wiring.
        @test isempty(_nu_codes(n -> n["line"]["l"] = _nu_line(terminal_map_from=Any["a"], terminal_map_to=Any["a"])))
        @test isempty(_nu_codes(n -> (n["line"]["l"] = only_neutral; n["switch"] = _nu_record(w=_nu_record(
            bus_from="s", bus_to="x", terminal_map_from=Any["a"], terminal_map_to=Any["a"], open_switch=true)))))
        # The source pins the terminals of its bus, wired or not, used or not.
        @test isempty(_nu_codes(n -> (n["bus"]["s"] = _nu_bus("a", "b", "c", "n");
            n["load"]["e"] = _nu_record(bus="s", terminal_map=Any["b", "n"], configuration="SINGLE_PHASE",
                p_nom=[1e3], q_nom=[0.0]))))
        # A terminal that the bus does not declare is still wired when the line names it too.
        undeclared(n) = (n["line"]["l"]["terminal_map_to"] = Any["q", "n"]; n["load"]["d"]["terminal_map"] = Any["q", "n"])
        @test !any(c -> c[1] == "W.INT.FLOATING_LOAD_TERMINAL", _nu_codes(undeclared))
    end

    @testset "unused terminals" begin
        spare(n; kw...) = n["bus"]["x"] = _nu_bus("a", "n", "p"; kw...)
        findings, result = _nu_check(spare)
        @test only(findings).code == "W.INT.UNUSED_BUS_TERMINAL"
        @test only(findings).detail == Dict{String,Any}("bus" => "x", "terminals" => ["p"])
        @test result["n_unused_bus_terminals"] == 1
        @test isempty(_nu_codes(n -> spare(n; perfectly_grounded_terminals=Any["p"])))
        for (kind, record) in ("capacitor" => _nu_record(bus="x", terminal_map=Any["p", "n"],
                                   configuration="SINGLE_PHASE", q_rated=[1e3], v_nom=230.0),
                               "shunt" => _nu_record(bus="x", terminal_map=Any["p"], G_1_1=0.1))
            @test isempty(_nu_codes(n -> (spare(n); n[kind] = _nu_record(e=record))))
        end
        # A text is not a list of names, so its characters are not terminals.
        @test !any(c -> c[1] == "W.INT.UNUSED_BUS_TERMINAL", _nu_codes(n -> n["bus"]["x"]["terminal_names"] = "xy"))
    end

    @testset "wye without a neutral" begin
        wye(n, map) = merge!(n["load"]["d"], _nu_record(configuration="WYE", terminal_map=map))
        @test isempty(_nu_codes(n -> wye(n, Any["a", "n"])))
        finding = only(first(_nu_check(n -> wye(n, Any["a"]))))
        @test finding.code == "W.INT.WYE_WITHOUT_NEUTRAL"
        @test finding.detail["bus_neutral_terminals"] == ["n"]
        # The declared conventions decide what a neutral is.
        conventions = _nu_record(phase=Any["n"], neutral=Any["a"])
        @test isempty(_nu_codes(n -> (wye(n, Any["a"]); n["terminal_conventions"] = conventions)))
    end

    @testset "winding terminals that nothing fixes" begin
        # An isolated secondary that nothing else touches can shift freely. Two units have
        # one free group each; an element at one of them leaves the other.
        unit(bus) = _nu_record(bus_from="x", terminal_map_from=Any["a", "n"], bus_to=bus,
            terminal_map_to=Any["1", "2"], v_nom_from=230.0, v_nom_to=115.0, s_rating=1e4,
            r_series_from=0.01, x_series_from=0.02, r_series_to=0.0, x_series_to=0.0)
        function secondaries(n)
            n["bus"]["y"] = _nu_bus("1", "2"); n["bus"]["z"] = _nu_bus("1", "2")
            n["transformer"] = _nu_record(single_phase=_nu_record(t=unit("y"), u=unit("z")))
        end
        free(edit!) = [f.detail["buses"] => f.detail["transformers"] for f in first(_nu_check(edit!))
                       if f.code == "W.INT.UNDETERMINED_WINDING_NODE"]
        @test sort(free(secondaries)) == [["y"] => ["t"], ["z"] => ["u"]]
        load(map) = _nu_record(bus="y", terminal_map=map, configuration="SINGLE_PHASE", p_nom=[1.0], q_nom=[0.0])
        @test free(n -> (secondaries(n); n["load"]["e"] = load(Any["1", "2"]))) == [["z"] => ["u"]]
        # A shunt to earth is passive: it takes part in the test and fixes the voltage.
        @test free(n -> (secondaries(n); n["shunt"] = _nu_record(
            e=_nu_record(bus="y", terminal_map=Any["1"], G_1_1=0.1)))) == [["z"] => ["u"]]
    end

    @testset "the order of the dictionaries does not matter" begin
        reordered(rng, x) = x
        reordered(rng, x::Dict) = (out = Dict{String,Any}(); sizehint!(out, 4length(x) + 40);
            foreach(k -> out[k] = reordered(rng, x[k]), shuffle(rng, sort!(collect(keys(x))))); out)
        function broken()
            net = _nu_net()
            net["bus"]["x"] = _nu_bus("a", "n", "p")
            net["load"]["e"] = _nu_record(bus="x", terminal_map=Any["b", "q"], configuration="WYE")
            net["load"]["f"] = _nu_record(bus="z", terminal_map=Any["a"], configuration="WYE")
            return net
        end
        key(f) = (f.code, f.component_id, f.message)
        expected = key.(first(_nu_check(identity, broken())))
        @test length(expected) >= 4
        rng = MersenneTwister(3)
        for _ in 1:3
            @test key.(first(_nu_check(identity, reordered(rng, broken())))) == expected
        end
    end
end

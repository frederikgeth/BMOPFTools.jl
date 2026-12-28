# Free taps on transformers that feed nothing (#973): the Finding
# I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS and pass 12 of `fix_case`.
#
# Expected sets are read off the network. Voltages follow from the turns ratio of
# an unloaded unit, V_to = V_from/(N0·tap), which is exact without a load.

using Test, BMOPFTools, JuMP, Ipopt, JSON3

# Well above SOLVER_TIGHT's 1e-11 and far below the effect of a 1 % tap step.
const _UT_SOLVED_RTOL = 1e-6
# The core current causes a voltage drop in the leakage that the closed form
# leaves out: 0.5 A over 0.006 Ω is 1e-5 of 240 V, so 1e-3 leaves room.
const _UT_LEAKAGE_RTOL = 1e-3
const _UT_CODE = "I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS"

#   src ─ T1 ─ a1 ── a2 (load)
#       └ T2 ─ b1 ── b2 (nothing)
# Single-phase units, 11 kV : 240 V, both with a free tap from 0.9 to 1.1.
function _ut_net(; tap2=1.0, core=0.0, source=11000.0)
    unit(lv; kw...) = Dict{String,Any}("bus_from" => "src", "bus_to" => lv,
        "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
        "v_nom_from" => 11000.0, "v_nom_to" => 240.0, "s_rating" => 50e3,
        "r_series_from" => 12.0, "x_series_from" => 48.0,
        "tap" => 1.0, "tap_min" => 0.9, "tap_max" => 1.1, (string(k) => v for (k, v) in kw)...)
    line(a, b) = Dict{String,Any}("bus_from" => a, "bus_to" => b, "length" => 50.0, "linecode" => "lc",
        "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"])
    bus(; kw...) = Dict{String,Any}("terminal_names" => ["1", "n"],
        "perfectly_grounded_terminals" => ["n"], (string(k) => v for (k, v) in kw)...)
    band = (vpn_min=[216.0], vpn_max=[264.0])
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("src" => bus(), "a1" => bus(), "a2" => bus(; band...),
                                  "b1" => bus(), "b2" => bus()),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["1"], "v_magnitude" => [source], "v_angle" => [0.0], "cost" => [1.0])),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
            "R_series_1_1" => 5e-4, "X_series_1_1" => 1e-4, "R_series_2_2" => 5e-4, "X_series_2_2" => 1e-4)),
        "line" => Dict{String,Any}("a" => line("a1", "a2"), "b" => line("b1", "b2")),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "a2", "terminal_map" => ["1", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [10e3], "q_nom" => [2e3])),
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}(
            "T1" => unit("a1"), "T2" => unit("b1"; tap=tap2))))
    # A core shunt of `core` siemens on the secondary of the empty unit.
    core > 0 && (net["shunt"] = Dict{String,Any}("core" => Dict{String,Any}("bus" => "b1",
        "terminal_map" => ["1"], "G_1_1" => core, "B_1_1" => 0.0)))
    net
end
_ut_unit(net, id="T2") = net["transformer"]["single_phase"][id]
_ut_named(net) = (f = Finding[]; domain_rules_check(net, f); sort!([x.component_id for x in f if x.code == _UT_CODE]))
const _UT_ONLY = (; apply_largest_component=false, apply_simplify_network=false, apply_remove_zero_loads=false,
                  apply_source_bus_bounds=false, apply_remove_earthed_ideal_conductors=false,
                  apply_fix_unloaded_taps=true)
_ut_fix(net) = ((out, mf) = fix_case(net; recipe=FixRecipe(; _UT_ONLY...));
                (out, filter(e -> e.rule == "fix_unloaded_taps", mf.entries)))
_ut_judged(net, id="T2") = only(u for u in BMOPFTools._unloaded_free_taps(net) if u.id == id)
_ut_shunted(tm; bus="b2", kw...) = (n = _ut_net(); n["shunt"] = Dict{String,Any}("s" => Dict{String,Any}(
    "bus" => bus, "terminal_map" => tm, (string(k) => v for (k, v) in kw)...)); n)
_ut_skipped(net) = (es = last(_ut_fix(net)); [e.component_id for e in es if startswith(e.note, "skipped:")])
# V² at the lowest tap less V² at the highest, for a tap from 0.9 to 1.1.
const _UT_SPREAD = 1 / 0.9^2 - 1 / 1.1^2
const _UT_OMEGA = 2pi * 50
# `km` kilometers of cable with 0.3 µF/km behind T2, whose secondary is at `volts`.
function _ut_cable(km; volts=240.0, tap=1.0, regulator=false)
    net = _ut_net(tap2=tap); c = _UT_OMEGA * 0.3e-6 / 1000 / 2
    net["linecode"]["cable"] = merge(net["linecode"]["lc"], Dict{String,Any}("B_from_1_1" => c, "B_to_1_1" => c))
    merge!(net["line"]["b"], Dict{String,Any}("linecode" => "cable", "length" => 1000.0 * km))
    t = _ut_unit(net); t["v_nom_to"] = volts
    regulator || return net
    # A type B regulator of 5 MVA behind 1.5 Ω that both units share.
    delete!(net["transformer"]["single_phase"], "T2")
    foreach(k -> delete!(t, k), ("tap", "tap_min", "tap_max"))
    merge!(t, Dict{String,Any}("tap_ratio" => tap, "tap_ratio_min" => 0.9, "tap_ratio_max" => 1.1,
        "regulator_type" => "B", "s_rating" => 5e6, "r_series_from" => 0.1, "x_series_from" => 0.4))
    net["transformer"]["single_phase_autotransformer"] = Dict{String,Any}("T2" => t)
    net["bus"]["s0"] = deepcopy(net["bus"]["src"]); net["voltage_source"]["vs"]["bus"] = "s0"
    net["linecode"]["up"] = Dict{String,Any}("$(p)_series_$(k)_$(k)" => 1.5 for p in ("R", "X"), k in 1:2)
    net["line"]["up"] = merge(net["line"]["a"], Dict{String,Any}("bus_from" => "s0", "bus_to" => "src",
        "length" => 1.0, "linecode" => "up"))
    net
end

@testset "Free taps on transformers that feed nothing" begin
    @testset "which units are named" begin
        net = _ut_net()
        @test _ut_named(net) == ["T2"]
        f = only(x for x in analyze(net).findings if x.code == _UT_CODE)
        @test f.severity == BMOPFTools.INFO
        @test (f.detail["sides"], f.detail["buses"], f.detail["n_downstream_shunts"]) == (["to"], ["b1"], 0)
        @test (f.detail["n_downstream_buses"], f.detail["downstream_buses"]) == (2, ["b1", "b2"])
        @test only(f.detail["taps"]) == Dict("regulator" => nothing, "min" => 0.9, "max" => 1.1, "stored" => 1.0,
                                                "declared" => true)

        # A load, a generator or an IBR anywhere downstream, also beyond another unit.
        for (family, record) in ("load" => net["load"]["ld"],
                "generator" => Dict{String,Any}("terminal_map" => ["1", "n"], "configuration" => "SINGLE_PHASE",
                                                "p_min" => [0.0], "p_max" => [1e3]))
            served = _ut_net()
            get!(served, family, Dict{String,Any}())["new"] = merge(record, Dict{String,Any}("bus" => "b2"))
            @test isempty(_ut_named(served))
        end
        chain = _ut_net()
        # T2 feeds T3.
        chain["bus"]["c1"] = deepcopy(chain["bus"]["b1"])
        chain["transformer"]["single_phase"]["T3"] = merge(_ut_unit(chain), Dict{String,Any}(
            "bus_from" => "b2", "bus_to" => "c1", "v_nom_from" => 240.0, "v_nom_to" => 240.0))
        @test _ut_named(chain) == ["T2", "T3"]
        chain["load"]["far"] = merge(chain["load"]["ld"], Dict{String,Any}("bus" => "c1"))
        @test isempty(_ut_named(chain))

        # No free tap: no bounds, equal bounds, invalid bounds.
        for change in (t -> (delete!(t, "tap_min"); delete!(t, "tap_max")), t -> t["tap_min"] = 1.1,
                       t -> t["tap_min"] = 1.2)
            fixed = _ut_net(); change(_ut_unit(fixed))
            @test isempty(_ut_named(fixed))
        end
        # More buses than the detail lists.
        long = _ut_net()
        for k in 3:14
            long["bus"]["b$k"] = deepcopy(long["bus"]["b1"])
            long["line"]["b$k"] = merge(long["line"]["b"], Dict{String,Any}("bus_from" => "b$(k-1)", "bus_to" => "b$k"))
        end
        report = analyze(long); f = only(x for x in report.findings if x.code == _UT_CODE)
        @test only(report.results[:domain_rules]["unloaded_free_taps"]) ==
              Dict("subtype" => "single_phase", "id" => "T2", "downstream_buses" => sort!(["b$k" for k in 1:14]))
        @test (f.detail["n_downstream_buses"], length(f.detail["downstream_buses"])) == (14, 10)
        # A load of zero power still marks a customer; the default `fix_case`
        # removes it first, so the pass then holds the tap.
        zero_load = _ut_net()
        zero_load["load"]["z"] = merge(zero_load["load"]["ld"], Dict{String,Any}("bus" => "b2", "p_nom" => [0.0], "q_nom" => [0.0]))
        @test isempty(_ut_named(zero_load)) && isempty(last(_ut_fix(zero_load)))
        out, _ = fix_case(zero_load; recipe=FixRecipe(; _UT_ONLY..., apply_remove_zero_loads=true))
        @test _ut_unit(out)["tap_min"] == 1.0
        # A unit written the other way round, with the empty side as its from side.
        flipped = _ut_net(); t = _ut_unit(flipped)
        t["bus_from"], t["bus_to"] = "b1", "src"; t["v_nom_from"], t["v_nom_to"] = 240.0, 11000.0
        @test _ut_named(flipped) == ["T2"]
    end

    @testset "the power that the tap decides" begin
        # Power at 240 V, G·V² and B·V², and what the range of the tap changes in it.
        # The unit has 50 kVA, so the tap may decide 500 VA.
        for (label, g, b, named) in (
                ("1 % magnetizing", 0.0, -500 / 240^2, true), ("5 % magnetizing", 0.0, -2500 / 240^2, false),
                ("100 W core", 100 / 240^2, 0.0, true), ("a trace of susceptance", 0.0, 1e-300, true),
                ("0.5 S conductance", 0.5, 0.0, false), ("0.5 S capacitance", 0.0, 0.5, false),
                ("0.5 S inductance", 0.0, -0.5, false), ("just below 500 VA", 499 / _UT_SPREAD / 240^2, 0.0, true),
                ("just above 500 VA", 501 / _UT_SPREAD / 240^2, 0.0, false))
            @testset "$label" begin
                net = _ut_shunted(["1"]; G_1_1=g, B_1_1=b); u = _ut_judged(net)
                @test isapprox(u.no_load_va, hypot(g, b) * 240^2; rtol=RTOL_IDENTITY)
                @test isapprox(u.no_load_w, g * 240^2; rtol=RTOL_IDENTITY)
                @test isapprox(u.tap_dependent_va, hypot(g, b) * 240^2 * _UT_SPREAD; rtol=RTOL_IDENTITY)
                @test _ut_named(net) == (named ? ["T2"] : String[])
                @test _ut_skipped(net) == (named ? String[] : ["T2"])
                @test occursin("Estimated no-load power", only(last(_ut_fix(net))).note)
            end
        end
        # Line charging, ωC·V² of the whole cable, by its size against the rating.
        for (km, volts, regulator, named) in ((5, 240.0, false, true), (1, 11000.0, false, false),
                (5, 11000.0, false, false), (1, 11000.0, true, true), (5, 11000.0, true, true))
            net = _ut_cable(km; volts, regulator)
            @test isapprox(_ut_judged(net).no_load_va, _UT_OMEGA * 0.3e-6 * km * volts^2; rtol=RTOL_IDENTITY)
            @test _ut_named(net) == (named ? ["T2"] : String[])
        end
        # A type B regulator raises V² by the square of its ratio.
        @test isapprox(_ut_judged(_ut_cable(5; volts=11000.0, regulator=true, tap=1.1)).no_load_va,
                       _UT_OMEGA * 1.5e-6 * 11000^2 * 1.21; rtol=RTOL_IDENTITY)

        # One rule for all records: a capacitor, the terms of a phase-to-neutral
        # shunt, the legacy excitation of the unit, and a unit further down.
        cap = _ut_net(); cap["capacitor"] = Dict{String,Any}("c" => Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["1", "n"], "configuration" => "SINGLE_PHASE", "q_rated" => [1e3], "v_nom" => 240.0))
        own = _ut_net(); merge!(_ut_unit(own), Dict{String,Any}("g_no_load" => 0.0, "b_no_load" => -1e3 / 240^2))
        b = 1e3 / 240^2
        for net in (cap, own, _ut_shunted(["1", "n"]; B_1_1=b, B_1_2=-b, B_2_1=-b, B_2_2=b))
            @test isapprox(_ut_judged(net).no_load_va, 1e3; rtol=RTOL_IDENTITY)
        end
        # A capacitor does not hide a reactor of the same size.
        both = _ut_shunted(["1"]; B_1_1=0.5); both["shunt"]["r"] = merge(both["shunt"]["s"], Dict{String,Any}("B_1_1" => -0.5))
        @test isapprox(_ut_judged(both).no_load_va, 2 * 0.5 * 240^2; rtol=RTOL_IDENTITY)
        # A neutral earth or reactor is at no voltage; the supply side does not count.
        for net in (_ut_shunted(["n"]; B_1_1=0.5), _ut_shunted(["n"]; G_1_1=0.5), _ut_shunted(["1"]; bus="a2", B_1_1=0.5))
            @test _ut_judged(net).no_load_va == 0
        end
        # Three phases: a delta of susceptance b draws 3·b·(√3 V)², a star 3·b·V².
        draw(Y) = last(BMOPFTools._no_load_draw(["1", "2", "3"], Y, _ -> false, 240.0, 3))
        delta = im * b * [2.0 -1 -1; -1 2 -1; -1 -1 2]
        @test isapprox(draw(delta), 9 * b * 240^2; rtol=RTOL_IDENTITY)
        @test isapprox(draw(im * b * [1.0 0 0; 0 1 0; 0 0 1]), 3 * b * 240^2; rtol=RTOL_IDENTITY)
        # On the secondary of a four-wire delta with 120 V legs the high leg has √3
        # times that to the neutral, and any two phases are 240 V apart.
        path = joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json")
        for (tm, volts) in ((["c", "n"], sqrt(3) * 120), (["a", "n"], 120.0), (["a", "c"], 240.0), (["a", "b"], 240.0))
            net = parse_bmopf(path); empty!(net["load"])
            for sub in values(net["transformer"]), t in values(sub)
                merge!(t, Dict{String,Any}("tap" => 1.0, "tap_min" => 0.9, "tap_max" => 1.1))
            end
            net["shunt"] = Dict{String,Any}("s" => Dict{String,Any}("bus" => "svc", "terminal_map" => tm,
                "G_1_1" => 1e-3, "G_1_2" => -1e-3, "G_2_1" => -1e-3, "G_2_2" => 1e-3))
            @test isapprox(_ut_judged(net, "power").no_load_va, 1e-3 * volts^2; rtol=RTOL_IDENTITY)
        end
        # At the threshold itself, 500 VA of 50 kVA, the tap is held; the detail
        # gives both sides of the comparison.
        at_limit = _ut_shunted(["1"]; G_1_1=500 / _UT_SPREAD / 240^2)
        @test _ut_named(at_limit) == ["T2"] && isempty(_ut_skipped(at_limit))
        d = only(f for f in analyze(at_limit).findings if f.code == _UT_CODE).detail
        @test (d["tap_dependent_limit_share"], d["tap_dependent_limit_va"], d["s_rating_va"]) == (0.01, 500.0, 50e3)
        # A unit without a valid rating is left alone when something draws power
        # behind it, and is named when nothing does.
        for rating in (nothing, 0.0, -50e3, NaN)
            blank = _ut_shunted(["1"]; G_1_1=1e-3); quiet = _ut_net()
            for net in (blank, quiet)
                rating === nothing ? delete!(_ut_unit(net), "s_rating") : (_ut_unit(net)["s_rating"] = rating)
            end
            @test _ut_skipped(blank) == ["T2"] && isempty(_ut_named(blank))
            @test _ut_named(quiet) == ["T2"]
        end
        # A record that cannot be read is left alone as well.
        @test _ut_skipped(_ut_shunted(["1"]; G_1_1=NaN)) == ["T2"]
        # Within a narrow range the tap decides little, but 28.8 kVA overloads a
        # unit of 20 kVA.
        narrow = _ut_shunted(["1"]; B_1_1=0.5); merge!(_ut_unit(narrow), Dict{String,Any}("tap_min" => 0.999, "tap_max" => 1.001))
        @test isempty(_ut_skipped(narrow))
        _ut_unit(narrow)["s_rating"] = 20e3
        @test _ut_named(narrow) == ["T2"] && _ut_skipped(narrow) == ["T2"]
        @test occursin("rating of", only(last(_ut_fix(narrow))).note)
    end

    @testset "core branches imported from OpenDSS" begin
        # Two empty Dy units of 100 kVA with 0.2 % loss, and 1 % or no magnetizing
        # current: the import turns the core into a shunt on the secondary bus.
        net = mktempdir() do dir
            path = joinpath(dir, "cores.dss")
            unit(name, imag) = "New Transformer.$name phases=3 windings=2 buses=(sourcebus, $name.1.2.3.0) " *
                "conns=(delta wye) kvs=(11 0.415) kvas=(100 100) xhl=4 %noloadloss=0.2 %imag=$imag\n"
            write(path, "Clear\nNew Circuit.c basekv=11 pu=1.0 phases=3 bus1=sourcebus\n" * unit("t0", 0) * unit("t1", 1) *
                "Set VoltageBases=[11 0.415]\nCalcVoltageBases\nSolve\n")
            from_dss(path)
        end
        units = only(values(filter(kv -> !isempty(kv[2]), net["transformer"])))
        for t in values(units); merge!(t, Dict{String,Any}("tap_min" => 0.9, "tap_max" => 1.1)); end
        for (id, imag) in (("t0", 0.0), ("t1", 0.01))
            u = _ut_judged(net, id)
            @test isapprox(u.no_load_va, 100e3 * hypot(0.002, imag); rtol=_UT_LEAKAGE_RTOL)
            @test isapprox(u.no_load_w, 200.0; rtol=_UT_LEAKAGE_RTOL)
        end
        @test sort(_ut_named(net)) == ["t0", "t1"] && isempty(_ut_skipped(net))
    end

    @testset "a regulator bank imported from OpenDSS" begin
        # The arrangement of the IEEE feeders: a substation unit, three single-phase
        # regulators and a line.
        function feeder(load)
            net = mktempdir() do dir
                path = joinpath(dir, "regulators.dss")
                reg(k) = "New Transformer.reg$k phases=1 windings=2 buses=(650.$k rg60.$k) kvs=(2.4 2.4) kvas=(1666 1666) xhl=0.01\n"
                write(path, "Clear\nNew Circuit.c basekv=115 pu=1.0 phases=3 bus1=sourcebus\n" *
                    "New Transformer.sub phases=3 windings=2 buses=(sourcebus 650) conns=(delta wye) kvs=(115 4.16) kvas=(5000 5000) xhl=8\n" *
                    join(reg(k) for k in 1:3) *
                    "New Line.l1 bus1=rg60.1.2.3 bus2=632.1.2.3 r1=0.3 x1=0.6 r0=0.9 x0=1.8 c1=10 c0=5 length=0.6\n" * load *
                    "Set VoltageBases=[115 4.16]\nCalcVoltageBases\nSolve\n")
                from_dss(path)
            end
            units = [t for sub in values(net["transformer"]) for (id, t) in sub if startswith(id, "reg")]
            @test length(units) == 3
            for t in units; merge!(t, Dict{String,Any}("tap_min" => 0.9, "tap_max" => 1.1)); end
            net
        end
        idle = feeder("")
        @test sort(_ut_named(idle)) == ["reg1", "reg2", "reg3"]
        @test length(last(_ut_fix(idle))) == 3 && isempty(_ut_skipped(idle))
        served = feeder("New Load.ld bus1=632.1.2.3 phases=3 conn=wye kv=4.16 kw=300 kvar=100\n")
        @test isempty(_ut_named(served)) && isempty(last(_ut_fix(served)))
    end

    @testset "a tie to another supply" begin
        tie(open) = Dict{String,Any}("bus_from" => "a2", "bus_to" => "b2", "open_switch" => open,
            "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"])
        net = _ut_net(); net["switch"] = Dict{String,Any}("tie" => tie(false))
        # Both units supply the load, so there is nothing to report on either.
        @test isempty(_ut_named(net)) && isempty(last(_ut_fix(net)))
        # Without the load neither unit has a side that is downstream, and the
        # manifest says so, without a claim about customers. The order is that of
        # the ids, not of the search.
        empty!(net["load"])
        @test isempty(_ut_named(net)) && _ut_skipped(net) == ["T1", "T2"]
        @test all(e -> occursin("cannot be told", e.note) && !occursin("customer", e.note) &&
                       !occursin("feeds no", e.note), last(_ut_fix(net)))
        net["load"] = _ut_net()["load"]
        net["switch"]["tie"] = tie(true)
        @test _ut_named(net) == ["T2"]
        # Two units on one busbar and the same conductors: each is a second path
        # for the other.
        double = _ut_net(); double["transformer"]["single_phase"]["T3"] = deepcopy(_ut_unit(double))
        @test isempty(_ut_named(double)) && _ut_skipped(double) == ["T2", "T3"]
        double["load"]["b"] = merge(double["load"]["ld"], Dict{String,Any}("bus" => "b2"))
        @test isempty(last(_ut_fix(double)))
    end

    @testset "current limits" begin
        # 1 km of 11 kV cable behind the 5 MVA regulator draws ωC·V = 1.037 A. The
        # limits stand on the cable, its line code, a switch before it and the unit.
        amps = _UT_OMEGA * 0.3e-6 * 11000
        function limited(place, limit)
            net = _ut_cable(1; volts=11000.0, regulator=true)
            t = net["transformer"]["single_phase_autotransformer"]["T2"]
            place === :line && (net["line"]["b"]["i_max"] = [limit, limit])
            place === :s_max && (net["line"]["b"]["s_max"] = [limit * 11000, limit * 11000])
            place === :code && (net["linecode"]["cable"]["i_max"] = [limit, limit])
            place in (:i_max_from, :i_max_to) && (t[string(place)] = [limit])
            if place === :switch
                net["bus"]["b0"] = deepcopy(net["bus"]["b1"]); t["bus_to"] = "b0"
                net["switch"] = Dict{String,Any}("sw" => Dict{String,Any}("bus_from" => "b0", "bus_to" => "b1",
                    "open_switch" => false, "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
                    "i_max" => [limit, limit]))
            end
            net
        end
        for place in (:line, :s_max, :code, :switch, :i_max_from, :i_max_to)
            @testset "$place" begin
                @test _ut_skipped(limited(place, 0.99 * amps)) == ["T2"]
                @test isempty(_ut_skipped(limited(place, 1.01 * amps)))
                # The Finding is about the purpose of the tap, not about holding it.
                @test _ut_named(limited(place, 0.99 * amps)) == ["T2"]
            end
        end
        # The held case that the skip avoids has no solution; the free one has.
        net = limited(:line, 1.0); solve(n) = solve_opf(n; optimizer=Ipopt.Optimizer)["termination_status"]
        held = deepcopy(net); t = held["transformer"]["single_phase_autotransformer"]["T2"]
        t["tap_ratio_min"] = t["tap_ratio_max"] = 1.0
        @test solve(net) in SOLVED_STATUSES && !(solve(held) in SOLVED_STATUSES)
        # Nothing draws current, so a limit of zero does not matter.
        quiet = _ut_net(); quiet["line"]["b"]["i_max"] = [0.0, 0.0]
        @test isempty(_ut_skipped(quiet))
        # An earth rod on a neutral of its own carries none of it.
        rod = limited(:line, 1.01 * amps); rod["bus"]["rod"] = Dict{String,Any}("terminal_names" => ["n"],
            "perfectly_grounded_terminals" => ["n"])
        rod["line"]["rod"] = merge(rod["line"]["a"], Dict{String,Any}("bus_from" => "b2", "bus_to" => "rod",
            "terminal_map_from" => ["n"], "terminal_map_to" => ["n"], "i_max" => [0.1]))
        rod["line"]["bond"] = merge(rod["line"]["rod"], Dict{String,Any}("bus_from" => "src"))
        @test isempty(_ut_skipped(rod)) && _ut_named(rod) == ["T2"]
        # Of two cables in parallel, one may carry its own charging and the half of
        # the other at the far end.
        ring = limited(:line, 1.49 * amps)
        ring["line"]["b2"] = merge(ring["line"]["b"], Dict{String,Any}("i_max" => [1e3, 1e3]))
        @test _ut_skipped(ring) == ["T2"]
        ring["line"]["b"]["i_max"] = [1.51 * amps, 1.51 * amps]
        @test isempty(_ut_skipped(ring))
    end

    @testset "each unit and each coil has its own rating" begin
        # Nearly all of the power S = B·V² is on phase 1, so one unit of a bank, or one of the
        # three coils of a delta-wye unit, carries it. With a range that reaches down to
        # S·0.988², a rating of 0.985·S per coil is met by the free tap only.
        S = 11.4e3; volts = 11000.0; wires = ["1", "2", "3", "n"]
        function net3(kind, rating)
            net = _ut_net()
            for b in ("src", "b1", "b2"); net["bus"][b]["terminal_names"] = wires; end
            merge!(net["voltage_source"]["vs"], Dict{String,Any}("terminal_map" => wires[1:3],
                "v_magnitude" => fill(volts, 3), "v_angle" => [0.0, -2pi/3, 2pi/3], "cost" => fill(1.0, 3)))
            # Behind the units: b1, the shunt on its phase 1, and nothing else.
            delete!(net["line"], "b"); delete!(net["bus"], "b2")
            # 20 W per phase give each free tap a best value, so that the solver does not
            # stall; the margins of 1 % and 1.5 % of S are larger.
            net["shunt"] = Dict{String,Any}("s$k" => Dict{String,Any}("bus" => "b1", "terminal_map" => ["$k"],
                "G_1_1" => 20 / volts^2, "B_1_1" => (k == 1 ? S / volts^2 : 0.0)) for k in 1:3)
            units = net["transformer"]["single_phase"]; t = pop!(units, "T2")
            foreach(k -> delete!(units["T1"], k), ("tap_min", "tap_max"))
            foreach(k -> delete!(t, k), ("tap", "tap_min", "tap_max"))
            merge!(t, Dict{String,Any}("v_nom_to" => volts, "r_series_from" => 0.01, "x_series_from" => 0.04))
            if kind == "delta_wye"            # raises the voltage by 1/tap
                net["transformer"]["delta_wye"] = Dict{String,Any}("R1" => merge(t, Dict{String,Any}(
                    "v_nom_from" => sqrt(3) * volts, "v_nom_to" => sqrt(3) * volts,
                    "terminal_map_from" => wires[1:3], "terminal_map_to" => wires, "s_rating" => 3 * rating,
                    "tap" => 1.0, "tap_min" => 1.0, "tap_max" => 1 / 0.988)))
            else
                net["transformer"][kind] = Dict{String,Any}("R$k" => merge(t, Dict{String,Any}(
                    "terminal_map_from" => ["$k", "n"], "terminal_map_to" => ["$k", "n"], "s_rating" => rating,
                    "tap_ratio" => 1.0, "tap_ratio_min" => 0.988, "tap_ratio_max" => 1.0, "regulator_type" => "B"))
                    for k in 1:3)
            end
            net
        end
        solves(n) = solve_opf(n; optimizer=Ipopt.Optimizer)["termination_status"] in SOLVED_STATUSES
        function held(net, kind)
            out = deepcopy(net); keys_of = BMOPFTools._tap_keys(kind)
            for t in values(out["transformer"][kind]), k in keys_of; t[k] = 1.0; end
            out
        end
        for kind in ("single_phase_autotransformer", "delta_wye"), share in (0.985, 1.01)
            @testset "$kind at $share" begin
                net = net3(kind, share * S); ids = sort!(collect(keys(net["transformer"][kind])))
                @test solves(net)
                # The pass holds the tap exactly where the solve of the held case succeeds.
                can_hold = solves(held(net, kind))
                @test can_hold == (share > 1)
                @test _ut_skipped(net) == (can_hold ? String[] : ids)
                @test solves(first(_ut_fix(net)))
                # The Finding names the units in both cases, and gives the limit.
                found = [f for f in analyze(net).findings if f.code == _UT_CODE]
                @test sort!([f.component_id for f in found]) == ids
                @test all(f -> (f.detail["limit_at_held_tap"] === nothing) == can_hold, found)
                @test all(f -> occursin("infeasible", f.message) == !can_hold, found)
            end
        end
        # The series impedance of the unit raises the voltage, and so the power, above
        # its value at nominal voltage. Ranges are 0.996 to 1, `leakage` is the drop at
        # the no-load current. Whether the held case solves is what the solve says; the
        # pass may leave a tap free that would hold, but not the reverse.
        for (leakage, share, held_solves) in ((0.01, 1.006, false), (0.01, 1.05, true),
                                              (0.05, 1.05, false), (0.05, 1.25, true))
            @testset "leakage $leakage, rating $share" begin
                kind = "single_phase_autotransformer"; net = net3(kind, share * S)
                for t in values(net["transformer"][kind])
                    merge!(t, Dict{String,Any}("x_series_from" => leakage * volts^2 / S, "tap_ratio_min" => 0.996))
                end
                @test solves(net)
                @test solves(held(net, kind)) == held_solves
                @test isempty(_ut_skipped(net)) == held_solves
            end
        end
        # The same rise can break a voltage limit: 1 % of 11 kV is 110 V.
        for (limit, skipped) in ((11050.0, true), (11300.0, false))
            kind = "single_phase_autotransformer"; net = net3(kind, 5e6)
            for t in values(net["transformer"][kind]); t["x_series_from"] = 0.01 * volts^2 / S; end
            net["bus"]["b1"]["vpn_max"] = fill(limit, 3)
            @test isempty(_ut_skipped(net)) != skipped
            @test solves(held(net, kind)) != skipped
        end
        # An impedance that cannot be read leaves no bound, so a limit counts as missed.
        blind = net3("single_phase_autotransformer", 5e6)
        for t in values(blind["transformer"]["single_phase_autotransformer"]); t["x_series_from"] = NaN; end
        @test _ut_skipped(blind) == ["R1", "R2", "R3"]
        # A three-phase unit with a neutral has three coils, declared or by the name `n`.
        for margin in (0.99, 1.01)
            net = net3("delta_wye", S); t = pop!(net["transformer"], "delta_wye")["R1"]
            merge!(t, Dict{String,Any}("terminal_map_from" => wires, "v_nom_from" => volts, "v_nom_to" => volts,
                                       "s_rating" => 3 * margin * S))
            net["transformer"]["single_phase"]["R1"] = t
            @test _ut_skipped(net) == (margin < 1 ? ["R1"] : String[])
            margin < 1 && @test occursin("3 coils", only(last(_ut_fix(net))).note)
        end
        # The two halves of a center-tapped winding share its rating, and a coil between
        # two phases feeds a load to earth at √3 times the voltage of that load.
        path(name) = joinpath(@__DIR__, "data", "profiler_systems", name)
        for (file, sub, tm, share) in (("na_mgn_split_phase.json", "center_tap", ["b", "n"], 2.0),
                                       ("na_high_leg_open_delta.json", "single_phase", ["c", "n"], sqrt(3)))
            for (margin, skipped) in ((0.99, true), (1.05, false))
                net = parse_bmopf(path(file)); empty!(net["load"])
                for units in values(net["transformer"]), t in values(units); t["s_rating"] = 1e6; end
                net["shunt"]["s"] = Dict{String,Any}("bus" => "svc", "terminal_map" => tm,
                    "G_1_1" => 0.01, "G_1_2" => -0.01, "G_2_1" => -0.01, "G_2_2" => 0.01)
                (id, t) = only(net["transformer"][sub])
                merge!(t, Dict{String,Any}("tap" => 1.0, "tap_min" => 0.9999, "tap_max" => 1.0001))
                va = 0.01 * 120.0^2 * (sub == "center_tap" ? 1 : 3)
                t["s_rating"] = margin * share * va
                @test (id in _ut_skipped(net)) == skipped
            end
        end
    end

    @testset "mutual impedances of either sign" begin
        # One 11 kV : 11 kV unit, and behind it a line of two conductors with a capacitor
        # S between them, whose neutral is not earthed at the far end. The current passes
        # the loop Z₁₁ + Z₂₂ - 2·Z₁₂, here 2·(1 - k)·z for a mutual of k·z. With z = 0.05·V²/S
        # and k = -0.5 it is 0.15·V²/S, so the current is 1/(1 - 0.15) = 1.176 times S/V,
        # and 0.988 times that at the other end of the tap range.
        S = 11.4e3; volts = 11000.0; z = 0.05 * volts^2 / S
        function pair(X, limit)
            net = _ut_net(); t = _ut_unit(net)
            merge!(t, Dict{String,Any}("v_nom_to" => volts, "s_rating" => 5e6, "r_series_from" => 0.0,
                "x_series_from" => 1e-4 * volts^2 / S, "tap" => 1.0, "tap_min" => 1.0, "tap_max" => 1 / 0.988))
            net["linecode"]["pair"] = Dict{String,Any}("$(q)_series_$(i)_$(j)" => q == "X" ? X[i, j] : 0.0
                for q in ("R", "X"), i in 1:2, j in 1:2)
            merge!(net["line"]["b"], Dict{String,Any}("linecode" => "pair", "length" => 1.0,
                "i_max" => fill(limit * S / volts, 2)))
            net["bus"]["b2"]["perfectly_grounded_terminals"] = String[]
            foreach(k -> delete!(_ut_unit(net, "T1"), k), ("tap_min", "tap_max"))
            # 20 W give the free tap a best value; see the bank of units above.
            y = Dict("G" => 20 / volts^2, "B" => S / volts^2)
            net["shunt"] = Dict{String,Any}("s" => merge(Dict{String,Any}("bus" => "b2", "terminal_map" => ["1", "n"]),
                Dict{String,Any}("$(q)_$(i)_$(j)" => (i == j ? 1 : -1) * y[q] for q in ("G", "B"), i in 1:2, j in 1:2)))
            net
        end
        solves(n) = solve_opf(n; optimizer=Ipopt.Optimizer)["termination_status"] in SOLVED_STATUSES
        held(n) = (h = deepcopy(n); u = _ut_unit(h); u["tap_min"] = u["tap_max"] = 1.0; h)
        mutual(k) = z * [1.0 k; k 1.0]
        # A cable given by sequence values, with X0 = 0.1·X1: the import gives a mutual of
        # (X0 - X1)/3 = -0.3·X1 beside 0.7·X1 on the diagonal, and a loop of 2·X1.
        deck = joinpath(mktempdir(), "sequence.dss")
        write(deck, """
        Clear
        New Circuit.c basekv=11 pu=1 phases=3 bus1=a
        New Linecode.q nphases=4 r1=0.001 x1=$z r0=0.001 x0=$(0.1z) c1=0 c0=0 units=none
        New Line.l bus1=a.1.2.3.4 bus2=b.1.2.3.4 linecode=q length=1 units=none
        New Load.d bus1=b.1.4 phases=1 kv=6.35 kw=1
        Set voltagebases=[11]
        Calcvoltagebases
        Solve
        """)
        imported = from_dss(deck); code = imported["linecode"][imported["line"]["l"]["linecode"]]
        @test isapprox(code["X_series_1_2"], -0.3z; rtol=_UT_SOLVED_RTOL)
        sequence = [code["X_series_$(i)_$(j)"] for i in 1:2, j in 1:2]
        for (X, limit, held_solves) in ((mutual(-0.5), 1.165, false), (mutual(-0.5), 1.174, false), (mutual(-0.5), 1.18, true),
                                        (sequence, 1.1, false), (sequence, 1.13, true), (mutual(0.5), 1.25, true))
            net = pair(X, limit)
            @test solves(net)
            @test solves(held(net)) == held_solves
            @test isempty(_ut_skipped(net)) == held_solves
        end
        # Between conductors 1 and 2 the drop can come from a current in 3 and 4.
        A = [1.0 0 9 9; 0 1 9 9; 9 9 1 0; 9 9 0 1]
        @test BMOPFTools._loop_z_bound(A) == 36.0
        # The return through earth passes the impedance of the neutral of the unit.
        earthed = pair(mutual(0.0), 1.12); u = _ut_unit(earthed)
        @test isempty(_ut_skipped(earthed))
        u["r_neutral_to"] = 0.0; u["x_neutral_to"] = 2z
        @test _ut_skipped(earthed) == ["T2"]
    end

    @testset "windings of an n-winding unit" begin
        # T3 with three windings hangs behind T2: its second winding feeds the shunt.
        # 28.8 kVA at 240 V is 120 A there, and the bound on the voltage rise in the
        # impedances before it adds 6 %.
        function windings(; kw...)
            net = _ut_shunted(["1"]; bus="c1", B_1_1=0.5)
            net["bus"]["c1"] = deepcopy(net["bus"]["b1"]); net["bus"]["d1"] = deepcopy(net["bus"]["b1"])
            merge!(_ut_unit(net), Dict{String,Any}("tap_min" => 0.999, "tap_max" => 1.001))
            net["transformer"]["n_winding"] = Dict{String,Any}("T3" => Dict{String,Any}(
                "windings" => [Dict{String,Any}("bus" => b, "terminal_map" => ["1", "n"], "v_nom" => 240.0,
                    "configuration" => "WYE", "r_winding" => 0.001) for b in ("b2", "c1", "d1")],
                "x_sc" => Dict{String,Any}("1_2" => 0.001, "1_3" => 0.001, "2_3" => 0.001), "s_rating" => 100e3))
            for (k, fields) in kw
                merge!(net["transformer"]["n_winding"]["T3"]["windings"][parse(Int, string(k)[2:end])], fields)
            end
            net
        end
        limit(key, x) = Dict{String,Any}(key => x)
        @test isempty(_ut_skipped(windings()))
        for (net, skipped) in ((windings(w1=limit("i_max", 119.0)), true), (windings(w1=limit("i_max", 135.0)), false),
                               (windings(w2=limit("i_max", 119)), true), (windings(w2=limit("s_max", 28700)), true),
                               (windings(w2=limit("s_max", 34000)), false),
                               # The third winding carries nothing.
                               (windings(w3=limit("i_max", 1.0)), false), (windings(w3=limit("s_max", 1.0)), false))
            @test _ut_skipped(net) == (skipped ? ["T2"] : String[])
        end
    end

    @testset "integers from a JSON file" begin
        # JSON keeps 20000 an integer. Each value that the checks read is one here, and
        # the answers are those for the same values as floating-point numbers.
        integers(x) = x isa AbstractDict ? Dict{String,Any}(string(k) => integers(v) for (k, v) in x) :
            x isa AbstractVector ? Any[integers(v) for v in x] : x isa Float64 && isinteger(x) ? Int(x) : x
        function read_back(net)
            mktempdir() do dir
                path = joinpath(dir, "case.json"); write(path, JSON3.write(integers(net))); parse_bmopf(path)
            end
        end
        amps(net) = (net["line"]["b"]["i_max"] = [1.0, 1.0]; net)
        volt_amps(net) = (net["line"]["b"]["s_max"] = [11000.0, 11000.0]; net)
        regulator(net) = net["transformer"]["single_phase_autotransformer"]["T2"]
        cable() = _ut_cable(1; volts=11000.0, regulator=true)
        # A tap range of whole numbers, and the other fields as they come.
        small = _ut_shunted(["1"]; B_1_1=0.5)
        merge!(_ut_unit(small), Dict{String,Any}("tap_min" => 0.999, "tap_max" => 1.001, "s_rating" => 20e3))
        winding_from = cable(); regulator(winding_from)["i_max_from"] = [1.0]
        winding_to = cable(); regulator(winding_to)["i_max_to"] = [1.0]
        whole_range = _ut_net(); merge!(_ut_unit(whole_range), Dict{String,Any}("tap" => 1.0, "tap_min" => 1.0, "tap_max" => 2.0))
        voltage = _ut_net(tap2=0.9); voltage["bus"]["b2"]["vpn_max"] = [250.0]
        # A loaded unit with a fixed tap and an overload behind it is no reason to stop.
        loaded = _ut_net(); foreach(k -> delete!(_ut_unit(loaded, "T1"), k), ("tap_min", "tap_max"))
        loaded["shunt"] = Dict{String,Any}("s" => Dict{String,Any}("bus" => "a2", "terminal_map" => ["1"],
            "G_1_1" => 0.0, "B_1_1" => 1.0))
        cases = ((small, ["T2"]), (amps(cable()), ["T2"]), (volt_amps(cable()), ["T2"]), (winding_from, ["T2"]),
                 (winding_to, ["T2"]), (whole_range, String[]), (voltage, ["T2"]), (loaded, String[]))
        for (net, skipped) in cases
            back = read_back(net)
            @test _ut_skipped(net) == _ut_skipped(back) == skipped
            @test [e.note for e in last(_ut_fix(back))] == [e.note for e in last(_ut_fix(net))]
            @test _ut_named(back) == ["T2"] == [f.component_id for f in analyze(back).findings if f.code == _UT_CODE]
        end
        @test _ut_unit(read_back(small))["s_rating"] isa Integer
        # The case of the review: an imported wye-delta unit whose rating is an integer.
        net = from_dss(joinpath(@__DIR__, "data", "pf_comparison", "pf_yd_xfmr.dss")); empty!(net["load"])
        t = net["transformer"]["wye_delta"]["t1"]
        merge!(t, Dict{String,Any}("tap_min" => 0.9, "tap_max" => 1.1, "s_rating" => round(Int, t["s_rating"])))
        # Its deck earths phase a of the delta side with 1000 S, which the estimate counts
        # as a load of 57 MVA, so the tap is left alone.
        @test isempty(_ut_named(net)) && _ut_skipped(net) == ["t1"]
    end

    @testset "records that name no known bus" begin
        # Each case comes from a JSON file. The reference has a Finding of its own, and
        # this pass says nothing about a unit whose surroundings it cannot read.
        function answer(net)
            mktempdir() do dir
                path = joinpath(dir, "case.json"); write(path, JSON3.write(net))
                report = analyze(path)
                fix_case(parse_bmopf(path); recipe=FixRecipe(; _UT_ONLY...))
                [f.code for f in report.findings]
            end
        end
        maps = Dict("center_tap" => (["1", "n"], ["1", "n", "2"]), "delta_wye" => (["1", "2", "3"], ["1", "2", "3", "n"]),
                    "wye_delta" => (["1", "2", "3", "n"], ["1", "2", "3"]), "open_delta_regulator" => (["1", "2", "3"], ["1", "2", "3"]))
        for kind in setdiff(BMOPFTools.TRANSFORMER_SUBTYPES, ["n_winding"]), side in ("bus_to", "bus_from")
            net = _ut_net(); t = pop!(net["transformer"]["single_phase"], "T2")
            (from, to) = get(maps, kind, (["1", "n"], ["1", "n"]))
            merge!(t, Dict{String,Any}("terminal_map_from" => from, "terminal_map_to" => to, side => "nowhere"))
            if BMOPFTools._tap_keys(kind) === BMOPFTools._TAP_RATIO_KEYS
                two(x) = kind == "open_delta_regulator" ? [x, x] : x
                foreach(k -> delete!(t, k), ("tap", "tap_min", "tap_max"))
                merge!(t, Dict{String,Any}("tap_ratio" => two(1.0), "tap_ratio_min" => two(0.9), "tap_ratio_max" => two(1.1), "regulator_type" => "B"))
            end
            get!(net["transformer"], kind, Dict{String,Any}())["T2"] = t
            codes = answer(net)
            @test "E.INT.UNKNOWN_BUS" in codes && !(_UT_CODE in codes)
        end
        function windings(; kw...)
            net = _ut_shunted(["1"]; bus="b2", B_1_1=0.001); net["bus"]["c1"] = deepcopy(net["bus"]["b1"])
            net["transformer"]["n_winding"] = Dict{String,Any}("T3" => Dict{String,Any}(
                "windings" => Any[Dict{String,Any}("bus" => b, "terminal_map" => ["1", "n"], "v_nom" => 240.0,
                    "configuration" => "WYE", "r_winding" => 0.001) for b in ("b2", "c1")],
                "x_sc" => Dict{String,Any}("1_2" => 0.001), "s_rating" => 100e3))
            net
        end
        @test _UT_CODE in answer(windings())
        for k in 1:2
            net = windings(); net["transformer"]["n_winding"]["T3"]["windings"][k]["bus"] = "nowhere"
            codes = answer(net)
            @test "E.INT.UNKNOWN_BUS" in codes
            @test !(_UT_CODE in codes)
        end
        for bad in (20000, "x", Any[], Any[1, 2], Dict{String,Any}())
            net = windings(); net["transformer"]["n_winding"]["T3"]["windings"] = bad
            @test !(_UT_CODE in answer(net))
        end
        # A record without a bus at all, and a table of the wrong type.
        blank = _ut_net(); blank["transformer"]["single_phase"]["T1"] = Dict{String,Any}()
        @test !(_UT_CODE in answer(blank))
        broken = _ut_net(); broken["voltage_source"]["vs"]["v_magnitude"] = Any["x"]
        @test startswith(_ut_judged(broken).reason, "the case has a record that cannot be read")
        @test isempty(_ut_named(broken))
        # The result says so, and names the units.
        out = domain_rules_check(broken, Finding[])
        @test [(x["id"], occursin("cannot be read", x["reason"])) for x in out["free_taps_not_named"]] == [("T1", true), ("T2", true)]
        # Anything else that goes wrong is not taken for a malformed record.
        @test !(UndefVarError(:x) isa BMOPFTools._MALFORMED_RECORD_ERRORS)
        # Without its line to the load, T1 looks empty too. A wrong bus name must not
        # make it so, whichever end of the line has it, nor a load on a wrong bus.
        for (kind, id, side) in (("line", "a", "bus_from"), ("line", "a", "bus_to"), ("load", "ld", "bus"))
            cut = _ut_net(); cut[kind][id][side] = "nowhere"
            @test !(_UT_CODE in answer(cut))
            @test _ut_skipped(cut) == ["T1", "T2"]
            @test all(e -> occursin("$kind '$id' has a bus that is missing or not declared", e.note), last(_ut_fix(cut)))
        end
        line = _ut_net(); line["line"]["b"]["bus_to"] = "nowhere"
        @test !(_UT_CODE in answer(line))
    end

    @testset "a bank of single-phase units" begin
        function bank(taps; loaded=false)
            net = _ut_net(); wires = ["1", "2", "3", "n"]
            t = pop!(net["transformer"]["single_phase"], "T2")
            for b in ("src", "b1", "b2"); net["bus"][b]["terminal_names"] = wires; end
            net["voltage_source"]["vs"] = Dict{String,Any}("bus" => "src", "terminal_map" => wires[1:3],
                "v_magnitude" => fill(11000.0, 3), "v_angle" => [0.0, -2pi/3, 2pi/3], "cost" => [1.0, 1.0, 1.0])
            for (k, tap) in enumerate(taps)
                net["transformer"]["single_phase"]["B$k"] = merge(t, Dict{String,Any}("tap" => tap,
                    "terminal_map_from" => ["$k", "n"], "terminal_map_to" => ["$k", "n"]))
            end
            loaded && (net["load"]["b"] = merge(net["load"]["ld"], Dict{String,Any}("bus" => "b2")))
            net
        end
        @test _ut_named(bank([1.0, 1.0, 1.0])) == ["B1", "B2", "B3"]
        @test isempty(_ut_named(bank([1.0, 1.0, 1.0]; loaded=true)))
        out, entries = _ut_fix(bank([0.95, 0.95, 0.95]))
        @test all(_ut_unit(out, "B$k")["tap_min"] == 0.95 for k in 1:3) && length(entries) == 3
        # Held together or not at all: different taps, and a limit that one skip settles.
        limited = bank([0.95, 0.95, 0.95]); limited["bus"]["b2"]["vpn_max"] = fill(250.0, 3)
        for net in (bank([0.95, 1.0, 1.0]), limited)
            out, entries = _ut_fix(net)
            @test all(_ut_unit(out, "B$k")["tap_min"] == 0.9 for k in 1:3)
            @test length(entries) == 3 && all(e -> startswith(e.note, "skipped:"), entries)
        end
        # Regulators, one per phase, are a bank in the same way.
        function regulators(taps; drop=nothing, kw...)
            net = bank(taps; kw...); units = net["transformer"]["single_phase"]
            regs = Dict{String,Any}()
            for k in eachindex(taps)
                t = pop!(units, "B$k"); k == drop && continue
                foreach(key -> delete!(t, key), ("tap", "tap_min", "tap_max"))
                regs["B$k"] = merge!(t, Dict{String,Any}("v_nom_to" => 11000.0, "tap_ratio" => taps[k], "s_rating" => 1e6,
                    "tap_ratio_min" => 0.9, "tap_ratio_max" => 1.1, "regulator_type" => "B"))
            end
            net["transformer"]["single_phase_autotransformer"] = regs
            drop === nothing || (net["line"]["through"] = merge(net["line"]["b"], Dict{String,Any}("bus_from" => "src",
                "bus_to" => "b1", "terminal_map_from" => ["$drop"], "terminal_map_to" => ["$drop"])))
            net
        end
        empty_bank = regulators([1.05, 1.05, 1.05])
        @test _ut_named(empty_bank) == ["B1", "B2", "B3"]
        out, entries = _ut_fix(empty_bank)
        @test all(t -> t["tap_ratio_min"] == t["tap_ratio_max"] == 1.05,
                  values(out["transformer"]["single_phase_autotransformer"])) && length(entries) == 3
        @test _ut_skipped(regulators([1.0, 1.05, 1.0])) == ["B1", "B2", "B3"]
        # With a load behind them there is nothing to report, also where phase 2
        # passes beside two regulators. Without one, that case cannot be told.
        for drop in (nothing, 2)
            served = regulators([1.0, 1.05, 1.0]; drop, loaded=true)
            @test isempty(_ut_named(served)) && isempty(last(_ut_fix(served)))
        end
        passing = regulators([1.0, 1.0, 1.0]; drop=2)
        @test isempty(_ut_named(passing)) && _ut_skipped(passing) == ["B1", "B3"]
        @test all(e -> occursin("cannot be told", e.note), last(_ut_fix(passing)))
        # One unit with a fixed tap does not make the search leave the bank.
        mixed = bank([0.95, 0.95, 0.95]); mixed["bus"]["a2"]["vpn_max"] = [100.0]
        foreach(k -> delete!(_ut_unit(mixed, "B3"), k), ("tap_min", "tap_max"))
        @test _ut_unit(first(_ut_fix(mixed)), "B1")["tap_min"] == 0.95
    end

    @testset "regulators" begin
        net = _ut_net()
        t = pop!(net["transformer"]["single_phase"], "T2")
        for key in ("tap", "tap_min", "tap_max"); delete!(t, key); end
        merge!(t, Dict{String,Any}("v_nom_to" => 11000.0, "tap_ratio" => 1.05, "tap_ratio_min" => 0.9,
                                   "tap_ratio_max" => 1.1, "regulator_type" => "B"))
        net["transformer"]["single_phase_autotransformer"] = Dict{String,Any}("T2" => t)
        @test _ut_named(net) == ["T2"]
        out, entries = _ut_fix(net)
        r = out["transformer"]["single_phase_autotransformer"]["T2"]
        @test (r["tap_ratio_min"], r["tap_ratio_max"], length(entries)) == (1.05, 1.05, 1)
        # Open delta, one entry per regulator; the second is fixed already.
        t2 = merge(t, Dict{String,Any}("tap_ratio" => [1.05, 1.0], "tap_ratio_min" => [0.9, 0.95],
            "tap_ratio_max" => [1.1, 0.95]))
        taps = BMOPFTools._free_taps("open_delta_regulator", t2)
        @test [(x.regulator, x.lo, x.hi, x.stored) for x in taps] == [(1, 0.9, 1.1, 1.05)]
        # A type B regulator raises its output by the ratio, a type A lowers it.
        gain(type) = BMOPFTools._downstream_tap_factors("open_delta_regulator",
            merge(t2, Dict{String,Any}("regulator_type" => type)), [1.25, 1.0], "to")
        @test gain("B") == (1.0, 1.25) && gain("A") == (0.8, 1.0)
    end

    @testset "the pass" begin
        net = _ut_net()
        @test !FixRecipe().apply_fix_unloaded_taps
        @test _ut_unit(first(fix_case(net)))["tap_min"] == 0.9
        before = deepcopy(net)
        out, entries = _ut_fix(net)
        @test net == before
        @test (_ut_unit(out)["tap_min"], _ut_unit(out)["tap_max"]) == (1.0, 1.0)
        @test _ut_unit(out, "T1") == _ut_unit(net, "T1")
        e = only(entries)
        @test (e.component_type, e.component_id) == (:transformer, "T2")
        @test e.old_value == Dict("tap_min" => 0.9, "tap_max" => 1.1)
        @test e.new_value == Dict("tap_min" => 1.0, "tap_max" => 1.0)
        @test isempty(_ut_named(out)) && isempty(last(_ut_fix(out)))
        # A declared tap outside the range moves to the nearest bound.
        @test _ut_unit(first(_ut_fix(_ut_net(tap2=1.2))))["tap_min"] == 1.1

        # 240 V divided by the tap: 250 V at 0.96, 230.8 V at 1.04.
        limited(tap; kw...) = (n = _ut_net(tap2=tap); for (k, v) in kw; n["bus"]["b2"][string(k)] = v; end; n)
        for (n, fixed) in ((limited(0.96; vpn_max=[249.0]), false), (limited(0.96; vpn_max=[251.0]), true),
                           (limited(1.04; vpn_min=[232.0]), false), (limited(1.04; vpn_min=[230.0]), true),
                           (limited(0.96; v_max=[249.0]), false), (limited(1.0; vpn_min=[240.0], vpn_max=[240.0]), true),
                           (limited(1.0; vpp_max=[500.0]), false))   # not comparable on one phase
            out, entries = _ut_fix(n)
            @test (_ut_unit(out)["tap_min"] == _ut_unit(out)["tap_max"]) == fixed
            @test startswith(only(entries).note, "skipped:") == !fixed
            @test (only(entries).new_value === nothing) == !fixed
        end
        # The set-point of the source counts: at 1.05 pu the bus has 252 V.
        high = _ut_net(source=11550.0); high["bus"]["src"]["v_declared"] = 11000.0
        for (limit, fixed) in ((245.0, false), (253.0, true))
            high["bus"]["b2"]["vpn_max"] = [limit]
            @test (_ut_unit(first(_ut_fix(high)))["tap_min"] == 1.0) == fixed
        end
        # So does a fixed tap upstream, also of a unit that serves a load: 240/0.95 =
        # 252.6 V. A free tap there is the solver's choice and counts as nominal.
        below = _ut_net(); below["transformer"]["single_phase"]["T0"] = merge(_ut_unit(below), Dict{String,Any}(
            "bus_from" => "s0", "bus_to" => "src", "v_nom_to" => 11000.0, "s_rating" => 1e6, "tap" => 0.95))
        below["bus"]["s0"] = deepcopy(below["bus"]["src"]); below["voltage_source"]["vs"]["bus"] = "s0"
        below["bus"]["b2"]["vpn_max"] = [250.0]
        @test isempty(_ut_skipped(below))
        foreach(k -> delete!(_ut_unit(below, "T0"), k), ("tap_min", "tap_max"))
        @test _ut_skipped(below) == ["T2"]
        below["bus"]["b2"]["vpn_max"] = [253.0]
        @test isempty(_ut_skipped(below))
        # A tap that is not declared is read as 1, and the manifest says so.
        silent = _ut_net(); delete!(_ut_unit(silent), "tap")
        out, entries = _ut_fix(silent)
        @test _ut_unit(out)["tap_min"] == 1.0 && occursin("declares no tap", only(entries).note)
        @test occursin("its declared tap", only(last(_ut_fix(_ut_net()))).note)
        # Limits from `augment_case` count when they are there first: 240/0.9 = 267 V
        # is above 1.10 pu.
        recipe = AugmentationRecipe(v_min_pu=0.94, v_max_pu=1.10)
        early = _ut_net(tap2=0.9)
        limited_first = first(augment_case(early; recipe))
        @test startswith(only(last(_ut_fix(limited_first))).note, "skipped:")
        @test !startswith(only(last(_ut_fix(early))).note, "skipped:")
        # Unit after unit: 240/0.95 = 252.6 V behind T2, 240/0.95² = 265.9 V behind T3.
        chain = _ut_net(tap2=0.95); chain["bus"]["c1"] = Dict{String,Any}("terminal_names" => ["1", "n"],
            "perfectly_grounded_terminals" => ["n"], "vpn_max" => [260.0])
        chain["transformer"]["single_phase"]["T3"] = merge(_ut_unit(chain), Dict{String,Any}(
            "bus_from" => "b2", "bus_to" => "c1", "v_nom_from" => 240.0))
        out, entries = _ut_fix(chain)
        @test [(e.component_id, startswith(e.note, "skipped:")) for e in entries] == [("T2", false), ("T3", true)]
        # With a fixed tap on T3, T2 answers for the limit behind it.
        for (bounds, limit, held) in (((nothing, nothing), 260.0, false), ((nothing, nothing), 270.0, true),
                                      ((1.0, 1.0), 255.0, true), ((1.0, 1.0), 250.0, false))
            behind = deepcopy(chain); behind["bus"]["c1"]["vpn_max"] = [limit]
            t3 = _ut_unit(behind, "T3")
            for (key, v) in zip(("tap_min", "tap_max"), bounds)
                v === nothing ? delete!(t3, key) : (t3[key] = v)
            end
            out, entries = _ut_fix(behind)
            @test only(entries).component_id == "T2"
            @test (_ut_unit(out)["tap_min"] == 0.95) == held
        end
    end

    @testset "the optimum" begin
        solve(n) = solve_opf(n; optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT)
        volts(r) = hypot(r["bus"]["b2"]["1"]["vr"], r["bus"]["b2"]["1"]["vi"])
        # The tap does not matter for the objective: held at 0.9, 1.0 and 1.02 the
        # empty side has 266.7, 240 and 235.3 V at one objective, which the free
        # tap cannot improve. Where a solver leaves the free tap is not tested.
        net = _ut_net(); _ut_unit(net)["tap_max"] = 1.02
        free = solve(net)
        @test free["termination_status"] in SOLVED_STATUSES
        for tap in (0.9, 1.0, 1.02)
            _ut_unit(net)["tap"] = tap
            held = solve(first(_ut_fix(net)))
            @test held["termination_status"] in SOLVED_STATUSES
            @test isapprox(free["objective"], held["objective"]; rtol=_UT_SOLVED_RTOL)
            @test isapprox(volts(held), 240 / tap; rtol=_UT_SOLVED_RTOL)
        end
        # What the estimate leaves out: a cable small enough to pass still costs its
        # share of the losses upstream, far less than the power it stands for.
        net = _ut_cable(1; volts=11000.0, regulator=true); u = _ut_judged(net)
        extra = 1000 * (solve(first(_ut_fix(net)))["objective"] - solve(net)["objective"])
        @test 0 < extra < u.tap_dependent_va / 100
        # With a core shunt the free tap picks the lowest voltage, 240/1.1. Holding
        # it costs G·(240² − (240/1.1)²) watts, up to the drop in the leakage. The
        # source cost is per kW.
        g = 2e-3; net = _ut_net(core=g)
        extra = solve(first(_ut_fix(net)))["objective"] - solve(net)["objective"]
        @test isapprox(1000 * extra, g * 240^2 * (1 - 1 / 1.1^2); rtol=_UT_LEAKAGE_RTOL)
    end
end

# `W.LOAD.VNOM_MISMATCH` compares a load's `v_nom` with the nominal voltage across
# the terminals each of its coils is connected to (issue #900). Every expected
# voltage is worked out by hand from the source and winding nameplates. No solver.

const _LNV_D = Dict{String,Any}
_lnv_load(bus, terminals, v, configuration="SINGLE_PHASE"; n=1, model="constant_impedance") = _LNV_D(
    "bus" => bus, "terminal_map" => collect(String, terminals), "configuration" => configuration,
    "p_nom" => fill(1000.0, n), "q_nom" => fill(0.0, n), "model" => model, "v_nom" => v)
_lnv_unit(from, tf, vf, to, tt, vt) = _LNV_D("bus_from" => from, "bus_to" => to,
    "terminal_map_from" => collect(String, tf), "terminal_map_to" => collect(String, tt),
    "v_nom_from" => float(vf), "v_nom_to" => float(vt), "s_rating" => 25e3)
_lnv_bus(names...; kw...) = _LNV_D("terminal_names" => collect(String, names), (String(k) => v for (k, v) in kw)...)
function _lnv_net(; transformer=_LNV_D(), v=11000 / sqrt(3), degrees=(0, -120, 120), phases=("a", "b", "c"),
                  low=_lnv_bus("a", "b", "c", "n", "g"))
    _LNV_D("bus" => _LNV_D("s" => _lnv_bus("a", "b", "c", "n"), "lv" => low),
        "voltage_source" => _LNV_D("vs" => _LNV_D("bus" => "s", "terminal_map" => collect(String, phases),
            "v_magnitude" => fill(float(v), length(phases)), "v_angle" => deg2rad.(collect(Float64, degrees)))),
        "transformer" => transformer, "load" => _LNV_D(),
        "terminal_conventions" => _LNV_D("phase" => ["a", "b", "c"], "neutral" => ["n"], "earth" => ["g"]))
end
_lnv_two(subtype, args...; kw...) = _lnv_net(; transformer=_LNV_D(subtype => _LNV_D(
    "t" => _lnv_unit("s", args[1], args[2], "lv", args[3], args[4]))), kw...)
_lnv_winding(bus, tm, v, configuration="WYE") = _LNV_D("bus" => bus,
    "terminal_map" => collect(String, tm), "v_nom" => float(v), "configuration" => configuration)
_lnv_nw(windings...; kw...) = _lnv_net(; transformer=_LNV_D("n_winding" => _LNV_D("t" =>
    _LNV_D("windings" => collect(Any, windings)))), kw...)

# The mismatch Finding of one load on `net` (or `nothing`), and why it was not
# compared (or `nothing`).
function _lnv_check(net, load)
    net = deepcopy(net); net["load"]["ld"] = load
    f = Finding[]
    res = domain_rules_check(net, f)["load_voltage_base"]
    hits = [x for x in f if x.code == "W.LOAD.VNOM_MISMATCH"]
    @test length(hits) <= 1
    @test res["n_compared"] + res["n_indeterminate"] == 1
    (isempty(hits) ? nothing : only(hits), res["n_indeterminate"] == 1 ? only(keys(res["indeterminate"])) : nothing)
end
_lnv_ok(net, args...; kw...) = _lnv_check(net, _lnv_load(args...; kw...)) == (nothing, nothing)
_lnv_reason(net, args...; kw...) = ((hit, reason) = _lnv_check(net, _lnv_load(args...; kw...)); @test hit === nothing; reason)
# The voltage the check expected of a load that it warns about.
function _lnv_expected(net, args...; kw...)
    hit, reason = _lnv_check(net, _lnv_load(args...; kw...))
    @test reason === nothing
    hit === nothing ? nothing : hit.detail["v_expected"]
end

@testset "Load v_nom against the voltage across its terminals" begin
    ll = 11000.0; ln = ll / sqrt(3); abc = ("a", "b", "c"); abcn = ("a", "b", "c", "n")
    same(x, y) = x !== nothing && isapprox(x, y; rtol=RTOL_IDENTITY)

    @testset "floating two-wire secondary" begin
        # A 6351 V a-n primary and a 480 V a-b secondary, by either subtype: the
        # coil across a and b stands at 480 V, and nothing sets a or b to earth.
        for net in (_lnv_two("single_phase", ("a", "n"), ln, ("a", "b"), 480),
                    _lnv_nw(_lnv_winding("s", ("a", "n"), ln), _lnv_winding("lv", ("a", "b"), 480)))
            for configuration in ("SINGLE_PHASE", "DELTA"), terminals in (("a", "b"), ("b", "a"))
                @test _lnv_ok(net, "lv", terminals, 480.0, configuration)
                @test same(_lnv_expected(net, "lv", terminals, 277.1, configuration), 480)
            end
            # The two coils of a WYE load go to earth, one from each phase.
            @test _lnv_reason(net, "lv", ("a", "b"), 480.0, "WYE"; n=2) == "floating_two_wire"
            @test _lnv_reason(net, "lv", ("a", "n"), 480.0) == "floating_two_wire"
        end
        # With one end earthed the coil still has the winding's 480 V.
        earthed = _lnv_two("single_phase", ("a", "n"), ln, ("a", "b"), 480;
            low=_lnv_bus("a", "b"; perfectly_grounded_terminals=["b"]))
        @test _lnv_ok(earthed, "lv", ("a", "b"), 480.0)
        @test same(_lnv_expected(earthed, "lv", ("a", "b"), 277.1), 480)
        # The load may be at the end of a line that renames the conductors.
        far = _lnv_two("single_phase", ("a", "n"), ln, ("a", "b"), 480)
        far["bus"]["far"] = _lnv_bus("b", "c")
        far["line"] = _LNV_D("l" => _LNV_D("bus_from" => "lv", "bus_to" => "far",
            "terminal_map_from" => ["a", "b"], "terminal_map_to" => ["c", "b"]))
        @test _lnv_ok(far, "far", ("b", "c"), 480.0)
    end

    @testset "two-wire secondary fed from split-phase legs" begin
        # A 240/24 V unit across the legs of a 120/240 V service, by either subtype.
        # The level of its secondary is propagated as 120·24/240 = 12 V, although
        # the 240 V are 2 and not √3 times the 120 V, so √3 times that level
        # (20.8 V) is not the voltage of the 24 V winding.
        for subtype in ("single_phase", "n_winding")
            net = _lnv_two("center_tap", ("a", "n"), ln, ("a", "n", "b"), 120; low=_lnv_bus("a", "n", "b"))
            net["bus"]["x"] = _lnv_bus("a", "b")
            net["transformer"][subtype] = _LNV_D("control" => subtype == "single_phase" ?
                _lnv_unit("lv", ("a", "b"), 240, "x", ("a", "b"), 24) :
                _LNV_D("windings" => Any[_lnv_winding("lv", ("a", "b"), 240), _lnv_winding("x", ("a", "b"), 24)]))
            for configuration in ("SINGLE_PHASE", "DELTA")
                # The band 0.8 to 1.25 of 24 V is 19.2 V to 30 V.
                for v in (19.3, 24.0, 29.5, 29.9)
                    @test _lnv_ok(net, "x", ("a", "b"), v, configuration)
                end
                for v in (16.6, 19.1, 30.1)
                    @test same(_lnv_expected(net, "x", ("a", "b"), v, configuration), 24)
                end
            end
            # The service itself keeps the 240 V between its legs.
            @test _lnv_ok(net, "lv", ("a", "b"), 240.0)
        end
    end

    @testset "a load-side unit rated for another voltage" begin
        # A unit rated 480 V across a and b of a 208/120 V four-wire bus does not
        # change the 208 V between them.
        net = _lnv_two("delta_wye", abc, ll, abcn, 208)
        net["bus"]["x"] = _lnv_bus("a", "b")
        net["transformer"]["single_phase"] = _LNV_D("u" => _lnv_unit("lv", ("a", "b"), 480, "x", ("a", "b"), 24))
        @test _lnv_ok(net, "lv", ("a", "b"), 208.0)
        @test same(_lnv_expected(net, "lv", ("a", "b"), 480.0), 208)
    end

    @testset "three-phase four-wire 400/230 V bus" begin
        net = _lnv_two("delta_wye", abc, ll, abcn, 400)
        pn = 400 / sqrt(3)
        @test _lnv_ok(net, "lv", abcn, 230.0, "WYE"; n=3)
        @test _lnv_ok(net, "lv", abc, 400.0, "DELTA"; n=3)
        @test _lnv_ok(net, "lv", ("a", "n"), 230.0)
        @test _lnv_ok(net, "lv", ("n", "b"), 230.0)
        for pair in (("a", "b"), ("b", "c"), ("c", "a")), configuration in ("SINGLE_PHASE", "DELTA")
            @test _lnv_ok(net, "lv", pair, 400.0, configuration)
            @test same(_lnv_expected(net, "lv", pair, 230.0, configuration), 400)
        end
        @test same(_lnv_expected(net, "lv", abcn, 400.0, "WYE"; n=3), pn)
        @test same(_lnv_expected(net, "lv", abc, 230.0, "DELTA"; n=3), 400)
        @test same(_lnv_expected(net, "lv", ("a", "n"), 400.0), pn)
        # Without a neutral the coils of a WYE load go to earth: 230 V each.
        @test same(_lnv_expected(net, "lv", ("a", "b"), 400.0, "WYE"; n=2), pn)
        # Each entry of v_nom is compared with its own coil.
        hit, _ = _lnv_check(net, _lnv_load("lv", abc, [400.0, 230.0, 400.0], "DELTA"; n=3))
        @test hit.detail["sub_load"] == 2
        @test hit.detail["terminals"] == ["b", "c"]
        @test hit.detail["voltage_coordinate"] == "line_to_line"
        @test JSON3.read(JSON3.write(hit.detail)).terminals == ["b", "c"]
        # The band is closed: 0.8 and 1.25 times 400 V, a little inside and outside.
        @test _lnv_ok(net, "lv", ("a", "b"), 0.801 * 400) && _lnv_ok(net, "lv", ("a", "b"), 1.249 * 400)
        @test same(_lnv_expected(net, "lv", ("a", "b"), 0.799 * 400), 400)
        @test same(_lnv_expected(net, "lv", ("a", "b"), 1.251 * 400), 400)
        # Constant power has no use for v_nom.
        f = Finding[]; net["load"]["ld"] = _lnv_load("lv", ("a", "b"), 1.0; model="constant_power")
        @test domain_rules_check(net, f)["load_voltage_base"]["n_compared"] == 0
        @test !any(x -> x.code == "W.LOAD.VNOM_MISMATCH", f)
    end

    @testset "split-phase 120/240 V service" begin
        legs = _lnv_bus("a", "n", "b")
        # The two halves of an n_winding secondary meet at n, in series.
        halves(second) = _lnv_nw(_lnv_winding("s", ("a", "n"), ln), _lnv_winding("lv", ("a", "n"), 120),
                                 _lnv_winding("lv", second, 120); low=legs)
        for net in (_lnv_two("center_tap", ("a", "n"), ln, ("a", "n", "b"), 120; low=legs), halves(("n", "b")))
            for leg in (("a", "n"), ("n", "b"))
                @test _lnv_ok(net, "lv", leg, 120.0)
                @test same(_lnv_expected(net, "lv", leg, 240.0), 120)
            end
            for configuration in ("SINGLE_PHASE", "DELTA")
                @test _lnv_ok(net, "lv", ("a", "b"), 240.0, configuration)
                @test same(_lnv_expected(net, "lv", ("a", "b"), 120.0, configuration), 240)
            end
        end
        # With the second half the other way round the legs are in phase.
        @test _lnv_reason(halves(("b", "n")), "lv", ("a", "b"), 240.0) == "split_phase"
        # Without anything across the legs, the declared angles decide.
        source(degrees; kw...) = _lnv_net(; v=120, phases=("a", "b"), degrees, kw...)
        @test same(_lnv_expected(source((0, 180)), "s", ("a", "b"), 120.0), 240)
        @test same(_lnv_expected(source((0, -90)), "s", ("a", "b"), 120.0), 120 * sqrt(2))
        @test _lnv_reason(source((0, 0)), "s", ("a", "b"), 240.0) == "pair_in_phase"
    end

    @testset "declared phase angles of the bus" begin
        # An open wye with one unit connected the other way round: phases 60° apart,
        # each at 230 V, with 230 V between them.
        net = _lnv_net(low=_lnv_bus("a", "b", "n"; va_nom=[0.0, pi / 3]), transformer=_LNV_D("single_phase" => _LNV_D(
            "a" => _lnv_unit("s", ("a", "n"), ln, "lv", ("a", "n"), 230),
            "b" => _lnv_unit("s", ("b", "n"), ln, "lv", ("n", "b"), 230))))
        @test _lnv_ok(net, "lv", ("a", "b"), 230.0)
        @test same(_lnv_expected(net, "lv", ("a", "b"), 400.0), 230)
        net["bus"]["lv"]["va_nom"] = [0.0, 0.0]
        @test _lnv_reason(net, "lv", ("a", "b"), 400.0) == "pair_in_phase"
    end

    @testset "single-wire earth return" begin
        # An isolating unit from 11 kV phase to phase to 12.7 kV to earth.
        net = _lnv_two("single_phase", ("a", "b"), ll, ("a", "g"), 12700)
        for (terminals, configuration) in ((("a", "g"), "SINGLE_PHASE"), (("a",), "SINGLE_PHASE"), (("a",), "WYE"))
            @test _lnv_ok(net, "lv", terminals, 12700.0, configuration)
            @test same(_lnv_expected(net, "lv", terminals, 22000.0, configuration), 12700)
        end
    end

    @testset "corner-grounded delta" begin
        net = _lnv_two("delta_wye", abc, ll, abcn, 400)
        net["transformer"] = _LNV_D("wye_delta" => _LNV_D("t" => _lnv_unit("s", abcn, ll, "lv", abc, 480)))
        net["bus"]["lv"] = _lnv_bus("a", "b", "c", "g"; perfectly_grounded_terminals=["b"])
        @test _lnv_ok(net, "lv", abc, 480.0, "DELTA"; n=3)
        @test _lnv_ok(net, "lv", ("a", "b"), 480.0)
        @test same(_lnv_expected(net, "lv", ("a", "c"), 277.1), 480)
        # Phase a is at 480 V to earth here, not at the 277.1 V bus level.
        @test _lnv_reason(net, "lv", ("a", "g"), 480.0) == "earthed_phase"
    end

    @testset "high-leg delta bank" begin
        # Lighting unit across a-b with 120 V legs a and b, power unit across b-c:
        # c is 240 V from both legs and 120√3 = 207.8 V from the neutral.
        net = _lnv_net(transformer=_LNV_D(
            "center_tap" => _LNV_D("light" => _lnv_unit("s", ("a", "b"), ll, "lv", ("a", "n", "b"), 120)),
            "single_phase" => _LNV_D("power" => _lnv_unit("s", ("b", "c"), ll, "lv", ("b", "c"), 240))))
        @test _lnv_ok(net, "lv", ("a", "n"), 120.0)
        for pair in (("a", "b"), ("b", "c"), ("c", "a"))
            @test _lnv_ok(net, "lv", pair, 240.0)
            @test same(_lnv_expected(net, "lv", pair, 120.0), 240)
        end
        @test _lnv_ok(net, "lv", abc, 240.0, "DELTA"; n=3)
        @test _lnv_ok(net, "lv", ("c", "n"), 208.0)
        @test same(_lnv_expected(net, "lv", ("c", "n"), 120.0), 120 * sqrt(3))
        # One v_nom for all three coils of a wye load cannot fit them.
        hit, _ = _lnv_check(net, _lnv_load("lv", abcn, 120.0, "WYE"; n=3))
        @test hit.detail["sub_load"] == 3
        # Without the source angles nothing establishes the high leg.
        delete!(net["voltage_source"]["vs"], "v_angle")
        @test _lnv_reason(net, "lv", ("c", "n"), 208.0) == "split_phase"
        @test _lnv_reason(net, "lv", ("c", "a"), 240.0) == "split_phase"
    end

    @testset "roles come from terminal_conventions" begin
        net = _lnv_two("delta_wye", abc, ll, ("a", "b", "c", "x"), 400; low=_lnv_bus("a", "b", "c", "x"))
        net["terminal_conventions"]["neutral"] = ["n", "x"]
        @test _lnv_ok(net, "lv", ("a", "x"), 230.0)
        @test same(_lnv_expected(net, "lv", ("a", "x"), 400.0), 400 / sqrt(3))
        net["terminal_conventions"]["neutral"] = ["n"]
        @test _lnv_reason(net, "lv", ("a", "x"), 400.0) == "unresolved_roles"
        # No declaration, and a label that may be a return.
        delete!(net, "terminal_conventions")
        @test _lnv_reason(net, "lv", ("a", "x"), 230.0) == "inferred_roles"
        island = _lnv_net()
        @test _lnv_reason(island, "lv", ("a", "n"), 230.0) == "no_bus_level"
        @test _lnv_reason(_lnv_net(v=0), "s", ("a", "n"), 230.0) == "no_bus_level"
    end

    @testset "the contract compares with the same voltages" begin
        contract(net, load; kw...) = (net = deepcopy(net); net["load"]["ld"] = load; check_load_voltage_base_consistency(net; kw...))
        net = _lnv_two("single_phase", ("a", "n"), ln, ("a", "b"), 480)
        @test contract(net, _lnv_load("lv", ("a", "b"), 480.0, "DELTA")).status == :passed
        refused = contract(net, _lnv_load("lv", ("a", "b"), 480.0, "WYE"; n=2))
        @test refused.status == :indeterminate
        @test only(refused.findings).code == "W.CONTRACT.LOAD_VOLTAGE_BASE_INDETERMINATE"
        split = _lnv_two("center_tap", ("a", "n"), ln, ("a", "n", "b"), 120)
        # 150 V is 0.72 of √3·120 V, and 0.625 of the 240 V between the legs.
        failed = contract(split, _lnv_load("lv", ("a", "b"), 150.0, "DELTA"); ratio_min=0.7)
        @test failed.status == :failed
        @test same(failed.evidence["loads"]["ld"]["expected_v_nom_V"], 240)
        @test contract(split, _lnv_load("lv", ("a", "b"), [240.0, 240.0], "DELTA")).status == :indeterminate
        # Coils at different voltages are listed one by one.
        high = _lnv_net(transformer=_LNV_D(
            "center_tap" => _LNV_D("light" => _lnv_unit("s", ("a", "b"), ll, "lv", ("a", "n", "b"), 120)),
            "single_phase" => _LNV_D("power" => _lnv_unit("s", ("b", "c"), ll, "lv", ("b", "c"), 240))))
        wye = contract(high, _lnv_load("lv", abcn, [120.0, 120.0, 208.0], "WYE"; n=3))
        @test wye.status == :passed
        @test isapprox(wye.evidence["loads"]["ld"]["expected_v_nom_V"], [120, 120, 120 * sqrt(3)]; rtol=RTOL_IDENTITY)
    end

    @testset "imported OpenDSS decks" begin
        import_deck(lines...) = mktempdir() do dir
            path = joinpath(dir, "deck.dss")
            write(path, join(["Clear", "New Circuit.c basekv=11 pu=1.0 phases=3 bus1=src model=ideal", lines...,
                              "Set VoltageBases=[11, 0.48]", "CalcVoltageBases", "Solve"], "\n"))
            from_dss(path)
        end
        mismatches(net) = (f = Finding[]; domain_rules_check(net, f);
            sort!([x.component_id for x in f if x.code == "W.LOAD.VNOM_MISMATCH"]))
        # The floating 480 V secondary: load `good` has the voltage of its
        # terminals, `bad` the phase-to-neutral voltage of a 480 V system.
        net = import_deck(
            "New Transformer.t phases=1 windings=2 xhl=2 buses=[src.1.0 lv.1.2] conns=[wye wye] kvs=[6.351 0.48] kvas=[50 50]",
            "New Load.good phases=1 bus1=lv.1.2 kv=0.48 kw=5 kvar=0 model=2",
            "New Load.bad phases=1 bus1=lv.1.2 kv=0.277 kw=5 kvar=0 model=2")
        @test net["load"]["good"]["configuration"] == "SINGLE_PHASE"
        @test net["load"]["good"]["v_nom"] == [480]
        @test mismatches(net) == ["bad"]
        # Every coil of these loads has its own nominal voltage in the deck.
        deck = joinpath(@__DIR__, "data", "opendss_load_models", "load_models.dss")
        @test isempty(mismatches(from_dss(deck)))
    end
end

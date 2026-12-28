# The per-conductor nominal voltage a winding implies for its bus, as the
# per-unit voltage bases use it (issue #900). Every expected base is worked out
# by hand from the nameplates: a coil between two phases 120° apart, each at V to
# the reference, sees √3·V. Where the case does not decide the connection, the
# expected base is the raw nameplate ratio, and the test checks that it is
# recorded. No solver.

const _WV_D = Dict{String,Any}
_wv_bus(names...; kw...) = _WV_D("terminal_names" => collect(String, names),
    (String(k) => v for (k, v) in kw)...)
_wv_source(terminals, v, degrees) = _WV_D("vs" => _WV_D("bus" => "s",
    "terminal_map" => collect(String, terminals), "v_magnitude" => fill(float(v), length(terminals)),
    "v_angle" => deg2rad.(collect(Float64, degrees))))
_wv_unit(from, tf, vf, to, tt, vt) = _WV_D("bus_from" => from, "bus_to" => to,
    "terminal_map_from" => collect(String, tf), "terminal_map_to" => collect(String, tt),
    "v_nom_from" => float(vf), "v_nom_to" => float(vt), "s_rating" => 25e3)
_wv_winding(bus, tm, v, configuration="WYE") = _WV_D("bus" => bus,
    "terminal_map" => collect(String, tm), "v_nom" => float(v), "configuration" => configuration)
function _wv_net(transformers; v_source=11000/sqrt(3), degrees=(0, -120, 120), extra=_WV_D(),
                 source_terminals=("a", "b", "c"), neutral=["n"])
    bus = merge(_WV_D("s" => _wv_bus("a", "b", "c", "n"), "l" => _wv_bus("a", "b", "c", "n", "g")), extra)
    _WV_D("bus" => bus, "voltage_source" => _wv_source(source_terminals, v_source, degrees),
        "transformer" => transformers,
        "terminal_conventions" => _WV_D("phase" => ["a", "b", "c", "5", "6"], "neutral" => neutral,
                                        "earth" => ["g"]))
end
_wv_two(subtype, args...; kw...) =
    _wv_net(_WV_D(subtype => _WV_D("t" => _wv_unit("s", args[1], args[2], "l", args[3], args[4]))); kw...)
_wv_nw(windings...; kw...) =
    _wv_net(_WV_D("n_winding" => _WV_D("t" => _WV_D("windings" => collect(Any, windings)))); kw...)
_wv_bases(net) = BMOPFTools._compute_classic_bases(net, 1e6)

@testset "Per-conductor nominal implied by a winding" begin
    ll = 11000.0; ln = ll / sqrt(3); lv = 400 / sqrt(3)
    abc = ("a", "b", "c"); abcn = ("a", "b", "c", "n")

    @testset "one physical unit, one base, whichever subtype states it" begin
        determined = [
            "delta_wye" => (_wv_two("delta_wye", abc, ll, abcn, 400), lv),
            "wye_delta" => (_wv_two("wye_delta", abcn, ll, abc, 400), lv),
            "n_winding Dy" => (_wv_nw(_wv_winding("s", abc, ll, "DELTA"), _wv_winding("l", abcn, lv)), lv),
            "n_winding Yd" => (_wv_nw(_wv_winding("s", abcn, ln), _wv_winding("l", abc, 400, "DELTA")), lv),
            "n_winding Dd" => (_wv_nw(_wv_winding("s", abc, ll, "DELTA"), _wv_winding("l", abc, 400, "DELTA")), lv),
            "n_winding Yy" => (_wv_nw(_wv_winding("s", abcn, ln), _wv_winding("l", abcn, lv)), lv),
            "single_phase a-n" => (_wv_two("single_phase", ("a", "n"), ln, ("a", "n"), 230), 230.0),
            "single_phase a-b" => (_wv_two("single_phase", ("a", "b"), ll, ("a", "n"), 230), 230.0),
            "single_phase c-a" => (_wv_two("single_phase", ("c", "a"), ll, ("a", "n"), 230), 230.0),
            "single_phase to earth" => (_wv_two("single_phase", ("a", "b"), ll, ("a", "g"), 12700), 12700.0),
            "n_winding a-b" => (_wv_nw(_wv_winding("s", ("a", "b"), ll), _wv_winding("l", ("a", "n"), 230)), 230.0),
            "n_winding a-b DELTA" => (_wv_nw(_wv_winding("s", ("a", "b"), ll, "DELTA"), _wv_winding("l", ("a", "n"), 230)), 230.0),
            "center_tap a-n" => (_wv_two("center_tap", ("a", "n"), ln, ("a", "n", "b"), 120), 120.0),
            "center_tap a-b" => (_wv_two("center_tap", ("a", "b"), ll, ("a", "n", "b"), 120), 120.0),
        ]
        for (label, (net, expected)) in determined
            bases = _wv_bases(net)
            @test isapprox(bases.v_base["l"], expected; rtol=RTOL_IDENTITY) || label
            @test isempty(bases.v_base_assumptions)
            @test bases.v_base["s"] == ln
        end
        # Regulators are copper: one base on both sides, whatever the nameplate.
        for subtype in BMOPFTools.GALVANIC_CONTINUOUS_SUBTYPES
            @test _wv_bases(_wv_two(subtype, abcn, 2400, abcn, 2520)).v_base["l"] == ln
        end
        # Equal factors on the two sides leave the raw ratio bit for bit.
        @test _wv_bases(determined[1].second[1]).v_base["l"] == ln * (400 / ll)
        @test _wv_bases(determined[5].second[1]).v_base["l"] == ln * (400 / ll)
    end

    @testset "undecided windings keep the raw ratio and are recorded" begin
        records(net) = [(r["subtype"], r["id"], r["winding"], r["bus"], r["reason"])
                        for r in _wv_bases(net).v_base_assumptions]
        shunt(bus, terminals, g) = _WV_D("bus" => bus, "terminal_map" => collect(String, terminals),
            ("G_$(i)_$j" => g[i][j] for i in eachindex(terminals), j in eachindex(terminals))...)

        # A corner-grounded 480 V delta source: phases a and c are at 480 V to
        # earth, so 480/120 V units give 120 V whichever coils they use.
        corner = _WV_D("s" => _wv_bus("a", "b", "c"; perfectly_grounded_terminals=["b"]))
        for net in (_wv_nw(_wv_winding("s", abc, 480, "DELTA"), _wv_winding("l", abcn, 120); extra=corner, v_source=480),
                    _wv_two("single_phase", ("a", "b"), 480, ("a", "n"), 120; extra=corner, v_source=480),
                    _wv_two("single_phase", ("a", "c"), 480, ("a", "n"), 120; extra=corner, v_source=480))
            @test _wv_bases(net).v_base["l"] == 480 * (120 / 480)
            @test only(_wv_bases(net).v_base_assumptions)["reason"] == "earthed_phase"
        end
        # The corner may be earthed at another bus of the same copper zone, by the
        # source itself; an open switch separates.
        spur(open) = _WV_D("sw" => _WV_D("bus_from" => "s", "bus_to" => "far", "open_switch" => open,
            "terminal_map_from" => ["a", "b", "c"], "terminal_map_to" => ["a", "b", "c"]))
        pair(; kw...) = _wv_two("single_phase", ("a", "b"), 480, ("a", "n"), 120; v_source=480, kw...)
        for open in (false, true)
            net = pair(extra=_WV_D("far" => _wv_bus("a", "b", "c"; perfectly_grounded_terminals=["b"])))
            net["switch"] = spur(open)
            @test isempty(records(net)) == open
            @test _wv_bases(net).v_base["l"] ≈ (open ? 120sqrt(3) : 120) rtol=RTOL_IDENTITY
        end
        net = pair(); net["voltage_source"]["vs"]["v_magnitude"] = [480.0, 0.0, 480.0]
        @test records(net) == [("single_phase", "t", 1, "s", "earthed_phase")]
        # A second source that only earths the corner does not seed the bases.
        net = pair()
        net["voltage_source"]["earth"] = _WV_D("bus" => "s", "terminal_map" => ["b"],
            "v_magnitude" => [0.0], "v_angle" => [0.0])
        @test _wv_bases(net).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
        # A grounded neutral is not an earthed phase.
        @test isempty(records(pair(extra=_WV_D("s" => _wv_bus(abcn...; perfectly_grounded_terminals=["n"])))))
        # One end of the secondary earthed: the other is at the coil voltage.
        net = _wv_two("single_phase", ("a", "n"), ln, ("a", "b"), 480;
            extra=_WV_D("l" => _wv_bus("a", "b"; perfectly_grounded_terminals=["b"])))
        @test _wv_bases(net).v_base["l"] == ln * (480 / ln)
        @test records(net) == [("single_phase", "t", 2, "l", "earthed_phase")]
        # Through an impedance: the two-wire secondary has no other reference, so a
        # path to earth from b alone, or far stronger than that from a, holds b there.
        secondary(shunts...; bus=_wv_bus("a", "b")) = begin
            net = _wv_two("single_phase", ("a", "n"), ln, ("a", "b"), 480; extra=_WV_D("l" => bus))
            net["shunt"] = _WV_D("x$i" => x for (i, x) in enumerate(shunts))
            net
        end
        reactor = _WV_D("bus" => "l", "terminal_map" => ["b"], "G_1_1" => 0.0, "B_1_1" => -1e3)
        capacitor = _WV_D("bus" => "l", "terminal_map" => ["b"], "G_1_1" => 0.0, "B_1_1" => 1e-4)
        with_neutral = _wv_bus("a", "b", "n"; perfectly_grounded_terminals=["n"])
        for (net, earthed) in (
                (secondary(shunt("l", ("b",), ((1e3,),))), true),
                (secondary(reactor), true),
                (secondary(shunt("l", ("b", "n"), ((1e3, -1e3), (-1e3, 1e3))); bus=with_neutral), true),
                (secondary(shunt("l", ("a", "b"), ((1.0, -1.0), (-1.0, 1.0)))), false),   # no path to earth
                (secondary(shunt("l", ("a", "b"), ((1.0, 0.0), (0.0, 1.0)))), false),     # both alike
                (secondary(capacitor), true),
                # A leakage on the other phase, however weak, does not hide the corner.
                (secondary(shunt("l", ("b",), ((1e3,),)), shunt("l", ("a",), ((1e-7,),))), true),
                (secondary(shunt("l", ("a",), ((1e-7,),)); bus=_wv_bus("a", "b"; perfectly_grounded_terminals=["b"])), true))
            @test records(net) == (earthed ? [("single_phase", "t", 2, "l", "earthed_phase")] : [])
            @test _wv_bases(net).v_base["l"] ≈ (earthed ? 480 : 480 / sqrt(3)) rtol=RTOL_IDENTITY
        end
        # A second single-phase service on the zone does not hide the electrode.
        net = secondary(shunt("l", ("b",), ((1.0,),)); bus=_wv_bus("a", "b", "g"))
        net["bus"]["d"] = _wv_bus("a", "g")
        net["transformer"]["single_phase"]["down"] = _wv_unit("l", ("a", "g"), 480, "d", ("a", "g"), 120)
        @test _wv_bases(net).v_base["d"] ≈ 120 rtol=RTOL_IDENTITY
        @test records(net) == [("single_phase", "t", 2, "l", "earthed_phase")]
        # A return conductor labeled as a phase, joined to the grounded neutral of
        # the line: the coil a-b on the spur sees the phase voltage, not √3 of it.
        net = _wv_net(_WV_D("single_phase" => _WV_D("t" => _wv_unit("w", ("a", "b"), ln, "l", ("a", "n"), 120)));
            extra=_WV_D("w" => _wv_bus("a", "b")))
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "w",
            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "b"]))
        @test _wv_bases(net).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
        @test records(net) == [("single_phase", "t", 1, "w", "earthed_phase")]
        # Beside phases that something else holds, a shunt is a load, whatever its
        # balance: on the zone of the source, and behind a Dyn unit.
        for terminals in (("a",), ("b",)), g in (1e-9, 1.0)
            net = _wv_two("single_phase", ("a", "b"), ll, ("a", "n"), 230)
            net["shunt"] = _WV_D("leak" => shunt("s", terminals, ((g,),)))
            @test isempty(records(net))
            @test _wv_bases(net).v_base["l"] ≈ 230 rtol=RTOL_IDENTITY
        end
        for (ga, gb, gc) in ((1.0, 1.0, 1.0), (1.0, 1.0, 1.01), (1.0, 0.0, 0.0))
            net = _wv_two("delta_wye", abc, ll, abcn, 400; extra=_WV_D("m" => _wv_bus("a", "n")))
            net["transformer"]["single_phase"] = _WV_D("control" => _wv_unit("l", ("a", "b"), 400, "m", ("a", "n"), 24))
            net["shunt"] = _WV_D("x" => shunt("l", abcn, ((ga, 0.0, 0.0, -ga), (0.0, gb, 0.0, -gb),
                (0.0, 0.0, gc, -gc), (-ga, -gb, -gc, ga + gb + gc))))
            @test isempty(records(net))
            @test _wv_bases(net).v_base["m"] ≈ 24 rtol=RTOL_IDENTITY
        end

        # Two phases fed by a unit each: a magnetizing branch on one is no earth.
        net = _wv_net(_WV_D("single_phase" => _WV_D(
            "ua" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n"), 230),
            "ub" => _wv_unit("s", ("b", "n"), ln, "l", ("b", "n"), 230),
            "control" => _wv_unit("l", ("a", "b"), 230sqrt(3), "m", ("a", "n"), 24)));
            extra=_WV_D("l" => _wv_bus("a", "b", "n"), "m" => _wv_bus("a", "n")))
        net["shunt"] = _WV_D("x" => shunt("l", ("a", "n"), ((1e-5, -1e-5), (-1e-5, 1e-5))))
        @test isempty(records(net))
        @test _wv_bases(net).v_base["m"] ≈ 24 rtol=RTOL_IDENTITY
        # Three phases that nothing else refers to earth: a shunt on one corner of
        # the delta holds it there, and one alike on each phase does not.
        for (g, earthed) in (((0.0, 100.0, 0.0), true), ((1.0, 1.0, 1.01), false))
            net = _wv_nw(_wv_winding("s", abcn, ln), _wv_winding("l", abc, 480, "DELTA");
                extra=_WV_D("l" => _wv_bus(abc...)))
            net["shunt"] = _WV_D("x" => shunt("l", abc, ((g[1], 0.0, 0.0), (0.0, g[2], 0.0), (0.0, 0.0, g[3]))))
            @test records(net) == (earthed ? [("n_winding", "t", 2, "l", "earthed_phase")] : [])
            @test _wv_bases(net).v_base["l"] ≈ (earthed ? 480 : 480 / sqrt(3)) rtol=RTOL_IDENTITY
        end
        # A neutral bonded between two services shares no phase voltage: the coil
        # with one end earthed stays so, and the other side is not earthed by it.
        neutral_bond = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "l",
            "terminal_map_from" => ["n"], "terminal_map_to" => ["n"]))
        for earthed in (true, false)
            net = secondary(shunt("l", ("b",), ((1e3,),)))
            earthed || delete!(net, "shunt")
            net["line"] = neutral_bond
            net["bus"]["l"] = _wv_bus("a", "b", "n")
            unit = net["transformer"]["single_phase"]["t"]
            unit["terminal_map_from"] = ["a", "b"]
            context = BMOPFTools._WindingContext(net)
            primary, secondary_coil = BMOPFTools._winding_factors(context, "single_phase", unit)
            @test primary == (k=sqrt(3.0), reason=nothing)
            @test secondary_coil.reason == (earthed ? "earthed_phase" : nothing)
        end
        # An earth-return service on the zone does not hide the corner, and
        # grounding conductors that nothing uses earths no phase.
        net = _wv_nw(_wv_winding("s", abcn, ln), _wv_winding("l", abc, 480, "DELTA");
            extra=_WV_D("l" => _wv_bus(abc..., "g"), "d" => _wv_bus("a", "g")))
        net["shunt"] = _WV_D("x" => shunt("l", ("b",), ((1e3,),)))
        net["transformer"]["single_phase"] = _WV_D("down" => _wv_unit("l", ("a", "g"), 480, "d", ("a", "g"), 120))
        @test _wv_bases(net).v_base["l"] ≈ 480 rtol=RTOL_IDENTITY
        @test _wv_bases(net).v_base["d"] ≈ 120 rtol=RTOL_IDENTITY
        net = _wv_two("single_phase", ("a", "b"), ll, ("a", "n"), 230;
            extra=_WV_D("lateral" => _wv_bus(abc...; perfectly_grounded_terminals=["b", "c"])))
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "lateral",
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"]))
        @test isempty(records(net))
        # Conductors are followed through a line that renames them.
        net = secondary(shunt("l", ("b",), ((1e3,),)))
        net["bus"]["far"] = _wv_bus("5", "6")
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "l", "bus_to" => "far",
            "terminal_map_from" => ["a", "b"], "terminal_map_to" => ["5", "6"]))
        @test _wv_bases(net).v_base["l"] ≈ 480 rtol=RTOL_IDENTITY
        # A shunt on a bus the case does not have, or on none, counts for nothing.
        for bus in ("typo", nothing)
            net = _wv_two("single_phase", ("a", "b"), ll, ("a", "n"), 230)
            net["shunt"] = _WV_D("x" => shunt(bus, ("a",), ((1.0,),)))
            @test isempty(records(net))
        end

        # A Dzn leg: the coils a-5 and n-6 each carry a third of the phase-to-phase
        # voltage, whatever the roles of the midpoints say.
        legs = Dict("t$k" => _WV_D("windings" => Any[_wv_winding("s", (p, q), ll),
                _wv_winding("l", (p, own), 400 / 3), _wv_winding("l", ("n", other), 400 / 3)])
            for (k, (p, q, own, other)) in enumerate((("a", "b", "5", "6"), ("b", "c", "6", "7"), ("c", "a", "7", "5"))))
        net = _wv_net(_WV_D("n_winding" => _WV_D(legs)); extra=_WV_D("l" => _wv_bus(abcn..., "5", "6", "7")))
        push!(net["terminal_conventions"]["phase"], "7")
        @test _wv_bases(net).v_base["l"] == ln * (400 / 3 / ll)
        @test only(records(net))[5] == "series_winding"
        # A phase-to-phase unit beside it is decided: 400/√3 V per conductor would
        # give 24 V, and it follows the zone at a third of the winding voltage.
        net["bus"]["m"] = _wv_bus("a", "n")
        net["transformer"]["single_phase"] = _WV_D("control" => _wv_unit("l", ("a", "b"), 400, "m", ("a", "n"), 24))
        @test _wv_bases(net).v_base["m"] ≈ (400 / 3 / sqrt(3)) * sqrt(3) * 24 / 400 rtol=RTOL_IDENTITY
        @test only(records(net))[5] == "series_winding"
    end

    # `control` is a 240/24 V unit between two conductors of bus `l`.
    control!(net, terminals; subtype="single_phase", v=240) = begin
        net["bus"]["m"] = _wv_bus("a", "n")
        table = get!(net["transformer"], subtype, _WV_D())
        table["control"] = subtype == "n_winding" ?
            _WV_D("windings" => Any[_wv_winding("l", terminals, v), _wv_winding("m", ("a", "n"), 24)]) :
            _wv_unit("l", terminals, v, "m", ("a", "n"), 24)
        net
    end
    kept(net) = sort!([(r["id"], r["winding"], r["bus"], r["reason"]) for r in _wv_bases(net).v_base_assumptions])
    leg_to_leg = ("control", 1, "l", "split_phase")

    @testset "a coil at a split-phase leg keeps the raw ratio, recorded" begin
        # 24 V is right, for legs 180° apart; the raw ratio gives 120·24/240 = 12.
        center_tap() = _wv_two("center_tap", ("a", "n"), ln, ("a", "n", "b"), 120)
        two_units() = _wv_net(_WV_D("single_phase" => _WV_D(
            "leg1" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n"), 120),
            "leg2" => _wv_unit("s", ("a", "n"), ln, "l", ("n", "b"), 120))))
        one_unit() = _wv_nw(_wv_winding("s", ("a", "b"), ll), _wv_winding("l", ("a", "n"), 120), _wv_winding("l", ("n", "b"), 120))
        for service in (center_tap, two_units, one_unit), subtype in ("single_phase", "n_winding"), terminals in (("a", "b"), ("b", "a"))
            net = control!(service(), terminals; subtype)
            @test _wv_bases(net).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
            @test _wv_bases(net).v_base["m"] ≈ 12 rtol=RTOL_IDENTITY
            @test kept(net) == [leg_to_leg]
        end
        # The two units may stand on different buses, and be written either way.
        for reversed in (false, true)
            net = control!(two_units(), ("a", "b"))
            net["bus"]["l1"] = _wv_bus("a", "n")
            legs = net["transformer"]["single_phase"]
            legs["leg1"]["bus_to"] = "l1"
            reversed && (legs["leg2"] = _wv_unit("l", ("n", "b"), 120, "s", ("a", "n"), ln))
            net["line"] = _WV_D("x" => _WV_D("bus_from" => "l1", "bus_to" => "l",
                "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"]))
            @test _wv_bases(net).v_base["m"] ≈ 12 rtol=RTOL_IDENTITY
            @test kept(net) == [leg_to_leg]
        end
        # Two services on one primary phase, joined by their neutrals only, are not
        # one split-phase service; nor are phases of a three-phase wye winding.
        net = _wv_net(_WV_D("single_phase" => _WV_D("$bus$p" => _wv_unit("s", (p, "n"), ln, bus, (p, "n"), lv)
                for bus in ("l", "k") for p in abc)); extra=_WV_D("k" => _wv_bus(abcn...)))
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "l", "bus_to" => "k",
            "terminal_map_from" => ["n"], "terminal_map_to" => ["n"]))
        @test isempty(kept(control!(net, ("a", "b"); v=400)))
        # Nor where the bond is a neutral that only `neutral_terminal` names.
        legacy = _wv_net(_WV_D("single_phase" => _WV_D("$bus$p" => _wv_unit("s", (p, "4"), ln, bus, (p, "4"), lv)
                for bus in ("l", "k") for p in abc)); extra=_WV_D(b => _wv_bus(abc..., "4") for b in ("s", "l", "k")))
        foreach(b -> b["neutral_terminal"] = "4", (legacy["bus"][k] for k in ("s", "l", "k")))
        delete!(legacy, "terminal_conventions")
        legacy["line"] = _WV_D("x" => _WV_D("bus_from" => "l", "bus_to" => "k",
            "terminal_map_from" => ["4"], "terminal_map_to" => ["4"]))
        @test isempty(kept(control!(legacy, ("a", "b"); v=400)))
        @test _wv_bases(net).v_base["m"] ≈ 24 rtol=RTOL_IDENTITY
        net = control!(_wv_two("delta_wye", abc, ll, abcn, 400; extra=_WV_D("d" => _wv_bus("a", "n"))), ("a", "b"); v=400)
        net["transformer"]["single_phase"]["down"] = _wv_unit("l", ("a", "n"), lv, "d", ("a", "n"), 24)
        net["transformer"]["single_phase"]["up"] = _wv_unit("d", ("a", "n"), 24, "l", ("b", "n"), lv)
        @test isempty(kept(net))
        # The legs keep their identity where a line renames them.
        net = control!(center_tap(), ("5", "6"))
        net["bus"]["far"] = _wv_bus("5", "6", "n")
        net["transformer"]["single_phase"]["control"]["bus_from"] = "far"
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "l", "bus_to" => "far",
            "terminal_map_from" => ["a", "n", "b"], "terminal_map_to" => ["5", "n", "6"]))
        @test _wv_bases(net).v_base["m"] ≈ 12 rtol=RTOL_IDENTITY
        @test kept(net) == [("control", 1, "far", "split_phase")]
        # Without declared roles, the neutral called "4" by its bus, or by nothing.
        for named in (true, false)
            net = control!(_wv_net(_WV_D("single_phase" => _WV_D(
                "leg1" => _wv_unit("s", ("a", "4"), ln, "l", ("1", "4"), 120),
                "leg2" => _wv_unit("s", ("a", "4"), ln, "l", ("4", "2"), 120)));
                extra=_WV_D("s" => _wv_bus("a", "b", "c", "4"), "l" => _wv_bus("1", "2", "4"))), ("1", "2"))
            delete!(net, "terminal_conventions")
            named && foreach(bus -> net["bus"][bus]["neutral_terminal"] = "4", ("s", "l"))
            @test _wv_bases(net).v_base["m"] ≈ 12 rtol=RTOL_IDENTITY
            @test leg_to_leg in kept(net)
        end
        # From one leg to the center tap the unit is decided.
        @test isempty(kept(control!(center_tap(), ("a", "n"); v=120)))
        # So is one across two phases fed from different primary coils.
        net = control!(_wv_net(_WV_D("single_phase" => _WV_D(
            "leg1" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n"), 120),
            "leg2" => _wv_unit("s", ("b", "n"), ln, "l", ("b", "n"), 120)))), ("a", "b"); v=120sqrt(3))
        @test isempty(kept(net))
        @test _wv_bases(net).v_base["m"] ≈ 24 rtol=RTOL_IDENTITY
    end

    @testset "coils on a high-leg bus keep the raw ratio, recorded" begin
        light = _wv_unit("s", ("a", "n"), 7200, "l", ("a", "n", "b"), 120)
        light_pp = _wv_unit("s", ("a", "b"), 7200sqrt(3), "l", ("a", "n", "b"), 120)
        light_windings = _WV_D("windings" => Any[_wv_winding("s", ("a", "b"), 7200sqrt(3)),
            _wv_winding("l", ("a", "n"), 120), _wv_winding("l", ("n", "b"), 120)])
        power(p, q, vp) = _wv_unit("s", (p, q), vp, "l", q == "n" ? ("b", "c") : (p, q), 240)
        banks = (
            ("center_tap", light, _WV_D("power" => power("b", "n", 7200)), 240.0),                 # open wye
            ("center_tap", light_pp, _WV_D("power" => power("b", "c", 7200sqrt(3))), 240 / sqrt(3)),   # open delta
            ("n_winding", light_windings, _WV_D("power" => power("b", "c", 7200sqrt(3))), 240 / sqrt(3)),  # as from_dss writes it
            ("center_tap", light_pp, _WV_D("power" => power("b", "c", 7200sqrt(3)),
                "third" => power("c", "a", 7200sqrt(3))), 240 / sqrt(3)))                           # closed
        for (subtype, lighting, powers, base) in banks
            bank() = _wv_net(_WV_D(subtype => _WV_D("light" => deepcopy(lighting)), "single_phase" => deepcopy(powers)); v_source=7200)
            # The power unit keeps main's value, not the 120 V of the legs, and only
            # its winding on the high-leg bus is recorded.
            @test _wv_bases(bank()).v_base["l"] ≈ base rtol=RTOL_IDENTITY
            @test kept(bank()) == [("power", 2, "l", "split_phase")]
            for terminals in (("a", "b"), ("b", "c"), ("c", "a"))
                net = control!(bank(), terminals)
                @test _wv_bases(net).v_base["m"] ≈ base * 24 / 240 rtol=RTOL_IDENTITY
                @test kept(net) == [leg_to_leg, ("power", 2, "l", "split_phase")]
            end
        end
        # Without a power unit the lighting unit sets the base.
        @test _wv_bases(_wv_net(_WV_D("center_tap" => _WV_D("light" => light)); v_source=7200)).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
    end

    @testset "the base does not depend on loads or lines" begin
        x_y() = control!(_wv_net(_WV_D("single_phase" => _WV_D(
            "leg1" => _wv_unit("s", ("a", "n"), ln, "l", ("5", "n"), 120),
            "leg2" => _wv_unit("s", ("a", "n"), ln, "l", ("n", "6"), 120)));
            extra=_WV_D("l" => _wv_bus("5", "6", "n"))), ("5", "6"))
        # Three units of a Dyn bank whose phases have unconventional names.
        dyn() = begin
            net = control!(_wv_net(_WV_D("single_phase" => _WV_D(
                "u$own" => _wv_unit("s", pair, ll, "l", (own, "n"), lv)
                for (pair, own) in ((("a", "b"), "5"), (("b", "c"), "6"), (("c", "a"), "7"))));
                extra=_WV_D("l" => _wv_bus("5", "6", "7", "n"))), ("5", "6"); v=400)
            push!(net["terminal_conventions"]["phase"], "7")
            net
        end
        loads(terminals...) = _WV_D("d$t" => _WV_D("bus" => "l", "terminal_map" => [t, "n"]) for t in terminals)
        for (case, base, recorded) in ((x_y, 12.0, [leg_to_leg]), (dyn, 24.0, []))
            for load in (loads(), loads("5"), loads("5", "6")), with_line in (false, true)
                net = case(); net["load"] = load
                if with_line
                    net["bus"]["far"] = _wv_bus("5", "6", "n")
                    net["line"] = _WV_D("x" => _WV_D("bus_from" => "l", "bus_to" => "far",
                        "terminal_map_from" => ["5", "6", "n"], "terminal_map_to" => ["5", "6", "n"]))
                end
                @test _wv_bases(net).v_base["m"] ≈ base rtol=RTOL_IDENTITY
                @test kept(net) == recorded
            end
        end
    end

    @testset "two-phase supplies" begin
        # Recognized from the angles the source declares, 180° or 90° apart: the
        # raw ratio is kept, though 24 V is right in both.
        two_phase(degrees, v) = _wv_two("single_phase", ("a", "b"), v, ("a", "n"), 24;
            v_source=120, degrees, source_terminals=("a", "b"))
        for (degrees, v) in (((0, 180), 240), ((0, 90), 120sqrt(2)))
            net = two_phase(degrees, v)
            @test _wv_bases(net).v_base["l"] ≈ 120 * 24 / v rtol=RTOL_IDENTITY
            @test kept(net) == [("t", 1, "s", "split_phase")]
            # The same with the neutral of the source listed at zero volts.
            source = net["voltage_source"]["vs"]
            foreach((key, x) -> push!(source[key], x), ("terminal_map", "v_magnitude", "v_angle"), ("n", 0.0, 0.0))
            @test kept(net) == [("t", 1, "s", "split_phase")]
        end
        # As two sources, and with an undeclared neutral "4" at zero volts.
        net = two_phase((0, 180), 240)
        source = net["voltage_source"]["vs"]
        net["voltage_source"] = _WV_D(t => _WV_D("bus" => "s", "terminal_map" => [t], "v_magnitude" => [120.0],
            "v_angle" => [source["v_angle"][k]]) for (k, t) in enumerate(("a", "b")))
        @test kept(net) == [("t", 1, "s", "split_phase")]
        net = two_phase((0, 180, 0), 240)
        merge!(net["voltage_source"]["vs"], _WV_D("terminal_map" => ["a", "b", "4"], "v_magnitude" => [120.0, 120.0, 0.0]))
        net["bus"]["s"] = _wv_bus("a", "b", "4")
        delete!(net, "terminal_conventions")
        @test ("t", 1, "s", "split_phase") in kept(net)
        # Two phases of a three-phase system, 10° from symmetry.
        net = two_phase((0, -110), 120sqrt(3))
        @test _wv_bases(net).v_base["l"] ≈ 24 rtol=RTOL_IDENTITY
        @test isempty(kept(net))
        # Known limits: behind a transformer the angle is not traced, so a coil
        # between two phases is taken for one of a three-phase system. The far
        # nominal voltage is 24 V in both cases, and nothing is recorded.
        # Two units that make 90° between the phases (Scott): √2·120 V.
        scott = control!(_wv_net(_WV_D("single_phase" => _WV_D(
            "main" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "n"), 120),
            "teaser" => _wv_unit("s", ("c", "n"), ln, "l", ("b", "n"), 120)))), ("a", "b"); v=120sqrt(2))
        # An open wye with one unit reversed: 0° and -120° + 180° = 60°, 120 V.
        open_wye = control!(_wv_net(_WV_D("single_phase" => _WV_D(
            "p" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n"), 120),
            "q" => _wv_unit("s", ("b", "n"), ln, "l", ("n", "b"), 120)))), ("a", "b"); v=120)
        for net in (scott, open_wye)
            @test_broken isapprox(_wv_bases(net).v_base["m"], 24; rtol=RTOL_IDENTITY)
            @test_broken !isempty(kept(net))
        end
    end

    @testset "unresolved roles leave every phase-to-phase winding undecided" begin
        # One bus with labels that are not strings leaves the case without roles.
        net = _wv_nw(_wv_winding("s", abc, ll, "DELTA"), _wv_winding("l", abcn, lv);
            extra=_WV_D("x" => _WV_D("terminal_names" => [1, 2])))
        bases = _wv_bases(net)
        @test bases.v_base["l"] == ln * (lv / ll)
        @test only(bases.v_base_assumptions)["reason"] == "unresolved_roles"
        # Nor are r, s, t surely phases in a case that does not say so.
        net = _wv_nw(_wv_winding("s", ("r", "s", "t"), ll, "DELTA"), _wv_winding("l", abcn, lv);
            extra=_WV_D("s" => _wv_bus("r", "s", "t")), source_terminals=("r", "s", "t"))
        delete!(net, "terminal_conventions")
        @test _wv_bases(net).v_base["l"] == ln * (lv / ll)
        @test only(_wv_bases(net).v_base_assumptions)["reason"] == "inferred_roles"
    end

    @testset "roles come from terminal_conventions" begin
        # `n` declared a phase: the coil a-n is then between two phases.
        net = _wv_two("single_phase", ("a", "n"), ll, ("a", "g"), 230; source_terminals=("a", "n", "c"))
        net["terminal_conventions"]["phase"] = ["a", "b", "c", "n"]
        net["terminal_conventions"]["neutral"] = String[]
        @test _wv_bases(net).v_base["l"] ≈ 230 rtol=RTOL_IDENTITY
        # A terminal without a role is not guessed.
        net["terminal_conventions"]["phase"] = ["a", "b", "c"]
        @test _wv_bases(net).v_base["l"] == ln * (230 / ll)
        record = only(_wv_bases(net).v_base_assumptions)
        @test (record["winding"], record["reason"]) == (1, "unresolved_roles")
        # Without a declaration the bus's own neutral_terminal field counts, and
        # the labels a, b, c are phases.
        net = _wv_two("single_phase", ("a", "b"), ll, ("a", "4"), 230;
            extra=_WV_D(b => _wv_bus("a", "b", "c", "4"; neutral_terminal="4") for b in ("s", "l")))
        delete!(net, "terminal_conventions")
        @test _wv_bases(net).v_base["l"] ≈ 230 rtol=RTOL_IDENTITY
        @test isempty(_wv_bases(net).v_base_assumptions)
        # Without that either, "4" may be a phase or a return: undecided.
        foreach(bus -> delete!(bus, "neutral_terminal"), values(net["bus"]))
        @test _wv_bases(net).v_base["l"] == ln * (230 / ll)
        @test only(_wv_bases(net).v_base_assumptions)["reason"] == "inferred_roles"
        # Tables that are null are read as empty, and records without fields skipped.
        net["load"] = net["shunt"] = nothing
        net["transformer"]["center_tap"] = _WV_D("empty" => _WV_D(), "null" => nothing)
        @test haskey(_wv_bases(net).v_base, "l")
    end

    @testset "the base does not depend on names or dictionary order" begin
        # Two unequal parallel units: the higher secondary rating sets the base.
        for (first_id, second_id) in (("u1", "u2"), ("u2", "u1"))
            net = _wv_net(_WV_D("single_phase" => _WV_D(
                first_id => _wv_unit("s", ("a", "b"), ll, "l", ("a", "n"), 240),
                second_id => _wv_unit("s", ("b", "c"), ll, "l", ("a", "n"), 230))))
            @test _wv_bases(net).v_base["l"] ≈ 240 rtol=RTOL_IDENTITY
        end
        # Two unequal units of one subtype onto the legs of a service: the one
        # whose factor is decided sets the base.
        for (first_id, second_id) in (("u1", "u2"), ("u2", "u1"))
            net = _wv_net(_WV_D("n_winding" => _WV_D(
                "leg1" => _WV_D("windings" => Any[_wv_winding("s", ("a", "n"), ln), _wv_winding("l", ("a", "n"), 120)]),
                first_id => _WV_D("windings" => Any[_wv_winding("s", ("a", "n"), ln), _wv_winding("l", ("n", "b"), 120)]),
                second_id => _WV_D("windings" => Any[_wv_winding("s", ("a", "n"), ln), _wv_winding("l", ("a", "b"), 240)]))))
            @test _wv_bases(net).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
            @test isempty(_wv_bases(net).v_base_assumptions)
        end
        # The first source in id order seeds the bases.
        net = _wv_two("single_phase", ("a", "n"), ln, ("a", "n"), 230)
        net["voltage_source"]["a_first"] = merge(net["voltage_source"]["vs"], _WV_D("v_magnitude" => fill(2ln, 3)))
        @test _wv_bases(net).v_base["s"] == 2ln
        # A winding on two edges is recorded once.
        shared = _wv_nw(_wv_winding("s", ("a", "b"), 480), _wv_winding("l", ("a", "n"), 230), _wv_winding("m", ("a", "n"), 48);
            v_source=480, extra=_WV_D("m" => _wv_bus("a", "n"), "s" => _wv_bus("a", "b", "c"; perfectly_grounded_terminals=["b"])))
        @test only(_wv_bases(shared).v_base_assumptions)["winding"] == 1
    end

    @testset "the high-leg fixture keeps the raw ratio, recorded" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json"))
        bases = _wv_bases(net)
        # 7200 V to neutral on the 7200/240 V power unit. The legs are at 120 V.
        @test bases.v_base["svc"] == 7200 * (240 / 7200)
        record = only(bases.v_base_assumptions)
        @test (record["id"], record["bus"], record["reason"]) == ("power", "svc", "split_phase")
    end
end

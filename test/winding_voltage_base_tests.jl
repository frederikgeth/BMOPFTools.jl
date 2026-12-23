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
        # Through an impedance: the secondary has no other reference, so any path
        # from b to earth holds b there.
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
                (secondary(capacitor), false),
                # A leakage on the other phase, however weak, does not hide the corner.
                (secondary(shunt("l", ("b",), ((1e3,),)), shunt("l", ("a",), ((1e-7,),))), true),
                (secondary(shunt("l", ("a",), ((1e-7,),)); bus=_wv_bus("a", "b"; perfectly_grounded_terminals=["b"])), true))
            @test records(net) == (earthed ? [("single_phase", "t", 2, "l", "earthed_phase")] : [])
            @test _wv_bases(net).v_base["l"] ≈ (earthed ? 480 : 480 / sqrt(3)) rtol=RTOL_IDENTITY
        end
        # An earth-return load on the zone does not hide the electrode either.
        net = secondary(shunt("l", ("b",), ((1.0,),)); bus=_wv_bus("a", "b", "g"))
        net["bus"]["d"] = _wv_bus("a", "g")
        net["transformer"]["single_phase"]["down"] = _wv_unit("l", ("a", "g"), 480, "d", ("a", "g"), 120)
        @test _wv_bases(net).v_base["d"] ≈ 120 rtol=RTOL_IDENTITY
        @test records(net) == [("single_phase", "t", 2, "l", "earthed_phase")]
        # In the zone of the source, a return conductor labeled as a phase: the
        # coil a-b on the spur sees the phase voltage, not √3 of it. The return is
        # the grounded neutral of the line, or an electrode at the spur.
        spur_line(tf, tt) = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "w",
            "terminal_map_from" => tf, "terminal_map_to" => tt))
        for (line, shunts) in ((spur_line(["a", "n"], ["a", "b"]), _WV_D()),
                               (spur_line(["a"], ["a"]), _WV_D("x" => shunt("w", ("b",), ((1.0,),)))))
            net = _wv_net(_WV_D("single_phase" => _WV_D("t" => _wv_unit("w", ("a", "b"), ln, "l", ("a", "n"), 120)));
                extra=_WV_D("w" => _wv_bus("a", "b")))
            net["line"] = line; net["shunt"] = shunts
            @test _wv_bases(net).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
            @test records(net) == [("single_phase", "t", 1, "w", "earthed_phase")]
        end
        # On a conductor that a source feeds, an impedance to earth is a load.
        net = _wv_two("single_phase", ("a", "b"), ll, ("a", "n"), 230)
        net["shunt"] = _WV_D("leak" => shunt("s", ("a",), ((1e-9,),)))
        @test isempty(records(net))
        @test _wv_bases(net).v_base["l"] ≈ 230 rtol=RTOL_IDENTITY

        # A Dzn leg: the coils a-5 and n-6 each carry a third of the phase-to-phase
        # voltage, whatever the roles of the midpoints say.
        legs = Dict("t$k" => _WV_D("windings" => Any[_wv_winding("s", (p, q), ll),
                _wv_winding("l", (p, own), 400 / 3), _wv_winding("l", ("n", other), 400 / 3)])
            for (k, (p, q, own, other)) in enumerate((("a", "b", "5", "6"), ("b", "c", "6", "7"), ("c", "a", "7", "5"))))
        net = _wv_net(_WV_D("n_winding" => _WV_D(legs)); extra=_WV_D("l" => _wv_bus(abcn..., "5", "6", "7")))
        push!(net["terminal_conventions"]["phase"], "7")
        @test _wv_bases(net).v_base["l"] == ln * (400 / 3 / ll)
        @test only(records(net))[5] == "series_midpoint"
        # A magnetizing branch across the coil changes nothing.
        net["shunt"] = _WV_D("m" => shunt("l", ("a", "5"), ((1.0, -1.0), (-1.0, 1.0))))
        @test only(records(net))[5] == "series_midpoint"
        # A load on a node makes it a conductor of the bus.
        net["load"] = _WV_D("d$t" => _WV_D("bus" => "l", "terminal_map" => [t, "n"]) for t in ("5", "6", "7"))
        @test isempty(records(net))

        # A high-leg bank: the power unit is undecided, the lighting unit is not.
        bank = _wv_net(_WV_D(
            "center_tap" => _WV_D("light" => _wv_unit("s", ("a", "n"), 7200, "l", ("a", "n", "b"), 120)),
            "single_phase" => _WV_D("power" => _wv_unit("s", ("b", "n"), 7200, "l", ("b", "c"), 240))); v_source=7200)
        @test _wv_bases(bank).v_base["l"] == 7200 * (240 / 7200)
        @test records(bank) == [("single_phase", "power", 2, "l", "high_leg")]
        delete!(bank["transformer"], "single_phase")
        @test _wv_bases(bank).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
        @test isempty(records(bank))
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
        # Tables that are null are read as empty.
        net["load"] = net["shunt"] = nothing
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
        @test (record["id"], record["bus"], record["reason"]) == ("power", "svc", "high_leg")
    end
end

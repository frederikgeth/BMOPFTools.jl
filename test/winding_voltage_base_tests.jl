# The per-conductor nominal voltage a winding implies for its bus, as the
# per-unit voltage bases use it (issue #900). Every expected base is worked out
# by hand from the nameplates: a coil between two conductors at angle θ, each at
# V to the reference, sees 2·V·sin(θ/2), which is √3·V at 120° and 2·V at 180°.
# No solver.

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
    bus = merge(_WV_D("s" => _wv_bus("a", "b", "c", "n"), "l" => _wv_bus("a", "b", "c", "n")), extra)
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

    @testset "a coil between two split-phase legs is rated twice the leg voltage" begin
        # The source declares two legs 180° apart: 240 V between them, 120 V each.
        net = _wv_two("single_phase", ("a", "b"), 240, ("a", "n"), 48;
            v_source=120, degrees=(0, 180), source_terminals=("a", "b"))
        @test _wv_bases(net).v_base["l"] ≈ 48 rtol=RTOL_IDENTITY
        # The same legs made by a center tap, and by two n_winding half coils on
        # one core of which the second is entered at its neutral end.
        halves = (_wv_winding("l", ("a", "n"), 120), _wv_winding("l", ("n", "b"), 120))
        for upstream in (_WV_D("center_tap" => _WV_D("u" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "n", "b"), 120))),
                         _WV_D("n_winding" => _WV_D("u" => _WV_D("windings" => Any[_wv_winding("s", ("a", "b"), ll), halves...]))))
            upstream["single_phase"] = _WV_D("t" => _wv_unit("l", ("a", "b"), 240, "m", ("a", "n"), 48))
            bases = _wv_bases(_wv_net(upstream; extra=_WV_D("m" => _wv_bus("a", "n"))))
            @test bases.v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
            @test bases.v_base["m"] ≈ 48 rtol=RTOL_IDENTITY
            @test isempty(bases.v_base_assumptions)
        end
        # Two half coils with the same orientation leave their ends in phase:
        # no voltage between them, so nothing to scale a coil across them by.
        same = _WV_D("n_winding" => _WV_D("u" => _WV_D("windings" => Any[_wv_winding("s", ("a", "b"), ll),
                _wv_winding("l", ("a", "n"), 120), _wv_winding("l", ("b", "n"), 120)])),
            "single_phase" => _WV_D("t" => _wv_unit("l", ("a", "b"), 240, "m", ("a", "n"), 48)))
        @test !isempty(_wv_bases(_wv_net(same; extra=_WV_D("m" => _wv_bus("a", "n")))).v_base_assumptions)
    end

    @testset "angles are traced, not read from labels" begin
        line(from, tf, to, tt) = _WV_D("bus_from" => from, "bus_to" => to, "length" => 1.0,
            "terminal_map_from" => collect(String, tf), "terminal_map_to" => collect(String, tt))
        # Behind a substation unit no source declares an angle; its three-phase
        # secondary does. The spur relabels its two conductors.
        net = _wv_net(_WV_D(
                "delta_wye" => _WV_D("sub" => _wv_unit("s", abc, ll, "l", abcn, 22000)),
                "single_phase" => _WV_D("iso" => _wv_unit("pole", ("a", "b"), 22000, "swer", ("a", "g"), 12700)));
            extra=_WV_D("pole" => _wv_bus("a", "b"), "swer" => _wv_bus("a", "g")))
        net["line"] = _WV_D("spur" => line("l", ("b", "c"), "pole", ("a", "b")))
        bases = _wv_bases(net)
        @test bases.v_base["pole"] ≈ 22000/sqrt(3) rtol=RTOL_IDENTITY
        @test bases.v_base["swer"] ≈ 12700 rtol=RTOL_IDENTITY
        @test isempty(bases.v_base_assumptions)
        # An open switch joins nothing, a closed one does.
        delete!(net, "line")
        for open in (false, true)
            net["switch"] = _WV_D("sw" => merge(line("l", ("b", "c"), "pole", ("a", "b")), _WV_D("open_switch" => open)))
            @test haskey(_wv_bases(net).v_base, "swer")
            context = BMOPFTools._WindingContext(net)
            @test BMOPFTools._coil_factor(context, "pole", ["a", "b"]).assumed == open
        end

        # Single-phase sources declare their angles in one common reference.
        net = _wv_two("single_phase", ("a", "b"), ll, ("a", "n"), 230)
        net["voltage_source"] = _WV_D(p => _WV_D("bus" => "s", "terminal_map" => [p], "v_magnitude" => [ln],
            "v_angle" => [deg2rad(d)]) for (p, d) in (("a", 0.0), ("b", -120.0), ("c", 120.0)))
        @test _wv_bases(net).v_base["l"] ≈ 230 rtol=RTOL_IDENTITY
        @test isempty(_wv_bases(net).v_base_assumptions)

        # Open-wye and closed-wye banks keep each conductor's angle.
        wye_bank = _wv_net(_WV_D("single_phase" => _WV_D(
                ("u$p" => _wv_unit("s", (p, "n"), ln, "l", (p, "n"), lv) for p in ("a", "b"))...,
                "t" => _wv_unit("l", ("a", "b"), 400, "m", ("a", "n"), 48)));
            extra=_WV_D("m" => _wv_bus("a", "n")))
        @test _wv_bases(wye_bank).v_base["m"] ≈ 48 rtol=RTOL_IDENTITY
        @test isempty(_wv_bases(wye_bank).v_base_assumptions)

        # An open delta carries three conductors across: a three-phase secondary.
        open_delta = _wv_net(_WV_D("single_phase" => _WV_D(
            "u1" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "b"), 400),
            "u2" => _wv_unit("s", ("b", "c"), ll, "l", ("b", "c"), 400))))
        @test _wv_bases(open_delta).v_base["l"] == ln * (400 / ll)
        @test isempty(_wv_bases(open_delta).v_base_assumptions)
        # One of its two units alone supplies two isolated conductors.
        delete!(open_delta["transformer"]["single_phase"], "u2")
        alone = _wv_bases(open_delta)
        @test alone.v_base["l"] == ln * (400 / ll)          # assumed, and recorded:
        record = only(alone.v_base_assumptions)
        @test (record["id"], record["winding"], record["bus"], record["reason"]) ==
            ("u1", 2, "l", "phase_pair_unknown_angle")
        @test record["assumed_factor"] == sqrt(3.0)
        # With one of them grounded the other is at the coil voltage.
        open_delta["bus"]["l"]["perfectly_grounded_terminals"] = ["b"]
        @test _wv_bases(open_delta).v_base["l"] ≈ 400 rtol=RTOL_IDENTITY
        @test isempty(_wv_bases(open_delta).v_base_assumptions)
    end

    @testset "roles come from terminal_conventions" begin
        # `n` declared a phase: the coil a-n is then between two phases.
        net = _wv_two("single_phase", ("a", "n"), ll, ("a", "g"), 230; source_terminals=("a", "n", "c"))
        net["terminal_conventions"]["phase"] = ["a", "b", "c", "n"]
        net["terminal_conventions"]["neutral"] = String[]
        @test _wv_bases(net).v_base["l"] ≈ 230 rtol=RTOL_IDENTITY
        # A terminal without a role is not guessed.
        net["terminal_conventions"]["phase"] = ["a", "b", "c"]
        record = only(_wv_bases(net).v_base_assumptions)
        @test record["reason"] == "unresolved_roles" && record["assumed_factor"] == 1.0
        # Without a declaration, the bus's own neutral_terminal field counts.
        net = _wv_two("single_phase", ("a", "4"), ln, ("a", "4"), 230;
            extra=_WV_D(b => _wv_bus("a", "b", "c", "4"; neutral_terminal="4") for b in ("s", "l")))
        delete!(net, "terminal_conventions")
        @test _wv_bases(net).v_base["l"] ≈ 230 rtol=RTOL_IDENTITY
        @test isempty(_wv_bases(net).v_base_assumptions)
        # Without that either, the label "4" is read as a phase: recorded.
        delete!(net["bus"]["l"], "neutral_terminal")
        @test only(_wv_bases(net).v_base_assumptions)["reason"] == "phase_pair_unknown_angle"
        # Tables that are null are read as empty.
        net["load"] = net["shunt"] = nothing
        @test haskey(_wv_bases(net).v_base, "l")
    end

    @testset "an assumption never decides what the case establishes" begin
        # High-leg delta: the lighting unit fixes the 120 V legs; the power unit
        # (240 V from a leg to the high conductor) has no single per-conductor
        # nominal. Both dictionary orders are covered by swapping the ids.
        for (lighting, power) in (("a", "z"), ("z", "a"))
            net = _wv_net(_WV_D(
                "center_tap" => _WV_D(lighting => _wv_unit("s", ("a", "n"), 7200, "l", ("a", "n", "b"), 120)),
                "single_phase" => _WV_D(power => _wv_unit("s", ("b", "n"), 7200, "l", ("b", "c"), 240))); v_source=7200)
            @test _wv_bases(net).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
            @test isempty(_wv_bases(net).v_base_assumptions)
        end
        # The closed bank with line-to-line primaries: the lighting unit still
        # fixes the legs, although the power units carry a, b and c across.
        lighting = (_WV_D("center_tap" => _WV_D("t" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "n", "b"), 120))),
                    _WV_D("n_winding" => _WV_D("t" => _WV_D("windings" => Any[_wv_winding("s", ("a", "b"), ll),
                        _wv_winding("l", ("a", "n"), 120), _wv_winding("l", ("n", "b"), 120)]))))
        for bank in lighting
            bank["single_phase"] = _WV_D("p1" => _wv_unit("s", ("b", "c"), ll, "l", ("b", "c"), 240),
                                         "p2" => _wv_unit("s", ("c", "a"), ll, "l", ("c", "a"), 240))
            @test _wv_bases(_wv_net(bank)).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
            @test isempty(_wv_bases(_wv_net(bank)).v_base_assumptions)
            # The center tap stays on its own side of the bank: the primaries
            # remain sides of the source's three-phase system.
            context = BMOPFTools._WindingContext(_wv_net(bank))
            for pair in (["a", "b"], ["b", "c"], ["c", "a"])
                @test BMOPFTools._coil_factor(context, "s", pair) == (k=sqrt(3.0), basis=:three_phase_pair, assumed=false)
                @test BMOPFTools._coil_factor(context, "l", pair).k == 2
            end
            # A 240/208 V three-phase unit on the service puts its phases 120°
            # apart; the bus stays referred to the center tap. Its own secondary
            # is 208/√3 V to neutral.
            for (subtype, unit) in (
                    "delta_wye" => _wv_unit("l", abc, 240, "m", abcn, 208),
                    "n_winding" => _WV_D("windings" => Any[_wv_winding("l", abc, 240, "DELTA"),
                                                           _wv_winding("m", abcn, 208 / sqrt(3))]))
                loaded = deepcopy(bank)
                get!(loaded, subtype, _WV_D())["d"] = unit
                bases = _wv_bases(_wv_net(loaded; extra=_WV_D("m" => _wv_bus(abcn...))))
                @test bases.v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
                @test bases.v_base["m"] ≈ 208 / sqrt(3) rtol=RTOL_IDENTITY
                @test isempty(bases.v_base_assumptions)
            end
            # From the high conductor to the neutral: √3 times the leg voltage.
            bank["single_phase"]["h"] = _wv_unit("l", ("c", "n"), 120sqrt(3), "m", ("a", "n"), 48)
            @test _wv_bases(_wv_net(bank; extra=_WV_D("m" => _wv_bus("a", "n")))).v_base["m"] ≈ 48 rtol=RTOL_IDENTITY
        end
        # The lighting unit written as two half units, in both id orders.
        for (h, p) in (("a", "z"), ("z", "a"))
            halves = _wv_net(_WV_D("single_phase" => _WV_D(
                h * "1" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "n"), 120),
                h * "2" => _wv_unit("s", ("a", "b"), ll, "l", ("n", "b"), 120),
                p * "1" => _wv_unit("s", ("b", "c"), ll, "l", ("b", "c"), 240),
                p * "2" => _wv_unit("s", ("c", "a"), ll, "l", ("c", "a"), 240))))
            @test _wv_bases(halves).v_base["l"] ≈ 120 rtol=RTOL_IDENTITY
            @test isempty(_wv_bases(halves).v_base_assumptions)
        end
        # An undetermined first winding does not enter the ratio of two others.
        three = _wv_nw(_wv_winding("q", ("a", "b"), 240), _wv_winding("s", ("a", "b"), ll),
            _wv_winding("l", ("a", "n"), 230); extra=_WV_D("q" => _wv_bus("a", "b")))
        records = _wv_bases(three).v_base_assumptions
        @test _wv_bases(three).v_base["l"] ≈ 230 rtol=RTOL_IDENTITY
        @test only(records)["bus"] == "q"
        # A zig-zag leg: two coils in series through an internal midpoint. The
        # coil rating alone does not give the phase voltage.
        leg = _wv_nw(_wv_winding("s", ("a", "b"), ll, "DELTA"), _wv_winding("l", ("a", "5"), 133),
            _wv_winding("l", ("n", "5"), 133); extra=_WV_D("l" => _wv_bus("a", "b", "c", "n", "5")))
        records = _wv_bases(leg).v_base_assumptions
        @test !isempty(records)
        @test all(r -> r["reason"] == "series_midpoint" && r["assumed_factor"] == 1.0, records)
        # The same leg on a wye primary, where the inner coil looks like a
        # phase-to-neutral one, and with a shunt on the midpoint.
        internal = _WV_D("l" => _wv_bus("a", "b", "c", "n", "5", "6", "7"))
        inner = (("a", "5", "7"), ("b", "6", "5"), ("c", "7", "6"))
        zigzag = _wv_net(_WV_D("n_winding" => _WV_D("t$p" => _WV_D("windings" => Any[_wv_winding("s", (p, "n"), ln),
            _wv_winding("l", (p, own), lv / sqrt(3)), _wv_winding("l", ("n", other), lv / sqrt(3))])
            for (p, own, other) in inner)); extra=internal)
        zigzag["terminal_conventions"]["phase"] = ["a", "b", "c", "5", "6", "7"]
        for shunt in (false, true)
            shunt && (zigzag["shunt"] = _WV_D("x" => _WV_D("bus" => "l", "terminal_map" => ["5"])))
            records = _wv_bases(zigzag).v_base_assumptions
            @test !isempty(records) && all(r -> r["reason"] == "series_midpoint", records)
        end
        # The corners of an unloaded delta and the conductor between two units in
        # cascade also join two coils, but are supply conductors.
        corners = _wv_net(_WV_D("single_phase" => _WV_D(
            "u1" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "b"), 400),
            "u2" => _wv_unit("s", ("b", "n"), ln, "l", ("b", "c"), 400))))
        @test _wv_bases(corners).v_base["l"] ≈ lv rtol=RTOL_IDENTITY
        @test only(_wv_bases(corners).v_base_assumptions)["reason"] == "phase_pair_unknown_angle"
        cascade = _wv_net(_WV_D("single_phase" => _WV_D(
                ("u$p" => _wv_unit("s", (p, q), ll, "l", (p, "n"), lv) for (p, q) in (("a", "b"), ("b", "c"), ("c", "a")))...,
                "z" => _wv_unit("l", ("a", "b"), 400, "m", ("a", "n"), 48)));
            extra=_WV_D("m" => _wv_bus("a", "n")))
        @test _wv_bases(cascade).v_base["m"] ≈ 48 rtol=RTOL_IDENTITY
        # Closing the delta makes it a triangle of equal sides: determined.
        corners["transformer"]["single_phase"]["u3"] = _wv_unit("s", ("c", "n"), ln, "l", ("c", "a"), 400)
        @test _wv_bases(corners).v_base["l"] ≈ lv rtol=RTOL_IDENTITY
        @test isempty(_wv_bases(corners).v_base_assumptions)
        # Whether units share a ratio does not depend on their names.
        for ids in (("u1", "u2", "u3"), ("u3", "u1", "u2"), ("u2", "u3", "u1"))
            spread = _wv_net(_WV_D("single_phase" => _WV_D(id => _wv_unit("s", pair, ll, "l", pair, v)
                for (id, pair, v) in zip(ids, (("a", "b"), ("b", "c"), ("c", "a")), (400, 403.6, 396.8)))))
            @test !isempty(_wv_bases(spread).v_base_assumptions)
        end
        # Units of unequal ratio do not reproduce the primary triangle.
        uneven = _wv_net(_WV_D("single_phase" => _WV_D(
            "u1" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "b"), 400),
            "u2" => _wv_unit("s", ("b", "c"), ll, "l", ("b", "c"), 230))))
        @test !isempty(_wv_bases(uneven).v_base_assumptions)
        # A winding shared by two assumed edges is recorded once.
        shared = _wv_net(_WV_D(
                "single_phase" => _WV_D("u" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "b"), ll)),
                "n_winding" => _WV_D("t" => _WV_D("windings" => Any[_wv_winding("l", ("a", "b"), ll),
                    _wv_winding("m", ("a", "n"), 230), _wv_winding("k", ("a", "n"), 48)])));
            extra=_WV_D("m" => _wv_bus("a", "n"), "k" => _wv_bus("a", "n")))
        @test allunique(_wv_bases(shared).v_base_assumptions)
        # Two paralleled coils on an unloaded bus are not in series.
        paralleled = _wv_nw(_wv_winding("s", ("a", "b"), ll), _wv_winding("l", ("a", "n"), 230),
            _wv_winding("l", ("a", "n"), 230))
        @test isempty(_wv_bases(paralleled).v_base_assumptions)
    end
end

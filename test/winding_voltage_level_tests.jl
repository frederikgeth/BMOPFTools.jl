# Nominal voltage levels through windings connected between phases (issue
# #900). Expected levels are worked out by hand from the nameplates, as in
# winding_voltage_base_tests.jl, whose case builders this file uses. No solver.

_wv_levels(net) = (findings = Finding[]; (voltage_level_analysis(net, findings), findings))
_wv_codes(findings) = [f.code for f in findings]
const _WV_LEVEL_CODES = ("E.VOLT.LEVEL_MISMATCH", "W.VOLT.XFMR_RATIO")

@testset "Voltage levels through phase-to-phase windings" begin
    ll = 11000.0; ln = ll / sqrt(3)
    abc = ("a", "b", "c"); abcn = ("a", "b", "c", "n")

    @testset "an 11 kV coil between two phases, 230 V secondary" begin
        # Per conductor: 11 kV/√3 = 6350.9 V upstream; the 230 V coil lies
        # between a phase and the neutral, so 230 V downstream, whichever record
        # states the unit and in whichever direction it is supplied.
        written = [
            "single_phase" => _wv_two("single_phase", ("a", "b"), ll, ("a", "n"), 230),
            "center_tap" => _wv_two("center_tap", ("a", "b"), ll, ("a", "n", "b"), 230),
            "n_winding" => _wv_nw(_wv_winding("s", ("a", "b"), ll), _wv_winding("l", ("a", "n"), 230)),
            "n_winding, DELTA" => _wv_nw(_wv_winding("s", ("b", "c"), ll, "DELTA"), _wv_winding("l", ("a", "n"), 230)),
            "n_winding, LV first" => _wv_nw(_wv_winding("l", ("a", "n"), 230), _wv_winding("s", ("a", "b"), ll)),
        ]
        for (label, net) in written
            levels, findings = _wv_levels(net)
            @test isapprox(levels["bus_voltage_map"]["l"], 230; rtol=RTOL_IDENTITY) || label
            @test levels["bus_voltage_map"]["s"] == ln
            @test !any(in(_WV_LEVEL_CODES), _wv_codes(findings))
            @test BMOPFTools._assign_nominal_voltages(net) == levels["bus_voltage_map"]
        end
        # Limits inferred from the level: 230 V plus the 10 % of EN 50160.
        net, _ = augment_case(last(written[3]))
        # The unit feeds only `a`; the other terminals have no limit.
        @test net["bus"]["l"]["vpn_max"][1] ≈ 253 rtol=RTOL_IDENTITY
        @test all(==(Inf), net["bus"]["l"]["vpn_max"][2:end])
    end

    @testset "levels and per-unit bases agree across a chain of decided windings" begin
        # The rule is the same; the propagation is not. Bases are one per copper
        # zone, levels one per bus, so they can differ where transformers of
        # unequal ratio meet in one zone (last case) and for undecided windings.
        for net in (_wv_two("delta_wye", abc, ll, abcn, 400), _wv_two("wye_delta", abcn, ll, abc, 400),
                    _wv_nw(_wv_winding("s", abc, ll, "DELTA"), _wv_winding("l", abcn, 400/sqrt(3))),
                    _wv_nw(_wv_winding("s", abcn, ln), _wv_winding("l", abc, 400, "DELTA")),
                    _wv_nw(_wv_winding("s", ("a", "n"), ln), _wv_winding("l", ("a", "b"), 400)))
            levels, findings = _wv_levels(net)
            for bus in ("s", "l")
                @test levels["bus_voltage_map"][bus] ≈ _wv_bases(net).v_base[bus] rtol=RTOL_IDENTITY
            end
            @test !any(in(_WV_LEVEL_CODES), _wv_codes(findings))
        end
        # 230 V at m and 480/√3 V at l, joined by a line: one base for the zone,
        # a level each, and the disagreement is reported.
        mesh = _wv_net(_WV_D("single_phase" => _WV_D(
                "u" => _wv_unit("s", ("a", "n"), ln, "m", ("a", "n"), 230),
                "v" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "b"), 480)));
            extra=_WV_D("m" => _wv_bus("a", "n")))
        mesh["line"] = _WV_D("x" => _WV_D("bus_from" => "m", "bus_to" => "l", "length" => 1.0,
            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"]))
        levels, findings = _wv_levels(mesh)
        @test levels["bus_voltage_map"]["m"] ≈ 230 rtol=RTOL_IDENTITY
        @test levels["bus_voltage_map"]["l"] ≈ 480/sqrt(3) rtol=RTOL_IDENTITY
        @test _wv_bases(mesh).v_base["m"] == _wv_bases(mesh).v_base["l"]
        @test "E.VOLT.LEVEL_MISMATCH" in _wv_codes(findings)
    end

    @testset "an undecided two-terminal winding counts with its v_nom" begin
        # One secondary end earthed: the other is at the coil voltage, 480 V.
        net = _wv_nw(_wv_winding("s", ("a", "n"), ln), _wv_winding("l", ("a", "b"), 480);
            extra=_WV_D("l" => _wv_bus("a", "b"; perfectly_grounded_terminals=["b"])))
        levels, _ = _wv_levels(net)
        @test levels["bus_voltage_map"]["l"] ≈ 480 rtol=RTOL_IDENTITY
        # `single_phase` makes no exception: 480/√3 for the same unit.
        net = _wv_two("single_phase", ("a", "n"), ln, ("a", "b"), 480;
            extra=_WV_D("l" => _wv_bus("a", "b"; perfectly_grounded_terminals=["b"])))
        @test first(_wv_levels(net))["bus_voltage_map"]["l"] ≈ 480 / sqrt(3) rtol=RTOL_IDENTITY
        # Known limits: the far nominal voltage is 24 V in both cases below. A
        # 240/24 V unit across the legs of a 120/240 V service, whose level is
        # per leg, and a 120/24 V unit between the phases of an open-wye supply
        # with one unit reversed: 0° and -120° + 180° = 60°, 120 V between them.
        split = _wv_two("center_tap", ("a", "n"), ln, ("a", "n", "b"), 120)
        open_wye = _wv_net(_WV_D("single_phase" => _WV_D(
            "p" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n"), 120),
            "q" => _wv_unit("s", ("b", "n"), ln, "l", ("n", "b"), 120))))
        for (service, v) in ((split, 240), (open_wye, 120)), subtype in ("n_winding", "single_phase")
            net = deepcopy(service)
            net["bus"]["m"] = _wv_bus("a", "n")
            get!(net["transformer"], subtype, _WV_D())["control"] = subtype == "n_winding" ?
                _WV_D("windings" => Any[_wv_winding("l", ("a", "b"), v), _wv_winding("m", ("a", "n"), 24)]) :
                _wv_unit("l", ("a", "b"), v, "m", ("a", "n"), 24)
            @test_broken isapprox(first(_wv_levels(net))["bus_voltage_map"]["m"], 24; rtol=RTOL_IDENTITY)
        end
    end

    @testset "partial records do not stop the pass" begin
        # A branch or regulator without usable bus names joins nothing, as in the
        # rest of the pass; the levels of the other buses stand.
        for (family, record) in (("line", _WV_D("bus_from" => nothing, "bus_to" => "l")),
                                 ("line", _WV_D("bus_from" => 3, "bus_to" => "l")),
                                 ("switch", _WV_D("bus_from" => "l", "bus_to" => nothing)))
            net = _wv_nw(_wv_winding("s", ("a", "b"), ll), _wv_winding("l", ("a", "n"), 230))
            net[family] = _WV_D("x" => record)
            @test first(_wv_levels(net))["bus_voltage_map"]["l"] ≈ 230 rtol=RTOL_IDENTITY
        end
        for bus in ("typo", nothing)
            net = _wv_nw(_wv_winding("s", ("a", "b"), ll), _wv_winding("l", ("a", "n"), 230))
            net["shunt"] = _WV_D("x" => _WV_D("bus" => bus, "terminal_map" => ["a"], "G_1_1" => 1.0))
            @test BMOPFTools._assign_nominal_voltages(net)["l"] ≈ 230 rtol=RTOL_IDENTITY
        end
        for table in (nothing, _WV_D("r" => _WV_D("bus_from" => "l", "bus_to" => nothing)))
            net = _wv_nw(_wv_winding("s", ("a", "b"), ll), _wv_winding("l", ("a", "n"), 230))
            net["transformer"]["open_delta_regulator"] = table
            @test BMOPFTools._assign_nominal_voltages(net)["l"] ≈ 230 rtol=RTOL_IDENTITY
        end
    end

    @testset "a level does not depend on the names of the units" begin
        # Two unequal parallel units: the higher rating sets the level, and the
        # disagreement is reported under either naming.
        for (p, q) in (("u1", "u2"), ("u2", "u1")), written in (:single_phase, :n_winding)
            unit(pair, v) = written === :single_phase ? _wv_unit("s", pair, ll, "l", ("a", "n"), v) :
                _WV_D("windings" => Any[_wv_winding("s", pair, ll), _wv_winding("l", ("a", "n"), v)])
            net = _wv_net(_WV_D(String(written) => _WV_D(p => unit(("a", "b"), 400), q => unit(("b", "c"), 230))))
            levels, findings = _wv_levels(net)
            @test levels["bus_voltage_map"]["l"] ≈ 400 rtol=RTOL_IDENTITY
            @test _wv_bases(net).v_base["l"] ≈ 400 rtol=RTOL_IDENTITY
            @test "E.VOLT.LEVEL_MISMATCH" in _wv_codes(findings)
        end
        # Beside the two legs of a service, the unit across them is undecided and
        # does not set the level, whatever its name.
        for id in ("u0", "u9")
            unit(pair, v) = _WV_D("windings" => Any[_wv_winding("s", ("a", "n"), ln), _wv_winding("l", pair, v)])
            net = _wv_net(_WV_D("n_winding" => _WV_D("u1" => unit(("a", "n"), 120), "u2" => unit(("n", "b"), 120), id => unit(("a", "b"), 240))))
            @test first(_wv_levels(net))["bus_voltage_map"]["l"] ≈ 120 rtol=RTOL_IDENTITY
        end
        # Nor does a unit without nominal voltages beside one that has them.
        for (rated, bare) in (("u1", "u2"), ("u2", "u1"))
            net = _wv_net(_WV_D("single_phase" => _WV_D(rated => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n"), 230),
                bare => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n"), 230))))
            delete!(net["transformer"]["single_phase"][bare], "v_nom_from")
            @test first(_wv_levels(net))["bus_voltage_map"]["l"] ≈ 230 rtol=RTOL_IDENTITY
        end
        # A neutral bond to the primary does not hide the earthed end of a coil.
        for bonded in (false, true)
            net = _wv_nw(_wv_winding("s", ("a", "n"), ln), _wv_winding("l", ("a", "b"), 480);
                extra=_WV_D("l" => _wv_bus("a", "b", "n")))
            net["shunt"] = _WV_D("x" => _WV_D("bus" => "l", "terminal_map" => ["b"], "G_1_1" => 1e3))
            bonded && (net["line"] = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "l",
                "terminal_map_from" => ["n"], "terminal_map_to" => ["n"])))
            @test BMOPFTools._assign_nominal_voltages(net)["l"] ≈ 480 rtol=RTOL_IDENTITY
        end
        # Two sources on one bus: the higher setpoint, whichever id it has.
        for ids in (("p", "q"), ("q", "p"))
            net = _wv_two("single_phase", ("a", "n"), ln, ("a", "n"), 230)
            source = net["voltage_source"]["vs"]
            net["voltage_source"] = _WV_D(ids[1] => source,
                ids[2] => merge(source, _WV_D("v_magnitude" => fill(2ln, 3))))
            @test first(_wv_levels(net))["bus_voltage_map"]["s"] == 2ln
        end
    end
end

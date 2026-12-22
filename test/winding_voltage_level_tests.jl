# Nominal voltage levels through windings connected between phases (issue
# #900). Expected levels are worked out by hand from the nameplates, as in
# winding_voltage_base_tests.jl, whose case builders this file uses. No solver.

_wv_levels(net) = (findings = Finding[]; (voltage_level_analysis(net, findings), findings))
_wv_codes(findings) = [f.code for f in findings]
const _WV_LEVEL_CODES = ("E.VOLT.LEVEL_MISMATCH", "W.VOLT.XFMR_RATIO", "W.VOLT.WINDING_BASIS")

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
            @test isempty(levels["assumed_windings"])
            @test !any(in(_WV_LEVEL_CODES), _wv_codes(findings))
            @test BMOPFTools._assign_nominal_voltages(net) == levels["bus_voltage_map"]
        end
        # Limits inferred from the level: 230 V plus the 10 % of EN 50160.
        net, _ = augment_case(last(written[3]))
        @test all(isapprox.(net["bus"]["l"]["vpn_max"], 253; rtol=RTOL_IDENTITY))
    end

    @testset "a closed high-leg delta raises nothing, whoever states it" begin
        # 120 V legs from the center tap; every side of the triangle is 240 V.
        power = (("p1", ("b", "c")), ("p2", ("c", "a")))
        lighting = "center_tap" => _WV_D("t" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "n", "b"), 120))
        halves = "t" => _WV_D("windings" => Any[_wv_winding("s", ("a", "b"), ll),
            _wv_winding("l", ("a", "n"), 120), _wv_winding("l", ("n", "b"), 120)])
        single = "single_phase" => _WV_D(id => _wv_unit("s", pair, ll, "l", pair, 240) for (id, pair) in power)
        coils = [id => _WV_D("windings" => Any[_wv_winding("s", pair, ll), _wv_winding("l", pair, 240)])
                 for (id, pair) in power]
        for bank in (_WV_D(lighting, single), _WV_D("n_winding" => _WV_D(halves), single),
                     _WV_D(lighting, "n_winding" => _WV_D(coils...)), _WV_D("n_winding" => _WV_D(halves, coils...)))
            levels, findings = _wv_levels(_wv_net(bank))
            @test levels["bus_voltage_map"]["l"] ≈ 120 rtol=RTOL_IDENTITY
            @test !any(in(_WV_LEVEL_CODES), _wv_codes(findings))
        end
    end

    @testset "levels and per-unit bases follow one rule" begin
        for net in (_wv_two("delta_wye", abc, ll, abcn, 400), _wv_two("wye_delta", abcn, ll, abc, 400),
                    _wv_nw(_wv_winding("s", abc, ll, "DELTA"), _wv_winding("l", abcn, 400/sqrt(3))),
                    _wv_nw(_wv_winding("s", abcn, ln), _wv_winding("l", abc, 400, "DELTA")),
                    _wv_two("single_phase", ("a", "b"), 240, ("a", "n"), 48;
                        v_source=120, degrees=(0, 180), source_terminals=("a", "b")))
            levels, findings = _wv_levels(net)
            bases = _wv_bases(net).v_base
            for bus in ("s", "l")
                @test levels["bus_voltage_map"][bus] ≈ bases[bus] rtol=RTOL_IDENTITY
            end
            @test !any(in(_WV_LEVEL_CODES), _wv_codes(findings))
        end
    end

    @testset "an undetermined winding is reported, not guessed in silence" begin
        lone = _wv_two("single_phase", ("a", "b"), ll, ("a", "b"), 400)
        levels, findings = _wv_levels(lone)
        @test levels["bus_voltage_map"]["l"] ≈ 400/sqrt(3) rtol=RTOL_IDENTITY
        finding = only(f for f in findings if f.code == "W.VOLT.WINDING_BASIS")
        @test finding.severity == BMOPFTools.WARNING && finding.component_id == "t"
        @test finding.detail["levels_resting_on_assumption"] == ["l"]
        winding = only(finding.detail["windings"])
        @test (winding["winding"], winding["bus"], winding["reason"]) == (2, "l", "phase_pair_unknown_angle")
        @test levels["assumed_windings"] == [finding.detail]
        @test JSON3.read(JSON3.write(finding.detail), Dict{String,Any})["levels_resting_on_assumption"] == ["l"]

        # Beside a determined unit the assumption does not set the level (230 V from
        # the center tap). It is compared with it: 398/√3 = 229.8 V agrees, 500/√3 =
        # 288.7 V does not, and the Findings say that the reading is assumed.
        beside(v) = _wv_net(_WV_D(
            "center_tap" => _WV_D("z" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "n", "b"), 230)),
            "n_winding" => _WV_D("a" => _WV_D("windings" => Any[
                _wv_winding("s", ("b", "c"), ll), _wv_winding("l", ("b", "c"), v)]))))
        for (v, codes) in (398 => Set(["W.VOLT.WINDING_BASIS"]), 500 => Set(_WV_LEVEL_CODES))
            levels, findings = _wv_levels(beside(v))
            @test levels["bus_voltage_map"]["l"] ≈ 230 rtol=RTOL_IDENTITY
            @test Set(c for c in _wv_codes(findings) if c in _WV_LEVEL_CODES) == codes
            @test all(f -> f.detail["winding_basis_assumed"], (f for f in findings
                      if f.code in ("E.VOLT.LEVEL_MISMATCH", "W.VOLT.XFMR_RATIO")))
            @test isempty(only(levels["assumed_windings"])["levels_resting_on_assumption"])
        end

        # A line drawn across an undetermined unit is still the thing at fault,
        # directly or two buses away, and does not raise the LV level to 6351 V.
        across = _wv_two("single_phase", ("a", "b"), ll, ("a", "b"), 400;
            extra=_WV_D("k" => _wv_bus("a", "b", "c", "n")))
        wire(f, t, term) = _WV_D("bus_from" => f, "bus_to" => t, "length" => 1.0,
            "terminal_map_from" => [term], "terminal_map_to" => [term])
        for lines in (_WV_D("x" => wire("s", "l", "c")), _WV_D("x" => wire("s", "k", "c"), "y" => wire("k", "l", "c")))
            across["line"] = lines
            levels, findings = _wv_levels(across)
            @test levels["bus_voltage_map"]["l"] ≈ 400/sqrt(3) rtol=RTOL_IDENTITY
            @test "E.VOLT.LINE_CROSSING" in _wv_codes(findings)
        end

        # Units that share an assumption all name the level resting on it.
        bank = _wv_net(_WV_D("single_phase" => _WV_D(
            "u1" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "b"), 400),
            "u2" => _wv_unit("s", ("b", "n"), ln, "l", ("b", "c"), 400))))
        _, findings = _wv_levels(bank)
        @test [f.detail["levels_resting_on_assumption"] for f in findings
               if f.code == "W.VOLT.WINDING_BASIS"] == [["l"], ["l"]]
        # Which of two undetermined units sets a level does not depend on names:
        # an open delta behind an open high-leg bank, 1:2 from its 240 V sides.
        # The a-b unit is undetermined on one side only.
        for (p, q) in (("p", "q"), ("q", "p"), ("x9", "x10"), ("x10", "x9"))
            net = _wv_net(_WV_D(
                "center_tap" => _WV_D("t" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "n", "b"), 120)),
                "single_phase" => _WV_D("w" => _wv_unit("s", ("b", "c"), ll, "l", ("b", "c"), 240),
                    p => _wv_unit("l", ("a", "b"), 240, "m", ("a", "b"), 480),
                    q => _wv_unit("l", ("b", "c"), 240, "m", ("b", "c"), 480)));
                extra=_WV_D("m" => _wv_bus("a", "b", "c")))
            levels, _ = _wv_levels(net)
            @test levels["bus_voltage_map"]["m"] ≈ 480/sqrt(3) rtol=RTOL_IDENTITY
            @test _wv_bases(net).v_base["m"] ≈ 480/sqrt(3) rtol=RTOL_IDENTITY
        end

        # An undetermined first winding does not enter the level of the third.
        three = _wv_nw(_wv_winding("q", ("a", "b"), 240), _wv_winding("s", ("a", "b"), ll),
            _wv_winding("l", ("a", "n"), 230); extra=_WV_D("q" => _wv_bus("a", "b")))
        levels, findings = _wv_levels(three)
        @test levels["bus_voltage_map"]["l"] ≈ 230 rtol=RTOL_IDENTITY
        @test only(f for f in findings if f.code == "W.VOLT.WINDING_BASIS").detail["levels_resting_on_assumption"] == ["q"]

        # A terminal without a role.
        unresolved = _wv_two("single_phase", ("a", "b"), ll, ("a", "x"), 230; extra=_WV_D("l" => _wv_bus("a", "x")))
        levels, _ = _wv_levels(unresolved)
        @test only(only(levels["assumed_windings"])["windings"])["reason"] == "unresolved_roles"
        # No source, no level, nothing resting on the assumption: no Finding.
        delete!(lone, "voltage_source")
        @test !("W.VOLT.WINDING_BASIS" in _wv_codes(last(_wv_levels(lone))))
    end

    @testset "the ratio check covers n_winding units" begin
        # Two units in parallel onto one bus: 400/√3 V and, 15 % above, 460/√3 V.
        unit(v) = _WV_D("windings" => Any[_wv_winding("s", abc, ll, "DELTA"), _wv_winding("l", abcn, v / sqrt(3))])
        net = _wv_net(_WV_D("n_winding" => _WV_D("one" => unit(400), "two" => unit(460))))
        _, findings = _wv_levels(net)
        ratio = only(f for f in findings if f.code == "W.VOLT.XFMR_RATIO")
        @test ratio.detail["winding"] == 2
        @test !haskey(ratio.detail, "winding_basis_assumed")
        @test "E.VOLT.LEVEL_MISMATCH" in _wv_codes(findings)
        net["transformer"]["n_winding"]["two"] = unit(400)
        @test !any(in(_WV_LEVEL_CODES), _wv_codes(last(_wv_levels(net))))
    end
end

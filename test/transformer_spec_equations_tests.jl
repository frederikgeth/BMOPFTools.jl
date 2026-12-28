using Test, BMOPFTools, JuMP, Ipopt, JSON3

# Checks the current-voltage equations stated on the staged transformer pages
# (docs/src/spec/transformers/*.md) against solved power-flow points. Each case
# solves a small network with the engine, then evaluates the page's equations
# on the reported bus voltages and transformer currents. Leakage, excitation and
# tap are varied, including the lossless limits the pages catalog.

const _SPEC_FIXTURES = joinpath(@__DIR__, "data", "transformer_interoperability")
const _SPEC_TOL = SOLVER_TIGHT
"""
Relative KCL residual allowed when a solved power-flow point is pushed through
`ybus_passive`: the solve stops at `SOLVER_TIGHT` (1e-11 constraint violation
in SI), and the residual is measured against load currents of tens of amperes,
so 1e-7 leaves room for the solver's error while catching a missing or wrong
stamp, which shifts the residual to the size of the load current.
"""
const BANK_KCL_RTOL = 1e-7

_spec_case(kind) = JSON3.read(read(joinpath(_SPEC_FIXTURES, kind * ".json"), String),
                              Dict{String,Any})
_spec_v(r, b, t) = complex(r["bus"][b][t]["vr"], r["bus"][b][t]["vi"])
_spec_i(r, tid, side, k) = (c = r["transformer"][tid][side][string(k)];
                            complex(c["cr"], c["ci"]))
# Current from the bus into the load at terminal `t` of load `id`.
_spec_iload(r, id, t) = (c = r["load"][id][t]; complex(c["crd"], c["cid"]))

function _spec_solve(net)
    r = solve_pf(net; per_unit=false, solver_options=_SPEC_TOL)
    @test r["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    r
end

# Leakage placements: T, Γ, reverse Γ, ideal.
const _SPEC_Z = ((0.1 + 0.08im, 0.025 + 0.02im), (0.1 + 0.08im, 0.0im),
                 (0.0im, 0.025 + 0.02im), (0.0im, 0.0im))

function _spec_set_leakage!(x, zfr, zto)
    delete!(x, "r_series"); delete!(x, "x_series")
    x["r_series_from"] = real(zfr); x["x_series_from"] = imag(zfr)
    x["r_series_to"] = real(zto); x["x_series_to"] = imag(zto)
end

@testset "Staged transformer spec: current-voltage equations" begin
    @testset "single_phase (single_phase.md §4)" begin
        for (zfr, zto) in _SPEC_Z, y0 in (0.0im, 2e-3 - 3e-3im), tau in (1.0, 1.06)
            net = _spec_case("single_phase"); x = net["transformer"]["single_phase"]["tx"]
            _spec_set_leakage!(x, zfr, zto)
            x["tap"] = tau; x["g_no_load"] = real(y0); x["b_no_load"] = imag(y0)
            r = _spec_solve(net)
            N0 = x["v_nom_from"] / x["v_nom_to"]; N = N0 * tau
            Vfr = _spec_v(r, "f", "p") - _spec_v(r, "f", "n")
            Vto = _spec_v(r, "t", "p") - _spec_v(r, "t", "n")
            Jfr = _spec_i(r, "tx", "fr", 1); Jto = _spec_i(r, "tx", "to", 1)
            scale = abs(Vfr)
            # ampere-turn balance and both eliminated voltage forms
            @test abs(N * Jfr + Jto) < 1e-8 * abs(Jto) + 1e-9
            @test abs(Vfr - N * Vto - (tau^2 * zfr + N^2 * zto) * Jfr) < 1e-8 * scale
            @test abs(Vfr - N * Vto + N * (zto + zfr / N0^2) * Jto) < 1e-8 * scale
            # The no-load shunt is on the to-side TERMINALS, outside Z^to: KCL at
            # the load terminal sees J^to + Y0·V^to.
            Iload = _spec_iload(r, "l1", "p")
            @test abs((Jto + y0 * Vto) + Iload) < 1e-7 * abs(Iload)
            if zfr == 0 && zto == 0
                @test abs(Vfr - N * Vto) < 1e-8 * scale
            end
        end
    end

    @testset "center_tap (center_tap.md §4)" begin
        for (z1, z2) in _SPEC_Z, y0 in (0.0im, 2e-3 - 3e-3im), tau in (1.0, 1.06)
            net = _spec_case("center_tap"); x = net["transformer"]["center_tap"]["tx"]
            _spec_set_leakage!(x, z1, z2)
            x["tap"] = tau; x["g_no_load"] = real(y0); x["b_no_load"] = imag(y0)
            r = _spec_solve(net)
            N = x["v_nom_from"] / x["v_nom_to"] * tau
            Uhv = _spec_v(r, "f", "p") - _spec_v(r, "f", "n")
            u1 = _spec_v(r, "t", "x1") - _spec_v(r, "t", "n")
            u2 = _spec_v(r, "t", "n") - _spec_v(r, "t", "x2")      # dotted at the center tap
            Is = _spec_i(r, "tx", "fr", 1)
            I1 = _spec_i(r, "tx", "to", 1); In = _spec_i(r, "tx", "to", 2)
            I2 = _spec_i(r, "tx", "to", 3)
            J1 = I1 - y0 * u1                                      # leg-1 series current
            scale = abs(Uhv)
            @test abs(Uhv - N * u1 - (tau^2 * z1 * Is - N * z2 * J1)) < 1e-8 * scale
            @test abs(Uhv - N * u2 - (tau^2 * z1 * Is + N * z2 * I2)) < 1e-8 * scale
            @test abs(N * Is + J1 - I2) < 1e-8 * abs(I2)
            @test abs(In + I1 + I2) < 1e-8 * abs(I2)
            @test _spec_i(r, "tx", "fr", 2) ≈ -Is
            # leg voltages add across the full secondary
            @test _spec_v(r, "t", "x1") - _spec_v(r, "t", "x2") ≈ u1 + u2
            # coupling: the legs differ only through the LV arms
            @test abs(N * (u1 - u2) - N * z2 * (J1 + I2)) < 1e-8 * scale
            if z2 == 0
                @test abs(u1 - u2) < 1e-8 * scale
            end
        end
    end

    @testset "$kind ($kind.md §4)" for kind in ("wye_delta", "delta_wye")
        yd = kind == "wye_delta"
        for (zw, zd) in _SPEC_Z, y0 in (0.0im, 6e-3 - 9e-3im), tau in (1.0, 1.06)
            net = _spec_case(kind); x = net["transformer"][kind]["tx"]
            delete!(x, "r_series"); delete!(x, "x_series")
            (zf, zt) = yd ? (zw, zd) : (zd, zw)
            _spec_set_leakage!(x, zf, zt)
            x["tap"] = tau; x["g_no_load"] = real(y0); x["b_no_load"] = imag(y0)
            if yd && zw == 0 && zd == 0
                # edge_cases.md §3: an ideal grounded-wye/delta unit directly on a
                # voltage source leaves the circulating zero-sequence current
                # undetermined. The fixture's source sits on the grounded wye.
                err = try
                    solve_pf(net; per_unit=false, solver_options=_SPEC_TOL); nothing
                catch e
                    e
                end
                @test err isa ArgumentError && occursin("E.INT.IDEAL_LOOP", sprint(showerror, err))
                continue
            end
            r = _spec_solve(net)
            N0 = x["v_nom_from"] / x["v_nom_to"]
            neff0 = yd ? sqrt(3) / N0 : sqrt(3) * N0
            neff = yd ? neff0 / tau : neff0 * tau
            wbus, dbus = yd ? ("f", "t") : ("t", "f")
            wside, dside = yd ? ("fr", "to") : ("to", "fr")
            ph = ["a", "b", "c"]
            nxt(k) = mod1(k + 1, 3); prv(k) = mod1(k - 1, 3)
            Vw = [_spec_v(r, wbus, ph[k]) - _spec_v(r, wbus, "n") for k in 1:3]
            Jw = [_spec_i(r, "tx", wside, k) for k in 1:3]
            Idel = [_spec_i(r, "tx", dside, k) for k in 1:3]
            # Z^eff on the wye coil current, tapped winding scaled by tau^2
            Zeff = yd ? neff * tau^2 * zw + 3zd / neff :
                        neff * zw + 3tau^2 * zd / neff
            Zeff_alt = yd ? (neff0^2 * zw + 3zd) / neff : neff * (zw + 3zd / neff0^2)
            @test Zeff ≈ Zeff_alt
            scale = maximum(abs, Vw) * neff
            for k in 1:3
                kp = yd ? nxt(k) : prv(k)          # voltage-row partner
                kc = yd ? prv(k) : nxt(k)          # current-row partner
                Vd = _spec_v(r, dbus, ph[k]) - _spec_v(r, dbus, ph[kp])
                @test abs(Vd - (neff * Vw[k] - Zeff * Jw[k])) < 1e-8 * scale
                @test abs(Idel[k] + (Jw[k] - Jw[kc]) / neff) < 1e-8 * maximum(abs, Jw)
            end
            @test abs(sum(Idel)) < 1e-8 * maximum(abs, Jw)
            # No-load shunt rows: Y0/3 across each to-side coil, outside the
            # reported currents. KCL at the to-bus phase terminals closes with it.
            if yd
                Vdc = [_spec_v(r, "t", ph[k]) - _spec_v(r, "t", ph[nxt(k)]) for k in 1:3]
                # Loads l1 (a-b), l2 (b-c), l3 (c-a) report the current at their
                # first terminal; it returns at the second.
                Il = [_spec_iload(r, "l$k", ph[k]) for k in 1:3]
                for k in 1:2      # terminal c is the earthed reference of the fixture
                    Iterm = Idel[k] + y0 / 3 * (Vdc[k] - Vdc[prv(k)])
                    Iload = Il[k] - Il[prv(k)]
                    @test abs(Iterm + Iload) < 1e-7 * abs(Iload)
                end
            else
                for k in 1:3
                    Iload = _spec_iload(r, "l$k", ph[k])
                    @test abs(Jw[k] + y0 / 3 * Vw[k] + Iload) < 1e-7 * abs(Iload)
                end
            end
            @test _spec_i(r, "tx", wside, 4) ≈ -sum(Jw) atol=1e-8 * maximum(abs, Jw)
            if !yd && zw == 0 && zd == 0
                # 30° shift: positive sequence makes the wye (to) side lag.
                # The fixture's source is a balanced positive-sequence set.
                lag = angle(_spec_v(r, "t", "a") - _spec_v(r, "t", "n")) -
                      angle(_spec_v(r, "f", "a"))
                @test mod(lag + pi, 2pi) - pi ≈ -pi / 6 atol=1e-8
            end
        end
    end

    @testset "n_winding (n_winding.md §4)" begin
        # Three wye windings built on the single-phase fixture: HV, LV, LV2.
        for (xsc, r_w) in (((0.3, 0.5, 0.4), (0.02, 0.01, 0.015)),
                           ((0.0, 0.0, 0.0), (0.02, 0.01, 0.015)),
                           ((0.3, 0.3, 0.0), (0.02, 0.01, 0.015)),
                           # fully ideal wye unit: well posed, must still solve
                           ((0.0, 0.0, 0.0), (0.0, 0.0, 0.0)))
            # native n_winding uses a/b/c phase labels: relabel phase "p" as "a"
            raw = replace(read(joinpath(_SPEC_FIXTURES, "single_phase.json"), String),
                          "\"p\"" => "\"a\"")
            net = JSON3.read(raw, Dict{String,Any})
            delete!(net["transformer"], "single_phase")
            net["bus"]["t2"] = deepcopy(net["bus"]["t"])
            net["load"]["l2"] = Dict{String,Any}("bus" => "t2", "terminal_map" => ["a", "n"],
                "configuration" => "SINGLE_PHASE", "model" => "constant_power",
                "p_nom" => [400.0], "q_nom" => [120.0])
            ws = [Dict{String,Any}("bus" => b, "terminal_map" => ["a", "n"], "v_nom" => v,
                    "configuration" => "WYE", "r_winding" => rw)
                  for (b, v, rw) in zip(("f", "t", "t2"), (240.0, 120.0, 60.0), r_w)]
            net["transformer"]["n_winding"] = Dict{String,Any}("tx" => Dict{String,Any}(
                "windings" => ws, "s_rating" => 10000.0,
                "x_sc" => Dict{String,Any}("1_2" => xsc[1], "1_3" => xsc[2], "2_3" => xsc[3])))
            r = _spec_solve(net)
            Nk = [1.0, 0.5, 0.25]
            V = [_spec_v(r, b, "a") - _spec_v(r, b, "n") for b in ("f", "t", "t2")]
            J = [(c = r["transformer"]["tx"]["w$k"]["1"]; complex(c["cr"], c["ci"])) for k in 1:3]
            Vr = V ./ Nk; Ir = Nk .* J
            Zp(a, b) = r_w[a] / Nk[a]^2 + r_w[b] / Nk[b]^2 +
                       im * Dict((1, 2) => xsc[1], (1, 3) => xsc[2], (2, 3) => xsc[3])[(a, b)]
            ZB = ComplexF64[Zp(1, 2) 0.5(Zp(1, 2) + Zp(1, 3) - Zp(2, 3));
                            0.5(Zp(1, 2) + Zp(1, 3) - Zp(2, 3)) Zp(1, 3)]
            @test abs(sum(Ir)) < 1e-8 * maximum(abs, Ir)
            for i in 1:2
                @test abs(Vr[1] - Vr[i + 1] + sum(ZB[i, j] * Ir[j + 1] for j in 1:2)) <
                      1e-8 * abs(Vr[1])
            end
        end
    end

    @testset "single_phase_autotransformer (single_phase_autotransformer.md §4)" begin
        for (zfr, zto) in _SPEC_Z, rt in ("A", "B"), a in (0.95, 1.05)
            net = _spec_case("single_phase")
            x = pop!(net["transformer"], "single_phase")["tx"]
            for k in ("v_nom_from", "v_nom_to", "tap"); delete!(x, k); end
            _spec_set_leakage!(x, zfr, zto)
            x["tap_ratio"] = a; x["regulator_type"] = rt
            x["g_no_load"] = 2e-3; x["b_no_load"] = -3e-3
            net["transformer"]["single_phase_autotransformer"] = Dict{String,Any}("tx" => x)
            # The bond grounds the regulated side through the shared bushing.
            net["bus"]["t"]["perfectly_grounded_terminals"] = String[]
            r = _spec_solve(net)
            ne = rt == "B" ? 1 / a : a
            Vfr = _spec_v(r, "f", "p") - _spec_v(r, "f", "n")
            Vto = _spec_v(r, "t", "p") - _spec_v(r, "t", "n")
            Jfr = _spec_i(r, "tx", "fr", 1); Jto = _spec_i(r, "tx", "to", 1)
            @test abs(ne * Jfr + Jto) < 1e-8 * abs(Jto)
            # The source-referred series impedance does not depend on the tap.
            @test abs(Vfr - ne * Vto - (zfr + zto) * Jfr) < 1e-8 * abs(Vfr)
            @test abs(_spec_v(r, "f", "n") - _spec_v(r, "t", "n")) < 1e-8 * abs(Vfr)
            if zfr == 0 && zto == 0 && rt == "B"
                @test Vto ≈ a * Vfr rtol=1e-8
            end
        end
    end

    @testset "ungrounded wye of wye_delta (wye_delta.md, lossless limit)" begin
        # Fed from the delta side, so the wye bus is not a source bus (the engine
        # holds a source bus's neutral at zero). Phase-to-phase loads leave the
        # wye neutral with no connection but the transformer.
        for (zw, zd) in _SPEC_Z
            net = _spec_case("wye_delta"); x = net["transformer"]["wye_delta"]["tx"]
            _spec_set_leakage!(x, zw, zd); x["tap"] = 1.0
            net["bus"]["f"]["perfectly_grounded_terminals"] = ["c"]
            net["bus"]["t"]["perfectly_grounded_terminals"] = String[]
            src = net["voltage_source"]["s"]
            src["bus"] = "t"; src["terminal_map"] = ["a", "b", "c"]
            src["v_magnitude"] = fill(200 / sqrt(3), 3); src["v_angle"] = src["v_angle"][1:3]
            for l in values(net["load"]); l["bus"] = "f"; end
            r = _spec_solve(net)       # also the ideal unit is well posed here
            U = [_spec_v(r, "f", t) for t in ("a", "b", "c")]
            # The delta holds the neutral at the centroid of the phase voltages.
            @test abs(_spec_v(r, "f", "n") - sum(U) / 3) < 1e-7 * abs(U[1] - U[2])
            @test abs(_spec_i(r, "tx", "fr", 4)) < 1e-7 * abs(_spec_i(r, "tx", "fr", 1))
            if zw == 0 && zd == 0
                # 30 degree shift: the delta (to) side lags for positive sequence.
                lag = angle(_spec_v(r, "t", "a")) - angle(U[1] - _spec_v(r, "f", "n"))
                @test mod(lag + pi, 2pi) - pi ≈ -pi / 6 atol=1e-7
            end
        end
    end

    @testset "center_tap neutral grounding (center_tap.md §4)" begin
        net = _spec_case("center_tap"); x = net["transformer"]["center_tap"]["tx"]
        # Earth leg 2 at the bus, so the internal grounding branch at the center
        # tap is a second earth path and carries current.
        net["bus"]["t"]["perfectly_grounded_terminals"] = ["x2"]
        x["r_neutral_to"] = 40.0; x["x_neutral_to"] = 30.0
        r = _spec_solve(net)
        yn = 1 / (40.0 + 30.0im)
        I1 = _spec_i(r, "tx", "to", 1); In = _spec_i(r, "tx", "to", 2)
        I2 = _spec_i(r, "tx", "to", 3)
        Un = _spec_v(r, "t", "n")
        # I_n is the coil-and-excitation current; the grounding current is extra.
        @test abs(In + I1 + I2) < 1e-8 * abs(I2)
        # Each load reports the current at its phase terminal; it returns at n.
        Iload_n = -(_spec_iload(r, "l1", "x1") + _spec_iload(r, "l2", "x2"))
        @test abs(In + yn * Un + Iload_n) < 1e-7 * abs(Iload_n)
        @test abs(yn * Un) > 1.0    # the grounding branch carries current
    end

    @testset "n_winding delta-delta (compositions.md §2, edge_cases.md §3)" begin
        function dd_net(x12, y0)
            net = _spec_case("delta_wye"); x = pop!(net["transformer"], "delta_wye")["tx"]
            ws = [Dict{String,Any}("bus" => b, "terminal_map" => ["a", "b", "c"], "v_nom" => v,
                    "configuration" => "DELTA", "delta_roll" => 1)
                  for (b, v) in (("f", 400.0), ("t", 200.0))]
            net["transformer"]["n_winding"] = Dict{String,Any}("tx" => Dict{String,Any}(
                "windings" => ws, "s_rating" => x["s_rating"],
                "x_sc" => Dict{String,Any}("1_2" => x12),
                "g_no_load" => real(y0), "b_no_load" => imag(y0)))
            net
        end
        ph = ["a", "b", "c"]; nxt(k) = mod1(k + 1, 3); prv(k) = mod1(k - 1, 3)
        for y0 in (0.0im, 2e-4 - 3e-4im)
            r = _spec_solve(dd_net(0.5, y0))
            N2 = 0.5
            J = [(c = r["transformer"]["tx"]["w$k"][string(l)]; complex(c["cr"], c["ci"]))
                 for k in 1:2, l in 1:3]
            V(b, l) = _spec_v(r, b, ph[l]) - _spec_v(r, b, ph[nxt(l)])
            for l in 1:3
                @test abs(J[1, l] + N2 * J[2, l]) < 1e-8 * maximum(abs, J)
                @test abs(V("f", l) - V("t", l) / N2 - 0.5im * J[1, l]) < 1e-8 * abs(V("f", l))
            end
            # With leakage no current circulates in the deltas.
            @test abs(sum(J[1, :])) < 1e-8 * maximum(abs, J)
            # No-load shunt: per coil of winding 2, across the coil terminals.
            Iterm = J[2, 1] - J[2, prv(1)] + y0 * (V("t", 1) - V("t", prv(1)))
            @test abs(Iterm + _spec_iload(r, "l1", "a")) < 1e-7 * abs(Iterm)
        end
        # Ideal delta-delta: the three rows are dependent and the circulating
        # current is undetermined, so the model is rejected.
        err = try
            solve_pf(dd_net(0.0, 0.0im); per_unit=false, solver_options=_SPEC_TOL); nothing
        catch e
            e
        end
        @test err isa ArgumentError && occursin("E.INT.IDEAL_LOOP", sprint(showerror, err))
    end

    @testset "open wye-open delta from two single_phase units (compositions.md §3)" begin
        for (zfr, zto) in _SPEC_Z
            net = _spec_case("wye_delta"); delete!(net["transformer"], "wye_delta")
            vln = net["voltage_source"]["s"]["v_magnitude"][1]
            units = Dict{String,Any}()
            for (id, pfr, pto) in (("u1", "a", ["a", "b"]), ("u2", "b", ["b", "c"]))
                u = Dict{String,Any}("bus_from" => "f", "bus_to" => "t",
                    "terminal_map_from" => [pfr, "n"], "terminal_map_to" => pto,
                    "v_nom_from" => vln, "v_nom_to" => 200.0, "s_rating" => 10000.0)
                _spec_set_leakage!(u, zfr, zto); units[id] = u
            end
            net["transformer"]["single_phase"] = units
            r = _spec_solve(net)
            N = vln / 200.0
            for (id, pfr, pto) in (("u1", "a", ("a", "b")), ("u2", "b", ("b", "c")))
                Vfr = _spec_v(r, "f", pfr) - _spec_v(r, "f", "n")
                Vto = _spec_v(r, "t", pto[1]) - _spec_v(r, "t", pto[2])
                Jfr = _spec_i(r, id, "fr", 1); Jto = _spec_i(r, id, "to", 1)
                @test abs(N * Jfr + Jto) < 1e-8 * abs(Jto)
                @test abs(Vfr - N * Vto - (zfr + N^2 * zto) * Jfr) < 1e-8 * abs(Vfr)
            end
            # Two coils deliver a three-phase set: the third phase-to-phase
            # voltage has no coil and is exactly balanced only for ideal units.
            Vca = _spec_v(r, "t", "c") - _spec_v(r, "t", "a")
            @test isapprox(abs(Vca), 200.0; rtol=0.05)
            zfr == 0 && zto == 0 && @test abs(Vca) ≈ 200.0 rtol=1e-8
            # The supply neutral is loaded even though the load is on the phases.
            J1 = _spec_i(r, "u1", "fr", 1); J2 = _spec_i(r, "u2", "fr", 1)
            @test abs(J1 + J2) > 0.1 * abs(J1)
        end
    end

    @testset "open_delta_regulator (open_delta_regulator.md §4)" begin
        pairs = Dict("ABBC" => ((1, 2), (2, 3), 2), "BCAC" => ((2, 3), (1, 3), 3),
                     "CABA" => ((3, 1), (2, 1), 1))
        for (zfr, zto) in ((0.3 + 0.6im, 0.1 + 0.2im), (0.0im, 0.0im)), rt in ("A", "B"),
                conn in ("ABBC", "BCAC", "CABA"), y0 in (0.0im, 2e-5 - 3e-5im)
            a = [1.05, 0.975]
            net = Dict{String,Any}(
                "bus" => Dict{String,Any}(b => Dict{String,Any}(
                    "terminal_names" => ["1", "2", "3", "n"],
                    "perfectly_grounded_terminals" => ["n"]) for b in ("src", "reg")),
                "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
                    "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(2400.0, 3),
                    "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
                "load" => Dict{String,Any}("l$k" => Dict{String,Any}("bus" => "reg",
                    "terminal_map" => [string(k), "n"], "configuration" => "SINGLE_PHASE",
                    "model" => "constant_power", "p_nom" => [20e3 * k], "q_nom" => [5e3 * k])
                    for k in 1:3),
                "transformer" => Dict{String,Any}("open_delta_regulator" => Dict{String,Any}(
                    "od" => Dict{String,Any}("bus_from" => "src", "bus_to" => "reg",
                        "terminal_map_from" => ["1", "2", "3", "n"],
                        "terminal_map_to" => ["1", "2", "3", "n"], "connection" => conn,
                        "tap_ratio" => a, "regulator_type" => rt, "s_rating" => 500e3,
                        "r_series_from" => real(zfr), "x_series_from" => imag(zfr),
                        "r_series_to" => real(zto), "x_series_to" => imag(zto),
                        "g_no_load" => real(y0), "b_no_load" => imag(y0)))))
            r = _spec_solve(net)
            (pq1, pq2, s) = pairs[conn]
            for (m, (p, q)) in enumerate((pq1, pq2))
                ne = rt == "B" ? 1 / a[m] : a[m]
                Vfr = _spec_v(r, "src", string(p)) - _spec_v(r, "src", string(q))
                Vto = _spec_v(r, "reg", string(p)) - _spec_v(r, "reg", string(q))
                Jfr = _spec_i(r, "od", "fr", m); Jto = _spec_i(r, "od", "to", m)
                @test abs(ne * Jfr + Jto) < 1e-8 * abs(Jto)
                # The source-referred series impedance does not depend on the tap.
                @test abs(Vfr - ne * Vto - (zfr + zto) * Jfr) < 1e-8 * abs(Vfr)
            end
            # Straight-through phase; the neutral is not part of the bank.
            @test abs(_spec_v(r, "src", string(s)) - _spec_v(r, "reg", string(s))) < 1e-5
        end
    end

    @testset "center_tap singular star (center_tap.md, lossless limit)" begin
        # Passive, lossless data on the realizability boundary: a negative HV arm
        # that cancels the two LV arms in parallel, Z1/N0² + Z2/2 = 0. The star's
        # arm admittances sum to zero, so no admittance exists; the
        # current-voltage equations stay finite.
        for tau in (1.0, 1.06)
            net = _spec_case("center_tap"); x = net["transformer"]["center_tap"]["tx"]
            N0 = x["v_nom_from"] / x["v_nom_to"]; z1 = -2.0im; z2 = 1.0im
            @test z1 / N0^2 + z2 / 2 == 0
            _spec_set_leakage!(x, z1, z2); x["tap"] = tau
            net = parse_bmopf(JSON3.write(net); from_string=true)
            @test BMOPFTools.schema_check(net, Finding[])["jsonschema_valid"]
            findings = Finding[]
            BMOPFTools.domain_rules_check(net, findings)
            @test all(f -> !(f.code in ("W.DOM.XFMR_X_NONINDUCTIVE", "W.DOM.XFMR_X_NOT_PSD")), findings)
            @test_throws ArgumentError transformer_yprim(x, "center_tap")
            bordered = ybus_augmented(net)
            @test length(bordered.couplings) == 2
            @test all(isfinite, bordered.K)
            @test Matrix(bordered.K[end-1:end, end-1:end]) ≈ -[0.5im -0.5im; -0.5im 0.5im]
            r = _spec_solve(net)
            N = N0 * tau
            Uhv = _spec_v(r, "f", "p") - _spec_v(r, "f", "n")
            u1 = _spec_v(r, "t", "x1") - _spec_v(r, "t", "n")
            u2 = _spec_v(r, "t", "n") - _spec_v(r, "t", "x2")
            Is = _spec_i(r, "tx", "fr", 1)
            J1 = _spec_i(r, "tx", "to", 1); I2 = _spec_i(r, "tx", "to", 3)
            @test all(isfinite, (real(u1), imag(u1), real(Is), imag(Is)))
            @test abs(u1 + u2 - 2Uhv / N) < 1e-8 * abs(Uhv)          # rigid coupling
            @test abs(Uhv - N * u1 - (tau^2 * z1 * Is - N * z2 * J1)) < 1e-8 * abs(Uhv)
            @test abs(Uhv - N * u2 - (tau^2 * z1 * Is + N * z2 * I2)) < 1e-8 * abs(Uhv)
            @test abs(u1 - u2) > 1e-6 * abs(u1)       # the legs still differ under load
        end
    end

    @testset "ideal couplings in parallel are rejected (edge_cases.md)" begin
        rejected(net) = try
            solve_pf(net; per_unit=false, solver_options=_SPEC_TOL); false
        catch e
            e isa ArgumentError && occursin("E.INT.IDEAL_LOOP", sprint(showerror, e))
        end
        # center_tap: both arms zero, the LV arm zero, the singular star.
        for (z1, z2) in ((0.0im, 0.0im), (0.1 + 0.08im, 0.0im), (-2.0im, 1.0im))
            net = _spec_case("center_tap"); x = net["transformer"]["center_tap"]["tx"]
            _spec_set_leakage!(x, z1, z2); x["tap"] = 1.0
            _spec_solve(deepcopy(net))                 # one unit is well posed
            net["transformer"]["center_tap"]["tx2"] = deepcopy(x)
            @test rejected(net)                        # two in parallel are not
        end
        # Cancellation is certified on the values as written. -1.8 and 0.4 Ω at
        # 360/120 V cancel in decimal although their binary neighbors do not,
        # and the built equations then hold the relation to roundoff: two such
        # units in parallel must be rejected like the binary-exact pair above.
        dec = _spec_case("center_tap")
        x = dec["transformer"]["center_tap"]["tx"]
        x["v_nom_from"] = 3 * x["v_nom_to"]
        _spec_set_leakage!(x, -1.8im, 0.4im)
        @test BMOPFTools._center_tap_exact_cancellation(x)
        _spec_solve(dec)                               # one unit is well posed
        dec["transformer"]["center_tap"]["tx2"] = deepcopy(x)
        for pu in (false, true)
            @test_throws "E.INT.IDEAL_LOOP" build_opf_model(dec; per_unit=pu)
        end
        x["x_series_from"] = -1.8 + 1e-9
        @test !BMOPFTools._center_tap_exact_cancellation(x)
        @test BMOPFTools._decimal_rational(-1.8) == -9 // 5
        @test BMOPFTools._decimal_rational(1.0e-9) == 1 // big(10)^9
        @test BMOPFTools._decimal_rational(2.5e10) == 25_000_000_000
        @test BMOPFTools._decimal_rational(240) == 240

        # Unequal legs (r/x_series_to_2). A rigid relation needs two zero
        # arms: HV and leg 1 zero fix V_hv = N·v1, so two such units in
        # parallel are rejected; one zero leg alone leaves no relation, so a
        # parallel pair stays well posed.
        for (z1, z2, z3, loop) in ((0.0im, 0.0im, 0.03 + 0.02im, true),
                                   (0.1 + 0.08im, 0.0im, 0.03 + 0.02im, false))
            net = _spec_case("center_tap"); x = net["transformer"]["center_tap"]["tx"]
            _spec_set_leakage!(x, z1, z2); x["tap"] = 1.0
            x["r_series_to_2"] = real(z3); x["x_series_to_2"] = imag(z3)
            _spec_solve(deepcopy(net))
            net["transformer"]["center_tap"]["tx2"] = deepcopy(x)
            @test rejected(net) == loop
        end
        # Exact star cancellation with unequal legs: zh·(za + zb) + za·zb = 0
        # with za = 1j, zb = 4j and zh = -0.8j on the LV side (-3.2j Ω on a
        # 2:1 unit). Its rigid relation has complex coefficients, so the
        # builder refuses it rather than leave it unchecked.
        une = _spec_case("center_tap")
        x = une["transformer"]["center_tap"]["tx"]
        x["v_nom_from"] = 2 * x["v_nom_to"]; x["tap"] = 1.0
        _spec_set_leakage!(x, -3.2im, 1.0im)
        x["r_series_to_2"] = 0.0; x["x_series_to_2"] = 4.0
        @test BMOPFTools._center_tap_exact_cancellation(x)
        for pu in (false, true)
            @test_throws "unequal legs" build_opf_model(une; per_unit=pu)
        end
        x["x_series_to_2"] = 4.0 + 1e-9
        @test !BMOPFTools._center_tap_exact_cancellation(x)
        # The leg-2 fields are schema-valid. On the boundary the LV-port
        # reactance matrix [xh+x2 xh; xh xh+x3] = [0.2 -0.8; -0.8 3.2] is
        # singular but not negative; a negative leg-2 arm makes it indefinite.
        x["x_series_to_2"] = 4.0
        checked = parse_bmopf(JSON3.write(une); from_string=true)
        @test BMOPFTools.schema_check(checked, Finding[])["jsonschema_valid"]
        findings = Finding[]
        BMOPFTools.domain_rules_check(checked, findings)
        @test !any(f -> f.code == "W.DOM.XFMR_X_NOT_PSD", findings)
        checked["transformer"]["center_tap"]["tx"]["x_series_to_2"] = -0.5
        findings = Finding[]
        BMOPFTools.domain_rules_check(checked, findings)
        @test any(f -> f.code == "W.DOM.XFMR_X_NOT_PSD", findings)

        # The common mode is small but finite. The IV formulation must build
        # both units and the bordered export must retain the nonzero drop.
        near = _spec_case("center_tap")
        x = near["transformer"]["center_tap"]["tx"]
        _spec_set_leakage!(x, (-2 + 1e-9)im, 1im)
        K = ybus_augmented(near).K
        @test real(sum(K[end-1:end, end-1:end]) / im) ≈ -1e-9 rtol=1e-6
        near["transformer"]["center_tap"]["tx2"] = deepcopy(x)
        for pu in (false, true)
            @test build_opf_model(near; per_unit=pu) !== nothing
        end
        x["x_series_from"] = -2.1
        findings = Finding[]
        BMOPFTools.domain_rules_check(near, findings)
        @test any(f -> f.code == "W.DOM.XFMR_X_NOT_PSD", findings)

        # A leaky pair in parallel shares by its impedances and solves.
        net = _spec_case("center_tap")
        net["transformer"]["center_tap"]["tx2"] = deepcopy(net["transformer"]["center_tap"]["tx"])
        _spec_solve(net)

        # n_winding wye-delta-delta. x = (1, 1, 0): leakage from the wye to each
        # delta, none between the deltas. Z_B is singular and nonzero, and a
        # current can circulate between the deltas unseen at any terminal.
        function ydd(x23)
            net = _spec_case("delta_wye"); pop!(net["transformer"], "delta_wye")
            net["bus"]["m"] = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                "perfectly_grounded_terminals" => ["n"])
            for b in ("d2", "d3")
                net["bus"][b] = Dict{String,Any}("terminal_names" => ["a", "b", "c"],
                    "perfectly_grounded_terminals" => ["c"])
            end
            src = net["voltage_source"]["s"]; src["bus"] = "m"; src["v_magnitude"] = fill(200.0, 3)
            for (l, b) in (("l1", "d2"), ("l2", "d3"), ("l3", "d2"))
                net["load"][l]["bus"] = b; net["load"][l]["terminal_map"] = ["a", "b"]
            end
            ws = Dict{String,Any}[Dict{String,Any}("bus" => "m",
                "terminal_map" => ["a", "b", "c", "n"], "v_nom" => 200.0, "configuration" => "WYE")]
            for b in ("d2", "d3")
                push!(ws, Dict{String,Any}("bus" => b, "terminal_map" => ["a", "b", "c"],
                    "v_nom" => 200.0, "configuration" => "DELTA", "delta_roll" => 1))
            end
            net["transformer"]["n_winding"] = Dict{String,Any}("tx" => Dict{String,Any}(
                "windings" => ws, "s_rating" => 1e4,
                "x_sc" => Dict{String,Any}("1_2" => 1.0, "1_3" => 1.0, "2_3" => x23)))
            net
        end
        @test rejected(ydd(0.0))
        for pu in (false, true)
            @test_throws "E.INT.IDEAL_LOOP" build_opf_model(ydd(0.0); per_unit=pu)
            @test build_opf_model(ydd(1e-10); per_unit=pu) !== nothing
        end
        rated = ydd(0.5)
        w = rated["transformer"]["n_winding"]["tx"]["windings"][2]
        w["s_max"] = 10000.0
        @test BMOPFTools.schema_check(rated, Finding[])["jsonschema_valid"]
        w["s_max"] = -1.0
        @test !BMOPFTools.schema_check(rated, Finding[])["jsonschema_valid"]
        sp = _spec_case("single_phase")
        sp["transformer"]["single_phase"]["tx"]["x_series_from"] = -1.0
        @test !BMOPFTools.schema_check(sp, Finding[])["jsonschema_valid"]
        _spec_solve(ydd(0.5))        # leakage between the deltas: well posed
        # The zero-leakage mode is certified on the values as written:
        # (0.09, 0.16, 0.01) Ω is singular in decimal (0.09·0.16 = 0.12²), its
        # binary neighbors are not, and a 1e-9 Ω change removes the mode.
        modes(x23) = (t = ydd(x23)["transformer"]["n_winding"]["tx"];
            t["x_sc"]["1_2"] = 0.09; t["x_sc"]["1_3"] = 0.16;
            BMOPFTools._nw_ideal_modes(t, BMOPFTools._nw_zb_matrix(t)))
        @test size(modes(0.01), 2) == 1
        @test modes(0.01)[:, 1] ≈ [-1, 0.75]
        @test size(modes(0.01 + 1e-9), 2) == 0
        # A singular Z_B is not in itself a defect: the same (1, 1, 0) data on
        # wye-wye-wye couples two wye windings rigidly, and the network sets
        # their currents.
        net = ydd(0.0)
        for (k, b) in ((2, "d2"), (3, "d3"))
            net["bus"][b] = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                "perfectly_grounded_terminals" => ["n"])
            w = net["transformer"]["n_winding"]["tx"]["windings"][k]
            w["terminal_map"] = ["a", "b", "c", "n"]; w["configuration"] = "WYE"; delete!(w, "delta_roll")
        end
        for l in values(net["load"]); l["terminal_map"] = ["a", "n"]; end
        _spec_solve(net)
    end

    @testset "explicit no_load_shunt (index.md §4)" begin
        # Per coil of the selected winding. On a center-tap unit, winding 3 is
        # the second half-winding, t_n to t_2.
        y = 2e-3 - 3e-3im
        net = _spec_case("center_tap"); x = net["transformer"]["center_tap"]["tx"]
        x["no_load_shunt"] = Dict{String,Any}("winding" => 3, "g" => real(y), "b" => imag(y))
        net = parse_bmopf(JSON3.write(net); from_string=true)
        r = _spec_solve(net)
        u2 = _spec_v(r, "t", "n") - _spec_v(r, "t", "x2")
        I2 = _spec_i(r, "tx", "to", 3); Il2 = _spec_iload(r, "l2", "x2")
        # KCL at t_2: the transformer current excludes the excitation, which is
        # a separate bus shunt drawing y·u2 from t_n to t_2.
        @test abs(I2 - y * u2 + Il2) < 1e-7 * abs(Il2)
        # A two-terminal n_winding map is one coil, first terminal to second,
        # in either configuration and with any labels (OpenDSS reads a one-phase
        # delta winding, and a winding to an internal node, the same way).
        for (configuration, labels) in (("WYE", ["a", "b"]), ("DELTA", ["a", "b"]), ("WYE", ["a", "5"]))
            incidence = [1 -1; -1 1]
            nw = JSON3.read(read(joinpath(@__DIR__, "data", "ideal_nwinding.json"), String), Dict{String,Any})
            t = only(values(nw["transformer"]["n_winding"]))
            for w in t["windings"]
                w["terminal_map"] = labels
                nw["bus"][w["bus"]]["terminal_names"] = labels
            end
            t["windings"][2]["configuration"] = configuration
            delete!(t, "g_no_load"); delete!(t, "b_no_load")
            t["no_load_shunt"] = Dict("winding" => 2, "g" => real(y), "b" => imag(y))
            parsed = parse_bmopf(JSON3.write(nw); from_string=true)
            sh = only(values(parsed["shunt"]))
            Y = [complex(sh["G_$(i)_$(j)"], sh["B_$(i)_$(j)"]) for i in 1:2, j in 1:2]
            @test Y ≈ y .* incidence
        end
        # Both representations together are rejected.
        bad = _spec_case("center_tap")
        xb = bad["transformer"]["center_tap"]["tx"]
        xb["no_load_shunt"] = Dict{String,Any}("winding" => 2, "g" => 1e-3, "b" => 0.0)
        xb["g_no_load"] = 1e-3
        @test_throws ArgumentError parse_bmopf(JSON3.write(bad); from_string=true)
    end

    @testset "polarity and coil pairing (single_phase.md §1)" begin
        base = _spec_case("single_phase"); xb = base["transformer"]["single_phase"]["tx"]
        _spec_set_leakage!(xb, 0.0im, 0.0im); xb["tap"] = 1.0
        vto(net) = (r = _spec_solve(net); _spec_v(r, "t", "p") - _spec_v(r, "t", "n"))
        ref = vto(deepcopy(base))
        # A two-terminal coil is oriented by terminal order: [n, p] is the
        # reversed coil, so the ideal unit drives the opposite voltage.
        swapped = deepcopy(base)
        swapped["transformer"]["single_phase"]["tx"]["terminal_map_to"] = ["n", "p"]
        @test vto(swapped) ≈ -ref rtol=1e-8
        # Unequal coil counts are rejected, not truncated.
        bad = deepcopy(base)
        bad["bus"]["t"]["terminal_names"] = ["p", "q", "n"]
        bad["transformer"]["single_phase"]["tx"]["terminal_map_to"] = ["p", "q", "n"]
        @test_throws ArgumentError solve_pf(bad; per_unit=false, solver_options=_SPEC_TOL)
    end

    @testset "wye regulator bank with one neutral bond (single_phase_autotransformer.md)" begin
        function bank(to_maps)
            net = Dict{String,Any}(
                "bus" => Dict{String,Any}(
                    "src" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
                        "perfectly_grounded_terminals" => ["n"]),
                    "reg" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
                        "perfectly_grounded_terminals" => String[])),
                "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
                    "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(2400.0, 3),
                    "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
                "load" => Dict{String,Any}("l$k" => Dict{String,Any}("bus" => "reg",
                    "terminal_map" => [string(k), "n"], "configuration" => "SINGLE_PHASE",
                    "model" => "constant_power", "p_nom" => [20e3 * k], "q_nom" => [5e3 * k])
                    for k in 1:3),
                "transformer" => Dict{String,Any}("single_phase_autotransformer" =>
                    Dict{String,Any}("r$k" => Dict{String,Any}("bus_from" => "src",
                        "bus_to" => "reg", "terminal_map_from" => [string(k), "n"],
                        "terminal_map_to" => to_maps[k], "tap_ratio" => 1.0 + 0.02k,
                        "regulator_type" => "B", "s_rating" => 500e3) for k in 1:3)))
            net
        end
        # Three full bonds are three ideal conductors in parallel: only the sum
        # of the three bond currents is determined, so the engine keeps one of
        # them (regulator_bond_tests.jl). The terminal voltages are the same.
        r3 = _spec_solve(bank([["1", "n"], ["2", "n"], ["3", "n"]]))
        # One bond: well posed, and each phase is regulated by its own ratio.
        r = _spec_solve(bank([["1", "n"], ["2"], ["3"]]))
        @test abs(_spec_v(r, "reg", "n")) < 1e-6
        for k in 1:3
            Vfr = _spec_v(r, "src", string(k)) - _spec_v(r, "src", "n")
            Vto = _spec_v(r, "reg", string(k)) - _spec_v(r, "reg", "n")
            @test Vto ≈ (1.0 + 0.02k) * Vfr rtol=1e-8
            @test _spec_v(r3, "reg", string(k)) ≈ _spec_v(r, "reg", string(k)) rtol=1e-7
        end
        # The nodal admittance stamps the same bank. With leakage on every
        # unit (ybus_passive refuses ideal units), the solved voltages must
        # satisfy KCL through Y at the regulated phase terminals, where the
        # only other injection is the load current, I = conj(S / (V_k − V_n)).
        leaky = bank([["1", "n"], ["2"], ["3"]])
        for x in values(leaky["transformer"]["single_phase_autotransformer"])
            x["r_series_from"] = 0.05; x["x_series_from"] = 0.2
        end
        rl = _spec_solve(leaky)
        yb = ybus_passive(leaky)
        V = zeros(ComplexF64, size(yb.Y, 1))
        for ((b, t), i) in yb.index
            i > 0 && (V[i] = _spec_v(rl, b, t))
        end
        injection = yb.Y * V
        for k in 1:3
            load = leaky["load"]["l$k"]
            Vk = _spec_v(rl, "reg", string(k)) - _spec_v(rl, "reg", "n")
            Iload = conj(complex(load["p_nom"][1], load["q_nom"][1]) / Vk)
            @test abs(injection[yb.index[("reg", string(k))]] + Iload) <=
                  BANK_KCL_RTOL * abs(Iload)
        end
        # The units without the bond return their to-coil current through the
        # source neutral, so it must be earthed; otherwise both paths refuse.
        floating = deepcopy(leaky)
        floating["bus"]["src"]["perfectly_grounded_terminals"] = String[]
        floating["shunt"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["n"], "G_1_1" => 10.0, "B_1_1" => 0.0))
        msg(f) = try f(); "" catch e; e isa ArgumentError ? sprint(showerror, e) : rethrow() end
        @test occursin("perfectly grounded", msg(() -> ybus_passive(floating)))
        @test occursin("perfectly grounded",
            msg(() -> solve_pf(floating; per_unit=false, solver_options=_SPEC_TOL)))
    end

    @testset "power balance (index.md §4)" begin
        # Σ_t U_t·conj(I_t) = Σ Z|J|² + Σ conj(Y0)|V|² for a single-phase pair,
        # with and without resistance: lossless means zero active dissipation.
        for (zfr, zto, y0) in ((0.1 + 0.08im, 0.025 + 0.02im, 2e-3 - 3e-3im),
                               (0.08im, 0.02im, -3e-3im), (0.0im, 0.0im, 2e-3 + 0.0im))
            net = _spec_case("single_phase"); x = net["transformer"]["single_phase"]["tx"]
            _spec_set_leakage!(x, zfr, zto); tau = 1.06
            x["tap"] = tau; x["g_no_load"] = real(y0); x["b_no_load"] = imag(y0)
            r = _spec_solve(net)
            Vfr = _spec_v(r, "f", "p") - _spec_v(r, "f", "n")
            Vto = _spec_v(r, "t", "p") - _spec_v(r, "t", "n")
            Jfr = _spec_i(r, "tx", "fr", 1); Jto = _spec_i(r, "tx", "to", 1)
            S = Vfr * conj(Jfr) + Vto * conj(Jto + y0 * Vto)
            rhs = tau^2 * zfr * abs2(Jfr) + zto * abs2(Jto) + conj(y0) * abs2(Vto)
            @test abs(S - rhs) < 1e-8 * abs(Vfr * Jfr)
            real(zfr) == 0 && real(zto) == 0 && real(y0) == 0 &&
                @test abs(real(S)) < 1e-8 * abs(Vfr * Jfr)      # lossless device
            zfr == 0 && zto == 0 && @test real(S) > 0            # ideal coupling, core loss
        end
    end

    @testset "staged pages carve out cleanly (staging.md)" begin
        # Proposed specification text must not depend on BMOPFTools. Local
        # content lives in exactly three removable places: staging.md, the final
        # "Implementation in BMOPFTools" section of a page, and admonitions
        # titled "Staging note". After removing them, nothing local may remain.
        dir = joinpath(@__DIR__, "..", "docs", "src", "spec", "transformers")
        pages = filter(f -> endswith(f, ".md") && f != "staging.md", readdir(dir))
        @test length(pages) == 10
        local_marker = r"BMOPFTools|staging\.md|\b[EWI]\.[A-Z]+\.[A-Z_]+\b|\bengine\b|0\.2\.0|\.jl\b|\btest/|_add_[a-z_]+!|Task Force"
        for page in pages
            lines = readlines(joinpath(dir, page))
            kept = String[]; in_impl = false; in_note = false
            for line in lines
                if startswith(line, "## ")
                    in_impl = line == "## Implementation in BMOPFTools"
                end
                if line == "!!! note \"Staging note\""
                    in_note = true; continue
                elseif in_note
                    (startswith(line, "    ") || isempty(line)) && continue
                    in_note = false
                end
                in_impl || push!(kept, line)
            end
            # The implementation section, when present, is the last section.
            idx = findall(==("## Implementation in BMOPFTools"), lines)
            @test length(idx) <= 1
            isempty(idx) || @test !any(l -> startswith(l, "## "), lines[idx[1]+1:end])
            leaks = [l for l in kept if occursin(local_marker, l)]
            isempty(leaks) || @info "local content outside the removable blocks" page leaks
            @test isempty(leaks)
        end
    end
end

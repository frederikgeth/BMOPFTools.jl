using Test, BMOPFTools, JuMP, Ipopt, JSON3

# Checks the current-voltage equations stated on the staged transformer pages
# (docs/src/spec/transformers/*.md) against solved power-flow points. Each case
# solves a small network with the engine, then evaluates the page's equations
# on the reported bus voltages and transformer currents. Leakage, excitation and
# tap are varied, including the lossless limits the pages catalog.

const _SPEC_FIXTURES = joinpath(@__DIR__, "data", "transformer_interoperability")
const _SPEC_TOL = ("tol" => 1e-11, "constr_viol_tol" => 1e-11,
    "bound_relax_factor" => 0.0, "acceptable_iter" => 0, "print_level" => 0)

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
        for xsc in ((0.3, 0.5, 0.4), (0.0, 0.0, 0.0), (0.3, 0.3, 0.0))
            # native n_winding uses a/b/c phase labels: relabel phase "p" as "a"
            raw = replace(read(joinpath(_SPEC_FIXTURES, "single_phase.json"), String),
                          "\"p\"" => "\"a\"")
            net = JSON3.read(raw, Dict{String,Any})
            delete!(net["transformer"], "single_phase")
            net["bus"]["t2"] = deepcopy(net["bus"]["t"])
            net["load"]["l2"] = Dict{String,Any}("bus" => "t2", "terminal_map" => ["a", "n"],
                "configuration" => "SINGLE_PHASE", "model" => "constant_power",
                "p_nom" => [400.0], "q_nom" => [120.0])
            r_w = (0.02, 0.01, 0.015)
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
            @test abs(Vfr - ne * Vto - (zfr + ne^2 * zto) * Jfr) < 1e-8 * abs(Vfr)
            @test abs(_spec_v(r, "f", "n") - _spec_v(r, "t", "n")) < 1e-8 * abs(Vfr)
            if zfr == 0 && zto == 0 && rt == "B"
                @test Vto ≈ a * Vfr rtol=1e-8
            end
        end
    end
end

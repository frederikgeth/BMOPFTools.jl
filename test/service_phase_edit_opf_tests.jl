# Solved witness for ServicePhaseEdit (#414).
#
# Collapse: a balanced constant-impedance service load (admittance Y per phase
# at v_nom, so Y_tot = conj(S_tot)/v_nom² after summing) collapsed onto phase k
# of a single service line leaves one loop: phase conductor k out, neutral back.
# With the source neutral solidly earthed and the leaf neutral floating,
#   V_load = V_s / (1 + Z_loop·Y_tot),  Z_loop = L·(Z_kk − 2 Z_kn + Z_nn),
#   S_load = |V_load|²·conj(Y_tot),
# from the ORIGINAL 4×4 linecode entries (k, n = 4). A wrong slice changes Z_loop.
#
# Rephase: moving a single-phase service from parent phase 1 to 2 moves its
# whole current to source phase 2 with the same magnitude and load power.
using Test, BMOPFTools, JuMP, Ipopt

# Load currents are pinned by equality rows that SOLVER_TIGHT satisfies to
# 1e-11 (scaled); 1e-8 relative at kW scale is far above that and far below
# the change a wrong conductor pair makes (≥ 1e-4 relative here).
const RTOL_SERVICE_SOLVED = 1e-8
# Amperes; the service currents are about 10 A.
const ATOL_SERVICE_CURRENT_A = 1e-7

function _sp_lc(n)
    lc = Dict{String,Any}()
    for i in 1:n, j in 1:n
        lc["R_series_$(i)_$(j)"] = i == j ? 1e-3 * (5 + i) : 1e-4 * (i + j + 10 * min(i, j))
        lc["X_series_$(i)_$(j)"] = i == j ? 2e-4 * (5 + i) : 1e-5 * (i + j + 10 * min(i, j))
    end
    lc
end
_sp_z(lc, i, j) = complex(lc["R_series_$(i)_$(j)"], lc["X_series_$(i)_$(j)"])

function _sp_service_case(tm, p, q; model="constant_impedance")
    Dict{String,Any}("name" => "service_witness",
        "bus" => Dict{String,Any}(
            "s" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
                                    "perfectly_grounded_terminals" => ["n"]),
            "c" => Dict{String,Any}("terminal_names" => tm)),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => [230.0, 230.0, 230.0],
            "v_angle" => [0.0, -2pi/3, 2pi/3])),
        "linecode" => Dict{String,Any}("lc" => _sp_lc(length(tm))),
        "line" => Dict{String,Any}("svc" => Dict{String,Any}("bus_from" => "s", "bus_to" => "c",
            "terminal_map_from" => tm, "terminal_map_to" => tm, "linecode" => "lc", "length" => 80.0)),
        "load" => Dict{String,Any}("d" => Dict{String,Any}("bus" => "c", "terminal_map" => tm,
            "configuration" => "WYE", "model" => model, "p_nom" => p, "q_nom" => q,
            "v_nom" => fill(230.0, length(p)))))
end

@testset "ServicePhaseEdit solved witness" begin
    opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)
    @testset "collapse onto phase $ph" for (k, ph) in ((1, "1"), (3, "3"))
        base = _sp_service_case(["1", "2", "3", "n"], [1000.0, 1000.0, 1000.0], [200.0, 200.0, 200.0])
        net, _ = apply_scenario(base, [ServicePhaseEdit(line_ids=["svc"], operation=:collapse,
                                                        phase_by_line=Dict("svc" => ph))])
        lc = base["linecode"]["lc"]; L = base["line"]["svc"]["length"]
        zloop = L * (_sp_z(lc, k, k) - 2 * _sp_z(lc, k, 4) + _sp_z(lc, 4, 4))
        Y = conj(3000.0 + 600.0im) / 230.0^2
        Vs = 230.0 * cis([0.0, -2pi/3, 2pi/3][k])
        Vload = Vs / (1 + zloop * Y)
        S = abs2(Vload) * conj(Y)
        for per_unit in (true, false)
            res = solve_pf(net; optimizer=opt, per_unit)
            @test res["termination_status"] in SOLVED_STATUSES
            @test res["load"]["d"][ph]["pd"] ≈ real(S) rtol=RTOL_SERVICE_SOLVED
            @test res["load"]["d"][ph]["qd"] ≈ imag(S) rtol=RTOL_SERVICE_SOLVED
        end
    end
    @testset "rephase moves the current to the new source phase" begin
        base = _sp_service_case(["1", "n"], [2000.0], [400.0]; model="constant_power")
        net, _ = apply_scenario(base, [ServicePhaseEdit(line_ids=["svc"], operation=:rephase,
                                                        phase_by_line=Dict("svc" => "2"))])
        src(res, t) = complex(res["voltage_source"]["grid"][t]["cr"], res["voltage_source"]["grid"][t]["ci"])
        r0 = solve_pf(base; optimizer=opt); r1 = solve_pf(net; optimizer=opt)
        @test r0["termination_status"] in SOLVED_STATUSES && r1["termination_status"] in SOLVED_STATUSES
        @test isapprox(src(r1, "1"), 0; atol=ATOL_SERVICE_CURRENT_A)
        @test abs(src(r1, "2")) ≈ abs(src(r0, "1")) rtol=RTOL_SERVICE_SOLVED
        # The same loop impedance and source magnitude: the same load power.
        @test r1["load"]["d"]["1"]["pd"] ≈ r0["load"]["d"]["1"]["pd"] rtol=RTOL_SERVICE_SOLVED
        # The current lags its own source phase by the same angle.
        @test angle(src(r1, "2") / cis(-2pi/3)) ≈ angle(src(r0, "1")) rtol=RTOL_SERVICE_SOLVED
    end

    @testset "augment_case, then collapse: the case still solves" begin
        base = _sp_service_case(["1", "2", "3", "n"], [1000.0, 1000.0, 1000.0], [200.0, 200.0, 200.0])
        aug, _ = augment_case(base; recipe=AugmentationRecipe(apply_va_diff_bounds=true))
        net, _ = apply_scenario(aug, ServicePhaseEdit(phase_by_line=Dict("svc" => "3"), operation=:collapse))
        res = solve_pf(net; optimizer=opt)
        @test res["termination_status"] in SOLVED_STATUSES
    end

    # Aligning a three-phase service with its one-phase load removes conductors that
    # carry no current, so nothing that remains may change. The reference is the
    # solved case before the edit.
    @testset "aligning a service with its load keeps the solution" begin
        base = _sp_service_case(["1", "2", "3", "n"], [0.0, 2000.0, 0.0], [0.0, 400.0, 0.0]; model="constant_power")
        net, _ = apply_scenario(base, ServicePhaseEdit(line_ids=["svc"], operation=:collapse, assign=:loaded_phase))
        @test net["bus"]["c"]["terminal_names"] == ["2", "n"]
        r0 = solve_pf(base; optimizer=opt); r1 = solve_pf(net; optimizer=opt)
        @test r0["termination_status"] in SOLVED_STATUSES && r1["termination_status"] in SOLVED_STATUSES
        volt(r, t) = complex(r["bus"]["c"][t]["vr"], r["bus"]["c"][t]["vi"])
        @test volt(r1, "2") ≈ volt(r0, "2") rtol=RTOL_SERVICE_SOLVED
        @test volt(r1, "n") ≈ volt(r0, "n") rtol=RTOL_SERVICE_SOLVED
        @test abs(volt(r0, "n")) > 0.1                     # the neutral does carry the load current
    end
end

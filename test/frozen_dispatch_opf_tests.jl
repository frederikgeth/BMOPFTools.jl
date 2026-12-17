# OPF-backed tests for the frozen-dispatch equilibrium seam.
#
# Evidence: a solved OPF point satisfies Kirchhoff's current law with the
# dispatch and taps it chose, so the frozen-dispatch residual at the solved
# voltages must vanish to the solver's tolerance. The acceptance threshold is
# the profiler's own KCL tolerance (`[solution] kcl_rtol`/`kcl_abs`), read from
# the default configuration: the same test the profiler applies to a result.
# A solved free tap must be the one pinned: the residual with the case's
# nominal tap instead is checked to fail that threshold.
#
# `_HAS_JUMP_IPOPT` is defined by the includer (runtests.jl).

using LinearAlgebra
using BMOPFTools: frozen_dispatch_equilibrium, equilibrium_voltages,
    equilibrium_residual, equilibrium_jacobian

const _FD_OPF_DIR = abspath(joinpath(@__DIR__, "data", "pf_comparison"))

# Magnitude of the terms each free-row residual sums: |Y|·|V| plus the
# currents of the load coils and injections at that row.
function _fd_opf_scale(eq, V)
    s = abs.(eq.Y) * abs.(V)
    for (c, (p, q)) in zip(eq.components, eq._component_rows)
        u = (p == 0 ? 0im : V[p]) - (q == 0 ? 0im : V[q])
        a = abs(u)
        a > 0 || continue
        i = abs(BMOPFTools.load_power(c, a; constant_impedance=false)) / a
        p == 0 || (s[p] += i)
        q == 0 || (s[q] += i)
    end
    s[eq.free]
end

function _fd_opf_kcl_ok(eq, V)
    tol = BMOPFTools._solution_tolerances()
    F = equilibrium_residual(eq, V)
    scale = _fd_opf_scale(eq, V)
    all(abs.(F) .<= tol["kcl_abs"] .+ tol["kcl_rtol"] .* scale)
end

@testset "frozen-dispatch equilibrium at a solved OPF point" begin
    if !_HAS_JUMP_IPOPT
        @test_skip "frozen-dispatch OPF tests require JuMP + Ipopt"
    else
        opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)

        @testset "IBR dispatch pinned: residual vanishes at the OPF voltages" begin
            net, _ = add_ibrs(from_dss(joinpath(_FD_OPF_DIR, "pf_1ph_line.dss")))
            result = solve_opf(net; optimizer=opt)
            @test string(result["termination_status"]) in SOLVED_STATUSES
            eq = frozen_dispatch_equilibrium(net, result)
            @test !isempty(eq.provenance["pinned_ibrs"])
            @test sort(eq.provenance["injections_as_loads"]) == sort(eq.provenance["pinned_ibrs"])
            V = equilibrium_voltages(eq, result)
            @test all(isfinite, V)
            @test _fd_opf_kcl_ok(eq, V)
            J = Matrix(equilibrium_jacobian(eq, V))
            @test all(isfinite, J)
            @test rank(J) == size(J, 1)
        end

        @testset "solve_opf(...; operability=true) and the profiler's recheck" begin
            net, _ = add_ibrs(from_dss(joinpath(_FD_OPF_DIR, "pf_1ph_line.dss")))
            result = solve_opf(net; optimizer=opt, operability=true)
            @test string(result["termination_status"]) in SOLVED_STATUSES
            op = result["operability"]
            # The OPF point solves the frozen-dispatch equations within the KCL
            # tolerance (checked above), so the check is evaluated; this
            # lightly loaded feeder is far from its nose.
            @test op["status"] == "evaluated"
            @test op["residual"]["passed"]
            @test op["regular"] === true
            # The certificate may raise the tier further; it never lowers it.
            @test op["tier"] in ("local_regularity", "local_uniqueness", "no_load_connected")
            @test op["certificate"]["outcome"] != "excludes_candidate"
            verdict = profile_solution(net, result).results[:verdict]
            @test verdict["operability"]["tier"] == op["tier"]
            @test verdict["operability"]["jacobian"]["sigma_min"] == op["jacobian"]["sigma_min"]
            @test only(r for r in verdict["checks"] if r["id"] == "operability")["category"] ==
                  "operability"
        end

        @testset "free tap pinned: the solved tap, not the nominal one" begin
            net = from_dss(joinpath(_FD_OPF_DIR, "pf_dy_xfmr_tap.dss"))
            tid = first(keys(net["transformer"]["delta_wye"]))
            nominal = net["transformer"]["delta_wye"][tid]["tap"]
            net["transformer"]["delta_wye"][tid]["tap_min"] = 0.9
            net["transformer"]["delta_wye"][tid]["tap_max"] = 1.1
            result = solve_opf(net; optimizer=opt)
            @test string(result["termination_status"]) in SOLVED_STATUSES
            eq = frozen_dispatch_equilibrium(net, result)
            @test tid in eq.provenance["pinned_taps"]
            V = equilibrium_voltages(eq, result)
            @test _fd_opf_kcl_ok(eq, V)
            # check_operability pins the same tap, so the point is evaluated.
            op = check_operability(net, result)
            @test op["status"] == "evaluated"
            # The reserve places the solved tap in [0.9, 1.1], and agrees with
            # the engine's own tap_binding flag on whether it sits at a bound.
            row = only(r for r in op["regulation_reserve"]["taps"] if r["transformer"] == tid)
            @test row["position"] ≈ (result["transformer"][tid]["tap"] - 0.9) / 0.2 rtol = RTOL_IDENTITY
            @test (row["at_limit"] !== nothing) == (get(result["transformer"][tid], "tap_binding", false) === true)

            # The same network held at the nominal tap does not balance at the
            # OPF voltages, so the pinned tap is what made the residual vanish.
            solved = result["transformer"][tid]["tap"]
            if abs(solved - nominal) > 0.01
                fixed = deepcopy(net)
                x = fixed["transformer"]["delta_wye"][tid]
                delete!(x, "tap_min"); delete!(x, "tap_max")
                eq_nominal = frozen_dispatch_equilibrium(fixed)
                @test !_fd_opf_kcl_ok(eq_nominal, equilibrium_voltages(eq_nominal, result))
            else
                @test_broken abs(solved - nominal) > 0.01   # solved tap too close to tell apart
            end
        end
    end
end

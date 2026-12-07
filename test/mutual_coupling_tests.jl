# A closed-form fixture whose expected value depends on the mutual impedance
# between line conductors (issue #570).
#
# A two-conductor line with a linecode series matrix
#
#     Z = [Zs  Zm
#          Zm  Zs],   Zs = 0.2 + 0.4j Ω,   Zm = 0.05 + 0.15j Ω   (length 1 m)
#
# joins a source bus, where an ideal source fixes both conductors,
#
#     E1 = 1000 ∠0° V,   E2 = 1000 ∠−120° V   (against the earthed neutral),
#
# to a load bus whose neutral is earthed. The line has no shunt and no neutral
# conductor: the earth is the return. One conductor, k, ends in a constant-
# conductance shunt G = 1 S to the earthed neutral; the other, m, ends open.
# The model is then linear and its solution unique.
#
# The open end carries no current, I_m = 0, so Kirchhoff's voltage law along
# the line, E − V = Z I, reads
#
#     E_k − V_k = Zs I_k,        E_m − V_m = Zm I_k,
#
# and the shunt gives I_k = G V_k. Hence
#
#     V_k = E_k / (1 + Zs G),    I_k = G V_k,    V_m = E_m − Zm I_k.
#
# The loaded-end voltage V_k does not depend on Zm. The open-end voltage V_m
# differs from its source voltage by the induced voltage Zm I_k, about 125 V
# here (|Zm| = 0.158 Ω, |I_k| = 791 A). With the mutual impedance dropped, the
# open end would sit at its source voltage exactly. Each conductor is loaded
# in turn, so the two off-diagonal entries Z12 and Z21 are each tested: the
# induced voltage on conductor m is set by Z_mk alone.
#
# The control solves the same network with Zm = 0 and checks that the open end
# then reads E_m, so the asserted voltage separates the two readings by the
# full induced voltage, over 10^7 times the tolerance.
#
# Every solve runs twice, with `per_unit=false` (the model works in volts and
# amperes) and `per_unit=true` (the default: it works in per unit and the
# results are returned in SI), so both working coordinate systems are tested
# against the same closed form. All solves use SOLVER_TIGHT, so the solver
# tolerance is not a confound (issue #561).

const MC_E = (1000.0 + 0.0im, 1000.0 * cis(-2π / 3))   # V, source voltages
const MC_ZS = 0.2 + 0.4im     # Ω, self impedance of each conductor
const MC_ZM = 0.05 + 0.15im   # Ω, mutual impedance between the conductors
const MC_G = 1.0              # S, load conductance
# Agreement of a solved node voltage with its closed form, in volts. The
# problem is linear and square, so the error is set by the tight solver
# tolerance, about 1e-9 of the 1 kV scale; 1e-6 V leaves three orders of
# margin and is still 10^8 times smaller than the induced voltage.
const MC_ATOL_V = 1e-6

function mc_net(loaded::Int; zm=MC_ZM)
    E = MC_E
    vm = abs.(E)
    va = angle.(E)
    parse_bmopf("""
    {"bus":{
        "sb":{"terminal_names":["1","2","n"],"perfectly_grounded_terminals":["n"]},
        "b": {"terminal_names":["1","2","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"sb","terminal_map":["1","2"],
         "v_magnitude":[$(vm[1]),$(vm[2])],"v_angle":[$(va[1]),$(va[2])]}},
     "linecode":{"lc":{
         "R_series_1_1":$(real(MC_ZS)),"R_series_2_2":$(real(MC_ZS)),
         "X_series_1_1":$(imag(MC_ZS)),"X_series_2_2":$(imag(MC_ZS)),
         "R_series_1_2":$(real(zm)),"X_series_1_2":$(imag(zm))}},
     "line":{"l":{"bus_from":"sb","bus_to":"b",
         "terminal_map_from":["1","2"],"terminal_map_to":["1","2"],
         "linecode":"lc","length":1.0}},
     "shunt":{"sh":{"bus":"b","terminal_map":["$(loaded)"],"G_1_1":$(MC_G)}}}
    """; from_string=true)
end

mc_voltage(res, t) = complex(res["bus"]["b"][string(t)]["vr"], res["bus"]["b"][string(t)]["vi"])

# The closed form above, for loaded conductor k and open conductor m.
function mc_expected(k::Int; zm=MC_ZM)
    m = 3 - k
    Vk = MC_E[k] / (1 + MC_ZS * MC_G)
    Ik = MC_G * Vk
    Vm = MC_E[m] - zm * Ik
    return Vk, Vm
end

@testset "Mutual coupling of line conductors in closed form" begin
    if !_HAS_JUMP_IPOPT
        @test_skip "JuMP/Ipopt not in load path"
    else
        @testset "MC1: induced voltage on an open conductor" begin
            for per_unit in (false, true), k in (1, 2)
                m = 3 - k
                Vk, Vm = mc_expected(k)
                res = solve_opf(mc_net(k); per_unit, solver_options=SOLVER_TIGHT)
                @test res["termination_status"] in SOLVED_STATUSES
                @test isapprox(mc_voltage(res, k), Vk; atol=MC_ATOL_V)
                @test isapprox(mc_voltage(res, m), Vm; atol=MC_ATOL_V)
                # The induced voltage itself, E_m − V_m = Zm I_k.
                @test isapprox(MC_E[m] - mc_voltage(res, m), MC_ZM * MC_G * Vk; atol=MC_ATOL_V)
            end
        end

        @testset "MC1 control: without the mutual impedance the open end reads its source voltage" begin
            for per_unit in (false, true), k in (1, 2)
                m = 3 - k
                Vk, Vm = mc_expected(k)
                res = solve_opf(mc_net(k; zm=0.0im); per_unit, solver_options=SOLVER_TIGHT)
                @test res["termination_status"] in SOLVED_STATUSES
                # The loaded end is unchanged; the open end reads E_m exactly.
                @test isapprox(mc_voltage(res, k), Vk; atol=MC_ATOL_V)
                @test isapprox(mc_voltage(res, m), MC_E[m]; atol=MC_ATOL_V)
                # It misses the coupled closed form by the induced voltage.
                @test abs(mc_voltage(res, m) - Vm) > 1e7 * MC_ATOL_V
            end
        end
    end
end

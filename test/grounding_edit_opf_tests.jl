# Solved witness for GroundingEdit (#417) on the unbalanced case-development
# feeder (lines without shunt capacitance). Conservation of current: every
# load is a two-terminal element inside the network, so the total current
# entering the network through the first line (all four conductors) equals the
# total current leaving to earth through the grounding shunts, I = Y·V_n,
# evaluated here from the solved neutral voltages.
using Test, BMOPFTools, JuMP, Ipopt

# KCL rows hold to SOLVER_TIGHT's 1e-11 (scaled); the currents here are tens of
# amperes, so 1e-6 A absolute is far above solver noise and far below the
# grounding currents (≥ 0.01 A) the check must see.
const ATOL_GROUND_KCL_A = 1e-6
# Neutral voltages of the three cases differ by volts; 1e-3 V separates them.
const ATOL_NEUTRAL_ORDER_V = 1e-3

_gr_feeder() = parse_bmopf(joinpath(@__DIR__, "data", "case_development", "feeder.json"))
_gr_v(res, bus, t) = complex(res["bus"][bus][t]["vr"], res["bus"][bus][t]["vi"])

@testset "GroundingEdit solved witness" begin
    opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)
    base = _gr_feeder()
    vn_far = Float64[]
    for (label, edits) in (("none", ScenarioEdit[]),
                           ("MEN 10 Ω", [GroundingEdit(template=:load_buses, impedance=10.0)]),
                           ("MEN 1 Ω", [GroundingEdit(template=:load_buses, impedance=1.0)]))
        for per_unit in (true, false)
            @testset "$label, per_unit=$per_unit" begin
                net, _ = apply_scenario(base, edits)
                res = solve_pf(net; optimizer=opt, per_unit)
                @test res["termination_status"] in SOLVED_STATUSES
                inflow = sum(complex(res["line"]["l1"][t]["cr_fr"], res["line"]["l1"][t]["ci_fr"])
                             for t in ("1", "2", "3", "n"))
                earth = sum((complex(sh["G_1_1"], sh["B_1_1"]) * _gr_v(res, sh["bus"], "n")
                             for sh in values(get(net, "shunt", Dict()))); init=0.0im)
                @test isapprox(inflow, earth; atol=ATOL_GROUND_KCL_A)
                isempty(edits) || @test abs(earth) > 100 * ATOL_GROUND_KCL_A
                per_unit && push!(vn_far, abs(_gr_v(res, "far", "n")))
            end
        end
    end
    # More, lower-impedance earthing holds the far-end neutral closer to earth.
    @test vn_far[1] > vn_far[2] + ATOL_NEUTRAL_ORDER_V
    @test vn_far[2] > vn_far[3] + ATOL_NEUTRAL_ORDER_V
end

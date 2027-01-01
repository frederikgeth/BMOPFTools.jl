# Solves with a switch state per period, and the refusal of states that are not
# Boolean (#992). The expected voltages are the closed form of the fixture.

@isdefined(bf_net) || include("boolean_field_fixture.jl")

# Relative error of a solved voltage against the closed form: 1,000 times the
# constraint tolerance of `SOLVER_TIGHT`, as the case is well conditioned.
const BF_RTOL = 1e-8

@testset "Switch states in a solve" begin
    volts(result) = result["bus"]["load"]["1"]["vr"]
    solve(net; kwargs...) = solve_multiperiod_opf(net; duration_hours=1.0, solver_options=SOLVER_TIGHT, kwargs...)

    states = [true, false, true]
    result = solve(bf_net(; profile=states))
    @test result["termination_status"] in SOLVED_STATUSES
    @test volts.(result["periods"]) ≈ bf_voltage.(states) rtol=BF_RTOL
    # The two states are 27 V apart, so the tolerance tells them apart.
    @test bf_voltage(false) - bf_voltage(true) > 20

    for values in (Any[0, 1, 0], Any[1.0, 0.0], Any[true, 2], Any["true", "false"], Any[true, nothing],
                   Any[false, 1, "x"])
        @test bf_refused(() -> solve(bf_net(; profile=values)))
    end
    # A period the solve does not use is not read.
    net = bf_net(; profile=Any[true, 1, false])
    @test volts.(solve(net; periods=[1, 3])["periods"]) ≈ bf_voltage.([true, false]) rtol=BF_RTOL
    err = bf_error(() -> solve(net))
    @test occursin("'s1'", err.msg) && occursin("not 1, in period 2", err.msg)

    for value in (0, 1, "true", nothing), per_unit in (true, false)
        @test bf_refused(() -> solve_opf(bf_net(value); per_unit))
        @test bf_refused(() -> solve_pf(bf_net(value); per_unit))
    end
    @test bf_refused(() -> solve([bf_net(true), bf_net(1)]))
    for field in (:grid_forming, :dc_link_coupled)
        @test bf_refused(() -> solve_opf(bf_add_ibr!(bf_net(); (field => 1,)...)))
    end
end

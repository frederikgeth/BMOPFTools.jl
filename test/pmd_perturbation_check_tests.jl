# The cost-ratio check of the PMD reproduction scripts
# (test/scripts/pmd_reproduction/perturbation.jl), on stub solves. The scripts
# need PMD and are run by hand; the check they rely on is tested here, so a
# dispatch that ignores the costs cannot pass it unnoticed.

include(joinpath(@__DIR__, "scripts", "pmd_reproduction", "perturbation.jl"))

@testset "the PMD cost-ratio check rejects a dispatch that does not respond" begin
    quiet(f) = redirect_stdout(f, devnull)
    costs = Dict("der_m" => -2.0, "der_e" => -1.0)   # rewards: negative cost
    ids = ["der_m", "der_e"]
    dispatch(m, e) = Dict("der_m" => (pg=m, qg=0.0), "der_e" => (pg=e, qg=0.0))

    # A stub that shares 10 kW in proportion to the rewards: a unit gains
    # when its own reward is scaled up.
    share(c) = dispatch(10 * c["der_m"] / (c["der_m"] + c["der_e"]),
                        10 * c["der_e"] / (c["der_m"] + c["der_e"]))
    outcome = quiet(() -> perturbation_check(share, costs, ids; ratio=9.0))
    @test all(>=(PERTURBATION_MIN_MOVE_KW), values(outcome.moved))
    @test quiet(() -> perturbation_check(share, costs, ids; ratio=9.0, must_move=ids)) isa NamedTuple

    # The same dispatch whatever the costs: rejected.
    constant(_) = dispatch(6.0, 4.0)
    @test_throws ErrorException quiet(() -> perturbation_check(constant, costs, ids; ratio=9.0))

    # Only der_e responds. Accepted as a response, rejected when der_m is
    # named as a unit that must move.
    base_e = costs["der_e"]
    only_e(c) = dispatch(6.0, c["der_e"] == base_e ? 4.0 : 5.0)
    @test quiet(() -> perturbation_check(only_e, costs, ids; ratio=9.0)) isa NamedTuple
    @test quiet(() -> perturbation_check(only_e, costs, ids; ratio=9.0, must_move=["der_e"])) isa NamedTuple
    @test_throws ErrorException quiet(() -> perturbation_check(only_e, costs, ids; ratio=9.0, must_move=["der_m"]))

    # A unit that loses dispatch when its own reward grows: rejected.
    perverse(c) = dispatch(6.0, c["der_e"] == base_e ? 4.0 : 3.0)
    @test_throws ErrorException quiet(() -> perturbation_check(perverse, costs, ids; ratio=9.0))

    # A movement inside the locking tolerance is not a response.
    within(c) = dispatch(6.0, c["der_e"] == base_e ? 4.0 : 4.0 + PERTURBATION_MIN_MOVE_KW / 5)
    @test_throws ErrorException quiet(() -> perturbation_check(within, costs, ids; ratio=9.0))

    # A positive cost: the unit must lose dispatch when it becomes dearer.
    dear = Dict("der_m" => 2.0, "der_e" => 1.0)
    cheaper_wins(c) = dispatch(10 * c["der_e"] / (c["der_m"] + c["der_e"]),
                               10 * c["der_m"] / (c["der_m"] + c["der_e"]))
    @test quiet(() -> perturbation_check(cheaper_wins, dear, ids; ratio=9.0, must_move=ids)) isa NamedTuple

    # Misuse is refused, not passed.
    @test_throws ArgumentError quiet(() -> perturbation_check(share, costs, ids; ratio=1.0))
    @test_throws ArgumentError quiet(() -> perturbation_check(share, Dict("der_m" => 0.0, "der_e" => -1.0), ids))
    @test_throws ArgumentError quiet(() -> perturbation_check(share, costs, ids; ratio=9.0, must_move=["other"]))
end

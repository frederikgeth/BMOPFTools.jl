# Runs example scripts from start to finish, so that a change of the package that
# breaks one fails here. A script checks its own results with `@assert`;
# transformer_tests_tutorial.jl recovers the losses and currents of the
# datasheets it starts from. The scripts not listed here are not run by CI.
using Test, BMOPFTools, JuMP, Ipopt

const _EXAMPLE_SCRIPTS = ["transformer_tests_tutorial.jl"]

@testset "Example scripts run" begin
    @testset "$script" for script in _EXAMPLE_SCRIPTS
        path = joinpath(@__DIR__, "..", "examples", script)
        # A module of its own keeps the script's globals out of the test suite.
        sandbox = Module(Symbol(first(splitext(script))))
        completed = redirect_stdout(devnull) do
            Base.include(sandbox, path)
            true
        end
        @test completed
    end
end

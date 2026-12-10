# Isolated environment for the POUNCE engine tests. POUNCE is not registered
# and loads a native library built from its source checkout; see
# docs/src/solvers.md for the setup. From a clone:
#
#   julia --project=test/pounce -e 'using Pkg; Pkg.develop([PackageSpec(path=pwd()), PackageSpec(path=ENV["POUNCE_JL_PATH"])]); Pkg.instantiate()'
#   julia --project=test/pounce test/pounce/runtests.jl
using Test, BMOPFTools, JuMP, Pounce

include(joinpath(@__DIR__, "..", "tolerances.jl"))
include(joinpath(@__DIR__, "..", "pounce_engine_tests.jl"))

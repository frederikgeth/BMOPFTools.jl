# Benchmark suite for BMOPFTools.
#
# Defines `SUITE`, the convention read by PkgBenchmark.jl and
# AirspeedVelocity.jl, and used by benchmark/run.jl. Each stage of the workflow
# is timed on deterministic synthetic feeders of three sizes (benchmark/cases.jl).

using BenchmarkTools
using BMOPFTools, JuMP, Ipopt
import JSON3

isdefined(Main, :BenchmarkCases) || include(joinpath(@__DIR__, "cases.jl"))
using .BenchmarkCases

const SUITE = BenchmarkGroup()

_quiet(f) = redirect_stderr(f, devnull)

function _solved_context(net)
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer)
    JuMP.set_silent(opf_model(ctx))
    optimize_opf!(ctx)
    ctx
end

for (name, n_buses) in pairs(CASE_SIZES)
    group = SUITE[string(name)] = BenchmarkGroup(["$(n_buses) buses"])
    net = synthetic_feeder(n_buses)
    pf_net = synthetic_feeder(n_buses; der_every=0)
    text = JSON3.write(net)

    group["parse"] = @benchmarkable parse_bmopf($text; from_string=true)
    group["analyze"] = @benchmarkable _quiet(() -> analyze($net))
    group["ybus_passive"] = @benchmarkable ybus_passive($net)
    group["build_opf_model"] = @benchmarkable build_opf_model($net; optimizer=Ipopt.Optimizer)
    group["solve_opf"] = @benchmarkable _solved_context($net)
    group["solve_pf"] = @benchmarkable solve_pf($pf_net; solver_options=("print_level" => 0,))
end

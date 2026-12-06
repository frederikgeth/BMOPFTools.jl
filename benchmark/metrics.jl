# Deterministic metrics of the benchmark cases.
#
# Wall time depends on the machine. These quantities do not: the size of the
# model the engine builds, the number of interior-point iterations it takes,
# the optimum it reaches, and the size of the matrices and reports it
# produces. A change in any of them is a change in behavior, which is what a
# regression check can assert on any machine.

# The case generator is one module, shared with benchmarks.jl and the tests.
isdefined(Main, :BenchmarkCases) || include(joinpath(@__DIR__, "cases.jl"))

module BenchmarkMetrics

using BMOPFTools, JuMP, Ipopt
import TOML
using Main.BenchmarkCases

export case_metrics, compare_metrics, load_baseline, BASELINE_PATH, CASE_SIZES

const BASELINE_PATH = joinpath(@__DIR__, "baseline.toml")

# Structural quantities must match exactly; the solver quantities get a band.
const EXACT = ("buses", "opf_variables", "opf_constraints", "ybus_nonzeros",
               "analysis_errors", "analysis_warnings", "opf_status", "pf_status")
const ITERATION_SLACK = (factor = 1.5, extra = 5)
const OBJECTIVE_RTOL = 1e-6

_quiet(f) = redirect_stderr(f, devnull)

"""
    case_metrics(n_buses) -> Dict{String,Any}

Build the standard synthetic feeder with `n_buses` buses, run every stage on
it once, and return the quantities that do not depend on the machine.
"""
function case_metrics(n_buses::Integer)
    net = synthetic_feeder(n_buses)
    report = _quiet(() -> analyze(net))
    ybus = ybus_passive(net)

    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer)
    model = opf_model(ctx)
    JuMP.set_silent(model)
    optimize_opf!(ctx)
    constraints = sum(JuMP.num_constraints(model, F, S)
                      for (F, S) in JuMP.list_of_constraint_types(model); init=0)

    pf = solve_pf(synthetic_feeder(n_buses; der_every=0);
                  solver_options=("print_level" => 0,))

    Dict{String,Any}(
        "buses" => length(net["bus"]),
        "analysis_errors" => length(errors(report)),
        "analysis_warnings" => length(warnings(report)),
        "ybus_nonzeros" => length(ybus.Y.nzval),
        "opf_variables" => JuMP.num_variables(model),
        "opf_constraints" => constraints,
        "opf_status" => string(JuMP.termination_status(model)),
        "opf_iterations" => Int(JuMP.barrier_iterations(model)),
        "opf_objective" => JuMP.objective_value(model),
        "pf_status" => String(pf["termination_status"]),
    )
end

load_baseline(path::AbstractString=BASELINE_PATH) = TOML.parsefile(path)

"""
    compare_metrics(measured, recorded) -> Vector{String}

Describe every way `measured` departs from `recorded`. An empty result means
the case behaves as recorded.
"""
function compare_metrics(measured::AbstractDict, recorded::AbstractDict)
    problems = String[]
    for key in EXACT
        measured[key] == recorded[key] || push!(problems,
            "$key is $(measured[key]), recorded $(recorded[key])")
    end
    allowed = ceil(Int, ITERATION_SLACK.factor * recorded["opf_iterations"]) +
              ITERATION_SLACK.extra
    measured["opf_iterations"] <= allowed || push!(problems,
        "opf_iterations is $(measured["opf_iterations"]), recorded " *
        "$(recorded["opf_iterations"]) (allowed up to $allowed)")
    isapprox(measured["opf_objective"], recorded["opf_objective"]; rtol=OBJECTIVE_RTOL) ||
        push!(problems, "opf_objective is $(measured["opf_objective"]), recorded " *
                        "$(recorded["opf_objective"])")
    problems
end

end # module

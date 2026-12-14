# solve_guidance.jl — what solve_opf and solve_pf tell the user around a solve:
# the optional pre-solve `check` and the `next_steps` of a solve that did not
# succeed.

"""
    CaseCheckError <: Exception

Thrown by [`solve_opf`](@ref) and [`solve_pf`](@ref) with `check=:error` when
[`analyze`](@ref) reports an `ERROR` Finding for the case. The solver is not
called.

Fields:
- `caller::String`: the function that refused to solve;
- `findings::Vector{Finding}`: the `ERROR` Findings, in report order.

Match on the Finding codes in `findings`, not on the message.
"""
struct CaseCheckError <: Exception
    caller::String
    findings::Vector{Finding}
end

function Base.showerror(io::IO, error::CaseCheckError)
    codes = unique(f.code for f in error.findings)
    print(io, error.caller, ": analyze reports ", length(error.findings),
          " ERROR Finding(s) for this case, so it was not solved (check=:error): ",
          join(codes, ", "), ". Inspect them with errors(analyze(net)), or pass ",
          "check=:warn to solve anyway.")
end

const _PRE_SOLVE_CHECK_MODES = (:none, :warn, :error)

# The `check` keyword of `solve_opf` and `solve_pf`. Returns `nothing` for
# `:none`; otherwise runs `analyze` on the case as given, with `config` (the
# caller's `check_config`, so the check matches `analyze(net; config)`), and returns a record
# for `result["check"]`, after warning (`:warn`) or throwing `CaseCheckError`
# (`:error`) when it reports ERROR Findings.
function _pre_solve_check(net::Dict{String,Any}, check::Symbol, t_index::Int,
                          caller::AbstractString; config::Dict=_DEFAULT_CONFIG)
    check in _PRE_SOLVE_CHECK_MODES || throw(ArgumentError(
        "$caller: check must be :none, :warn or :error, got $(repr(check))"))
    check === :none && return nothing
    found = errors(analyze(net; t_index=t_index, config=config))
    if !isempty(found)
        check === :error && throw(CaseCheckError(String(caller), found))
        @warn "$caller: analyze reports $(length(found)) ERROR Finding(s) for this " *
              "case; solving anyway (check=:warn). The result is not trustworthy " *
              "until they are resolved." codes = unique(f.code for f in found)
    end
    return Dict{String,Any}(
        "mode" => string(check),
        "error_codes" => unique([f.code for f in found]),
        "errors" => [Dict{String,Any}("code" => f.code,
                                      "component_type" => string(f.component_type),
                                      "component_id" => f.component_id,
                                      "message" => f.message) for f in found])
end

# Next steps.
#
# `solve_opf` and `solve_pf` attach `result["next_steps"]` when the solver's
# termination status is not a success. Each step is a `Dict` with a stable
# `id` (match on it), a one-line `text` for people and the documentation
# `page` that explains it. The table below is the whole mapping; the OPF result
# reference (`docs/src/results.md`) documents it.

# Termination statuses (as the strings `solve_opf` reports) for which a result
# carries no next steps. `ALMOST_*` statuses already raise a warning at solve
# time and keep their candidate.
const _SOLVE_SUCCESS_STATUSES = ("OPTIMAL", "LOCALLY_SOLVED", "ALMOST_OPTIMAL",
                                 "ALMOST_LOCALLY_SOLVED")

# Statuses in which the objective may be unbounded: the dual is infeasible, or
# the iterates diverged (Ipopt's `Diverging_Iterates` maps to NORM_LIMIT).
const _SOLVE_UNBOUNDED_STATUSES = ("DUAL_INFEASIBLE", "NORM_LIMIT")

# Statuses in which the solver reports the problem as infeasible.
const _SOLVE_INFEASIBLE_STATUSES = ("INFEASIBLE", "LOCALLY_INFEASIBLE",
                                    "ALMOST_INFEASIBLE", "INFEASIBLE_OR_UNBOUNDED")

# `page` is the documentation source file; `url` is its published page (the
# same base URL as the Finding interpretations).
_next_step(id, text, page) = Dict{String,Any}("id" => id, "text" => text, "page" => page * ".md",
                                              "url" => _DOCS_URL * page * "/")

_step_preflight() = _next_step("preflight",
    "Run infeasibility_preflight(net, Finding[]) to look for crossed bounds, " *
    "generation shortfalls and other causes that are visible in the data.",
    "tutorial_infeasibility")
_step_feasibility_opf() = _next_step("feasibility_opf",
    "Solve solve_feasibility_opf(net; optimizer) to see at which buses slack " *
    "currents are needed to satisfy Kirchhoff's current law.",
    "tutorial_infeasibility")
_step_diagnose() = _next_step("diagnose",
    "Pass that result to diagnose_infeasibility(fopf_result, net) for a ranked " *
    "list of buses and their failure modes.",
    "tutorial_infeasibility")
_step_numerics() = _next_step("numerics",
    "The solver stopped without a verdict on feasibility. Check scaling and " *
    "initialization before reading the case as infeasible.",
    "numerical_workflows")
_step_unbounded() = _next_step("unbounded",
    "The objective may be unbounded or the iterates diverged. Check the sign of a " *
    "custom objective and that every variable it rewards has a bound.",
    "objectives")
_step_solver_settings() = _next_step("solver_settings",
    "Check the solver's iteration and time limits and its log (verbose=true).",
    "solvers")

"""
    _solve_next_steps(status::AbstractString) -> Union{Nothing,Vector{Dict{String,Any}}}

The next steps for a solve that ended with termination `status`, or `nothing`
when the status is a success. Infeasible statuses point to the infeasibility
diagnosis. Statuses that suggest an unbounded objective point to the objective,
numerics and solver settings, not to the infeasibility diagnosis. Every other
status points to numerics and solver settings first, then to the infeasibility
diagnosis.
"""
function _solve_next_steps(status::AbstractString)
    status in _SOLVE_SUCCESS_STATUSES && return nothing
    status in _SOLVE_INFEASIBLE_STATUSES &&
        return [_step_preflight(), _step_feasibility_opf(), _step_diagnose()]
    status in _SOLVE_UNBOUNDED_STATUSES &&
        return [_step_unbounded(), _step_numerics(), _step_solver_settings()]
    return [_step_numerics(), _step_solver_settings(), _step_preflight(),
            _step_feasibility_opf(), _step_diagnose()]
end

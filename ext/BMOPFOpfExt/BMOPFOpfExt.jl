"""
    BMOPFOpfExt

Julia package extension that implements the four-wire rectangular current-voltage
(IVR-EN) optimal power flow for BMOPF networks. Loaded automatically when
`JuMP` is present in the calling environment. Ipopt is the default optimizer
when available; callers may pass another JuMP-compatible optimizer explicitly.

## Formulation

The data model is SI. By default the model is built in a per-unit working copy
(`per_unit=true`, see `per_unit.jl`) and results are converted back to SI; with
`per_unit=false` the same code builds the model directly in V, A, Ω, W.

Variables (all rectangular):
- `vr / vi`         — voltage at every bus terminal (grounded terminals are fixed to 0)
- `cr_gnd / ci_gnd` — free earth-injection current at each perfectly grounded terminal
- `cr_fr / ci_fr`   — series current of each line conductor, from → to (the one
                      independent series current per conductor)
- `cr_sw / ci_sw`   — switch current (fixed to zero when open)
- `crd / cid`       — load current (one per coil)
- `crg / cig`       — generator current (one per coil)
- `cri / cii`       — IBR current (one per coil / cyclic pair)
- `cr_src / ci_src` — voltage-source slack current (per phase; optionally bounded)
- `cr_xf / ci_xf`   — two-bus transformer winding current (from- and to-side)
- `cr_nw / ci_nw`   — n-winding transformer current (per winding, per phase leg)
- `tap`             — effective ratio of each transformer with a free tap
- DC-network voltages and currents, when the case declares a DC side

The to-side line series currents `cr_to = −cr_fr`, `ci_to = −ci_fr` are
`AffExpr`s, not variables. The total line current at each end (series +
π-shunt) is likewise an `AffExpr` in `cr_fr`/`ci_fr` and `vr`/`vi`, substituted
directly into KCL and the thermal limits.

KCL sign convention: positive current flows **into** the bus. Every component
builder adds its contribution to the accumulator dicts `(kcl_r, kcl_i)`;
`_enforce_kcl!` then pins `sum == 0` at **every** terminal. At a grounded
terminal the free earth-injection current makes that row a definition of the
current flowing to earth rather than a restriction.

## Build pipeline (solve_opf)

`solve_opf` → `_build_and_solve` runs these stages, each also available through
the public staged API (`build_opf_model`, `enforce_kcl!`, `optimize_opf!`,
`extract_result`):

1. `_prepare_working_net`        — copy, snapshot, normalize, per-unit scale
2. `_new_context`                — index terminals, declare variables, allocate KCL
3. `set_opf_start_values!`       — level-aware nominal start, network-wide phasor
                                   transport solve, Yd/Dy current seeds
4. `add_opf_operational_limits!` — bus voltage, angle, sequence, and unbalance limits
5. `add_opf_device_constraints!` — sources, lines, switches, transformers, shunts,
                                   capacitors, loads, generators, IBRs, DC network,
                                   earth injections; each adds its KCL contribution
6. `set_opf_objective!`          — generation-cost rate (`generation_cost`)
7. `model_hook!` (optional)      — caller's constraints, objective, or injections
8. `_enforce_kcl!`               — nodal balance at every terminal, AC and DC
9. `JuMP.optimize!`, `_extract_results`, `_from_per_unit` — solve and report in SI

`solve_pf` (`pf.jl`) omits stage 4 and the objective, strips operational limits
other than transformer nameplates, and requires determined devices.
`solve_feasibility_opf` (`feasibility_opf.jl`) keeps stage 4, adds elastic KCL
slack currents, and minimizes their squared magnitude in amperes.

## File layout

| File                 | Contents                                                        |
|----------------------|-----------------------------------------------------------------|
| `data_utils.jl`      | Network indexing, magnitude-limit helpers, cones, angle windows |
| `control_curves.jl`  | Piecewise-linear droop curves and the smooth ReLU operators      |
| `variables.jl`       | Variable declarations and start-value initialization             |
| `bus.jl`             | Bus voltage/angle/sequence limits, KCL accumulators             |
| `shunt.jl`           | Standalone shunt admittances                                     |
| `capacitor.jl`       | Fixed capacitor banks                                            |
| `branch.jl`          | Line π model, thermal/apparent-power/angle limits; switches      |
| `transformer.jl`     | Two-bus transformers: YY, center-tap, Yd/Dy, regulators          |
| `nwinding.jl`        | General n-winding transformer (ZB model)                         |
| `load.jl`            | Constant-power, ZIP, and exponential loads (WYE/DELTA)          |
| `generator.jl`       | Generator P/Q boxes and current/apparent-power limits            |
| `source.jl`          | Voltage-source voltage fixing, slack current, P/Q bounds         |
| `ibr.jl`             | Inverter-based resources and their control laws                  |
| `dcnetwork.jl`       | DC buses, branches, loads, sources, converter coupling           |
| `objective.jl`       | Linear-in-power generation-cost-rate objective                   |
| `objectives.jl`      | Composable objective terms (losses, unbalance, control effort)   |
| `results.jl`         | Solution extraction to `Dict{String,Any}`                        |
| `profile.jl`         | Optimization profile of a solved model                           |
| `per_unit.jl`        | Per-unit bases, scaling, and conversion of results back to SI    |
| `core.jl`            | `OpfContext`, staged build API, registries, warm starts          |
| `feasibility_opf.jl` | Elastic KCL-slack diagnostic formulation                         |
| `pf.jl`              | Determined power flow                                            |
| `opti_kron.jl`       | Opti-KRON network-reduction models                               |
| `objective_scaling.jl` | MOI layer dividing the objective by a scale before the solver |
"""
module BMOPFOpfExt

# Imports are explicit, as in the parent package.
import BMOPFTools
using JuMP: JuMP, MOI, @constraint, @expression, @objective, @variable, coefficient,
    fix, name, register, set_lower_bound, set_upper_bound, value
using LinearAlgebra: LinearAlgebra, norm
using SparseArrays: SparseArrays, sparse
import Logging
import SHA
using StatsFuns: log1pexp, logistic

# Look up a currently loaded module by package name, without taking a hard
# dependency on it. Used to report solver-package versions in provenance and to
# find the default optimizer (`_default_optimizer`).
function _loaded_module(name::AbstractString)
    for (pkgid, mod) in Base.loaded_modules
        pkgid.name == name && return mod
    end
    return nothing
end

# Solver identity. `MOI.SolverName` need not equal the Julia package name
# (POUNCE reports "POUNCE" from the package `Pounce`), and more than one
# solver uses Ipopt's option vocabulary. Branch on these tables, not on
# substrings of the solver name, so a new backend is one entry here.
const _SOLVER_PACKAGE_NAMES = Dict{String,String}("POUNCE" => "Pounce")

# Exact `MOI.SolverName`s whose raw options include Ipopt's termination and
# warm-start options with Ipopt's meaning. Each entry is checked by a test
# that the options change the solver's behavior, not only that they are
# accepted (`test/pounce_engine_tests.jl` for POUNCE).
const _IPOPT_OPTION_SOLVERS = ("Ipopt", "POUNCE")

_solver_package_name(solver_name::AbstractString) =
    get(_SOLVER_PACKAGE_NAMES, solver_name, solver_name)

_solver_package_module(solver_name::AbstractString) =
    _loaded_module(_solver_package_name(solver_name))

# Ipopt-vocabulary solver, by exact name.
_uses_ipopt_options(model) = JuMP.solver_name(model) in _IPOPT_OPTION_SOLVERS

# Raw options also reach Ipopt through wrappers that forward them, such as
# ExaModels with NLPModelsIpopt ("… Ipopt … running with ExaModels").
_ipopt_options_reach_solver(model) =
    _uses_ipopt_options(model) || occursin("Ipopt", JuMP.solver_name(model))

include("objective_scaling.jl")
include("data_utils.jl")
include("control_curves.jl")
include("voltage_magnitude.jl")  # shared |U_t − U_ref| variables (uses umag_var)
include("variables.jl")
include("bus.jl")
include("shunt.jl")
include("capacitor.jl")
include("branch.jl")
include("transformer.jl")
include("nwinding.jl")
include("load.jl")
include("generator.jl")
include("unsupplied_islands.jl")
include("source.jl")
include("ibr.jl")
include("dcnetwork.jl")
include("objective.jl")
include("results.jl")
include("profile.jl")
include("per_unit.jl")
include("core.jl")
include("objectives.jl")   # needs OpfContext from core.jl
include("multiperiod.jl")  # staged API + IBR power auxiliaries
include("floating_zones.jl")
include("tie_impedances.jl")
include("weak_zones.jl")
include("marginal_prices.jl")
include("physical_duals.jl")
include("marginal_price_decomposition.jl")
include("voltage_floor.jl")
include("feasibility_opf.jl")
include("pf.jl")
include("opti_kron.jl")
include("global_bound.jl")
include("global_bound_lagrangian.jl")
include("global_bound_full_space.jl")
include("global_bound_verified.jl")

# Default for an `optimizer` keyword that is resolved only when the engine
# creates a model. Distinct from `nothing`, which JuMP accepts as "no optimizer".
struct _DefaultOptimizer end
_resolve_optimizer(optimizer) =
    optimizer isa _DefaultOptimizer ? _default_optimizer() : optimizer

# Local NLP solvers that can solve every model the engine builds, in the order
# the default is taken when no optimizer is passed: the first one loaded wins.
# Each is covered by an engine test (Ipopt throughout, `madnlp_engine_tests.jl`,
# `pounce_engine_tests.jl`). CCOpt is not here: it adds nothing over MadNLP for
# a model without complementarity pairs, and is passed explicitly for one with.
const _DEFAULT_OPTIMIZER_PACKAGES = ("Ipopt", "MadNLP", "Pounce")

function _default_optimizer()
    for name in _DEFAULT_OPTIMIZER_PACKAGES
        mod = _loaded_module(name)
        mod !== nothing && isdefined(mod, :Optimizer) && return getfield(mod, :Optimizer)
    end
    throw(ArgumentError(
        "No default OPF optimizer is available: none of Ipopt, MadNLP or " *
        "POUNCE (Pounce.jl) is loaded. Load one of them (for example " *
        "`using Ipopt`) or pass an explicit JuMP optimizer, for example " *
        "`optimizer=MadNLP.Optimizer` or `optimizer=Gurobi.Optimizer`."))
end

"""
    BMOPFTools.solve_opf(net; optimizer=_default_optimizer(), t_index=1,
        per_unit=true, s_base=1e6, scaling_policy=nothing,
        volt_var_watt_eps=2e-3, softplus=:user_defined, droop_encoding=:softplus,
        droop_pruning=false, build_spec=OpfBuildSpec(), verbose=false, solver_options=(),
        model_hook!=nothing, solution_hook!=nothing,
        marginal_prices=false, duals=false, check=:none,
        check_config) -> Dict

Four-wire rectangular current-voltage (IVR-EN) OPF on a BMOPF network dict.
Minimizes the generation-cost rate subject to the network physics and every
operational limit the case declares. Returns a result dictionary in SI units.

The input is copied (and time-series data snapshotted at `t_index`), then
normalized through the same ingest operations as `parse_bmopf` before unit
conversion. This includes legacy field migration, terminal roles, combined
Yd/Dy leakage, and explicit `no_load_shunt` materialization. Competing
electrical representations raise an `ArgumentError`; the caller's dictionary is
not mutated. Already normalized input is accepted without duplicating shunts or
migration records.

# Keywords
- `per_unit`, `s_base`, `scaling_policy` — working coordinates. The default
  builds the model in per-unit on `s_base` with one voltage base per galvanic
  zone; `per_unit=false` builds it in SI. An explicit `scaling_policy`
  (`OpfScaling`) takes precedence over both.
- `volt_var_watt_eps`, `droop_encoding`, `softplus` — relative smoothing width,
  encoding (`:softplus`, `:quadratic_spline`, `:cubic_spline`, `:swish`,
  `:convex_hull`, or the exact `:complementarity` on solvers with native
  `MOI.Complements` support) and implementation (`:user_defined`, `:builtin`)
  of Volt-var/Volt-watt and DC
  droop curves; see [`build_opf_model`](@ref).
- `droop_pruning` — when `true`, restrict IBR Volt-var/Volt-watt curves to the
  voltage window their monitored quantity's limits allow (exact; off by
  default); see [`build_opf_model`](@ref).
- `build_spec` — custom device builders and coefficient providers.
- `verbose`, `solver_options` — solver log and raw solver attributes
  (`name => value` pairs, applied last).
- `model_hook!(ctx)` — called after the standard model is built and before KCL
  is enforced; `solution_hook!(ctx, result)` — called after the solve, before
  results are converted to SI.
- `marginal_prices` — when `true`, write the marginal prices of power across
  every device coil to `result["marginal_prices"]`, read from the KCL duals as
  in [`opf_marginal_prices`](@ref). `:decomposed` also splits each price into
  its energy, loss, voltage, congestion and device parts.
- `duals` — when `true`, write every supported constraint dual in physical
  units to `result["duals"]`, as [`opf_physical_duals`](@ref) returns them.
- `check` — `:none` (default), `:warn` or `:error`. Unless `:none`, run
  [`analyze`](@ref) on `net` first. With `:warn`, ERROR Findings raise a
  warning and the case is solved anyway; with `:error`, they throw a
  [`CaseCheckError`](@ref) and the solver is not called. Either mode records
  the outcome in `result["check"]` (`mode`, `error_codes`, `errors`).
- `check_config` — the analysis configuration the check passes to
  [`analyze`](@ref) (see [`load_config`](@ref)), so that the check reports the
  same Findings as `analyze(net; config)`. Defaults to the built-in thresholds.
- `global_bound` — `true` or `:estimate` writes an estimate of a lower bound
  on the global optimum to `result["global_bound"]`, read from this solve's
  multipliers as in [`BMOPFTools.bound_opf_global_optimum`](@ref); `:verified`
  asks for the exact-arithmetic path (small models). Off by default and
  experimental. [`profile_solution`](@ref) reports it as optimality evidence,
  not as a certificate. The bound is only as tight as the multipliers: pass
  `solver_options=BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS`
  (see [Global lower bounds](@ref global-bounds)).
- `operability` — `true` runs [`check_operability`](@ref) on the result and
  writes it to `result["operability"]`: whether the solved point is a locally
  isolated solution of the circuit equations with the dispatch held at its
  solved values. A regular Jacobian does not identify the high-voltage
  solution. Off by default. [`profile_solution`](@ref) recomputes the check
  when the result carries this block; [`write_solution`](@ref) does not store
  it. The thresholds come from `check_config`.

In per unit (`per_unit=true`, the default, or any non-SI `scaling_policy`)
with Ipopt, `solve_opf` sets Ipopt's `constr_viol_tol` to `1e-8` (0.01 W at
the default 1 MVA base) instead of Ipopt's absolute default `1e-4` (100 W). An
OPF whose limits pin every decision is a square problem, and when Ipopt stalls
on one it stops once the constraint violation is below `constr_viol_tol` and
reports `LOCALLY_SOLVED`. A `"constr_viol_tol"` in `solver_options` overrides
this default. The tolerance is in per-unit coordinates, so a larger `s_base`
admits proportionally more power (10 W at 1 GVA). SI solves keep Ipopt's
default, which is then in watts and amperes. With an optimizer that does not
take Ipopt's options, the default is skipped with a warning. See
[Zero-degree-of-freedom solves](@ref solver-square-termination).

When the termination status is not a success (`OPTIMAL`, `LOCALLY_SOLVED` or
their `ALMOST_` forms), the result carries `result["next_steps"]`: an ordered
list of `id`/`text`/`page`/`url` records naming the diagnostics to run next, such as
[`infeasibility_preflight`](@ref), [`solve_feasibility_opf`](@ref) and
[`diagnose_infeasibility`](@ref). Match on `id`. See
[OPF result dictionary](@ref).

The result also carries `result["provenance"]`: the fingerprint of the solved
case, the solver and its options, and which objective the `objective` value
belongs to (see [OPF result dictionary](@ref)).

# Formulation
- Voltage variables `vr`/`vi` at every bus terminal, neutral included. A neutral
  floats unless it is listed in `perfectly_grounded_terminals` or sits on a
  voltage-source bus, whose neutral is solidly grounded.
- One series current per line conductor (the to-end current is its negative);
  total end currents add the linecode's π-shunt halves. Thermal limits `i_max`
  apply to the total current at both ends; `s_max` and line angle windows
  (phase conductors only) are optional.
- Loads: constant power, constant current, constant impedance, ZIP, and
  exponential, in WYE, DELTA, or two-terminal SINGLE_PHASE connection.
- Generators and inverter-based resources with P/Q boxes, current and
  apparent-power limits; IBRs additionally support constant power factor,
  Volt-var, Volt-watt, a shared DC link, and a DC network side.
- Transformers: `single_phase` (per-phase YY), `center_tap`, `wye_delta`,
  `delta_wye`, `single_phase_autotransformer`, `open_delta_regulator`, and
  general `n_winding`, with optional continuous tap optimization on the
  two-bus subtypes.
- Standalone shunts and fixed capacitor banks, linear in the voltages.
- A wye-connected device whose terminal map has no neutral is referenced to
  earth (a solidly grounded star).

See the OPF reference (`docs/src/opf.md`) for the equations.
"""
function BMOPFTools.solve_opf(net::Dict{String,Any};
                               optimizer=_default_optimizer(),
                               t_index::Int=1,
                               per_unit::Bool=true,
                               s_base::Float64=1e6,
                               scaling_policy::Union{
                                   BMOPFTools.AbstractOpfScalingPolicy,Nothing}=nothing,
                               volt_var_watt_eps::Float64=2e-3,
                               softplus::Symbol=:user_defined,
                               droop_encoding::Symbol=:softplus,
                               droop_pruning::Bool=false,
                               build_spec::BMOPFTools.OpfBuildSpec=BMOPFTools.OpfBuildSpec(),
                               verbose::Bool=false,
                               solver_options=(),
                               model_hook!::Union{Function,Nothing}=nothing,
                               solution_hook!::Union{Function,Nothing}=nothing,
                               marginal_prices::Union{Bool,Symbol}=false,
                               duals::Bool=false,
                               global_bound::Union{Bool,Symbol}=false,
                               objective_scale=:auto,
                               operability::Bool=false,
                               check::Symbol=:none,
                               check_config::Dict=BMOPFTools._DEFAULT_CONFIG)
    checked = BMOPFTools._pre_solve_check(net, check, t_index, "solve_opf";
                                          config=check_config)
    result = _build_and_solve(net; optimizer=optimizer, t_index=t_index,
                     per_unit=per_unit, s_base=s_base, scaling_policy,
                     problem=:opf, marginal_prices, duals, global_bound,
                     objective_scale,
                     build_spec=build_spec,
                     configure! = m -> begin
                         _configure_pounce_linear_solver!(m)
                         if _is_per_unit_solve(per_unit, scaling_policy)
                             _configure_per_unit_constr_viol!(m, "solve_opf")
                             _configure_ipopt_mu_strategy!(m)
                         end
                     end,
                     build! = build_opf!,
                     relu_eps=volt_var_watt_eps,
                     softplus=softplus, droop_encoding=droop_encoding,
                     droop_pruning=droop_pruning,
                     verbose, solver_options, model_hook!, solution_hook!)
    checked === nothing || (result["check"] = checked)
    # Computed from the SI result and the case alone, like profile_solution.
    operability && (result["operability"] = BMOPFTools.check_operability(net, result;
        t_index, config=check_config))
    return result
end

"""
    build_opf!(ctx; add_objective=true)

Build recipe for the standard generation-cost OPF. With `add_objective=false`
the device model and bounds are built but the generation-cost objective is *not*
set on the model — used by the public `build_opf_model` when a caller (e.g. a
multi-period wrapper) will assemble and set a combined objective itself. The
per-recipe cost is still recoverable via `generation_cost(ctx)`.
"""
function build_opf!(ctx::OpfContext; add_objective::Bool=true)
    # Warm-start: set phase-angle-correct initial values so Ipopt can find
    # the physical (high-voltage) solution without a load-flow pre-solve.
    BMOPFTools.set_opf_start_values!(ctx)

    # Hard operational voltage and bus-limit bounds.
    BMOPFTools.add_opf_operational_limits!(ctx)

    # Source + all device constraints and their KCL contributions.
    BMOPFTools.add_opf_device_constraints!(ctx)

    # Objective: minimize total generation cost.
    add_objective && BMOPFTools.set_opf_objective!(ctx)
end

include("precompile.jl")

end # module BMOPFOpfExt

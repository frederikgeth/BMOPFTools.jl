# Feasibility OPF — elastic slack-current formulation.
#
# Identical to solve_opf except:
#   1. A free slack current (cs_r, cs_i) is added at every ungrounded bus
#      terminal (source-bus phases included) and injected directly into KCL.
#      This lets those KCL equations absorb residual current; it does not relax
#      the remaining hard constraints or guarantee NLP feasibility/convergence.
#   2. The objective minimizes the L2² norm of all slack injections rather
#      than generation cost, with a documented transformer tie-break term.
#
# Interpretation: at a converged local solution, non-zero slacks indicate where
# that relaxed point uses residual current. This is a local diagnostic, not a
# proof that the original feasible set is empty. Pass the result to
# diagnose_infeasibility() for a ranked, classified breakdown.

"""
    BMOPFTools.solve_feasibility_opf(net; optimizer, t_index,
        softplus=:user_defined, droop_encoding=:softplus, droop_pruning=false,
        build_spec=OpfBuildSpec(), v_floor_pu=nothing) -> Dict

Feasibility-relaxed four-wire IVR-EN OPF. Adds an elastic slack current
injection (the nodal current residual) at every bus terminal that is not
perfectly grounded and uses ∑ |sₖ|² (L2² over all slack terminals) as its
primary objective, plus the documented transformer degeneracy tie-break.

The penalty is measured on the physical slack current in amperes in either unit
system (the slack variables are amperes; a per-unit KCL row receives
`cs / I_base`), so where the slack lands, and how far it converges, does not
depend on `per_unit`.

The model retains [`solve_opf`](@ref)'s **non-KCL hard constraints** — voltage
bounds, bus/line angle limits, and device limits — while the nodal-current
variables enlarge the feasible set by relaxing **KCL** (so the relaxed set
contains the original one, unless `v_floor_pu` is set; see below). They can absorb residual
current wherever they are present, but cannot reconcile mutually contradictory
hard constraints or guarantee convergence of the nonconvex NLP.

**Start and voltage branch.** The default start is the flat nominal start
(each bus at its voltage level's nominal magnitude), which favors the
high-voltage branch near collapse; it does not guarantee it, and past the nose
the problem without a lower voltage bound may not converge.
Verify a returned point against the original equations, e.g. with
[`profile_solution`](@ref) and [`diagnose_infeasibility`](@ref).

**Optional study floor (`v_floor_pu`, off by default).** With
`v_floor_pu = x`, a bus that declares no lower voltage bound (`v_min`,
`vpn_min`, `vpp_min` or `vpos_min`) gets a floor of `x · V_base` on every
phase-to-phase magnitude if it has two or more phase terminals, or on the
phase-to-neutral magnitude (phase-to-earth without a neutral) if it has one.
`V_base` is the bus's classic per-unit voltage base, so the floor is the same
number of volts in SI and per unit; on a three-phase wye bus it is `x/√3` of
the line-to-line nominal. **The floor changes the feasible set**: `V_base` is a
coordinate scale, not an operating limit, so the floor can exclude valid
operating points (a divider whose solution is 0.4 pu, an island fed by its own
lower-voltage source), and the relaxed set then no longer contains the original
feasible set. A declared bound is never tightened. The result's
`"voltage_floor"` entry records the definition, the floored magnitudes (in
volts) and those whose solution sits on the floor; at such a solution the
residual measures infeasibility within the floored window, not the distance to
the nearest power flow, and [`profile_solution`](@ref) raises
`W.SOL.VOLTAGE_FLOOR_ACTIVE`.

**Solver settings.** With Ipopt, the solve switches off Ipopt's early
"acceptable" termination (`acceptable_iter = 0`, `acceptable_tol = 1e-8`) and,
in per unit, sets `constr_viol_tol` to `1e-8` instead of Ipopt's absolute
`1e-4`, as [`solve_opf`](@ref) does: otherwise a KCL row could be left
violated by up to `1e-4` of its current base on top of the reported slack.
`solver_options` override these settings; with an optimizer that does not take
Ipopt's options they are skipped with a warning.

For a converged solve, non-zero residuals localize and quantify where that local
relaxed point pays to violate KCL. They do not certify that the original problem
has no zero-residual solution elsewhere. The raw `"objective"` is the squared
slack norm in A² (plus the documented transformer tie-break); use the SI-valued `"slack_injections"` and
`"total_slack_magnitude_A"` fields for physical interpretation. Pass the result
to [`BMOPFTools.diagnose_infeasibility`](@ref) for a ranked breakdown.
A constant-power load or a fixed injection that has no supply, or whose current has no
way back, raises an `ArgumentError` if no upper voltage limit holds its part of the
network: the slack current would vanish as the voltage grows without limit.
`build_spec` follows the same ownership contract as `solve_opf`; custom terminal
injections participate in the KCL equation relaxed by the elastic current.
For cases with Volt-var/Volt-watt profiles, `droop_encoding` selects the smooth
surrogate of each kink (`:softplus` by default, `:quadratic_spline`,
`:cubic_spline`, `:swish`), or the exact law (`:complementarity`, on solvers
with native `MOI.Complements` support); see [`build_opf_model`](@ref).
`droop_pruning=true` restricts the IBR curves to their voltage windows, as in
`build_opf_model`; the voltage limits stay hard here, so the windows hold.
`softplus=:user_defined` uses the stable
registered nonlinear operator. Pass `softplus=:builtin` explicitly for current
DiffOpt nonlinear wrappers; the built-in softplus expression has a narrower
overflow-safe range. `softplus=:swish` is the legacy spelling of
`droop_encoding=:swish`, a native `logistic`-based encoding on backends that
support that primitive; Swish is solver-specific and does not preserve
softplus's monotonicity or convexity.
"""
function BMOPFTools.solve_feasibility_opf(net::Dict{String,Any};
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
                                           v_floor_pu::Union{Real,Nothing}=nothing,
                                           objective_scale=:auto)
    floor_pu = _check_v_floor(v_floor_pu)
    # cs_r/cs_i are created inside build! and read again in extract!; share them
    # across the two hooks via this closed-over scratch dict.
    slack = Dict{Symbol,Any}()
    _build_and_solve(net; optimizer=optimizer, t_index=t_index,
                     per_unit=per_unit, s_base=s_base, scaling_policy,
                     relu_eps=volt_var_watt_eps,
                     softplus=softplus, droop_encoding=droop_encoding,
                     droop_pruning=droop_pruning,
                     build_spec=build_spec,
                     problem=:feasibility_opf, objective_scale,
                     configure! = m -> _configure_feasibility!(m;
                         per_unit=_is_per_unit_solve(per_unit, scaling_policy)),
                     build! = ctx -> build_feasibility!(ctx, slack;
                                                        v_floor_pu=floor_pu),
                     extract! = (ctx, result) -> extract_feasibility!(ctx, result, slack),
                     verbose, solver_options, model_hook!, solution_hook!,
                     v_floor_pu=floor_pu)
end

# Switch off Ipopt's "acceptable level" termination (issue #556). Ipopt stops
# early after `acceptable_iter` consecutive iterates (default 15) that meet
# all of its acceptable criteria, and only some of those are tightened by
# `acceptable_tol`; the unscaled constraint-violation criterion
# (`acceptable_constr_viol_tol`, default 1e-2) stays loose. `acceptable_iter =
# 0` disables that path; `acceptable_tol` is kept at the regular tolerance as
# well. This does not make LOCALLY_SOLVED mean the regular tolerances were met
# in general: on a square problem (as many equality constraints as free
# variables) Ipopt has a separate exit, Feasible_Point_Found, taken once the
# constraint violation is below `constr_viol_tol` (default 1e-4), and Ipopt.jl
# reports that as LOCALLY_SOLVED too (#561). The slack variables keep this
# problem from being square, but the reported slack norm, not the status, is
# the evidence that Kirchhoff's current law holds. In per unit the absolute
# `constr_viol_tol` is also tightened, as for `solve_opf` (see
# `_PER_UNIT_CONSTR_VIOL_TOL`): a KCL row may otherwise be left violated by
# up to 1e-4 of its current base on top of the reported slack. All options are
# set before the caller's `solver_options`, which therefore override them.
# Set for solvers with Ipopt's option vocabulary (`_IPOPT_OPTION_SOLVERS`, or
# a wrapper forwarding raw options to Ipopt); skipped with a warning for any
# other optimizer instead of erroring on an unsupported attribute.
function _configure_feasibility!(model; per_unit::Bool=false)
    if _ipopt_options_reach_solver(model)
        JuMP.set_optimizer_attribute(model, "acceptable_iter", 0)
        JuMP.set_optimizer_attribute(model, "acceptable_tol", 1e-8)
        per_unit && JuMP.set_optimizer_attribute(
            model, "constr_viol_tol", _PER_UNIT_CONSTR_VIOL_TOL)
    else
        @warn "solve_feasibility_opf: skipping the Ipopt-vocabulary " *
              "acceptable-termination" * (per_unit ? " and per-unit `constr_viol_tol`" : "") *
              " settings — solver is $(JuMP.solver_name(model)). " *
              "Consider disabling its own early-acceptance heuristics" *
              (per_unit ? " and tightening its absolute feasibility tolerance" : "") *
              " via `solver_options` for accurate residuals."
    end
end

"""
    build_feasibility!(ctx, slack; v_floor_pu=nothing)

Build recipe for the elastic slack-current feasibility OPF. Stores the slack
variable dicts in `slack[:cs_r]` / `slack[:cs_i]` for `extract_feasibility!`.
`v_floor_pu` adds the optional study voltage floor on the buses the
working network was stamped with (see `voltage_floor.jl`).
"""
function build_feasibility!(ctx::OpfContext, slack::Dict{Symbol,Any};
                            v_floor_pu::Union{Float64,Nothing}=nothing)
    model = ctx.model; working = ctx.net; vars = ctx.vars
    bus_terminals = ctx.bus_terminals; grounded = ctx.grounded
    kcl_r = ctx.kcl_r; kcl_i = ctx.kcl_i

    # Use level-aware start values so that LV buses are initialized at ~250 V
    # rather than at the source voltage (~6350 V). When a case lacks useful
    # voltage bounds, this reduces attraction to a degenerate high-voltage local
    # minimum; it is an initialization heuristic, not a convergence guarantee.
    _run_opf_stage!(ctx, :start_values, () -> begin
        _set_level_aware_start_values!(vars, working, bus_terminals, grounded)
        transport = _set_topology_aware_voltage_start_values!(
            vars, working, bus_terminals, grounded; bases=ctx.bases)
        _set_yd_dy_start_values!(
            vars, working, grounded; set_voltage_starts=false)
        state = BMOPFTools.extension_state!(ctx, :BMOPFToolsInitialization)
        state[:phasor_transport] = transport
    end; required=(:variables,))

    # Bound parity with solve_opf: the feasibility model carries the same
    # non-KCL hard constraints (voltage bounds, bus limits, line/bus angle limits,
    # and device limits). Its feasible set is larger only because the free nodal
    # residual (cs_r, cs_i) relaxes KCL below. Voltages still respect their hard
    # bounds; contradictory remaining hard constraints can still be infeasible.
    BMOPFTools.add_opf_operational_limits!(ctx)
    # Optional study floor on buses with no declared lower bound (#562).
    _add_voltage_floor!(ctx, v_floor_pu)

    BMOPFTools.add_opf_device_constraints!(ctx)

    # ── Slack current injections ──────────────────────────────────────────────
    # One (cs_r, cs_i) pair per KCL node. Grounded terminals are excluded
    # (vr=vi=0 already fixed). Source-bus phase terminals DO receive a slack
    # variable; the voltage source's own free current already balances KCL
    # there, so the penalty drives that slack to zero.
    #
    # The slack variables are PHYSICAL currents in amperes in either unit system,
    # entering a per-unit KCL row as cs / I_base[b]. The objective is then the
    # same Σ|cs|² (A²) in SI and per-unit, so both localize alike, and the
    # variables keep their SI conditioning. Weighting per-unit slack variables
    # instead failed both ways: (I_base/I_ref)² left a milliampere residual far
    # below the solver tolerance (feasible cases stopped with ~mA of slack),
    # and I_base² made the Hessian entries ~1e7 on LV buses, so restoration
    # failed on cases that SI solves.
    bases = ctx.bases
    amp_scale(bus) = bases === nothing ? 1.0 :
        Float64(get(bases.i_base, String(bus), 1.0))

    cs_r = Dict{Tuple{String,String}, JuMP.VariableRef}()
    cs_i = Dict{Tuple{String,String}, JuMP.VariableRef}()

    slack_nodes = [key for key in _ordered_terminals(bus_terminals)
                   if !(key in grounded) && haskey(kcl_r, key)]
    for key in slack_nodes
        bid, t = key
        inv_ib = 1.0 / amp_scale(bid)
        cs_r[key] = @variable(model, base_name = "cs_r_$(bid)_$(t)")
        cs_i[key] = @variable(model, base_name = "cs_i_$(bid)_$(t)")
        JuMP.add_to_expression!(kcl_r[key], inv_ib, cs_r[key])
        JuMP.add_to_expression!(kcl_i[key], inv_ib, cs_i[key])
    end

    slack[:cs_r] = cs_r
    slack[:cs_i] = cs_i

    # ── Objective: minimize L2² of all slack injections ───────────────────────
    # A tiny linear term (−1e-6 × delta-side cr_xf) breaks the sign/circulation
    # degeneracy of Yd/Dy transformers: both current branches (and any uniform
    # delta loop current) give identical slack for passive transformers with
    # resistive loads.  The coefficient must stay ≪ 1 so the tie-break cannot
    # compete with the slack L2² term or reward circulating current — it merely
    # selects the physical branch when both are equally feasible.
    #
    # The penalty is on the slack variables, which are already in amperes.
    slack_obj = JuMP.QuadExpr()
    for key in slack_nodes
        JuMP.add_to_expression!(slack_obj, 1.0, cs_r[key], cs_r[key])
        JuMP.add_to_expression!(slack_obj, 1.0, cs_i[key], cs_i[key])
    end
    xfmr_dict = get(working, "transformer", Dict())
    cr_xf = vars[:cr_xf]
    for subtype in ("wye_delta", "delta_wye")
        wye_is_from = (subtype == "wye_delta")
        # The unobservable state is the delta circulation current — a uniform loop
        # current that adds equally to all delta arm currents without affecting
        # terminal voltages or wye-side KCL.  Penalize the delta-side phase currents
        # to break this degeneracy.  For Yd the delta is the to-side; for Dy it is
        # the from-side.
        side_del = wye_is_from ? "to" : "fr"
        for (tid, xfmr) in _ordered(get(xfmr_dict, subtype, Dict()))
            tm_del = Vector{String}(wye_is_from ?
                get(xfmr, "terminal_map_to",   String[]) :
                get(xfmr, "terminal_map_from", String[]))
            # Same physical tie-break in either unit system: −1e-6 per ampere
            # of the SI objective.
            b_del = String(get(xfmr, wye_is_from ? "bus_to" : "bus_from", ""))
            tie = -1e-6 * amp_scale(b_del)
            for k in 1:length(tm_del)
                JuMP.add_to_expression!(slack_obj, tie, cr_xf[(tid, side_del, k)])
            end
        end
    end
    _run_opf_stage!(ctx, :objective,
        () -> @objective(model, Min, slack_obj);
        required=(:device_physics,))
end

"""
    extract_feasibility!(ctx, result, slack)

Post-solve hook: append the feasibility-specific result keys (`slack_injections`,
`total_slack_magnitude_A`, `is_feasibility_opf`) using the slack variables saved
by `build_feasibility!`. Runs before per-unit unwrapping, exactly as before.
"""
function extract_feasibility!(ctx::OpfContext, result::Dict{String,Any},
                              slack::Dict{Symbol,Any})
    model = ctx.model
    cs_r = slack[:cs_r]::Dict{Tuple{String,String}, JuMP.VariableRef}
    cs_i = slack[:cs_i]::Dict{Tuple{String,String}, JuMP.VariableRef}

    solved = JuMP.termination_status(model) in (JuMP.MOI.LOCALLY_SOLVED,
                                                 JuMP.MOI.OPTIMAL,
                                                 JuMP.MOI.ALMOST_LOCALLY_SOLVED) &&
             JuMP.result_count(model) >= 1 &&
             JuMP.primal_status(model) != JuMP.MOI.NO_SOLUTION
    val(v) = solved ? JuMP.value(v) : NaN

    # Slack injection results — keyed by bus then terminal
    slack_by_bus = Dict{String,Any}()
    for (bid, terminals) in ctx.bus_terminals
        t_slacks = Dict{String,Any}()
        for t in terminals
            key = (bid, t)
            haskey(cs_r, key) || continue
            # The variables are in amperes; report them in working units so the
            # per-unit unwrapping (× I_base) restores amperes, as for every
            # other current.
            ib  = ctx.bases === nothing ? 1.0 :
                Float64(get(ctx.bases.i_base, String(bid), 1.0))
            csr = val(cs_r[key]) / ib
            csi = val(cs_i[key]) / ib
            t_slacks[t] = Dict{String,Any}(
                "cs_r"   => csr,
                "cs_i"   => csi,
                "cs_mag" => sqrt(csr^2 + csi^2),
            )
        end
        isempty(t_slacks) || (slack_by_bus[bid] = t_slacks)
    end

    total_sq = sum(
        v["cs_mag"]^2
        for td in values(slack_by_bus) for v in values(td);
        init = 0.0
    )

    result["slack_injections"]        = slack_by_bus
    result["total_slack_magnitude_A"] = sqrt(total_sq)
    result["is_feasibility_opf"]      = true
end

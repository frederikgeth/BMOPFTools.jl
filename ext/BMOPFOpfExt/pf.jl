# Power flow — determined four-wire IVR-EN nodal solve.
#
# A power flow is the same physics as solve_opf / solve_feasibility_opf with two
# deliberate omissions that make it a *determined* problem rather than an
# optimization:
#
#   1. NO operational bounds on AC buses, lines, switches, transformers,
#      generators or the voltage source: voltage and bus limits, current and
#      thermal limits, line angle windows, and the source's P/Q box. The power
#      flow solves the network as-is and reports whatever currents and voltages
#      result; limit violations are a separate validation concern. This mirrors
#      PowerModels `build_pf_iv` (variable_*(bounded=false)).
#      Some inequalities ARE kept: an IBR's P/Q box, DC-link power range,
#      Volt-watt cap and minimum power factor (its capability and control
#      laws), and the voltage bands of a DC bus (see
#      `_strip_operational_limits!`).
#      Transformer nameplates (`s_rating`, n_winding `s_max`) are built for
#      reporting only: the coil power is computed and returned against its
#      rating, but not capped, so an overloaded case solves and reports the
#      overload (`solution_check` raises E.SOL.THERMAL_VIOLATION).
#   2. NO objective (Min 0). The voltage source fixes the slack-bus voltages and
#      supplies the free swing current; constant-power loads/generators/IBRs
#      and exact KCL then fully determine the nodal state.
#
# Because generators in this model are P/Q *ranges* (p_min..p_max), they would
# leave the system underdetermined under no objective. A power flow therefore
# requires every generator to be a fixed setpoint (p_min==p_max, q_min==q_max);
# a non-degenerate range is rejected with a clear error. Volt-var controls fix Q
# as a function of voltage, but Volt-watt only caps P; a profile alone does not
# determine active dispatch under the zero objective.

"""
    BMOPFTools.solve_pf(net; optimizer=_default_optimizer(), t_index=1,
                        per_unit=true, s_base=1e6,
                        softplus=:user_defined, droop_encoding=:softplus,
                        build_spec=OpfBuildSpec(),
                        v_floor_pu=nothing) -> Dict

Determined four-wire rectangular current-voltage (IVR-EN) power flow on a BMOPF
network dict.

Same device models as [`solve_opf`](@ref) with **no objective** and operational
bounds removed — the network's physics (fixed source voltages + constant-power
injections + exact KCL) fully determine the solution. Device current/thermal
limits, transformer nameplates, AC voltage bounds, line angle-difference windows
and the P/Q bounds of a voltage source are not imposed; use `solve_opf` when
limits must be enforced. An IBR's P/Q bounds, DC-link power range
(`p_dc_min`/`p_dc_max`) and control laws, and the voltage bounds of a `dc_bus`,
are kept.

**Transformer loading is reported.** A transformer's nameplate (`s_rating`, or
an `n_winding` winding's `s_max`) is not a cap here, since loading beyond
nameplate is a normal operating state (IEC 60076-1 §5.1.4, IEC 60076-7). Each
coil's apparent power and its share of the nameplate are returned as `s` and
`s_max` in the transformer's result, and [`solution_check`](@ref) reports a coil
above its share as `E.SOL.THERMAL_VIOLATION`.

**Start and voltage branch.** A power flow near voltage collapse has a
high-voltage and a low-voltage root. The default start is the flat nominal start
(each bus at its voltage level's nominal magnitude), which favors the
high-voltage root but does not guarantee it; a start near the low root can reach
it. Verify a returned point against the original equations (e.g.
[`profile_solution`](@ref)) rather than assuming which root it is.

**Optional study floor (`v_floor_pu`, off by default).** With `v_floor_pu = x`,
a bus that declares no lower voltage bound (`v_min`, `vpn_min`, `vpp_min` or
`vpos_min`) keeps every phase-to-phase magnitude (or, on a single-phase bus, its
phase-to-neutral or phase-to-earth magnitude) at or above `x · V_base`, with
`V_base` the bus's classic per-unit voltage base (the same volts in SI and per
unit; `x/√3` of the line-to-line nominal on a three-phase wye bus). **The floor
changes the feasible set**: `V_base` is a coordinate scale, not an operating
limit, so a valid power flow below it (a resistive divider at 0.4 pu, an island
energized by its own lower-voltage source, a lateral whose base is propagated
from a winding rating) then returns `LOCALLY_INFEASIBLE`. Nor does it reliably
select the high root: from a start near the low root the solver can still stop
there, reporting infeasibility. Declared bounds are still not enforced, so a bus
that declares one gets no floor. The result's `"voltage_floor"` entry records
the definition, the floored magnitudes and any that sit on the floor;
[`profile_solution`](@ref) raises `W.SOL.VOLTAGE_FLOOR_ACTIVE` for those and
`E.SOL.VOLTAGE_FLOOR_VIOLATION` for a magnitude materially below it.

A load or a fixed injection on a part of the network that nothing supplies is
refused with an `ArgumentError` that names the buses and devices, unless
`model_hook!` or `build_spec` changes the model
(see [Parts of the network without a supply](@ref howto-unsupplied-islands)).

Generators must be specified as **fixed setpoints** (`p_min == p_max` and
`q_min == q_max`); a non-degenerate P/Q range is rejected, since a power flow has
no objective to select a dispatch within the range.

IBR `s_max` ratings are retained as the per-phase base of `S_MAX`/`VAR_MAX`
controller curves, but their apparent-power constraints are omitted. Volt-var
still imposes its reactive-power equality, and Volt-watt still imposes its
active-power cap. A Volt-watt cap alone does not determine active dispatch;
provide fixed active-power setpoints for a determined case, or use `solve_opf`
with an explicit dispatch objective.

In per unit (`per_unit=true`, the default) with Ipopt, `solve_pf` sets
Ipopt's `constr_viol_tol` to `1e-8` (0.01 W at the default 1 MVA base) instead
of Ipopt's absolute default `1e-4` (100 W). A power flow is a square problem,
and when Ipopt stalls on one it stops once the constraint violation is below
`constr_viol_tol` and reports `LOCALLY_SOLVED`. A
`"constr_viol_tol"` in `solver_options` overrides this default. The tolerance is in per-unit
coordinates, so a larger `s_base` admits proportionally more power (10 W at
1 GVA). SI solves keep Ipopt's default, which is then in watts and amperes.

The result dict has the same structure as `solve_opf` (`bus`, `line`, `load`,
`generator`, `transformer`, `voltage_source`, …) plus `is_power_flow == true`.
Custom ownership follows the same `build_spec` contract, after the private
power-flow working copy has had operational limit fields removed.
For cases with Volt-var/Volt-watt profiles, `droop_encoding` selects the smooth
surrogate of each kink (`:softplus` by default, `:quadratic_spline`,
`:cubic_spline`, `:swish`;
see [`build_opf_model`](@ref)), and `volt_var_watt_eps` its smoothing width
relative to the mean breakpoint voltage, as in [`solve_opf`](@ref).
`softplus=:user_defined` uses the stable
registered nonlinear operator. Pass `softplus=:builtin` explicitly for current
DiffOpt nonlinear wrappers; the built-in softplus expression has a narrower
overflow-safe range. `softplus=:swish` is the legacy spelling of
`droop_encoding=:swish`, a native `logistic`-based encoding on backends that
support that primitive; Swish is solver-specific and does not preserve
softplus's monotonicity or convexity.
"""
function BMOPFTools.solve_pf(net::Dict{String,Any};
                              optimizer=_default_optimizer(),
                              t_index::Int=1,
                              per_unit::Bool=true,
                              s_base::Float64=1e6,
                              scaling_policy::Union{
                                  BMOPFTools.AbstractOpfScalingPolicy,Nothing}=nothing,
                              softplus::Symbol=:user_defined,
                              droop_encoding::Symbol=:softplus,
                              volt_var_watt_eps::Float64=2e-3,
                              build_spec::BMOPFTools.OpfBuildSpec=BMOPFTools.OpfBuildSpec(),
                              verbose::Bool=false,
                              solver_options=(),
                              model_hook!::Union{Function,Nothing}=nothing,
                              solution_hook!::Union{Function,Nothing}=nothing,
                              v_floor_pu::Union{Real,Nothing}=nothing,
                              objective_scale=:auto,
                              check::Symbol=:none,
                              check_config::Dict=BMOPFTools._DEFAULT_CONFIG)
    droop_encoding === :convex_hull && throw(ArgumentError(
        "droop_encoding=:convex_hull relaxes each droop law to a set, which " *
        "does not determine a power flow; use :softplus, :quadratic_spline or " *
        ":cubic_spline"))
    floor_pu = _check_v_floor(v_floor_pu)
    scaled = _is_per_unit_solve(per_unit, scaling_policy)
    checked = BMOPFTools._pre_solve_check(net, check, t_index, "solve_pf";
                                          config=check_config)
    result = _build_and_solve(net; optimizer=optimizer, t_index=t_index,
                     per_unit=per_unit, s_base=s_base, scaling_policy,
                     problem=:power_flow, objective_scale,
                     softplus=softplus, droop_encoding=droop_encoding,
                     relu_eps=volt_var_watt_eps,
                     build_spec=build_spec,
                     configure! = scaled ? (m -> _configure_per_unit_constr_viol!(m, "solve_pf")) : nothing,
                     build! = ctx -> build_pf!(ctx; v_floor_pu=floor_pu),
                     extract! = (ctx, result) -> (result["is_power_flow"] = true; nothing),
                     verbose, solver_options, model_hook!, solution_hook!,
                     v_floor_pu=floor_pu)
    checked === nothing || (result["check"] = checked)
    return result
end

"""
    build_pf!(ctx; v_floor_pu=nothing)

Build recipe for the determined power flow: strip operational limits, warm-start,
require fixed generator setpoints, add the device constraints, and set a trivial
(feasibility) objective. No declared voltage/bus/current bounds are added; with
`v_floor_pu`, the optional study voltage floor is (see `voltage_floor.jl`).
"""
function build_pf!(ctx::OpfContext; v_floor_pu::Union{Float64,Nothing}=nothing)
    # ctx.net is the engine's private working copy (snapshot + per-unit already
    # applied), so removing limit fields here cannot affect the caller's dict.
    _strip_operational_limits!(ctx.net)
    # Transformer nameplates are reported, not imposed.
    ctx.model.ext[_RATINGS_REPORT_ONLY] = true

    BMOPFTools.set_opf_start_values!(ctx)

    _validate_pf_generators(ctx.net)
    _validate_pf_ibrs(ctx.net)
    _validate_pf_dc_sources(ctx.net)

    # Device constraints only — no _add_voltage_and_bus_bounds!. The optional
    # study floor (#562) is added only when the caller asks for it.
    _add_voltage_floor!(ctx, v_floor_pu)
    BMOPFTools.add_opf_device_constraints!(ctx)

    # The checks above read the case. A coefficient provider can still replace
    # a fixed bound with a different number or a live parameter while the model
    # is built, so determinacy is confirmed once more on the rows actually
    # stamped.
    _validate_pf_resolved_dispatch(ctx)

    # Feasibility objective: the equations fully determine the state.
    _run_opf_stage!(ctx, :objective,
        () -> @objective(ctx.model, Min, 0.0);
        required=(:device_physics,))
end

# Limit fields removed for a pure power flow. Line angle windows and source P/Q
# boxes are removed separately, by collection. IBR s_max also parameterizes
# controller curves, so it is retained and its constraint is skipped by the
# IBR builder for the power-flow recipe.
const _PF_LIMIT_FIELDS = ("i_max", "i_max_from", "i_max_to", "s_max")

"""
    _strip_operational_limits!(net)

Delete current/thermal/apparent-power limit fields from components and
linecode in the (private working) network — including inline `line` limits
(which override the linecode's), line angle windows (`va_diff_min`/`va_diff_max`),
`voltage_source` P/Q boxes and `dc_branch` `i_max`/`p_max` — so the power
flow omits those operational limits. IBR `s_max` is retained as a controller
normalization parameter; the IBR builder skips its apparent-power constraint.
AC voltage and bus bounds (including a bus's own angle window) are never added
by `build_pf!`, so they need no stripping. DC bus voltage bounds are kept: equal
bounds are a voltage reference, and a finite band can supply the reference of an
otherwise floating DC group. Transformer `s_rating` and `n_winding`
winding `s_max` are kept: `build_pf!` builds them report-only, so the result
carries each coil's loading against its nameplate.
"""
function _strip_operational_limits!(net::Dict{String,Any})
    # linecodes carry line thermal limits (i_max)
    for (_, lc) in get(net, "linecode", Dict())
        lc isa Dict || continue
        for f in _PF_LIMIT_FIELDS
            delete!(lc, f)
        end
    end

    # flat component collections: line (inline limits override the linecode's),
    # switch, generator
    for coll in ("line", "switch", "generator")
        for (_, comp) in get(net, coll, Dict())
            comp isa Dict || continue
            for f in _PF_LIMIT_FIELDS
                delete!(comp, f)
            end
        end
    end

    # Keep IBR s_max: S_MAX/VAR_MAX droop laws use it as a rating base even
    # when the apparent-power constraint is disabled. Only strip current caps.
    for (_, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        for f in ("i_max", "i_max_from", "i_max_to")
            delete!(inv, f)
        end
    end

    # A line's angle window is an operating limit declared on the line only; a
    # linecode has no such field.
    for (_, line) in get(net, "line", Dict())
        line isa Dict || continue
        for f in ("va_diff_min", "va_diff_max")
            delete!(line, f)
        end
    end

    # The voltage source is the swing: its voltages are fixed and its P and Q
    # are outputs, so its P/Q box is a connection limit. (Two sources holding the
    # same terminals are not determined: only their total is an output.
    # Validation reports a second source as W.SPEC.N_SOURCES.) On generators, IBRs and
    # DC sources the same fields are the dispatch setpoint and are kept.
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa Dict || continue
        for f in ("p_min", "p_max", "q_min", "q_max")
            delete!(vs, f)
        end
    end

    # DC branches carry their own limit fields (i_max, p_max).
    for (_, br) in get(net, "dc_branch", Dict())
        br isa Dict || continue
        for f in ("i_max", "p_max")
            delete!(br, f)
        end
    end

    # transformers are nested one level by subtype
    for (_, subdict) in get(net, "transformer", Dict())
        subdict isa Dict || continue
        for (_, xfmr) in subdict
            xfmr isa Dict || continue
            for f in _PF_LIMIT_FIELDS
                delete!(xfmr, f)
            end
            # n_winding ratings live per winding, one level further down. A
            # winding's `i_max` is a current limit like any other and is
            # removed; its `s_max` is the nameplate, kept so that its coil power
            # is reported (built report-only, like `s_rating`).
            ws = get(xfmr, "windings", nothing)
            for w in (ws isa AbstractVector ? ws : ())
                w isa AbstractDict && delete!(w, "i_max")
            end
        end
    end

    return nothing
end

"""
    _validate_pf_generators(net)

Throw an `ArgumentError` if any generator has a non-degenerate active or reactive
power range (`p_min != p_max` or `q_min != q_max`). A power flow has no objective
to select a point within a range, so generators must be fixed setpoints.
"""
# One side of a fixed setpoint: both bounds present, ONE ENTRY PER COIL, and
# equal. A missing, short, or one-sided bound leaves a coil's power free, which
# a power flow (no objective) cannot resolve — it would return wherever the
# start point happened to lead.
function _require_fixed_setpoint(owner, label, lo, hi, ncoils::Int)
    (length(lo) == ncoils && length(hi) == ncoils && ncoils > 0) || throw(ArgumentError(
        "$owner: solve_pf requires $(label)_min and $(label)_max with one " *
        "entry for each of its $ncoils coil(s) and $(label)_min == $(label)_max. " *
        "A power flow has no objective to choose a dispatch, so a missing, " *
        "short, or one-sided bound leaves the operating point undetermined. " *
        "Use solve_opf for range-bounded devices."))
    for k in eachindex(lo)
        # Relative comparison: the working values may be per-unit or SI.
        isapprox(lo[k], hi[k]; rtol=1e-9, atol=1e-12 * max(1.0, abs(lo[k]))) ||
            throw(ArgumentError(
                "$owner: $(label)_min[$k] ≠ $(label)_max[$k]. solve_pf requires " *
                "fixed setpoints ($(label)_min == $(label)_max); a power flow has " *
                "no objective to choose a dispatch within a range. Use solve_opf " *
                "for range-bounded devices."))
    end
    return nothing
end

function _validate_pf_generators(net::Dict{String,Any})
    nlabels = BMOPFTools._neutral_labels(net)
    for (gid, gen) in get(net, "generator", Dict())
        gen isa Dict || continue
        ncoils = length(first(_generator_positions(
            Vector{String}(get(gen, "terminal_map", String[])),
            get(gen, "configuration", "WYE"), nlabels)))
        for label in ("p", "q")
            _require_fixed_setpoint("Generator '$gid'", label,
                Float64.(get(gen, "$(label)_min", Float64[])),
                Float64.(get(gen, "$(label)_max", Float64[])), ncoils)
        end
    end
    return nothing
end

"""
    _dc_side_fixes_active_power(inv) -> Bool

Whether the DC side supplies the ONE equation that determines a single-coil
IBR's active power, so that no fixed AC setpoint is needed:

- a private DC link (`dc_link_coupled`) with a zero-width balance
  (`p_dc_min == p_dc_max`); a balance *range* determines nothing;
- a `dc_bus` converter in `"droop"` mode (its V–P law) or `"V"` mode (it
  balances the DC network at its voltage reference). A `"P"`-mode converter is
  a dispatched injection, so the DC side determines nothing for it.
"""
function _dc_side_fixes_active_power(inv)
    if haskey(inv, "dc_bus")
        return String(get(inv, "dc_control", "P")) in ("V", "droop")
    elseif get(inv, "dc_link_coupled", false) === true
        return Float64(get(inv, "p_dc_min", 0.0)) == Float64(get(inv, "p_dc_max", 0.0))
    end
    return false
end

"""
    _validate_pf_ibrs(net)

Require every IBR to be a determined device, **coil by coil**. The test is
which equations fix the dispatch, not which fields are present.

- **Active power** must be a fixed setpoint per coil (`p_min == p_max`). A
  Volt-watt curve only *caps* P, so it does not determine it. The exception is
  a **single-coil** unit whose DC side supplies the determining equation
  ([`_dc_side_fixes_active_power`](@ref)). A multi-coil DC-coupled unit is not
  exempt, because the DC side fixes only the *sum* of its coil powers.
- **Free voltage masters must not close a loop.** That is checked on the
  built model, where the resolved setpoints are known
  ([`_validate_pf_resolved_dispatch`](@ref)).
- **Reactive power** must be fixed per coil (`q_min == q_max`) or set by a
  control equality the builder actually stamps for this device
  ([`_ibr_reactive_law`](@ref)): a constant power factor, or a Volt-var curve
  on a topology that supports one. A law the engine cannot apply is refused.
"""
function _validate_pf_ibrs(net::Dict{String,Any})
    profiles = get(net, "control_profile", Dict())
    nlabels = BMOPFTools._neutral_labels(net)
    for (id, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        owner = "IBR '$id'"
        _refuse_unsupported_ibr_control(id, inv, profiles, nlabels)
        ncoils = _ibr_coil_count(inv, nlabels)
        p_lo = Float64.(get(inv, "p_min", Float64[]))
        p_hi = Float64.(get(inv, "p_max", Float64[]))
        dc_sets_p = ncoils == 1 && _dc_side_fixes_active_power(inv)
        dc_sets_p || _require_fixed_setpoint(owner, "p", p_lo, p_hi, ncoils)
        _ibr_reactive_law(inv, profiles) === nothing &&
            _require_fixed_setpoint(owner, "q",
                Float64.(get(inv, "q_min", Float64[])),
                Float64.(get(inv, "q_max", Float64[])), ncoils)
    end
    return nothing
end

# Whether the stamped rows fix one power of one coil: a single equality, or a
# lower/upper pair whose two sides are the SAME function with the same bound
# (one live parameter used for both ends of a setpoint).
function _pf_rows_fix(ctx, prefix::Symbol, index)
    row(side) = get(ctx.objects, BMOPFTools.OpfModelKey(
        :constraint, Symbol(prefix, :_, side), index), nothing)
    row(:equality) === nothing || return true
    lower, upper = row(:lower), row(:upper)
    (lower === nothing || upper === nothing) && return false
    lo = JuMP.constraint_object(lower); hi = JuMP.constraint_object(upper)
    (lo.set isa MOI.GreaterThan && hi.set isa MOI.LessThan) || return false
    return lo.set.lower == hi.set.upper && JuMP.isequal_canonical(lo.func, hi.func)
end

"""
    _validate_pf_dc_sources(net)

A standalone `dc_source` is a determined injection only when its power is
given: a plain `p`, or `p_min == p_max`. A range, a one-sided bound, or no
power at all leaves a free DC injection that a power flow cannot resolve.
"""
function _validate_pf_dc_sources(net::Dict{String,Any})
    for (id, source) in get(net, "dc_source", Dict())
        source isa Dict || continue
        lo = get(source, "p_min", nothing); hi = get(source, "p_max", nothing)
        fixed = (lo === nothing && hi === nothing && get(source, "p", nothing) isa Real) ||
                (lo isa Real && hi isa Real && lo == hi)
        fixed || throw(ArgumentError(
            "dc_source '$id': solve_pf requires a fixed power (p, or p_min == " *
            "p_max). A power flow has no objective to choose a dispatch within " *
            "a range. Use solve_opf for a dispatchable DC source."))
    end
    return nothing
end

"""
    _validate_pf_resolved_dispatch(ctx)

Confirm determinacy on the model that was built, where coefficient providers
have been resolved. Two questions are asked of the stamped rows.

1. **Is every native coil that needs a setpoint still fixed?** A provider can
   widen a bound that is fixed in the case (`p_min == p_max` in the data, a
   range in the model).
2. **Do the free voltage masters determine their own dispatch?** A master with
   no fixed setpoint contributes one unknown current between its two DC nodes,
   and DC KCL supplies one equation per node. Those currents are determined
   exactly when the free masters' ports form a **forest** over the DC nodes:
   two free masters on one port, at the two ends of an ideal tie, or around a
   triangle of ports (p−m, m−n, p−n) can circulate power among themselves.
   "Free" is read from the rows, so a master pinned in the case and widened by
   a provider counts as free.

Devices owned by a custom builder are skipped: they stamp their own rows under
their own keys, and their determinacy is their builder's contract.
"""
function _validate_pf_resolved_dispatch(ctx::OpfContext)
    net = ctx.net
    spec = ctx.build_spec
    native(family, id) = !haskey(spec.family_builders, family) &&
                         !haskey(spec.component_builders, (family, String(id)))
    nlabels = BMOPFTools._neutral_labels(net)
    profiles = get(net, "control_profile", Dict())
    fail(owner, label, k) = throw(ArgumentError(
        "$owner coil $k: solve_pf requires a fixed $(label) setpoint, but the " *
        "resolved model bounds it by a range. A coefficient provider replaced " *
        "$(label)_min or $(label)_max; supply the same value or the same " *
        "parameter for both, or use solve_opf."))
    for (gid, gen) in get(net, "generator", Dict())
        (gen isa Dict && native(:generator, gid)) || continue
        ncoils = length(first(_generator_positions(
            Vector{String}(get(gen, "terminal_map", String[])),
            get(gen, "configuration", "WYE"), nlabels)))
        for k in 1:ncoils, label in (:p, :q)
            _pf_rows_fix(ctx, Symbol(:generator_, label), (string(gid), k)) ||
                fail("Generator '$gid'", label, k)
        end
    end
    for id in sort!(collect(keys(get(net, "ibr", Dict()))))
        inv = net["ibr"][id]
        (inv isa Dict && native(:ibr, id)) || continue
        ncoils = _ibr_coil_count(inv, nlabels)
        dc_sets_p = ncoils == 1 && _dc_side_fixes_active_power(inv)
        q_law = _ibr_reactive_law(inv, profiles) !== nothing
        for k in 1:ncoils
            dc_sets_p || _pf_rows_fix(ctx, :ibr_p, (string(id), k)) || fail("IBR '$id'", :p, k)
            q_law || _pf_rows_fix(ctx, :ibr_q, (string(id), k)) || fail("IBR '$id'", :q, k)
        end
    end
    # Free voltage masters: one unknown current each, between two DC nodes. The
    # cycle test is the one validation reports as I.INT.DC_DEPENDENT_VOLTAGE_MASTER;
    # here a master is free unless its active power is a fixed setpoint.
    free_master(id, inv) = native(:ibr, id) &&
        _ibr_coil_count(inv, nlabels) == 1 && _dc_side_fixes_active_power(inv) &&
        !_pf_rows_fix(ctx, :ibr_p, (string(id), 1))
    loops = BMOPFTools._dc_voltage_master_loops(net; free=free_master)
    isempty(loops) || throw(ArgumentError(
        "solve_pf: voltage-master IBR '$(first(loops).ibr)' has no fixed active-power " *
        "setpoint and its DC port closes a loop with other free voltage " *
        "masters (a shared port, an ideal tie, or a ring of ports). Power " *
        "can circulate among them, so their dispatch is undetermined. Fix " *
        "p_min == p_max on one master of the loop, or use solve_opf."))
    return nothing
end

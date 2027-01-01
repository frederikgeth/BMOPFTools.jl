# Shared terminal-voltage magnitude variables.
#
# Several model parts need an unsquared voltage magnitude |U_t − U_ref| as a
# variable: IBR volt-var/volt-watt monitors, the constant-current part of a
# voltage-dependent load, and ratio limits over magnitudes. Each one used to
# build its own `umag_var`, so a bus with two such parts carried two variables
# and two quadratic equalities for the same quantity. This cache builds each
# magnitude once per build context and hands the same variable to every caller.

const _TERMINAL_MAGNITUDE_CACHE_KEY = :BMOPFOpfExt_terminal_voltage_magnitude

"""
    _terminal_magnitude_index(ctx, bus, t, ref) -> Tuple

The canonical cache index of |U_t − U_ref| at `bus`: `(bus, t)` for a
magnitude against earth, `(bus, a, b)` with `a < b` for a terminal pair.

The magnitude is symmetric, |U_t − U_r| = |U_r − U_t|, so the pair is stored
in sorted order. A perfectly grounded terminal is fixed at 0, so a pair with
one grounded end is the other end's magnitude against earth; it gets the same
index, which lets a phase-to-neutral monitor on a solidly grounded neutral
share with a phase-to-ground one.
"""
function _terminal_magnitude_index(ctx, bus, t, ref)
    bus = String(bus); t = String(t)
    ref === nothing && return (bus, t)
    ref = String(ref)
    t == ref && throw(ArgumentError(
        "bus '$bus': a voltage magnitude needs two distinct terminals, got '$t' twice"))
    t_grounded = (bus, t) in ctx.grounded
    ref_grounded = (bus, ref) in ctx.grounded
    ref_grounded && !t_grounded && return (bus, t)
    t_grounded && !ref_grounded && return (bus, ref)
    a, b = minmax(t, ref)
    return (bus, a, b)
end

"""
    _terminal_voltage_magnitude!(ctx, bus, t, ref=nothing) -> VariableRef

The voltage magnitude |U_t − U_ref| at `bus` (`ref === nothing`: against
earth) as a variable `u ≥ 0` with `u² == ΔUr² + ΔUi²`, built by
[`umag_var`](@ref) the first time it is asked for and shared afterwards.

The definition and the lower bound are registered once, under
`:bus_voltage_magnitude_definition` and `:bus_voltage_magnitude_lower_bound`,
and the variable under `OpfModelKey(:variable, :bus_voltage_magnitude, index)`,
with the index from [`_terminal_magnitude_index`](@ref). Callers that know the
variable under a component-specific key register that key themselves.

The cache lives in `ctx.extension_state`, so it is per build context: each
period of a multiperiod model has its own.
"""
function _terminal_voltage_magnitude!(ctx, bus, t, ref=nothing)
    index = _terminal_magnitude_index(ctx, bus, t, ref)
    cache = get!(ctx.extension_state, _TERMINAL_MAGNITUDE_CACHE_KEY) do
        Dict{Tuple,JuMP.VariableRef}()
    end
    cached = get(cache, index, nothing)
    cached === nothing || return cached
    model = ctx.model
    vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
    b = index[1]
    if length(index) == 2
        dvr = vr[(b, index[2])]
        dvi = vi[(b, index[2])]
    else
        # The index orders the pair by name; the difference takes it as the bus
        # lists it, so the terms do not depend on the names.
        p, q = (x for x in ctx.bus_terminals[b] if x in index[2:3])
        dvr = @expression(model, vr[(b, p)] - vr[(b, q)])
        dvi = @expression(model, vi[(b, p)] - vi[(b, q)])
    end
    u = umag_var(model, dvr, dvi;
        on_definition=cref -> _register_semantic_constraint!(ctx,
            :bus_voltage_magnitude_definition, index, cref),
        on_lower_bound=cref -> _register_semantic_constraint!(ctx,
            :bus_voltage_magnitude_lower_bound, index, cref))
    BMOPFTools.register_opf_object!(ctx,
        BMOPFTools.OpfModelKey(:variable, :bus_voltage_magnitude, index), u)
    cache[index] = u
    return u
end

# Number of shared magnitude variables built in this context (for tests and
# model-size reports).
_n_terminal_voltage_magnitudes(ctx) =
    length(get(ctx.extension_state, _TERMINAL_MAGNITUDE_CACHE_KEY, ()))

# A magnitude for a bus limit: the shared variable when the limit is built in
# a context, an unshared `umag_var` otherwise (a caller that stamps bus limits
# on a bare model). `ref === nothing` is a magnitude against earth.
function _bus_limit_magnitude(ctx, model, vr, vi, bus, t, ref)
    ctx === nothing || return _terminal_voltage_magnitude!(ctx, bus, t, ref)
    ref === nothing && return umag_var(model, vr[(bus, t)], vi[(bus, t)])
    return umag_var(model,
        @expression(model, vr[(bus, t)] - vr[(bus, ref)]),
        @expression(model, vi[(bus, t)] - vi[(bus, ref)]))
end

# ext/BMOPFOpfExt/weak_zones.jl
#
# Zones of AC conductors that the model fixes relative to earth, but only weakly.
#
# A zone without any path to earth has KCL duals with an open common constant
# (`floating_zones.jl`). If the zone's only path is a small admittance Y, the
# constant is defined, but what holds it is Y. The solver leaves a residual r in
# the stationarity equations, and summed over the zone that residual moves the
# constant by about r / Y. The voltage to earth takes up the residual of the KCL
# rows in the same way. A price to earth reads both; a price between two
# terminals of the zone reads neither.
#
# The error is computed from the optimality conditions linearized at the solution,
#
#     [ H + D   -Jᵀ ] [δx]     [ gradient of the Lagrangian ]
#     [ J        E  ] [δλ] = - [ constraint residual        ]
#
# with H the Hessian of the Lagrangian, and D and E the complementarity terms of
# the active bounds and inequalities. Two right-hand sides are used:
#
# - the residual at the solution. The step is then the error of the solution to
#   first order.
# - in the stationarity rows of the zone's voltages, the residual that the
#   solver's tolerance permits. Residuals of size r and random sign in N rows add up
#   to about √N r, so each row gets r / √N with one sign. N r would be a bound, but
#   it refuses prices in a long feeder with an ordinary earth electrode, whose error
#   is 1e-9. The error at the solution depends on rounding: it
#   can be small in one run and large in the next. The permitted residual gives the
#   same answer in both, and it grows steadily as the path to earth gets weaker.
#   It is an estimate as well: a solver stops on a scaled residual, which can be
#   above `tol`, and the residuals of a zone can share a sign.

struct _WeakZones
    # Terminals of each zone whose path to earth is doubtful, sorted.
    zones::Vector{Vector{Tuple{String,String}}}
    index::Dict{Tuple{String,String},Int}
    # Changes (δμ, δU) in physical units per terminal: the first is the step from
    # the solution, the others are the responses to the permitted residual. Empty
    # when they could not be computed.
    responses::Vector{Dict{Tuple{String,String},Tuple{ComplexF64,ComplexF64}}}
    # Why they could not be computed; empty otherwise.
    unavailable::String
    solver_tolerance::Float64
end

_no_weak_zones() = _WeakZones(Vector{Tuple{String,String}}[],
    Dict{Tuple{String,String},Int}(),
    Dict{Tuple{String,String},Tuple{ComplexF64,ComplexF64}}[], "", 0.0)

# Convergence tolerance assumed for a solver that does not report a `tol`: the
# default of Ipopt, MadNLP and Pounce.
const _DEFAULT_SOLVER_TOL = 1e-8

# A zone is taken as firmly earthed, without a factorization, if its admittance to
# earth bounds the error at this share of the tolerance on a price. The bound
# counts the terminals of the zone only, hence the margin of 100.
const _FIRM_EARTH_SHARE = 0.01

# Share of the largest price in the report below which a price counts as zero: the
# error is then judged against this share of the largest price.
const _PRICE_FLOOR_SHARE = 1e-3

# A direction that changes neither a constraint nor the Lagrangian, such as a
# current that circulates in a delta-connected generator, makes the optimality
# conditions singular. Each variable therefore gets this share of the largest
# coefficient in its column on the diagonal of the factorized matrix. The share is
# the square root of the machine precision, which keeps the step along such a
# direction small and lets the refinement steps remove the effect on the others.
const _FREE_DIRECTION_SHARE = 1e-8
const _REFINEMENT_STEPS = 3

# The residual per stationarity row that the solver's tolerance permits, in the
# units of the model's objective.
function _permitted_residual(model)
    tolerance = try
        Float64(JuMP.get_attribute(model, "tol"))
    catch err
        _rethrow_fatal(err)
        _DEFAULT_SOLVER_TOL
    end
    # The solver sees the objective divided by this scale.
    record = _objective_scaling_record(model)
    return tolerance, record === nothing ? tolerance : tolerance * record.scale
end

# The factorized optimality conditions of a solved model, the position of its
# variables and constraints in them, and the step from the solution.
struct _OptimalitySystem
    matrix::SparseArrays.SparseMatrixCSC{Float64,Int}
    # Of `matrix` with the regularization of `_FREE_DIRECTION_SHARE`.
    factorization::Any
    variable::Dict{JuMP.VariableRef,Int}
    row::Dict{JuMP.ConstraintRef,Int}
    step::Vector{Float64}
end

function _refined_solution(factorization, matrix, load)
    solution = factorization \ load
    for _ in 1:_REFINEMENT_STEPS
        solution += factorization \ (load - matrix * solution)
    end
    return solution
end

# `pins` holds the voltages and KCL rows of one terminal in each floating zone.
# The common constants of such a zone are open, which makes the equations
# singular. A unit entry on the diagonal of those rows closes them. The sum of the
# zone's equations then says that the pinned step is the sum of its residuals, so
# nothing outside the zone changes. Returns the reason as a string on failure.
function _optimality_system(model, pins)
    derivatives = _model_derivatives(model; second_order=true)
    derivatives isa String && return derivatives
    (; variables, constraints, jacobian, gradient, hessian, values) = derivatives
    sense = JuMP.objective_sense(model) == MOI.MAX_SENSE ? -1.0 : 1.0
    multipliers = JuMP.dual.(constraints)
    residual = sense .* gradient .- jacobian' * multipliers
    n = length(variables)
    curvature = zeros(n)
    free = Int[]
    # A bound multiplier z with slack s changes by −z − (z/s)·δx, which leaves the
    # gradient without the bound term and z/s on the diagonal.
    for (i, v) in enumerate(variables)
        (JuMP.is_fixed(v) || JuMP.is_parameter(v)) && continue
        push!(free, i)
        x = JuMP.value(v)
        for (has, ref, limit, sign) in (
                (JuMP.has_lower_bound, JuMP.LowerBoundRef, JuMP.lower_bound, 1.0),
                (JuMP.has_upper_bound, JuMP.UpperBoundRef, JuMP.upper_bound, -1.0))
            has(v) || continue
            z = sign * JuMP.dual(ref(v))
            z > 0 || continue
            slack = sign * (x - limit(v))
            curvature[i] += z / max(slack, eps(max(1.0, abs(x))))
        end
    end
    kept = Int[]
    row_residual = Float64[]
    compliance = Float64[]
    by_row = sparse(jacobian')
    entries = SparseArrays.rowvals(by_row)
    coefficients = SparseArrays.nonzeros(by_row)
    for (k, constraint) in enumerate(constraints)
        set = JuMP.constraint_object(constraint).set
        if set isa MOI.EqualTo
            push!(kept, k)
            push!(row_residual, values[k] - set.value)
            push!(compliance, 0.0)
            continue
        end
        λ = multipliers[k]
        limit = λ > 0 ? (set isa MOI.LessThan ? -Inf : set.lower) :
                        (set isa MOI.GreaterThan ? Inf : set.upper)
        slack = values[k] - limit
        if isfinite(slack) && !iszero(λ)
            # J δx + (s/λ) δλ = −s. If the slack is large and the multiplier small,
            # this sets the multiplier to zero, so no threshold has to separate
            # active rows from inactive ones. The solver may leave a slack of the
            # wrong sign, of the size of its tolerance.
            push!(kept, k)
            push!(row_residual, slack)
            push!(compliance, abs(slack / λ))
        else
            # The multiplier is zero, or has the sign of a limit that is not there.
            for e in SparseArrays.nzrange(by_row, k)
                residual[entries[e]] += λ * coefficients[e]
            end
        end
    end
    variable = Dict(variables[i] => a for (a, i) in enumerate(free))
    row = Dict(constraints[k] => length(free) + a for (a, k) in enumerate(kept))
    H = sense .* hessian.objective .- hessian.constraints
    H = (H + LinearAlgebra.Diagonal(curvature))[free, free]
    J = jacobian[kept, free]
    diagonal = zeros(length(free) + length(kept))
    for (vr, vi, row_r, row_i) in pins
        foreach(v -> haskey(variable, v) && (diagonal[variable[v]] = 1.0), (vr, vi))
        foreach(c -> haskey(row, c) && (diagonal[row[c]] = 1.0), (row_r, row_i))
    end
    K = [H -J'; J sparse(LinearAlgebra.Diagonal(compliance))] +
        LinearAlgebra.Diagonal(diagonal)
    # Derivatives that vanish at the solution are stored, and would cause fill.
    SparseArrays.dropzeros!(K)
    regularization = zeros(size(K, 1))
    for i in eachindex(free)
        coefficients_i = @view SparseArrays.nonzeros(K)[SparseArrays.nzrange(K, i)]
        regularization[i] = _FREE_DIRECTION_SHARE * maximum(abs, coefficients_i; init=0.0)
    end
    try
        factorization = LinearAlgebra.lu(K + LinearAlgebra.Diagonal(regularization))
        step = _refined_solution(factorization, K, [-residual[free]; -row_residual])
        return _OptimalitySystem(K, factorization, variable, row, step)
    catch err
        _rethrow_fatal(err)
        return "the linearized optimality conditions could not be factorized: " *
               sprint(showerror, err)
    end
end

# One system for all the contexts of a shared model, built when it is first needed.
mutable struct _SharedOptimalitySystem
    contexts::Vector{OpfContext}
    system::Union{Nothing,String,_OptimalitySystem}
end
_SharedOptimalitySystem(contexts) = _SharedOptimalitySystem(contexts, nothing)

_kcl_rows(ctx::OpfContext, node) =
    (ctx.objects[BMOPFTools.OpfModelKey(:constraint, :kcl_r, node)],
     ctx.objects[BMOPFTools.OpfModelKey(:constraint, :kcl_i, node)])

function _optimality_system!(shared::_SharedOptimalitySystem)
    shared.system === nothing || return shared.system
    pins = Any[]
    for ctx in shared.contexts
        for zone in _floating_zones(ctx, _terminal_voltage(ctx)).zones
            node = first(zone)
            haskey(ctx.kcl_r, node) || continue
            push!(pins, (ctx.vars[:vr][node], ctx.vars[:vi][node], _kcl_rows(ctx, node)...))
        end
    end
    return shared.system = _optimality_system(first(shared.contexts).model, pins)
end

# The conductor groups joined by series elements and windings that no source and no
# earthed terminal holds to earth. Something else must fix them: a shunt, a load,
# or a line of high impedance.
function _loosely_earthed_groups(ctx::OpfContext, floating::_FloatingZones)
    evidence = BMOPFTools._rigid_reference_evidence(ctx.net)
    for (bus, terminal) in ctx.grounded
        BMOPFTools._ref_earth!(evidence, bus, terminal)
    end
    for (bus, terminals) in ctx.bus_terminals, terminal in terminals
        BMOPFTools._ds_find!(evidence.conductors, (bus, terminal))
    end
    return filter!(BMOPFTools._unreferenced_groups(evidence)) do group
        all(node -> haskey(ctx.kcl_r, node), group) || return false
        # A group that is a floating zone by itself is already reported as one.
        zone = get(floating.index, first(group), nothing)
        return zone === nothing || length(floating.zones[zone]) > length(group)
    end
end

# Bounds, from the admittance that the KCL rows of `group` leave to earth, of the
# relative error of its duals and voltages at a residual of `permitted` in every
# row. `loose` holds the terminals of all loosely earthed groups, which may shift
# together. `Inf` if the rows show no such admittance.
function _earth_tie_error(ctx::OpfContext, group, loose, voltage_of, node_duals,
                          voltage, permitted, tolerance)
    response = zeros(2, 2)
    for ((node, row, column), value) in _zone_voltage_terms(ctx, group, voltage_of)
        node in loose && (response[row, column] += value)
    end
    admittance = LinearAlgebra.svdvals(response)[2]
    admittance > 0 || return Inf
    dual = maximum(node -> abs(get(node_duals, node, 0.0im)), group)
    volts = maximum(node -> abs(voltage(node...)), group)
    summed_dual = sum(node ->
        permitted / BMOPFTools.opf_physical_scale(ctx, :V; bus=node[1]), group)
    summed_current = sum(node ->
        tolerance * BMOPFTools.opf_physical_scale(ctx, :A; bus=node[1]), group)
    return max(summed_dual / (admittance * dual), summed_current / (admittance * volts))
end

# The zones of `ctx` whose path to earth is doubtful, and how far the residuals move
# their duals and voltages. `factor(family, node)` converts a KCL dual to physical
# units.
function _weak_zones(ctx::OpfContext, floating::_FloatingZones, node_duals, voltage,
                     factor, price_tolerance, shared::_SharedOptimalitySystem)
    groups = _loosely_earthed_groups(ctx, floating)
    isempty(groups) && return _no_weak_zones()
    tolerance, permitted = _permitted_residual(ctx.model)
    voltage_of = Dict{JuMP.VariableRef,Tuple{Tuple{String,String},Int}}()
    for (column, family) in enumerate((:vr, :vi)), (node, v) in ctx.vars[family]
        v isa JuMP.VariableRef && (voltage_of[v] = (node, column))
    end
    loose = Set(node for group in groups for node in group)
    zones = filter(groups) do group
        !(_earth_tie_error(ctx, group, loose, voltage_of, node_duals, voltage,
            permitted, tolerance) <= _FIRM_EARTH_SHARE * price_tolerance)
    end
    isempty(zones) && return _no_weak_zones()
    index = Dict(node => k for (k, zone) in enumerate(zones) for node in zone)
    system = _optimality_system!(shared)
    Response = Dict{Tuple{String,String},Tuple{ComplexF64,ComplexF64}}
    system isa String && return _WeakZones(zones, index, Response[], system, tolerance)

    entry(solution, positions, key) =
        haskey(positions, key) ? solution[positions[key]] : 0.0
    function response(solution)
        changes = Response()
        for node in keys(index)
            row_r, row_i = _kcl_rows(ctx, node)
            volts = BMOPFTools.opf_physical_scale(ctx, :V; bus=node[1])
            changes[node] = (
                complex(factor(:kcl_r, node) * entry(solution, system.row, row_r),
                        factor(:kcl_i, node) * entry(solution, system.row, row_i)),
                volts * complex(entry(solution, system.variable, ctx.vars[:vr][node]),
                                entry(solution, system.variable, ctx.vars[:vi][node])))
        end
        return changes
    end
    responses = [response(system.step)]
    # The permitted residual acts on the real or the imaginary parts, with one sign
    # in every zone, and then with the signs of each binary digit of the zone's
    # number. Any two zones differ in a digit, so some pattern drives them apart.
    for digit in 0:ndigits(length(zones); base=2), family in (:vr, :vi)
        length(zones) == 1 && digit > 0 && continue
        load = zeros(length(system.step))
        rows = [permitted / sqrt(length(zone)) for zone in zones]
        for (node, k) in index
            v = ctx.vars[family][node]
            haskey(system.variable, v) || continue
            opposite = digit > 0 && isodd(k >> (digit - 1))
            load[system.variable[v]] = opposite ? -rows[k] : rows[k]
        end
        push!(responses, response(_refined_solution(system.factorization, system.matrix, load)))
    end
    return _WeakZones(zones, index, responses, "", tolerance)
end

# Relative error of the price `μ/u` between two terminals (`nothing` for earth):
# at the solution, and at the permitted residual. `floor` is the smallest price
# that the error is compared with.
function _weak_price_error(weak::_WeakZones, from, to, mu, u, floor)
    at(changes, node) = node === nothing ? (0.0im, 0.0im) :
        get(changes, node, (0.0im, 0.0im))
    errors = map(weak.responses) do changes
        (mu_a, u_a), (mu_b, u_b) = at(changes, from), at(changes, to)
        error = abs((mu_a - mu_b - mu / u * (u_a - u_b)) / u) / max(abs(mu / u), floor)
        return isnan(error) ? Inf : error
    end
    return (first(errors), maximum(@view errors[2:end]))
end

_finite_or_nothing(x) = isfinite(x) ? x : nothing

# The verdict on each doubtful zone, and on the ports that leave one. The error of
# a zone is that of the price to earth at its terminal of largest voltage, so the
# zone is judged also when the report has no port to earth there. A zone inside a
# floating zone has no such price, and only its ports to the other parts of the
# floating zone are judged.
function _judge_weak_zones(weak::_WeakZones, floating::_FloatingZones, node_duals,
                           voltage, bus_reference, port_ends; price_tolerance,
                           min_port_voltage)
    n = length(weak.zones)
    marked = falses(n)
    at_solution = zeros(n)
    at_permitted = zeros(n)
    verdict = (; weak=marked, at_solution, at_permitted)
    n == 0 && return verdict
    if !isempty(weak.unavailable)
        # The path to earth is not shown to be firm, and nothing more is known.
        fill!(marked, true); fill!(at_solution, Inf); fill!(at_permitted, Inf)
        return verdict
    end
    dual(node) = node === nothing ? 0.0im : get(node_duals, node, 0.0im)
    volts(node) = node === nothing ? 0.0im : voltage(node...)
    open_zone(node) = node === nothing ? nothing : get(floating.index, node, nothing)
    # The ports that can carry a price, with the doubtful zone at each end.
    zone_of(node) = node === nothing ? nothing : get(weak.index, node, nothing)
    priced = filter(unique(port_ends)) do (a, b)
        open_zone(a) === open_zone(b) &&
            abs(volts(a) - volts(b)) > min_port_voltage * get(bus_reference, a[1], 0.0) > 0
    end
    price(a, b) = abs((dual(a) - dual(b)) / (volts(a) - volts(b)))
    representative = map(weak.zones) do zone
        open_zone(first(zone)) === nothing ? argmax(node -> abs(volts(node)), zone) : nothing
    end
    judged = [node for node in representative if node !== nothing && !iszero(volts(node))]
    largest_price = max(maximum(((a, b),) -> price(a, b), priced; init=0.0),
                        maximum(node -> price(node, nothing), judged; init=0.0))
    # Nothing is priced, and an error has no size to be compared with.
    iszero(largest_price) && return verdict
    floor = _PRICE_FLOOR_SHARE * largest_price
    errors(a, b) = _weak_price_error(weak, a, b, dual(a) - dual(b),
                                     volts(a) - volts(b), floor)
    function record!(k, (solved, permitted))
        at_solution[k] = max(at_solution[k], solved)
        at_permitted[k] = max(at_permitted[k], permitted)
        return max(solved, permitted) > price_tolerance
    end
    for node in judged
        k = weak.index[node]
        record!(k, errors(node, nothing)) && (marked[k] = true)
    end
    for (a, b) in priced
        i, j = zone_of(a), zone_of(b)
        i === j && continue
        # The end whose dual moves more is the one that is weakly held.
        shift(node) = node === nothing ? 0.0 :
            maximum(changes -> abs(first(get(changes, node, (0.0im, 0.0im)))), weak.responses)
        k = i === nothing ? j : j === nothing ? i : shift(a) >= shift(b) ? i : j
        record!(k, errors(a, b)) && (marked[k] = true)
    end
    return verdict
end

# The marked zones that keep a port from being priced, at most one per end.
function _weak_ends(weak::_WeakZones, verdict, bus, t_from, t_to)
    isempty(weak.zones) && return Int[]
    zone(t) = t === nothing ? nothing : get(weak.index, (bus, t), nothing)
    i, j = zone(t_from), zone(t_to)
    i === j && return Int[]
    return Int[k for k in (i, j) if k !== nothing && verdict.weak[k]]
end

_weak_zone_reason(weak::_WeakZones, k) =
    "the zone holding $(_zone_label(weak.zones[k])) is only weakly tied to earth or " *
    "to the other zones, and " * (isempty(weak.unavailable) ?
        "the solver's residual can move its KCL duals by more than the tolerance on " *
        "a price to earth" :
        "the effect of the solver's residual on its KCL duals could not be computed " *
        "($(weak.unavailable))")

function _weak_zone_findings(weak::_WeakZones, verdict, n_unpriced, price_tolerance)
    # The duals of the zone are marked also when no requested port reads them.
    effect(k) = n_unpriced[k] > 0 ?
        "Some requested prices are not established" :
        "No requested price is affected, but a price to earth would not be established"
    return [_price_finding(BMOPFTools.WARNING, "W.PRICE.WEAK_EARTH_REFERENCE",
            "$(effect(k)): $(_weak_zone_reason(weak, k)). For prices to earth, solve " *
            "with a smaller `tol`, in per unit, or model a firmer earthing.";
            component_type=:bus, component_id=first(zone)[1],
            detail=Dict{String,Any}(
                "terminals" => ["$bus.$t" for (bus, t) in first(zone, 20)],
                "n_terminals" => length(zone),
                "n_unpriced_ports" => n_unpriced[k],
                "price_error_estimate" => _finite_or_nothing(
                    max(verdict.at_solution[k], verdict.at_permitted[k])),
                "error_at_solution" => _finite_or_nothing(verdict.at_solution[k]),
                "error_at_solver_tolerance" => _finite_or_nothing(verdict.at_permitted[k]),
                "solver_tolerance" => weak.solver_tolerance,
                "earth_price_tolerance" => price_tolerance,
                "not_computed" => isempty(weak.unavailable) ? nothing : weak.unavailable))
        for (k, zone) in enumerate(weak.zones) if verdict.weak[k]]
end

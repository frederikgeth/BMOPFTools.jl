# ext/BMOPFOpfExt/weak_zones.jl
#
# Zones of AC conductors that the model fixes relative to earth, but only weakly.
#
# A zone without any path to earth has KCL duals with an open common constant
# (`floating_zones.jl`). If the zone's only path is a small admittance Y, the
# constant is defined, but what holds it is Y. The solver leaves a residual r in
# the stationarity equations, and summed over the zone that residual moves the
# constant by about r / Y. The voltage to earth takes up the residual of the KCL
# rows in the same way. A price to earth reads both; a price between two firmly
# joined terminals of the zone reads neither. A path of high series impedance does
# the same as a small admittance (`tie_impedances.jl`).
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
# - in every stationarity row, the residual that the solver's tolerance permits, with
#   random sign. The sensitivity of a price to all rows comes from one solve with the
#   transposed matrix, and the error is its norm times the residual. For a zone of N
#   terminals that is about √N r / Y. The sum N r / Y would be a bound, but it refuses
#   prices in a long feeder with an ordinary earth electrode, whose error is 1e-9.
#   The error at the solution depends on rounding: it can be small in one run and large
#   in the next. The permitted residual gives the same answer in both, and it grows
#   steadily as the path to earth gets weaker.
#   It is an estimate as well: a solver stops on a scaled residual, which can be
#   above `tol`, and the residuals of a zone can share a sign.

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
const _REFINEMENT_STEPS = 10

# Accuracy asked of the linear solves behind an error estimate, or it counts as not
# computed. The first is the relative residual of the sensitivities, which was below
# 1e-6 for a path of 1 MΩ and below 1e-4 for 100 MΩ. The second is what the residual
# of the step can contribute, as a share of the estimate or of the tolerance on a price.
const _SOLVE_RTOL = 1e-4
const _REMAINDER_SHARE = 0.1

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
    # The residual that refinement leaves in the equations of the step.
    remainder::Vector{Float64}
end

# Solves with the regularized factorization and refines until the residual of `matrix`
# no longer falls.
function _refined_solution(factorization, matrix, load)
    solution = factorization \ load
    residual = load - matrix * solution
    for _ in 1:_REFINEMENT_STEPS
        next = solution + factorization \ residual
        remaining = load - matrix * next
        LinearAlgebra.norm(remaining) < LinearAlgebra.norm(residual) || break
        solution, residual = next, remaining
    end
    return solution, residual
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
        load = [-residual[free]; -row_residual]
        step, remainder = _refined_solution(factorization, K, load)
        return _OptimalitySystem(K, factorization, variable, row, step, remainder)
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

# Bounds, from the admittance that the KCL rows of `group` leave to earth, of the
# relative error of its duals and voltages at a residual of `permitted` in every
# row. `share` is the number of terminals in the zone per terminal of `group`, whose
# residuals count as well. `loose` holds the terminals of all loosely earthed groups, which may shift
# together. `Inf` if the rows show no such admittance.
function _earth_tie_error(ctx::OpfContext, group, share, loose, voltage_of, node_duals,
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
    return share * max(summed_dual / (admittance * dual), summed_current / (admittance * volts))
end

struct _WeakZones
    ctx::OpfContext
    ties::_TieStructure
    # Whether a zone is a floating zone by itself, and whether its shunts hold it firmly.
    open::Vector{Bool}
    firm::Vector{Bool}
    # `factor(family, node)` converts a KCL dual to physical units.
    factor::Any
    shared::_SharedOptimalitySystem
    solver_tolerance::Float64
    # Residual per stationarity row, in the units of the objective.
    permitted::Float64
end

# The zones of `ctx` that no low impedance ties to earth, and which of them their shunts
# hold firmly.
function _weak_zones(ctx::OpfContext, floating::_FloatingZones, node_duals, voltage,
                     factor, price_tolerance, shared::_SharedOptimalitySystem)
    ties = _tie_structure(ctx, voltage)
    tolerance, permitted = _permitted_residual(ctx.model)
    n = length(ties.zones)
    # A zone that is a floating zone by itself is already reported as one.
    open = map(ties.zones) do zone
        k = get(floating.index, first(zone), nothing)
        return k !== nothing && length(floating.zones[k]) <= length(zone)
    end
    firm = falses(n)
    if !all(open)
        voltage_of = Dict{JuMP.VariableRef,Tuple{Tuple{String,String},Int}}()
        for (column, family) in enumerate((:vr, :vi)), (node, v) in ctx.vars[family]
            v isa JuMP.VariableRef && (voltage_of[v] = (node, column))
        end
        for (k, zone) in enumerate(ties.zones)
            open[k] && continue
            priced = filter(node -> haskey(ctx.kcl_r, node), zone)
            isempty(priced) && continue
            # Only shunts close to the root hold it. A shunt behind a high impedance
            # does not.
            near = filter(node -> _rigidly_tied(ties, first(zone), node), priced)
            firm[k] = _earth_tie_error(ctx, near, length(priced) / length(near),
                Set(keys(ties.index)), voltage_of, node_duals, voltage, permitted,
                tolerance) <= _FIRM_EARTH_SHARE * price_tolerance
        end
    end
    return _WeakZones(ctx, ties, open, firm, factor, shared, tolerance, permitted)
end

# The error of the price `μ/u` between two terminals (`nothing` for earth), relative to
# its size or to `floor`, as a linear function of the step (δμ, δU): the real and the
# imaginary part, as the two columns of a matrix.
function _price_functional(weak::_WeakZones, system, a, b, mu, u, floor)
    ctx = weak.ctx
    functional = zeros(size(system.matrix, 1), 2)
    price = mu / u
    scale = 1 / (abs(u) * max(abs(price), floor))
    function add!(positions, key, value)
        k = get(positions, key, 0)
        k == 0 || (functional[k, :] .+= (real(value), imag(value)))
    end
    for (node, sign) in ((a, scale), (b, -scale))
        (node === nothing || !haskey(ctx.kcl_r, node)) && continue
        rows = _kcl_rows(ctx, node)
        volts = BMOPFTools.opf_physical_scale(ctx, :V; bus=node[1])
        for (family, dual, row, unit) in ((:vr, :kcl_r, rows[1], 1), (:vi, :kcl_i, rows[2], im))
            add!(system.row, row, sign * unit * weak.factor(dual, node))
            add!(system.variable, ctx.vars[family][node], -sign * unit * volts * price)
        end
    end
    return functional
end

# Relative error of the price between two terminals: at the solution, and at the
# permitted residual. The latter is the size of the error for residuals of random sign
# in all stationarity rows, which is the largest singular value of the sensitivities.
# `Inf` if the linear solves are not accurate enough to tell.
function _weak_price_error(weak::_WeakZones, a, b, mu, u, floor, price_tolerance)
    system = _optimality_system!(weak.shared)
    system isa String && return (Inf, Inf)
    functional = _price_functional(weak, system, a, b, mu, u, floor)
    sensitivity, unsolved =
        _refined_solution(system.factorization', system.matrix', functional)
    solved = LinearAlgebra.norm(functional' * system.step)
    # What the remaining residual of the step can add to the error.
    remaining = LinearAlgebra.norm(abs.(sensitivity)' * abs.(system.remainder))
    stationarity = @view sensitivity[1:length(system.variable), :]
    permitted = weak.permitted * LinearAlgebra.opnorm(stationarity' * stationarity)^0.5
    # Both solves have to be accurate, or the estimates say nothing.
    LinearAlgebra.norm(unsolved) <= _SOLVE_RTOL * LinearAlgebra.norm(functional) &&
        remaining <= _REMAINDER_SHARE * max(price_tolerance, solved) &&
        isfinite(solved) && isfinite(permitted) || return (Inf, Inf)
    return (solved, permitted)
end

_finite_or_nothing(x) = isfinite(x) ? x : nothing

# The verdict on each zone, and on the ports that no low impedance ties.
# `established` holds the terminals whose own price to earth is accurate. The error of
# a zone is that of the price to earth at its terminal of largest voltage, so the
# zone is judged also when the report has no port to earth there. A zone inside a
# floating zone has no such price, and only its ports are judged.
function _judge_weak_zones(weak::_WeakZones, floating::_FloatingZones, node_duals,
                           voltage, bus_reference, port_ends; price_tolerance,
                           min_port_voltage)
    zones, index = weak.ties.zones, weak.ties.index
    n = length(zones)
    verdict = (; weak=falses(n), at_solution=zeros(n), at_permitted=zeros(n),
               ports=Dict{Any,Int}(), established=Set{_TieNode}())
    n == 0 && return verdict
    dual(node) = node === nothing ? 0.0im : get(node_duals, node, 0.0im)
    volts(node) = node === nothing ? 0.0im : voltage(node...)
    open_zone(node) = node === nothing ? nothing : get(floating.index, node, nothing)
    zone_of(node) = node === nothing ? 0 : get(index, node, 0)
    # Whether shunts hold the terminal to earth as well as a series element would.
    held(node) = node === nothing || (zone_of(node) == 0 ?
        _rigidly_tied(weak.ties, node, nothing) :
        weak.firm[zone_of(node)] && _rigidly_tied(weak.ties, node, first(zones[zone_of(node)])))
    # The ports that can carry a price, and those of them to be judged.
    priced = filter(unique(port_ends)) do (a, b)
        open_zone(a) === open_zone(b) &&
            abs(volts(a) - volts(b)) > min_port_voltage * get(bus_reference, a[1], 0.0) > 0
    end
    doubtful = filter(priced) do (a, b)
        (zone_of(a) != 0 || zone_of(b) != 0) &&
            !_rigidly_tied(weak.ties, a, b) && !(held(a) && held(b))
    end
    judged = [(first(zone), nothing) for (k, zone) in enumerate(zones)
              if !weak.open[k] && !weak.firm[k] && open_zone(first(zone)) === nothing &&
                 haskey(node_duals, first(zone)) && !iszero(volts(first(zone)))]
    isempty(judged) && isempty(doubtful) && return verdict
    price(a, b) = abs((dual(a) - dual(b)) / (volts(a) - volts(b)))
    largest_price = maximum(((a, b),) -> price(a, b), [priced; judged]; init=0.0)
    # Nothing is priced, and an error has no size to be compared with.
    iszero(largest_price) && return verdict
    floor = _PRICE_FLOOR_SHARE * largest_price
    function refused(k, a, b)
        solved, permitted = _weak_price_error(weak, a, b, dual(a) - dual(b),
            volts(a) - volts(b), floor, price_tolerance)
        max(solved, permitted) > price_tolerance || return false
        verdict.at_solution[k] = max(verdict.at_solution[k], solved)
        verdict.at_permitted[k] = max(verdict.at_permitted[k], permitted)
        return true
    end
    for (a, b) in judged
        k = zone_of(a)
        verdict.weak[k] = refused(k, a, b)
    end
    for (a, b) in doubtful
        # The zone whose tie to earth is the weaker one gets the Finding.
        i, j = zone_of(a), zone_of(b)
        k = i == 0 || (j != 0 && verdict.weak[j] && !verdict.weak[i]) ? j : i
        # A port is judged by its own error, which can be far below that of the zone.
        if refused(k, a, b)
            verdict.ports[(a, b)] = k
        elseif b === nothing
            push!(verdict.established, a)
        end
    end
    return verdict
end

# Why the errors could not be computed, or `nothing`.
_not_computed(weak::_WeakZones, verdict, k) =
    weak.shared.system isa String ? weak.shared.system :
    isfinite(verdict.at_solution[k]) ? nothing :
    "the linearized optimality conditions are too close to singular"

_weak_zone_reason(weak::_WeakZones, verdict, k) =
    "the zone holding $(_zone_label(sort(weak.ties.zones[k]))) is only weakly tied to " *
    "earth, inside itself or to the other zones, and " * (_not_computed(weak, verdict, k) === nothing ?
        "the solver's residual can move its KCL duals by more than the tolerance on " *
        "a price to earth" :
        "the effect of the solver's residual on its KCL duals could not be computed " *
        "($(_not_computed(weak, verdict, k)))")

function _weak_zone_findings(weak::_WeakZones, verdict, n_unpriced, price_tolerance)
    # The duals of the zone are marked also when no requested port reads them.
    effect(k) = n_unpriced[k] > 0 ?
        "Some requested prices are not established" :
        "No requested price is affected, but a price to earth would not be established"
    return [_price_finding(BMOPFTools.WARNING, "W.PRICE.WEAK_EARTH_REFERENCE",
            "$(effect(k)): $(_weak_zone_reason(weak, verdict, k)). For prices to earth, solve " *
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
                "not_computed" => _not_computed(weak, verdict, k)))
        for (k, zone) in enumerate(sort.(weak.ties.zones)) if verdict.weak[k] || n_unpriced[k] > 0]
end

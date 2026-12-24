# Decomposition of the KCL duals, and hence of every port price, into an
# objective part and one part per kind of active limit.
#
# At a stationary point of a minimization
#
#     ∇f = J_hᵀ λ + J_gᵀ η + z
#
# with h the equality rows, g the inequality rows and z the variable-bound
# multipliers. The right-hand side that the equality multipliers λ must balance
# is therefore a sum of sources: the objective gradient, and one term per active
# limit. Each source is attributed to the KCL rows through the response of the
# network to a marginal withdrawal with the dispatch held: every generator and
# IBR coil keeps its active and reactive power, every free tap its position,
# and the voltage sources balance. That response δx solves
#
#     [J_h; C] δx = e
#
# where the rows of C are the gradients of the held quantities and e selects a
# KCL row. The part of the dual of that row owed to a source r is rᵀ δx, which
# for every KCL row at once is the solution y of the transposed system
#
#     [J_hᵀ Cᵀ] y = r
#
# read at the KCL rows. This is the split into energy and loss, congestion and
# voltage parts of the single-phase literature (Papavasiliou 2018, the implicit
# function formulation), written for the model that was solved. The parts sum
# to the dual exactly; how the total is shared between them depends on what is
# held, and the choice above is the conventional one.

const _DECOMPOSITION_GROUPS = (:voltage, :congestion, :device, :other)

# Which kind of limit a registered constraint family is.
function _price_limit_group(family::Symbol)
    name = string(family)
    (startswith(name, "bus_") || startswith(name, "dc_bus_") ||
     startswith(name, "vr_") || startswith(name, "vi_") ||
     startswith(name, "v_dc_")) && return :voltage
    # Device families first: an inverter's own current limit is named
    # `ibr_current_thermal` and is not a network limit.
    (startswith(name, "generator_") || startswith(name, "ibr_") ||
     startswith(name, "source_") || startswith(name, "apparent_power") ||
     startswith(name, "dc_source") || startswith(name, "dc_converter") ||
     startswith(name, "crg") || startswith(name, "cig") ||
     startswith(name, "cri") || startswith(name, "cii") ||
     startswith(name, "cr_src") || startswith(name, "ci_src") ||
     startswith(name, "p_ibr") || startswith(name, "q_ibr") ||
     startswith(name, "pdc_src") || startswith(name, "idc_src") ||
     startswith(name, "idc_conv") || startswith(name, "tap")) && return :device
    (occursin("thermal", name) || startswith(name, "line_") ||
     startswith(name, "switch_") || startswith(name, "transformer_") ||
     startswith(name, "nwind_") || startswith(name, "dc_branch_") ||
     startswith(name, "cr_fr") || startswith(name, "ci_fr") ||
     startswith(name, "cr_to") || startswith(name, "ci_to") ||
     startswith(name, "cr_sw") || startswith(name, "ci_sw") ||
     startswith(name, "cr_xf") || startswith(name, "ci_xf") ||
     startswith(name, "cr_nw") || startswith(name, "ci_nw") ||
     startswith(name, "idc_br")) && return :congestion
    return :other
end

_scalar_row_set(::Type{S}) where {S} =
    S <: Union{MOI.EqualTo,MOI.LessThan,MOI.GreaterThan,MOI.Interval}

struct _PriceDecomposition
    status::Symbol
    reason::String
    # group => (bus, terminal) => part of the KCL dual, in working units.
    ac::Dict{Symbol,Dict{Tuple{String,String},ComplexF64}}
    dc::Dict{Symbol,Dict{Tuple{String,String},Float64}}
    diagnostics::Dict{String,Any}
end

_failed_decomposition(reason, diagnostics=Dict{String,Any}()) =
    _PriceDecomposition(:indeterminate, reason,
        Dict{Symbol,Dict{Tuple{String,String},ComplexF64}}(),
        Dict{Symbol,Dict{Tuple{String,String},Float64}}(), diagnostics)

# Gradient rows of the active and reactive power of an AC coil, and of the power
# of a DC port, as (columns, values) in the model's variable order.
function _hold_rows(ctx::OpfContext, port::_DevicePort, column)
    rows = Tuple{Vector{Int},Vector{Float64}}[]
    if port.domain == :dc
        v_dc = ctx.vars[:v_dc]
        a = (port.bus, port.terminal_from)
        b = port.terminal_to === nothing ? nothing : (port.bus, port.terminal_to)
        u = JuMP.value(v_dc[a]) - (b === nothing ? 0.0 : JuMP.value(v_dc[b]))
        current = JuMP.value(port.cr)
        columns = [column(v_dc[a]), column(port.cr)]
        values = [current, u]
        if b !== nothing
            push!(columns, column(v_dc[b])); push!(values, -current)
        end
        push!(rows, (columns, values))
        return rows
    end
    vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
    a = (port.bus, port.terminal_from)
    b = port.terminal_to === nothing || !haskey(vr, (port.bus, port.terminal_to)) ?
        nothing : (port.bus, port.terminal_to)
    dvr = JuMP.value(vr[a]) - (b === nothing ? 0.0 : JuMP.value(vr[b]))
    dvi = JuMP.value(vi[a]) - (b === nothing ? 0.0 : JuMP.value(vi[b]))
    cr = JuMP.value(port.cr); ci = JuMP.value(port.ci)
    # P = dvr·cr + dvi·ci and Q = dvi·cr − dvr·ci.
    p_columns = [column(vr[a]), column(vi[a]), column(port.cr), column(port.ci)]
    p_values = [cr, ci, dvr, dvi]
    q_columns = copy(p_columns)
    q_values = [-ci, cr, dvi, -dvr]
    if b !== nothing
        append!(p_columns, (column(vr[b]), column(vi[b])))
        append!(p_values, (-cr, -ci))
        append!(q_columns, (column(vr[b]), column(vi[b])))
        append!(q_values, (ci, -cr))
    end
    push!(rows, (p_columns, p_values)); push!(rows, (q_columns, q_values))
    return rows
end

# Columns that a fixed-order sparse QR kept. Its R factor is upper trapezoidal
# with one row per kept column, and the first entry of each row sits in the
# column that created it.
function _leading_independent_columns(factorization)
    R = factorization.R
    rows = SparseArrays.rowvals(R)
    seen = falses(size(R, 1))
    kept = Int[]
    for column in 1:size(R, 2)
        for k in SparseArrays.nzrange(R, column)
            seen[rows[k]] && continue
            seen[rows[k]] = true
            push!(kept, column)
        end
    end
    permutation = factorization.pcol
    return sort!(unique!(isempty(permutation) ? kept : permutation[kept]))
end

# First derivatives of the solved model at the solution, by automatic
# differentiation: the constraints other than bounds, their Jacobian, and the
# objective gradient, over all variables in the model's order. `extra` is one
# more function to differentiate, as the last row of the Jacobian. With
# `second_order` the values of the constraints and two Hessians are added: of the
# objective, and of the constraints summed with their duals. Returns the reason as
# a string if the model has something that is not differentiated.
function _model_derivatives(model, extra=nothing; second_order::Bool=false)
    legacy_rows = try
        JuMP.num_nonlinear_constraints(model)
    catch err
        _rethrow_fatal(err)
        0
    end
    legacy_rows == 0 ||
        return "the model has $legacy_rows legacy nonlinear constraint(s), " *
               "which are not enumerated"
    variables = JuMP.all_variables(model)
    n = length(variables)
    column_of = Dict(JuMP.index(v) => i for (i, v) in enumerate(variables))
    nlp = MOI.Nonlinear.Model()
    constraints = JuMP.ConstraintRef[]
    is_equality = Bool[]
    try
        backend = JuMP.backend(model)
        for attribute in MOI.get(backend, MOI.ListOfModelAttributesSet())
            attribute isa MOI.UserDefinedFunction || continue
            MOI.Nonlinear.register_operator(nlp, attribute.name, attribute.arity,
                                            MOI.get(backend, attribute)...)
        end
        for (F, S) in JuMP.list_of_constraint_types(model)
            F <: JuMP.VariableRef && continue
            (F <: JuMP.AbstractJuMPScalar && _scalar_row_set(S)) ||
                return "the model has a constraint of type $F in $S, which is " *
                       "not differentiated"
            for constraint in JuMP.all_constraints(model, F, S)
                MOI.Nonlinear.add_constraint(nlp,
                    JuMP.moi_function(JuMP.constraint_object(constraint).func),
                    MOI.EqualTo(0.0))
                push!(constraints, constraint)
                push!(is_equality, S <: MOI.EqualTo)
            end
        end
        MOI.Nonlinear.set_objective(nlp,
            JuMP.moi_function(JuMP.objective_function(model)))
        extra === nothing ||
            MOI.Nonlinear.add_constraint(nlp, extra, MOI.EqualTo(0.0))
        evaluator = MOI.Nonlinear.Evaluator(nlp,
            MOI.Nonlinear.SparseReverseMode(), JuMP.index.(variables))
        second_order && !(:Hess in MOI.features_available(evaluator)) &&
            return "the model has an operator without second derivatives"
        MOI.initialize(evaluator, second_order ? [:Grad, :Jac, :Hess] : [:Grad, :Jac])
        x = JuMP.value.(variables)
        structure = MOI.jacobian_structure(evaluator)
        values = zeros(length(structure))
        MOI.eval_constraint_jacobian(evaluator, values, x)
        gradient = zeros(n)
        MOI.eval_objective_gradient(evaluator, gradient, x)
        jacobian = sparse(first.(structure), last.(structure), values,
                          length(constraints) + (extra !== nothing), n)
        first_order = (; variables, column_of, constraints, is_equality, jacobian,
                       gradient)
        second_order || return first_order
        constraint_values = zeros(length(constraints) + (extra !== nothing))
        MOI.eval_constraint(evaluator, constraint_values, x)
        weights = JuMP.dual.(constraints)
        extra === nothing || push!(weights, 0.0)
        structure = MOI.hessian_lagrangian_structure(evaluator)
        entries = zeros(length(structure))
        function hessian_matrix(objective_weight, row_weights)
            MOI.eval_hessian_lagrangian(evaluator, entries, x, objective_weight,
                                        row_weights)
            # One triangle is returned, with the entries of each pair to be added.
            rows = [max(i, j) for (i, j) in structure]
            columns = [min(i, j) for (i, j) in structure]
            lower = sparse(rows, columns, entries, n, n)
            return lower + lower' - LinearAlgebra.Diagonal(lower)
        end
        hessian = (objective=hessian_matrix(1.0, zero(weights)),
                   constraints=hessian_matrix(0.0, weights))
        return (; first_order..., values=constraint_values, hessian)
    catch err
        _rethrow_fatal(err)
        return "the model could not be differentiated: " * sprint(showerror, err)
    end
end

# Largest entry of the gradient of the Lagrangian over the variables that can
# move, divided by the largest entry of the objective gradient. A solver's own
# test divides by the size of the multipliers instead, which means nothing in a
# model with a floating zone: the constant that its KCL duals share is open, and
# can grow during the solve until any point passes. `nothing` if the model
# cannot be differentiated or its objective has no gradient to compare with.
function _relative_stationarity(model)
    derivatives = _model_derivatives(model)
    derivatives isa String && return nothing
    (; variables, constraints, jacobian, gradient) = derivatives
    # The dual of a maximization has the sign of the minimization it stands for.
    sign = JuMP.objective_sense(model) == MOI.MAX_SENSE ? -1.0 : 1.0
    residual = sign .* gradient .- jacobian' * JuMP.dual.(constraints)
    largest = reference = 0.0
    for (i, v) in enumerate(variables)
        (JuMP.is_fixed(v) || JuMP.is_parameter(v)) && continue
        r = residual[i]
        JuMP.has_lower_bound(v) && (r -= JuMP.dual(JuMP.LowerBoundRef(v)))
        JuMP.has_upper_bound(v) && (r -= JuMP.dual(JuMP.UpperBoundRef(v)))
        largest = max(largest, isnan(r) ? Inf : abs(r))
        reference = max(reference, abs(gradient[i]))
    end
    return iszero(reference) ? nothing : largest / reference
end

# `energy_price` is the tariff shared by the voltage sources, in currency per
# kWh, or `nothing`. With it the objective part can be split further, because
# the sources then supply the withdrawal, the change in losses and the change in
# what the voltage-dependent loads draw, all at one price.
function _price_decomposition(ctx::OpfContext; tolerance::Float64,
                              energy_price::Union{Float64,Nothing}=nothing)
    model = ctx.model
    JuMP.objective_sense(model) == MOI.MIN_SENSE ||
        return _failed_decomposition("the objective is not a minimization")
    # The branch losses, as one more row to differentiate. Shunt conductances go
    # to the demand share below, not here.
    extra = energy_price === nothing ? nothing : JuMP.moi_function(
        1.0 * BMOPFTools.opf_total_loss(ctx; blocks=_BRANCH_LOSS_BLOCKS))
    derivatives = _model_derivatives(model, extra)
    derivatives isa String && return _failed_decomposition(derivatives)
    (; variables, column_of, constraints, is_equality, jacobian, gradient) = derivatives
    n = length(variables)
    column(v) = column_of[JuMP.index(v)]
    multipliers = JuMP.dual.(constraints)

    # ── Variable bounds; fixed variables and parameters do not move ─────────
    family = Dict{Any,Symbol}()
    for (key, object) in ctx.objects
        key.kind == :constraint && object isa JuMP.ConstraintRef &&
            (family[object] = key.family)
    end
    sources = Dict{Symbol,Vector{Float64}}(:objective => gradient)
    source!(group) = get!(() -> zeros(n), sources, group)
    free = Int[]
    bound_total = zeros(n)
    for (i, v) in enumerate(variables)
        (JuMP.is_fixed(v) || JuMP.is_parameter(v)) && continue
        push!(free, i)
        for (has, ref) in ((JuMP.has_lower_bound, JuMP.LowerBoundRef),
                           (JuMP.has_upper_bound, JuMP.UpperBoundRef))
            has(v) || continue
            bound = ref(v)
            dual = JuMP.dual(bound)
            iszero(dual) && continue
            bound_total[i] += dual
            source!(_price_limit_group(get(family, bound, :unregistered)))[i] -= dual
        end
    end
    by_row = sparse(jacobian')          # column k holds row k of the Jacobian
    row_columns = SparseArrays.rowvals(by_row)
    row_values = SparseArrays.nonzeros(by_row)
    for (row, constraint) in enumerate(constraints)
        is_equality[row] && continue
        iszero(multipliers[row]) && continue
        target = source!(_price_limit_group(get(family, constraint, :unregistered)))
        for k in SparseArrays.nzrange(by_row, row)
            target[row_columns[k]] -= multipliers[row] * row_values[k]
        end
    end

    scale = max(1.0, norm(gradient, Inf), norm(multipliers, Inf))
    stationarity = norm((gradient .- by_row[:, 1:length(constraints)] * multipliers .-
                         bound_total)[free], Inf)
    diagnostics = Dict{String,Any}("n_variables" => length(free),
        "stationarity_residual" => stationarity)
    stationarity <= tolerance * scale || return _failed_decomposition(
        "the duals do not satisfy stationarity to the decomposition tolerance",
        diagnostics)

    # ── Held quantities: device dispatch and free taps ──────────────────────
    hold = Tuple{Vector{Int},Vector{Float64}}[]
    hold_labels = String[]
    ledger = get(ctx.extension_state, _PORT_LEDGER_KEY, nothing)
    ports = ledger === nothing ? _DevicePort[] :
        [ledger[key] for key in sort!(collect(keys(ledger));
                                      by=k -> (string(k[1]), k[2], k[3]))]
    for port in ports
        port.kind in (:generator, :ibr, :dc_source) || continue
        rows = _hold_rows(ctx, port, column)
        append!(hold, rows)
        base = "$(port.kind)/$(port.id)/$(port.coil)"
        append!(hold_labels, length(rows) == 1 ? ["$base/P"] : ["$base/P", "$base/Q"])
    end
    taps = get(ctx.vars, :tap, Dict())
    for key in sort!(collect(keys(taps)); by=repr)
        JuMP.is_fixed(taps[key]) && continue
        push!(hold, ([column(taps[key])], [1.0]))
        push!(hold_labels, "tap/$(key isa Tuple ? join(key, "/") : key)")
    end
    # An inventory of where the power the sources supply can go, each priced
    # at the energy tariff: the branch loss total, and what the loads and the
    # standalone shunts draw. Whether it is complete is checked below.
    if energy_price !== nothing
        per_watt = energy_price / 1000.0
        loss = source!(:loss)
        loss_row = length(constraints) + 1
        loss_watts = BMOPFTools.opf_physical_scale(ctx, :W)
        for k in SparseArrays.nzrange(by_row, loss_row)
            loss[row_columns[k]] += per_watt * loss_watts * row_values[k]
        end
        demand = source!(:demand)
        for port in ports
            port.kind in (:load, :dc_load) || continue
            watts = port.domain == :dc ?
                BMOPFTools.opf_dc_coordinate_bases(ctx, port.bus).power :
                BMOPFTools.opf_physical_scale(ctx, :W; bus=port.bus)
            columns, values = first(_hold_rows(ctx, port, column))
            for (c, v) in zip(columns, values)
                demand[c] += per_watt * watts * v
            end
        end
        # A shunt conductance draws Σ G_ij (vr_i vr_j + vi_i vi_j). A shunt that
        # stands for a transformer core is already in the loss total.
        vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
        core = BMOPFTools._core_shunt_owners(ctx.net)
        for (id, shunt) in get(ctx.net, "shunt", Dict())
            shunt isa Dict && !haskey(core, string(id)) || continue
            conductance = _pkm(shunt, "G_")
            conductance === nothing && continue
            bus = String(get(shunt, "bus", ""))
            terminals = string.(get(shunt, "terminal_map", String[]))
            watts = BMOPFTools.opf_physical_scale(ctx, :W; bus=bus)
            for (i, ti) in enumerate(terminals), (j, tj) in enumerate(terminals)
                weight = per_watt * watts * (conductance[i, j] + conductance[j, i])
                iszero(weight) && continue
                haskey(vr, (bus, ti)) && haskey(vr, (bus, tj)) || continue
                demand[column(vr[(bus, ti)])] += weight * JuMP.value(vr[(bus, tj)])
                demand[column(vi[(bus, ti)])] += weight * JuMP.value(vi[(bus, tj)])
            end
        end
    end
    equality_rows = findall(is_equality)
    n_entries = sum(length(columns) for (columns, _) in hold; init=0)
    hold_i = Vector{Int}(undef, n_entries)
    hold_j = Vector{Int}(undef, n_entries)
    hold_v = Vector{Float64}(undef, n_entries)
    entry = 0
    for (row, (columns, values)) in enumerate(hold), (c, v) in zip(columns, values)
        entry += 1
        hold_i[entry] = c; hold_j[entry] = row; hold_v[entry] = v
    end
    # One column per held quantity, over all variables.
    hold_columns = sparse(hold_i, hold_j, hold_v, n, length(hold))[free, :]
    n_equations = length(equality_rows)
    diagnostics["n_equality_rows"] = n_equations
    diagnostics["n_hold_candidates"] = length(hold)
    system = hcat(by_row[free, equality_rows], hold_columns)
    # Scale every equation and held quantity to unit size, so that a row
    # written in small numbers is not mistaken for a dependent one.
    column_scale = ones(size(system, 2))
    system_rows = SparseArrays.nonzeros(system)
    for j in 1:size(system, 2)
        entries = SparseArrays.nzrange(system, j)
        isempty(entries) && continue
        largest = maximum(abs, @view system_rows[entries])
        largest > 0 && (column_scale[j] = 1 / largest)
    end
    system = system * LinearAlgebra.Diagonal(column_scale)
    dropped = String[]
    factorization = try
        if size(system, 2) > size(system, 1)
            # More candidates than degrees of freedom: a control law or an
            # equal pair of bounds already determines some of them. Keep, in
            # order, the candidates that are independent of the equations and
            # of the candidates before them. A fixed column order makes the
            # factorization drop exactly those that are not.
            ordered = LinearAlgebra.qr(system;
                ordering=SparseArrays.SPQR.ORDERING_FIXED)
            kept = _leading_independent_columns(ordered)
            count(<=(n_equations), kept) == n_equations ||
                return _failed_decomposition(
                    "the equality rows of the model are linearly dependent",
                    diagnostics)
            dropped = hold_labels[setdiff(1:length(hold), kept[n_equations+1:end] .- n_equations)]
            system = system[:, kept]
            column_scale = column_scale[kept]
        end
        LinearAlgebra.qr(system)
    catch err
        _rethrow_fatal(err)
        return _failed_decomposition(
            "the decomposition system could not be factorized", diagnostics)
    end
    diagnostics["n_hold_rows"] = size(system, 2) - n_equations
    diagnostics["dropped_holds"] = dropped
    # The response to a withdrawal is unique only if the equations and the held
    # quantities together determine every free variable. Small residuals below
    # do not show that: a direction the sources do not load leaves them small.
    numerical_rank = LinearAlgebra.rank(factorization)
    pivots = abs.(LinearAlgebra.diag(factorization.R))
    diagnostics["rank"] = numerical_rank
    diagnostics["pivot_ratio"] = isempty(pivots) ? 0.0 :
        minimum(pivots) / maximum(pivots)
    size(system, 2) < length(free) && return _failed_decomposition(
        "the model has more free variables than equations and held " *
        "quantities, so the response to a withdrawal is not unique",
        diagnostics)
    numerical_rank == length(free) || return _failed_decomposition(
        "the equations and held quantities are numerically rank deficient in " *
        "the working coordinates (rank $numerical_rank of $(length(free))), " *
        "so a unique response to a withdrawal is not established",
        diagnostics)

    # ── One solve per source ────────────────────────────────────────────────
    solutions = Dict{Symbol,Vector{Float64}}()
    max_residual = 0.0
    for (group, source) in sources
        # The objective part is always reported, as zero when nothing is priced.
        group == :objective || any(!iszero, source) || continue
        rhs = source[free]
        scaled = factorization \ rhs
        residual = norm(system * scaled .- rhs, Inf)
        max_residual = max(max_residual, residual)
        solutions[group] = column_scale .* scaled
    end
    diagnostics["max_residual"] = max_residual
    max_residual <= tolerance * scale || return _failed_decomposition(
        "the decomposition system was not solved to the decomposition tolerance",
        diagnostics)

    # ── Read the KCL rows, and check that the parts sum to the duals ────────
    position = Dict(constraints[row] => k for (k, row) in enumerate(equality_rows))
    ac = Dict{Symbol,Dict{Tuple{String,String},ComplexF64}}()
    dc = Dict{Symbol,Dict{Tuple{String,String},Float64}}()
    sum_mismatch = 0.0
    kcl_dc = get(ctx.vars, :kcl_dc, Dict())
    for (group, solution) in solutions
        ac[group] = Dict{Tuple{String,String},ComplexF64}()
        dc[group] = Dict{Tuple{String,String},Float64}()
        for key in keys(ctx.kcl_r)
            row_r = position[ctx.objects[BMOPFTools.OpfModelKey(:constraint, :kcl_r, key)]]
            row_i = position[ctx.objects[BMOPFTools.OpfModelKey(:constraint, :kcl_i, key)]]
            ac[group][(String(key[1]), String(key[2]))] =
                complex(solution[row_r], solution[row_i])
        end
        for key in keys(kcl_dc)
            row = get(ctx.objects,
                BMOPFTools.OpfModelKey(:constraint, :kcl_dc, key), nothing)
            row === nothing && continue
            dc[group][(String(key[1]), String(key[2]))] = solution[position[row]]
        end
    end
    # `:loss` and `:demand` are shares of the objective part, not parts beside it.
    summed = [group for group in keys(solutions) if group ∉ (:loss, :demand)]
    for key in keys(kcl_dc)
        row = get(ctx.objects,
            BMOPFTools.OpfModelKey(:constraint, :kcl_dc, key), nothing)
        row === nothing && continue
        node = (String(key[1]), String(key[2]))
        total = sum(dc[group][node] for group in summed; init=0.0)
        sum_mismatch = max(sum_mismatch, abs(total - JuMP.dual(row)))
    end
    for key in keys(ctx.kcl_r)
        node = (String(key[1]), String(key[2]))
        total = sum(ac[group][node] for group in summed; init=zero(ComplexF64))
        dual = complex(
            JuMP.dual(ctx.objects[BMOPFTools.OpfModelKey(:constraint, :kcl_r, key)]),
            JuMP.dual(ctx.objects[BMOPFTools.OpfModelKey(:constraint, :kcl_i, key)]))
        sum_mismatch = max(sum_mismatch, abs(total - dual))
    end
    diagnostics["sum_mismatch"] = sum_mismatch
    sum_mismatch <= tolerance * scale || return _failed_decomposition(
        "the parts do not sum to the KCL duals", diagnostics)

    # ── Does the inventory account for the whole objective part? ────────────
    # If the sources supply only the withdrawal, the losses and the listed
    # consumption, then at every node the objective part less the loss and
    # demand shares is the tariff on a withdrawal to earth: conj(μ/V) equal to
    # the tariff, with no reactive part. A priced power that moves under the
    # holds, such as the cost of a voltage-controlling converter, or a
    # consumption the inventory does not list, breaks that, and the objective
    # part is then left whole.
    #
    # The identity is checked as conj(rest) = tariff·conj(V), without dividing
    # by V, at every terminal, and the residual is divided by the largest
    # voltage at the bus. A port's energy part is the difference of two such
    # residuals divided by the port voltage, so a port that carries a price
    # (its voltage at least `min_port_voltage` of that largest voltage) is off
    # the tariff by at most twice this mismatch over `min_port_voltage`. A
    # terminal near earth is not skipped: a consumption there that the
    # inventory does not list would otherwise pass as energy on every port
    # that ends at it.
    if energy_price !== nothing
        share(table, group, node, zero_value) =
            haskey(table, group) ? get(table[group], node, zero_value) : zero_value
        worst = 0.0
        for (bus, terminals) in ctx.bus_terminals
            largest = maximum((abs(complex(JuMP.value(ctx.vars[:vr][(bus, t)]),
                JuMP.value(ctx.vars[:vi][(bus, t)]))) for t in terminals); init=0.0)
            watts = BMOPFTools.opf_physical_scale(ctx, :W; bus=bus)
            largest > 0 || continue
            for t in terminals
                v = complex(JuMP.value(ctx.vars[:vr][(bus, t)]),
                            JuMP.value(ctx.vars[:vi][(bus, t)]))
                node = (bus, t)
                rest = share(ac, :objective, node, zero(ComplexF64)) -
                       share(ac, :loss, node, zero(ComplexF64)) -
                       share(ac, :demand, node, zero(ComplexF64))
                worst = max(worst, abs(1000.0 * conj(rest) / watts -
                                       energy_price * conj(v)) / largest)
            end
        end
        v_dc = get(ctx.vars, :v_dc, Dict())
        for key in keys(v_dc)
            node = (String(key[1]), String(key[2]))
            haskey(get(dc, :objective, Dict()), node) || continue
            v = JuMP.value(v_dc[key])
            largest = maximum((abs(JuMP.value(v_dc[k])) for k in keys(v_dc)
                               if k[1] == key[1]); init=0.0)
            largest > 0 || continue
            watts = BMOPFTools.opf_dc_coordinate_bases(ctx, node[1]).power
            rest = share(dc, :objective, node, 0.0) - share(dc, :loss, node, 0.0) -
                   share(dc, :demand, node, 0.0)
            worst = max(worst, abs(1000.0 * rest / watts - energy_price * v) / largest)
        end
        diagnostics["inventory_mismatch"] = worst
        diagnostics["energy_split"] =
            worst <= 1e-6 * max(abs(energy_price), 1e-9) + 1000.0 * tolerance * scale /
                     BMOPFTools.opf_physical_scale(ctx, :W)
    else
        diagnostics["energy_split"] = false
    end
    return _PriceDecomposition(:assessed, "", ac, dc, diagnostics)
end

# The tariff shared by every voltage-source coil, in currency per kWh, when the
# solved objective is the generation cost and there is one such tariff. Costs
# are stored per working unit of power, so each is brought back to physical
# units with the power base of its own bus before they are compared.
function _reference_energy_price(ctx::OpfContext, objective_kind::Symbol)
    objective_kind == :generation_cost || return nothing
    tariffs = Float64[]
    for source in values(get(ctx.net, "voltage_source", Dict()))
        cost = get(source, "cost", nothing)
        cost isa AbstractVector || return nothing
        watts = BMOPFTools.opf_physical_scale(ctx, :W; bus=String(source["bus"]))
        append!(tariffs, Float64.(cost) ./ watts)
    end
    isempty(tariffs) && return nothing
    reference = first(tariffs)
    all(t -> isapprox(t, reference; rtol=1e-9, atol=0.0), tariffs) || return nothing
    return reference
end

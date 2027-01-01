# Helpers for comparing optimization models entry by entry (model_order_tests.jl).

# Every terminal of `net` renamed by `rename`, with the order of each list kept.
# The roles that the old names implied are declared, since new names imply none.
# `n_ref` is reserved for the grounded return that `from_dss` adds, and keeps its name.
function renamed_terminals(net, rename)
    new(t) = t == BMOPFTools._GROUNDED_REFERENCE_LABEL ? t : rename(t)
    names = Set{String}()
    is_list(key) = key in ("terminal", "terminal_names", "perfectly_grounded_terminals", "neutral_terminal") ||
        startswith(key, "terminal_map") || startswith(key, "dc_terminal_map")
    collect_names(x, key) = nothing
    collect_names(x::AbstractString, key) = is_list(key) && push!(names, x)
    collect_names(x::AbstractVector, key) = foreach(v -> collect_names(v, key), x)
    collect_names(x::AbstractDict, key) = foreach(((k, v),) -> collect_names(v, k), x)
    walk(x, key) = x
    walk(x::AbstractString, key) = is_list(key) ? new(x) : x
    walk(x::AbstractVector, key) = Any[walk(v, key) for v in x]
    # The pole roles of a DC bus are keyed by terminal.
    walk(x::AbstractDict, key) = Dict{String,Any}(
        (k in names && v isa AbstractString ? new(k) : k) => walk(v, k) for (k, v) in x)
    parts = Dict{String,Any}(k => v for (k, v) in net if k != "terminal_conventions")
    collect_names(parts, "")
    out = walk(parts, "")
    neutral, earth = BMOPFTools._neutral_labels(net), BMOPFTools._earth_labels(net)
    role(belongs) = new.(sort!(filter(belongs, collect(names))))
    out["terminal_conventions"] = Dict{String,Any}("neutral" => role(in(neutral)), "earth" => role(in(earth)),
        "phase" => role(t -> !(t in neutral) && !(t in earth)))
    return out
end

# Whether the case may use any terminal names. The coils of an `n_winding` map of
# three or more terminals are read from the names a, b, c and n.
free_terminal_names(net) = all(unit -> all(w -> length(w["terminal_map"]) == 2, unit["windings"]),
    values(get(get(net, "transformer", Dict()), "n_winding", Dict())))

# Name maps that change the alphabetical order and the hash order of the names.
const ANY_NAMES = (
    "reversed" => t -> join(('z' - Int(c) % 26 for c in t)) * bytes2hex(codeunits(t)),
    "scrambled" => t -> "t" * bytes2hex(SHA.sha1(t))[1:8])
const PHASE_ROTATION = ("rotated" => t -> get(Dict("a" => "b", "b" => "c", "c" => "a"), t, t),)

# The rows, columns, coefficients, bounds and start values of a model, in the order
# in which the solver gets them and without the names. `repr` prints every digit.
_model_term(x) = repr(x)
_model_term(f::JuMP.MOI.ScalarNonlinearFunction) =
    string(f.head, "(", join(map(_model_term, f.args), ","), ")")
function model_entries(model)
    columns = [repr((JuMP.index(v).value, JuMP.start_value(v),
                     JuMP.has_lower_bound(v) ? JuMP.lower_bound(v) : nothing,
                     JuMP.has_upper_bound(v) ? JuMP.upper_bound(v) : nothing,
                     JuMP.is_fixed(v) ? JuMP.fix_value(v) : nothing)) for v in JuMP.all_variables(model)]
    rows = String[]
    for (F, S) in JuMP.list_of_constraint_types(model), c in JuMP.all_constraints(model, F, S)
        object = JuMP.constraint_object(c)
        push!(rows, string(_model_term(JuMP.moi_function(object)), " in ", repr(JuMP.moi_set(object))))
    end
    objective = string(JuMP.objective_sense(model), " ",
                       _model_term(JuMP.moi_function(JuMP.objective_function(model))))
    return (; columns, rows, objective)
end

# The model that `solve` builds for `net`, without solving it.
struct _ModelCaptured <: Exception end
function built_model(solve, net; kwargs...)
    captured = Ref{Any}()
    stop(model; _...) = (captured[] = model; throw(_ModelCaptured()))
    try
        solve(net; (model_hook!)=ctx -> JuMP.set_optimize_hook(ctx.model, stop), kwargs...)
    catch err
        err isa _ModelCaptured || rethrow()
    end
    return captured[]
end

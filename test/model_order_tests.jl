# The optimization model must not depend on how terminals are spelled. A `Dict`
# iterates in hash order, so a loop over one that adds variables, constraints or
# terms of a sum gives the solver another model when a name changes. These tests
# rename the terminals, keep the order in which each bus and each terminal map
# lists them, and compare the complete model entry by entry.
#
# The expected model is that of the original case: no stored value is involved.
using Test, BMOPFTools, JuMP, Ipopt
import SHA

isdefined(@__MODULE__, :SOLVED_STATUSES) || include("tolerances.jl")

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

# The element types that no fixture has: a bipole between two converters, with two
# records of every DC type, and capacitors on a four-wire bus.
function dc_and_capacitor_case()
    record(pairs...) = Dict{String,Any}(pairs...)
    bus() = record("terminal_names" => ["a", "b", "c", "n"], "perfectly_grounded_terminals" => ["n"])
    source(bus) = record("bus" => bus, "terminal_map" => ["a", "b", "c", "n"], "v_magnitude" => [230.0, 230.0, 230.0, 0.0],
        "v_angle" => [0.0, -2pi / 3, 2pi / 3, 0.0], "cost" => ones(4))
    capacitor(a, b) = record("bus" => "f1", "terminal_map" => [a, b], "configuration" => "SINGLE_PHASE", "q_rated" => [500.0], "v_nom" => 230.0)
    converter(bus, phase, port, extra...) = record("bus" => bus, "terminal_map" => [phase, "n"], "topology" => "SINGLE_PHASE",
        "prime_mover" => "GENERIC", "s_max" => [2e4], "q_min" => [0.0], "q_max" => [0.0], "dc_bus" => port[1], "dc_terminal_map" => [port[2], "m"], extra...)
    dc_bus() = record("terminal_names" => ["p", "q", "m"], "v_dc_nom" => [800.0, -800.0, 0.0],
        "pole" => record("p" => "POSITIVE", "q" => "NEGATIVE", "m" => "METALLIC_RETURN"))
    at(bus, pole, extra...) = record("dc_bus" => bus, "terminal_map" => [pole, "m"], extra...)
    return record("bus" => record("f1" => bus(), "f2" => bus()),
        "voltage_source" => record("s1" => source("f1"), "s2" => source("f2")),
        "capacitor" => record("c1" => capacitor("a", "n"), "c2" => capacitor("b", "c")),
        "ibr" => record("vp" => converter("f1", "a", ("A", "p"), "dc_control" => "V", "dc_v_set" => 800.0),
            "vq" => converter("f1", "b", ("A", "q"), "dc_control" => "V", "dc_v_set" => 800.0),
            "pp" => converter("f2", "a", ("B", "p")), "pq" => converter("f2", "b", ("B", "q"))),
        "dc_bus" => record("A" => dc_bus(), "B" => dc_bus()),
        "dc_branch" => record((id => record("dc_bus_from" => "A", "dc_bus_to" => "B", "terminal_map_from" => ["p", "q", "m"],
            "terminal_map_to" => ["p", "q", "m"], "r" => [r, r, r]) for (id, r) in ("k1" => 0.1, "k2" => 0.2))...),
        "dc_grounding" => record("gA" => record("dc_bus" => "A", "terminal" => "m"),
            "gB" => record("dc_bus" => "B", "terminal" => "m", "r" => 5.0)),
        "dc_load" => record("lp" => at("B", "p", "p" => 1000.0), "lq" => at("B", "q", "p" => 500.0)),
        "dc_source" => record("sp" => at("A", "p", "p" => 300.0), "sq" => at("A", "q", "p" => 200.0)))
end

# Two more ways to build a model: with the network losses as the objective, and with
# two coupled periods. Both add terms that `solve_opf` alone does not.
function solve_loss_opf(net; model_hook!, per_unit)
    function hook(ctx)
        JuMP.set_objective(ctx.model, MIN_SENSE, opf_total_loss(ctx))
        model_hook!(ctx)
    end
    return solve_opf(net; (model_hook!)=hook, per_unit)
end
solve_two_periods(net; model_hook!, per_unit) = solve_multiperiod_opf([net, net];
    duration_hours=1.0, (model_hook!)=(ctx, _) -> model_hook!(ctx), per_unit)

@testset "renaming terminals leaves the model unchanged" begin
    root = joinpath(@__DIR__, "data")
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    attempt(f) = try f() catch err; err isa InterruptException && rethrow(); nothing end
    built = Dict{String,Int}()
    components = Set{String}()
    cases = Pair{String,Any}["a bipole and two capacitors" => dc_and_capacitor_case()]
    for (dir, _, files) in walkdir(root), file in files
        path = joinpath(dir, file)
        name = replace(relpath(path, root), '\\' => '/')
        json = endswith(file, ".json")
        json || endswith(lowercase(file), ".dss") || continue
        json && !occursin("\"bus\"", read(path, String)) && continue
        # Partial records among the fixtures do not read or build; others test that.
        net = quiet(() -> attempt(() -> json ? parse_bmopf(path) : from_dss(path)))
        net === nothing || push!(cases, name => net)
    end
    for (name, net) in cases
        maps = free_terminal_names(net) ? ANY_NAMES : PHASE_ROTATION
        for (k, (kind, solve)) in enumerate(("pf" => solve_pf, "opf" => solve_opf, "feasibility" => solve_feasibility_opf,
                                                "losses" => solve_loss_opf, "periods" => solve_two_periods)),
                per_unit in (true, false)
            original = quiet(() -> attempt(() -> model_entries(built_model(solve, net; per_unit))))
            original === nothing && continue
            _, rename = maps[mod1(k + per_unit, length(maps))]
            renamed = quiet(() -> model_entries(built_model(solve, renamed_terminals(net, rename); per_unit)))
            same = [part for part in keys(original) if original[part] == renamed[part]]
            @test (name, kind, per_unit, same) == (name, kind, per_unit, collect(keys(original)))
            built[kind] = get(built, kind, 0) + 1
            union!(components, (c for (c, v) in net if v isa AbstractDict && !isempty(v)),
                   keys(get(net, "transformer", Dict())))
        end
    end
    # The fixtures reach every loop that adds rows or columns.
    @test issubset(("line", "switch", "load", "shunt", "capacitor", "generator", "ibr", "voltage_source",
                    "dc_bus", "dc_branch", "dc_load", "dc_source", "single_phase", "center_tap", "wye_delta",
                    "delta_wye", "n_winding", "single_phase_autotransformer", "open_delta_regulator"), components)
    @test get(built, "pf", 0) < get(built, "opf", 0) # solve_pf refuses a dispatch range
    @test all(kind -> get(built, kind, 0) > 100, ("pf", "opf", "feasibility", "losses", "periods"))
end

# The order that a bus lists is part of the case, and the comparison above must be
# able to fail: listing the terminals of a bus in another order moves their columns.
@testset "the listed order of the terminals sets the order of the model" begin
    net = parse_bmopf(joinpath(@__DIR__, "data", "neutral_only_link.json"))
    other = deepcopy(net)
    reverse!(other["bus"]["b"]["terminal_names"])
    columns(net) = name.(all_variables(built_model(solve_opf, net)))
    @test columns(net) != columns(other)
    @test sort(columns(net)) == sort(columns(other))
    order = BMOPFTools._ordered_terminals
    listed = Dict("b" => ["z", "a"], "a" => ["n", "c"])
    @test order(listed) == [("a", "n"), ("a", "c"), ("b", "z"), ("b", "a")]
    @test order(listed, Set([("b", "a"), ("a", "n")])) == [("a", "n"), ("b", "a")]
    @test order(listed, Set([("q", "b"), ("b", "a"), ("q", "a")])) == [("b", "a"), ("q", "a"), ("q", "b")]
end

# A split-phase transformer without load, its center tap earthed through 25 ohm. In
# hash order the number of linear-solver settings that solve it depended on the names.
@testset "renaming terminals leaves the outcome of a solve unchanged" begin
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    net = quiet(() -> from_dss(joinpath(@__DIR__, "data", "transformer_interoperability", "center_tap.dss")))
    earth!(net, id, bus, terminal, ohm) = (get!(net, "shunt", Dict{String,Any}())[id] = Dict{String,Any}(
        "bus" => bus, "terminal_map" => [terminal], "G_1_1" => 1 / ohm, "B_1_1" => 0.0); net)
    earth!(net, "center_tap", "t", "n", 25.0)
    optimizers = [optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "max_iter" => 1000,
                      "mumps_pivtol" => pivtol, "mumps_scaling" => scaling)
                  for scaling in (77, 0, 8) for pivtol in (1e-6, 1e-3, 1e-1)]
    function outcomes(net; per_unit)
        prepared = quiet(() -> first(augment_case(net)))
        iterations(ctx, result) = result["iterations"] = barrier_iterations(ctx.model)
        return [begin
                    result = quiet(() -> solve_opf(prepared; optimizer, per_unit, (solution_hook!)=iterations))
                    (result["termination_status"], result["iterations"])
                end for optimizer in optimizers]
    end
    names = (("1", "4", "2"), ("r", "m", "s"), ("u", "v", "w"), ("A", "G", "B"))
    for per_unit in (true, false)
        reference = outcomes(net; per_unit)
        for (a, n, b) in names
            renamed = renamed_terminals(net, t -> get(Dict("a" => a, "n" => n, "b" => b), t, t))
            @test outcomes(renamed; per_unit) == reference
        end
    end
    # What makes the verdict depend on rounding is not the 25 ohm: without load no
    # equation fixes the primary neutral. Tie it to earth and every setting solves.
    tied = earth!(deepcopy(net), "primary_neutral", "f", "n", 1.0)
    for per_unit in (true, false)
        @test all(outcome -> first(outcome) in SOLVED_STATUSES, outcomes(tied; per_unit))
    end
end

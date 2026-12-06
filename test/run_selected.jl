# Run a selected part of the test suite.
#
#     julia --project=test --startup-file=no test/run_selected.jl PATTERN...
#     julia --project=test --startup-file=no test/run_selected.jl --list [PATTERN...]
#
# Each PATTERN is matched, case-insensitively and as a substring, against the
# names of the test sets in `test/runtests.jl` and against the file names it
# includes. For example:
#
#     test/run_selected.jl opf_warm_start      # one included file
#     test/run_selected.jl "IBR element"       # one inline test set
#     test/run_selected.jl lineconstants ybus  # several
#
# The script does not keep a second list of tests. It parses `runtests.jl`,
# keeps the setup code (imports, backend detection, shared helpers and
# fixtures, and includes of files that are not `*_tests.jl`), drops every test
# set and test-file `include` that matches no pattern, and evaluates what is
# left. A test set that does not match but contains a
# matching `include` or nested test set is kept with only its matching parts,
# so gates such as "skip when JuMP is missing" still apply.
#
# The full suite (`test/runtests.jl`) remains the gate for a pull request. A
# selected run can miss an interaction between test sets.

module SelectiveRun

const RUNTESTS = joinpath(@__DIR__, "runtests.jl")

_matches(name::AbstractString, patterns) =
    any(p -> occursin(lowercase(p), lowercase(name)), patterns)

_is_macro(ex, name::Symbol) =
    ex isa Expr && ex.head === :macrocall && ex.args[1] === name

# The file of `include("name_tests.jl")`, or `nothing` for any other
# expression. An include of a file that is not a test file (shared helpers,
# named tolerances) is setup and is always kept.
function _include_file(ex)
    ex isa Expr && ex.head === :call && ex.args[1] === :include || return nothing
    length(ex.args) == 2 && ex.args[2] isa AbstractString || return nothing
    endswith(ex.args[2], "_tests.jl") || return nothing
    return ex.args[2]
end

# The name of a `@testset`, as written. An interpolated name is returned as
# source text, which is still useful to match against.
function _testset_name(ex)
    for arg in ex.args[3:end]
        arg isa AbstractString && return arg
        arg isa Expr && arg.head === :string && return string(arg)
    end
    return ""
end

"""
    prune(ex, patterns) -> (pruned, selected)

Remove from `ex` every test set and `include` that matches none of `patterns`.
`selected` counts the selectable units that were kept. A statement that is
neither a test set nor an `include` is setup: it is returned unchanged with a
count of zero, and its container decides whether it survives.
"""
function prune(ex, patterns)
    file = _include_file(ex)
    if file !== nothing
        return _matches(file, patterns) ? (ex, 1) : (nothing, 0)
    end
    ex isa Expr || return (ex, 0)
    if _is_macro(ex, Symbol("@testset"))
        _matches(_testset_name(ex), patterns) && return (ex, 1)
        body, selected = prune(ex.args[end], patterns)
        selected == 0 && return (nothing, 0)
        return (Expr(:macrocall, ex.args[1:end-1]..., body), selected)
    elseif ex.head === :block || ex.head === :toplevel
        kept = Any[]
        total = 0
        for arg in ex.args
            pruned, selected = prune(arg, patterns)
            total += selected
            # Setup statements stay; an unselected test set or include goes.
            pruned === nothing || push!(kept, pruned)
        end
        return (Expr(ex.head, kept...), total)
    elseif ex.head === :&& || ex.head === :||
        # `condition && include("file.jl")`
        _is_selectable(ex.args[end]) || return (ex, 0)
        pruned, selected = prune(ex.args[end], patterns)
        selected == 0 && return (nothing, 0)
        return (Expr(ex.head, ex.args[1:end-1]..., pruned), selected)
    elseif ex.head === :if || ex.head === :elseif
        _contains_selectable(ex) || return (ex, 0)
        args = Any[ex.args[1]]
        total = 0
        for branch in ex.args[2:end]
            pruned, selected = prune(branch, patterns)
            total += selected
            push!(args, pruned === nothing ? Expr(:block) : pruned)
        end
        total == 0 && return (nothing, 0)
        return (Expr(ex.head, args...), total)
    end
    return (ex, 0)
end

_is_selectable(ex) =
    _include_file(ex) !== nothing || _is_macro(ex, Symbol("@testset")) ||
    (ex isa Expr && ex.head in (:&&, :||) && _is_selectable(ex.args[end]))

function _contains_selectable(ex)
    _is_selectable(ex) && return true
    ex isa Expr && ex.head in (:block, :if, :elseif) || return false
    return any(_contains_selectable, ex.args)
end

"""
    selectable_names(ex) -> Vector{String}

The test-set names and included file names in `ex`, in source order, each
indented by its nesting depth.
"""
function selectable_names(ex, depth::Int=0, out::Vector{String}=String[])
    file = _include_file(ex)
    if file !== nothing
        push!(out, "  "^depth * file)
    elseif _is_macro(ex, Symbol("@testset"))
        push!(out, "  "^depth * _testset_name(ex))
        selectable_names(ex.args[end], depth + 1, out)
    elseif ex isa Expr && ex.head in (:block, :toplevel, :if, :elseif, :&&, :||)
        foreach(arg -> selectable_names(arg, depth, out), ex.args)
    end
    return out
end

parse_runtests(path::AbstractString=RUNTESTS) =
    Meta.parseall(read(path, String); filename=path)

"""
    select(patterns; path) -> (statements, selected)

The top-level statements of `runtests.jl` that a selected run evaluates.
"""
function select(patterns; path::AbstractString=RUNTESTS)
    statements = Any[]
    total = 0
    location = LineNumberNode(1, Symbol(path))
    for ex in parse_runtests(path).args
        if ex isa LineNumberNode
            location = ex
            continue
        end
        pruned, selected = prune(ex, patterns)
        total += selected
        # Keep the source location so a failure points into runtests.jl.
        pruned === nothing || push!(statements, Expr(:toplevel, location, pruned))
    end
    return (statements, total)
end

function main(args)
    list = "--list" in args
    patterns = filter(!startswith("--"), args)
    if list
        names = selectable_names(parse_runtests())
        isempty(patterns) || filter!(n -> _matches(n, patterns), names)
        foreach(println, names)
        return 0
    end
    if isempty(patterns)
        println(stderr, "usage: run_selected.jl [--list] PATTERN...")
        return 2
    end
    statements, selected = select(patterns)
    if selected == 0
        println(stderr, "No test set or included file matches: ",
                join(patterns, ", "), ". Try --list.")
        return 2
    end
    @info "Selected run" patterns units = selected
    for statement in statements
        Core.eval(Main, statement)
    end
    return 0
end

end # module

if abspath(PROGRAM_FILE) == @__FILE__
    exit(SelectiveRun.main(ARGS))
end

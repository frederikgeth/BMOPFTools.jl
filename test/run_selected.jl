# Run a selected part of the test suite.
#
#     julia --project=test --startup-file=no test/run_selected.jl PATTERN...
#     julia --project=test --startup-file=no test/run_selected.jl --list [PATTERN...]
#     julia --project=test --startup-file=no test/run_selected.jl --exact NAME...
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
# Test files share helpers: one file may call a function, or rely on an
# import, that an earlier file brought in. So a test file that matches no
# pattern is not skipped altogether. Its setup is still evaluated, under the
# same gates: its imports and its top-level definitions, without its test sets
# and without any loop or block that contains tests.
#
# The full suite (`test/runtests.jl`) remains the gate for a pull request. A
# selected run can miss an interaction between test sets.

module SelectiveRun

const RUNTESTS = joinpath(@__DIR__, "runtests.jl")

# With `--exact`, a pattern must equal a test-set name or an included file name
# (case-insensitively) rather than occur in it: `opf_tests.jl` then selects that
# file and not `case_development_opf_tests.jl`. The mode is an argument of the
# selection, not global state, so tests that call `prune` while an exact run
# is in progress still get substring matching.
_matches(name::AbstractString, patterns; exact::Bool=false) = exact ?
    any(p -> lowercase(p) == lowercase(name), patterns) :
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

_is_test_macro(ex) = ex isa Expr && ex.head === :macrocall &&
    ex.args[1] isa Symbol && startswith(String(ex.args[1]), "@test")

_contains_tests(ex) = _is_test_macro(ex) || _include_file(ex) !== nothing ||
    (ex isa Expr && any(_contains_tests, ex.args))

# `include(SelectiveRun.setup_only, "name_tests.jl")`: evaluate the setup of
# a test file that was not selected.
_setup_include(file) = Expr(:call, :include, :(SelectiveRun.setup_only), file)

# What is left of an unselected test set: the test files it includes, each
# reduced to its setup, under the conditions that guard them.
function _include_skeleton(ex)
    file = _include_file(ex)
    file === nothing || return _setup_include(file)
    ex isa Expr || return nothing
    if _is_macro(ex, Symbol("@testset"))
        return _include_skeleton(ex.args[end])
    elseif ex.head === :block || ex.head === :toplevel
        kept = filter(!isnothing, map(_include_skeleton, ex.args))
        return isempty(kept) ? nothing : Expr(ex.head, kept...)
    elseif ex.head === :&& || ex.head === :||
        last = _include_skeleton(ex.args[end])
        return last === nothing ? nothing : Expr(ex.head, ex.args[1:end-1]..., last)
    elseif ex.head === :if || ex.head === :elseif
        branches = map(_include_skeleton, ex.args[2:end])
        all(isnothing, branches) && return nothing
        return Expr(ex.head, ex.args[1],
                    (b === nothing ? Expr(:block) : b for b in branches)...)
    end
    return nothing
end

"""
    setup_only(ex)

The setup part of one top-level expression of a test file, for use as
`include(setup_only, file)`. Imports, definitions and other statements are
kept. A test set, a test macro, and a loop or `let` block that contains tests
are removed; a conditional keeps its condition and the setup of its branches.
An included test file is in turn reduced to its setup.
"""
function setup_only(ex)
    file = _include_file(ex)
    file === nothing || return _setup_include(file)
    ex isa Expr || return ex
    _is_macro(ex, Symbol("@testset")) && return _include_skeleton(ex.args[end])
    _is_test_macro(ex) && return nothing
    if ex.head === :block || ex.head === :toplevel
        return Expr(ex.head, filter(!isnothing, map(setup_only, ex.args))...)
    elseif ex.head === :&& || ex.head === :||
        _contains_tests(ex.args[end]) || return ex
        last = setup_only(ex.args[end])
        return last === nothing ? nothing : Expr(ex.head, ex.args[1:end-1]..., last)
    elseif ex.head === :if || ex.head === :elseif
        _contains_tests(ex) || return ex
        branches = map(setup_only, ex.args[2:end])
        return Expr(ex.head, ex.args[1],
                    (b === nothing ? Expr(:block) : b for b in branches)...)
    elseif ex.head in (:for, :while, :let, :try)
        return _contains_tests(ex) ? nothing : ex
    end
    return ex
end

"""
    prune(ex, patterns; exact=false, units=false, wrap=nothing) -> (pruned, selected)

Remove from `ex` every test set and `include` that matches none of `patterns`.
`selected` counts the selectable units that were kept. A statement that is
neither a test set nor an `include` is setup: it is returned unchanged with a
count of zero, and its container decides whether it survives. An unselected
test file is replaced by an include of its setup (see [`setup_only`](@ref)).

With `units`, names refer to the units of [`unit_names`](@ref): a test set
inside an unselected unit is not matched, even if its name is.

With `wrap`, each selected test set or `include` is replaced by
`wrap(name, statement)`, for example to time it.
"""
function prune(ex, patterns; exact::Bool=false, units::Bool=false, wrap=nothing)
    wrapped(name, unit) = wrap === nothing ? unit : wrap(name, unit)
    file = _include_file(ex)
    if file !== nothing
        return _matches(file, patterns; exact) ? (wrapped(file, ex), 1) : (_setup_include(file), 0)
    end
    ex isa Expr || return (ex, 0)
    if _is_macro(ex, Symbol("@testset"))
        name = _testset_name(ex)
        _matches(name, patterns; exact) && return (wrapped(name, ex), 1)
        units && !_contains_include(ex) && return (nothing, 0)
        body, selected = prune(ex.args[end], patterns; exact, units, wrap)
        selected == 0 && return (_include_skeleton(ex.args[end]), 0)
        return (Expr(:macrocall, ex.args[1:end-1]..., body), selected)
    elseif ex.head === :block || ex.head === :toplevel
        kept = Any[]
        total = 0
        for arg in ex.args
            pruned, selected = prune(arg, patterns; exact, units, wrap)
            total += selected
            # Setup statements stay; an unselected test set or include goes.
            pruned === nothing || push!(kept, pruned)
        end
        return (Expr(ex.head, kept...), total)
    elseif ex.head === :&& || ex.head === :||
        # `condition && include("file.jl")`
        _is_selectable(ex.args[end]) || return (ex, 0)
        pruned, selected = prune(ex.args[end], patterns; exact, units, wrap)
        pruned === nothing && return (nothing, 0)
        return (Expr(ex.head, ex.args[1:end-1]..., pruned), selected)
    elseif ex.head === :if || ex.head === :elseif
        _contains_selectable(ex) || return (ex, 0)
        args = Any[ex.args[1]]
        total = 0
        for branch in ex.args[2:end]
            pruned, selected = prune(branch, patterns; exact, units, wrap)
            total += selected
            push!(args, pruned === nothing ? Expr(:block) : pruned)
        end
        total == 0 && return (_include_skeleton(ex), 0)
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

_contains_include(ex) = _include_file(ex) !== nothing ||
    (ex isa Expr && any(_contains_include, ex.args))

"""
    unit_names(ex) -> Vector{String}

The units a suite can be divided into: every included test file, and every
test set that includes no test file and is not inside another such test set.
Matching on these names must select each unit once, so a name that
occurs twice, or is also the name of a test set around other units, is an
error.
"""
function unit_names(ex)
    units = String[]
    containers = String[]
    function visit(ex)
        file = _include_file(ex)
        if file !== nothing
            push!(units, file)
        elseif _is_macro(ex, Symbol("@testset")) && !_contains_include(ex)
            push!(units, _testset_name(ex))
        elseif ex isa Expr
            _is_macro(ex, Symbol("@testset")) && push!(containers, _testset_name(ex))
            foreach(visit, ex.args)
        end
    end
    visit(ex)
    names = lowercase.(vcat(units, unique(containers)))
    repeated = unique(filter(n -> count(==(n), names) > 1, names))
    isempty(repeated) || error("test units need distinct names; repeated: ", join(repeated, ", "))
    return units
end

"""
    unmatched(names; path) -> Vector{String}

The names that equal no test-set name and no included file name of
`runtests.jl` (case-insensitively), for `--exact`.
"""
function unmatched(names; path::AbstractString=RUNTESTS)
    known = Set(lowercase(strip(n)) for n in selectable_names(parse_runtests(path)))
    return [n for n in names if !(lowercase(n) in known)]
end

"""
    select(patterns; path, exact=false, units=false, wrap=nothing) -> (statements, selected)

The top-level statements of `runtests.jl` that a selected run evaluates.
"""
function select(patterns; path::AbstractString=RUNTESTS, exact::Bool=false, units::Bool=false, wrap=nothing)
    statements = Any[]
    total = 0
    location = LineNumberNode(1, Symbol(path))
    for ex in parse_runtests(path).args
        if ex isa LineNumberNode
            location = ex
            continue
        end
        pruned, selected = prune(ex, patterns; exact, units, wrap)
        total += selected
        # Keep the source location so a failure points into runtests.jl.
        pruned === nothing || push!(statements, Expr(:toplevel, location, pruned))
    end
    return (statements, total)
end

function main(args)
    list = "--list" in args
    exact = "--exact" in args
    patterns = filter(!startswith("--"), args)
    if list
        names = selectable_names(parse_runtests())
        isempty(patterns) || filter!(n -> _matches(strip(n), patterns; exact), names)
        foreach(println, names)
        return 0
    end
    if isempty(patterns)
        println(stderr, "usage: run_selected.jl [--list] [--exact] PATTERN...")
        return 2
    end
    if exact
        # Every name must select something: one valid name must not let a
        # misspelled companion go unnoticed.
        missing_names = unmatched(patterns)
        if !isempty(missing_names)
            println(stderr, "No test set or included file is named: ",
                    join(missing_names, ", "), ". Try --list.")
            return 2
        end
    end
    statements, selected = select(patterns; exact)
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

# The validation matrix (knowledge/validation_matrix.toml) is the source of the
# matrix on the validation page. This is a reference-integrity check. It
# verifies that what the matrix cites exists and says what the matrix records:
#
#   * every cited test file exists and contains a test set of the cited name;
#   * every cited fixture exists and is named, as a string in code, inside one
#     of the cited test sets (a mention in a comment does not count);
#   * a test set cited as an OpenDSS comparison refers to OpenDSS in its code
#     or in a helper it calls, and a file cited as a comparison with another
#     tool refers to that tool;
#   * where a cell records `atol` and `rtol`, they equal the loosest values the
#     cited test sets pass to the voltage-comparison helpers, with the helper's
#     own defaults filled in.
#
# It does not verify the scientific claim. Whether an assertion is the right
# one, and whether its expected value is independent of the code under test,
# is a matter for review.

import TOML

isdefined(Main, :SelectiveRun) || include("run_selected.jl")

# Helpers whose `atol` and `rtol` keywords set the threshold of a comparison.
const _VM_COMPARATORS = (:_cmp_volts, :compare_volts, :_run_center_tap_case)

function _vm_walk(f, ex)
    f(ex)
    ex isa Expr && foreach(arg -> _vm_walk(f, arg), ex.args)
    return nothing
end

# The name of a test set as it is written in the source, interpolation
# included: `"$kind ($kind.md)"` is reported as `$kind ($kind.md)`.
function _vm_testset_name(ex)
    for arg in ex.args[3:end]
        arg isa AbstractString && return String(arg)
        arg isa Expr && arg.head === :string || continue
        return join(part isa AbstractString ? part :
                    part isa Symbol ? "\$" * String(part) : "\$(" * string(part) * ")"
                    for part in arg.args)
    end
    return ""
end

# Test-set name => the body of every test set of that name in a parsed file.
function _vm_testsets(ast)
    found = Dict{String,Vector{Any}}()
    _vm_walk(ast) do ex
        SelectiveRun._is_macro(ex, Symbol("@testset")) || return
        push!(get!(found, _vm_testset_name(ex), Any[]), ex.args[end])
    end
    return found
end

# The identifiers and string literals of an expression. Comments are not part
# of a parsed expression, so they never appear here.
function _vm_tokens(ex)
    tokens = String[]
    _vm_walk(ex) do node
        node isa Union{Symbol,AbstractString} && push!(tokens, String(node))
    end
    return tokens
end

# Function name => the tokens of its definitions, for the helpers a test set
# calls. A test set that reaches OpenDSS through `_check_case(...)` refers to
# OpenDSS in the helper, not in its own body.
function _vm_helper_tokens(asts)
    helpers = Dict{String,Vector{String}}()
    for ast in asts
        _vm_walk(ast) do ex
            ex isa Expr && ex.head in (:function, :(=)) || return
            signature = ex.args[1]
            while signature isa Expr && signature.head in (:(::), :where)
                signature = signature.args[1]
            end
            signature isa Expr && signature.head === :call || return
            signature.args[1] isa Symbol || return
            append!(get!(helpers, String(signature.args[1]), String[]), _vm_tokens(ex))
        end
    end
    return helpers
end

_vm_keyword_name(ex) = ex isa Expr && ex.head === :(::) ? ex.args[1] : ex

# Comparator name => keyword => default expression, from the definitions.
function _vm_keyword_defaults(asts)
    defaults = Dict{Symbol,Dict{Symbol,Any}}()
    for ast in asts
        _vm_walk(ast) do ex
            ex isa Expr && ex.head === :function || return
            signature = ex.args[1]
            signature isa Expr && signature.head === :(::) && (signature = signature.args[1])
            signature isa Expr && signature.head === :call || return
            signature.args[1] in _VM_COMPARATORS || return
            keywords = Dict{Symbol,Any}()
            for arg in signature.args[2:end]
                arg isa Expr && arg.head === :parameters || continue
                for keyword in arg.args
                    keyword isa Expr && keyword.head === :kw || continue
                    keywords[_vm_keyword_name(keyword.args[1])] = keyword.args[2]
                end
            end
            defaults[signature.args[1]] = keywords
        end
    end
    return defaults
end

# A literal, or a constant of test/tolerances.jl; `nothing` for anything else.
_vm_value(x::Real) = Float64(x)
_vm_value(x::Symbol) = isdefined(Main, x) && getfield(Main, x) isa Real ?
    Float64(getfield(Main, x)) : nothing
_vm_value(_) = nothing

# The (atol, rtol) in force at every comparator call in a test-set body.
function _vm_call_tolerances(body, defaults)
    calls = @NamedTuple{atol::Union{Float64,Nothing},rtol::Union{Float64,Nothing}}[]
    _vm_walk(body) do ex
        ex isa Expr && ex.head === :call && ex.args[1] in _VM_COMPARATORS || return
        given = Dict{Symbol,Any}()
        for arg in ex.args[2:end]
            arg isa Expr || continue
            keywords = arg.head === :parameters ? arg.args : arg.head === :kw ? [arg] : []
            for keyword in keywords
                if keyword isa Expr && keyword.head === :kw
                    given[keyword.args[1]] = keyword.args[2]
                elseif keyword isa Symbol      # `; atol` shorthand
                    given[keyword] = nothing
                end
            end
        end
        default = defaults[ex.args[1]]
        push!(calls, (atol=_vm_value(get(given, :atol, default[:atol])),
                      rtol=_vm_value(get(given, :rtol, default[:rtol]))))
    end
    return calls
end

@testset "Validation matrix" begin
    root = normpath(joinpath(@__DIR__, ".."))
    matrix = TOML.parsefile(joinpath(root, "knowledge", "validation_matrix.toml"))
    kinds = matrix["kinds"]
    rows = matrix["row"]

    @test matrix["schema"] == "bmopftools.validation_matrix/v2"
    @test allunique(kinds)
    @test allunique(row["id"] for row in rows)

    parsed = Dict{String,Any}()
    parse_test(path) = get!(parsed, path) do
        Meta.parseall(read(joinpath(root, path), String); filename=path)
    end
    test_asts = [parse_test(joinpath("test", file)) for file in readdir(@__DIR__)
                 if endswith(file, ".jl")]
    defaults = _vm_keyword_defaults(test_asts)
    helpers = _vm_helper_tokens(test_asts)
    # The tokens of a test-set body and of the helpers it calls, one level deep.
    with_helpers(body) = vcat(body, (helpers[name] for name in unique(body)
                                     if haskey(helpers, name))...)
    @test issetequal(keys(defaults), _VM_COMPARATORS)

    # What the code of a cited test must mention to count as each comparative
    # kind: per test set for OpenDSS, per file for a stored cross-tool result.
    opendss_marker = r"ods|opendss|\.dss"i
    cross_tool_marker = r"PowerModelsDistribution|PMD"

    for row in rows
        @testset "$(row["id"])" begin
            @test !isempty(strip(row["component"]))
            evidence = get(row, "evidence", [])
            gaps = get(row, "gaps", Dict())
            @test !isempty(evidence)
            # One cell per kind, and a kind is evidence or a stated gap, not both.
            evidence_kinds = [cell["kind"] for cell in evidence]
            @test allunique(evidence_kinds)
            @test issubset(evidence_kinds, kinds)
            @test issubset(keys(gaps), kinds)
            @test isempty(intersect(evidence_kinds, keys(gaps)))
            @test all(reason -> !isempty(strip(reason)), values(gaps))

            for cell in evidence, check in get(cell, "check", [Dict()])
                @testset "$(cell["kind"]): $(get(check, "test", "no check"))" begin
                    # Every cell cites at least one test set, with what it
                    # compares, in which unit, and within what threshold.
                    for field in ("test", "observable", "unit", "threshold")
                        @test !isempty(strip(get(check, field, "")))
                    end
                    path = get(check, "test", "")
                    names = get(check, "testsets", String[])
                    @test !isempty(names)
                    @test startswith(path, "test/") && endswith(path, "_tests.jl")
                    @test isfile(joinpath(root, path))
                    isfile(joinpath(root, path)) || continue

                    testsets = _vm_testsets(parse_test(path))
                    missing_names = filter(name -> !haskey(testsets, name), names)
                    isempty(missing_names) ||
                        @error "No such test set in $path" missing_names
                    @test isempty(missing_names)
                    bodies = [body for name in names if haskey(testsets, name)
                              for body in testsets[name]]
                    tokens = [_vm_tokens(body) for body in bodies]

                    for fixture in get(check, "fixtures", String[])
                        @test isfile(joinpath(root, fixture))
                        @test any(body -> any(endswith(basename(fixture)), body), tokens)
                    end
                    if cell["kind"] == "opendss"
                        @test all(body -> any(contains(opendss_marker), with_helpers(body)), tokens)
                    elseif cell["kind"] == "cross_tool"
                        @test any(contains(cross_tool_marker), _vm_tokens(parse_test(path)))
                    end

                    # A recorded atol/rtol is the loosest one the cited test
                    # sets use, and each of them makes such a comparison.
                    @test haskey(check, "atol") == haskey(check, "rtol")
                    if haskey(check, "atol") && haskey(check, "rtol")
                        calls = [_vm_call_tolerances(body, defaults) for body in bodies]
                        @test all(!isempty, calls)
                        flat = reduce(vcat, calls; init=eltype(eltype(calls))[])
                        resolved = all(c -> c.atol !== nothing && c.rtol !== nothing, flat)
                        @test resolved
                        if resolved && !isempty(flat)
                            @test maximum(c.atol for c in flat) == check["atol"]
                            @test maximum(c.rtol for c in flat) == check["rtol"]
                        end
                    end
                end
            end
        end
    end
end

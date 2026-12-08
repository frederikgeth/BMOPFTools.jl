# Generate docs/src/verification/evidence_records.md from the evidence records
# of knowledge/validation_matrix.toml (checks that carry an `id`).
#
# The page is written at documentation build time by docs/make.jl and is not
# committed (it is listed in .gitignore): headings produced by an `@eval` block
# get no anchors, and each record needs a stable anchor of its own,
# `record-<id>`. Test sets and fixtures are linked at the commit being
# documented, so a link shows the assertion the page describes.

import TOML

const _RECORD_LABELS = Dict(
    "origin" => Dict(
        "derived" => "derived (a closed form, or the limit or law itself)",
        "recomputed_live" => "recomputed live by the reference tool at test time",
        "stored_external" => "stored from another tool or a publication",
        "self_regression" => "this package's own earlier value"),
    "claim" => Dict(
        "agrees" => "agrees with the reference",
        "binding" => "the limited quantity is at its bound, recomputed independently",
        "distinguishes" => "rejects the named alternative",
        "satisfied" => "the quantity is shown within its bound"),
    "execution" => Dict("ci" => "in CI", "manual" => "by hand", "skipped" => "skipped"))

# A dollar sign would open math, and an underscore outside a code span would
# open emphasis (`V_k = E_k` reads as `V*k = E*k`).
function _record_plain(text)
    parts = String.(split(replace(text, "\$" => "\\\$"), '`'))
    parts[1:2:end] .= replace.(parts[1:2:end], "_" => "\\_")
    return join(parts, '`')
end

function _record_commit(root)
    try
        return readchomp(`git -C $root rev-parse HEAD`)
    catch
        return "main"
    end
end

# The line of `@testset "name"` in a test file, or `nothing`.
function _testset_line(root, path, name)
    lines = readlines(joinpath(root, path))
    needle = "@testset \"" * name * "\""
    return findfirst(line -> occursin(needle, line), lines)
end

function write_evidence_records(root::AbstractString, out::AbstractString)
    matrix = TOML.parsefile(joinpath(root, "knowledge", "validation_matrix.toml"))
    commit = _record_commit(root)
    blob(path) = "https://github.com/frederikgeth/BMOPFTools.jl/blob/$commit/$path"
    function testset_link(path, name)
        line = _testset_line(root, path, name)
        line === nothing && error("evidence records: no test set \"$name\" in $path")
        return "[`" * name * "`](" * blob(path) * "#L$line)"
    end
    io = IOBuffer()
    println(io, """
    ```@meta
    EditURL = "../../../knowledge/validation_matrix.toml"
    ```

    # [Evidence records](@id evidence-records-page)

    A few checks of the [evidence matrix](@ref validation-matrix) carry a full
    record: the question they answer, where the expected value comes from, the
    plausible wrong interpretation the fixture is built against, whether the
    cited assertions reject it, and the control that runs it. Each record answers
    four review questions: what mistake does this catch, on which circuit, which
    calculation produced the reference, and did the comparison run.

    This page is generated from
    [`knowledge/validation_matrix.toml`]($(blob("knowledge/validation_matrix.toml")))
    when the documentation is built. Test sets and fixtures are linked at commit
    `$(first(commit, min(9, length(commit))))`, the revision this page documents.
    """)
    for row in matrix["row"], cell in get(row, "evidence", []), check in cell["check"]
        haskey(check, "id") || continue
        id = check["id"]
        println(io, "## [`", id, "`](@id record-", id, ")")
        println(io)
        println(io, "*", row["component"], "*")
        println(io)
        fields = Pair{String,String}[]
        haskey(check, "question") && push!(fields, "Question" => _record_plain(check["question"]))
        if haskey(check, "test")
            push!(fields, "Assertions" => "`" * check["test"] * "`: " *
                join((testset_link(check["test"], name) for name in check["testsets"]), ", "))
        end
        haskey(check, "script") && push!(fields, "Script" => "[`" * check["script"] * "`](" * blob(check["script"]) * ")")
        fixtures = get(check, "fixtures", String[])
        isempty(fixtures) || push!(fields, "Fixtures" =>
            join(("[`" * basename(f) * "`](" * blob(f) * ")" for f in fixtures), ", "))
        push!(fields, "Observable" => _record_plain(check["observable"] * " (" * check["unit"] *
                                                    "), within " * check["threshold"]))
        haskey(check, "origin") && push!(fields, "Expected value" => _RECORD_LABELS["origin"][check["origin"]])
        haskey(check, "reference") && push!(fields, "Reference" => _record_plain(check["reference"]))
        haskey(check, "data_path") && push!(fields, "Data path" => _record_plain(check["data_path"]))
        haskey(check, "shared") && push!(fields, "Shared by both sides" => _record_plain(check["shared"]))
        if haskey(check, "alternative")
            controls = join((testset_link(check["test"], name) for name in check["controls"]), ", ")
            push!(fields, "Alternative" => _record_plain(check["alternative"]) *
                (check["rejects_alternative"] ? " Rejected" : " Not rejected") *
                " by the cited assertions; run in " * controls * ".")
            haskey(check, "alternative_detail") &&
                push!(fields, "Controls observe" => _record_plain(check["alternative_detail"]))
        end
        haskey(check, "regression_only") && push!(fields, "Not evidence" => _record_plain(check["regression_only"]))
        haskey(check, "claim") && push!(fields, "Shows" => _RECORD_LABELS["claim"][check["claim"]])
        run = _RECORD_LABELS["execution"][get(check, "execution", "ci")]
        haskey(check, "reproduced") && (run *= "; external value reproduced " * _record_plain(check["reproduced"]))
        push!(fields, "Runs" => run)
        haskey(check, "open_question") && push!(fields, "Open" => _record_plain(check["open_question"]))
        for (name, value) in fields
            println(io, "- **", name, ".** ", value)
        end
        println(io)
    end
    write(out, String(take!(io)))
    return out
end

# Generate the pages of docs/src/verification/ that list the content of
# knowledge/validation_matrix.toml: evidence_records.md (checks that carry an
# `id`), and the component pages (every check, by model component).
#
# docs/make.jl writes them at build time, and they are not committed (they are
# listed in .gitignore): headings produced by an `@eval` block get no anchors,
# and each record and component needs a stable anchor of its own, `record-<id>`
# and `evidence-<row id>`. The records link test sets and fixtures at the commit
# being documented, so a link shows the assertion the page describes.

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

const _KIND_LABELS = Dict("closed_form" => "Closed form", "equation" => "Equation",
    "opendss" => "OpenDSS", "cross_tool" => "Other tool",
    "invariance" => "Invariance", "published" => "Published", "empirical" => "Empirical")

# The component pages, with the matrix rows each one holds. They are split so
# that no page nears Documenter's `size_threshold` as checks are added. A row
# that no page names goes on the last one, so a new row needs no entry here;
# add one if its component belongs elsewhere.
const EVIDENCE_COMPONENT_PAGES = [
    (file = "evidence_network", title = "Lines, loads and grounding",
     rows = ["line", "line_constants", "conductor_standard_types", "grounding", "load",
             "capacitor"]),
    (file = "evidence_transformers", title = "Transformers, regulators and supply",
     rows = ["transformer_two_winding", "transformer_center_tap", "high_leg_delta_bank",
             "transformer_n_winding", "transformer_reference_units", "regulator",
             "source_impedance", "upstream_supply"]),
    (file = "evidence_generation", title = "Generation, inverters, storage and DC",
     rows = ["generator", "ibr", "ibr_control", "multiperiod_storage", "dc_network"]),
    (file = "evidence_analyses", title = "Limits, prices and analyses", rows = String[]),
]

function _evidence_component_page(id)
    k = findfirst(page -> id in page.rows, EVIDENCE_COMPONENT_PAGES)
    return EVIDENCE_COMPONENT_PAGES[something(k, lastindex(EVIDENCE_COMPONENT_PAGES))]
end

# `(page under docs/src, anchor)` of the evidence of one matrix row.
evidence_component_target(id) =
    ("verification/" * _evidence_component_page(id).file, "evidence-" * id)

_test_label(path) = "`" * replace(basename(path), "_tests.jl" => "", ".jl" => "") * "`"

# How the matrix and the component pages name the file of a check.
evidence_source(check) = haskey(check, "script") ?
    _test_label(check["script"]) * " *(manual)*" : _test_label(check["test"])

function _print_component_evidence(io, row)
    println(io, "## [", _record_plain(row["component"]), "](@id evidence-", row["id"], ")")
    println(io)
    evidence = get(row, "evidence", [])
    isempty(evidence) && println(io, "No evidence is recorded.")
    for cell in evidence
        println(io, "- *", _KIND_LABELS[cell["kind"]], ".* ", _record_plain(get(cell, "note", "")))
        for check in cell["check"]
            cited = haskey(check, "script") ? evidence_source(check) * "." :
                evidence_source(check) * ": " *
                join(("`" * name * "`" for name in check["testsets"]), ", ") * "."
            parts = [cited,
                     "Compares " * _record_plain(check["observable"]) * " (" *
                         _record_plain(check["unit"]) * ").",
                     "Threshold: " * _record_plain(check["threshold"]) *
                         (haskey(check, "atol") ? " (checked)." : ".")]
            fixtures = get(check, "fixtures", String[])
            isempty(fixtures) || push!(parts, "Fixtures: " *
                join(("`" * first(splitext(basename(f))) * "`" for f in fixtures), ", ") * ".")
            haskey(check, "id") && push!(parts, "Evidence record: [`" * check["id"] *
                "`](@ref record-" * check["id"] * ").")
            println(io, "  - ", join(parts, " "))
        end
    end
    println(io)
end

function write_evidence_components(root::AbstractString, dir::AbstractString)
    rows = TOML.parsefile(joinpath(root, "knowledge", "validation_matrix.toml"))["row"]
    for page in EVIDENCE_COMPONENT_PAGES
        missing_rows = setdiff(page.rows, (row["id"] for row in rows))
        isempty(missing_rows) || error("evidence pages: no matrix row $(join(missing_rows, ", "))")
        io = IOBuffer()
        println(io, """
        ```@meta
        EditURL = "../../../knowledge/validation_matrix.toml"
        ```

        # Evidence: $(page.title)

        For each component below, this page lists the test sets behind its row of
        the [evidence matrix](@ref validation-matrix): what they compare, in which
        unit, and within what threshold. The kinds of evidence are defined with the
        matrix. The gaps, and the kinds that do not apply, are on
        [Coverage, discrepancies and reproduction](coverage.md#Gaps,-open-questions-and-manual-comparisons).

        A threshold is the one in the assertion. Solver settings such as the Ipopt
        tolerance are not thresholds and are not listed here. The named tolerances
        are defined, with what sets each of them, in `test/tolerances.jl`; see
        [Test tolerances](../dev/style_guide.md#Test-tolerances). For a threshold
        marked *checked*, a test compares the stated value with the assertion.

        This page is generated from `knowledge/validation_matrix.toml` when the
        documentation is built.
        """)
        for row in rows
            _evidence_component_page(row["id"]) === page && _print_component_evidence(io, row)
        end
        write(joinpath(dir, page.file * ".md"), String(take!(io)))
    end
end

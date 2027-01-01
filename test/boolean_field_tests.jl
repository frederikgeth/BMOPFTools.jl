# Boolean fields hold `true` or `false`, as a static value and in every period of
# a profile (#992). Anything else is `E.INT.NON_BOOLEAN_VALUE`, and `analyze`
# returns it in its report. No solver is used; `boolean_field_opf_tests.jl` has
# the solves.

using JSON3
using JSONSchema

@isdefined(bf_net) || include("boolean_field_fixture.jl")

bf_hits(report) = filter(f -> f.code == BF_CODE, report.findings)

@testset "Boolean fields and their profiles" begin
    @testset "the field list is that of the schema" begin
        schema = JSON3.read(read(joinpath(dirname(@__DIR__), "src", "validation", "schemas",
            "draft_bmopf_schema.json"), String), Dict{String,Any})
        declared = Set((kind, field) for kind in BMOPFTools.TS_COMPONENT_COLLECTIONS
            for (field, spec) in schema["properties"][kind]["additionalProperties"]["properties"]
            if get(spec, "type", nothing) == "boolean")
        @test declared == Set((kind, f) for (kind, fields) in BMOPFTools._BOOLEAN_FIELDS for f in fields)
        # No transformer has one; their subtypes can carry profiles too.
        booleans(x) = x isa AbstractDict ? get(x, "type", nothing) == "boolean" || any(booleans, values(x)) :
            x isa AbstractVector ? any(booleans, x) : false
        @test !booleans(schema["properties"]["transformer"])
        # A profile may hold Booleans or numbers, nothing else.
        items = JSONSchema.Schema(schema["properties"]["time_series"])
        valid(values) = JSONSchema.validate(items, Dict("p" => Dict("values" => values))) === nothing
        @test valid(Any[true, false]) && valid(Any[0.5, 1])
        @test !valid(Any["true"]) && !valid(Any[nothing])
    end

    @testset "true and false are accepted" begin
        for net in (bf_net(true), bf_net(false), bf_net(true; profile=Any[true, false, true]),
                    bf_add_ibr!(bf_net(); grid_forming=true, dc_link_coupled=false))
            @test isempty(bf_hits(analyze(net)))
        end
        # A snapshot multiplies, which for two Booleans is a logical AND.
        states(static) = [get_snapshot(bf_net(static; profile=[true, false]), t)["switch"]["s1"]["open_switch"]
                          for t in 1:2]
        @test states(true) == [true, false]
        @test states(false) == [false, false]
    end

    # (profile, offending entries by period)
    profiles = (
        "0 and 1" => (Any[0, 1, 0], [1 => 0, 2 => 1, 3 => 0]),
        "typed integers" => ([0, 1], [1 => 0, 2 => 1]),
        "0.0 and 1.0" => (Any[0.0, 1.0], [1 => 0.0, 2 => 1.0]),
        "another number" => (Any[true, 2, false], [2 => 2]),
        "strings" => (Any["true", "false"], [1 => "true", 2 => "false"]),
        "null" => (Any[true, nothing, false], [2 => nothing]),
        "mixed" => (Any[true, 1, "false", nothing, false], [2 => 1, 3 => "false", 4 => nothing]))
    @testset "profile of $name" for (name, (values, bad)) in profiles
        net = bf_net(; profile=values); before = deepcopy(net)
        for t in eachindex(values)
            # Every period's report names all offending periods, once.
            f = only(bf_hits(analyze(net; t_index=t)))
            @test f.severity == ERROR && f.component_type == :switch && f.component_id == "s1"
            @test f.detail["field"] == "open_switch" && f.detail["time_series"] == "states"
            @test f.detail["period"] === first(first(bad)) && f.detail["value"] === last(first(bad))
            @test f.detail["n_entries"] == length(bad)
            @test [e["period"] => e["value"] for e in f.detail["entries"]] == bad
            # Only the offending periods are refused.
            if t in first.(bad)
                @test bf_refused(() -> get_snapshot(net, t))
            else
                @test get_snapshot(net, t)["switch"]["s1"]["open_switch"] === values[t]
            end
        end
        @test isequal(net, before)      # the case itself is not repaired
    end

    @testset "static $(repr(value))" for value in (0, 1, 2, 1.0, "true", nothing)
        f = only(bf_hits(analyze(bf_net(value))))
        @test f.severity == ERROR && f.component_type == :switch && f.component_id == "s1"
        @test f.detail["field"] == "open_switch" && f.detail["value"] === value
        @test !haskey(f.detail, "period") && !haskey(f.detail, "time_series")
        # Called on the case directly.
        findings = Finding[]
        integrity_check(bf_net(value), findings)
        @test count(f -> f.code == BF_CODE, findings) == 1
    end

    @testset "a static value and a profile are reported apart" begin
        hits = bf_hits(analyze(bf_net(1; profile=Any[true, 0])))
        @test Set(get(f.detail, "period", nothing) for f in hits) == Set([nothing, 2])
    end

    @testset "a long numeric profile raises one Finding" begin
        f = only(bf_hits(analyze(bf_net(; profile=zeros(Int, 8760)))))
        @test f.detail["n_entries"] == 8760
        @test length(f.detail["entries"]) == BMOPFTools._NON_BOOLEAN_MAX_ENTRIES
    end

    @testset "IBR field $field" for field in ("grid_forming", "dc_link_coupled")
        for value in (1, "true", nothing)
            net = bf_add_ibr!(bf_net(); (Symbol(field) => value,)...)
            f = only(bf_hits(analyze(net)))
            @test f.component_type == :ibr && f.component_id == "pv"
            @test f.detail["field"] == field && f.detail["value"] === value
            net = bf_profile!(bf_add_ibr!(bf_net(); (Symbol(field) => true,)...), "ibr", "pv", field, Any[true, value])
            @test only(bf_hits(analyze(net; t_index=2))).detail["period"] == 2
        end
    end

    @testset "numbers still scale a numeric parameter" begin
        net = bf_profile!(bf_net(), "load", "ld", "p_nom", Any[0, 1, 2])
        @test isempty(bf_hits(analyze(net)))
        @test get_snapshot(net, 3)["load"]["ld"]["p_nom"] == [2 * BF_P]
    end

    @testset "serialization" begin
        report = analyze(bf_net(; profile=Any[true, nothing, 1]))
        text = JSON3.read(sprint(io -> BMOPFTools.render_json(report, io)))
        f = only(filter(f -> f.code == BF_CODE, text.findings))
        @test f.detail.period == 2 && f.detail.value === nothing && f.detail.entries[2].value == 1
    end
end

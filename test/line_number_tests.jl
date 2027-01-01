# Numbers of lines and linecodes that cannot be read: `null`, strings, Booleans and
# values that are not finite. `analyze` reports each line or linecode that has one
# (`E.SCHEMA.TYPE`) and makes no other new statement. `line_number_opf_tests.jl` has
# the solves.

using JSON3

const _LN = BMOPFTools
const _LN_CODE = "E.SCHEMA.TYPE"
const _LN_DERIVATION = ("earth_resistivity", "frequency", "temperature", "temperature_requested")
# What replaces a scalar; an entry of an array takes the same values.
const _LN_BAD = (nothing, "0.2", true, NaN, Dict{String,Any}(), Any[])

# A source bus "s" feeds "b", "c", "e" and "f" in a chain: three lines with linecodes,
# and "li" with matrices of its own. Every conductor has a shunt at both ends. The two
# linecodes and the lengths differ, so no check has equal values to group.
function ln_net()
    terminals = ["a", "b", "c", "n"]
    matrices(r) = Dict{String,Any}(
        ("$(p)_series_$(i)_$(j)" => (i == j ? 1.0 : 0.25) * r * (p == "R" ? 1.0 : 0.5) for p in ("R", "X") for i in 1:4 for j in i:4)...,
        ("$(p)_$(k)_$(k)" => (startswith(p, "B") ? 1e-3 : 1e-5) * r for p in ("G_from", "G_to", "B_from", "B_to") for k in 1:4)...)
    code(r) = merge!(matrices(r), Dict{String,Any}("i_max" => fill(100.0, 4), "s_max" => fill(30e3, 4),
        "derivation" => Dict{String,Any}("earth_resistivity" => 100.0, "frequency" => 50.0,
                                         "temperature" => 20.0, "temperature_requested" => 20.0)))
    line(from, to; fields...) = Dict{String,Any}("bus_from" => from, "bus_to" => to,
        "terminal_map_from" => copy(terminals), "terminal_map_to" => copy(terminals),
        (string(k) => v for (k, v) in fields)...)
    return Dict{String,Any}("name" => "line_numbers",
        "meta" => Dict{String,Any}("\$schema" => "https://raw.githubusercontent.com/frederikgeth/bmopf-report/main/draft_schema_and_networks/draft_bmopf_schema.json"),
        "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => copy(terminals),
            "perfectly_grounded_terminals" => b == "s" ? ["n"] : String[]) for b in ("s", "b", "c", "e", "f")),
        "voltage_source" => Dict{String,Any}("v" => Dict{String,Any}("bus" => "s", "terminal_map" => copy(terminals),
            "v_magnitude" => [230.0, 230.0, 230.0, 0.0], "v_angle" => [0.0, -2pi / 3, 2pi / 3, 0.0], "cost" => [1.0])),
        "linecode" => Dict{String,Any}("lc" => code(2e-4), "lc2" => code(3e-4)),
        "line" => Dict{String,Any}(
            "l" => line("s", "b"; linecode="lc", length=100.0, i_max=fill(90.0, 4), s_max=fill(20e3, 4),
                        va_diff_min=-0.1, va_diff_max=0.1),
            "l2" => line("b", "c"; linecode="lc2", length=150.0),
            "l3" => line("c", "e"; linecode="lc", length=40.0),
            "li" => merge!(line("e", "f"; length=30.0, i_max=fill(90.0, 4)), matrices(30 * 2e-4))),
        "load" => Dict{String,Any}("d" => Dict{String,Any}("bus" => "f", "terminal_map" => copy(terminals),
            "configuration" => "WYE", "p_nom" => fill(1e3, 3), "q_nom" => fill(0.0, 3))))
end

ln_keys(report) = Set((f.code, f.component_type, f.component_id) for f in report.findings)
ln_hits(findings, id) = filter(f -> f.code == _LN_CODE && f.component_id == id, findings)
# A NaN equals itself here, and `true` is not 1.
ln_same(a, b) = typeof(a) == typeof(b) && isequal(a, b)

# Every numeric field as `(kind, id, field)`. One linecode and one line of each kind do.
ln_fields(net) = [(kind, id, field) for (kind, id) in (("line", "l"), ("line", "li"), ("linecode", "lc"))
                  for field in sort!(collect(keys(net[kind][id]))) if net[kind][id][field] isa Union{Float64,Vector{Float64}}]
ln_values(value) = value isa Vector ?
    (Any[b for b in _LN_BAD if b != Any[]]..., (Any[b, value[2:end]...] for b in ("1", true, NaN))...) : _LN_BAD

@testset "Unreadable numbers of lines and linecodes" begin
    valid = ln_net()
    reference = ln_keys(analyze(valid))

    @testset "a valid case is not copied or reported" begin
        @test !any(k -> k[1] == _LN_CODE, reference)
        @test _LN._with_readable_numbers(valid) === valid
        # No limit is an infinite entry, or a null one in `s_max`.
        net = ln_net()
        net["line"]["l"]["s_max"] = Any[20e3, nothing, Inf, 20e3]
        net["linecode"]["lc"]["i_max"] = Any[100, 100, Inf, 100]
        net["line"]["l2"]["length"] = 150
        @test isempty(_LN._unreadable_numbers_of(net))
    end

    @testset "the fields cover the numbers that the schema declares" begin
        schema = JSON3.read(read(joinpath(pkgdir(BMOPFTools), "src", "validation", "schemas",
            "draft_bmopf_schema.json"), String), Dict{String,Any})["properties"]
        for (kind, records) in (("line", ("l", "li")), ("linecode", ("lc",)))
            spec = schema[kind]["additionalProperties"]
            numeric(s) = get(s, "type", nothing) == "array" && !endswith(get(s["items"], "\$ref", ""), "terminal_map_type") ||
                get(s, "type", nothing) == "number" || endswith(get(s, "\$ref", ""), "nonnegative_number")
            tried = Set(f for (k, id, f) in ln_fields(valid) if k == kind)
            @test issubset((f for (f, s) in spec["properties"] if numeric(s)), tried)
            @test all(p -> any(f -> occursin(Regex(p), f), tried), keys(spec["patternProperties"]))
        end
        derivation = schema["linecode"]["additionalProperties"]["properties"]["derivation"]["properties"]
        @test Set(k for (k, s) in derivation if s["type"] == "number") == Set(_LN_DERIVATION)
    end

    @testset "$kind '$id', $field" for (kind, id, field) in ln_fields(valid)
        for value in ln_values(valid[kind][id][field])
            net = ln_net(); net[kind][id][field] = value
            before = deepcopy(net)
            report = analyze(net)
            @test isequal(net, before)
            f = only(filter(f -> f.code == _LN_CODE, report.findings))
            @test f.severity == ERROR && f.component_type == Symbol(kind) && f.component_id == id
            @test f.detail["field"] == field && ln_same(f.detail["value"], value)
            @test f.detail["path"] == "[$kind][$id][$field]" && f.detail["n_entries"] == 1
            # No other new statement, except that the OPF refuses such an `s_max`.
            allowed = Set([(_LN_CODE, Symbol(kind), id)])
            field == "s_max" && push!(allowed, ("W.INT.DIM_MISMATCH", Symbol(kind), id))
            @test issubset(setdiff(ln_keys(report), reference), allowed)
            # The report can be written and read.
            @test haskey(JSON3.read(sprint(io -> _LN.render_json(report, io))), :findings)
        end
    end

    @testset "a derivation's $name" for name in _LN_DERIVATION
        for value in _LN_BAD
            net = ln_net(); net["linecode"]["lc"]["derivation"][name] = value
            report = analyze(net)
            f = only(ln_hits(report.findings, "lc"))
            @test f.detail["field"] == "derivation.$name" && ln_same(f.detail["value"], value)
            @test setdiff(ln_keys(report), reference) == Set([(_LN_CODE, :linecode, "lc")])
        end
    end

    @testset "a missing field is no unreadable one" begin
        for (kind, id, field) in ln_fields(valid)
            net = ln_net(); delete!(net[kind][id], field)
            found = ln_keys(analyze(net))
            @test !any(k -> k[1] == _LN_CODE, found)
            required = field in ("R_series_1_1", "X_series_1_1") && kind == "linecode" || field == "length" && id == "l"
            @test !required || ("E.COMP.MISSING_REQUIRED", Symbol(kind), id) in found
        end
    end

    @testset "each pass on its own" begin
        passes = (inventory_analysis, voltage_level_analysis, connectivity_analysis, _LN.service_area_analysis,
            diversity_analysis, operational_analysis, _LN.load_model_analysis, provenance_analysis,
            infeasibility_preflight, schema_check, completeness_check, domain_rules_check, redundancy_check,
            integrity_check, spec_conformance_check, benchmark_readiness_check)
        for (kind, id, field) in (("line", "l", "length"), ("line", "l", "i_max"), ("line", "li", "R_series_1_2"),
                                  ("line", "li", "B_to_1_1"), ("linecode", "lc", "R_series_1_1"),
                                  ("linecode", "lc", "X_series_1_2"), ("linecode", "lc", "G_from_2_2")), pass in passes
            net = ln_net(); net[kind][id][field] = nothing
            findings = _LN.Finding[]
            @test pass(net, findings) isa Dict
            @test length(ln_hits(findings, id)) == (pass === schema_check)
        end
    end

    @testset "one Finding per record, and the schema check goes on" begin
        net = ln_net()
        for k in 1:4, prefix in ("R_series", "B_from", "B_to")
            net["linecode"]["lc"]["$(prefix)_$(k)_$(k)"] = nothing
        end
        net["line"]["l2"]["length"] = "150"
        net["load"]["d"]["configuration"] = "STAR"
        # The validator stops at its first issue, and the schema has none of these fields.
        foreach(f -> delete!(net["line"]["l"], f), ("va_diff_min", "va_diff_max"))
        delete!(net["voltage_source"]["v"], "cost")
        findings = _LN.Finding[]
        result = schema_check(net, findings)
        @test result["jsonschema_valid"] == false
        f = only(ln_hits(findings, "lc"))
        @test f.detail["n_entries"] == 12 && length(f.detail["entries"]) == _LN._UNREADABLE_MAX_ENTRIES
        @test only(ln_hits(findings, "l2")).detail["value"] == "150"
        @test only(filter(f -> f.code == "E.SCHEMA.ENUM", findings)).component_id == "d"
        net["load"]["d"]["configuration"] = "WYE"
        @test schema_check(net, _LN.Finding[])["jsonschema_valid"] == false
    end

    @testset "a time series of an unreadable field" begin
        net = ln_net()
        net["time_series"] = Dict{String,Any}("growth" => Dict{String,Any}("values" => [1.0, 2.0]))
        net["line"]["l"]["length"] = nothing
        net["line"]["l"]["time_series"] = Dict{String,Any}("length" => "growth")
        for t in 1:2
            @test length(ln_hits(analyze(net; t_index=t).findings, "l")) == 1
        end
    end

    # The island of this case is referenced by the capacitance of its cable alone.
    @testset "an unreadable line is not said to leave an island without a reference" begin
        path = joinpath(@__DIR__, "data", "profiler_systems", "it_delta_island_capacitive.json")
        floats(net) = any(f -> f.code == "E.INT.NO_VOLTAGE_REFERENCE", analyze(net).findings)
        cable(edit!) = (net = parse_bmopf(path); edit!(net); net)
        @test !floats(cable(identity))
        @test floats(cable(net -> filter!(p -> !startswith(p.first, "B_"), net["linecode"]["cable"])))
        @test !floats(cable(net -> net["linecode"]["cable"]["B_from_1_1"] = nothing))
        @test !floats(cable(net -> net["linecode"]["cable"]["X_series_1_1"] = nothing))
        @test !floats(cable(net -> net["line"]["run"]["length"] = nothing))
        # Without a shunt there is nothing unknown about its path to earth.
        @test floats(cable() do net
            filter!(p -> !startswith(p.first, "B_"), net["linecode"]["cable"])
            net["line"]["run"]["length"] = nothing
        end)
    end

    @testset "values that compare as unknown" begin
        # Two linecodes without a readable fingerprint are not duplicates.
        net = ln_net()
        net["linecode"]["lc"]["R_series_1_1"] = nothing; net["linecode"]["lc2"]["R_series_1_1"] = nothing
        @test !any(f -> f.code == "I.RED.DUPLICATE_LINECODES", analyze(net).findings)
        # A row of zeros with an unreadable mutual entry is not said to have one.
        net = ln_net(); code = net["linecode"]["lc"]
        for p in ("R_series", "X_series"), (i, j) in ((1, 1), (1, 2), (1, 3), (1, 4))
            code["$(p)_$(i)_$(j)"] = 0.0
        end
        code["X_series_1_2"] = nothing
        @test !any(f -> f.code in ("E.INT.ZERO_SELF_IMPEDANCE", "E.INT.IDEAL_LOOP"), analyze(net).findings)
        # An unreadable length may be 1 m, like the other one.
        net = ln_net()
        net["line"]["l"]["length"] = 1.0
        scattered(net) = any(f -> f.code == "I.PROV.DSS_DEFAULT_LENGTH", analyze(net).findings)
        @test scattered(net)
        net["line"]["l2"]["length"] = nothing
        @test !scattered(net)
    end
end

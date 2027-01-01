# Numbers that cannot be read, in every table of a case: `null`, a string, a Boolean,
# and arrays of them. `analyze` reports each (`E.SCHEMA.TYPE`) and never throws.
# `line_number_tests.jl` looks closer at lines and linecodes, and
# `number_field_opf_tests.jl` has the solves.

using JSON3

@isdefined(NF_BAD) || include("number_field_helpers.jl")

const _NF = BMOPFTools
# Numbers that the package does not read, so `analyze` says nothing about them: results
# and coordinates stored with a bus, `extras`, and the `meta` of a line or a case.
const NF_NOT_READ = r"^(bus\.\*\.(x|y|latitude|longitude|[abcn]\.v[a-z])|extras\..*|line\.\*\.meta\..*|meta\.(?!frequency$).*|objective|solve_time)$"
# A null entry of these arrays is "no limit".
const NF_NULL_IS_NO_LIMIT = r"\.(s_max|v_min|v_max|vpn_min|vpn_max|vpp_min|vpp_max)$"

nf_hits(report) = filter(f -> f.code == NF_CODE, report.findings)
nf_codes(report) = Set(f.code for f in report.findings)

# The cases of a folder of fixtures, the small ones first, so that each kind of field is
# tried in the smallest case that has it.
function nf_cases()
    root = pkgdir(BMOPFTools)
    paths = [joinpath(dir, f) for top in ("data", "fixtures") for (dir, _, files) in walkdir(joinpath(root, "test", top))
             for f in files if endswith(f, ".json")]
    return (try parse_bmopf(path) catch err; err isa InterruptException ? rethrow() : nothing end
            for path in sort!(paths; by=p -> (filesize(p), p)) if filesize(path) < 300_000)
end

# The smallest case with a record of a table (`[table]` or `["transformer", subtype]`).
function nf_hosts(cases)
    hosts = Dict{Vector{String},Dict{String,Any}}()
    for net in cases, (table, records) in net
        records isa AbstractDict && !isempty(records) || continue
        if table == "transformer"
            foreach(((s, r),) -> isempty(r) || get!(hosts, [table, s], net), records)
        elseif haskey(_NF._NUMBER_FIELDS, table)
            get!(hosts, [table], net)
        end
    end
    # Tables that no fixture has.
    with(table, record) = merge(hosts[["dc_bus"]], Dict{String,Any}(table => Dict{String,Any}("x" => record)))
    bus = first(keys(hosts[["dc_bus"]]["dc_bus"]))
    hosts[["dc_branch"]] = with("dc_branch", Dict{String,Any}("dc_bus_from" => bus, "dc_bus_to" => bus,
        "terminal_map_from" => ["p"], "terminal_map_to" => ["p"], "r" => [0.1]))
    hosts[["dc_source"]] = with("dc_source", Dict{String,Any}("dc_bus" => bus, "dc_terminal_map" => ["p"], "p" => 1e3))
    hosts[["wire_data"]] = with("wire_data", Dict{String,Any}("kind" => "bare", "r_dc" => 1e-4, "gmr" => 4e-3, "radius" => 5e-3))
    hosts[["line_geometry"]] = merge(hosts[["wire_data"]], Dict{String,Any}("line_geometry" => Dict{String,Any}(
        "x" => Dict{String,Any}("conductors" => [Dict{String,Any}("wire" => "x", "x" => 0.0, "y" => 8.0)]))))
    return hosts
end

nf_declared(::Symbol, place) = [place]
nf_declared(fields, place) = reduce(vcat, [nf_declared(kind, Any[place; key]) for (key, kind) in fields.named]; init=Any[])

@testset "Unreadable numbers in every table" begin
    cases = [net for net in nf_cases() if net isa Dict && haskey(net, "bus")]
    hosts = nf_hosts(cases)

    @testset "every numeric field of the fixtures" begin
        seen = Set{String}()
        for net in cases
            places = filter(p -> !(nf_family(p) in seen), nf_places!([], net))
            unique!(nf_family, places)
            union!(seen, nf_family.(places))
            for place in places, value in NF_BAD
                family = nf_family(place)
                edited = nf_with(net, place, value)
                before = deepcopy(edited)
                report = try analyze(edited) catch err; err end
                @test nf_ok(report isa SummaryReport, family, value, report)
                report isa SummaryReport || continue
                @test isequal(edited, before)
                reported = any(f -> endswith(f.detail["path"], "[$(place[end])]"), nf_hits(report))
                skipped = occursin(NF_NOT_READ, family) ||
                    isequal(value, Any[nothing]) && occursin(NF_NULL_IS_NO_LIMIT, family)
                @test nf_ok(reported != skipped, family, value)
            end
        end
        @test length(seen) > 100
    end

    # Also those that no fixture sets, such as the `i_max` of a switch.
    @testset "every numeric field that the schema declares" begin
        for (table, fields) in _NF._NUMBER_FIELDS
            subtypes = table == "transformer" ? collect(keys(fields.named)) : [nothing]
            for subtype in subtypes
                table == "meta" && continue
                where_ = subtype === nothing ? [table] : [table, subtype]
                @test haskey(hosts, where_)
                net = hosts[where_]; kind = subtype === nothing ? fields : fields.named[subtype]
                id = minimum(keys(nf_at(net, where_)))
                for place in nf_declared(kind.every, Any[]), value in NF_BAD
                    edited = deepcopy(net)
                    record = nf_at(edited, Any[where_; id])
                    foreach(k -> get!(record, k, Dict{String,Any}()) isa AbstractDict && (record = record[k]), place[1:end-1])
                    record isa AbstractDict || continue
                    record[place[end]] = value
                    report = try analyze(edited) catch err; err end
                    @test nf_ok(report isa SummaryReport, where_, place, value, report)
                end
            end
        end
    end

    @testset "a valid case is not copied" begin
        @test all(net -> _NF._with_readable_numbers(net) === net, cases[1:10:end])
        net = Dict{String,Any}("load" => Dict{String,Any}("d" => Dict{String,Any}("p_nom" => [1, 2.0, 3//1])))
        @test isempty(_NF._unreadable_numbers_of(net))
    end

    @testset "the Finding names the place" begin
        net = hosts[["transformer", "n_winding"]]
        id = minimum(keys(net["transformer"]["n_winding"]))
        place = Any["transformer", "n_winding", id, "windings", 2, "v_nom"]
        f = only(nf_hits(analyze(nf_with(net, place, "11 kV"))))
        @test f.severity == ERROR && f.component_type === :transformer && f.component_id == id
        @test f.detail["field"] == "windings.2.v_nom" && f.detail["value"] == "11 kV"
        @test f.detail["subtype"] == "n_winding"
        @test f.detail["path"] == "[transformer][n_winding][$id][windings][2][v_nom]"

        net = hosts[["load"]]; id = minimum(keys(net["load"]))
        net = nf_with(net, Any["load", id, "p_nom"], nothing)
        net["load"][id]["q_nom"] = Any["1"]
        report = analyze(net)
        f = only(nf_hits(report))
        @test f.detail["n_entries"] == 2 && [e["field"] for e in f.detail["entries"]] == ["p_nom", "q_nom"]
        @test haskey(JSON3.read(sprint(io -> _NF.render_json(report, io))), :findings)
    end

    # What a pass would say if it took the value for absent, zero or invalid data.
    @testset "no statement about the unknown value" begin
        quiet(host, edit, code) = begin
            net = deepcopy(hosts[host]); id = minimum(keys(nf_at(net, host)))
            edit(nf_at(net, Any[host; id]))
            report = analyze(net)
            !isempty(nf_hits(report)) && !any(f -> f.code == code && f.component_id == id, report.findings)
        end
        @test quiet(["generator"], r -> merge!(r, Dict("q_min" => nothing, "q_max" => [1e3, 1e3, 1e3])), "W.PRE.GENERATOR_Q_BOUND_MISSING")
        @test quiet(["voltage_source"], r -> r["v_angle"] = nothing, "W.PROV.SOURCE_INCOHERENT_ROTATION")
        @test quiet(["capacitor"], r -> r["q_rated"] = nothing, "W.SPEC.CAP_QRATED_LENGTH")
    end

    @testset "each pass on its own" begin
        passes = (inventory_analysis, voltage_level_analysis, connectivity_analysis, _NF.service_area_analysis,
            diversity_analysis, operational_analysis, _NF.load_model_analysis, provenance_analysis,
            infeasibility_preflight, schema_check, completeness_check, domain_rules_check, redundancy_check,
            integrity_check, spec_conformance_check, benchmark_readiness_check)
        for (host, field) in ((["load"], "p_nom"), (["generator"], "p_max"), (["voltage_source"], "v_magnitude"),
                              (["shunt"], "G_1_1"), (["bus"], "v_max"), (["switch"], "i_max"),
                              (["transformer", "single_phase"], "x_series_from")), pass in passes, value in ("1", Any["1"])
            net = hosts[host]
            net = nf_with(net, Any[host; minimum(keys(nf_at(net, host))); field], value)
            result = try pass(net, _NF.Finding[]) catch err; err end
            @test nf_ok(result isa Dict, host, field, value, pass, result)
        end
    end

    # The validator stops at its first issue: a second table with one shows that it went on.
    @testset "the schema check goes on" begin
        net = deepcopy(hosts[["load"]])
        net["meta"] = Dict{String,Any}("\$schema" => first(k for (k, v) in _NF._SPEC_VERSIONS if v === :draft))
        load = net["load"][minimum(keys(net["load"]))]
        load["p_nom"] = nothing; load["configuration"] = "STAR"
        findings = _NF.Finding[]
        @test schema_check(net, findings)["jsonschema_valid"] == false
        @test count(f -> f.code == NF_CODE, findings) == 1
        @test count(f -> f.code == "E.SCHEMA.ENUM", findings) == 1
    end

    @testset "a profile" begin
        profiled(values; field="p_nom") = begin
            net = deepcopy(hosts[["load"]])
            net["load"][minimum(keys(net["load"]))]["time_series"] = Dict{String,Any}(field => "shape")
            net["time_series"] = Dict{String,Any}("shape" => Dict{String,Any}("values" => values))
            net
        end
        @test isempty(nf_hits(analyze(profiled([1.0, 2.0]))))
        for values in (Any[1.0, nothing], Any["1", 1.0], Any[true, 1.0], nothing, "1"), t in 1:2
            f = only(nf_hits(analyze(profiled(values); t_index=t)))
            @test f.component_type === :time_series && f.component_id == "shape" && f.detail["field"] == "values"
        end
        # The snapshot of a period without a number is refused, and the others are not.
        net = profiled(Any[2.0, nothing])
        @test get_snapshot(net, 1) isa Dict
        err = try get_snapshot(net, 2) catch e; e end
        @test err isa ArgumentError && occursin(NF_CODE, err.msg) && occursin("period 2", err.msg)
        # A Boolean is an entry of a profile that nothing uses.
        net = profiled(Any[true, false]); delete!(net["load"][minimum(keys(net["load"]))], "time_series")
        @test isempty(nf_hits(analyze(net)))
    end

    @testset "terminal names" begin
        report = analyze(joinpath(@__DIR__, "data", "terminal_usage", "malformed_bus.json"))
        f = only(nf_hits(report))
        @test f.component_type === :bus && f.component_id == "b" && f.detail["field"] == "terminal_names"
        # The checks of the other buses still run.
        @test "E.CONV.BUS_ROLE_CONFLICT" in nf_codes(report)
        @test !("E.INT.UNKNOWN_TERMINAL" in nf_codes(report))
    end
end

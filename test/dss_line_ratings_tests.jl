# OpenDSS line ratings through from_dss and to_dss (issue #899, item 1). The
# expected values are those written in the deck;
# dss_line_ratings_opendss_tests.jl compares them with OpenDSS.

using Test, BMOPFTools

const _LINE_RATING_DECK =
    joinpath(@__DIR__, "data", "opendss_line_ratings", "line_ratings.dss")

# Continuous rating of each line in A; `nothing` is a line without a limit.
const _LINE_RATINGS = Dict(
    "line_normal" => 250.0, "line_emergency" => nothing, "line_both" => 250.0,
    "line_default_written" => 400.0, "line_zero" => nothing, "neither" => nothing,
    "code_normal_km" => 150.0, "code_normal_ft" => 150.0, "code_normal_m" => 150.0,
    "code_emergency" => nothing, "code_both" => 160.0, "code_default_written" => 400.0,
    "line_over_code" => 99.0, "code_over_line" => 160.0, "default_over_line" => nothing,
    "only_user_overrides" => 88.0, "zero_over_code" => nothing, "beside_zero" => 130.0,
    "from_geometry" => 210.0, "closed_switch" => 66.0, "edited" => 77.0)

_quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())

function _import_line_ratings(edits::Pair...; findings=nothing)
    mktempdir() do dir
        path = joinpath(dir, "case.dss")
        write(path, replace(read(_LINE_RATING_DECK, String), edits...))
        _quiet(() -> from_dss(path; findings))
    end
end

# The limit the OPF enforces: the line's own, else its linecode's.
function _effective_i_max(net, id)
    line = net["line"][id]
    return get(line, "i_max") do
        get(net["linecode"][line["linecode"]], "i_max", nothing)
    end
end

@testset "OpenDSS normal ratings import as i_max" begin
    findings = Finding[]
    net = _import_line_ratings(; findings)
    for (id, amps) in _LINE_RATINGS
        @testset "$id" begin
            # One entry per conductor, the neutral included.
            @test _effective_i_max(net, id) == (amps === nothing ? nothing : fill(amps, 4))
        end
    end

    # The linecode holds what its lines take from it; the line holds its own.
    code(name) = get(net["linecode"][name], "i_max", nothing)
    @test code("normal") == fill(150.0, 4)
    @test code("both") == fill(160.0, 4)
    @test code("replaced") == fill(140.0, 4)     # its only line overrides it
    @test code("unrated") === nothing
    @test code("emergency") === nothing
    # `zero_over_code` has no limit and would inherit one from here.
    @test code("zero_override") === nothing
    @test !haskey(net["line"]["code_normal_km"], "i_max")
    @test net["line"]["line_over_code"]["i_max"] == fill(99.0, 4)

    record = net["_meta"]["opendss_line_ratings"]
    @test record["default_normamps"] ==
        ["code_emergency", "default_over_line", "line_emergency", "neither"]
    @test record["unlimited"] == ["line_zero", "zero_over_code"]
    emergency = record["emergency"]
    @test emergency["line_both"] == Dict("normamps" => 250.0, "emergamps" => 333.0)
    @test emergency["line_emergency"] == Dict("emergamps" => 333.0)
    @test emergency["code_emergency"] == Dict("emergamps" => 170.0)
    @test emergency["line_over_code"] == Dict("normamps" => 99.0, "emergamps" => 240.0)
    @test !haskey(emergency, "line_normal")

    @testset "ledger" begin
        mapping = net["_meta"]["powerio_source_mapping"]
        normal = mapping["by_field"]["normamps"]
        @test "normamps" in mapping["fields"]
        @test isempty(normal["unmapped_scopes"])
        @test Set(normal["mapped_scopes"]) == Set("line:" .* keys(_LINE_RATINGS))
        @test !normal["physical_readiness_blocking"]
        @test "emergamps" in mapping["unmapped_fields"]
        @test !("emergamps" in mapping["blocking_unmapped_fields"])
        @test Set(mapping["by_field"]["emergamps"]["unmapped_scopes"]) ==
            Set("line:" .* keys(emergency))
    end

    @testset "a line rated only for emergencies is reported" begin
        code = "W.PROV.DSS_EMERGENCY_RATING_ONLY"
        f = only(filter(f -> f.code == code, findings))
        @test f.severity == WARNING
        @test f.detail["lines"] == ["code_emergency", "line_emergency"]
        @test f.detail["emergamps"] == Dict("code_emergency" => 170.0, "line_emergency" => 333.0)
        mktempdir() do dir
            path = joinpath(dir, "case.json")
            write_bmopf(net, path)
            stored = parse_bmopf(path)
            @test only(filter(f -> f.code == code, analyze(stored).findings)).detail == f.detail
            @test stored["_meta"]["opendss_line_ratings"] == record
        end
        stated = Finding[]
        _import_line_ratings("emergamps=333" => "normamps=222 emergamps=333",
                             "emergamps=170" => "normamps=111 emergamps=170"; findings=stated)
        @test !any(f -> f.code == code, stated)
    end

    @testset "a series reactor is limited only by a stated rating" begin
        # OpenDSS derives normamps from a reactor's default kvar: 4.6 A here.
        # PowerIO leaves a series reactor out of a deck that sets a frequency.
        reactors = _import_line_ratings("Set DefaultBaseFrequency=50" => "",
                                        "Set VoltageBases" => """
            New Reactor.jumper bus1=src.1 bus2=b22.1 phases=1 r=0.00001 x=0
            New Reactor.rated bus1=src.1 bus2=b23.1 phases=1 r=0.1 x=0.1 normamps=50
            Set VoltageBases""")
        @test _effective_i_max(reactors, "_pio_reactor_jumper") === nothing
        @test "_pio_reactor_jumper" in
            reactors["_meta"]["opendss_line_ratings"]["default_normamps"]
        @test _effective_i_max(reactors, "_pio_reactor_rated") == [50.0]
    end

    @testset "a deck without ratings gives no limit" begin
        bare = _import_line_ratings(r"(normamps|emergamps)=\d+" => "")
        # OpenDSS gives a conductor without a rating none, not 400 A.
        @test all(id -> _effective_i_max(bare, id) === nothing, keys(_LINE_RATINGS))
        @test isempty(bare["_meta"]["opendss_line_ratings"]["emergency"])
    end
end

@testset "OpenDSS ratings survive to_dss and from_dss" begin
    net = _import_line_ratings()
    text, _ = _quiet(() -> to_dss(net; allow_unverified_ratings=true))
    # i_max is a normal rating. Only recorded emergency ratings are emergamps.
    @test all(startswith("Edit "), filter(contains("emergamps"), split(text, '\n')))
    again = mktempdir() do dir
        path = joinpath(dir, "exported.dss")
        write(path, text)
        _quiet(() -> from_dss(path))
    end
    for id in keys(_LINE_RATINGS)
        @test _effective_i_max(again, id) == _effective_i_max(net, id)
    end
    @test again["_meta"]["opendss_line_ratings"]["emergency"] ==
        net["_meta"]["opendss_line_ratings"]["emergency"]

    # A limit changed after import no longer belongs to the recorded emergency
    # rating, which could lie below it.
    changed = deepcopy(net)
    changed["line"]["line_both"]["i_max"] = fill(500.0, 4)
    text, _ = _quiet(() -> to_dss(changed; allow_unverified_ratings=true))
    @test occursin(r"New Line\.line_both .* normamps=500"m, text)
    @test !occursin("Edit \"Line.line_both\"", text)
    @test occursin("Edit \"Line.closed_switch\" emergamps=77", text)
end

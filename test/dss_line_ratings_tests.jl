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

const _WIRE_RATING_DECK =
    joinpath(@__DIR__, "data", "opendss_line_ratings", "wire_ratings.dss")

# Rating of each conductor in A, read from the deck: phase 210, neutral 90, big
# 330 and cable 260 A. `emergency` states emergamps=120, so 80 A.
const _WIRE_RATINGS = Dict(
    "neutral_last" => [210.0, 210.0, 210.0, 90.0],
    "neutral_first" => [90.0, 210.0, 210.0, 210.0],
    "unordered" => [210.0, 330.0, 210.0, 90.0],
    "spacing_last" => [210.0, 210.0, 210.0, 90.0],
    "spacing_first" => [90.0, 210.0, 210.0, 210.0],
    "cable_geometry" => [260.0, 260.0, 260.0, 90.0],
    "neutral_emergency" => [210.0, 210.0, 210.0, 80.0],
    "geometry_over_line" => [210.0, 210.0, 210.0, 90.0],
    # No neutral row.
    "reduced_geometry" => fill(210.0, 3),
    "reduced_spacing" => [210.0, 330.0, 210.0],
    "reduced_cables" => fill(260.0, 3),
    # One rating stated for all conductors.
    "line_over_geometry" => fill(99.0, 4),
    "line_over_spacing" => fill(99.0, 4),
    "geometry_rating" => fill(175.0, 4),
    # The rating OpenDSS reports stands in for the missing one. For
    # `first_unrated` it reports none, so the largest rating of the others does.
    "neutral_unrated" => fill(210.0, 4),
    "first_unrated" => [210.0, 210.0, 210.0, 90.0])

function _import_wire_ratings(edits::Pair...; findings=nothing)
    mktempdir() do dir
        path = joinpath(dir, "case.dss")
        write(path, replace(read(_WIRE_RATING_DECK, String), edits...))
        _quiet(() -> from_dss(path; findings))
    end
end

@testset "OpenDSS wire data rate each conductor" begin
    net = _import_wire_ratings()
    for (id, amps) in _WIRE_RATINGS
        @testset "$id" begin
            @test _effective_i_max(net, id) == amps
        end
    end
    # The entry of the neutral terminal, wherever the neutral is listed.
    for id in ("neutral_last", "neutral_first", "spacing_last", "spacing_first")
        line = net["line"][id]
        @test line["i_max"][findfirst(==("n"), line["terminal_map_from"])] == 90.0
    end

    record = net["_meta"]["opendss_line_ratings"]
    conductors = record["conductors"]
    @test Set(keys(conductors)) == Set([
        "neutral_last", "neutral_first", "unordered", "spacing_last", "spacing_first",
        "cable_geometry", "neutral_emergency", "geometry_over_line", "reduced_spacing",
        "neutral_unrated", "first_unrated"])
    @test conductors["neutral_first"] == Dict("normamps" => 90.0, "resolved" => true,
        "i_max" => [90.0, 210.0, 210.0, 210.0], "unrated_conductors" => Int[])
    @test conductors["neutral_unrated"]["unrated_conductors"] == [4]
    @test conductors["first_unrated"] == Dict("normamps" => 0.0, "resolved" => true,
        "i_max" => [210.0, 210.0, 210.0, 90.0], "unrated_conductors" => [1])
    @test isempty(record["unlimited"])
    @testset "geometries copied with like=" begin
        # Not in the deck, because OpenDSS (DSS C-API 0.14.3) mixes up the wires
        # of a geometry and its edited copy. PowerIO keeps them apart.
        copies = _import_wire_ratings("New Load.l1" => """
            New LineGeometry.copy like=last
            ~ cond=4 wire=emergency
            New LineGeometry.unclear like=last
            ~ wire=big
            New Line.copied bus1=src.1.2.3.4 bus2=b20.1.2.3.4 geometry=copy length=0.1 units=km
            New Line.unclear bus1=src.1.2.3.4 bus2=b21.1.2.3.4 geometry=unclear length=0.1 units=km
            New Load.l1""")
        @test copies["line"]["copied"]["i_max"] == [210.0, 210.0, 210.0, 80.0]
        @test copies["line"]["neutral_last"]["i_max"] == [210.0, 210.0, 210.0, 90.0]
        # The second copy does not say which conductor it changes.
        @test copies["line"]["unclear"]["i_max"] == fill(210.0, 4)
        @test copies["_meta"]["opendss_line_ratings"]["conductors"]["unclear"] ==
            Dict("normamps" => 210.0, "resolved" => false)
    end
    mktempdir() do dir
        path = joinpath(dir, "case.json")
        write_bmopf(net, path)
        stored = parse_bmopf(path)
        @test stored["_meta"]["opendss_line_ratings"] == record
        @test all(id -> _effective_i_max(stored, id) == _WIRE_RATINGS[id], keys(_WIRE_RATINGS))
    end
end

@testset "OpenDSS conductors without a rating of their own are reported" begin
    code = "W.PROV.DSS_CONDUCTOR_RATING_ASSUMED"
    assumed(findings) = filter(f -> f.code == code, findings)
    imported = Finding[]
    net = _import_wire_ratings(; findings=imported)
    f = only(assumed(imported))
    @test f.severity == WARNING
    @test f.detail["lines"] == ["first_unrated", "neutral_unrated"]
    @test f.detail["by_line"] == Dict(
        "first_unrated" => Dict("conductors" => [1], "terminals" => ["a"], "i_max" => 210.0,
                                "normamps" => 0.0, "reason" => "no_wire_rating"),
        "neutral_unrated" => Dict("conductors" => [4], "terminals" => ["n"], "i_max" => 210.0,
                                  "normamps" => 210.0, "reason" => "no_wire_rating"))
    mktempdir() do dir
        path = joinpath(dir, "case.json")
        write_bmopf(net, path)
        @test only(assumed(analyze(parse_bmopf(path)).findings)).detail == f.detail
    end

    @testset "a rating set after import is no longer assumed" begin
        net["line"]["neutral_unrated"]["i_max"][4] = 70.0
        @test only(assumed(analyze(net).findings)).detail["lines"] == ["first_unrated"]
        net["line"]["first_unrated"]["i_max"][1] = 80.0
        @test isempty(assumed(analyze(net).findings))
    end
    @testset "normamps=0 on a wire counts as no rating" begin
        zero_rated = Finding[]
        again = _import_wire_ratings(
            "radius=4 runits=km gmrunits=mm radunits=mm\n" =>
            "radius=4 runits=km gmrunits=mm radunits=mm normamps=0\n"; findings=zero_rated)
        @test only(assumed(zero_rated)).detail == f.detail
        @test again["line"]["first_unrated"]["i_max"] == [210.0, 210.0, 210.0, 90.0]
    end
    @testset "every wire rated" begin
        rated = Finding[]
        _import_wire_ratings(
            "radius=4 runits=km gmrunits=mm radunits=mm\n" =>
            "radius=4 runits=km gmrunits=mm radunits=mm normamps=70\n"; findings=rated)
        @test isempty(assumed(rated))
    end
    @testset "no wire rated: no limit, nothing assumed" begin
        bare = Finding[]
        again = _import_wire_ratings(r"(normamps|emergamps)=\d+" => ""; findings=bare)
        @test all(id -> _effective_i_max(again, id) === nothing, keys(_WIRE_RATINGS))
        @test "first_unrated" in again["_meta"]["opendss_line_ratings"]["unlimited"]
        @test isempty(assumed(bare))
    end
    @testset "wires not identified" begin
        unclear = Finding[]
        _import_wire_ratings("New Load.l1" => """
            New LineGeometry.unclear like=last
            ~ wire=big
            New Line.unclear bus1=src.1.2.3.4 bus2=b21.1.2.3.4 geometry=unclear length=0.1 units=km
            New Load.l1"""; findings=unclear)
        @test only(assumed(unclear)).detail["by_line"]["unclear"] ==
            Dict("conductors" => [2, 3, 4], "terminals" => ["b", "c", "n"], "i_max" => 210.0,
                 "normamps" => 210.0, "reason" => "wires_not_identified")
    end
end

@testset "OpenDSS wire ratings: a deck cannot hold them" begin
    net = _import_wire_ratings()
    code = "W.EXPORT.DSS_RATING_UNVERIFIED"
    findings = Finding[]
    @test_throws ArgumentError _quiet(() -> to_dss(net; findings))
    changes = only(filter(f -> f.code == code, findings)).detail["changes"]
    raised = Dict(c["path"] => (c["before"], c["after"]) for c in changes)
    @test raised["line.neutral_last.i_max"] == (_WIRE_RATINGS["neutral_last"], fill(210.0, 4))

    text, warnings = _quiet(() -> to_dss(net; allow_unverified_ratings=true))
    @test any(startswith(code), warnings)
    collapsed = filter(startswith("EMIT.DSS.VALUE_COLLAPSED"), warnings)
    uneven = [id for (id, amps) in _WIRE_RATINGS if amps !== nothing && !allequal(amps)]
    @test length(collapsed) == length(uneven)
    @test all(id -> any(contains("line $id:"), collapsed), uneven)
    # As OpenDSS reports the original: the first conductor's rating. The emergency
    # rating belongs to a line whose ratings are those imported.
    @test occursin(r"New Line\.neutral_last .* normamps=210"m, text)
    @test occursin(r"New Line\.neutral_first .* normamps=90"m, text)
    @test occursin("Edit \"Line.neutral_last\" emergamps=315", text)
    changed = deepcopy(net)
    changed["line"]["neutral_last"]["i_max"][4] = 95.0
    text, _ = _quiet(() -> to_dss(changed; allow_unverified_ratings=true))
    @test !occursin("Edit \"Line.neutral_last\"", text)
end

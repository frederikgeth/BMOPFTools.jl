# Line ratings of from_dss and to_dss against the ratings OpenDSS reports for the
# same deck (issue #899, item 1). Requires opendss_oracle_helpers.jl and
# dss_line_ratings_tests.jl (the deck and the import helpers), included by
# runtests.jl before this file.

# `(normamps, emergamps)` of every line of the deck, in A.
function _ods_line_ratings(path)
    _ods_volts(path)     # loads and solves
    lines = OpenDSSDirect.Lines
    return Dict(map(lines.AllNames()) do name
        lines.Name(name)
        name => (lines.NormAmps(), lines.EmergAmps())
    end)
end

@testset "Line ratings against OpenDSS through from_dss and to_dss" begin
    deck = joinpath(@__DIR__, "data", "opendss_line_ratings", "line_ratings.dss")
    reported = _ods_line_ratings(deck)
    net = _import_line_ratings()
    record = net["_meta"]["opendss_line_ratings"]
    @test Set(keys(reported)) == Set(keys(_LINE_RATINGS))
    exported = mktempdir() do dir
        path = joinpath(dir, "exported.dss")
        text, _ = _quiet(() -> to_dss(net; allow_unverified_ratings=true))
        write(path, text)
        _ods_line_ratings(path)
    end
    for (id, (normamps, emergamps)) in reported
        @testset "$id" begin
            limit = _effective_i_max(net, id)
            if id in record["default_normamps"]
                @test limit === nothing
                @test normamps == 400.0      # the OpenDSS default, not in the deck
            elseif id in record["unlimited"]
                @test limit === nothing
                @test iszero(normamps)
            else
                @test limit == fill(normamps, 4)
                @test exported[id][1] == normamps
            end
            haskey(record["emergency"], id) ?
                (@test record["emergency"][id]["emergamps"] == emergamps) :
                (@test emergamps == 600.0)   # the OpenDSS default
            @test exported[id][2] == emergamps
        end
    end
    @testset "the emergency rating is rejected" begin
        # What `i_max` was before issue #899.
        @test all(id -> _effective_i_max(net, id) != fill(reported[id][2], 4),
                  ("line_both", "code_both", "closed_switch"))
    end
end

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

@testset "Wire ratings against OpenDSS WireData" begin
    ratings = _ods_line_ratings(     # the deck stays loaded
        joinpath(@__DIR__, "data", "opendss_line_ratings", "wire_ratings.dss"))
    wire_property(class, wire, name) = parse(Float64, Base.CoreLogging.with_logger(
        () -> OpenDSSDirect.Text.Command("? $class.$wire.$name"), Base.CoreLogging.NullLogger()))
    wires = [("wiredata", w) for w in ("phase", "neutral", "big", "unrated", "emergency")]
    push!(wires, ("cndata", "cable"))
    # Wire resistances and lengths are in km, as are the matrices OpenDSS returns.
    rac = [wire_property(w..., "rac") for w in wires]
    amps = [wire_property(w..., "normamps") for w in wires]
    earth = pi^2 * 50 * 1e-7 * 1e3     # Carson's ωμ₀/8, Ω/km

    net = _import_wire_ratings()
    record = net["_meta"]["opendss_line_ratings"]
    @test Set(keys(ratings)) == Set(keys(_WIRE_RATINGS))
    for (id, (normamps, _)) in ratings
        @testset "$id" begin
            limit = _effective_i_max(net, id)
            haskey(record["conductors"], id) &&
                @test record["conductors"][id]["normamps"] == normamps
            if id in ("line_over_geometry", "line_over_spacing", "geometry_rating")
                @test limit == fill(normamps, 4)
            elseif startswith(id, "reduced") || id == "cable_geometry"
                # A reduced neutral or screen hides the wires in the matrix.
                @test limit[1] == normamps
            else
                # Which wire is conductor k, by the self resistance OpenDSS gives it.
                OpenDSSDirect.Lines.Name(id)
                R = OpenDSSDirect.Lines.RMatrix()
                own = [amps[argmin(abs.(R[k, k] - earth .- rac))] for k in axes(R, 1)]
                # OpenDSS reports no limit for a line whose first wire has no
                # rating; the import then assumes the largest of the others.
                id == "first_unrated" && @test iszero(normamps) && own[1] <= 0
                assumed = normamps > 0 ? normamps : maximum(own)
                @test limit == [a > 0 ? a : assumed for a in own]
            end
        end
    end
    @testset "one rating per line is rejected" begin
        for id in ("neutral_last", "neutral_first", "spacing_last", "cable_geometry")
            @test _effective_i_max(net, id) != fill(ratings[id][1], 4)
        end
    end
end

# The W.GEO.* spatial rules and the wire/line-geometry plausibility windows read
# their thresholds from the configuration ([spatial] and
# [domain_rules.wire_geometry]). Each case sits on one side of a default
# threshold; changing the key moves it to the other side. Expected positions
# come from the geometry: Euclidean distances in a declared local Cartesian
# frame in meters, and great-circle distances along a meridian (R·Δφ on the
# 6 371 008.8 m sphere the spatial pass documents).

using Test, BMOPFTools

@testset "Spatial and wire-geometry thresholds from the configuration" begin
    codes(findings) = Set(f.code for f in findings)
    run(net, cfg=load_config()) = redirect_stderr(devnull) do
        analyze(net; config=cfg)
    end
    spatial(report) = report.results[:connectivity]["spatial"]
    with(edits...) = (cfg = load_config(); for (k, v) in edits; cfg["spatial"][k] = v; end; cfg)
    cartesian = Dict{String,Any}("type" => "cartesian", "name" => "site", "units" => "m")

    # Buses b0..bn at `place(k)`, lines l01..ln joining consecutive buses.
    function chain(crs, place, lengths; fields=("x", "y"))
        n = length(lengths)
        net = Dict{String,Any}("meta" => Dict{String,Any}("crs" => crs),
            "bus" => Dict{String,Any}(), "line" => Dict{String,Any}(),
            "linecode" => Dict{String,Any}("lc" => Dict{String,Any}("R_series_1_1" => 3e-4, "X_series_1_1" => 1e-4)))
        for k in 0:n
            p = place(k)
            net["bus"]["b$k"] = Dict{String,Any}(fields[1] => p[1], fields[2] => p[2], "terminal_names" => ["a"])
        end
        for k in 1:n
            net["line"]["l$(lpad(k, 2, '0'))"] = Dict{String,Any}("bus_from" => "b$(k-1)", "bus_to" => "b$k",
                "terminal_map_from" => ["a"], "terminal_map_to" => ["a"], "linecode" => "lc", "length" => lengths[k])
        end
        net
    end
    step100(k) = (100.0 * k, 0.0)            # 100 m Euclidean chords

    @testset "line-length tolerance and the far-longer rule" begin
        # Chord 100 m. Tolerance max(5 m, 0.1 × 100 m) = 10 m: 89 + 10 < 100.
        short = chain(cartesian, step100, [89.0])
        r = run(short)
        @test "W.GEO.LINE_SHORTER_THAN_CHORD" in codes(r.findings)
        @test spatial(r)["lines"]["n_shorter_than_chord_beyond_tolerance"] == 1
        # Fraction 0.12 gives 12 m: 89 + 12 > 100.
        r = run(short, with("length_tolerance_fraction" => 0.12))
        @test !("W.GEO.LINE_SHORTER_THAN_CHORD" in codes(r.findings))
        @test spatial(r)["lines"]["n_shorter_than_chord_beyond_tolerance"] == 0
        @test spatial(r)["lines"]["length_tolerance_fraction"] == 0.12
        # The floor binds when it exceeds the fraction: max(12 m, 10 m) = 12 m.
        @test !("W.GEO.LINE_SHORTER_THAN_CHORD" in codes(run(short, with("length_tolerance_floor_m" => 12.0)).findings))

        # 600 m on a 100 m chord: above max(5 × 100, 100 + 100) = 500 m.
        long = chain(cartesian, step100, [600.0])
        @test "W.GEO.LINE_LONGER_THAN_CHORD" in codes(run(long).findings)
        # Factor 7 gives max(700, 200) = 700 m.
        @test !("W.GEO.LINE_LONGER_THAN_CHORD" in codes(run(long, with("chord_excess_factor" => 7.0)).findings))
        # Margin 600 m gives max(500, 700) = 700 m.
        @test !("W.GEO.LINE_LONGER_THAN_CHORD" in codes(run(long, with("chord_excess_margin_m" => 600.0)).findings))
    end

    @testset "length-unit check" begin
        # Ten 100 m chords with 0.1 m lengths: ratio exactly the km factor 0.001.
        km = chain(cartesian, step100, fill(0.1, 10))
        r = run(km)
        @test "W.GEO.LENGTH_SCALE_SUSPECT" in codes(r.findings)
        # Eleven lines required: ten are too few.
        r = run(km, with("length_scale_min_lines" => 11))
        @test !("W.GEO.LENGTH_SCALE_SUSPECT" in codes(r.findings))
        @test spatial(r)["length_scale"]["status"] == "indeterminate"
        # Chords of 100 m are excluded when 150 m is the minimum.
        @test spatial(run(km, with("length_scale_min_chord_m" => 150.0)))["length_scale"]["n_lines"] == 0

        # Ratio 0.00106 is 6 % from 0.001: outside 5 %, inside 7 %.
        off = chain(cartesian, step100, fill(0.106, 10))
        r = run(off)
        @test !("W.GEO.LENGTH_SCALE_SUSPECT" in codes(r.findings))
        @test spatial(r)["length_scale"]["status"] == "passed"
        @test "W.GEO.LENGTH_SCALE_SUSPECT" in codes(run(off, with("length_scale_tolerance" => 0.07)).findings)

        # Seven lines at 0.001 and three at 1.0: the median matches, and 7/10
        # agree, above 0.6 and below 0.8.
        mixed = chain(cartesian, step100, vcat(fill(0.1, 7), fill(100.0, 3)))
        @test "W.GEO.LENGTH_SCALE_SUSPECT" in codes(run(mixed).findings)
        @test !("W.GEO.LENGTH_SCALE_SUSPECT" in
                codes(run(mixed, with("length_scale_min_agreeing_fraction" => 0.8)).findings))
    end

    @testset "coordinate outlier" begin
        # Nine buses at x = 0, 100, ..., 700 m and one at 150 km. Median x is
        # 400 m; the sorted distances are 0, 100, 100, 200, 200, 300, 300, 400,
        # 149 600 m, so the 90th percentile (8th of 9) is 400 m and the limit
        # max(100 km, 20 × 400 m) = 100 km < 149.6 km.
        net = chain(cartesian, step100, fill(100.0, 8))
        net["bus"]["b8"]["x"] = 150_000.0
        r = run(net)
        f = only(x for x in r.findings if x.code == "W.GEO.COORDINATE_OUTLIER")
        @test f.detail["buses"] == ["b8"]
        # A 200 km floor keeps it inside.
        r = run(net, with("outlier_min_distance_m" => 200_000.0))
        @test !("W.GEO.COORDINATE_OUTLIER" in codes(r.findings))
        @test spatial(r)["coordinate_outliers"]["limit_m"] == 200_000.0
        # Ten placed buses required: nine are too few.
        r = run(net, with("outlier_min_buses" => 10))
        @test !("W.GEO.COORDINATE_OUTLIER" in codes(r.findings))
        @test !haskey(spatial(r)["coordinate_outliers"], "limit_m")
        # Without the floor, 400 × 400 m = 160 km exceeds 149.6 km.
        @test !("W.GEO.COORDINATE_OUTLIER" in codes(run(net,
            with("outlier_min_distance_m" => 0.0, "outlier_p90_factor" => 400.0)).findings))
    end

    @testset "route endpoint gap" begin
        # Buses about 99 m apart east-west; the route is the same segment moved
        # 25 m north, so each endpoint is R·Δφ = 25 m from its bus.
        R = 6_371_008.8
        gap = 25.0
        dlat = rad2deg(gap / R)
        net = chain("EPSG:4326", k -> (153.0 + 1e-3k, -27.0), [100.0]; fields=("longitude", "latitude"))
        net["line"]["l01"]["meta"] = Dict{String,Any}("route_geometry" => Dict{String,Any}(
            "basis" => "WGS84_geodesic_polyline",
            "coordinates" => [[153.0, -27.0 + dlat], [153.001, -27.0 + dlat]]))
        # Finding threshold max(20 m, 0.1 × ~99 m) = 20 m < 25 m.
        r = run(net)
        f = only(x for x in r.findings if x.code == "W.GEO.ROUTE_ENDPOINT_GAP")
        @test f.detail["threshold_m"] == 20.0
        @test spatial(r)["routes"]["n_endpoint_gaps_over_5m"] == 1
        # A 30 m floor: no Finding.
        @test !("W.GEO.ROUTE_ENDPOINT_GAP" in codes(run(net, with("route_gap_floor_m" => 30.0)).findings))
        # Fraction 0.3 of a chord above 98 m is above 29 m.
        @test !("W.GEO.ROUTE_ENDPOINT_GAP" in codes(run(net,
            with("route_gap_floor_m" => 0.0, "route_gap_chord_fraction" => 0.3)).findings))
        # The tolerance counter follows route_endpoint_tolerance_m; the 5 m
        # counter keeps its fixed meaning (the gap is ~25 m).
        @test spatial(r)["routes"]["n_endpoint_gaps_over_tolerance"] == 1
        routes = spatial(run(net, with("route_endpoint_tolerance_m" => 30.0)))["routes"]
        @test routes["n_endpoint_gaps_over_tolerance"] == 0
        @test routes["n_endpoint_gaps_over_5m"] == 1
        @test routes["endpoint_gap_tolerance_m"] == 30.0
    end

    @testset "invalid spatial thresholds make the pass indeterminate" begin
        net = chain(cartesian, step100, [100.0])
        r = spatial(run(net, with("length_tolerance_fraction" => -0.1, "outlier_min_buses" => 0)))
        @test r["status"] == "indeterminate" && r["reason"] == "invalid_configuration"
        @test Set(r["invalid_keys"]) == Set(["spatial.length_tolerance_fraction", "spatial.outlier_min_buses"])
        @test_throws ArgumentError analyze(net; config=with("route_gap_floor_m" => "20"))
    end

    @testset "wire and line-geometry windows" begin
        check(net, thresholds) = (f = Finding[]; domain_rules_check(net, f; thresholds=thresholds); codes(f))
        defaults = load_config()["domain_rules"]
        wire(fields...) = Dict{String,Any}("wire_data" => Dict{String,Any}("w" => Dict{String,Any}(fields...)))
        # [domain_rules] with a wire_geometry subtable naming one key only.
        only_key(kv) = (t = deepcopy(defaults); t["wire_geometry"] = Dict{String,Any}(kv); t)

        # eps_r = 12 is outside [1.5, 10] and inside [1.5, 15].
        net = wire("eps_r" => 12.0)
        @test "W.DOM.WIRE_EPS_R_RANGE" in check(net, defaults)
        wide = deepcopy(defaults); wide["wire_geometry"]["eps_r_range"] = [1.5, 15.0]
        @test !("W.DOM.WIRE_EPS_R_RANGE" in check(net, wide))
        # A partial subtable keeps the other defaults; integers are accepted.
        @test !("W.DOM.WIRE_EPS_R_RANGE" in check(net, only_key("eps_r_range" => [1, 15])))

        # gmr/radius = 0.15 is below 0.2 and above 0.1.
        net = wire("gmr" => 0.0015, "radius" => 0.01)
        @test "W.DOM.WIRE_GMR_RATIO" in check(net, defaults)
        @test !("W.DOM.WIRE_GMR_RATIO" in check(net, only_key("gmr_ratio_min" => 0.1)))

        # An overhead conductor 3 m above ground: below 4 m, above 2.5 m.
        net = wire("kind" => "overhead", "radius" => 0.005)
        net["line_geometry"] = Dict{String,Any}("g" => Dict{String,Any}(
            "conductors" => [Dict{String,Any}("x" => 0.0, "y" => 3.0, "wire_data" => "w")]))
        @test "W.DOM.GEOM_CLEARANCE" in check(net, defaults)
        @test !("W.DOM.GEOM_CLEARANCE" in check(net, only_key("clearance_min_m" => 2.5)))

        # A range must be two finite numbers in order.
        for bad in ([10.0, 1.5], [1.5], [1.5, Inf])
            @test_throws ArgumentError check(wire("eps_r" => 2.3), only_key("eps_r_range" => bad))
        end
    end

    @testset "configuration schema and record" begin
        mktempdir() do dir
            path = joinpath(dir, "geometry.toml")
            write(path, """
                [spatial]
                route_gap_floor_m = 30
                [domain_rules.wire_geometry]
                eps_r_range = [1, 15]
                """)
            cfg = load_config(path)
            @test cfg["spatial"]["route_gap_floor_m"] === 30.0
            @test cfg["domain_rules"]["wire_geometry"]["eps_r_range"] == [1.0, 15.0]
            @test cfg["domain_rules"]["wire_geometry"]["gmr_ratio_min"] == load_config()["domain_rules"]["wire_geometry"]["gmr_ratio_min"]
            write(path, """
                [domain_rules.wire_geometry]
                eps_range = [1.5, 10.0]
                """)
            @test_throws ArgumentError load_config(path)
            write(path, """
                [domain_rules.wire_geometry]
                eps_r_range = ["1.5", "10"]
                """)
            @test_throws ArgumentError load_config(path)
        end
        net = chain(cartesian, step100, [100.0])
        rec = run(net, with("outlier_p90_factor" => 30.0)).results[:config]
        @test rec["overrides"] == Dict{String,Any}("spatial.outlier_p90_factor" => 30.0)
    end
end

# The voltage that each bound written by `augment_case` is a fraction of (issue
# #960). Expected values are worked out by hand from the nameplates and the phasor
# diagram of each connection, as in winding_voltage_base_tests.jl, whose case
# builders this file uses. The default recipe allows 0.90 to 1.10 at low voltage
# for `vpn` and `vpp`, and 0.85 to 1.15 for `v`. No solver.

const _VBN_CODE = "W.PROV.VOLTAGE_BOUND_UNDETERMINED"
_vbn_same(a, b) = isapprox(a, b; rtol=RTOL_IDENTITY)

# Bounds of bus `bus` divided by their per-unit factor, per family, and the reasons
# of the declined families.
function _vbn(net, bus="l"; kw...)
    out, manifest = augment_case(net; kw...)
    b = out["bus"][bus]
    nominal = Dict{String,Any}()
    for (family, lo, hi) in (("v", 0.85, 1.15), ("vpn", 0.90, 1.10), ("vpp", 0.90, 1.10))
        haskey(b, family * "_max") && any(e -> e.component_id == bus && e.field == family * "_max", manifest.entries) || continue
        # Entries that do not limit a conductor have a zero lower bound.
        for (x, y) in zip(b[family * "_min"], b[family * "_max"])
            @test iszero(x) || _vbn_same(x / lo, y / hi)
        end
        nominal[family] = b[family * "_max"] ./ hi
    end
    found = filter(f -> f.code == _VBN_CODE, manifest.edit_findings)
    reasons = isempty(found) ? Dict{String,Any}() : get(only(found).detail["by_bus"], bus, Dict{String,Any}())
    (; bus=b, nominal, reasons, manifest, finding=isempty(found) ? nothing : only(found))
end

@testset "Voltage bounds follow the voltage of each conductor" begin
    ll = 11000.0; ln = ll / sqrt(3)
    abc = ("a", "b", "c"); abcn = ("a", "b", "c", "n")
    low(names...; kw...) = _WV_D("l" => _wv_bus(names...; kw...))

    @testset "high-leg delta services" begin
        # 240/120 V: legs a and b at 120 V to the neutral, the high leg c at
        # √3 × 120 V, 240 V between every two phases.
        path(f) = joinpath(@__DIR__, "data", "profiler_systems", f)
        for (file, bus, leg) in (("na_high_leg_open_delta.json", "svc", 120.0), ("jp_three_wire_v_connection.json", "shop", 100.0))
            r = _vbn(parse_bmopf(path(file)), bus)
            @test _vbn_same(r.nominal["vpn"], leg .* [1, 1, sqrt(3)])
            @test _vbn_same(r.nominal["v"], leg .* [1, 1, sqrt(3)])
            @test _vbn_same(r.nominal["vpp"], fill(2leg, 3))
            # The voltages between the phases are balanced, so the unbalance limit stands.
            @test haskey(r.bus, "vuf_max")
            @test isempty(r.reasons)
            # Not a star about the neutral: no ±120° window.
            angles = _vbn(parse_bmopf(path(file)), bus; recipe=AugmentationRecipe(apply_va_diff_bounds=true)).bus
            @test !haskey(angles, "va_nom") && !haskey(angles, "va_diff_max")
        end
        # A declared voltage scales the whole service.
        net = parse_bmopf(path("na_high_leg_open_delta.json")); net["bus"]["svc"]["v_declared"] = 115.0
        @test _vbn_same(_vbn(net, "svc").nominal["vpn"], 115 .* [1, 1, sqrt(3)])
        # The order of the terminals is the order of the entries.
        net = parse_bmopf(path("na_high_leg_open_delta.json")); net["bus"]["svc"]["terminal_names"] = ["c", "n", "b", "a"]
        @test _vbn_same(_vbn(net, "svc").nominal["vpn"], 120 .* [sqrt(3), 1, 1])
        # A bank whose source declares no angles is not verified: c is not guessed.
        net = parse_bmopf(path("na_high_leg_open_delta.json")); delete!(net["voltage_source"]["grid"], "v_angle")
        r = _vbn(net, "svc")
        @test !any(f -> haskey(r.nominal, f), ("v", "vpn", "vpp")) && !haskey(r.bus, "vuf_max")
        @test r.reasons["vpn"] == Dict("c" => "split_phase")
        @test r.finding.severity == BMOPFTools.WARNING && r.finding.detail["buses"] == ["pole", "svc"]
        @test r.finding.detail["by_bus"]["pole"] == Dict("vpp" => Dict(p => "pair_undetermined" for p in ("a-b", "a-c", "b-c")))
    end

    @testset "split-phase service" begin
        r = _vbn(_wv_two("center_tap", ("a", "n"), ln, ("a", "n", "b"), 120; extra=low("a", "b", "n")))
        @test _vbn_same(r.nominal["vpn"], [120, 120])
        @test _vbn_same(r.nominal["vpp"], [240])
        # Two units on one primary conductor, the second the other way round.
        halves(second) = _wv_net(_WV_D("single_phase" => _WV_D(
            "p" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n"), 120),
            "q" => _wv_unit("s", ("a", "n"), ln, "l", second, 120))); extra=low("a", "b", "n"))
        @test _vbn_same(_vbn(halves(("n", "b"))).nominal["vpp"], [240])
        r = _vbn(halves(("b", "n")))
        @test !haskey(r.bus, "vpp_max") && r.reasons["vpp"] == Dict("a-b" => "pair_in_phase")
        @test _vbn_same(r.nominal["vpn"], [120, 120])
    end

    @testset "corner-grounded delta" begin
        # 480 V between every two phases. The phases that are not earthed are at
        # 480 V to earth, not 277 V; there is no neutral.
        for unit in (_wv_two("wye_delta", abcn, ll, abc, 480; extra=low("a", "b", "c"; perfectly_grounded_terminals=["b"])),
                     _wv_nw(_wv_winding("s", abcn, ln), _wv_winding("l", abc, 480, "DELTA");
                            extra=low("a", "b", "c"; perfectly_grounded_terminals=["b"])))
            r = _vbn(unit)
            @test _vbn_same(r.nominal["vpp"], fill(480, 3))
            @test !haskey(r.nominal, "v") && !haskey(r.nominal, "vpn")
            @test r.reasons == Dict("v" => Dict(t => "earthed_phase" for t in abc))
        end
    end

    @testset "a declared voltage below the transformer rating" begin
        # 433 V delta secondary, declared at 230 V per conductor: 230√3 V between phases.
        net = _wv_two("wye_delta", abcn, ll, abc, 433; extra=low("a", "b", "c"))
        for declared in (net -> (net["bus"]["l"]["v_declared"] = 230.0; _vbn(net)),
                         net -> _vbn(net; recipe=AugmentationRecipe(v_declared_lv=230.0)))
            @test _vbn_same(declared(deepcopy(net)).nominal["vpp"], fill(230sqrt(3), 3))
        end
    end

    @testset "a service that nothing refers to earth" begin
        r = _vbn(_wv_two("wye_delta", abcn, ll, abc, 400; extra=low("a", "b", "c")))
        @test _vbn_same(r.nominal["vpp"], fill(400, 3)) && haskey(r.bus, "vuf_max")
        @test r.reasons == Dict("v" => Dict(t => "floating_service" for t in abc))
        # Two wires: 480 V between them.
        r = _vbn(_wv_two("single_phase", ("a", "b"), ll, ("a", "b"), 480; extra=low("a", "b")))
        @test _vbn_same(r.nominal["vpp"], [480]) && !haskey(r.nominal, "v")
    end

    @testset "banks of single-phase units" begin
        bank(units...) = _wv_net(_WV_D("single_phase" => _WV_D(
            "u$k" => _wv_unit("s", f, vf, "l", t, vt) for (k, (f, vf, t, vt)) in enumerate(units))))
        # Wye-wye and delta-wye: 230 V to the neutral, 230√3 V between phases.
        wye = [((p, "n"), ln, (p, "n"), 230) for p in abc]
        delta = [((p, q), ll, (p, "n"), 230) for (p, q) in (("a", "b"), ("b", "c"), ("c", "a"))]
        for units in (wye, delta)
            r = _vbn(bank(units...))
            @test _vbn_same(r.nominal["vpn"], fill(230, 3))
            @test _vbn_same(r.nominal["vpp"], fill(230sqrt(3), 3))
        end
        # One unit the other way round: 60° and 230 V to its neighbors. Not
        # recognized, so no pair bound and no unbalance limit. The voltages to the
        # neutral do not depend on it.
        for units in ([wye[1:2]; ((("c", "n"), ln, ("n", "c"), 230))], [delta[1:2]; ((("a", "c"), ll, ("c", "n"), 230))])
            r = _vbn(bank(units...))
            @test _vbn_same(r.nominal["vpn"], fill(230, 3))
            @test !haskey(r.bus, "vpp_max") && !haskey(r.bus, "vuf_max")
            @test "pair_undetermined" in values(r.reasons["vpp"])
        end
        # Open delta: the open side closes at the rating of the other two.
        open_delta = [((p, q), ll, (p, q), 240) for (p, q) in (("a", "b"), ("b", "c"))]
        r = _vbn(bank(open_delta...))
        @test _vbn_same(r.nominal["vpp"], fill(240, 3))
        # The same bank as a regulator, whose two sides share conductor b.
        regulator = _wv_net(_WV_D("single_phase" => _WV_D(
            "u1" => _wv_unit("s", ("a", "b"), ll, "l", ("a", "b"), ll), "u2" => _wv_unit("s", ("b", "c"), ll, "l", ("b", "c"), ll)));
            extra=low("a", "b", "c", "n"))
        regulator["line"] = _WV_D("jumper" => _WV_D("bus_from" => "s", "bus_to" => "l", "length" => 1.0,
            "terminal_map_from" => ["b", "n"], "terminal_map_to" => ["b", "n"]))
        out = first(augment_case(regulator))["bus"]["l"]
        @test _vbn_same(out["vpp_max"], fill(1.06ll, 3)) && _vbn_same(out["vpn_max"], fill(1.06ln, 3))
        r = _vbn(bank(open_delta[1], (("b", "c"), ll, ("c", "b"), 240)))
        @test !haskey(r.bus, "vpp_max") && r.reasons["vpp"] == Dict("a-c" => "pair_undetermined")
    end

    @testset "Scott connection" begin
        # Main unit across b and c, teaser from a to the midpoint m of the main:
        # two secondary phases at 90°. m stands at half the phase-to-phase voltage
        # from b and c, so the propagated level of the teaser secondary is wrong.
        net = _wv_net(_WV_D(
            "center_tap" => _WV_D("aux" => _wv_unit("s", ("b", "c"), ll, "m", ("b", "m", "c"), ll / 2)),
            "single_phase" => _WV_D("teaser" => _wv_unit("m", ("a", "m"), ll * sqrt(3) / 2, "l", ("a", "n"), 230),
                                    "main" => _wv_unit("s", ("b", "c"), ll, "l", ("b", "n"), 230)));
            extra=_WV_D("m" => _wv_bus("a", "b", "c", "m"), "l" => _wv_bus("a", "b", "n")))
        net["terminal_conventions"]["phase"] = ["a", "b", "c", "m"]
        net["line"] = _WV_D("tie" => _WV_D("bus_from" => "s", "bus_to" => "m", "length" => 1.0,
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"]))
        r = _vbn(net)
        @test !haskey(r.bus, "vpp_max")
        @test _vbn_same(r.nominal["vpn"], [230, 230])
        # The midpoint itself gets no bound: it is not at the level of its bus.
        @test !haskey(_vbn(net, "m").bus, "v_min")
    end

    @testset "behind a winding whose far level is not settled" begin
        # A 24 V control unit across the legs of a 120/240 V service, across an
        # open wye with one unit reversed, or from the high leg to the neutral.
        control(net, from, v) = (net = deepcopy(net); net["bus"]["m"] = _wv_bus("a", "n");
            get!(net["transformer"], "single_phase", _WV_D())["control"] = _wv_unit("l", from, v, "m", ("a", "n"), 24); net)
        split = _wv_two("center_tap", ("a", "n"), ln, ("a", "n", "b"), 120)
        reversed = _wv_net(_WV_D("single_phase" => _WV_D(
            "p" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n"), 120),
            "q" => _wv_unit("s", ("b", "n"), ln, "l", ("n", "b"), 120))))
        high = _wv_net(_WV_D("center_tap" => _WV_D("x" => _wv_unit("s", ("a", "n"), ln, "l", ("a", "n", "b"), 120)),
            "single_phase" => _WV_D("y" => _wv_unit("s", ("b", "n"), ln, "l", ("b", "c"), 240))))
        for (net, from, v) in ((split, ("a", "b"), 240), (reversed, ("a", "b"), 120), (high, ("c", "n"), 120sqrt(3)))
            case = control(net, from, v)
            r = _vbn(case, "m")
            @test !any(f -> haskey(r.nominal, f), ("v", "vpn"))
            @test r.reasons["vpn"] == Dict("a" => "undecided_level")
            # Snapping does not turn the undecided level into a declared voltage.
            config = deepcopy(BMOPFTools._DEFAULT_CONFIG)
            config["augment"]["voltage_snap"] = Dict{String,Any}("enabled" => true, "preset" => "ANSI_60Hz", "tolerance" => 0.99)
            @test !haskey(_vbn(case, "m"; config).bus, "v_declared")
            # A declared supply voltage settles it.
            case["bus"]["m"]["v_declared"] = 24.0
            @test _vbn_same(_vbn(case, "m").nominal["vpn"], [24])
        end
        # From one leg to the neutral the level is the leg voltage: settled.
        @test _vbn_same(_vbn(control(split, ("a", "n"), 120), "m").nominal["vpn"], [24])
    end

    @testset "conductors without a supply voltage" begin
        # `m` is a second return conductor, `5` a terminal nothing feeds. Their
        # entries keep the place of the others and do not limit anything.
        for (extra, neutral) in ("m" => ["n", "m"], "5" => ["n"])
            net = _wv_two("delta_wye", abc, ll, abcn, 400; extra=low("a", "b", "c", extra, "n"; neutral_terminal="n"), neutral)
            r, lv = _vbn(net), 400 / sqrt(3)
            @test r.bus["vpn_min"][4] == 0.0 && r.bus["v_min"][4] == 0.0
            @test _vbn_same(r.bus["vpn_max"], fill(1.1lv, 4))
            @test _vbn_same(r.bus["vpn_min"][1:3], fill(0.9lv, 3))
            # Pairs in order: ab, ac, a-, bc, b-, c-.
            @test _vbn_same(r.bus["vpp_min"][[1, 2, 4]], fill(360, 3))
            @test all(iszero, r.bus["vpp_min"][[3, 5, 6]])
            @test _vbn_same(r.bus["vpp_max"], fill(440, 6))
        end
        # Fed through a terminal of the source bus that the source does not reach.
        net = _wv_two("single_phase", ("5", "n"), ln, ("a", "n"), 230;
            extra=_WV_D("s" => _wv_bus("a", "b", "c", "5", "n"), "l" => _wv_bus("a", "n")))
        @test _vbn(net).reasons == Dict(f => Dict("a" => "no_supply") for f in ("v", "vpn"))
        # The star point of a load is not the neutral of a supply.
        net = _wv_two("delta_wye", abc, ll, abcn, 400; extra=_WV_D("l" => _wv_bus(abcn...), "far" => _wv_bus(abcn...)))
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "l", "bus_to" => "far", "length" => 1.0,
            "terminal_map_from" => collect(abc), "terminal_map_to" => collect(abc)))
        r = _vbn(net, "far")
        @test r.reasons == Dict("vpn" => Dict("n" => "isolated_neutral"))
        @test _vbn_same(r.nominal["vpp"], fill(400, 3))
    end

    @testset "existing bounds and disabled passes raise nothing" begin
        net = _wv_two("wye_delta", abcn, ll, abc, 480; extra=low("a", "b", "c"; perfectly_grounded_terminals=["b"],
            v_min=[1.0, 0.0, 1.0], v_max=[500.0, 500.0, 500.0]))
        r = _vbn(net)
        @test r.finding === nothing && r.bus["v_max"] == [500.0, 500.0, 500.0]
        delete!(net["bus"]["l"], "v_min")
        @test _vbn(net).reasons["v"]["a"] == "earthed_phase"
        @test _vbn(net; recipe=AugmentationRecipe(apply_v_bounds=false)).finding === nothing
    end

    @testset "serialization" begin
        net = _wv_two("wye_delta", abcn, ll, abc, 480; extra=low("a", "b", "c"; perfectly_grounded_terminals=["b"]))
        _, manifest = augment_case(net)
        dir = mktempdir()
        write_bmopf(first(augment_case(net)), joinpath(dir, "case.json"))
        @test _vbn_same(parse_bmopf(joinpath(dir, "case.json"))["bus"]["l"]["vpp_max"], fill(528, 3))
        record = JSON3.read(JSON3.write(manifest_to_dict(manifest)))
        found = only(f for f in record["edit_findings"] if f["code"] == _VBN_CODE)
        @test found["detail"]["by_bus"]["l"]["v"]["b"] == "earthed_phase"
        @test any(e -> e["rule"] == "conductor_voltage_unknown", record["entries"])
    end
end

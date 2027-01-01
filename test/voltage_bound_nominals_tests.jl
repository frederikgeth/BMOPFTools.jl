# The voltage that each bound written by `augment_case` is a fraction of (issue
# #960). Expected values are worked out by hand from the nameplates and the phasor
# diagram of each connection, as in winding_voltage_base_tests.jl, whose case
# builders this file uses. The default recipe allows 0.90 to 1.10 at low voltage
# for `vpn` and `vpp`, and 0.85 to 1.15 for `v`. No solver.

# The role that the circuit gives a terminal.
function _vbn_role(net, bus, t)
    conductor = BMOPFTools._conductor_lookup(net)
    BMOPFTools._conductor_roles(net, BMOPFTools._index_roles(net), conductor)[conductor(bus, t)]
end
# `net` with its terminals renamed.
function _vbn_relabel(net, names)
    walk(x) = x
    walk(x::AbstractVector) = Any[walk(v) for v in x]
    walk(x::AbstractDict) = _WV_D(k => k == "terminal_names" || k == "perfectly_grounded_terminals" || startswith(k, "terminal_map") ?
        Any[get(names, t, t) for t in v] : walk(v) for (k, v) in x if k != "neutral_terminal")
    walk(net)
end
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
        # An entry limits its conductor from both sides or from neither.
        for (x, y) in zip(b[family * "_min"], b[family * "_max"])
            @test (x, y) == (-Inf, Inf) || _vbn_same(x / lo, y / hi)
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
        @test r.finding.detail["by_bus"]["pole"] == Dict(
            f => Dict(p => "pair_undetermined" for p in ("a-b", "a-c", "b-c")) for f in ("vpp", "vuf"))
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
        # entries keep the place of the others and mean "no limit".
        for (extra, neutral) in ("m" => ["n", "m"], "5" => ["n"])
            net = _wv_two("delta_wye", abc, ll, abcn, 400; extra=low("a", "b", "c", extra, "n"; neutral_terminal="n"), neutral)
            r, lv = _vbn(net), 400 / sqrt(3)
            @test all(f -> r.bus[f][4] == -Inf, ("vpn_min", "v_min")) && all(f -> r.bus[f][4] == Inf, ("vpn_max", "v_max"))
            @test _vbn_same(r.bus["vpn_max"][1:3], fill(1.1lv, 3))
            @test _vbn_same(r.bus["vpn_min"][1:3], fill(0.9lv, 3))
            # Pairs in order: ab, ac, a-, bc, b-, c-.
            @test _vbn_same(r.bus["vpp_min"][[1, 2, 4]], fill(360, 3))
            @test all(==(-Inf), r.bus["vpp_min"][[3, 5, 6]]) && all(==(Inf), r.bus["vpp_max"][[3, 5, 6]])
            @test _vbn_same(r.bus["vpp_max"][[1, 2, 4]], fill(440, 3))
            # The terminal nothing feeds is reported; the return is not.
            @test r.reasons == (extra == "m" ? Dict{String,Any}() : Dict(
                "v" => Dict("5" => "no_supply"), "vpn" => Dict("5" => "no_supply"),
                "vpp" => Dict("$t-5" => "no_supply" for t in abc)))
        end
        # Two of three phases are not fed: no pair and no unbalance limit, and the
        # case says so.
        r = _vbn(parse_bmopf(joinpath(@__DIR__, "data", "neutral_only_link.json")), "b")
        @test r.reasons["v"] == r.reasons["vpn"] == Dict("2" => "no_supply", "3" => "no_supply")
        @test r.reasons["vpp"] == r.reasons["vuf"] == Dict(p => "no_supply" for p in ("1-2", "1-3", "2-3"))
        @test _vbn_same(r.bus["vpn_min"][1], 0.9 * 230) && _vbn_same(r.bus["v_min"][1], 0.85 * 230)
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

    @testset "a return that the case shows but does not declare" begin
        # Without `terminal_conventions`, `4` counts as a phase.
        numbered(net) = (delete!(net, "terminal_conventions"); net)
        # A 7200/240 V unit on a 7199.56 V source, from `1` to the earthed `4`.
        r = _vbn(parse_bmopf(joinpath(@__DIR__, "data", "powerio_v08_bmopf.json")), "secbus")
        @test _vbn_same(r.nominal["v"][1], 240) && isempty(r.reasons)
        # Four-wire 400 V service: 230.9 V to `4`, 400 V between 1, 2 and 3, and no
        # nominal voltage from a phase to `4` in `vpp`.
        nums = ("1", "2", "3", "4")
        wye() = numbered(_wv_two("delta_wye", nums[1:3], ll, nums, 400;
            extra=_WV_D("s" => _wv_bus(nums...), "l" => _wv_bus(nums...)), source_terminals=nums[1:3]))
        r = _vbn(wye())
        @test _vbn_same(r.bus["v_min"][1:3], fill(0.85 * 400 / sqrt(3), 3)) && r.bus["v_min"][4] == -Inf
        @test _vbn_same(r.bus["vpp_min"][[1, 2, 4]], fill(360, 3))
        @test all(==(-Inf), r.bus["vpp_min"][[3, 5, 6]]) && isempty(r.reasons)
        # Nothing shows what `4` is: a two-wire unit from `1` to `4`, not earthed.
        net = numbered(_wv_two("single_phase", ("1", "4"), ln, ("1", "4"), 240;
            extra=_WV_D("s" => _wv_bus("1", "2", "3", "4"), "l" => _wv_bus("1", "4")), source_terminals=nums[1:3]))
        r = _vbn(net)
        @test !haskey(r.bus, "v_min") && Set(values(r.reasons["v"])) == Set(["inferred_roles"])
        # One wire feeds the unit, and the other end is earthed there: a two-wire service.
        # `b` is its return, although the case declares it a phase, and the record says so.
        net = _wv_two("single_phase", ("a", "b"), ln, ("a", "n"), 240;
            extra=_WV_D("p" => _wv_bus("a", "b"; perfectly_grounded_terminals=["b"]), "l" => _wv_bus("a", "n")))
        only(values(net["transformer"]["single_phase"]))["bus_from"] = "p"
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "p", "length" => 1.0,
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"]))
        r = _vbn(net)
        @test _vbn_same(r.nominal["vpn"], [240])
        note = only(e.note for e in r.manifest.entries if e.rule == "terminal_role_from_circuit")
        @test occursin("terminal b is taken as a return", note) && occursin("two-wire service", note)
        # With another phase on the pole, `b` may be the earthed corner of a delta.
        net["bus"]["p"]["terminal_names"] = ["a", "b", "c"]
        @test _vbn(net).reasons["vpn"] == Dict("a" => "undecided_level")
    end

    @testset "an earthed neutral that single-phase units share" begin
        read_case(name) = parse_bmopf(joinpath(@__DIR__, "data", "numbered_neutral", name * ".json"))
        limits(net, bus) = first(augment_case(net))["bus"][bus]
        rename(net, names) = _vbn_relabel(net, Dict(zip(("1", "2", "3", "4"), names)))
        # 7200 V and 240 V per conductor are the ratings, and 240√3 V stands between the
        # phases of the wye banks. The last name is the neutral: no limit on it.
        for (name, high, low) in (("one_unit_bonded", 1, 1), ("three_units", 3, 3), ("open_wye", 3, 2), ("common_neutral", 3, 1)),
            names in (("1", "2", "3", "4"), ("r", "s", "t", "m"), ("a", "b", "c", "x"))
            net = rename(read_case(name), names)
            for (bus, v, n) in (("s", 7200, high), ("l", 240, low))
                b = limits(net, bus)
                @test _vbn_same(b["v_min"][1:n], fill(0.85v, n)) && _vbn_same(b["v_max"][1:n], fill(1.15v, n))
                @test b["v_min"][n+1:end] == [-Inf] && b["v_max"][n+1:end] == [Inf]
            end
            low > 1 && @test _vbn_same(limits(net, "l")["vpp_max"][1], 1.1 * 240sqrt(3))
            @test _vbn_role(net, "l", names[4]) === :return
        end
        # Without its earth the common end of three units on three phases is still the star
        # point, and the low-voltage one is earthed.
        net = read_case("three_units"); delete!(net["bus"]["s"], "perfectly_grounded_terminals")
        @test _vbn_role(net, "s", "4") === :return && _vbn_role(net, "l", "4") === :return
        # One unit the other way round does not make the star point a corner. The angles to
        # its phase are not shown.
        net = read_case("three_units"); net["transformer"]["single_phase"]["t3"]["terminal_map_to"] = ["4", "3"]
        @test _vbn_role(net, "l", "4") === :return
        @test _vbn(net).reasons["vpp"] == Dict("1-3" => "pair_undetermined", "2-3" => "pair_undetermined")
        # Two units across phases that meet at the earthed `4`: a delta corner. The other
        # two phases are at 240 V to it and to each other.
        r = _vbn(read_case("open_delta_corner"))
        @test _vbn_same(r.nominal["vpp"], fill(240, 3)) && Set(values(r.reasons["v"])) == Set(["earthed_phase"])
        for names in (("1", "2", "3", "4"), ("r", "s", "t", "m"))
            net = rename(read_case("open_delta_corner"), names)
            @test _vbn_role(net, "l", names[4]) === :phase && _vbn_role(net, "s", names[4]) === :return
            # Without a phase label nothing shows the other two ends to be phases.
            names[1] == "r" && @test !haskey(_vbn(net).bus, "v_max") && "inferred_roles" in values(_vbn(net).reasons["v"])
        end
        # A two-wire service with one wire earthed, whatever the two are called.
        for names in (("1", "2"), ("a", "b"), ("p", "q"))
            net = _vbn_relabel(read_case("two_wire"), Dict(zip(("1", "2"), names)))
            b = limits(net, "l")
            @test _vbn_same(b["v_min"][1], 0.85 * 240) && b["v_min"][2] == -Inf && !haskey(b, "vpp_min")
        end
    end

    @testset "a label that the circuit contradicts is recorded" begin
        # The center tap is called `b` and an outer end `n`: 120 V from `a` to `b`.
        net = _wv_two("center_tap", ("a", "n"), ln, ("a", "b", "n"), 120; extra=low("a", "b", "n"))
        r = _vbn(net)
        notes = Dict(e.component_id => e.note for e in r.manifest.entries if e.rule == "terminal_role_from_circuit" && occursin("terminal b ", e.note))
        @test occursin("as a return", notes["l"]) && occursin("the phase its label states: the middle end of a center-tap winding", notes["l"])
        @test _vbn_same(r.bus["v_max"][1], 1.15 * 120) && r.bus["v_max"][2] == Inf
        @test r.reasons["vpn"] == Dict("n" => "neutral_is_phase")
        # Nothing contradicts the labels of the usual case.
        @test !any(e -> e.rule == "terminal_role_from_circuit",
            _vbn(_wv_two("center_tap", ("a", "n"), ln, ("a", "n", "b"), 120; extra=low("a", "b", "n"))).manifest.entries)
        # A unit from `a` to an `n` that a delta load makes a phase: the winding is fed only
        # if `n` were the neutral, and that is the reason, not `no_supply`.
        net = _wv_two("single_phase", ("a", "n"), ln, ("a", "n"), 230; extra=_WV_D("p" => _wv_bus("a", "b", "n"), "l" => _wv_bus("a", "n")))
        only(values(net["transformer"]["single_phase"]))["bus_from"] = "p"
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "p", "length" => 1.0,
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"]))
        net["load"] = _WV_D("motor" => _WV_D("bus" => "p", "terminal_map" => ["a", "b", "n"], "configuration" => "DELTA",
            "p_nom" => zeros(3), "q_nom" => zeros(3)))
        @test _vbn(net).reasons["v"] == Dict("a" => "neutral_is_phase")
    end

    @testset "an earthed corner is a phase, whatever its label" begin
        undeclared(net) = (delete!(net, "terminal_conventions"); net)
        corner(net) = _vbn(undeclared(net))
        earthed(labels, g) = _WV_D("s" => _wv_bus(abcn...), "l" => _wv_bus(labels...; perfectly_grounded_terminals=[g]))
        # The 480 V delta of the test above. The two other phases are at 480 V to earth.
        for (labels, g) in ((("r", "s", "t"), "s"), (("1", "2", "4"), "4"), (("a", "b", "c"), "b"))
            for net in (_wv_two("wye_delta", abcn, ll, labels, 480; extra=earthed(labels, g)),
                        _wv_nw(_wv_winding("s", abcn, ln), _wv_winding("l", labels, 480, "DELTA"); extra=earthed(labels, g)))
                r = corner(net)
                @test !haskey(r.bus, "v_max")
                @test r.reasons["v"] == Dict(t => "earthed_phase" for t in labels)
                @test _vbn_same(r.nominal["vpp"], fill(480, 3))
            end
        end
        # Two 240 V units with the earthed terminal `4` in common. Across phases
        # 120° apart, `x1` stands at 240 V to `4` from A and `x2` at 240 V from B.
        # Wound the same way round, `4` is the neutral of an open star, and x1-x2 is
        # √3 × 240 V. Head to tail it is the corner of an open delta, and x1-x2 is
        # 240 V: no bound may then be written from `4` as a neutral.
        two(second, primaries) = begin
            net = _wv_two("single_phase", primaries[1], ln, ("1", "4"), 240; extra=earthed(("1", "2", "4"), "4"))
            units = net["transformer"]["single_phase"]
            units["second"] = merge(deepcopy(only(values(units))), Dict{String,Any}(
                "terminal_map_from" => collect(primaries[2]), "terminal_map_to" => collect(second)))
            undeclared(net)
        end
        star, delta = ("2", "4"), ("4", "2")
        to_neutral, across = (("a", "n"), ("b", "n")), (("a", "b"), ("b", "c"))
        for (second, primaries, is_return) in ((star, to_neutral, true), (delta, to_neutral, false),
                (star, across, true), (delta, across, false),
                (delta, (("a", "n"), ("a", "n")), true))         # 120/240 V split phase
            @test _vbn_role(two(second, primaries), "l", "4") === (is_return ? :return : :phase)
        end
        r = _vbn(two(star, to_neutral))
        @test _vbn_same(r.bus["v_min"][1:2], fill(0.85 * 240, 2)) && _vbn_same(r.bus["vpp_max"][1], 1.1 * sqrt(3) * 240)
        @test !haskey(_vbn(two(delta, to_neutral)).bus, "v_max")
        # A delta load ends at three phases. A source that holds one of three equal
        # voltages at 0 V earths a corner; one that feeds 120° apart has a neutral.
        net = two(star, to_neutral)
        net["load"] = _WV_D("motor" => _WV_D("bus" => "l", "terminal_map" => ["1", "2", "4"], "configuration" => "DELTA",
            "p_nom" => zeros(3), "q_nom" => zeros(3)))
        @test _vbn_role(net, "l", "4") === :phase
        source(angle) = _WV_D("bus" => _WV_D("s" => _wv_bus("1", "2", "4")), "voltage_source" => _WV_D("v" => _WV_D(
            "bus" => "s", "terminal_map" => ["1", "2", "4"], "v_magnitude" => [480.0, 480.0, 0.0], "v_angle" => [0.0, angle, 0.0])))
        @test _vbn_role(source(-π / 3), "s", "4") === :phase && _vbn_role(source(-2π / 3), "s", "4") === :return
    end

    @testset "the role of a conductor comes from the circuit, not from its label" begin
        undeclared(net) = (delete!(net, "terminal_conventions"); net)
        nums = ("1", "2", "3", "4")
        limits(net, bus) = first(augment_case(net))["bus"][bus]     # `_vbn` is for low voltage only
        # Four-wire supply; `4` is earthed at the source only, and through 25 Ω on the
        # low-voltage side. 6350 V and 230 V are the ratings.
        function pole(; declared=false, shunt=true, labels=nums, lv=("1", "4"))
            net = _wv_two("single_phase", (labels[1], labels[4]), 6350, lv, 230; v_source=6350, source_terminals=labels[1:3],
                extra=_WV_D("s" => _wv_bus(labels...; perfectly_grounded_terminals=[labels[4]]),
                            "p" => _wv_bus(labels...), "l" => _wv_bus(lv...)))
            net["transformer"]["single_phase"]["t"]["bus_from"] = "p"
            net["line"] = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "p", "length" => 1.0,
                "terminal_map_from" => collect(labels), "terminal_map_to" => collect(labels)))
            shunt && (net["shunt"] = _WV_D("e" => _WV_D("bus" => "l", "terminal_map" => [lv[2]], "G_1_1" => 0.04, "B_1_1" => 0.0)))
            declared ? (net["terminal_conventions"] = _WV_D("phase" => collect(labels[1:3]), "neutral" => [labels[4]])) : undeclared(net)
            net
        end
        for (labels, lv) in ((nums, ("1", "4")), (("r", "s", "t", "m"), ("r", "m")), (("a", "b", "c", "x"), ("a", "x")))
            want = limits(pole(; declared=true, labels, lv), "p")
            got = limits(pole(; labels, lv), "p")
            @test all(_vbn_same.(got["v_min"], [fill(0.85 * 6350, 3); -Inf])) && all(_vbn_same.(got["v_max"], [fill(1.15 * 6350, 3); Inf]))
            @test _vbn_same(want["v_min"], fill(0.85 * 6350, 3))
            r = _vbn(pole(; labels, lv), "l")
            @test all(_vbn_same.(r.bus["v_max"], [1.15 * 230, Inf])) && isempty(r.reasons)
        end
        # Nothing shows which end of the 230 V winding is the return: no bound.
        r = _vbn(pole(shunt=false), "l")
        @test !haskey(r.bus, "v_max") && r.reasons["v"] == Dict("1" => "undecided_level", "4" => "inferred_roles")
        # A capacitor to earth on the phase does not make it the return.
        net = pole(shunt=false, lv=("1", "n"))
        net["shunt"] = _WV_D("c" => _WV_D("bus" => "l", "terminal_map" => ["1"], "G_1_1" => 0.0, "B_1_1" => 0.01))
        @test _vbn_role(net, "l", "1") === :phase && _vbn_role(net, "l", "n") === :return
        # An earthed phase beside a return that is not: the labels are not believed.
        net["shunt"]["c"]["G_1_1"] = 0.04; net["shunt"]["c"]["B_1_1"] = 0.0
        r = _vbn(net, "l")
        @test r.reasons["v"] == Dict("1" => "conflicting_roles") && !haskey(r.bus, "v_max")

        # The high-leg service of the fixture under other names: the same limits, and
        # none for the neutral.
        file = joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json")
        want = _vbn(parse_bmopf(file), "svc").bus
        for names in (nums, ("r", "s", "t", "m"), ("a", "b", "c", "x"))
            net = undeclared(_vbn_relabel(parse_bmopf(file), Dict(zip(abcn, names))))
            for bus in ("sub", "pole", "svc")
                @test limits(net, bus)["v_min"][4] == -Inf && limits(net, bus)["v_max"][4] == Inf
            end
            got = _vbn(net, "svc").bus
            @test got["v_min"][1:3] == want["v_min"] && got["v_max"][1:3] == want["v_max"]
            @test got["vpp_max"][[1, 2, 4]] == want["vpp_max"] && all(==(Inf), got["vpp_max"][[3, 5, 6]])
        end

        # The earthed corner of a delta is called `n`, declared or not. The other two
        # phases are at 480 V to it and to each other.
        for declared in (true, false)
            net = _wv_two("wye_delta", abcn, ll, ("a", "b", "n"), 480;
                extra=_WV_D("s" => _wv_bus(abcn...), "l" => _wv_bus("a", "b", "n"; perfectly_grounded_terminals=["n"])))
            r = _vbn(declared ? net : undeclared(net))
            @test !haskey(r.bus, "v_max") && !haskey(r.bus, "vpn_max") && _vbn_same(r.bus["vpp_max"], [1.1 * 480])
            @test r.reasons["v"] == Dict("a" => "earthed_phase", "b" => "earthed_phase")
            @test r.reasons["vpn"] == Dict("n" => "neutral_is_phase")
        end
        # The circuit shows both: the fourth end of one winding is a corner of another.
        net = _wv_two("delta_wye", abc, ll, abcn, 400)
        net["load"] = _WV_D("motor" => _WV_D("bus" => "l", "terminal_map" => ["a", "b", "n"], "configuration" => "DELTA",
            "p_nom" => zeros(3), "q_nom" => zeros(3)))
        r = _vbn(net)
        @test r.reasons["vpn"] == Dict("n" => "conflicting_roles") && !haskey(r.bus, "vpn_max")
    end

    @testset "vuf_max needs voltages of positive sequence" begin
        # The limit takes the phases in the order that the source states, whatever the order
        # on the bus (sequence_order_tests.jl), so it is written for every listing unless the
        # angles of the source run against its own order. For the angle window below, a
        # cyclic shift of the listing keeps the sequence, and an exchange of two reverses it.
        orders = (("a", "b", "c") => 1, ("b", "c", "a") => 1, ("c", "a", "b") => 1,
            ("b", "a", "c") => -1, ("a", "c", "b") => -1, ("c", "b", "a") => -1)
        bank(prim, sec, v, w) = _wv_net(_WV_D("single_phase" => _WV_D(
            "$k" => _wv_unit("s", prim[k], v, "l", sec[k], w) for k in eachindex(prim))))
        star, delta = [(p, "n") for p in abc], [("a", "b"), ("b", "c"), ("c", "a")]
        cases = (
            "delta-wye" => (_wv_two("delta_wye", abc, ll, abcn, 400), 1),
            "wye-delta" => (_wv_two("wye_delta", abcn, ll, abc, 400), 1),
            "wye-delta, ends exchanged" => (_wv_two("wye_delta", abcn, ll, ("b", "a", "c"), 400), -1),
            "delta-delta, rolled" => (_wv_nw(_wv_winding("s", abc, ll, "DELTA"),
                merge(_wv_winding("l", abc, 400, "DELTA"), _WV_D("delta_roll" => -1))), 1),
            "wye bank" => (bank(star, star, ln, 230), 1),
            "wye bank, reversed units" => (bank(star, reverse.(star), ln, 230), 1),
            "wye bank, ends exchanged" => (bank(star, star[[2, 1, 3]], ln, 230), -1),
            "closed delta bank" => (bank(delta, delta, ll, 400), 1),
            "closed delta bank, fed from a wye" => (bank(star, delta, ln, 400), 1),
            "closed delta bank, reversed units" => (bank(star, reverse.(delta), ln, 400), 1),
            "open delta bank" => (bank(delta[1:2], delta[1:2], ll, 400), 1))
        for (label, (net, sequence)) in cases, turned in (1, -1), (order, sign) in orders
            net = deepcopy(net)
            net["voltage_source"]["vs"]["v_angle"] .*= turned
            net["bus"]["l"] = _wv_bus(order..., "n")
            r = _vbn(net)
            @test (label, order, haskey(r.bus, "vpp_max")) == (label, order, true)
            positive = turned == 1
            @test (label, order, haskey(r.bus, "vuf_max")) == (label, order, positive)
            @test get(r.reasons, "vuf", nothing) == (positive ? nothing : Dict(join(order, "-") => "negative_sequence"))
        end
        # The angle window is centered on the same sequence: each phase lags the one listed
        # before it by 120° in positive sequence and leads it in negative sequence.
        window = AugmentationRecipe(apply_va_diff_bounds=true)
        for (label, (net, sequence)) in cases, turned in (1, -1), (order, sign) in orders
            net = deepcopy(net)
            net["voltage_source"]["vs"]["v_angle"] .*= turned
            net["bus"]["l"] = _wv_bus(order..., "n")
            r = _vbn(net; recipe=window)
            lead = -sequence * turned * sign * 2π / 3
            @test (label, order, _vbn_same(r.bus["va_nom"], [0, lead, -lead])) == (label, order, true)
            @test r.bus["va_diff_max"] == -r.bus["va_diff_min"] == window.va_diff_window_rad
            @test !haskey(r.reasons, "va_diff")
        end
        # A high-leg service: balanced between the phases, so it has a sequence too.
        for (order, _) in orders
            net = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json"))
            net["bus"]["svc"]["terminal_names"] = [order..., "n"]
            r = _vbn(net, "svc")
            @test haskey(r.bus, "vuf_max")
            @test _vbn_same(r.nominal["vpp"], fill(240, 3))
        end
        # Two services in a row: the second takes the sequence through the first.
        net = _wv_two("delta_wye", abc, ll, ("b", "a", "c", "n"), 400)
        net["bus"]["m"] = _wv_bus(abcn...)
        net["transformer"]["wye_delta"] = _WV_D("u" => _wv_unit("l", abcn, 400, "m", abc, 200))
        @test haskey(_vbn(net, "m").bus, "vuf_max")
        net["voltage_source"]["vs"]["v_angle"] .*= -1
        @test _vbn(net, "m").reasons["vuf"] == Dict("a-b-c" => "negative_sequence")
        # The three voltages of a source without angles are equally far apart by the winding
        # ratings alone. Nothing shows a sequence, until `va_nom` states it.
        net = _wv_two("wye_delta", abcn, ll, abc, 400)
        delete!(net["voltage_source"]["vs"], "v_angle")
        r = _vbn(net)
        @test _vbn_same(r.nominal["vpp"], fill(400, 3)) && !haskey(r.bus, "vuf_max")
        @test r.reasons["vuf"] == Dict("a-b-c" => "sequence_unknown")
        entry = only(e for e in r.manifest.entries if e.component_id == "l" && e.field == "vuf_max")
        @test entry.rule == "phase_sequence_not_positive" && occursin("a-b-c (sequence_unknown)", entry.note)
        r = _vbn(net; recipe=window)
        @test !any(f -> haskey(r.bus, f), ("va_nom", "va_diff_min", "va_diff_max"))
        @test r.reasons["va_diff"] == Dict("a-b-c" => "sequence_unknown")
        entry = only(e for e in r.manifest.entries if e.component_id == "l" && e.field == "va_diff_min/va_diff_max")
        @test entry.rule == "phase_sequence_undetermined" && occursin("a-b-c (sequence_unknown)", entry.note)
        # One Finding for both passes, and none for this one where the option is off.
        @test count(f -> f.code == _VBN_CODE, r.manifest.edit_findings) == 1
        @test !haskey(_vbn(net).reasons, "va_diff")
        net["bus"]["l"]["v_declared"] = 400 / sqrt(3)       # a declared angle needs a level
        for sign in (1, -1)
            net["bus"]["l"]["va_nom"] = sign .* [0, -2π / 3, 2π / 3]
            @test haskey(_vbn(net).bus, "vuf_max") == (sign == 1)
            stated = _vbn(net; recipe=window)
            @test stated.bus["va_nom"] == net["bus"]["l"]["va_nom"] && haskey(stated.bus, "va_diff_max")
        end
        # The connection comes before `va_nom`.
        net = _wv_two("wye_delta", abcn, ll, ("b", "a", "c"), 400)
        net["bus"]["l"]["va_nom"] = [0, -2π / 3, 2π / 3]
        @test haskey(_vbn(net).bus, "vuf_max")
        # A window centered on those angles would exclude the supply, so none is written,
        # unless the bus states the window too.
        r = _vbn(net; recipe=window)
        @test r.reasons["va_diff"] == Dict("a-b-c" => "va_nom_reversed")
        @test r.bus["va_nom"] == net["bus"]["l"]["va_nom"] && !haskey(r.bus, "va_diff_max")
        net["bus"]["l"]["va_diff_min"], net["bus"]["l"]["va_diff_max"] = -0.1, 0.1
        @test !haskey(_vbn(net; recipe=window).reasons, "va_diff")
        # No source reaches the bus: no window and no entry.
        net = _wv_two("delta_wye", abc, ll, abcn, 400); net["bus"]["far"] = _wv_bus(abcn...)
        r = _vbn(net, "far"; recipe=window)
        @test !haskey(r.bus, "va_nom") && !haskey(r.bus, "va_diff_max") && isempty(r.reasons)
    end

    @testset "reasons do not depend on the order of names and records" begin
        # Of the reasons of two unfed terminals, a pair takes the first of the precedence.
        for (p, q) in (("no_supply", "inferred_roles"), ("neutral_is_phase", "no_supply"), ("inferred_roles", "conflicting_roles"))
            first_of = p == "no_supply" ? q : p == "inferred_roles" ? q : p
            for unfed in (Dict("x" => p, "y" => q), Dict("x" => q, "y" => p)), order in (["x", "y"], ["y", "x"])
                @test only(values(BMOPFTools._unfed_pairs(unfed, order))) == first_of
            end
        end
        # `n` is a corner of the delta winding and of a delta load: the winding is named,
        # whatever the two are called.
        for (unit, load) in (("a", "z"), ("z", "a")), family in ("load", "capacitor")
            net = _wv_two("wye_delta", abcn, ll, ("a", "b", "n"), 480; extra=low("a", "b", "n"))
            net["transformer"]["wye_delta"] = _WV_D(unit => only(values(net["transformer"]["wye_delta"])))
            net[family] = _WV_D(load => _WV_D("bus" => "l", "terminal_map" => ["a", "b", "n"], "configuration" => "DELTA",
                "p_nom" => zeros(3), "q_nom" => zeros(3)))
            note = only(e.note for e in _vbn(net).manifest.entries if e.rule == "terminal_role_from_circuit")
            @test endswith(note, "a corner of a delta winding")
        end
    end

    @testset "phases that are not equally far apart" begin
        # Declared angles of 0° and ±90°: every pair is determined, at √2 or 2 times
        # the voltage to the neutral, and there is no unbalance limit.
        net = _wv_two("delta_wye", abc, ll, abcn, 400; extra=low("a", "b", "c", "n"; va_nom=[0.0, -π / 2, π / 2]))
        r = _vbn(net)
        @test haskey(r.bus, "vpp_max") && !haskey(r.bus, "vuf_max")
        @test r.reasons == Dict("vuf" => Dict(p => "unequal_pairs" for p in ("a-b", "a-c", "b-c")))
        @test any(e -> e.component_id == "l" && e.field == "vuf_max", r.manifest.entries)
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
        # "No limit" is null in the file and in the manifest, and an infinity in memory.
        # The file is the same case.
        prepared, manifest = augment_case(parse_bmopf(joinpath(@__DIR__, "data", "neutral_only_link.json")))
        write_bmopf(prepared, joinpath(dir, "case.json"))
        stored = JSON3.read(read(joinpath(dir, "case.json"), String))["bus"]["b"]
        back = parse_bmopf(joinpath(dir, "case.json"))
        entry = only(e for e in JSON3.read(JSON3.write(manifest_to_dict(manifest)))["entries"]
                     if e["component_id"] == "b" && e["field"] == "v_min")
        for (field, none) in (("v_min", -Inf), ("v_max", Inf), ("vpn_min", -Inf), ("vpn_max", Inf))
            @test stored[field][2] === stored[field][3] === nothing && stored[field][1] > 0
            @test back["bus"]["b"][field] == prepared["bus"]["b"][field]
            @test back["bus"]["b"][field][2:3] == [none, none]
        end
        @test entry["new_value"][2] === nothing
        @test BMOPFTools.case_sha256(back) == BMOPFTools.case_sha256(prepared)
        # The schema and the other checks accept it for one conductor, and still refuse a
        # negative limit.
        valid = parse_bmopf(joinpath(@__DIR__, "data", "powerio_v08_bmopf.json"))
        bus = valid["bus"]["secbus"]
        merge!(bus, Dict{String,Any}("v_min" => [200.0, -Inf], "v_max" => [250.0, Inf], "vpp_min" => [-Inf], "vpp_max" => [Inf]))
        @test schema_check(valid, Finding[])["jsonschema_valid"] && isempty(errors(analyze(valid)))
        bus["v_min"][2] = -1.0
        @test !schema_check(valid, Finding[])["jsonschema_valid"]
        @test "E.DOM.VMIN_NEGATIVE" in (f.code for f in errors(analyze(valid)))
        # A series leaves such an entry alone, also with a factor of zero.
        prepared["time_series"] = Dict{String,Any}("off" => Dict{String,Any}("values" => [0.0]))
        prepared["bus"]["b"]["time_series"] = Dict{String,Any}("v_max" => "off", "v_min" => "off")
        snapshot = get_snapshot(prepared, 1)["bus"]["b"]
        @test snapshot["v_max"] == [0.0, Inf, Inf] && snapshot["v_min"] == [0.0, -Inf, -Inf]
    end
end

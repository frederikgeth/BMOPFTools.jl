# The order in which the sequence quantities of a bus take its phases (issue #993). Positive
# sequence is a-b-c by the labels at the source; the order of `terminal_names` on a
# bus must not matter. Expected orders are worked out by hand from the connection of each
# case, and expected sequence voltages from phasors that are composed of a chosen positive
# and negative sequence. Uses the case builders of winding_voltage_base_tests.jl. No solver.

const _SEQ_CODE = "W.DOM.SEQUENCE_ORDER_UNTRACED"

# The phases of bus `id` in the order used, turned so that the first is `first_phase`.
function _seq_order(net, id="l"; first_phase="a")
    phases = BMOPFTools._sequence_phase_terminals(BMOPFTools._terminal_roles(net), net["bus"][id])
    order, how = BMOPFTools._SequenceOrder(net)(id, phases)
    k = findfirst(==(first_phase), order)
    circshift(order, 1 - k), how
end

@testset "phase order of the sequence components" begin
    ll = 11000.0; ln = ll / sqrt(3)
    abc = ("a", "b", "c"); abcn = ("a", "b", "c", "n")
    listings = (["a", "b", "c"], ["b", "c", "a"], ["c", "a", "b"], ["b", "a", "c"], ["a", "c", "b"], ["c", "b", "a"])
    bank(prim, sec, v, w) = _wv_net(_WV_D("single_phase" => _WV_D(
        "$k" => _wv_unit("s", prim[k], v, "l", sec[k], w) for k in eachindex(prim))))
    star, delta = [(p, "n") for p in abc], [("a", "b"), ("b", "c"), ("c", "a")]
    wired_line(to) = (net = _wv_two("delta_wye", abc, ll, abcn, 400); net["bus"]["m"] = net["bus"]["l"]; net["bus"]["l"] = _wv_bus(abcn...);
        foreach(u -> u["bus_to"] = "m", values(net["transformer"]["delta_wye"]));
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "m", "bus_to" => "l", "terminal_map_from" => collect(abcn),
            "terminal_map_to" => to, "length" => 1.0, "linecode" => "lc")); net)

    @testset "traced through the supply, for every listing" begin
        # The terminals of `l` that carry phases a, b, c of the source.
        cases = (
            "delta-wye" => (_wv_two("delta_wye", abc, ll, abcn, 400), ["a", "b", "c"]),
            "wye-delta, ends exchanged" => (_wv_two("wye_delta", abcn, ll, ("b", "a", "c"), 400), ["a", "c", "b"]),
            "delta-delta, rolled" => (_wv_nw(_wv_winding("s", abc, ll, "DELTA"),
                merge(_wv_winding("l", abc, 400, "DELTA"), _WV_D("delta_roll" => -1))), ["a", "b", "c"]),
            "wye bank" => (bank(star, star, ln, 230), ["a", "b", "c"]),
            "wye bank, ends exchanged" => (bank(star, star[[2, 1, 3]], ln, 230), ["a", "c", "b"]),
            "closed delta bank, reversed units" => (bank(star, reverse.(delta), ln, 400), ["a", "b", "c"]),
            "open delta bank" => (bank(delta[1:2], delta[1:2], ll, 400), ["a", "b", "c"]),
            "line" => (wired_line(["a", "b", "c", "n"]), ["a", "b", "c"]),
            "line, phases exchanged" => (wired_line(["b", "a", "c", "n"]), ["a", "c", "b"]),
            "line, phases turned" => (wired_line(["b", "c", "a", "n"]), ["a", "b", "c"]))
        for (label, (net, expected)) in cases, listing in listings
            net = deepcopy(net)
            net["bus"]["l"]["terminal_names"] = [listing..., "n"]
            order, how = _seq_order(net)
            listed = circshift(listing, 1 - findfirst(==("a"), listing))
            @test (label, listing, order) == (label, listing, expected)
            @test how === (listed == expected ? :listed : :reversed)
            # The angles of the source play no part: reversed, absent, or unbalanced.
            source = net["voltage_source"]["vs"]
            source["v_angle"] .*= -1
            @test first(_seq_order(net)) == expected
            delete!(source, "v_angle")
            @test first(_seq_order(net)) == expected
        end
        # The source names its phases; the order of its terminal map does not matter.
        net = _wv_two("delta_wye", abc, ll, abcn, 400)
        net["voltage_source"]["vs"]["terminal_map"][1:3] = ["a", "c", "b"]
        @test _seq_order(net) == (["a", "b", "c"], :listed)
        # Labels in other conventions, and names without one, which count in map order.
        for (names, expected) in (("1", "2", "3") => :listed, ("T", "S", "R") => :reversed, ("red", "yellow", "blue") => :listed)
            net = _vbn_relabel(_wv_two("delta_wye", abc, ll, abcn, 400), Dict(zip(abc, names)))
            net["terminal_conventions"] = _WV_D("phase" => collect(names), "neutral" => ["n"], "earth" => ["g"])
            @test last(_seq_order(net; first_phase=names[1])) === expected
        end
        # Three single-phase sources.
        net = _wv_two("delta_wye", abc, ll, abcn, 400)
        pop!(net["voltage_source"], "vs")
        for t in abc
            net["voltage_source"][t] = _WV_D("bus" => "s", "terminal_map" => [t, "n"], "v_magnitude" => [ln, 0.0], "v_angle" => [0.0, 0.0])
        end
        @test _seq_order(net) == (["a", "b", "c"], :listed)
        # A high-leg service.
        net = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json"))
        @test _seq_order(net, "svc") == (["a", "b", "c"], :listed)
    end

    @testset "not traced: the listed order, with a Finding" begin
        found(net) = (f = Finding[]; domain_rules_check(net, f); filter(x -> x.code == _SEQ_CODE, f))
        net = _wv_two("delta_wye", abc, ll, abcn, 400)
        net["bus"]["l"]["terminal_names"] = ["a", "c", "b", "n"]
        net["bus"]["l"]["vuf_max"] = 0.02
        @test isempty(found(net))
        # No source.
        empty!(net["voltage_source"])
        @test _seq_order(net) == (["a", "c", "b"], :untraced)
        finding = only(found(net))
        @test finding.severity == BMOPFTools.WARNING && finding.component_id == "l"
        @test finding.detail == Dict("fields" => ["vuf_max"], "phase_order" => ["a", "c", "b"])
        @test JSON3.read(JSON3.write(finding.detail))["phase_order"] == ["a", "c", "b"]
        # Limits that do not depend on the order need no trace.
        delete!(net["bus"]["l"], "vuf_max"); net["bus"]["l"]["vzero_max"] = 5.0; net["bus"]["l"]["lvur_max"] = 0.02
        @test isempty(found(net))
        # Two sources joined by a line that exchanges two phases.
        net = wired_line(["b", "a", "c", "n"])
        net["line"]["x"]["bus_from"] = "s"
        net["voltage_source"]["other"] = merge(net["voltage_source"]["vs"], _WV_D("bus" => "l"))
        @test last(_seq_order(net)) === :untraced
        # A line that puts a source phase on the neutral of the bus and the neutral on a phase.
        net = wired_line(["n", "c", "b", "a"])
        @test last(_seq_order(net)) === :untraced
    end

    @testset "a source that rotates a-c-b is of negative sequence, however it lists its phases" begin
        for listing in listings, turned in (1, -1)
            net = _wv_two("delta_wye", abc, ll, abcn, 400)
            source = net["voltage_source"]["vs"]
            angle_of = Dict("a" => 0.0, "b" => -turned * 2π / 3, "c" => turned * 2π / 3)
            source["terminal_map"][1:3] = listing
            source["v_angle"][1:3] = [angle_of[t] for t in listing]
            found = Finding[]; BMOPFTools._check_voltage_source_sequence(net, found)
            @test (listing, [f.code for f in found]) == (listing, turned == 1 ? String[] : ["W.PROV.SOURCE_NEGATIVE_SEQUENCE"])
            # The default unbalance limit is written only where the supply can meet it.
            @test haskey(first(augment_case(net))["bus"]["l"], "vuf_max") == (turned == 1)
        end
    end

    @testset "solution check against composed phasors" begin
        # V1 = 230 V and V2 = 6.9 V at 40°, so |V2|/|V1| = 0.03, on a, b, c.
        α = cis(2π / 3); v1, v2 = 230.0 + 0im, 6.9 * cis(2π / 9)
        set(v1, v2) = Dict("a" => v1 + v2, "b" => α^2 * v1 + α * v2, "c" => α * v1 + α^2 * v2, "n" => 0.0im)
        record(u) = _WV_D(t => _WV_D("vr" => real(x), "vi" => imag(x), "vm" => abs(x), "va" => angle(x)) for (t, x) in u)
        for listing in listings, (volts, ratio) in ((set(v1, v2), 0.03), (set(v2, v1), 1 / 0.03))
            net = _wv_two("delta_wye", abc, ll, abcn, 400)
            net["bus"]["l"] = merge(_wv_bus(listing..., "n"), _WV_D("vuf_max" => 0.02, "vneg_max" => 5.0, "vpos_max" => 1.0))
            report = profile_solution(net, _WV_D("termination_status" => "LOCALLY_SOLVED", "bus" => _WV_D("l" => record(volts))))
            details = Dict(f.detail["flavour"] => f.detail["value"] for f in report.findings
                           if f.code == "E.SOL.VOLT_VIOLATION" && f.component_id == "l")
            @test isapprox(details["vuf"], ratio; rtol=RTOL_IDENTITY)
            positive, negative = ratio < 1 ? (230.0, 6.9) : (6.9, 230.0)
            @test isapprox(details["vpos"], positive; rtol=RTOL_IDENTITY)
            @test isapprox(details["vneg"], negative; rtol=RTOL_IDENTITY)
        end
    end
end

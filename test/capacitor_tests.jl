# Fixed capacitor-bank tests.
#
# Non-solver tests (nameplate→B, susceptance matrix, validation) always run.
# The OPF equivalence and OpenDSS-parity blocks live in
# powerflow_comparison_tests.jl (gated on JuMP/Ipopt/OpenDSSDirect).

const BC = BMOPFTools

@testset "capacitor — nameplate → susceptance & B-matrix" begin
    vpn = 14400.0
    # WYE: B per phase = q_rated / v_nom².
    wye = Dict{String,Any}("bus"=>"b", "terminal_map"=>["a","b","c","n"],
        "configuration"=>"WYE", "q_rated"=>[6.0e5, 6.0e5, 6.0e5], "v_nom"=>vpn)
    b = 6.0e5 / vpn^2
    @test BC._cap_susceptances(wye) ≈ [b, b, b]
    tm, B = BC._cap_bmatrix(wye)
    @test tm == ["a","b","c","n"]
    @test maximum(abs.(B .- transpose(B))) < 1e-12          # symmetric
    # phase a (idx 1) ↔ neutral (idx 4) stamp: B[1,1]=b, B[1,4]=-b, B[4,4]=Σb
    @test B[1,1] ≈ b && B[1,4] ≈ -b && B[4,1] ≈ -b
    @test B[4,4] ≈ 3b                                        # neutral sees all phases
    @test all(iszero, [B[1,2], B[1,3], B[2,3]])             # phases don't couple (wye)

    # SINGLE_PHASE: across the two terminals.
    sp = Dict{String,Any}("bus"=>"b", "terminal_map"=>["a","n"],
        "configuration"=>"SINGLE_PHASE", "q_rated"=>[6.0e5], "v_nom"=>vpn)
    _, Bsp = BC._cap_bmatrix(sp)
    @test Bsp ≈ [b -b; -b b]

    # DELTA: across each phase pair, line-to-line v_nom.
    vll = 24942.0
    bd  = 3.0e5 / vll^2
    dl = Dict{String,Any}("bus"=>"b", "terminal_map"=>["a","b","c"],
        "configuration"=>"DELTA", "q_rated"=>[3.0e5, 3.0e5, 3.0e5], "v_nom"=>vll)
    _, Bd = BC._cap_bmatrix(dl)
    @test maximum(abs.(Bd .- transpose(Bd))) < 1e-12
    @test Bd[1,1] ≈ 2bd                                      # phase a in pairs (a,b)&(c,a)
    @test Bd[1,2] ≈ -bd && Bd[2,3] ≈ -bd && Bd[1,3] ≈ -bd
end

@testset "capacitor — validation (completeness / spec)" begin
    good = Dict{String,Any}("bus"=>"b", "terminal_map"=>["a","b","c","n"],
        "configuration"=>"WYE", "q_rated"=>[6.0e5,6.0e5,6.0e5], "v_nom"=>14400.0)
    net  = Dict{String,Any}("capacitor"=>Dict{String,Any}("c1"=>good))
    f = Finding[]; completeness_check(net, f); spec_conformance_check(net, f)
    @test isempty([x for x in f if x.severity == ERROR])

    # missing v_nom → completeness error
    b1 = deepcopy(good); delete!(b1, "v_nom")
    n1 = Dict{String,Any}("capacitor"=>Dict{String,Any}("c1"=>b1))
    f1 = Finding[]; completeness_check(n1, f1)
    @test any(x -> x.code == "E.COMP.MISSING_REQUIRED", f1)

    # wrong q_rated length for WYE (3 phases ⇒ expect 3) → spec warning
    b2 = deepcopy(good); b2["q_rated"] = [6.0e5, 6.0e5]
    n2 = Dict{String,Any}("capacitor"=>Dict{String,Any}("c1"=>b2))
    f2 = Finding[]; spec_conformance_check(n2, f2)
    @test any(x -> x.code == "W.SPEC.CAP_QRATED_LENGTH", f2)

    # bad configuration → spec warning
    b3 = deepcopy(good); b3["configuration"] = "STAR"
    n3 = Dict{String,Any}("capacitor"=>Dict{String,Any}("c1"=>b3))
    f3 = Finding[]; spec_conformance_check(n3, f3)
    @test any(x -> x.code == "W.SPEC.BAD_CONFIG", f3)

    # non-positive v_nom → spec error
    b4 = deepcopy(good); b4["v_nom"] = 0.0
    n4 = Dict{String,Any}("capacitor"=>Dict{String,Any}("c1"=>b4))
    f4 = Finding[]; spec_conformance_check(n4, f4)
    @test any(x -> x.code == "E.SPEC.CAP_VRATED", f4)

    # negative q_rated → blocked (a reactor, not a capacitor)
    b5 = deepcopy(good); b5["q_rated"] = [6.0e5, -6.0e5, 6.0e5]
    n5 = Dict{String,Any}("capacitor"=>Dict{String,Any}("c1"=>b5))
    f5 = Finding[]; spec_conformance_check(n5, f5)
    @test any(x -> x.code == "E.SPEC.CAP_NEGATIVE_Q", f5)

    # WYE with four terminals and no resolvable neutral: three ratings leave one
    # terminal without a rating, so the builder refuses it, and both codes fire.
    b6 = deepcopy(good); b6["terminal_map"] = ["a","b","c","g"]   # 'g' is not a neutral
    n6 = Dict{String,Any}("capacitor"=>Dict{String,Any}("c1"=>b6))
    f6 = Finding[]; spec_conformance_check(n6, f6)
    @test any(x -> x.code == "W.SPEC.CAP_WYE_NO_NEUTRAL", f6)
    lens = only([x for x in f6 if x.code == "W.SPEC.CAP_QRATED_LENGTH"])
    @test lens.detail["n"] == 3 && lens.detail["expected"] == 4
    @test_throws ArgumentError BC._cap_bmatrix(b6)
    # a proper WYE (…,"n") does NOT warn
    f6b = Finding[]; spec_conformance_check(net, f6b)
    @test !any(x -> x.code == "W.SPEC.CAP_WYE_NO_NEUTRAL", f6b)

    # inventory counts it and totals q_rated
    rep = analyze(net)
    @test rep.results[:inventory]["capacitor"]["total"] == 1
    @test rep.results[:inventory]["capacitor"]["q_rated_total"] ≈ 1.8e6
end

@testset "capacitor — declared neutral, two-terminal DELTA, bad configuration" begin
    q = 5.0e3; v = 230.0; b = q / v^2

    # WYE bank on a case that declares "4" as its neutral. The neutral is found
    # from the declared roles, so the bank stamps phase-to-neutral exactly as the
    # same bank named with "n" does. (Before the fix it was found by the name
    # "n" only, and this bank silently stamped nothing.)
    declared(tm, labels) = Dict{String,Any}(
        "terminal_conventions" => Dict{String,Any}("phase" => labels[1:3],
            "neutral" => [labels[4]], "earth" => String[]),
        "bus" => Dict{String,Any}("b" => Dict{String,Any}("terminal_names" => labels)),
        "capacitor" => Dict{String,Any}("c" => Dict{String,Any}("bus" => "b",
            "terminal_map" => tm, "configuration" => "WYE",
            "q_rated" => [q, q, q], "v_nom" => v)))
    net4 = declared(["1", "2", "3", "4"], ["1", "2", "3", "4"])
    netn = declared(["a", "b", "c", "n"], ["a", "b", "c", "n"])
    _, B4 = BC._cap_bmatrix(net4["capacitor"]["c"];
        neutral_labels = BC._cap_neutral_labels(net4))
    _, Bn = BC._cap_bmatrix(netn["capacitor"]["c"];
        neutral_labels = BC._cap_neutral_labels(netn))
    @test B4[1, 1] ≈ b && B4[1, 4] ≈ -b && B4[4, 4] ≈ 3b
    @test B4 ≈ Bn
    # Ybus and validation read the declared neutral too.
    @test Matrix(ybus_passive(net4).Y) ≈ Matrix(ybus_passive(netn).Y)
    f4 = Finding[]; spec_conformance_check(net4, f4)
    @test !any(x -> x.code == "W.SPEC.CAP_WYE_NO_NEUTRAL", f4)
    # Without a declaration, "4" is not a neutral by name: the warning stays.
    undeclared = deepcopy(net4); delete!(undeclared, "terminal_conventions")
    fu = Finding[]; spec_conformance_check(undeclared, fu)
    @test any(x -> x.code == "W.SPEC.CAP_WYE_NO_NEUTRAL", fu)

    # Two-terminal DELTA: ONE capacitor across the pair, B = q/v² (not 2b).
    d2 = Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "b"],
        "configuration" => "DELTA", "q_rated" => [q, q], "v_nom" => v)
    @test BC._cap_bmatrix(d2)[2] ≈ [b -b; -b b]

    # An unrecognized configuration is refused, not read as WYE.
    bad = Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "n"],
        "configuration" => "STAR", "q_rated" => [q], "v_nom" => v)
    @test_throws ArgumentError BC._cap_bmatrix(bad)
end

# A WYE map without a neutral is a star grounded at earth, as for WYE loads and
# generators (docs/src/opf.md, "Grounding", rule 3). It used to stamp nothing
# (#897). The OpenDSS comparison is in powerflow_comparison_tests.jl.
@testset "capacitor — WYE without a neutral is a grounded star (#897)" begin
    q = [5.0e3, 6.0e3, 7.0e3]; v = 230.0
    cap(tm, q; cfg="WYE") = Dict{String,Any}("bus" => "b", "terminal_map" => tm,
        "configuration" => cfg, "q_rated" => q, "v_nom" => v)
    net(c; extra...) = Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])),
        "capacitor" => Dict{String,Any}("c" => c))
    spec(n) = (f = Finding[]; spec_conformance_check(n, f); f)
    codes(f) = Set(x.code for x in f)

    # b_k = q_k/v² on the diagonal, no coupling, full return to earth.
    star = cap(["a", "b", "c"], q)
    tm, B = BC._cap_bmatrix(star)
    @test tm == ["a", "b", "c"]
    @test B ≈ [q[1] 0 0; 0 q[2] 0; 0 0 q[3]] ./ v^2
    # With the neutral held at 0 V, the four-terminal bank reduces to the same
    # matrix on the phases.
    @test BC._cap_bmatrix(cap(["a", "b", "c", "n"], q))[2][1:3, 1:3] ≈ B
    # The Ybus reads the same matrix.
    yb = ybus_passive(net(star))
    idx = [yb.index[("b", t)] for t in ("a", "b", "c")]
    @test Matrix(yb.Y)[idx, idx] ≈ im .* B

    # The usual three-terminal map is reported; before, the arity check hid it.
    f = spec(net(star))
    hit = only([x for x in f if x.code == "W.SPEC.CAP_WYE_NO_NEUTRAL"])
    @test hit.component_id == "c" && hit.detail["modeled_reference"] == "phase_to_reference"
    @test JSON3.read(JSON3.write(hit.detail), Dict{String,Any}) == hit.detail
    @test !("W.SPEC.CAP_QRATED_LENGTH" in codes(f))
    # The builders read an absent configuration as WYE, so it is reported alike.
    bare = cap(["a", "b", "c"], q[1:2]); delete!(bare, "configuration")
    @test_throws ArgumentError BC._cap_bmatrix(bare)
    @test issubset(("W.SPEC.CAP_WYE_NO_NEUTRAL", "W.SPEC.CAP_QRATED_LENGTH"), codes(spec(net(bare))))
    # A modeled shape is not reported as an arity defect, and the checks that used
    # to be skipped behind that defect run (each builder refusal has its Finding).
    @test !("W.SPEC.CONFIG_ARITY" in codes(f))
    for (change, code) in (("q_rated" => [-1e3, 1e3, 1e3]) => "E.SPEC.CAP_NEGATIVE_Q",
                           ("v_nom" => 0.0) => "E.SPEC.CAP_VRATED",
                           ("terminal_map" => ["a", "a", "c"]) => "E.SPEC.DUPLICATE_TERMINAL")
        c = cap(["a", "b", "c"], q); c[change.first] = change.second
        @test code in codes(spec(net(c)))
    end
    # A two-terminal DELTA is one pair: the arity warning stays, one rating fits.
    pair = codes(spec(net(cap(["a", "b"], [q[1]]; cfg="DELTA"))))
    @test "W.SPEC.CONFIG_ARITY" in pair && !("W.SPEC.CAP_QRATED_LENGTH" in pair)
    # Boundary: one phase.
    @test BC._cap_bmatrix(cap(["b"], [q[1]]))[2] ≈ fill(q[1] / v^2, 1, 1)
    # Negative: a map with its neutral, a DELTA bank and a phase pair are silent.
    for c in (cap(["a", "b", "c", "n"], q), cap(["a", "b", "c"], q; cfg="DELTA"),
              cap(["a", "b"], [q[1]]; cfg="SINGLE_PHASE"))
        @test !("W.SPEC.CAP_WYE_NO_NEUTRAL" in codes(spec(net(c))))
    end

    # One rating too few or too many is refused by the builder and the Ybus alike.
    for bad in (q[1:2], vcat(q, 1.0), Float64[])
        c = cap(["a", "b", "c"], bad)
        @test_throws ArgumentError BC._cap_bmatrix(c)
        err = try ybus_passive(net(c)); nothing catch e; e end
        @test err isa ArgumentError && startswith(err.msg, "Capacitor 'c':")
        @test "W.SPEC.CAP_QRATED_LENGTH" in codes(spec(net(c)))
    end
end

if _HAS_JUMP_IPOPT
    @testset "capacitor — solved result sign & per-unit round-trip (#272/#273)" begin
        vpn = 230.0
        q0  = 1.0e3   # var per phase
        net = Dict{String,Any}("name" => "cap1",
            "bus" => Dict{String,Any}(
                "src" => Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                    "perfectly_grounded_terminals" => ["n"]),
                "b1"  => Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                    "perfectly_grounded_terminals" => ["n"])),
            "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}(
                "bus" => "src", "terminal_map" => ["a","b","c","n"],
                "v_magnitude" => [vpn, vpn, vpn, 0.0],
                "v_angle" => [0.0, -2.0943951, 2.0943951, 0.0])),
            "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
                "R_series_1_1" => 0.01, "R_series_2_2" => 0.01, "R_series_3_3" => 0.01,
                "R_series_4_4" => 0.01)),
            "line" => Dict{String,Any}("l1" => Dict{String,Any}(
                "bus_from" => "src", "bus_to" => "b1",
                "terminal_map_from" => ["a","b","c","n"],
                "terminal_map_to"   => ["a","b","c","n"],
                "linecode" => "lc", "length" => 100.0)),
            "load" => Dict{String,Any}("ld" => Dict{String,Any}(
                "bus" => "b1", "terminal_map" => ["a","b","c","n"],
                "configuration" => "WYE", "model" => "constant_power",
                "p_nom" => [500.0,500.0,500.0], "q_nom" => [0.0,0.0,0.0])),
            "capacitor" => Dict{String,Any}("c1" => Dict{String,Any}(
                "bus" => "b1", "terminal_map" => ["a","b","c","n"],
                "configuration" => "WYE",
                "q_rated" => [q0, q0, q0], "v_nom" => vpn)))

        res = solve_pf(net; optimizer = Ipopt.Optimizer, per_unit = true)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")

        # (#272) A capacitor DELIVERS reactive power: reported q > 0, and equals
        # +B·Σ|V|² recomputed from the solved SI voltages (the physical sign).
        Bph = q0 / vpn^2
        vsq = 0.0
        for ph in ("a","b","c")
            vr = res["bus"]["b1"][ph]["vr"]; vi = res["bus"]["b1"][ph]["vi"]
            vsq += vr^2 + vi^2
        end
        q_expected = Bph * vsq
        @test res["capacitor"]["c1"]["q"] > 0
        @test isapprox(res["capacitor"]["c1"]["q"], q_expected; rtol = 1e-3)

        # (#273) Currents are reported in SI amps (≈ B·|V| ≈ 4.3 A), not p.u.
        va  = abs(res["bus"]["b1"]["a"]["vr"] + im * res["bus"]["b1"]["a"]["vi"])
        cma = res["capacitor"]["c1"]["terminals"]["a"]["cm"]
        @test cma > 1.0
        @test isapprox(cma, Bph * va; rtol = 1e-3)

        # (#273) The per-unit path (default) must round-trip to the same SI q and
        # current as a native-SI solve — the capacitor block was missing from
        # _from_per_unit, so q was off by s_base and the current by i_base.
        res_si = solve_pf(net; optimizer = Ipopt.Optimizer, per_unit = false)
        @test isapprox(res["capacitor"]["c1"]["q"],
                       res_si["capacitor"]["c1"]["q"]; rtol = 1e-4)
        @test isapprox(cma, res_si["capacitor"]["c1"]["terminals"]["a"]["cm"]; rtol = 1e-4)

        # (#273) The line-loss `s_through` (VA) must also round-trip through the
        # per-unit path — it was omitted from the loss rescale, leaving it off
        # by s_base while p_loss/q_loss were correct.
        st_pu = res["line"]["l1"]["loss"]["s_through"]
        @test st_pu > 1.0   # SI VA, not p.u.
        @test isapprox(st_pu, res_si["line"]["l1"]["loss"]["s_through"]; rtol = 1e-4)
    end
    @testset "capacitor — declared neutral reaches the OPF" begin
        # Same feeder with the neutral named "n" and with it declared as "4":
        # the delivered reactive power must be identical, and equal to
        # B·Σ|V|² from the solved voltages (Q = B·V², B = q/v²).
        vpn = 230.0; q0 = 1.0e3
        function feeder(labels; declare)
            ph = labels[1:3]; nt = labels[4]
            net = Dict{String,Any}("name" => "capdecl",
                "bus" => Dict{String,Any}(
                    "src" => Dict{String,Any}("terminal_names" => labels,
                        "perfectly_grounded_terminals" => [nt]),
                    "b1" => Dict{String,Any}("terminal_names" => labels)),
                "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}(
                    "bus" => "src", "terminal_map" => labels,
                    "v_magnitude" => [vpn, vpn, vpn, 0.0],
                    "v_angle" => [0.0, -2pi / 3, 2pi / 3, 0.0])),
                "line" => Dict{String,Any}("l1" => Dict{String,Any}(
                    "bus_from" => "src", "bus_to" => "b1",
                    "terminal_map_from" => labels, "terminal_map_to" => labels,
                    "R_series_1_1" => 0.1, "R_series_2_2" => 0.1,
                    "R_series_3_3" => 0.1, "R_series_4_4" => 0.1)),
                "capacitor" => Dict{String,Any}("c1" => Dict{String,Any}(
                    "bus" => "b1", "terminal_map" => labels,
                    "configuration" => "WYE",
                    "q_rated" => [q0, q0, q0], "v_nom" => vpn)))
            declare && (net["terminal_conventions"] = Dict{String,Any}(
                "phase" => ph, "neutral" => [nt], "earth" => String[]))
            net
        end
        rn = solve_pf(feeder(["a", "b", "c", "n"]; declare = false); optimizer = Ipopt.Optimizer)
        r4 = solve_pf(feeder(["1", "2", "3", "4"]; declare = true); optimizer = Ipopt.Optimizer)
        @test rn["termination_status"] in SOLVED_STATUSES
        @test r4["termination_status"] in SOLVED_STATUSES
        Bph = q0 / vpn^2
        vneu = r4["bus"]["b1"]["4"]
        @test r4["capacitor"]["c1"]["q"] > 0
        @test r4["capacitor"]["c1"]["q"] ≈ rn["capacitor"]["c1"]["q"]
        # Phase-to-neutral voltages at the bank, neutral included exactly.
        vpn_sq = sum((r4["bus"]["b1"][t]["vr"] - vneu["vr"])^2 +
                     (r4["bus"]["b1"][t]["vi"] - vneu["vi"])^2 for t in ("1", "2", "3"))
        @test r4["capacitor"]["c1"]["q"] ≈ Bph * vpn_sq
    end
end

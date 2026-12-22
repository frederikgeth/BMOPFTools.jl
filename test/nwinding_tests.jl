# General n-winding transformer tests.
#
# Non-solver tests (accessors, star transform, validation, Yprim) always run.
# OPF / power-flow and OpenDSS-parity blocks are gated on _HAS_JUMP_IPOPT / _HAS_ODS
# (globals defined in runtests.jl).

const B = BMOPFTools

# Build an all-wye n_winding transformer dict from per-winding (bus, kv_LL, %r)
# and pairwise short-circuit reactances (%) on winding-1's base.
function _nw_xfmr(windings, xsc_pct; s_rating=30e6, kva=30000, g=0.0, b=0.0)
    kv1 = windings[1][2]
    zb1 = (kv1 * 1e3)^2 / s_rating            # per-phase Ω, winding-1 base
    ws = [Dict{String,Any}(
            "bus" => bus, "terminal_map" => ["a", "b", "c", "n"],
            "v_nom" => kv * 1e3 / sqrt(3), "configuration" => "WYE",
            "r_winding" => pr / 100 * (kv * 1e3)^2 / s_rating)
          for (bus, kv, pr) in windings]
    xsc = Dict{String,Any}(k => v / 100 * zb1 for (k, v) in xsc_pct)
    d = Dict{String,Any}("windings" => ws, "x_sc" => xsc, "s_rating" => s_rating)
    g != 0.0 && (d["g_no_load"] = g)
    b != 0.0 && (d["b_no_load"] = b)
    d
end

@testset "n_winding — accessors & star transform" begin
    xf = _nw_xfmr([("b1", 115.0, 0.3), ("b2", 24.9, 0.4), ("b3", 4.16, 0.4)],
                  Dict("1_2" => 8.0, "1_3" => 8.0, "2_3" => 6.0))
    ws = B._nw_windings(xf)
    @test length(ws) == 3
    @test ws[1].bus == "b1" && ws[1].connection == "WYE"
    @test B._nw_turns_ratios(xf)[1] == 1.0
    @test B._nw_turns_ratios(xf)[2] ≈ (24.9/sqrt(3)) / (115.0/sqrt(3))

    # ZB matrix (n=3, ignore winding resistance here): ZB[i,i]=X_{1,i+1},
    # ZB[1,2]=½(X12+X13−X23) (referred to winding 1).
    zb1 = (115e3)^2 / 30e6
    xfX = _nw_xfmr([("b1",115.0,0.0),("b2",24.9,0.0),("b3",4.16,0.0)],
                   Dict("1_2"=>8.0,"1_3"=>8.0,"2_3"=>6.0))
    ZB = B._nw_zb_matrix(xfX)
    @test size(ZB) == (2, 2)
    @test imag(ZB[1,1]) ≈ 8 / 100 * zb1
    @test imag(ZB[2,2]) ≈ 8 / 100 * zb1
    @test imag(ZB[1,2]) ≈ 0.5 * (8 + 8 - 6) / 100 * zb1
    @test ZB[1,2] ≈ ZB[2,1]                                   # reciprocal

    # n = 2 → 1×1 ZB = Z_{1,2}.
    xf2 = _nw_xfmr([("b1", 115.0, 0.0), ("b2", 24.9, 0.0)], Dict("1_2" => 8.0))
    @test size(B._nw_zb_matrix(xf2)) == (1, 1)
    @test imag(B._nw_zb_matrix(xf2)[1,1]) ≈ 8 / 100 * zb1

    @test B._nw_phase_terminals(["a", "b", "c", "n"]) == (["a", "b", "c"], "n")
end

@testset "n_winding — edge cases (ZB exactness, negative entry, dual-secondary)" begin
    # The ZB matrix reconstructs EVERY pairwise short-circuit reactance exactly,
    # for any n (no approximation). Check n = 4 with non-star-consistent data.
    w4 = [("hv",115.0,0.0),("mv",24.9,0.0),("lv",4.16,0.0),("tv",2.4,0.0)]
    xsc4 = Dict("1_2"=>8.0,"1_3"=>8.0,"1_4"=>8.0,"2_3"=>6.0,"2_4"=>6.0,"3_4"=>4.0)
    xf4 = _nw_xfmr(w4, xsc4)
    zb1 = (115e3)^2 / 30e6
    ZB = B._nw_zb_matrix(xf4)
    @test size(ZB) == (3, 3)
    # Reconstruct pairwise from ZB and compare to the inputs (imag parts, ref-1).
    recon(p, q) = p == 1 ? imag(ZB[q-1,q-1]) :
                  q == 1 ? imag(ZB[p-1,p-1]) :
                  -(2*imag(ZB[p-1,q-1]) - imag(ZB[p-1,p-1]) - imag(ZB[q-1,q-1]))
    for (k, v) in xsc4
        i, j = parse.(Int, split(k, "_"))
        @test recon(i, j) ≈ v / 100 * zb1
    end

    # A negative ZB diagonal is physical for n ≥ 3: X23 ≫ X12,X13 ⇒ ZB[1,1] uses
    # Z_{1,2} which stays positive, but the equivalent star leg X1 < 0 shows up as
    # a negative off-diagonal coupling — the Yprim must still build and stay valid.
    xfneg = _nw_xfmr([("hv",115.0,0.0),("mv",24.9,0.0),("lv",4.16,0.0)],
                     Dict("1_2"=>3.0,"1_3"=>3.0,"2_3"=>10.0))
    @test imag(B._nw_zb_matrix(xfneg)[1,2]) < 0             # ½(3+3−10) < 0
    nodes, Y = B.nwinding_yprim(xfneg)                       # still a valid Yprim
    @test maximum(abs.(Y .- transpose(Y))) < 1e-9

    # Dual-secondary (two windings on the same bus): turns ratios independent of
    # the shared bus.
    xfds = _nw_xfmr([("b001",199.0,0.01),("b002",24.0,0.1),("b002",24.0,0.1)],
                    Dict("1_2"=>9.6,"1_3"=>9.6,"2_3"=>19.0))
    N = B._nw_turns_ratios(xfds)
    @test N[1] == 1.0
    @test N[2] ≈ N[3]
end

@testset "n_winding — validation (completeness / spec)" begin
    good = _nw_xfmr([("b1", 115.0, 0.3), ("b2", 24.9, 0.4), ("b3", 4.16, 0.4)],
                    Dict("1_2" => 8.0, "1_3" => 8.0, "2_3" => 6.0))
    net = Dict{String,Any}("transformer" => Dict{String,Any}(
        "n_winding" => Dict{String,Any}("t1" => good)))

    f = Finding[]; completeness_check(net, f); spec_conformance_check(net, f)
    @test isempty([x for x in f if x.severity == ERROR])

    # Missing an x_sc pair → completeness error.
    bad1 = deepcopy(good); delete!(bad1["x_sc"], "2_3")
    net1 = Dict{String,Any}("transformer" => Dict{String,Any}(
        "n_winding" => Dict{String,Any}("t1" => bad1)))
    f1 = Finding[]; completeness_check(net1, f1)
    @test any(x -> x.code == "E.COMP.MISSING_REQUIRED", f1)

    # Missing a required per-winding field → completeness error.
    bad2 = deepcopy(good); delete!(bad2["windings"][2], "v_nom")
    net2 = Dict{String,Any}("transformer" => Dict{String,Any}(
        "n_winding" => Dict{String,Any}("t1" => bad2)))
    f2 = Finding[]; completeness_check(net2, f2)
    @test any(x -> x.code == "E.COMP.MISSING_REQUIRED", f2)

    # DELTA winding is now supported: no not-implemented (or any) spec error. The
    # delta coil is line-to-line (v_nom = kV_LL, three phase terminals, no neutral).
    d3 = deepcopy(good)
    d3["windings"][3]["configuration"]   = "DELTA"
    d3["windings"][3]["terminal_map"] = ["a", "b", "c"]
    d3["windings"][3]["v_nom"]        = 4.16e3            # line-to-line coil voltage
    net3 = Dict{String,Any}("transformer" => Dict{String,Any}(
        "n_winding" => Dict{String,Any}("t1" => d3)))
    f3 = Finding[]; spec_conformance_check(net3, f3)
    @test !any(x -> x.code == "E.SPEC.XFMR_NOT_IMPLEMENTED", f3)
    @test isempty([x for x in f3 if x.severity == ERROR])

    # A DELTA winding with fewer than two phase conductors → arity warning.
    d4 = deepcopy(d3); d4["windings"][3]["terminal_map"] = ["a"]
    net4 = Dict{String,Any}("transformer" => Dict{String,Any}(
        "n_winding" => Dict{String,Any}("t1" => d4)))
    f4 = Finding[]; spec_conformance_check(net4, f4)
    @test any(x -> x.code == "W.SPEC.XFMR_TMAP_ARITY", f4)
end

@testset "n_winding — visible to analysis/validation (#291)" begin
    _b() = Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                            "perfectly_grounded_terminals" => ["n"])
    xf = _nw_xfmr([("hv",115.0,0.3),("mv",24.9,0.4),("lv",4.16,0.4)],
                  Dict("1_2"=>8.0,"1_3"=>8.0,"2_3"=>6.0); s_rating=30e6)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("hv"=>_b(),"mv"=>_b(),"lv"=>_b()),
        "voltage_source" => Dict{String,Any}("s"=>Dict{String,Any}("bus"=>"hv",
            "terminal_map"=>["a","b","c"],"v_magnitude"=>[66395.0,66395.0,66395.0],
            "v_angle"=>[0.0,-2.0944,2.0944])),
        "load" => Dict{String,Any}(
            "lmv"=>Dict{String,Any}("bus"=>"mv","terminal_map"=>["a","b","c","n"],
                "configuration"=>"WYE","p_nom"=>[5e6,5e6,5e6],"q_nom"=>[1e6,1e6,1e6]),
            "llv"=>Dict{String,Any}("bus"=>"lv","terminal_map"=>["a","b","c","n"],
                "configuration"=>"WYE","p_nom"=>[2e6,2e6,2e6],"q_nom"=>[5e5,5e5,5e5])),
        "transformer" => Dict{String,Any}("n_winding"=>Dict{String,Any}("t1"=>xf)))

    # operational: the n_winding gets a utilization entry that counts the load
    # on its downstream (winding 2 & 3) buses — previously skipped entirely.
    rep = analyze(net)
    util = rep.results[:operational]["transformer_utilisation"]
    e = findfirst(x -> x["id"] == "t1", util)
    @test e !== nothing
    @test util[e]["s_load_va"] > 20e6            # ≈ 21.5 MVA downstream
    @test util[e]["downstream_sides"] == ["winding_2", "winding_3"]

    # integrity: a clean n_winding produces no false floating/unused terminals,
    # and a dangling winding-bus reference IS caught.
    f = Finding[]; integrity_check(net, f)
    @test !any(x -> x.code in ("W.INT.FLOATING_LOAD_TERMINAL",
                               "W.INT.UNUSED_BUS_TERMINAL"), f)
    bad = deepcopy(net); bad["transformer"]["n_winding"]["t1"]["windings"][2]["bus"] = "ghost"
    fb = Finding[]; integrity_check(bad, fb)
    @test any(x -> x.code == "E.INT.UNKNOWN_BUS", fb)

    # fix: an islanded n_winding (no path to a source) is pruned by the
    # largest-component pass instead of being left dangling.
    isl = deepcopy(net)
    isl["bus"]["i1"] = _b(); isl["bus"]["i2"] = _b()
    isl["transformer"]["n_winding"]["t2"] =
        _nw_xfmr([("i1",4.16,0.3),("i2",0.4,0.4)], Dict("1_2"=>5.0); s_rating=1e6)
    isl2, _ = fix_case(isl; recipe=FixRecipe(apply_simplify_network=false,
        apply_remove_zero_loads=false, apply_low_impedance_to_switch=false,
        apply_source_bus_bounds=false))
    @test !haskey(isl2["bus"], "i1")                             # islanded bus dropped
    @test !haskey(isl2["transformer"]["n_winding"], "t2")        # dangling xfmr pruned
    @test haskey(isl2["transformer"]["n_winding"], "t1")         # sourced one kept
end

@testset "n_winding — reactance sign / realizability (physics)" begin
    _net(d) = Dict{String,Any}("transformer" =>
        Dict{String,Any}("n_winding" => Dict{String,Any}("t1" => d)))
    codes(net) = (f = Finding[]; B.domain_rules_check(net, f);
                  Set(x.code for x in f))

    # (1) Physically well-formed data → no sign/PSD finding.
    good = _nw_xfmr([("b1",115.0,0.3),("b2",24.9,0.4),("b3",4.16,0.4)],
                    Dict("1_2"=>8.0,"1_3"=>8.0,"2_3"=>6.0))
    c = codes(_net(good))
    @test !("W.DOM.XFMR_X_NONINDUCTIVE" in c)
    @test !("W.DOM.XFMR_X_NOT_PSD" in c)

    # (2) A NEGATIVE star/T branch that is still physical MUST pass. Here
    # X23 ≫ X12,X13 drives the ZB off-diagonal ½(3+3−10) < 0 (a negative
    # equivalent star leg), but imag(ZB)=[[3,−2],[−2,3]] has eigenvalues {1,5}
    # → PSD, so nothing is flagged. This is the whole point of the physics-based
    # discriminator: negative branch ≠ error.
    legit_neg = _nw_xfmr([("b1",115.0,0.0),("b2",24.9,0.0),("b3",4.16,0.0)],
                         Dict("1_2"=>3.0,"1_3"=>3.0,"2_3"=>10.0))
    @test imag(B._nw_zb_matrix(legit_neg)[1,2]) < 0        # negative star branch
    @test minimum(B._nw_xb_eigvals(legit_neg)) > 0         # yet PSD
    c2 = codes(_net(legit_neg))
    @test !("W.DOM.XFMR_X_NONINDUCTIVE" in c2)
    @test !("W.DOM.XFMR_X_NOT_PSD" in c2)

    # (3) All pairwise reactances positive but MUTUALLY INCONSISTENT: X23 = 10 ≫
    # X12 = X13 = 1 violates the realizability triangle X12·X13 ≥ ¼(X12+X13−X23)².
    # imag(ZB)=[[1,−4],[−4,1]] → eigenvalue −3 < 0 → not realizable → PSD flag.
    not_psd = _nw_xfmr([("b1",115.0,0.0),("b2",24.9,0.0),("b3",4.16,0.0)],
                       Dict("1_2"=>1.0,"1_3"=>1.0,"2_3"=>10.0))
    @test all(v -> v > 0, values(not_psd["x_sc"]))         # every pairwise > 0
    c3 = codes(_net(not_psd))
    @test "W.DOM.XFMR_X_NOT_PSD" in c3
    @test !("W.DOM.XFMR_X_NONINDUCTIVE" in c3)             # no negative pairwise

    # (4) A negative MEASURABLE pairwise short-circuit reactance → non-inductive.
    neg_pair = _nw_xfmr([("b1",115.0,0.0),("b2",24.9,0.0),("b3",4.16,0.0)],
                        Dict("1_2"=>-8.0,"1_3"=>8.0,"2_3"=>6.0))
    c4 = codes(_net(neg_pair))
    @test "W.DOM.XFMR_X_NONINDUCTIVE" in c4

    # (5) Two-bus subtype: an individual leg may be negative (valid star/T split)
    # as long as the TOTAL series reactance stays inductive — not flagged...
    split_ok = Dict{String,Any}("transformer" => Dict{String,Any}(
        "single_phase" => Dict{String,Any}("s1" => Dict{String,Any}(
            "x_series_from" => 1.0, "x_series_to" => -0.2))))
    @test !("W.DOM.XFMR_X_NONINDUCTIVE" in codes(split_ok))
    # ...but a negative TOTAL (the measurable short-circuit reactance) is flagged.
    split_bad = Dict{String,Any}("transformer" => Dict{String,Any}(
        "single_phase" => Dict{String,Any}("s1" => Dict{String,Any}(
            "x_series_from" => 0.1, "x_series_to" => -0.5))))
    @test "W.DOM.XFMR_X_NONINDUCTIVE" in codes(split_bad)
end

@testset "n_winding — Yprim symmetry & passivity" begin
    xf = _nw_xfmr([("b1", 115.0, 0.3), ("b2", 24.9, 0.4), ("b3", 4.16, 0.4)],
                  Dict("1_2" => 8.0, "1_3" => 8.0, "2_3" => 6.0);
                  g = 1e-6, b = 5e-6)
    nodes, Y = B.nwinding_yprim(xf)
    @test length(nodes) == 12                      # 3 windings × (abc + n)
    @test maximum(abs.(Y .- transpose(Y))) < 1e-9  # reciprocal
    # Passive: quadratic form of the symmetric part is non-negative.
    V = randn(ComplexF64, length(nodes))
    @test real(V' * ((Y + Y') / 2) * V) > -1e-6
    # A uniform voltage offset draws no current (no shunt-to-ground branch).
    @test maximum(abs.(sum(Y, dims = 2))) < 1e-8

    # The magnetizing shunt sits on WINDING 2 (b2), not winding 1 — OpenDSS
    # places the exciting branch on winding 2 (verified against its Yprim).
    # Difference against a shunt-free copy isolates the branch: it must land
    # entirely on the winding-2 (b2) coil, phase-to-neutral.
    xf0 = _nw_xfmr([("b1", 115.0, 0.3), ("b2", 24.9, 0.4), ("b3", 4.16, 0.4)],
                   Dict("1_2" => 8.0, "1_3" => 8.0, "2_3" => 6.0))
    _, Y0 = B.nwinding_yprim(xf0)
    D = Y .- Y0
    b2 = [i for (i, nd) in enumerate(nodes) if nd[1] == "b2"]   # winding-2 nodes
    others = setdiff(1:length(nodes), b2)
    @test maximum(abs.(D[others, others])) < 1e-12             # nothing off winding 2
    y = 1e-6 + im*5e-6                                          # per-coil admittance
    b2ph = [i for i in b2 if nodes[i][2] in ("a","b","c")]
    b2n  = only(i for i in b2 if nodes[i][2] == "n")
    for i in b2ph
        @test isapprox(D[i, i], y;    atol=1e-12)              # phase diagonal
        @test isapprox(D[i, b2n], -y; atol=1e-12)              # phase→neutral
    end
    @test isapprox(D[b2n, b2n], 3y; atol=1e-12)                # neutral diagonal

    # Delta tertiary (YNynd): the delta coil is line-to-line (3 phase terminals,
    # no neutral, v_nom = kV_LL). Yprim must still build, be reciprocal & passive.
    xfd = _nw_xfmr([("b1", 115.0, 0.3), ("b2", 24.9, 0.4), ("b3", 4.16, 0.4)],
                   Dict("1_2" => 8.0, "1_3" => 8.0, "2_3" => 6.0))
    xfd["windings"][3]["configuration"]   = "DELTA"
    xfd["windings"][3]["terminal_map"] = ["a", "b", "c"]
    xfd["windings"][3]["v_nom"]        = 4.16e3            # line-to-line
    nd, Yd = B.nwinding_yprim(xfd)
    @test length(nd) == 11                                # 4 + 4 + 3
    @test maximum(abs.(Yd .- transpose(Yd))) < 1e-9       # reciprocal
    Vd = randn(ComplexF64, length(nd))
    @test real(Vd' * ((Yd + Yd') / 2) * Vd) > -1e-6       # passive
    @test maximum(abs.(sum(Yd, dims = 2))) < 1e-8         # no shunt-to-ground
end

if _HAS_JUMP_IPOPT
    @testset "n_winding — OPF/PF self-consistency" begin
        xf = _nw_xfmr([("hv", 115.0, 0.3), ("mv", 24.9, 0.4), ("lv", 4.16, 0.4)],
                      Dict("1_2" => 8.0, "1_3" => 8.0, "2_3" => 6.0))
        g(b)  = Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                                 "neutral_terminal" => "n",
                                 "perfectly_grounded_terminals" => ["n"])
        vpn(kv) = kv * 1e3 / sqrt(3)
        net = Dict{String,Any}("name" => "nw3",
            "bus" => Dict{String,Any}("hv" => g("hv"), "mv" => g("mv"), "lv" => g("lv")),
            "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}(
                "bus" => "hv", "terminal_map" => ["a","b","c","n"],
                "v_magnitude" => [vpn(115),vpn(115),vpn(115),0.0],
                "v_angle" => [0.0,-2.0943951,2.0943951,0.0])),
            "load" => Dict{String,Any}(
                "ldmv" => Dict{String,Any}("bus"=>"mv","terminal_map"=>["a","b","c","n"],
                    "configuration"=>"WYE","p_nom"=>[1e6,1e6,1e6],"q_nom"=>[2e5,2e5,2e5],
                    "model"=>"constant_power"),
                "ldlv" => Dict{String,Any}("bus"=>"lv","terminal_map"=>["a","b","c","n"],
                    "configuration"=>"WYE","p_nom"=>[5e5,5e5,5e5],"q_nom"=>[1e5,1e5,1e5],
                    "model"=>"constant_power")),
            "transformer" => Dict{String,Any}("n_winding" =>
                Dict{String,Any}("t1" => xf)))

        registry_ctx = build_opf_model(net; add_objective=false)
        enforce_kcl!(registry_ctx)
        @test isempty(_unregistered_opf_constraint_indices(registry_ctx))
        registry_keys = Set(opf_object_keys(registry_ctx; kind=:constraint))
        @test OpfModelKey(:constraint, :nwind_ampere_turn_real,
                          ("t1", 1)) in registry_keys
        @test OpfModelKey(:constraint, :nwind_ampere_turn_imag,
                          ("t1", 1)) in registry_keys
        @test OpfModelKey(:constraint, :nwind_voltage_drop_real,
                          ("t1", 1, 1)) in registry_keys
        @test OpfModelKey(:constraint, :nwind_voltage_drop_imag,
                          ("t1", 1, 1)) in registry_keys

        res = solve_pf(net; optimizer = Ipopt.Optimizer)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        @test haskey(res["transformer"], "t1")
        @test haskey(res["transformer"]["t1"], "w1")    # per-winding result keying
        # Secondary voltages sit near nominal (loaded, so slightly below).
        mva = abs(res["bus"]["mv"]["a"]["vr"] + im*res["bus"]["mv"]["a"]["vi"])
        lva = abs(res["bus"]["lv"]["a"]["vr"] + im*res["bus"]["lv"]["a"]["vi"])
        @test 0.9 * vpn(24.9) < mva < vpn(24.9)
        @test 0.9 * vpn(4.16) < lva < vpn(4.16)

        # Per-winding current limit `i_max`: the unconstrained winding-2 (MV)
        # coil current sets the scale; a loose cap (2×) is inert. The power
        # flow drops current limits, so a tight cap (0.5×) is inert there too;
        # the OPF cannot meet it with the fixed load.
        i2 = res["transformer"]["t1"]["w2"]["1"]["cm"]
        @test i2 > 0
        loose = deepcopy(net); loose["transformer"]["n_winding"]["t1"]["windings"][2]["i_max"] = 2 * i2
        rl = solve_pf(loose; optimizer = Ipopt.Optimizer)
        @test rl["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        @test isapprox(rl["transformer"]["t1"]["w2"]["1"]["cm"], i2; rtol = 1e-4)  # inert

        tight = deepcopy(net); tight["transformer"]["n_winding"]["t1"]["windings"][2]["i_max"] = 0.5 * i2
        rt = solve_pf(tight; optimizer = Ipopt.Optimizer)
        @test rt["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # Same equations as the loose case, so the same point.
        @test rt["transformer"]["t1"]["w2"]["1"]["cm"] ≈ rl["transformer"]["t1"]["w2"]["1"]["cm"]
        ro = solve_opf(tight; optimizer = Ipopt.Optimizer)
        # Either Ipopt flags infeasibility, or it clamps at the limit — never
        # returns the unconstrained (over-limit) current as a clean solve.
        @test ro["termination_status"] ∉ ("LOCALLY_SOLVED", "OPTIMAL") ||
              ro["transformer"]["t1"]["w2"]["1"]["cm"] <= 0.5 * i2 * (1 + 1e-3)

        # Regression (issue #271): the no-load (magnetizing) shunt branch
        # guarded on an undefined variable `nW` (the local is `n`), so any
        # n_winding transformer with nonzero g_no_load/b_no_load threw
        # UndefVarError at model build. No fixture exercised it. Build the
        # same transformer with a core-loss branch on winding 2 and confirm
        # it (a) solves and (b) adds real loss vs the lossless-core baseline.
        xf_core = _nw_xfmr([("hv", 115.0, 0.3), ("mv", 24.9, 0.4), ("lv", 4.16, 0.4)],
                           Dict("1_2" => 8.0, "1_3" => 8.0, "2_3" => 6.0);
                           g = 2e-4, b = 1e-3)   # SI siemens across the MV coil
        net_core = deepcopy(net)
        net_core["transformer"]["n_winding"]["t1"] = xf_core
        rc = solve_pf(net_core; optimizer = Ipopt.Optimizer)
        @test rc["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        @test haskey(rc["transformer"]["t1"], "w1")
        # Core conductance g>0 dissipates real power → transformer real loss
        # strictly exceeds the g=b=0 baseline (the device-loss identity sums
        # the magnetizing-branch injection).
        p_base = res["transformer"]["t1"]["loss"]["p_loss"]
        p_core = rc["transformer"]["t1"]["loss"]["p_loss"]
        @test p_core > p_base + 1.0
    end

end

# Coupling validation: `x_sc` key set and `delta_roll`, shared by the Ybus
# builders and the OPF / power-flow build (`_check_nw_couplings`).

# 11 kV / 240 V / 240 V, 100 kVA single-phase unit, X12 = X13 = 6 % and
# X23 = 4 % on winding 1's base, no resistance, both secondaries loaded.
const _NWC_ZBASE = 11000.0^2 / 100e3
# Ipopt's default tolerance is 1e-8; the largest error measured, in SI and per
# unit, is 1.1e-9 relative. The margin allows for other platforms.
const _NWC_SOLVE_RTOL = 1e-6
# A voltage error is divided by the 2 % leakage before it reaches a power.
const _NWC_POWER_RTOL = 1e-4
const _NWC_LOADS = (40e3 + 10e3im, 20e3 + 5e3im)
function _nwc_net()
    bus() = Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])
    w(b, v) = Dict{String,Any}("bus" => b, "terminal_map" => ["a", "n"],
        "configuration" => "WYE", "v_nom" => v, "r_winding" => 0.0)
    ld(b, s) = Dict{String,Any}("bus" => b, "terminal_map" => ["a", "n"],
        "configuration" => "SINGLE_PHASE", "p_nom" => [real(s)], "q_nom" => [imag(s)])
    Dict{String,Any}(
        "bus" => Dict{String,Any}(b => bus() for b in ("b1", "b2", "b3")),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b1",
            "terminal_map" => ["a"], "v_magnitude" => [11000.0], "v_angle" => [0.0], "cost" => [1.0])),
        "load" => Dict{String,Any}("l2" => ld("b2", _NWC_LOADS[1]), "l3" => ld("b3", _NWC_LOADS[2])),
        "transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}("t1" => Dict{String,Any}(
            "s_rating" => 100e3,
            "windings" => Any[w("b1", 11000.0), w("b2", 240.0), w("b3", 240.0)],
            "x_sc" => Dict{String,Any}("1_2" => 0.06 * _NWC_ZBASE, "1_3" => 0.06 * _NWC_ZBASE,
                                       "2_3" => 0.04 * _NWC_ZBASE)))))
end

# 11 kV delta / 400 V wye, 4 %, lightly loaded: the winding whose rotation is checked.
function _nwc_delta_net(roll)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "hv" => Dict{String,Any}("terminal_names" => ["a", "b", "c"]),
            "lv" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "hv",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(11000 / sqrt(3), 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => ones(3))),
        "load" => Dict{String,Any}("l" => Dict{String,Any}("bus" => "lv",
            "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "p_nom" => fill(1000.0, 3), "q_nom" => zeros(3))),
        "transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}("t1" => Dict{String,Any}(
            "s_rating" => 100e3, "x_sc" => Dict{String,Any}("1_2" => 0.04 * 3 * _NWC_ZBASE),
            "windings" => Any[
                Dict{String,Any}("bus" => "hv", "terminal_map" => ["a", "b", "c"],
                    "configuration" => "DELTA", "v_nom" => 11000.0),
                Dict{String,Any}("bus" => "lv", "terminal_map" => ["a", "b", "c", "n"],
                    "configuration" => "WYE", "v_nom" => 400 / sqrt(3))]))))
    roll === missing || (_nwc_unit(net)["windings"][1]["delta_roll"] = roll)
    net
end
_nwc_unit(net) = net["transformer"]["n_winding"]["t1"]
_nwc_set_xsc!(net, x) = (_nwc_unit(net)["x_sc"] = x; net)
_nwc_edit(f) = (net = _nwc_net(); f(_nwc_unit(net)["x_sc"]); net)

# label => (network, text the error must contain besides the transformer id).
_nwc_refused() = [
    "missing pair" => (_nwc_edit(x -> delete!(x, "2_3")), "\"2_3\""),
    "reversed key" => (_nwc_edit(x -> (x["2_1"] = pop!(x, "1_2"))), "\"2_1\""),
    "other separator" => (_nwc_edit(x -> (x["1-2"] = pop!(x, "1_2"))), "\"1-2\""),
    "reversed key beside the pair" => (_nwc_edit(x -> (x["2_1"] = x["1_2"])), "\"2_1\""),
    "pair of an absent winding" => (_nwc_edit(x -> (x["1_4"] = 1.0)), "\"1_4\""),
    "empty x_sc" => (_nwc_edit(empty!), "\"1_2\", \"1_3\", \"2_3\""),
    "absent x_sc" => ((net = _nwc_net(); delete!(_nwc_unit(net), "x_sc"); net), "x_sc"),
    "null x_sc" => (_nwc_set_xsc!(_nwc_net(), nothing), "x_sc"),
    "null reactance" => (_nwc_edit(x -> (x["2_3"] = nothing)), "\"2_3\""),
    "non-finite reactance" => (_nwc_edit(x -> (x["2_3"] = NaN)), "\"2_3\""),
    ("delta_roll $(repr(r))" => (_nwc_delta_net(r), "delta_roll") for r in (0, 2, -2, true, 1.5, "1"))...,
    # Normalization places the no-load shunt on the delta coils, so it reads the
    # rotation too; the check must come first.
    "delta_roll 1.5 with a no-load shunt" => ((net = _nwc_delta_net(1.5);
        _nwc_unit(net)["no_load_shunt"] = Dict{String,Any}("winding" => 1, "g" => 1e-6, "b" => 0.0);
        net), "delta_roll"),
]
_nwc_accepted() = [
    "complete" => _nwc_net(),
    "explicit zero pair" => _nwc_edit(x -> (x["2_3"] = 0.0)),
    "all pairs explicitly zero" => _nwc_edit(x -> map!(zero, values(x))),
    ("delta_roll $r" => _nwc_delta_net(r) for r in (missing, 1, -1))...,
    # A two-terminal winding is one coil, so its rotation is not read.
    "unused delta_roll" => (net = _nwc_net(); _nwc_unit(net)["windings"][2]["delta_roll"] = 0; net),
]
# The message of the ArgumentError `f` throws; `nothing` if it returns.
function _nwc_refusal(f)
    try f(); nothing catch e; e isa ArgumentError ? e.msg : rethrow() end
end

@testset "n_winding — unstated couplings are refused by the Ybus builders" begin
    for (label, (net, text)) in _nwc_refused()
        @testset "$label" begin
            # Also after a JSON round trip; NaN has no JSON form.
            nets = label == "non-finite reactance" ? (net,) :
                (net, B.JSON3.read(B.JSON3.write(net), Dict{String,Any}))
            for n in nets, build in (ybus_augmented, ybus_passive)
                msg = _nwc_refusal(() -> build(n))
                @test msg !== nothing && occursin("'t1'", msg) && occursin(text, msg)
            end
            @test_throws ArgumentError B.nwinding_yprim(_nwc_unit(net); shunt_only=true)
        end
    end
    for (label, net) in _nwc_accepted()
        @testset "$label" begin
            @test ybus_augmented(net) isa Any
        end
    end
end

@testset "n_winding — an incomplete x_sc is a finding in analyze, not an error" begin
    for (label, (net, _)) in _nwc_refused()
        label in ("missing pair", "reversed key", "other separator", "empty x_sc", "absent x_sc") || continue
        @testset "$label" begin
            found = analyze(net).findings
            @test any(f -> f.code == "E.COMP.MISSING_REQUIRED" && f.component_id == "t1", found)
        end
    end
end

if _HAS_JUMP_IPOPT
    @testset "n_winding — unstated couplings are refused by the solves" begin
        for (label, (net, text)) in _nwc_refused()
            @testset "$label" begin
                before = deepcopy(net)
                for per_unit in (false, true), solve in (solve_opf, solve_pf)
                    msg = _nwc_refusal(() -> solve(net; per_unit))
                    @test msg !== nothing && occursin("'t1'", msg) && occursin(text, msg)
                end
                @test isequal(net, before)
            end
        end
        for (label, net) in _nwc_accepted()
            @testset "$label" begin
                @test build_opf_model(net) isa Any
            end
        end
    end

    @testset "n_winding — complete couplings against the star circuit and the Ybus" begin
        # Oracle: the textbook three-winding star, solved here by fixed-point
        # iteration. X1 = (X12+X13−X23)/2 = 4 %, X2 = X3 = 2 %; volts and ohms
        # on winding 1. With X23 = 0 the arms are 6 %, 0, 0, so the two
        # secondaries share one voltage, which is what an explicit zero states.
        N = 240.0 / 11000.0
        star(x1, x2, x3) = let v2 = 11000.0 + 0im, v3 = 11000.0 + 0im
            for _ in 1:200
                i2, i3 = conj(_NWC_LOADS[1] / v2), conj(_NWC_LOADS[2] / v3)
                node = 11000.0 - im * x1 * _NWC_ZBASE * (i2 + i3)
                v2, v3 = node - im * x2 * _NWC_ZBASE * i2, node - im * x3 * _NWC_ZBASE * i3
            end
            (v2 * N, v3 * N)
        end
        for (x23, arms) in ((0.04, (0.04, 0.02, 0.02)), (0.0, (0.06, 0.0, 0.0)))
            net = _nwc_edit(x -> (x["2_3"] = x23 * _NWC_ZBASE))
            v2, v3 = star(arms...)
            for per_unit in (false, true), solve in (solve_opf, solve_pf)
                res = solve(net; per_unit)
                @test res["termination_status"] in SOLVED_STATUSES
                volt(b) = res["bus"][b]["a"]["vr"] + im * res["bus"][b]["a"]["vi"]
                @test volt("b2") ≈ v2 rtol=_NWC_SOLVE_RTOL
                @test volt("b3") ≈ v3 rtol=_NWC_SOLVE_RTOL
                iszero(x23) && continue
                # The solved voltages satisfy I = Y V of the passive Ybus.
                r = ybus_passive(net)
                V = zeros(ComplexF64, length(r.nodes))
                for b in ("b1", "b2", "b3"); V[r.index[(b, "a")]] = volt(b); end
                inj = r.Y * V
                for (b, s) in zip(("b2", "b3"), _NWC_LOADS)
                    i = r.index[(b, "a")]
                    @test V[i] * conj(inj[i]) ≈ -s rtol=_NWC_POWER_RTOL
                end
            end
        end
    end
end

# The solve and the Ybus builders read the terminal labels of a winding map
# longer than two alike (issue #899).
# Rounding: both sides assemble the same matrix entries.
const _NWL_YBUS_RTOL = 1e-12
function _nwl_net()
    bus() = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                             "perfectly_grounded_terminals" => ["n"])
    Dict{String,Any}("bus" => Dict{String,Any}("b$k" => bus() for k in 1:3),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b1",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(115e3 / sqrt(3), 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => ones(3))),
        "transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}("t" => _nw_xfmr(
            [("b1", 115.0, 0.3), ("b2", 24.9, 0.4), ("b3", 4.16, 0.4)],
            Dict("1_2" => 8.0, "1_3" => 8.0, "2_3" => 6.0)))))
end

@testset "n_winding — winding terminal labels" begin
    relabel(maps...) = let net = _nwl_net()
        for (k, tm) in enumerate(maps)
            w = net["transformer"]["n_winding"]["t"]["windings"][k]
            w["terminal_map"] = tm
            net["bus"]["b$k"]["terminal_names"] = tm
            net["bus"]["b$k"]["perfectly_grounded_terminals"] = tm[4:end]
        end
        net
    end
    named(neutral) = ["a", "b", "c", neutral]
    accepted = ("n" => fill(named("n"), 3), "n_ref" => fill(named("n_ref"), 3),
                "mixed" => [named("n_ref"), named("n"), named("N")])
    refused = ("no role" => named("x"), "earth wire" => named("pe"), "numbered node" => named("5"),
               "two neutrals" => ["a", "b", "c", "n", "n_ref"])

    ref_nodes, reference = B.nwinding_yprim(relabel(fill(named("n"), 3)...)["transformer"]["n_winding"]["t"])
    phase_rows = findall(node -> node[2] in ("a", "b", "c"), ref_nodes)
    for (label, maps) in accepted
        net = relabel(maps...)
        # The neutral's name does not enter the admittance.
        @test B.nwinding_yprim(net["transformer"]["n_winding"]["t"])[2] == reference
        # The unit is the only branch and its neutrals are at 0 V, so the system
        # matrix is the phase block of the primitive.
        r = ybus_passive(net)
        @test sort(r.nodes) == sort(ref_nodes[phase_rows])
        order = [r.index[node] for node in ref_nodes[phase_rows]]
        @test Matrix(r.Y)[order, order] ≈ reference[phase_rows, phase_rows] rtol=_NWL_YBUS_RTOL
        coverage = B._winding_limit_coverage(net, Finding[])
        @test only(coverage["transformers"])["reason"] === nothing
    end
    for (label, tm) in refused
        net = relabel(named("n_ref"), tm, named("n_ref"))
        @test_throws "phase labels a/b/c and one neutral" B.nwinding_yprim(net["transformer"]["n_winding"]["t"])
        @test_throws "phase labels a/b/c and one neutral" ybus_passive(net)
        @test only(B._winding_limit_coverage(net, Finding[])["transformers"])["reason"] ==
            "unsupported_native_terminal_labels"
    end
    on_delta = relabel(named("n_ref"), named("n_ref"), named("n_ref"))
    on_delta["transformer"]["n_winding"]["t"]["windings"][3]["configuration"] = "DELTA"
    @test_throws ArgumentError ybus_passive(on_delta)

    # Two terminals are one coil with any labels, also on a DELTA winding, and
    # the cap coverage reads them as the builders do.
    for tm in (["a", "n_ref"], ["n_ref", "a"], ["a", "b"], ["a", "5"]), cfg in ("WYE", "DELTA")
        net = relabel(["a", "n"], tm, ["a", "n"])
        for b in ("b1", "b2", "b3"); net["bus"][b]["perfectly_grounded_terminals"] = net["bus"][b]["terminal_names"][2:2]; end
        net["transformer"]["n_winding"]["t"]["windings"][2]["configuration"] = cfg
        @test size(B.nwinding_yprim(net["transformer"]["n_winding"]["t"])[2]) == (6, 6)
        coverage = only(B._winding_limit_coverage(net, Finding[])["transformers"])
        @test coverage["reason"] === nothing && coverage["coverage"] == "absent"
    end

    # The label grounds nothing: `analyze` reports an `n_ref` its bus leaves floating.
    for grounded in (true, false)
        net = relabel(fill(named("n_ref"), 3)...)
        grounded || delete!(net["bus"]["b2"], "perfectly_grounded_terminals")
        net["load"] = Dict{String,Any}("l" => Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["a", "n_ref"], "configuration" => "SINGLE_PHASE",
            "p_nom" => [1e5], "q_nom" => [0.0]))
        codes = Set(f.code for f in analyze(net).findings)
        for code in ("E.INT.NO_VOLTAGE_REFERENCE", "W.PROV.IMPLICIT_GROUNDING")
            @test (code in codes) == !grounded
        end
    end

    # A core shunt sits across the coils whose neutral the map names, also on a
    # bus that carries both neutrals.
    for neutral in ("n", "n_ref")
        net = relabel(named("n"), named(neutral), named("n"))
        net["bus"]["b2"]["terminal_names"] = ["a", "b", "c", "n", "n_ref"]
        net["bus"]["b2"]["neutral_terminal"] = "n"
        net["transformer"]["n_winding"]["t"]["no_load_shunt"] =
            Dict{String,Any}("winding" => 2, "g" => 0.001, "b" => 0.0)
        B._materialize_transformer_core_shunts!(net)
        shunt = only(values(net["shunt"]))
        @test shunt["terminal_map"] == named(neutral)
        @test B._shunt_yprim(shunt)[2] ≈ 0.001 .* [1 0 0 -1; 0 1 0 -1; 0 0 1 -1; -1 -1 -1 3]
    end

    if _HAS_JUMP_IPOPT
        for (label, maps) in accepted
            # Closed form: with no load and no core shunt no current flows, so
            # each winding sits at the source voltage times its turns ratio.
            res = solve_pf(relabel(maps...))
            @test res["termination_status"] in SOLVED_STATUSES
            for (b, kv) in (("b2", 24.9), ("b3", 4.16)), (t, angle) in (("a", 0.0), ("b", -2pi / 3), ("c", 2pi / 3))
                v = res["bus"][b][t]
                @test v["vr"] + im * v["vi"] ≈ cis(angle) * kv * 1e3 / sqrt(3) rtol=_NWC_SOLVE_RTOL
            end
        end
        for (label, tm) in refused
            @test_throws "phase labels a/b/c and one neutral" build_opf_model(
                relabel(named("n_ref"), tm, named("n_ref")))
        end
        @test_throws ArgumentError build_opf_model(on_delta)
    end
end

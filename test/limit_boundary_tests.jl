# Operating limits on both sides of their bound (issue #551).
#
# A limit that a test only shows to be satisfied can be encoded wrongly and
# still pass: the case may never reach it. Each test set here takes a
# determined operating point, with every decision pinned (fixed loads, fixed
# dispatch), and recomputes the limited quantity q from the primal solution by
# a route independent of the constraint expression. It then re-solves with the
# limit set
#
#   inside:  1 % on the permissive side of q   -> must solve, quantity unchanged
#   on:      exactly at q                       -> must solve, margin zero
#   outside: 1 % on the restrictive side of q   -> must be reported infeasible
#
# The outside limit must be rejected: the solver must report the problem
# infeasible. Any other status that is not solved (an iteration limit, a
# numerical error, an invalid model) is inconclusive, says nothing about the
# limit, and fails the test. Each test set states, from the fixture alone, why
# no operating point satisfies the outside limit; the solver's status is
# checked against that reason, not treated as the proof. The 1 % offset is far
# larger than the solver tolerance and the reconstruction error.
#
# Where the limit had no binding test, a test set below also drives a free
# decision onto it and recomputes the quantity there.
#
# Every solve uses SOLVER_TIGHT. With all decisions pinned the problem is
# square, and Ipopt then stops as soon as the unscaled constraint violation is
# below `constr_viol_tol` (default 1e-4, absolute): in per unit at a 1 MVA base
# that accepts about 100 W missing from a load, enough to satisfy a limit 1 %
# too tight and report the case solved (issue #561). These tests are about the
# encoding of the limits, so they remove that tolerance as a confound.

const BOUNDARY_OFFSET = 0.01   # relative offset of the inside and outside limits
# Relative agreement of a recomputed quantity with its value at the same
# operating point, or with a bound it sits on: set by the solver tolerance on
# a satisfied constraint, far below BOUNDARY_OFFSET.
const BOUNDARY_RTOL = 1e-5
# The statuses that reject a problem. Anything else that is not solved is
# inconclusive.
const REJECTED_STATUSES = ("LOCALLY_INFEASIBLE", "INFEASIBLE")

"""
    check_limit_boundary(build, measure; upper=true)

Run the inside, on and outside solves for a limit. `build(limit)` returns the
network with the limit set to `limit`, or without it for `nothing`. `measure`
recomputes the limited quantity from a result. `upper` is false for a lower
bound. Returns the quantity at the operating point and the outside result.
"""
function check_limit_boundary(build::Function, measure::Function; upper::Bool=true)
    free = _solve(build(nothing))
    @test free["termination_status"] in SOLVED_STATUSES
    q = measure(free)
    @test q > 0
    permissive = upper ? 1 + BOUNDARY_OFFSET : 1 - BOUNDARY_OFFSET
    restrictive = upper ? 1 - BOUNDARY_OFFSET : 1 + BOUNDARY_OFFSET

    inside = _solve(build(q * permissive))
    @test inside["termination_status"] in SOLVED_STATUSES
    @test isapprox(measure(inside), q; rtol=BOUNDARY_RTOL)        # the point does not move

    on = _solve(build(q))
    @test on["termination_status"] in SOLVED_STATUSES
    @test isapprox(measure(on), q; rtol=BOUNDARY_RTOL)            # margin zero

    outside = _solve(build(q * restrictive))
    status = outside["termination_status"]
    status in REJECTED_STATUSES ||
        @warn "outside limit not rejected" status inconclusive = !(status in SOLVED_STATUSES)
    @test status in REJECTED_STATUSES
    return q, outside
end

_solve(net) = solve_opf(net; solver_options=SOLVER_TIGHT)
_complex(res, bus, t) = complex(res["bus"][bus][t]["vr"], res["bus"][bus][t]["vi"])

@testset "Operating limits on both sides of their bound" begin
    if !_HAS_JUMP_IPOPT
        @test_skip "JuMP/Ipopt not in load path"
    else

    # ── Switch apparent power (s_max), ground-referenced per conductor ─────────
    # A switch feeds a fixed 5 kW + 1 kvar load. |S| = |V_from · conj(I_switch)|,
    # recomputed from the bus voltage and the reported switch current.
    # Why the outside limit is infeasible: the switch is ideal and the load
    # draws constant power, so the power through the switch is the load's,
    # |S| = √(5000² + 1000²) VA, at every operating point.
    @testset "switch s_max: inside, on, outside" begin
        build(limit) = begin
            sw = Dict{String,Any}("bus_from" => "src", "bus_to" => "b",
                                  "terminal_map_from" => ["1"], "terminal_map_to" => ["1"])
            limit === nothing || (sw["s_max"] = [limit])
            parse_bmopf("""
            {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
                    "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
             "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[230.0],"v_angle":[0.0]}},
             "load":{"ld":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                           "p_nom":[5000.0],"q_nom":[1000.0]}}}
            """; from_string=true) |> net -> (net["switch"] = Dict{String,Any}("s1" => sw); net)
        end
        measure(res) = abs(_complex(res, "src", "1") *
                           conj(complex(res["switch"]["s1"]["1"]["cr"], res["switch"]["s1"]["1"]["ci"])))
        q, _ = check_limit_boundary(build, measure)
        @test isapprox(q, hypot(5000.0, 1000.0); rtol=BOUNDARY_RTOL)  # the load, through an ideal switch
    end

    # ── Line current (i_max), total current at each end ────────────────────────
    # Replaces the skipped scaffold L-A5. A fixed load through a resistive line;
    # |I| recomputed from the terminal voltages and the series impedance.
    # Why the outside limit is infeasible: the source supplies the load plus
    # the line loss, V_s I* = S + R|I|², so x = |I|² solves
    # V_s² x = (P + R x)² + Q², a quadratic with two roots. Every operating
    # point carries one of the two currents; the free solve reaches the smaller
    # (checked against the closed form), so no operating point carries less.
    @testset "line i_max: inside, on, outside" begin
        R = 0.05
        build(limit) = begin
            net = parse_bmopf("""
            {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
                    "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
             "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[230.0],"v_angle":[0.0]}},
             "linecode":{"lc":{"R_series_1_1":$(R)}},
             "line":{"l":{"bus_from":"src","bus_to":"b","terminal_map_from":["1"],
                          "terminal_map_to":["1"],"linecode":"lc","length":1.0}},
             "load":{"ld":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                           "p_nom":[8000.0],"q_nom":[2000.0]}}}
            """; from_string=true)
            limit === nothing || (net["line"]["l"]["i_max"] = [limit])
            net
        end
        measure(res) = abs((_complex(res, "src", "1") - _complex(res, "b", "1")) / R)
        q, _ = check_limit_boundary(build, measure)
        P, Q, Vs = 8000.0, 2000.0, 230.0
        b = 2 * P * R - Vs^2
        x_small = (-b - sqrt(b^2 - 4 * R^2 * (P^2 + Q^2))) / (2 * R^2)
        @test isapprox(q, sqrt(x_small); rtol=BOUNDARY_RTOL)
    end

    # ── Positive-sequence voltage lower bound (vpos_min) ───────────────────────
    # A balanced three-phase load at the end of a resistive line; V₁ at the load
    # bus recomputed with an explicit Fortescue expansion.
    # Why the outside limit is infeasible: the case is balanced and each phase
    # returns through the earthed neutrals, so each phase voltage is real and
    # solves V² − V_s V + R P = 0. V₁ equals the phase voltage, and the free
    # solve reaches the higher root (checked against the closed form), so no
    # operating point has a higher V₁.
    fortescue_v1(res, bus) = begin
        a = cis(2π / 3)
        abs(_complex(res, bus, "1") + a * _complex(res, bus, "2") + a^2 * _complex(res, bus, "3")) / 3
    end
    three_phase(; extra_bus="", load_p=30e3, gen="") = """
        {"bus":{"src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
                "b":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]$(extra_bus)}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
             "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0943951023931953,2.0943951023931953]}},
         "linecode":{"lc":{"R_series_1_1":0.1,"R_series_2_2":0.1,"R_series_3_3":0.1}},
         "line":{"l":{"bus_from":"src","bus_to":"b","terminal_map_from":["1","2","3"],
                      "terminal_map_to":["1","2","3"],"linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"b","terminal_map":["1","2","3","n"],"configuration":"WYE",
                       "p_nom":[$(load_p),$(load_p),$(load_p)],"q_nom":[0.0,0.0,0.0]}}$(gen)}
        """
    @testset "positive-sequence vpos_min: inside, on, outside" begin
        build(limit) = parse_bmopf(three_phase(extra_bus = limit === nothing ? "" :
                                                ",\"vpos_min\":$(limit)"); from_string=true)
        q, _ = check_limit_boundary(build, res -> fortescue_v1(res, "b"); upper=false)
        @test isapprox(q, (230.0 + sqrt(230.0^2 - 4 * 0.1 * 30e3)) / 2; rtol=BOUNDARY_RTOL)
    end
    @testset "positive-sequence vpos_min binds a costly generator" begin
        # The source alone leaves V₁ below 220 V at the load bus; a local
        # generator with a positive cost supplies exactly enough to lift V₁ to
        # the bound, and no more.
        vpos_min = 220.0
        free = parse_bmopf(three_phase(); from_string=true)
        r0 = _solve(free)
        @test fortescue_v1(r0, "b") < vpos_min - 1.0                # the bound is not met without support
        gen = """,
         "generator":{"g":{"bus":"b","terminal_map":["1","2","3","n"],"configuration":"WYE",
             "p_min":[0.0,0.0,0.0],"p_max":[40e3,40e3,40e3],"q_min":[0.0,0.0,0.0],"q_max":[0.0,0.0,0.0],
             "cost":[1.0,1.0,1.0]}}"""
        net = parse_bmopf(three_phase(extra_bus=",\"vpos_min\":$(vpos_min)", gen=gen); from_string=true)
        res = _solve(net)
        @test res["termination_status"] in SOLVED_STATUSES
        @test isapprox(fortescue_v1(res, "b"), vpos_min; rtol=BOUNDARY_RTOL)
        @test sum(res["generator"]["g"][ph]["pg"] for ph in ("1", "2", "3")) > 0
    end

    # ── IBR apparent power (s_max), per phase ──────────────────────────────────
    # The IBR is pinned (p_min = p_max, q_min = q_max). |S| = |V · conj(I)|
    # recomputed from the bus voltage and the reported IBR current.
    # Why the outside limit is infeasible: the pinned setpoint fixes the power
    # at the IBR's terminals, |S| = √(2400² + 900²) VA, at every operating
    # point.
    ibr_net(; s_max="", p="2400.0", q="900.0", cost="0.0", pmin=p) = """
        {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
                "b1":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[230.0],"v_angle":[0.0],"cost":[1.0]}},
         "linecode":{"lc":{"R_series_1_1":0.01}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1","terminal_map_from":["1"],
                       "terminal_map_to":["1"],"linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                       "p_nom":[1000.0],"q_nom":[0.0]}},
         "ibr":{"pv":{"bus":"b1","terminal_map":["1","n"],"topology":"SINGLE_PHASE",
                      "prime_mover":"PV","p_min":[$(pmin)],"p_max":[$(p)],
                      "q_min":[$(q)],"q_max":[$(q)],"cost":[$(cost)]$(s_max)}}}
        """
    ibr_s(res) = abs(_complex(res, "b1", "1") *
                     conj(complex(res["ibr"]["pv"]["1"]["cri"], res["ibr"]["pv"]["1"]["cii"])))
    @testset "IBR s_max: inside, on, outside" begin
        build(limit) = parse_bmopf(ibr_net(s_max = limit === nothing ? "" : ",\"s_max\":[$(limit)]");
                                   from_string=true)
        q, _ = check_limit_boundary(build, ibr_s)
        @test isapprox(q, hypot(2400.0, 900.0); rtol=BOUNDARY_RTOL)   # the pinned setpoint
    end
    @testset "IBR s_max binds a rewarded unit (replaces scaffold L-A8)" begin
        # Paid to generate, with a fixed 900 var: active power rises until the
        # apparent-power circle binds at P = √(3000² − 900²).
        s_max = 3000.0
        net = parse_bmopf(ibr_net(s_max=",\"s_max\":[$(s_max)]", p="5000.0", pmin="0.0", cost="-1.0");
                          from_string=true)
        res = _solve(net)
        @test res["termination_status"] in SOLVED_STATUSES
        @test isapprox(ibr_s(res), s_max; rtol=BOUNDARY_RTOL)
        @test isapprox(res["ibr"]["pv"]["1"]["pg"], sqrt(s_max^2 - 900.0^2); rtol=BOUNDARY_RTOL)
    end

    # ── Generator apparent power (s_max), per phase ────────────────────────────
    # The generator's own encoding (ext/BMOPFOpfExt/generator.jl), not the IBR's.
    # Pinned like the IBR above; |S| recomputed from the bus voltage and the
    # reported generator current.
    # Why the outside limit is infeasible: the pinned setpoint fixes the power
    # at the generator's terminals, |S| = √(2400² + 900²) VA.
    gen_net(; s_max="", p="2400.0", q="900.0", cost="0.0", pmin=p) = """
        {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
                "b1":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[230.0],"v_angle":[0.0],"cost":[1.0]}},
         "linecode":{"lc":{"R_series_1_1":0.01}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1","terminal_map_from":["1"],
                       "terminal_map_to":["1"],"linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                       "p_nom":[1000.0],"q_nom":[0.0]}},
         "generator":{"g":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                      "p_min":[$(pmin)],"p_max":[$(p)],"q_min":[$(q)],"q_max":[$(q)],
                      "cost":[$(cost)]$(s_max)}}}
        """
    gen_s(res) = abs(_complex(res, "b1", "1") *
                     conj(complex(res["generator"]["g"]["1"]["crg"], res["generator"]["g"]["1"]["cig"])))
    @testset "generator s_max: inside, on, outside" begin
        build(limit) = parse_bmopf(gen_net(s_max = limit === nothing ? "" : ",\"s_max\":[$(limit)]");
                                   from_string=true)
        q, _ = check_limit_boundary(build, gen_s)
        @test isapprox(q, hypot(2400.0, 900.0); rtol=BOUNDARY_RTOL)   # the pinned setpoint
    end
    @testset "generator s_max binds a rewarded unit" begin
        s_max = 3000.0
        net = parse_bmopf(gen_net(s_max=",\"s_max\":[$(s_max)]", p="5000.0", pmin="0.0", cost="-1.0");
                          from_string=true)
        res = _solve(net)
        @test res["termination_status"] in SOLVED_STATUSES
        @test isapprox(gen_s(res), s_max; rtol=BOUNDARY_RTOL)
        @test isapprox(res["generator"]["g"]["1"]["pg"], sqrt(s_max^2 - 900.0^2); rtol=BOUNDARY_RTOL)
    end

    # ── n-winding per-winding apparent power (s_max) ───────────────────────────
    # A three-winding all-wye unit, 115/24.9/4.16 kV, with fixed loads on its
    # two secondaries. The rating of winding 2 is its total three-phase VA, so
    # each leg is capped at s_max/3. The quantity is 3·max over legs of
    # |U_coil · conj(I_coil)|, the coil voltage recomputed from the bus voltages.
    # The load on winding 2 is unbalanced, 1.5 MW on one leg and 0.5 MW on the
    # others, so one coil exceeds its share while the winding's total VA stays
    # far below the limit: a cap on the total would let the outside case solve.
    # Why the outside limit is infeasible: the mv bus holds only winding 2 and
    # its constant-power load, with the neutral earthed, so each coil carries
    # its leg's load, |U·I*| = |S_leg|, at every operating point.
    @testset "n-winding s_max: inside, on, outside" begin
        s_rating = 30e6
        zb(kv) = (kv * 1e3)^2 / s_rating
        vpn(kv) = kv * 1e3 / sqrt(3)
        winding(bus, kv, pr) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "b", "c", "n"],
            "v_nom" => vpn(kv), "configuration" => "WYE", "r_winding" => pr / 100 * zb(kv))
        grounded() = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
            "neutral_terminal" => "n", "perfectly_grounded_terminals" => ["n"])
        load(bus, p, q) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "b", "c", "n"],
            "configuration" => "WYE", "model" => "constant_power", "p_nom" => p, "q_nom" => q)
        build(limit) = begin
            windings = [winding("hv", 115.0, 0.3), winding("mv", 24.9, 0.4), winding("lv", 4.16, 0.4)]
            limit === nothing || (windings[2]["s_max"] = limit)
            Dict{String,Any}(
                "bus" => Dict{String,Any}("hv" => grounded(), "mv" => grounded(), "lv" => grounded()),
                "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}(
                    "bus" => "hv", "terminal_map" => ["a", "b", "c", "n"],
                    "v_magnitude" => [vpn(115), vpn(115), vpn(115), 0.0],
                    "v_angle" => [0.0, -2π / 3, 2π / 3, 0.0])),
                "load" => Dict{String,Any}("ldmv" => load("mv", [1.5e6, 0.5e6, 0.5e6], [3.0e5, 1.0e5, 1.0e5]),
                                           "ldlv" => load("lv", [5.0e5, 5.0e5, 5.0e5], [1.0e5, 1.0e5, 1.0e5])),
                "transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}(
                    "t1" => Dict{String,Any}("windings" => windings, "s_rating" => s_rating,
                        "x_sc" => Dict{String,Any}("1_2" => 0.08 * zb(115.0), "1_3" => 0.08 * zb(115.0),
                                                   "2_3" => 0.06 * zb(115.0))))))
        end
        function legs(res)
            coil = res["transformer"]["t1"]["w2"]
            return [abs((_complex(res, "mv", t) - _complex(res, "mv", "n")) *
                        conj(complex(coil[string(k)]["cr"], coil[string(k)]["ci"])))
                    for (k, t) in enumerate(("a", "b", "c"))]
        end
        measure(res) = 3 * maximum(legs(res))
        q, _ = check_limit_boundary(build, measure)
        @test isapprox(q, 3 * hypot(1.5e6, 3.0e5); rtol=BOUNDARY_RTOL)   # the heaviest leg's load
        # The fixture discriminates: the winding's total VA is below the
        # outside limit, so only a per-coil cap rejects it.
        @test sum(legs(_solve(build(nothing)))) < q * (1 - BOUNDARY_OFFSET)
    end

    end
end

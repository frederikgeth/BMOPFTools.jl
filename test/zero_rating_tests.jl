# A zero `s_max` or `i_max` on a generator or IBR is a valid "off" rating
# (#751): a point circle, which the OPF builds as component equalities
# (`_soc_norm!`), so the coil's power or current is pinned to zero. Validation
# reports it as W.DOM.ZERO_LIMIT and keeps the E.DOM.*_NONPOSITIVE errors for
# negative entries, which leave no operating point.
#
# Expected values are set by the circle itself: a radius of zero admits only
# |S| = 0 or |I| = 0, and |I| = 0 gives S = U·I* = 0. Both devices have a
# negative cost, so without the zero rating the optimum pushes them to their
# limits; the unpinned phases show that the rating is what holds the output.
#
# The devices have no p_min. A lower bound of 0 would hold the pinned phase's
# power at zero a second time, beside the zero rating; the two active
# constraints make the multipliers non-unique, and Ipopt then stalls before
# SOLVER_TIGHT's tolerance (iteration limit on Linux x86 CI).

using Test, BMOPFTools, JuMP, Ipopt

# The solve uses SOLVER_TIGHT (tol 1e-11); a pinned quantity is an equality
# row, so it holds to the constraint tolerance on the solver's scaled problem.
# 1e-6 W / 1e-6 A is far above that and far below the unpinned output (kW).
const ZERO_RATING_ATOL_W = 1e-6
const ZERO_RATING_ATOL_A = 1e-6
# A rated phase runs at its p_max (2–3 kW here): the p_max constraint row is
# active, and SOLVER_TIGHT holds it to about 1e-11 on the scaled problem.
# 1 W is far above that residual and far below p_max, so it separates "at the
# limit" from any interior point.
const ZERO_RATING_AT_LIMIT_W = 1.0

function zero_rating_net()
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "s" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                                    "perfectly_grounded_terminals" => ["n"]),
            "b" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                                    "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
            "bus" => "s", "terminal_map" => ["a", "b", "c"],
            "v_magnitude" => [230.0, 230.0, 230.0], "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
            "R_series_1_1" => 1e-3, "X_series_1_1" => 1e-3,
            "R_series_2_2" => 1e-3, "X_series_2_2" => 1e-3,
            "R_series_3_3" => 1e-3, "X_series_3_3" => 1e-3)),
        "line" => Dict{String,Any}("l" => Dict{String,Any}(
            "bus_from" => "s", "bus_to" => "b", "linecode" => "lc", "length" => 100.0,
            "terminal_map_from" => ["a", "b", "c"], "terminal_map_to" => ["a", "b", "c"])),
        "generator" => Dict{String,Any}("g" => Dict{String,Any}(
            "bus" => "b", "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "p_max" => [3000.0, 3000.0, 3000.0],
            "q_min" => [-1000.0, -1000.0, -1000.0], "q_max" => [1000.0, 1000.0, 1000.0],
            "cost" => [-1.0, -1.0, -1.0])),
        "ibr" => Dict{String,Any}("pv" => Dict{String,Any}(
            "bus" => "b", "terminal_map" => ["a", "b", "c", "n"],
            "topology" => "FOUR_LEG", "prime_mover" => "PV",
            "p_max" => [2000.0, 2000.0, 2000.0],
            "q_min" => [-1000.0, -1000.0, -1000.0], "q_max" => [1000.0, 1000.0, 1000.0],
            "s_max" => [5000.0, 5000.0, 5000.0], "cost" => [-1.0, -1.0, -1.0])))
end

dom_codes(net) = (f = Finding[]; domain_rules_check(net, f); f)

@testset "Zero device ratings pin the output (#751)" begin
    for (comp, field) in (("generator", "s_max"), ("generator", "i_max"),
                          ("ibr", "s_max"), ("ibr", "i_max"))
        @testset "$comp $field = 0 on phase a" begin
            id = comp == "generator" ? "g" : "pv"
            net = zero_rating_net()
            # Phase a off; b and c rated well above their p_max.
            net[comp][id][field] = field == "s_max" ? [0.0, 1e4, 1e4] : [0.0, 100.0, 100.0, 100.0]

            # Validation: a warning, not an error.
            f = dom_codes(net)
            hit = only(filter(x -> x.code == "W.DOM.ZERO_LIMIT", f))
            @test hit.component_id == id && hit.detail["field"] == field
            @test !any(x -> x.severity == ERROR && endswith(x.code, "NONPOSITIVE"), f)

            for pu in (false, true)
                r = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit=pu,
                              solver_options=SOLVER_TIGHT)
                @test r["termination_status"] in SOLVED_STATUSES
                rows = r[comp][id]
                a = rows["a"]
                @test abs(a["pg"]) <= ZERO_RATING_ATOL_W
                @test abs(a["qg"]) <= ZERO_RATING_ATOL_W
                cur = comp == "generator" ? (a["crg"], a["cig"]) : (a["cri"], a["cii"])
                @test hypot(cur...) <= ZERO_RATING_ATOL_A
                # The rated phases still run at p_max: the zero is what pins a.
                pmax = net[comp][id]["p_max"][2]
                for t in ("b", "c")
                    @test rows[t]["pg"] >= pmax - ZERO_RATING_AT_LIMIT_W
                end
            end
        end
    end

    # A zero entry used to switch off the bound-against-rating check on every
    # phase. It now compares each positive rating and skips the zero one,
    # whose output is pinned (W.DOM.ZERO_LIMIT), not out of reach.
    @testset "partial zero s_max still checks the rated phases" begin
        exceeds(f) = filter(x -> x.code == "W.DOM.INV_BOUND_EXCEEDS_SMAX", f)
        net = zero_rating_net()
        net["ibr"]["pv"]["s_max"] = [0.0, 1500.0, 5000.0]
        # Phase b: p_max 2000 W > s_max 1500 VA. Phase a: p_max 2000 W against
        # a zero rating, not reported. Phase c: within its rating.
        h = only(exceeds(dom_codes(net)))
        @test h.detail["field"] == "p_max"
        @test h.detail["phases"] == [2]
        # Boundary: the bound equal to the rating is reachable.
        net["ibr"]["pv"]["s_max"] = [0.0, 2000.0, 5000.0]
        @test isempty(exceeds(dom_codes(net)))
        # A negative entry is the error, and the other phases are still checked.
        net["ibr"]["pv"]["s_max"] = [-1.0, 1500.0, 5000.0]
        f = dom_codes(net)
        @test any(x -> x.code == "E.DOM.INV_SMAX_NONPOSITIVE", f)
        @test only(exceeds(f)).detail["phases"] == [2]
    end

    # A zero rating pins the phase to P = Q = 0; a bound that excludes zero
    # then leaves no operating point. The solve is the independent evidence.
    @testset "zero rating with bounds that exclude zero" begin
        zb(f) = filter(x -> x.code == "E.DOM.ZERO_RATING_BOUNDS", f)
        for (comp, id) in (("generator", "g"), ("ibr", "pv"))
            net = zero_rating_net()
            net[comp][id]["s_max"] = [0.0, 1e4, 1e4]
            net[comp][id]["p_min"] = [100.0, 0.0, 0.0]
            h = only(zb(dom_codes(net)))
            @test h.severity == ERROR && h.component_id == id
            @test h.detail["field"] == "s_max"
            @test h.detail["phases"] == [1]
            @test h.detail["bounds"] == ["p_min"]
            r = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit=false,
                          solver_options=SOLVER_TIGHT)
            @test !(r["termination_status"] in SOLVED_STATUSES)
            # Boundary: p_min = 0 on the zero-rated phase is reachable.
            net[comp][id]["p_min"] = [0.0, 0.0, 0.0]
            @test isempty(zb(dom_codes(net)))
            # A q_max below zero excludes zero too.
            net[comp][id]["q_max"] = [-10.0, 1000.0, 1000.0]
            @test only(zb(dom_codes(net))).detail["bounds"] == ["q_max"]
        end
        # A zero neutral current entry pins no phase output.
        net = zero_rating_net()
        net["ibr"]["pv"]["i_max"] = [100.0, 100.0, 100.0, 0.0]
        net["ibr"]["pv"]["p_min"] = [100.0, 100.0, 100.0]
        @test isempty(zb(dom_codes(net)))
    end

    @testset "negative entries remain errors" begin
        for (comp, id, field, code) in (
                ("generator", "g", "s_max", "E.DOM.GEN_SMAX_NONPOSITIVE"),
                ("generator", "g", "i_max", "E.DOM.GEN_IMAX_NONPOSITIVE"),
                ("ibr", "pv", "s_max", "E.DOM.INV_SMAX_NONPOSITIVE"),
                ("ibr", "pv", "i_max", "E.DOM.IBR_IMAX_NONPOSITIVE"))
            net = zero_rating_net()
            net[comp][id][field] = [-1.0, 1e4, 1e4]
            f = dom_codes(net)
            @test only(filter(x -> x.code == code, f)).component_id == id
            @test !any(x -> x.code == "W.DOM.ZERO_LIMIT", f)
        end
    end
end

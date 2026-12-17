# Ipopt's absolute bound relaxation in per unit.
#
# Ipopt widens every inequality bound b to b ± bound_relax_factor·max(1, |b|)
# (default factor 1e-8), and an active limit converges to the widened bound.
# The amount is absolute in model coordinates, so in per unit at a large power
# base it is large relative to a small rating. Two rows are scaled against it:
#
# - a device's P/Q bound rows are divided by the device's own power scale σ, so
#   the widening is 1e-8·σ, a fixed fraction of the device's ratings. Unscaled,
#   it is 1e-8/|b| relative past a bound b < 1 per unit, and 1e-8·s_base watts
#   past a zero bound;
# - a magnitude cone a² + b² ≤ lim² is stamped normalized,
#   (a/lim)² + (b/lim)² ≤ 1, whose widening is an overload of about 1e-8/2
#   relative at any rating. Unscaled it would be 1e-8/(2·lim²) for lim < 1 per
#   unit.
#
# The expected excess comes from Ipopt's documented relaxation rule and the
# per-unit bases, not from the package's output. The solves use Ipopt's default
# `bound_relax_factor`, since that is the mechanism under test.

# Ipopt's default bound_relax_factor.
const OPFRELAX_FACTOR = 1e-8
# A large classic power base: 1 GVA makes a 7.2 kW bound 7.2e-6 per unit, so
# the unscaled widening would be 1.4e-3 relative, past a zero bound 10 W.
const OPFRELAX_S_BASE = 1e9
# Margin over the predicted widening: the converged point sits at the widened
# bound to within Ipopt's own tolerance, which adds a fraction of it.
const OPFRELAX_MARGIN = 3.0
# A limit counts as binding when the solved quantity is within 0.1 % of it: far
# tighter than any interior optimum of these cases, far looser than the solver.
const OPFRELAX_BINDING = 1e-3

function opfrelax_net(; i_max=nothing)
    line_limit = i_max === nothing ? "" : ""","i_max":[$i_max,$i_max,$i_max,1000.0]"""
    parse_bmopf("""
    {"bus":{"src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
            "b":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                 "v_min":[200.0,200.0,200.0],"v_max":[250.0,250.0,250.0]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
         "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0943951,2.0943951],
         "cost":[0.1,0.1,0.1]}},
     "linecode":{"lc":{"R_series_1_1":0.0005,"R_series_2_2":0.0005,"R_series_3_3":0.0005,
                       "R_series_4_4":0.0005,"X_series_1_1":0.0003,"X_series_2_2":0.0003,
                       "X_series_3_3":0.0003,"X_series_4_4":0.0003}},
     "line":{"l":{"bus_from":"src","bus_to":"b","linecode":"lc","length":100.0,
         "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"]$line_limit}},
     "load":{"ld":{"bus":"b","terminal_map":["1","2","3","n"],"configuration":"WYE",
         "model":"constant_power","p_nom":[20000.0,20000.0,20000.0],"q_nom":[2000.0,2000.0,2000.0]}},
     "generator":{
         "ev":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
               "p_min":[-7200.0],"p_max":[0.0],"q_min":[0.0],"q_max":[0.0],"cost":[1.0]},
         "flex":{"bus":"b","terminal_map":["2","n"],"configuration":"SINGLE_PHASE",
               "p_min":[-5000.0],"p_max":[0.0],"q_min":[0.0],"q_max":[0.0],"cost":[-1.0]},
         "local":{"bus":"b","terminal_map":["1","2","3","n"],"configuration":"WYE",
               "p_min":[0.0,0.0,0.0],"p_max":[30000.0,30000.0,30000.0],
               "q_min":[-10000.0,-10000.0,-10000.0],"q_max":[10000.0,10000.0,10000.0],
               "cost":[1.0,1.0,1.0]}}}
    """; from_string=true)
end

@testset "Per-unit OPF: absolute bound relaxation" begin
    @testset "power bounds widen in proportion to the device" begin
        net = opfrelax_net()
        for s_base in (1e6, OPFRELAX_S_BASE)
            res = solve_opf(net; s_base=s_base)
            @test res["termination_status"] in SOLVED_STATUSES
            # The EV gains 1/W and pays 0.1/W to import: it absorbs its full
            # 7.2 kW, at p_min.
            p_ev = res["generator"]["ev"]["1"]["pg"]
            p_min = net["generator"]["ev"]["p_min"][1]
            @test p_ev <= p_min * (1 - OPFRELAX_BINDING)   # binding, not interior
            @test (p_min - p_ev) / abs(p_min) <= OPFRELAX_MARGIN * OPFRELAX_FACTOR
            # The flexible load pays to consume: it sits at its zero upper bound,
            # past which the widening is 1e-8 of its 5 kW scale. (Inside the
            # bound, by the solver's tolerance, is no violation.)
            p_flex = res["generator"]["flex"]["2"]["pg"]
            σ_flex = abs(net["generator"]["flex"]["p_min"][1])
            @test p_flex <= OPFRELAX_MARGIN * OPFRELAX_FACTOR * σ_flex
        end
    end

    @testset "cone overload stays below 1e-8/2 at a large base" begin
        # Without the line limit the cheap source would carry the whole load;
        # the 60 A rating forces the expensive local generator to cover the rest.
        i_max = 60.0
        net = opfrelax_net(; i_max=i_max)
        s_base = 1e8
        res = solve_opf(net; s_base=s_base)
        @test res["termination_status"] in SOLVED_STATUSES
        lim_pu = i_max * 230.0 / s_base            # 1.4e-4 per unit
        predicted = OPFRELAX_FACTOR / 2             # 5e-9 relative
        loading = maximum(max(res["line"]["l"][t]["cm_fr"], res["line"]["l"][t]["cm_to"])
                          for t in ("1", "2", "3")) / i_max
        @test loading >= 1 - OPFRELAX_BINDING        # binding, not interior
        @test loading - 1 <= OPFRELAX_MARGIN * predicted
        # The plain squared row would overload by 1e-8/(2 lim²) ≈ 0.26 relative,
        # thousands of times the allowance above.
        @test OPFRELAX_MARGIN * predicted < OPFRELAX_FACTOR / (2 * lim_pu^2) * OPFRELAX_BINDING
    end
end

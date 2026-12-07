# test/generator_reactive_bounds_tests.jl
#
# Issue #560: a generator that declares no q_min/q_max and no s_max has
# unbounded reactive power in the OPF (a missing bound means unbounded, not
# zero). Preflight reports it as W.PRE.GENERATOR_Q_UNBOUNDED, and
# bound_generator_reactive_power (pass 11 of fix_case) sets
#     s_max[k] = max(|p_min[k]|, |p_max[k]|, |q_min[k]|, |q_max[k]|)
# over the declared entries of each affected coil. Expected values below come
# from that rule and from the geometry of the apparent-power circle, not from
# the code's output. Assertions match Finding codes and structured detail.

using Test, BMOPFTools, JSON3

const _GQ_CODE = "W.PRE.GENERATOR_Q_UNBOUNDED"
const _GQ_RULE = "s_max_from_declared_power_bounds"

# Single-phase two-bus feeder (230 V, perfectly grounded neutrals) with a
# reactive load at b1, so reactive support at b1 reduces the line losses the
# priced source pays for. `gen` is spliced in as the generator table.
function _gq_net(gen::AbstractString)
    parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
         "v_magnitude":[230.0],"v_angle":[0.0],"cost":[1.0]}},
     "linecode":{"lc":{"R_series_1_1":0.0005,"X_series_1_1":0.0002}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1"],"terminal_map_to":["1"],
         "linecode":"lc","length":100.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","n"],"configuration":"WYE",
         "p_nom":[2000.0],"q_nom":[10000.0]}},
     "generator":{$gen}}
    """; from_string = true)
end

_gq_run(net) = (f = Finding[]; r = infeasibility_preflight(net, f); (f, r))
_gq_hits(findings, gid) = filter(f -> f.code == _GQ_CODE && f.component_id == gid, findings)

# Three-phase four-wire generator record at b1 of `_gq_net`-like data, used
# for the per-coil rules (no solve).
_gq_gen3(fields...) = Dict{String,Any}("bus" => "b1",
    "terminal_map" => ["1", "2", "3", "n"], "configuration" => "WYE", fields...)

@testset "Generator reactive-power bounds (#560)" begin

    @testset "preflight: W.PRE.GENERATOR_Q_UNBOUNDED" begin
        # Positive: away from the source bus, p bounds only.
        net = _gq_net("""
            "g_p":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                   "p_min":[0.0],"p_max":[4000.0],"cost":[0.0]}""")
        findings, r = _gq_run(net)
        f = only(_gq_hits(findings, "g_p"))
        @test f.severity == WARNING
        @test f.component_type == :generator
        @test f.detail["generator"] == "g_p"
        @test f.detail["bus"] == "b1"
        @test f.detail["phases"] == [1]
        @test f.detail["missing_q_min"] == [1]
        @test f.detail["missing_q_max"] == [1]
        @test f.detail["at_source_bus"] == false
        @test f.detail["suggested_s_max"] == [4000.0]   # max(|0|, |4000|)
        @test f.detail["suggested_fix"] isa String
        @test r["generator_reactive_bounds"]["status"] == "assessed"
        @test r["generator_reactive_bounds"]["n_q_unbounded_generators"] == 1

        # Negative: both q bounds, or s_max, close the gap.
        for extra in ("\"q_min\":[-1000.0],\"q_max\":[1000.0]", "\"s_max\":[5000.0]")
            net = _gq_net("""
                "g":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                     "p_min":[0.0],"p_max":[4000.0],$extra,"cost":[0.0]}""")
            findings, r = _gq_run(net)
            @test isempty(_gq_hits(findings, "g"))
            @test r["generator_reactive_bounds"]["n_q_unbounded_generators"] == 0
        end

        # Boundary: one side bounded is still unbounded on the other side.
        net = _gq_net("""
            "g":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                 "p_min":[0.0],"p_max":[4000.0],"q_max":[6000.0],"cost":[0.0]}""")
        f = only(_gq_hits(first(_gq_run(net)), "g"))
        @test f.detail["missing_q_min"] == [1]
        @test isempty(f.detail["missing_q_max"])
        @test f.detail["suggested_s_max"] == [6000.0]   # max(0, 4000, 6000)

        # Boundary: q_min = q_max = 0 is a declared (zero) bound, not a gap.
        net = _gq_net("""
            "g":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                 "p_min":[0.0],"p_max":[4000.0],"q_min":[0.0],"q_max":[0.0],"cost":[0.0]}""")
        @test isempty(_gq_hits(first(_gq_run(net)), "g"))

        # At the source bus the new code fires too; the degenerate-split
        # warning is a separate code with its own meaning.
        net = _gq_net("""
            "g_src":{"bus":"src","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                     "p_min":[0.0],"p_max":[4000.0],"cost":[0.0]}""")
        findings, _ = _gq_run(net)
        @test only(_gq_hits(findings, "g_src")).detail["at_source_bus"] == true
        @test any(f -> f.code == "W.PRE.SOURCE_BUS_GENERATOR" &&
                       f.component_id == "g_src", findings)

        # No nonzero power bound: no proposal, warning stays.
        net = _gq_net("""
            "g0":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                  "p_min":[0.0],"p_max":[0.0],"cost":[0.0]}""")
        f = only(_gq_hits(first(_gq_run(net)), "g0"))
        @test f.detail["suggested_s_max"] === nothing

        # Finding serializes with its code and structured detail.
        d = JSON3.read(JSON3.write(BMOPFTools._finding_to_json(f)))
        @test d["code"] == _GQ_CODE
        @test d["detail"]["generator"] == "g0"
        @test collect(d["detail"]["phases"]) == [1]
    end

    @testset "unresolvable terminal roles: not assessed, not changed" begin
        net = _gq_net("""
            "g":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                 "p_min":[0.0],"p_max":[4000.0],"cost":[0.0]}""")
        net["terminal_conventions"] = "not an object"
        findings, r = _gq_run(net)
        @test isempty(_gq_hits(findings, "g"))
        @test r["generator_reactive_bounds"]["status"] == "not_assessed"
        @test r["generator_reactive_bounds"]["n_q_unbounded_generators"] === nothing
        net′, mf = bound_generator_reactive_power(net)
        @test !haskey(net′["generator"]["g"], "s_max")
        @test isempty(mf.entries)
    end

    @testset "per-coil rule: coil counts and partial s_max" begin
        nl = Set(["n"])
        # WYE with a neutral: one coil per phase terminal.
        g = _gq_gen3("p_min" => [0.0, 0.0, 0.0], "p_max" => [3000.0, 4000.0, 5000.0],
                     "s_max" => [3500.0])
        gaps = BMOPFTools._generator_q_gaps(g, nl)
        @test gaps.coils == [2, 3]
        # Declared s_max[1] kept; entries 2 and 3 from |p_max|.
        @test BMOPFTools._generator_s_max_proposal(g, gaps.coils) == [3500.0, 4000.0, 5000.0]

        # Three-terminal DELTA: three coils; two-terminal DELTA: one coil.
        gd = Dict{String,Any}("bus" => "b1", "terminal_map" => ["1", "2", "3"],
                              "configuration" => "DELTA")
        @test BMOPFTools._generator_q_gaps(gd, nl).coils == [1, 2, 3]
        gd["terminal_map"] = ["1", "2"]
        @test BMOPFTools._generator_q_gaps(gd, nl).coils == [1]
        # No power bound at all: nothing to derive the rating from.
        @test BMOPFTools._generator_s_max_proposal(gd, [1]) === nothing

        # Negative p_min (a unit that can absorb P) counts by magnitude.
        gn = _gq_gen3("p_min" => [-6000.0, 0.0, 0.0], "p_max" => [2000.0, 2000.0, 2000.0],
                      "q_min" => [-100.0, -100.0, -100.0], "q_max" => [100.0, 100.0, 100.0])
        @test isempty(BMOPFTools._generator_q_gaps(gn, nl).coils)
        delete!(gn, "q_min")
        gaps = BMOPFTools._generator_q_gaps(gn, nl)
        @test gaps.coils == [1, 2, 3]
        @test gaps.missing_q_min == [1, 2, 3] && isempty(gaps.missing_q_max)
        @test BMOPFTools._generator_s_max_proposal(gn, gaps.coils) == [6000.0, 2000.0, 2000.0]
    end

    @testset "fixer: bound_generator_reactive_power and fix_case pass 11" begin
        net = _gq_net("""
            "g_p":  {"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                     "p_min":[-1500.0],"p_max":[4000.0],"cost":[0.0]},
            "g_q":  {"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                     "p_min":[0.0],"p_max":[4000.0],"q_min":[-500.0],"q_max":[500.0],"cost":[0.0]},
            "g_s":  {"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                     "p_min":[0.0],"p_max":[4000.0],"s_max":[4500.0],"cost":[0.0]},
            "g_hi": {"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                     "p_min":[0.0],"p_max":[4000.0],"q_max":[7000.0],"cost":[0.0]},
            "g0":   {"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                     "p_min":[0.0],"p_max":[0.0],"cost":[0.0]}""")
        original = deepcopy(net)
        net′, mf = bound_generator_reactive_power(net)
        @test net == original                       # input not mutated

        gens = net′["generator"]
        @test gens["g_p"]["s_max"] == [4000.0]      # max(|-1500|, |4000|)
        @test gens["g_hi"]["s_max"] == [7000.0]     # max(0, 4000, 7000)
        @test gens["g_hi"]["q_max"] == [7000.0]     # declared bound kept
        @test !haskey(gens["g_hi"], "q_min")        # and not invented
        # Declared bounds are left alone.
        @test !haskey(gens["g_q"], "s_max")
        @test gens["g_q"]["q_min"] == [-500.0] && gens["g_q"]["q_max"] == [500.0]
        @test gens["g_s"]["s_max"] == [4500.0]
        # No nonzero power bound: unchanged.
        @test !haskey(gens["g0"], "s_max")

        # Manifest: one entry per changed generator, nothing else touched.
        @test mf.recipe isa FixRecipe
        @test mf.recipe.apply_generator_s_max
        @test !mf.recipe.apply_largest_component
        @test sort([e.component_id for e in mf.entries]) == ["g_hi", "g_p"]
        e = only(filter(e -> e.component_id == "g_p", mf.entries))
        @test e.component_type == :generator
        @test e.field == "s_max"
        @test e.old_value === nothing
        @test e.new_value == [4000.0]
        @test e.rule == _GQ_RULE
        @test e.confidence == :heuristic

        # After the fix only the generator with no rating basis is reported.
        findings, _ = _gq_run(net′)
        @test [f.component_id for f in findings if f.code == _GQ_CODE] == ["g0"]

        # fix_case applies the same pass by default and can switch it off.
        @test FixRecipe().apply_generator_s_max
        fixed, fmf = fix_case(net)
        @test fixed["generator"]["g_p"]["s_max"] == [4000.0]
        @test any(e -> e.rule == _GQ_RULE && e.component_id == "g_p", fmf.entries)
        off, omf = fix_case(net; recipe = FixRecipe(apply_generator_s_max = false))
        @test !haskey(off["generator"]["g_p"], "s_max")
        @test !any(e -> e.rule == _GQ_RULE, omf.entries)

        # Idempotent: a second application changes nothing.
        _, mf2 = bound_generator_reactive_power(net′)
        @test isempty(mf2.entries)
    end

    @testset "serialization round trip" begin
        net = _gq_net("""
            "g_p":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                   "p_min":[0.0],"p_max":[4000.0],"cost":[0.0]}""")
        net′, mf = bound_generator_reactive_power(net)

        # The fixed case writes and re-parses with the rating, and stays fixed.
        back = parse_bmopf(sprint(io -> write_bmopf(net′, io)); from_string = true)
        @test back["generator"]["g_p"]["s_max"] == [4000.0]
        @test isempty(_gq_hits(first(_gq_run(back)), "g_p"))

        # The manifest serializes with the entry and the recipe flag.
        d = JSON3.read(JSON3.write(manifest_to_dict(mf)))
        e = only(d["entries"])
        @test e["component_type"] == "generator"
        @test e["component_id"] == "g_p"
        @test e["field"] == "s_max"
        @test e["old_value"] === nothing
        @test collect(e["new_value"]) == [4000.0]
        @test e["rule"] == _GQ_RULE
        @test d["recipe"]["type"] == "FixRecipe"
        @test d["recipe"]["parameters"]["apply_generator_s_max"] == true
    end
end

if @isdefined(_HAS_JUMP_IPOPT) ? _HAS_JUMP_IPOPT : false
@testset "Generator reactive-power bounds (#560): OPF on the circle" begin
    # s_max = max(|p_min|, |p_max|) = 4000 VA for both units below.
    S_MAX = 4000.0
    # At the tangent point P = s_max the circle allows |Q| ≤ sqrt(2·s_max·δ)
    # for a residual δ (W) between P² + Q² and s_max². Under SOLVER_TIGHT the
    # measured |S| - s_max is about 2e-9 VA, giving |Q| ≈ 0.004 var; 1 var
    # allows δ up to 1.25e-4 W and is still four orders of magnitude below
    # the 10 kvar the unbounded unit supplies (measured December 2026).
    Q_TANGENT_ATOL_VAR = 1.0
    # |S| on the binding circle: the measured relative residual is about
    # 2.5e-12 under SOLVER_TIGHT (1e-11 scaled); 1e-9 (4 µVA) leaves a margin
    # of several hundred.
    S_ON_CIRCLE_RTOL = 1e-9

    solve(net) = solve_opf(net; solver_options = SOLVER_TIGHT)
    pq(res, gid) = (res["generator"][gid]["1"]["pg"], res["generator"][gid]["1"]["qg"])

    # Rewarded unit with P fixed at p_max (p_min = p_max): s_max = p_max, so
    # the circle leaves no room for Q although the reactive load values it.
    # (P must be fixed: near the tangent, P = sqrt(s_max² - Q²) ≈ s_max -
    # Q²/(2 s_max) costs Q only to second order, so a unit free to back off P
    # always takes some Q when Q has any value.)
    rewarded = _gq_net("""
        "g":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
             "p_min":[4000.0],"p_max":[4000.0],"cost":[-1.0]}""")
    res0 = solve(rewarded)
    @test res0["termination_status"] in SOLVED_STATUSES
    _, q0 = pq(res0, "g")
    @test q0 > S_MAX                            # unbounded: exceeds any rating

    fixed, _ = bound_generator_reactive_power(rewarded)
    @test fixed["generator"]["g"]["s_max"] == [S_MAX]
    res1 = solve(fixed)
    @test res1["termination_status"] in SOLVED_STATUSES
    p1, q1 = pq(res1, "g")
    @test isapprox(p1, S_MAX; rtol = S_ON_CIRCLE_RTOL)
    @test isapprox(q1, 0.0; atol = Q_TANGENT_ATOL_VAR)

    # Reactive incentive, no P reward: the unit trades P against Q on the
    # circle, so |S| = s_max and it supplies positive Q to the reactive load.
    incentive = _gq_net("""
        "g":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
             "p_min":[0.0],"p_max":[4000.0],"cost":[0.0]}""")
    fixed, _ = bound_generator_reactive_power(incentive)
    res2 = solve(fixed)
    @test res2["termination_status"] in SOLVED_STATUSES
    p2, q2 = pq(res2, "g")
    @test q2 > 0
    @test isapprox(hypot(p2, q2), S_MAX; rtol = S_ON_CIRCLE_RTOL)
end
end

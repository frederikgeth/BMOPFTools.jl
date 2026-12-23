using Random, Test
using BMOPFTools

# ---------------------------------------------------------------------------
# Self-contained fixtures (mirror those in augmentation_tests.jl)
# ---------------------------------------------------------------------------

_der_lv_net() = parse_bmopf("""
{"bus":{
    "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
    "b1": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
     "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
 "linecode":{"lc":{"R_series_1_1":0.000396}},
 "line":{"l1":{"bus_from":"src","bus_to":"b1",
     "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],
     "linecode":"lc","length":100.0}},
 "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE",
     "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]}}}
""", from_string=true)

_der_mv_lv_net() = parse_bmopf("""
{"bus":{
    "mv_src":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]},
    "lv_bus":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"mv_src","terminal_map":["a","b","c"],
     "v_magnitude":[6350.0,6350.0,6350.0],"v_angle":[0.0,-2.0944,2.0944]}},
 "transformer":{"single_phase":{"tx":{"bus_from":"mv_src","bus_to":"lv_bus",
     "terminal_map_from":["a","b","c"],"terminal_map_to":["1","2","3"],
     "s_rating":100000.0,"v_nom_from":11000.0,"v_nom_to":400.0,
     "r_series_from":1.0,"r_series_to":0.01,"x_series_from":5.0,"x_series_to":0.05}}},
 "load":{"ld":{"bus":"lv_bus","terminal_map":["1","2","3","n"],"configuration":"WYE",
     "p_nom":[2000.0,2000.0,2000.0],"q_nom":[0.0,0.0,0.0]}}}
""", from_string=true)

# A small radial LV feeder: src → b1(load) → b2(load, leaf). b3 is a dangling leaf.
_der_radial_net() = parse_bmopf("""
{"bus":{
    "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
    "b1": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
    "b2": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
    "b3": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
     "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
 "linecode":{"lc":{"R_series_1_1":0.000396}},
 "line":{
     "l1":{"bus_from":"src","bus_to":"b1","terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],"linecode":"lc","length":50.0},
     "l2":{"bus_from":"b1","bus_to":"b2","terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],"linecode":"lc","length":50.0},
     "l3":{"bus_from":"b1","bus_to":"b3","terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],"linecode":"lc","length":50.0}},
 "load":{
     "ld1":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE","p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]},
     "ld2":{"bus":"b2","terminal_map":["1","2","3","n"],"configuration":"WYE","p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]}}}
""", from_string=true)

# ── D1: load-following placement ─────────────────────────────────────────────

@testset "D1: load-following — LV" begin
    net = _der_lv_net()
    net′, mf = add_generators(net)
    @test haskey(net′["generator"], "der_b1")
    g = net′["generator"]["der_b1"]
    @test g["bus"] == "b1"
    @test g["p_max"] ≈ [800.0, 800.0, 800.0]  atol=1e-6
    @test g["p_min"] == [0.0, 0.0, 0.0]
    @test g["cost"]  ≈ [0.5, 0.5, 0.5]               # per-phase linear dispatch cost
    @test g["terminal_map"] == ["1","2","3","n"]
    @test g["configuration"] == "WYE"
    @test !haskey(net′["generator"], "der_src")     # source bus skipped
end

# ── D2: input is never mutated ───────────────────────────────────────────────

@testset "D2: non-mutation" begin
    net = _der_lv_net()
    _, _ = add_generators(net)
    @test !haskey(net, "generator")
end

# ── D3: voltage-level filter ─────────────────────────────────────────────────

@testset "D3: voltage filter (LV only)" begin
    net = _der_mv_lv_net()
    net′, _ = add_generators(net; recipe=GeneratorRecipe(voltage_levels=[:LV]))
    @test haskey(net′["generator"], "der_lv_bus")
    @test !haskey(net′["generator"], "der_mv_src")
end

# ── D4: hosting-capacity sizing ──────────────────────────────────────────────

@testset "D4: hosting-capacity sizing" begin
    net = _der_mv_lv_net()
    net′, _ = add_generators(net; recipe=GeneratorRecipe(
        strategy=:hosting_capacity,
        size_basis=:fraction_of_transformer_rating,
        der_p_fraction=0.5,
        voltage_levels=nothing))
    g = net′["generator"]["der_lv_bus"]
    @test sum(g["p_max"]) ≈ 50_000.0  atol=1e-3   # 0.5 × 100 kVA rating
end

# ── D5: topology-targeted (leaves) ───────────────────────────────────────────

@testset "D5: topology leaves" begin
    net = _der_radial_net()
    net′, _ = add_generators(net; recipe=GeneratorRecipe(
        strategy=:topology_targeted, topology_mode=:leaves, voltage_levels=[:LV]))
    gens = get(net′, "generator", Dict())
    @test haskey(gens, "der_b2")          # degree-1 leaf hosting load
    @test !haskey(gens, "der_b3")         # degree-1 but dangling (no load)
    @test !haskey(gens, "der_b1")         # degree-3 pass-through, not a leaf
end

# ── D6: manifest explainability ──────────────────────────────────────────────

@testset "D6: manifest entries" begin
    net = _der_lv_net()
    _, mf = add_generators(net)
    ents = [e for e in mf.entries if e.component_id == "der_b1"]
    @test !isempty(ents)
    @test all(e -> e.component_type == :generator, ents)
    @test all(e -> startswith(e.rule, "DER_PLACEMENT/"), ents)
    @test all(e -> e.confidence == :synthetic, ents)
    @test all(e -> !isempty(e.note), ents)
    @test any(e -> e.field == "p_max", ents)
    @test any(f -> f.code == "I.DER.PLACED", mf.findings_after)
end

# ── D7: overwrite guard ──────────────────────────────────────────────────────

@testset "D7: overwrite guard" begin
    net = _der_lv_net()
    get!(net, "generator", Dict{String,Any}())["g1"] = Dict{String,Any}(
        "bus" => "b1", "terminal_map" => ["1","2","3","n"], "configuration" => "WYE",
        "p_min" => [0.0,0.0,0.0], "p_max" => [500.0,500.0,500.0], "cost" => [10.0,10.0,10.0])
    net′, _ = add_generators(net)
    @test net′["generator"]["g1"]["p_max"] == [500.0,500.0,500.0]   # untouched
    @test !haskey(net′["generator"], "der_b1")                      # no duplicate
end

# ── D8: composition with augment_case (data-level) ───────────────────────────
# add_generators writes p_max/cost only; augment_case's generation pass then
# fills q_min/q_max on the new DER — the intended division of labor.

@testset "D8: composition fills reactive bounds" begin
    net = _der_lv_net()
    net2, _ = add_generators(net; recipe=GeneratorRecipe(strategy=:load_following))
    @test !haskey(net2["generator"]["der_b1"], "q_max")   # not written here
    net3, _ = augment_case(net2)
    @test haskey(net3["generator"]["der_b1"], "q_min")    # filled by augment_case
    @test haskey(net3["generator"]["der_b1"], "q_max")
end

# ── D9: DER makes the OPF dispatch non-trivially ─────────────────────────────
# Guarded: needs the OPF extension (JuMP + Ipopt).

if @isdefined(_HAS_JUMP_IPOPT) && _HAS_JUMP_IPOPT
    _opf_ready_net() = parse_bmopf("""
    {"bus":{
        "sourcebus":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
        "bus1":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],"v_min":[900.0, 900.0, 900.0],"v_max":[1100.0, 1100.0, 1100.0]}},
     "voltage_source":{"vs":{"bus":"sourcebus","terminal_map":["1","2","3"],
         "v_magnitude":[1000.0,1000.0,1000.0],"v_angle":[0.0,-2.0944,2.0944],"cost":[1.0,1.0,1.0]}},
     "linecode":{"lc":{"R_series_1_1":1.0e-4,"R_series_2_2":1.0e-4,"R_series_3_3":1.0e-4}},
     "line":{"l1":{"bus_from":"sourcebus","bus_to":"bus1","terminal_map_from":["1","2","3"],
         "terminal_map_to":["1","2","3"],"linecode":"lc","length":1.0}},
     "load":{"ld1":{"bus":"bus1","terminal_map":["1","2","3","n"],"configuration":"WYE",
         "p_nom":[150000.0,150000.0,150000.0],"q_nom":[0.0,0.0,0.0]}}}
    """, from_string=true)

    @testset "D9: DER dispatch reduces slack import" begin
        base = _opf_ready_net()
        rb = solve_opf(base)
        slack_base = sum(Float64(rb["voltage_source"]["vs"][t]["ps"]) for t in ("1","2","3"))

        net2, _ = add_generators(_opf_ready_net();
                    recipe=GeneratorRecipe(voltage_levels=nothing, der_p_fraction=0.5))
        g = net2["generator"]["der_bus1"]
        g["q_min"] = [-1000.0,-1000.0,-1000.0]; g["q_max"] = [1000.0,1000.0,1000.0]
        r = solve_opf(net2)
        @test r["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")

        p = sum(Float64(r["generator"]["der_bus1"][t]["pg"]) for t in ("1","2","3"))
        pmax = sum(Float64.(g["p_max"]))
        slack = sum(Float64(r["voltage_source"]["vs"][t]["ps"]) for t in ("1","2","3"))

        # DER dispatches (non-trivial) up to p_max. The 1e-3 W absolute floor was
        # unrealistic after the per-unit round-trip on a ~225 kW value; allow a
        # realistic 1e-4 relative slack for the scaled solve.
        @test 0.0 < p <= pmax * (1 + 1e-4)
        @test slack < slack_base - 1.0      # local generation displaces import
    end

    # ── D10: composition emits OPF-consumable per-phase array bounds ─────────
    # add_generators → augment_case produces per-phase vpn / per-pair vpp arrays
    # (the shapes the OPF now consumes). The end-to-end solve of array bounds is
    # covered by opf_tests "T-VBND".
    @testset "D10: augment after add_generators emits array bounds" begin
        net2, _ = add_generators(_der_lv_net();
                    recipe=GeneratorRecipe(strategy=:load_following))
        net3, _ = augment_case(net2)
        @test net3["bus"]["b1"]["vpn_min"] isa AbstractVector
        @test net3["bus"]["b1"]["vpp_min"] isa AbstractVector
        @test haskey(net3["generator"]["der_b1"], "q_max")      # q filled by augment
    end
end

# ── D-HC: :hosting_capacity resolves its own default size_basis ─────────────
# Expected values are closed forms: the MV/LV fixture has one 100 kVA
# transformer feeding a 3 × 2 kW load; the LV fixture has no transformer.

@testset "D-HC: hosting-capacity default size basis" begin
    mvlv = _der_mv_lv_net()
    total_p(net′) = sum(sum(g["p_max"]) for g in values(net′["generator"]))

    # Positive: the default basis is the feeding transformer rating.
    hc, mf = add_generators(mvlv; recipe = GeneratorRecipe(
        strategy = :hosting_capacity, voltage_levels = nothing))
    @test isapprox(total_p(hc), 0.8 * 100_000.0; rtol = RTOL_IDENTITY)
    @test any(e -> occursin("transformer 'tx' rating", e.note), mf.entries)

    # Negative: :load_following keeps the local-load default.
    lf, _ = add_generators(mvlv; recipe = GeneratorRecipe(
        strategy = :load_following, voltage_levels = nothing))
    @test isapprox(total_p(lf), 0.8 * 6_000.0; rtol = RTOL_IDENTITY)

    # An explicit size_basis overrides the strategy's default.
    hc_local, _ = add_generators(mvlv; recipe = GeneratorRecipe(
        strategy = :hosting_capacity, voltage_levels = nothing,
        size_basis = :fraction_of_local_load))
    @test hc_local["generator"] == lf["generator"]

    # Boundary: with no transformer upstream the basis falls back to local load.
    lv_hc, _ = add_generators(_der_lv_net(); recipe = GeneratorRecipe(strategy = :hosting_capacity))
    @test isapprox(total_p(lv_hc), 0.8 * 3_000.0; rtol = RTOL_IDENTITY)

    # Serialization: the manifest records the recipe as given; `nothing` is null.
    params = manifest_to_dict(mf)["recipe"]["parameters"]
    @test params["size_basis"] === nothing
    @test params["strategy"] == "hosting_capacity"
    _, mf_local = add_generators(mvlv; recipe = GeneratorRecipe(
        strategy = :hosting_capacity, size_basis = :fraction_of_local_load))
    @test manifest_to_dict(mf_local)["recipe"]["parameters"]["size_basis"] == "fraction_of_local_load"
end

@testset "D-HC: placement feeder shares 0.8 × 250 kVA" begin
    feeder = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "placement_feeder", "feeder.json"))
    gens = add_generators(feeder; recipe = GeneratorRecipe(strategy = :hosting_capacity))[1]["generator"]
    @test isapprox(sum(sum(g["p_max"]) for g in values(gens)), 0.8 * 250_000.0; rtol = RTOL_IDENTITY)
end

# ---------------------------------------------------------------------------
# Placement indices: built once per call, checked against direct evaluation
# ---------------------------------------------------------------------------

@testset "Same-cost generator pairs match an exhaustive comparison" begin
    rng = Random.MersenneTwister(20261222)
    exercised = 0
    for _ in 1:200
        n = rand(rng, 2:8)
        bus() = "b$(rand(rng, 1:n))"
        branch() = Dict{String,Any}("bus_from" => bus(), "bus_to" => bus(),
            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"])
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}("b$i" => Dict{String,Any}("terminal_names" => ["a", "n"])
                                      for i in 1:n),
            "line" => Dict{String,Any}("l$i" => merge(branch(), Dict{String,Any}("length" => 1.0))
                                       for i in 1:n),
            "switch" => Dict{String,Any}("s$i" => merge(branch(),
                Dict{String,Any}("open_switch" => rand(rng, Bool))) for i in 1:2),
            "generator" => Dict{String,Any}("g$i" => Dict{String,Any}("bus" => bus(),
                "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
                "p_min" => [0.0], "p_max" => [1000.0],
                "cost" => rand(rng, [[1.0], [2.0], Float64[]])) for i in 1:rand(rng, 2:9)))
        joined = Set{Set{String}}(Set([b["bus_from"], b["bus_to"]])
            for b in Iterators.flatten((values(net["line"]),
                Iterators.filter(s -> !s["open_switch"], values(net["switch"])))))
        gens = net["generator"]
        # Every pair once, in the order the generators are stored.
        ids = collect(keys(gens))
        expected = [[a, b] for (i, a) in enumerate(ids) for b in ids[(i + 1):end]
            if !isempty(gens[a]["cost"]) && gens[a]["cost"] == gens[b]["cost"] &&
               (gens[a]["bus"] == gens[b]["bus"] ||
                Set([gens[a]["bus"], gens[b]["bus"]]) in joined)]
        findings = Finding[]
        result = benchmark_readiness_check(net, findings)
        @test result["n_same_cost_gen_pairs"] == length(expected)
        hits = filter(f -> f.code == "W.BENCH.GEN_DEGENERATE_COST", findings)
        @test isempty(expected) ? isempty(hits) :
              only(hits).detail["pairs"] == expected
        exercised += length(expected)
    end
    @test exercised > 100
end

# ---------------------------------------------------------------------------
# Feeding transformer: the downstream side comes from the network, so the
# placement is the same when `bus_from` and `bus_to` trade places. Expected
# values are closed forms from the loads and ratings in the fixtures.
# ---------------------------------------------------------------------------

_fx_bus() = Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])
_fx_line(f, t) = Dict{String,Any}("bus_from" => f, "bus_to" => t, "linecode" => "lc", "length" => 1.0,
    "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"])
_fx_unit(f, t; vf=11_000.0, vt=230.0, s_rating=100_000.0) = Dict{String,Any}(
    "bus_from" => f, "bus_to" => t, "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["n", "a"],
    "v_nom_from" => vf, "v_nom_to" => vt, "s_rating" => s_rating)
_fx_load(bus, p) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "n"],
    "configuration" => "SINGLE_PHASE", "p_nom" => [p], "q_nom" => [0.0])
_fx_source(bus, v=11_000.0) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a"],
    "v_magnitude" => [v], "v_angle" => [0.0])

# src --line-- mv --t1-- lv --line-- end, with loads on both sides of t1.
_fx_net() = Dict{String,Any}(
    "bus" => Dict{String,Any}(b => _fx_bus() for b in ("src", "mv", "lv", "end")),
    "voltage_source" => Dict{String,Any}("s" => _fx_source("src")),
    "linecode" => Dict{String,Any}("lc" => Dict{String,Any}("R_series_1_1" => 1e-4)),
    "line" => Dict{String,Any}("l1" => _fx_line("src", "mv"), "l2" => _fx_line("lv", "end")),
    "load" => Dict{String,Any}("near" => _fx_load("mv", 9000.0),
        "a" => _fx_load("lv", 3000.0), "b" => _fx_load("end", 6000.0)),
    "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}("t1" => _fx_unit("mv", "lv"))))

function _fx_reverse!(t::Dict)
    for name in ("bus", "terminal_map", "v_nom")
        t["$(name)_from"], t["$(name)_to"] = t["$(name)_to"], t["$(name)_from"]
    end
    t
end
_fx_reversed(net) = (r = deepcopy(net); foreach(_fx_reverse!, values(r["transformer"]["single_phase"])); r)

# (family, placement call, capacity field), so every case covers both recipes.
const _FX_RECIPES = (
    ("generator", (net, basis) -> add_generators(net; recipe = GeneratorRecipe(
        strategy = :hosting_capacity, size_basis = basis, der_p_fraction = 1.0, voltage_levels = nothing)), "p_max"),
    ("ibr", (net, basis) -> add_ibrs(net; recipe = IBRRecipe(
        strategy = :hosting_capacity, size_basis = basis, s_fraction = 1.0, voltage_levels = nothing)), "s_max"))

_fx_sizes(net, family, field) = Dict(d["bus"] => sum(d[field]) for d in values(net[family]))
_fx_same(a, b) = keys(a) == keys(b) && all(isapprox(a[k], b[k]; rtol = RTOL_IDENTITY) for k in keys(a))
_fx_note(mf, bus, field) = only(e.note for e in mf.entries
    if e.field == field && endswith(e.component_id, "_$bus"))
const _FX_LOCAL = Dict("mv" => 9000.0, "lv" => 3000.0, "end" => 6000.0)

@testset "Placement does not depend on the declared side: $family" for (family, place, field) in _FX_RECIPES
    for net in (_fx_net(), _fx_reversed(_fx_net()))
        original = deepcopy(net)
        rated, mf = place(net, :fraction_of_transformer_rating)
        # 100 kVA shared 3:6 beyond t1. The 9 kW at mv is on the source side: it
        # takes no share and keeps its local-load size.
        @test _fx_same(_fx_sizes(rated, family, field),
                       Dict("mv" => 9000.0, "lv" => 100_000 / 3, "end" => 200_000 / 3))
        @test occursin("transformer 't1' rating", _fx_note(mf, "lv", field))
        @test occursin("no feeding transformer found", _fx_note(mf, "mv", field))
        @test !any(e -> occursin("no downstream side", e.note), mf.entries)
        down, _ = place(net, :fraction_of_downstream_load)
        @test _fx_same(_fx_sizes(down, family, field),
                       Dict("mv" => 9000.0, "lv" => 9000.0, "end" => 9000.0))
        @test net == original
    end
    # Every written field but the floating-point sum order is identical.
    a, b = (place(n, :fraction_of_transformer_rating)[1][family] for n in (_fx_net(), _fx_reversed(_fx_net())))
    @test keys(a) == keys(b)
    for id in keys(a), (k, v) in a[id]
        @test v isa AbstractVector{<:Real} || v isa Real ? isapprox(v, b[id][k]; rtol = RTOL_IDENTITY) : v == b[id][k]
    end
end

@testset "No downstream side, so no transformer basis: $family" for (family, place, field) in _FX_RECIPES
    function fallback(net, reason)
        for n in (net, _fx_reversed(net)), basis in (:fraction_of_transformer_rating, :fraction_of_downstream_load)
            placed, mf = place(n, basis)
            @test _fx_same(_fx_sizes(placed, family, field), _FX_LOCAL)
            for bus in keys(_FX_LOCAL)
                @test occursin("local load", _fx_note(mf, bus, field))
                @test occursin("'t1' ($reason)", _fx_note(mf, bus, field))
            end
            # The reason is part of the serialized manifest.
            @test any(e -> occursin("'t1' ($reason)", e["note"]), manifest_to_dict(mf)["entries"])
        end
    end
    mesh = _fx_net(); mesh["line"]["tie"] = _fx_line("src", "end")
    fallback(mesh, "parallel_path")
    fed = _fx_net(); fed["bus"]["gen"] = _fx_bus(); fed["line"]["g"] = _fx_line("end", "gen")
    fed["voltage_source"]["s2"] = _fx_source("gen", 230.0)
    fallback(fed, "multiple_sources")
    dead = _fx_net(); empty!(dead["voltage_source"])
    fallback(dead, "no_source")

    # An open tie is not a path.
    open_tie = _fx_net()
    open_tie["switch"] = Dict{String,Any}("tie" => merge(_fx_line("src", "end"), Dict{String,Any}("open_switch" => true)))
    placed, _ = place(open_tie, :fraction_of_transformer_rating)
    @test isapprox(_fx_sizes(placed, family, field)["lv"], 100_000 / 3; rtol = RTOL_IDENTITY)

    # Two transformers in parallel below a 1 MVA unit: that unit is the basis,
    # shared 9:3:6 over 18 kW, and the note names the pair.
    pair = _fx_net()
    pair["transformer"]["single_phase"]["t2"] = _fx_unit("mv", "lv")
    pair["transformer"]["single_phase"]["t0"] = _fx_unit("hv", "src"; vf = 63_500.0, vt = 11_000.0, s_rating = 1e6)
    pair["bus"]["hv"] = _fx_bus(); pair["voltage_source"]["s"] = _fx_source("hv", 63_500.0)
    for n in (pair, _fx_reversed(pair))
        placed, mf = place(n, :fraction_of_transformer_rating)
        @test _fx_same(_fx_sizes(placed, family, field),
                       Dict("mv" => 5e5, "lv" => 1e6 / 6, "end" => 1e6 / 3))
        note = _fx_note(mf, "lv", field)
        @test occursin("transformer 't0' rating", note)
        @test occursin("'t1' (parallel_path), 't2' (parallel_path)", note)
    end
end

@testset "Units placed earlier do not orient transformers: $family" for (family, place, field) in _FX_RECIPES
    bases = (:fraction_of_transformer_rating, :fraction_of_downstream_load)
    dispatchable(bus) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "n"],
        "configuration" => "SINGLE_PHASE", "p_min" => [0.0], "p_max" => [5e4], "cost" => [1.0])
    inverter(bus) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "n"], "topology" => "SINGLE_PHASE",
        "prime_mover" => "BATTERY", "s_max" => [5e4], "cost" => [1.0], "grid_forming" => true)
    # `placed` holds only what this call added: ids start with the recipe prefix.
    added(net, before) = Dict(d["bus"] => sum(d[field]) for (id, d) in net[family]
                              if !haskey(get(before, family, Dict()), id))
    function local_only(net)
        for n in (net, _fx_reversed(net)), basis in bases
            placed, mf = place(n, basis)
            sizes = added(placed, n)
            @test !isempty(sizes)
            @test _fx_same(sizes, filter(p -> haskey(sizes, first(p)), _FX_LOCAL))
            @test all(occursin("'t1' (no_source)", _fx_note(mf, bus, field)) for bus in keys(sizes))
        end
    end
    dead = _fx_net(); empty!(dead["voltage_source"])
    # A unit that the overload estimate accepts as a source, on either side of t1.
    for (kind, unit) in (("generator", dispatchable), ("ibr", inverter)), bus in ("src", "end")
        net = deepcopy(dead); net[kind] = Dict{String,Any}("own" => unit(bus))
        @test BMOPFTools._transformer_downstream(net, "single_phase", "t1").reason === nothing
        local_only(net)
    end
    # Either recipe first, at one bus: the second call sizes as it does alone.
    for first_call in (n -> add_generators(n; recipe = GeneratorRecipe(bus_ids = ["end"], voltage_levels = nothing)),
                       n -> add_ibrs(n; recipe = IBRRecipe(bus_ids = ["end"], voltage_levels = nothing)))
        seeded, _ = first_call(dead)
        local_only(seeded)
    end

    # An island without a voltage source beside the sourced feeder.
    for supplied in (false, true)
        net = _fx_net()
        merge!(net["bus"], Dict{String,Any}(b => _fx_bus() for b in ("i1", "i2")))
        net["load"]["i"] = _fx_load("i2", 2000.0)
        net["transformer"]["single_phase"]["ti"] = _fx_unit("i1", "i2")
        supplied && (net["generator"] = Dict{String,Any}("own" => dispatchable("i1")))
        for n in (net, _fx_reversed(net))
            placed, mf = place(n, :fraction_of_transformer_rating)
            @test _fx_same(added(placed, n), Dict("mv" => 9000.0, "lv" => 100_000 / 3,
                                                  "end" => 200_000 / 3, "i2" => 2000.0))
            @test occursin("'ti' (no_source)", _fx_note(mf, "i2", field))
            @test !occursin("'ti'", _fx_note(mf, "mv", field))
        end
    end
end

@testset "Manifest note names what was passed over: $family" for (family, place, field) in _FX_RECIPES
    note(net) = _fx_note(place(net, :fraction_of_transformer_rating)[2], "mv", field)
    # Beside the feeder, so the feeder's own basis is unaffected.
    extra(units) = (n = _fx_net(); merge!(n["transformer"]["single_phase"], Dict{String,Any}(units)); n)
    looped = extra(["loop" => _fx_unit("mv", "mv")])
    @test occursin("'loop' (same_bus)", note(looped))
    @test _fx_same(_fx_sizes(place(looped, :fraction_of_transformer_rating)[1], family, field),
                   Dict("mv" => 9000.0, "lv" => 100_000 / 3, "end" => 200_000 / 3))
    for key in ("bus_from", "bus_to")
        half = _fx_unit("mv", "mv"); delete!(half, key)
        @test occursin("'half' (missing_bus)", note(extra(["half" => half])))
    end
    loops(k) = extra(["loop$i" => _fx_unit("mv", "mv") for i in 1:k])
    @test occursin("basis: 'loop1' (same_bus), 'loop2' (same_bus), 'loop3' (same_bus);", note(loops(3)))
    @test occursin("'loop3' (same_bus) and 2 more", note(loops(5)))
    @test !occursin("'loop4'", note(loops(5)))
end

@testset "Placement below an n_winding unit fed at any winding" begin
    for order in (("mv", "lv", "x"), ("lv", "mv", "x"), ("x", "lv", "mv"))
        net = _fx_net()
        net["bus"]["x"] = _fx_bus(); net["load"]["x"] = _fx_load("x", 1000.0)
        net["transformer"] = Dict{String,Any}("n_winding" => Dict{String,Any}("t1" => Dict{String,Any}(
            "s_rating" => 100_000.0, "x_sc" => Dict{String,Any}("1_2" => 0.1, "1_3" => 0.1, "2_3" => 0.1),
            "windings" => [Dict{String,Any}("bus" => b, "terminal_map" => ["a", "n"], "configuration" => "WYE",
                "v_nom" => b == "mv" ? 11_000.0 : 230.0, "r_winding" => 0.0) for b in order])))
        placed, _ = add_generators(net; recipe = GeneratorRecipe(
            strategy = :hosting_capacity, der_p_fraction = 1.0, voltage_levels = nothing))
        @test _fx_same(_fx_sizes(placed, "generator", "p_max"),
                       Dict("mv" => 9000.0, "lv" => 3e4, "end" => 6e4, "x" => 1e4))
    end
end

@testset "Synthetic feeder: every load bus has its feeding transformer" begin
    # `supply_transformer` lists the load side first. Loads beyond it:
    # 120 + 270 + 42 + 31 + 0 = 463 kW.
    net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "analysis_network", "synthetic_feeder.json"))
    swapped = deepcopy(net)
    swapped["transformer"]["delta_wye"] = Dict{String,Any}("supply_transformer" =>
        _fx_reverse!(pop!(swapped["transformer"]["wye_delta"], "supply_transformer")))
    for n in (net, swapped)
        info = BMOPFTools._xfmr_downstream(n, BMOPFTools._collect_load_aggregates(n)).bus_info
        @test Dict(b => i.xfmr_id for (b, i) in info) == Dict(
            "trunk" => "supply_transformer", "junction" => "supply_transformer",
            "lateral_a" => "supply_transformer", "lateral_c" => "supply_transformer",
            "workshop" => "workshop_transformer")
        @test isapprox(info["trunk"].down_total, 463_000.0; rtol = RTOL_IDENTITY)
        @test iszero(info["workshop"].down_total)   # sentinel: its one load is 0 W
    end
end

@testset "Feeding transformers match deleting each transformer in turn" begin
    rng = Random.MersenneTwister(20261223)
    seen_reasons = Set{Bool}()
    n_mapped = 0
    for _ in 1:300
        n = rand(rng, 3:9)
        bus() = "b$(rand(rng, 1:n))"
        # A random tree, then a few extra edges for parallel paths.
        edges = [("b$(rand(rng, 1:(k - 1)))", "b$k") for k in 2:n if rand(rng) < 0.95]
        append!(edges, [(bus(), bus()) for _ in 1:rand(rng, 0:1)])
        units = Dict{String,Any}(); lines = Dict{String,Any}(); wound = Dict{String,Any}()
        for (k, (f, t)) in enumerate(edges)
            rand(rng, Bool) && ((f, t) = (t, f))
            if rand(rng) < 0.6
                units["t$k"] = _fx_unit(f, t; s_rating = rand(rng, [0.0, 1000.0 * k]))
            else
                lines["l$k"] = _fx_line(f, t)
            end
        end
        rand(rng) < 0.3 && (wound["w"] = Dict{String,Any}("s_rating" => 500.0,
            "windings" => [Dict{String,Any}("bus" => bus()) for _ in 1:3]))
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}("b$i" => _fx_bus() for i in 1:n), "line" => lines,
            "transformer" => Dict{String,Any}("single_phase" => units, "n_winding" => wound),
            "voltage_source" => Dict{String,Any}("s$i" => _fx_source(bus()) for i in 1:rand(rng, (0, 1, 1, 1, 2))),
            "load" => Dict{String,Any}("d$i" => _fx_load("b$i", 100.0 * i) for i in 1:n))
        loads = BMOPFTools._collect_load_aggregates(net)

        sides(t) = haskey(t, "windings") ? [w["bus"] for w in t["windings"]] : [t["bus_from"], t["bus_to"]]
        all_units = merge(units, wound)
        function part(start, without)
            groups = vcat([[l["bus_from"], l["bus_to"]] for l in values(lines)],
                          [sides(t) for (id, t) in all_units if id != without])
            reached = Set([start])
            while true
                grown = union(reached, (g for g in groups if !isdisjoint(g, reached))...)
                grown == reached && return reached
                reached = grown
            end
        end
        sources = Set(s["bus"] for s in values(net["voltage_source"]))
        down = Dict{String,Set{String}}()
        for (id, t) in all_units
            t["s_rating"] > 0 || continue
            parts = Dict(b => part(b, id) for b in sides(t))
            fed = [b for (b, p) in parts if !isdisjoint(p, sources)]
            determinate = length(fed) == 1 && length(parts) > 1
            push!(seen_reasons, determinate)
            determinate && (down[id] = union((p for (b, p) in parts if b != only(fed))...))
        end
        info = BMOPFTools._xfmr_downstream(net, loads).bus_info
        for b in keys(loads)
            above = [id for (id, d) in down if b in d]
            if isempty(above)
                @test !haskey(info, b)
            else
                nearest = argmin(id -> length(down[id]), above)
                @test info[b].xfmr_id == nearest
                @test isapprox(info[b].down_total, sum(sum(loads[x].p_nom) for x in down[nearest]);
                               rtol = RTOL_IDENTITY)
                n_mapped += 1
            end
        end
    end
    @test seen_reasons == Set([true, false])
    @test n_mapped > 300
end

@testset "Buses that carry a device are skipped unless overwriting" begin
    for (add, recipe, key) in (
            (add_generators, GeneratorRecipe, "generator"), (add_ibrs, IBRRecipe, "ibr"))
        place(net; kw...) = add(net; recipe=recipe(; strategy=:load_following, kw...))[1]
        first_pass = place(_der_radial_net())
        buses = Set(d["bus"] for d in values(first_pass[key]))
        @test length(buses) > 1
        # Every candidate is occupied: nothing is added.
        @test place(first_pass; id_prefix="again_")[key] == first_pass[key]
        # One bus is free again: only that one is filled.
        kept = deepcopy(first_pass)
        id = first(sort!(collect(keys(kept[key]))))
        freed = kept[key][id]["bus"]
        delete!(kept[key], id)
        added = filter(p -> startswith(first(p), "again_"), place(kept; id_prefix="again_")[key])
        @test only(values(added))["bus"] == freed
        # With overwriting, the occupied buses are candidates again.
        @test length(place(first_pass; id_prefix="again_", overwrite_existing=true)[key]) ==
              2 * length(buses)
    end
end

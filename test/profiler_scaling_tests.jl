# Scaling guard for the profiler passes.
#
# The large draft cases (SAPN, Texas7k) showed analysis cost growing with
# transformers × network size: whole-network indices were rebuilt per
# transformer. This test doubles a synthetic feeder (every component count
# doubles) and compares the bytes each pass allocates. Allocation is used
# instead of wall time because it is deterministic enough for CI.
#
# A pass whose work is linear in the network allocates about twice as much on
# the doubled case, and does about twice the work. LINEAR_DOUBLING_BOUND leaves room above 2.0 for
# n log n sorting and dictionary growth; a pass that is quadratic in network
# size measures 3 or more at these sizes (n = 200 transformers, ~1000 buses).

include("synthetic_feeder.jl")

const LINEAR_DOUBLING_BOUND = 2.5
const SCALING_BASE_TRANSFORMERS = 200

# Passes still known to be superlinear. Each entry is a `@test_broken`; when a
# fix makes the pass linear the broken test errors as an unexpected pass, and
# the entry must be removed here. See plans/profiler_scalability.md.
const KNOWN_SUPERLINEAR_PASSES = Set{String}()

function _profiler_pass_allocations(net)
    working = BMOPFTools._with_materialized_roles(net)
    findings = BMOPFTools.Finding[]
    config = BMOPFTools._DEFAULT_CONFIG
    levels = BMOPFTools.voltage_level_analysis(working, BMOPFTools.Finding[])
    passes = [
        "inventory" => () -> BMOPFTools.inventory_analysis(working, findings),
        "voltage_levels" => () -> BMOPFTools.voltage_level_analysis(working, findings),
        "connectivity" => () -> BMOPFTools.connectivity_analysis(working, findings;
            voltage_levels=levels, config=config),
        "service_areas" => () -> BMOPFTools.service_area_analysis(working, findings; voltage_levels=levels),
        "diversity" => () -> BMOPFTools.diversity_analysis(working, findings),
        "operational" => () -> BMOPFTools.operational_analysis(working, findings; config=config),
        "load_models" => () -> BMOPFTools.load_model_analysis(working, findings),
        "provenance" => () -> BMOPFTools.provenance_analysis(working, findings; config=config),
        "preflight" => () -> BMOPFTools.infeasibility_preflight(working, findings),
        "schema" => () -> BMOPFTools.schema_check(working, findings),
        "domain_rules" => () -> BMOPFTools.domain_rules_check(working, findings;
            thresholds=BMOPFTools._domain_thresholds(config)),
        "integrity" => () -> BMOPFTools.integrity_check(working, findings),
        "spec" => () -> BMOPFTools.spec_conformance_check(working, findings),
        "analyze" => () -> analyze(net),
    ]
    # Each pass runs under its own analysis memo, as it would inside `analyze`.
    run(f) = BMOPFTools._with_analysis_memo(f)
    Dict(name => (run(f); @allocated run(f)) for (name, f) in passes)
end

@testset "Profiler pass allocation scales linearly" begin
    small = BMOPFTools._normalize_bmopf!(synthetic_feeder(SCALING_BASE_TRANSFORMERS))
    large = BMOPFTools._normalize_bmopf!(synthetic_feeder(2 * SCALING_BASE_TRANSFORMERS))
    @test length(large["bus"]) == 2 * length(small["bus"]) - 1
    a = _profiler_pass_allocations(small)
    b = _profiler_pass_allocations(large)
    for name in sort!(collect(keys(a)))
        ratio = b[name] / max(a[name], 1)
        if name in KNOWN_SUPERLINEAR_PASSES
            @test_broken ratio <= LINEAR_DOUBLING_BOUND
        else
            @test ratio <= LINEAR_DOUBLING_BOUND
        end
    end
end

# Downstream-load work (edges examined plus sides queried) over every
# transformer, as operational and domain_rules call it. Wall time can grow
# quadratically while allocation stays linear (a rescan that allocates
# nothing), so this counts the work itself.
function _downstream_work(net)
    working = BMOPFTools._with_materialized_roles(net)
    BMOPFTools._with_analysis_memo() do
        BMOPFTools.operational_analysis(working, BMOPFTools.Finding[]; config=BMOPFTools._DEFAULT_CONFIG)
        BMOPFTools.domain_rules_check(working, BMOPFTools.Finding[])
        index = BMOPFTools._memoized(() -> error("downstream index was not built"),
            :transformer_downstream, working)
        index.work[]
    end
end

@testset "Downstream-load work scales linearly" begin
    for parallel in (false, true)
        small = BMOPFTools._normalize_bmopf!(synthetic_feeder(SCALING_BASE_TRANSFORMERS; parallel))
        large = BMOPFTools._normalize_bmopf!(synthetic_feeder(2 * SCALING_BASE_TRANSFORMERS; parallel))
        @test _downstream_work(large) / _downstream_work(small) <= LINEAR_DOUBLING_BOUND
    end
end

@testset "Analysis memo scope" begin
    calls = Ref(0)
    count_call() = (calls[] += 1; [calls[]])
    a = Dict{String,Any}("bus" => Dict{String,Any}())
    b = Dict{String,Any}("bus" => Dict{String,Any}())
    # Outside a run every call recomputes.
    BMOPFTools._memoized(count_call, :probe, a)
    BMOPFTools._memoized(count_call, :probe, a)
    @test calls[] == 2
    calls[] = 0
    BMOPFTools._with_analysis_memo() do
        first_a = BMOPFTools._memoized(count_call, :probe, a)
        @test BMOPFTools._memoized(count_call, :probe, a) === first_a
        # A different dict, even an equal one, is a separate entry.
        @test BMOPFTools._memoized(count_call, :probe, b) !== first_a
        # A nested run shares the outer memo.
        BMOPFTools._with_analysis_memo() do
            @test BMOPFTools._memoized(count_call, :probe, a) === first_a
        end
    end
    @test calls[] == 2
    # The memo closes with the run.
    @test !haskey(task_local_storage(), BMOPFTools._ANALYSIS_MEMO_KEY)
end

# Wall time of the downstream query over a chain of n transformers, where each
# has every later one downstream. Eight times the chain is about 8 times the
# time for one shared search and about 64 times for a traversal per transformer.
# The bound sits between them, three times above linear, so that timer noise and
# cache effects on a shared CI machine do not trip it.
const NESTED_OCTUPLING_BOUND = 24.0

@testset "Nested transformers do not multiply downstream-load time" begin
    function chain(n)
        t(k) = Dict{String,Any}("bus_from" => "b$k", "bus_to" => "b$(k + 1)", "s_rating" => 1e3)
        Dict{String,Any}(
            "bus" => Dict{String,Any}("b$k" => Dict{String,Any}() for k in 1:n+1),
            "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b1")),
            "transformer" => Dict{String,Any}("single_phase" =>
                Dict{String,Any}("t$k" => t(k) for k in 1:n)))
    end
    query(net) = BMOPFTools._with_analysis_memo() do
        for id in keys(net["transformer"]["single_phase"])
            BMOPFTools._transformer_downstream(net, "single_phase", id)
        end
    end
    function best_seconds(n)
        net = chain(n)
        query(net)
        minimum((GC.gc(false); @elapsed query(net)) for _ in 1:7)
    end
    @test best_seconds(8000) / best_seconds(1000) <= NESTED_OCTUPLING_BOUND
end

@testset "A malformed load reaches only the transformers that feed it" begin
    net = BMOPFTools._normalize_bmopf!(synthetic_feeder(3; delta_wye_every=100))
    net["load"]["ld1_1"]["p_nom"] = ["not a number"]
    # Four 2000 W + 500 var loads on lateral 2; the bad load is on lateral 1.
    down(id) = BMOPFTools._transformer_downstream(net, "single_phase", id)
    @test down("sp2").load_va ≈ 4 * hypot(2000.0, 500.0) rtol=RTOL_IDENTITY
    @test isnan(down("sp1").load_va)
end

@testset "Source phase index and direct scan treat malformed records alike" begin
    net = BMOPFTools._normalize_bmopf!(synthetic_feeder(10))
    id = only(keys(net["transformer"]["delta_wye"]))
    xf = net["transformer"]["delta_wye"][id]
    match = Dict{String,Any}("scope" => "transformer:$id", "leadlag" => "lag")
    relations(list) = (net["_meta"]["powerio_source_semantics"] =
        Dict{String,Any}("transformer_phase_relations" => list))
    inside(net) = analyze(net).results[:inventory]["transformer"]["phase_relations"]["delta_wye"][id]["source_preservation"]
    outside(net) = BMOPFTools.transformer_phase_relation(net, "delta_wye", xf)["source_preservation"]
    # A malformed record before or after the match is skipped on both paths.
    for list in (Any[match, nothing], Any[nothing, match], Any[42, "x", match])
        relations(list)
        @test inside(net) == match
        @test outside(net) == match
    end
    # A malformed list, or no matching record, matches nothing on both paths.
    for list in (Dict("not" => "an array"), Any[nothing], Any[Dict{String,Any}("scope" => "transformer:other")])
        relations(list)
        @test inside(net) === outside(net)
        @test BMOPFTools._source_phase_preservation(net, "delta_wye", xf) === nothing
    end
end

# ── Zone-boundary source search (feeder reach) ────────────────────────────────
# Zones joined by single-phase transformers; voltages chosen so the expected
# boundary verdicts and source-side ranges follow by hand from the ratios.

function _reach_zone_net(edges, vnom; sources=Dict{Int,Float64}())
    net = Dict{String,Any}("terminal_conventions" => Dict{String,Any}("phase" => ["1"], "neutral" => ["n"]),
        "bus" => Dict{String,Any}(), "voltage_source" => Dict{String,Any}(),
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}()))
    for z in eachindex(vnom)
        net["bus"]["z$z"] = Dict{String,Any}("terminal_names" => ["1", "n"], "perfectly_grounded_terminals" => ["n"])
    end
    for (k, (a, b, va, vb)) in enumerate(edges)
        net["transformer"]["single_phase"]["t$k"] = Dict{String,Any}("bus_from" => "z$a", "bus_to" => "z$b",
            "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
            "v_nom_from" => va, "v_nom_to" => vb, "s_rating" => 1e5,
            "r_series_from" => 1.0, "r_series_to" => 0.0, "x_series_from" => 1.0, "x_series_to" => 0.0)
    end
    for (z, v) in sources
        net["voltage_source"]["vs$z"] = Dict{String,Any}("bus" => "z$z", "terminal_map" => ["1"],
            "v_magnitude" => [v], "v_angle" => [0.0])
    end
    w = BMOPFTools._with_materialized_roles(BMOPFTools._normalize_bmopf!(net))
    zones = sort(BMOPFTools._galvanic_zones(w); by=minimum)
    ports = BMOPFTools._reach_boundaries(w, zones, BMOPFTools._reach_graph(w, zones).zi)
    # port of transformer k at bus z => (qualification, reason, range)
    Dict((p["id"], p["bus"]) => (p["qualification"], p["reason"], get(p, "source_side_voltage_range", nothing))
         for ps in ports for p in ps if p["kind"] == "transformer")
end

@testset "Zone-boundary source search — closed-form verdicts" begin
    # Star: hub z1 (11 kV/√3) with source, leaves at 230 V.
    vh = 11000 / sqrt(3)
    star = _reach_zone_net([(1, k, vh, 230.0) for k in 2:5], fill(230.0, 5); sources=Dict(1 => vh))
    for k in 2:5
        q, r, range = star[("t$(k-1)", "z$k")]       # leaf side: hub component holds the source
        @test q == "qualified_source_connected_boundary" && r === nothing
        # The range is the source-side (hub) voltage: the source's own magnitude.
        @test range[1] ≈ vh rtol=RTOL_IDENTITY
        @test range[2] ≈ vh rtol=RTOL_IDENTITY
        q, r, _ = star[("t$(k-1)", "z1")]             # hub side: the leaf alone has no source
        @test r == "no_independent_voltage_source_path"
    end
    # Chain z1 — z2 — z3 with the source at z3: z2 is a cut vertex.
    chain = _reach_zone_net([(1, 2, 400.0, 230.0), (2, 3, 230.0, 6350.0)], [400.0, 230.0, 6350.0];
        sources=Dict(3 => 6350.0))
    @test chain[("t1", "z2")][2] == "no_independent_voltage_source_path"   # z1 side has no source
    @test chain[("t2", "z2")][1] == "qualified_source_connected_boundary"  # z3 side holds it
    @test chain[("t1", "z1")][1] == "qualified_source_connected_boundary"  # z2–z3 side holds it
    @test chain[("t1", "z1")][3][1] ≈ 230.0 rtol=RTOL_IDENTITY
    # Triangle with inconsistent ratios (the exact fallback path). The cycle
    # can only be inconsistent if a zone's windings disagree: z1 is 230 V on
    # t1 and 300 V on t3, so any component holding z1 conflicts.
    tri = _reach_zone_net([(1, 2, 230.0, 400.0), (2, 3, 400.0, 6350.0), (3, 1, 6350.0, 300.0)],
        [230.0, 400.0, 6350.0]; sources=Dict(1 => 230.0))
    @test tri[("t1", "z2")][2] == "conflicting_or_incomplete_source_side"  # {z1, z3} without z2
    @test tri[("t1", "z1")][2] == "no_independent_voltage_source_path"     # {z2, z3} without z1
    @test tri[("t2", "z2")][2] == "conflicting_or_incomplete_source_side"  # {z1, z3} without z2
end

@testset "Zone-boundary source search scales linearly" begin
    function reach_alloc(n)
        w = BMOPFTools._with_materialized_roles(BMOPFTools._normalize_bmopf!(synthetic_feeder(n)))
        zones = sort(BMOPFTools._galvanic_zones(w); by=minimum)
        zi = BMOPFTools._reach_graph(w, zones).zi
        BMOPFTools._reach_boundaries(w, zones, zi)
        @allocated BMOPFTools._reach_boundaries(w, zones, zi)
    end
    @test reach_alloc(2 * SCALING_BASE_TRANSFORMERS) / reach_alloc(SCALING_BASE_TRANSFORMERS) <= LINEAR_DOUBLING_BOUND
end

@testset "Direct pass calls use the per-run memo" begin
    # Called on their own (no `analyze`, no memo opened by the caller), the
    # passes still build whole-network indices once: allocation doubles with
    # the network, the memo closes with the call, and results match analyze.
    config = BMOPFTools._DEFAULT_CONFIG
    direct(w) = [
        "operational" => () -> BMOPFTools.operational_analysis(w, BMOPFTools.Finding[]; config=config),
        "domain_rules" => () -> BMOPFTools.domain_rules_check(w, BMOPFTools.Finding[]),
        "provenance" => () -> BMOPFTools.provenance_analysis(w, BMOPFTools.Finding[]; config=config),
        "voltage_levels" => () -> BMOPFTools.voltage_level_analysis(w, BMOPFTools.Finding[]),
    ]
    small = BMOPFTools._with_materialized_roles(BMOPFTools._normalize_bmopf!(synthetic_feeder(SCALING_BASE_TRANSFORMERS)))
    large = BMOPFTools._with_materialized_roles(BMOPFTools._normalize_bmopf!(synthetic_feeder(2 * SCALING_BASE_TRANSFORMERS)))
    for ((name, f_small), (_, f_large)) in zip(direct(small), direct(large))
        f_small(); f_large()
        @test !BMOPFTools._analysis_memo_active()
        @test (@allocated f_large()) / (@allocated f_small()) <= LINEAR_DOUBLING_BOUND
    end
    report = analyze(small)
    @test BMOPFTools.operational_analysis(small, BMOPFTools.Finding[]; config=config) == report.results[:operational]
    @test BMOPFTools.domain_rules_check(small, BMOPFTools.Finding[]) == report.results[:domain_rules]
end

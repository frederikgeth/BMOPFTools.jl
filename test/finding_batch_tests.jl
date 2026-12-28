# Batched Findings, and the shortcuts that keep analysis passes from building
# evidence nobody reads.
#
# What each part is checked against:
#   * a batch: the per-component Findings the same pass returns when called on
#     its own, and a plain Dict with the same records;
#   * the text of a batched Finding: the closed forms of
#     `vvwc_priority_guard_tests.jl` (Pythagoras on the inverter rating);
#   * `_any_below_farthest`: an independent all-pairs shortest path;
#   * the line and switch screen: the connection rules on a role swap.

using JSON3
using Random: MersenneTwister

# Storage one occurrence may take in a batch, without the component id, which
# the network owns. Set by the plan for networks of millions of buses.
const FINDING_BATCH_BYTES = 100

# `n` single-phase inverters, each on its own bus. The curve asks for 60 % of
# the 5 kVA rating at 258 V, so full active power leaves too little room.
function _fb_net(n)
    ids = [lpad(k, 4, '0') for k in 1:n]
    Dict{String,Any}(
        "terminal_conventions" => Dict{String,Any}("phase" => ["a"], "neutral" => ["n"]),
        "bus" => Dict{String,Any}("b$k" => Dict{String,Any}("terminal_names" => ["a", "n"],
            "vpn_min" => [216.2], "vpn_max" => [253.0],
            "v_min" => [200.0], "v_max" => [270.0]) for k in ids),
        "control_profile" => Dict{String,Any}("vv" => Dict{String,Any}("volt_var" =>
            Dict{String,Any}("breakpoints" => [207.0, 220.0, 240.0, 258.0],
                "q_limits" => [-0.6, 0.44], "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX"))),
        "ibr" => Dict{String,Any}("pv$k" => Dict{String,Any}("bus" => "b$k",
            "terminal_map" => ["a", "n"], "topology" => "SINGLE_PHASE", "prime_mover" => "PV",
            "s_max" => [5000.0], "p_min" => [5000.0], "p_max" => [5000.0],
            "control_profile" => "vv") for k in ids))
end

const FB_CODES = ("I.PROV.OVERLAPPING_VOLTAGE_BOUNDS", "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY")
_fb_same(a, b) = (a.severity, a.code, a.section, a.component_type, a.component_id, a.message, a.detail) ==
                 (b.severity, b.code, b.section, b.component_type, b.component_id, b.message, b.detail)

@testset "Batched Findings" begin
    B = BMOPFTools
    passes = ((net, fs) -> provenance_analysis(net, fs), (net, fs) -> domain_rules_check(net, fs))

    @testset "a batch holds what the pass returns on its own" begin
        net = _fb_net(40)
        for (pass, code) in zip(passes, FB_CODES)
            alone = Finding[]; pass(net, alone)
            alone = sort!([f for f in alone if f.code == code]; by=f -> f.component_id)
            @test length(alone) == 40 && allunique(f.component_id for f in alone)

            inside = Finding[]; B._with_finding_batches(() -> pass(net, inside))
            entry = only(f for f in inside if f.code == code)
            batch = B._finding_batch(entry)
            @test batch !== nothing && length(batch) == 40
            rolled, summary = B._consolidate_findings(Finding[entry])
            @test is_rolled_up(only(rolled))
            @test all(splat(_fb_same), zip(expand_findings(rolled), alone))
            @test summary["n_findings_before"] == 40 && summary["n_findings_after"] == 1
            # The same roll-up as from the per-component Findings.
            plain, plain_summary = B._consolidate_findings(alone)
            @test _fb_same(only(rolled), only(plain)) && summary == plain_summary
            @test JSON3.read(JSON3.write(only(rolled).detail)) == JSON3.read(JSON3.write(only(plain).detail))
            # Bytes per occurrence, the component id excluded.
            bytes = Base.summarysize(batch.evidence) + Base.summarysize(batch.order)
            @test bytes / 40 + sizeof(Ptr{Cvoid}) <= FINDING_BATCH_BYTES
        end
    end

    @testset "the text states the closed-form shortfall" begin
        fs = Finding[]; B._with_finding_batches(() -> domain_rules_check(_fb_net(30), fs))
        f = first(expand_findings(B._consolidate_findings([x for x in fs if x.code == FB_CODES[2]])[1]))
        q = 0.6 * 5000.0 * (253.0 - 240.0) / 18.0            # var asked for at 253 V
        coil = only(f.detail["coils"])
        @test coil["excess"] ≈ 5000.0 - sqrt(5000.0^2 - q^2) rtol=RTOL_IDENTITY
        @test coil["witness_V"] == 253.0 && coil["window_V"] == [216.2, 253.0]
        @test occursin("short by $(round(5000.0 - sqrt(5000.0^2 - q^2); sigdigits=4)) W", f.message)
    end

    @testset "a batch can store every limit the capability check names" begin
        rng = MersenneTwister(5); named = Set{Symbol}()
        pick(values...) = rand(rng, values)
        for _ in 1:20_000
            r = B._volt_var_active_interval(pick(-4.0, -1.0, 0.0, 2.0, 5.0), 230.0,
                (pick(-6.0, 0.0, 4.0), pick(-5.0, 1.0, 6.0)), (pick(-3.0, -Inf), pick(3.0, Inf)),
                pick(3.0, 5.0, Inf), pick(0.01, 0.02, Inf), pick(0.0, 0.5, Inf), pick(-1.0, 2.0, Inf))
            r.limit === nothing || push!(named, r.limit)
        end
        @test named == Set(B._VOLT_VAR_LIMITS)
    end

    @testset "threshold, other entries of the code, and severity" begin
        describe(id, x) = ("$id has $x", Dict{String,Any}("x" => x))
        batch(n; code="W.X.A", severity=WARNING) = B._with_finding_batches() do
            only(B._push_batch!(Finding[], severity, code, :provenance, :bus,
                                ["c$k" for k in n:-1:1], collect(n:-1:1), describe))
        end
        cfg(t) = Dict{String,Any}("report" => Dict{String,Any}("rollup_threshold" => t))
        settle(fs, t=25) = B._consolidate_findings(Finding[fs...]; config=cfg(t))[1]
        # At the threshold, or with roll-up off: one Finding each, in pass order.
        @test [f.component_id for f in settle([batch(25)])] == ["c$k" for k in 25:-1:1]
        @test length(settle([batch(40)], 0)) == 40
        @test is_rolled_up(only(settle([batch(26)])))
        # Errors stay per component.
        @test length(settle([batch(40; severity=ERROR)])) == 40
        # Another entry of the same code joins the roll-up.
        extra = Finding(WARNING, "W.X.A", :provenance, :bus, "z", "z", nothing)
        @test only(settle([batch(40), extra])).detail["count"] == 41
        # A code that takes part in subsumption is still matched per component.
        low = Finding(WARNING, "W.DOM.LINE_LOW_IMPEDANCE", :domain_rules, :bus, "c3", "m", nothing)
        out = settle([batch(30; code="I.PROV.LINE_SWITCH_LIKE"), low])
        @test !("c3" in only(f for f in out if is_rolled_up(f)).detail["components"])
        # Nothing to report leaves the list alone.
        @test isempty(B._push_batch!(Finding[], WARNING, "W.X.A", :provenance, :bus,
                                     String[], Int[], describe))
    end

    @testset "the record table reads like a Dict" begin
        describe(id, x) = ("$id/$x", nothing)
        table = B._FindingBatch(["b", "a", "é"], [2, 1, 3], describe)
        plain = Dict{String,Any}(id => Dict{String,Any}("message" => "$id/$x", "detail" => nothing)
                                 for (id, x) in (("a", 1), ("b", 2), ("é", 3)))
        @test table == plain && length(table) == 3
        @test collect(keys(table)) == ["a", "b", "é"]
        @test table["b"] == plain["b"] && haskey(table, "é") && !haskey(table, "c")
        @test get(table, "c", nothing) === nothing && get(table, 1, nothing) === nothing
        @test_throws KeyError table["zz"]
    end
end

@testset "Shortcuts that skip evidence" begin
    B = BMOPFTools

    @testset "electrode against the farthest conductor path" begin
        rng = MersenneTwister(4)
        decided = Set{Bool}()
        for trial in 1:300
            n = rand(rng, 2:12); names = ["n$k" for k in 1:n]
            d = fill(Inf, n, n); foreach(k -> d[k, k] = 0.0, 1:n)
            adj = Dict{String,Vector{Tuple{String,Float64}}}()
            # Trees, meshed graphs and separate parts.
            edges = [(k, rand(rng, 1:k-1)) for k in 2:n if rand(rng) < 0.9]
            append!(edges, [(rand(rng, 1:n), rand(rng, 1:n)) for _ in 1:rand(rng, 0:3)])
            for (a, b) in edges
                a == b && continue
                z = Float64(rand(rng, 0:8))     # integers add exactly in any order
                push!(get!(adj, names[a], Tuple{String,Float64}[]), (names[b], z))
                push!(get!(adj, names[b], Tuple{String,Float64}[]), (names[a], z))
                d[a, b] = d[b, a] = min(d[a, b], z)
            end
            for k in 1:n, i in 1:n, j in 1:n
                d[i, j] = min(d[i, j], d[i, k] + d[k, j])
            end
            farthest(k) = maximum(filter(isfinite, d[k, :]))
            ties = [(names[k], Float64(rand(rng, 0:20))) for k in 1:n if rand(rng) < 0.4]
            expected = any(z < 0.5 * farthest(findfirst(==(b), names)) for (b, z) in ties)
            @test B._any_below_farthest(adj, ties, 0.5) == expected
            push!(decided, expected)
        end
        @test decided == Set([true, false])
    end

    @testset "a branch is skipped only when it satisfies every rule" begin
        net = Dict{String,Any}(
            "terminal_conventions" => Dict{String,Any}("phase" => ["a", "b"], "neutral" => ["n"]),
            "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => ["a", "b", "n", "x"])
                                      for b in ("1", "2")))
        function skipped(f, t; bus="2")
            net["line"] = Dict{String,Any}("l" => Dict{String,Any}(
                "bus_from" => "1", "bus_to" => bus, "terminal_map_from" => f, "terminal_map_to" => t))
            tables = B._topology_tables(net)
            B._connects_equal_roles(tables, B._plain_nodes(tables, B._index_roles(net)), :line, tables.line, 1)
        end
        @test skipped(["a", "n"], ["a", "n"]) && skipped(["a", "b"], ["b", "a"])
        @test !skipped(["a", "n"], ["n", "a"])             # a phase joined to a neutral
        @test !skipped(["a", "n"], ["a"])                  # unequal length
        @test !skipped(["a", "a"], ["a", "b"])             # repeated terminal
        @test !skipped(["a", "x"], ["a", "x"])             # a label without a role
        @test !skipped(["a"], ["z"]) && !skipped(["a"], ["a"]; bus="3")
        @test !skipped(String[], String[]) && !skipped("a", ["a"]) && !skipped(nothing, nothing)
    end

    @testset "terminal-usage witnesses follow the escaped path" begin
        # "~" and "/" are escaped in a path, and "-" sorts before "/".
        ids = ["a", "a-b", "a/b", "a~b", "ab", "A"]
        net = Dict{String,Any}(
            "terminal_conventions" => Dict{String,Any}("phase" => ["p"], "neutral" => ["n"]),
            "bus" => Dict{String,Any}(id => Dict{String,Any}("terminal_names" => ["p", "n"]) for id in ids))
        escaped(id) = replace(id, "~" => "~0", "/" => "~1")
        paths = sort!(["/bus/$(escaped(id))/terminal_names/$k" for id in ids for k in 0:1])
        for limit in (1, 5, 12, 20)
            result = B._check_terminal_conventions(net, Finding[], Ref(0); witness_limit=limit)
            @test [w["path"] for w in result["usage_witnesses"]] == first(paths, limit)
        end
    end

    @testset "the case fingerprint is that of JSON3's text" begin
        # Shortcuts for plain strings and numbers must write what JSON3 writes.
        for x in ("plain", "a/b", "quote\"", "back\\slash", "tab\t", "é", "", 1, -7, true, false,
                  nothing, 0.1, 1.0e-7, 123456.789, 1 / 3)
            @test sprint(B._spatial_review_canonical, x) == JSON3.write(x)
        end
        @test sprint(B._spatial_review_canonical, 2.0^70) == string(big(2)^70)
        @test sprint(B._spatial_review_canonical, -0.0) == "0"
    end
end

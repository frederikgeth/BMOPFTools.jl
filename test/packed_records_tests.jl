# Packed record lists: what a report returns must equal what the pass computed,
# in content and in the type of every value. The originals are the oracle: plain
# dictionaries built here, or returned by a pass that is called on its own.

using JSON3
using Random: MersenneTwister

@isdefined(synthetic_feeder) || include("synthetic_feeder.jl")

# Equal content and equal types, all the way down.
_pr_same(a, b) = typeof(a) == typeof(b) && isequal(a, b)
_pr_same(a::Dict, b::Dict) = typeof(a) == typeof(b) && length(a) == length(b) &&
    all(haskey(b, k) && _pr_same(v, b[k]) for (k, v) in a)
_pr_same(a::Vector, b::Vector) = typeof(a) == typeof(b) && length(a) == length(b) &&
    all(splat(_pr_same), zip(a, b))

function _pr_random(rng, depth)
    k = rand(rng, 1:(depth == 0 ? 10 : 15))
    k == 1 && return nothing
    k == 2 && return rand(rng, Bool)
    k == 3 && return rand(rng, (0, 1, -1, 2^28 - 1, 2^28, typemax(Int), typemin(Int)))
    k == 4 && return rand(rng, (0.0, -0.0, 0.1, Inf, -Inf, NaN, floatmin(), 5.0))
    k <= 7 && return rand(rng, ("", "a", "bus", "é/~", "n"))
    k == 8 && return rand(rng, (:a, :b))
    k == 9 && return rand(rng, (("a", 1), missing, 1.5f0, Int32(3), 'c', SubString("abc", 2)))
    k == 10 && return rand(rng, (String[], ["a", "n"], [1.0, NaN], [1, 2], Any[], [true], Union{Nothing,Float64}[nothing, 1.0]))
    k <= 12 && return Any[_pr_random(rng, depth - 1) for _ in 1:rand(rng, 0:4)]
    k == 13 && return Dict{String,Int}("n$i" => i for i in 1:rand(rng, 0:3))
    k == 14 && return Dict("x" => rand(rng), "y" => 1.0)
    Dict{String,Any}(string(c) => _pr_random(rng, depth - 1) for c in rand(rng, "abcdef", rand(rng, 0:5)))
end

@testset "Packed record lists" begin
    B = BMOPFTools

    @testset "random nested records come back unchanged" begin
        rng = MersenneTwister(7)
        for _ in 1:200
            records = [Dict{String,Any}("id" => "r$k", "v" => _pr_random(rng, 3), "w" => _pr_random(rng, 2))
                       for k in 1:rand(rng, 0:12)]
            append!(records, records[1:min(end, 3)])        # whole records repeated
            packed = B._PackedRecords(records)
            @test length(packed) == length(records) && all(splat(_pr_same), zip(packed, records))
            table = Dict{String,Any}(string(k) => r for (k, r) in enumerate(records))
            @test _pr_same(copy(B._PackedTable(table)), table)
        end
    end

    @testset "a hash collision does not merge different records" begin
        writer = B._PackWriter()
        B._pack!(writer, Dict{String,Any}("a" => 1))
        # Pretend the hash of the second record belongs to the first.
        second = B._PackWriter(); B._pack!(second, Dict{String,Any}("a" => 1)); empty!(second.store.words)
        B._pack!(second, Dict{String,Any}("a" => 2))
        writer.container_at[hash(second.store.words)] = 1
        at = length(writer.store.words) + 1
        B._pack!(writer, Dict{String,Any}("a" => 2))
        @test first(B._unpack(writer.store, at)) == Dict{String,Any}("a" => 2)
    end

    @testset "reads like the list and the dictionary it replaces" begin
        records = [Dict{String,Any}("bus" => "b$k", "z" => 0.5k) for k in 1:4]
        packed = B._PackedRecords(records)
        @test packed == records && packed[end] == records[end] && packed[2:3] == records[2:3]
        @test filter(r -> r["z"] > 1, packed) == records[3:4]
        @test JSON3.read(JSON3.write(packed)) == JSON3.read(JSON3.write(records))
        @test isempty(B._PackedRecords(Dict{String,Any}[]))
        @test_throws BoundsError packed[5]
        table = B._PackedTable(Dict{String,Any}("y" => records[2], "x" => records[1]))
        @test collect(keys(table)) == ["x", "y"] && table["x"] == records[1]
        @test haskey(table, "y") && !haskey(table, "z") && get(table, "z", 1) == 1 && get(table, 3, 1) == 1
        @test get(() -> 7, table, "z") == 7 && get(() -> 7, table, "x") == records[1]
        @test_throws KeyError table["z"]
        # Reading gives a new record; the list itself cannot be changed.
        packed[1]["bus"] = "changed"
        @test packed[1]["bus"] == "b1"
        @test_throws Exception packed[1] = records[2]
        # This also holds for values of an unusual type.
        sets = B._PackedRecords([Dict{String,Any}("s" => Set([1]))])
        push!(sets[1]["s"], 2)
        @test sets[1]["s"] == Set([1])
        # A copy is an ordinary list whose records can be changed.
        edit = copy(packed); edit[1]["bus"] = "changed"
        @test edit isa Vector && edit[1]["bus"] == "changed" && packed[1]["bus"] == "b1"
        # A deep copy keeps its type, also inside other containers.
        nested = Dict{String,Any}("in" => Any[packed, table])
        @test deepcopy(nested) == nested && deepcopy(packed) isa B._PackedRecords
    end

    @testset "analyze packs what the passes return on their own" begin
        fixture(parts...) = parse_bmopf(joinpath(@__DIR__, "data", parts...))
        nets = [synthetic_feeder(30),
                JSON3.read(read(joinpath(@__DIR__, "data", "spatial_review_identity_triangle.json"), String), Dict{String,Any}),
                fixture("transformer_interoperability", "wye_delta.json")]
        seen = Dict{String,Int}()
        for net in nets
            net = B._with_materialized_roles(net)
            results = redirect_stderr(() -> analyze(net), devnull).results
            alone(pass) = redirect_stderr(() -> pass(net, Finding[]), devnull)
            relations(r) = r["transformer"]["phase_relations"]
            review(r) = get(get(r, "spatial", Dict()), "cleanup_review", Dict())
            lists = (
                "points" => (results[:provenance]["earth_points"]["points"],
                             alone(provenance_analysis)["earth_points"]["points"]),
                "transitions" => (results[:voltage_levels]["transformer_transitions"],
                                  alone(voltage_level_analysis)["transformer_transitions"]),
                (key => (get(review(results[:connectivity]), key, []),
                         get(review(alone(connectivity_analysis)), key, [])) for key in ("items", "locations"))...)
            for (name, (packed, plain)) in lists
                isempty(plain) && continue
                @test packed isa B._PackedRecords && !(plain isa B._PackedRecords)
                @test length(packed) == length(plain) && all(splat(_pr_same), zip(packed, plain))
                seen[name] = get(seen, name, 0) + length(plain)
            end
            for (subtype, plain) in relations(alone(inventory_analysis))
                packed = relations(results[:inventory])[subtype]
                @test packed isa B._PackedTable && _pr_same(copy(packed), plain)
                seen["relations"] = get(seen, "relations", 0) + length(plain)
            end
        end
        # Every list was compared on at least one case.
        @test all(name -> get(seen, name, 0) > 0, ("points", "transitions", "relations", "items", "locations"))
    end

    @testset "review decisions apply to the packed review of a report" begin
        net = JSON3.read(read(joinpath(@__DIR__, "data", "spatial_review_identity_triangle.json"), String), Dict{String,Any})
        review = redirect_stderr(() -> analyze(net), devnull).results[:connectivity]["spatial"]["cleanup_review"]
        id = first(review["items"])["item_id"]
        decision = spatial_review_decision(review, id; disposition="deferred", reviewer="synthetic-reviewer",
            recorded_at="2026-12-28T01:00:00Z", rationale="Synthetic case")
        reviewed = apply_spatial_review(review, [decision])
        state(r) = only(i for i in r["items"] if i["item_id"] == id)["review"]["disposition"]
        @test state(reviewed) == "deferred" && state(review) == "unreviewed"
    end

    @testset "size grows with what differs between records" begin
        constant = Dict{String,Any}("note" => "the same text in every record", "refs" => ["a", "b", "c"],
                                    "flags" => Dict{String,Any}("x" => true, "y" => nothing))
        records = [merge(deepcopy(constant), Dict{String,Any}("k" => k)) for k in 1:1000]
        store = B._PackedRecords(records).store
        # dictionary head, note, reference to refs, reference to flags, k
        @test length(store.words) <= 5 * 1000 + 20
        @test length(store.texts) == 4 && length(store.shapes) == 2
    end
end

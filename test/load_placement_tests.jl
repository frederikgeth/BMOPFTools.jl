# Loads on too few buses (src/analysis/load_placement.jl). The networks are built
# from a drawing of how many customers each service end holds, so every expected
# count is read off that drawing; the binomial tail is compared with an exact sum
# of rational numbers, and the pairing with a search over all assignments.
using Test, BMOPFTools, JSON3, Random

module LoadPlacementFixtures
using BMOPFTools

const LEVELS = ("I.PROV.LOAD_PLACEMENT", "I.PROV.LOAD_SHARED_BUSES",
    "I.PROV.LOAD_RESOLUTION_MIXED", "W.PROV.LOAD_PLACEMENT_UNASSESSED")

"Phase and neutral labels of a two-wire service, in the order of the case."
Base.@kwdef struct Labels
    phase::String = "1"
    neutral::String = "n"
    neutral_first::Bool = false
    conventions::Bool = true
end
wires(l::Labels) = l.neutral_first ? [l.neutral, l.phase] : [l.phase, l.neutral]

function case(labels=Labels())
    code() = Dict{String,Any}("R_series_1_1" => 1e-3, "R_series_2_2" => 1e-3, "X_series_1_1" => 1e-3, "X_series_2_2" => 1e-3)
    net = Dict{String,Any}(k => Dict{String,Any}() for k in ("bus", "line", "switch", "load", "shunt", "generator"))
    net["linecode"] = Dict{String,Any}(c => code() for c in ("main", "service", "light"))
    net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}())
    labels.conventions && (net["terminal_conventions"] =
        Dict{String,Any}("phase" => ["1", "2", "3"], "neutral" => [labels.neutral]))
    bus!(net, "mv", labels)
    net["bus"]["mv"]["perfectly_grounded_terminals"] = [labels.neutral]
    net["voltage_source"] = Dict{String,Any}("grid" => Dict{String,Any}("bus" => "mv",
        "terminal_map" => [labels.phase], "v_magnitude" => [6350.0], "v_angle" => [0.0]))
    net
end
bus!(net, b, labels) = get!(() -> Dict{String,Any}("terminal_names" => wires(labels)), net["bus"], b)
function line!(net, a, b, len, labels; code="service", id="$a-$b")
    bus!(net, a, labels); bus!(net, b, labels)
    net["line"][id] = Dict{String,Any}("bus_from" => a, "bus_to" => b, "length" => Float64(len), "linecode" => code,
        "terminal_map_from" => wires(labels), "terminal_map_to" => wires(labels))
end
function load!(net, b, k, labels; map=[labels.phase, labels.neutral], p=1000.0)
    net["load"]["load $b #$k"] = Dict{String,Any}("bus" => b, "terminal_map" => map,
        "configuration" => "SINGLE_PHASE", "p_nom" => [p], "q_nom" => [0.0])
end
loads!(net, b, n, labels) = foreach(k -> load!(net, b, k, labels), 1:n)
function transformer!(net, id, to, labels)
    bus!(net, to, labels)
    net["transformer"]["single_phase"][id] = Dict{String,Any}("bus_from" => "mv", "bus_to" => to,
        "terminal_map_from" => [labels.phase, labels.neutral], "terminal_map_to" => [labels.phase, labels.neutral],
        "v_nom_from" => 6350.0, "v_nom_to" => 230.0, "s_rating" => 1e5)
end

const SERVICE_M = 12.0
const MAIN_M = 100.0

"""
One low-voltage area: a busbar and a main of `length(junctions)` junctions 100 m
apart. `junctions[j]` lists the customers at each 12 m service of junction `j`, so
two ends of one junction are 24 m apart, and ends of two junctions more than
100 m. With two or more services at a junction the usual spacing is 24 m and the
search radius 72 m: a bus pairs with empty ends of its own junction only.
`mains[j]` puts customers on the junction itself.
"""
function area!(net, k, junctions; labels=Labels(), mains=zeros(Int, length(junctions)),
               main_m=MAIN_M, service_m=SERVICE_M)
    transformer!(net, "T$k", "a$k", labels)
    before = "a$k"
    for (j, services) in enumerate(junctions)
        here = "a$k.j$j"
        line!(net, before, here, main_m, labels; code="main")
        loads!(net, here, mains[j], labels)
        for (s, n) in enumerate(services)
            line!(net, here, "$here.s$s", service_m, labels)
            loads!(net, "$here.s$s", n, labels)
        end
        before = here
    end
    net
end

"Network of areas with five junctions each, four services per junction."
function network(junctions; labels=Labels(), kw...)
    net = case(labels)
    for (k, part) in enumerate(Iterators.partition(junctions, 5))
        area!(net, k, collect(part); labels, kw...)
    end
    net
end

"Junctions of four services with one customer each, at the first `moved` of which one customer moved to the next service."
piled(n_junctions, moved) = [j <= moved ? [2, 0, 1, 1] : [1, 1, 1, 1] for j in 1:n_junctions]

function placement(net; settings...)
    config = Dict{String,Any}("provenance" => Dict{String,Any}("load_placement" =>
        Dict{String,Any}(string(k) => v for (k, v) in settings)))
    working = BMOPFTools._with_materialized_roles(net)
    findings = Finding[]
    levels = voltage_level_analysis(working, Finding[])
    result = service_area_analysis(working, findings; voltage_levels=levels, config)["load_placement"]
    (; result, findings=filter(f -> f.code in LEVELS, findings))
end
codes(x) = sort([f.code for f in x.findings])
finding(x, code) = only(f for f in x.findings if f.code == code)
test_of(x, statistic) = only(t for t in x.result["tests"] if t["statistic"] == statistic)

"Upper binomial tail as an exact sum of rational numbers."
function exact_tail(n, total, share::Rational)
    s = big(share)
    sum((binomial(big(total), big(k)) * s^k * (1 - s)^(total - k) for k in n:total); init=big(0) // 1)
end
"Smallest count above `share` of `total` at level `level`."
critical(total, share; level=1 // 100) = findfirst(n -> exact_tail(n, total, share) <= level, 1:total)

"Rename every bus and component, and insert the records in another order."
function renamed(net, seed)
    rng = MersenneTwisterLike(seed)
    out = deepcopy(net)
    names = shuffled(rng, collect(keys(net["bus"])))
    new = Dict(b => "x" * lpad(string(i), 5, '0') for (i, b) in enumerate(names))
    out["bus"] = Dict{String,Any}(new[b] => deepcopy(net["bus"][b]) for b in names)
    rename!(d) = for key in ("bus", "bus_from", "bus_to")
        haskey(d, key) && (d[key] = new[d[key]])
    end
    for kind in ("line", "switch", "load", "shunt", "generator", "voltage_source")
        ids = shuffled(rng, collect(keys(net[kind])))
        out[kind] = Dict{String,Any}()
        for (i, id) in enumerate(ids)
            d = deepcopy(net[kind][id]); rename!(d)
            if kind == "line" && isodd(i)
                d["bus_from"], d["bus_to"] = d["bus_to"], d["bus_from"]
            end
            out[kind]["$kind$i"] = d
        end
    end
    foreach(rename!, values(out["transformer"]["single_phase"]))
    out, new
end
using Random: MersenneTwister, shuffle
MersenneTwisterLike(seed) = MersenneTwister(seed)
shuffled(rng, v) = shuffle(rng, sort(v))
end

using .LoadPlacementFixtures: LoadPlacementFixtures
const LPF = LoadPlacementFixtures
const I_PLACEMENT = "I.PROV.LOAD_PLACEMENT"
const I_SHARED = "I.PROV.LOAD_SHARED_BUSES"
const I_MIXED = "I.PROV.LOAD_RESOLUTION_MIXED"
const W_UNASSESSED = "W.PROV.LOAD_PLACEMENT_UNASSESSED"

# The package evaluates an incomplete beta function where the test adds up to a
# few hundred rational terms; the difference is rounding in that function.
const BINOMIAL_RTOL = 1e-10
# Four times the services: 4 when the work is linear, 16 when it is quadratic.
const STAR_WORK_BOUND = 5
# Twice the areas: 2 when the memory is linear, up to 4 when it is quadratic. The rest is
# for growing vectors.
const AREA_DOUBLING_BOUND = 2.5

@testset "Load placement" begin
    @testset "Binomial tail against the exact sum" begin
        for share in (3 // 50, 9 // 100, 1 // 20), total in (5, 100, 137, 400), n in (0, 1, 5, total ÷ 20, total ÷ 10, total)
            @test isapprox(BMOPFTools._binomial_tail(n, total, Float64(share)),
                Float64(LPF.exact_tail(n, total, share)); rtol=BINOMIAL_RTOL)
        end
        @test BMOPFTools._binomial_tail(11, 10, 0.06) == 0
        @test BMOPFTools._binomial_tail(1, 10, 0.0) == 0
        # Two hand-computed values: one success in one trial, and all of three.
        @test BMOPFTools._binomial_tail(1, 1, 0.06) ≈ 0.06
        @test BMOPFTools._binomial_tail(3, 3, 0.5) ≈ 0.125
    end

    @testset "Largest pairing against all assignments" begin
        # Every way to give each bus one of its candidates or none.
        best(c, used=Int[]) = isempty(c) ? 0 : max(best(c[2:end], used),
            maximum((1 + best(c[2:end], [used; e]) for e in c[1] if !(e in used)); init=0))
        rng = MersenneTwister(20261228)
        for _ in 1:300
            n_ends = rand(rng, 1:5)
            candidates = [shuffle(rng, collect(1:n_ends))[1:rand(rng, 0:min(3, n_ends))] for _ in 1:rand(rng, 1:6)]
            end_of = BMOPFTools._largest_pairing(candidates, n_ends, Ref(0))
            used = filter(!=(0), end_of)
            @test length(used) == best(candidates)
            @test allunique(used)
            @test all(e == 0 || e in c for (e, c) in zip(end_of, candidates))
        end
    end

    @testset "Correct placement" begin
        x = LPF.placement(LPF.network(LPF.piled(40, 0)))
        r = x.result
        @test r["status"] == "assessed" && r["exceeds_reference"] === false
        @test (r["n_load_buses"], r["n_customers"], r["n_service_ends"], r["n_empty_service_ends"]) == (160, 160, 160, 0)
        @test (r["n_shared_buses"], r["n_paired_buses"]) == (0, 0)
        @test r["end_spacing_m"] == 24.0 && r["search_radius_m"] == 72.0
        @test r["n_areas"]["customer"] == 8
        @test isempty(x.findings)
    end

    @testset "Piling around the limit" begin
        # 40 junctions, 160 customers. Moving m of them leaves 160 - m load buses,
        # m of them with two customers and an empty end 24 m away.
        raised(m) = LPF.exact_tail(m, 160 - m, 3 // 50) <= 1 // 100
        limit = findfirst(raised, 1:40)
        @test 5 < limit < 40
        for m in (1, limit - 1, limit, limit + 1, 40)
            x = LPF.placement(LPF.network(LPF.piled(40, m)))
            r = x.result
            @test (r["n_load_buses"], r["n_shared_buses"], r["n_paired_buses"]) == (160 - m, m, m)
            t = LPF.test_of(x, "paired_shared_buses")
            @test isapprox(t["p_value"], Float64(LPF.exact_tail(m, 160 - m, 3 // 50)); rtol=BINOMIAL_RTOL)
            @test (I_PLACEMENT in LPF.codes(x)) == r["exceeds_reference"] == (m >= limit)
            @test !(I_SHARED in LPF.codes(x))      # every shared bus has a free end
        end
        x = LPF.placement(LPF.network(LPF.piled(40, 40)))
        f = LPF.finding(x, I_PLACEMENT)
        @test f.severity == INFO && f.section == :provenance && f.component_id === nothing
        d = f.detail
        @test d["general_limits_assumed"] && d["profile"] == "general" && d["significance_level"] == 0.01
        @test d["tests"][1]["reference_share"] == 0.06 && d["tests"][2]["reference_share"] == 0.09
        @test d["tests"][1]["share"] == 40 / 120
        @test length(d["areas"]) == 8 == d["n_areas_with_buses"]
        a = first(d["areas"])
        @test a["transformers"] == ["T1"] && a["n_paired_buses"] == 5 == length(a["buses"])
        for e in a["buses"]
            @test e["n_customers"] == 2 && e["distance_m"] == 24.0
            @test endswith(e["bus"], ".s1") && e["free_end"] == replace(e["bus"], ".s1" => ".s2")
        end
    end

    @testset "Evidence lists are bounded" begin
        # 30 areas of 15 junctions, all piled: 15 pairs in each area.
        net = LPF.case()
        for k in 1:30; LPF.area!(net, k, LPF.piled(15, 15)); end
        d = LPF.finding(LPF.placement(net), I_PLACEMENT).detail
        @test length(d["areas"]) == 20 == d["areas_limit"] && d["n_areas_with_buses"] == 30
        @test all(a -> length(a["buses"]) == 10 && a["n_buses_listed_from"] == 15, d["areas"])
        @test d["n_paired_buses"] == 450
    end

    @testset "Loads on the mains" begin
        # One customer moved from an end to its junction: no bus is shared, and
        # the junction pairs with the end that is left empty. No more than three of
        # the five junctions of an area get a load: with one at every junction the
        # area counts as one that is loaded at every bus.
        function mains_case(m)
            net = LPF.case()
            for k in 1:8
                moved = [j <= 3 && 3(k - 1) + j <= m for j in 1:5]
                LPF.area!(net, k, [x ? [0, 1, 1, 1] : [1, 1, 1, 1] for x in moved]; mains=Int.(moved))
            end
            net
        end
        mains(m) = LPF.placement(mains_case(m))
        limit = LPF.critical(160, 9 // 100)
        for (m, raised) in ((limit - 1, false), (limit, true))
            x = mains(m)
            @test LPF.test_of(x, "paired_shared_buses")["n"] == 0
            @test LPF.test_of(x, "paired_shared_or_mains_buses")["n"] == m
            @test x.result["n_load_buses"] == 160
            @test LPF.codes(x) == (raised ? [I_PLACEMENT] : String[])
        end
        every = LPF.case()
        for k in 1:8; LPF.area!(every, k, fill([0, 1, 1, 1], 5); mains=ones(Int, 5)); end
        x = LPF.placement(every)
        @test x.result["n_areas"]["every_bus"] == 8 && isempty(x.findings)
        e = first(first(LPF.finding(mains(limit), I_PLACEMENT).detail["areas"])["buses"])
        @test e["n_customers"] == 1 && e["distance_m"] == 12.0
        # The report line gives the count that is above its limit.
        line = sprint(io -> BMOPFTools.render_markdown(analyze(mains_case(limit)), io))
        @test occursin("$limit shared or on the mains with a free service end nearby", line)
        @test occursin("limit 9.0 %", line)
    end

    @testset "Confounders" begin
        # Flats: six customers at one end in every tenth, and no empty end.
        flats = [[j % 5 == 0 ? 6 : 1, 1, 1, 1] for j in 1:50]
        x = LPF.placement(LPF.network(flats))
        @test (x.result["n_shared_buses"], x.result["n_paired_buses"]) == (10, 0) && isempty(x.findings)
        # Vacant ends without a shared bus.
        vacant = [[j % 2 == 0 ? 0 : 1, 1, 1, 1] for j in 1:50]
        x = LPF.placement(LPF.network(vacant))
        @test (x.result["n_empty_service_ends"], x.result["n_paired_buses"]) == (25, 0) && isempty(x.findings)
        # Street lights: a stub beside each block of flats, of its own line code
        # or short, is not a free service end.
        for (code, len) in (("light", 12.0), ("service", 1.9))
            net = LPF.network(fill([6, 1, 1, 1], 50))
            for b in [b for b in keys(net["bus"]) if occursin(r"\.j\d+$", b)]
                LPF.line!(net, b, "$b.light", len, LPF.Labels(); code)
            end
            x = LPF.placement(net)
            @test (x.result["n_shared_buses"], x.result["n_empty_service_ends"], x.result["n_paired_buses"]) == (50, 0, 0)
            @test LPF.codes(x) == [I_SHARED]
        end
        # Looped services: the second house hangs from the first.
        net = LPF.network(fill([1, 1, 1, 1], 40))
        for b in [b for b in keys(net["bus"]) if endswith(b, ".s1")]
            LPF.line!(net, b, "$b.next", 8, LPF.Labels()); LPF.loads!(net, "$b.next", 1, LPF.Labels())
        end
        x = LPF.placement(net)
        @test (x.result["n_load_buses"], x.result["n_empty_service_ends"]) == (200, 0) && isempty(x.findings)
        # An ordinary mix: 5 flats and 20 vacant ends in 200 connections, side by
        # side in the worst case. The five pairs are below the limit.
        mixed = [j <= 5 ? [6, 0, 1, 1] : j <= 20 ? [0, 1, 1, 1] : [1, 1, 1, 1] for j in 1:50]
        x = LPF.placement(LPF.network(mixed))
        @test x.result["n_paired_buses"] == 5 && isempty(x.findings)
    end

    @testset "Looped services in a dense street" begin
        # Two services of 5 m per junction and 8 m between junctions, so that the
        # usual spacing is 10 m and a bus reaches the ends of the next junction (18 m).
        # Ten junctions with the design's ordinary rates: of 20 connections, one is a
        # block of flats and two are vacant, and one of ten pairs is looped. A
        # looped pair has one end; one vacant end is next to it, one next to the flats.
        block = [[1, 1], [2], [1, 0], [1, 1], [1, 1], [1, 1], [6, 1], [1, 0], [1, 1], [1, 1]]
        net = LPF.case()
        for k in 1:5; LPF.area!(net, k, [block; block]; main_m=8.0, service_m=5.0); end
        x = LPF.placement(net); r = x.result
        @test (r["end_spacing_m"], r["search_radius_m"]) == (10.0, 30.0)
        # 17 load buses per block: two hold several customers and reach an empty end.
        @test (r["n_load_buses"], r["n_shared_buses"], r["n_two_customer_ends"]) == (170, 20, 10)
        limit = LPF.critical(170, 6 // 100)
        @test r["n_paired_buses"] + r["n_buses_taken_as_looped"] == 20 >= limit   # raised before
        @test r["n_paired_buses"] == 10 < limit                                    # the flats alone
        @test r["n_shared_buses_without_free_end"] == 0 && isempty(x.findings)
        # Two customers at an end count when the empty end leaves the same junction ...
        beside = LPF.placement(LPF.network(fill([2, 0, 1, 1], 40))).result
        @test (beside["n_paired_buses"], beside["n_buses_taken_as_looped"]) == (40, 0)
        # ... three count wherever it is, and so do two on the mains.
        street(n; mains=0) = (net = LPF.case(); for k in 1:4
            LPF.area!(net, k, repeat([[1, 1], n == 0 ? [1] : [n], [1, 0], [1, 1]], 5);
                mains=repeat([0, mains, 0, 0], 5), main_m=8.0, service_m=5.0); end; LPF.placement(net).result)
        @test [street(2)[k] for k in ("n_paired_buses", "n_buses_taken_as_looped")] == [0, 20]
        @test [street(3)[k] for k in ("n_paired_buses", "n_buses_taken_as_looped")] == [20, 0]
        @test [street(0; mains=2)[k] for k in ("n_paired_buses", "n_buses_taken_as_looped")] == [20, 0]
    end

    @testset "Production stored as a load" begin
        # A customer in every junction has a second record, beside a vacant end.
        function second(p; map=["1", "n"])
            net = LPF.network(fill([1, 0, 1, 1], 40))
            for b in collect(keys(net["bus"])); endswith(b, ".s1") && LPF.load!(net, b, "second", LPF.Labels(); map, p); end
            LPF.placement(net)
        end
        x = second(-3000.0)
        @test (x.result["n_customers"], x.result["n_shared_buses"]) == (120, 0) && isempty(x.findings)
        # A second consumption, or production on other terminals, counts as a customer.
        for y in (second(3000.0), second(-3000.0; map=["n", "2"]))
            @test (y.result["n_customers"], y.result["n_paired_buses"]) == (160, 40) && LPF.codes(y) == [I_PLACEMENT]
        end
        # Production alone is one customer.
        alone = LPF.network(fill([1, 1, 1, 1], 40))
        foreach(l -> l["p_nom"] = [-1000.0], values(alone["load"]))
        @test LPF.placement(alone).result["n_customers"] == 160
    end

    @testset "Lengths in kilometers" begin
        net = LPF.network(LPF.piled(40, 40))
        foreach(l -> l["length"] /= 1000, values(net["line"]))
        x = LPF.placement(net)
        @test (x.result["status"], x.result["reason"]) == ("indeterminate", "implausible_line_lengths")
        # Per area 5 mains and 20 services in km, and 15 load points.
        @test x.result["line_length_per_load_point_m"] ≈ (5 * 0.1 + 20 * 0.012) / 14
        @test LPF.codes(x) == [W_UNASSESSED]
        # Too few load points to be assessed: nothing to report.
        small = LPF.network(LPF.piled(5, 0))
        foreach(l -> l["length"] /= 1000, values(small["line"]))
        @test LPF.placement(small).result["status"] == "inapplicable"
    end

    @testset "Region" begin
        two = LPF.network(LPF.piled(40, 40))                              # two customers on a bus
        for region in ("GB", "UK", "GB-NGED", "gb", " uk ", "gb-nged")
            x = LPF.placement(two; region)
            @test (x.result["profile"], x.result["customers_per_connection"]) == ("looped_services", 2)
            @test x.result["n_shared_buses"] == 0 && isempty(x.findings)
            @test only(x.result["tests"])["reference_share"] == 0.05
        end
        three = LPF.network(fill([3, 0, 1, 1], 60))                       # three customers on a bus
        x = LPF.placement(three; region="GB")
        @test x.result["n_paired_buses"] == 60 && I_PLACEMENT in LPF.codes(x)
        x = LPF.placement(two; region="AU")
        f = LPF.finding(x, I_PLACEMENT)
        @test f.detail["general_limits_assumed"] === false && f.detail["region"] == "AU"
        @test f.message != LPF.finding(LPF.placement(two), I_PLACEMENT).message
        @test_throws ArgumentError LPF.placement(two; region="Britain")
        lower = load_config(); lower["provenance"]["load_placement"]["region"] = "gb"
        @test analyze(two; config=lower).results[:service_areas]["load_placement"]["profile"] == "looped_services"
        # A name instead of a code is refused when the file is read.
        mktempdir() do dir
            path = joinpath(dir, "config.toml")
            write(path, "[provenance.load_placement]\nregion = \"Britain\"\n")
            @test_throws ArgumentError load_config(path)
            write(path, "[provenance.load_placement]\nregion = \"gb\"\n")
            @test load_config(path)["provenance"]["load_placement"]["region"] == "gb"
        end
    end

    @testset "Minimum evidence" begin
        # 25 junctions with four load buses each, and one service less.
        # All of their first buses hold two customers and have a free end.
        sites(n) = [j == 1 && n == 99 ? [2, 0, 1, 1] : [2, 0, 1, 1, 1] for j in 1:25]
        for (n, status, reason) in ((99, "inapplicable", "too_few_load_buses"), (100, "assessed", nothing))
            x = LPF.placement(LPF.network(sites(n)))
            @test x.result["n_load_buses"] == n && x.result["n_paired_buses"] == 25
            @test (x.result["status"], x.result["reason"]) == (status, reason)
            @test LPF.codes(x) == (n == 100 ? [I_PLACEMENT] : String[])
        end
        # A limit so low that only the smallest number of pairs matters.
        for (m, codes) in ((4, String[]), (5, [I_PLACEMENT]))
            @test LPF.codes(LPF.placement(LPF.network(LPF.piled(40, m)); reference_share=1e-6)) == codes
        end
        @test_throws ArgumentError LPF.placement(LPF.network(sites(99)); reference_share=1.5)
        @test_throws ArgumentError LPF.placement(LPF.network(sites(99)); radius_min_m=2000.0)
    end

    @testset "Shared buses" begin
        # 200 load buses; 50 of them are 25 %.
        for (flats, codes) in ((49, String[]), (50, [I_SHARED]))
            x = LPF.placement(LPF.network([[j <= flats ? 6 : 1, 1, 1, 1] for j in 1:50]))
            @test x.result["n_load_buses"] == 200 && x.result["n_shared_buses"] == flats
            @test LPF.codes(x) == codes
        end
        # Half of the shared buses have a free end: both Findings, each with its own buses.
        x = LPF.placement(LPF.network([j <= 30 ? [2, 0, 1, 1] : [2, 1, 1, 1] for j in 1:60]))
        @test LPF.codes(x) == [I_PLACEMENT, I_SHARED]
        d = LPF.finding(x, I_SHARED).detail
        @test (d["n_shared_buses"], d["n_shared_buses_without_free_end"]) == (60, 30)
        @test sum(a -> a["n_buses_listed_from"], d["areas"]) == 30
    end

    @testset "Mixed resolution" begin
        # Seven areas of 20 individual customers, and `n` areas with one load at
        # the busbar and `ends` empty ends.
        function mixed(n, ends)
            net = LPF.network(LPF.piled(35, 0))
            for k in 1:n
                LPF.area!(net, 100 + k, [zeros(Int, ends)])
                LPF.loads!(net, "a$(100 + k)", 1, LPF.Labels())
            end
            LPF.placement(net)
        end
        x = mixed(5, 4)                      # 20 of 160 ends: 12.5 %
        @test x.result["n_areas"]["aggregate"] == 5 && x.result["share_of_ends_in_aggregate_areas"] == 20 / 160
        @test LPF.codes(x) == [I_MIXED]
        @test length(LPF.finding(x, I_MIXED).detail["areas"]) == 5
        @test isempty(mixed(4, 6).findings)  # enough ends, one area too few
        x = mixed(5, 3)                      # 15 of 155 ends: 9.7 %
        @test isempty(x.findings) && x.result["share_of_ends_in_aggregate_areas"] == 15 / 155
        # Only aggregate areas: the check does not apply, and says so.
        net = LPF.case()
        for k in 1:120
            LPF.area!(net, k, [[0, 0]]); LPF.loads!(net, "a$k", 1, LPF.Labels())
        end
        x = LPF.placement(net)
        @test (x.result["status"], x.result["reason"]) == ("inapplicable", "no_area_with_individual_customers")
        @test isempty(x.findings)
    end

    @testset "Other networks" begin
        # Medium-voltage loads only.
        net = LPF.case()
        for k in 1:120
            LPF.line!(net, k == 1 ? "mv" : "m$(k-1)", "m$k", 50, LPF.Labels()); LPF.loads!(net, "m$k", 2, LPF.Labels())
        end
        x = LPF.placement(net)
        @test (x.result["status"], x.result["reason"], x.result["n_loads_above_low_voltage"]) ==
              ("inapplicable", "no_low_voltage_load", 240) && isempty(x.findings)
        # One area alone is judged as a network.
        x = LPF.placement(LPF.area!(LPF.case(), 1, LPF.piled(40, 40)))
        @test x.result["n_areas_assessed"] == 1 && LPF.codes(x) == [I_PLACEMENT]
        # A ring main with a load at every junction has no service end.
        net = LPF.case(); LPF.transformer!(net, "T", "r0", LPF.Labels())
        for k in 1:120
            LPF.line!(net, "r$(k-1)", "r$(k % 120)", 30, LPF.Labels()); k < 120 && LPF.loads!(net, "r$k", 2, LPF.Labels())
        end
        x = LPF.placement(net)
        @test x.result["status"] == "inapplicable" && isempty(x.findings)
        # Without voltage levels the caller did not ask for the check.
        r = service_area_analysis(net, Finding[])["load_placement"]
        @test (r["status"], r["reason"]) == ("skipped", "voltage_levels_not_supplied")
        r = LPF.placement(Dict{String,Any}()).result
        @test (r["status"], r["reason"]) == ("inapplicable", "no_low_voltage_load")
    end

    @testset "Terminal order and conventions" begin
        base = LPF.placement(LPF.network(LPF.piled(40, 40))).result
        for labels in (LPF.Labels(neutral_first=true), LPF.Labels(conventions=false),
                       LPF.Labels(neutral="4"), LPF.Labels(neutral="4", neutral_first=true),
                       LPF.Labels(neutral="4", conventions=false))
            net = LPF.network(LPF.piled(40, 40); labels)
            x = LPF.placement(net)
            @test x.result == base && LPF.codes(x) == [I_PLACEMENT]
            # An earth on the neutral of every service end changes nothing where
            # the case says which conductor the neutral is.
            for b in [b for b in keys(net["bus"]) if occursin(r"\.s\d+$", b)]
                net["shunt"]["earth $b"] = Dict{String,Any}("bus" => b, "terminal_map" => [labels.neutral], "G_1_1" => 0.1, "B_1_1" => 0.0)
            end
            x = LPF.placement(net)
            if labels.neutral == "4" && !labels.conventions
                @test (x.result["status"], x.result["reason"]) == ("indeterminate", "undetermined_shunts")
                @test x.result["n_ends_with_undetermined_shunt"] == 40 && x.result["exceeds_reference"] === nothing
                @test LPF.codes(x) == [W_UNASSESSED]
            else
                @test x.result == base && LPF.codes(x) == [I_PLACEMENT]
            end
        end
        # Correct placement does not depend on the role of the shunts.
        labels = LPF.Labels(neutral="4", conventions=false)
        net = LPF.network(vcat(fill([1, 1, 1, 0], 20), fill([1, 1, 1, 1], 30)); labels)
        for b in [b for b in keys(net["bus"]) if occursin(r"\.s\d+$", b)]
            net["shunt"]["earth $b"] = Dict{String,Any}("bus" => b, "terminal_map" => ["4"], "G_1_1" => 0.1, "B_1_1" => 0.0)
        end
        x = LPF.placement(net)
        @test x.result["status"] == "assessed" && isempty(x.findings) && x.result["n_ends_with_undetermined_shunt"] == 20
    end

    @testset "Records that stand for one customer" begin
        labels = LPF.Labels()
        # Three-phase customers stored phase by phase, at one bus in four.
        net = LPF.network(fill([1, 1, 1, 0], 40))
        for b in [b for b in keys(net["bus"]) if endswith(b, ".s1")]
            for (k, phase) in enumerate(("2", "3")); LPF.load!(net, b, 10 + k, labels; map=[phase, "n"]); end
        end
        @test LPF.placement(net).result["n_shared_buses"] == 0
        # Unequal powers are three customers.
        for (id, l) in net["load"]; endswith(id, "#11") && (l["p_nom"] = [1500.0]); end
        @test LPF.placement(net).result["n_shared_buses"] == 40
        # Two records on most buses, as consumption and production, are one customer.
        x = LPF.placement(LPF.network(fill([2, 2, 2, 0], 40)))
        @test x.result["records_per_customer"] == 2 && x.result["n_shared_buses"] == 0 && isempty(x.findings)
        x = LPF.placement(LPF.network(fill([4, 2, 2, 0], 40)))
        @test x.result["n_shared_buses"] == 40 == x.result["n_paired_buses"] && I_PLACEMENT in LPF.codes(x)
    end

    @testset "What makes an end empty" begin
        labels = LPF.Labels()
        free_ends() = [b for b in keys(BASE["bus"]) if endswith(b, ".s2")]
        BASE = LPF.network(LPF.piled(40, 40))
        # A generator, a reactor or an open switch there is a reason for the end.
        net = deepcopy(BASE)
        for b in free_ends(); net["generator"][b] = Dict{String,Any}("bus" => b, "terminal_map" => ["1", "n"]); end
        @test LPF.placement(net).result["n_empty_service_ends"] == 0
        net = deepcopy(BASE)
        for b in free_ends(); net["shunt"][b] = Dict{String,Any}("bus" => b, "terminal_map" => ["1", "n"], "B_1_1" => -1e-3, "B_2_2" => -1e-3); end
        @test LPF.placement(net).result["n_empty_service_ends"] == 0
        net = deepcopy(BASE)
        for b in free_ends(); net["switch"][b] = Dict{String,Any}("bus_from" => b, "bus_to" => "a1", "open_switch" => true,
            "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"]); end
        @test LPF.placement(net).result["n_empty_service_ends"] == 0
        # The radius follows the spacing: an end 200 m away is not near.
        net = LPF.network(LPF.piled(40, 0))
        for (k, b) in enumerate(sort([b for b in keys(net["bus"]) if endswith(b, ".s1")]))
            LPF.load!(net, b, 2, labels); LPF.line!(net, replace(b, ".s1" => ""), "$b.far", 200, labels)
        end
        x = LPF.placement(net)
        @test (x.result["n_empty_service_ends"], x.result["n_shared_buses"], x.result["n_paired_buses"]) == (40, 40, 0)
        # Two shared buses cannot both take the one end between them.
        x = LPF.placement(LPF.network(fill([3, 2, 0, 1], 50)))
        @test (x.result["n_shared_buses"], x.result["n_paired_buses"]) == (100, 50)
    end

    @testset "Same network, other representation" begin
        net = LPF.network([j <= 20 ? [3, 0, 0, 1] : j <= 30 ? [2, 0, 2, 1] : [1, 1, 1, 1] for j in 1:50])
        base = LPF.placement(net)
        counts(x) = Dict(k => v for (k, v) in x.result if k != "areas")
        for seed in 1:3
            other, new = LPF.renamed(net, seed)
            x = LPF.placement(other)
            @test counts(x) == counts(base) && LPF.codes(x) == LPF.codes(base)
            per_area(x) = sort([(a["n_customers"], a["n_paired_buses"], a["kind"]) for a in x.result["areas"]])
            @test per_area(x) == per_area(base)
        end
        labels = LPF.Labels()
        # Every line drawn in three pieces.
        cut = deepcopy(net); cut["line"] = Dict{String,Any}()
        for (id, l) in net["line"]
            a, b, len = l["bus_from"], l["bus_to"], l["length"]
            LPF.line!(cut, a, "$id/1", len / 4, labels; code=l["linecode"])
            LPF.line!(cut, "$id/1", "$id/2", len / 4, labels; code=l["linecode"])
            LPF.line!(cut, "$id/2", b, len / 2, labels; code=l["linecode"])
        end
        @test counts(LPF.placement(cut)) == counts(base)
        # A fourth of the loads behind a closed switch, or 0.4 m from the service end.
        for tie in ("switch", "short line")
            split = deepcopy(net)
            for (id, l) in net["load"]
                b = l["bus"]; endswith(b, ".s4") || continue
                split["load"][id]["bus"] = "$b/meter"
                tie == "switch" ? (LPF.bus!(split, "$b/meter", labels); split["switch"][b] = Dict{String,Any}(
                    "bus_from" => b, "bus_to" => "$b/meter", "open_switch" => false,
                    "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"])) :
                    LPF.line!(split, b, "$b/meter", 0.4, labels)
            end
            x = LPF.placement(split)
            @test all(x.result[k] == base.result[k] for k in ("n_load_buses", "n_shared_buses", "n_paired_buses", "n_service_ends"))
        end
        # Each line doubled by a parallel one.
        double = deepcopy(net)
        for (id, l) in net["line"]; double["line"]["$id b"] = deepcopy(l); end
        twice = counts(LPF.placement(double)); once = counts(base)
        @test pop!(twice, "line_length_per_load_point_m") == 2 * pop!(once, "line_length_per_load_point_m")
        @test twice == once
    end

    @testset "Missing data" begin
        net = LPF.network(LPF.piled(60, 60))                                # 12 areas of 15 load buses, 20 loads
        areas_without_length(n) = (y = deepcopy(net); foreach(k -> delete!(y["line"]["a$k-a$k.j1"], "length"), 1:n); y)
        x = LPF.placement(areas_without_length(1))                          # 20 of 240 loads: 8.3 %
        @test x.result["status"] == "assessed" && x.result["n_loads_left_out"] == 20 && LPF.codes(x) == [I_PLACEMENT]
        x = LPF.placement(areas_without_length(2))                          # 16.7 %
        @test (x.result["status"], x.result["reason"]) == ("indeterminate", "loads_left_out")
        @test x.result["loads_left_out"] == Dict("line_without_length" => 40, "no_nominal_voltage" => 0)
        @test LPF.codes(x) == [W_UNASSESSED]
        @test LPF.finding(x, W_UNASSESSED).severity == WARNING
        # Areas without a supply have no nominal voltage.
        y = deepcopy(net); foreach(k -> delete!(y["transformer"]["single_phase"], "T$k"), 1:2)
        x = LPF.placement(y)
        @test x.result["loads_left_out"]["no_nominal_voltage"] == 40 && LPF.codes(x) == [W_UNASSESSED]
        # A network too small for the check stays silent.
        y = LPF.network(LPF.piled(10, 10)); foreach(l -> delete!(l, "length"), values(y["line"]))
        x = LPF.placement(y)
        @test x.result["status"] == "inapplicable" && isempty(x.findings)
    end

    @testset "Malformed records are left to the other checks" begin
        net = LPF.network(LPF.piled(40, 40))
        base = LPF.placement(net).result
        net["load"]["no bus"] = Dict{String,Any}("terminal_map" => ["1", "n"])
        net["load"]["unknown bus"] = Dict{String,Any}("bus" => "nowhere", "terminal_map" => ["1", "n"])
        net["line"]["unknown bus"] = Dict{String,Any}("bus_from" => "a1", "bus_to" => "nowhere", "length" => 5.0)
        net["line"]["no bus"] = Dict{String,Any}("length" => 5.0)
        @test LPF.placement(net).result == base
        # Records that cannot be read as three equal phases count one by one.
        for (k, (map, p)) in enumerate(((nothing, 1.0), (["1", "n"], "a lot"), (["2", "n"], nothing)))
            l = Dict{String,Any}("bus" => "a1.j1.s3"); map === nothing || (l["terminal_map"] = map); p === nothing || (l["p_nom"] = p)
            net["load"]["odd $k"] = l
        end
        net["line"]["a1-a1.j1"]["linecode"] = 7
        r = LPF.placement(net).result
        @test r["n_shared_buses"] == base["n_shared_buses"] + 1
        delete!(net["load"], "odd 2")       # other passes of `analyze` refuse a power that is text
        @test analyze(net) isa SummaryReport
    end

    @testset "Reports and serialization" begin
        net = LPF.network(LPF.piled(40, 40))
        report = analyze(net)
        f = only(f for f in report.findings if f.code == I_PLACEMENT)
        d = report.results[:service_areas]["load_placement"]
        @test d["exceeds_reference"] === true
        json = JSON3.read(sprint(io -> BMOPFTools.render_json(report, io)))
        @test json.results.service_areas.load_placement.n_paired_buses == 40
        g = only(g for g in json.findings if g.code == I_PLACEMENT)
        @test g.detail.tests[1].n == 40 && g.detail.areas[1].buses[1].distance_m == 24.0
        @test g.detail.general_limits_assumed
        for text in (sprint(io -> BMOPFTools.render_markdown(report, io)), sprint(io -> BMOPFTools.render_terminal(report, io)))
            @test occursin("Load placement", text) && occursin(I_PLACEMENT, text)
        end
        # It is an observation: with the check switched off by its limits, the same
        # network has as many errors and warnings, and one Finding less.
        high = load_config()
        merge!(high["provenance"]["load_placement"], Dict("reference_share" => 1.0, "reference_share_mains" => 1.0))
        without = analyze(net; config=high)
        severities(r) = [count(f -> f.severity == s, r.findings) for s in (ERROR, WARNING, INFO)]
        @test severities(report) == severities(without) + [0, 0, 1]
        @test report.results[:assessment]["checks"] |> cs -> all(c["status"] == only(
            o["status"] for o in without.results[:assessment]["checks"] if o["check"] == c["check"]) for c in cs)
        row = only(c for c in report.results[:assessment]["checks"] if c["check"] == "load_placement")
        @test row["status"] == "assessed"
        # The advice to merge loads refers to the placement note, and only then.
        merge_advice(r) = only(f.message for f in r.findings if f.code == "I.RED.LOAD_MERGEABLE")
        @test occursin(I_PLACEMENT, merge_advice(report))
        quiet = analyze(LPF.network(LPF.piled(40, 1)))
        @test !any(f -> f.code == I_PLACEMENT, quiet.findings) && !occursin(I_PLACEMENT, merge_advice(quiet))
        # Where the check does not apply the reports have no line on it.
        small = analyze(LPF.network(LPF.piled(5, 5)))
        @test !occursin("Load placement", sprint(io -> BMOPFTools.render_markdown(small, io)))
        # The verdict follows the configuration of the call.
        loose = load_config()
        merge!(loose["provenance"]["load_placement"], Dict("reference_share" => 0.5, "reference_share_mains" => 0.5))
        @test !any(f -> f.code == I_PLACEMENT, analyze(net; config=loose).findings)
    end

    @testset "Minimized witness" begin
        # The smallest network that is large enough for the check and piled just
        # enough: 100 load buses. See test/data/load_placement/README.md.
        file(name) = parse_bmopf(joinpath(@__DIR__, "data", "load_placement", name))
        @test LPF.critical(100, 3 // 50) == 13
        x = LPF.placement(file("piled_100_load_buses.json"))
        @test (x.result["n_load_buses"], x.result["n_paired_buses"], x.result["n_customers"]) == (100, 13, 113)
        @test LPF.codes(x) == [I_PLACEMENT]
        # Moving any one of the 13 customers back silences the Finding.
        net = file("piled_100_load_buses.json")
        pair = first(first(LPF.finding(x, I_PLACEMENT).detail["areas"])["buses"])
        moved = first(sort([id for (id, l) in net["load"] if l["bus"] == pair["bus"]]))
        net["load"][moved]["bus"] = pair["free_end"]
        x = LPF.placement(net)
        @test (x.result["n_load_buses"], x.result["n_paired_buses"]) == (101, 12) && isempty(x.findings)
    end

    @testset "Verdicts recorded by the design study" begin
        # Load buses, paired shared buses and paired shared or mains buses of
        # networks measured in December 2026 with a prototype of the rule. The
        # networks are not in this repository and were not measured again: this
        # checks the test and the limits on those counts, not the counts.
        settings = BMOPFTools._placement_config(BMOPFTools._DEFAULT_CONFIG)
        flagged(total, n, n_mains) = any(n >= settings["min_paired_buses"] &&
            BMOPFTools._binomial_tail(n, total, share) <= settings["significance_level"]
            for (n, share) in ((n, settings["reference_share"]), (n_mains, settings["reference_share_mains"])))
        @test flagged(8781, 2013, 2975)        # Golden Grove, address proxy
        @test flagged(5334, 461, 522)          # Norwood, address proxy
        @test !flagged(123, 8, 10)             # Ascot Park, address proxy: above the shares, not significant
        @test !flagged(282, 0, 5)              # D-Suite SPD Urban
        @test !flagged(1254, 0, 0)             # CSIRO MV/LV meshed
    end

    @testset "Work grows with the network" begin
        # No clock: the nodes and edges looked at. The areas touch only at the bus
        # "mv", so eight times the areas is eight times the work.
        function work(net)
            net = BMOPFTools._with_materialized_roles(net)
            levels = voltage_level_analysis(net, Finding[])
            ix = BMOPFTools._service_area_index(net; bus_voltage_map=levels["bus_voltage_map"])
            prepared = BMOPFTools._placement_areas(net, ix)
            BMOPFTools._placement_evaluate(prepared.areas,
                BMOPFTools._placement_config(BMOPFTools._DEFAULT_CONFIG); work=prepared.work)
            prepared.work[]
        end
        # The radius is the same in both, so the factor is exact.
        @test work(LPF.network(LPF.piled(400, 200))) == 8 * work(LPF.network(LPF.piled(50, 25)))
        # One junction with ever more services, a fourth of them piled: a search stops
        # after a fixed number of nodes, so four times the services is four times
        # the work, not sixteen. Sorting is not counted.
        star(n) = LPF.network([[(2, 0, 1, 1)[mod1(s, 4)] for s in 1:n]])
        small, large = star(1_500), star(6_000)
        # The pairs beyond the first 500 points are not found, and the result says so.
        x = LPF.placement(large)
        t = LPF.test_of(x, "paired_shared_buses")
        @test t["n"] < 500 && t["n_at_most"] == 1_500 && !t["exceeded"] && t["may_exceed"]
        @test (x.result["status"], x.result["reason"]) == ("indeterminate", "search_limit_reached")
        @test LPF.codes(x) == [W_UNASSESSED]
        @test work(large) <= STAR_WORK_BOUND * work(small)
    end

    @testset "Memory grows with the number of areas" begin
        # The same ten areas many times over: a list that is copied for each area makes
        # twice the areas cost four times the memory.
        net = BMOPFTools._with_materialized_roles(LPF.network(LPF.piled(50, 25)))
        levels = voltage_level_analysis(net, Finding[])
        ix = BMOPFTools._service_area_index(net; bus_voltage_map=levels["bus_voltage_map"])
        areas = BMOPFTools._placement_areas(net, ix).areas
        cfg = BMOPFTools._placement_config(BMOPFTools._DEFAULT_CONFIG)
        allocated(copies) = (many = repeat(areas, copies); BMOPFTools._placement_evaluate(many, cfg);
            @allocated BMOPFTools._placement_evaluate(many, cfg))
        @test length(areas) == 10
        @test allocated(1_000) <= AREA_DOUBLING_BOUND * allocated(500)
    end
end

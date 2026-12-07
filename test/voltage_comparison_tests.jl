# The node-by-node voltage comparison (voltage_comparison.jl) on plain
# dictionaries. Each case below is a defect a comparison must reject; several
# passed before the comparison was hardened (issue #543), because a node was
# skipped for being near zero volts and a node map was not required to be
# one-to-one.

include(joinpath(@__DIR__, "voltage_comparison.jl"))

@testset "voltage comparison: what it accepts and what it rejects" begin
    compare(reference, candidate; kwargs...) = compare_node_voltages(
        reference, candidate; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL, kwargs...)
    accepted(args...; kwargs...) = voltage_comparison_ok(compare(args...; kwargs...))

    # A four-wire load bus behind a source: a load phase at 224 V and a
    # neutral that the reference holds at zero volts.
    reference = Dict("src.1" => 240.0 + 0im, "lb.1" => 224.0 - 3im,
                     "lb.4" => 0.0 + 0im, "lb.0" => 0.0 + 0im)
    faithful = Dict("src.1" => 240.0 + 0im, "lb.1" => 224.0 - 3im, "lb.4" => 0.0 + 0im)

    @testset "a faithful result" begin
        c = compare(reference, faithful)
        @test voltage_comparison_ok(c)
        @test c.required == 3 && c.compared == 3
        @test c.excluded == ["lb.0" => "earth reference"]
        @test c.worst_error == 0.0   # sentinel: the same numbers on both sides
        @test isempty(c.unverified)
    end

    @testset "a neutral held at zero volts is an observation" begin
        # The source matches. The candidate reports 15 V on the neutral.
        wrong_neutral = merge(faithful, Dict("lb.4" => 15.0 + 0im))
        c = compare(reference, wrong_neutral)
        @test !voltage_comparison_ok(c)
        @test first.(c.over) == ["lb.4"]
        @test c.worst_node == "lb.4"
        @test isapprox(c.worst_error, 15.0; rtol=RTOL_IDENTITY)
        # A neutral inside the absolute tolerance, in volts, passes; one just
        # outside it does not. The relative part cannot help at zero volts.
        @test accepted(reference, merge(faithful, Dict("lb.4" => ORACLE_PF_ATOL_V / 2 + 0im)))
        @test !accepted(reference, merge(faithful, Dict("lb.4" => 2 * ORACLE_PF_ATOL_V + 0im)))
        # A candidate that drops the zero-volt neutral is incomplete.
        c = compare(reference, delete!(copy(faithful), "lb.4"))
        @test c.missing_nodes == ["lb.4"]
        @test !voltage_comparison_ok(c)
    end

    @testset "a missing phase" begin
        c = compare(reference, delete!(copy(faithful), "lb.1"))
        @test c.missing_nodes == ["lb.1"]
        @test c.required == 3 && c.compared == 2
        @test !voltage_comparison_ok(c)
        # ... unless the caller declares that the candidate does not model it.
        c = compare(reference, delete!(copy(faithful), "lb.1"); absent=["lb.1"])
        @test voltage_comparison_ok(c)
        @test ("lb.1" => "declared as not modeled") in c.excluded
        # A declaration for a node the candidate does contain is stale.
        c = compare(reference, faithful; absent=["lb.1"])
        @test c.stale_exclusions == ["lb.1"]
        @test !voltage_comparison_ok(c)
    end

    @testset "the earth reference is excluded by name, not by voltage" begin
        # Whatever a candidate reports under node 0 is not compared.
        @test accepted(reference, merge(faithful, Dict("lb.0" => 99.0 + 0im)))
        # A reference of earth nodes only compares nothing.
        c = compare(Dict("lb.0" => 0.0 + 0im), faithful)
        @test c.compared == 0 && !voltage_comparison_ok(c)
    end

    @testset "a terminal the fixture declares bonded to earth" begin
        # An exported deck folds an earth-bonded neutral into node 0 and
        # reports no node for it. Declared by the fixture, that is accepted,
        # and counted as an exclusion with its reason.
        folded = delete!(copy(faithful), "lb.4")
        c = compare(reference, folded; earth=["lb.4"])
        @test voltage_comparison_ok(c)
        @test c.required == 2 && c.compared == 2
        @test ("lb.4" => "declared bonded to earth; folded into the earth reference") in c.excluded
        # The declaration does not excuse the reference: a terminal declared
        # earthed that the reference holds at 15 V is rejected.
        live = merge(reference, Dict("lb.4" => 15.0 + 0im))
        c = compare(live, folded; earth=["lb.4"])
        @test first.(c.over) == ["lb.4"] && !voltage_comparison_ok(c)
        # Nor does it excuse a candidate that does report the node.
        c = compare(reference, merge(faithful, Dict("lb.4" => 15.0 + 0im)); earth=["lb.4"])
        @test first.(c.over) == ["lb.4"] && c.compared == 3
        # It covers only the named terminal.
        @test compare(reference, delete!(copy(folded), "lb.1"); earth=["lb.4"]).missing_nodes == ["lb.1"]
    end

    @testset "a node map cannot turn an observation into an exclusion" begin
        # Mapping a physical zero-volt neutral to the earth reference is a
        # defect unless the fixture declares that neutral bonded to earth.
        all_nodes = Dict(node => node for node in keys(reference))
        to_earth = merge(all_nodes, Dict("lb.4" => "lb.0"))
        c = compare(reference, faithful; node_map = to_earth)
        @test c.earth_targets == ["lb.4"]
        @test !voltage_comparison_ok(c)
        # Declared, the same explicit contraction is accepted ...
        c = compare(reference, delete!(copy(faithful), "lb.4"); node_map = to_earth, earth = ["lb.4"])
        @test voltage_comparison_ok(c)
        @test ("lb.4" => "declared bonded to earth; folded into the earth reference") in c.excluded
        # ... but with a map, a declaration alone does not excuse a missing
        # entry, and the candidate's 15 V on that neutral is not hidden.
        no_entry = delete!(copy(all_nodes), "lb.4")
        c = compare(reference, merge(faithful, Dict("lb.4" => 15.0 + 0im)); node_map = no_entry, earth = ["lb.4"])
        @test c.unmapped == ["lb.4"]
        @test !voltage_comparison_ok(c)
    end

    @testset "extra candidate nodes need a disposition when one is required" begin
        extra = merge(faithful, Dict("aux.1" => 7.0 + 0im))
        @test voltage_comparison_ok(compare(reference, extra))
        c = compare(reference, extra; extra = String[])
        @test c.undisposed_extra == ["aux.1"]
        @test !voltage_comparison_ok(c)
        @test voltage_comparison_ok(compare(reference, extra; extra = ["aux.1"]))
    end

    @testset "names and voltages of different length are refused" begin
        @test node_voltages(["a.1", "a.2"], [1.0 + 0im, 2.0 + 0im]) == Dict("a.1" => 1.0 + 0im, "a.2" => 2.0 + 0im)
        @test_throws ErrorException node_voltages(["a.1", "a.2"], [1.0 + 0im])
        @test_throws ErrorException node_voltages(["A.1", "a.1"], [1.0 + 0im, 2.0 + 0im]; rename = lowercase)
    end

    @testset "a node map must be one-to-one and complete" begin
        two_sources = Dict("a.1" => 240.0 + 0im, "b.1" => 240.0 + 0im)
        renamed = Dict("x.1" => 240.0 + 0im, "y.1" => 240.0 + 0im)
        @test accepted(two_sources, renamed; node_map=Dict("a.1" => "x.1", "b.1" => "y.1"))
        # Two reference terminals sent to one candidate terminal agree in
        # value and are still not a correspondence.
        c = compare(two_sources, renamed; node_map=Dict("a.1" => "x.1", "b.1" => "x.1"))
        @test c.duplicate_targets == ["x.1"]
        @test c.unverified == ["y.1"]
        @test !voltage_comparison_ok(c)
        # A required node the map does not mention.
        c = compare(two_sources, renamed; node_map=Dict("a.1" => "x.1"))
        @test c.unmapped == ["b.1"]
        @test !voltage_comparison_ok(c)
        # Without a map, a renamed candidate observes nothing.
        @test compare(two_sources, renamed).missing_nodes == ["a.1", "b.1"]
    end

    @testset "an explicitly mapped auxiliary node" begin
        # The reference carries a source EMF behind its impedance; the
        # candidate holds it on an internal bus of another name.
        with_emf = merge(reference, Dict("emf.1" => 241.0 + 1im))
        candidate = merge(faithful, Dict("source_internal.1" => 241.0 + 1im))
        node_map = Dict(node => node for node in keys(with_emf))
        node_map["emf.1"] = "source_internal.1"
        c = compare(with_emf, candidate; node_map)
        @test voltage_comparison_ok(c)
        @test c.compared == 4 && isempty(c.unverified)
    end

    @testset "candidate nodes without a reference are reported" begin
        c = compare(reference, merge(faithful, Dict("aux.1" => 7.0 + 0im)))
        @test c.unverified == ["aux.1"]
        @test voltage_comparison_ok(c)   # the reference cannot speak for it
    end

    @testset "values that are not finite" begin
        for bad in (NaN + 0im, Inf + 0im, complex(0.0, NaN))
            c = compare(reference, merge(faithful, Dict("lb.1" => bad)))
            @test c.nonfinite == ["lb.1"]
            @test !voltage_comparison_ok(c)
            c = compare(merge(reference, Dict("lb.1" => bad)), faithful)
            @test c.nonfinite == ["lb.1"]
        end
    end

    @testset "the description names the defect" begin
        text = describe(compare(reference, merge(delete!(copy(faithful), "lb.1"),
                                                 Dict("lb.4" => 15.0 + 0im))))
        @test occursin("lb.1", text) && occursin("lb.4", text)
        @test occursin("3 required, 2 compared, 1 excluded", text)
    end

    @testset "two terminals under one node name are refused" begin
        @test collect_node_voltages(["a.1" => 1.0 + 0im, "a.2" => 2.0 + 0im]) ==
              Dict("a.1" => 1.0 + 0im, "a.2" => 2.0 + 0im)
        @test_throws ErrorException collect_node_voltages(["a.4" => 1.0 + 0im, "a.4" => 2.0 + 0im])
    end
end

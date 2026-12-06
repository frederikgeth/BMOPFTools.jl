# Public load decomposition: load_components, load_power, load_admittance.
#
# Expected values are closed forms of the load models of the data model
# (constant power, constant impedance, constant current, ZIP, exponential),
# written out here independently of the engine's helpers. One cross-check
# reads the admittance matrix that `ybus_linearized` builds.

@testset "Load components (public decomposition)" begin
    B = BMOPFTools
    P, Q, V = 15_000.0, 5_000.0, 240.0
    S = complex(P, Q)
    # A ZIP power that cancels to zero is compared absolutely, in VA: rounding
    # on terms of the order of the 15 kVA rating.
    zero_power_atol = 1e-9

    bus(names; grounded=String[]) = Dict{String,Any}(
        "terminal_names" => names, "perfectly_grounded_terminals" => grounded)
    one_phase(; model, extra=Dict{String,Any}()) = Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => bus(["a", "n"]; grounded=["n"])),
        "load" => Dict{String,Any}("ld" => merge(Dict{String,Any}(
            "bus" => "b", "terminal_map" => ["a", "n"], "configuration" => "WYE",
            "model" => model, "p_nom" => [P], "q_nom" => [Q]), extra)))

    @testset "constant power" begin
        c = only(B.load_components(one_phase(model="constant_power")))
        @test c isa B.LoadComponent
        @test (c.load_id, c.index) == ("ld", 1)
        @test (c.model, c.configuration) == ("constant_power", "WYE")
        @test c.positive == ("b", "a") && c.negative == ("b", "n")
        @test (c.p_nominal, c.q_nominal) == (P, Q)
        # No nominal voltage in the data, so none is reported ...
        @test c.v_nominal === nothing
        # ... and one that the data gives is passed on, although the law of a
        # constant-power load does not use it.
        with_nominal = only(B.load_components(one_phase(model="constant_power",
            extra=Dict{String,Any}("v_nom" => [V]))))
        @test with_nominal.v_nominal == V
        @test with_nominal.p == c.p && with_nominal.q == c.q
        @test c.p == B.LoadVoltageLaw(P, 0.0, 0.0, nothing)
        @test c.q == B.LoadVoltageLaw(Q, 0.0, 0.0, nothing)
        # The same power at any voltage, zero included; no admittance.
        @test all(v -> B.load_power(c, v) == S, (0.0, 1.0, V, 1e4))
        @test B.load_admittance(c) == 0
        @test B.load_power(c, V; constant_impedance=false) == S
    end

    @testset "constant impedance" begin
        net = one_phase(model="constant_impedance", extra=Dict{String,Any}("v_nom" => [V]))
        c = only(B.load_components(net))
        @test c.v_nominal == V
        # Y = conj(S)/V², and the power scales with the square of the voltage.
        @test B.load_admittance(c) ≈ conj(S) / V^2 rtol=RTOL_IDENTITY
        @test B.load_power(c, V) ≈ S rtol=RTOL_IDENTITY
        @test B.load_power(c, V / 2) ≈ S / 4 rtol=RTOL_IDENTITY
        @test B.load_power(c, 0.0) == 0
        @test B.load_power(c, V; constant_impedance=false) == 0
        # The engine folds the same admittance into the linearized matrix.
        lin = ybus_linearized(net)
        row = lin.index[("b", "a")]
        @test Matrix(lin.Y)[row, row] ≈ B.load_admittance(c) rtol=RTOL_IDENTITY
    end

    @testset "constant current" begin
        net = one_phase(model="constant_current", extra=Dict{String,Any}("v_nom" => [V]))
        c = only(B.load_components(net))
        # Power proportional to the voltage; no constant-impedance part.
        @test B.load_power(c, V) ≈ S rtol=RTOL_IDENTITY
        @test B.load_power(c, 0.9V) ≈ 0.9S rtol=RTOL_IDENTITY
        @test B.load_admittance(c) == 0
        @test c.p.constant == 0 && c.p.quadratic == 0
        @test c.p.linear ≈ P / V rtol=RTOL_IDENTITY
    end

    @testset "ZIP" begin
        az, ai, ap = 0.5, 0.2, 0.3
        bz, bi, bp = 0.4, 0.3, 0.3
        net = one_phase(model="zip", extra=Dict{String,Any}("v_nom" => [V],
            "alpha_z" => [az], "alpha_i" => [ai], "alpha_p" => [ap],
            "beta_z" => [bz], "beta_i" => [bi], "beta_p" => [bp]))
        c = only(B.load_components(net))
        zip_power(v) = complex(P * (az * (v / V)^2 + ai * (v / V) + ap),
                               Q * (bz * (v / V)^2 + bi * (v / V) + bp))
        for v in (0.0, 0.8V, V, 1.1V)
            @test B.load_power(c, v) ≈ zip_power(v) rtol=RTOL_IDENTITY atol=zero_power_atol
        end
        @test B.load_power(c, V) ≈ S rtol=RTOL_IDENTITY          # fractions sum to one
        @test B.load_admittance(c) ≈ complex(az * P, -bz * Q) / V^2 rtol=RTOL_IDENTITY
        # Admittance part plus the rest is the whole load.
        for v in (0.8V, V, 1.1V)
            @test B.load_power(c, v) ≈ B.load_power(c, v; constant_impedance=false) +
                                       conj(B.load_admittance(c)) * v^2 rtol=RTOL_IDENTITY
        end
    end

    @testset "exponential" begin
        gp, gq = 1.3, 2.7
        net = one_phase(model="exponential", extra=Dict{String,Any}("v_nom" => [V],
            "gamma_p" => [gp], "gamma_q" => [gq]))
        c = only(B.load_components(net))
        @test c.model == "exponential" && c.v_nominal == V
        # The coefficient is in W/V^γ: the law needs no nominal voltage.
        @test c.p.exponential.exponent == gp && c.q.exponential.exponent == gq
        @test c.p.exponential.coefficient ≈ P / V^gp rtol=RTOL_IDENTITY
        @test c.q.exponential.coefficient ≈ Q / V^gq rtol=RTOL_IDENTITY
        for v in (0.9V, V, 1.05V)
            @test B.load_power(c, v) ≈ complex(P * (v / V)^gp, Q * (v / V)^gq) rtol=RTOL_IDENTITY
            @test B.load_power(c, v) ≈ complex(c.p.exponential.coefficient * v^gp,
                                               c.q.exponential.coefficient * v^gq) rtol=RTOL_IDENTITY
        end
        @test B.load_admittance(c) == 0
        # Exponents 0, 1 and 2 are stored as the equivalent polynomial term.
        integer = one_phase(model="exponential", extra=Dict{String,Any}("v_nom" => [V],
            "gamma_p" => [2.0], "gamma_q" => [0.0]))
        ci = only(B.load_components(integer))
        @test ci.p.exponential === nothing && ci.q.exponential === nothing
        @test ci.p.quadratic ≈ P / V^2 rtol=RTOL_IDENTITY
        @test ci.q.constant == Q
    end

    @testset "three-phase wye, delta, and two-terminal single phase" begin
        three = Dict{String,Any}(
            "bus" => Dict{String,Any}("b" => bus(["a", "b", "c", "n"]; grounded=["n"])),
            "load" => Dict{String,Any}(
                "y" => Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "b", "c", "n"],
                    "configuration" => "WYE", "p_nom" => [1e3, 2e3, 3e3], "q_nom" => [1e2, 2e2, 3e2]),
                "d" => Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "b", "c"],
                    "configuration" => "DELTA", "p_nom" => [4e3, 5e3, 6e3], "q_nom" => [0.0, 0.0, 0.0]),
                "s" => Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "b"],
                    "configuration" => "SINGLE_PHASE", "p_nom" => [7e3], "q_nom" => [7e2])))
        wye = B.load_components(three, "y")
        @test [c.positive for c in wye] == [("b", "a"), ("b", "b"), ("b", "c")]
        @test all(c -> c.negative == ("b", "n"), wye)
        @test [c.index for c in wye] == [1, 2, 3]
        @test [c.p_nominal for c in wye] == [1e3, 2e3, 3e3]

        delta = B.load_components(three, "d")
        @test length(delta) == 3
        # Each coil spans two different phase terminals, and the three coils
        # together close the triangle: every phase is an end of two coils.
        @test all(c -> c.negative !== nothing && c.positive != c.negative, delta)
        ends = vcat([c.positive[2] for c in delta], [c.negative[2] for c in delta])
        @test sort(ends) == ["a", "a", "b", "b", "c", "c"]
        @test [c.p_nominal for c in delta] == [4e3, 5e3, 6e3]

        single = only(B.load_components(three, "s"))
        @test (single.positive, single.negative) == (("b", "a"), ("b", "b"))

        # All loads, in sorted order of their ids.
        everything = B.load_components(three)
        @test [c.load_id for c in everything] == ["d", "d", "d", "s", "y", "y", "y"]
        @test sum(c.p_nominal for c in everything) == 1e3 + 2e3 + 3e3 + 4e3 + 5e3 + 6e3 + 7e3
    end

    @testset "the network is not modified, and an empty case has no components" begin
        net = one_phase(model="constant_power")
        before = deepcopy(net)
        B.load_components(net)
        @test net == before
        @test B.load_components(Dict{String,Any}()) == B.LoadComponent[]
        @test B.load_components(Dict{String,Any}("load" => Dict{String,Any}())) == B.LoadComponent[]
    end

    @testset "the engine's own evaluation, bit for bit" begin
        # `ybus_linearized` evaluates the same law; the two must give the same
        # floating-point number, so a record written from either is identical.
        zip = Dict{String,Any}("v_nom" => [V],
            "alpha_z" => [0.3], "alpha_i" => [0.45], "alpha_p" => [0.25],
            "beta_z" => [0.15], "beta_i" => [0.6], "beta_p" => [0.25])
        for (model, extra) in (("zip", zip),
                ("exponential", Dict{String,Any}("v_nom" => [V], "gamma_p" => [1.3], "gamma_q" => [2.7])),
                ("constant_current", Dict{String,Any}("v_nom" => [V])))
            net = one_phase(; model, extra)
            c = only(B.load_components(net))
            sub = only(B._load_subloads(net["load"]["ld"], net; id="ld"))
            for v in (0.0, 197.3, 229.7, V, 251.1)
                @test B.load_power(c, v) === B._subload_S(sub, v)
                @test B.load_power(c, v; constant_impedance=false) === B._subload_S_nz(sub, v)
            end
        end
    end

    @testset "a law as a list of power-law terms" begin
        zip = Dict{String,Any}("v_nom" => [V],
            "alpha_z" => [0.3], "alpha_i" => [0.45], "alpha_p" => [0.25],
            "beta_z" => [0.15], "beta_i" => [0.6], "beta_p" => [0.25])
        cases = (("zip", zip), ("constant_power", Dict{String,Any}()),
                 ("constant_current", Dict{String,Any}("v_nom" => [V])),
                 ("exponential", Dict{String,Any}("v_nom" => [V], "gamma_p" => [1.3], "gamma_q" => [2.7])))
        value(terms, v) = sum(t.coefficient * v^t.exponent for t in terms; init=0.0)
        for (model, extra) in cases
            c = only(B.load_components(one_phase(; model, extra)))
            for full in (true, false), v in (0.9V, V, 1.07V)
                s = B.load_power(c, v; constant_impedance=full)
                # One code path for every model reproduces the power.
                @test value(B.load_law_terms(c.p; constant_impedance=full), v) ≈ real(s) rtol=RTOL_IDENTITY
                @test value(B.load_law_terms(c.q; constant_impedance=full), v) ≈ imag(s) rtol=RTOL_IDENTITY
            end
            exponents = [t.exponent for t in B.load_law_terms(c.p)]
            @test issorted(exponents) && allunique(exponents)
        end
        c = only(B.load_components(one_phase(model="zip", extra=zip)))
        @test [t.exponent for t in B.load_law_terms(c.p)] == [0.0, 1.0, 2.0]
        @test [t.exponent for t in B.load_law_terms(c.p; constant_impedance=false)] == [0.0, 1.0]
        @test B.load_law_terms(c.p)[3].coefficient == c.p.quadratic
        # Zero terms are left out; a zero law has none.
        cp = only(B.load_components(one_phase(model="constant_power")))
        @test B.load_law_terms(cp.p) == [(coefficient = P, exponent = 0.0)]
        @test isempty(B.load_law_terms(B.LoadVoltageLaw(0.0, 0.0, 0.0, nothing)))
        ce = only(B.load_components(one_phase(model="exponential",
            extra=Dict{String,Any}("v_nom" => [V], "gamma_p" => [1.3], "gamma_q" => [2.7]))))
        @test B.load_law_terms(ce.p) == [ce.p.exponential]
        # ... also for an exponential law, as when a coil draws no reactive power.
        @test isempty(B.load_law_terms(B.LoadVoltageLaw(0.0, 0.0, 0.0,
            (coefficient = 0.0, exponent = 1.3))))
    end

    @testset "the voltage across a component" begin
        c = only(B.load_components(one_phase(model="constant_impedance",
            extra=Dict{String,Any}("v_nom" => [V]))))
        va, vn = 236.0 - 3.0im, 1.5 + 0.5im
        # Both terminals live: the difference, positive minus negative.
        @test B.load_voltage(c, Dict(("b", "a") => va, ("b", "n") => vn)) == va - vn
        # A grounded terminal left out of the dictionary is at zero volts.
        @test B.load_voltage(c, Dict(("b", "a") => va)) == va
        @test B.load_voltage(c, Dict(("b", "n") => vn)) == -vn
        # A coil with no return terminal returns to earth.
        earth_return = B.LoadComponent(c.load_id, c.index, c.model, c.configuration,
            c.positive, nothing, c.p_nominal, c.q_nominal, c.v_nominal, c.p, c.q)
        @test B.load_voltage(earth_return, Dict(("b", "a") => va, ("b", "n") => vn)) == va
        # Its magnitude is what load_power takes, and the type follows the dictionary.
        volts = Dict(("b", "a") => complex(V), ("b", "n") => 0.0im)
        @test B.load_power(c, abs(B.load_voltage(c, volts))) ≈ S rtol=RTOL_IDENTITY
        @test B.load_voltage(c, Dict(("b", "a") => 230.0)) === 230.0
        # The node list of the linearized matrix omits the grounded neutral.
        net = one_phase(model="constant_impedance", extra=Dict{String,Any}("v_nom" => [V]))
        lin = ybus_linearized(net)
        @test B.load_voltage(c, Dict(node => complex(V) for node in lin.nodes)) == V
    end

    @testset "placing a component in a nodal matrix" begin
        # A phase-to-neutral coil whose neutral is grounded: the neutral has no
        # row, so the admittance lands on the phase diagonal only.
        net = one_phase(model="constant_impedance", extra=Dict{String,Any}("v_nom" => [V]))
        c = only(B.load_components(net))
        passive = ybus_passive(net)
        rows = B.load_node_indices(c, passive.index)
        @test rows.positive == passive.index[("b", "a")] && rows.negative == 0
        I, J, values = Int[], Int[], ComplexF64[]
        @test B.stamp_load_admittance!(I, J, values, c, passive.index) === nothing
        @test (I, J) == ([rows.positive], [rows.positive])
        @test values == [B.load_admittance(c)]
        # Stamping onto the passive matrix reproduces the linearized one.
        n = length(passive.nodes)
        stamped = Matrix(passive.Y) + Matrix(BMOPFTools.SparseArrays.sparse(I, J, values, n, n))
        @test stamped ≈ Matrix(ybus_linearized(net).Y) rtol=RTOL_IDENTITY

        # Between two live nodes the stamp has four entries that sum to zero.
        index = Dict(("b", "a") => 1, ("b", "n") => 2)
        I, J, values = Int[], Int[], ComplexF64[]
        B.stamp_load_admittance!(I, J, values, c, index; admittance=2.0 - 1.0im)
        @test sort(collect(zip(I, J))) == [(1, 1), (1, 2), (2, 1), (2, 2)]
        @test sum(values) == 0
        @test B.load_node_indices(c, index) == (positive = 1, negative = 2)
        # A zero admittance, such as that of a constant-power load, adds nothing.
        cp = only(B.load_components(one_phase(model="constant_power")))
        I, J, values = Int[], Int[], ComplexF64[]
        B.stamp_load_admittance!(I, J, values, cp, index)
        @test isempty(I) && isempty(J) && isempty(values)
    end

    @testset "the number type of the voltage passes through" begin
        net = one_phase(model="zip", extra=Dict{String,Any}("v_nom" => [V],
            "alpha_z" => [0.3], "alpha_i" => [0.45], "alpha_p" => [0.25],
            "beta_z" => [0.15], "beta_i" => [0.6], "beta_p" => [0.25]))
        c = only(B.load_components(net))
        @test B.load_power(c, 230.0) isa ComplexF64
        @test B.load_power(c, 230) isa ComplexF64
        wide = B.load_power(c, big"230.0")
        @test wide isa Complex{BigFloat}
        @test ComplexF64(wide) ≈ B.load_power(c, 230.0) rtol=RTOL_IDENTITY
    end

    @testset "outside the supported domain" begin
        net = one_phase(model="constant_power")
        @test_throws ArgumentError B.load_components(net, "missing")
        odd = one_phase(model="constant_power")
        odd["load"]["ld"]["configuration"] = "ZIGZAG"
        @test_throws ArgumentError B.load_components(odd, "ld")
        @test_throws ArgumentError B.load_components(odd)
        c = only(B.load_components(net))
        # An unknown model is rejected, not read as constant power.
        typo = one_phase(model="constant_powr", extra=Dict{String,Any}("v_nom" => [V]))
        @test_throws ArgumentError B.load_components(typo, "ld")
        @test_throws ArgumentError B.load_power(c, -1.0)
        @test_throws ArgumentError B.load_power(c, Inf)
        # A diverged operating point has no voltage; its power is NaN, not an error.
        @test isnan(B.load_power(c, NaN))
        # A voltage-dependent model without a nominal voltage is rejected.
        @test_throws ErrorException B.load_components(one_phase(model="constant_impedance"))
    end
end

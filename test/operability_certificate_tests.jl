# Tests for the no-load-connected certificate and the load-scale tangent of
# `check_operability`.
#
# Evidence used:
#   * closed form: on the two-bus constant-power case the coil is the load
#     node, K = Z and W = V0. With β = |Z||S| / V0² the self-map condition is
#     β ≤ ρ(1 − ρ) and the contraction condition β < (1 − ρ)², so a region
#     exists exactly when β < 1/4, and the largest certified scale is
#     max_ρ min(ρ(1 − ρ), (1 − ρ)²)/β = 1/(4β), attained at ρ = 1/2 (a grid
#     point). Below that scale the high root lies in the disc and the low root
#     does not (its magnitude squared is below V0²/4 there); between it and
#     the nose a root exists and the certificate is inconclusive (PSK-000021);
#   * homogeneity: scaling every voltage-dependent injection by s scales the
#     certified bound by exactly 1/s;
#   * the load-scale tangent against central differences of the closed-form
#     high root;
#   * shifted regions: soundness against the closed-form nose (the best bound
#     never reaches it), never below the uniform region's bound, and the map
#     T(u) = W − K i(u) evaluated at points sampled in a shifted region.
#
# Shares the fixtures of operability_tests.jl.

using Random: Random
isdefined(@__MODULE__, :_op_two_bus) || include("operability_tests.jl")

# The certified bound is computed from the same products as the closed form,
# in a different order: only rounding separates them.
const CERT_BOUND_RTOL = 1e-12
# Central difference of the closed-form root with a relative step of 1e-6:
# truncation of order 1e-12, rounding of order 1e-10; 1e-6 still catches a
# wrong tangent, which is off by order one.
const CERT_TANGENT_STEP = 1e-6
const CERT_TANGENT_RTOL = 1e-6
# Sampled check of the certificate's conditions on the four-wire fixture:
# points drawn in the region D(ρ), seeded; the sampled self-map ratio must not
# exceed 1 and the sampled Lipschitz ratio must stay below 1.
const CERT_SAMPLES = 4000

_cert_uniform(cert) = only(r for r in cert["regions"] if r["name"] == "no_load_uniform")

@testset "operability certificate" begin
    V0 = 230.0; Z = 0.5 + 0.3im; S1 = 10_000.0 + 4_000.0im
    nose = V0^2 / (2 * (real(Z * conj(S1)) + abs(Z) * abs(S1)))
    λc = V0^2 / (4 * abs(Z) * abs(S1))      # certificate threshold, below the nose
    @test λc < nose

    run(λ, branch) = begin
        S = λ * S1
        check_operability(_op_two_bus(P=real(S), Q=imag(S)),
                          _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, branch)))
    end

    @testset "two-bus: high root certified below the threshold" begin
        for λ in (0.5, 1.0, 0.95 * λc)
            op = run(λ, 1)
            cert = op["certificate"]
            @test cert["status"] == "assessed"
            @test cert["outcome"] == "contains_candidate"
            @test op["tier"] == "no_load_connected"
            @test "I.SOL.OPERABILITY_NO_LOAD_CONNECTED" in _op_codes(op)
            u = _cert_uniform(cert)
            @test isapprox(u["load_scale_lower_bound"], λc / λ; rtol=CERT_BOUND_RTOL)
            @test u["radius_at_bound"] == 0.5
            @test cert["region"] == "no_load_uniform"
            @test cert["candidate_radius"] <= cert["radius"]
            # The best region does no worse, and stays below the nose.
            @test u["load_scale_lower_bound"] <= cert["load_scale_lower_bound"] < nose / λ
        end
    end

    @testset "a spare terminal does not block the certificate or the tangent" begin
        net = _op_two_bus(P=real(S1), Q=imag(S1))
        push!(net["bus"]["l"]["terminal_names"], "x")
        op = check_operability(net, _op_two_bus_result(_op_two_bus_voltage(V0, Z, S1, 1)))
        @test op["certificate"]["outcome"] == "contains_candidate"
        @test isapprox(_cert_uniform(op["certificate"])["load_scale_lower_bound"], λc; rtol=CERT_BOUND_RTOL)
        @test op["tangent"]["node"] == "l.a"
    end

    @testset "two-bus: the low root lies outside the certified region" begin
        op = run(1.0, -1)
        cert = op["certificate"]
        @test cert["outcome"] == "excludes_candidate"
        @test op["regular"] === true            # regular, yet not the certified root
        @test op["tier"] in ("local_regularity", "local_uniqueness")   # never no_load_connected
        @test "W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION" in _op_codes(op)
        @test !("I.SOL.OPERABILITY_NO_LOAD_CONNECTED" in _op_codes(op))
        @test cert["candidate_radius"] > cert["radius"]
        # Closed form: the certified solution is the high root, which must lie
        # in the smallest valid region; the gap is a lower bound on the
        # distance from the low root to it.
        Vh = _op_two_bus_voltage(V0, Z, S1, 1); Vl = _op_two_bus_voltage(V0, Z, S1, -1)
        @test abs(Vh - V0) / V0 <= cert["valid_radius_min"]
        @test cert["distance_lower_bound"] ≈ cert["candidate_radius"] - cert["valid_radius_min"]
        @test abs(Vl - Vh) / V0 >= cert["distance_lower_bound"]
        # Within the exclusion margin the outcome is inconclusive, not a warning.
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["certificate_exclusion_margin"] = cert["distance_lower_bound"] + 0.01
        near = check_operability(_op_two_bus(P=real(S1), Q=imag(S1)), _op_two_bus_result(Vl); config=cfg)
        @test near["certificate"]["outcome"] == "inconclusive"
        @test !("W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION" in _op_codes(near))
        @test "I.SOL.OPERABILITY_CERTIFICATE_INCONCLUSIVE" in _op_codes(near)
    end

    @testset "two-bus: inconclusive between the threshold and the nose" begin
        λ = (λc + nose) / 2
        op = run(λ, 1)
        @test op["regular"] === true
        @test op["certificate"]["outcome"] == "inconclusive"
        @test op["tier"] in ("local_regularity", "local_uniqueness")   # never no_load_connected
        @test "I.SOL.OPERABILITY_CERTIFICATE_INCONCLUSIVE" in _op_codes(op)
        # Still a valid lower bound: the threshold, below the current scale.
        @test isapprox(_cert_uniform(op["certificate"])["load_scale_lower_bound"], λc / λ; rtol=CERT_BOUND_RTOL)
        @test op["certificate"]["load_scale_lower_bound"] < 1
    end

    @testset "homogeneity: the bound scales as 1/s" begin
        # No constant-impedance share: it is part of the network matrix, so
        # scaling it would change K and W as well.
        net = _op_four_wire()
        zip = net["load"]["zip"]
        zip["alpha_z"] = [0.0]; zip["alpha_i"] = [0.5]; zip["alpha_p"] = [0.5]
        zip["beta_z"] = [0.0]; zip["beta_i"] = [0.4]; zip["beta_p"] = [0.6]
        bound(s) = begin
            scaled = deepcopy(net)
            for ld in values(scaled["load"])
                ld["p_nom"] = s .* ld["p_nom"]; ld["q_nom"] = s .* ld["q_nom"]
            end
            eq = frozen_dispatch_equilibrium(scaled)
            V = _op_newton(eq)
            op = check_operability(scaled, _op_result(Dict(node => V[i] for (node, i) in eq.index if i != 0)))
            op["certificate"]
        end
        a = bound(1.0); b = bound(2.0)
        @test a["status"] == b["status"] == "assessed"
        @test a["outcome"] == "contains_candidate"
        # The uniform region's bounds are maxima over the same radius grid of
        # terms that scale exactly with 1/s. (The shifted regions depend on the
        # solved point, which moves with s.)
        ua = _cert_uniform(a); ub = _cert_uniform(b)
        @test isapprox(ub["load_scale_lower_bound"], ua["load_scale_lower_bound"] / 2; rtol=CERT_BOUND_RTOL)
        @test ub["radius_at_bound"] == ua["radius_at_bound"]
    end

    @testset "four-wire: sampled self-map and contraction on the certified region" begin
        # Independent of the bounds: evaluate the map T(u) = W − K i(u) itself
        # (dense K, coil currents from the load laws) at random points of D(ρ).
        net = _op_four_wire()
        eq = frozen_dispatch_equilibrium(net)
        V = _op_newton(eq)
        op = check_operability(net, _op_result(Dict(node => V[i] for (node, i) in eq.index if i != 0)))
        cert = op["certificate"]
        @test cert["status"] == "assessed"
        @test cert["region"] == "no_load_uniform"
        ucert = _cert_uniform(cert)
        keys_c, _ = BMOPFTools._cert_coils(eq)
        free = eq.free; pos = eq._free_position
        Yff = Matrix(eq.Y[free, free]); Yfs = Matrix(eq.Y[free, eq.fixed])
        Vnl = copy(V); Vnl[free] .= -(Yff \ (Yfs * V[eq.fixed]))
        W = [BMOPFTools._fd_coil_voltage(Vnl, p, q) for (p, q) in keys_c]
        C = zeros(length(keys_c), length(free))
        for (c, (p, q)) in enumerate(keys_c)
            p != 0 && pos[p] != 0 && (C[c, pos[p]] += 1)
            q != 0 && pos[q] != 0 && (C[c, pos[q]] -= 1)
        end
        K = C * (Yff \ C')
        icoil(c, u, λ) = λ * sum((BMOPFTools._fd_conj_power_and_slope(cmp, abs(u))[1]
            for (cmp, rows) in zip(eq.components, eq._component_rows) if rows == keys_c[c]);
            init=0.0im) / conj(u)
        T(u, λ) = W .- K * [icoil(c, u[c], λ) for c in eachindex(u)]
        rng = Random.Xoshiro(20261216)
        draw(ρ) = [W[c] + ρ * abs(W[c]) * sqrt(rand(rng)) * cis(2π * rand(rng)) for c in eachindex(W)]
        for (ρ, λ) in ((ucert["radius_at_bound"], 0.999 * ucert["load_scale_lower_bound"]),
                       (cert["radius"], 1.0))
            selfmap = 0.0; lipschitz = 0.0
            for _ in 1:CERT_SAMPLES
                u = draw(ρ); v = draw(ρ)
                Tu = T(u, λ)
                selfmap = max(selfmap, maximum(abs.(Tu .- W) ./ (ρ .* abs.(W))))
                du = maximum(abs.(u .- v) ./ abs.(W))
                lipschitz = max(lipschitz, maximum(abs.(Tu .- T(v, λ)) ./ abs.(W)) / du)
            end
            @test selfmap <= 1
            @test lipschitz < 1
        end
    end

    @testset "shifted regions: below the closed-form nose, never below the uniform region" begin
        # Line and load angles that differ, and reverse flow (export), where
        # the uniform region is weakest.
        for (Zx, Sx) in ((0.5 + 0.3im, 10_000.0 + 4_000.0im), (0.2 + 0.6im, 20_000.0 + 2_000.0im),
                         (1.0 + 0.1im, 5_000.0 - 3_000.0im), (0.5 + 0.3im, -15_000.0 + 0.0im))
            nose_x = V0^2 / (2 * (real(Zx * conj(Sx)) + abs(Zx) * abs(Sx)))
            for f in (0.2, 0.5, 0.8, 0.95)
                S = f * nose_x * Sx
                net = _op_two_bus(P=real(S), Q=imag(S))
                net["line"]["l1"]["R_series_1_1"] = real(Zx); net["line"]["l1"]["X_series_1_1"] = imag(Zx)
                cert = check_operability(net, _op_two_bus_result(_op_two_bus_voltage(V0, Zx, S, 1)))["certificate"]
                @test cert["load_scale_lower_bound"] < 1 / f                 # the nose, in units of S
                @test cert["load_scale_lower_bound"] >= _cert_uniform(cert)["load_scale_lower_bound"]
                for r in cert["regions"]
                    r["load_scale_lower_bound"] === nothing || @test r["load_scale_lower_bound"] < 1 / f
                end
            end
        end
        # Reverse flow at a fifth of the nose: the uniform region fails, a
        # shifted region certifies the high root.
        Sx = -15_000.0 + 0.0im; nose_x = V0^2 / (2 * (real(Z * conj(Sx)) + abs(Z) * abs(Sx)))
        S = 0.2 * nose_x * Sx
        op = check_operability(_op_two_bus(P=real(S), Q=imag(S)), _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1)))
        @test !_cert_uniform(op["certificate"])["contains_candidate"]
        @test op["certificate"]["outcome"] == "contains_candidate"
        @test op["certificate"]["region"] != "no_load_uniform"
        @test op["tier"] == "no_load_connected"
        # The Finding names the region its radius belongs to.
        f = only(f for f in op["findings"] if f["code"] == "I.SOL.OPERABILITY_NO_LOAD_CONNECTED")
        @test f["detail"]["region"] == op["certificate"]["region"]
        # The low root is never certified.
        opl = check_operability(_op_two_bus(P=real(S), Q=imag(S)), _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, -1)))
        @test opl["certificate"]["outcome"] != "contains_candidate"
    end

    @testset "four-wire: sampled self-map and contraction on a shifted region" begin
        # The map T(u) = W − K i(u) itself at random points of the midpoint
        # region {|u_c − z_c| ≤ ρ s_c}, z midway between the no-load and solved
        # coil voltages, s = drop/2 + floor·|W|, at its largest valid radius.
        net = _op_four_wire()
        eq = frozen_dispatch_equilibrium(net)
        V = _op_newton(eq)
        op = check_operability(net, _op_result(Dict(node => V[i] for (node, i) in eq.index if i != 0)))
        reg = only(r for r in op["certificate"]["regions"] if r["name"] == "midpoint")
        @test reg["valid_radius_max"] !== nothing
        keys_c, _ = BMOPFTools._cert_coils(eq)
        free = eq.free; pos = eq._free_position
        Yff = Matrix(eq.Y[free, free]); Yfs = Matrix(eq.Y[free, eq.fixed])
        Vnl = copy(V); Vnl[free] .= -(Yff \ (Yfs * V[eq.fixed]))
        coil(Vx) = [BMOPFTools._fd_coil_voltage(Vx, p, q) for (p, q) in keys_c]
        W = coil(Vnl); us = coil(V); z = (W .+ us) ./ 2
        sh = abs.(us .- W) ./ 2 .+ BMOPFTools._CERT_SHAPE_FLOOR .* abs.(W)
        C = zeros(length(keys_c), length(free))
        for (c, (p, q)) in enumerate(keys_c)
            p != 0 && pos[p] != 0 && (C[c, pos[p]] += 1)
            q != 0 && pos[q] != 0 && (C[c, pos[q]] -= 1)
        end
        K = C * (Yff \ C')
        icoil(c, u) = sum((BMOPFTools._fd_conj_power_and_slope(cmp, abs(u))[1]
            for (cmp, rows) in zip(eq.components, eq._component_rows) if rows == keys_c[c]);
            init=0.0im) / conj(u)
        T(u) = W .- K * [icoil(c, u[c]) for c in eachindex(u)]
        ρ = reg["valid_radius_max"]
        rng = Random.Xoshiro(20261218)
        draw() = [z[c] + ρ * sh[c] * sqrt(rand(rng)) * cis(2π * rand(rng)) for c in eachindex(z)]
        selfmap = 0.0; lipschitz = 0.0
        for _ in 1:CERT_SAMPLES
            u = draw(); v = draw(); Tu = T(u)
            selfmap = max(selfmap, maximum(abs.(Tu .- z) ./ (ρ .* sh)))
            lipschitz = max(lipschitz, maximum(abs.(Tu .- T(v)) ./ sh) / maximum(abs.(u .- v) ./ sh))
        end
        @test selfmap <= 1
        @test lipschitz < 1
        @test maximum(abs.(W .- z) ./ sh) <= ρ          # the region holds the no-load voltages
    end

    @testset "blocked, chunked solves match one serial pass" begin
        # The sums over |K| are split into blocks of coils and the blocks into
        # chunks, one task each; only the order of additions changes, so the
        # results agree to rounding (CERT_BOUND_RTOL) and the outcome exactly.
        net = _op_four_wire()
        eq = frozen_dispatch_equilibrium(net)
        V = _op_newton(eq)
        opts = BMOPFTools._operability_config(BMOPFTools.load_config())
        serial = BMOPFTools._operability_certificate(eq, V, opts; n_chunks=1)
        @test serial["n_coils"] > 3
        for (n_chunks, block) in ((3, 1), (2, 2), (8, 1))
            split = BMOPFTools._operability_certificate(eq, V, opts; n_chunks, block)
            @test split["outcome"] == serial["outcome"]
            @test split["region"] == serial["region"]
            @test isapprox(split["load_scale_lower_bound"], serial["load_scale_lower_bound"];
                           rtol=CERT_BOUND_RTOL)
            @test length(split["regions"]) == length(serial["regions"])
            for (a, b) in zip(split["regions"], serial["regions"])
                @test a["name"] == b["name"]
                @test a["contains_candidate"] == b["contains_candidate"]
                for key in ("load_scale_lower_bound", "valid_radius_max")
                    a[key] === nothing ? (@test b[key] === nothing) :
                        (@test isapprox(a[key], b[key]; rtol=CERT_BOUND_RTOL))
                end
            end
        end
    end

    @testset "not assessed: coil budget" begin
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["certificate_max_coils"] = 0
        S = 1.0 * S1
        op = check_operability(_op_two_bus(P=real(S), Q=imag(S)),
            _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1)); config=cfg)
        @test op["certificate"]["status"] == "not_assessed"
        @test op["certificate"]["reason"] == "coil_budget_exceeded"
        @test op["tier"] in ("local_regularity", "local_uniqueness")   # never no_load_connected
        cfg["solution"]["operability"]["certificate"] = false
        op = check_operability(_op_two_bus(P=real(S), Q=imag(S)),
            _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1)); config=cfg)
        @test op["certificate"] === nothing
    end

    @testset "load-scale tangent against the closed form" begin
        λ = 1.0
        op = run(λ, 1)
        t = op["tangent"]
        h = CERT_TANGENT_STEP
        dV = (_op_two_bus_voltage(V0, Z, (λ + h) * S1, 1) -
              _op_two_bus_voltage(V0, Z, (λ - h) * S1, 1)) / (2h)
        @test isapprox(t["max_sensitivity_pu"], abs(dV) / V0; rtol=CERT_TANGENT_RTOL)
        @test t["bus"] == "l"
        # It grows without bound toward the nose.
        @test run(0.999 * nose, 1)["tangent"]["max_sensitivity_pu"] > 10 * t["max_sensitivity_pu"]
    end
end

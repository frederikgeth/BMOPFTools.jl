using Test, BMOPFTools, LinearAlgebra, JSON3

# Checks the formulas stated on the staged line-geometry pages
# (docs/src/spec/geometry/*.md). Nothing here is an optimization constraint:
# the pages define how conductor data and coordinates become the per-meter
# matrices of a linecode. Each formula is re-implemented below from the page
# text, independently of the engine's kernels, and compared with what the
# engine compiles; frozen OpenDSS matrices (test/data/line_geometry) serve as
# an external reference.

const _GEO_MU0 = 4e-7 * pi
const _GEO_EPS0 = 8.8541878128e-12
const _GEO_MILE = 1609.344

# ── Page formulas ────────────────────────────────────────────────────────────

_geo_omega(f) = 2pi * f
# Equivalent earth-return depth.
_geo_de(f, rho) = 2 * exp(0.5) / (exp(MathConstants.eulergamma) * sqrt(_geo_omega(f) * _GEO_MU0 / rho))

# Carson's correction terms to second order in k.
function _geo_carson_pq(k, theta)
    P = pi / 8 - k * cos(theta) / (3 * sqrt(2)) +
        k^2 / 16 * (cos(2theta) * (0.6728 + log(2 / k)) + theta * sin(2theta))
    Q = -0.0386 + 0.5 * log(2 / k) + k * cos(theta) / (3 * sqrt(2)) -
        pi * k^2 * cos(2theta) / 64
    P, Q
end

# Primitive series impedance. `dist(i, j)` overrides the center distance for a
# core and its own shield.
function _geo_z(model, r, gmr, x, y, f, rho; dist=(i, j) -> hypot(x[i] - x[j], y[i] - y[j]))
    n = length(r); w = _geo_omega(f); c = im * w * _GEO_MU0 / (2pi)
    Z = zeros(ComplexF64, n, n)
    if model == "modified_carson"
        de = _geo_de(f, rho)
        for i in 1:n, j in 1:n
            Z[i, j] = i == j ? r[i] + w * _GEO_MU0 / 8 + c * log(de / gmr[i]) :
                      w * _GEO_MU0 / 8 + c * log(de / dist(i, j))
        end
    elseif model == "deri"
        p = sqrt(rho / (im * w * _GEO_MU0))
        for i in 1:n, j in 1:n
            Z[i, j] = i == j ? r[i] + c * log(2 * (y[i] + p) / gmr[i]) :
                      c * log(sqrt(complex((x[i] - x[j])^2) + (y[i] + y[j] + 2p)^2) / dist(i, j))
        end
    else # full_carson
        a = sqrt(w * _GEO_MU0 / rho); h = max.(y, 0.01)
        for i in 1:n, j in 1:n
            if i == j
                P, Q = _geo_carson_pq(a * 2h[i], 0.0)
                Z[i, i] = r[i] + c * log(2h[i] / gmr[i]) + w * _GEO_MU0 / pi * (P + im * Q)
            else
                S = hypot(x[i] - x[j], h[i] + h[j])
                P, Q = _geo_carson_pq(a * S, acos((h[i] + h[j]) / S))
                Z[i, j] = c * log(S / dist(i, j)) + w * _GEO_MU0 / pi * (P + im * Q)
            end
        end
    end
    Z
end

# Elimination of conductors held at zero voltage along the line.
_geo_reduce(Z, keep, drop) = Z[keep, keep] - Z[keep, drop] * (Z[drop, drop] \ Z[drop, keep])

# Potential coefficients of thin conductors above a perfectly conducting plane.
function _geo_p(rc, x, y)
    n = length(rc)
    [i == j ? log(2y[i] / rc[i]) : log(hypot(x[i] - x[j], y[i] + y[j]) / hypot(x[i] - x[j], y[i] - y[j]))
     for i in 1:n, j in 1:n] ./ (2pi * _GEO_EPS0)
end

_geo_temperature(r, t_ref, t, alpha) = r * (1 + alpha * (t - 20)) / (1 + alpha * (t_ref - 20))

# ── Engine access ────────────────────────────────────────────────────────────

_geo_matrix(lc, prefix) = BMOPFTools._pattern_keys_to_matrix(lc, prefix)
_geo_lc_z(lc) = _geo_matrix(lc, "R_series_") .+ im .* _geo_matrix(lc, "X_series_")
function _geo_compile(wires, geometry)
    net = Dict{String,Any}("wire_data" => wires,
        "line_geometry" => Dict{String,Any}("g" => geometry))
    compile_linecode(net, "g")
    net["linecode"]["g"]
end
_geo_geometry(conductors; kw...) = merge(
    Dict{String,Any}("frequency" => 60.0, "earth_resistivity" => 100.0,
        "conductors" => Any[Dict{String,Any}("wire_data" => w, "x" => x, "y" => y, "terminal" => t)
                            for (w, x, y, t) in conductors]),
    Dict{String,Any}(string(k) => v for (k, v) in kw))

function _geo_reference(name)
    refs = JSON3.read(read(joinpath(@__DIR__, "data", "line_geometry", "opendss_reference.json"), String))
    record = refs["cases"][name]
    matrix(key) = reduce(vcat, permutedims.(Vector{Float64}.(record[key])))
    (Z=matrix("R") + im * matrix("X"), C=matrix("C") * 1e-9)
end

# A four-wire overhead arrangement: three phases and a neutral below them.
const _GEO_OH = (r=[2.1e-4, 2.1e-4, 2.1e-4, 6.5e-4], gmr=[0.006, 0.006, 0.006, 0.003],
    radius=[0.008, 0.008, 0.008, 0.004], x=[-0.9, 0.2, 1.1, 0.45], y=[10.5, 11.1, 10.0, 8.8])
_geo_oh_wires() = Dict{String,Any}(
    "phase" => Dict{String,Any}("kind" => "overhead", "r_ac" => 2.1e-4, "gmr" => 0.006, "radius" => 0.008),
    "neutral" => Dict{String,Any}("kind" => "overhead", "r_ac" => 6.5e-4, "gmr" => 0.003, "radius" => 0.004))
_geo_oh_conductors() = [("phase", -0.9, 10.5, "a"), ("phase", 0.2, 11.1, "b"),
                        ("phase", 1.1, 10.0, "c"), ("neutral", 0.45, 8.8, "n")]

@testset "Staged geometry spec: impedance and capacitance formulas" begin
    @testset "series impedance: three earth models, 50 and 60 Hz" begin
        o = _GEO_OH
        for model in ("modified_carson", "full_carson", "deri"), f in (50.0, 60.0),
            rho in (30.0, 100.0, 1000.0)

            page = _geo_z(model, o.r, o.gmr, o.x, o.y, f, rho)
            numeric = overhead_line_constants(o.r, o.gmr, o.radius, o.x, o.y;
                frequency=f, earth_model=model, earth_resistivity=rho).Z
            @test numeric ≈ page rtol=1e-12
            compiled = _geo_lc_z(_geo_compile(_geo_oh_wires(), _geo_geometry(_geo_oh_conductors();
                frequency=f, earth_model=model, earth_resistivity=rho)))
            @test compiled ≈ page rtol=1e-12
            @test page ≈ transpose(page)                 # reciprocal
        end
    end

    @testset "modified Carson: constants and structure" begin
        o = _GEO_OH; f = 60.0; rho = 100.0; w = _geo_omega(f)
        Z = _geo_z("modified_carson", o.r, o.gmr, o.x, o.y, f, rho)
        # The return depth in its usual numeric form.
        @test _geo_de(f, rho) ≈ 658.9 * sqrt(rho / f) rtol=2e-4
        # Every entry carries the earth resistance w*mu0/8, whatever the geometry.
        for i in 1:4, j in 1:4
            @test real(Z[i, j]) ≈ (i == j ? o.r[i] : 0.0) + w * _GEO_MU0 / 8
        end
        @test w * _GEO_MU0 / 8 ≈ pi^2 * f * 1e-7
        # It is Carson's series cut after its leading terms: P = pi/8 and
        # Q = -0.0386 + ln(2/k)/2. The page rounds the constant to 0.0386.
        @test (MathConstants.eulergamma - 0.5) / 2 ≈ 0.0386 atol=2e-5
        # Heights do not enter.
        @test _geo_z("modified_carson", o.r, o.gmr, o.x, o.y .+ 5, f, rho) ≈
              _geo_z("modified_carson", o.r, o.gmr, o.x .+ 3, o.y, f, rho) ≈ Z
    end

    @testset "the earth models agree at power frequency" begin
        o = _GEO_OH
        Z = Dict(m => _geo_z(m, o.r, o.gmr, o.x, o.y, 50.0, 100.0)
                 for m in ("modified_carson", "full_carson", "deri"))
        scale = maximum(abs.(Z["modified_carson"]))
        for m in ("full_carson", "deri")
            gap = maximum(abs.(Z[m] .- Z["modified_carson"])) / scale
            @test 0 < gap < 0.01
        end
        # They part as the series parameter k grows (low resistivity, high frequency).
        Zh = Dict(m => _geo_z(m, o.r, o.gmr, o.x, o.y, 5000.0, 10.0)
                  for m in ("modified_carson", "deri"))
        @test maximum(abs.(Zh["deri"] .- Zh["modified_carson"])) / maximum(abs.(Zh["deri"])) > 0.02
    end

    @testset "wire data: defaults and temperature" begin
        conductors = [("w", 0.0, 9.0, "a"), ("w", 1.0, 9.0, "b")]
        z(wire; kw...) = _geo_lc_z(_geo_compile(Dict{String,Any}("w" => wire),
            _geo_geometry(conductors; kw...)))
        full = z(Dict{String,Any}("kind" => "overhead", "r_ac" => 1.02 * 3e-4,
            "gmr" => exp(-0.25) * 0.005, "radius" => 0.005))
        # r_ac from r_dc, and GMR from the radius of a solid round conductor.
        @test z(Dict{String,Any}("kind" => "overhead", "r_dc" => 3e-4, "radius" => 0.005)) ≈ full rtol=1e-13
        @test exp(-0.25) ≈ 0.7788 atol=1e-4
        # Temperature: resistance only, from the reference to the operating value.
        wire = Dict{String,Any}("kind" => "overhead", "r_ac" => 3e-4, "gmr" => 0.004,
            "radius" => 0.005, "alpha_20" => 0.00403, "temperature_ref" => 25.0)
        cold, hot = z(wire), z(wire; temperature=75.0)
        @test imag(hot) ≈ imag(cold)
        @test real(hot[1, 1]) - real(cold[1, 1]) ≈ _geo_temperature(3e-4, 25.0, 75.0, 0.00403) - 3e-4
        @test real(hot[1, 2]) ≈ real(cold[1, 2])
        # Without a coefficient the temperature has no effect.
        delete!(wire, "alpha_20")
        @test z(wire; temperature=75.0) ≈ cold
    end

    @testset "concentric-neutral cable: equivalent neutral and reduction" begin
        cn = Dict{String,Any}("kind" => "cn_cable", "r_ac" => 3.8e-4, "gmr" => 0.004,
            "radius" => 0.006, "d_cable" => 0.032, "n_strands" => 12, "d_strand" => 0.0015,
            "gmr_strand" => 0.0006, "r_strand" => 0.012)
        xs = [-0.22, 0.03, 0.31]; y = fill(-1.1, 3)
        lc = _geo_compile(Dict{String,Any}("cn" => cn),
            _geo_geometry([("cn", xs[k], y[k], t) for (k, t) in enumerate(["a", "b", "c"])]))
        # Page: k strands on a circle of radius R act as one conductor.
        k = 12; R = (0.032 - 0.0015) / 2
        gmr_cn = (0.0006 * k * R^(k - 1))^(1 / k); r_cn = 0.012 / k
        # Six conductors: three cores, then their neutrals at the same centers.
        r = [fill(3.8e-4, 3); fill(r_cn, 3)]; gmr = [fill(0.004, 3); fill(gmr_cn, 3)]
        x6 = [xs; xs]; y6 = [y; y]
        dist(i, j) = abs(i - j) == 3 ? R : hypot(x6[i] - x6[j], y6[i] - y6[j])
        Z6 = _geo_z("modified_carson", r, gmr, x6, y6, 60.0, 100.0; dist)
        page = _geo_reduce(Z6, 1:3, 4:6)
        @test _geo_lc_z(lc) ≈ page rtol=1e-12
        @test sort(lc["derivation"]["shields_reduced"]) == ["cn:1", "cn:2", "cn:3"]
        ref = _geo_reference("synthetic_cn").Z
        @test maximum(abs.(page .- ref)) / maximum(abs.(ref)) < 1e-3
        # The grounded neutrals carry return current: the reduced self
        # resistance exceeds the core's own, and the reactance falls.
        @test real(page[1, 1]) > real(Z6[1, 1]) && imag(page[1, 1]) < imag(Z6[1, 1])
        # A missing strand GMR defaults to that of a solid round strand.
        delete!(cn, "gmr_strand")
        lc2 = _geo_compile(Dict{String,Any}("cn" => cn),
            _geo_geometry([("cn", xs[k], y[k], t) for (k, t) in enumerate(["a", "b", "c"])]))
        gmr[4:6] .= (exp(-0.25) * 0.0015 / 2 * k * R^(k - 1))^(1 / k)
        @test _geo_lc_z(lc2) ≈ _geo_reduce(_geo_z("modified_carson", r, gmr, x6, y6, 60.0, 100.0; dist), 1:3, 4:6) rtol=1e-12
    end

    @testset "tape-shielded cable: shield and reduction" begin
        ts = Dict{String,Any}("kind" => "ts_cable", "r_ac" => 5.8e-4, "gmr" => 0.0036,
            "radius" => 0.0048, "d_shield" => 0.024, "t_tape" => 0.00016, "tape_lap" => 25.0)
        ret = Dict{String,Any}("kind" => "overhead", "r_ac" => 9e-4, "gmr" => 0.0025, "radius" => 0.0034)
        lc = _geo_compile(Dict{String,Any}("ts" => ts, "ret" => ret),
            _geo_geometry([("ts", 0.0, -1.25, "a"), ("ret", 0.065, -1.25, "n")]))
        gmr_ts = (0.024 - 0.00016) / 2
        r_ts = 2.3718e-8 / (pi * 0.024 * 0.00016 * sqrt(50 / (100 - 25.0)))
        # Core, return conductor, then the shield at the core's center.
        r = [5.8e-4, 9e-4, r_ts]; gmr = [0.0036, 0.0025, gmr_ts]
        x = [0.0, 0.065, 0.0]; y = fill(-1.25, 3)
        dist(i, j) = (i, j) in ((1, 3), (3, 1)) ? gmr_ts : hypot(x[i] - x[j], y[i] - y[j])
        page = _geo_reduce(_geo_z("modified_carson", r, gmr, x, y, 60.0, 100.0; dist), 1:2, 3:3)
        @test _geo_lc_z(lc) ≈ page rtol=1e-12
        @test lc["derivation"]["shields_reduced"] == ["ts:1"]
        ref = _geo_reference("synthetic_ts").Z
        @test maximum(abs.(page .- ref)) / maximum(abs.(ref)) < 1e-3
    end

    @testset "capacitance: potential coefficients and the two half sections" begin
        o = _GEO_OH; f = 60.0
        lc = _geo_compile(_geo_oh_wires(), _geo_geometry(_geo_oh_conductors()))
        C = inv(_geo_p(o.radius, o.x, o.y))
        @test _geo_matrix(lc, "B_from_") ≈ _geo_omega(f) .* C ./ 2 rtol=1e-11
        @test _geo_matrix(lc, "B_to_") == _geo_matrix(lc, "B_from_")
        @test overhead_line_constants(o.r, o.gmr, o.radius, o.x, o.y; frequency=f).C ≈ C rtol=1e-11
        # Maxwell form: positive diagonal, negative off-diagonal, positive row sums.
        @test all(C[i, i] > 0 for i in 1:4)
        @test all(C[i, j] < 0 for i in 1:4, j in 1:4 if i != j)
        @test all(sum(C; dims=2) .> 0)
        # The capacitance radius, not the GMR, enters; frequency scales B only.
        wires = _geo_oh_wires(); wires["phase"]["cap_radius"] = 0.012
        lc2 = _geo_compile(wires, _geo_geometry(_geo_oh_conductors(); frequency=50.0))
        rc = [0.012, 0.012, 0.012, 0.004]
        @test _geo_matrix(lc2, "B_from_") ≈ _geo_omega(50.0) .* inv(_geo_p(rc, o.x, o.y)) ./ 2 rtol=1e-11
        # External reference: OpenDSS, phases with the neutral eliminated in
        # potential form.
        ref = _geo_reference("synthetic_overhead").C
        P = _geo_p(o.radius, o.x, o.y)
        C3 = inv(_geo_reduce(P, 1:3, 4:4))
        @test maximum(abs.(C3 .- ref[1:3, 1:3])) / maximum(abs.(ref[1:3, 1:3])) < 1e-3
        # No conductance is produced.
        @test !any(startswith(k, "G_") for k in keys(lc))
    end

    @testset "capacitance: one conductor, exact and thin-wire" begin
        # A cylinder of radius r at height h over a plane: C = 2 pi eps0 / acosh(h/r).
        for (r, h, gap) in ((0.01, 10.0, 1e-6), (0.01, 0.05, 5e-3), (0.01, 0.03, 0.02))
            exact = 2pi * _GEO_EPS0 / acosh(h / r)
            thin = overhead_line_constants([1e-4], [0.7 * r], [r], [0.0], [h]; frequency=50.0).C[1, 1]
            csm = overhead_line_constants([1e-4], [0.7 * r], [r], [0.0], [h]; frequency=50.0,
                capacitance_model="charge_simulation").C[1, 1]
            @test thin ≈ 2pi * _GEO_EPS0 / log(2h / r) rtol=1e-12
            @test csm ≈ exact rtol=1e-6
            @test abs(thin - exact) / exact < gap       # thin-wire error grows as h/r falls
        end
    end

    @testset "capacitance: thin-wire error against close spacing" begin
        # Two equal conductors side by side; ratio = (a_i + a_j) / D_ij.
        a = 0.01
        pair(ratio, model) = (d = 2a / ratio;
            overhead_line_constants(fill(1e-4, 2), fill(0.007, 2), fill(a, 2), [0.0, d],
                [8.0, 8.0]; frequency=50.0, capacitance_model=model).C)
        err(ratio) = (t = pair(ratio, "thin_wire"); s = pair(ratio, "charge_simulation");
            abs(t[1, 2] - s[1, 2]) / abs(s[1, 2]))
        @test 0.003 < err(0.2) < 0.008          # about 0.5 %
        @test 0.04 < err(0.5) < 0.07            # about 5 %
        @test 0.20 < err(0.8) < 0.30            # about 25 %
        @test err(0.02) < 1e-4                  # the two agree at wide spacing
        # Four cores on a square: the thin-wire mutual between diagonally
        # opposite cores turns positive from about 0.7; the other keeps its sign.
        square(ratio, model) = (d = 2a / ratio;
            overhead_line_constants(fill(1e-4, 4), fill(0.007, 4), fill(a, 4),
                [0.0, d, d, 0.0], 8.0 .+ [0.0, 0.0, d, d]; frequency=50.0,
                capacitance_model=model).C[1, 3])
        @test square(0.6, "thin_wire") < 0 < square(0.7, "thin_wire")
        @test square(0.7, "charge_simulation") < 0 && square(0.9, "charge_simulation") < 0
    end

    @testset "cable capacitance: coaxial, diagonal" begin
        cn = Dict{String,Any}("kind" => "cn_cable", "r_ac" => 3.8e-4, "gmr" => 0.004,
            "radius" => 0.006, "d_cable" => 0.032, "n_strands" => 12, "d_strand" => 0.0015,
            "r_strand" => 0.012, "d_insulation" => 0.026, "t_insulation" => 0.007, "eps_r" => 2.7)
        geometry() = _geo_geometry([("cn", x, -1.1, t) for (x, t) in ((-0.22, "a"), (0.03, "b"), (0.31, "c"))])
        lc = _geo_compile(Dict{String,Any}("cn" => cn), geometry())
        c = 2pi * _GEO_EPS0 * 2.7 / log(0.013 / (0.013 - 0.007))
        B = _geo_matrix(lc, "B_from_")
        @test B ≈ _geo_omega(60.0) * c / 2 * I(3) rtol=1e-12
        ref = _geo_reference("synthetic_cn").C
        @test maximum(abs.(c * I(3) .- ref)) / c < 1e-3
        # Without the insulation dimensions there is no capacitance to compute.
        delete!(cn, "t_insulation")
        @test !any(startswith(k, "B_") for k in keys(_geo_compile(Dict{String,Any}("cn" => cn), geometry())))
    end

    @testset "eliminating a grounded conductor is a derived step" begin
        o = _GEO_OH
        Z = _geo_z("modified_carson", o.r, o.gmr, o.x, o.y, 60.0, 100.0)
        Zr = _geo_reduce(Z, 1:3, 4:4)
        # With zero voltage along the neutral, the phase voltages follow from
        # the phase currents alone, and the neutral current is determined.
        I3 = [100.0 + 20im, -40 - 90im, -30 + 60im]
        In = -(Z[4:4, 4:4] \ (Z[4:4, 1:3] * I3))
        V = Z * [I3; In]
        @test abs(V[4]) < 1e-12 && V[1:3] ≈ Zr * I3
        # The compiled linecode keeps all four conductors.
        lc = _geo_compile(_geo_oh_wires(), _geo_geometry(_geo_oh_conductors()))
        @test size(_geo_lc_z(lc)) == (4, 4)
        ref = _geo_reference("synthetic_overhead").Z
        refr = _geo_reduce(ref, 1:3, 4:4)
        @test maximum(abs.(Zr .- refr)) / maximum(abs.(refr)) < 1e-4
    end

    @testset "the compiled linecode: order, ratings, provenance" begin
        wires = _geo_oh_wires(); wires["phase"]["i_max"] = 450.0; wires["neutral"]["i_max"] = 180.0
        conductors = _geo_oh_conductors()
        lc = _geo_compile(wires, _geo_geometry(conductors))
        @test lc["i_max"] == [450.0, 450.0, 450.0, 180.0]
        @test lc["source"] == "geometry" && lc["derivation"]["frequency"] == 60.0
        # Row order is conductor order: permuting the conductors permutes the matrix.
        perm = [4, 2, 1, 3]
        lcp = _geo_compile(wires, _geo_geometry(conductors[perm]))
        @test _geo_lc_z(lcp) ≈ _geo_lc_z(lc)[perm, perm]
        @test lcp["i_max"] == lc["i_max"][perm]
        # A rating is carried only when every conductor has one.
        delete!(wires["neutral"], "i_max")
        @test !haskey(_geo_compile(wires, _geo_geometry(conductors)), "i_max")
        # The frequency is required.
        geometry = _geo_geometry(conductors); delete!(geometry, "frequency")
        @test_throws ErrorException _geo_compile(wires, geometry)
    end

    @testset "a phase with a metallic return: the earth terms cancel" begin
        o = _GEO_OH; f = 50.0
        for model in ("modified_carson", "full_carson", "deri")
            Z = _geo_z(model, o.r, o.gmr, o.x, o.y, f, 100.0)
            # Phase 1 carries I, the neutral -I, nothing else.
            I = [80.0 - 30im, 0, 0, -(80.0 - 30im)]
            V = Z * I
            loop = Z[1, 1] + Z[4, 4] - 2 * Z[1, 4]
            @test V[1] - V[4] ≈ loop * I[1]
        end
        Z = _geo_z("modified_carson", o.r, o.gmr, o.x, o.y, f, 100.0)
        D = hypot(o.x[1] - o.x[4], o.y[1] - o.y[4])
        two_wire = o.r[1] + o.r[4] + im * _geo_omega(f) * _GEO_MU0 / pi * log(D / sqrt(o.gmr[1] * o.gmr[4]))
        @test Z[1, 1] + Z[4, 4] - 2 * Z[1, 4] ≈ two_wire
        # ... independent of the earth: resistivity does not enter.
        Z2 = _geo_z("modified_carson", o.r, o.gmr, o.x, o.y, f, 3000.0)
        @test Z2[1, 1] + Z2[4, 4] - 2 * Z2[1, 4] ≈ two_wire
    end

    @testset "the 1 % agreement of the earth models is one layout, not a bound" begin
        z(model) = _geo_z(model, [1e-4], [0.7788 * 0.017], [0.0], [25.0], 50.0, 100.0)[1, 1]
        gap = abs(z("deri") - z("modified_carson")) / abs(z("modified_carson"))
        @test 0.0095 < gap < 0.0115
    end

    @testset "concentric neutral: center distance is an approximation" begin
        # Three touching-range cables; the neutral of cable i against the core
        # of cable j at the center distance D (page) or at the geometric mean
        # distance (D^k - R^k)^(1/k) from its strand ring.
        function z_cn(k, spacing; exact)
            d_cable = 0.032; ds = 0.0015
            R = (d_cable - ds) / 2
            gmr_cn = R * (k * 0.0006 / R)^(1 / k)
            xs = spacing .* [0.0, 1.0, 2.0]; y = fill(-1.1, 3)
            r = [fill(3.8e-4, 3); fill(0.012 / k, 3)]; gmr = [fill(0.004, 3); fill(gmr_cn, 3)]
            x6 = [xs; xs]; y6 = [y; y]
            function dist(i, j)
                abs(i - j) == 3 && return R
                D = hypot(x6[i] - x6[j], y6[i] - y6[j])
                exact && (i > 3) != (j > 3) ? (D^k - R^k)^(1 / k) : D
            end
            _geo_reduce(_geo_z("modified_carson", r, gmr, x6, y6, 60.0, 100.0; dist), 1:3, 4:6)
        end
        gap(k, spacing) = (a = z_cn(k, spacing; exact=false); b = z_cn(k, spacing; exact=true);
            (maximum(abs.(a .- b)) / maximum(abs.(b)), abs(a[1, 2] - b[1, 2]) / abs(b[1, 2])))
        # Twelve strands: negligible at any spacing the cables allow.
        @test gap(12, 0.032)[1] < 1e-5
        # Two strands, nearly touching: a few tenths of a percent.
        whole, mutual = gap(2, 0.034)
        @test 0.002 < whole < 0.005 && 0.003 < mutual < 0.006
        # The engine uses the center distance, as the page does.
        cn = Dict{String,Any}("kind" => "cn_cable", "r_ac" => 3.8e-4, "gmr" => 0.004,
            "radius" => 0.006, "d_cable" => 0.032, "n_strands" => 2, "d_strand" => 0.0015,
            "gmr_strand" => 0.0006, "r_strand" => 0.012)
        lc = _geo_compile(Dict{String,Any}("cn" => cn),
            _geo_geometry([("cn", 0.034 * (n - 1), -1.1, t) for (n, t) in enumerate(["a", "b", "c"])]))
        @test _geo_lc_z(lc) ≈ z_cn(2, 0.034; exact=false) rtol=1e-12
    end

    @testset "a dense strand ring does not underflow" begin
        # 200 strands of 0.3 mm on a 32 mm cable: R^(k-1) underflows in meters.
        k = 200; ds = 0.0003; R = (0.032 - ds) / 2
        @test R^(k - 1) == 0.0
        cn = Dict{String,Any}("kind" => "cn_cable", "r_ac" => 3.8e-4, "gmr" => 0.004,
            "radius" => 0.006, "d_cable" => 0.032, "n_strands" => k, "d_strand" => ds,
            "r_strand" => 0.25)
        lc = _geo_compile(Dict{String,Any}("cn" => cn), _geo_geometry([("cn", 0.0, -1.0, "a")]))
        gmr_cn = R * (k * exp(-0.25) * ds / 2 / R)^(1 / k)
        @test abs(gmr_cn / R - 1) < 0.01                 # a dense ring is nearly a tube
        Z2 = _geo_z("modified_carson", [3.8e-4, 0.25 / k], [0.004, gmr_cn], [0.0, 0.0],
            [-1.0, -1.0], 60.0, 100.0; dist=(i, j) -> R)
        @test _geo_lc_z(lc) ≈ _geo_reduce(Z2, 1:1, 2:2) rtol=1e-12
        # The two forms of the formula agree where the power is representable.
        @test (0.0006 * 12 * 0.015^11)^(1 / 12) ≈ 0.015 * (12 * 0.0006 / 0.015)^(1 / 12)
    end

    @testset "constructions that cannot be built are rejected" begin
        domain(wires, geometry) = (f = Finding[];
            BMOPFTools.domain_rules_check(Dict{String,Any}("wire_data" => wires,
                "line_geometry" => Dict{String,Any}("g" => geometry)), f); f)
        codes(f) = [x.code for x in f]
        cn(; kw...) = merge(Dict{String,Any}("kind" => "cn_cable", "r_ac" => 3.8e-4,
            "gmr" => 0.004, "radius" => 0.006, "d_cable" => 0.032, "n_strands" => 12,
            "d_strand" => 0.0015, "r_strand" => 0.012),
            Dict{String,Any}(string(k) => v for (k, v) in kw))
        two(d) = _geo_geometry([("cn", 0.0, -1.0, "a"), ("cn", d, -1.0, "b")])
        # Cable assemblies overlap although their cores (6 mm) do not.
        wires = Dict{String,Any}("cn" => cn())
        @test_throws ErrorException _geo_compile(wires, two(0.020))
        @test "E.DOM.GEOM_CONDUCTOR_OVERLAP" in codes(domain(wires, two(0.020)))
        # Touching cables are buildable.
        @test size(_geo_lc_z(_geo_compile(wires, two(0.032)))) == (2, 2)
        @test "E.DOM.GEOM_CONDUCTOR_OVERLAP" ∉ codes(domain(wires, two(0.032)))
        # Zero insulation thickness: ln(1) in the denominator.
        thin = Dict{String,Any}("cn" => cn(d_insulation=0.026, t_insulation=0.0))
        @test_throws ErrorException _geo_compile(thin, two(0.05))
        @test "E.DOM.WIRE_CABLE_LAYERS" in codes(domain(thin, two(0.05)))
        ok = Dict{String,Any}("cn" => cn(d_insulation=0.026, t_insulation=1e-4))
        lc = _geo_compile(ok, two(0.05))
        @test all(isfinite, _geo_matrix(lc, "B_from_"))
        @test "E.DOM.WIRE_CABLE_LAYERS" ∉ codes(domain(ok, two(0.05)))
    end

    @testset "a bare conductor must clear the earth surface" begin
        wire = Dict{String,Any}("w" => Dict{String,Any}("kind" => "overhead", "r_ac" => 1e-4,
            "gmr" => 0.007, "radius" => 0.01))
        one(y) = _geo_geometry([("w", 0.0, y, "a")])
        c(y; model="thin_wire") = overhead_line_constants([1e-4], [0.007], [0.01], [0.0], [y];
            frequency=50.0, capacitance_model=model).C[1, 1]
        # Thin-wire: ln(2y/a) is negative below y = a/2; contact is rejected.
        @test log(2 * 0.004 / 0.01) < 0
        for y in (0.004, 0.01)
            @test_throws ArgumentError c(y)
            @test_throws ErrorException _geo_compile(wire, one(y))
            f = Finding[]
            BMOPFTools.domain_rules_check(Dict{String,Any}("wire_data" => wire,
                "line_geometry" => Dict{String,Any}("g" => one(y))), f)
            hit = only(x for x in f if x.code == "E.DOM.GEOM_CONDUCTOR_OVERLAP")
            @test hit.detail["with"] == "earth"
        end
        @test c(0.0101) > 0
        # Thin-wire against the exact value: 0.4 % at y/a = 5, about 2 % at 3.
        exact(q) = 2pi * _GEO_EPS0 / acosh(q)
        @test 0.003 < abs(c(0.05) - exact(5)) / exact(5) < 0.005
        @test 0.012 < abs(c(0.03) - exact(3)) / exact(3) < 0.02
        # Charge simulation: its stated range. Exact to 1e-6 from y/a = 1.05,
        # refused below, where its resolution no longer holds.
        for q in (1.05, 1.2, 2.0)
            @test c(q * 0.01; model="charge_simulation") ≈ exact(q) rtol=1e-6
        end
        @test_throws ArgumentError c(1.04 * 0.01; model="charge_simulation")
        @test_throws ArgumentError c(1.001 * 0.01; model="charge_simulation")
    end

    @testset "the provenance check covers ratings and conductance" begin
        wires = _geo_oh_wires(); wires["phase"]["i_max"] = 100.0; wires["neutral"]["i_max"] = 60.0
        net = Dict{String,Any}("wire_data" => wires,
            "line_geometry" => Dict{String,Any}("g" => _geo_geometry(_geo_oh_conductors())))
        compile_linecode(net, "g")
        check() = (f = Finding[]; r = BMOPFTools._crosscheck_geometry_linecodes(net, f);
            (r, [x for x in f if x.code == "W.PROV.GEOMETRY_MISMATCH"]))
        r, f = check()
        @test r["checked"] == ["g"] && isempty(r["mismatched"]) && isempty(f)
        # The wire is re-rated; the linecode keeps the old limit.
        wires["phase"]["i_max"] = 50.0
        r, f = check()
        @test r["mismatched"] == ["g"]
        @test only(f).detail["fields"] == ["i_max"]
        @test only(f).detail["relative_deviation"] ≈ 1.0
        compile_linecode(net, "g"; force=true)
        @test isempty(check()[2])
        # The rating is removed from the linecode.
        delete!(net["linecode"]["g"], "i_max")
        @test only(check()[2]).detail["fields"] == ["i_max"]
        compile_linecode(net, "g"; force=true)
        # A shunt conductance appears, which the derivation never produces.
        net["linecode"]["g"]["G_from_1_1"] = 1e-9
        @test only(check()[2]).detail["fields"] == ["G_from_*"]
        delete!(net["linecode"]["g"], "G_from_1_1")
        # A hand-edited matrix is still caught, and named.
        net["linecode"]["g"]["X_series_1_2"] *= 1.01
        @test only(check()[2]).detail["fields"] == ["matrices"]
        # Wires without ratings: a rating on the linecode is not derivable
        # and is not judged.
        delete!(wires["neutral"], "i_max"); compile_linecode(net, "g"; force=true)
        net["linecode"]["g"]["i_max"] = fill(75.0, 4)
        @test isempty(check()[2])
    end

    @testset "staged pages carve out cleanly (staging.md)" begin
        dir = joinpath(@__DIR__, "..", "docs", "src", "spec", "geometry")
        pages = filter(f -> endswith(f, ".md") && f != "staging.md", readdir(dir))
        @test sort(pages) == ["capacitance.md", "series_impedance.md", "wire_data.md"]
        @test isfile(joinpath(dir, "staging.md"))
        local_marker = r"BMOPFTools|staging\.md|\b[EWI]\.[A-Z]+\.[A-Z_]+\b|\bengine\b|0\.2\.0|\.jl\b|\btest/|compile_linecode|overhead_line_constants|Task Force|\bcompiler\b"
        for page in pages
            lines = readlines(joinpath(dir, page))
            kept = String[]; in_impl = false; in_note = false
            for line in lines
                if startswith(line, "## ")
                    in_impl = line == "## Implementation in BMOPFTools"
                end
                if startswith(line, "!!! note \"Staging note\"")
                    in_note = true; continue
                elseif in_note && (startswith(line, "    ") || isempty(strip(line)))
                    continue
                else
                    in_note = false
                end
                in_impl || push!(kept, line)
            end
            @test count(==("## Implementation in BMOPFTools"), lines) == 1
            @test findlast(l -> startswith(l, "## "), lines) ==
                  findfirst(==("## Implementation in BMOPFTools"), lines)
            @test isempty(filter(l -> occursin(local_marker, l), kept))
            for m in eachmatch(r"\]\((assets/[^)]+\.svg)\)", join(lines, "\n"))
                @test isfile(joinpath(dir, m.captures[1]))
            end
        end
    end
end

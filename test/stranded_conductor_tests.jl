# The calculation layer between conductor primitive data and Carson's
# equations (src/lineconstants/stranded.jl): stranded-conductor GMR and the
# skin effect of the equivalent tube.
#
# Expected values come from outside the implementation: the closed-form skin
# effect of a round rod (Kelvin functions, summed here from their power
# series), the GMR/radius factors two publishers print for concentric
# stranding (Northern Powergrid IMP/001/011 Table 49 and Prysmian Australia's
# Kg factors, catalog p. 17), and a geometric identity for a ring of wires.

using Test
using BMOPFTools

# The tube model's discretization error falls as 1/M² in the shell count; at
# the 400 shells it uses, the ratio is within 2e-5 of the exact rod solution
# up to q = 5 (skin depth a fifth of the radius), far below the 0.1 % to 1 %
# to which any publisher prints a resistance.
const SKIN_SHELLS_RTOL = 2e-5
# NPG Table 49 prints GMR/radius to three decimals: half a unit in the last
# place.
const NPG_TABLE49_HALF_DIGIT = 0.0005
# Prysmian prints Kg to four decimals, and does not say how it derived them;
# its 19- and 61-wire factors (0.7577, 0.7722, the values of the classic
# tables) exceed the exact pairwise geometric mean distance by up to 1.2e-4,
# about 0.015 %, likely from rounding in the original layer-by-layer sums.
const PRYSMIAN_KG_ATOL = 2e-4

# Kelvin functions ber, bei and their derivatives from the power series
# (Abramowitz and Stegun 9.9.10); converges quickly for x ≤ 10.
function _kelvin(x)
    ber = bei = dber = dbei = 0.0
    for k in 0:40
        a = (-1)^k / factorial(big(2k))^2
        b = (-1)^k / factorial(big(2k + 1))^2
        ber += Float64(a) * (x / 2)^(4k)
        bei += Float64(b) * (x / 2)^(4k + 2)
        k > 0 && (dber += Float64(a) * 4k * (x / 2)^(4k - 1) / 2)
        dbei += Float64(b) * (4k + 2) * (x / 2)^(4k + 1) / 2
    end
    ber, bei, dber, dbei
end
# R_ac / R_dc of a solid round rod, q = r √(ω μ0 σ) (e.g. Grover; Dwight).
function _rod_ratio(q)
    ber, bei, dber, dbei = _kelvin(q)
    (q / 2) * (ber * dbei - bei * dber) / (dber^2 + dbei^2)
end

@testset "Stranded conductor calculation layer" begin
    @testset "skin effect of a rod against the Kelvin-function solution" begin
        r, σ = 0.01, 3.5e7
        rdc = 1 / (σ * π * r^2)
        μ0 = 4e-7 * π
        for q in (0.5, 1.0, 2.0, 3.0, 5.0)
            f = q^2 / (2π * μ0 * σ * r^2)
            @test BMOPFTools._tube_ac_dc_ratio(0.0, r, rdc, f) ≈ _rod_ratio(q) rtol = SKIN_SHELLS_RTOL
        end
        # Direct current: no skin effect, for a tube too.
        @test BMOPFTools._tube_ac_dc_ratio(0.004, r, rdc, 1e-6) ≈ 1 rtol = SKIN_SHELLS_RTOL
        # A tube with the same DC resistance has less skin effect than a rod
        # of the same outer radius: its current already sits near the surface.
        f = 4 / (2π * μ0 * σ * r^2)
        @test BMOPFTools._tube_ac_dc_ratio(0.006, r, rdc, f) < BMOPFTools._tube_ac_dc_ratio(0.0, r, rdc, f)
    end

    @testset "stranding geometry" begin
        L(s) = BMOPFTools._strand_layers(s)
        @test [n for (n, _, _) in L("37/3.00").layers] == [1, 6, 12, 18]
        @test [n for (n, _, _) in L("26/2.70 + 7/2.10").layers] == [10, 16]
        @test [n for (n, _, _) in L("54/3.00 + 7/3.00").layers] == [12, 18, 24]
        @test [n for (n, _, _) in L("45/3.74 + 7/2.49").layers] == [9, 15, 21]
        @test [n for (n, _, _) in L("72/4.30 + 7/2.87").layers] == [9, 15, 21, 27]
        @test [n for (n, _, _) in L("6/4.72 + 7/1.57").layers] == [6]   # rounded diameters
        @test [n for (n, _, _) in L("26x0.1013 + 7x0.0788").layers] == [10, 16]
        @test L("3/2.50 + 4/2.50").reason !== nothing     # mixed single layer
        @test L("8/3.00").reason !== nothing               # not centered
        # Overall diameter of wires in contact: (2k+1) d, and 3 d for 3+4.
        @test BMOPFTools._stranding_diameter("19/3.25") ≈ 5 * 3.25e-3 rtol = RTOL_IDENTITY
        @test BMOPFTools._stranding_diameter("3/2.50 + 4/2.50") ≈ 3 * 2.50e-3 rtol = RTOL_IDENTITY
        @test_throws ArgumentError BMOPFTools._parse_stranding("7-4.75")
    end

    @testset "GMR against published stranding factors" begin
        g(s) = stranded_conductor_parameters(s, nothing, nothing; core_magnetization = :neglect)
        ratio(s) = (p = g(s); p.gmr / (p.diameter / 2))
        # Prysmian Australia, p. 17: GMR = Kg D / 2.
        for (n, kg) in (7 => 0.7256, 19 => 0.7577, 37 => 0.7678, 61 => 0.7722)
            @test isapprox(ratio("$n/3.00"), kg; atol = PRYSMIAN_KG_ATOL)
        end
        # NPG IMP/001/011 Table 49: homogeneous and ACSR (aluminium wires only,
        # equal aluminium and steel wire diameters).
        for (s, k) in ("7/3.00" => 0.726, "19/3.00" => 0.758, "37/3.00" => 0.768, "61/3.00" => 0.772,
                       "6/3.00 + 1/3.00" => 0.768, "18/3.00 + 1/3.00" => 0.776,
                       "30/3.00 + 7/3.00" => 0.826, "54/3.00 + 7/3.00" => 0.810)
            @test isapprox(ratio(s), k; atol = NPG_TABLE49_HALF_DIGIT)
        end
        # A ring of n equal wires of radius a at radius R: GMR^n = e^(-1/4) a ·
        # n R^(n-1) (product of chords), independent of the stranding code.
        a, R, n = 1.5e-3, 3e-3, 6
        ring = BMOPFTools._stranded_gmr([(n, R, 2a)])
        @test ring ≈ (exp(-0.25) * a * n * R^(n - 1))^(1 / n) rtol = RTOL_IDENTITY
    end

    @testset "domain" begin
        # Steel conducting wires: both models decline, with the reason.
        p = stranded_conductor_parameters("3/2.75", nothing, 7.4e-3; magnetic = true)
        @test p.gmr === nothing && p.r_ac === nothing && !isempty(p.caveats)
        # Single-layer ACSR: core magnetization declines GMR and AC resistance by
        # default; :neglect returns the nonmagnetic values with a caveat.
        d = stranded_conductor_parameters("6/3.00 + 1/3.00", 9e-3, 0.5e-3; temperature_C = 75,
                                          alpha_20 = 0.004)
        @test d.gmr === nothing && d.r_ac === nothing
        n = stranded_conductor_parameters("6/3.00 + 1/3.00", 9e-3, 0.5e-3; temperature_C = 75,
                                          alpha_20 = 0.004, core_magnetization = :neglect)
        @test n.gmr !== nothing && n.r_ac !== nothing && !isempty(n.caveats)
        # Three layers: GMR kept, AC resistance declined.
        t = stranded_conductor_parameters("54/3.00 + 7/3.00", 27e-3, 0.06e-3)
        @test t.gmr !== nothing && t.r_ac === nothing
        # Two layers: no caveat.
        @test isempty(stranded_conductor_parameters("30/3.00 + 7/3.00", 21e-3, 0.14e-3).caveats)
        @test_throws ArgumentError stranded_conductor_parameters("7/3.00", nothing, 1e-3;
                                                                 core_magnetization = :ignore)
        # The DC resistance follows alpha; without alpha it stays at 20 C, flagged.
        q = stranded_conductor_parameters("7/3.00", nothing, 1e-3; alpha_20 = 0.004, temperature_C = 70)
        @test q.r_dc ≈ 1e-3 * 1.2 rtol = RTOL_IDENTITY
        @test q.r_ac >= q.r_dc
        @test !isempty(stranded_conductor_parameters("7/3.00", nothing, 1e-3; temperature_C = 70).caveats)
    end
end

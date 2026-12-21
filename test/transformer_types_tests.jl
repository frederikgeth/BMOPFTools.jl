# Reference distribution-transformer units (data/transformer_types.toml).
#
# Expected values come from the sources themselves, not from the loader: the
# Energex fault-current column, the EU 548/2014 Tier 1 and Tier 2 tables and
# their stated relation, the ENWL ES322 loss table, and the AS 2374.1.2 and
# 10 CFR 431.196 efficiencies at half load. The gates (IEC 60076-5
# minimum impedance, GEMS impedance window, physical feasibility) use limits
# stated in those documents.

using Test
using TOML
using BMOPFTools

const _XT_RAW = TOML.parsefile(joinpath(@__DIR__, "..", "data", "transformer_types.toml"))

# Energex prints fault currents to 0.1 kA, so a recomputed current must round
# to the printed value: within half the last printed digit.
const ENERGEX_PRINT_HALF_DIGIT_KA = 0.05
# Loss tables are printed in whole watts; a derived value (90 % of a Tier 1
# no-load loss, a linear interpolation) is rounded to the watt.
const LOSS_PRINT_HALF_DIGIT_W = 0.5
# Snohomish PUD prints fault currents to the ampere; the 120 V column was
# computed from an impedance printed to 0.01 %, so its recomputation can differ
# by half that digit: 0.005/1.78 of the current.
const SNOPUD_120V_RTOL = 0.005 / 1.78
# 10 CFR 431.196 prints efficiency to 0.01 %; rounding the derived losses to
# the watt moves the recomputed half-load efficiency by less than half that.
const CFR_PRINT_HALF_DIGIT_PERCENT = 0.005
# The Australian losses are compared in watts, not in efficiency: P0 and Pk are
# each rounded to the watt, so the half-load total P0 + Pk/4 can differ from
# the loss the AS 2374.1.2 efficiency implies by half a watt plus a quarter of
# half a watt. A half-digit of the printed efficiency would be 8 W at 315 kVA.
const MEPS_HALF_LOAD_LOSS_ATOL_W = LOSS_PRINT_HALF_DIGIT_W * (1 + 1 / 4)
# ENWL ES322 Table 2 prints the 200 kVA load loss, which it says is the EU
# linear interpolation, as 2015 W; the interpolation gives 2016.7 W.
const ENWL_INTERPOLATION_RTOL = 1e-3

# Linear interpolation between the rated powers of a loss table, as EU
# 548/2014 Annex I prescribes for intermediate ratings.
function _xt_interp(table::Dict{Int,Float64}, S::Int)
    haskey(table, S) && return table[S]
    ks = sort!(collect(keys(table)))
    i = findlast(<(S), ks)
    a, b = ks[i], ks[i + 1]
    table[a] + (S - a) / (b - a) * (table[b] - table[a])
end

_xt_series_table(series, field) = Dict(Int(round(transformer_unit(id).s_rating_VA / 1e3)) =>
    getfield(transformer_unit(id), field) for id in transformer_units(; series))

@testset "Reference transformer units" begin
    ids = transformer_units()

    @testset "data file integrity" begin
        @test _XT_RAW["schema"] == "bmopf-transformer-reference-units/1"
        raw_ids = [u["id"] for u in _XT_RAW["unit"]]
        @test allunique(raw_ids)
        @test sort(raw_ids) == ids
        series_ids = Set(s["id"] for s in _XT_RAW["series"])
        value_fields = ("s_rating_kVA", "ratios_V", "vector_group", "mounting",
                        "uk_percent", "uk_half_percent", "p0_W", "pk_W", "i0_percent", "taps",
                        "lv_configuration", "mv_connection")
        for u in _XT_RAW["unit"]
            @test u["series"] in series_ids
            # Every value a unit carries names its basis, and every basis resolves.
            for f in value_fields
                haskey(u, f) || continue
                f == "vector_group" && u[f] == "" && continue
                @test haskey(u["provenance"], f)
            end
            for (f, ref) in u["provenance"]
                @test haskey(u, f)
                kind, key = split(ref, ":"; limit=2)
                @test kind in ("source", "assumption")
                @test haskey(_XT_RAW[kind == "source" ? "sources" : "assumptions"], key)
            end
            # The id restates the rating and the phase count.
            @test endswith(u["id"], "-$(u["s_rating_kVA"])kVA")
            @test occursin(u["phases"] == 3 ? "-3P-" : "-1P-", u["id"])
        end
        # No unit is defined by a vendor document: corroboration entries are not sources.
        @test isempty(intersect(keys(_XT_RAW["sources"]), keys(_XT_RAW["corroboration"])))
    end

    @testset "loader" begin
        u = transformer_unit("UK-ENWL-3P-Dyn11-433V-500kVA")
        # ES322 Table B1 (4.75 %) and Table 2 (3900 W, the EU Tier 2 Ak limit),
        # typed here from the sources: r = Pk/S, x² = uk² − r².
        @test u.s_rating_VA == 500e3
        @test u.uk_pu ≈ 0.0475 rtol=RTOL_IDENTITY
        @test u.r_pu ≈ 3900 / 500e3 rtol=RTOL_IDENTITY
        @test u.x_pu ≈ sqrt(0.0475^2 - 0.0078^2) rtol=RTOL_IDENTITY
        @test u.r_pu^2 + u.x_pu^2 ≈ u.uk_pu^2 rtol=RTOL_IDENTITY
        @test u.taps.tap_min == 0.95 && u.taps.tap_max == 1.05 && u.taps.positions == 5
        @test u.provenance["pk_W"].kind == :source
        @test u.provenance["vector_group"].kind == :assumption
        @test u.provenance["vector_group"].grade == "C"
        @test (6600.0, 433.0) in u.ratios_V

        # Units without a load loss have no resistance or reactance split.
        ct = transformer_unit("AU-WA-HP-1P-CT-480-240V-25kVA")
        @test ct.subtype == "center_tap" && ct.pk_W === nothing
        @test ct.r_pu === nothing && ct.x_pu === nothing

        @test transformer_units(series = "UK-ENWL") ==
              filter(id -> startswith(id, "UK-ENWL-"), ids)
        @test all(id -> transformer_unit(id).phases == 1, transformer_units(phases = 1))
        @test all(id -> transformer_unit(id).region == "AU-WA", transformer_units(region = "AU-WA"))
        @test all(id -> transformer_unit(id).subtype == "center_tap",
                  transformer_units(subtype = "center_tap"))
        @test isempty(transformer_units(series = "no-such-series"))
        @test_throws ArgumentError transformer_unit("AU-QLD-3P-Dyn11-433V-400kVA")
        @test_throws ArgumentError transformer_unit("XX-1")
    end

    @testset "Energex fault currents recompute at 433 V" begin
        # Energex, "Low voltage network fault levels": maximum LV three-phase
        # fault current at 90 % of nominal impedance, infinite HV bus at 1.0 p.u.
        printed_kA = Dict(25 => 1.1, 63 => 2.3, 100 => 3.7, 200 => 7.4, 315 => 11.7,
                          500 => 18.5, 750 => 22.2, 1000 => 29.6, 1500 => 35.6)
        qld = transformer_units(series = "AU-QLD")
        @test length(qld) == length(printed_kA)
        fault(u, V) = u.s_rating_VA / (sqrt(3) * V * 0.9 * u.uk_pu) / 1e3
        for id in qld
            u = transformer_unit(id)
            S = Int(round(u.s_rating_VA / 1e3))
            @test abs(fault(u, 433.0) - printed_kA[S]) <= ENERGEX_PRINT_HALF_DIGIT_KA
            @test all(r -> r[2] == 433.0, u.ratios_V)
        end
        # 415 V does not reproduce the column, which is how the 433 V rating was read.
        @test count(id -> begin
                u = transformer_unit(id)
                abs(fault(u, 415.0) - printed_kA[Int(round(u.s_rating_VA / 1e3))]) >
                    ENERGEX_PRINT_HALF_DIGIT_KA
            end, qld) >= 5
    end

    @testset "EU 548/2014 tables" begin
        t1p0 = _xt_series_table("EU-548-T1", :p0_W); t1pk = _xt_series_table("EU-548-T1", :pk_W)
        t2p0 = _xt_series_table("EU-548-T2", :p0_W); t2pk = _xt_series_table("EU-548-T2", :pk_W)
        @test keys(t1p0) == keys(t2p0)
        # Annex I Table I.1: the Tier 2 no-load loss is A0 - 10 %.
        for S in keys(t1p0)
            @test abs(t2p0[S] - 0.9 * t1p0[S]) <= LOSS_PRINT_HALF_DIGIT_W
            @test t2pk[S] < t1pk[S]
        end
        # Annex I Table I.1 of the consolidated text of 14 November 2019, typed
        # here from EUR-Lex (read 2026-12-21) as a second transcription:
        # rated power (kVA) => (Tier 1 Pk, Tier 1 Po, Tier 2 Pk, Tier 2 Po), W.
        printed = Dict(
            25 => (900, 70, 600, 63),           50 => (1100, 90, 750, 81),
            100 => (1750, 145, 1250, 130),      160 => (2350, 210, 1750, 189),
            250 => (3250, 300, 2350, 270),      315 => (3900, 360, 2800, 324),
            400 => (4600, 430, 3250, 387),      500 => (5500, 510, 3900, 459),
            630 => (6500, 600, 4600, 540),      800 => (8400, 650, 6000, 585),
            1000 => (10500, 770, 7600, 693),    1250 => (11000, 950, 9500, 855),
            1600 => (14000, 1200, 12000, 1080), 2000 => (18000, 1450, 15000, 1305),
            2500 => (22000, 1750, 18500, 1575))
        @test Set(keys(t1pk)) == Set(keys(printed))
        for (S, row) in printed
            @test (t1pk[S], t1p0[S], t2pk[S], t2p0[S]) == Float64.(row)
        end

        # ENWL ES322 Table 2 buys at Tier 2, and is an independent transcription.
        for id in transformer_units(series = "UK-ENWL")
            u = transformer_unit(id)
            S = Int(round(u.s_rating_VA / 1e3))
            @test abs(u.p0_W - _xt_interp(t2p0, S)) <= LOSS_PRINT_HALF_DIGIT_W
            if haskey(t2pk, S)
                @test u.pk_W == t2pk[S]
            else
                @test u.pk_W ≈ _xt_interp(t2pk, S) rtol=ENWL_INTERPOLATION_RTOL
            end
        end
    end

    @testset "Australian losses at the AS 2374.1.2 MEPS" begin
        t1p0 = _xt_series_table("EU-548-T1", :p0_W); t1pk = _xt_series_table("EU-548-T1", :pk_W)
        # AS 2374.1.2-2003 Table 1, three-phase oil-immersed, minimum efficiency
        # at 50 % load (%), typed from the May 2011 E3 consultation RIS, Table 1.
        meps = Dict(25 => 98.28, 63 => 98.62, 100 => 98.76, 200 => 98.94, 315 => 99.04,
                    500 => 99.13, 750 => 99.21, 1000 => 99.27, 1500 => 99.35,
                    2000 => 99.39, 2500 => 99.40)
        au = vcat(transformer_units(series = "AU-QLD"), transformer_units(series = "AU-WA-HP"))
        # All nine Queensland ratings carry losses, so the loop below is not empty.
        @test count(id -> transformer_unit(id).pk_W !== nothing, au) >= 9
        for id in au
            u = transformer_unit(id)
            u.pk_W === nothing && continue
            S = Int(round(u.s_rating_VA / 1e3))
            @test u.provenance["p0_W"].key == u.provenance["pk_W"].key == "au_losses_meps_half_load"
            # Total loss at half load is the loss the MEPS efficiency implies
            # at unity power factor, output/(output + loss) with output S/2
            # (160 and 630 kVA interpolated between the printed rows).
            half_load_loss = 0.5u.s_rating_VA * (100 / _xt_interp(meps, S) - 1)
            @test abs(u.p0_W + u.pk_W / 4 - half_load_loss) <= MEPS_HALF_LOAD_LOSS_ATOL_W
            # The split is the ratio of the EU Tier 1 limits at that rating
            # (each limit interpolated first where Tier 1 has no row), up to
            # rounding each loss to the watt.
            ratio = _xt_interp(t1p0, S) / _xt_interp(t1pk, S)
            @test abs(u.p0_W - ratio * u.pk_W) <= LOSS_PRINT_HALF_DIGIT_W * (1 + ratio)
        end
    end

    @testset "North American split-phase units" begin
        na = transformer_units(series = "NA-1P-CT")
        @test length(na) == 14
        # Snohomish PUD table: (pad 240 V A, pad 120 V A, overhead 240 V A, overhead 120 V A).
        printed_A = Dict(15 => (4808, 7006, 4032, 5876), 25 => (8013, 11677, 7440, 10843),
                         37.5 => (10417, 14819, 10487, 14919), 50 => (14468, 20346, 14881, 20928),
                         75 => (23496, 32749, 20161, 28101), 100 => (30864, 42719, 26882, 37207),
                         167 => (50423, 68964, 40931, 55983))
        # 10 CFR 431.196(a)(2), single-phase liquid-immersed, efficiency at 50 % load (%).
        cfr = Dict(15 => 98.82, 25 => 98.95, 37.5 => 99.05, 50 => 99.11,
                   75 => 99.19, 100 => 99.25, 167 => 99.33)
        for id in na
            u = transformer_unit(id)
            S = u.s_rating_VA / 1e3
            key = isinteger(S) ? Int(S) : S
            pad = occursin("-PAD-", id)
            A240, A120 = pad ? printed_A[key][1:2] : printed_A[key][3:4]
            # The 240 V current is S / (240 V · uk); the 120 V current uses the
            # half-winding impedance on the full rating at 120 V.
            @test round(u.s_rating_VA / (240 * u.uk_pu)) == A240
            @test u.s_rating_VA / (120 * u.uk_half_pu) ≈ A120 rtol=SNOPUD_120V_RTOL
            # Total loss at half load reproduces the regulated efficiency.
            eff = 100 * 0.5u.s_rating_VA / (0.5u.s_rating_VA + u.p0_W + u.pk_W / 4)
            @test abs(eff - cfr[key]) <= CFR_PRINT_HALF_DIGIT_PERCENT
            @test abs(u.p0_W - u.pk_W / 3) <= LOSS_PRINT_HALF_DIGIT_W + 1 / 3
            @test u.frequency_Hz == 60.0
            @test all(r -> r[2] == 240.0, u.ratios_V)
            # The half winding has the higher impedance, as the test data show.
            @test u.uk_half_pu > u.uk_pu
        end
    end

    @testset "gates" begin
        # A unit's resistance cannot exceed its impedance.
        for id in ids
            u = transformer_unit(id)
            u.r_pu === nothing || @test u.r_pu < u.uk_pu
        end

        # GEMS (Power Transformers) Determination 2012 s 5(3): units in scope
        # (10-2500 kVA, 11 or 22 kV networks) have an impedance of 3-8 %.
        for id in vcat(transformer_units(region = "AU-QLD"), transformer_units(region = "AU-WA"))
            u = transformer_unit(id)
            in_scope = 10e3 <= u.s_rating_VA <= 2500e3 &&
                       any(r -> r[1] in (11000.0, 22000.0), u.ratios_V)
            in_scope && @test 0.03 <= u.uk_pu <= 0.08
        end
        @test any(id -> 11000.0 in first.(transformer_unit(id).ratios_V),
                  transformer_units(region = "AU-QLD"))

        # A no-load current is the whole exciting current, so it exceeds its
        # loss component P0/S; otherwise the magnetizing part would be imaginary.
        with_i0 = filter(id -> transformer_unit(id).i0_pu !== nothing, ids)
        @test !isempty(with_i0)
        for id in with_i0
            u = transformer_unit(id)
            u.p0_W === nothing || @test u.i0_pu > u.p0_W / u.s_rating_VA
        end
        # STNW3369 section 6.1: typically 0.8 % of rated current.
        @test all(id -> transformer_unit(id).i0_pu == 0.008, transformer_units(series = "AU-QLD"))

        # Impedances as their bases state them: ENWL ES322 Table B1 gives 4.75 %
        # at every rating; the EU assumption is 4 % to 630 kVA and 6 % from 800 kVA.
        enwl = transformer_units(series = "UK-ENWL")
        @test !isempty(enwl)
        @test all(id -> transformer_unit(id).uk_pu ≈ 0.0475, enwl)
        for series in ("EU-548-T1", "EU-548-T2"), id in transformer_units(; series)
            u = transformer_unit(id)
            @test u.uk_pu == (u.s_rating_VA <= 630e3 ? 0.04 : 0.06)
        end

        # IEC 60076-5 Table 1 recognized minimum impedance of three-phase units.
        iec_min(S) = S <= 630e3 ? 0.04 : S <= 1250e3 ? 0.05 : S <= 2500e3 ? 0.06 : 0.07
        below = sort!([id for id in transformer_units(phases = 3)
                       if transformer_unit(id).uk_pu < iec_min(transformer_unit(id).s_rating_VA)])
        # Real Australian and UK units sit below the table's values, which are
        # recognized values, not limits: the 3.3 % small pole units of both
        # Australian utilities, and the flat 4.75 % of ENWL at 800-1000 kVA.
        @test below == sort!(["AU-QLD-3P-Dyn11-433V-25kVA", "AU-WA-HP-3P-Dyn1-415V-25kVA",
                              "AU-WA-HP-3P-Dyn1-415V-63kVA", "UK-ENWL-3P-Dyn11-433V-800kVA",
                              "UK-ENWL-3P-Dyn11-433V-1000kVA"])
        # The EU series follow the table exactly at or above its minimum.
        @test all(id -> transformer_unit(id).uk_pu >= iec_min(transformer_unit(id).s_rating_VA),
                  filter(id -> startswith(id, "EU-"), ids))
    end
end

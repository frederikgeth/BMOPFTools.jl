# Standard overhead conductors (data/conductor_types.toml) and the shared
# type-library core (src/augmentation/type_library.jl).
#
# Expected values come from evidence outside the catalogue's own transcription:
# the formulas the Prysmian Australia catalog states for its GMR and Xa (p. 17),
# a second publisher's resistances and sequence reactances (Ergon STNW3361
# Tables 6-4 and 14-4, typed here from the standard), Kersting's IEEE
# test-feeder table against the US catalog, and a live OpenDSS line-geometry
# deck typed independently from the catalog.

using Test
using TOML
using BMOPFTools

const _CT_PATH = joinpath(@__DIR__, "..", "data", "conductor_types.toml")
const _CT_RAW = TOML.parsefile(_CT_PATH)

# Prysmian Australia prints the GMR to 0.01 mm, the diameter to 0.1 mm and Xa to
# 0.001 ohm/km; a quantity recomputed from printed values may differ from the
# printed one by the half-digits that enter it.
const PRYSMIAN_GMR_HALF_DIGIT_M = 0.005e-3
const PRYSMIAN_DIAMETER_HALF_DIGIT_M = 0.05e-3
const PRYSMIAN_XA_HALF_DIGIT_OHM_PER_M = 0.0005e-3
# Ergon prints sequence reactances to 0.001 ohm/km: a difference of two printed
# values carries two half-digits.
const ERGON_X1_DIFFERENCE_ATOL_OHM_PER_M = 2 * 0.0005e-3
# Two publishers' resistances of the same AS/NZS 1531 construction. Each prints
# three significant figures (up to 0.4 % rounding at the low end of a decade),
# and they compute from different conductivity and lay-length allowances. The
# DC values agree within 1 %; the AC values also carry each publisher's
# skin-effect and, for ACSR, core-magnetization model, so within 2.5 %.
const PUBLISHER_RDC_RTOL = 0.01
const PUBLISHER_RAC_RTOL = 0.025
# Kersting's AAC resistance at 50 C against the catalog's AC resistances at 25
# and 75 C interpolated to 50 C: three significant figures each and a linear
# interpolation, 1 %.
const KERSTING_AAC_R50_RTOL = 0.01
# The documented discrepancy: Kersting's single-layer 6/1 ACSR resistance
# exceeds the catalog's by more than 5 % (the source note says 7 to 14 %).
const KERSTING_SINGLE_LAYER_EXCESS = 0.05
# The AC/DC factor R_ac(T) / (R_dc,20 (1 + α (T - 20))): each resistance is
# printed to three significant figures, so the factor of a conductor with no
# skin effect can read up to 1 % below 1. Skin effect and, for single-layer
# ACSR, core magnetization raise it; Ergon's own Cherry (6/4.75 + 7/1.60
# ACSR/GZ, Table 6-5: 0.271 and 0.372 ohm/km) gives 1.19, so 1.25 bounds it.
const AC_DC_FACTOR_MIN = 0.99
const AC_DC_FACTOR_MAX = 1.25
# The two OpenDSS-validated Carson implementations agree to rounding of the
# series terms (as in test/lineconstants_tests.jl).
const ODS_CARSON_RTOL = 1e-4

_ct(id) = conductor_type(id)
_ct_code(code) = conductor_type(only(conductor_types(; code)))

# A minimal valid catalogue, for the loader's rejection tests.
function _ct_minimal()
    Dict{String,Any}(
        "schema" => "bmopf-conductor-types/1",
        "sources" => Dict{String,Any}("s" => Dict{String,Any}(
            "citation" => "c", "kind" => "utility_standard", "grade" => "B")),
        "series" => Any[Dict{String,Any}("id" => "X", "region" => "AU", "frequency_Hz" => 50)],
        "conductor" => Any[Dict{String,Any}(
            "id" => "X-1", "series" => "X", "code" => "ONE", "diameter_mm" => 10.0,
            "gmr_mm" => 4.0, "provenance" => Dict{String,Any}(
                "diameter_mm" => "source:s", "gmr_mm" => "source:s"))],
        "rating_table" => Dict{String,Any}("t" => Dict{String,Any}(
            "source" => "s", "region" => "AU",
            "columns" => Dict{String,Any}("c" => Dict{String,Any}("ambient_C" => 30)))),
        "rating" => Any[Dict{String,Any}("conductor" => "X-1", "table" => "t",
            "amps" => Dict{String,Any}("c" => 100),
            "provenance" => Dict{String,Any}("amps" => "source:s"))])
end

function _ct_load(raw)
    path = joinpath(mktempdir(), "conductors.toml")
    open(io -> TOML.print(io, raw), path, "w")
    conductor_types(; library = path)
end

_ct_rejects(f) = (raw = _ct_minimal(); f(raw); try _ct_load(raw); false catch e; e isa ArgumentError end)

@testset "Standard overhead conductors" begin
    ids = conductor_types()

    @testset "data file integrity" begin
        @test _CT_RAW["schema"] == "bmopf-conductor-types/1"
        raw_ids = [c["id"] for c in _CT_RAW["conductor"]]
        @test allunique(raw_ids)
        @test sort(raw_ids) == ids
        # Each id restates its series, and every conductor's code finds it.
        for c in _CT_RAW["conductor"]
            @test startswith(c["id"], c["series"] * "-")
            @test c["id"] in conductor_types(; code = c["code"])
        end
        # Every rating column is a positive current under a table that exists.
        for r in _CT_RAW["rating"], (col, a) in r["amps"]
            @test haskey(_CT_RAW["rating_table"][r["table"]]["columns"], col)
            @test a > 0
        end
        @test isempty(intersect(keys(_CT_RAW["sources"]), keys(get(_CT_RAW, "corroboration", Dict()))))
    end

    @testset "loader rejects a broken catalogue" begin
        @test _ct_load(_ct_minimal()) == ["X-1"]
        @test _ct_rejects(r -> delete!(r["conductor"][1]["provenance"], "gmr_mm"))
        @test _ct_rejects(r -> r["conductor"][1]["provenance"]["gmr_mm"] = "source:nowhere")
        @test _ct_rejects(r -> r["conductor"][1]["series"] = "Y")
        @test _ct_rejects(r -> r["conductor"][1]["gmr_ft"] = 0.01)       # two units for one quantity
        @test _ct_rejects(r -> delete!(r["conductor"][1], "diameter_mm"))
        @test _ct_rejects(r -> r["conductor"][1]["r_ac_ohm_per_km"] = 0.3) # no temperature, no basis
        @test _ct_rejects(r -> r["rating"][1]["amps"]["d"] = 100)         # column the table lacks
        @test _ct_rejects(r -> r["rating"][1]["amps"]["c"] = -1)
        @test _ct_rejects(r -> push!(r["rating"], deepcopy(r["rating"][1])))
        @test _ct_rejects(r -> r["rating"][1]["conductor"] = "X-2")
        @test _ct_rejects(r -> r["corroboration"] = Dict{String,Any}("s" => Dict{String,Any}("citation" => "c", "supports" => [])))
        @test _ct_rejects(r -> r["schema"] = "bmopf-conductor-types/0")
    end

    @testset "loader and API" begin
        c = _ct("AU-AAC1350-MOON")
        # Prysmian AAC 1350 table, typed here: 0.232 and 0.282 ohm/km, 5.17 mm, 14.3 mm.
        @test c.r_dc_20C ≈ 0.232e-3 rtol=RTOL_IDENTITY
        @test c.r_ac ≈ 0.282e-3 rtol=RTOL_IDENTITY
        @test c.gmr_m ≈ 5.17e-3 rtol=RTOL_IDENTITY
        @test c.radius_m ≈ 14.3e-3 / 2 rtol=RTOL_IDENTITY
        @test c.provenance["gmr_mm"].key == "prysmian_au_bohc_2022"
        @test c.provenance["alpha_20_per_C"].key == "ergon_stnw3361"
        # US units: Linnet 0.0615 ohm/kft and 0.0242 ft (TransPowr ACSR table).
        l = _ct("US-ACSR-LINNET")
        @test l.r_ac ≈ 0.0615 / 304.8 rtol=RTOL_IDENTITY
        @test l.gmr_m ≈ 0.0242 * 0.3048 rtol=RTOL_IDENTITY
        @test l.frequency_Hz == 60
        @test conductor_types(; code = "moon") == ["AU-AAC1350-MOON"]
        @test_throws ArgumentError conductor_type("MOON")   # a code, not an id
        # Regions nest: an AU conductor applies in Queensland; a US one does not.
        @test "AU-AAC1350-MOON" in conductor_types(; region = "AU-QLD")
        @test !("US-ACSR-LINNET" in conductor_types(; region = "AU-QLD"))
        # Rating tables apply by region: Energex only in South East Queensland.
        tables(region) = Set(r.table for r in conductor_ratings("AU-AAC1350-MOON"; region))
        @test "energex_00302" in tables("AU-QLD-SEQ")
        @test !("energex_00302" in tables("AU-QLD"))
        @test tables("AU-WA") == Set(["prysmian_au_bohc_2022"])
        # STNW3361 Table 14-3, Moon: South coastal winter 6 pm normal 521 A at 75 C.
        r = only(filter(x -> x.column == "south_coastal_winter_6pm_normal",
                        conductor_ratings("AU-AAC1350-MOON"; table = "ergon_stnw3361")))
        @test r.i_max == 521
        @test r.max_conductor_C == 75
        @test r.conditions["ambient_C"] == 10
        # A table that states no conditions gives no maximum temperature.
        @test conductor_ratings("US-IEEE-336-4-ACSR")[1].max_conductor_C === nothing
    end

    @testset "wire_data bridge" begin
        w = conductor_wire_data("AU-AAC1350-MOON"; rating = ("ergon_stnw3361", "south_coastal_winter_6pm_normal"))
        @test w["kind"] == "overhead"
        @test w["i_max"] == 521
        @test w["temperature_ref"] == 75
        @test w["r_ac"] ≈ 0.282e-3 rtol=RTOL_IDENTITY
        @test !haskey(conductor_wire_data("AU-AAC1350-MOON"), "i_max")
        @test_throws ArgumentError conductor_wire_data("AU-AAC1350-MOON"; rating = ("ergon_stnw3361", "nope"))
        # Kersting's conductors carry no DC resistance or alpha: those are left out.
        k = conductor_wire_data("US-IEEE-336-4-ACSR")
        @test !haskey(k, "r_dc") && !haskey(k, "alpha_20")
        @test k["temperature_ref"] == 50
    end

    @testset "Prysmian AU: GMR = 0.5 D Kg and Xa from the GMR (catalog p. 17)" begin
        kg = Dict(7 => 0.7256, 19 => 0.7577, 37 => 0.7678, 61 => 0.7722)
        for s in ("AU-AAC1350", "AU-AAAC1120"), id in conductor_types(; series = s)
            c = _ct(id)
            n = parse(Int, first(split(c.stranding, "/")))
            haskey(kg, n) || continue
            @test isapprox(c.gmr_m, 0.5 * c.diameter_m * kg[n];
                           atol = PRYSMIAN_GMR_HALF_DIGIT_M + 0.5 * kg[n] * PRYSMIAN_DIAMETER_HALF_DIGIT_M)
        end
        # Xa = 0.1736 (f/60) log10(0.3048/GMR) ohm/km. Mars and Helium (7/3.75)
        # print 0.272 where their own GMR, 4.08 mm, gives 0.271: a catalog slip.
        slips = ("AU-AAC1350-MARS", "AU-AAAC1120-HELIUM")
        for s in ("AU-AAC1350", "AU-AAAC1120", "AU-ACSR-GZ", "AU-ACSR-AC", "AU-HDCU"),
                id in conductor_types(; series = s)
            c = _ct(id)
            (c.xa === nothing || c.gmr_m === nothing || id in slips) && continue
            xa = 0.1736e-3 * (c.frequency_Hz / 60) * log10(0.3048 / c.gmr_m)
            dxa = 0.1736e-3 * (c.frequency_Hz / 60) / log(10) * PRYSMIAN_GMR_HALF_DIGIT_M / c.gmr_m
            @test isapprox(c.xa, xa; atol = PRYSMIAN_XA_HALF_DIGIT_OHM_PER_M + dxa)
        end
    end

    @testset "resistances against Ergon STNW3361 Table 6-4" begin
        # code => (R_dc at 20 C, R_ac at 75 C) in ohm/km, typed from Table 6-4.
        ergon = Dict("LIBRA" => (0.579, 0.708), "MARS" => (0.37, 0.452), "MOON" => (0.232, 0.284),
                     "PLUTO" => (0.137, 0.168), "CHLORINE" => (0.864, 1.049),
                     "FLUORINE" => (0.601, 0.73), "HELIUM" => (0.383, 0.465),
                     "IODINE" => (0.239, 0.29), "APPLE" => (0.677, 0.893),
                     "BANANA" => (0.433, 0.587), "RAISIN" => (1.58, 2.047),
                     "SULTANA" => (0.893, 1.172))
        for (code, (rdc, rac)) in ergon
            c = _ct_code(code)
            c.r_dc_20C === nothing || @test isapprox(c.r_dc_20C, rdc * 1e-3; rtol = PUBLISHER_RDC_RTOL)
            c.r_ac === nothing || @test isapprox(c.r_ac, rac * 1e-3; rtol = PUBLISHER_RAC_RTOL)
        end
    end

    @testset "Ergon Table 14-4 reactance differences follow the GMR" begin
        # On one construction, X1(a) - X1(b) = (ω μ0 / 2π) ln(GMR_b / GMR_a).
        # 11 kV intermediate delta column, all-aluminium conductors only
        # (Ergon's ACSR reactances do not follow any published GMR).
        x1 = Dict("LIBRA" => 0.370, "MARS" => 0.356, "MOON" => 0.341, "PLUTO" => 0.321,
                  "CHLORINE" => 0.382, "HELIUM" => 0.356, "IODINE" => 0.341)
        k = 2π * 50 * 2e-7
        g(code) = _ct_code(code).gmr_m
        for (code, x) in x1
            dg = k * PRYSMIAN_GMR_HALF_DIGIT_M * (1 / g(code) + 1 / g("MOON"))
            @test isapprox((x - x1["MOON"]) * 1e-3, k * log(g("MOON") / g(code));
                           atol = ERGON_X1_DIFFERENCE_ATOL_OHM_PER_M + dg)
        end
    end

    @testset "AC/DC resistance ratio is physical" begin
        # R_ac(T) / (R_dc,20 (1 + α (T - 20))) is the skin-effect (and, for
        # ACSR, magnetization) factor.
        for id in ids
            c = _ct(id)
            any(isnothing, (c.r_ac, c.r_dc_20C, c.alpha_20)) && continue
            f = c.r_ac / (c.r_dc_20C * (1 + c.alpha_20 * (c.r_ac_temperature_C - 20)))
            @test AC_DC_FACTOR_MIN < f < AC_DC_FACTOR_MAX
        end
    end

    @testset "Kersting's IEEE feeder conductors against the US catalog" begin
        # TransPowr AAC R_ac at 25 and 75 C, ohm/kft, typed from the catalog.
        cat = Dict("#2-AA" => (0.264, 0.316), "1-0-AA" => (0.166, 0.199),
                   "2-0-AA" => (0.132, 0.158), "500-AA" => (0.0356, 0.0425),
                   "1000-AA" => (0.0183, 0.0217))
        for (k, (r25, r75)) in cat
            id = "US-IEEE-" * replace(k, "#" => "")
            r50 = (r25 + r75) / 2 / 304.8
            @test isapprox(_ct(id).r_ac, r50; rtol = KERSTING_AAC_R50_RTOL)
        end
        # AAC GMRs agree exactly as printed (0.0111 ft for 1/0 Poppy).
        @test _ct("US-IEEE-1-0-AA").gmr_m == _ct("US-AAC-POPPY").gmr_m
        # Single-layer 6/1 ACSR: Kersting's 50 C resistance well above the catalog's.
        for (k, (r25, r75)) in ("4-0-ACSR" => (0.0812, 0.116), "1-0-ACSR" => (0.163, 0.218))
            r50 = (r25 + r75) / 2 / 304.8
            @test _ct("US-IEEE-" * k).r_ac > (1 + KERSTING_SINGLE_LAYER_EXCESS) * r50
        end
    end

    if @isdefined(_HAS_ODS) && _HAS_ODS
        @testset "conductor_wire_data compiles like OpenDSS WireData (live)" begin
            OpenDSSDirect.dss("Clear")
            OpenDSSDirect.dss("Redirect \"$(normpath(joinpath(@__DIR__, "data", "conductor_types", "moon_mars_flat.dss")))\"")
            OpenDSSDirect.Lines.Name("l1")
            R = Matrix{Float64}(OpenDSSDirect.Lines.RMatrix())
            X = Matrix{Float64}(OpenDSSDirect.Lines.XMatrix())
            net = Dict{String,Any}(
                "wire_data" => Dict{String,Any}("moon" => conductor_wire_data("AU-AAC1350-MOON"),
                                                "mars" => conductor_wire_data("AU-AAC1350-MARS")),
                "line_geometry" => Dict{String,Any}("g" => Dict{String,Any}(
                    "frequency" => 50.0, "earth_resistivity" => 100.0,
                    "earth_model" => "modified_carson",
                    "conductors" => Any[Dict{String,Any}("wire_data" => w, "x" => x, "y" => y, "terminal" => t)
                        for (w, x, y, t) in (("moon", -1.2, 10.0, "a"), ("moon", 0.0, 10.0, "b"),
                                             ("moon", 1.2, 10.0, "c"), ("mars", 0.0, 8.5, "n"))])))
            compile_linecode(net, "g")
            lc = net["linecode"]["g"]
            relerr(a, b) = maximum(abs.(a .- b)) / maximum(abs.(b))
            @test relerr(BMOPFTools._pattern_keys_to_matrix(lc, "R_series_"), R) < ODS_CARSON_RTOL
            @test relerr(BMOPFTools._pattern_keys_to_matrix(lc, "X_series_"), X) < ODS_CARSON_RTOL
        end
    end
end

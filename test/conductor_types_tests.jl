# Standard overhead conductors (data/conductor_types.toml), the shared
# type-library core (src/augmentation/type_library.jl), and the derivation of
# conductor parameters from the catalog's primitive data.
#
# The catalog holds no impedance. Expected values come from evidence outside
# both the transcription and the calculation layer: the resistivities the
# material standards give (IEC 60889, EN 50183, IEC 60028), each source's own
# redundancy (season and temperature order of a rating table, the post-fault
# to pre-fault ratio its method fixes), published GMRs and AC resistances kept
# as oracles in test/data/conductor_types/published_impedances.toml, a second
# publisher's resistances and sequence reactances (Ergon STNW3361 Tables 6-4
# and 14-4, typed here from the standard), Kersting's IEEE test-feeder table,
# and a live OpenDSS line-geometry deck.

using Test
using TOML
using BMOPFTools

const _CT_PATH = joinpath(@__DIR__, "..", "data", "conductor_types.toml")
const _CT_RAW = TOML.parsefile(_CT_PATH)
const _CT_ORACLES = TOML.parsefile(joinpath(@__DIR__, "data", "conductor_types", "published_impedances.toml"))

# Resistivity at 20 C [nΩ m] of the conducting material, from the material
# standards: IEC 60889 hard-drawn aluminum (61 % IACS), EN 50183 AL3
# (52.5 % IACS), IEC 60028 annealed copper over 0.97 for hard-drawn (97 %
# IACS). R_dc A / ρ is the stranding increment, the extra length of the
# helically laid wires, 1 % to 3 % for 7 to 91 wires; 0 to 4 % allows for
# the three significant figures of printed resistances.
const MATERIAL_RESISTIVITY_NOHM_M = Dict("AL1350" => 28.264, "AL3" => 32.84, "CU_HD" => 17.77)
const STRANDING_INCREMENT_RANGE = (1.0, 1.04)
# A printed overall diameter against the diameter of its wires in contact:
# printed to 0.1 mm (up to 1.2 % for a 4 mm conductor) and measured over a
# laid conductor, whose layers do not quite close (BDK's 122-AL1/71-ST1A
# prints 18.0 mm for 17.8 mm of wire); 1.5 %.
const PRINTED_DIAMETER_RTOL = 0.015
# Published GMRs are printed to three significant figures (up to 0.5 %) from
# the publisher's own stranding factors; the US tables round further: within
# 1 % of the equal-current GMR for homogeneous and three-layer conductors.
const PUBLISHED_GMR_RTOL = 0.01
# Two-layer ACSR: the publisher's GMR also folds in the small flux of the
# core and its own layer geometry; US tables sit up to 1 % below the equal-
# current value: 1.5 %.
const PUBLISHED_ACSR2_GMR_RTOL = 0.015
# Two publishers' resistances of the same construction: three significant
# figures each (up to 0.4 % rounding at the low end of a decade), different
# conductivity and lay allowances: DC within 1 %. AC values also carry each
# publisher's skin-effect model: within 2.5 %.
const PUBLISHER_RDC_RTOL = 0.01
const PUBLISHER_RAC_RTOL = 0.025
# Ergon prints sequence reactances to 0.001 ohm/km: a difference of two
# printed values carries two half-digits.
const ERGON_X1_DIFFERENCE_ATOL_OHM_PER_M = 2 * 0.0005e-3
# Single-layer ACSR: the steel core's magnetization shrinks the published
# GMR by at least 15 % below the nonmagnetic value (Prysmian AU, 18 %;
# TransPowr, 44 % or more).
const SINGLE_LAYER_GMR_SHRINK = 0.15
# SD8A/3 Table A2 rates pre-fault at 3 % exceedance and post-fault at 9 %;
# the ratio of the two currents is the square root of the ratio of the
# exceedance factors, 1.09 to 1.10 across the table: allow 1.08 to 1.11.
const NGED_POST_PRE_RANGE = (1.08, 1.11)
# NPG's 3 % excursion ratings exceed its 0 % ratings by the ER P27 factor for
# the circuit type, 1.12 to 1.15 across Tables 14-16.
const NPG_EXC3_EXC0_RANGE = (1.11, 1.16)
# Skin effect alone keeps R_ac / R_dc above 1; the largest catalogd
# conductor (957 mm2) at 60 Hz stays below 1.15.
const AC_DC_RATIO_MAX = 1.15
# Kersting's 50 C, 60 Hz resistance and GMR against the derived values for the
# matching catalog construction: three significant figures and his
# sources' own skin-effect allowances, 2 %. His ACSR resistances sit 2.7 %
# above TransPowr's own (336.4 kcmil: 0.306 ohm/mile against Linnet's
# 0.0615 ohm/kft at 75 C referred to 50 C, 0.298 ohm/mile): 3.5 % there.
const KERSTING_RTOL = 0.02
const KERSTING_ACSR_RAC_RTOL = 0.035
# The two OpenDSS-validated Carson implementations agree to rounding of the
# series terms (as in test/lineconstants_tests.jl).
const ODS_CARSON_RTOL = 1e-4

_ct(id) = conductor_type(id)
_ct_code(code) = conductor_type(only(conductor_types(; code)))

# A minimal valid catalog, for the loader's rejection tests.
function _ct_minimal()
    Dict{String,Any}(
        "schema" => "bmopf-conductor-types/2",
        "sources" => Dict{String,Any}("s" => Dict{String,Any}(
            "citation" => "c", "kind" => "utility_standard", "grade" => "B")),
        "assumptions" => Dict{String,Any}("a" => Dict{String,Any}(
            "statement" => "st", "basis" => "b")),
        "materials" => Dict{String,Any}("AL" => Dict{String,Any}(
            "description" => "aluminum", "magnetic" => false)),
        "series" => Any[Dict{String,Any}("id" => "X", "region" => "AU", "frequency_Hz" => 50,
                                         "conductor_material" => "AL")],
        "conductor" => Any[Dict{String,Any}(
            "id" => "X-1", "series" => "X", "code" => "ONE", "stranding" => "7/3.00",
            "r_dc_20C_ohm_per_km" => 0.6, "provenance" => Dict{String,Any}(
                "stranding" => "source:s", "r_dc_20C_ohm_per_km" => "source:s"))],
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

# A published oracle row in SI: (gmr, r_ac, temperature) or nothing.
function _ct_oracle(r)
    g = haskey(r, "gmr_mm") ? r["gmr_mm"] * 1e-3 : haskey(r, "gmr_ft") ? r["gmr_ft"] * 0.3048 : nothing
    rac = haskey(r, "r_ac_ohm_per_km") ? r["r_ac_ohm_per_km"] * 1e-3 :
          haskey(r, "r_ac_ohm_per_kft") ? r["r_ac_ohm_per_kft"] / 304.8 : nothing
    (gmr = g, r_ac = rac, temperature_C = get(r, "r_ac_temperature_C", nothing))
end
_ct_layers(c) = BMOPFTools._strand_layers(c.stranding)

@testset "Standard overhead conductors" begin
    ids = conductor_types()

    @testset "data file integrity" begin
        @test _CT_RAW["schema"] == "bmopf-conductor-types/2"
        raw_ids = [c["id"] for c in _CT_RAW["conductor"]]
        @test allunique(raw_ids)
        @test sort(raw_ids) == ids
        for c in _CT_RAW["conductor"]
            @test startswith(c["id"], c["series"] * "-")
            @test c["id"] in conductor_types(; code = c["code"])
        end
        for r in _CT_RAW["rating"], (col, a) in r["amps"]
            @test haskey(_CT_RAW["rating_table"][r["table"]]["columns"], col)
            @test a > 0
        end
        @test isempty(intersect(keys(_CT_RAW["sources"]), keys(get(_CT_RAW, "corroboration", Dict()))))
        # Primitive data only: no conductor carries an impedance.
        for c in _CT_RAW["conductor"], k in keys(c)
            @test !occursin(r"^(r_ac|gmr|xa)_", k)
        end
        @test Set(s["region"] for s in _CT_RAW["series"]) == Set(["AU", "US", "GB", "DE"])
    end

    @testset "loader rejects a broken catalog" begin
        @test _ct_load(_ct_minimal()) == ["X-1"]
        @test _ct_rejects(r -> delete!(r["conductor"][1]["provenance"], "stranding"))
        @test _ct_rejects(r -> r["conductor"][1]["provenance"]["stranding"] = "source:nowhere")
        @test _ct_rejects(r -> r["conductor"][1]["series"] = "Y")
        @test _ct_rejects(r -> r["conductor"][1]["r_dc_20C_ohm_per_kft"] = 0.2)  # two units
        @test _ct_rejects(r -> delete!(r["conductor"][1], "stranding"))
        @test _ct_rejects(r -> r["conductor"][1]["stranding"] = "7-3.00")
        # A stranding that fixes no diameter needs one printed.
        @test _ct_rejects(r -> r["conductor"][1]["stranding"] = "8/3.00")
        # Impedances are derived, never stored.
        @test _ct_rejects(r -> (r["conductor"][1]["gmr_mm"] = 4.0;
                                r["conductor"][1]["provenance"]["gmr_mm"] = "source:s"))
        @test _ct_rejects(r -> (r["conductor"][1]["r_ac_ohm_per_km"] = 0.7;
                                r["conductor"][1]["provenance"]["r_ac_ohm_per_km"] = "source:s"))
        @test _ct_rejects(r -> r["series"][1]["conductor_material"] = "ZZ")
        @test _ct_rejects(r -> r["series"][1]["core_material"] = "ZZ")
        @test _ct_rejects(r -> delete!(r["materials"]["AL"], "magnetic"))
        @test _ct_rejects(r -> r["rating_table"]["t"]["conditions_basis"] = "assumption:nowhere")
        @test _ct_rejects(r -> r["rating"][1]["amps"]["d"] = 100)
        @test _ct_rejects(r -> r["rating"][1]["amps"]["c"] = -1)
        @test _ct_rejects(r -> push!(r["rating"], deepcopy(r["rating"][1])))
        @test _ct_rejects(r -> r["rating"][1]["conductor"] = "X-2")
        @test _ct_rejects(r -> r["schema"] = "bmopf-conductor-types/1")
        # A resolvable assumed-conditions basis loads.
        raw = _ct_minimal(); raw["rating_table"]["t"]["conditions_basis"] = "assumption:a"
        @test _ct_load(raw) == ["X-1"]
    end

    @testset "loader and API" begin
        c = _ct("AU-AAC1350-MOON")
        # Prysmian AAC 1350 table, typed here: 7/4.75, 0.232 ohm/km, 14.3 mm.
        @test c.stranding == "7/4.75"
        @test c.r_dc_20C ≈ 0.232e-3 rtol=RTOL_IDENTITY
        @test c.radius_m ≈ 14.3e-3 / 2 rtol=RTOL_IDENTITY
        @test c.conductor_material == "AL1350" && c.core_material === nothing && !c.magnetic
        @test !c.diameter_from_stranding
        @test c.provenance["alpha_20_per_C"].key == "ergon_stnw3361"
        @test _ct("AU-SC-GZ-3x2.75").magnetic
        @test _ct("US-ACSR-LINNET").frequency_Hz == 60
        @test conductor_types(; code = "moon") == ["AU-AAC1350-MOON"]
        @test_throws ArgumentError conductor_type("MOON")
        # NPG IMP/001/011 Table 27: AL5 Oak 21.98 % per km on 100 MVA at 11 kV.
        oak5 = _ct("GB-AAAC-AL5-OAK")
        @test oak5.r_dc_20C ≈ 21.98e-2 * 11^2 / 100 * 1e-3 rtol=RTOL_IDENTITY
        # No source prints its diameter: three wire diameters of 4.65 mm.
        @test oak5.diameter_from_stranding
        @test oak5.diameter_m ≈ 3 * 4.65e-3 rtol=RTOL_IDENTITY
        @test oak5.provenance["r_dc_20C_ohm_per_km"].key == "npg_imp001011"
        # Regions nest: an AU conductor applies in Queensland, a GB one does not.
        @test "AU-AAC1350-MOON" in conductor_types(; region = "AU-QLD")
        @test !("GB-AAAC-AL3-OAK" in conductor_types(; region = "AU-QLD"))
        tables(id, region) = Set(r.table for r in conductor_ratings(id; region))
        @test "energex_00302" in tables("AU-AAC1350-MOON", "AU-QLD-SEQ")
        @test !("energex_00302" in tables("AU-AAC1350-MOON", "AU-QLD"))
        @test tables("GB-ACSR-DOG", "GB-NGED") == Set(["nged_sd8a3"])
        @test tables("GB-ACSR-DOG", "GB-NPG") == Set(["npg_imp001011"])
        @test isempty(tables("GB-ACSR-DOG", "GB"))
        # STNW3361 Table 14-3, Moon: South coastal winter 6 pm normal 521 A at 75 C.
        r = only(filter(x -> x.column == "south_coastal_winter_6pm_normal",
                        conductor_ratings("AU-AAC1350-MOON"; table = "ergon_stnw3361")))
        @test r.i_max == 521 && r.max_conductor_C == 75 && r.conditions["ambient_C"] == 10
        @test r.conditions_basis === nothing
        # SD8A/3 Table C.6, Dog: 65 C winter post-fault 398 A; C.4 Hazel AL3:
        # 50 C summer pre-fault 191 A.
        rating(id, t, col) = only(filter(x -> x.column == col, conductor_ratings(id; table = t)))
        d = rating("GB-ACSR-DOG", "nged_sd8a3", "post_fault_winter_65C")
        @test d.i_max == 398 && d.max_conductor_C == 65 && d.conditions["ambient_C"] == 4
        @test rating("GB-AAAC-AL3-HAZEL", "nged_sd8a3", "pre_fault_summer_50C").i_max == 191
        # NPG Table 15, Dog at 75 C: 372 A summer at 3 % excursion; Table 8,
        # Hazel AL3 at 50 C winter: 206 A (0 %, the 11 kV table).
        @test rating("GB-ACSR-DOG", "npg_imp001011", "exc3_summer_75C").i_max == 372
        @test rating("GB-AAAC-AL3-HAZEL", "npg_imp001011", "exc0_winter_50C").i_max == 206
        # BDK 243-AL1/39-ST1A: 645 A; its conditions come from an assumption.
        b = only(conductor_ratings("DE-AL1ST1A-243-39"))
        @test b.i_max == 645 && b.max_conductor_C == 80
        @test b.conditions_basis.key == "de_rating_conditions"
        @test only(conductor_ratings("DE-CU-95")).max_conductor_C === nothing
    end

    @testset "transcriptions: resistivity and diameter" begin
        n = 0
        for id in ids
            c = _ct(id)
            rho = get(MATERIAL_RESISTIVITY_NOHM_M, c.conductor_material, nothing)
            # Homogeneous conductors only: in steel-reinforced conductors some
            # publishers count the core's conductance (TransPowr at 8 % IACS,
            # aluminum-clad steel) and some do not.
            if rho !== nothing && c.core_material === nothing && c.area_m2 !== nothing &&
               c.r_dc_20C !== nothing
                k = c.r_dc_20C * c.area_m2 / (rho * 1e-9)
                @test STRANDING_INCREMENT_RANGE[1] <= k <= STRANDING_INCREMENT_RANGE[2]
                n += 1
            end
            if !c.diameter_from_stranding
                ds = BMOPFTools._stranding_diameter(c.stranding)
                ds === nothing || @test isapprox(c.diameter_m, ds; rtol = PRINTED_DIAMETER_RTOL)
            end
        end
        @test n > 100
    end

    @testset "rating tables: each source's own redundancy" begin
        seasons = ("summer", "inter_warm", "inter_cool", "winter")
        for r in filter(x -> x["table"] == "nged_sd8a3", _CT_RAW["rating"])
            a = r["amps"]
            for T in (50, 65, 75)
                pre = [a["pre_fault_$(s)_$(T)C"] for s in seasons]
                post = [a["post_fault_$(s)_$(T)C"] for s in seasons]
                @test issorted(pre) && issorted(post)
                @test all(NGED_POST_PRE_RANGE[1] .<= post ./ pre .<= NGED_POST_PRE_RANGE[2])
                T > 50 && @test all(pre .> [a["pre_fault_$(s)_$(T == 65 ? 50 : 65)C"] for s in seasons])
            end
        end
        for r in filter(x -> x["table"] == "npg_imp001011", _CT_RAW["rating"])
            a = r["amps"]
            for T in (50, 65, 75), e in (0, 3)
                v = [get(a, "exc$(e)_$(s)_$(T)C", missing) for s in ("summer", "spring_autumn", "winter")]
                any(ismissing, v) || @test issorted(v)
            end
            for (k, v) in a
                startswith(k, "exc3") || continue
                q = v / a[replace(k, "exc3" => "exc0")]
                @test NPG_EXC3_EXC0_RANGE[1] <= q <= NPG_EXC3_EXC0_RANGE[2]
            end
        end
        # BDK: a lower resistance carries more current, within each series.
        for s in ("DE-AL1", "DE-AL1ST1A")
            rows = [(_ct(r["conductor"]).r_dc_20C, only(values(r["amps"])))
                    for r in _CT_RAW["rating"] if _ct(r["conductor"]).series == s &&
                        r["table"] == "bdk_freileitungsseile_2015"]
            sort!(rows; by = first, rev = true)
            @test issorted(last.(rows))
        end
    end

    @testset "derived parameters against published values" begin
        for r in _CT_ORACLES["impedance"]
            c = _ct(r["conductor"])
            o = _ct_oracle(r)
            geo = _ct_layers(c)
            core = c.core_material !== nothing
            layers = geo.n_conducting_layers
            (c.magnetic || geo.reason !== nothing) && continue
            T = something(o.temperature_C, 20.0)
            p = conductor_parameters(c.id; temperature_C = T)
            pn = conductor_parameters(c.id; temperature_C = T, core_magnetization = :neglect)
            if core && layers == 1
                # Declined by default; the nonmagnetic values bound the
                # published ones: GMR above, AC resistance below.
                @test p.gmr === nothing && p.r_ac === nothing
                o.gmr === nothing || @test pn.gmr > (1 + SINGLE_LAYER_GMR_SHRINK) * o.gmr
                # An aluminum-clad core conducts and has a lower temperature
                # coefficient than the aluminum value assumed for the family
                # (alpha_acsr_ac), so the bound holds to the publisher
                # tolerance there: Angling's is 0.7 % above the printed value.
                slack = c.series == "AU-ACSR-AC" ? PUBLISHER_RAC_RTOL : 0.0
                o.r_ac === nothing || @test pn.r_ac < (1 + slack) * o.r_ac
                continue
            end
            if o.gmr !== nothing
                tol = core && layers == 2 ? PUBLISHED_ACSR2_GMR_RTOL : PUBLISHED_GMR_RTOL
                @test isapprox(p.gmr, o.gmr; rtol = tol)
            end
            (o.r_ac === nothing || c.r_dc_20C === nothing) && continue
            if core && layers == 3
                @test p.r_ac === nothing
                @test pn.r_ac < o.r_ac       # the core loss is not modeled
            else
                @test isapprox(p.r_ac, o.r_ac; rtol = PUBLISHER_RAC_RTOL)
            end
        end
    end

    @testset "derived AC/DC ratio is physical" begin
        for id in ids
            p = conductor_parameters(id; temperature_C = 75)
            p.ac_dc_ratio === nothing && continue
            @test 1 <= p.ac_dc_ratio < AC_DC_RATIO_MAX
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
            @test isapprox(c.r_dc_20C, rdc * 1e-3; rtol = PUBLISHER_RDC_RTOL)
            p = conductor_parameters(c.id; temperature_C = 75)
            # Single-layer and mixed-layer ACSR are declined: no comparison.
            p.r_ac === nothing || @test isapprox(p.r_ac, rac * 1e-3; rtol = PUBLISHER_RAC_RTOL)
        end
    end

    @testset "Ergon Table 14-4 reactance differences follow the derived GMR" begin
        # On one construction, X1(a) - X1(b) = (ω μ0 / 2π) ln(GMR_b / GMR_a).
        # 11 kV intermediate delta column, all-aluminum conductors.
        x1 = Dict("LIBRA" => 0.370, "MARS" => 0.356, "MOON" => 0.341, "PLUTO" => 0.321,
                  "CHLORINE" => 0.382, "HELIUM" => 0.356, "IODINE" => 0.341)
        k = 2π * 50 * 2e-7
        g(code) = conductor_parameters(only(conductor_types(; code))).gmr
        for (code, x) in x1
            @test isapprox((x - x1["MOON"]) * 1e-3, k * log(g("MOON") / g(code));
                           atol = ERGON_X1_DIFFERENCE_ATOL_OHM_PER_M)
        end
    end

    @testset "Kersting's IEEE feeder conductors" begin
        n = 0
        for r in _CT_ORACLES["kersting"]
            haskey(r, "catalog_id") || continue
            c = _ct(r["catalog_id"])
            # Same construction: Kersting's diameter is the catalog's.
            @test isapprox(r["diameter_in"] * 0.0254, c.diameter_m; rtol = PRINTED_DIAMETER_RTOL)
            p = conductor_parameters(c.id; temperature_C = r["r_ac_temperature_C"], frequency_Hz = 60)
            @test isapprox(p.gmr, r["gmr_ft"] * 0.3048; rtol = KERSTING_RTOL)
            tol = c.core_material === nothing ? KERSTING_RTOL : KERSTING_ACSR_RAC_RTOL
            @test isapprox(p.r_ac, r["r_ac_ohm_per_mile"] / 1609.344; rtol = tol)
            n += 1
        end
        @test n == 4
    end

    @testset "wire_data bridge" begin
        w = conductor_wire_data("AU-AAC1350-MOON"; temperature_C = 75,
                                rating = ("ergon_stnw3361", "south_coastal_winter_6pm_normal"))
        p = conductor_parameters("AU-AAC1350-MOON"; temperature_C = 75)
        @test w["kind"] == "overhead" && w["i_max"] == 521 && w["temperature_ref"] == 75
        @test w["r_ac"] == p.r_ac && w["gmr"] == p.gmr
        @test w["r_dc"] ≈ 0.232e-3 rtol=RTOL_IDENTITY
        @test !haskey(conductor_wire_data("AU-AAC1350-MOON"), "i_max")
        @test_throws ArgumentError conductor_wire_data("AU-AAC1350-MOON"; rating = ("ergon_stnw3361", "nope"))
        # A declined value is left out, so the engine's cross-default applies.
        dog = conductor_wire_data("GB-ACSR-DOG")
        @test !haskey(dog, "gmr") && !haskey(dog, "r_ac") && haskey(dog, "r_dc")
        @test haskey(conductor_wire_data("GB-ACSR-DOG"; core_magnetization = :neglect), "gmr")
        # Prysmian prints 0.223 ohm/km for ACSR/AC Cricket at 75 C.
        cricket = conductor_wire_data("AU-ACSR-AC-CRICKET"; temperature_C = 75)
        @test cricket["temperature_ref"] == 75
        @test isapprox(cricket["r_ac"], 0.223e-3; rtol = PUBLISHER_RAC_RTOL)
        # Without a temperature coefficient the resistance stays at 20 C, and
        # the entry says 20 C, not the temperature asked for.
        path = joinpath(mktempdir(), "conductors.toml")
        open(io -> TOML.print(io, _ct_minimal()), path, "w")
        w20 = conductor_wire_data("X-1"; temperature_C = 20, library = path)
        w75 = conductor_wire_data("X-1"; temperature_C = 75, library = path)
        @test w75["temperature_ref"] == 20 && w75["r_ac"] == w20["r_ac"]
    end

    if @isdefined(_HAS_ODS) && _HAS_ODS
        @testset "conductor_wire_data compiles like OpenDSS WireData (live)" begin
            # An original flat 11 kV geometry, Moon phases and a Mars neutral,
            # with the WireData written from the derived parameters.
            wd = Dict(n => conductor_wire_data(id; temperature_C = 75)
                      for (n, id) in ("moon" => "AU-AAC1350-MOON", "mars" => "AU-AAC1350-MARS"))
            deck = joinpath(mktempdir(), "flat.dss")
            open(deck, "w") do io
                println(io, "clear\nnew circuit.ct basekv=11 phases=3 bus1=sourcebus")
                println(io, "set defaultbasefreq=50\nset earthmodel=Carson")
                for (n, w) in wd
                    println(io, "new wiredata.$n rac=$(w["r_ac"]) runits=m gmr=$(w["gmr"]) ",
                            "gmrunits=m diam=$(2 * w["radius"]) radunits=m")
                end
                println(io, "new linegeometry.flat nconds=4 nphases=3 reduce=no")
                for (i, (n, x, h)) in enumerate((("moon", -1.2, 10.0), ("moon", 0.0, 10.0),
                                                 ("moon", 1.2, 10.0), ("mars", 0.0, 8.5)))
                    println(io, "~ cond=$i wire=$n x=$x h=$h units=m")
                end
                println(io, "new line.l1 bus1=sourcebus bus2=b2 geometry=flat length=1 units=m\nsolve")
            end
            OpenDSSDirect.dss("Clear")
            OpenDSSDirect.dss("Redirect \"$deck\"")
            OpenDSSDirect.Lines.Name("l1")
            R = Matrix{Float64}(OpenDSSDirect.Lines.RMatrix())
            X = Matrix{Float64}(OpenDSSDirect.Lines.XMatrix())
            net = Dict{String,Any}(
                "wire_data" => Dict{String,Any}(wd),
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

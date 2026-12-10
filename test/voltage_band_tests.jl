# One voltage-band convention for every pass. The expected bands come from the
# convention documented in config/default.toml ([operational.feeder_length]):
# LV < 1 kV, MV 1–35 kV, HV 35–100 kV, EHV ≥ 100 kV, each band including its
# lower edge, applied to the per-conductor nominal voltage.

using Test
using BMOPFTools

@testset "Voltage bands — one edge convention" begin
    band = BMOPFTools._voltage_band
    cases = [(230.0, "LV"), (999.999, "LV"), (1000.0, "MV"), (6350.0, "MV"),
             (34_999.0, "MV"), (35_000.0, "HV"), (38_105.0, "HV"),
             (99_999.0, "HV"), (100_000.0, "EHV"), (230_940.0, "EHV")]
    for (v, expected) in cases
        @test band(v) == expected
        # Every other classifier agrees with the shared helper.
        @test BMOPFTools._voltage_family(v) == Symbol(expected)
        @test startswith(BMOPFTools._voltage_level_label(v), expected * "_")
        @test BMOPFTools._level_name(v) == (expected == "EHV" ? "HV" : expected)
    end

    # Augmentation picks the recipe setting of the same band at an edge.
    r = BMOPFTools.default_recipe()
    @test BMOPFTools._vpn_pu(999.0, r) == r.vpn_lv_pu
    @test BMOPFTools._vpn_pu(1000.0, r) == r.vpn_mv_pu
    @test BMOPFTools._vpp_pu(34_999.0, r) == r.vpp_mv_pu
    @test BMOPFTools._vpp_pu(35_000.0, r) == r.vpp_hv_pu
end

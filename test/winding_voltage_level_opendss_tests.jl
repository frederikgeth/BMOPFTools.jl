# Nominal voltage levels against OpenDSS (issue #900): CalcVoltageBases solves
# the deck without load and gives each bus the listed base, over √3, nearest to
# its voltage. That kVBase is a per-conductor nominal OpenDSS chose on its own.
# Requires opendss_oracle_helpers.jl.

# The decks list rounded bases (0.4 kV for a 230 V coil, 22 kV for 12.7 kV): the
# largest rounding is 0.41 %. The error guarded against is a factor √3.
const VOLTAGE_LEVEL_KVBASE_RTOL = 5e-3

@testset "Voltage levels against OpenDSS kVBase" begin
    data(parts...) = joinpath(@__DIR__, "data", parts...)
    for path in (data("pf_comparison", "pf_3wdg_dyn.dss"), data("pf_comparison", "pf_4wdg_dyyn.dss"),
                 data("pf_comparison", "pf_3wdg_unequal_kva.dss"), data("pf_comparison", "pf_dy_xfmr.dss"),
                 data("pf_comparison", "pf_yd_xfmr.dss"), data("SWER", "Master.dss"),
                 data("transformer_neutral_grounding", "single_phase_nwinding_rneut.dss"),
                 data("transformer_neutral_grounding", "three_winding_rneut.dss"),
                 # A source held at 1.02 pu of basekv.
                 data("scenario_edits", "pf_3ph_line_upstream.dss"))
        levels = voltage_level_analysis(from_dss(path), Finding[])
        OpenDSSDirect.dss("Clear")
        OpenDSSDirect.dss("Redirect \"$path\"")
        compared = 0
        for (bus, level) in levels["bus_voltage_map"]
            # The import adds an internal bus behind the source impedance.
            OpenDSSDirect.Circuit.SetActiveBus(bus) >= 0 || continue
            @test level ≈ 1000 * OpenDSSDirect.Bus.kVBase() rtol=VOLTAGE_LEVEL_KVBASE_RTOL
            compared += 1
        end
        @test compared >= 2
    end
end

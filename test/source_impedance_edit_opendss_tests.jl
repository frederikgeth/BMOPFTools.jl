# OpenDSS oracle for SourceImpedanceEdit: the hand-built mirror of
# pf_3ph_line.dss gets a Thevenin source impedance from the edit, and its solved
# voltages must match OpenDSS on the same deck with the impedance on the
# Vsource (test/data/scenario_edits/pf_3ph_line_thevenin.dss for explicit
# sequence impedances, pf_3ph_line_mvasc.dss for a fault level). The plain deck
# is the counterfactual: the impedance must visibly move the load-bus voltages.
# Requires opendss_oracle_helpers.jl.

# Behind 0.05 Ω of source reactance, 45 kW of load drops the load-bus phase
# voltages by volts; 0.5 V is far above the oracle tolerance and below the change.
const ATOL_SOURCE_Z_SHIFT_V = 0.5

@testset "SourceImpedanceEdit against OpenDSS Vsource impedance" begin
    V_plain = _ods_volts(joinpath(_PF_CMP_DIR, "pf_3ph_line.dss"))
    @testset "explicit Z1/Z0" begin
        net, mf = apply_scenario(_net_3ph_line(),
            [SourceImpedanceEdit(z1=0.01 + 0.05im, z0=0.03 + 0.12im)])
        # The edit applied (an exclusion would leave the case unchanged).
        @test net["voltage_source"]["source"]["bus"] == "srcz_source"
        @test isempty(mf.edit_findings)
        V_bm = _bmopf_volts_pf(net)
        V_ods = _ods_volts(joinpath(@__DIR__, "data", "scenario_edits", "pf_3ph_line_thevenin.dss"))
        _cmp_volts(V_ods, V_bm; label="SourceImpedanceEdit Z1/Z0: ")
        @test abs(abs(V_plain["lb.3"]) - abs(V_ods["lb.3"])) > ATOL_SOURCE_Z_SHIFT_V
        # Zero sequence matters here: the unbalanced load sends zero-sequence
        # current through the source, so Z0 = Z1 would not match the deck.
        net1, _ = apply_scenario(_net_3ph_line(), [SourceImpedanceEdit(z1=0.01 + 0.05im)])
        V_z1 = _bmopf_volts_pf(net1)
        @test abs(V_z1["lb.3"] - V_ods["lb.3"]) > ORACLE_PF_ATOL_V
    end
    @testset "fault level (MVAsc3 = MVAsc1, X/R = 4)" begin
        net, _ = apply_scenario(_net_3ph_line(), [SourceImpedanceEdit(s_sc=5e6, x_over_r=4.0)])
        @test net["voltage_source"]["source"]["bus"] == "srcz_source"
        V_bm = _bmopf_volts_pf(net)
        V_ods = _ods_volts(joinpath(@__DIR__, "data", "scenario_edits", "pf_3ph_line_mvasc.dss"))
        _cmp_volts(V_ods, V_bm; label="SourceImpedanceEdit s_sc: ")
        @test abs(abs(V_plain["lb.3"]) - abs(V_ods["lb.3"])) > ATOL_SOURCE_Z_SHIFT_V
    end
end

# OpenDSS oracle for UpstreamSupplyEdit: the hand-built mirror of
# pf_3ph_line.dss gets its 0.415 kV source moved to 11 kV behind a 500 kVA Dyn
# transformer by the edit, and its solved voltages, the new 11 kV bus included,
# must match OpenDSS on test/data/scenario_edits/pf_3ph_line_upstream.dss. The
# plain deck is the counterfactual: the transformer must visibly move the old
# source bus. Requires opendss_oracle_helpers.jl.

# The transformer's leakage drop moves the src phase voltages by volts at this
# load; 0.5 V is far above the oracle tolerance and below the change.
const ATOL_UPSTREAM_SHIFT_V = 0.5

@testset "UpstreamSupplyEdit against OpenDSS Dy supply" begin
    params = Dict("s_rating" => 500e3, "v_secondary" => 415.0, "uk" => 0.04, "pk" => 5000.0,
                  "p0" => 1500.0, "i0" => sqrt(0.01^2 + 0.003^2))
    net, mf = apply_scenario(_net_3ph_line(),
        [UpstreamSupplyEdit(v_upstream=11_000.0, v_setpoint_pu=1.02, parameters=params)])
    # The edit applied with the calibrated tap the deck uses.
    t = net["transformer"]["delta_wye"]["upstream_source"]
    @test net["voltage_source"]["source"]["bus"] == "upstream_source"
    @test t["tap"] ≈ 1.02 rtol=RTOL_IDENTITY
    V_bm = _bmopf_volts_pf(net)
    V_ods = _ods_volts(joinpath(@__DIR__, "data", "scenario_edits", "pf_3ph_line_upstream.dss"))
    @test any(startswith(k, "upstream_source.") for k in keys(V_ods))
    _cmp_volts(V_ods, V_bm; label="UpstreamSupplyEdit: ")
    V_plain = _ods_volts(joinpath(_PF_CMP_DIR, "pf_3ph_line.dss"))
    @test abs(abs(V_plain["src.1"]) - abs(V_ods["src.1"])) > ATOL_UPSTREAM_SHIFT_V
end

# OpenDSS oracle for GroundingEdit (#417): the hand-built mirror of
# pf_3ph_line.dss receives a 5 + j1 Ω neutral-to-earth shunt at the load bus by
# GroundingEdit, and its solved voltages must match OpenDSS on the same deck
# with Reactor.men (test/data/scenario_edits/pf_3ph_line_men.dss). The plain
# deck is the counterfactual: the earthing must visibly move the load-bus
# neutral. Requires opendss_oracle_helpers.jl.

# The load-bus neutral moves by volts when earthed; 0.1 V is well above the
# oracle tolerance and well below the change.
const ATOL_GROUNDING_SHIFT_V = 0.1

@testset "GroundingEdit against OpenDSS neutral earthing" begin
    net, mf = apply_scenario(_net_3ph_line(), [GroundingEdit(bus_ids=["lb"], impedance=5 + 1im)])
    @test count(e -> e.component_type == :shunt, mf.entries) == 1 && isempty(mf.edit_findings)
    V_bm, slack_A = _bmopf_volts(net)
    @test slack_A < 1e-3
    deck = joinpath(@__DIR__, "data", "scenario_edits", "pf_3ph_line_men.dss")
    V_men = _ods_volts(deck)
    _cmp_volts(V_men, V_bm; label="GroundingEdit MEN: ")
    V_plain = _ods_volts(joinpath(_PF_CMP_DIR, "pf_3ph_line.dss"))
    @test abs(V_plain["lb.4"] - V_men["lb.4"]) > ATOL_GROUNDING_SHIFT_V
end

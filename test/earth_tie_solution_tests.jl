# Finite earth ties in a supplied solution. Expected values are Ohm's law on
# the prescribed terminal voltage: I = |V| / |Z| and P = |V|² · R / |Z|².
# Uses the synthetic case and result of finding_coverage_contract_solution_tests.jl.
using Test, BMOPFTools, JSON3

function _ets_net(; g=0.05, b=0.0)
    net = _fccs_net()
    net["terminal_conventions"] = Dict{String,Any}("phase" => ["a", "b", "c"],
        "neutral" => ["n"], "earth" => String[])
    net["voltage_source"]["src"]["v_magnitude"] = [230.0, 230.0, 230.0, 0.0]
    net["shunt"] = Dict{String,Any}("rod" => Dict{String,Any}("bus" => "b1",
        "terminal_map" => ["n"], "G_1_1" => g, "B_1_1" => b))
    net
end
function _ets_result(vn)
    result = _fccs_result()
    result["bus"]["b1"]["n"] = Dict{String,Any}("vr" => vn, "vi" => 0.0, "vm" => vn, "va" => 0.0)
    result
end

@testset "Earth ties in a solution" begin
    code = "W.SOL.EARTH_VOLTAGE_RISE"

    @testset "current, voltage and loss of a 20 Ω electrode" begin
        findings, summary = _fccs_profile(_ets_net(), _ets_result(60.0))
        et = summary["earth_ties"]
        @test et["status"] == "assessed" && et["n_ties"] == 1 && et["n_unassessed"] == 0
        tie = only(et["ties"])
        @test (tie["bus"], tie["terminal"], tie["role"]) == ("b1", "n", "customer")
        @test tie["current_a"] ≈ 60 / 20 rtol=RTOL_IDENTITY
        @test tie["dissipated_w"] ≈ 60^2 / 20 rtol=RTOL_IDENTITY
        @test tie["voltage_ratio"] ≈ 60 / 230 rtol=RTOL_IDENTITY
        @test et["max_current_a"] == tie["current_a"] && et["max_voltage_v"] == 60.0
        f = _fccs_only(findings, code)
        @test f.severity == WARNING && f.detail["n"] == 1
        @test only(f.detail["ties"])["bus"] == "b1"
        @test JSON3.read(JSON3.write(et), Dict{String,Any})["n_ties"] == 1
    end

    @testset "threshold: 50 V, whatever the voltage level" begin
        # The comparison is strict: 50 V is not reported, a little above is.
        @test !_fccs_has(first(_fccs_profile(_ets_net(), _ets_result(49.9))), code)
        @test _fccs_has(first(_fccs_profile(_ets_net(), _ets_result(50.1))), code)
        # The same 100 V across an electrode is reported at 12.7 kV, although
        # it is under 1 % of the nominal voltage there.
        mv = _ets_net()
        mv["voltage_source"]["src"]["v_magnitude"] = [12.7e3, 12.7e3, 12.7e3, 0.0]
        findings, summary = _fccs_profile(mv, _ets_result(100.0))
        @test only(summary["earth_ties"]["ties"])["voltage_ratio"] ≈ 100 / 12.7e3 rtol=RTOL_IDENTITY
        @test _fccs_has(findings, code)
    end

    @testset "optional fraction of the nominal voltage" begin
        # Off by default: 30 V at 230 V (13 %) is under 50 V and not reported.
        @test !_fccs_has(first(_fccs_profile(_ets_net(), _ets_result(30.0))), code)
        cfg = deepcopy(_FCCS_SYNTHETIC_RESULT)
        cfg["solution"]["earth_voltage_rise_max_fraction"] = 0.10
        profile(vn) = (f = Finding[]; BMOPFTools.solution_check(_ets_net(), _ets_result(vn), f; config=cfg); f)
        # 10 % of 230 V is 23 V: strict on both sides.
        @test !_fccs_has(profile(22.9), code)
        f = _fccs_only(profile(23.1), code)
        @test f.detail["thresholds"]["earth_voltage_rise_max_fraction"] == 0.10
        @test f.detail["thresholds"]["earth_voltage_rise_max_v"] == 50.0
        # 0 turns a test off, for the volts as for the fraction: 500 V is then
        # reported only by the fraction, and by nothing when both are 0.
        cfg["solution"]["earth_voltage_rise_max_v"] = 0.0
        @test !_fccs_has(profile(22.9), code)
        f = _fccs_only(profile(23.1), code)
        @test occursin("above 10.0 % of the nominal", f.message)
        cfg["solution"]["earth_voltage_rise_max_fraction"] = 0.0
        @test !_fccs_has(profile(500.0), code)
    end

    @testset "a reactive tie dissipates only in its resistance" begin
        # Y = 0.03 − 0.04j S is Z = 12 + 16j Ω, |Z| = 20 Ω.
        _, summary = _fccs_profile(_ets_net(g=0.03, b=-0.04), _ets_result(10.0))
        tie = only(summary["earth_ties"]["ties"])
        @test tie["impedance_ohm"] ≈ 20.0 rtol=RTOL_IDENTITY
        @test tie["current_a"] ≈ 0.5 rtol=RTOL_IDENTITY
        @test tie["dissipated_w"] ≈ 0.5^2 * 12 rtol=RTOL_IDENTITY
    end

    @testset "a shunt on a phase conductor is not an earthing electrode" begin
        # A single-phase capacitor sees the full phase voltage by design: it
        # is counted, and neither listed nor reported.
        net = _ets_net()
        net["shunt"]["cap"] = Dict{String,Any}("bus" => "b1", "terminal_map" => ["a"],
            "G_1_1" => 0.0, "B_1_1" => 1e-3)
        findings, summary = _fccs_profile(net, _ets_result(1.0))
        et = summary["earth_ties"]
        @test et["n_ties"] == 1 && et["n_phase_terminal_ties"] == 1
        @test only(et["ties"])["terminal_role"] == "neutral"
        @test et["max_voltage_ratio"] ≈ 1 / 230 rtol=RTOL_IDENTITY
        @test !_fccs_has(findings, code)
    end

    @testset "nothing to assess" begin
        # No finite tie: the fixture's only earth is the perfect source neutral.
        net = _ets_net(); delete!(net, "shunt")
        findings, summary = _fccs_profile(net, _ets_result(30.0))
        @test summary["earth_ties"]["n_ties"] == 0 && !_fccs_has(findings, code)
        # No reported voltage on the tied terminal.
        result = _fccs_result(); delete!(result["bus"]["b1"], "n")
        findings, summary = _fccs_profile(_ets_net(), result)
        @test summary["earth_ties"]["n_unassessed"] == 1 && !_fccs_has(findings, code)
        # No nominal voltage: the ratio is not computed and the absolute test
        # still applies.
        net = _ets_net(); delete!(net["voltage_source"]["src"], "v_magnitude")
        findings, summary = _fccs_profile(net, _ets_result(30.0))
        tie = only(summary["earth_ties"]["ties"])
        @test tie["voltage_ratio"] === nothing
        @test tie["current_a"] ≈ 1.5 rtol=RTOL_IDENTITY
        @test !_fccs_has(findings, code)
        @test _fccs_has(first(_fccs_profile(net, _ets_result(60.0))), code)
    end
end

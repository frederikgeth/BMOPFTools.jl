# Admittance cutoffs are a property of the Ybus representation, set with
# `YbusCutoffs`, and independent of the `[domain_rules]` Finding thresholds.

using Test
using BMOPFTools
import BMOPFTools: YbusCutoffs

# Two buses joined by one three-conductor line of R = 1e-5 Ω on each diagonal,
# so ‖Z‖_F = √3·1e-5 Ω ≈ 1.73e-5 Ω: below the default 1e-4 Ω line cutoff,
# above a 1e-5 Ω one. Terminal n is grounded on both buses (earth reference).
function _cutoff_net()
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "a" => Dict{String,Any}("terminal_names" => ["1","2","3","n"],
                                    "perfectly_grounded_terminals" => ["n"]),
            "b" => Dict{String,Any}("terminal_names" => ["1","2","3","n"],
                                    "perfectly_grounded_terminals" => ["n"])),
        "linecode" => Dict{String,Any}("tiny" => Dict{String,Any}(
            "R_series_1_1" => 1e-5, "R_series_2_2" => 1e-5, "R_series_3_3" => 1e-5,
            "X_series_1_1" => 0.0, "X_series_2_2" => 0.0, "X_series_3_3" => 0.0)),
        "line" => Dict{String,Any}("l" => Dict{String,Any}(
            "bus_from" => "a", "bus_to" => "b", "linecode" => "tiny", "length" => 1.0,
            "terminal_map_from" => ["1","2","3"], "terminal_map_to" => ["1","2","3"])))
end

@testset "Ybus cutoffs" begin
    @testset "construction" begin
        c = YbusCutoffs()
        @test c.line_z_ohm == 1e-4
        @test c.xfmr_z_ohm == 1e-6
        @test YbusCutoffs(line_z_ohm=0).line_z_ohm === 0.0
        for bad in (-1.0, Inf, NaN, true, "small")
            @test_throws ArgumentError YbusCutoffs(line_z_ohm=bad)
            @test_throws ArgumentError YbusCutoffs(xfmr_z_ohm=bad)
        end
    end

    net = _cutoff_net()
    # Six phase terminals; the line either merges them pairwise (3 nodes) or
    # is stamped between them (6 nodes).
    @testset "line cutoff decides merge or stamp" begin
        merged = ybus_passive(net)
        @test length(merged.nodes) == 3
        @test merged.index[("a","1")] == merged.index[("b","1")]
        stamped = ybus_passive(net; cutoffs=YbusCutoffs(line_z_ohm=1e-5))
        @test length(stamped.nodes) == 6
        # Stamped series admittance of conductor 1 is 1/R (closed form).
        i, j = stamped.index[("a","1")], stamped.index[("b","1")]
        @test real(stamped.Y[i, j]) ≈ -1e5
        @test real(stamped.Y[i, i]) ≈ 1e5
    end

    @testset "Finding thresholds do not change the matrix" begin
        cfg = load_config()
        cfg["domain_rules"]["z_line_min_ohm"] = 1e-5
        cfg["domain_rules"]["xfmr_z_min_ohm"] = 1e-3
        # The default call ignores the configuration entirely ...
        @test length(ybus_passive(net).nodes) == 3
        # ... and the Finding still follows the configured threshold.
        net_ok = deepcopy(net)
        f_default, f_cfg = Finding[], Finding[]
        domain_rules_check(net_ok, f_default)
        domain_rules_check(net_ok, f_cfg; thresholds=cfg["domain_rules"])
        @test any(f -> f.code == "W.DOM.LINE_LOW_IMPEDANCE", f_default)
        @test !any(f -> f.code == "W.DOM.LINE_LOW_IMPEDANCE", f_cfg)
    end

    @testset "deprecated config= keyword" begin
        cfg = Dict{String,Any}("domain_rules" => Dict{String,Any}("z_line_min_ohm" => 1e-5))
        r = @test_deprecated r"cutoffs=YbusCutoffs" ybus_passive(net; config=cfg)
        @test length(r.nodes) == 6
        @test_throws ArgumentError ybus_passive(net; config=1e-5)
    end
end

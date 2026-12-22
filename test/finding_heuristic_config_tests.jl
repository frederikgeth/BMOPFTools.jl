# Finding heuristics that moved from code into config/default.toml: the
# configured value, not a literal, decides whether the Finding fires. Each case
# sits on one side of the default and is moved across by changing the key.
# Expected sides come from hand arithmetic on the fixture values noted inline.

using Test
using BMOPFTools

const _HEUR_NET = joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json")
_heur_codes(fs) = Set(f.code for f in fs)

@testset "Finding heuristics follow the configuration" begin
    @testset "I.DIV.LOAD_IMBALANCE" begin
        # Load `shop`: p_nom = [5000, 5200, 4800] W, spread 400 W over a mean
        # magnitude of 5000 W = 0.08, below the default 0.20.
        net = parse_bmopf(_HEUR_NET)
        f = Finding[]; diversity_analysis(net, f)
        @test !("I.DIV.LOAD_IMBALANCE" in _heur_codes(f))
        cfg = load_config(); cfg["diversity"]["load_imbalance_frac"] = 0.05
        f = Finding[]; diversity_analysis(net, f; config=cfg)
        @test any(x -> x.code == "I.DIV.LOAD_IMBALANCE" && x.component_id == "shop", f)
    end

    @testset "I.DIV.LOAD_PF_DSS_DEFAULT reads provenance.dss_defaults.pf" begin
        # Every load at power factor 0.9 (q = p·tan(acos 0.9)): mean 0.9, CV 0,
        # four loads. |0.9 − 0.88| = 0.02 exceeds the default window of 0.01.
        net = parse_bmopf(_HEUR_NET)
        for l in values(net["load"])
            l["q_nom"] = [p * tan(acos(0.9)) for p in l["p_nom"]]
        end
        f = Finding[]; diversity_analysis(net, f)
        @test !("I.DIV.LOAD_PF_DSS_DEFAULT" in _heur_codes(f))
        cfg = load_config(); cfg["provenance"]["dss_defaults"]["pf"] = 0.9
        f = Finding[]; diversity_analysis(net, f; config=cfg)
        @test "I.DIV.LOAD_PF_DSS_DEFAULT" in _heur_codes(f)
        cfg = load_config(); cfg["diversity"]["load_pf_default_window"] = 0.03
        f = Finding[]; diversity_analysis(net, f; config=cfg)
        @test "I.DIV.LOAD_PF_DSS_DEFAULT" in _heur_codes(f)
    end

    @testset "W.INT.LOW_IMPEDANCE_LINE" begin
        # Two lines of one linecode, 120 m and 150 m: the relative rule needs
        # three lines by default. With two allowed and a factor of 0.9, the
        # 120 m line (impedance ∝ length) is below 0.9 × median(120, 150) = 121.5.
        net = parse_bmopf(_HEUR_NET)
        f = Finding[]; integrity_check(net, f)
        @test !("W.INT.LOW_IMPEDANCE_LINE" in _heur_codes(f))
        cfg = load_config()
        cfg["integrity"]["low_impedance_min_lines"] = 2
        cfg["integrity"]["low_impedance_rel_median"] = 0.9
        f = Finding[]; integrity_check(net, f; config=cfg)
        hit = only(filter(x -> x.code == "W.INT.LOW_IMPEDANCE_LINE", f))
        @test hit.detail["lines"] == ["f1"]
    end

    @testset "W.LOAD.VNOM_MISMATCH" begin
        # h1 on a 230.9 V-per-conductor LV bus (400 V line-to-line) with
        # v_nom = 200 V: ratio ≈ 0.87, inside the default [0.8, 1.25], outside
        # [0.9, 1.25]. The check applies to voltage-dependent loads only.
        net = parse_bmopf(_HEUR_NET)
        merge!(net["load"]["h1"], Dict{String,Any}("model" => "exponential",
            "v_nom" => [200.0], "gamma_p" => [1.0], "gamma_q" => [1.0]))
        f = Finding[]; domain_rules_check(net, f)
        @test !any(x -> x.code == "W.LOAD.VNOM_MISMATCH" && x.component_id == "h1", f)
        th = load_config()["domain_rules"]; th["load_vnom_ratio_min"] = 0.9
        f = Finding[]; domain_rules_check(net, f; thresholds=th)
        @test any(x -> x.code == "W.LOAD.VNOM_MISMATCH" && x.component_id == "h1", f)
    end

    @testset "analyze threads the configuration" begin
        net = parse_bmopf(_HEUR_NET)
        cfg = load_config(); cfg["diversity"]["load_imbalance_frac"] = 0.05
        report = analyze(net; config=cfg)
        @test "I.DIV.LOAD_IMBALANCE" in _heur_codes(report.findings)
        @test report.results[:config]["overrides"] == Dict{String,Any}("diversity.load_imbalance_frac" => 0.05)
    end

    @testset "profile_solution checks its configuration" begin
        net = parse_bmopf(_HEUR_NET)
        cfg = load_config(); cfg["solution"]["loss_fraction_mx"] = 0.1
        @test_throws ArgumentError profile_solution(net, Dict{String,Any}(); config=cfg)
    end

    @testset "out-of-range values are rejected or fall back" begin
        net = parse_bmopf(_HEUR_NET)
        # Kind-valid but out of range: an explicit error naming the key, not a
        # crash deep in the pass (median of nothing) or a silently empty check.
        c = load_config(); c["integrity"]["low_impedance_min_lines"] = 0
        no_lines = deepcopy(net); delete!(no_lines, "line")
        err = try integrity_check(no_lines, Finding[]; config=c); nothing catch e; e end
        @test err isa ArgumentError && occursin("integrity.low_impedance_min_lines", err.msg)
        c = load_config(); c["diversity"]["min_components"] = 0
        @test_throws ArgumentError diversity_analysis(net, Finding[]; config=c)
        c = load_config(); c["solution"]["init_ratio_max"] = 0.0
        @test_throws ArgumentError profile_solution(net, Dict{String,Any}(); config=c)
        th = load_config()["domain_rules"]; th["load_vnom_ratio_min"] = 2.0
        @test_throws ArgumentError domain_rules_check(net, Finding[]; thresholds=th)
        # OpenDSS fingerprints keep their documented contract: a malformed value
        # falls back to the packaged one.
        c = load_config()
        c["provenance"]["dss_defaults"]["line_z1_ohm_per_kft"] = [0.058]
        c["provenance"]["dss_defaults"]["source_mvasc3"] = -1.0
        f_bad, f_def = Finding[], Finding[]
        r_bad = provenance_analysis(net, f_bad; config=c)
        r_def = provenance_analysis(net, f_def)
        @test r_bad["opendss_defaults"] == r_def["opendss_defaults"]
        @test _heur_codes(f_bad) == _heur_codes(f_def)
    end

    @testset "partial sections fall back to the packaged defaults" begin
        sec = BMOPFTools._config_section(Dict("diversity" => Dict("load_cv_min" => 0.5)), "diversity")
        @test sec["load_cv_min"] == 0.5
        @test sec["line_symmetric_share"] == load_config()["diversity"]["line_symmetric_share"]
        @test BMOPFTools._config_section(Dict{String,Any}(), "solution") == load_config()["solution"]
    end
end

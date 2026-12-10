# Threshold configuration: the packaged defaults act as the schema for user
# files and in-memory configs, retired keys warn, and `analyze` records the
# configuration it used.

using Test
using BMOPFTools
import JSON3
import SHA

const _CONFIG_TEST_NET = joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json")

function _write_config(text::AbstractString)
    path = tempname() * ".toml"
    write(path, text)
    path
end

# The error text lists one problem per line; match on the dotted key path.
function _config_error(f)
    try
        f()
    catch err
        err isa ArgumentError && return err.msg
        rethrow()
    end
    error("expected an ArgumentError")
end

@testset "Config — schema check" begin
    @testset "packaged defaults satisfy their own schema" begin
        problems, retired = BMOPFTools._config_problems(load_config())
        @test isempty(problems)
        @test isempty(retired)
    end

    @testset "accepted user files" begin
        # Integer written for a float default: accepted and stored as a float.
        cfg = load_config(_write_config("[operational.feeder_length.LV]\nreach_long_m = 600\n"))
        @test cfg["operational"]["feeder_length"]["LV"]["reach_long_m"] === 600.0
        @test cfg["operational"]["feeder_length"]["MV"]["reach_long_m"] ==
              load_config()["operational"]["feeder_length"]["MV"]["reach_long_m"]

        # Optional multi-boundary policy under a band takes the band's keys.
        cfg = load_config(_write_config("""
            [operational.feeder_length.MV.multi_boundary]
            reach_long_m = 40000.0
            """))
        @test cfg["operational"]["feeder_length"]["MV"]["multi_boundary"]["reach_long_m"] == 40000.0

        # Smart-IBR regions are user-named: a new region passes through.
        cfg = load_config(_write_config("""
            [augment.smart_ibr.regions.Utility_X.volt_var]
            breakpoints = [207.0, 220.0, 240.0, 258.0]
            """))
        @test haskey(cfg["augment"]["smart_ibr"]["regions"], "Utility_X")
        @test haskey(cfg["augment"]["smart_ibr"]["regions"], "Aus_A")

        # An integer-valued float where the default is an integer is stored as
        # an integer (JSON Schema's "integer" accepts it too).
        cfg = load_config(_write_config("[report]\nrollup_threshold = 25.0\n"))
        @test cfg["report"]["rollup_threshold"] === 25

        # Integer volts in a float array are stored as floats.
        cfg = load_config(_write_config("[augment.voltage_snap]\nlevels = [230, 6350.85]\n"))
        @test cfg["augment"]["voltage_snap"]["levels"] == [230.0, 6350.85]
        @test all(x -> x isa Float64, cfg["augment"]["voltage_snap"]["levels"])
    end

    @testset "rejected user files" begin
        # Unknown nested key, with a suggestion for the near miss.
        msg = _config_error(() -> load_config(_write_config("[domain_rules]\npf_mn = 0.85\n")))
        @test occursin("unknown key `domain_rules.pf_mn`", msg)
        @test occursin("did you mean `pf_min`", msg)

        # Unknown section.
        msg = _config_error(() -> load_config(_write_config("[domian_rules]\npf_min = 0.85\n")))
        @test occursin("unknown key `domian_rules`", msg)

        # Wrong kinds: string for float, float for integer, bool for float,
        # table for scalar, string inside a numeric array. All are listed at once.
        msg = _config_error(() -> load_config(_write_config("""
            [domain_rules]
            pf_min = "0.85"
            xfmr_ratio_max = true
            [report]
            rollup_threshold = 2.5
            [thermal.tolerance]
            value = 0.1
            [augment.voltage_snap]
            levels = [230.0, "400"]
            """)))
        @test occursin("`domain_rules.pf_min` must be a float, got a string", msg)
        @test occursin("`domain_rules.xfmr_ratio_max` must be a float, got a bool", msg)
        @test occursin("`report.rollup_threshold` must be an integer, got a float", msg)
        @test occursin("`thermal.tolerance` must be a float, got a table", msg)
        @test occursin("`augment.voltage_snap.levels[2]` must be a float, got a string", msg)

        # A multi-boundary policy takes only the band's keys, and only under a band.
        msg = _config_error(() -> load_config(_write_config("""
            [operational.feeder_length.MV.multi_boundary]
            reach_lenght_m = 1.0
            """)))
        @test occursin("unknown key `operational.feeder_length.MV.multi_boundary.reach_lenght_m`", msg)
        msg = _config_error(() -> load_config(_write_config("[thermal.multi_boundary]\nreach_long_m = 1.0\n")))
        @test occursin("unknown key `thermal.multi_boundary`", msg)
    end

    @testset "in-memory configs are checked by the entry points" begin
        net = parse_bmopf(_CONFIG_TEST_NET)
        cfg = load_config()
        cfg["domain_rules"]["pf_mn"] = 0.85
        msg = _config_error(() -> analyze(net; config=cfg))
        @test occursin("unknown key `domain_rules.pf_mn`", msg)
        @test_throws ArgumentError augment_case(net; config=cfg)

        cfg = load_config()
        cfg["spatial"]["enabled"] = "no"
        @test_throws ArgumentError analyze(net; config=cfg)
    end

    @testset "retired keys warn and are dropped" begin
        # A full copy of an older default file still loads.
        legacy = read(BMOPFTools._DEFAULT_CONFIG_PATH, String) * """

            [provenance.grounding]
            earth_solid_ohm = 1.0
            earth_isolated_ohm = 200.0
            """
        legacy = replace(legacy, "normamps = 400.0" => "normamps = 400.0\nemergamps = 600.0"; count=1)
        path = _write_config(legacy)
        cfg = @test_logs (:warn, r"provenance\.dss_defaults\.emergamps.*no longer has an effect") (:warn, r"earth_isolated_ohm") (:warn, r"earth_solid_ohm") load_config(path)
        @test !haskey(cfg["provenance"], "grounding")
        @test !haskey(cfg["provenance"]["dss_defaults"], "emergamps")
        @test cfg == load_config()
    end
end

@testset "Config — section accessor" begin
    # A section is a copy at every depth: editing it leaves the defaults alone.
    before = deepcopy(BMOPFTools._PACKAGED_DEFAULTS)
    sec = BMOPFTools._config_section(Dict{String,Any}(), "operational")
    sec["feeder_length"]["LV"]["reach_long_m"] = 1.0
    @test BMOPFTools._PACKAGED_DEFAULTS == before
end

@testset "Config — recorded in the report" begin
    net = parse_bmopf(_CONFIG_TEST_NET)

    @testset "canonical text and hash" begin
        # Keys sorted at every level, independent of insertion order.
        a = Dict{String,Any}("b" => 1, "a" => Dict{String,Any}("y" => [1.5, "x"], "x" => true))
        @test sprint(BMOPFTools._config_canonical, a) == """{"a":{"x":true,"y":[1.5,"x"]},"b":1}"""
        @test BMOPFTools._config_sha256(a) ==
              bytes2hex(SHA.sha256("""{"a":{"x":true,"y":[1.5,"x"]},"b":1}"""))
    end

    @testset "defaults" begin
        rec = analyze(net).results[:config]
        @test isempty(rec["overrides"])
        @test rec["sha256"] == rec["defaults_sha256"]
    end

    @testset "overrides" begin
        # An integer spelling of a default float value is not an override.
        path = _write_config("""
            [domain_rules]
            pf_min = 0.85
            xfmr_ratio_max = 1000
            """)
        rec = analyze(net; config=load_config(path)).results[:config]
        @test rec["overrides"] == Dict{String,Any}("domain_rules.pf_min" => 0.85)
        @test rec["sha256"] != rec["defaults_sha256"]

        # Same setting typed as 1 or 1.0 in code: same overrides, same hash.
        c_int, c_float = load_config(), load_config()
        c_int["domain_rules"]["pf_min"] = 1
        c_float["domain_rules"]["pf_min"] = 1.0
        r_int = BMOPFTools._config_record(c_int)
        @test r_int["sha256"] == BMOPFTools._config_record(c_float)["sha256"]
        @test r_int["overrides"] == Dict{String,Any}("domain_rules.pf_min" => 1)

        # Same settings, different file layout: same hash.
        path2 = _write_config("[domain_rules]\npf_min = 0.85\n")
        @test analyze(net; config=load_config(path2)).results[:config]["sha256"] == rec["sha256"]
    end

    @testset "non-finite values" begin
        # TOML allows inf and nan; JSON cannot hold them, so the record
        # carries them as strings and the report still serializes.
        path = _write_config("[operational.feeder_length.LV]\nreach_long_m = inf\n")
        rec = analyze(net; config=load_config(path)).results[:config]
        @test rec["overrides"] == Dict{String,Any}("operational.feeder_length.LV.reach_long_m" => "Inf")
        @test JSON3.read(JSON3.write(rec), Dict{String,Any})["sha256"] == rec["sha256"]
        @test sprint(BMOPFTools._config_canonical, Dict("x" => [NaN, -Inf])) == """{"x":["NaN","-Inf"]}"""
    end

    @testset "serialization through the execution interface" begin
        resp = execute_analysis(net; spatial_enabled=false)
        rec = JSON3.read(JSON3.write(resp), Dict{String,Any})["result"]["results"]["config"]
        @test rec["overrides"] == Dict{String,Any}("spatial.enabled" => false)
        @test length(rec["sha256"]) == 64
        @test rec["defaults_sha256"] == BMOPFTools._CONFIG_DEFAULTS_SHA256
    end
end

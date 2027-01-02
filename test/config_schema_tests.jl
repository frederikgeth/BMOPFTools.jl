# The generated JSON Schema (schemas/config.schema.json) and the runtime check
# of load_config must accept and reject the same configurations, and the
# reference metadata must name the same open tables and retired keys as the code.

using Test
using BMOPFTools
import JSON3
import JSONSchema
import TOML

const _CONFIG_SCHEMA_PATH = joinpath(pkgdir(BMOPFTools), "schemas", "config.schema.json")
const _CONFIG_REFERENCE_PATH = joinpath(pkgdir(BMOPFTools), "config", "reference.toml")

_as_json(d) = JSON3.read(JSON3.write(d))
_schema_ok(schema, d) = JSONSchema.validate(schema, _as_json(d)) === nothing

@testset "Config — JSON Schema agrees with load_config" begin
    schema = JSONSchema.Schema(read(_CONFIG_SCHEMA_PATH, String))
    reference = TOML.parsefile(_CONFIG_REFERENCE_PATH)

    @test Set(reference["open_tables"]) == Set(BMOPFTools._CONFIG_OPEN_TABLES)
    @test Set(reference["retired"]) == Set(keys(BMOPFTools._CONFIG_RETIRED_KEYS))
    # Empty defaults that hold strings are declared in both places.
    @test Set(k for (k, e) in reference if e isa AbstractDict && get(e, "items", nothing) == "string") ==
          Set(BMOPFTools._CONFIG_STRING_ARRAYS)

    @test _schema_ok(schema, load_config())

    samples = [
        ("partial file", Dict("domain_rules" => Dict("pf_min" => 0.85)), true),
        ("integer for float", Dict("domain_rules" => Dict("xfmr_ratio_max" => 1000)), true),
        ("integer-valued float for integer", Dict("report" => Dict("rollup_threshold" => 25.0)), true),
        ("multi_boundary", Dict("operational" => Dict("feeder_length" => Dict(
            "MV" => Dict("multi_boundary" => Dict("reach_long_m" => 4e4))))), true),
        ("new region", Dict("augment" => Dict("smart_ibr" => Dict("regions" => Dict(
            "Utility_X" => Dict("volt_var" => Dict("breakpoints" => [1.0, 2.0])))))), true),
        ("retired keys", Dict("provenance" => Dict(
            "grounding" => Dict("earth_solid_ohm" => 1.0),
            "dss_defaults" => Dict("emergamps" => 600.0))), true),
        ("strings in an empty string-array default", Dict("provenance" => Dict(
            "transformer_reference" => Dict("series" => ["EU-548-T1"]))), true),
        ("numbers in an empty string-array default", Dict("provenance" => Dict(
            "transformer_reference" => Dict("series" => [1.0]))), false),
        ("strings in an empty number-array default", Dict("augment" => Dict(
            "voltage_snap" => Dict("levels" => ["230"]))), false),
        ("unknown key", Dict("domain_rules" => Dict("pf_mn" => 0.85)), false),
        ("unknown section", Dict("domian_rules" => Dict("pf_min" => 0.85)), false),
        ("string for float", Dict("domain_rules" => Dict("pf_min" => "0.85")), false),
        ("bool for float", Dict("domain_rules" => Dict("pf_min" => true)), false),
        ("float for integer", Dict("report" => Dict("rollup_threshold" => 2.5)), false),
        ("table for scalar", Dict("thermal" => Dict("tolerance" => Dict("v" => 0.1))), false),
        ("string in numeric array", Dict("augment" => Dict("voltage_snap" => Dict(
            "levels" => [230.0, "400"]))), false),
        ("unknown multi_boundary key", Dict("operational" => Dict("feeder_length" => Dict(
            "MV" => Dict("multi_boundary" => Dict("reach_lenght_m" => 1.0))))), false),
    ]
    # The shared region and that of the load-placement check have a form as well as a kind.
    for (region, ok) in (("", true), ("GB", true), ("gb", true), (" uk ", true), ("GB-NGED", true),
                         ("Britain", false), ("G", false), ("GB-", false), ("GBR", false))
        for cfg in (Dict("provenance" => Dict("region" => region)),
                    Dict("provenance" => Dict("load_placement" => Dict("region" => region))))
            accepted = try BMOPFTools._check_config(cfg); true catch e; e isa ArgumentError ? false : rethrow() end
            @test accepted == _schema_ok(schema, cfg) == ok
        end
    end
    for (name, cfg, ok) in samples
        problems, _ = BMOPFTools._config_problems(cfg)
        @testset "$name" begin
            @test isempty(problems) == ok
            @test _schema_ok(schema, cfg) == ok
        end
    end
end

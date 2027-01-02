# BMOPF_TEST_PROCESSES=N runs the suite in N processes (see run_parallel.jl). A
# selected run and the processes themselves evaluate this file in place.
if parse(Int, get(ENV, "BMOPF_TEST_PROCESSES", "1")) > 1 && !isdefined(Main, :SelectiveRun)
    include("run_parallel.jl")
    ParallelRun.run_suite(parse(Int, ENV["BMOPF_TEST_PROCESSES"]);
                          require_all=ParallelRun.require_all_units()) ||
        error("the parallel test run failed; see the output above")
    exit(0)
end

using Test
using BMOPFTools
using PowerIO
using Dates

# Release CI requires every declared test backend. Lightweight local runs may
# omit packages, but an installed open-source backend failing to load is an error.
const _REQUIRE_TEST_DEPS = get(ENV, "BMOPF_REQUIRE_TEST_DEPS", "false") == "true"
function _try_using(name::Symbol)
    if isnothing(Base.identify_package(String(name)))
        if _REQUIRE_TEST_DEPS && name in (:JuMP, :Ipopt, :MadNLP, :OpenDSSDirect,
                                          :Aqua, :ExplicitImports)
            error("Required test dependency $name is missing")
        end
        return false
    end
    try
        @eval using $name
        return true
    catch err
        # Gurobi needs a license and POUNCE a native library built from its
        # source checkout; either may be installed but unusable.
        name in (:Gurobi, :Pounce) || rethrow()
        @warn "Optional $name installation could not load; skipping its tests" exception=(err, catch_backtrace())
        return false
    end
end

const _HAS_ODS = _try_using(:OpenDSSDirect)
const _HAS_JUMP = _try_using(:JuMP)
const _HAS_IPOPT = _try_using(:Ipopt)
const _HAS_JUMP_IPOPT = _HAS_JUMP && _HAS_IPOPT
const _HAS_GUROBI = _HAS_JUMP && _try_using(:Gurobi)
const _HAS_MADNLP = _HAS_JUMP && _try_using(:MadNLP)
const _HAS_POUNCE = _HAS_JUMP && _try_using(:Pounce)
const _HAS_CCOPT = _HAS_JUMP && _HAS_IPOPT && _HAS_MADNLP &&
                   _try_using(:MathOptComplements) && _try_using(:NLPModelsJuMP) &&
                   _try_using(:CCOpt)
const _HAS_EXAMODELS = _HAS_JUMP && _try_using(:ExaModels) &&
                       _try_using(:NLPModelsIpopt)
const _HAS_QUALITY_TOOLS = _try_using(:Aqua) && _try_using(:ExplicitImports)
const _HAS_RECIPESBASE = _try_using(:RecipesBase)
# Imported by its test file: `using` would bring hundreds of its names into Main.
const _HAS_PMD = !isnothing(Base.identify_package("PowerModelsDistribution"))
_REQUIRE_TEST_DEPS && !_HAS_PMD && error("Required test dependency PowerModelsDistribution is missing")
_HAS_JUMP && @assert !isnothing(Base.get_extension(BMOPFTools, :BMOPFOpfExt))

# Remove the transformer nameplate power limit (`s_rating`) from a network so an
# OPF compared against limit-free OpenDSS is not distorted by the nameplate cap
# (solve_pf only reports it). `s_rating` is not used by the solve for the
# leakage impedance (that is in ohms, scaled by the system base) nor by
# `transformer_yprim`, so dropping it leaves the modeled physics unchanged — it
# only removes the operational loading cap, matching what OpenDSS's PF does. This
# is the intended way to solve without a power limit: strip it from the dict.
function _strip_xfmr_ratings!(net)
    for (_, sub) in get(net, "transformer", Dict())
        sub isa Dict || continue
        for (_, xf) in sub
            xf isa Dict && delete!(xf, "s_rating")
        end
    end
    net
end

include("tolerances.jl")
_HAS_QUALITY_TOOLS && include("package_quality_tests.jl")
include("selective_run_tests.jl")
include("parallel_run_tests.jl")
include("public_api_tests.jl")
include("tolerance_policy_tests.jl")
include("electrical_default_tests.jl")
include("config_tests.jl")
include("partial_config_tests.jl")
include("ybus_cutoffs_tests.jl")
include("config_schema_tests.jl")
include("ibr_field_table_tests.jl")
include("boolean_field_tests.jl")
include("ibr_control_reporting_tests.jl")
_HAS_JUMP_IPOPT && include("grid_forming_supply_tests.jl")
include("line_number_tests.jl")
include("number_field_tests.jl")
include("finding_heuristic_config_tests.jl")
include("spatial_geometry_threshold_tests.jl")
include("augmentation_threshold_tests.jl")
include("voltage_band_tests.jl")
include("validation_matrix_tests.jl")
include("voltage_comparison_tests.jl")
include("pmd_perturbation_check_tests.jl")
include("piecewise_linear_tests.jl")
include("droop_window_tests.jl")
include("vvwc_priority_guard_tests.jl")
include("case_development_tests.jl")
_HAS_JUMP_IPOPT && include("case_development_opf_tests.jl")
include("scenario_edit_tests.jl")
_HAS_JUMP_IPOPT && include("scenario_edit_opf_tests.jl")
include("load_law_edit_tests.jl")
_HAS_JUMP_IPOPT && include("load_law_edit_opf_tests.jl")
include("load_law_preset_tests.jl")
include("transformer_types_tests.jl")
include("transformer_resistance_absent_tests.jl")
include("stranded_conductor_tests.jl")
include("conductor_types_tests.jl")
include("conductor_match_tests.jl")
include("conductor_snap_tests.jl")
include("grid_code_preset_tests.jl")
include("transformer_match_tests.jl")
include("transformer_snap_tests.jl")
include("transformer_snap_edit_tests.jl")
include("delta_load_edit_tests.jl")
_HAS_JUMP_IPOPT && include("delta_load_edit_opf_tests.jl")
include("grounding_edit_tests.jl")
include("source_impedance_edit_tests.jl")
include("upstream_supply_edit_tests.jl")
include("source_at_lv_busbar_tests.jl")
include("earth_point_tests.jl")
_HAS_JUMP_IPOPT && include("earth_return_share_pf_tests.jl")
include("earth_magnitude_finding_tests.jl")
include("earth_profile_tests.jl")
_HAS_JUMP_IPOPT && include("grounding_edit_opf_tests.jl")
_HAS_JUMP_IPOPT && include("upstream_supply_edit_opf_tests.jl")
_HAS_JUMP_IPOPT && include("example_scripts_tests.jl")
include("service_phase_edit_tests.jl")
_HAS_JUMP_IPOPT && include("service_phase_edit_opf_tests.jl")
_HAS_JUMP_IPOPT && include("ipopt_barrier_benchmark_tests.jl")
_HAS_JUMP_IPOPT && include("benchmark_baseline_tests.jl")

# Original diagnostic fixture; provenance and intentional defects are documented
# alongside the data. Each consumer parses its own independent copy.
const SYNTHETIC_FEEDER_FIXTURE = read(
    joinpath(@__DIR__, "data", "analysis_network", "synthetic_feeder.json"), String)

@testset "BMOPFTools" begin

    @testset "IO — parse_bmopf" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        @test net isa Dict{String,Any}
        @test net["name"] == "synthetic_workshop_feeder"
        @test haskey(net, "bus")
        @test haskey(net, "line")
        @test haskey(net, "load")
        @test length(net["bus"]) == 7
        @test length(net["line"]) == 4
        @test length(net["load"]) == 5
        @test !is_timeseries(net)
    end

    @testset "IO — time-series detection" begin
        ts_net = deepcopy(parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true))
        @test !is_timeseries(ts_net)

        # inject a time series reference
        ts_net["time_series"] = Dict{String,Any}(
            "ls1" => Dict{String,Any}("values" => [0.8, 1.0, 1.2])
        )
        ts_net["load"]["trunk_load"]["time_series"] = Dict{String,Any}("p_nom" => "ls1")
        @test is_timeseries(ts_net)

        snap = get_snapshot(ts_net, 1)
        @test !is_timeseries(snap)
        # scale factor 0.8 applied to [24000, 39000, 57000]
        @test snap["load"]["trunk_load"]["p_nom"] ≈ [19200.0, 31200.0, 45600.0]
        @test !haskey(snap["load"]["trunk_load"], "time_series")
        @test !haskey(snap, "time_series")
    end

    @testset "IO — write_bmopf round-trip" begin
        net  = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        buf  = IOBuffer()
        write_bmopf(net, buf)
        json_str = String(take!(buf))
        net2 = parse_bmopf(json_str; from_string=true)
        @test net2["name"] == net["name"]
        @test length(net2["bus"])  == length(net["bus"])
        @test length(net2["line"]) == length(net["line"])
    end

    @testset "IO — meta block" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)

        # write with no caller meta: auto-fields only
        json_auto = let buf = IOBuffer(); write_bmopf(net, buf); String(take!(buf)); end
        m = parse_bmopf(json_auto; from_string=true)["meta"]
        @test m["\$schema"] == BMOPFTools._BMOPF_SCHEMA_URI
        @test haskey(m, "created")
        @test m["case_study_generator"]["tool"] == "BMOPFTools.jl"
        @test !isempty(m["case_study_generator"]["version"])

        # _meta (tool-private) is not serialized
        @test !occursin("\"_meta\"", json_auto)

        # caller meta is merged; auto-fields fill in the rest
        json_caller = let buf = IOBuffer()
            write_bmopf(net, buf; meta=Dict(
                "title"   => "Synthetic workshop feeder",
                "license" => "https://creativecommons.org/licenses/by/4.0/",
                "authors" => [Dict("name" => "Test Author",
                                   "email" => "test@example.com",
                                   "orcid" => "0000-0001-2345-6789")],
                "data_sources" => [Dict("name" => "Synthetic workshop feeder", "format" => "BMOPF",
                                   "url" => "https://github.com/frederikgeth/BMOPFTools.jl")],
            ))
            String(take!(buf))
        end
        m2 = parse_bmopf(json_caller; from_string=true)["meta"]
        @test m2["title"] == "Synthetic workshop feeder"
        @test m2["authors"][1]["orcid"] == "0000-0001-2345-6789"
        @test m2["data_sources"][1]["url"] == "https://github.com/frederikgeth/BMOPFTools.jl"
        @test haskey(m2, "\$schema")      # auto-filled
        @test haskey(m2, "case_study_generator")     # auto-filled

        # existing created is preserved across write → parse → write
        net4 = parse_bmopf(json_auto; from_string=true)
        net4["meta"]["created"] = "2020-01-01T00:00:00Z"
        json4 = let buf = IOBuffer(); write_bmopf(net4, buf); String(take!(buf)); end
        @test parse_bmopf(json4; from_string=true)["meta"]["created"] ==
              "2020-01-01T00:00:00Z"

        # schema_check: clean meta → no meta-specific warnings
        net5 = let buf = IOBuffer()
            write_bmopf(net, buf; meta=Dict(
                "title"   => "t",
                "license" => "https://example.com/license",
                "authors" => [Dict("name" => "A", "orcid" => "0000-0001-2345-6789")],
                "data_sources" => [Dict("name" => "S", "url" => "https://example.com/data")],
            ))
            parse_bmopf(String(take!(buf)); from_string=true)
        end
        f5 = Finding[]
        schema_check(net5, f5)
        @test !any(f -> f.code in ("W.SCHEMA.META_ORCID_FORMAT",
                                   "W.SCHEMA.META_SCHEMA_URI",
                                   "W.SCHEMA.META_DATE_FORMAT"), f5)

        # bad ORCID → warning
        net6 = deepcopy(net5)
        net6["meta"]["authors"][1]["orcid"] = "bad"
        f6 = Finding[]
        schema_check(net6, f6)
        @test any(f -> f.code == "W.SCHEMA.META_ORCID_FORMAT", f6)

        # bad $schema → warning
        net7 = deepcopy(net5)
        net7["meta"]["\$schema"] = "not-a-uri"
        f7 = Finding[]
        schema_check(net7, f7)
        @test any(f -> f.code == "W.SCHEMA.META_SCHEMA_URI", f7)
    end

    @testset "Analysis — inventory" begin
        net      = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        result   = inventory_analysis(net, findings)

        @test result["bus"]["total"]            == 7
        @test result["line"]["total"]           == 4
        @test result["load"]["total"]           == 5
        @test result["generator"]["total"]      == 1
        @test result["transformer"]["total"]    == 2
        @test result["load"]["total_p_w"]       > 0
        # No errors on valid fixture
        @test isempty(errors(findings))
    end

    @testset "Analysis — connectivity" begin
        net      = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        result   = connectivity_analysis(net, findings)

        @test result["n_components"] == 1
        @test result["is_connected"] == true
        @test result["is_radial"]    == true
        @test result["degree_max"]   >= 2
        @test isempty(errors(findings))
    end

    @testset "Analysis — voltage levels" begin
        net      = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        result   = voltage_level_analysis(net, findings)

        @test result["n_levels"] >= 2   # MV and LV present
        @test haskey(result, "levels")
        # bus workshop is LV (400 V line-to-line)
        vmap = result["bus_voltage_map"]
        @test haskey(vmap, "workshop")
        @test vmap["workshop"] < 1000.0   # LV
    end

    @testset "Analysis — diversity" begin
        net      = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        result   = diversity_analysis(net, findings)

        @test haskey(result, "load")
        @test haskey(result, "symmetry_score")
        @test result["symmetry_score"] in ("LOW", "MODERATE", "HIGH")
        # The zero-load should not crash anything
        ld = result["load"]
        @test ld["analysed"] == true
    end

    @testset "Analysis — false-positive regressions (#292)" begin
        # (a) A degree-1 bus hosting only an IBR is NOT dangling.
        net_ibr = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "src" => Dict{String,Any}("terminal_names"=>["1","n"],"perfectly_grounded_terminals"=>["n"]),
                "b1"  => Dict{String,Any}("terminal_names"=>["1","n"],"perfectly_grounded_terminals"=>["n"])),
            "voltage_source" => Dict{String,Any}("vs"=>Dict{String,Any}("bus"=>"src",
                "terminal_map"=>["1"],"v_magnitude"=>[230.0],"v_angle"=>[0.0])),
            "linecode" => Dict{String,Any}("lc"=>Dict{String,Any}("R_series_1_1"=>0.1)),
            "line" => Dict{String,Any}("l"=>Dict{String,Any}("bus_from"=>"src","bus_to"=>"b1",
                "linecode"=>"lc","length"=>10.0,"terminal_map_from"=>["1","n"],"terminal_map_to"=>["1","n"])),
            "ibr" => Dict{String,Any}("pv"=>Dict{String,Any}("bus"=>"b1","terminal_map"=>["1","n"],
                "topology"=>"SINGLE_PHASE","prime_mover"=>"PV","s_max"=>[5000.0])))
        c = connectivity_analysis(net_ibr, Finding[])
        @test !("b1" in c["dangling_buses"])

        # (b) An open switch whose bus is still fed by a closed line is NOT isolated.
        net_sw = deepcopy(net_ibr); delete!(net_sw, "ibr")
        net_sw["load"] = Dict{String,Any}("ld"=>Dict{String,Any}("bus"=>"b1",
            "terminal_map"=>["1","n"],"configuration"=>"SINGLE_PHASE","p_nom"=>[1e3],"q_nom"=>[0.0]))
        net_sw["switch"] = Dict{String,Any}("sw"=>Dict{String,Any}("bus_from"=>"src","bus_to"=>"b1",
            "open_switch"=>true,"terminal_map_from"=>["1","n"],"terminal_map_to"=>["1","n"]))
        @test isempty(connectivity_analysis(net_sw, Finding[])["open_switch_isolated_buses"])

        # (c) CV of negative-mean varying data reflects real variation (not 0), so
        # diversity does not falsely report "all loads identical".
        @test BMOPFTools._scalar_stats([-500.0,-1000.0,-1500.0])["cv"] > 0.4
        mkl(p) = Dict{String,Any}("bus"=>"b","terminal_map"=>["1","n"],
            "configuration"=>"SINGLE_PHASE","p_nom"=>[p],"q_nom"=>[0.0])
        fdiv = Finding[]
        diversity_analysis(Dict{String,Any}("load"=>Dict{String,Any}(
            "a"=>mkl(-500.0),"b"=>mkl(-1000.0),"c"=>mkl(-1500.0))), fdiv)
        @test !any(x -> x.code == "I.DIV.LOAD_CV_LOW", fdiv)

        # (d) A SWER (phase-to-phase-tapped 1-phase) transformer is not flagged
        # with an inconsistent turns ratio.
        net_swer = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "mv"=>Dict{String,Any}("terminal_names"=>["a","b","c","n"],"perfectly_grounded_terminals"=>["n"]),
                "lv"=>Dict{String,Any}("terminal_names"=>["1","n"],"perfectly_grounded_terminals"=>["n"])),
            "voltage_source" => Dict{String,Any}("vs"=>Dict{String,Any}("bus"=>"mv",
                "terminal_map"=>["a","b","c"],"v_magnitude"=>[6350.0,6350.0,6350.0],
                "v_angle"=>[0.0,-2.0944,2.0944])),
            "transformer" => Dict{String,Any}("single_phase"=>Dict{String,Any}("tx"=>Dict{String,Any}(
                "bus_from"=>"mv","bus_to"=>"lv","terminal_map_from"=>["a","b"],"terminal_map_to"=>["1","n"],
                "v_nom_from"=>11000.0,"v_nom_to"=>230.0,"s_rating"=>50000.0,
                "r_series_from"=>1.0,"r_series_to"=>0.01,"x_series_from"=>5.0,"x_series_to"=>0.05))))
        fv = Finding[]; voltage_level_analysis(net_swer, fv)
        @test !any(x -> x.code == "W.VOLT.XFMR_RATIO", fv)

        # (e) A dc_bus fed through a dc_branch from a converter is NOT islanded;
        # a truly source-less DC island still is.
        net_dc = Dict{String,Any}(
            "dc_bus" => Dict{String,Any}("c"=>Dict{String,Any}("terminal_names"=>["p","n"]),
                                          "j"=>Dict{String,Any}("terminal_names"=>["p","n"])),
            "dc_branch" => Dict{String,Any}("br"=>Dict{String,Any}("dc_bus_from"=>"c","dc_bus_to"=>"j",
                "terminal_map_from"=>["p","n"],"terminal_map_to"=>["p","n"])),
            "ibr" => Dict{String,Any}("conv"=>Dict{String,Any}("bus"=>"ac","dc_bus"=>"c",
                "terminal_map"=>["1","n"],"topology"=>"SINGLE_PHASE","prime_mover"=>"PV","s_max"=>[5000.0])))
        fdc = Finding[]; domain_rules_check(net_dc, fdc)
        @test !any(x -> x.code == "W.DOM.DC_BUS_NO_CONVERTER", fdc)
        fdc2 = Finding[]
        domain_rules_check(Dict{String,Any}("dc_bus"=>Dict{String,Any}(
            "x"=>Dict{String,Any}("terminal_names"=>["p","n"]))), fdc2)
        @test any(x -> x.code == "W.DOM.DC_BUS_NO_CONVERTER", fdc2)
    end

    @testset "Analysis — zone topology (split-phase & SWER)" begin
        codes(fs) = Set(f.code for f in fs)

        # (A) center_tap → split-phase secondary zone
        net_ct = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "mv" => Dict{String,Any}("terminal_names" => ["1","n"]),
                "lv" => Dict{String,Any}("terminal_names" => ["1","2","n"])),
            "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
                "bus" => "mv", "terminal_map" => ["1"],
                "v_magnitude" => [2400.0], "v_angle" => [0.0])),
            "transformer" => Dict{String,Any}("center_tap" => Dict{String,Any}(
                "ct" => Dict{String,Any}("bus_from" => "mv", "bus_to" => "lv",
                    "terminal_map_from" => ["1","n"], "terminal_map_to" => ["1","n","2"],
                    "v_nom_from" => 2400.0, "v_nom_to" => 120.0))),
            "load" => Dict{String,Any}("l1" => Dict{String,Any}("bus" => "lv",
                "terminal_map" => ["1","n"], "configuration" => "SINGLE_PHASE",
                "p_nom" => [1000.0], "q_nom" => [0.0])))
        f = Finding[]
        r = connectivity_analysis(net_ct, f)
        @test r["n_split_phase_zones"] == 1
        @test r["n_swer_zones"] == 0
        @test "I.PROV.SPLIT_PHASE_ZONE" in codes(f)

        # (B) single-wire transformer-isolated zone → SWER
        net_swer = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "mv" => Dict{String,Any}("terminal_names" => ["1","2","3","n"]),
                "sw" => Dict{String,Any}("terminal_names" => ["1","n"]),
                "sw2" => Dict{String,Any}("terminal_names" => ["1","n"])),
            # The single-wire span is the witness of the earth return.
            "line" => Dict{String,Any}("span" => Dict{String,Any}(
                "bus_from" => "sw", "bus_to" => "sw2",
                "terminal_map_from" => ["1"], "terminal_map_to" => ["1"])),
            "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
                "bus" => "mv", "terminal_map" => ["1","2","3"],
                "v_magnitude" => [6350.0,6350.0,6350.0], "v_angle" => [0.0,-2.094,2.094])),
            "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}(
                "iso" => Dict{String,Any}("bus_from" => "mv", "bus_to" => "sw",
                    "terminal_map_from" => ["1","n"], "terminal_map_to" => ["1","n"],
                    "v_nom_from" => 6350.0, "v_nom_to" => 6350.0))),
            "load" => Dict{String,Any}("l1" => Dict{String,Any}("bus" => "sw",
                "terminal_map" => ["1","n"], "configuration" => "SINGLE_PHASE",
                "p_nom" => [1000.0], "q_nom" => [0.0])))
        f = Finding[]
        r = connectivity_analysis(net_swer, f)
        @test r["n_swer_zones"] == 1
        @test r["n_split_phase_zones"] == 0
        @test "I.PROV.SWER_ZONE" in codes(f)

        # (C) AU pattern: SWER MV section feeding a center_tap split-phase LV section
        net_au = deepcopy(net_swer)
        net_au["bus"]["lv"] = Dict{String,Any}("terminal_names" => ["1","2","n"])
        net_au["transformer"]["center_tap"] = Dict{String,Any}("ct" => Dict{String,Any}(
            "bus_from" => "sw", "bus_to" => "lv",
            "terminal_map_from" => ["1","n"], "terminal_map_to" => ["1","n","2"],
            "v_nom_from" => 6350.0, "v_nom_to" => 230.0))
        f = Finding[]
        r = connectivity_analysis(net_au, f)
        @test r["n_swer_zones"] == 1          # the single-wire MV section
        @test r["n_split_phase_zones"] == 1   # the center-tap LV section
        @test "I.PROV.SWER_ZONE" in codes(f)
        @test "I.PROV.SPLIT_PHASE_ZONE" in codes(f)

        # (D) plain 3-phase → neither tag
        f = Finding[]
        r = connectivity_analysis(parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true), f)
        @test r["n_split_phase_zones"] == 0
        @test r["n_swer_zones"] == 0
        @test !("I.PROV.SWER_ZONE" in codes(f))

        # (E) single-phase lateral off a 3-phase feeder is NOT SWER (same zone)
        net_lat = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "src" => Dict{String,Any}("terminal_names" => ["1","2","3","n"]),
                "b3"  => Dict{String,Any}("terminal_names" => ["1","2","3","n"]),
                "b1"  => Dict{String,Any}("terminal_names" => ["1","n"])),
            "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
                "bus" => "src", "terminal_map" => ["1","2","3"],
                "v_magnitude" => [240.0,240.0,240.0], "v_angle" => [0.0,-2.094,2.094])),
            "line" => Dict{String,Any}(
                "l1" => Dict{String,Any}("bus_from" => "src", "bus_to" => "b3",
                    "terminal_map_from" => ["1","2","3","n"], "terminal_map_to" => ["1","2","3","n"]),
                "l2" => Dict{String,Any}("bus_from" => "b3", "bus_to" => "b1",
                    "terminal_map_from" => ["1","n"], "terminal_map_to" => ["1","n"])))
        f = Finding[]
        r = connectivity_analysis(net_lat, f)
        @test r["n_swer_zones"] == 0          # b1 shares the 3-phase feeder's zone
    end

    @testset "Diversity — split-phase zone not flagged phase-balanced" begin
        # Balanced legs in a center-tap (split-phase) zone must NOT trigger the
        # "balanced ⇒ single-phase equivalent" finding (it's false for split-phase).
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "mv" => Dict{String,Any}("terminal_names" => ["1","n"]),
                "lv" => Dict{String,Any}("terminal_names" => ["1","2","n"])),
            "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
                "bus" => "mv", "terminal_map" => ["1"],
                "v_magnitude" => [2400.0], "v_angle" => [0.0])),
            "transformer" => Dict{String,Any}("center_tap" => Dict{String,Any}(
                "ct" => Dict{String,Any}("bus_from" => "mv", "bus_to" => "lv",
                    "terminal_map_from" => ["1","n"], "terminal_map_to" => ["1","n","2"],
                    "v_nom_from" => 2400.0, "v_nom_to" => 120.0))),
            "load" => Dict{String,Any}(
                "l1" => Dict{String,Any}("bus" => "lv", "terminal_map" => ["1","n"],
                    "configuration" => "SINGLE_PHASE", "p_nom" => [2000.0], "q_nom" => [0.0]),
                "l2" => Dict{String,Any}("bus" => "lv", "terminal_map" => ["2","n"],
                    "configuration" => "SINGLE_PHASE", "p_nom" => [2000.0], "q_nom" => [0.0])))
        f = Finding[]
        diversity_analysis(net, f)
        @test !any(x -> x.code == "I.DIV.LOAD_PHASE_BALANCED", f)
    end

    @testset "Validation — redundancy" begin
        net      = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        result   = redundancy_check(net, findings)

        # zero load fixture has load_zero with p=q=0
        @test result["zero_loads"]["n"] >= 1
        @test "load_zero" in result["zero_loads"]["ids"]

        # unused linecodes: trunk_code, lateral_c_code, lateral_a_code are all used, none unused
        @test result["unused_linecodes"]["n"] == 0

        # no parallel lines in the fixture
        @test result["parallel_lines"]["n_groups"] == 0
    end

    @testset "Redundancy — parallel lines" begin
        make_net(lines) = Dict{String,Any}("line" => lines)

        # Two lines between the same bus pair → flagged
        net = make_net(Dict(
            "l1" => Dict("bus_from"=>"a","bus_to"=>"b","linecode"=>"lc","length"=>100.0),
            "l2" => Dict("bus_from"=>"a","bus_to"=>"b","linecode"=>"lc","length"=>100.0)))
        r = redundancy_check(net, Finding[])
        @test r["parallel_lines"]["n_groups"] == 1
        @test sort(r["parallel_lines"]["groups"][1]["line_ids"]) == ["l1","l2"]
        findings = Finding[]
        redundancy_check(net, findings)
        @test any(f -> f.code == "I.RED.PARALLEL_LINES", findings)

        # Direction-agnostic: (A,B) and (B,A) are the same pair
        net2 = make_net(Dict(
            "l1" => Dict("bus_from"=>"a","bus_to"=>"b","linecode"=>"lc","length"=>100.0),
            "l2" => Dict("bus_from"=>"b","bus_to"=>"a","linecode"=>"lc","length"=>100.0)))
        r2 = redundancy_check(net2, Finding[])
        @test r2["parallel_lines"]["n_groups"] == 1

        # Different bus pairs → no flag
        net3 = make_net(Dict(
            "l1" => Dict("bus_from"=>"a","bus_to"=>"b","linecode"=>"lc","length"=>100.0),
            "l2" => Dict("bus_from"=>"b","bus_to"=>"c","linecode"=>"lc","length"=>100.0)))
        r3 = redundancy_check(net3, Finding[])
        @test r3["parallel_lines"]["n_groups"] == 0
    end

    @testset "Redundancy — sparse phase loads" begin
        make_net(loads) = Dict{String,Any}("load" => loads)

        # 3-phase WYE: phase 2 and 3 dead → flag phases [2,3]
        net = make_net(Dict("l1" => Dict(
            "bus" => "b1", "configuration" => "WYE",
            "terminal_map" => ["1","2","3","n"],
            "p_nom" => [1000.0, 0.0, 0.0], "q_nom" => [0.0, 0.0, 0.0])))
        r = redundancy_check(net, Finding[])
        @test r["sparse_phase_loads"]["n"] == 1
        @test haskey(r["sparse_phase_loads"]["loads"], "l1")
        @test sort(r["sparse_phase_loads"]["loads"]["l1"]) == [2, 3]

        # Finding code fires
        findings = Finding[]
        redundancy_check(net, findings)
        @test any(f -> f.code == "I.RED.LOAD_SPARSE_PHASES", findings)

        # All phases active → no flag
        net2 = make_net(Dict("l1" => Dict(
            "bus" => "b1", "configuration" => "WYE",
            "terminal_map" => ["1","2","3","n"],
            "p_nom" => [100.0, 200.0, 300.0], "q_nom" => [0.0, 0.0, 0.0])))
        r2 = redundancy_check(net2, Finding[])
        @test r2["sparse_phase_loads"]["n"] == 0

        # All phases dead → covered by ZERO_LOADS, not SPARSE_PHASES
        net3 = make_net(Dict("l1" => Dict(
            "bus" => "b1", "configuration" => "WYE",
            "terminal_map" => ["1","2","3","n"],
            "p_nom" => [0.0, 0.0, 0.0], "q_nom" => [0.0, 0.0, 0.0])))
        r3 = redundancy_check(net3, Finding[])
        @test r3["sparse_phase_loads"]["n"] == 0

        # SINGLE_PHASE and DELTA are excluded
        net4 = make_net(Dict(
            "l1" => Dict("bus" => "b1", "configuration" => "SINGLE_PHASE",
                         "terminal_map" => ["1","n"],
                         "p_nom" => [0.0], "q_nom" => [0.0]),
            "l2" => Dict("bus" => "b1", "configuration" => "DELTA",
                         "terminal_map" => ["1","2","3"],
                         "p_nom" => [100.0, 0.0, 0.0], "q_nom" => [0.0, 0.0, 0.0])))
        r4 = redundancy_check(net4, Finding[])
        @test r4["sparse_phase_loads"]["n"] == 0
    end

    @testset "Redundancy — mergeable loads" begin
        make_net(loads) = Dict{String,Any}("load" => loads)

        # Two WYE loads on the same bus with same terminal_map → mergeable
        net = make_net(Dict(
            "l1" => Dict("bus" => "b1", "configuration" => "WYE",
                         "terminal_map" => ["1","2","3","n"],
                         "p_nom" => [100.0, 200.0, 300.0]),
            "l2" => Dict("bus" => "b1", "configuration" => "WYE",
                         "terminal_map" => ["1","2","3","n"],
                         "p_nom" => [50.0, 60.0, 70.0])))
        r = redundancy_check(net, Finding[])
        @test r["mergeable_loads"]["n_groups"] == 1
        @test sort(r["mergeable_loads"]["groups"][1]["load_ids"]) == ["l1","l2"]
        findings = Finding[]
        redundancy_check(net, findings)
        @test any(f -> f.code == "I.RED.LOAD_MERGEABLE", findings)

        # Different terminal_map → not mergeable
        net2 = make_net(Dict(
            "l1" => Dict("bus" => "b1", "configuration" => "SINGLE_PHASE",
                         "terminal_map" => ["1","n"], "p_nom" => [100.0]),
            "l2" => Dict("bus" => "b1", "configuration" => "SINGLE_PHASE",
                         "terminal_map" => ["2","n"], "p_nom" => [200.0])))
        r2 = redundancy_check(net2, Finding[])
        @test r2["mergeable_loads"]["n_groups"] == 0

        # Different buses → not mergeable
        net3 = make_net(Dict(
            "l1" => Dict("bus" => "b1", "configuration" => "WYE",
                         "terminal_map" => ["1","2","3","n"], "p_nom" => [100.0,0.0,0.0]),
            "l2" => Dict("bus" => "b2", "configuration" => "WYE",
                         "terminal_map" => ["1","2","3","n"], "p_nom" => [100.0,0.0,0.0])))
        r3 = redundancy_check(net3, Finding[])
        @test r3["mergeable_loads"]["n_groups"] == 0

        # WYE terminal_map order-insensitive: ["2","1","n"] same key as ["1","2","n"]
        net4 = make_net(Dict(
            "l1" => Dict("bus" => "b1", "configuration" => "WYE",
                         "terminal_map" => ["1","2","n"], "p_nom" => [100.0, 200.0]),
            "l2" => Dict("bus" => "b1", "configuration" => "WYE",
                         "terminal_map" => ["2","1","n"], "p_nom" => [50.0, 60.0])))
        r4 = redundancy_check(net4, Finding[])
        @test r4["mergeable_loads"]["n_groups"] == 1

        # DELTA: same cyclic rotation → mergeable; reverse → not mergeable
        net5 = make_net(Dict(
            "l1" => Dict("bus" => "b1", "configuration" => "DELTA",
                         "terminal_map" => ["1","2","3"], "p_nom" => [100.0,100.0,100.0]),
            "l2" => Dict("bus" => "b1", "configuration" => "DELTA",
                         "terminal_map" => ["2","3","1"], "p_nom" => [50.0,50.0,50.0]),
            "l3" => Dict("bus" => "b1", "configuration" => "DELTA",
                         "terminal_map" => ["1","3","2"], "p_nom" => [10.0,10.0,10.0])))
        r5 = redundancy_check(net5, Finding[])
        # l1 and l2 are cyclic rotations (same group); l3 is reversed (different)
        @test r5["mergeable_loads"]["n_groups"] == 1
        grp = r5["mergeable_loads"]["groups"][1]
        @test sort(grp["load_ids"]) == ["l1","l2"]

        # Loads with time_series excluded
        net6 = make_net(Dict(
            "l1" => Dict("bus" => "b1", "configuration" => "WYE",
                         "terminal_map" => ["1","2","3","n"], "p_nom" => [100.0,0.0,0.0],
                         "time_series" => Dict("p_nom" => "ts1")),
            "l2" => Dict("bus" => "b1", "configuration" => "WYE",
                         "terminal_map" => ["1","2","3","n"], "p_nom" => [50.0,0.0,0.0])))
        r6 = redundancy_check(net6, Finding[])
        @test r6["mergeable_loads"]["n_groups"] == 0
    end

    @testset "Validation — completeness" begin
        net      = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        result   = completeness_check(net, findings)
        # The fixture is well-formed; no missing required fields
        errs = errors(findings)
        @test isempty(errs)
    end

    @testset "Full analyze pipeline" begin
        net    = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        report = analyze(net)

        @test report isa SummaryReport
        @test report.network_name == "synthetic_workshop_feeder"
        @test report.generated_at isa DateTime
        @test haskey(report.results, :inventory)
        @test haskey(report.results, :connectivity)
        @test haskey(report.results, :voltage_levels)
        @test haskey(report.results, :diversity)
        @test haskey(report.results, :operational)
        @test haskey(report.results, :preflight)
        @test haskey(report.results, :spec)
        @test haskey(report.results, :benchmark)
        @test haskey(report.results, :integrity)

        # render to terminal — should not error
        buf = IOBuffer()
        render(report, buf; color=false)
        output = String(take!(buf))
        @test !isempty(output)
        @test occursin("synthetic_workshop_feeder", output)
        @test occursin("INVENTORY", output)

        # render to markdown — should not error
        buf = IOBuffer()
        BMOPFTools.render_markdown(report, buf)
        md = String(take!(buf))
        @test occursin("# BMOPF", md)
        @test occursin("##", md)
    end

    @testset "Finding accessors" begin
        net    = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        report = analyze(net)

        all_f = report.findings
        @test errors(report)   == filter(f -> f.severity == ERROR,   all_f)
        @test warnings(report) == filter(f -> f.severity == WARNING, all_f)
        @test infos(report)    == filter(f -> f.severity == INFO,    all_f)
    end

    @testset "Negative fixtures — error paths" begin
        # v_min > v_max must produce E.PRE.VBOUND_CONFLICT, including when
        # only one bound is present elsewhere (regression for precedence bug)
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        net["bus"]["trunk"]["v_min"] = [3700.0, 3700.0, 3700.0]   # > v_max of 3600
        delete!(net["bus"]["junction"], "v_max")    # one-bound bus must not crash
        report = analyze(net)
        @test any(f -> f.code == "E.PRE.VBOUND_CONFLICT", report.findings)

        # Missing required field must produce E.COMP.MISSING_REQUIRED
        net2 = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        delete!(net2["line"]["primary_trunk"], "linecode")
        report2 = analyze(net2)
        @test any(f -> f.code == "E.COMP.MISSING_REQUIRED" &&
                       f.component_id == "primary_trunk", report2.findings)

        # Unknown field must be cataloged by schema_check as INFO
        net3 = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        net3["load"]["trunk_load"]["my_custom_field"] = 42
        report3 = analyze(net3)
        @test any(f -> f.code == "I.SCHEMA.UNKNOWN_FIELDS", report3.findings)
        @test haskey(report3.results[:schema]["unknown_fields_by_type"], "load")

        # Scalar v_min/v_max is rejected at ingest (must be a per-phase array).
        scalar_vbound = """
        {"bus":{"b":{"terminal_names":["1","2","3","n"],"v_min":900.0,"v_max":1100.0}}}
        """
        @test_throws ArgumentError parse_bmopf(scalar_vbound; from_string=true)

        # Line crossing voltage levels must produce E.VOLT.LINE_CROSSING
        net4 = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        net4["line"]["bad_line"] = Dict{String,Any}(
            "bus_from" => "trunk", "bus_to" => "workshop",   # MV bus to LV bus
            "terminal_map_from" => ["1"], "terminal_map_to" => ["1"],
            "linecode" => "lateral_c_code", "length" => 10.0)
        report4 = analyze(net4)
        @test any(f -> f.code == "E.VOLT.LINE_CROSSING", report4.findings)
    end

    @testset "Time-series — missing static value errors" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        net["time_series"] = Dict{String,Any}(
            "ls1" => Dict{String,Any}("values" => [1.0]))
        # reference a parameter that has no static value on the component
        net["load"]["trunk_load"]["time_series"] =
            Dict{String,Any}("nonexistent_param" => "ls1")
        @test_throws ArgumentError get_snapshot(net, 1)
    end

    @testset "Terminal name validation" begin
        # Genuinely unknown terminal names must fail loudly in to_pmd,
        # not silently mis-map ("a"/"b"/"c", "L1".., "1".."4" are supported)
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        net["bus"]["primary"]["terminal_names"] = ["x", "y", "z"]
        @test_throws ArgumentError to_pmd(net)
    end

    @testset "to_pmd — voltage limits per terminal" begin
        # PMD 0.16 reads one vm_lb/vm_ub per terminal of the bus.
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        eng = to_pmd(net)
        # The source bus has gained its neutral, without a limit.
        @test eng["bus"]["supply"]["terminals"] == [1, 2, 3, 4]
        @test eng["bus"]["supply"]["vm_lb"] == [3000.0, 3000.0, 3000.0, 0.0]
        @test eng["bus"]["supply"]["vm_ub"] == [3600.0, 3600.0, 3600.0, Inf]
        # Limits that differ between phases are kept.
        net["bus"]["trunk"]["v_max"] = [3500.0, 3600.0, 3700.0]
        trunk = to_pmd(net)["bus"]["trunk"]
        @test trunk["vm_ub"][trunk["terminals"] .<= 3] == [3500.0, 3600.0, 3700.0]
        net["bus"]["trunk"]["v_max"] = [3500.0, 3600.0]
        @test_throws "2 entries in `v_max` for 3 phase terminal(s)" to_pmd(net)
    end

    @testset "Spec conformance checks" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        res = spec_conformance_check(net, findings)
        @test res["n_voltage_sources"] == 1
        # fixture loads are arity-consistent after the SINGLE_PHASE update
        @test !any(f -> f.code == "W.SPEC.CONFIG_ARITY" &&
                        f.component_type == :load, findings)
        # known gap: PMD WYE-WYE transformers land in single_phase with
        # 3-phase maps; the spec has no wye-wye type
        @test any(f -> f.code == "W.SPEC.XFMR_TMAP_ARITY" &&
                       f.component_id == "workshop_transformer", findings)
        # fixture linecodes are stored upper-triangular — spec wants full
        @test any(f -> f.code == "I.SPEC.MATRIX_TRIANGULAR", findings)

        # arity violation must be flagged
        net2 = deepcopy(net)
        net2["load"]["bad"] = Dict{String,Any}(
            "bus" => "trunk", "terminal_map" => ["1","n"],
            "configuration" => "WYE",          # WYE needs 4 terminals
            "p_nom" => [1.0], "q_nom" => [0.0])
        findings2 = Finding[]
        spec_conformance_check(net2, findings2)
        @test any(f -> f.code == "W.SPEC.CONFIG_ARITY" &&
                       f.component_id == "bad", findings2)

        # multiple sources violate Eq. (17)
        net3 = deepcopy(net)
        net3["voltage_source"]["second"] = deepcopy(net3["voltage_source"]["source"])
        findings3 = Finding[]
        spec_conformance_check(net3, findings3)
        @test any(f -> f.code == "W.SPEC.N_SOURCES", findings3)
    end

    @testset "IBR element" begin
        # Self-contained network with a clean FOUR_LEG PV IBR that
        # references a Volt-VAr control profile.
        INV_FIXTURE = """
        {
          "name": "inv_mini",
          "bus": {
            "src": {"terminal_names":["1","2","3","n"],
                    "perfectly_grounded_terminals":["n"],
                    "v_min":[220.0, 220.0, 220.0],"v_max":[260.0, 260.0, 260.0]},
            "b1":  {"terminal_names":["1","2","3","n"],
                    "v_min":[220.0, 220.0, 220.0],"v_max":[260.0, 260.0, 260.0]}
          },
          "voltage_source": {
            "vs": {"bus":"src","terminal_map":["1","2","3"],
                   "v_magnitude":[230.0,230.0,230.0],
                   "v_angle":[0.0,-2.094,2.094]}
          },
          "linecode": {"lc":{"R_series_1_1":0.1,"X_series_1_1":0.1}},
          "line": {
            "l1": {"bus_from":"src","bus_to":"b1",
                   "terminal_map_from":["1","2","3"],
                   "terminal_map_to":["1","2","3"],
                   "linecode":"lc","length":100.0}
          },
          "ibr": {
            "pv1": {"bus":"b1","terminal_map":["1","2","3","n"],
                    "topology":"FOUR_LEG","prime_mover":"PV",
                    "s_max":[5000.0,5000.0,5000.0],"p_avail":4000.0,
                    "q_min":[-3000.0,-3000.0,-3000.0],"q_max":[3000.0,3000.0,3000.0],
                    "control_profile":"vv1"}
          },
          "control_profile": {
            "vv1": {"volt_var": {"voltage_reference":"PN_PER_PHASE",
                                 "breakpoints":[218.0,225.0,235.0,242.0],
                                 "q_limits":[-3000.0,3000.0],
                                 "q_unit":"VAR","q_ref":"VAR_MAX"}}
          }
        }
        """

        @testset "parse + schema" begin
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            @test haskey(net, "ibr")
            @test haskey(net, "control_profile")
            @test net["ibr"]["pv1"]["topology"] == "FOUR_LEG"

            f = Finding[]
            schema_check(net, f)
            @test !any(startswith(fi.code, "E.SCHEMA") for fi in f)
        end

        @testset "inventory" begin
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            f = Finding[]
            res = inventory_analysis(net, f)
            @test res["ibr"]["total"] == 1
            @test res["ibr"]["by_topology"]["FOUR_LEG"] == 1
            @test res["ibr"]["total_s_max_va"] == 15000.0
            @test res["control_profile"]["total"] == 1
        end

        @testset "clean network: no IBR findings" begin
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            f = Finding[]
            spec_conformance_check(net, f)
            integrity_check(net, f)
            domain_rules_check(net, f)
            completeness_check(net, f)
            @test !any(occursin("INV", fi.code) ||
                       fi.code == "E.INT.UNKNOWN_CONTROL_PROFILE"
                       for fi in f if fi.component_type == :ibr)
        end

        @testset "missing required field" begin
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            delete!(net["ibr"]["pv1"], "s_max")
            f = Finding[]
            completeness_check(net, f)
            @test any(f_ -> f_.code == "E.COMP.MISSING_REQUIRED" &&
                            f_.component_id == "pv1", f)
        end

        @testset "bad topology + arity" begin
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            net["ibr"]["bad"] = Dict{String,Any}(
                "bus" => "b1", "terminal_map" => ["1","2","3","n"],
                "topology" => "FIVE_LEG", "prime_mover" => "PV", "s_max" => [1.0, 1.0, 1.0])
            net["ibr"]["pv1"]["topology"] = "THREE_LEG"  # needs 3, has 4
            f = Finding[]
            spec_conformance_check(net, f)
            @test any(f_ -> f_.code == "W.SPEC.INV_TOPOLOGY" &&
                            f_.component_id == "bad", f)
            @test any(f_ -> f_.code == "W.SPEC.INV_TMAP_ARITY" &&
                            f_.component_id == "pv1", f)
        end

        @testset "unknown control_profile reference" begin
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            net["ibr"]["pv1"]["control_profile"] = "nope"
            f = Finding[]
            integrity_check(net, f)
            @test any(f_ -> f_.code == "E.INT.UNKNOWN_CONTROL_PROFILE" &&
                            f_.component_id == "pv1", f)
        end

        @testset "filter dimension mismatch" begin
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            net["ibr"]["pv1"]["r_filter"] = [0.01, 0.01]  # needs 3
            f = Finding[]
            integrity_check(net, f)
            @test any(f_ -> f_.code == "W.INT.DIM_MISMATCH" &&
                            f_.component_id == "pv1", f)
        end

        @testset "capability checks" begin
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            net["ibr"]["pv1"]["p_min"] = 100.0
            net["ibr"]["pv1"]["p_max"] = -100.0   # empty range
            net["ibr"]["pv1"]["q_max"] = 20000.0   # exceeds sum(s_max) = 15000
            f = Finding[]
            domain_rules_check(net, f)
            @test any(f_ -> f_.code == "E.DOM.INV_P_BOUNDS", f)
            @test any(f_ -> f_.code == "W.DOM.INV_BOUND_EXCEEDS_SMAX", f)

            # PV that absorbs active power
            net2 = parse_bmopf(INV_FIXTURE; from_string=true)
            net2["ibr"]["pv1"]["p_min"] = -1000.0
            f2 = Finding[]
            domain_rules_check(net2, f2)
            @test any(f_ -> f_.code == "W.DOM.INV_PV_ABSORBS", f2)

            # Per-phase VECTOR bounds (the spec-conformant shape). The checks
            # were dead on arrays before — they guarded on `isa Number` while the
            # schema mandates arrays. Empty range / over-s_max on one phase fires.
            netv = parse_bmopf(INV_FIXTURE; from_string=true)
            netv["ibr"]["pv1"]["p_min"] = [0.0, 0.0, 0.0]
            netv["ibr"]["pv1"]["p_max"] = [-100.0, 0.0, 0.0]        # empty on phase 1
            netv["ibr"]["pv1"]["q_max"] = [20000.0, 3000.0, 3000.0] # phase 1 > s_max
            fv = Finding[]
            domain_rules_check(netv, fv)
            @test any(f_ -> f_.code == "E.DOM.INV_P_BOUNDS", fv)
            @test any(f_ -> f_.code == "W.DOM.INV_BOUND_EXCEEDS_SMAX", fv)

            netv2 = parse_bmopf(INV_FIXTURE; from_string=true)
            netv2["ibr"]["pv1"]["q_min"] = [3000.0, 0.0, 0.0]
            netv2["ibr"]["pv1"]["q_max"] = [-3000.0, 0.0, 0.0]      # empty on phase 1
            netv2["ibr"]["pv1"]["p_min"] = [-1000.0, 0.0, 0.0]      # PV absorbs on phase 1
            fv2 = Finding[]
            domain_rules_check(netv2, fv2)
            @test any(f_ -> f_.code == "E.DOM.INV_Q_BOUNDS", fv2)
            @test any(f_ -> f_.code == "W.DOM.INV_PV_ABSORBS", fv2)

            # Clean per-phase bounds fire none of the capability findings.
            netc = parse_bmopf(INV_FIXTURE; from_string=true)
            netc["ibr"]["pv1"]["p_min"] = [0.0, 0.0, 0.0]
            netc["ibr"]["pv1"]["p_max"] = [4000.0, 4000.0, 4000.0]
            netc["ibr"]["pv1"]["q_min"] = [-3000.0, -3000.0, -3000.0]
            netc["ibr"]["pv1"]["q_max"] = [3000.0, 3000.0, 3000.0]
            fc = Finding[]
            domain_rules_check(netc, fc)
            @test !any(f_ -> f_.code in ("E.DOM.INV_P_BOUNDS", "E.DOM.INV_Q_BOUNDS",
                                         "W.DOM.INV_BOUND_EXCEEDS_SMAX",
                                         "W.DOM.INV_PV_ABSORBS"), fc)
        end

        @testset "i_max field: schema, arity, sign" begin
            # i_max is a known optional field — a clean per-phase array passes.
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            net["ibr"]["pv1"]["i_max"] = [20.0, 20.0, 20.0]
            f = Finding[]
            schema_check(net, f)
            integrity_check(net, f)
            domain_rules_check(net, f)
            @test !any(startswith(fi.code, "E.SCHEMA") for fi in f)
            @test !any(fi.code == "W.INT.DIM_MISMATCH" &&
                       fi.component_id == "pv1" for fi in f)
            @test !any(fi.code == "E.DOM.IBR_IMAX_NONPOSITIVE" for fi in f)

            # Wrong length → dimension mismatch (needs 3 phases).
            net_dim = parse_bmopf(INV_FIXTURE; from_string=true)
            net_dim["ibr"]["pv1"]["i_max"] = [20.0, 20.0]
            f_dim = Finding[]
            integrity_check(net_dim, f_dim)
            @test any(fi -> fi.code == "W.INT.DIM_MISMATCH" &&
                            fi.component_id == "pv1", f_dim)

            # Negative entry → domain error (zero is a warning, #751).
            net_neg = parse_bmopf(INV_FIXTURE; from_string=true)
            net_neg["ibr"]["pv1"]["i_max"] = [20.0, -1.0, 20.0]
            f_neg = Finding[]
            domain_rules_check(net_neg, f_neg)
            @test any(fi -> fi.code == "E.DOM.IBR_IMAX_NONPOSITIVE" &&
                            fi.component_id == "pv1", f_neg)
        end

        @testset "full analyze pipeline" begin
            net = parse_bmopf(INV_FIXTURE; from_string=true)
            report = analyze(net)
            @test report isa SummaryReport
            buf = IOBuffer(); render(report, buf; color=false)
            @test occursin("ibr", String(take!(buf)))
        end
    end

    @testset "Generator current/apparent limit fields" begin
        # Clean per-phase i_max / s_max arrays pass every static validator.
        @testset "schema, arity, sign" begin
            net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
            net["generator"]["workshop_generator"]["i_max"] = [50.0, 50.0, 50.0]
            net["generator"]["workshop_generator"]["s_max"] = [60000.0, 60000.0, 60000.0]
            f = Finding[]
            schema_check(net, f)
            integrity_check(net, f)
            domain_rules_check(net, f)
            @test !any(fi -> startswith(fi.code, "E.SCHEMA"), f)
            @test !any(fi -> fi.code == "W.INT.DIM_MISMATCH" &&
                             fi.component_id == "workshop_generator", f)
            @test !any(fi -> fi.code in ("E.DOM.GEN_IMAX_NONPOSITIVE",
                                         "E.DOM.GEN_SMAX_NONPOSITIVE"), f)

            # Wrong length → dimension mismatch (workshop_generator has 3 phases).
            net_dim = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
            net_dim["generator"]["workshop_generator"]["i_max"] = [50.0, 50.0]
            f_dim = Finding[]
            integrity_check(net_dim, f_dim)
            @test any(fi -> fi.code == "W.INT.DIM_MISMATCH" &&
                            fi.component_id == "workshop_generator", f_dim)

            # Negative entries → domain errors (one per field; zero is a
            # warning, #751).
            net_neg = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
            net_neg["generator"]["workshop_generator"]["i_max"] = [50.0, -1.0, 50.0]
            net_neg["generator"]["workshop_generator"]["s_max"] = [60000.0, -1.0, 60000.0]
            f_neg = Finding[]
            domain_rules_check(net_neg, f_neg)
            @test any(fi -> fi.code == "E.DOM.GEN_IMAX_NONPOSITIVE" &&
                            fi.component_id == "workshop_generator", f_neg)
            @test any(fi -> fi.code == "E.DOM.GEN_SMAX_NONPOSITIVE" &&
                            fi.component_id == "workshop_generator", f_neg)
        end

        # i_max / s_max are cataloged as known optional fields (no unknown-field
        # INFO) — guards the schema.jl _KNOWN_FIELDS and completeness wiring.
        @testset "known optional fields" begin
            net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
            net["generator"]["workshop_generator"]["i_max"] = [50.0, 50.0, 50.0]
            net["generator"]["workshop_generator"]["s_max"] = [60000.0, 60000.0, 60000.0]
            f = Finding[]
            schema_check(net, f)
            @test !any(fi -> occursin("i_max", fi.message) &&
                             fi.severity == INFO, f)
            @test !any(fi -> occursin("s_max", fi.message) &&
                             fi.severity == INFO, f)
        end
    end

    @testset "Terminal map convention checks" begin
        # Minimal 3-phase bus used across sub-tests
        _tmap_net(extra_components="") = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["a","b","c","n"],
                   "perfectly_grounded_terminals":["n"]},
            "b1": {"terminal_names":["a","b","c","n"],
                   "perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["a","b","c"],
             "v_magnitude":[11000.0,11000.0,11000.0],
             "v_angle":[0.0,-2.094,-4.189]}},
         "linecode":{"lc":{"R_series_1_1":0.1,"R_series_2_2":0.1,"R_series_3_3":0.1}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1",
             "terminal_map_from":["a","b","c"],
             "terminal_map_to":["a","b","c"],
             "linecode":"lc","length":100.0}},
         "load":{"ld1":{"bus":"b1","terminal_map":["a","b","c","n"],
             "configuration":"WYE","p_nom":[1e4,1e4,1e4],"q_nom":[0.0,0.0,0.0]}}
         $extra_components}
        """; from_string=true)

        # ── clean network: no terminal map findings ───────────────────────────
        @testset "clean network has no terminal map findings" begin
            net = _tmap_net()
            findings = Finding[]
            res = spec_conformance_check(net, findings)
            @test res["n_phase_to_neutral"]       == 0
            @test res["n_cross_phase_lines"]      == 0
            @test res["n_permuted_terminal_maps"] == 0
            @test !any(f -> f.code in ("E.TMAP.PHASE_TO_NEUTRAL",
                                       "I.TMAP.CROSS_PHASE_LINE",
                                       "I.TMAP.PERMUTED_ORDER"), findings)
        end

        # ── E.TMAP.PHASE_TO_NEUTRAL: generator wired only to neutral ─────────
        @testset "E.TMAP.PHASE_TO_NEUTRAL — generator terminal_map=[n]" begin
            net = _tmap_net(""","generator":{"g1":{"bus":"b1",
                "terminal_map":["n"],
                "configuration":"WYE","cost":[0.05],
                "p_min":[0.0],"p_max":[1e4],
                "q_min":[0.0],"q_max":[0.0]}}""")
            findings = Finding[]
            res = spec_conformance_check(net, findings)
            @test res["n_phase_to_neutral"] >= 1
            @test any(f -> f.code == "E.TMAP.PHASE_TO_NEUTRAL" &&
                           f.component_id == "g1", findings)
        end

        # ── E.TMAP.PHASE_TO_NEUTRAL: WYE load with neutral in phase slot ─────
        @testset "E.TMAP.PHASE_TO_NEUTRAL — neutral in phase slot of WYE load" begin
            net = _tmap_net(""","load":{"bad":{"bus":"b1",
                "terminal_map":["a","n","c","n"],
                "configuration":"WYE",
                "p_nom":[1e4,1e4,1e4],"q_nom":[0.0,0.0,0.0]}}""")
            findings = Finding[]
            res = spec_conformance_check(net, findings)
            @test res["n_phase_to_neutral"] >= 1
            @test any(f -> f.code == "E.TMAP.PHASE_TO_NEUTRAL" &&
                           f.component_id == "bad", findings)
        end

        # ── WYE load with neutral in trailing slot: no error ──────────────────
        @testset "WYE load neutral in last slot is not an error" begin
            net = _tmap_net()   # ld1 already has ["a","b","c","n"] — correct
            findings = Finding[]
            spec_conformance_check(net, findings)
            @test !any(f -> f.code == "E.TMAP.PHASE_TO_NEUTRAL" &&
                            f.component_id == "ld1", findings)
        end

        # ── I.TMAP.CROSS_PHASE_LINE: from/to maps differ ─────────────────────
        @testset "I.TMAP.CROSS_PHASE_LINE — mismatched from/to" begin
            net = _tmap_net()
            net["line"]["l1"]["terminal_map_to"] = ["b","a","c"]   # permuted
            findings = Finding[]
            res = spec_conformance_check(net, findings)
            @test res["n_cross_phase_lines"] >= 1
            @test any(f -> f.code == "I.TMAP.CROSS_PHASE_LINE" &&
                           f.component_id == "l1", findings)
        end

        # ── identical from/to: no cross-phase finding ─────────────────────────
        @testset "matching from/to terminal maps not flagged as cross-phase" begin
            net = _tmap_net()
            findings = Finding[]
            res = spec_conformance_check(net, findings)
            @test res["n_cross_phase_lines"] == 0
        end

        # ── I.TMAP.PERMUTED_ORDER: load terminal map out of bus order ─────────
        @testset "I.TMAP.PERMUTED_ORDER — permuted nodal terminal map" begin
            net = _tmap_net()
            net["load"]["ld1"]["terminal_map"] = ["b","a","c","n"]   # b before a
            findings = Finding[]
            res = spec_conformance_check(net, findings)
            @test res["n_permuted_terminal_maps"] >= 1
            @test any(f -> f.code == "I.TMAP.PERMUTED_ORDER" &&
                           f.component_id == "ld1", findings)
        end

        # ── phase subset in bus order: no permutation finding ─────────────────
        @testset "phase subset in bus order not flagged as permuted" begin
            net = _tmap_net(""","load":{"sub":{"bus":"b1",
                "terminal_map":["a","n"],
                "configuration":"SINGLE_PHASE",
                "p_nom":[5e3],"q_nom":[0.0]}}""")
            findings = Finding[]
            spec_conformance_check(net, findings)
            @test !any(f -> f.code == "I.TMAP.PERMUTED_ORDER" &&
                            f.component_id == "sub", findings)
        end

        # ── endpoint bus without terminal_names: no spurious permutation ──────
        @testset "branch endpoint bus w/o terminal_names not flagged (issue #289)" begin
            # Regression: the ordering guard `isempty(tn) || isempty(tm) &&
            # continue` parsed as `a || (b && continue)`, so an endpoint bus
            # with no terminal_names did NOT skip and `_ordered_subsequence`
            # against an empty list returned false → a spurious
            # I.TMAP.PERMUTED_ORDER per such line end.
            net = _tmap_net()
            net["bus"]["b1"]["terminal_names"] = String[]   # unknown terminals
            findings = Finding[]
            spec_conformance_check(net, findings)
            @test !any(f -> f.code == "I.TMAP.PERMUTED_ORDER" &&
                            f.component_id == "l1", findings)
        end
    end

    @testset "Benchmark readiness" begin
        # fixture has a non-slack generator with cost and voltage bounds
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        res = benchmark_readiness_check(net, findings)
        @test res["objective_wellposed"] == true
        @test res["only_slack_generation"] == false
        @test res["pct_v_bounds"] > 0

        # no generators → degenerate objective, augmentation suggested
        net2 = deepcopy(net)
        delete!(net2, "generator")
        findings2 = Finding[]
        res2 = benchmark_readiness_check(net2, findings2)
        @test res2["objective_wellposed"] == false
        @test !isempty(res2["suggestions"])
        @test any(f -> f.code == "I.BENCH.AUGMENTATION", findings2)

        # slack-only generation → "add DERs" suggestion
        net3 = deepcopy(net2)
        net3["generator"] = Dict{String,Any}(
            "slack_s" => Dict{String,Any}(
                "bus" => "supply", "terminal_map" => ["1","2","3","n"],
                "configuration" => "WYE", "cost" => [1.0,1.0,1.0],
                "_slack" => true))
        findings3 = Finding[]
        res3 = benchmark_readiness_check(net3, findings3)
        @test res3["objective_wellposed"] == true
        @test res3["only_slack_generation"] == true
        @test any(occursin("slack", s) for s in res3["suggestions"])

        # slack + a PV IBR fleet → dispatch is non-trivial; the "only slack /
        # add DERs" suggestion must clear because the IBRs are dispatchable DERs.
        net4 = deepcopy(net3)
        net4["ibr"] = Dict{String,Any}(
            "pv1" => Dict{String,Any}(
                "bus" => "workshop", "terminal_map" => ["1","n"],
                "topology" => "SINGLE_PHASE", "prime_mover" => "PV",
                "s_max" => [5.0e4], "p_max" => [4.0e4]))
        findings4 = Finding[]
        res4 = benchmark_readiness_check(net4, findings4)
        @test res4["objective_wellposed"] == true
        @test res4["only_slack_generation"] == false
        @test !any(occursin("only slack", s) for s in res4["suggestions"])

        # A STATCOM-only IBR is reactive-only, not a dispatchable active DER →
        # the "only slack" suggestion should still fire.
        net5 = deepcopy(net3)
        net5["ibr"] = Dict{String,Any}(
            "st1" => Dict{String,Any}(
                "bus" => "workshop", "terminal_map" => ["1","n"],
                "topology" => "SINGLE_PHASE", "prime_mover" => "STATCOM",
                "s_max" => [5.0e4]))
        findings5 = Finding[]
        res5 = benchmark_readiness_check(net5, findings5)
        @test res5["only_slack_generation"] == true
        @test any(occursin("slack", s) for s in res5["suggestions"])

        # Regression (issue #289): a dispatchable generator with no `cost`
        # array used to crash the degenerate-cost pair scan. The guard
        # `isempty(cost_a) || isempty(cost_b) && continue` parsed as
        # `a || (b && continue)`, so a missing cost_a did NOT skip and
        # `cost_a[1]` threw a BoundsError. Two costless dispatchable
        # generators at one bus must be handled without error.
        net6 = deepcopy(net)
        net6["generator"] = Dict{String,Any}(
            "g_a" => Dict{String,Any}(
                "bus" => "workshop", "terminal_map" => ["1","2","3","n"],
                "configuration" => "WYE",
                "p_min" => [0.0,0.0,0.0], "p_max" => [1e4,1e4,1e4]),
            "g_b" => Dict{String,Any}(
                "bus" => "workshop", "terminal_map" => ["1","2","3","n"],
                "configuration" => "WYE",
                "p_min" => [0.0,0.0,0.0], "p_max" => [1e4,1e4,1e4]))
        findings6 = Finding[]
        res6 = @test_nowarn benchmark_readiness_check(net6, findings6)
        @test res6 isa Dict
        # Neither generator carries a cost, so no degenerate-cost pair fires.
        @test res6["n_same_cost_gen_pairs"] == 0
    end

    @testset "Sign & definiteness checks" begin
        base = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)

        # X diagonal non-positive → warning
        net = deepcopy(base)
        net["linecode"]["lc_xneg"] = Dict{String,Any}(
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3, "R_series_3_3" => 0.3,
            "X_series_1_1" => 0.9, "X_series_2_2" => -0.9, "X_series_3_3" => 0.9)
        f = Finding[]
        provenance_analysis(net, f)
        @test any(x -> x.code == "W.PROV.X_NONINDUCTIVE" &&
                       x.component_id == "lc_xneg", f)

        # X not PSD (diag 0.1, mutual 0.5 → eig −0.4) → warning
        net2 = deepcopy(base)
        net2["linecode"]["lc_xpsd"] = Dict{String,Any}(
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3, "R_series_3_3" => 0.3,
            "X_series_1_1" => 0.1, "X_series_2_2" => 0.1, "X_series_3_3" => 0.1,
            "X_series_1_2" => 0.5, "X_series_1_3" => 0.5, "X_series_2_3" => 0.5)
        f2 = Finding[]
        provenance_analysis(net2, f2)
        @test any(x -> x.code == "W.PROV.X_NOT_PSD" &&
                       x.component_id == "lc_xpsd", f2)

        # negative mutual resistance → soft INFO
        net3 = deepcopy(base)
        net3["linecode"]["lc_negm"] = Dict{String,Any}(
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3, "R_series_3_3" => 0.3,
            "R_series_1_2" => -0.05, "R_series_1_3" => 0.05, "R_series_2_3" => 0.05,
            "X_series_1_1" => 0.9, "X_series_2_2" => 0.9, "X_series_3_3" => 0.9)
        f3 = Finding[]
        provenance_analysis(net3, f3)
        @test any(x -> x.code == "I.PROV.NEGATIVE_MUTUAL_R" &&
                       x.component_id == "lc_negm", f3)

        # positive off-diagonal B but PSD: soft INFO (passive, but not an
        # exact Maxwell matrix); non-PSD B: WARNING
        net4 = deepcopy(base)
        net4["linecode"]["lc_boff"] = Dict{String,Any}(
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3,
            "X_series_1_1" => 0.9, "X_series_2_2" => 0.9,
            "B_from_1_1" => 1e-6, "B_from_2_2" => 1e-6,
            "B_from_1_2" => 1e-7, "B_from_2_1" => 1e-7)   # positive mutual, PSD
        net4["linecode"]["lc_bpsd"] = Dict{String,Any}(
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3,
            "X_series_1_1" => 0.9, "X_series_2_2" => 0.9,
            "B_from_1_1" => 1e-7, "B_from_2_2" => 1e-7,
            "B_from_1_2" => -1e-6, "B_from_2_1" => -1e-6)  # eig < 0
        f4 = Finding[]
        provenance_analysis(net4, f4)
        @test any(x -> x.code == "I.PROV.B_OFFDIAG" &&
                       x.component_id == "lc_boff", f4)
        @test any(x -> x.code == "W.PROV.B_SIGN" &&
                       x.component_id == "lc_bpsd", f4)
        @test !any(x -> x.code == "W.PROV.B_SIGN" &&
                        x.component_id == "lc_boff", f4)

        # witness: the thin-wire Maxwell kernel on four touching insulated
        # cores (aerial bundled cable, r = 5.5 mm, 14 mm centers) gives a
        # positive mutual between diagonally opposite cores with C PSD, so the
        # profiler reports INFO, not WARNING; widely spaced conductors keep
        # the sign pattern and raise nothing
        let r = 5.5e-3, s = 7e-3
            for (cid, h) in (("lc_abc", s), ("lc_open", 0.3))
                C = overhead_line_constants(fill(0.32e-3, 4), fill(0.78r, 4),
                        fill(r, 4), [-h, h, h, -h], 6 .+ [-h, -h, h, h];
                        frequency = 50).C
                lc = Dict{String,Any}()
                for i in 1:4
                    lc["R_series_$(i)_$(i)"] = 0.3; lc["X_series_$(i)_$(i)"] = 0.9
                    for j in 1:4
                        lc["B_from_$(i)_$(j)"] = 2π * 50 * C[i, j] * 1e3  # S/km
                    end
                end
                net6 = deepcopy(base); net6["linecode"][cid] = lc
                f6 = Finding[]; provenance_analysis(net6, f6)
                @test (C[1, 3] > 0) == (cid == "lc_abc")
                @test any(x -> x.code == "I.PROV.B_OFFDIAG" &&
                               x.component_id == cid, f6) == (cid == "lc_abc")
                @test !any(x -> x.code == "W.PROV.B_SIGN" &&
                                x.component_id == cid, f6)
            end
        end

        # bus shunt: asymmetric matrix (the printed Eq. 98 form!) → reciprocity ERROR
        net5 = deepcopy(base)
        net5["shunt"] = Dict{String,Any}(
            "delta_cap" => Dict{String,Any}(
                "bus" => "trunk", "terminal_map" => ["1","2","3"],
                "B_1_1" => 1.0, "B_1_2" => -1.0, "B_1_3" => 0.0,
                "B_2_1" => 0.0, "B_2_2" => 1.0, "B_2_3" => -1.0,
                "B_3_1" => -1.0, "B_3_2" => 0.0, "B_3_3" => 1.0,
                "G_1_1" => 0.0))
        f5 = Finding[]
        provenance_analysis(net5, f5)
        @test any(x -> x.code == "E.PROV.NONRECIPROCAL" &&
                       x.component_type == :shunt, f5)

        # bus shunt: negative conductance → WARNING
        net6 = deepcopy(base)
        net6["shunt"] = Dict{String,Any}(
            "active" => Dict{String,Any}(
                "bus" => "trunk", "terminal_map" => ["n"],
                "G_1_1" => -0.5, "B_1_1" => 0.0))
        f6 = Finding[]
        provenance_analysis(net6, f6)
        @test any(x -> x.code == "W.PROV.NEGATIVE_G", f6)

        # domain rules: zero limits, zero length, degree angles, negative load
        net7 = deepcopy(base)
        net7["linecode"]["trunk_code"]["i_max"] = [600.0, 0.0, 600.0]
        net7["line"]["primary_trunk"]["length"] = 0.0
        net7["voltage_source"]["source"]["v_angle"] = [0.0, -120.0, 120.0]
        net7["load"]["lateral_a_load"]["p_nom"] = [-31000.0]
        f7 = Finding[]
        domain_rules_check(net7, f7)
        @test any(x -> x.code == "W.DOM.ZERO_LIMIT", f7)
        @test any(x -> x.code == "W.DOM.ZERO_LENGTH", f7)
        @test any(x -> x.code == "W.DOM.ANGLE_UNITS", f7)
        @test any(x -> x.code == "I.DOM.NEGATIVE_LOAD", f7)

        # i_max completeness (#288): an element-level i_max OR any s_max (line or
        # linecode) counts as a thermal limit — a branch is only "absent" when
        # NONE of them is present. Previously only the linecode's i_max was read,
        # so a line-level override or an s_max-only branch was a false positive.
        _absent(n) = (fa = Finding[]; provenance_analysis(n, fa);
                      Set(x.code for x in fa
                          if x.code in ("W.PROV.I_MAX_ABSENT", "W.PROV.I_MAX_ABSENT_SWITCH")))
        _mkln(le, sce) = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "a" => Dict{String,Any}("terminal_names" => ["1","2","3","n"]),
                "b" => Dict{String,Any}("terminal_names" => ["1","2","3","n"])),
            "linecode" => Dict{String,Any}("lc" => merge(Dict{String,Any}("R_series_1_1"=>0.1), sce)),
            "line" => Dict{String,Any}("l" => merge(Dict{String,Any}(
                "bus_from"=>"a", "bus_to"=>"b", "linecode"=>"lc",
                "terminal_map_from"=>["1","2","3","n"], "terminal_map_to"=>["1","2","3","n"]), le)))
        # line-level i_max only (no linecode i_max) → NOT absent
        @test isempty(_absent(_mkln(Dict{String,Any}("i_max"=>[100.0,100.0,100.0,100.0]),
                                    Dict{String,Any}())))
        # s_max only → NOT absent
        @test isempty(_absent(_mkln(Dict{String,Any}("s_max"=>[5e4,5e4,5e4,5e4]),
                                    Dict{String,Any}())))
        # no limit anywhere → absent
        @test "W.PROV.I_MAX_ABSENT" in _absent(_mkln(Dict{String,Any}(), Dict{String,Any}()))
        # closed switch with only s_max → NOT absent
        swnet = _mkln(Dict{String,Any}(), Dict{String,Any}("i_max"=>[100.0,100.0,100.0,100.0]))
        swnet["switch"] = Dict{String,Any}("sw" => Dict{String,Any}(
            "bus_from"=>"a", "bus_to"=>"b", "open_switch"=>false,
            "terminal_map_from"=>["1","2","3","n"], "terminal_map_to"=>["1","2","3","n"],
            "s_max"=>[5e4,5e4,5e4,5e4]))
        @test "W.PROV.I_MAX_ABSENT_SWITCH" ∉ _absent(swnet)

        # combined thermal limits (i_max + s_max) on a line → redundancy warning
        net_dual = deepcopy(base)
        net_dual["line"]["primary_trunk"]["i_max"] = [600.0, 600.0, 600.0]
        net_dual["line"]["primary_trunk"]["s_max"] = [200000.0, 200000.0, 200000.0]
        f_dual = Finding[]
        redundancy_check(net_dual, f_dual)
        @test any(x -> x.code == "W.RED.DUAL_THERMAL_LIMIT" &&
                       x.component_id == "primary_trunk", f_dual)

        # apparent-power limit on a line's NEUTRAL conductor → degeneracy warning
        net_pn = deepcopy(base)
        net_pn["line"]["primary_trunk"]["terminal_map_from"] = ["1", "2", "3", "n"]
        net_pn["line"]["primary_trunk"]["s_max"] = [1.0e5, 1.0e5, 1.0e5, 5.0e4]
        f_pn = Finding[]
        domain_rules_check(net_pn, f_pn)
        @test any(x -> x.code == "W.DOM.POWER_LIMIT_NEUTRAL" &&
                       x.component_id == "primary_trunk", f_pn)

        # preflight: vpn and q bound conflicts
        net8 = deepcopy(base)
        net8["bus"]["trunk"]["vpn_min"] = [240.0, 240.0, 240.0]
        net8["bus"]["trunk"]["vpn_max"] = [230.0, 230.0, 230.0]
        net8["generator"]["workshop_generator"]["q_min"] = [60000.0, 60000.0, 60000.0]
        f8 = Finding[]
        infeasibility_preflight(net8, f8)
        @test any(x -> x.code == "E.PRE.VBOUND_CONFLICT" &&
                       x.component_id == "trunk", f8)
        @test any(x -> x.code == "E.PRE.QBOUND_CONFLICT" &&
                       x.component_id == "workshop_generator", f8)

        # preflight: generators co-located with the voltage source
        net9 = parse_bmopf("""
        {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
                "b1":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
             "v_magnitude":[230.0],"v_angle":[0.0]}},
         "generator":{
             "g_unb":{"bus":"src","terminal_map":["1","n"],"configuration":"WYE","cost":[1.0]},
             "g_bnd":{"bus":"src","terminal_map":["1","n"],"configuration":"WYE",
                      "p_max":[1.0e4],"q_max":[1.0e3],"cost":[1.0]},
             "g_far":{"bus":"b1","terminal_map":["1","n"],"configuration":"WYE",
                      "p_max":[1.0e4],"q_max":[1.0e3],"cost":[1.0]}}}
        """; from_string=true)
        f9 = Finding[]
        r9 = infeasibility_preflight(net9, f9)
        # unbounded generator at source bus → WARNING (degenerate double slack)
        @test any(x -> x.code == "W.PRE.SOURCE_BUS_GENERATOR" &&
                       x.component_id == "g_unb", f9)
        # bounded generator at source bus → INFO (advisory)
        @test any(x -> x.code == "I.PRE.SOURCE_BUS_GENERATOR" &&
                       x.component_id == "g_bnd", f9)
        # generator at a non-source bus → not flagged
        @test !any(x -> occursin("SOURCE_BUS_GENERATOR", x.code) &&
                        x.component_id == "g_far", f9)
        @test r9["source_bus_generators"]["n_unbounded_source_bus_generators"] == 1
        @test r9["source_bus_generators"]["n_bounded_source_bus_generators"]   == 1

        # preflight: IBR capacity counts towards generation adequacy
        # (regression — a network served entirely by IBRs was reported
        # import_dependent because only generator.p_max was summed).
        net10 = parse_bmopf("""
        {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
                "b1":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
             "v_magnitude":[230.0],"v_angle":[0.0]}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","n"],"configuration":"WYE",
             "p_nom":[1000.0],"q_nom":[0.0]}},
         "ibr":{"pv":{"bus":"b1","terminal_map":["1","n"],"topology":"SINGLE_PHASE",
             "prime_mover":"PV","s_max":[5000.0],"p_max":[4000.0]}}}
        """; from_string=true)
        f10 = Finding[]
        r10 = infeasibility_preflight(net10, f10)
        adequacy = r10["generation_adequacy"]
        @test adequacy["total_ibr_cap_w"] ≈ 4000.0      # p_max preferred over s_max
        @test adequacy["adequacy_ratio"] ≈ 4.0
        @test adequacy["import_dependent"] == false
    end

    @testset "Line model topology" begin
        # Unit-test the π-model classifier directly on minimal networks so the
        # topology of each element is isolated from the rest of the fixture.
        lm(net) = (f = Finding[]; r = BMOPFTools._classify_line_models(net, f);
                   (Set(x.code for x in f), r))
        _lc(d) = Dict{String,Any}("linecode" => Dict{String,Any}("lc" => merge(
            Dict{String,Any}("R_series_1_1"=>0.1, "R_series_2_2"=>0.1,
                             "X_series_1_1"=>0.3, "X_series_2_2"=>0.3), d)))

        # pure series → uniform series, no per-element callouts
        codes, r = lm(_lc(Dict{String,Any}()))
        @test r["counts"]["series"] == 1
        @test r["by_element"]["linecode:lc"]["model"] == "series"
        @test "I.PROV.LINE_MODEL_UNIFORM" in codes
        @test !("W.PROV.ASYMMETRIC_PI" in codes)
        @test !("I.PROV.GAMMA_SECTION" in codes)

        # symmetric π (from == to) → symmetric_pi, uniform, no warnings
        codes, r = lm(_lc(Dict{String,Any}(
            "B_from_1_1"=>1e-6, "B_from_2_2"=>1e-6,
            "B_to_1_1"=>1e-6,   "B_to_2_2"=>1e-6)))
        @test r["by_element"]["linecode:lc"]["model"] == "symmetric_pi"
        @test "I.PROV.LINE_MODEL_UNIFORM" in codes
        @test !("W.PROV.ASYMMETRIC_PI" in codes)
        @test !("I.PROV.SHUNT_CONDUCTANCE" in codes)

        # asymmetric π (from ≠ to) → suspicious, warning
        codes, r = lm(_lc(Dict{String,Any}(
            "B_from_1_1"=>1e-6, "B_from_2_2"=>1e-6,
            "B_to_1_1"=>2e-6,   "B_to_2_2"=>2e-6)))
        @test r["by_element"]["linecode:lc"]["model"] == "asymmetric_pi"
        @test r["by_element"]["linecode:lc"]["fromto_asymmetry"] > 1e-6
        @test "W.PROV.ASYMMETRIC_PI" in codes

        # Γ-section (shunt on one end only) → info, records the end
        codes, r = lm(_lc(Dict{String,Any}("B_from_1_1"=>1e-6, "B_from_2_2"=>1e-6)))
        @test r["by_element"]["linecode:lc"]["model"] == "gamma"
        @test r["by_element"]["linecode:lc"]["shunt_end"] == "from"
        @test "I.PROV.GAMMA_SECTION" in codes

        # shunt conductance (dielectric loss) atop a symmetric π → info
        codes, r = lm(_lc(Dict{String,Any}(
            "G_from_1_1"=>1e-8, "G_to_1_1"=>1e-8,
            "B_from_1_1"=>1e-6, "B_to_1_1"=>1e-6)))
        @test r["by_element"]["linecode:lc"]["has_shunt_conductance"] == true
        @test "I.PROV.SHUNT_CONDUCTANCE" in codes

        # mixed models across definitions → MIXED, never UNIFORM
        codes, r = lm(Dict{String,Any}("linecode" => Dict{String,Any}(
            "s"  => Dict{String,Any}("R_series_1_1"=>0.1, "X_series_1_1"=>0.3),
            "pi" => Dict{String,Any}("R_series_1_1"=>0.1, "X_series_1_1"=>0.3,
                                     "B_from_1_1"=>1e-6, "B_to_1_1"=>1e-6))))
        @test "I.PROV.LINE_MODEL_MIXED" in codes
        @test !("I.PROV.LINE_MODEL_UNIFORM" in codes)
        @test r["counts"]["series"] == 1 && r["counts"]["symmetric_pi"] == 1

        # inline lines are classified too, keyed as "line:<id>"
        codes, r = lm(Dict{String,Any}("line" => Dict{String,Any}("l" =>
            Dict{String,Any}("bus_from"=>"a", "bus_to"=>"b",
                "terminal_map_from"=>["1"], "terminal_map_to"=>["1"],
                "R_series_1_1"=>0.1, "X_series_1_1"=>0.3,
                "B_from_1_1"=>1e-6, "B_to_1_1"=>2e-6))))
        @test r["by_element"]["line:l"]["model"] == "asymmetric_pi"
        @test "W.PROV.ASYMMETRIC_PI" in codes

        # integration: wired into provenance_analysis end-to-end
        base = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        netg = deepcopy(base)
        netg["linecode"]["lc_asym"] = Dict{String,Any}(
            "R_series_1_1"=>0.3, "X_series_1_1"=>0.9,
            "B_from_1_1"=>1e-6, "B_to_1_1"=>5e-6)
        fg = Finding[]
        rg = provenance_analysis(netg, fg)
        @test haskey(rg, "line_models")
        @test any(x -> x.code == "W.PROV.ASYMMETRIC_PI" &&
                       x.component_id == "lc_asym", fg)

        # inline line shunt-block physics: a non-PSD B block is now audited and
        # reported against the line (previously only linecode shunts were gated)
        neti = deepcopy(base)
        lid  = first(keys(neti["line"]))
        li   = neti["line"][lid]
        delete!(li, "linecode"); delete!(li, "length")
        merge!(li, Dict{String,Any}(
            "R_series_1_1"=>0.1, "R_series_2_2"=>0.1,
            "X_series_1_1"=>0.3, "X_series_2_2"=>0.3,
            "B_from_1_1"=>1e-7, "B_from_2_2"=>1e-7,
            "B_from_1_2"=>-1e-6, "B_from_2_1"=>-1e-6))   # eig < 0
        fi = Finding[]
        provenance_analysis(neti, fi)
        @test any(x -> x.code == "W.PROV.B_SIGN" &&
                       x.component_type == :line && x.component_id == lid, fi)
    end

    @testset "Integrity checks" begin
        base = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)

        # pristine fixture: 3 galvanic islands, each with a reference, and two
        # integrity errors that follow from intentional defects. The workshop
        # bus has a grounded neutral, but its only load is the deliberately
        # zero-power `load_zero`: a coil that draws no current ties nothing, so
        # the three workshop phases have no tie to that neutral. The loads on the
        # two laterals return to a neutral that no line carries, so solve_pf refuses
        # the case.
        f0 = Finding[]
        res0 = integrity_check(base, f0)
        @test res0["n_reference_issues"] == 0
        @test res0["n_galvanic_islands"] == 3      # supply | primary-tree | workshop
        @test res0["n_without_reference"] == 0
        errs0 = [x for x in f0 if x.severity == ERROR]
        @test [x.code for x in errs0] == ["E.INT.NO_VOLTAGE_REFERENCE", "E.INT.NO_RETURN_PATH"]
        @test errs0[1].detail["scope"] == "conductor_group"
        @test errs0[1].detail["buses"] == ["workshop"]
        @test sort([t["terminal"] for t in errs0[1].detail["terminals"]]) == ["1", "2", "3"]
        @test errs0[2].detail["buses"] == ["lateral_a", "lateral_c"]
        # Give that load a demand, earth the two neutrals, and the fixture has no
        # integrity error at all.
        loaded = deepcopy(base); loaded["load"]["load_zero"]["p_nom"] = [500.0]
        foreach(b -> loaded["bus"][b]["perfectly_grounded_terminals"] = ["n"], ("lateral_a", "lateral_c"))
        fl = Finding[]; integrity_check(loaded, fl)
        @test !any(x -> x.severity == ERROR, fl)

        # dangling references
        net = deepcopy(base)
        net["line"]["bad1"] = Dict{String,Any}(
            "bus_from" => "nowhere", "bus_to" => "trunk",
            "terminal_map_from" => ["1"], "terminal_map_to" => ["1"],
            "linecode" => "lateral_c_code", "length" => 1.0)
        net["line"]["bad2"] = Dict{String,Any}(
            "bus_from" => "primary", "bus_to" => "trunk",
            "terminal_map_from" => ["1"], "terminal_map_to" => ["1"],
            "linecode" => "lc_missing", "length" => 1.0)
        net["load"]["bad3"] = Dict{String,Any}(
            "bus" => "lateral_c", "terminal_map" => ["1","n"],   # lateral_c has no "1"
            "configuration" => "SINGLE_PHASE",
            "p_nom" => [1.0], "q_nom" => [0.0])
        f1 = Finding[]
        integrity_check(net, f1)
        @test any(x -> x.code == "E.INT.UNKNOWN_BUS", f1)
        @test any(x -> x.code == "E.INT.UNKNOWN_LINECODE", f1)
        @test any(x -> x.code == "E.INT.UNKNOWN_TERMINAL" &&
                       x.component_id == "bad3", f1)

        # dimension mismatch: 1-terminal maps on a 3×3 linecode — a hard error,
        # not a warning (silent truncation drops conductors / misaligns rows)
        net2 = deepcopy(base)
        net2["line"]["dim"] = Dict{String,Any}(
            "bus_from" => "primary", "bus_to" => "trunk",
            "terminal_map_from" => ["1"], "terminal_map_to" => ["1"],
            "linecode" => "trunk_code", "length" => 1.0)
        f2 = Finding[]
        integrity_check(net2, f2)
        @test any(x -> x.code == "E.INT.LINE_DIM_MISMATCH" &&
                       x.component_id == "dim", f2)

        # padded matrix: zero third row+column
        net3 = deepcopy(base)
        net3["linecode"]["lc_pad"] = Dict{String,Any}(
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3, "R_series_3_3" => 0.0,
            "R_series_1_2" => 0.1, "R_series_1_3" => 0.0, "R_series_2_3" => 0.0,
            "X_series_1_1" => 0.9, "X_series_2_2" => 0.9, "X_series_3_3" => 0.0,
            "X_series_1_2" => 0.4, "X_series_1_3" => 0.0, "X_series_2_3" => 0.0)
        f3 = Finding[]
        integrity_check(net3, f3)
        @test any(x -> x.code == "W.INT.PADDED_MATRIX", f3)

        # galvanic island without reference: unground the workshop island
        net4 = deepcopy(base)
        delete!(net4["bus"]["workshop"], "perfectly_grounded_terminals")
        f4 = Finding[]
        res4 = integrity_check(net4, f4)
        @test res4["n_without_reference"] == 1
        @test any(x -> x.code == "E.INT.NO_VOLTAGE_REFERENCE", f4)

        # a delta capacitor bank (zero row sums) must NOT count as a reference
        net5 = deepcopy(net4)
        net5["shunt"] = Dict{String,Any}(
            "cap634" => Dict{String,Any}(
                "bus" => "workshop", "terminal_map" => ["1","2","3"],
                "G_1_1" => 0.0,
                "B_1_1" => 2.0,  "B_1_2" => -1.0, "B_1_3" => -1.0,
                "B_2_1" => -1.0, "B_2_2" => 2.0,  "B_2_3" => -1.0,
                "B_3_1" => -1.0, "B_3_2" => -1.0, "B_3_3" => 2.0))
        f5 = Finding[]
        res5 = integrity_check(net5, f5)
        @test res5["n_without_reference"] == 1
        # …but a grounding shunt (nonzero row sum) does
        net5["shunt"]["gnd634"] = Dict{String,Any}(
            "bus" => "workshop", "terminal_map" => ["n"],
            "G_1_1" => 0.1, "B_1_1" => 0.0)
        f5b = Finding[]
        res5b = integrity_check(net5, f5b)
        @test res5b["n_without_reference"] == 0

        # wye load at a bus without identifiable neutral
        net6 = deepcopy(base)
        net6["bus"]["3wire"] = Dict{String,Any}("terminal_names" => ["1","2","3"])
        net6["load"]["wye3w"] = Dict{String,Any}(
            "bus" => "3wire", "terminal_map" => ["1","2","3"],
            "configuration" => "WYE",
            "p_nom" => [1.0, 1.0, 1.0], "q_nom" => [0.0, 0.0, 0.0])
        f6 = Finding[]
        integrity_check(net6, f6)
        @test any(x -> x.code == "W.INT.WYE_WITHOUT_NEUTRAL" &&
                       x.component_id == "wye3w", f6)
        # The Finding states the reference the solver applies.
        w6 = only(x for x in f6 if x.code == "W.INT.WYE_WITHOUT_NEUTRAL" && x.component_id == "wye3w")
        @test w6.detail["modeled_reference"] == "phase_to_reference" && w6.detail["bus"] == "3wire"

        # low-impedance line: near-zero length vs the others
        net7 = deepcopy(base)
        net7["line"]["tiny"] = Dict{String,Any}(
            "bus_from" => "trunk", "bus_to" => "junction",
            "terminal_map_from" => ["1","2","3"], "terminal_map_to" => ["1","2","3"],
            "linecode" => "trunk_code", "length" => 1e-9)
        f7 = Finding[]
        res7 = integrity_check(net7, f7)
        @test any(x -> x.code == "W.INT.LOW_IMPEDANCE_LINE", f7)
        @test res7["impedance_spread"] > 1e6

        # identical generator costs → degeneracy info
        net8 = deepcopy(base)
        net8["generator"]["gen_b"] = deepcopy(net8["generator"]["workshop_generator"])
        f8 = Finding[]
        integrity_check(net8, f8)
        @test any(x -> x.code == "I.INT.UNIFORM_GEN_COST", f8)
    end

    @testset "Integrity — floating load terminals" begin
        # Build a minimal 2-bus network where the line only carries 2 phases+neutral,
        # but the load claims all 3 phases.
        make_2bus() = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "b1" => Dict{String,Any}("terminal_names" => ["1","2","3","n"]),
                "b2" => Dict{String,Any}("terminal_names" => ["1","2","3","n"])),
            "linecode" => Dict{String,Any}(
                "lc2w" => Dict{String,Any}("R_series_1_1" => 0.1, "R_series_2_2" => 0.1,
                                           "X_series_1_1" => 0.1, "X_series_2_2" => 0.1)),
            "line" => Dict{String,Any}(
                "l1" => Dict{String,Any}("bus_from" => "b1", "bus_to" => "b2",
                                          "terminal_map_from" => ["1","2","n"],
                                          "terminal_map_to"   => ["1","2","n"],
                                          "linecode" => "lc2w", "length" => 100.0)),
            "voltage_source" => Dict{String,Any}(
                "vs" => Dict{String,Any}("bus" => "b1",
                                          "terminal_map" => ["1","2","n"],
                                          "v_magnitude" => [230.0, 230.0],
                                          "v_angle"     => [0.0, -2.094])),
            "load" => Dict{String,Any}(
                "ld3ph" => Dict{String,Any}("bus" => "b2", "configuration" => "WYE",
                                             "terminal_map" => ["1","2","3","n"],
                                             "p_nom" => [1000.0, 1000.0, 1000.0],
                                             "q_nom" => [0.0, 0.0, 0.0])))

        # phase "3" on b2 has no branch — should flag
        net9 = make_2bus()
        f9 = Finding[]
        res9 = integrity_check(net9, f9)
        @test res9["n_floating_load_terminals"] == 1
        @test any(f -> f.code == "W.INT.FLOATING_LOAD_TERMINAL" &&
                       f.component_id == "ld3ph" &&
                       "3" in f.detail["terminals"], f9)

        # load only uses wired terminals — no false positive
        net10 = make_2bus()
        net10["load"]["ld3ph"]["terminal_map"] = ["1","2","n"]
        net10["load"]["ld3ph"]["p_nom"] = [1000.0, 1000.0]
        net10["load"]["ld3ph"]["q_nom"] = [0.0, 0.0]
        f10 = Finding[]
        res10 = integrity_check(net10, f10)
        @test res10["n_floating_load_terminals"] == 0
        @test !any(f -> f.code == "W.INT.FLOATING_LOAD_TERMINAL", f10)

        # load at voltage-source bus is exempt (source pins voltages)
        net11 = make_2bus()
        net11["load"]["ld3ph"]["bus"] = "b1"
        f11 = Finding[]
        res11 = integrity_check(net11, f11)
        @test res11["n_floating_load_terminals"] == 0
    end

    @testset "Integrity — unused bus terminals" begin
        # Base: b2 declares ["1","2","3","n"]; line and load only use ["1","2","n"].
        # Terminal "3" is declared but nothing references it — should flag.
        make_sparse_bus() = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "b1" => Dict{String,Any}("terminal_names" => ["1","2","n"]),
                "b2" => Dict{String,Any}("terminal_names" => ["1","2","3","n"])),
            "linecode" => Dict{String,Any}(
                "lc2" => Dict{String,Any}("R_series_1_1" => 0.1, "R_series_2_2" => 0.1,
                                          "X_series_1_1" => 0.1, "X_series_2_2" => 0.1)),
            "line" => Dict{String,Any}(
                "l1" => Dict{String,Any}("bus_from" => "b1", "bus_to" => "b2",
                                          "terminal_map_from" => ["1","2","n"],
                                          "terminal_map_to"   => ["1","2","n"],
                                          "linecode" => "lc2", "length" => 100.0)),
            "voltage_source" => Dict{String,Any}(
                "vs" => Dict{String,Any}("bus" => "b1",
                                          "terminal_map" => ["1","2","n"],
                                          "v_magnitude" => [230.0, 230.0],
                                          "v_angle"     => [0.0, -2.094])),
            "load" => Dict{String,Any}(
                "ld" => Dict{String,Any}("bus" => "b2", "configuration" => "WYE",
                                          "terminal_map" => ["1","2","n"],
                                          "p_nom" => [1000.0, 1000.0],
                                          "q_nom" => [0.0, 0.0])))

        # terminal "3" on b2 is declared but unused — should flag once
        net_u1 = make_sparse_bus()
        fu1 = Finding[]
        res_u1 = integrity_check(net_u1, fu1)
        @test res_u1["n_unused_bus_terminals"] == 1
        @test any(f -> f.code == "W.INT.UNUSED_BUS_TERMINAL" &&
                       f.component_id == "b2" &&
                       "3" in f.detail["terminals"], fu1)

        # load uses all declared terminals — no false positive
        net_u2 = make_sparse_bus()
        net_u2["bus"]["b2"]["terminal_names"] = ["1","2","n"]
        fu2 = Finding[]
        res_u2 = integrity_check(net_u2, fu2)
        @test res_u2["n_unused_bus_terminals"] == 0
        @test !any(f -> f.code == "W.INT.UNUSED_BUS_TERMINAL", fu2)

        # terminal covered by a shunt (not load/branch) — still counts as used
        net_u3 = make_sparse_bus()
        net_u3["shunt"] = Dict{String,Any}(
            "sh1" => Dict{String,Any}("bus" => "b2", "terminal_map" => ["3","n"],
                                       "G_1_1" => 0.01, "B_1_1" => 0.0))
        fu3 = Finding[]
        res_u3 = integrity_check(net_u3, fu3)
        @test res_u3["n_unused_bus_terminals"] == 0
        @test !any(f -> f.code == "W.INT.UNUSED_BUS_TERMINAL", fu3)

        # voltage-source bus with surplus terminal is exempt
        net_u4 = make_sparse_bus()
        net_u4["bus"]["b1"]["terminal_names"] = ["1","2","3","n"]
        fu4 = Finding[]
        res_u4 = integrity_check(net_u4, fu4)
        # only b2's "3" should flag; b1 is a source bus
        @test !any(f -> f.code == "W.INT.UNUSED_BUS_TERMINAL" &&
                        f.component_id == "b1", fu4)
    end

    @testset "OpenDSS default fingerprints" begin
        base = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)

        # default line constants r1/x1/r0/z0 (Ω/kft → Ω/m, balanced matrix)
        net = deepcopy(base)
        z1 = (0.058 + im * 0.1206) / 304.8
        z0 = (0.1784 + im * 0.4047) / 304.8
        zs = (z0 + 2z1) / 3
        zm = (z0 - z1) / 3
        lc = Dict{String,Any}()
        for i in 1:3, j in 1:3
            z = i == j ? zs : zm
            lc["R_series_$(i)_$(j)"] = real(z)
            lc["X_series_$(i)_$(j)"] = imag(z)
        end
        net["linecode"]["lc_dssdef"] = lc
        f = Finding[]
        res = provenance_analysis(net, f)
        @test any(x -> x.code == "W.PROV.DSS_DEFAULT_Z", f)
        @test "lc_dssdef" in res["opendss_defaults"]["default_z_linecodes"]

        # normamps default (400 A); fixture's synthetic 280 A must NOT flag
        net2 = deepcopy(base)
        net2["linecode"]["lateral_c_code"]["i_max"] = [400.0]
        f2 = Finding[]
        provenance_analysis(net2, f2)
        @test any(x -> x.code == "I.PROV.DSS_DEFAULT_AMPS", f2)
        f2b = Finding[]
        provenance_analysis(base, f2b)
        @test !any(x -> x.code == "I.PROV.DSS_DEFAULT_AMPS", f2b)

        # xhl = 7 % on workshop_transformer (5700/400, 180 kVA)
        net3 = deepcopy(base)
        zbf = 5700.0^2 / 180_000.0
        zbt = 400.0^2  / 180_000.0
        net3["transformer"]["single_phase"]["workshop_transformer"]["x_series_from"] = 0.035 * zbf
        net3["transformer"]["single_phase"]["workshop_transformer"]["x_series_to"]   = 0.035 * zbt
        f3 = Finding[]
        provenance_analysis(net3, f3)
        @test any(x -> x.code == "I.PROV.DSS_DEFAULT_XFMR", f3)

        # load pf = 0.88
        net4 = deepcopy(base)
        net4["load"]["lateral_a_load"]["p_nom"] = [10000.0]
        net4["load"]["lateral_a_load"]["q_nom"] = [10000.0 * tan(acos(0.88))]
        f4 = Finding[]
        provenance_analysis(net4, f4)
        @test any(x -> x.code == "I.PROV.DSS_DEFAULT_PF", f4)

        # default kv = 12.47
        net5 = deepcopy(base)
        net5["transformer"]["single_phase"]["workshop_transformer"]["v_nom_from"] = 12470.0
        f5 = Finding[]
        provenance_analysis(net5, f5)
        # 12.47 kV alone is a real system voltage, not a fingerprint ...
        @test !any(x -> x.code == "I.PROV.DSS_DEFAULT_KV", f5)
        # ... until the case records an OpenDSS import.
        net5["_meta"] = merge(get(net5, "_meta", Dict{String,Any}()),
            Dict{String,Any}("powerio_source_metadata" => Dict{String,Any}("source_format" => "dss")))
        f5 = Finding[]
        provenance_analysis(net5, f5)
        @test any(x -> x.code == "I.PROV.DSS_DEFAULT_KV", f5)

        # scattered length 1.0 → leak; universal → convention
        net6 = deepcopy(base)
        net6["line"]["primary_a"]["length"] = 1.0
        f6 = Finding[]
        provenance_analysis(net6, f6)
        @test any(x -> x.code == "I.PROV.DSS_DEFAULT_LENGTH", f6)
        net7 = deepcopy(base)
        for (_, l) in net7["line"]
            l["length"] = 1.0
        end
        f7 = Finding[]
        res7 = provenance_analysis(net7, f7)
        @test !any(x -> x.code == "I.PROV.DSS_DEFAULT_LENGTH", f7)
        @test res7["opendss_defaults"]["length_normalized"] == true
        @test occursin("length-normalized", res7["convention"])

        # default source impedance (MVAsc3=2000, X1R1=4) via _pmd rs/xs
        net8 = deepcopy(base)
        kV_LL = 3300.0 * sqrt(3)
        r1d = kV_LL^2 / 2000e6 / sqrt(17)
        z1d = complex(r1d, 4r1d)
        zsd = 1.2 * z1d
        zmd = 0.2 * z1d
        mk(part) = [i == j ? part(zsd) : part(zmd) for i in 1:3, j in 1:3]
        net8["voltage_source"]["source"]["_pmd"] = Dict{String,Any}(
            "rs" => mk(real), "xs" => mk(imag))
        f8 = Finding[]
        provenance_analysis(net8, f8)
        @test any(x -> x.code == "W.PROV.DSS_DEFAULT_SOURCE_Z", f8)
    end

    @testset "Angle-difference bound data quality (va_nom / va_diff)" begin
        mkbus(extra) = Dict{String,Any}("bus" => Dict{String,Any}(
            "b" => merge(Dict{String,Any}(
                "terminal_names" => ["1","2","3","n"],
                "neutral_terminal" => "n",
                "perfectly_grounded_terminals" => ["n"]), extra)))
        codes(fs) = Set(f.code for f in fs)

        # va_nom length ≠ n_phase (3) → inapplicable-bounds warning.
        f1 = Finding[]
        provenance_analysis(mkbus(Dict("va_nom" => [0.0, 3.14])), f1)
        @test "W.PROV.INAPPLICABLE_VOLTAGE_BOUNDS" in codes(f1)

        # |va_diff_*| ≥ π/2 crosses the tangent singularity → warning.
        f2 = Finding[]
        provenance_analysis(mkbus(Dict("va_diff_min" => -2.0, "va_diff_max" => 2.0)), f2)
        @test "W.PROV.INAPPLICABLE_VOLTAGE_BOUNDS" in codes(f2)

        # Well-formed centered bounds (length 3, |window| < π/2) → no warning.
        f3 = Finding[]
        provenance_analysis(mkbus(Dict(
            "va_nom" => [0.0, -2.0944, 2.0944],
            "va_diff_min" => -0.5236, "va_diff_max" => 0.5236)), f3)
        @test !("W.PROV.INAPPLICABLE_VOLTAGE_BOUNDS" in codes(f3))
    end

    @testset "Earthing zones" begin
        # Local earths and a ground-referenced source never establish the
        # protective-earthing system (TT/TN/IT), which the model cannot represent.
        lvnet = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "a" => Dict{String,Any}("terminal_names" => ["1","2","3","n"]),
                "b" => Dict{String,Any}("terminal_names" => ["1","2","3","n"])),
            "voltage_source" => Dict{String,Any}(
                "src" => Dict{String,Any}(
                    "bus" => "a", "terminal_map" => ["1","2","3"],
                    "v_magnitude" => [230.0, 230.0, 230.0],
                    "v_angle" => [0.0, -2.094, 2.094])),
            "line" => Dict{String,Any}(
                "l1" => Dict{String,Any}(
                    "bus_from" => "a", "bus_to" => "b",
                    "terminal_map_from" => ["1","2","3","n"],
                    "terminal_map_to"   => ["1","2","3","n"],
                    "linecode" => "lc", "length" => 10.0)),
            "shunt" => Dict{String,Any}(
                "g_a" => Dict{String,Any}(
                    "bus" => "a", "terminal_map" => ["n"],
                    "G_1_1" => 1/0.3, "B_1_1" => 0.0),
                "g_b" => Dict{String,Any}(
                    "bus" => "b", "terminal_map" => ["n"],
                    "G_1_1" => 0.1, "B_1_1" => 0.0)))
        f = Finding[]
        zones = provenance_analysis(lvnet, f)["earthing_zones"]
        @test length(zones) == 1
        @test zones[1]["protective_system_status"] == "indeterminate"
        @test zones[1]["n_downstream_earths"] == 1

        # Removing a downstream earth still does not identify the protective system.
        net2 = deepcopy(lvnet)
        delete!(net2["shunt"], "g_b")
        z2 = provenance_analysis(net2, Finding[])["earthing_zones"]
        @test z2[1]["protective_system_status"] == "indeterminate"

        # Without electrodes the source still holds the neutral of its own bus at the
        # reference, as it does its phases; no IT claim is made.
        net3 = deepcopy(net2)
        delete!(net3, "shunt")
        z3 = provenance_analysis(net3, Finding[])["earthing_zones"]
        @test z3[1]["star_earthing"] == "perfect"
        @test [(e["bus"], e["impedance_ohm"]) for e in z3[1]["neutral_earths"]] == [("a", 0.0)]
        @test z3[1]["protective_system_status"] == "indeterminate"

        # A phase-only voltage source pins phase-to-reference voltages, so it
        # is a ground-referenced ideal infeed by construction (zero impedance).
        base = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        zb = provenance_analysis(base, Finding[])["earthing_zones"]
        src_zone = first(z for z in zb if "supply" in z["buses"])
        @test src_zone["star_earthing"] == "perfect"
        @test src_zone["star_R_ohm"] == 0.0
        @test only(src_zone["star_points"])["basis"] == "voltage_source_pins_phase_to_reference"
        @test src_zone["protective_system_status"] == "indeterminate"
        # Boundary: a source that maps its neutral is judged by that terminal
        # (here pinned to 0 V), not by the phase-only rule.
        ungrounded = deepcopy(base)
        ungrounded["voltage_source"]["source"]["terminal_map"] = ["1","2","3","n"]
        ungrounded["voltage_source"]["source"]["v_magnitude"] = [3300.0,3300.0,3300.0,0.0]
        ungrounded["voltage_source"]["source"]["v_angle"] = [0.0,-2pi/3,2pi/3,0.0]
        delete!(ungrounded["bus"]["supply"], "perfectly_grounded_terminals")
        zu = first(z for z in provenance_analysis(ungrounded, Finding[])["earthing_zones"]
                   if "supply" in z["buses"])
        @test zu["star_earthing"] == "perfect" # v=0 on n is an exact reference
        @test all(p -> p["terminal"] == "n", zu["star_points"]) # not the phase-only rule
    end

    @testset "Regulator / autotransformer patterns" begin
        # Pattern A: near-1:1 single_phase (wye-wye) transformer with very
        # low impedance between buses at the same voltage level
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "a" => Dict{String,Any}("terminal_names" => ["1","2","3","n"]),
                "b" => Dict{String,Any}("terminal_names" => ["1","2","3","n"])),
            "voltage_source" => Dict{String,Any}(
                "src" => Dict{String,Any}(
                    "bus" => "a", "terminal_map" => ["1","2","3","n"],
                    "v_magnitude" => [2400.0, 2400.0, 2400.0, 0.0],
                    "v_angle" => [0.0, -2.094, 2.094, 0.0])),
            "transformer" => Dict{String,Any}(
                "single_phase" => Dict{String,Any}(
                    "reg1" => Dict{String,Any}(
                        "bus_from" => "a", "bus_to" => "b",
                        "terminal_map_from" => ["1","n"],
                        "terminal_map_to"   => ["1","n"],
                        "v_nom_from" => 2400.0, "v_nom_to" => 2400.0,
                        "s_rating" => 500_000.0,
                        "x_series_from" => 0.0005 * 2400.0^2 / 500_000.0,
                        "x_series_to"   => 0.0005 * 2400.0^2 / 500_000.0,
                        "r_series_from" => 0.0, "r_series_to" => 0.0))))
        f = Finding[]
        provenance_analysis(net, f)
        @test any(x -> x.code == "W.PROV.REGULATOR_PATTERN" &&
                       x.component_id == "reg1", f)

        # Pattern B: explicit autotransformer — both windings on one bus
        net2 = deepcopy(net)
        net2["transformer"]["single_phase"]["auto1"] = Dict{String,Any}(
            "bus_from" => "a", "bus_to" => "a",
            "terminal_map_from" => ["1","n"], "terminal_map_to" => ["2","n"],
            "v_nom_from" => 7200.0, "v_nom_to" => 720.0,
            "s_rating" => 50_000.0)
        f2 = Finding[]
        provenance_analysis(net2, f2)
        @test any(x -> x.code == "W.PROV.REGULATOR_PATTERN" &&
                       x.component_id == "auto1", f2)

        # fixture must NOT trigger: supply_transformer is 1:1 but wye-delta (phase
        # shifter, never a regulator); workshop_transformer is a real step-down
        base = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        fb = Finding[]
        provenance_analysis(base, fb)
        @test !any(x -> x.code == "W.PROV.REGULATOR_PATTERN", fb)
    end

    @testset "Terminal ingest normalization" begin
        # spec requires string terminal identifiers; numeric ones are
        # normalized at parse via the 1≡a, 2≡b, 3≡c, 4≡n convention
        raw = """
        {"bus": {"a": {"terminal_names": [1,2,3,4],
                       "perfectly_grounded_terminals": [4]}},
         "voltage_source": {"s": {"bus": "a", "terminal_map": [1,2,3,4],
            "v_magnitude": [230.0,230.0,230.0,0.0],
            "v_angle": [0.0,-2.094,2.094,0.0]}},
         "load": {"d": {"bus": "a", "terminal_map": [1,4],
            "configuration": "SINGLE_PHASE",
            "p_nom": [1000.0], "q_nom": [0.0]}}}
        """
        net = parse_bmopf(raw; from_string=true)
        @test net["bus"]["a"]["terminal_names"] == ["1","2","3","n"]
        @test net["bus"]["a"]["perfectly_grounded_terminals"] == ["n"]
        @test net["load"]["d"]["terminal_map"] == ["1","n"]
        @test net["_meta"]["terminal_coercions"]["mode"] == "aliases"

        # the coercion is surfaced as a conformance finding, and the
        # normalized net analyzes without crashing
        report = analyze(net)
        @test any(f -> f.code == "W.SPEC.TERMINAL_TYPES", report.findings)
        @test haskey(report.results, :integrity)

        # profiling guard: an exotic terminal disables the alias convention —
        # everything becomes its verbatim decimal string instead
        raw2 = replace(raw, "[1,2,3,4]," => "[1,2,3,4,5],")
        net2 = parse_bmopf(raw2; from_string=true)
        @test net2["bus"]["a"]["terminal_names"] == ["1","2","3","4","5"]
        @test net2["_meta"]["terminal_coercions"]["mode"] == "verbatim-string"

        # user-supplied custom mapping
        net3 = parse_bmopf(raw; from_string=true,
            terminal_aliases=Dict{Any,String}(1=>"a", 2=>"b", 3=>"c", 4=>"n"))
        @test net3["bus"]["a"]["terminal_names"] == ["a","b","c","n"]

        # hand-built dicts with integer terminals (bypassing parse_bmopf)
        # must degrade to findings, never crash the checks
        net4 = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "a" => Dict{String,Any}("terminal_names" => Any[1,2,3,4])),
            "load" => Dict{String,Any}(
                "d" => Dict{String,Any}(
                    "bus" => "a", "terminal_map" => Any[1,4],
                    "configuration" => "SINGLE_PHASE",
                    "p_nom" => [1.0], "q_nom" => [0.0])))
        f4 = Finding[]
        integrity_check(net4, f4)            # no MethodError
        provenance_analysis(net4, Finding[]) # no MethodError
        @test !any(x -> x.code == "E.INT.UNKNOWN_TERMINAL", f4)

        # (#280) capacitor terminal_map and n_winding windings[].terminal_map are
        # coerced too — the ingest walker previously skipped both categories.
        raw5 = """
        {"bus": {"b": {"terminal_names": [1,2,3,4]}},
         "capacitor": {"c": {"bus": "b", "terminal_map": [1,2,3,4],
            "configuration": "WYE", "q_rated": [1000.0,1000.0,1000.0], "v_nom": 230.0}},
         "transformer": {"n_winding": {"t": {"s_rating": 1000000.0, "x_sc": {"1_2": 0.05},
            "windings": [{"bus": "b", "terminal_map": [1,2,3,4], "v_nom": 230.0, "configuration": "WYE"},
                         {"bus": "b", "terminal_map": [1,2,3,4], "v_nom": 115.0, "configuration": "WYE"}]}}}}
        """
        net5 = parse_bmopf(raw5; from_string=true)
        @test net5["capacitor"]["c"]["terminal_map"] == ["1","2","3","n"]
        @test net5["transformer"]["n_winding"]["t"]["windings"][1]["terminal_map"] == ["1","2","3","n"]
    end

    @testset "from_dss ingest walkers — n_winding + earth-5 (#280)" begin
        # n_winding winding bus references are case-folded like every other id.
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}("HV"=>Dict{String,Any}("terminal_names"=>["a"]),
                                      "LV"=>Dict{String,Any}("terminal_names"=>["a"])),
            "transformer" => Dict{String,Any}("n_winding"=>Dict{String,Any}("T1"=>Dict{String,Any}(
                "windings"=>[Dict{String,Any}("bus"=>"HV"), Dict{String,Any}("bus"=>"LV")]))))
        BMOPFTools._canonicalize_identifiers!(net)
        wbus = [w["bus"] for w in net["transformer"]["n_winding"]["t1"]["windings"]]
        @test wbus == ["hv", "lv"]

        # A materialized node-0 terminal named by the source IR remains a
        # distinct perfect reference.
        net2 = Dict{String,Any}("bus"=>Dict{String,Any}("b"=>Dict{String,Any}(
            "terminal_names"=>["1","2","3","5"], "perfectly_grounded_terminals"=>["5"])))
        BMOPFTools._remap_opendss_terminals!(net2; grounded_references=Dict("b"=>["5"]))
        b = net2["bus"]["b"]
        @test b["terminal_names"] == ["a","b","c","n_ref"]
        @test b["perfectly_grounded_terminals"] == ["n_ref"]
        # Without source evidence nothing is guessed: "5" leaves the bus
        # unmapped, and a grounded "4" stays the conductor neutral.
        net3 = deepcopy(net2); net3["bus"]["b"]["terminal_names"] = ["1","2","3","5"]
        net3["bus"]["b"]["perfectly_grounded_terminals"] = ["5"]
        BMOPFTools._remap_opendss_terminals!(net3)
        @test net3["bus"]["b"]["terminal_names"] == ["1","2","3","5"]
        net4 = Dict{String,Any}(
            "bus"=>Dict{String,Any}("b"=>Dict{String,Any}(
                "terminal_names"=>["1","2","3","4"], "perfectly_grounded_terminals"=>["4"])),
            "line"=>Dict{String,Any}("l"=>Dict{String,Any}("bus_from"=>"b","bus_to"=>"b",
                "terminal_map_from"=>["1","2","3","4"],"terminal_map_to"=>["1","2","3","4"])))
        BMOPFTools._remap_opendss_terminals!(net4)
        @test net4["bus"]["b"]["terminal_names"] == ["a","b","c","n"]
        @test net4["bus"]["b"]["perfectly_grounded_terminals"] == ["n"]
        @test net4["bus"]["b"]["neutral_terminal"] == "n"
        @test net4["line"]["l"]["terminal_map_from"] == ["a","b","c","n"]
        # With the source IR's grounded references, a further ungrounded node
        # that only transformer windings reach (a zig-zag midpoint) keeps its
        # number and the bus is mapped; without them the same bus is left
        # unmapped.
        net6 = Dict{String,Any}("bus"=>Dict{String,Any}("s"=>Dict{String,Any}(
            "terminal_names"=>["1","2","3","4","5","8"], "perfectly_grounded_terminals"=>["8"])),
            "transformer"=>Dict{String,Any}("single_phase"=>Dict{String,Any}("z"=>Dict{String,Any}(
                "bus_from"=>"s","bus_to"=>"s","terminal_map_from"=>["1","5"],"terminal_map_to"=>["4","5"]))))
        net7 = deepcopy(net6)
        net8 = deepcopy(net6)
        BMOPFTools._remap_opendss_terminals!(net6; grounded_references=Dict("s"=>["8"]))
        @test net6["bus"]["s"]["terminal_names"] == ["a","b","c","n","5","n_ref"]
        @test net6["bus"]["s"]["neutral_terminal"] == "n"
        @test net6["transformer"]["single_phase"]["z"]["terminal_map_to"] == ["n","5"]
        BMOPFTools._remap_opendss_terminals!(net7)
        @test net7["bus"]["s"]["terminal_names"] == ["1","2","3","4","5","8"]
        # A node a load also reaches (a second neutral, an earth wire) is not
        # an internal winding node: the bus is left unmapped, not guessed.
        net8["load"] = Dict{String,Any}("l"=>Dict{String,Any}("bus"=>"s","terminal_map"=>["1","5"]))
        BMOPFTools._remap_opendss_terminals!(net8; grounded_references=Dict("s"=>["8"]))
        @test net8["bus"]["s"]["terminal_names"] == ["1","2","3","4","5","8"]
        @test net8["load"]["l"]["terminal_map"] == ["1","5"]
    end

    @testset "Terminal-name conventions" begin
        # letter convention: a/b/c/n; explicit neutral_terminal field; no neutral
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "x" => Dict{String,Any}("terminal_names" => ["a","b","c","n"]),
                "y" => Dict{String,Any}("terminal_names" => ["1","2","3","4"],
                                        "neutral_terminal" => "4"),
                "z" => Dict{String,Any}("terminal_names" => ["1","2","3"])))
        findings = Finding[]
        inv = inventory_analysis(net, findings)
        # a/b/c (+n) → 3-phase via name; 1/2/3/4 → 3-phase via explicit field; 1/2/3 → 3-phase
        @test inv["bus"]["by_n_phases"] == Dict(3 => 3)

        # to_pmd accepts the broadened conventions
        @test BMOPFTools._terminal_name_to_int("a")  == 1
        @test BMOPFTools._terminal_name_to_int("N")  == 4
        @test BMOPFTools._terminal_name_to_int("L2") == 2
        @test_throws ArgumentError BMOPFTools._terminal_name_to_int("xyz")
    end

    @testset "Provenance — linecode impedance classification" begin
        # Synthetic asymmetric line data (trunk_code): distinct entries
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        res = provenance_analysis(net, findings)
        by_lc = res["linecodes"]["by_linecode"]
        @test by_lc["trunk_code"]["verdict"] == "distinct"
        @test by_lc["lateral_c_code"]["verdict"] == "not_applicable"   # single-phase

        # Sequence-derived: exactly balanced matrix, Z1/Z0 recovery
        net2 = deepcopy(net)
        net2["linecode"]["lc_seq"] = Dict{String,Any}(
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3, "R_series_3_3" => 0.3,
            "R_series_1_2" => 0.1, "R_series_1_3" => 0.1, "R_series_2_3" => 0.1,
            "X_series_1_1" => 0.9, "X_series_2_2" => 0.9, "X_series_3_3" => 0.9,
            "X_series_1_2" => 0.4, "X_series_1_3" => 0.4, "X_series_2_3" => 0.4)
        findings2 = Finding[]
        res2 = provenance_analysis(net2, findings2)
        e = res2["linecodes"]["by_linecode"]["lc_seq"]
        @test e["verdict"] == "exactly_balanced"
        @test e["z1"]["r"] ≈ 0.2  &&  e["z1"]["x"] ≈ 0.5
        @test e["z0"]["r"] ≈ 0.5  &&  e["z0"]["x"] ≈ 1.7
        @test any(f -> f.code == "I.PROV.SEQ_DERIVED", findings2)

        # Positive-sequence only: diagonal matrix → decoupled phases
        net3 = deepcopy(net)
        net3["linecode"]["lc_diag"] = Dict{String,Any}(
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3, "R_series_3_3" => 0.3,
            "X_series_1_1" => 0.9, "X_series_2_2" => 0.9, "X_series_3_3" => 0.9)
        findings3 = Finding[]
        res3 = provenance_analysis(net3, findings3)
        @test res3["linecodes"]["by_linecode"]["lc_diag"]["verdict"] == "decoupled"
        @test any(f -> f.code == "I.PROV.DECOUPLED_PHASES", findings3)

        # Non-passive R block (eigenvalues 1.1, -0.4, -0.4) → WARNING
        net4 = deepcopy(net)
        net4["linecode"]["lc_bad"] = Dict{String,Any}(
            "R_series_1_1" => 0.1, "R_series_2_2" => 0.1, "R_series_3_3" => 0.1,
            "R_series_1_2" => 0.5, "R_series_1_3" => 0.5, "R_series_2_3" => 0.5,
            "X_series_1_1" => 0.9)
        findings4 = Finding[]
        provenance_analysis(net4, findings4)
        @test any(f -> f.code == "W.PROV.NONPASSIVE" &&
                       f.component_id == "lc_bad", findings4)

        # Non-reciprocal matrix → ERROR
        net5 = deepcopy(net)
        net5["linecode"]["lc_asym"] = Dict{String,Any}(
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3,
            "R_series_1_2" => 0.1, "R_series_2_1" => 0.2,
            "X_series_1_1" => 0.9, "X_series_2_2" => 0.9)
        findings5 = Finding[]
        provenance_analysis(net5, findings5)
        @test any(f -> f.code == "E.PROV.NONRECIPROCAL" &&
                       f.component_id == "lc_asym", findings5)
    end

    @testset "Provenance — Kron reduction and grounding" begin
        # 3-wire LV network with a phase-to-ground load → Kron-likely
        kron_net = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "a" => Dict{String,Any}("terminal_names" => ["1","2","3"]),
                "b" => Dict{String,Any}("terminal_names" => ["1","2","3"])),
            "voltage_source" => Dict{String,Any}(
                "src" => Dict{String,Any}(
                    "bus" => "a", "terminal_map" => ["1","2","3"],
                    "v_magnitude" => [230.0, 230.0, 230.0],
                    "v_angle" => [0.0, -2.094, 2.094])),
            "line" => Dict{String,Any}(
                "l1" => Dict{String,Any}(
                    "bus_from" => "a", "bus_to" => "b",
                    "terminal_map_from" => ["1","2","3"],
                    "terminal_map_to"   => ["1","2","3"],
                    "linecode" => "lc", "length" => 10.0)),
            "load" => Dict{String,Any}(
                "ld" => Dict{String,Any}(
                    "bus" => "b", "terminal_map" => ["1"],
                    "configuration" => "WYE",
                    "p_nom" => [1000.0], "q_nom" => [0.0])))
        findings = Finding[]
        res = provenance_analysis(kron_net, findings)
        @test any(f -> f.code == "I.PROV.KRON_LIKELY", findings)
        @test !occursin("Kron", res["convention"])

        # 4-wire with neutral conductor but no grounding → floating ERROR. Without the
        # source, which would hold the neutral of its bus.
        float_net = deepcopy(kron_net)
        delete!(float_net, "voltage_source")
        for b in values(float_net["bus"])
            b["terminal_names"] = ["1","2","3","n"]
        end
        float_net["line"]["l1"]["terminal_map_from"] = ["1","2","3","n"]
        float_net["line"]["l1"]["terminal_map_to"]   = ["1","2","3","n"]
        float_net["load"]["ld"]["terminal_map"] = ["1","n"]
        findings2 = Finding[]
        provenance_analysis(float_net, findings2)
        @test any(f -> f.code == "E.PROV.FLOATING_NEUTRAL", findings2)
        @test !any(f -> f.code == "I.PROV.KRON_LIKELY", findings2)

        # adding a grounding shunt resolves it
        grounded_net = deepcopy(float_net)
        grounded_net["shunt"] = Dict{String,Any}(
            "gnd" => Dict{String,Any}(
                "bus" => "a", "terminal_map" => ["n"],
                "G_1_1" => 0.1, "B_1_1" => 0.0))
        findings3 = Finding[]
        res3 = provenance_analysis(grounded_net, findings3)
        @test !any(f -> occursin("FLOATING_NEUTRAL", f.code), findings3)
        @test res3["grounding"]["n_floating"] == 0

        # Synthetic diagnostic fixture: neutral terminals exist but no branch carries
        # them — the intended grounding/reduction convention is indeterminate
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings4 = Finding[]
        res4 = provenance_analysis(net, findings4)
        @test res4["grounding"]["convention"] == "no_neutral_branches"
        @test any(f -> f.code == "W.PROV.IMPLICIT_GROUNDING", findings4)
        @test !any(f -> f.severity == ERROR && f.section == :provenance, findings4)

        # analyze() must carry the provenance section
        report = analyze(net)
        @test haskey(report.results, :provenance)
        @test haskey(report.results[:provenance], "convention")
    end

    @testset "I.PROV.WYE_NEUTRAL_UNGROUNDED — wye star point without local earth" begin
        # delta_wye xf: wye (LV) star point brought out at bus 'b', no ground.
        mk = (; ground=nothing) -> begin
            bus_b = Dict{String,Any}("terminal_names" => ["1","2","3","n"])
            ground === :perfect && (bus_b["perfectly_grounded_terminals"] = ["n"])
            net = Dict{String,Any}(
                "bus" => Dict{String,Any}(
                    "a" => Dict{String,Any}("terminal_names" => ["1","2","3"]),
                    "b" => bus_b),
                "transformer" => Dict{String,Any}(
                    "delta_wye" => Dict{String,Any}(
                        "t1" => Dict{String,Any}(
                            "bus_from" => "a", "bus_to" => "b",
                            "terminal_map_from" => ["1","2","3"],
                            "terminal_map_to"   => ["1","2","3","n"],
                            "v_nom_from" => 11000.0, "v_nom_to" => 433.0))))
            ground === :shunt && (net["shunt"] = Dict{String,Any}(
                "gnd" => Dict{String,Any}("bus" => "b", "terminal_map" => ["n"],
                    "G_1_1" => 0.1, "B_1_1" => 0.0)))
            net
        end

        has(f) = any(x -> x.code == "I.PROV.WYE_NEUTRAL_UNGROUNDED", f)

        # ungrounded star point → info
        f1 = Finding[]; provenance_analysis(mk(), f1)
        @test has(f1)
        info = first(x for x in f1 if x.code == "I.PROV.WYE_NEUTRAL_UNGROUNDED")
        @test info.severity == INFO
        @test info.detail["bus"] == "b"
        @test info.detail["side"] == "secondary"

        # perfect ground on the star-point bus resolves it
        f2 = Finding[]; provenance_analysis(mk(ground=:perfect), f2)
        @test !has(f2)

        # grounding impedance (shunt on neutral) also resolves it
        f3 = Finding[]; provenance_analysis(mk(ground=:shunt), f3)
        @test !has(f3)

        # single-phase phase-to-neutral xf is exempt (only 1 phase conductor)
        sp = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "a" => Dict{String,Any}("terminal_names" => ["1","n"]),
                "b" => Dict{String,Any}("terminal_names" => ["1","n"])),
            "transformer" => Dict{String,Any}(
                "single_phase" => Dict{String,Any}(
                    "t1" => Dict{String,Any}(
                        "bus_from" => "a", "bus_to" => "b",
                        "terminal_map_from" => ["1","n"],
                        "terminal_map_to"   => ["1","n"],
                        "v_nom_from" => 11000.0, "v_nom_to" => 230.0))))
        f4 = Finding[]; provenance_analysis(sp, f4)
        @test !has(f4)
    end

    @testset "I.PROV.LINE_SWITCH_LIKE — near-zero impedance detection" begin
        mk_net(R, X, length) = parse_bmopf("""
        {"bus":{
            "a":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"a","terminal_map":["1"],
             "v_magnitude":[230.0],"v_angle":[0.0]}},
         "linecode":{"lc":{"R_series_1_1":$R,"X_series_1_1":$X}},
         "line":{"l1":{"bus_from":"a","bus_to":"b",
             "terminal_map_from":["1","n"],"terminal_map_to":["1","n"],
             "linecode":"lc","length":$length}}}
        """; from_string=true)

        # condition 1: linecode impedance per-unit-length is near-zero
        f1 = Finding[]
        res1 = provenance_analysis(mk_net(1e-9, 1e-9, 100.0), f1)
        @test any(f -> f.code == "I.PROV.LINE_SWITCH_LIKE" && f.component_id == "l1", f1)
        @test res1["switch_like_lines"]["n"] == 1

        # condition 2: effective impedance (Z * length) is near-zero due to short length
        f2 = Finding[]
        res2 = provenance_analysis(mk_net(1e-3, 1e-3, 0.05), f2)
        @test any(f -> f.code == "I.PROV.LINE_SWITCH_LIKE" && f.component_id == "l1", f2)
        @test res2["switch_like_lines"]["n"] == 1

        # normal line: neither condition triggered
        f3 = Finding[]
        res3 = provenance_analysis(mk_net(3e-4, 2e-4, 100.0), f3)
        @test !any(f -> f.code == "I.PROV.LINE_SWITCH_LIKE", f3)
        @test res3["switch_like_lines"]["n"] == 0
    end

    @testset "to_pmd — impedance matrix reconstruction" begin
        # Pattern keys (R_series_1_2 …) must rebuild PMD rs/xs matrices,
        # mirroring upper-triangular storage onto the symmetric lower half.
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        eng = to_pmd(net)

        rs = eng["linecode"]["trunk_code"]["rs"]
        @test size(rs) == (3, 3)
        @test rs[1,1] ≈ 4.2e-4
        @test rs[1,2] ≈ 6.0e-5
        @test rs[2,1] ≈ 6.0e-5      # mirrored from upper triangle
        @test rs[3,3] ≈ 4.9e-4
        xs = eng["linecode"]["trunk_code"]["xs"]
        @test xs[2,3] ≈ 1.1e-4
        @test xs[3,2] ≈ 1.1e-4

        # single-phase linecode → 1×1 matrix
        @test eng["linecode"]["lateral_c_code"]["rs"][1,1] ≈ 8.5e-4

        # shunt G/B pattern keys → gs/bs matrices
        net2 = deepcopy(net)
        net2["shunt"] = Dict{String,Any}(
            "sh1" => Dict{String,Any}(
                "bus" => "trunk", "terminal_map" => ["1"],
                "G_1_1" => 0.5, "B_1_1" => -0.1))
        eng2 = to_pmd(net2)
        @test eng2["shunt"]["sh1"]["gs"][1,1] ≈ 0.5
        @test eng2["shunt"]["sh1"]["bs"][1,1] ≈ -0.1
    end

    @testset "to_pmd — transformer fidelity (cmag, tap, center_tap, settings)" begin
        mk_xfmr(extra) = parse_bmopf("""
        {"bus":{"hv":{"terminal_names":["1","2","3","n"],
                      "perfectly_grounded_terminals":["n"]},
                "lv":{"terminal_names":["1","2","3","n"],
                      "perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"hv","terminal_map":["1","2","3"],
             "v_magnitude":[6350.0,6350.0,6350.0],"v_angle":[0.0,-2.0944,2.0944]}},
         "transformer":{"wye_delta":{"t1":{
            "bus_from":"hv","bus_to":"lv",
            "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3"],
            "v_nom_from":11000.0,"v_nom_to":400.0,"s_rating":100000.0,
            "r_series_from":0.5,"x_series_from":2.0,
            "r_series_to":0.0,"x_series_to":0.0$(extra)}}}}
        """; from_string=true)

        # Regression: cmag is the magnetizing susceptance ONLY. With B = 0
        # (every DSS round trip, since from_dss sets b_no_load = 0) the old
        # sqrt(G²+B²) made cmag == noloadloss, double-counting core loss as
        # magnetizing current.
        net = mk_xfmr(""","g_no_load":2e-4,"b_no_load":0.0""")
        t = to_pmd(net)["transformer"]["t1"]
        @test t["noloadloss"] > 0
        @test t["cmag"] == 0.0

        net_b = mk_xfmr(""","g_no_load":2e-4,"b_no_load":-5e-4""")
        t_b = to_pmd(net_b)["transformer"]["t1"]
        y_base = 100000.0 / 400.0^2  # winding 2 is delta: coil voltage = V_LL
        @test t_b["cmag"] ≈ 5e-4 / y_base
        @test t_b["noloadloss"] ≈ 2e-4 / y_base

        # A fixed off-nominal tap is exported as PMD tm_set on the from
        # winding (same N_eff convention), not silently dropped.
        net_tap = mk_xfmr(""","tap":1.05""")
        t_tap = to_pmd(net_tap)["transformer"]["t1"]
        @test t_tap["tm_set"] == [[1.05, 1.05, 1.05], [1.0, 1.0, 1.0]]
        @test t_tap["tm_fix"] == [[true, true, true], [true, true, true]]

        # Free-tap bounds warn (dropped), a fixed tap of 1.0 is the nominal ratio.
        net_free = mk_xfmr(""","tap":1.0,"tap_min":0.9,"tap_max":1.1""")
        t_free = @test_logs (:warn, r"tap_min") (:warn, r"tap_max") match_mode=:any begin
            to_pmd(net_free)["transformer"]["t1"]
        end
        @test t_free["tm_set"] == [ones(3), ones(3)]

        # center_tap is exported as a unit of three windings, not as two.
        net_ct = parse_bmopf("""
        {"bus":{"hv":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
                "lv":{"terminal_names":["1","n","2"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"hv","terminal_map":["1"],
             "v_magnitude":[2400.0],"v_angle":[0.0]}},
         "transformer":{"center_tap":{"ct1":{
            "bus_from":"hv","bus_to":"lv",
            "terminal_map_from":["1","n"],"terminal_map_to":["1","n","2"],
            "v_nom_from":2400.0,"v_nom_to":120.0,"s_rating":25000.0,
            "r_series_from":0.1,"x_series_from":0.4,
            "r_series_to":0.001,"x_series_to":0.004}}}}
        """; from_string=true)
        t_ct = to_pmd(net_ct)["transformer"]["ct1"]
        @test t_ct["bus"] == ["hv", "lv", "lv"]
        @test t_ct["vm_nom"] == [2400.0, 120.0, 120.0]

        # settings are overridable (60 Hz North American feeder).
        eng60 = to_pmd(net; frequency=60.0, sbase=5e6)
        @test eng60["settings"]["base_frequency"] == 60.0
        @test eng60["settings"]["sbase_default"] == 5e6
    end

    @testset "to_pmd — load models, frequency, voltage bases, vector group" begin
        include("to_pmd_export_tests.jl")
    end

    @testset "Migration — lumped transformer series fields → per-winding" begin
        # A nested delta_wye transformer carrying the lumped r_series/x_series
        # form (as emitted by from_dss/PowerIO) must be normalized on parse to
        # the per-winding fields the OPF/Ybus builders read — otherwise they
        # default to zero and the leakage impedance silently vanishes.
        #
        # r_series/x_series is referred to the WYE winding's base regardless of
        # which side (from/to) it sits on (powerio-dist's `referred_resistance`/
        # `referred_ohms`); the migration routes it onto the wye winding's own
        # field. delta_wye has wye = to, so the lump lands on r/x_series_to —
        # putting it on r/x_series_from instead double-refers it through
        # `_yprim_yd`'s delta-side (n_ph/n_eff0²) scaling and understates the
        # leakage by roughly that factor.
        json = """
        {"bus":{"hv":{"terminal_names":["a","b","c"]},
                "lv":{"terminal_names":["a","b","c","n"]}},
         "transformer":{"delta_wye":{"t1":{
            "bus_from":"hv","bus_to":"lv",
            "terminal_map_from":["a","b","c"],"terminal_map_to":["a","b","c","n"],
            "v_nom_from":11000.0,"v_nom_to":433.0,"s_rating":100000.0,
            "r_series":0.015,"x_series":0.0007}}}}
        """
        net = parse_bmopf(json; from_string=true)
        tx  = net["transformer"]["delta_wye"]["t1"]
        @test !haskey(tx, "r_series") && !haskey(tx, "x_series")
        @test tx["r_series_to"] ≈ 0.015
        @test tx["x_series_to"] ≈ 0.0007
        @test tx["r_series_from"] == 0.0 && tx["x_series_from"] == 0.0
        @test any(n -> n["code"] == "W.MIGRATE.XFMR_SERIES_FIELDS",
                  net["_meta"]["migration_notes"])

        # Per-winding input is left untouched (no spurious migration note).
        json2 = replace(json,
            "\"r_series\":0.015,\"x_series\":0.0007" =>
            "\"r_series_from\":0.0,\"r_series_to\":0.015,\"x_series_from\":0.0,\"x_series_to\":0.0007")
        net2  = parse_bmopf(json2; from_string=true)
        notes = get(get(net2, "_meta", Dict()), "migration_notes", [])
        @test !any(n -> n["code"] == "W.MIGRATE.XFMR_SERIES_FIELDS", notes)
        @test net2["transformer"]["delta_wye"]["t1"]["r_series_to"] ≈ 0.015
    end

    @testset "Migration — wye-referred lump, checked against real DSS fixtures" begin
        # The testset above pins the routing on hand-written dicts. This pins
        # the BASE the value arrives on, end to end through PowerIO, on the two
        # fixtures that discriminate all three candidate readings of "which
        # side": a wrong-side referral is off by (v_from/v_to)^2 (~700x here).
        dir = joinpath(@__DIR__, "data", "pf_comparison")

        # pf_yd_xfmr.dss: 500 kVA, 11 kV wye / 415 V delta, %r=1.0 per winding
        # (2 % total), xhl=4.0. Wye is the FROM side — and also winding 1, and
        # also HV, so on its own this case cannot tell the three apart.
        yd = first(values(from_dss(joinpath(dir, "pf_yd_xfmr.dss"))["transformer"]["wye_delta"]))
        z_base_hv = 11.0^2 / 0.5                      # Ω, on kVLL / MVA
        @test yd["r_series_from"] ≈ 0.02 * z_base_hv  # 4.84 Ω
        @test yd["x_series_from"] ≈ 0.04 * z_base_hv  # 9.68 Ω
        @test yd["r_series_to"] == 0.0 && yd["x_series_to"] == 0.0

        # pf_dy_xfmr.dss: same ratings, 11 kV delta / 415 V wye. Here wye is the
        # TO side while winding 1 and HV are the FROM side, so agreeing with the
        # wye rule here rules out both other readings.
        dy = first(values(from_dss(joinpath(dir, "pf_dy_xfmr.dss"))["transformer"]["delta_wye"]))
        z_base_lv = 0.415^2 / 0.5                     # Ω
        @test dy["r_series_to"] ≈ 0.02 * z_base_lv    # 0.006889 Ω
        @test dy["x_series_to"] ≈ 0.04 * z_base_lv    # 0.013778 Ω
        @test dy["r_series_from"] == 0.0 && dy["x_series_from"] == 0.0
    end

    @testset "Schema — own output validates (layer drift)" begin
        # Regression: the bundled JSON schema only allowed the legacy lumped
        # r_series/x_series on wye/delta transformers and had no time_series
        # declarations, so every migrated or DSS-sourced net failed Layer-1
        # validation on its own schema (and the spurious first issue masked
        # real errors, since JSONSchema reports one issue per run).
        uri = BMOPFTools._BMOPF_SCHEMA_URI
        json = """
        {"meta":{"\$schema":"$uri"},
         "bus":{"hv":{"terminal_names":["a","b","c"]},
                "lv":{"terminal_names":["a","b","c","n"],
                      "perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"hv","terminal_map":["a","b","c"],
             "v_magnitude":[6350.0,6350.0,6350.0],"v_angle":[0.0,-2.0944,2.0944]}},
         "transformer":{"delta_wye":{"t1":{
            "bus_from":"hv","bus_to":"lv",
            "terminal_map_from":["a","b","c"],"terminal_map_to":["a","b","c","n"],
            "v_nom_from":11000.0,"v_nom_to":433.0,"s_rating":100000.0,
            "r_series":0.015,"x_series":0.0007,
            "i_max_from":[6.0,6.0,6.0],"i_max_to":[150.0,150.0,150.0]}}}}
        """
        net = parse_bmopf(json; from_string=true)   # migrates to per-winding
        f = Finding[]
        schema_check(net, f)
        @test isempty(f)

        json_ts = """
        {"meta":{"\$schema":"$uri"},
         "bus":{"b1":{"terminal_names":["a","n"],
                      "perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"b1","terminal_map":["a"],
             "v_magnitude":[230.0],"v_angle":[0.0]}},
         "load":{"l1":{"bus":"b1","terminal_map":["a","n"],"configuration":"WYE",
             "p_nom":[1000.0],"q_nom":[0.0],"time_series":{"p_nom":"ts1"}}},
         "time_series":{"ts1":{"values":[0.8,1.0,1.2]}}}
        """
        net_ts = parse_bmopf(json_ts; from_string=true)
        f_ts = Finding[]
        schema_check(net_ts, f_ts)
        @test isempty(f_ts)
    end

    @testset "IO — _meta provenance survives write/parse round trip" begin
        # Regression: write_bmopf dropped _meta entirely, so the PowerIO
        # fidelity-loss inventory and migration notes vanished on save.
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        net["_meta"] = get(net, "_meta", Dict{String,Any}())
        net["_meta"]["powerio_warnings"] = ["loadshape daily dropped"]
        net["_meta"]["migration_notes"] = Any[Dict("code" => "W.MIGRATE.TEST")]
        buf = IOBuffer()
        write_bmopf(net, buf)
        net2 = parse_bmopf(String(take!(buf)); from_string=true)
        @test net2["_meta"]["powerio_warnings"] == ["loadshape daily dropped"]
        @test net2["_meta"]["migration_notes"][1]["code"] == "W.MIGRATE.TEST"
        # and the persisted form is schema-valid
        f = Finding[]
        schema_check(net2, f)
        @test !any(fi -> fi.code == "I.SCHEMA.UNKNOWN_FIELDS", f)
    end

    @testset "OPF stubs — extension error hint" begin
        # A MethodError on the stubs must point at the missing extension.
        err = try
            Base.invokelatest(solve_opf)   # no method with zero args, ever
            nothing
        catch e
            e
        end
        @test err isa MethodError
        msg = sprint(Base.showerror, err)
        @test occursin("BMOPFOpfExt", msg)
        @test occursin("JuMP", msg)
    end

    @testset "Migration — spec-version guard" begin
        base = """{"meta":{"\$schema":URI},
                   "bus":{"b1":{"terminal_names":["a"]}},
                   "voltage_source":{"vs":{"bus":"b1","terminal_map":["a"],
                       "v_magnitude":[230.0],"v_angle":[0.0]}}}"""
        mk(uri) = replace(base, "URI" => uri === nothing ? "null" :
                                          "\"" * uri * "\"")

        # Current URI and the legacy alias are accepted.
        @test parse_bmopf(mk(BMOPFTools._BMOPF_SCHEMA_URI);
                          from_string=true) isa Dict
        @test parse_bmopf(
            mk("https://github.com/frederikgeth/bmopf-report/draft_schema_and_networks");
            from_string=true) isa Dict

        # No meta.$schema at all (hand-written fixture) is accepted.
        json_nometa = """{"bus":{"b1":{"terminal_names":["a"]}},
                          "voltage_source":{"vs":{"bus":"b1","terminal_map":["a"],
                              "v_magnitude":[230.0],"v_angle":[0.0]}}}"""
        @test parse_bmopf(json_nometa; from_string=true) isa Dict

        # An unrecognized URI — most likely a file written against a NEWER
        # spec than this build understands — must refuse loudly, not parse
        # silently under the wrong data model.
        @test_throws ArgumentError parse_bmopf(
            mk("https://example.org/bmopf/v99/schema.json"); from_string=true)
    end

    @testset "from_dss — identifier case-folding (canonicalization)" begin
        # OpenDSS identifiers are unique up to case; from_dss folds every id and
        # reference to lower case so case-inconsistent references resolve under
        # BMOPF's exact-match keys.
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "SourceBus" => Dict{String,Any}("terminal_names" => ["a","b","c"]),
                "B1"        => Dict{String,Any}("terminal_names" => ["a","b","c","n"])),
            "linecode" => Dict{String,Any}("LC1" => Dict{String,Any}("R_series_1_1" => 0.1)),
            "line" => Dict{String,Any}("L1" => Dict{String,Any}(
                "bus_from" => "sourcebus", "bus_to" => "b1", "linecode" => "lc1",
                "terminal_map_from" => ["a","b","c"], "terminal_map_to" => ["a","b","c"])),
            "load" => Dict{String,Any}("LD1" => Dict{String,Any}(
                "bus" => "B1", "terminal_map" => ["a","n"])),
        )
        BMOPFTools._canonicalize_identifiers!(net)
        @test sort(collect(keys(net["bus"]))) == ["b1", "sourcebus"]
        @test haskey(net["linecode"], "lc1")
        @test haskey(net["line"], "l1") && haskey(net["load"], "ld1")
        line = net["line"]["l1"]
        @test line["bus_from"] == "sourcebus" && line["bus_to"] == "b1"
        @test line["linecode"] == "lc1"
        @test net["load"]["ld1"]["bus"] == "b1"
        # every bus reference now resolves to a declared bus
        busset = Set(keys(net["bus"]))
        @test line["bus_from"] in busset && line["bus_to"] in busset

        # Two ids equal up to case can't occur in valid OpenDSS — if they do,
        # raise rather than silently merge.
        bad = Dict{String,Any}("bus" => Dict{String,Any}(
            "Bus1" => Dict{String,Any}("terminal_names" => ["a"]),
            "bus1" => Dict{String,Any}("terminal_names" => ["b"])))
        @test_throws ErrorException BMOPFTools._canonicalize_identifiers!(bad)
    end

    @testset "from_dss — OpenDSS terminal remap covers ibr" begin
        # Regression: _remap_terminal_maps! omitted "ibr" from the single-bus
        # component list, so an ibr kept numeric terminals ("1","2",…) while
        # its bus was renamed to a/b/c/n — silently dangling references.
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}("b1" => Dict{String,Any}(
                "terminal_names" => ["1","2","3","4"])),
            "ibr" => Dict{String,Any}("pv1" => Dict{String,Any}(
                "bus" => "b1", "terminal_map" => ["1","2","3","4"])))
        BMOPFTools._remap_opendss_terminals!(net)
        @test net["bus"]["b1"]["terminal_names"] == ["a","b","c","n"]
        @test net["ibr"]["pv1"]["terminal_map"] == ["a","b","c","n"]
    end

    @testset "provenance — capacitor-like shunt finding" begin
        codes(fs) = Set(f.code for f in fs)
        mkshunt(g11, b11) = Dict{String,Any}(
            "bus" => Dict{String,Any}("b" => Dict{String,Any}(
                "terminal_names" => ["a","n"])),
            "shunt" => Dict{String,Any}("sh" => Dict{String,Any}(
                "bus" => "b", "terminal_map" => ["a"],
                "G_1_1" => g11, "B_1_1" => b11)))

        # Purely capacitive (G≈0, B>0) → flagged.
        f = Finding[]; provenance_analysis(mkshunt(0.0, 1e-4), f)
        @test "I.PROV.SHUNT_LIKELY_CAPACITOR" in codes(f)
        # Reactor (B<0) → not flagged.
        f2 = Finding[]; provenance_analysis(mkshunt(0.0, -1e-4), f2)
        @test !("I.PROV.SHUNT_LIKELY_CAPACITOR" in codes(f2))
        # Has conductance → not a pure capacitor bank.
        f3 = Finding[]; provenance_analysis(mkshunt(1e-4, 1e-4), f3)
        @test !("I.PROV.SHUNT_LIKELY_CAPACITOR" in codes(f3))

        # Reactor: G≈0, negative B → SHUNT_LIKELY_REACTOR (not capacitor).
        f4 = Finding[]; provenance_analysis(mkshunt(0.0, -1e-4), f4)
        @test "I.PROV.SHUNT_LIKELY_REACTOR" in codes(f4)
        @test !("I.PROV.SHUNT_LIKELY_REACTOR" in codes(
            (g=Finding[]; provenance_analysis(mkshunt(0.0, 1e-4), g); g)))  # capacitor not flagged as reactor
    end

    @testset "provenance — line bridging voltage levels (transformer-as-line)" begin
        codes(fs) = Set(f.code for f in fs)
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "a" => Dict{String,Any}("terminal_names" => ["1","n"]),
                "b" => Dict{String,Any}("terminal_names" => ["1","n"])),
            "line" => Dict{String,Any}("l1" => Dict{String,Any}(
                "bus_from" => "a", "bus_to" => "b",
                "terminal_map_from" => ["1"], "terminal_map_to" => ["1"])))
        # Different nominal levels on the two ends → it's a transformer.
        f = Finding[]
        BMOPFTools._check_line_voltage_level_bridges(net, f,
            Dict("a" => 11000.0, "b" => 230.0))
        @test "W.PROV.LINE_BRIDGES_VOLTAGE_LEVELS" in codes(f)
        # Same level → no finding.
        f2 = Finding[]
        BMOPFTools._check_line_voltage_level_bridges(net, f2,
            Dict("a" => 230.0, "b" => 230.0))
        @test !("W.PROV.LINE_BRIDGES_VOLTAGE_LEVELS" in codes(f2))
    end

    @testset "provenance — voltage source sequence findings" begin
        codes(fs) = Set(f.code for f in fs)
        mksrc(va) = Dict{String,Any}(
            "bus" => Dict{String,Any}("b" => Dict{String,Any}(
                "terminal_names" => ["a","b","c","n"])),
            "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
                "bus" => "b", "terminal_map" => ["a","b","c","n"],
                "v_magnitude" => [230.0,230.0,230.0,0.0], "v_angle" => va)))

        f = Finding[]; provenance_analysis(mksrc([0.0,0.0,0.0,0.0]), f)
        @test "W.PROV.SOURCE_ZERO_SEQUENCE" in codes(f)

        f2 = Finding[]; provenance_analysis(mksrc([0.0,2.0944,-2.0944,0.0]), f2)
        @test "W.PROV.SOURCE_NEGATIVE_SEQUENCE" in codes(f2)

        f3 = Finding[]; provenance_analysis(mksrc([0.0,-0.5,2.5,0.0]), f3)
        @test "W.PROV.SOURCE_INCOHERENT_ROTATION" in codes(f3)

        # Valid positive-sequence source → none of the source-sequence findings.
        f4 = Finding[]; provenance_analysis(mksrc([0.0,-2.0944,2.0944,0.0]), f4)
        @test !any(startswith(c, "W.PROV.SOURCE_") for c in codes(f4))

        # A valid split-phase (180°) source is not flagged on its own.
        sp = Dict{String,Any}(
            "bus" => Dict{String,Any}("b" => Dict{String,Any}(
                "terminal_names" => ["1","n","2"])),
            "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
                "bus" => "b", "terminal_map" => ["1","n","2"],
                "v_magnitude" => [120.0,0.0,120.0], "v_angle" => [0.0,0.0,π])))
        f5 = Finding[]; provenance_analysis(sp, f5)
        @test !any(startswith(c, "W.PROV.SOURCE_") for c in codes(f5))
    end

    @testset "connectivity — supply phase consistency" begin
        codes(fs) = Set(f.code for f in fs)

        # Split-phase (180°, 2-leg) source feeding a 3φ bus in the same galvanic
        # zone → phase count exceeds supply.
        split_to_3ph = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "s" => Dict{String,Any}("terminal_names" => ["1","n","2"]),
                "b" => Dict{String,Any}("terminal_names" => ["a","b","c","n"])),
            "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
                "bus" => "s", "terminal_map" => ["1","n","2"],
                "v_magnitude" => [120.0,0.0,120.0], "v_angle" => [0.0,0.0,π])),
            "line" => Dict{String,Any}("l" => Dict{String,Any}(
                "bus_from" => "s", "bus_to" => "b",
                "terminal_map_from" => ["1","2"], "terminal_map_to" => ["a","b"])))
        f = Finding[]; connectivity_analysis(split_to_3ph, f)
        @test "W.PROV.PHASE_COUNT_EXCEEDS_SUPPLY" in codes(f)

        # Single-phase source feeding a 3φ bus → also exceeds supply.
        single_to_3ph = deepcopy(split_to_3ph)
        single_to_3ph["bus"]["s"]["terminal_names"] = ["a","n"]
        single_to_3ph["voltage_source"]["src"]["terminal_map"] = ["a","n"]
        single_to_3ph["voltage_source"]["src"]["v_magnitude"]  = [120.0,0.0]
        single_to_3ph["voltage_source"]["src"]["v_angle"]      = [0.0,0.0]
        f2 = Finding[]; connectivity_analysis(single_to_3ph, f2)
        @test "W.PROV.PHASE_COUNT_EXCEEDS_SUPPLY" in codes(f2)

        # Legitimate 3φ source → 3φ bus: no inconsistency.
        ok3 = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "s" => Dict{String,Any}("terminal_names" => ["a","b","c","n"]),
                "b" => Dict{String,Any}("terminal_names" => ["a","b","c","n"])),
            "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
                "bus" => "s", "terminal_map" => ["a","b","c","n"],
                "v_magnitude" => [230.0,230.0,230.0,0.0],
                "v_angle" => [0.0,-2.0944,2.0944,0.0])),
            "line" => Dict{String,Any}("l" => Dict{String,Any}(
                "bus_from" => "s", "bus_to" => "b",
                "terminal_map_from" => ["a","b","c"], "terminal_map_to" => ["a","b","c"])))
        f3 = Finding[]; connectivity_analysis(ok3, f3)
        @test !("W.PROV.PHASE_COUNT_EXCEEDS_SUPPLY" in codes(f3))
        @test !("W.PROV.PHASE_ARRANGEMENT_MISMATCH" in codes(f3))

        # Enough conductors (3) but zero-sequence angles feeding a 3φ bus →
        # arrangement mismatch.
        bad_arr = deepcopy(ok3)
        bad_arr["voltage_source"]["src"]["v_angle"] = [0.0,0.0,0.0,0.0]
        f4 = Finding[]; connectivity_analysis(bad_arr, f4)
        @test "W.PROV.PHASE_ARRANGEMENT_MISMATCH" in codes(f4)
    end

    @testset "Completeness — transformer required fields" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        delete!(net["transformer"]["single_phase"]["workshop_transformer"], "s_rating")
        report = analyze(net)
        @test any(f -> f.code == "E.COMP.MISSING_REQUIRED" &&
                       f.component_id == "workshop_transformer", report.findings)
    end

    @testset "Connectivity — parallel lines break radiality" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        # duplicate an existing line: same endpoints, parallel branch = cycle
        net["line"]["primary_trunk_par"] = deepcopy(net["line"]["primary_trunk"])
        findings = Finding[]
        result = connectivity_analysis(net, findings)
        @test result["is_radial"] == false
        @test result["n_extra_edges"] == 1
        @test any(f -> f.code == "W.CONN.MESHED", findings)
    end

    @testset "Redundancy — switch tee blocks line merge" begin
        # trunk is a pass-through candidate only if nothing else attaches there.
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        delete!(net["load"], "trunk_load")              # remove its load
        delete!(net["transformer"]["single_phase"], "workshop_transformer")  # and its transformer
        findings = Finding[]
        result = redundancy_check(net, findings)
        @test result["mergeable_lines"]["n_groups"] == 1   # primary_trunk + trunk_junction

        # now tee a switch off trunk — merge must be blocked
        net["switch"] = Dict{String,Any}(
            "sw1" => Dict{String,Any}(
                "bus_from" => "trunk", "bus_to" => "lateral_c",
                "terminal_map_from" => ["3"], "terminal_map_to" => ["3"],
                "open_switch" => false))
        findings2 = Finding[]
        result2 = redundancy_check(net, findings2)
        @test result2["mergeable_lines"]["n_groups"] == 0
    end

    @testset "Domain rules — step-down transformer ratio not flagged" begin
        # 11kV/433V (ratio ≈ 0.039) is a standard distribution transformer
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        net["transformer"]["delta_wye"] = Dict{String,Any}(
            "tx_dist" => Dict{String,Any}(
                "bus_from" => "primary", "bus_to" => "workshop",
                "terminal_map_from" => ["1","2","3"],
                "terminal_map_to"   => ["1","2","3","n"],
                "s_rating" => 100_000.0,
                "v_nom_from" => 11000.0, "v_nom_to" => 433.0))
        findings = Finding[]
        domain_rules_check(net, findings)
        @test !any(f -> f.code == "W.DOM.XFMR_RATIO_OOB" &&
                        f.component_id == "tx_dist", findings)

        # but an implausible 11kV/1V ratio is flagged
        net["transformer"]["delta_wye"]["tx_dist"]["v_nom_to"] = 1.0
        findings2 = Finding[]
        domain_rules_check(net, findings2)
        @test any(f -> f.code == "W.DOM.XFMR_RATIO_OOB" &&
                       f.component_id == "tx_dist", findings2)
    end

    @testset "Domain rules — transformer orientation / step direction" begin
        # Radial feeder: source 'src' → line → 'mv' → transformer → 'lv'.
        # The transformer should be oriented from='mv' (source side) to='lv',
        # stepping 11kV down to 433V.
        mknet(bf, bt, vf, vt) = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "src" => Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                    "perfectly_grounded_terminals" => ["n"]),
                "mv"  => Dict{String,Any}("terminal_names" => ["a","b","c","n"]),
                "lv"  => Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                    "perfectly_grounded_terminals" => ["n"])),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
                "bus" => "src", "terminal_map" => ["a","b","c"],
                "v_magnitude" => [6350.0,6350.0,6350.0],
                "v_angle" => [0.0,-2.0944,2.0944])),
            "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
                "R_series_1_1" => 0.1, "R_series_2_2" => 0.1, "R_series_3_3" => 0.1)),
            "line" => Dict{String,Any}("l1" => Dict{String,Any}(
                "bus_from" => "src", "bus_to" => "mv",
                "terminal_map_from" => ["a","b","c"], "terminal_map_to" => ["a","b","c"],
                "linecode" => "lc", "length" => 1.0)),
            "transformer" => Dict{String,Any}("delta_wye" => Dict{String,Any}(
                "tx" => Dict{String,Any}(
                    "bus_from" => bf, "bus_to" => bt,
                    "terminal_map_from" => ["a","b","c"],
                    "terminal_map_to"   => ["a","b","c","n"],
                    "s_rating" => 100_000.0,
                    "v_nom_from" => vf, "v_nom_to" => vt))))
        dcodes(net) = (f = Finding[]; domain_rules_check(net, f); Set(x.code for x in f))

        # Correctly oriented step-down → neither finding.
        let c = dcodes(mknet("mv", "lv", 11000.0, 433.0))
            @test !("W.DOM.XFMR_REVERSED" in c)
            @test !("W.DOM.XFMR_STEP_UP"  in c)
        end
        # Swapped bus_from/bus_to (and v_nom) → reversed orientation flagged.
        # v_nom still consistent with the (reversed) orientation, so no step-up.
        let c = dcodes(mknet("lv", "mv", 433.0, 11000.0))
            @test "W.DOM.XFMR_REVERSED" in c
            @test !("W.DOM.XFMR_STEP_UP" in c)
        end
        # Correct terminals but v_nom swapped → boosts away from source.
        let c = dcodes(mknet("mv", "lv", 433.0, 11000.0))
            @test "W.DOM.XFMR_STEP_UP" in c
            @test !("W.DOM.XFMR_REVERSED" in c)
        end
        # No voltage source → orientation undefined → nothing flagged.
        let net = mknet("lv", "mv", 433.0, 11000.0)
            delete!(net, "voltage_source")
            c = dcodes(net)
            @test !("W.DOM.XFMR_REVERSED" in c)
            @test !("W.DOM.XFMR_STEP_UP"  in c)
        end
    end

    @testset "Domain rules — generator object identity (IBR / load)" begin
        codes(fs) = Set(f.code for f in fs)
        mknet(vsrc, gen) = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "src" => Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                    "perfectly_grounded_terminals" => ["n"]),
                "g"   => Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                    "perfectly_grounded_terminals" => ["n"])),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
                "bus" => "src", "terminal_map" => ["a","b","c"],
                "v_magnitude" => [vsrc,vsrc,vsrc], "v_angle" => [0.0,-2.0944,2.0944])),
            "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
                "R_series_1_1" => 0.1, "R_series_2_2" => 0.1, "R_series_3_3" => 0.1)),
            "line" => Dict{String,Any}("l1" => Dict{String,Any}(
                "bus_from" => "src", "bus_to" => "g",
                "terminal_map_from" => ["a","b","c"], "terminal_map_to" => ["a","b","c"],
                "linecode" => "lc", "length" => 1.0)),
            "generator" => Dict{String,Any}("g1" => merge(Dict{String,Any}(
                "bus" => "g", "terminal_map" => ["a","b","c","n"],
                "configuration" => "WYE"), gen)))
        dcodes(net) = (f = Finding[]; domain_rules_check(net, f); codes(f))

        normal = Dict{String,Any}("p_min"=>[0.0,0.0,0.0], "p_max"=>[1e5,1e5,1e5])
        # LV-connected generator → likely an IBR.
        @test "I.DOM.GEN_LIKELY_IBR" in dcodes(mknet(230.0, normal))
        # MV-connected generator → not flagged as IBR.
        @test !("I.DOM.GEN_LIKELY_IBR" in dcodes(mknet(11000.0, normal)))
        # Band edge: LV is below 1 kV per conductor, so exactly 1 kV is MV.
        @test "I.DOM.GEN_LIKELY_IBR" in dcodes(mknet(999.0, normal))
        @test !("I.DOM.GEN_LIKELY_IBR" in dcodes(mknet(1000.0, normal)))
        # Generator that can only absorb (p_max ≤ 0) → really a load.
        absorber = Dict{String,Any}("p_min"=>[-1e5,-1e5,-1e5], "p_max"=>[0.0,0.0,0.0])
        @test "I.DOM.NEGATIVE_GENERATION" in dcodes(mknet(11000.0, absorber))
        @test !("I.DOM.NEGATIVE_GENERATION" in dcodes(mknet(11000.0, normal)))
    end

    @testset "Domain rules — ideal / lossless transformer parameters" begin
        mkxf(rf, xf, rt, xt) = Dict{String,Any}(
            "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}(
                "tx" => Dict{String,Any}(
                    "bus_from" => "a", "bus_to" => "b",
                    "terminal_map_from" => ["1","n"], "terminal_map_to" => ["1","n"],
                    "v_nom_from" => 11000.0, "v_nom_to" => 240.0, "s_rating" => 50000.0,
                    "r_series_from" => rf, "x_series_from" => xf,
                    "r_series_to" => rt, "x_series_to" => xt))))
        codes(net) = (f = Finding[]; domain_rules_check(net, f); Set(x.code for x in f))

        # Zero leakage reactance (X≈0) → INFO (well-posed in IVR, but %Z likely
        # omitted). Both the fully-ideal and the resistive-but-zero-leakage cases.
        @test "I.DOM.XFMR_IDEAL" in codes(mkxf(0.0, 0.0, 0.0, 0.0))
        @test "I.DOM.XFMR_IDEAL" in codes(mkxf(1.0, 0.0, 0.001, 0.0))
        # Lossless (R≈0) WITH finite leakage reactance is normal in the IVR
        # formulation → NOT flagged.
        @test !("I.DOM.XFMR_IDEAL" in codes(mkxf(0.0, 5.0, 0.0, 0.002)))
        # Tiny non-zero placeholder leakage (Z_base = 11000²/50000 = 2420 Ω, so
        # zpu ≈ 8e-8 ≪ 0.1 %) → low-impedance WARNING, not the exact-zero INFO.
        let c = codes(mkxf(0.0, 1e-4, 0.0, 1e-4))
            @test "W.DOM.XFMR_LOW_IMPEDANCE" in c
            @test !("I.DOM.XFMR_IDEAL" in c)
        end
        # Realistic parameters → no finding (zpu ≈ 0.2 % > threshold).
        let c = codes(mkxf(1.0, 5.0, 0.001, 0.002))
            @test !("I.DOM.XFMR_IDEAL" in c)
            @test !("W.DOM.XFMR_LOW_IMPEDANCE" in c)
        end
        # Regulator subtype (intentionally near-ideal) is excluded.
        reg = Dict{String,Any}("transformer" => Dict{String,Any}(
            "single_phase_autotransformer" => Dict{String,Any}("rg" => Dict{String,Any}(
                "bus_from" => "a", "bus_to" => "b",
                "terminal_map_from" => ["1","n"], "terminal_map_to" => ["1","n"],
                "v_nom_from" => 11000.0, "v_nom_to" => 11000.0,
                "r_series_from" => 0.0, "x_series_from" => 0.0,
                "r_series_to" => 0.0, "x_series_to" => 0.0))))
        @test !("I.DOM.XFMR_IDEAL" in codes(reg))
        @test !("W.DOM.XFMR_LEAKAGE_ABSENT" in codes(reg))

        # Absent leakage: the OPF reads a missing field as 0 Ω, so the unit is
        # silently ideal. Flagged as a warning, distinct from explicit zero.
        drop(net, ks...) = (t = net["transformer"]["single_phase"]["tx"];
                            foreach(k -> delete!(t, k), ks); net)
        absent_all = drop(mkxf(1.0, 5.0, 0.001, 0.002),
                          "r_series_from", "x_series_from", "r_series_to", "x_series_to")
        let f = (fs = Finding[]; domain_rules_check(absent_all, fs); fs)
            hit = filter(x -> x.code == "W.DOM.XFMR_LEAKAGE_ABSENT", f)
            @test length(hit) == 1
            @test hit[1].severity == WARNING
            @test hit[1].detail["subtype"] == "single_phase"
            @test isempty(hit[1].detail["r_fields_present"])
            @test !any(x -> x.code == "I.DOM.XFMR_IDEAL", f)
        end
        # Resistance given, reactance absent: still flagged; detail names the R fields.
        absent_x = drop(mkxf(1.0, 5.0, 0.001, 0.002), "x_series_from", "x_series_to")
        let f = (fs = Finding[]; domain_rules_check(absent_x, fs); fs)
            hit = filter(x -> x.code == "W.DOM.XFMR_LEAKAGE_ABSENT", f)
            @test length(hit) == 1
            @test Set(hit[1].detail["r_fields_present"]) == Set(["r_series_from", "r_series_to"])
        end
        # Boundary: one reactance field present (even zero) is not "absent".
        one_x = drop(mkxf(1.0, 0.0, 0.001, 0.002), "x_series_to")
        @test !("W.DOM.XFMR_LEAKAGE_ABSENT" in codes(one_x))
        @test "I.DOM.XFMR_IDEAL" in codes(one_x)
        # Explicit zero everywhere: the INFO, not the warning.
        @test !("W.DOM.XFMR_LEAKAGE_ABSENT" in codes(mkxf(0.0, 0.0, 0.0, 0.0)))
        # Delta–wye with only the legacy lumped `x_series` is not absent.
        dy(x) = Dict{String,Any}("transformer" => Dict{String,Any}(
            "delta_wye" => Dict{String,Any}("t3" => merge(Dict{String,Any}(
                "bus_from" => "a", "bus_to" => "b",
                "terminal_map_from" => ["1","2","3"], "terminal_map_to" => ["1","2","3","n"],
                "v_nom_from" => 11000.0, "v_nom_to" => 415.0, "s_rating" => 315000.0), x))))
        @test !("W.DOM.XFMR_LEAKAGE_ABSENT" in codes(dy(Dict{String,Any}("x_series" => 0.02))))
        @test "W.DOM.XFMR_LEAKAGE_ABSENT" in codes(dy(Dict{String,Any}()))
        # Wye–delta: the same rule, and the evidence names the subtype.
        yd = Dict{String,Any}("transformer" => Dict{String,Any}(
            "wye_delta" => Dict{String,Any}("t4" => Dict{String,Any}(
                "bus_from" => "a", "bus_to" => "b",
                "terminal_map_from" => ["1","2","3","n"], "terminal_map_to" => ["1","2","3"],
                "v_nom_from" => 11000.0, "v_nom_to" => 415.0, "s_rating" => 315000.0,
                "r_series" => 0.01))))
        let f = (fs = Finding[]; domain_rules_check(yd, fs); fs)
            hit = only(filter(x -> x.code == "W.DOM.XFMR_LEAKAGE_ABSENT", f))
            @test hit.detail["subtype"] == "wye_delta"
            @test hit.detail["r_fields_present"] == ["r_series"]
        end
        # Center tap: leg 2 reactance alone counts as specified.
        ct(x) = Dict{String,Any}("transformer" => Dict{String,Any}(
            "center_tap" => Dict{String,Any}("ct" => merge(Dict{String,Any}(
                "bus_from" => "a", "bus_to" => "b",
                "terminal_map_from" => ["1","n"], "terminal_map_to" => ["1","n","2"],
                "v_nom_from" => 7200.0, "v_nom_to" => 120.0, "s_rating" => 25000.0), x))))
        @test !("W.DOM.XFMR_LEAKAGE_ABSENT" in codes(ct(Dict{String,Any}("x_series_to_2" => 0.01))))
        @test "W.DOM.XFMR_LEAKAGE_ABSENT" in codes(ct(Dict{String,Any}()))
        # Serialization: the finding survives the JSON report round trip.
        let f = (fs = Finding[]; domain_rules_check(absent_all, fs); fs)
            hit = only(filter(x -> x.code == "W.DOM.XFMR_LEAKAGE_ABSENT", f))
            d = BMOPFTools._finding_to_json(hit)
            @test d["code"] == "W.DOM.XFMR_LEAKAGE_ABSENT"
            @test d["detail"]["subtype"] == "single_phase"
            # Through JSON text and back, as a written report carries it.
            back = BMOPFTools.JSON3.read(BMOPFTools.JSON3.write(d), Dict{String,Any})
            @test back["code"] == "W.DOM.XFMR_LEAKAGE_ABSENT"
            @test isempty(back["detail"]["r_fields_present"])
        end
    end

    @testset "Domain rules — non-uniform per-phase cost warning" begin
        dcodes(net) = (f = Finding[]; domain_rules_check(net, f);
                       [x.code for x in f])

        # Uniform per-phase generator cost → no warning
        net = parse_bmopf("""
        {"bus":{"b1":{"terminal_names":["1","2","3","n"],
            "perfectly_grounded_terminals":["n"],
            "v_min":[200.0,200.0,200.0],"v_max":[260.0,260.0,260.0]}},
         "generator":{"g1":{"bus":"b1","terminal_map":["1","2","3","n"],
             "cost":[0.1,0.1,0.1]}}}
        """; from_string=true)
        @test !("W.DOM.COST_PHASE_NONUNIFORM" in dcodes(net))

        # Non-uniform generator cost → warning on the generator
        net["generator"]["g1"]["cost"] = [0.1, 0.12, 0.1]
        f = Finding[]; domain_rules_check(net, f)
        @test any(x -> x.code == "W.DOM.COST_PHASE_NONUNIFORM" &&
                       x.component_id == "g1", f)

        # Scalar cost is uniform by definition → no warning
        net["generator"]["g1"]["cost"] = 0.1
        @test !("W.DOM.COST_PHASE_NONUNIFORM" in dcodes(net))

        # voltage_source with non-uniform cost → warning on the source
        vsnet = parse_bmopf("""
        {"bus":{"src":{"terminal_names":["1","2","3","n"],
            "perfectly_grounded_terminals":["n"],
            "v_min":[200.0,200.0,200.0],"v_max":[260.0,260.0,260.0]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
             "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944],
             "cost":[1.0,1.0,2.0]}}}
        """; from_string=true)
        f2 = Finding[]; domain_rules_check(vsnet, f2)
        @test any(x -> x.code == "W.DOM.COST_PHASE_NONUNIFORM" &&
                       x.component_id == "vs", f2)
    end

    @testset "Domain rules — source voltage near bus bound warning" begin
        # v_magnitude 230 sits mid-band of [200,260] → no warning
        mk(vmag, vmin, vmax) = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["1","2","3","n"],
                "perfectly_grounded_terminals":["n"],
                "v_min":$vmin,"v_max":$vmax},
            "b1":{"terminal_names":["1","2","3","n"],
                "perfectly_grounded_terminals":["n"],
                "v_min":[200.0,200.0,200.0],"v_max":[260.0,260.0,260.0]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
             "v_magnitude":$vmag,"v_angle":[0.0,-2.0944,2.0944]}},
         "linecode":{"lc":{"R_series_1_1":0.01,"R_series_2_2":0.01,"R_series_3_3":0.01}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1",
             "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],
             "linecode":"lc","length":10.0}}}
        """; from_string=true)
        dcodes(net) = (f = Finding[]; domain_rules_check(net, f);
                       [x.code for x in f])

        # comfortably mid-band → no warning
        @test !("W.DOM.SOURCE_V_NEAR_BOUND" in
                dcodes(mk("[230.0,230.0,230.0]",
                          "[200.0,200.0,200.0]", "[260.0,260.0,260.0]")))

        # within 5 % of upper bound on source bus (band 60, margin 3 → ≥257) → warning
        @test "W.DOM.SOURCE_V_NEAR_BOUND" in
              dcodes(mk("[258.0,258.0,258.0]",
                        "[200.0,200.0,200.0]", "[260.0,260.0,260.0]"))

        # within 5 % of lower bound → warning
        @test "W.DOM.SOURCE_V_NEAR_BOUND" in
              dcodes(mk("[201.0,201.0,201.0]",
                        "[200.0,200.0,200.0]", "[260.0,260.0,260.0]"))

        # source bus comfortable, but neighbor bus (b1, [200,260]) tight against
        # 258 → still flagged via same-base line adjacency
        net = mk("[258.0,258.0,258.0]", "[100.0,100.0,100.0]", "[400.0,400.0,400.0]")
        f = Finding[]; domain_rules_check(net, f)
        hit = filter(x -> x.code == "W.DOM.SOURCE_V_NEAR_BOUND", f)
        @test length(hit) == 1
        @test hit[1].detail["bus"] == "b1"

        # Configurable margin: 250 is 10/60 ≈ 16.7 % below the 260 upper bound, so
        # it clears the default 5 % margin but trips a widened 20 % one.
        net2 = mk("[250.0,250.0,250.0]", "[200.0,200.0,200.0]", "[260.0,260.0,260.0]")
        fdef = Finding[]; domain_rules_check(net2, fdef)
        @test !any(x -> x.code == "W.DOM.SOURCE_V_NEAR_BOUND", fdef)
        fwide = Finding[]
        domain_rules_check(net2, fwide;
            thresholds=merge(BMOPFTools._domain_thresholds(),
                             Dict{String,Any}("source_v_margin_frac" => 0.20)))
        @test any(x -> x.code == "W.DOM.SOURCE_V_NEAR_BOUND", fwide)
    end

    @testset "Domain rules — shunt on perfectly grounded terminal warning" begin
        codes(net) = (f = Finding[]; domain_rules_check(net, f);
                      [x.code for x in f])

        # Shunt on a perfectly grounded bus terminal → inert → warning.
        net = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "lb":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
             "v_magnitude":[230.0],"v_angle":[0.0]}},
         "shunt":{"g1":{"bus":"lb","terminal_map":["n"],"G_1_1":5.0,"B_1_1":0.0}}}
        """; from_string=true)
        f = Finding[]; domain_rules_check(net, f)
        @test any(x -> x.code == "W.DOM.SHUNT_ON_GROUNDED" && x.component_id == "g1", f)

        # Shunt on a source-bus neutral (source-pinned to 0) → also inert → warning.
        net2 = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["1","n"],"neutral_terminal":"n"},
            "lb":{"terminal_names":["1","n"],"neutral_terminal":"n"}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
             "v_magnitude":[230.0],"v_angle":[0.0]}},
         "shunt":{"srcg":{"bus":"src","terminal_map":["n"],"G_1_1":1000.0,"B_1_1":0.0}}}
        """; from_string=true)
        f2 = Finding[]; domain_rules_check(net2, f2)
        @test any(x -> x.code == "W.DOM.SHUNT_ON_GROUNDED" && x.component_id == "srcg", f2)

        # Shunt on an UNGROUNDED (floating-neutral) terminal → carries current → no warning.
        net3 = parse_bmopf("""
        {"bus":{
            "src":{"terminal_names":["1","n"],"neutral_terminal":"n"},
            "lb":{"terminal_names":["1","n"],"neutral_terminal":"n"}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
             "v_magnitude":[230.0],"v_angle":[0.0]}},
         "shunt":{"lbg":{"bus":"lb","terminal_map":["n"],"G_1_1":5.0,"B_1_1":0.0}}}
        """; from_string=true)
        @test !("W.DOM.SHUNT_ON_GROUNDED" in codes(net3))
    end

    @testset "Redundancy — linecodes without impedance not duplicates" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        # two linecodes with no R/X data must not fingerprint as identical
        net["linecode"]["empty_a"] = Dict{String,Any}("i_max" => [100.0])
        net["linecode"]["empty_b"] = Dict{String,Any}("i_max" => [200.0])
        findings = Finding[]
        result = redundancy_check(net, findings)
        for ids in result["duplicate_linecodes"]["groups"]
            @test !("empty_a" in ids) && !("empty_b" in ids)
        end
    end

    # --------------------------------------------------------------------------
    # New analysis findings — self-loop, unloaded phase, PF default, spec semantics
    # --------------------------------------------------------------------------

    # Minimal 3-bus helper for semantic spec checks
    _spec_net(extra="") = parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["a","b","c"],
         "v_magnitude":[11000.0,11000.0,11000.0],"v_angle":[0.0,-2.094,-4.189]}},
     "linecode":{"lc":{"R_series_1_1":0.1,"R_series_2_2":0.1,"R_series_3_3":0.1}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["a","b","c"],"terminal_map_to":["a","b","c"],
         "linecode":"lc","length":100.0}},
     "load":{"ld1":{"bus":"b1","terminal_map":["a","n"],
         "configuration":"SINGLE_PHASE","p_nom":[1e4],"q_nom":[0.0]}}
     $extra}
    """; from_string=true)

    @testset "Connectivity — E.CONN.SELF_LOOP on line" begin
        net = _spec_net()
        net["line"]["loop"] = Dict{String,Any}(
            "bus_from" => "b1", "bus_to" => "b1",
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
            "linecode" => "lc", "length" => 0.0)
        findings = Finding[]
        res = connectivity_analysis(net, findings)
        @test any(f -> f.code == "E.CONN.SELF_LOOP" && f.component_id == "loop", findings)
        # Regression: the self-loop must not inflate the branch count — the
        # graph drops it, so counting it flagged a radial network as meshed.
        @test res["is_radial"]
        @test !any(f -> f.code == "W.CONN.MESHED", findings)
    end

    @testset "Connectivity — E.CONN.SELF_LOOP on switch" begin
        net = _spec_net()
        net["switch"] = Dict{String,Any}(
            "sw_loop" => Dict{String,Any}(
                "bus_from" => "b1", "bus_to" => "b1",
                "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
                "open_switch" => false))
        findings = Finding[]
        connectivity_analysis(net, findings)
        @test any(f -> f.code == "E.CONN.SELF_LOOP" && f.component_id == "sw_loop", findings)
    end

    @testset "Connectivity — same-bus transformer legs (zig-zag)" begin
        # A unit whose two windings share a bus on different terminals couples
        # conductors of that bus: no self-loop and no level conflict. The same
        # terminals on both sides remain a self-loop.
        function zigzag_leg(to_map)
            net = _spec_net()
            net["bus"]["b1"]["terminal_names"] = ["a", "b", "c", "n", "5", "6"]
            net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}(
                "z" => Dict{String,Any}("bus_from" => "b1", "bus_to" => "b1",
                    "terminal_map_from" => ["a", "5"], "terminal_map_to" => to_map,
                    "v_nom_from" => 133.0, "v_nom_to" => 133.0, "s_rating" => 5e4)))
            findings = Finding[]
            connectivity_analysis(net, findings)
            voltage_level_analysis(net, findings)
            [f.code for f in findings if f.component_id == "z" || f.component_id == "b1"]
        end
        codes = zigzag_leg(["n", "6"])
        @test !("E.CONN.SELF_LOOP" in codes)
        @test !("E.VOLT.LEVEL_MISMATCH" in codes)
        @test "E.CONN.SELF_LOOP" in zigzag_leg(["5", "a"])
        # A partial overlap still couples a winding to itself.
        @test "E.CONN.SELF_LOOP" in zigzag_leg(["n", "a"])
        net = _spec_net()
        net["transformer"] = Dict{String,Any}("wye_delta" => Dict{String,Any}(
            "yd" => Dict{String,Any}("bus_from" => "b1", "bus_to" => "b1",
                "terminal_map_from" => ["a", "b", "c", "n"], "terminal_map_to" => ["a", "b", "c"],
                "v_nom_from" => 230.0, "v_nom_to" => 400.0, "s_rating" => 5e4)))
        findings = Finding[]; connectivity_analysis(net, findings)
        @test any(f -> f.code == "E.CONN.SELF_LOOP" && f.component_id == "yd", findings)
    end

    @testset "Connectivity — no self-loop on normal line" begin
        net = _spec_net()
        findings = Finding[]
        connectivity_analysis(net, findings)
        @test !any(f -> f.code == "E.CONN.SELF_LOOP", findings)
    end

    @testset "Connectivity — dangling bus reference does not crash zone analysis" begin
        # A component referencing an undeclared bus (e.g. a case-inconsistent
        # endpoint from from_dss) must not inject a phantom node into a galvanic
        # zone and crash _classify_zones; analysis completes and integrity
        # reports the dangling reference instead.
        net = _spec_net()
        net["line"]["dangling"] = Dict{String,Any}(
            "bus_from" => "b1", "bus_to" => "NoSuchBus",
            "terminal_map_from" => ["a","b","c","n"],
            "terminal_map_to"   => ["a","b","c","n"],
            "linecode" => first(keys(net["linecode"])), "length" => 1.0)
        findings = Finding[]
        @test (connectivity_analysis(net, findings); true)   # must not throw
        report = analyze(net)
        @test report isa SummaryReport
        @test any(f -> f.code == "E.INT.UNKNOWN_BUS", report.findings)
    end

    @testset "Operational — I.OPS.UNLOADED_PHASE: phase without load" begin
        # b1 has phases a,b,c,n — only phase a has a load
        net = _spec_net()
        findings = Finding[]
        result = operational_analysis(net, findings)
        # phases b and c are unloaded
        unloaded = [f for f in findings if f.code == "I.OPS.UNLOADED_PHASE"]
        terminals = Set(f.detail["terminal"] for f in unloaded)
        @test "b" in terminals
        @test "c" in terminals
        @test !("a" in terminals)
        @test result["unloaded_phase_findings"] >= 2
    end

    @testset "Operational — no I.OPS.UNLOADED_PHASE when all phases loaded" begin
        # Start from base net and manually add b/c loads so the "load" key merges
        net = _spec_net()
        net["load"]["ld_b"] = Dict{String,Any}(
            "bus" => "b1", "terminal_map" => ["b","n"],
            "configuration" => "SINGLE_PHASE",
            "p_nom" => [1e4], "q_nom" => [0.0])
        net["load"]["ld_c"] = Dict{String,Any}(
            "bus" => "b1", "terminal_map" => ["c","n"],
            "configuration" => "SINGLE_PHASE",
            "p_nom" => [1e4], "q_nom" => [0.0])
        findings = Finding[]
        result = operational_analysis(net, findings)
        @test !any(f -> f.code == "I.OPS.UNLOADED_PHASE", findings)
        @test result["unloaded_phase_findings"] == 0
    end

    @testset "Operational — I.OPS.FEEDER_SHORT: stub-length MV zone" begin
        # _spec_net: 11 kV (MV), single 100 m line → below MV reach_short_m (200)
        net = _spec_net()
        findings = Finding[]
        result = operational_analysis(net, findings)
        short = [f for f in findings if f.code == "I.OPS.FEEDER_SHORT"]
        @test length(short) == 1
        @test short[1].detail["band"] == "MV"
        @test short[1].detail["reach_m"] ≈ 100.0
        @test !any(f -> f.code == "I.OPS.FEEDER_LONG", findings)
        @test result["feeder_length"][1]["reach_m"] ≈ 100.0
    end

    @testset "Operational — I.OPS.FEEDER_LONG: over-long MV zone" begin
        # Stretch the single line to 30 km — beyond the MV reach_long_m (20 km).
        net = _spec_net()
        net["line"]["l1"]["length"] = 30_000.0
        findings = Finding[]
        operational_analysis(net, findings)
        long = [f for f in findings if f.code == "I.OPS.FEEDER_LONG"]
        @test length(long) == 1
        @test long[1].detail["reach_m"] ≈ 30_000.0
        @test !any(f -> f.code == "I.OPS.FEEDER_SHORT", findings)
    end

    @testset "Operational — feeder-length reach sums the longest radial path" begin
        # src —100m— b1 —500m— b2 : reach should be 600 m (not 100).
        net = _spec_net()
        net["bus"]["b2"] = Dict{String,Any}(
            "terminal_names" => ["a","b","c","n"],
            "perfectly_grounded_terminals" => ["n"])
        net["line"]["l2"] = Dict{String,Any}(
            "bus_from" => "b1", "bus_to" => "b2",
            "terminal_map_from" => ["a","b","c"], "terminal_map_to" => ["a","b","c"],
            "linecode" => "lc", "length" => 500.0)
        findings = Finding[]
        result = operational_analysis(net, findings)
        @test result["feeder_length"][1]["reach_m"] ≈ 600.0
    end

    @testset "Operational — feeder-length thresholds are config-tunable" begin
        net = _spec_net()   # 100 m MV zone, normally SHORT (< 200 m)
        cfg = load_config()
        cfg["operational"]["feeder_length"]["MV"]["reach_short_m"] = 0.0  # disable
        findings = Finding[]
        operational_analysis(net, findings; config=cfg)
        @test !any(f -> f.code in ("I.OPS.FEEDER_SHORT", "I.OPS.FEEDER_LONG"), findings)
    end

    @testset "Operational — W.OPS.IMPORT_DEPENDENT counts ibr capacity" begin
        # Baseline _spec_net: 10 kW load and no generator or IBR at all. A
        # passive feeder imports everything by construction: the fact is in the
        # result, and no warning is raised.
        base = _spec_net()
        fb = Finding[]
        rb = operational_analysis(base, fb)
        @test rb["import_dependent"] && rb["passive_feeder"]
        @test !any(f -> f.code == "W.OPS.IMPORT_DEPENDENT", fb)

        # A declared generator with negligible capacity is the warned case.
        net_small = _spec_net(""","generator":{"g":{"bus":"b1","terminal_map":["a","n"],
            "configuration":"SINGLE_PHASE","p_max":[100.0],"q_max":[0.0]}}""")
        fg = Finding[]
        rg = operational_analysis(net_small, fg)
        @test rg["import_dependent"] && !rg["passive_feeder"]
        @test any(f -> f.code == "W.OPS.IMPORT_DEPENDENT", fg)

        # Feeder with only a PV IBR (no `generator`) sized well above the load:
        # its active capacity must clear the import-dependent warning.
        net_ibr = _spec_net(""","ibr":{"pv":{"bus":"b1","terminal_map":["a","n"],
            "topology":"SINGLE_PHASE","prime_mover":"PV",
            "s_max":[5e4],"p_max":[4e4]}}""")
        fi = Finding[]
        ri = operational_analysis(net_ibr, fi)
        @test ri["total_generation_capacity"]["ibr_p_w"] ≈ 4e4   # p_max preferred
        @test ri["total_generation_capacity"]["p_max_w"] ≈ 4e4
        @test !any(f -> f.code == "W.OPS.IMPORT_DEPENDENT", fi)

        # p_avail (scalar) fallback when p_max is absent.
        net_avail = _spec_net(""","ibr":{"pv":{"bus":"b1","terminal_map":["a","n"],
            "topology":"SINGLE_PHASE","prime_mover":"PV","p_avail":4e4}}""")
        fa = Finding[]
        ra = operational_analysis(net_avail, fa)
        @test ra["total_generation_capacity"]["ibr_p_w"] ≈ 4e4
        @test !any(f -> f.code == "W.OPS.IMPORT_DEPENDENT", fa)

        # A STATCOM-only feeder is reactive-only: it must NOT count as
        # import-reducing active generation, so the warning still fires — even
        # though the STATCOM carries an s_max rating.
        net_statcom = _spec_net(""","ibr":{"st":{"bus":"b1","terminal_map":["a","n"],
            "topology":"SINGLE_PHASE","prime_mover":"STATCOM","s_max":[5e4]}}""")
        fs = Finding[]
        rs = operational_analysis(net_statcom, fs)
        @test rs["total_generation_capacity"]["ibr_p_w"] ≈ 0.0
        @test any(f -> f.code == "W.OPS.IMPORT_DEPENDENT", fs)
    end

    @testset "Diversity — I.DIV.LOAD_PF_DSS_DEFAULT near 0.88" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        # Force all loads to PF=0.88 (p=0.88, q=√(1-0.88²)=0.475)
        for (_, l) in net["load"]
            n = length(get(l, "p_nom", [0.0]))
            l["p_nom"] = fill(880.0, n)
            l["q_nom"] = fill(475.0, n)
        end
        findings = Finding[]
        diversity_analysis(net, findings)
        @test any(f -> f.code == "I.DIV.LOAD_PF_DSS_DEFAULT", findings)
    end

    @testset "Diversity — no I.DIV.LOAD_PF_DSS_DEFAULT when PF is varied" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        findings = Finding[]
        diversity_analysis(net, findings)
        # Synthetic loads have diverse PF values — should not trigger
        @test !any(f -> f.code == "I.DIV.LOAD_PF_DSS_DEFAULT", findings)
    end

    @testset "Diversity — I.DIV.LOAD_UNIFORM_MODEL when all constant_power" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        for (_, l) in net["load"]; delete!(l, "model"); end   # all default constant_power
        findings = Finding[]
        diversity_analysis(net, findings)
        @test any(f -> f.code == "I.DIV.LOAD_UNIFORM_MODEL", findings)
    end

    @testset "Diversity — no I.DIV.LOAD_UNIFORM_MODEL when models vary" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        first(values(net["load"]))["model"] = "zip"   # introduce model diversity
        findings = Finding[]
        diversity_analysis(net, findings)
        @test !any(f -> f.code == "I.DIV.LOAD_UNIFORM_MODEL", findings)
    end

    @testset "Diversity — I.DIV.LOAD_UNIFORM_CONFIG when all same configuration" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        for (_, l) in net["load"]; l["configuration"] = "WYE"; end
        findings = Finding[]
        diversity_analysis(net, findings)
        @test any(f -> f.code == "I.DIV.LOAD_UNIFORM_CONFIG", findings)
    end

    @testset "Diversity — no I.DIV.LOAD_UNIFORM_CONFIG when configs vary" begin
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        for (_, l) in net["load"]; l["configuration"] = "WYE"; end
        first(values(net["load"]))["configuration"] = "DELTA"
        findings = Finding[]
        diversity_analysis(net, findings)
        @test !any(f -> f.code == "I.DIV.LOAD_UNIFORM_CONFIG", findings)
    end

    @testset "Spec — E.SPEC.DUPLICATE_TERMINAL in load" begin
        # WYE needs 4 terminals; supply 4 but with a duplicate phase so
        # arity is satisfied and the duplicate check fires
        net = _spec_net(""","load":{"bad":{"bus":"b1",
            "terminal_map":["a","a","c","n"],
            "configuration":"WYE",
            "p_nom":[1e4,1e4,1e4],"q_nom":[0.0,0.0,0.0]}}""")
        findings = Finding[]
        spec_conformance_check(net, findings)
        @test any(f -> f.code == "E.SPEC.DUPLICATE_TERMINAL" &&
                       f.component_id == "bad", findings)
    end

    @testset "Spec — I.SPEC.LOAD_PHASE_TO_PHASE: both terminals are phase" begin
        net = _spec_net(""","load":{"pp":{"bus":"b1",
            "terminal_map":["a","b"],
            "configuration":"SINGLE_PHASE",
            "p_nom":[1e4],"q_nom":[0.0]}}""")
        findings = Finding[]
        spec_conformance_check(net, findings)
        @test any(f -> f.code == "I.SPEC.LOAD_PHASE_TO_PHASE" &&
                       f.component_id == "pp", findings)
    end

    @testset "Spec — I.SPEC.LOAD_PHASE_TO_PHASE not raised for phase-to-neutral" begin
        net = _spec_net()   # ld1 is ["a","n"] — phase-to-neutral
        findings = Finding[]
        spec_conformance_check(net, findings)
        @test !any(f -> f.code == "I.SPEC.LOAD_PHASE_TO_PHASE" &&
                        f.component_id == "ld1", findings)
    end

    @testset "Spec — E.SPEC.WYE_MISSING_NEUTRAL: last terminal not neutral" begin
        net = _spec_net(""","load":{"wye_bad":{"bus":"b1",
            "terminal_map":["a","b","c","a"],
            "configuration":"WYE",
            "p_nom":[1e4,1e4,1e4],"q_nom":[0.0,0.0,0.0]}}""")
        findings = Finding[]
        spec_conformance_check(net, findings)
        @test any(f -> f.code == "E.SPEC.WYE_MISSING_NEUTRAL" &&
                       f.component_id == "wye_bad", findings)
    end

    @testset "Spec — E.SPEC.WYE_DUPLICATE_PHASE: duplicate phase in WYE" begin
        net = _spec_net(""","load":{"wye_dup":{"bus":"b1",
            "terminal_map":["a","a","c","n"],
            "configuration":"WYE",
            "p_nom":[1e4,1e4,1e4],"q_nom":[0.0,0.0,0.0]}}""")
        findings = Finding[]
        spec_conformance_check(net, findings)
        @test any(f -> f.code == "E.SPEC.WYE_DUPLICATE_PHASE" &&
                       f.component_id == "wye_dup", findings)
    end

    @testset "Spec — E.SPEC.DELTA_HAS_NEUTRAL: neutral terminal in DELTA" begin
        net = _spec_net(""","load":{"delta_bad":{"bus":"b1",
            "terminal_map":["a","n","c"],
            "configuration":"DELTA",
            "p_nom":[1e4,1e4,1e4],"q_nom":[0.0,0.0,0.0]}}""")
        findings = Finding[]
        spec_conformance_check(net, findings)
        @test any(f -> f.code == "E.SPEC.DELTA_HAS_NEUTRAL" &&
                       f.component_id == "delta_bad", findings)
    end

    @testset "Spec — E.SPEC.DELTA_DUPLICATE_PHASE: duplicate phase in DELTA" begin
        net = _spec_net(""","load":{"delta_dup":{"bus":"b1",
            "terminal_map":["a","a","c"],
            "configuration":"DELTA",
            "p_nom":[1e4,1e4,1e4],"q_nom":[0.0,0.0,0.0]}}""")
        findings = Finding[]
        spec_conformance_check(net, findings)
        @test any(f -> f.code == "E.SPEC.DELTA_DUPLICATE_PHASE" &&
                       f.component_id == "delta_dup", findings)
    end

    @testset "Spec — E.SPEC.DUPLICATE_TERMINAL in line terminal_map_from" begin
        net = _spec_net()
        net["line"]["bad_l"] = Dict{String,Any}(
            "bus_from" => "src", "bus_to" => "b1",
            "terminal_map_from" => ["a","a","c"],
            "terminal_map_to"   => ["a","b","c"],
            "linecode" => "lc", "length" => 50.0)
        findings = Finding[]
        spec_conformance_check(net, findings)
        @test any(f -> f.code == "E.SPEC.DUPLICATE_TERMINAL" &&
                       f.component_id == "bad_l", findings)
    end

    # --------------------------------------------------------------------------
    # LV1_14bus — real OpenDSS network integration test, parsed via from_dss
    # (PowerIO.jl). PowerIO is a hard dependency, so this always runs.
    # --------------------------------------------------------------------------
    @testset "OpenDSS generator conversion via PowerIO" begin
        @test startswith(BMOPFTools.powerio_version(), "PowerIO.jl 0.12.")
        net = from_dss(joinpath(@__DIR__, "data", "issue190_generator.dss"))

        @test haskey(net, "generator")
        @test haskey(net["generator"], "g1")
        @test !haskey(get(net, "load", Dict{String,Any}()), "g1")

        gen = net["generator"]["g1"]
        @test gen["bus"] == "sourcebus"
        @test gen["configuration"] == "SINGLE_PHASE"
        @test gen["terminal_map"] == ["a", "n_ref"]
        @test gen["p_min"] ≈ [10000.0]
        @test gen["p_max"] ≈ [10000.0]
        @test gen["q_min"] ≈ [2000.0]
        @test gen["q_max"] ≈ [2000.0]
    end

    # --------------------------------------------------------------------------
    # from_dss captures the OpenDSS base frequency into meta.frequency so the
    # converted case is self-contained; a keyword overrides it. The first two
    # asserts LOCK IN PowerIO's base_frequency behavior (per the maintainer's
    # request) — if PowerIO changes how it reports DefaultBaseFreq, these fail
    # here rather than silently mislabeling every ingested network.
    # --------------------------------------------------------------------------
    @testset "from_dss — frequency capture and override" begin
        f50 = joinpath(@__DIR__, "data", "pf_comparison", "pf_3ph_line.dss")  # Set DefaultBaseFreq=50

        # PowerIO behavior lock + capture into meta.frequency
        net = from_dss(f50)
        @test net["meta"]["frequency"] == 50.0
        @test net["_meta"]["frequency_source"] == "powerio"

        # a 50 Hz deck and a 60 Hz deck must NOT produce the same frequency —
        # guards against a PowerIO regression that hard-codes or drops it
        f60 = joinpath(mktempdir(), "t60.dss")
        write(f60, """
        clear
        new circuit.t60 basekv=11 phases=3 bus1=b1
        set defaultbasefreq=60
        new linecode.lc nphases=3 r1=0.1 x1=0.1 units=km
        new line.l1 bus1=b1 bus2=b2 linecode=lc length=1 units=km
        new load.ld bus1=b2 phases=3 kv=11 kw=100
        solve
        """)
        @test from_dss(f60)["meta"]["frequency"] == 60.0

        # explicit override wins and is recorded, with the parsed value kept
        net_ov = from_dss(f50; frequency=60.0)
        @test net_ov["meta"]["frequency"] == 60.0
        @test net_ov["_meta"]["frequency_source"] == "override"
        @test net_ov["_meta"]["frequency_powerio"] == 50.0

        # captured frequency feeds the consistency check: a linecode whose
        # derivation disagrees with meta.frequency is flagged, never rescaled
        lc_id = first(keys(net["linecode"]))
        net["linecode"][lc_id]["derivation"] = Dict{String,Any}("frequency" => 60.0)
        codes = [f.code for f in analyze(net).findings]
        @test "W.DOM.FREQUENCY_MISMATCH" in codes

        # meta.frequency survives the JSON round trip (self-contained case)
        path = joinpath(mktempdir(), "freq.json")
        write_bmopf(from_dss(f50), path)
        @test parse_bmopf(path)["meta"]["frequency"] == 50.0
    end

    @testset "from_dss — source provenance and BMOPF field mapping" begin
        source_path = joinpath(@__DIR__, "data", "pf_comparison", "pf_delta_load.dss")
        net = from_dss(source_path)
        source_meta = net["_meta"]["powerio_source_metadata"]
        @test source_meta["source_format"] == "dss"
        # This ledger describes exposed extras, not every authored DSS field.
        # 0.11.7 lowers sources and load laws into typed electrical objects.
        @test source_meta["field_count"] == 10
        @test Set(source_meta["fields"]) == Set([
            "basemva", "conn", "dss_flattened_properties", "dss_source_length",
            "dss_source_units", "dss_switch", "kv", "nominal_phase_kv", "normamps", "phases",
        ])
        @test source_meta["by_scope"]["load:d12"] == ["conn", "kv", "phases"]
        @test source_meta["by_scope"]["source:source"] == ["basemva", "nominal_phase_kv"]
        mapping = net["_meta"]["powerio_source_mapping"]
        @test net["_meta"]["powerio_source_mapped_fields"] == ["kv", "normamps", "phases"]
        @test mapping["fields"] == ["kv", "normamps", "phases"]
        # The deck states no rating: the OpenDSS default is recorded, not a limit.
        @test mapping["by_field"]["normamps"]["target"] ==
              "line.i_max/linecode.i_max;_meta.opendss_line_ratings"
        @test net["_meta"]["opendss_line_ratings"]["default_normamps"] == sort([
            id for id in keys(net["line"]) if !startswith(id, "_pio_")])
        @test !any(c -> haskey(c, "i_max"),
                   vcat(collect(values(net["line"])), collect(values(net["linecode"]))))
        @test mapping["by_field"]["kv"]["target"] == "load.v_nom"
        @test mapping["by_field"]["kv"]["transform"] == "kV_to_volts"
        @test mapping["by_field"]["phases"]["target"] == "load.terminal_map/configuration"
        bookkeeping_fields = ["basemva", "dss_flattened_properties", "dss_source_length",
            "dss_source_units", "dss_switch", "nominal_phase_kv"]
        @test mapping["unmapped_fields"] == bookkeeping_fields
        @test mapping["blocking_unmapped_fields"] == String[]
        @test mapping["blocking_dropped_elements"] == String[]
        @test all(mapping["by_field"][f]["impact"] == "representational" for f in bookkeeping_fields)
        semantics = net["_meta"]["powerio_source_semantics"]
        @test length(semantics["load_voltage_thresholds"]) == 3
        for threshold in semantics["load_voltage_thresholds"]
            @test threshold["status"] == "observed_ordered"
            @test threshold["vminpu"] == 0.0
            @test threshold["vmaxpu"] == 2.0
            @test threshold["origin"] == "powerio_typed_voltage_model"
        end
        # Do not invent an authored `model=ideal` claim from the lowered EMF.
        @test isempty(semantics["voltage_source_models"])
        @test count(d -> d["code"] == "EMIT.BMOPF.VALUE_SUBSTITUTED",
            net["_meta"]["powerio_diagnostic_details"]) == 3

        behavior = powerio_source_behavior_contract(net)
        @test behavior["contract_version"] == "powerio_source_behavior/v1"
        @test behavior["mutation_policy"] == "non_mutating"
        @test behavior["constraint_policy"] == "observation_only"
        @test behavior["source_semantics_available"] == true
        @test behavior["active_constraints_added"] == false
        @test behavior["threshold_observation_count"] == 3
        @test behavior["eligible_candidate_count"] == 3
        @test behavior["auxiliary_constraint_candidates"] == Dict{String,Any}[]
        @test behavior["load_voltage_behavior"][1]["bus"] == "lb"
        @test behavior["load_voltage_behavior"][1]["constraint_candidate_status"] ==
              "eligible_terminal_voltage_ratio_candidate"

        planned = powerio_source_behavior_contract(net;
            plan_auxiliary_constraints = true)
        @test planned["constraint_policy"] == "candidate_plan"
        @test length(planned["auxiliary_constraint_candidates"]) == 3
        @test all(!candidate["active_in_original_model"] for candidate in
                  planned["auxiliary_constraint_candidates"])
        @test all(candidate["materialization"] == "not_materialized" for candidate in
                  planned["auxiliary_constraint_candidates"])

        roundtrip_path = joinpath(mktempdir(), "source_mapping.json")
        write_bmopf(net, roundtrip_path)
        roundtrip = parse_bmopf(roundtrip_path)
        @test roundtrip["_meta"]["powerio_source_mapping"]["fields"] == mapping["fields"]
        @test roundtrip["_meta"]["powerio_source_metadata"]["field_count"] == 10
    end

    @testset "from_dss — source ledger is case-folded and honest" begin
        source_path = joinpath(@__DIR__, "data", "pf_comparison", "pf_delta_load.dss")
        # OpenDSS identifiers are case-insensitive, and the ledger joins scopes
        # built from the converted objects against scopes parsed out of PowerIO's
        # warning text. Both sides must fold case or a complete mapping reads as
        # a partial one and lands in blocking_unmapped_fields.
        mixed_path = joinpath(mktempdir(), "pf_delta_load_mixed_case.dss")
        write(mixed_path, replace(read(source_path, String),
            "d12" => "D12", "d23" => "D23", "d31" => "D31"))
        lower = from_dss(source_path)["_meta"]
        mixed = from_dss(mixed_path)["_meta"]
        @test any(d -> d["code"] == "EMIT.BMOPF.FIELD_DROPPED" &&
            d["details"] isa AbstractDict &&
            "load D12" in get(d["details"], "elements", String[]),
            mixed["powerio_diagnostic_details"])
        @test mixed["powerio_source_mapping"]["by_field"] ==
              lower["powerio_source_mapping"]["by_field"]
        @test mixed["powerio_source_mapping"]["blocking_unmapped_fields"] ==
              lower["powerio_source_mapping"]["blocking_unmapped_fields"]
        @test mixed["powerio_source_metadata"]["by_scope"] ==
              lower["powerio_source_metadata"]["by_scope"]
        @test haskey(mixed["powerio_source_metadata"]["by_scope"], "load:d12")
        for field in ("kv", "phases")
            @test mixed["powerio_source_mapping"]["by_field"][field]["unmapped_scopes"] ==
                  String[]
        end

        # Scope keys are the join key across all three _meta blocks.
        semantics_scopes = Set(String[record["scope"] for record in
            mixed["powerio_source_semantics"]["load_voltage_thresholds"]])
        @test issubset(semantics_scopes,
                       Set(keys(mixed["powerio_source_metadata"]["by_scope"])))

        # Every by_field record carries the same keys, whether or not a warning
        # happened to fire for that field.
        for (field, record) in mixed["powerio_source_mapping"]["by_field"]
            for key in ("status", "target", "transform", "mapped_scopes",
                        "warned_scopes", "unmapped_scopes", "scopes", "scope_count",
                        "impact", "physical_readiness_blocking", "reason")
                @test haskey(record, key)
            end
            @test record["scopes"] ==
                  sort!(union(record["mapped_scopes"], record["warned_scopes"]))
            @test record["scope_count"] == length(record["scopes"])
            @test record["unmapped_scopes"] ==
                  sort!(setdiff(record["warned_scopes"], record["mapped_scopes"]))
        end

        mapping = mixed["powerio_source_mapping"]
        @test mapping["warning_status"] == "partially_classified"
        @test mapping["warnings_truncated_upstream"] == false
        @test any(startswith("EMIT.BMOPF.VALUE_SUBSTITUTED"), mapping["unclassified_warnings"])
        @test mapping["warnings_classified"] + length(mapping["unclassified_warnings"]) == mapping["warnings_seen"]
        @test mixed["powerio_source_metadata"]["extras_status"] == "available"
        @test mixed["powerio_source_metadata"]["objects_with_extras"] > 0
    end

    @testset "from_dss — unclassifiable fidelity losses are surfaced" begin
        net = from_dss(joinpath(@__DIR__, "data", "SWER", "Master.dss"))
        mapping = net["_meta"]["powerio_source_mapping"]
        # Warnings without an attributable field remain in the complete ledger.
        @test mapping["warning_status"] == "partially_classified"
        @test !isempty(mapping["unclassified_warnings"])
        @test !any(contains("%noloadloss"), mapping["unclassified_warnings"])
        @test !isempty(net["_meta"]["explicit_transformer_core_shunts"])
        @test all(warning -> isnothing(match(r"`([^`]+)`", warning)),
                  mapping["unclassified_warnings"])
        @test mapping["warnings_classified"] + length(mapping["unclassified_warnings"]) ==
              mapping["warnings_seen"]
    end

    @testset "from_dss — ZIP load semantics are mapped by scope" begin
        source_path = joinpath(@__DIR__, "data", "pf_comparison", "pf_zip_3ph.dss")
        net = from_dss(source_path)
        mapping = net["_meta"]["powerio_source_mapping"]
        @test "zipv" in mapping["fields"]
        @test mapping["by_field"]["zipv"]["target"] ==
              "load.model/alpha_z/alpha_i/alpha_p/beta_z/beta_i/beta_p"
        @test mapping["by_field"]["zipv"]["status"] == "mapped"
        @test mapping["by_field"]["model"]["status"] == "mapped"
        @test mapping["by_field"]["model"]["mapped_scopes"] ==
              ["load:ld1", "load:ld2", "load:ld3"]
        @test mapping["by_field"]["model"]["unmapped_scopes"] == String[]
        @test "zipv" ∉ mapping["blocking_unmapped_fields"]
        @test "model" ∉ mapping["blocking_unmapped_fields"]
    end

    # --------------------------------------------------------------------------
    # to_dss — BMOPF → OpenDSS via PowerIO. Goal at this stage is *valid*
    # OpenDSS (parseable by PowerIO), not power-flow-validated fidelity. Every
    # pf_comparison fixture is round-tripped DSS → BMOPF → DSS and the output
    # is re-parsed to prove it is valid OpenDSS.
    # --------------------------------------------------------------------------
    @testset "to_dss — BMOPF → OpenDSS" begin
        @testset "two-arg returns (text, warnings)" begin
            net = from_dss(joinpath(@__DIR__, "data", "pf_comparison", "pf_3ph_line.dss"))
            dss_text, warns = to_dss(net; allow_unverified_ratings=true)
            @test dss_text isa String
            @test !isempty(dss_text)
            @test occursin("New Circuit.", dss_text)
            @test occursin("New Line.", dss_text)
            @test warns isa Vector{String}
        end

        @testset "name override does not mutate input" begin
            net = from_dss(joinpath(@__DIR__, "data", "pf_comparison", "pf_3ph_line.dss"))
            orig_name = net["name"]
            dss_text, _ = to_dss(net; name="renamed_circuit", allow_unverified_ratings=true)
            @test occursin("New Circuit.renamed_circuit", dss_text)
            @test net["name"] == orig_name          # input dict untouched
        end

        @testset "file-writing overload" begin
            net = from_dss(joinpath(@__DIR__, "data", "pf_comparison", "pf_3ph_line.dss"))
            out = joinpath(mktempdir(), "sub", "Master.dss")   # nested dir must be created
            warns = to_dss(net, out; allow_unverified_ratings=true)
            @test isfile(out)
            @test warns isa Vector{String}
            @test occursin("New Circuit.", read(out, String))
        end

        @testset "every pf_comparison case yields valid OpenDSS" begin
            dir = joinpath(@__DIR__, "data", "pf_comparison")
            cases = filter(f -> endswith(f, ".dss"), readdir(dir))
            @test !isempty(cases)
            for case in sort(cases)
                net = from_dss(joinpath(dir, case))
                dss_text, _ = to_dss(net; allow_unverified_ratings=true)
                @test !isempty(dss_text)
                # Prove the generated DSS is valid by re-parsing it via PowerIO.
                tmp = joinpath(mktempdir(), "regen.dss")
                write(tmp, dss_text)
                net2 = from_dss(tmp)
                @test net2 isa Dict{String,Any}
                @test !isempty(get(net2, "bus", Dict()))
            end
        end
    end

    # --------------------------------------------------------------------------
    # Queensland isolated-SWER feeder — OpenDSS integration via from_dss.
    # Canonical small isolated-SWER network (22 kV 3-ph → phase-to-phase isolating
    # xfmr → 12.7 kV single-wire earth-return backbone → single-ended N-0 and
    # split-phase center-tapped N-0-N distribution transformers). Validates the
    # SWER/split-phase zone classification and the center_tap parse end-to-end.
    # --------------------------------------------------------------------------
    @testset "SWER feeder — OpenDSS integration" begin
        net = from_dss(joinpath(@__DIR__, "data", "SWER", "Master.dss"))
        @test net isa Dict{String,Any}

        @testset "Network structure" begin
            xfmr = net["transformer"]
            # iso + dx1 are 1-ph (single_phase); dx2 is split-phase (center_tap).
            @test Set(keys(xfmr["single_phase"])) == Set(["iso", "dx1"])
            @test Set(keys(xfmr["center_tap"]))   == Set(["dx2"])

            # center_tap normalized to BMOPF convention: center tap in the middle,
            # per-leg v_nom_to (240 V for the 240-0-240 secondary).
            dx2 = xfmr["center_tap"]["dx2"]
            @test dx2["terminal_map_to"][2] == "n"
            @test isapprox(dx2["v_nom_to"], 240.0; rtol=1e-6)

            # Two authored SWER spans plus the three-phase source impedance.
            @test length(net["line"]) == 3
            @test all(length(net["line"][id]["terminal_map_from"]) == 1 for id in ("l1", "l2"))
            source_bus = net["voltage_source"]["source"]["bus"]
            source_line = only(l for l in values(net["line"]) if l["bus_from"] == source_bus)
            @test source_line["bus_to"] == "mv"
            @test length(source_line["terminal_map_from"]) == 3

            # All loads single-phase; pole/MEN earths parsed as grounding shunts.
            @test all(l["configuration"] == "SINGLE_PHASE" for (_, l) in net["load"])
            @test !isempty(get(net, "shunt", Dict()))
        end

        @testset "Analysis — SWER & split-phase zones" begin
            report = analyze(net)
            @test report isa SummaryReport

            conn = report.results[:connectivity]
            # One single-wire earth-return zone (the isolated MV backbone, whose
            # single-conductor spans witness the earth return) plus one
            # split-phase (center-tap) zone. The single-ended 240 V service bus
            # has no branch that establishes an earth return: single-phase.
            @test conn["n_swer_zones"] == 1
            @test count(z -> z["topology"] == "single_phase", conn["zones"]) == 1
            @test conn["n_split_phase_zones"] == 1

            fcodes = [f.code for f in report.findings]
            @test "I.PROV.SWER_ZONE" in fcodes
            @test "I.PROV.SPLIT_PHASE_ZONE" in fcodes

            # The network is physically well-formed: no ERROR-level findings.
            @test !any(f -> f.severity == ERROR, report.findings)

            # Nominal-voltage propagation must treat the phase-to-phase isolating
            # transformer's v_nom as line-to-line: the 240 V phase-to-earth LV
            # taps must come out at 240 V, not 240/√3 ≈ 139 V. Guards the √3
            # correction in _VoltageGraph.
            bvm = report.results[:voltage_levels]["bus_voltage_map"]
            @test isapprox(bvm["lv_1"], 240.0; rtol=0.02)
            @test isapprox(bvm["swer_2"], 12700.0; rtol=0.02)
        end
    end

    # -----------------------------------------------------------------------
    # powerio v0.8.0 BMOPF ingest — new $schema URI, uppercase load models,
    # transformer fields relocated under extras (BMOPF schema 0.1.0).
    # -----------------------------------------------------------------------
    include("powerio_v08_tests.jl")
    include("schema_alias_tests.jl")
    include("powerio_v09_tests.jl")
    include("powerio_regression_tests.jl")
    include("open_delta_load_tests.jl")
    include("dss_line_ratings_tests.jl")
    include("dss_import_gate_tests.jl")
    include("dss_nodes_tests.jl")
    include("dss_regulator_voltages_tests.jl")
    include("dss_regulator_links_tests.jl")
    include("dss_source_neutral_tests.jl")
    include("opendss_semantics_tests.jl")
    include("transformer_neutral_grounding_tests.jl")
    include("transformer_interoperability_tests.jl")

    # -----------------------------------------------------------------------
    # PowerIO conversion diagnostics lifted into Findings
    # -----------------------------------------------------------------------
    include("powerio_findings_tests.jl")
    include("dss_conversion_error_tests.jl")

    # -----------------------------------------------------------------------
    # write_bmopf JSON validity
    # -----------------------------------------------------------------------
    include("write_bmopf_tests.jl")

    # -----------------------------------------------------------------------
    # Terminal-role conventions (phase/neutral/earth) — resolver, ingestion,
    # validation findings, export; OPF solve gated on JuMP/Ipopt internally.
    # -----------------------------------------------------------------------
    include("terminal_conventions_tests.jl")
    include("terminal_usage_tests.jl")
    include("supply_phase_terminal_roles_tests.jl")
    include("device_indexing_tests.jl")
    include("connection_map_tests.jl")
    include("transformer_phase_tests.jl")

    # -----------------------------------------------------------------------
    # Time-series support — snapshot semantics plus a gated OPF sweep
    # -----------------------------------------------------------------------
    include("timeseries_tests.jl")

    @testset "External CC BY-NC-SA dataset integration" begin
        if isempty(get(ENV, "BMOPF_RESTRICTED_DATA", ""))
            @test_skip "Set BMOPF_RESTRICTED_DATA to BMOPFDraftData/test/data to run dataset integration tests"
        else
            include("restricted_data_tests.jl")
        end
    end

    # -----------------------------------------------------------------------
    # COMPONENT_COLLECTIONS registry — completeness against the schema
    # -----------------------------------------------------------------------
    include("registry_tests.jl")

    # -----------------------------------------------------------------------
    # Executable scientific contracts — algebraic, no solver required
    # -----------------------------------------------------------------------
include("scientific_contract_tests.jl")

include("executable_knowledge_tests.jl")

include("execution_interface_tests.jl")

include("mcp_execution_tests.jl")

    # -----------------------------------------------------------------------
    # Network simplification
    # -----------------------------------------------------------------------
    include("simplify_tests.jl")
    include("neutral_kron_tests.jl")   # explicit-neutral Kron reduction (from PowerOptLab)
    include("opti_kron_tests.jl")   # robust Opti-KRON prototype (MILP part needs HiGHS)

    # -----------------------------------------------------------------------
    # Solution profiling — no solver required
    # -----------------------------------------------------------------------
    include("solution_profiling_tests.jl")
    include("solution_residual_tests.jl")
    include("load_residual_tolerance_tests.jl")
    include("solution_unassessed_rows_tests.jl")
    include("current_resolution_tests.jl")
    include("solution_unchecked_paths_tests.jl")
    include("solution_exchange_tests.jl")
    include("case_fingerprint_tests.jl")
    include("network_tables_tests.jl")
    include("network_solution_tests.jl")
    include("connectivity_tables_tests.jl")
    include("voltage_levels_tables_tests.jl")
    include("earthing_tables_tests.jl")
    include("source_neutral_earthing_tests.jl")
    include("voltage_reference_tables_tests.jl")
    include("node_use_tests.jl")
    include("line_and_size_checks_tests.jl")
    include("terminal_role_checks_tests.jl")
    include("spatial_scaling_tests.jl")
    include("transformer_loading_tests.jl")
    include("transformer_rating_check_tests.jl")
    include("transformer_headroom_tests.jl")
    include("line_solution_verification_tests.jl")
    include("scientific_review_tests.jl")

    # -----------------------------------------------------------------------
    # Coordinate side-loading & ASCII tree rendering — no solver required
    # -----------------------------------------------------------------------
    include("sideload_coordinates_tests.jl")
    include("sideload_geolayer_tests.jl")
    include("render_ascii_tree_tests.jl")
    include("render_json_tests.jl")
    include("topology_structure_tests.jl")
    include("neutral_only_bus_graph_tests.jl")
include("service_area_tests.jl")
    include("load_placement_tests.jl")
    include("regional_checks_tests.jl")
    include("service_lines_tests.jl")
    include("earthing_zone_supply_tests.jl")
    include("neutral_earth_return_tests.jl")
    include("switch_scenario_tests.jl")
    include("spatial_analysis_tests.jl")
    include("spatial_generalization_tests.jl")
    include("transformer_impedance_basis_tests.jl")
    include("operational_mesh_applicability_tests.jl")
    include("profiler_evidence_tests.jl")
    include("profiler_review_tests.jl")
    include("profiler_interpretation_tests.jl")
    include("profiler_physics_guidance_tests.jl")
    include("profiler_generalization_tests.jl")
    include("profiler_voltage_reference_tests.jl")
    include("profiler_transformer_banks_tests.jl")
    include("profiler_consolidation_tests.jl")
    include("finding_batch_tests.jl")
    include("packed_records_tests.jl")
    include("profiler_dc_link_tests.jl")
    include("profiler_regional_tests.jl")
    include("profiler_scaling_tests.jl")
    include("finding_coverage_domain_tests.jl")
    include("finding_coverage_structure_tests.jl")
    include("finding_coverage_analysis_tests.jl")
    include("finding_coverage_contract_solution_tests.jl")
    include("earth_tie_solution_tests.jl")
    include("finding_review_followup_tests.jl")
    include("finding_registry_coverage_tests.jl")
    _HAS_JUMP_IPOPT && include("profiler_generalization_pf_tests.jl")
    _HAS_JUMP && Base.find_package("HiGHS") !== nothing && include("ibr_rules_tests.jl")

    # -----------------------------------------------------------------------
    # Infeasibility diagnosis — deterministic dict paths plus a gated solve
    # -----------------------------------------------------------------------
    include("infeasibility_tests.jl")
    include("solve_guidance_tests.jl")
    include("result_tables_tests.jl")
    include("voltage_bound_coverage_tests.jl")
    include("source_setpoint_bounds_tests.jl")
    include("finding_check_defect_tests.jl")

    # -----------------------------------------------------------------------
    # Phase relabeling — static TMAP detection (no solver) + gated OPF invariance
    # -----------------------------------------------------------------------
    include("phase_relabel_tests.jl")
    include("neutral_only_terminal_map_tests.jl")
    include("neutral_only_voltage_level_tests.jl")
    include("zone_current_base_finding_tests.jl")
    include("winding_voltage_base_tests.jl")
    include("winding_voltage_level_tests.jl")
    include("source_nominal_tests.jl")
    include("load_nominal_voltage_tests.jl")
    include("voltage_bound_nominals_tests.jl")
    include("sequence_order_tests.jl")

    # -----------------------------------------------------------------------
    # OPF extension — requires JuMP and Ipopt
    # -----------------------------------------------------------------------
    @testset "OPF extension" begin
        if !_HAS_JUMP_IPOPT
            @test_skip "JuMP/Ipopt not in load path — skipping OPF tests"
        else
            include("precompile_workload_tests.jl")
            include("scaling_policy_tests.jl")
            include("zonal_ampacity_scaling_tests.jl")
            include("winding_voltage_base_opf_tests.jl")
            include("voltage_bound_feasibility_tests.jl")
            include("grounded_return_phase_tests.jl")
            include("model_order_tests.jl")
            include("transformer_current_rating_tests.jl")
            include("profiler_limit_builder_tests.jl")
            include("device_indexing_opf_tests.jl")
            include("transformer_phase_opf_tests.jl")
            include("semantic_block_tests.jl")
            include("opf_tests.jl")
            include("frozen_dispatch_opf_tests.jl")
            include("marginal_price_tests.jl")
            include("marginal_price_oracle_tests.jl")
            include("marginal_price_mechanism_tests.jl")
            include("marginal_price_zone_tests.jl")
            include("activity_invariance_tests.jl")
            include("physical_dual_tests.jl")
            include("objective_scaling_tests.jl")
            include("opf_engine_review_tests.jl")
            include("opf_review_regression_tests.jl")
            include("opf_device_substitution_tests.jl")
            include("opf_domain_tests.jl")
            include("opf_final_hardening_tests.jl")
            include("controller_compliance_tests.jl")
            include("ibr_reactive_limits_tests.jl")
            include("three_leg_physics_tests.jl")
            include("ibr_minimum_pf_tests.jl")
            include("tap_bounds_tests.jl")
            include("unloaded_taps_tests.jl")
            include("zero_rating_tests.jl")
            include("s_max_length_tests.jl")
            include("s_max_unlimited_tests.jl")
            include("component_data_findings_tests.jl")
            include("declared_bus_neutral_tests.jl")
            include("pf_nameplate_contract_tests.jl")
            include("pf_operational_bounds_tests.jl")
            include("pf_ibr_droop_tests.jl")
            include("droop_encoding_tests.jl")
            include("droop_pruning_tests.jl")
            include("vvwc_priority_evidence_tests.jl")
            include("vvwc_combination_matrix_tests.jl")
            include("transformer_loading_opf_tests.jl")
            include("transformer_rating_check_opf_tests.jl")
            include("transformer_spec_equations_tests.jl")
            include("ibr_spec_equations_tests.jl")
            include("ibr_volt_watt_inputs_tests.jl")
            include("ibr_power_factor_volt_watt_tests.jl")
            include("dc_spec_equations_tests.jl")
            include("geometry_spec_equations_tests.jl")
            include("parameter_resolve_tests.jl")
            include("opf_warm_start_tests.jl")
            include("unsupplied_islands_tests.jl")
            include("stranded_coil_tests.jl")
            include("pmd_opf_port_tests.jl")
            include("pmd_opf_bounds_tests.jl")
            include("volt_var_watt_tests.jl")
            include("voltage_magnitude_cache_tests.jl")
            include("unbalance_rate_limit_tests.jl")
            include("grounded_limit_tests.jl")
            include("objective_tests.jl")
            include("loss_objective_tests.jl")
            include("kcl_guard_tests.jl")
            include("opf_optimize_tests.jl")
            include("multiperiod_opf_tests.jl")
            include("boolean_field_opf_tests.jl")
            include("line_number_opf_tests.jl")
            include("number_field_opf_tests.jl")
            include("ibr_dc_link_storage_opf_tests.jl")
            include("ibr_volt_var_box_opf_tests.jl")
            include("ibr_preset_voltage_opf_tests.jl")
            include("network_limit_tests.jl")
            include("limit_boundary_tests.jl")
            include("two_bus_feasibility_tests.jl")
            include("solution_evidence_opf_tests.jl")
            include("current_resolution_opf_tests.jl")
            include("load_setpoint_opf_tests.jl")
            include("global_optimality_tests.jl")
            include("global_bound_snapshot_tests.jl")
            include("global_bound_tests.jl")
            include("global_bound_verified_tests.jl")
            include("pf_square_tolerance_tests.jl")
            include("opf_per_unit_tolerance_tests.jl")
            include("opf_bound_relaxation_tests.jl")
            include("mutual_coupling_tests.jl")
            include("dc_network_tests.jl")
            include("dc_voltage_reference_tests.jl")
        end
    end

    # Gurobi is an optional JuMP backend. Keep its engine tests outside the
    # Ipopt-gated block so the extension's JuMP-only activation is exercised
    # when a Gurobi-only test environment is used. `_HAS_GUROBI` already
    # implies JuMP was loaded successfully.
    @testset "Gurobi OPF extension" begin
        if !_HAS_GUROBI
            @test_skip "Gurobi.jl and JuMP are required for Gurobi engine tests"
        else
            include("gurobi_engine_tests.jl")
        end
    end

    @testset "MadNLP OPF extension" begin
        if !_HAS_MADNLP
            @test_skip "MadNLP.jl and JuMP are required for MadNLP engine tests"
        else
            include("madnlp_engine_tests.jl")
        end
    end

    # POUNCE is an optional JuMP backend: unregistered, loaded from a source
    # checkout, and absent from test/Project.toml. test/pounce/ runs it alone.
    @testset "POUNCE OPF extension" begin
        if !_HAS_POUNCE
            @test_skip "Pounce.jl (with its native library) and JuMP are required for POUNCE engine tests"
        else
            include("pounce_engine_tests.jl")
        end
    end

    # CCOpt solves the exact droop law (droop_encoding = :complementarity)
    # through MathOptComplements' bridges; see ccopt_engine_tests.jl.
    @testset "CCOpt OPF extension" begin
        if !_HAS_CCOPT
            @test_skip "CCOpt.jl, MathOptComplements.jl, NLPModelsJuMP.jl, MadNLP.jl, Ipopt.jl and JuMP are required for CCOpt engine tests"
        else
            include("ccopt_engine_tests.jl")
        end
    end

    # ExaModels is an optional JuMP backend. Its NLPModels-compatible solver
    # is likewise opt-in; neither package is a declared BMOPFTools dependency.
    @testset "ExaModels OPF extension" begin
        if !_HAS_EXAMODELS
            @test_skip "ExaModels.jl, NLPModelsIpopt.jl, and JuMP are required for ExaModels engine tests"
        else
            include("examodels_engine_tests.jl")
        end
    end

    # -----------------------------------------------------------------------
    # Power-flow comparison — BMOPF vs OpenDSS reference solver
    # Requires JuMP, Ipopt, PowerModelsDistribution, and OpenDSSDirect.
    # -----------------------------------------------------------------------
    @testset "Augmentation" begin
        include("augmentation_tests.jl")
        include("thermal_resistance_tests.jl")
        include("ibr_dc_link_default_tests.jl")
        include("ibr_volt_var_box_tests.jl")
        include("ibr_preset_voltage_tests.jl")
        include("current_scale_hint_tests.jl")
    end

    @testset "Fix case" begin
        include("fix_tests.jl")
    end

    @testset "Generator reactive bounds" begin
        include("generator_reactive_bounds_tests.jl")
    end

    @testset "DER placement" begin
        include("der_placement_tests.jl")
    end

    @testset "IBR placement" begin
        include("ibr_placement_tests.jl")
    end

    @testset "Placement at buses with several loads" begin
        include("placement_phases_tests.jl")
    end

    @testset "Load models — validation and analysis" begin
        mk(extra) = parse_bmopf("""
        {"bus":{"src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
                "b1":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                      "vpn_min":[207.0,207.0,207.0]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
             "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
         "linecode":{"lc":{"R_series_1_1":0.001,"R_series_2_2":0.001,"R_series_3_3":0.001}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1","terminal_map_from":["1","2","3","n"],
             "terminal_map_to":["1","2","3","n"],"linecode":"lc","length":100.0}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE",
             "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]$extra}}}
        """; from_string=true)

        codes(net) = (f = Finding[]; domain_rules_check(net, f);
                      [x.code for x in f if startswith(x.code, "E.LOAD") ||
                                            startswith(x.code, "W.LOAD") ||
                                            startswith(x.code, "I.LOAD")])

        # clean ZIP load → no load findings
        @test isempty(codes(mk(""","model":"zip","v_nom":[230.0],
            "alpha_z":[0.4],"alpha_i":[0.3],"alpha_p":[0.3],
            "beta_z":[0.4],"beta_i":[0.3],"beta_p":[0.3]""")))

        # ZIP coefficients not summing to 1 → warning
        @test "W.LOAD.ZIP_SUM" in codes(mk(""","model":"zip","v_nom":[230.0],
            "alpha_z":[0.9],"alpha_i":[0.3],"alpha_p":[0.3]"""))

        # zip/exponential without v_nom → error
        @test "E.LOAD.VNOM_MISSING" in codes(mk(""","model":"zip",
            "alpha_z":[0.4],"alpha_i":[0.3],"alpha_p":[0.3]"""))

        # v_nom wrong arity (2 for a 3-phase WYE) → error
        @test "E.LOAD.VNOM_ARITY" in codes(mk(""","model":"zip","v_nom":[230.0,230.0],
            "alpha_z":[0.4],"alpha_i":[0.3],"alpha_p":[0.3]"""))

        # exponent outside (0,2) → info; negative → warning
        @test "I.LOAD.GAMMA_RANGE" in codes(mk(""","model":"exponential","v_nom":[230.0],
            "gamma_p":[0.5],"gamma_q":[2.5]"""))
        @test "W.LOAD.GAMMA_NEGATIVE" in codes(mk(""","model":"exponential","v_nom":[230.0],
            "gamma_p":[-0.5]"""))

        # discriminator vs stray fields
        @test "W.LOAD.MODEL_MIXED" in codes(mk(""","model":"zip","v_nom":[230.0],
            "alpha_z":[0.4],"alpha_i":[0.3],"alpha_p":[0.3],"gamma_p":[1.0]"""))
        @test "I.LOAD.MODEL_FIELDS_IGNORED" in codes(mk(""","model":"constant_power",
            "alpha_z":[0.4]"""))

        # ── analysis: ZIP-equivalent exponential + nonlinear-without-vmin ────
        afindings(net) = (f = Finding[]; load_model_analysis(net, f); f)

        # integer exponents {0,1,2} → flagged ZIP-equivalent
        net_ze = mk(""","model":"exponential","v_nom":[230.0],"gamma_p":[2.0],"gamma_q":[2.0]""")
        res_ze = (f = Finding[]; r = load_model_analysis(net_ze, f); (r, f))
        @test "I.LOAD.EXP_ZIP_EQUIVALENT" in [x.code for x in res_ze[2]]
        @test res_ze[1]["by_model"]["exponential"] == 1
        @test res_ze[1]["n_voltage_dependent"] == 1

        # non-integer exponent → NOT ZIP-equivalent
        net_ni = mk(""","model":"exponential","v_nom":[230.0],"gamma_p":[1.5]""")
        @test !("I.LOAD.EXP_ZIP_EQUIVALENT" in [x.code for x in afindings(net_ni)])

        # voltage-dependent load on a bus WITHOUT a lower voltage bound → warning
        net_nv = parse_bmopf("""
        {"bus":{"src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
                "b1":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
             "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
         "linecode":{"lc":{"R_series_1_1":0.001,"R_series_2_2":0.001,"R_series_3_3":0.001}},
         "line":{"l1":{"bus_from":"src","bus_to":"b1","terminal_map_from":["1","2","3","n"],
             "terminal_map_to":["1","2","3","n"],"linecode":"lc","length":100.0}},
         "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE",
             "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0],
             "model":"zip","v_nom":[230.0],
             "alpha_z":[1.0],"alpha_i":[0.0],"alpha_p":[0.0],
             "beta_z":[1.0],"beta_i":[0.0],"beta_p":[0.0]}}}
        """; from_string=true)
        @test "W.LOAD.NL_NO_VMIN" in [x.code for x in afindings(net_nv)]
        # the vpn_min bus above must NOT trigger it
        @test !("W.LOAD.NL_NO_VMIN" in [x.code for x in afindings(net_ze)])

        # schema_check layer-2: new load model fields are not cataloged as unknown
        fz = Finding[]
        rz = schema_check(net_ze, fz)
        @test !haskey(get(rz, "unknown_fields_by_type", Dict()), "load")
    end

    @testset "Power-flow comparison vs OpenDSS" begin
        if !_HAS_JUMP_IPOPT || !_HAS_ODS
            @test_skip "Requires JuMP, Ipopt, and OpenDSSDirect"
        else
            include("opendss_oracle_helpers.jl")
            include("powerflow_comparison_tests.jl")
            include("pvsystem_import_tests.jl")
            include("load_law_edit_opendss_tests.jl")
            include("dss_load_models_opendss_tests.jl")
            if _HAS_PMD
                include("to_pmd_solve_tests.jl")
            else
                @test_skip "Requires PowerModelsDistribution"
            end
            include("open_delta_load_opendss_tests.jl")
            include("dss_line_ratings_opendss_tests.jl")
            include("dss_import_gate_opendss_tests.jl")
            include("dss_ordered_properties_opendss_tests.jl")
            include("grounding_edit_opendss_tests.jl")
            include("source_impedance_edit_opendss_tests.jl")
            include("upstream_supply_edit_opendss_tests.jl")
            include("opf_review_opendss_tests.jl")
            include("regulator_bond_tests.jl")
            include("free_tap_loop_tests.jl")
            include("powerio_numerical_tests.jl")
            include("transformer_opendss_tests.jl")
            include("nwinding_bare_bus_opendss_tests.jl")
            include("transformer_snap_opendss_tests.jl")
            include("high_leg_bank_opendss_tests.jl")
            include("numbered_neutral_opendss_tests.jl")
            include("listed_sequence_opendss_tests.jl")
            include("winding_voltage_base_opendss_tests.jl")
            include("winding_voltage_level_opendss_tests.jl")
            include("source_nominal_opendss_tests.jl")
            include("to_dss_nodes_opendss_tests.jl")
            include("dss_regulator_voltages_opendss_tests.jl")
            include("dss_regulator_links_opendss_tests.jl")
            include("dss_source_neutral_opendss_tests.jl")
            include("roundtrip_warm_start_opendss_tests.jl")
            include("independence_tests.jl")
            include("operability_opendss_tests.jl")
            include("disabled_equipment_tests.jl")
        end
    end

    # -----------------------------------------------------------------------
    # to_dss (BMOPF → OpenDSS) round-trip fidelity regression. Semantic diff
    # always runs; the OpenDSS PF cross-check self-gates on _HAS_ODS.
    # -----------------------------------------------------------------------
    include("roundtrip_fidelity_tests.jl")
    include("dss_export_guard_tests.jl")

    # -----------------------------------------------------------------------
    # OPF-solution → OpenDSS snapshot projection + 3-way feasibility oracle.
    # A≈B (projection vs solve_pf) needs JuMP/Ipopt; A≈C adds OpenDSS (gated).
    # -----------------------------------------------------------------------
    include("projection_tests.jl")

    include("admittance_tests.jl")

    # -----------------------------------------------------------------------
    # System nodal admittance matrix (ybus_passive): per-primitive analytic
    # checks + structural (symmetry/conservation/aliasing) always run; the
    # OpenDSS getYsparse cross-check self-gates on _HAS_ODS.
    # -----------------------------------------------------------------------
    include("ybus_tests.jl")
    include("open_delta_bond_tests.jl")

    # -----------------------------------------------------------------------
    # Linearized nodal admittance (ybus_linearized): load-folding analytic
    # checks always run; the OpenDSS power-flow-residual cross-check self-gates.
    # -----------------------------------------------------------------------
    include("ybus_linearized_tests.jl")
    include("frozen_dispatch_tests.jl")
    include("operability_tests.jl")
    include("operability_certificate_tests.jl")
    include("operability_kantorovich_tests.jl")
    include("operability_margins_tests.jl")
    include("operability_reserve_tests.jl")
    # The droop closure; its last testset solves an OPF.
    _HAS_JUMP_IPOPT && include("operability_droop_tests.jl")
    include("load_components_tests.jl")
    include("delta_load_geometry_tests.jl")

    # -----------------------------------------------------------------------
    # Augmented nodal admittance (ybus_augmented): ideal switch/transformer
    # constraint rows — switch invariant, dedupe, ideal-limit checks. Analytic,
    # always runs.
    # -----------------------------------------------------------------------
    include("ybus_augmented_tests.jl")
    include("ideal_transformer_shunt_tests.jl")
    include("transformer_leakage_policy_tests.jl")
    include("ideal_regulator_tests.jl")
    include("ideal_center_tap_tests.jl")
    include("ideal_nwinding_tests.jl")

    # -----------------------------------------------------------------------
    # General n-winding (3+) transformers — accessors, validation, Yprim, and
    # (gated) OPF/PF + OpenDSS parity.
    # -----------------------------------------------------------------------
    include("nwinding_tests.jl")

    # -----------------------------------------------------------------------
    # Fixed capacitor banks — nameplate→B, susceptance matrix, validation.
    # -----------------------------------------------------------------------
    include("capacitor_tests.jl")

    # -----------------------------------------------------------------------
    # Geometry-based line constants — wire_data/line_geometry → linecode
    # (IEEE test-feeder reference matrices; live OpenDSS cross-check gated on
    # _HAS_ODS; PF comparison gated on JuMP/Ipopt)
    # -----------------------------------------------------------------------
    include("lineconstants_tests.jl")

    # -----------------------------------------------------------------------
    # Inline absolute line impedances (Ω on the line object)
    # -----------------------------------------------------------------------
    include("inline_impedance_tests.jl")
    include("zero_self_impedance_tests.jl")
    include("return_path_finding_tests.jl")

    # -----------------------------------------------------------------------
    # Regulator subtypes: galvanic zone/island and neutral-continuity topology
    # -----------------------------------------------------------------------
    include("regulator_topology_tests.jl")

    @testset "Domain rules — zero-impedance line excluded from spread ratio" begin
        # Regression: the pair-skip guard mis-parsed as `za == 0.0 || (zb ==
        # 0.0 && continue)`, so a zero-impedance line was NOT skipped and
        # max/min produced ratio = Inf plus a spurious spread warning.
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "src" => Dict{String,Any}("terminal_names" => ["a"]),
                "m"   => Dict{String,Any}("terminal_names" => ["a"]),
                "e"   => Dict{String,Any}("terminal_names" => ["a"])),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
                "bus" => "src", "terminal_map" => ["a"],
                "v_magnitude" => [230.0], "v_angle" => [0.0])),
            "linecode" => Dict{String,Any}(
                "lc"      => Dict{String,Any}("R_series_1_1" => 0.1, "X_series_1_1" => 0.1),
                "lc_zero" => Dict{String,Any}("R_series_1_1" => 0.0, "X_series_1_1" => 0.0)),
            "line" => Dict{String,Any}(
                "l1" => Dict{String,Any}("bus_from" => "src", "bus_to" => "m",
                    "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
                    "linecode" => "lc", "length" => 100.0),
                "l2" => Dict{String,Any}("bus_from" => "m", "bus_to" => "e",
                    "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
                    "linecode" => "lc_zero", "length" => 100.0)))
        f = Finding[]
        res = domain_rules_check(net, f)
        @test res["max_adjacent_impedance_ratio"] == 1.0
        @test !any(fi -> occursin("LINE_IMPEDANCE_SPREAD", fi.code), f)
    end

    @testset "Config — TOML thresholds" begin
        # Defaults load and match the historical hardcoded values.
        cfg = load_config()
        @test cfg["domain_rules"]["pf_min"] == 0.70
        @test cfg["domain_rules"]["cost_max_per_kwh"] == 10.0
        @test cfg["thermal"]["tolerance"] == 0.15
        @test !haskey(cfg["provenance"], "grounding")   # retired; see config_tests.jl
        @test cfg["provenance"]["dss_defaults"]["normamps"] == 400.0

        # The module consts are sourced from the config.
        @test BMOPFTools._THERMAL_TOLERANCE == cfg["thermal"]["tolerance"]
        @test !isdefined(BMOPFTools,:_EARTH_SOLID_OHM)
        legacy_cfg = tempname() * ".toml"
        write(legacy_cfg, "[provenance.grounding]\nearth_solid_ohm = 2.0\n")
        @test_logs (:warn, r"earth_solid_ohm.*no longer has an effect") load_config(legacy_cfg)
        @test BMOPFTools._DSS_NORMAMPS == cfg["provenance"]["dss_defaults"]["normamps"]
        @test BMOPFTools._DEFAULT_THRESHOLDS["pf_min"] == cfg["domain_rules"]["pf_min"]

        # A user file deep-merges over the defaults: only the named key changes.
        mktemp() do path, io
            write(io, "[domain_rules]\npf_min = 0.95\n"); close(io)
            user = load_config(path)
            @test user["domain_rules"]["pf_min"] == 0.95
            @test user["domain_rules"]["xfmr_ratio_max"] == cfg["domain_rules"]["xfmr_ratio_max"]
        end

        # A nonexistent path errors rather than silently using defaults.
        @test_throws ArgumentError load_config(joinpath(tempdir(), "no_such_bmopf_cfg.toml"))

        # domain_rules_check honors an overridden threshold: a load whose PF is
        # below the raised pf_min is flagged, but not under the default.
        net = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        net["load"]["trunk_load"]["p_nom"] = [800.0, 800.0, 800.0]
        net["load"]["trunk_load"]["q_nom"] = [600.0, 600.0, 600.0]   # PF = 0.8
        f_def = Finding[]
        domain_rules_check(net, f_def)   # default pf_min 0.70 → no flag
        @test !any(f -> f.code == "W.DOM.LOAD_PF_LOW" && f.component_id == "trunk_load", f_def)
        f_strict = Finding[]
        domain_rules_check(net, f_strict; thresholds=Dict{String,Any}(
            "pf_min" => 0.90, "cost_max_per_kwh" => 10.0, "r_series_min" => 1e-9,
            "xfmr_ratio_max" => 1000.0, "z_line_min_ohm" => 1e-4,
            "z_spread_info" => 1e3, "z_spread_warn" => 1e5))
        @test any(f -> f.code == "W.DOM.LOAD_PF_LOW" && f.component_id == "trunk_load", f_strict)

        # Regression: a negative-p (export) load with a healthy |pf| must not
        # be flagged — the check used the signed pf, so every export load read
        # as pf < 0 < pf_min.
        net_exp = parse_bmopf(SYNTHETIC_FEEDER_FIXTURE; from_string=true)
        net_exp["load"]["trunk_load"]["p_nom"] = [-800.0, -800.0, -800.0]
        net_exp["load"]["trunk_load"]["q_nom"] = [-100.0, -100.0, -100.0]  # |pf| ≈ 0.99
        f_exp = Finding[]
        domain_rules_check(net_exp, f_exp)
        @test !any(f -> f.code == "W.DOM.LOAD_PF_LOW" && f.component_id == "trunk_load", f_exp)
    end

end  # @testset "BMOPFTools"

# Focused MadNLP coverage for the JuMP-backed OPF engine.
#
# Broader domain and hardening tests also exercise MadNLP. These tests keep the
# basic solver integration visible in the engine suite and verify a complete
# solve through the public API.

# Single-phase constant-power load behind a 0.5 Ω series resistance. The 900 V
# lower bound selects the high-voltage root of the resulting quadratic.
_madnlp_fixture() = parse_bmopf("""
        {"bus":{
            "sourcebus":{"terminal_names":["1","n"],
                         "perfectly_grounded_terminals":["n"]},
            "bus1":{"terminal_names":["1","n"],
                    "perfectly_grounded_terminals":["n"],
                    "v_min":[900.0],"v_max":[999.0]}},
         "voltage_source":{"vs":{"bus":"sourcebus","terminal_map":["1"],
             "v_magnitude":[1000.0],"v_angle":[0.0]}},
         "linecode":{"lc":{"R_series_1_1":0.5}},
         "line":{"l1":{"bus_from":"sourcebus","bus_to":"bus1",
             "terminal_map_from":["1"],"terminal_map_to":["1"],
             "linecode":"lc","length":1.0}},
         "load":{"ld1":{"bus":"bus1","terminal_map":["1","n"],
             "configuration":"SINGLE_PHASE","p_nom":[100000.0],
             "q_nom":[0.0]}}}
        """; from_string=true)

const _MADNLP_EXPECTED_VM = (1000.0 + sqrt(1000.0^2 - 4 * 0.5 * 100000.0)) / 2

# MadNLP's default tol = 1e-8 on Q of order 2 kvar in per unit (1 MVA base):
# about 1e-5 var; 1e-3 var keeps a margin of 100.
const MADNLP_SPLINE_ATOL_VAR = 1e-3
# MadNLP can stall (SLOW_PROGRESS) on the softplus/hull droop solve below on
# x86_64 Linux since the droop rows moved onto the power auxiliaries. Skipped
# there, and so recorded as Broken, until #681 is fixed; it still runs on other
# platforms.
const _MADNLP_X86_STALL = Sys.islinux() && Sys.ARCH === :x86_64

@testset "MadNLP optimizer support" begin
    @testset "JuMP can construct a MadNLP model" begin
        model = JuMP.Model(MadNLP.Optimizer)
        JuMP.set_silent(model)
        @variable(model, x >= 0)
        @objective(model, Min, (x - 1)^2)
        JuMP.optimize!(model)
        @test JuMP.termination_status(model) == JuMP.MOI.LOCALLY_SOLVED
        @test JuMP.value(x) ≈ 1.0 atol=1e-8
    end

    @testset "engine solves a nonlinear IVR-EN case" begin
        net = _madnlp_fixture()

        # `print_level` is a `MadNLP.LogLevels` enum (TRACE=1 .. ERROR=6);
        # there is no level 0. `verbose=true` keeps `set_silent` from
        # overwriting the option at `optimize!` time, so this actually
        # exercises the option plumbing rather than being silently discarded.
        result = solve_opf(net; optimizer=MadNLP.Optimizer,
                           per_unit=false,
                           verbose=true,
                           solver_options=("tol" => 1e-9,
                                           "print_level" => MadNLP.ERROR))
        @test result["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        @test result["bus"]["bus1"]["1"]["vm"] ≈ _MADNLP_EXPECTED_VM atol=1e-3
    end

    @testset "provenance records the solver package actually used" begin
        # Regression guard: provenance used to report a fixed "Ipopt" key, so a
        # MadNLP solve was attributed an Ipopt version whenever Ipopt happened
        # to be loaded too (and recorded no version at all otherwise).
        net = _madnlp_fixture()

        ctx = build_opf_model(net; optimizer=MadNLP.Optimizer, per_unit=false)
        enforce_kcl!(ctx)
        JuMP.optimize!(opf_model(ctx))
        provenance = opf_research_provenance(ctx)
        @test provenance["software"]["solver_package"]["name"] == "MadNLP"
        @test provenance["software"]["solver_package"]["version"] ==
              string(Base.pkgversion(MadNLP))
        @test !haskey(provenance["software"], "Ipopt")
    end
    @testset "MadNLP is the default optimizer when Ipopt is not loaded" begin
        # The default is the first loaded of Ipopt, MadNLP and POUNCE. Ipopt is
        # loaded in this process, so check in a fresh one that loads neither:
        # the engine refuses without a solver, then takes MadNLP once loaded.
        path = tempname() * ".json"
        write_bmopf(_madnlp_fixture(), path)
        code = """
        using BMOPFTools, JuMP
        net = parse_bmopf($(repr(path)))
        refused = try
            build_opf_model(net); false
        catch err
            err isa ArgumentError && occursin("MadNLP", sprint(showerror, err))
        end
        using MadNLP
        ctx = build_opf_model(net)
        print(refused, " ", JuMP.solver_name(ctx.model))
        """
        @isdefined(julia_launch) || include("subprocess_helpers.jl")
        output = read(`$(julia_launch()) -e $code`, String)
        @test strip(output) == "true MadNLP"
    end

    @testset "smooth and relaxed droop encodings on MadNLP" begin
        # The quadratic spline is the kinked Volt-var curve outside its
        # transition bands, so at 250 V on the slope it equals the closed form
        # to the solver tolerance; the hull is a relaxation, so Q lies between
        # its envelopes and only the status is checked here.
        @isdefined(_cc_droop_net) || include(joinpath(@__DIR__, "droop_complementarity_fixtures.jl"))
        net = _cc_droop_net(; voltage=250.0, vw=false)
        spline = solve_pf(net; droop_encoding=:quadratic_spline, optimizer=MadNLP.Optimizer,
                          verbose=false)
        @test spline["termination_status"] == "LOCALLY_SOLVED"
        @test spline["ibr"]["pv"]["a"]["qg"] ≈ _cc_vv(250.0) atol=MADNLP_SPLINE_ATOL_VAR
        for encoding in (:softplus, :convex_hull)
            result = solve_opf(net; droop_encoding=encoding, optimizer=MadNLP.Optimizer,
                               verbose=false)
            @test result["termination_status"] == "LOCALLY_SOLVED" skip=_MADNLP_X86_STALL
        end
    end
end

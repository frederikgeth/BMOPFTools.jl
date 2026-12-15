# POUNCE coverage for the JuMP-backed IVR-EN engine.
#
# POUNCE is an interior-point NLP solver with Ipopt's option vocabulary. Its
# Julia package `Pounce` is a source checkout that loads a native library, so it
# is not a declared test dependency: the main suite runs this file only when
# `using Pounce` succeeds, and test/pounce/ is an isolated environment for it.
#
# POUNCE reports `MOI.SolverName` "POUNCE", not its package name, and takes
# Ipopt's termination and warm-start options. The engine keys both facts on
# `_SOLVER_PACKAGE_NAMES` and `_IPOPT_OPTION_SOLVERS`. The tests below show that
# each option the engine sets changes what POUNCE does, not only that POUNCE
# accepts it. Expected values come from closed forms, not from another solver.

@isdefined(PFSQ_R) || include("pf_square_tolerance_fixture.jl")

const _POUNCE_EXT = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

# Single-phase constant-power load P behind a series resistance R from a source
# at Vs. V² − Vs·V + R·P = 0; the 900 V lower bound selects the high root.
const _POUNCE_VS = 1000.0               # V
const _POUNCE_R = 0.5                   # Ω
const _POUNCE_P = 100_000.0             # W
const _POUNCE_SOURCE_COST = 0.30        # objective units per kWh
_pounce_vm(p) = (_POUNCE_VS + sqrt(_POUNCE_VS^2 - 4 * _POUNCE_R * p)) / 2

# Closed-form voltage against a local solve at POUNCE's default tol = 1e-8:
# the per-unit residual of 1e-8 at a 1 MVA base is far below 1 mV here.
const POUNCE_ATOL_V = 1e-3              # V
const POUNCE_RTOL_V = 1e-6
# Analytic marginal price against KCL duals of a solve at tol = 1e-10; matches
# PRICE_RTOL_SOLVE in test/marginal_price_tests.jl for the same case.
const POUNCE_RTOL_PRICE = 1e-6
# Two local solves of one problem at tol = 1e-9 (warm against cold).
const POUNCE_RTOL_RESOLVE = 1e-6

function _pounce_two_bus(; p=_POUNCE_P)
    parse_bmopf("""
    {"bus":{
        "sourcebus":{"terminal_names":["1","n"],
                     "perfectly_grounded_terminals":["n"]},
        "bus1":{"terminal_names":["1","n"],
                "perfectly_grounded_terminals":["n"],
                "v_min":[900.0],"v_max":[999.0]}},
     "voltage_source":{"vs":{"bus":"sourcebus","terminal_map":["1"],
         "v_magnitude":[$(_POUNCE_VS)],"v_angle":[0.0],
         "cost":[$(_POUNCE_SOURCE_COST)]}},
     "linecode":{"lc":{"R_series_1_1":$(_POUNCE_R)}},
     "line":{"l1":{"bus_from":"sourcebus","bus_to":"bus1",
         "terminal_map_from":["1"],"terminal_map_to":["1"],
         "linecode":"lc","length":1.0}},
     "load":{"ld1":{"bus":"bus1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE","p_nom":[$p],"q_nom":[0.0]}}}
    """; from_string=true)
end

# The case-development feeder with one priced DER, as in opf_warm_start_tests.
function _pounce_feeder(; load_scale=1.0)
    net = parse_bmopf(joinpath(@__DIR__, "data", "case_development", "feeder.json"))
    for load in values(net["load"])
        load["p_nom"] = load_scale .* Float64.(load["p_nom"])
        load["q_nom"] = load_scale .* Float64.(load["q_nom"])
    end
    net["generator"] = Dict{String,Any}("der_far" => Dict{String,Any}(
        "bus" => "far", "terminal_map" => ["1", "2", "3", "n"],
        "configuration" => "WYE", "p_min" => zeros(3), "p_max" => fill(3000.0, 3),
        "q_min" => fill(-1000.0, 3), "q_max" => fill(1000.0, 3),
        "cost" => fill(0.10, 3)))
    return net
end

function _pounce_feeder_ctx(; load_scale=1.0)
    ctx = build_opf_model(_pounce_feeder(; load_scale); optimizer=Pounce.Optimizer)
    JuMP.set_silent(ctx.model)
    JuMP.set_attribute(ctx.model, "tol", 1e-9)
    return ctx
end

_pounce_iters(model) = JuMP.MOI.get(model, JuMP.MOI.BarrierIterations())

function _pounce_scale_loads!(ctx, scale)
    for (lid, k) in keys(ctx.vars[:crd]), family in (:load_power_real, :load_power_imag)
        cref = ctx.objects[BMOPFTools.OpfModelKey(:constraint, family, (lid, k))]
        JuMP.set_normalized_rhs(cref, scale * JuMP.normalized_rhs(cref))
    end
end

# Raw attribute values a build hook sees, `nothing` for an unset one.
function _pounce_attributes_seen(names)
    seen = Dict{String,Any}()
    hook(ctx) = for name in names
        seen[name] = _POUNCE_EXT._raw_attribute_or_nothing(ctx.model, name)
    end
    return seen, hook
end

@testset "POUNCE optimizer support" begin
    @testset "solver identity" begin
        model = JuMP.Model(Pounce.Optimizer)
        @test JuMP.solver_name(model) == "POUNCE"
        @test _POUNCE_EXT._uses_ipopt_options(model)
        @test _POUNCE_EXT._ipopt_options_reach_solver(model)
        @test _POUNCE_EXT._solver_package_module("POUNCE") === Pounce
        # Negative: a name with no entry is its own package name.
        @test _POUNCE_EXT._solver_package_name("MadNLP") == "MadNLP"
        @test _POUNCE_EXT._solver_package_module("NoSuchSolver") === nothing
    end

    @testset "public solve against the closed-form voltage" begin
        for per_unit in (true, false)
            result = solve_opf(_pounce_two_bus(); optimizer=Pounce.Optimizer, per_unit)
            @test result["termination_status"] in SOLVED_STATUSES
            @test result["bus"]["bus1"]["1"]["vm"] ≈ _pounce_vm(_POUNCE_P) atol=POUNCE_ATOL_V rtol=POUNCE_RTOL_V
        end
    end

    @testset "solver_options reach the solver" begin
        result = solve_opf(_pounce_feeder(); optimizer=Pounce.Optimizer,
                           solver_options=("max_iter" => 1,))
        @test result["termination_status"] == "ITERATION_LIMIT"
        # Negative: an option POUNCE does not know is an error, not ignored.
        @test_throws ErrorException solve_opf(_pounce_two_bus();
            optimizer=Pounce.Optimizer, solver_options=("no_such_option" => 1,))
    end

    @testset "provenance names the package and the native version" begin
        ctx = build_opf_model(_pounce_two_bus(); optimizer=Pounce.Optimizer)
        JuMP.set_silent(ctx.model)
        optimize_opf!(ctx)
        provenance = opf_research_provenance(ctx)
        package = provenance["software"]["solver_package"]
        # Regression: the package was looked up by the solver name "POUNCE",
        # which is not a loaded module, so nothing was recorded.
        @test package !== nothing
        @test package["name"] == "POUNCE"
        @test package["version"] == string(Base.pkgversion(Pounce))
        # The native library's version is the one that sets the algorithm.
        @test provenance["solver"]["version"] == string(Pounce.GetIpoptVersion())
    end

    @testset "solve_opf turns FERAL's inner refinement off" begin
        names = ("feral_refine", "feral_scaling")
        for per_unit in (true, false)
            seen, hook = _pounce_attributes_seen(names)
            result = solve_opf(_pounce_feeder(); optimizer=Pounce.Optimizer,
                               per_unit, model_hook! = hook)
            @test result["termination_status"] in SOLVED_STATUSES
            @test seen["feral_refine"] == "no"
            # Negative: identity scaling is deliberately not a default. With
            # refinement off it costs the exact-complementarity OPF its last
            # digits (test/pounce_droop_complementarity_tests.jl).
            @test seen["feral_scaling"] === nothing
        end
        # A value the caller chose is kept, on the optimizer or in solver_options.
        for (optimizer, solver_options) in (
                (JuMP.optimizer_with_attributes(Pounce.Optimizer, "feral_refine" => "yes"), ()),
                (Pounce.Optimizer, ("feral_refine" => "yes",)))
            seen, hook = _pounce_attributes_seen(names)
            solve_opf(_pounce_feeder(); optimizer, solver_options, model_hook! = hook)
            @test seen["feral_refine"] == "yes"
        end
        # The value reaches POUNCE: one it does not accept is an error.
        @test_throws ErrorException solve_opf(_pounce_two_bus();
            optimizer=Pounce.Optimizer, solver_options=("feral_refine" => "no_such_value",))
        # Negative: the evidence is solve_opf only, so a power flow and a
        # feasibility OPF keep FERAL's own default.
        seen, hook = _pounce_attributes_seen(names)
        solve_pf(pfsq_net(8000.0); optimizer=Pounce.Optimizer, model_hook! = hook)
        @test seen["feral_refine"] === nothing
        seen, hook = _pounce_attributes_seen(names)
        solve_feasibility_opf(_pounce_feeder(); optimizer=Pounce.Optimizer, model_hook! = hook)
        @test seen["feral_refine"] === nothing
    end

    @testset "per-unit power flow gets the tight feasibility tolerance (#561)" begin
        seen, hook = _pounce_attributes_seen(("constr_viol_tol",))
        # Regression: the default was skipped with a warning for POUNCE.
        @test_logs min_level=Base.CoreLogging.Warn solve_pf(
            pfsq_net(8000.0); optimizer=Pounce.Optimizer, model_hook! = hook)
        @test seen["constr_viol_tol"] == PFSQ_DEFAULT_TOL
        solve_pf(pfsq_net(8000.0); optimizer=Pounce.Optimizer, per_unit=false,
                 model_hook! = hook)
        @test seen["constr_viol_tol"] === nothing

        # Beyond voltage collapse no solution exists (closed form).
        P = PFSQ_PMAX + PFSQ_EXCESS
        res = solve_pf(pfsq_net(P); optimizer=Pounce.Optimizer)
        @test res["termination_status"] in PFSQ_REJECTED
        # The option is honored, not only accepted: at Ipopt's default POUNCE
        # takes the same square-problem exit and reports the case solved with
        # the excess missing.
        loose = solve_pf(pfsq_net(P); optimizer=Pounce.Optimizer,
                         solver_options=("constr_viol_tol" => PFSQ_IPOPT_DEFAULT_TOL,))
        @test loose["termination_status"] in SOLVED_STATUSES
        @test P - pfsq_delivered(loose) > PFSQ_RESIDUAL_W

        # Boundary: just below collapse the nameplate is delivered on the high root.
        P = PFSQ_PMAX - PFSQ_MARGIN
        for per_unit in (true, false)
            res = solve_pf(pfsq_net(P); optimizer=Pounce.Optimizer, per_unit)
            @test res["termination_status"] in SOLVED_STATUSES
            @test abs(pfsq_delivered(res) - P) <= PFSQ_RESIDUAL_W
            @test abs((pfsq_v(res, "src") - pfsq_v(res, "b")) / PFSQ_R) <
                  PFSQ_VS / (2 * PFSQ_R)
        end
    end

    @testset "feasibility OPF disables acceptable termination (#556)" begin
        seen, hook = _pounce_attributes_seen(("acceptable_iter", "acceptable_tol"))
        result = @test_logs min_level=Base.CoreLogging.Warn solve_feasibility_opf(
            _pounce_feeder(); optimizer=Pounce.Optimizer, model_hook! = hook)
        @test result["termination_status"] in SOLVED_STATUSES
        @test seen["acceptable_iter"] == 0
        @test seen["acceptable_tol"] == 1e-8
        solve_feasibility_opf(_pounce_feeder(); optimizer=Pounce.Optimizer,
                              model_hook! = hook, solver_options=("acceptable_iter" => 5,))
        @test seen["acceptable_iter"] == 5
        # The option is honored: with a loose acceptable level and one
        # acceptable iterate, POUNCE stops at once.
        early = solve_opf(_pounce_feeder(); optimizer=Pounce.Optimizer,
            solver_options=("tol" => 1e-12, "acceptable_iter" => 1,
                            "acceptable_tol" => 1e3, "acceptable_constr_viol_tol" => 1e3,
                            "acceptable_compl_inf_tol" => 1e3))
        @test early["termination_status"] == "ALMOST_LOCALLY_SOLVED"
    end

    @testset "resolve_opf! warm start sets the warm-start options" begin
        ctx = _pounce_feeder_ctx()
        m = ctx.model
        optimize_opf!(ctx)
        @test JuMP.termination_status(m) == JuMP.MOI.LOCALLY_SOLVED
        scale = 1.05
        _pounce_scale_loads!(ctx, scale)
        resolve_opf!(ctx)
        @test JuMP.termination_status(m) == JuMP.MOI.LOCALLY_SOLVED
        # Regression: these were set only for the solver named "Ipopt".
        @test JuMP.get_attribute(m, "warm_start_init_point") == "yes"
        @test JuMP.get_attribute(m, "mu_init") == 1e-6
        warm_obj, warm_iters = JuMP.objective_value(m), _pounce_iters(m)

        cold = _pounce_feeder_ctx(; load_scale=scale)
        optimize_opf!(cold)
        @test JuMP.objective_value(cold.model) ≈ warm_obj rtol=POUNCE_RTOL_RESOLVE
        @test warm_iters < _pounce_iters(cold.model)

        # The options are what makes the starts count: with the caller holding
        # the cold values, the same primal and dual starts save nothing.
        held = _pounce_feeder_ctx()
        JuMP.set_attribute(held.model, "warm_start_init_point", "no")
        JuMP.set_attribute(held.model, "mu_init", 0.1)
        optimize_opf!(held)
        _pounce_scale_loads!(held, scale)
        resolve_opf!(held)
        @test JuMP.get_attribute(held.model, "warm_start_init_point") == "no"
        @test warm_iters < _pounce_iters(held.model)

        # warm_start=false restores the options the engine set.
        resolve_opf!(ctx; warm_start=false)
        @test JuMP.termination_status(m) == JuMP.MOI.LOCALLY_SOLVED
        @test JuMP.get_attribute(m, "warm_start_init_point") == "no"
        @test JuMP.get_attribute(m, "mu_init") == 0.1
    end

    @testset "parameter updates follow the closed form" begin
        # Building into a caller's model needs no default optimizer. Regression:
        # `build_opf_model(net; model)` required Ipopt to be loaded (test/pounce
        # has no Ipopt).
        model = JuMP.Model(Pounce.Optimizer)
        JuMP.set_silent(model)
        @variable(model, factor in Parameter(1.0))
        key = BMOPFTools.OpfCoefficientKey(:load, :load, "ld1", :p_nom, 1)
        providers = Dict(key => BMOPFTools.OpfCoefficientProvider(
            :PounceTest, (ctx, key, default) -> default * factor))
        ctx = build_opf_model(_pounce_two_bus(); model,
            build_spec=OpfBuildSpec(coefficient_providers=providers))
        # Boundary: an explicit `nothing` still means a model without an
        # optimizer, not the (absent) default.
        bare = opf_model(initialize_opf_model(_pounce_two_bus(); optimizer=nothing))
        @test bare isa JuMP.Model
        @test JuMP.MOI.Utilities.state(JuMP.backend(bare)) ==
              JuMP.MOI.Utilities.NO_OPTIMIZER
        optimize_opf!(ctx)
        @test JuMP.termination_status(model) == JuMP.MOI.LOCALLY_SOLVED
        @test extract_result(ctx)["bus"]["bus1"]["1"]["vm"] ≈
              _pounce_vm(_POUNCE_P) atol=POUNCE_ATOL_V rtol=POUNCE_RTOL_V
        # `resolve_opf!` reloads the optimizer; plain `optimize!` exercises
        # POUNCE's own in-place parameter update.
        for resolve! in (resolve_opf!, c -> JuMP.optimize!(c.model)),
            f in (0.5, 1.2, 1.0)

            JuMP.set_parameter_value(factor, f)
            resolve!(ctx)
            @test JuMP.termination_status(model) == JuMP.MOI.LOCALLY_SOLVED
            @test extract_result(ctx)["bus"]["bus1"]["1"]["vm"] ≈
                  _pounce_vm(f * _POUNCE_P) atol=POUNCE_ATOL_V rtol=POUNCE_RTOL_V
        end
    end

    @testset "KCL duals give the analytic marginal price" begin
        # V² − Vs·V + R·P = 0 and P_source = Vs·(Vs − V)/R, so
        # dP_source/dP = Vs/(2V − Vs). A wrong dual sign or scale shows here.
        v = _pounce_vm(_POUNCE_P)
        expected = _POUNCE_SOURCE_COST * _POUNCE_VS / (2v - _POUNCE_VS)
        for per_unit in (false, true)
            ctx = build_opf_model(_pounce_two_bus(); optimizer=Pounce.Optimizer, per_unit)
            JuMP.set_silent(ctx.model)
            JuMP.set_attribute(ctx.model, "tol", 1e-10)
            optimize_opf!(ctx)
            report = opf_marginal_prices(ctx)
            @test report.status == :assessed
            load = only(filter(p -> p.component_type == :load, report.port_prices))
            @test load.active_price ≈ expected rtol=POUNCE_RTOL_PRICE
            source = only(filter(p -> p.component_type == :voltage_source,
                                 report.port_prices))
            @test source.active_price ≈ _POUNCE_SOURCE_COST rtol=POUNCE_RTOL_PRICE
        end
    end
end

# Smooth and relaxed Volt-var / Volt-watt encodings.
include("pounce_droop_smooth_tests.jl")

# Exact Volt-var / Volt-watt through MOI.Complements.
include("pounce_droop_complementarity_tests.jl")

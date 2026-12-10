# CCOpt as a JuMP backend: droop_encoding = :complementarity through
# MathOptComplements' bridges, against the closed-form droop cases.
#
# CCOpt accepts a complementarity pair only as two variables in
# `ComplementsWithSetType{Nonnegatives}`. BMOPFMathOptComplementsExt adds the
# exact bridges that rewrite the engine's `[t - z, t] ∈ MOI.Complements(2)` into
# that form when CCOpt is attached, and no bridge that would let Ipopt or MadNLP
# accept a pair.
#
# Expected values are the closed-form curves in droop_complementarity_fixtures.jl.
# The tolerance is CCOpt's own termination test, not a fitted constant. CCOpt's
# relaxation solver counts the largest pair residual max(a·b, −a, −b) in its
# primal infeasibility, so LOCALLY_SOLVED means every pair (t − z, t) has a
# product of at most `tol`. Then |t − max(0, z)| ≤ min(tol/|z|, √tol) in the
# dimensionless knot scale z = (U − x̄)/s, and the law misses the closed form by
# at most Σ |Δslope|·S·min(tol·S/|U − x̄|, √tol) over the knots, with S the knot
# scale in volts.

@isdefined(_cc_droop_net) || include(joinpath(@__DIR__, "droop_complementarity_fixtures.jl"))

# MadNLP's default `tol`, which CCOpt passes to every relaxed solve.
const CCOPT_TOL = 1e-8
# The bound below is attained to five digits at a point 3.5 V from a Volt-watt
# knot: CCOpt stops as soon as the largest pair residual reaches `tol`. A factor
# of 2 leaves room for the barrier slack of the epigraph rows (Volt-watt's
# concave knot) and for roundoff in the recomputed law.
const CCOPT_BOUND_MARGIN = 2.0

# Knot scale in volts. The engine fixes s = max(1, |x̄|) in working units, so
# S = |x̄| in SI and max(|x̄|, v_base) in per unit; the larger covers both.
_ccopt_knot_scale(x̄, v_base) = max(abs(x̄), v_base)

# Worst-case deviation of a piecewise-linear law from its closed form at the
# solver's termination, for knots `x̄` with slope changes `Δ` (output per volt).
function _ccopt_law_bound(U, knots, slope_changes; v_base)
    total = 0.0
    for (x̄, Δ) in zip(knots, slope_changes)
        S = _ccopt_knot_scale(x̄, v_base)
        d = abs(U - x̄)
        hinge = d == 0 ? sqrt(CCOPT_TOL) : min(CCOPT_TOL * S / d, sqrt(CCOPT_TOL))
        total += abs(Δ) * S * hinge
    end
    return CCOPT_BOUND_MARGIN * total
end

# Volt-var 207/220/240/258 V and the slope changes of `_cc_vv` (var per volt).
const _CCOPT_VV_KNOTS = (207.0, 220.0, 240.0, 258.0)
const _CCOPT_VV_SLOPES = (-6000 * 0.44 / 13, 6000 * 0.44 / 13, -6000 * 0.6 / 18, 6000 * 0.6 / 18)
# Volt-watt 253/260 V (W per volt); the DC droop line's knots (W per volt).
const _CCOPT_VW_KNOTS = (253.0, 260.0)
const _CCOPT_VW_SLOPES = (-6000 * 0.8 / 7, 6000 * 0.8 / 7)
const _CCOPT_DC_KNOTS = (789.0, 805.0)
const _CCOPT_DC_SLOPES = (1 / 0.001, -1 / 0.001)

@testset "CCOpt: exact droop via MathOptComplements (PSK-000013)" begin
    @testset "solver identity and provenance" begin
        model = JuMP.Model(CCOpt.Optimizer)
        @test JuMP.solver_name(model) == "CCOpt"
        ctx = build_opf_model(_cc_droop_net(; voltage=230.0, vw=false);
                              droop_encoding=:complementarity, optimizer=CCOpt.Optimizer)
        JuMP.set_silent(ctx.model)
        optimize_opf!(ctx)
        @test JuMP.termination_status(ctx.model) == JuMP.MOI.LOCALLY_SOLVED
        package = opf_research_provenance(ctx)["software"]["solver_package"]
        @test package !== nothing
        @test package["name"] == "CCOpt"
        @test package["version"] == string(Base.pkgversion(CCOpt))
    end

    @testset "the bridges are added for CCOpt only" begin
        ext = Base.get_extension(BMOPFTools, :BMOPFMathOptComplementsExt)
        @test ext !== nothing
        provider = ext._add_structural_complementarity_bridges!
        @test provider in BMOPFTools._COMPLEMENTARITY_BRIDGE_PROVIDERS
        @test provider(JuMP.Model(CCOpt.Optimizer))
        @test !provider(JuMP.Model(Ipopt.Optimizer))
        @test !provider(JuMP.Model(MadNLP.Optimizer))
        @test !provider(JuMP.Model())             # no optimizer attached yet
        # With MathOptComplements loaded, solvers without native pairs are
        # still refused rather than given a smoothed reformulation.
        for optimizer in (Ipopt.Optimizer, MadNLP.Optimizer)
            @test_throws ArgumentError solve_pf(_cc_droop_net(; voltage=250.0, vw=false);
                droop_encoding=:complementarity, optimizer, verbose=false)
        end
    end

    @testset "Volt-var in the power flow lands on the kinked curve" begin
        # Deadband, just past a knot (where the smooth encodings are off by
        # ~1e2 var and the bound is widest), on the slope, beyond the last knot.
        for voltage in (230.0, 240.5, 250.0, 262.0), per_unit in (false, true)
            result = solve_pf(_cc_droop_net(; voltage, vw=false); per_unit,
                              droop_encoding=:complementarity, optimizer=CCOpt.Optimizer,
                              verbose=false)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            bound = _ccopt_law_bound(voltage, _CCOPT_VV_KNOTS, _CCOPT_VV_SLOPES; v_base=voltage)
            @test abs(result["ibr"]["pv"]["a"]["qg"] - _cc_vv(voltage)) <= bound
            row = result["droop_law_residual"]["pv"]["1"]["volt_var"]
            @test row["monitored_voltage_V"] ≈ voltage rtol=RTOL_IDENTITY
            @test abs(row["deviation_var"]) <= bound
            block = result["complementarity"]
            @test block["n_pairs"] == 4
            @test block["solver_certificate"] === nothing
        end
    end

    @testset "Volt-watt cap in the OPF is the kinked curve" begin
        for voltage in (245.0, 256.5, 265.0), per_unit in (false, true)
            net = _cc_droop_net(; voltage, vv=false)
            inv = net["ibr"]["pv"]
            inv["p_min"] = [0.0]; inv["p_max"] = [6000.0]
            inv["q_min"] = [0.0]; inv["q_max"] = [0.0]
            net["voltage_source"]["source"]["cost"] = [1.0]
            result = solve_opf(net; per_unit, droop_encoding=:complementarity,
                               optimizer=CCOpt.Optimizer, verbose=false)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            bound = _ccopt_law_bound(voltage, _CCOPT_VW_KNOTS, _CCOPT_VW_SLOPES; v_base=voltage)
            @test abs(result["ibr"]["pv"]["a"]["pg"] - _cc_vw(voltage)) <= bound
            @test result["droop_law_residual"]["pv"]["1"]["volt_watt"]["excess_W"] <= bound
        end
    end

    @testset "DC converter droop in the power flow lands on the saturated law" begin
        for v_master in (780.0, 795.0, 802.0, 810.0), per_unit in (false, true)
            result = solve_pf(_cc_dc_droop_net(v_master); per_unit,
                              droop_encoding=:complementarity, optimizer=CCOpt.Optimizer,
                              verbose=false)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            bound = _ccopt_law_bound(v_master, _CCOPT_DC_KNOTS, _CCOPT_DC_SLOPES; v_base=v_master)
            @test abs(result["ibr"]["vD"]["a"]["pg"] - _cc_dc_law(v_master)) <= bound
            @test abs(result["droop_law_residual"]["vD"]["dc"]["deviation_W"]) <= bound
            @test result["complementarity"]["n_pairs"] == 2
        end
    end

    @testset "no certificate: the solution check says so" begin
        # CCOpt reports no stationarity certificate, so profile_solution warns
        # that the exact law's solution is uncertified.
        net = _cc_droop_net(; voltage=250.0, vw=false)
        result = solve_opf(net; droop_encoding=:complementarity, optimizer=CCOpt.Optimizer,
                           verbose=false)
        @test result["termination_status"] == "LOCALLY_SOLVED"
        findings = BMOPFTools.Finding[]
        BMOPFTools.solution_check(net, result, findings)
        codes = Set(f.code for f in findings)
        @test "W.SOL.COMPLEMENTARITY_UNCERTIFIED" in codes
        @test !("I.SOL.COMPLEMENTARITY_BIACTIVE" in codes)
    end

    @testset "solver_options reach CCOpt" begin
        # MadNLP's iteration limit, passed through CCOpt's raw options.
        result = solve_pf(_cc_droop_net(; voltage=250.0, vw=false);
                          droop_encoding=:complementarity, optimizer=CCOpt.Optimizer,
                          verbose=false, solver_options=("max_iter" => 1,))
        @test result["termination_status"] == "ITERATION_LIMIT"
    end
end

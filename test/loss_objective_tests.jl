# The loss objective and standalone shunts (issue #895).
#
# Included from runtests.jl inside the JuMP/Ipopt-gated block. Expected values
# come from closed forms, a one-dimensional minimization written from the
# circuit equations, Re(Vᴴ Y V) evaluated on the solved voltages, and
# conservation: total loss = injected power − power drawn by loads.

isdefined(@__MODULE__, :SOLVER_TIGHT) || include("tolerances.jl")
import Random

const _LOSS_SI = Dict{String,Any}
# Ipopt's scaled `tol` of 1e-11 leaves powers of these kW-sized circuits good to
# well below 1e-7 relative; the smallest effect tested is above 1e-2.
const _LOSS_RTOL = 1e-6
# A dispatch at a flat quadratic optimum is known to about the square root of
# the objective's accuracy.
const _LOSS_DISPATCH_RTOL = 1e-4
# Watts, for the difference of injected and drawn power on the repository cases
# (up to 70 kW of terminal power).
const _LOSS_BALANCE_ATOL_W = 1e-2
const _LOSS_BRANCHES = ("line", "transformer", "dc_branch")

function _loss_solve(net; blocks=nothing, per_unit=true, objective_scale=:off)
    ctx = build_opf_model(deepcopy(net); per_unit, add_objective=false)
    m = opf_model(ctx)
    set_optimizer(m, with_objective_scaling(
        optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...); objective_scale))
    term = blocks === nothing ? opf_loss_term(ctx) : opf_loss_term(ctx; blocks)
    set_opf_objective!(ctx, [term])
    watts = opf_physical_scale(ctx, :W)
    total = opf_total_loss(ctx)
    branches = opf_total_loss(ctx; blocks=_LOSS_BRANCHES)
    optimize_opf!(ctx)
    @test string(termination_status(m)) in SOLVED_STATUSES
    return (; ctx, res=extract_result(ctx), objective=objective_value(m),
            total=watts * value(total), branches=watts * value(branches))
end

_loss_sum(res, block, field) = sum((v[field] for d in values(get(res, block, Dict()))
    for v in values(d) if v isa Dict && haskey(v, field)); init=0.0)
_loss_balance(res) = _loss_sum(res, "voltage_source", "ps") +
    _loss_sum(res, "generator", "pg") + _loss_sum(res, "ibr", "pg") -
    _loss_sum(res, "load", "pd")

# Source, one resistive conductor of `r` Ω, and `extra` components at bus b.
function _loss_radial(vs, r; terminals=["a"], extra...)
    net = _LOSS_SI(
        "bus" => _LOSS_SI(
            "s" => _LOSS_SI("terminal_names" => ["a"]),
            "b" => _LOSS_SI("terminal_names" => terminals)),
        "voltage_source" => _LOSS_SI("vs" => _LOSS_SI("bus" => "s",
            "terminal_map" => ["a"], "v_magnitude" => [vs], "v_angle" => [0.0])),
        "linecode" => _LOSS_SI("lc" => _LOSS_SI("R_series_1_1" => r, "X_series_1_1" => 0.0)),
        "line" => _LOSS_SI("l" => _LOSS_SI("bus_from" => "s", "bus_to" => "b",
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
            "linecode" => "lc", "length" => 1.0)))
    for (block, value) in extra
        net[string(block)] = value
    end
    return net
end
_loss_shunt(tm; fields...) = _LOSS_SI("sh" => _LOSS_SI("bus" => "b",
    "terminal_map" => tm, (string(k) => v for (k, v) in fields)...))

@testset "loss objective — source, line and earth conductance in closed form" begin
    vs, r, g = 1000.0, 0.5, 0.1
    current = vs / (r + 1 / g)
    net = _loss_radial(vs, r; shunt=_loss_shunt(["a"]; G_1_1=g))
    for per_unit in (true, false), objective_scale in (:off, :auto)
        s = _loss_solve(net; per_unit, objective_scale)
        @test s.objective ≈ vs * current rtol=_LOSS_RTOL
        @test s.branches ≈ r * current^2 rtol=_LOSS_RTOL
        @test s.total ≈ s.objective rtol=_LOSS_RTOL
        shunt = opf_physical_scale(s.ctx, :W) * value(opf_element_loss(s.ctx, "shunt", "sh"))
        @test shunt ≈ current^2 / g rtol=_LOSS_RTOL
        # The report counts the two parts separately.
        report = profile_solution(net, s.res).results[:solution]
        @test report["p_loss"] ≈ s.branches rtol=_LOSS_RTOL
        @test report["p_shunt"] ≈ shunt rtol=_LOSS_RTOL
    end
end

@testset "loss objective — earth-electrode current is no longer free" begin
    # A generator at bus b returns through the electrode terminal `e`. Supplying
    # the load from the source costs R·I² in the line; supplying it from the
    # generator costs Rₑ·I² in the electrode. The current limit does not bind at
    # the optimum. Without one the model has a second stationary point, with zero
    # voltage across the generator and hundreds of amperes in the electrode, that
    # a poor start can reach.
    vs, r, r_e, p = 1000.0, 0.5, 2.0, 50e3
    net = _loss_radial(vs, r; terminals=["a", "e"],
        shunt=_loss_shunt(["e"]; G_1_1=1 / r_e),
        load=_LOSS_SI("ld" => _LOSS_SI("bus" => "b", "terminal_map" => ["a"],
            "configuration" => "WYE", "p_nom" => [p], "q_nom" => [0.0])),
        ibr=_LOSS_SI("dg" => _LOSS_SI("bus" => "b", "terminal_map" => ["a", "e"],
            "topology" => "SINGLE_PHASE", "s_max" => [4p], "i_max" => [2p / vs], "p_min" => [0.0],
            "p_max" => [4p], "q_min" => [0.0], "q_max" => [0.0])))
    # Circuit equations with line current i: V_b = V_s − R·i, and the generator
    # supplies the rest of the load current through the electrode.
    electrode(i) = p / (vs - r * i) - i
    loss(i) = r * i^2 + r_e * electrode(i)^2
    # Golden-section minimum over the line current.
    lo, hi = 0.0, 2p / vs
    for _ in 1:200
        a = hi - (hi - lo) / Base.MathConstants.golden
        b = lo + (hi - lo) / Base.MathConstants.golden
        loss(a) < loss(b) ? (hi = b) : (lo = a)
    end
    i_line = (lo + hi) / 2
    electrode_current(s) = hypot(s.res["bus"]["b"]["e"]["vr"], s.res["bus"]["b"]["e"]["vi"]) / r_e

    # Counting branches only, the electrode carries the whole load current.
    before = _loss_solve(net; blocks=_LOSS_BRANCHES)
    @test electrode_current(before) ≈ p / vs rtol=_LOSS_DISPATCH_RTOL
    for per_unit in (true, false), objective_scale in (:off, :auto)
        after = _loss_solve(net; per_unit, objective_scale)
        @test after.objective ≈ loss(i_line) rtol=_LOSS_RTOL
        @test electrode_current(after) ≈ electrode(i_line) rtol=_LOSS_DISPATCH_RTOL
        @test after.total < before.total / 2
        @test after.objective ≈ _loss_balance(after.res) rtol=_LOSS_RTOL
    end

    # Two periods, through the hook that adds to the multiperiod objective: with
    # no priced generation the objective is the energy lost, in watt-hours.
    hours = [1.0, 3.0]
    for per_unit in (true, false)
        joint = solve_multiperiod_opf([net, net]; duration_hours=hours, per_unit,
            optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT,
            coupling_hook! = (_, ctxs) -> sum(hours[k] * opf_loss_term(ctxs[k]).expr
                                              for k in 1:2))
        @test joint["termination_status"] in SOLVED_STATUSES
        @test joint["objective"] ≈ sum(hours) * loss(i_line) rtol=_LOSS_RTOL
    end
end

@testset "loss objective — the global bound reads the shunt term" begin
    # The bound works on the stored model, so the candidate it evaluates must
    # carry the shunt dissipation, not only the branch losses.
    vs, r, g = 1000.0, 0.5, 0.1
    net = _loss_radial(vs, r; shunt=_loss_shunt(["a"]; G_1_1=g))
    for b in ("s", "b")
        net["bus"][b]["v_min"] = [0.5vs]; net["bus"][b]["v_max"] = [1.1vs]
    end
    s = _loss_solve(net)
    bound = BMOPFTools.bound_opf_global_optimum(s.ctx)
    loss = vs^2 / (r + 1 / g)
    @test bound.status == :bounded
    @test bound.candidate_objective ≈ loss rtol=_LOSS_RTOL
    @test bound.lower_bound <= loss * (1 + _LOSS_RTOL)
    # The network has one operating point, so a bound on this objective is
    # tight; one on the branch losses alone would be 95 % below it.
    @test bound.lower_bound > 0.9 * loss
end

@testset "loss objective — the whole admittance matrix, and what adds nothing" begin
    load = _LOSS_SI("ld" => _LOSS_SI("bus" => "b", "terminal_map" => ["a"],
        "configuration" => "WYE", "p_nom" => [20e3], "q_nom" => [5e3]))
    # Terminal x is fed only through the shunt, so its voltage is set by the
    # off-diagonal entries. B is not symmetric, so it contributes active power.
    G = [0.05 -0.02; -0.01 0.06]; B = [0.03 -0.04; 0.01 0.02]
    entries = (; (Symbol(name, "_", k, "_", j) => M[k, j]
                  for (name, M) in (("G", G), ("B", B)) for k in 1:2 for j in 1:2)...)
    net = _loss_radial(1000.0, 0.5; terminals=["a", "x"], load,
                       shunt=_loss_shunt(["a", "x"]; entries...))
    for per_unit in (true, false)
        s = _loss_solve(net; per_unit)
        v = [complex(s.res["bus"]["b"][t]["vr"], s.res["bus"]["b"][t]["vi"]) for t in ("a", "x")]
        @test abs(v[2]) > 100.0
        dissipated = real(v' * complex.(G, B) * v)
        @test s.total - s.branches ≈ dissipated rtol=_LOSS_RTOL
        @test s.total ≈ _loss_balance(s.res) rtol=_LOSS_RTOL
    end

    model_terms(net) = begin
        ctx = build_opf_model(net; add_objective=false)
        opf_element_loss(ctx, "shunt", "sh")
    end
    reactive = _loss_radial(1000.0, 0.5; terminals=["a", "x"], load,
        shunt=_loss_shunt(["a", "x"]; B_1_1=0.03, B_1_2=-0.01, B_2_1=-0.01, B_2_2=0.03))
    @test iszero(model_terms(reactive))
    # One terminal grounded, the other live: only the live one dissipates.
    grounded = _loss_radial(1000.0, 0.5; terminals=["a", "x"], load,
        shunt=_loss_shunt(["a", "x"]; G_1_1=0.01, G_1_2=-0.01, G_2_1=-0.01, G_2_2=0.01))
    grounded["bus"]["b"]["perfectly_grounded_terminals"] = ["x"]
    s = _loss_solve(grounded)
    @test s.total - s.branches ≈ 0.01 * s.res["bus"]["b"]["a"]["vm"]^2 rtol=_LOSS_RTOL
end

@testset "loss objective — a shunt that can supply power is refused" begin
    build(; terminals=["a", "x"], fields...) = build_opf_model(
        _loss_radial(1000.0, 0.5; terminals, shunt=_loss_shunt(terminals; fields...));
        add_objective=false)
    negative = build(; terminals=["a"], G_1_1=-0.01)
    @test_throws ArgumentError opf_loss_term(negative)
    @test_throws ArgumentError opf_total_loss(negative)
    @test opf_loss_term(negative; blocks=_LOSS_BRANCHES) isa BMOPFTools.OpfObjectiveTerm
    @test opf_element_loss(negative, "shunt", "sh") isa JuMP.QuadExpr
    # Positive diagonal, indefinite matrix: eigenvalues 0.01 ± 0.02.
    @test_throws ArgumentError opf_loss_term(build(; G_1_1=0.01, G_2_2=0.01,
                                                   G_1_2=0.02, G_2_1=0.02))
    # The admittance between two terminals is singular, with an eigenvalue that
    # is zero up to rounding: passive.
    g = 1 / 3
    @test opf_loss_term(build(; G_1_1=g, G_2_2=g, G_1_2=-g, G_2_1=-g)) isa
          BMOPFTools.OpfObjectiveTerm
    # Rounding between B_1_2 and B_2_1 of a reactive shunt is not a source.
    @test opf_loss_term(build(; B_1_1=0.03, B_2_2=0.03, B_1_2=-0.01,
                              B_2_1=-0.01 * (1 + 4eps()))) isa BMOPFTools.OpfObjectiveTerm
    # A delta bank of 60 Ω resistors and a reactor between two terminals, with
    # entries as a file with a few digits writes them.
    abc = ["a", "x", "y"]
    delta = (; (Symbol("G_", k, "_", j) => (k == j ? 0.033333 : -0.016667)
                for k in 1:3 for j in 1:3)...)
    @test opf_loss_term(build(; terminals=abc, delta...)) isa BMOPFTools.OpfObjectiveTerm
    @test opf_loss_term(build(; B_1_1=0.0333333, B_2_2=0.0333333, B_1_2=-0.0333333,
                              B_2_1=-0.0333334)) isa BMOPFTools.OpfObjectiveTerm
    # A small negative conductance is not excused by a large susceptance.
    @test_throws ArgumentError opf_loss_term(build(; terminals=["a"], G_1_1=-1e-6, B_1_1=1.0))
    @test_throws ArgumentError opf_element_loss(negative, "shunt", "missing")
end

@testset "loss objective — rounded passive shunts pass, active ones do not hide" begin
    all_terminals = ["a", "x", "y", "z"]
    function accepted(G, B=zero(G); tm=all_terminals[1:size(G, 1)])
        entries = (; (Symbol(name, "_", k, "_", j) => M[k, j] for (name, M) in (("G", G), ("B", B))
                      for k in axes(G, 1) for j in axes(G, 2))...)
        ctx = build_opf_model(_loss_radial(1000.0, 0.5; terminals=unique(tm),
            shunt=_loss_shunt(tm; entries...)); add_objective=false)
        try
            opf_loss_term(ctx)
            return true
        catch err
            err isa ArgumentError || rethrow()
            return false
        end
    end
    written(M, digits) = round.(M; sigdigits=digits)
    # Conductance matrix of resistors between terminals: passive by construction,
    # and singular because nothing connects it to earth.
    function mesh(n, conductance)
        G = zeros(n, n)
        for k in 1:n, j in k+1:n
            g = conductance(k, j)
            G[k, k] += g; G[j, j] += g; G[k, j] -= g; G[j, k] -= g
        end
        return G
    end
    delta60 = mesh(3, (_, _) -> 1 / 60)
    unequal = mesh(3, (k, j) -> 1 / Dict((1, 2) => 47, (2, 3) => 68, (1, 3) => 100)[(k, j)])
    # Four digits give a delta that is not positive semidefinite as written.
    @test written(delta60, 4)[1, 1] + 2 * written(delta60, 4)[1, 2] < 0
    for digits in 3:6
        @test accepted(written(delta60, digits))
        @test accepted(written(unequal, digits))
    end
    # Resistances spread over four decades.
    rng = Random.MersenneTwister(895)
    for n in 2:4, digits in (3, 4)
        @test all(_ -> accepted(written(mesh(n, (_, _) -> 10.0^(4rand(rng) - 2)), digits)), 1:50)
    end
    # A resistor with both ends mapped to one terminal: its entries cancel up to
    # rounding.
    @test accepted([0.0333 -0.0334; -0.0333 0.0333]; tm=["a", "a"])

    # A large entry elsewhere in the matrix does not hide an active terminal,
    # in either order, and neither does a symmetric susceptance.
    for small in (-0.05, -0.002, -1e-5)
        @test !accepted([1000.0 0.0; 0.0 small])
        @test !accepted([small 0.0; 0.0 1000.0])
        @test !accepted([small 0.0; 0.0 0.0])
        @test !accepted([small 0.0; 0.0 0.0], [0.0 1.0; 1.0 0.0])
    end
    # Indefinite although every diagonal entry is positive: G₁₂² > G₁₁·G₂₂ by a
    # factor of 1.2², also with a large symmetric susceptance beside it.
    for (g1, g2) in ((1000.0, 1e-3), (1.0, 1.0), (1e-5, 1e-5))
        off = 1.2 * sqrt(g1 * g2)
        @test !accepted([g1 off; off g2])
        @test !accepted([g1 off; off g2], [0.0 1.0; 1.0 0.0])
        # Below the limit it is passive.
        @test accepted([g1 off/1.5; off/1.5 g2])
    end
    # The antisymmetric part of B: ±(B₁₂ − B₂₁)/2 against the same limit.
    @test !accepted([0.01 0.0; 0.0 0.01], [0.0 0.02; -0.02 0.0])
    @test accepted([0.01 0.0; 0.0 0.01], [0.0 0.008; -0.008 0.0])
    @test !accepted(zeros(2, 2), [0.0 0.02; -0.02 0.0])
    # An active leg to earth of 5 % of the mesh, beyond three-digit rounding.
    @test !accepted(written(delta60 - 0.05 * delta60[1, 1] * [1 0 0; 0 1 0; 0 0 1], 3))
end

@testset "loss objective — equals injected minus drawn power on repository cases" begin
    data(parts...) = joinpath(@__DIR__, "data", parts...)
    load_case(path) = endswith(path, ".dss") ? from_dss(path) : parse_bmopf(path)
    # Each case, and whether its standalone shunts dissipate more than 1 W.
    cases = [
        (data("profiler_systems", "au_men_four_wire.json"), false),
        (data("profiler_systems", "na_mgn_split_phase.json"), false),
        (data("pf_comparison", "pf_1ph_impedanceneutral.dss"), true),
        (data("scenario_edits", "pf_3ph_line_men.dss"), true),
        (data("transformer_neutral_grounding", "single_phase_nwinding_rneut.dss"), true),
        # Transformer-core shunts: in the transformer's loss, not counted twice.
        (data("pf_comparison", "pf_dy_xfmr.dss"), false),
    ]
    for (path, earthed) in cases
        net = load_case(path)
        s = _loss_solve(net)
        @testset "$(basename(path))" begin
            @test s.objective ≈ _loss_balance(s.res) atol=_LOSS_BALANCE_ATOL_W rtol=_LOSS_RTOL
            report = profile_solution(net, s.res).results[:solution]
            @test s.objective ≈ report["p_loss"] + report["p_shunt"] atol=_LOSS_BALANCE_ATOL_W rtol=_LOSS_RTOL
            @test (report["p_shunt"] > 1.0) == earthed
        end
    end
    net = load_case(last(cases)[1])
    core, owner = first(BMOPFTools._core_shunt_owners(net))
    ctx = build_opf_model(net; add_objective=false)
    @test_throws ArgumentError opf_element_loss(ctx, "shunt", core)
end

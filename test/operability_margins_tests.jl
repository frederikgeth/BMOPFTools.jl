# Tests for the limit-margin and grid-strength stages of `check_operability`.
#
# Evidence used:
#   * limit margins against finite differences of independent solutions: on
#     the two-bus case the solution at every load scale is the closed-form
#     high root, and on the four-wire fixture Newton solves the network with
#     the loads (their constant-impedance share included) scaled by λ ± h. The
#     reported sensitivity must equal the central difference of the monitored
#     quantity, and the reported delta (limit − value)/sensitivity;
#   * first-order behavior: against the exact load scale at which the
#     closed-form voltage reaches a limit, the error of the estimate must fall
#     quadratically as the limit approaches the solved voltage;
#   * transformer terminal currents against Kirchhoff's current law (the
#     load current through a 1:1 unit and a line) and against central
#     differences of Newton solutions at scaled load;
#   * generator and IBR coil limits in the export direction against closed
#     forms: |S| grows exactly as |P(1 + λ) + jQ| at constant power, and the
#     coil current is |S|/|U| with U the closed-form high root;
#   * multi-infeed interaction against closed forms: on a radial chain
#     s –Z1– m –Z2– l the transfer impedance between m and l is the shared
#     path Z1, so the voltage at m moves by Z1·(I_m + I_l) and that at l by
#     Z1·I_m + (Z1 + Z2)·I_l: MIIF(m←l) = |Z1|/|Z1| = 1 and
#     MIIF(l←m) = |Z1|/|Z1 + Z2|, and each ratio equals
#     V²/(|Z_ii| S_i + |Z_ij| S_j); two units at one bus have MIIF = 1; a
#     unit alone has scr_interaction = scr;
#   * grid strength against closed-form Thevenin impedances: a single-phase
#     unit behind a line sees the line impedance (a constant-impedance load at
#     its bus does not count), and a balanced three-phase unit behind a
#     symmetric line sees the positive-sequence impedance Zs − Zm;
#   * the reach-restricted quadratic form conj(b)ᵀ Y⁻¹ b against a dense
#     LAPACK solve, on random sparse matrices and on the four-wire fixture's
#     admittance matrix.
#
# Shares the fixtures of operability_tests.jl.

using JSON3: JSON3
using LinearAlgebra: lu as _dense_lu, I as _I
using SparseArrays: sprand, sparse
using Random: MersenneTwister
isdefined(@__MODULE__, :_op_two_bus) || include("operability_tests.jl")

# Central differences of a closed-form or Newton solution with step h = 1e-5
# in λ: truncation of order h² times the third derivative, and rounding of
# order 1e-16/1e-5 relative on the Newton solutions (converged to
# OP_NEWTON_STEP_RTOL); 1e-6 relative is a margin of about two orders.
const MARGIN_FD_STEP = 1e-5
const MARGIN_FD_RTOL = 1e-6
# Halving the distance to the limit must cut the first-order error by about
# four; 0.35 allows the next-order term at these distances (≤ 0.1 in λ).
const MARGIN_QUADRATIC_RATIO = 0.35
# Star-point KCL from a primitive admittance: a sum of four products of
# order 1e3, so a few ulps of the largest term.
const MARGIN_KCL_RTOL = 1e-12
# Thevenin impedances from one sparse solve against closed forms: rounding
# only, on values of order 1 Ω.
const GRID_Z_RTOL = 1e-10

function _mg_newton(net)
    eq = frozen_dispatch_equilibrium(net)
    V = _op_newton(eq)
    eq, V
end

# The four-wire fixture with every load scaled by λ.
function _mg_four_wire(λ)
    net = _op_four_wire()
    for ld in values(net["load"])
        ld["p_nom"] = λ .* ld["p_nom"]; ld["q_nom"] = λ .* ld["q_nom"]
    end
    net
end

# A single-phase unit at bus l of the two-bus case (frozen at P + jQ, export
# positive), with an optional ZIP load beside it.
function _mg_ibr_two_bus(; P=3000.0, Q=0.0, R=0.5, X=0.3, s_max=5000.0, zip=false)
    net = _op_two_bus(; R, X)
    net["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}("bus" => "l",
        "terminal_map" => ["a", "n"], "topology" => "SINGLE_PHASE", "prime_mover" => "PV",
        "s_max" => [s_max], "p_min" => [P], "p_max" => [P], "q_min" => [Q], "q_max" => [Q]))
    zip && (net["load"]["z"] = Dict{String,Any}("bus" => "l", "terminal_map" => ["a", "n"],
        "configuration" => "WYE", "model" => "zip", "v_nom" => [230.0],
        "p_nom" => [2000.0], "q_nom" => [500.0], "alpha_z" => [1.0], "alpha_i" => [0.0],
        "alpha_p" => [0.0], "beta_z" => [1.0], "beta_i" => [0.0], "beta_p" => [0.0]))
    net
end

function _mg_ibr_result(V, P, Q)
    res = _op_two_bus_result(V)
    res["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}("a" => Dict{String,Any}("pg" => P, "qg" => Q)))
    res
end

_mg_dir(op, d) = only(x for x in op["limit_margins"]["directions"] if x["direction"] == d)

@testset "operability limit margins and grid strength" begin
    V0 = 230.0; Z = 0.5 + 0.3im; S = 10_000.0 + 4_000.0im
    Vof(λ) = _op_two_bus_voltage(V0, Z, λ * S, 1)
    h = MARGIN_FD_STEP
    dU = (abs(Vof(1 + h)) - abs(Vof(1 - h))) / (2h)
    dI = (abs((V0 - Vof(1 + h)) / Z) - abs((V0 - Vof(1 - h)) / Z)) / (2h)
    U = abs(Vof(1)); Iline = abs((V0 - Vof(1)) / Z)

    @testset "two-bus load direction: voltage and current against the closed form" begin
        net = _op_two_bus()
        net["bus"]["l"]["v_min"] = [U - 5.0]; net["bus"]["l"]["v_max"] = [U + 30.0]
        net["line"]["l1"]["i_max"] = [Iline * 1.2]
        op = check_operability(net, _op_two_bus_result(Vof(1)))
        lm = op["limit_margins"]
        @test lm["status"] == "assessed"
        @test lm["n_limits"] == 3                         # the voltage, and both line ends
        d = _mg_dir(op, "load")
        @test d["scaled_active_power_W"] ≈ real(S) rtol = RTOL_IDENTITY
        # Growing load: v_min at (U_min − U)/dU or i_max at (I_max − I)/dI, whichever first.
        δv = (U - 5.0 - U) / dU; δi = (1.2Iline - Iline) / dI
        inc = d["increase"]
        @test inc["limit_kind"] == (δv < δi ? "v_min" : "i_max")
        @test isapprox(inc["delta"], min(δv, δi); rtol=MARGIN_FD_RTOL)
        @test isapprox(inc["sensitivity"], δv < δi ? dU : dI; rtol=MARGIN_FD_RTOL)
        @test inc["violated"] === false
        # Shrinking load raises the voltage toward v_max and lowers the current.
        dec = d["decrease"]
        @test dec["limit_kind"] == "v_max"
        @test isapprox(dec["delta"], 30.0 / -dU; rtol=MARGIN_FD_RTOL)
        @test _mg_dir(op, "ibr_active_power")["reason"] == "nothing_to_scale"
        @test "I.SOL.OPERABILITY_LIMIT_MARGIN" in _op_codes(op)
    end

    @testset "first-order: the error falls quadratically with the distance to the limit" begin
        # Exact scale at which |V(λ)| reaches a limit, by bisection on the closed form.
        function exact(lim)
            lo, hi = 1.0, 2.0
            for _ in 1:200
                mid = (lo + hi) / 2
                abs(Vof(mid)) > lim ? (lo = mid) : (hi = mid)
            end
            (lo + hi) / 2 - 1
        end
        errs = map((4.0, 2.0)) do gap
            net = _op_two_bus(); net["bus"]["l"]["v_min"] = [U - gap]
            δ = _mg_dir(check_operability(net, _op_two_bus_result(Vof(1))), "load")["increase"]["delta"]
            abs(δ - exact(U - gap))
        end
        @test errs[2] / errs[1] < MARGIN_QUADRATIC_RATIO
    end

    @testset "scale, horizon, and no limit beyond a full reversal" begin
        # A v_max that only a negative load would reach is not reported as a
        # decrease; a far v_min is reported, marked beyond the horizon.
        net = _op_two_bus()
        net["bus"]["l"]["v_max"] = [V0 + 50.0]; net["bus"]["l"]["v_min"] = [U - 30.0]
        d = _mg_dir(check_operability(net, _op_two_bus_result(Vof(1))), "load")
        @test (V0 + 50.0 - U) / -dU > 1                  # the linear crossing lies below zero load
        @test d["decrease"] === nothing
        inc = d["increase"]
        @test inc["scale"] ≈ 1 + inc["delta"] rtol = RTOL_IDENTITY
        horizon = BMOPFTools.load_config()["solution"]["operability"]["limit_margin_horizon"]
        @test inc["beyond_horizon"] == (inc["delta"] > horizon)
        # The tangent reports the load direction's largest per-unit sensitivity.
        op = check_operability(net, _op_two_bus_result(Vof(1)))
        @test op["tangent"]["direction"] == "load"
        @test op["tangent"]["max_sensitivity_pu"] ≈ abs(Vof(1 + h) - Vof(1 - h)) / (2h) / V0 rtol = MARGIN_FD_RTOL
    end

    @testset "summary: one headline over every stage" begin
        net = _mg_ibr_two_bus(; P=3000.0, R=4.0, X=3.0)
        net["load"]["ld"]["p_nom"] = [1000.0]; net["load"]["ld"]["q_nom"] = [400.0]
        net["bus"]["l"]["v_max"] = [300.0]
        Vx = _op_two_bus_voltage(V0, 4.0 + 3.0im, complex(1000.0, 400.0) - 3000.0, 1)
        op = check_operability(net, _mg_ibr_result(Vx, 3000.0, 0.0))
        sm = op["summary"]
        @test sm["tier"] == op["tier"]
        @test sm["closure"] == op["closure"]
        @test sm["weakest_ibr"]["scr"] == only(op["grid_strength"]["ibrs"])["scr"]
        @test sm["n_weak_ibrs"] == 1
        @test length(sm["first_limits"]) == count(!isnothing,
            d[k] for d in op["limit_margins"]["directions"] for k in ("increase", "decrease"))
        @test occursin("short-circuit ratio", sm["headline"])
        # The unit exports 3 kW at Q = 0 against s_max = 5 kVA: its rating binds
        # after 2/3 more export, before any voltage limit.
        @test occursin("s_max at ibr pv", sm["headline"])
        # Every status carries a summary.
        bad = check_operability(net, _op_result(Dict(("s", "a") => V0 + 0im)))
        @test bad["status"] == "indeterminate"
        @test occursin("indeterminate", bad["summary"]["headline"])
    end

    @testset "a limit already passed gives no margin and is marked" begin
        net = _op_two_bus(); net["bus"]["l"]["v_min"] = [U + 1.0]
        inc = _mg_dir(check_operability(net, _op_two_bus_result(Vof(1))), "load")["increase"]
        @test inc["delta"] == 0
        @test inc["violated"] === true
        @test inc["at_limit"] === false
        # A bound met within the profiler's violation tolerance (as an OPF
        # leaves a binding one) binds; it is not violated. Just beyond the
        # tolerance it is.
        rtol = BMOPFTools.load_config()["solution"]["bound_violation_rtol"]
        for (vmin, at, viol) in ((U * (1 + rtol / 2), true, false), (U * (1 + 2rtol), false, true))
            net["bus"]["l"]["v_min"] = [vmin]
            inc = _mg_dir(check_operability(net, _op_two_bus_result(Vof(1))), "load")["increase"]
            @test inc["delta"] == 0
            @test inc["at_limit"] === at
            @test inc["violated"] === viol
        end
    end

    @testset "four-wire: vpn and vpp against Newton solutions of the scaled network" begin
        # The load bus has a floating neutral, ZIP and constant-current loads:
        # the constant-impedance share must scale with the rest.
        eqs = Dict(λ => _mg_newton(_mg_four_wire(λ)) for λ in (1 - h, 1.0, 1 + h))
        vat(λ, t) = (e = eqs[λ]; e[2][e[1].index[("m", t)]])
        vpn(λ) = abs(vat(λ, "a") - vat(λ, "n")); vpp(λ) = abs(vat(λ, "b") - vat(λ, "c"))
        dpn = (vpn(1 + h) - vpn(1 - h)) / (2h); dpp = (vpp(1 + h) - vpp(1 - h)) / (2h)
        net = _op_four_wire()
        net["bus"]["m"]["vpn_min"] = [vpn(1.0) - 10, 0.0, 0.0]   # only phase a is close
        net["bus"]["m"]["vpp_min"] = [0.0, 0.0, vpp(1.0) - 10]   # pairs ab, ac, bc
        eq, V = eqs[1.0]
        op = check_operability(net, _op_result(Dict(node => V[i] for (node, i) in eq.index if i != 0)))
        inc = _mg_dir(op, "load")["increase"]
        δpn = -10 / dpn; δpp = -10 / dpp
        @test inc["limit_kind"] == (δpn < δpp ? "vpn_min" : "vpp_min")
        @test isapprox(inc["delta"], min(δpn, δpp); rtol=MARGIN_FD_RTOL)
        @test isapprox(inc["sensitivity"], δpn < δpp ? dpn : dpp; rtol=MARGIN_FD_RTOL)
    end

    @testset "IBR export direction against the closed form" begin
        P = 3000.0; Q = 500.0
        Vx(λ) = _op_two_bus_voltage(V0, Z, S - complex(λ * P, Q), 1)   # P scales, Q held
        dUx = (abs(Vx(1 + h)) - abs(Vx(1 - h))) / (2h)
        net = _mg_ibr_two_bus(; P, Q)
        Ux = abs(Vx(1)); net["bus"]["l"]["v_max"] = [Ux + 3.0]
        op = check_operability(net, _mg_ibr_result(Vx(1), P, Q); config=_OP_TIGHT)
        d = _mg_dir(op, "ibr_active_power")
        @test d["scaled_active_power_W"] ≈ P rtol = RTOL_IDENTITY
        @test d["increase"]["limit_kind"] == "v_max"
        @test isapprox(d["increase"]["delta"], 3.0 / dUx; rtol=MARGIN_FD_RTOL)
        @test d["decrease"] === nothing                   # no lower limit declared
    end

    @testset "Markdown report: first limits, grid strength and reserve tables" begin
        # A PV unit exporting into the two-bus case, with a voltage and a line
        # limit: every table of the Operability section has a row.
        P = 3000.0
        Vx = _op_two_bus_voltage(V0, Z, S - P, 1)
        net = _mg_ibr_two_bus(; P)
        net["bus"]["l"]["v_min"] = [0.9 * abs(Vx)]
        net["line"]["l|1"] = pop!(net["line"], "l1")              # a pipe in an id
        net["line"]["l|1"]["i_max"] = [1.5 * abs((V0 - Vx) / Z)]
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["enabled"] = true
        rep = profile_solution(net, _mg_ibr_result(Vx, P, 0.0); config=cfg)
        op = rep.results[:verdict]["operability"]
        @test op["limit_margins"]["status"] == "assessed" && !isempty(op["summary"]["first_limits"])
        io = IOBuffer(); render_solution(rep, io); text = String(take!(io))
        section = text[first(findfirst("## Operability", text)):first(findfirst("## 1.", text)) - 1]
        @test occursin("| Direction | Sense | Limit | Location | Change |", section)
        first_load = only(f for f in op["summary"]["first_limits"]
                          if f["direction"] == "load" && f["sense"] == "increase")
        @test occursin("| load | increase | `$(first_load["limit_kind"])` |", section)
        @test occursin("| IBR | Bus | SCR | X/R |", section)
        @test occursin("| pv | l | $(round(only(op["grid_strength"]["ibrs"])["scr"]; sigdigits=3)) |", section)
        @test occursin("| Coils that cannot inject more Q | 1 of 1 |", section)   # q_min = q_max = 0
        # Every table row has the same number of cells as its header: the
        # pipe in the line id is escaped.
        ncells(row) = count(==('|'), replace(row, "\\|" => ""))
        header = 0
        for line in split(section, '\n')
            startswith(line, "|") || (header = 0; continue)
            header == 0 ? (header = ncells(line)) : (@test ncells(line) == header)
        end
        @test occursin("l\\|1", section) || !any(f -> occursin("l|1", f["location"]), op["summary"]["first_limits"])
    end

    @testset "transformer winding current against KCL and Newton" begin
        # Source → 1:1 single-phase unit → line → load: the unit's to-side
        # terminal current is the load current.
        function xfmr_net(λ)
            net = _op_two_bus(P=10_000.0 * λ, Q=4_000.0 * λ)
            net["bus"]["m"] = Dict{String,Any}("terminal_names" => ["a", "n"],
                                               "perfectly_grounded_terminals" => ["n"])
            net["line"]["l1"]["bus_from"] = "m"
            net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}(
                "t1" => Dict{String,Any}("bus_from" => "s", "bus_to" => "m",
                    "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
                    "v_nom_from" => 230.0, "v_nom_to" => 230.0,
                    "r_series_from" => 0.2, "x_series_from" => 0.4)))
            net
        end
        h = MARGIN_FD_STEP
        Iload(λ) = ((eq, V) = _mg_newton(xfmr_net(λ));
                    abs(complex(10_000.0, 4_000.0) * λ) / abs(V[eq.index[("l", "a")]]))
        I0 = Iload(1.0); dI = (Iload(1 + h) - Iload(1 - h)) / (2h)
        net = xfmr_net(1.0)
        net["transformer"]["single_phase"]["t1"]["i_max_to"] = [1.3 * I0]
        eq, V = _mg_newton(net)
        op = check_operability(net, _op_result(Dict(nd => V[i] for (nd, i) in eq.index if i != 0)))
        lm = op["limit_margins"]
        @test lm["n_limits"] == 1
        @test lm["n_transformers_unassessed"] == 0
        inc = _mg_dir(op, "load")["increase"]
        @test inc["limit_kind"] == "i_max"
        @test inc["transformer"] == "t1" && inc["side"] == "to" && inc["terminal"] == "a"
        @test isapprox(inc["value"], I0; rtol=MARGIN_FD_RTOL)
        @test isapprox(inc["sensitivity"], dI; rtol=MARGIN_FD_RTOL)
        @test isapprox(inc["delta"], 0.3 * I0 / dI; rtol=MARGIN_FD_RTOL)
        @test occursin("transformer t1", only(f["message"] for f in op["findings"]
                                               if f["code"] == "I.SOL.OPERABILITY_LIMIT_MARGIN"))
        # Units whose reported currents are not terminal currents are counted,
        # an n-winding unit by its per-winding ratings.
        net["transformer"]["single_phase_autotransformer"] = Dict{String,Any}(
            "t2" => Dict{String,Any}("i_max_from" => [1.0]))
        net["transformer"]["n_winding"] = Dict{String,Any}(
            "t3" => Dict{String,Any}("windings" => [Dict{String,Any}("i_max" => [1.0])]))
        @test BMOPFTools._margin_transformer_monitors!(NamedTuple[], eq, net,
            (b, t) -> get(eq.index, (b, t), nothing)) == 2
    end

    @testset "transformer: a grounded wye neutral is monitored as the winding return (star-point KCL)" begin
        # The OPF limits winding currents; r/x_neutral is an earth branch outside
        # them. With it present, the wye side's four terminal currents must still
        # sum to zero at any voltage.
        x = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
            "terminal_map_from" => ["1", "2", "3", "n"], "terminal_map_to" => ["1", "2", "3"],
            "v_nom_from" => 11000.0, "v_nom_to" => 400.0, "r_series_from" => 0.5, "x_series_from" => 2.0,
            "r_neutral_from" => 2.0, "x_neutral_from" => 1.0,
            "i_max_from" => [10.0, 10.0, 10.0, 10.0], "i_max_to" => [300.0, 300.0, 300.0])
        net = Dict{String,Any}("transformer" => Dict{String,Any}("wye_delta" => Dict{String,Any}("t" => x)))
        nodes = [("hv", "1"), ("hv", "2"), ("hv", "3"), ("hv", "n"), ("lv", "1"), ("lv", "2"), ("lv", "3")]
        mons = NamedTuple[]
        @test BMOPFTools._margin_transformer_monitors!(mons, nothing, net,
            (b, t) -> findfirst(==((b, t)), nodes)) == 0
        wye = [m for m in mons if m.record["side"] == "fr"]
        @test length(wye) == 4
        V = ComplexF64[6350 * cis(-2pi * k / 3) for k in 0:2]
        V = [V; 120.0 + 40.0im; 231 .* cis.(-2pi .* (0:2) ./ 3 .+ pi / 6)]
        xs = [BMOPFTools._margin_eval(m.rows, V) for m in wye]
        @test abs(sum(xs)) <= MARGIN_KCL_RTOL * maximum(abs, xs)
    end

    @testset "coil limits follow the OPF's indexing: tightest entry for one coil, i_max[k] per coil, the neutral entry" begin
        net = _op_four_wire()
        gen(tm, P, imax) = Dict{String,Any}("bus" => "m", "terminal_map" => tm, "configuration" => "WYE",
            "p_min" => P, "p_max" => P, "q_min" => zero(P), "q_max" => zero(P), "i_max" => imax)
        net["generator"] = Dict{String,Any}(
            "g3" => gen(["a", "b", "c", "n"], [3000.0, 1000.0, 2000.0], [11.0, 12.0, 13.0, 14.0]),
            "g1" => gen(["b", "n"], [500.0], [20.0, 15.0]))
        eq, V = _mg_newton(net)
        mons = NamedTuple[]
        @test BMOPFTools._margin_coil_monitors!(mons, eq, net) == 0
        lim(id, coil) = only(m.hi for m in mons if m.kind in ("i_coil", "i_neutral") &&
                             m.record["generator"] == id && m.record["coil"] == coil)
        @test [lim("g3", k) for k in 1:3] == [11.0, 12.0, 13.0]
        @test lim("g3", "neutral") == 14.0
        @test lim("g1", 1) == 15.0                    # one coil: the tighter of phase and return
        @test !any(m -> m.kind == "i_neutral" && m.record["generator"] == "g1", mons)
    end

    @testset "wye neutral return current against KCL and Newton" begin
        P = [3000.0, 1000.0, 2000.0]
        function gnet(λ)
            net = _mg_four_wire(λ)
            net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "m",
                "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
                "p_min" => P, "p_max" => P, "q_min" => zeros(3), "q_max" => zeros(3)))
            net
        end
        # KCL at the unit's neutral terminal: the sum of its coil currents.
        function In(λ)
            eq, V = _mg_newton(gnet(λ))
            v(t) = (i = eq.index[("m", t)]; i == 0 ? 0.0im : V[i])
            abs(sum(conj(complex(P[k], 0.0) / (v(t) - v("n"))) for (k, t) in enumerate(("a", "b", "c"))))
        end
        h = MARGIN_FD_STEP
        I0 = In(1.0); dI = (In(1 + h) - In(1 - h)) / (2h)
        net = gnet(1.0)
        net["generator"]["g"]["i_max"] = [1e6, 1e6, 1e6, 1.2 * I0]
        eq, V = _mg_newton(net)
        op = check_operability(net, _op_result(Dict(nd => V[i] for (nd, i) in eq.index if i != 0)))
        d = _mg_dir(op, "load")
        hit = dI > 0 ? d["increase"] : d["decrease"]
        @test hit["limit_kind"] == "i_max" && hit["coil"] == "neutral" && hit["terminal"] == "n"
        @test isapprox(hit["value"], I0; rtol=MARGIN_FD_RTOL)
        @test isapprox(hit["sensitivity"], dI; rtol=MARGIN_FD_RTOL)
        @test isapprox(hit["delta"], 0.2 * I0 / abs(dI); rtol=MARGIN_FD_RTOL)

        # Without a neutral terminal the coils return to earth: the OPF limits
        # no neutral current, so a trailing i_max entry is not monitored, and
        # the check runs.
        net = gnet(1.0)
        net["generator"]["g"]["terminal_map"] = ["a", "b", "c"]
        net["generator"]["g"]["i_max"] = [1e6, 1e6, 1e6, 1e-3]
        eq, V = _mg_newton(net)
        op = check_operability(net, _op_result(Dict(nd => V[i] for (nd, i) in eq.index if i != 0)))
        @test op["limit_margins"]["status"] == "assessed"
        @test !any(d -> any(s -> d[s] !== nothing && get(d[s], "coil", nothing) == "neutral",
                            ("increase", "decrease")), op["limit_margins"]["directions"])
    end

    @testset "IBR rating and coil current in the export direction against the closed form" begin
        h = MARGIN_FD_STEP
        for (P, Q) in ((3000.0, 0.0), (3000.0, 500.0), (2000.0, -800.0))
            S0 = abs(complex(P, Q)); smax = 1.4 * S0
            Vx(λ) = _op_two_bus_voltage(V0, Z, S - complex(λ * P, Q), 1)
            net = _mg_ibr_two_bus(; P, Q, s_max=smax)
            op = check_operability(net, _mg_ibr_result(Vx(1), P, Q); config=_OP_TIGHT)
            inc = _mg_dir(op, "ibr_active_power")["increase"]
            # |S(λ)| = |P(1 + λ) + jQ|: rate P²/|S| at λ = 0.
            @test inc["limit_kind"] == "s_max"
            @test inc["ibr"] == "pv" && inc["coil"] == 1
            @test isapprox(inc["value"], S0; rtol=RTOL_IDENTITY)
            @test isapprox(inc["delta"], (smax - S0) / (P^2 / S0); rtol=RTOL_IDENTITY)
            # The coil current |S|/|U| against i_max, with s_max out of reach.
            Ix(λ) = abs(complex(λ * P, Q)) / abs(Vx(λ))
            I0 = Ix(1); dI = (Ix(1 + h) - Ix(1 - h)) / (2h)
            net = _mg_ibr_two_bus(; P, Q, s_max=100 * S0)
            net["ibr"]["pv"]["i_max"] = [1.1 * I0]
            op = check_operability(net, _mg_ibr_result(Vx(1), P, Q); config=_OP_TIGHT)
            inc = _mg_dir(op, "ibr_active_power")["increase"]
            @test inc["limit_kind"] == "i_max"
            @test isapprox(inc["value"], I0; rtol=MARGIN_FD_RTOL)
            @test isapprox(inc["delta"], 0.1 * I0 / dI; rtol=MARGIN_FD_RTOL)
        end
    end

    @testset "grid strength: single-phase unit sees the line impedance" begin
        P = 3000.0
        for zip in (false, true)
            # The ZIP load is constant impedance: it changes the solution but not
            # the Thevenin impedance of the passive network.
            net = _mg_ibr_two_bus(; P, zip)
            eq, V = _mg_newton(BMOPFTools.project_solution(net,
                _mg_ibr_result(230.0 + 0im, P, 0.0)))
            res = _op_result(Dict(node => V[i] for (node, i) in eq.index if i != 0))
            res["ibr"] = _mg_ibr_result(0im, P, 0.0)["ibr"]
            gs = check_operability(net, res)["grid_strength"]
            @test gs["status"] == "assessed"
            r = only(gs["ibrs"])
            Zth = complex(r["z_thevenin_ohm"]["re"], r["z_thevenin_ohm"]["im"])
            @test isapprox(Zth, Z; rtol=GRID_Z_RTOL)
            @test isapprox(r["x_over_r"], imag(Z) / real(Z); rtol=GRID_Z_RTOL)
            Ucoil = abs(V[eq.index[("l", "a")]])
            @test isapprox(r["s_short_circuit_VA"], Ucoil^2 / abs(Z); rtol=GRID_Z_RTOL)
            @test isapprox(r["scr"], Ucoil^2 / abs(Z) / 5000.0; rtol=GRID_Z_RTOL)
            # Alone, the interaction ratio is the single-unit ratio.
            @test r["strongest_neighbor"] === nothing
            @test r["neighbor_rating_weighted_VA"] == 0
            @test isapprox(r["scr_interaction"], r["scr"]; rtol=RTOL_IDENTITY)
        end
    end

    @testset "grid strength: balanced three-phase unit sees Zs − Zm" begin
        Zs = 0.3 + 0.4im; Zm = 0.05 + 0.15im
        line = Dict{String,Any}("bus_from" => "s", "bus_to" => "l",
            "terminal_map_from" => ["a", "b", "c"], "terminal_map_to" => ["a", "b", "c"])
        for i in 1:3, j in 1:3
            line["R_series_$(i)_$(j)"] = real(i == j ? Zs : Zm)
            line["X_series_$(i)_$(j)"] = imag(i == j ? Zs : Zm)
        end
        bus4() = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                                  "perfectly_grounded_terminals" => ["n"])
        net = Dict{String,Any}("bus" => Dict{String,Any}("s" => bus4(), "l" => bus4()),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "s",
                "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(230.0, 3),
                "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
            "line" => Dict{String,Any}("l1" => line),
            "ibr" => Dict{String,Any}("pv" => Dict{String,Any}("bus" => "l",
                "terminal_map" => ["a", "b", "c", "n"], "topology" => "FOUR_LEG",
                "prime_mover" => "PV", "s_max" => fill(4000.0, 3),
                "p_min" => fill(3000.0, 3), "p_max" => fill(3000.0, 3),
                "q_min" => zeros(3), "q_max" => zeros(3))))
        pv = Dict{String,Any}(t => Dict{String,Any}("pg" => 3000.0, "qg" => 0.0) for t in ("a", "b", "c"))
        res0 = Dict{String,Any}("bus" => Dict{String,Any}(), "ibr" => Dict{String,Any}("pv" => pv),
                                "termination_status" => "LOCALLY_SOLVED")
        eq, V = _mg_newton(BMOPFTools.project_solution(net, res0))
        res = _op_result(Dict(node => V[i] for (node, i) in eq.index if i != 0))
        res["ibr"] = Dict{String,Any}("pv" => pv)
        op = check_operability(net, res)
        r = only(op["grid_strength"]["ibrs"])
        @test r["n_coils"] == 3
        Zth = complex(r["z_thevenin_ohm"]["re"], r["z_thevenin_ohm"]["im"])
        @test isapprox(Zth, Zs - Zm; rtol=GRID_Z_RTOL)
        Ucoil = abs(V[eq.index[("l", "a")]])
        @test isapprox(r["scr"], 3Ucoil^2 / abs(Zs - Zm) / 12_000.0; rtol=GRID_Z_RTOL)
    end

    @testset "grid strength: reach-restricted solve against a dense solve" begin
        # Rounding of two factorizations of the same well-conditioned matrix.
        rng = MersenneTwister(7)
        check(Y, idx, val) = begin
            b = zeros(ComplexF64, size(Y, 1)); b[idx] .= val
            R = BMOPFTools._ReachLU(_dense_lu(Y))
            got = BMOPFTools._quadratic_form(R, idx, val)
            want = sum(conj.(b) .* (Matrix(Y) \ b))
            @test isapprox(got, want; rtol=GRID_Z_RTOL)
            @test all(iszero, R.x) && !any(R.mark)      # work arrays returned clean
        end
        for n in (5, 60, 400)
            Y = sprand(rng, ComplexF64, n, n, 3 / n); Y = Y + transpose(Y) + 8n^0.5 * _I
            for _ in 1:5
                idx = unique(rand(rng, 1:n, 3))
                check(Y, idx, randn(rng, ComplexF64, length(idx)))
            end
        end
        # The four-wire fixture's admittance among its free nodes.
        eq = frozen_dispatch_equilibrium(_op_four_wire())
        Yff = eq.Y[eq.free, eq.free]
        for idx in ([1], [2, 3], collect(1:min(4, size(Yff, 1))))
            check(Yff, idx, ComplexF64[cis(2π * k / 3) for k in eachindex(idx)])
        end
    end

    @testset "multi-infeed: interaction factors on a radial chain against the closed form" begin
        Z1 = 0.4 + 0.2im; Z2 = 0.6 + 0.5im
        function chain(; SA=4000.0, SB=6000.0, PA=2000.0, PB=3000.0, same_bus=false)
            net = _op_two_bus(; R=real(Z1), X=imag(Z1))
            net["load"]["ld"]["p_nom"] = [500.0]; net["load"]["ld"]["q_nom"] = [100.0]
            net["bus"]["m"] = Dict{String,Any}("terminal_names" => ["a", "n"],
                                               "perfectly_grounded_terminals" => ["n"])
            net["line"]["l1"]["bus_to"] = "m"
            net["line"]["l2"] = Dict{String,Any}("bus_from" => "m", "bus_to" => "l",
                "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
                "R_series_1_1" => real(Z2), "X_series_1_1" => imag(Z2))
            unit(bus, P, Smax) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "n"],
                "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [Smax],
                "p_min" => [P], "p_max" => [P], "q_min" => [0.0], "q_max" => [0.0])
            net["ibr"] = Dict{String,Any}("A" => unit(same_bus ? "l" : "m", PA, SA),
                                          "B" => unit("l", PB, SB))
            eq, V = _mg_newton(net)
            res = _op_result(Dict(nd => V[i] for (nd, i) in eq.index if i != 0))
            res["ibr"] = Dict{String,Any}(id => Dict{String,Any}("a" => Dict{String,Any}("pg" => P, "qg" => 0.0))
                                          for (id, P) in (("A", PA), ("B", PB)))
            net, res
        end
        SA = 4000.0; SB = 6000.0
        net, res = chain(; SA, SB)
        gs = check_operability(net, res)["grid_strength"]
        @test gs["interaction"]["status"] == "assessed"
        rec(id) = only(r for r in gs["ibrs"] if r["ibr"] == id)
        A, B = rec("A"), rec("B")
        @test isapprox(A["z_thevenin_ohm"]["re"] + im * A["z_thevenin_ohm"]["im"], Z1; rtol=GRID_Z_RTOL)
        @test isapprox(B["z_thevenin_ohm"]["re"] + im * B["z_thevenin_ohm"]["im"], Z1 + Z2; rtol=GRID_Z_RTOL)
        # The voltage at m moves by Z1·(I_A + I_B): B weighs fully on A. The
        # voltage at l moves by Z1·I_A + (Z1 + Z2)·I_B: A weighs on B by the
        # share of the path they have in common.
        @test isapprox(A["strongest_neighbor"]["miif"], 1.0; rtol=GRID_Z_RTOL)
        @test isapprox(B["strongest_neighbor"]["miif"], abs(Z1) / abs(Z1 + Z2); rtol=GRID_Z_RTOL)
        @test A["strongest_neighbor"]["ibr"] == "B" && B["strongest_neighbor"]["ibr"] == "A"
        # In impedance form, V²/(|Z_ii| S_i + |Z_ij| S_j), with V² = S_sc,i |Z_ii|.
        VA2 = A["s_short_circuit_VA"] * abs(Z1); VB2 = B["s_short_circuit_VA"] * abs(Z1 + Z2)
        @test isapprox(A["scr_interaction"], VA2 / (abs(Z1) * SA + abs(Z1) * SB); rtol=GRID_Z_RTOL)
        @test isapprox(B["scr_interaction"], VB2 / (abs(Z1 + Z2) * SB + abs(Z1) * SA); rtol=GRID_Z_RTOL)
        @test A["scr_interaction"] < A["scr"] && B["scr_interaction"] < B["scr"]
        # Two units at one bus share everything: MIIF = 1 both ways.
        net, res = chain(; same_bus=true)
        gs = check_operability(net, res)["grid_strength"]
        for r in gs["ibrs"]
            @test isapprox(r["strongest_neighbor"]["miif"], 1.0; rtol=GRID_Z_RTOL)
            @test isapprox(r["scr_interaction"], r["s_short_circuit_VA"] / (SA + SB); rtol=GRID_Z_RTOL)
        end
        # The weak-grid Finding and the summary read the interaction ratio.
        cfg = BMOPFTools.load_config()
        # One unit weak: a threshold between the two interaction ratios.
        lo, hi = minmax(A["scr_interaction"], B["scr_interaction"])
        weakest = A["scr_interaction"] < B["scr_interaction"] ? "A" : "B"
        cfg["solution"]["operability"]["scr_min"] = (lo + hi) / 2
        net, res = chain(; SA, SB)
        op = check_operability(net, res; config=cfg)
        weak = only(f for f in op["findings"] if f["code"] == "W.SOL.OPERABILITY_WEAK_GRID")
        @test weak["detail"]["weakest_ibr"] == weakest && weak["detail"]["n_weak_ibrs"] == 1
        @test weak["detail"]["n_section_ibrs"] == 2
        @test weak["detail"]["scr_interaction"] ≈ lo
        # Both weak: still one Finding for the section, naming the weaker.
        cfg["solution"]["operability"]["scr_min"] = 2hi
        op = check_operability(net, res; config=cfg)
        weak = only(f for f in op["findings"] if f["code"] == "W.SOL.OPERABILITY_WEAK_GRID")
        @test weak["detail"]["n_weak_ibrs"] == 2 && weak["detail"]["weakest_ibr"] == weakest
        @test op["summary"]["n_weak_ibrs"] == 2 && op["summary"]["n_weak_sections"] == 1
        @test op["summary"]["weakest_ibr"]["scr"] ≈ lo
        @test op["summary"]["weakest_ibr"]["scr"] ≈
              minimum(r["scr_interaction"] for r in op["grid_strength"]["ibrs"])
        # Over the interaction budget: not assessed, and the single-unit ratio counts.
        cfg["solution"]["operability"]["grid_strength_interaction_max_ibrs"] = 1
        op = check_operability(net, res; config=cfg)
        @test op["grid_strength"]["interaction"]["reason"] == "ibr_budget_exceeded"
        @test all(r -> r["scr_interaction"] === nothing, op["grid_strength"]["ibrs"])
        @test op["summary"]["weakest_ibr"]["scr"] ≈ minimum(r["scr"] for r in op["grid_strength"]["ibrs"])
    end

    @testset "multi-infeed: a single-phase unit beside a balanced three-phase unit" begin
        # Source → symmetric three-wire line (Zs, Zm), neutrals solidly grounded
        # → bus m with a balanced FOUR_LEG unit (3) and a single-phase unit on
        # a (1), both idle, so the coil voltages are the balanced source ones.
        # With α = cis(2π/3), Y⁻¹ = Zline and b₃ = (1, α², α), b₁ = e_a:
        #   Z₃₃ = Zs − Zm, Z₁₁ = Zs, Z₁₃ = Zs − Zm, Z₃₁ = (Zs − Zm)/3,
        # so MIIF₁₃ = |Z₁₃|/|Z₁₁| = |Zs − Zm|/|Zs| and MIIF₃₁ = |Z₃₁|/|Z₃₃| = 1/3:
        # the balanced unit's currents cancel through the mutual coupling on
        # phase a, and the single-phase current moves the balanced unit's
        # averaged coil voltage by a third. Per coil, the three-phase unit
        # puts S₃/3 on phase a.
        Zs = 0.08 + 0.12im; Zm = 0.02 + 0.05im; S1 = 5_000.0; S3 = 30_000.0; U = 230.0
        line = Dict{String,Any}("bus_from" => "s", "bus_to" => "m",
            "terminal_map_from" => ["a", "b", "c"], "terminal_map_to" => ["a", "b", "c"])
        for i in 1:3, j in 1:3
            line["R_series_$(i)_$(j)"] = real(i == j ? Zs : Zm)
            line["X_series_$(i)_$(j)"] = imag(i == j ? Zs : Zm)
        end
        bus(t) = Dict{String,Any}("terminal_names" => t, "perfectly_grounded_terminals" => ["n"])
        idle(tm, topo, n, smax) = Dict{String,Any}("bus" => "m", "terminal_map" => tm, "topology" => topo,
            "prime_mover" => "PV", "s_max" => fill(smax / n, n),
            "p_min" => zeros(n), "p_max" => zeros(n), "q_min" => zeros(n), "q_max" => zeros(n))
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}("s" => bus(["a", "b", "c", "n"]), "m" => bus(["a", "b", "c", "n"])),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "s",
                "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(U, 3),
                "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
            "line" => Dict{String,Any}("l1" => line),
            "ibr" => Dict{String,Any}("three" => idle(["a", "b", "c", "n"], "FOUR_LEG", 3, S3),
                                      "one" => idle(["a", "n"], "SINGLE_PHASE", 1, S1)))
        eq, V = _mg_newton(net)
        res = _op_result(Dict(nd => V[i] for (nd, i) in eq.index if i != 0))
        res["ibr"] = Dict{String,Any}("three" => Dict{String,Any}(t => Dict{String,Any}("pg" => 0.0, "qg" => 0.0)
                                                                  for t in ("a", "b", "c")),
                                      "one" => Dict{String,Any}("a" => Dict{String,Any}("pg" => 0.0, "qg" => 0.0)))
        gs = check_operability(net, res)["grid_strength"]
        rec(id) = only(r for r in gs["ibrs"] if r["ibr"] == id)
        one, three = rec("one"), rec("three")
        z(r) = complex(r["z_thevenin_ohm"]["re"], r["z_thevenin_ohm"]["im"])
        @test isapprox(z(one), Zs; rtol=GRID_Z_RTOL)
        @test isapprox(z(three), Zs - Zm; rtol=GRID_Z_RTOL)
        @test isapprox(one["strongest_neighbor"]["miif"], abs(Zs - Zm) / abs(Zs); rtol=GRID_Z_RTOL)
        @test isapprox(three["strongest_neighbor"]["miif"], 1 / 3; rtol=GRID_Z_RTOL)
        Ssc1 = U^2 / abs(Zs); Ssc3 = 3U^2 / abs(Zs - Zm)
        @test isapprox(one["scr_interaction"], Ssc1 / (S1 + abs(Zs - Zm) / abs(Zs) * S3 / 3); rtol=GRID_Z_RTOL)
        @test isapprox(three["scr_interaction"], Ssc3 / (S3 + 3 * (1 / 3) * S1); rtol=GRID_Z_RTOL)
    end

    @testset "weak grid: one Finding per feeder section; a transformer separates sections" begin
        # s –line– m –1:1 unit t– k –line– l: units at m and at l are on two
        # sections, so two Findings; switch the unit for a line and they are one.
        function two(; xfmr)
            net = _op_two_bus(; R=4.0, X=3.0)
            net["load"]["ld"]["p_nom"] = [500.0]; net["load"]["ld"]["q_nom"] = [100.0]
            g() = Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])
            net["bus"]["m"] = g(); net["bus"]["k"] = g()
            net["line"]["l1"]["bus_to"] = "m"
            net["line"]["l2"] = Dict{String,Any}("bus_from" => "k", "bus_to" => "l",
                "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
                "R_series_1_1" => 4.0, "X_series_1_1" => 3.0)
            if xfmr
                net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}(
                    "t" => Dict{String,Any}("bus_from" => "m", "bus_to" => "k",
                        "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
                        "v_nom_from" => 230.0, "v_nom_to" => 230.0,
                        "r_series_from" => 0.1, "x_series_from" => 0.2)))
            else
                net["line"]["l3"] = Dict{String,Any}("bus_from" => "m", "bus_to" => "k",
                    "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
                    "R_series_1_1" => 0.1, "X_series_1_1" => 0.2)
            end
            unit(bus) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "n"],
                "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [6000.0],
                "p_min" => [1000.0], "p_max" => [1000.0], "q_min" => [0.0], "q_max" => [0.0])
            net["ibr"] = Dict{String,Any}("near" => unit("m"), "far" => unit("l"))
            eq, V = _mg_newton(net)
            res = _op_result(Dict(nd => V[i] for (nd, i) in eq.index if i != 0))
            res["ibr"] = Dict{String,Any}(id => Dict{String,Any}("a" => Dict{String,Any}("pg" => 1000.0, "qg" => 0.0))
                                          for id in ("near", "far"))
            cfg = BMOPFTools.load_config(); cfg["solution"]["operability"]["scr_min"] = 1e6
            check_operability(net, res; config=cfg)
        end
        op = two(xfmr=true)
        sec = Dict(r["ibr"] => r["section"] for r in op["grid_strength"]["ibrs"])
        @test sec["near"] != sec["far"]
        weak = [f for f in op["findings"] if f["code"] == "W.SOL.OPERABILITY_WEAK_GRID"]
        @test length(weak) == 2
        @test all(f -> f["detail"]["section_transformers"] == ["t"], weak)
        @test op["summary"]["n_weak_sections"] == 2
        op = two(xfmr=false)
        @test length(unique(r["section"] for r in op["grid_strength"]["ibrs"])) == 1
        weak = only(f for f in op["findings"] if f["code"] == "W.SOL.OPERABILITY_WEAK_GRID")
        @test weak["detail"]["n_weak_ibrs"] == 2 && isempty(weak["detail"]["section_transformers"])
    end

    @testset "weak grid: the Finding follows scr_min" begin
        P = 2000.0
        Vw = _op_two_bus_voltage(V0, 4.0 + 3.0im, S * 0.1 - P, 1)
        net = _mg_ibr_two_bus(; P, R=4.0, X=3.0); net["load"]["ld"]["p_nom"] = [1000.0]
        net["load"]["ld"]["q_nom"] = [400.0]
        res = _mg_ibr_result(Vw, P, 0.0)
        op = check_operability(net, res)
        scr = only(op["grid_strength"]["ibrs"])["scr"]
        @test scr < 3
        @test "W.SOL.OPERABILITY_WEAK_GRID" in _op_codes(op)
        cfg = BMOPFTools.load_config(); cfg["solution"]["operability"]["scr_min"] = scr / 2
        @test !("W.SOL.OPERABILITY_WEAK_GRID" in _op_codes(check_operability(net, res; config=cfg)))
    end

    @testset "not assessed: no limits, no IBR, budget, disabled" begin
        res = _op_two_bus_result(Vof(1))
        op = check_operability(_op_two_bus(), res)
        @test op["limit_margins"]["status"] == "not_assessed"
        @test op["limit_margins"]["reason"] == "no_limits"
        @test op["grid_strength"]["reason"] == "no_ibr"
        @test !("I.SOL.OPERABILITY_LIMIT_MARGIN" in _op_codes(op))
        net = _mg_ibr_two_bus()
        Vx = _op_two_bus_voltage(V0, Z, S - 3000.0, 1)
        cfg = BMOPFTools.load_config(); cfg["solution"]["operability"]["grid_strength_max_ibrs"] = 0
        @test check_operability(net, _mg_ibr_result(Vx, 3000.0, 0.0); config=cfg)["grid_strength"]["reason"] ==
              "ibr_budget_exceeded"
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["limit_margins"] = false
        cfg["solution"]["operability"]["grid_strength"] = false
        op = check_operability(net, _mg_ibr_result(Vx, 3000.0, 0.0); config=cfg)
        @test op["limit_margins"] === nothing
        @test op["grid_strength"] === nothing
        for (k, bad) in (("limit_margins", 1), ("grid_strength", "yes"), ("scr_min", 0.0),
                         ("grid_strength_max_ibrs", -1))
            cfg = BMOPFTools.load_config(); cfg["solution"]["operability"][k] = bad
            @test_throws ArgumentError check_operability(net, _mg_ibr_result(Vx, 3000.0, 0.0); config=cfg)
        end
    end

    @testset "JSON round trip" begin
        net = _mg_ibr_two_bus(); net["bus"]["l"]["v_max"] = [260.0]
        Vx = _op_two_bus_voltage(V0, Z, S - 3000.0, 1)
        op = check_operability(net, _mg_ibr_result(Vx, 3000.0, 0.0))
        for key in ("limit_margins", "grid_strength")
            back = JSON3.read(JSON3.write(op[key]), Dict{String,Any})
            @test back["status"] == op[key]["status"]
        end
        @test JSON3.read(JSON3.write(op["grid_strength"]), Dict{String,Any})["ibrs"][1]["scr"] ≈
              op["grid_strength"]["ibrs"][1]["scr"] rtol = RTOL_IDENTITY
    end
end

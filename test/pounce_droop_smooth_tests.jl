# Smooth and relaxed droop encodings on POUNCE: every `droop_encoding` that is a
# plain NLP (`:softplus` emitted as a registered operator or as built-in
# expressions, `:swish`, `:quadratic_spline`) and the `:convex_hull`
# relaxation, solved by POUNCE.
#
# Included from pounce_engine_tests.jl. Expected values are closed forms
# written here, independent of the engine: a single inverter at a stiff source
# sees exactly the source voltage, so its Q (or its Volt-watt cap) is the
# smoothed curve at that voltage, with each kink replaced by the encoding's
# hinge. The hull checks use the hand-derived envelopes of the AS/NZS curves.

# A stiff single-bus case: source at `voltage`, one 6 kVA PV unit behind it.
function _pounce_smooth_net(; voltage, topology="SINGLE_PHASE", vv=true, vw=true)
    net = parse_bmopf(joinpath(@__DIR__, "data", "pf_ibr_droop", "rating_base.json"))
    phases = topology == "SINGLE_PHASE" ? ["a"] : ["a", "b", "c"]
    net["bus"]["b"]["terminal_names"] = vcat(phases, ["n"])
    source = net["voltage_source"]["source"]
    source["terminal_map"] = phases
    source["v_magnitude"] = fill(voltage, length(phases))
    source["v_angle"] = length(phases) == 1 ? [0.0] : [0.0, -2pi/3, 2pi/3]
    inv = net["ibr"]["pv"]
    inv["topology"] = topology
    inv["terminal_map"] = vcat(phases, ["n"])
    for (field, value) in (("p_min", 0.0), ("p_max", 0.0), ("s_max", 6000.0))
        inv[field] = fill(value, length(phases))
    end
    delete!(inv, "i_max")
    vv || delete!(net["control_profile"]["aus_a"], "volt_var")
    vw || delete!(net["control_profile"]["aus_a"], "volt_watt")
    return net
end

# The hinges, written from their definitions. The engine's smoothing ε is
# relative to the mean breakpoint of each curve (`volt_var_watt_eps = 2e-3`);
# the spline's transition half-width is 4·ln2·ε.
_pounce_eps(bps) = 2e-3 * sum(bps) / length(bps)
_pounce_softplus(z, ε) = max(z, 0.0) + ε * log1p(exp(-abs(z) / ε))
function _pounce_spline(z, ε)
    w = 4 * log(2) * ε
    z <= -w ? 0.0 : (z >= w ? z : (z + w)^2 / (4w))
end
const _POUNCE_VV_BPS = (207.0, 220.0, 240.0, 258.0)
const _POUNCE_VW_BPS = (253.0, 260.0)
_pounce_smooth_vv(U, h) = (ε = _pounce_eps(_POUNCE_VV_BPS);
    6000 * (0.44 - 0.44/13 * (h(U - 207, ε) - h(U - 220, ε)) -
                    0.6/18 * (h(U - 240, ε) - h(U - 258, ε))))
_pounce_smooth_vw(U, h) = (ε = _pounce_eps(_POUNCE_VW_BPS);
    6000 * (1 - 0.8/7 * (h(U - 253, ε) - h(U - 260, ε))))

# Two buses for the hull: the PV unit sits behind a short line, where the
# phase-to-neutral limits [207, 258] V give the hull its voltage window.
function _pounce_hull_net(; voltage, vv=true, vw=true, p=(0.0, 0.0), q=nothing)
    lc = Dict{String,Any}()
    for i in 1:2, j in 1:2
        lc["R_series_$(i)_$(j)"] = i == j ? 2.5e-4 : 5e-5
        lc["X_series_$(i)_$(j)"] = i == j ? 2.5e-4 : 1e-4
    end
    profile = Dict{String,Any}()
    vv && (profile["volt_var"] = Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
        "breakpoints" => [207.0, 220.0, 240.0, 258.0], "q_limits" => [-0.6, 0.44],
        "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX"))
    vw && (profile["volt_watt"] = Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
        "breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0],
        "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX"))
    inv = Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "n"],
        "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [6000.0],
        "p_min" => [p[1]], "p_max" => [p[2]], "control_profile" => "aus_a")
    q === nothing || (inv["q_min"] = [q[1]]; inv["q_max"] = [q[2]])
    return Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("terminal_names" => ["a", "n"],
                                      "perfectly_grounded_terminals" => ["n"]),
            "b" => Dict{String,Any}("terminal_names" => ["a", "n"],
                                    "perfectly_grounded_terminals" => ["n"],
                                    "vpn_min" => [207.0], "vpn_max" => [258.0])),
        "voltage_source" => Dict{String,Any}("source" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["a"], "v_magnitude" => [voltage], "v_angle" => [0.0],
            "cost" => [1.0])),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src",
            "bus_to" => "b", "terminal_map_from" => ["a", "n"],
            "terminal_map_to" => ["a", "n"], "linecode" => "lc", "length" => 10.0)),
        "ibr" => Dict{String,Any}("pv" => inv),
        "control_profile" => Dict{String,Any}("aus_a" => profile))
end

# POUNCE converges to tol = 1e-10 on per-unit rows of order one, about 1e-6 VA
# on the 6 kVA unit; 1e-3 W/var is a margin of three orders of magnitude. The
# bounds are not relaxed, so a binding cap is met exactly.
const POUNCE_SMOOTH_ATOL_VA = 1e-3
const POUNCE_SMOOTH_OPTIONS = ("tol" => 1e-10, "constr_viol_tol" => 1e-10,
                               "bound_relax_factor" => 0.0)

# (droop_encoding, softplus emission, hinge of the closed form). `:swish` is
# not here: it emits the `logistic` operator, which MOI's nonlinear parser
# (used by POUNCE, as by Ipopt) does not support; see the refusal test below.
const _POUNCE_SMOOTH_ENCODINGS = (
    (:softplus, :user_defined, _pounce_softplus),
    (:softplus, :builtin, _pounce_softplus),
    (:quadratic_spline, :user_defined, _pounce_spline),
    (:quadratic_spline, :builtin, _pounce_spline),
)

@testset "POUNCE: smooth and relaxed droop encodings (PSK-000013)" begin
    @testset "Volt-var in the power flow, each smooth encoding" begin
        # Deadband, 0.5 V past the 240 V knot (inside every transition band,
        # where the encodings differ from one another), and on the slope.
        for (encoding, softplus, hinge) in _POUNCE_SMOOTH_ENCODINGS,
            voltage in (230.0, 240.5, 250.0), per_unit in (false, true),
            topology in ("SINGLE_PHASE", "FOUR_LEG")
            net = _pounce_smooth_net(; voltage, topology, vw=false)
            result = solve_pf(net; per_unit, droop_encoding=encoding, softplus,
                              optimizer=Pounce.Optimizer, verbose=false,
                              solver_options=POUNCE_SMOOTH_OPTIONS)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            for phase in net["voltage_source"]["source"]["terminal_map"]
                @test result["ibr"]["pv"][phase]["qg"] ≈ _pounce_smooth_vv(voltage, hinge) atol=POUNCE_SMOOTH_ATOL_VA
            end
        end
        # The two hinges differ at 240.5 V by far more than the tolerance, so
        # each check above is about its own encoding.
        @test abs(_pounce_smooth_vv(240.5, _pounce_softplus) -
                  _pounce_smooth_vv(240.5, _pounce_spline)) > 1000 * POUNCE_SMOOTH_ATOL_VA
    end

    @testset "Swish is refused: no logistic operator" begin
        # MOI's nonlinear parser has no `:logistic`, and POUNCE does not list
        # it among its operators; the build fails before any solve rather than
        # solving a different law. Once the engine checks the operator list up
        # front it raises an ArgumentError; before that, MOI's parser error.
        net = _pounce_smooth_net(; voltage=240.5, vw=false)
        @test_throws Union{ArgumentError,JuMP.MOI.UnsupportedNonlinearOperator} solve_pf(net;
            droop_encoding=:swish, optimizer=Pounce.Optimizer, verbose=false)
    end

    @testset "Volt-watt cap in the OPF, each smooth encoding" begin
        # Export is priced, so P rises to the smoothed cap: just past the
        # 253 V knot (inside the bands) and on the ramp.
        for (encoding, softplus, hinge) in _POUNCE_SMOOTH_ENCODINGS,
            voltage in (253.5, 256.5), per_unit in (false, true)
            net = _pounce_smooth_net(; voltage, vv=false)
            inv = net["ibr"]["pv"]
            inv["p_min"] = [0.0]; inv["p_max"] = [6000.0]
            inv["q_min"] = [0.0]; inv["q_max"] = [0.0]
            net["voltage_source"]["source"]["cost"] = [1.0]
            result = solve_opf(net; per_unit, droop_encoding=encoding, softplus,
                               optimizer=Pounce.Optimizer, verbose=false,
                               solver_options=POUNCE_SMOOTH_OPTIONS)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            @test result["ibr"]["pv"]["a"]["pg"] ≈ _pounce_smooth_vw(voltage, hinge) atol=POUNCE_SMOOTH_ATOL_VA
        end
    end

    @testset "Convex hull: Volt-watt exact on its window (concave curve)" begin
        # Over [207, 258] V the Volt-watt curve is concave (its 260 V corner
        # lies above the window), so its hypograph hull is the curve itself.
        for per_unit in (false, true)
            net = _pounce_hull_net(; voltage=255.0, vv=false, p=(0.0, 6000.0), q=(0.0, 0.0))
            result = solve_opf(net; per_unit, droop_encoding=:convex_hull,
                               optimizer=Pounce.Optimizer, verbose=false,
                               solver_options=POUNCE_SMOOTH_OPTIONS)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            row = result["droop_relaxation"]["pv"]["1"]["volt_watt"]
            U = row["monitored_voltage_V"]
            @test 253.0 < U < 258.0
            @test result["ibr"]["pv"]["a"]["pg"] ≈ 6000 * (1 - 0.8/7 * (U - 253)) atol=POUNCE_SMOOTH_ATOL_VA
            @test row["excess_W"] <= POUNCE_SMOOTH_ATOL_VA
        end
    end

    @testset "Convex hull: Volt-var envelopes, probed from each side" begin
        # Hand-derived envelopes over [207, 258] V: upper (207, .44)–(240, 0)–
        # (258, −.6), lower (207, .44)–(220, 0)–(258, −.6), of 6 kVA. Near
        # 230 V maximizing Q reaches .44·(240 − U)/33 and minimizing reaches
        # −.6·(U − 220)/38; the exact law there is the deadband, Q = 0.
        q_of(ctx) = opf_object(ctx, opf_ibr_power_key("pv", 1; component=:reactive))
        for (sense, envelope) in ((:max, U -> 6000 * 0.44 * (240 - U) / 33),
                                  (:min, U -> -6000 * 0.6 * (U - 220) / 38))
            net = _pounce_hull_net(; voltage=230.0, vw=false)
            result = solve_opf(net; droop_encoding=:convex_hull,
                optimizer=Pounce.Optimizer, verbose=false,
                solver_options=POUNCE_SMOOTH_OPTIONS,
                model_hook! = ctx -> sense === :max ?
                    @objective(opf_model(ctx), Max, q_of(ctx)) :
                    @objective(opf_model(ctx), Min, q_of(ctx)))
            @test result["termination_status"] == "LOCALLY_SOLVED"
            row = result["droop_relaxation"]["pv"]["1"]["volt_var"]
            U = row["monitored_voltage_V"]
            @test 220.0 < U < 240.0
            @test result["ibr"]["pv"]["a"]["qg"] ≈ envelope(U) atol=POUNCE_SMOOTH_ATOL_VA
            @test abs(row["law_q_var"]) <= POUNCE_SMOOTH_ATOL_VA         # deadband
        end
    end
end

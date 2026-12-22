using Test, BMOPFTools, JuMP, Ipopt

# Transformer ratings in the solution profile, on solved points. Every expected
# loading comes from the devices at the transformer's terminals: the current of
# the ideal source that feeds it, or the prescribed power of the load it feeds.
# Neither uses the winding equations or the solver's `s`, `s_max` and `cm`.

# The load powers are prescribed and the solve is tight; what separates the two
# sides is the solver's residual on the voltages.
const TRC_ORACLE_RTOL = 1e-6

_trc_net(kind) = parse_bmopf(joinpath(@__DIR__, "data", "transformer_interoperability", kind * ".json"))
_trc_load(bus, t, n, s) = Dict{String,Any}("bus" => bus, "terminal_map" => [t, n],
    "configuration" => "SINGLE_PHASE", "model" => "constant_power",
    "p_nom" => [real(s)], "q_nom" => [imag(s)])

# (net, transformer id) per subtype; ratings are added later.
function _trc_case(kind)
    if kind in ("single_phase", "center_tap", "wye_delta", "delta_wye")
        net = _trc_net(kind); x = net["transformer"][kind]["tx"]
        if kind in ("single_phase", "center_tap")
            x["g_no_load"] = 2e-3; x["b_no_load"] = -4e-3
        end
        delete!(x, "s_rating")
        return net
    end
    ground = ["n"]
    if kind == "open_delta_regulator"
        t = ["a", "b", "c"]
        x = Dict{String,Any}("bus_from" => "f", "bus_to" => "t", "terminal_map_from" => t,
            "terminal_map_to" => t, "connection" => "ABBC", "tap_ratio" => [1.05, 1.025],
            "regulator_type" => "B", "r_series_from" => 0.05, "r_series_to" => 0.05, "x_series_from" => 0.1)
        loads = Dict{String,Any}("l1" => _trc_load("t", "a", "b", 900.0 + 200im),
                                 "l2" => _trc_load("t", "b", "c", 500.0 + 300im))
    elseif kind == "single_phase_autotransformer"
        t = ["a"]
        x = Dict{String,Any}("bus_from" => "f", "bus_to" => "t", "terminal_map_from" => ["a", "n"],
            "terminal_map_to" => ["a", "n"], "tap_ratio" => 1.05, "regulator_type" => "B",
            "r_series_from" => 0.05, "r_series_to" => 0.05, "x_series_from" => 0.1)
        loads = Dict{String,Any}("l1" => _trc_load("t", "a", "n", 900.0 + 200im))
    else
        t = ["a", "b", "c"]
        x = Dict{String,Any}("windings" => [Dict{String,Any}("bus" => b, "configuration" => "WYE",
                "terminal_map" => ["a", "b", "c", "n"], "v_nom" => v, "r_winding" => r)
                for (b, v, r) in (("f", 240.0, 0.05), ("t", 120.0, 0.01))],
            "x_sc" => Dict{String,Any}("1_2" => 0.1))
        loads = Dict{String,Any}("l$k" => _trc_load("t", t[k], "n", (400.0 + 100k) + 50im * k) for k in 1:3)
    end
    names = vcat(t, ground)
    Dict{String,Any}(
        "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => copy(names),
            "perfectly_grounded_terminals" => copy(ground)) for b in ("f", "t")),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "f", "terminal_map" => t,
            "v_magnitude" => fill(240.0, length(t)), "v_angle" => [0.0, -2pi / 3, 2pi / 3][1:length(t)])),
        "transformer" => Dict{String,Any}(kind => Dict{String,Any}("tx" => x)), "load" => loads)
end

_trc_solve(net) = solve_pf(net; optimizer=optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...))
_trc_source(r, t) = abs(complex(r["voltage_source"]["s"][t]["cr"], r["voltage_source"]["s"][t]["ci"]))
_trc_power(net, l) = abs(complex(net["load"][l]["p_nom"][1], net["load"][l]["q_nom"][1]))
function _trc_volt(r, bus, a, b)
    v(t) = complex(r["bus"][bus][t]["vr"], r["bus"][bus][t]["vi"])
    abs(v(a) - v(b))
end

# (side, k) => (apply!(x, limit), value, quantity) for each rating of the unit.
# `apply!` writes the case field so that this winding's own limit is `limit`.
function _trc_ratings(kind, net, r)
    rating(share) = (x, limit) -> (x["s_rating"] = share * limit)
    amps(field, k, n) = (x, limit) -> (x[field] = [j == k ? limit : 1e9 for j in 1:n])
    src(t) = _trc_source(r, t)
    if kind == "single_phase"
        [("fr", 1, rating(1), _trc_volt(r, "f", "p", "n") * src("p"), :s),
         ("fr", 1, amps("i_max_from", 1, 1), src("p"), :i),
         ("to", 1, amps("i_max_to", 1, 1), _trc_power(net, "l1") / _trc_volt(r, "t", "p", "n"), :i)]
    elseif kind == "center_tap"
        [("fr", 1, rating(1), _trc_volt(r, "f", "p", "n") * src("p"), :s),
         ("to", 3, rating(2), _trc_power(net, "l2"), :s),
         ("fr", 1, amps("i_max_from", 1, 2), src("p"), :i),
         ("to", 1, amps("i_max_to", 1, 3), _trc_power(net, "l1") / _trc_volt(r, "t", "x1", "n"), :i),
         ("to", 3, amps("i_max_to", 3, 3), _trc_power(net, "l2") / _trc_volt(r, "t", "x2", "n"), :i)]
    elseif kind == "wye_delta"
        phases = net["voltage_source"]["s"]["terminal_map"][1:3]
        worst = argmax([src(t) for t in phases]); t = phases[worst]
        vs = net["voltage_source"]["s"]["v_magnitude"][worst]
        [("fr", worst, rating(3), vs * src(t), :s), ("fr", worst, amps("i_max_from", worst, 4), src(t), :i)]
    elseif kind == "delta_wye"
        [("to", 3, rating(3), _trc_power(net, "l3"), :s),
         ("to", 3, amps("i_max_to", 3, 4), _trc_power(net, "l3") / _trc_volt(r, "t", "c", "n"), :i),
         ("fr", 1, amps("i_max_from", 1, 3), src("a"), :i)]
    elseif kind == "single_phase_autotransformer"
        [("fr", 1, rating(1), 240.0 * src("a"), :s), ("fr", 1, amps("i_max_from", 1, 1), src("a"), :i)]
    elseif kind == "open_delta_regulator"
        # Source conductors a and c each feed one regulator of the ABBC bank.
        [("fr", 1, rating(1), 240.0 * sqrt(3) * src("a"), :s),
         ("fr", 1, amps("i_max_from", 1, 2), src("a"), :i), ("fr", 2, amps("i_max_from", 2, 2), src("c"), :i)]
    else
        winding(j, key, legs) = (x, limit) -> (x["windings"][j][key] = legs * limit)
        [("w1", 3, winding(1, "s_max", 3), 240.0 * src("c"), :s), ("w2", 3, winding(2, "s_max", 3), _trc_power(net, "l3"), :s),
         ("w1", 3, winding(1, "i_max", 1), src("c"), :i),
         ("w2", 3, winding(2, "i_max", 1), _trc_power(net, "l3") / _trc_volt(r, "t", "c", "n"), :i)]
    end
end

function _trc_annotate!(r, f!)
    for side in values(r["transformer"]["tx"])
        side isa AbstractDict || continue
        foreach(w -> w isa AbstractDict && f!(w), values(side))
    end
    r
end
_trc_strip(r) = _trc_annotate!(deepcopy(r), w -> foreach(k -> delete!(w, k), ("s", "s_max", "cm")))
_trc_tamper(r) = _trc_annotate!(deepcopy(r), w -> (w["s"] = 0.0; w["s_max"] = 1e12))
_trc_findings(rep, code) = [f for f in rep.findings if f.code == code && f.component_type == :transformer]
_trc_outcome(rep, id) = only(c for c in rep.results[:solution]["checks"] if c["id"] == id)["outcome"]

@testset "Transformer ratings are checked against the case" begin
    tol = BMOPFTools._solution_tolerances()["bound_violation_rtol"]
    @testset "$kind" for kind in ("single_phase", "center_tap", "wye_delta", "delta_wye",
                                  "single_phase_autotransformer", "open_delta_regulator", "n_winding")
        net = _trc_case(kind); r = _trc_solve(net)
        @test r["termination_status"] in SOLVED_STATUSES
        plain = profile_solution(net, r)
        @test _trc_outcome(plain, "transformer_winding_currents") == "passed"
        @test _trc_outcome(plain, "declared_bounds_and_ratings") == "passed"
        for (side, k, apply!, value, quantity) in _trc_ratings(kind, net, r)
            rated(limit) = (n = deepcopy(net); apply!(n["transformer"][kind]["tx"], limit); n)
            valuekey, limitkey = quantity === :s ? ("s", "s_max") : ("cm", "i_max")
            here(f) = f.detail["side"] == side && string(f.detail["winding"]) == string(k) && haskey(f.detail, limitkey)
            # Outside the acceptance tolerance, and inside it.
            beyond = value / (1 + 1.5tol); near = value / (1 + 0.5tol)
            for point in (r, _trc_strip(r), _trc_tamper(r))
                rep = profile_solution(rated(beyond), point)
                f = only(filter(here, _trc_findings(rep, "E.SOL.THERMAL_VIOLATION")))
                @test f.detail[valuekey] ≈ value rtol = TRC_ORACLE_RTOL
                @test f.detail[limitkey] ≈ beyond rtol = RTOL_IDENTITY
                @test rep.results[:verdict]["status"] == "failed"

                rep = profile_solution(rated(near), point)
                @test !any(here, _trc_findings(rep, "E.SOL.THERMAL_VIOLATION"))
                @test any(here, _trc_findings(rep, "I.SOL.THERMAL_ACTIVE"))
                @test isempty(_trc_findings(rep, "W.SOL.LIMIT_UNASSESSED"))
            end
        end
    end

    @testset "imported delta-wye unit with its rating lowered" begin
        net = from_dss(joinpath(@__DIR__, "data", "pf_comparison", "pf_dy_xfmr.dss"))
        net["transformer"]["delta_wye"]["t1"]["s_rating"] = 36_000.0
        r = _trc_solve(net)
        relabel(r) = (q = deepcopy(r); q["transformer"]["tx"] = q["transformer"]["t1"]; q)
        loose(f) = (q = f(relabel(r)); q["transformer"]["t1"] = pop!(q["transformer"], "tx"); q)
        # Each wye coil feeds one phase-to-neutral load and one phase-to-neutral
        # branch of the core shunt the import places on the same bus.
        core = only(sh for sh in values(net["shunt"]) if length(sh["terminal_map"]) == 4)
        y = complex(core["G_1_1"], core["B_1_1"])
        supplied(k) = abs(complex(net["load"]["ld$k"]["p_nom"][1], net["load"]["ld$k"]["q_nom"][1]) +
                          conj(y) * _trc_volt(r, "lv", core["terminal_map"][parse(Int, k)], "n")^2)
        for point in (r, loose(_trc_strip), loose(_trc_tamper))
            rep = profile_solution(net, point)
            found = _trc_findings(rep, "E.SOL.THERMAL_VIOLATION")
            @test sort([f.detail["winding"] for f in found]) == ["1", "2", "3"]
            @test all(f -> isapprox(f.detail["s"], supplied(f.detail["winding"]); rtol = TRC_ORACLE_RTOL), found)
            @test all(f -> f.detail["s_max"] ≈ 12_000.0, found)
            @test rep.results[:verdict]["status"] == "failed"
        end
    end

    @testset "annotations and currents that disagree with the case" begin
        net = _trc_case("delta_wye"); x = net["transformer"]["delta_wye"]["tx"]
        x["s_rating"] = 1e5
        r = _trc_solve(net)
        @test _trc_outcome(profile_solution(net, r), "device_power") == "passed"
        for (key, value) in (("s", 0.0), ("s_max", 1e12))
            q = deepcopy(r); q["transformer"]["tx"]["to"]["1"][key] = value
            rep = profile_solution(net, q)
            f = only(f for f in rep.findings if f.code == "E.SOL.DEVICE_POWER_RESIDUAL")
            @test f.detail["worst"][1]["component"] == "transformer"
            @test f.detail["worst"][1]["side"] == "to" && f.detail["worst"][1]["winding"] == 1
        end
        # A reported current at half its value, consistent in itself.
        q = deepcopy(r); w = q["transformer"]["tx"]["to"]["3"]
        foreach(k -> (w[k] /= 2), ("cr", "ci", "cm"))
        rep = profile_solution(net, q)
        f = only(f for f in rep.findings if f.code == "E.SOL.BRANCH_CURRENT_RESIDUAL")
        @test f.detail["worst"][1]["transformer"] == "tx"
        @test _trc_outcome(rep, "transformer_winding_currents") == "failed"
        # It does not hide the overload of that winding.
        x["s_rating"] = 3 * _trc_power(net, "l3") / 1.1
        found = _trc_findings(profile_solution(net, q), "E.SOL.THERMAL_VIOLATION")
        @test any(f -> f.detail["winding"] == "3", found)
        # A winding the result leaves out is missing evidence.
        q = deepcopy(r); delete!(q["transformer"]["tx"]["to"], "3")
        @test _trc_outcome(profile_solution(net, q), "transformer_winding_currents") == "indeterminate"
    end

    @testset "a rating that cannot be reconstructed is unassessed" begin
        unassessed(rep) = only(_trc_findings(rep, "W.SOL.LIMIT_UNASSESSED")).detail
        # No leakage: the voltages do not determine the current.
        net = _trc_case("delta_wye"); x = net["transformer"]["delta_wye"]["tx"]
        foreach(k -> (x[k] = 0.0), ("r_series_from", "r_series_to", "x_series_from", "x_series_to")); x["s_rating"] = 1e5
        r = _trc_solve(net)
        rep = profile_solution(net, r)
        @test unassessed(rep)["reason"] == "transformer_needs_ideal_coupling"
        @test length(unassessed(rep)["limits"]) == 3
        @test _trc_outcome(rep, "declared_bounds_and_ratings") == "indeterminate"
        @test rep.results[:verdict]["status"] == "indeterminate"
        @test _trc_outcome(rep, "transformer_winding_currents") == "not_assessed"
        # The result's own current still convicts it against the case rating.
        x["s_rating"] = 3 * _trc_power(net, "l3") / 1.1
        for point in (r, _trc_tamper(r))
            f = only(_trc_findings(profile_solution(net, point), "E.SOL.THERMAL_VIOLATION"))
            @test f.detail["winding"] == "3" && f.detail["basis"] == "reported"
            @test f.detail["s"] ≈ _trc_power(net, "l3") rtol = TRC_ORACLE_RTOL
        end

        net = _trc_case("delta_wye"); x = net["transformer"]["delta_wye"]["tx"]; x["s_rating"] = 1e5
        r = _trc_solve(net)
        q = deepcopy(r); delete!(q["bus"]["t"], "a")
        rep = profile_solution(net, q)
        @test unassessed(rep)["reason"] == "missing_voltage"
        @test rep.results[:verdict]["status"] == "indeterminate"
    end

    @testset "the solved tap enters the winding equations" begin
        net = _trc_case("single_phase"); x = net["transformer"]["single_phase"]["tx"]
        r = _trc_solve(net)
        solved = x["tap"]
        s = _trc_volt(r, "f", "p", "n") * _trc_source(r, "p")
        x["s_rating"] = s / 1.01
        merge!(x, Dict{String,Any}("tap" => 1.0, "tap_min" => 0.9, "tap_max" => 1.1))
        r["transformer"]["tx"]["tap"] = solved
        rep = profile_solution(net, r)
        @test _trc_outcome(rep, "transformer_winding_currents") == "passed"
        @test only(_trc_findings(rep, "E.SOL.THERMAL_VIOLATION")).detail["s"] ≈ s rtol = TRC_ORACLE_RTOL
        delete!(r["transformer"]["tx"], "tap")
        x["s_rating"] = 10s
        rep = profile_solution(net, r)
        @test only(_trc_findings(rep, "W.SOL.LIMIT_UNASSESSED")).detail["reason"] == "missing_transformer_tap"
        @test _trc_outcome(rep, "transformer_winding_currents") == "indeterminate"
        # A range of one value fixes the tap.
        x["tap_min"] = x["tap_max"] = solved
        @test _trc_outcome(profile_solution(net, r), "transformer_winding_currents") == "passed"
    end

    @testset "free taps as solved: $kind" for (kind, key) in (("single_phase", "tap"),
            ("center_tap", "tap"), ("wye_delta", "tap"), ("delta_wye", "tap"),
            ("single_phase_autotransformer", "tap_ratio"), ("open_delta_regulator", "tap_ratio"))
        net = _trc_case(kind); x = net["transformer"][kind]["tx"]
        wide(v) = kind == "open_delta_regulator" ? [v, v] : v
        x[key * "_min"] = wide(0.9); x[key * "_max"] = wide(1.1)
        r = solve_opf(net; optimizer=optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...))
        @test r["termination_status"] in SOLVED_STATUSES
        rep = profile_solution(net, r)
        for id in ("transformer_winding_currents", "terminal_kcl")
            @test _trc_outcome(rep, id) == "passed"
        end
        side, k, apply!, value, _ = first(_trc_ratings(kind, net, r))
        apply!(x, value / (1 + 1.5tol))
        found = _trc_findings(profile_solution(net, _trc_strip(r)), "E.SOL.THERMAL_VIOLATION")
        f = only(f for f in found if f.detail["side"] == side && f.detail["winding"] == string(k))
        @test f.detail["s"] ≈ value rtol = TRC_ORACLE_RTOL
        # Another tap contradicts the currents the devices draw.
        q = deepcopy(r); tap = q["transformer"]["tx"][key]
        q["transformer"]["tx"][key] = tap .* 1.001
        @test _trc_outcome(profile_solution(net, q), "terminal_kcl") == "failed"
    end

    @testset "a declared rating is never dropped" begin
        net = _trc_case("single_phase"); x = net["transformer"]["single_phase"]["tx"]
        r = _trc_solve(net)
        x["i_max_from"] = _trc_source(r, "p") / 2
        @test only(_trc_findings(profile_solution(net, r), "E.SOL.THERMAL_VIOLATION")).detail["winding"] == 1
        for bad in ("5000", -5.0)
            net = _trc_case("single_phase"); net["transformer"]["single_phase"]["tx"]["s_rating"] = bad
            rep = profile_solution(net, r)
            f = only(_trc_findings(rep, "W.SOL.LIMIT_UNASSESSED"))
            @test f.detail["reason"] == "invalid_rating" && f.detail["invalid_fields"] == ["s_rating"]
            @test rep.results[:verdict]["status"] == "indeterminate"
        end
    end

    @testset "an unassessed rating leaves the voltage contract alone" begin
        net = _trc_case("delta_wye"); x = net["transformer"]["delta_wye"]["tx"]
        foreach(k -> (x[k] = 0.0), ("r_series_from", "r_series_to", "x_series_from", "x_series_to"))
        r = _trc_solve(net)
        without = check_claimed_solution_validity(net, r).status
        x["s_rating"] = 1e5
        @test check_claimed_solution_validity(net, r).status == without
        @test without != :indeterminate
    end

    @testset "a loading the voltages cannot separate from its rating" begin
        net = _trc_case("delta_wye"); r = _trc_solve(net)
        # Widen the numerical resolution until it straddles the acceptance limit.
        cfg = load_config(); cfg["solution"]["branch_current_rtol"] = 1e-2
        net["transformer"]["delta_wye"]["tx"]["s_rating"] = 3 * _trc_power(net, "l3") / (1 + 0.5tol)
        here(rep, code) = [f for f in _trc_findings(rep, code)]
        rep = profile_solution(net, r; config=cfg)
        @test only(here(rep, "I.SOL.THERMAL_ACTIVE")).detail["basis"] == "reported"
        @test isempty(here(rep, "W.SOL.LIMIT_UNASSESSED"))
        q = _trc_annotate!(_trc_strip(r), w -> (delete!(w, "cr"); delete!(w, "ci")))
        rep = profile_solution(net, q; config=cfg)
        @test only(here(rep, "W.SOL.LIMIT_UNASSESSED")).detail["reason"] == "current_not_resolved"
        @test isempty(here(rep, "E.SOL.THERMAL_VIOLATION"))
    end
end

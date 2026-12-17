# projection_tests.jl
#
# Tests for the OPF-solution → snapshot projection (`project_solution`,
# `dispatch_as_loads`) and the 3-way feasibility oracle
# (`run_projection_case`, in roundtrip_helpers.jl):
#
#   A = result["bus"]                       — the OPF-predicted state
#   B = solve_pf(project_solution(...))     — BMOPF's own determined re-solve
#   C = OpenDSS(to_dss(dispatch_as_loads))  — independent oracle
#
# A≈B is a pure-BMOPF correctness claim (projection reproduces the OPF); it runs
# whenever JuMP/Ipopt are present. A≈C / B≈C additionally exercise the PowerIO
# export and OpenDSS, and self-gate on `_HAS_ODS`.
#
# The controllable devices come from `add_ibrs` (DER placement): the raw
# pf_comparison decks import with NO generators/IBRs, so projection is exercised
# on augmented feeders — the real user flow (place DERs → solve → validate).
#
# `_HAS_ODS` / `_HAS_JUMP_IPOPT` are defined by the includer (runtests.jl).

include(joinpath(@__DIR__, "roundtrip_helpers.jl"))

const _PROJ_DIR = abspath(joinpath(@__DIR__, "data", "pf_comparison"))

# Transformer-free, export-PF-sound single-phase feeders (in roundtrip's
# RT_PF_SOUND). Augmented with a 1-φ IBR, their negative-load snapshot solves in
# OpenDSS and agrees with the OPF within the coarse PF tolerance.
const _PROJ_DER_CASES = ["pf_1ph_line", "pf_zip_1ph", "pf_exp_1ph"]

# Coarse oracle tolerance — the same atol=2 V / rtol=2 % the roundtrip PF gate
# uses. It absorbs the benign BMOPF↔OpenDSS floor (voltage-dependent load
# evaluation; OpenDSS clamping constant-power loads that PowerIO exports without
# `Vminpu/Vmaxpu`) while still catching a wrong sign / dropped injection.
const _PROJ_ATOL = ORACLE_COARSE_ATOL_V
const _PROJ_RTOL = ORACLE_COARSE_RTOL
# Smallest gap between two solved open-delta ratios that counts as different:
# well above the solver's tolerance on a tap ratio, well below a tap step.
const _PROJ_TAP_SPREAD = 1e-3

# A case that declares its neutral as "4" (terminal_conventions) instead of the
# conventional "n": the projection must find the phase terminals the OPF result
# is keyed by. No solver: the result carries the setpoints directly.
function _proj_conventions_case(neutral)
    bus = Dict{String,Any}("terminal_names" => ["1", "2", "3", neutral],
                           "perfectly_grounded_terminals" => [neutral])
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => bus),
        "generator" => Dict{String,Any}(
            "g1" => Dict{String,Any}("bus" => "b", "configuration" => "SINGLE_PHASE",
                "terminal_map" => ["2", neutral], "p_min" => [-7200.0], "p_max" => [0.0],
                "q_min" => [0.0], "q_max" => [0.0]),
            "g3" => Dict{String,Any}("bus" => "b", "configuration" => "WYE",
                "terminal_map" => ["1", "2", "3", neutral], "p_min" => zeros(3),
                "p_max" => fill(1e4, 3), "q_min" => fill(-1e3, 3), "q_max" => fill(1e3, 3))),
        "ibr" => Dict{String,Any}(
            "pv" => Dict{String,Any}("bus" => "b", "topology" => "FOUR_LEG",
                "terminal_map" => ["1", "2", "3", neutral], "p_min" => zeros(3),
                "p_max" => fill(5e3, 3), "q_min" => fill(-2e3, 3), "q_max" => fill(2e3, 3))))
    neutral == "n" || (net["terminal_conventions"] = Dict{String,Any}(
        "phase" => ["1", "2", "3"], "neutral" => [neutral], "earth" => String[]))
    pq(p, q) = Dict{String,Any}("pg" => p, "qg" => q)
    res = Dict{String,Any}(
        "generator" => Dict{String,Any}(
            "g1" => Dict{String,Any}("2" => pq(-7200.0, 0.0)),
            "g3" => Dict{String,Any}("1" => pq(1.0e3, 10.0), "2" => pq(2.0e3, 20.0), "3" => pq(3.0e3, 30.0))),
        "ibr" => Dict{String,Any}(
            "pv" => Dict{String,Any}("1" => pq(4.0e3, -1.0), "2" => pq(4.1e3, -2.0), "3" => pq(4.2e3, -3.0))))
    net, res
end

@testset "OPF → snapshot projection" begin

    if !_HAS_JUMP_IPOPT
        @test_skip "projection tests require JuMP + Ipopt"
    else
        opt = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

        # ── Unit: project_solution pins setpoints, does not mutate ────────────
        @testset "project_solution pins generation" begin
            net = from_dss(joinpath(_PROJ_DIR, "pf_1ph_line.dss"))
            net2, _ = add_ibrs(net)
            @test !isempty(get(net2, "ibr", Dict()))
            result = solve_opf(net2; optimizer = opt)

            net2_before = deepcopy(net2)
            snap = project_solution(net2, result)

            # Every pinned IBR now has p_min == p_max, q_min == q_max (the
            # solve_pf contract) at the solved dispatch.
            for (iid, inv) in snap["ibr"]
                @test inv["p_min"] == inv["p_max"]
                @test inv["q_min"] == inv["q_max"]
                r1 = result["ibr"][iid][first(keys(result["ibr"][iid]))]
                @test inv["p_min"][1] ≈ r1["pg"] atol=1e-6
                @test !haskey(inv, "control_profile")   # frozen, if it had one
            end
            @test snap["_meta"]["projection"]["ibrs"] == collect(keys(net2["ibr"]))

            # Caller's net is untouched (deep copy).
            @test net2 == net2_before
        end

        # ── Unit: infeasible result cannot be projected ───────────────────────
        @testset "project_solution reads the case's neutral labels" begin
            for neutral in ("4", "n")
                net, res = _proj_conventions_case(neutral)
                snap = project_solution(net, res)
                meta = snap["_meta"]["projection"]
                @test sort(meta["generators"]) == ["g1", "g3"]
                @test meta["ibrs"] == ["pv"]
                @test snap["generator"]["g1"]["p_min"] == snap["generator"]["g1"]["p_max"] == [-7200.0]
                @test snap["generator"]["g3"]["p_min"] == [1.0e3, 2.0e3, 3.0e3]
                @test snap["generator"]["g3"]["q_max"] == [10.0, 20.0, 30.0]
                @test snap["ibr"]["pv"]["p_max"] == [4.0e3, 4.1e3, 4.2e3]
                @test snap["ibr"]["pv"]["q_min"] == [-1.0, -2.0, -3.0]
            end
        end

        @testset "project_solution rejects infeasible" begin
            net = from_dss(joinpath(_PROJ_DIR, "pf_1ph_line.dss"))
            bad = Dict{String,Any}("feasible" => false, "termination_status" => "INFEASIBLE")
            @test_throws ArgumentError project_solution(net, bad)
        end

        # ── Unit: free tap projected, fixed tap untouched ─────────────────────
        @testset "project_solution writes free tap" begin
            net = from_dss(joinpath(_PROJ_DIR, "pf_dy_xfmr_tap.dss"))
            tid = first(keys(net["transformer"]["delta_wye"]))
            fixed_tap = net["transformer"]["delta_wye"][tid]["tap"]

            # Fixed tap (no bounds) → not reported → net tap left as-is.
            r_fixed = solve_opf(net; optimizer = opt)
            snap_fixed = project_solution(net, r_fixed)
            @test snap_fixed["transformer"]["delta_wye"][tid]["tap"] == fixed_tap

            # Free the tap → OPF reports it → projection writes the solved value.
            net["transformer"]["delta_wye"][tid]["tap_min"] = 0.9
            net["transformer"]["delta_wye"][tid]["tap_max"] = 1.1
            r_free = solve_opf(net; optimizer = opt)
            solved_tap = get(r_free["transformer"][tid], "tap", nothing)
            @test solved_tap !== nothing
            snap_free = project_solution(net, r_free)
            @test snap_free["transformer"]["delta_wye"][tid]["tap"] ≈ solved_tap
            @test !haskey(snap_free["transformer"]["delta_wye"][tid], "tap_min")
            @test !haskey(snap_free["transformer"]["delta_wye"][tid], "tap_max")
            @test net["transformer"]["delta_wye"][tid]["tap_min"] == 0.9
            @test tid in snap_free["_meta"]["projection"]["free_taps"]
        end

        # Regulator ratios must remain pinned in a subsequent power-flow solve.
        @testset "Projected regulator taps stay fixed in power flow" begin
            for kind in ("single_phase_autotransformer", "open_delta_regulator"),
                free_arms in ((true,true), (true,false), (false,true)), per_unit in (false,true)
                kind == "single_phase_autotransformer" && free_arms != (true,true) && continue
                bank = kind == "open_delta_regulator"
                phases = bank ? ["1","2","3"] : ["1"]
                terminals = vcat(phases,"n")
                xf = Dict{String,Any}("bus_from"=>"src", "bus_to"=>"reg",
                    "terminal_map_from"=>copy(terminals), "terminal_map_to"=>copy(terminals),
                    "regulator_type"=>"B", "s_rating"=>250000.,
                    "r_series_from"=>.35, "x_series_from"=>.15,
                    "r_series_to"=>.05, "x_series_to"=>.02)
                if bank
                    xf["connection"] = "ABBC"
                    xf["tap_ratio"] = [1.025,.99]
                    xf["tap_ratio_min"] = [free_arms[k] ? .97 : xf["tap_ratio"][k] for k in 1:2]
                    xf["tap_ratio_max"] = [free_arms[k] ? 1.06 : xf["tap_ratio"][k] for k in 1:2]
                else
                    xf["tap_ratio"] = 1.025
                    xf["tap_ratio_min"] = .97
                    xf["tap_ratio_max"] = 1.06
                end
                net = Dict{String,Any}(
                    "bus"=>Dict{String,Any}(b=>Dict{String,Any}("terminal_names"=>copy(terminals),
                        "perfectly_grounded_terminals"=>["n"]) for b in ("src","reg")),
                    "voltage_source"=>Dict{String,Any}("src"=>Dict{String,Any}("bus"=>"src",
                        "terminal_map"=>phases, "v_magnitude"=>fill(2400.,length(phases)),
                        "v_angle"=>[.13-2pi*(k-1)/3 for k in eachindex(phases)], "cost"=>fill(.2,length(phases)))),
                    "transformer"=>Dict{String,Any}(kind=>Dict{String,Any}("tx"=>xf)),
                    "load"=>Dict{String,Any}("ld"=>Dict{String,Any}("bus"=>"reg", "terminal_map"=>terminals,
                        "configuration"=>bank ? "WYE" : "SINGLE_PHASE",
                        "p_nom"=>bank ? [30000.,20000.,25000.] : [50000.],
                        "q_nom"=>bank ? [6000.,4000.,5000.] : [12000.])))
                before = deepcopy(net)
                result = solve_opf(net; optimizer=opt, per_unit)
                @test result["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL")
                snapshot = project_solution(net,result)
                pinned = snapshot["transformer"][kind]["tx"]
                if bank
                    for k in 1:2
                        # Fixed: no free range. A solved arm is pinned by equal
                        # bounds, which fix the tap at the bound (#752).
                        spec = BMOPFTools._odr_ratio_coeff_bounds(pinned,k)
                        @test spec === nothing || spec[1] == spec[2] == spec[3]
                        if !free_arms[k]
                            @test pinned["tap_ratio"][k] == xf["tap_ratio"][k]
                            @test pinned["tap_ratio_min"][k] == xf["tap_ratio_min"][k]
                            @test pinned["tap_ratio_max"][k] == xf["tap_ratio_max"][k]
                        end
                    end
                else
                    @test BMOPFTools._xfmr_ratio_coeff_bounds(kind,pinned) === nothing
                end
                @test net == before
                @test "tx" in snapshot["_meta"]["projection"]["free_taps"]
                pf = solve_pf(snapshot; optimizer=opt, per_unit)
                @test pf["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL")
                for (bus, values) in result["bus"], (terminal, v) in values
                    @test pf["bus"][bus][terminal]["vr"] ≈ v["vr"] atol=1e-4
                    @test pf["bus"][bus][terminal]["vi"] ≈ v["vi"] atol=1e-4
                end
            end
        end

        # A scalar or one-entry bound frees both open-delta regulators. The
        # projection must fix each one at its own solved ratio, so a voltage
        # limit on terminal 1 alone makes the two arms solve to different ratios.
        @testset "Projected open-delta taps with broadcast bounds" begin
            terminals = ["1","2","3","n"]
            for (lo, hi) in ((.97, 1.06), ([.97], [1.06])), per_unit in (false, true)
                xf = Dict{String,Any}("bus_from"=>"src", "bus_to"=>"reg",
                    "terminal_map_from"=>copy(terminals), "terminal_map_to"=>copy(terminals),
                    "regulator_type"=>"B", "s_rating"=>250000., "connection"=>"ABBC",
                    "r_series_from"=>.35, "x_series_from"=>.15,
                    "r_series_to"=>.05, "x_series_to"=>.02,
                    "tap_ratio"=>[1.025,.99], "tap_ratio_min"=>lo, "tap_ratio_max"=>hi)
                net = Dict{String,Any}(
                    "bus"=>Dict{String,Any}(
                        "src"=>Dict{String,Any}("terminal_names"=>copy(terminals),
                            "perfectly_grounded_terminals"=>["n"]),
                        "reg"=>Dict{String,Any}("terminal_names"=>copy(terminals),
                            "perfectly_grounded_terminals"=>["n"], "v_max"=>[2450.,3000.,3000.])),
                    "voltage_source"=>Dict{String,Any}("src"=>Dict{String,Any}("bus"=>"src",
                        "terminal_map"=>terminals[1:3], "v_magnitude"=>fill(2400.,3),
                        "v_angle"=>[.13-2pi*(k-1)/3 for k in 1:3], "cost"=>fill(.2,3))),
                    "transformer"=>Dict{String,Any}("open_delta_regulator"=>Dict{String,Any}("tx"=>xf)),
                    "load"=>Dict{String,Any}("ld"=>Dict{String,Any}("bus"=>"reg",
                        "terminal_map"=>terminals, "configuration"=>"WYE",
                        "p_nom"=>[30000.,20000.,25000.], "q_nom"=>[6000.,4000.,5000.])))
                result = solve_opf(net; optimizer=opt, per_unit)
                @test result["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL")
                solved = result["transformer"]["tx"]["tap_ratio"]
                # The case only tests the projection if the arms differ.
                @test abs(solved[1] - solved[2]) > _PROJ_TAP_SPREAD
                pinned = project_solution(net, result)["transformer"]["open_delta_regulator"]["tx"]
                for k in 1:2
                    @test pinned["tap_ratio_min"][k] == pinned["tap_ratio_max"][k] == solved[k]
                end
                pf = solve_pf(project_solution(net, result); optimizer=opt, per_unit)
                @test pf["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL")
                for (bus, values) in result["bus"], (terminal, v) in values, part in ("vr","vi")
                    @test isapprox(pf["bus"][bus][terminal][part], v[part];
                                   atol = _PROJ_ATOL, rtol = _PROJ_RTOL)
                end
            end
        end

        # ── Unit: dispatch_as_loads converts non-slack generation ─────────────
        @testset "dispatch_as_loads → negative loads" begin
            net = from_dss(joinpath(_PROJ_DIR, "pf_1ph_line.dss"))
            net2, _ = add_ibrs(net)
            result = solve_opf(net2; optimizer = opt)
            snap = project_solution(net2, result)
            iid = first(keys(snap["ibr"]))
            pinned_p = snap["ibr"][iid]["p_min"][1]

            loaded = dispatch_as_loads(snap)
            @test !haskey(loaded, "ibr") || isempty(loaded["ibr"])
            @test haskey(loaded["load"], "inj_$(iid)")
            inj = loaded["load"]["inj_$(iid)"]
            @test inj["model"] == "constant_power"
            @test inj["p_nom"][1] ≈ -pinned_p           # negative load = injection
            @test iid in loaded["_meta"]["dispatch_as_loads"]["converted"]
        end

        # ── A verdict needs solved, complete sides ─────────────────────────────
        @testset "the projection verdict refuses unsolved or incomplete sides" begin
            net = from_dss(joinpath(_PROJ_DIR, "pf_1ph_line.dss"))
            net2, _ = add_ibrs(net)
            result = solve_opf(net2; optimizer = opt)
            @test result["termination_status"] in SOLVED_STATUSES
            # A re-solve stopped by its iteration limit is not an operating
            # point, even when its voltages sit within the tolerance.
            capped = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "max_iter" => 1)
            rep = run_projection_case("capped", net2, result; optimizer = capped,
                                      atol = _PROJ_ATOL, rtol = _PROJ_RTOL)
            @test !pf_ok(rep.ab)
            @test occursin("status", rep.ab.note)
            @test any(contains("solve_pf ended with status"), rep.errors)
            # A result that omits a terminal of the network gets no verdict.
            partial = deepcopy(result)
            bus = first(b for b in keys(partial["bus"]) if length(partial["bus"][b]) > 1)
            dropped = last(sort!(collect(keys(partial["bus"][bus]))))
            delete!(partial["bus"][bus], dropped)
            rep = run_projection_case("partial", net2, partial; optimizer = opt,
                                      atol = _PROJ_ATOL, rtol = _PROJ_RTOL)
            @test !pf_ok(rep.ab)
            @test !isempty(rep.ab.missing_nodes)
            @test any(contains("reports no voltage"), rep.errors)
            # A result that did not solve is not projected at all.
            unsolved = merge(result, Dict("termination_status" => "ITERATION_LIMIT"))
            rep = run_projection_case("unsolved", net2, unsolved; optimizer = opt)
            @test !rep.projected_ok
            @test !pf_ok(rep.ab) && !pf_ok(rep.ac) && !pf_ok(rep.bc)
        end

        @testset "export warnings are classified, unknown ones as physical" begin
            @test export_warning_class("EMIT.DSS.VALUE_SUBSTITUTED: bus lb: terminal `a` is not a dss node number; emitted as node 1, its position on the bus") === :naming
            @test export_warning_class("EMIT.DSS.EXTRAS_DROPPED: linecode lc: matrix provenance `source` has no dss field; dropped") === :metadata
            @test export_warning_class("W.EXPORT.DSS_RATING_UNVERIFIED: DSS rating preservation is unverified") === :rating
            @test export_warning_class("EMIT.DSS.SOURCE_EQUIVALENT: source source: emitted with exact resistance cancellation") === :exact_equivalent
            @test export_warning_class("EMIT.DSS.VALUE_SUBSTITUTED: load ld1: exponential voltage model has no OpenDSS load model code; emitted constant power") === :physical
            @test export_warning_class("EMIT.DSS.SOMETHING_NEW: anything") === :physical
        end

        # ── A≈B: solve_pf on the projected net reproduces the OPF (tight) ─────
        @testset "A≈B self-consistency — $case" for case in _PROJ_DER_CASES
            net = from_dss(joinpath(_PROJ_DIR, "$case.dss"))
            net2, _ = add_ibrs(net)
            result = solve_opf(net2; optimizer = opt)
            rep = run_projection_case(case, net2, result;
                                      optimizer = opt, has_ods = false,
                                      atol = _PROJ_ATOL, rtol = _PROJ_RTOL)
            @test rep.projected_ok
            @test rep.n_pinned ≥ 1
            @test isempty(rep.errors)
            @test pf_ok(rep.ab)
            @test rep.ab.max_dV < 1e-2          # essentially exact
        end

        # ── A≈B≈C: independent OpenDSS oracle (gated) ─────────────────────────
        if _HAS_ODS
            @testset "A≈B≈C oracle — $case" for case in _PROJ_DER_CASES
                net = from_dss(joinpath(_PROJ_DIR, "$case.dss"))
                net2, _ = add_ibrs(net)
                result = solve_opf(net2; optimizer = opt)
                rep = run_projection_case(case, net2, result;
                                          optimizer = opt, has_ods = true,
                                          atol = _PROJ_ATOL, rtol = _PROJ_RTOL)
                @test isempty(rep.errors)
                @test pf_ok(rep.ab)
                if case == "pf_exp_1ph"
                    # The exporter writes the exponential load as constant
                    # power, so OpenDSS would solve a different circuit: the
                    # OpenDSS verdicts are withheld, not passed.
                    @test rep.ac.skipped && rep.bc.skipped
                    @test occursin("exponential", rep.ac.note)
                    @test !pf_ok(rep.ac)
                else
                    @test pf_ok(rep.ac)         # OpenDSS agrees with the OPF
                    @test pf_ok(rep.bc)
                end
            end

            # Transformer snapshot: projection, BMOPF re-solve, and the OpenDSS
            # export oracle agree after the tap ratio is materialized.
            @testset "freed-tap snapshot (A≈B≈C)" begin
                net = from_dss(joinpath(_PROJ_DIR, "pf_dy_xfmr_tap.dss"))
                tid = first(keys(net["transformer"]["delta_wye"]))
                net["transformer"]["delta_wye"][tid]["tap_min"] = 0.9
                net["transformer"]["delta_wye"][tid]["tap_max"] = 1.1
                result = solve_opf(net; optimizer = opt)
                # This fixture's one three-phase source is exported as native
                # Vsource.source. Explicitly map its internal EMF observations;
                # those nodes are not exposed in OpenDSS AllNodeNames.
                emf_bus = net["voltage_source"]["source"]["bus"]
                emf_nodes = Dict("Vsource.source" => ["$emf_bus.$k" for k in 1:3])
                rep = run_projection_case("pf_dy_xfmr_tap", net, result;
                                          optimizer = opt, has_ods = true,
                                          source_emf_nodes = emf_nodes,
                                          atol = _PROJ_ATOL, rtol = _PROJ_RTOL)
                @test isempty(rep.errors)
                @test pf_ok(rep.ab)
                @test pf_ok(rep.ac)
                @test pf_ok(rep.bc)
                # Twelve terminals: three EMF and three HV phases, the three LV
                # phases, the LV neutral, and two terminals the network declares
                # bonded to earth. The LV neutral is earthed through a shunt and
                # sits near zero volts; it is a node of the exported deck and is
                # compared. The two earth-bonded terminals are folded into the
                # deck's earth reference and excluded for that reason.
                @test length(network_nodes(net)) == 12
                @test length(grounded_nodes(net)) == 2
                @test rep.ac.n_nodes_compared == 10
                @test length(rep.ac.comparison.excluded) == 2
                @test isempty(rep.ac.missing_nodes)
            end
        else
            @test_skip "A≈C oracle requires OpenDSSDirect"
        end
    end
end

@testset "dispatch_as_loads: nominal voltage of the injection loads" begin
    # Own v_nom first; else a load's at the same bus and configuration; else
    # an injection converted earlier at that bus; else none.
    pinned(bus; kw...) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "n"],
        "p_min" => [1.0], "p_max" => [1.0], "q_min" => [0.0], "q_max" => [0.0],
        (String(k) => v for (k, v) in kw)...)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => ["a", "n"])
                                  for b in ("src", "b1", "b2", "b3")),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src")),
        "load" => Dict{String,Any}(
            "wye" => Dict{String,Any}("bus" => "b1", "configuration" => "WYE", "v_nom" => [230.0]),
            "delta" => Dict{String,Any}("bus" => "b1", "configuration" => "DELTA", "v_nom" => [400.0])),
        "generator" => Dict{String,Any}(
            "own" => pinned("b1"; v_nom = [240.0]),
            "borrow" => pinned("b1"),
            "none" => pinned("b2")),
        "ibr" => Dict{String,Any}(
            "after_gen" => pinned("b3"),
            "delta_ibr" => pinned("b1"; topology = "THREE_LEG")))
    net["generator"]["seed"] = pinned("b3"; v_nom = [210.0])
    loaded = dispatch_as_loads(net)
    vnom(id) = get(loaded["load"]["inj_$(id)"], "v_nom", nothing)
    @test vnom("own") == [240.0]
    @test vnom("borrow") == [230.0]          # WYE load, not the DELTA one
    @test vnom("delta_ibr") == [400.0]       # THREE_LEG maps to DELTA
    @test vnom("none") === nothing
    @test vnom("after_gen") == [210.0]       # borrowed from the converted generator
end

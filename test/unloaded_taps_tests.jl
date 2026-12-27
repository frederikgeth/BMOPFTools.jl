# Free taps on transformers that feed nothing (#973): the Finding
# I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS and pass 12 of `fix_case`.
#
# Expected sets are read off the network. Voltages follow from the turns ratio of
# an unloaded unit, V_to = V_from/(N0·tap), which is exact without a load.

using Test, BMOPFTools, JuMP, Ipopt

# Well above SOLVER_TIGHT's 1e-11 and far below the effect of a 1 % tap step.
const _UT_SOLVED_RTOL = 1e-6
# The core current causes a voltage drop in the leakage that the closed form
# leaves out: 0.5 A over 0.006 Ω is 1e-5 of 240 V, so 1e-3 leaves room.
const _UT_LEAKAGE_RTOL = 1e-3
const _UT_CODE = "I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS"

#   src ─ T1 ─ a1 ── a2 (load)
#       └ T2 ─ b1 ── b2 (nothing)
# Single-phase units, 11 kV : 240 V, both with a free tap from 0.9 to 1.1.
function _ut_net(; tap2=1.0, core=0.0, source=11000.0)
    unit(lv; kw...) = Dict{String,Any}("bus_from" => "src", "bus_to" => lv,
        "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
        "v_nom_from" => 11000.0, "v_nom_to" => 240.0, "s_rating" => 50e3,
        "r_series_from" => 12.0, "x_series_from" => 48.0,
        "tap" => 1.0, "tap_min" => 0.9, "tap_max" => 1.1, (string(k) => v for (k, v) in kw)...)
    line(a, b) = Dict{String,Any}("bus_from" => a, "bus_to" => b, "length" => 50.0, "linecode" => "lc",
        "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"])
    bus(; kw...) = Dict{String,Any}("terminal_names" => ["1", "n"],
        "perfectly_grounded_terminals" => ["n"], (string(k) => v for (k, v) in kw)...)
    band = (vpn_min=[216.0], vpn_max=[264.0])
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("src" => bus(), "a1" => bus(), "a2" => bus(; band...),
                                  "b1" => bus(), "b2" => bus()),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["1"], "v_magnitude" => [source], "v_angle" => [0.0], "cost" => [1.0])),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
            "R_series_1_1" => 5e-4, "X_series_1_1" => 1e-4, "R_series_2_2" => 5e-4, "X_series_2_2" => 1e-4)),
        "line" => Dict{String,Any}("a" => line("a1", "a2"), "b" => line("b1", "b2")),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "a2", "terminal_map" => ["1", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [10e3], "q_nom" => [2e3])),
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}(
            "T1" => unit("a1"), "T2" => unit("b1"; tap=tap2))))
    # A core shunt of `core` siemens on the secondary of the empty unit.
    core > 0 && (net["shunt"] = Dict{String,Any}("core" => Dict{String,Any}("bus" => "b1",
        "terminal_map" => ["1"], "G_1_1" => core, "B_1_1" => 0.0)))
    net
end
_ut_unit(net, id="T2") = net["transformer"]["single_phase"][id]
_ut_named(net) = (f = Finding[]; domain_rules_check(net, f); sort!([x.component_id for x in f if x.code == _UT_CODE]))
const _UT_ONLY = (; apply_largest_component=false, apply_simplify_network=false, apply_remove_zero_loads=false,
                  apply_source_bus_bounds=false, apply_remove_earthed_ideal_conductors=false,
                  apply_fix_unloaded_taps=true)
_ut_fix(net) = ((out, mf) = fix_case(net; recipe=FixRecipe(; _UT_ONLY...));
                (out, filter(e -> e.rule == "fix_unloaded_taps", mf.entries)))

@testset "Free taps on transformers that feed nothing" begin
    @testset "which units are named" begin
        net = _ut_net()
        @test _ut_named(net) == ["T2"]
        f = only(x for x in analyze(net).findings if x.code == _UT_CODE)
        @test f.severity == BMOPFTools.INFO
        @test (f.detail["sides"], f.detail["buses"], f.detail["n_downstream_shunts"]) == (["to"], ["b1"], 0)
        @test (f.detail["n_downstream_buses"], f.detail["downstream_buses"]) == (2, ["b1", "b2"])
        @test only(f.detail["taps"]) == Dict("regulator" => nothing, "min" => 0.9, "max" => 1.1, "stored" => 1.0,
                                                "declared" => true)

        # A load, a generator or an IBR anywhere downstream, also beyond another unit.
        for (family, record) in ("load" => net["load"]["ld"],
                "generator" => Dict{String,Any}("terminal_map" => ["1", "n"], "configuration" => "SINGLE_PHASE",
                                                "p_min" => [0.0], "p_max" => [1e3]))
            served = _ut_net()
            get!(served, family, Dict{String,Any}())["new"] = merge(record, Dict{String,Any}("bus" => "b2"))
            @test isempty(_ut_named(served))
        end
        chain = _ut_net()
        # T2 feeds T3.
        chain["bus"]["c1"] = deepcopy(chain["bus"]["b1"])
        chain["transformer"]["single_phase"]["T3"] = merge(_ut_unit(chain), Dict{String,Any}(
            "bus_from" => "b2", "bus_to" => "c1", "v_nom_from" => 240.0, "v_nom_to" => 240.0))
        @test _ut_named(chain) == ["T2", "T3"]
        chain["load"]["far"] = merge(chain["load"]["ld"], Dict{String,Any}("bus" => "c1"))
        @test isempty(_ut_named(chain))

        # No free tap: no bounds, equal bounds, invalid bounds.
        for change in (t -> (delete!(t, "tap_min"); delete!(t, "tap_max")), t -> t["tap_min"] = 1.1,
                       t -> t["tap_min"] = 1.2)
            fixed = _ut_net(); change(_ut_unit(fixed))
            @test isempty(_ut_named(fixed))
        end
        # A phase shunt draws power, but is not a customer; a capacitor holds the unit back.
        @test _ut_named(_ut_net(core=1e-3)) == ["T2"]
        cap = _ut_net()
        cap["capacitor"] = Dict{String,Any}("c" => Dict{String,Any}("bus" => "b2", "terminal_map" => ["1", "n"],
            "configuration" => "SINGLE_PHASE", "q_rated" => [1e3], "v_nom" => 240.0))
        @test isempty(_ut_named(cap))
        # `from_dss` imports capacitors and reactors as shunts: a susceptance on a
        # phase counts as one, a neutral reactor and a conductance do not.
        shunted(tm; kw...) = (n = _ut_net(); n["shunt"] = Dict{String,Any}("s" => Dict{String,Any}("bus" => "b2",
            "terminal_map" => tm, (string(k) => v for (k, v) in kw)...)); n)
        for b in (0.5, -0.5)
            @test isempty(_ut_named(shunted(["1"]; G_1_1=0.0, B_1_1=b)))
            @test isempty(last(_ut_fix(shunted(["1"]; G_1_1=0.0, B_1_1=b))))
            @test isempty(_ut_named(shunted(["1", "n"]; B_1_1=b, B_1_2=-b, B_2_1=-b, B_2_2=b)))
            @test _ut_named(shunted(["n"]; B_1_1=b)) == ["T2"]
        end
        lossy = _ut_net(core=1e-3); f = Finding[]; domain_rules_check(lossy, f)
        f = only(x for x in f if x.code == _UT_CODE)
        @test f.detail["n_downstream_shunts"] == 1 && occursin("1 shunt(s) there draw", f.message)
        # More buses than the detail lists.
        long = _ut_net()
        for k in 3:14
            long["bus"]["b$k"] = deepcopy(long["bus"]["b1"])
            long["line"]["b$k"] = merge(long["line"]["b"], Dict{String,Any}("bus_from" => "b$(k-1)", "bus_to" => "b$k"))
        end
        f = only(x for x in analyze(long).findings if x.code == _UT_CODE)
        @test (f.detail["n_downstream_buses"], length(f.detail["downstream_buses"])) == (14, 10)
        # A load of zero power still marks a customer; the default `fix_case`
        # removes it first, so the pass then holds the tap.
        zero_load = _ut_net()
        zero_load["load"]["z"] = merge(zero_load["load"]["ld"], Dict{String,Any}("bus" => "b2", "p_nom" => [0.0], "q_nom" => [0.0]))
        @test isempty(_ut_named(zero_load)) && isempty(last(_ut_fix(zero_load)))
        out, _ = fix_case(zero_load; recipe=FixRecipe(; _UT_ONLY..., apply_remove_zero_loads=true))
        @test _ut_unit(out)["tap_min"] == 1.0
        # A unit written the other way round, with the empty side as its from side.
        flipped = _ut_net(); t = _ut_unit(flipped)
        t["bus_from"], t["bus_to"] = "b1", "src"; t["v_nom_from"], t["v_nom_to"] = 240.0, 11000.0
        @test _ut_named(flipped) == ["T2"]
    end

    @testset "a tie to another supply" begin
        tie(open) = Dict{String,Any}("bus_from" => "a2", "bus_to" => "b2", "open_switch" => open,
            "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"])
        net = _ut_net(); net["switch"] = Dict{String,Any}("tie" => tie(false))
        @test isempty(_ut_named(net))
        @test isempty(last(_ut_fix(net)))
        net["switch"]["tie"] = tie(true)
        @test _ut_named(net) == ["T2"]
        # Two units on one busbar and the same conductors: each is a second path
        # for the other.
        double = _ut_net(); double["transformer"]["single_phase"]["T3"] = deepcopy(_ut_unit(double))
        @test isempty(_ut_named(double))
    end

    @testset "a bank of single-phase units" begin
        function bank(taps; loaded=false)
            net = _ut_net(); wires = ["1", "2", "3", "n"]
            t = pop!(net["transformer"]["single_phase"], "T2")
            for b in ("src", "b1", "b2"); net["bus"][b]["terminal_names"] = wires; end
            net["voltage_source"]["vs"] = Dict{String,Any}("bus" => "src", "terminal_map" => wires[1:3],
                "v_magnitude" => fill(11000.0, 3), "v_angle" => [0.0, -2pi/3, 2pi/3], "cost" => [1.0, 1.0, 1.0])
            for (k, tap) in enumerate(taps)
                net["transformer"]["single_phase"]["B$k"] = merge(t, Dict{String,Any}("tap" => tap,
                    "terminal_map_from" => ["$k", "n"], "terminal_map_to" => ["$k", "n"]))
            end
            loaded && (net["load"]["b"] = merge(net["load"]["ld"], Dict{String,Any}("bus" => "b2")))
            net
        end
        @test _ut_named(bank([1.0, 1.0, 1.0])) == ["B1", "B2", "B3"]
        @test isempty(_ut_named(bank([1.0, 1.0, 1.0]; loaded=true)))
        out, entries = _ut_fix(bank([0.95, 0.95, 0.95]))
        @test all(_ut_unit(out, "B$k")["tap_min"] == 0.95 for k in 1:3) && length(entries) == 3
        # Held together or not at all: different taps, and a limit that one skip settles.
        limited = bank([0.95, 0.95, 0.95]); limited["bus"]["b2"]["vpn_max"] = fill(250.0, 3)
        for net in (bank([0.95, 1.0, 1.0]), limited)
            out, entries = _ut_fix(net)
            @test all(_ut_unit(out, "B$k")["tap_min"] == 0.9 for k in 1:3)
            @test length(entries) == 3 && all(e -> startswith(e.note, "skipped:"), entries)
        end
        # One unit with a fixed tap does not make the search leave the bank.
        mixed = bank([0.95, 0.95, 0.95]); mixed["bus"]["a2"]["vpn_max"] = [100.0]
        foreach(k -> delete!(_ut_unit(mixed, "B3"), k), ("tap_min", "tap_max"))
        @test _ut_unit(first(_ut_fix(mixed)), "B1")["tap_min"] == 0.95
    end

    @testset "regulators" begin
        net = _ut_net()
        t = pop!(net["transformer"]["single_phase"], "T2")
        for key in ("tap", "tap_min", "tap_max"); delete!(t, key); end
        merge!(t, Dict{String,Any}("v_nom_to" => 11000.0, "tap_ratio" => 1.05, "tap_ratio_min" => 0.9,
                                   "tap_ratio_max" => 1.1, "regulator_type" => "B"))
        net["transformer"]["single_phase_autotransformer"] = Dict{String,Any}("T2" => t)
        @test _ut_named(net) == ["T2"]
        out, entries = _ut_fix(net)
        r = out["transformer"]["single_phase_autotransformer"]["T2"]
        @test (r["tap_ratio_min"], r["tap_ratio_max"], length(entries)) == (1.05, 1.05, 1)
        # Open delta, one entry per regulator; the second is fixed already.
        t2 = merge(t, Dict{String,Any}("tap_ratio" => [1.05, 1.0], "tap_ratio_min" => [0.9, 0.95],
            "tap_ratio_max" => [1.1, 0.95]))
        taps = BMOPFTools._free_taps("open_delta_regulator", t2)
        @test [(x.regulator, x.lo, x.hi, x.stored) for x in taps] == [(1, 0.9, 1.1, 1.05)]
        # A type B regulator raises its output by the ratio, a type A lowers it.
        gain(type) = BMOPFTools._downstream_tap_factors("open_delta_regulator",
            merge(t2, Dict{String,Any}("regulator_type" => type)), [1.25, 1.0], "to")
        @test gain("B") == (1.0, 1.25) && gain("A") == (0.8, 1.0)
    end

    @testset "the pass" begin
        net = _ut_net()
        @test !FixRecipe().apply_fix_unloaded_taps
        @test _ut_unit(first(fix_case(net)))["tap_min"] == 0.9
        before = deepcopy(net)
        out, entries = _ut_fix(net)
        @test net == before
        @test (_ut_unit(out)["tap_min"], _ut_unit(out)["tap_max"]) == (1.0, 1.0)
        @test _ut_unit(out, "T1") == _ut_unit(net, "T1")
        e = only(entries)
        @test (e.component_type, e.component_id) == (:transformer, "T2")
        @test e.old_value == Dict("tap_min" => 0.9, "tap_max" => 1.1)
        @test e.new_value == Dict("tap_min" => 1.0, "tap_max" => 1.0)
        @test isempty(_ut_named(out)) && isempty(last(_ut_fix(out)))
        # A declared tap outside the range moves to the nearest bound.
        @test _ut_unit(first(_ut_fix(_ut_net(tap2=1.2))))["tap_min"] == 1.1

        # 240 V divided by the tap: 250 V at 0.96, 230.8 V at 1.04.
        limited(tap; kw...) = (n = _ut_net(tap2=tap); for (k, v) in kw; n["bus"]["b2"][string(k)] = v; end; n)
        for (n, fixed) in ((limited(0.96; vpn_max=[249.0]), false), (limited(0.96; vpn_max=[251.0]), true),
                           (limited(1.04; vpn_min=[232.0]), false), (limited(1.04; vpn_min=[230.0]), true),
                           (limited(0.96; v_max=[249.0]), false), (limited(1.0; vpn_min=[240.0], vpn_max=[240.0]), true),
                           (limited(1.0; vpp_max=[500.0]), false))   # not comparable on one phase
            out, entries = _ut_fix(n)
            @test (_ut_unit(out)["tap_min"] == _ut_unit(out)["tap_max"]) == fixed
            @test startswith(only(entries).note, "skipped:") == !fixed
            @test (only(entries).new_value === nothing) == !fixed
        end
        # The set-point of the source counts: at 1.05 pu the bus has 252 V.
        high = _ut_net(source=11550.0); high["bus"]["src"]["v_declared"] = 11000.0
        for (limit, fixed) in ((245.0, false), (253.0, true))
            high["bus"]["b2"]["vpn_max"] = [limit]
            @test (_ut_unit(first(_ut_fix(high)))["tap_min"] == 1.0) == fixed
        end
        # A tap that is not declared is read as 1, and the manifest says so.
        silent = _ut_net(); delete!(_ut_unit(silent), "tap")
        out, entries = _ut_fix(silent)
        @test _ut_unit(out)["tap_min"] == 1.0 && occursin("declares no tap", only(entries).note)
        @test occursin("its declared tap", only(last(_ut_fix(_ut_net()))).note)
        # Limits from `augment_case` count when they are there first: 240/0.9 = 267 V
        # is above 1.10 pu.
        recipe = AugmentationRecipe(v_min_pu=0.94, v_max_pu=1.10)
        early = _ut_net(tap2=0.9)
        limited_first = first(augment_case(early; recipe))
        @test startswith(only(last(_ut_fix(limited_first))).note, "skipped:")
        @test !startswith(only(last(_ut_fix(early))).note, "skipped:")
        # Unit after unit: 240/0.95 = 252.6 V behind T2, 240/0.95² = 265.9 V behind T3.
        chain = _ut_net(tap2=0.95); chain["bus"]["c1"] = Dict{String,Any}("terminal_names" => ["1", "n"],
            "perfectly_grounded_terminals" => ["n"], "vpn_max" => [260.0])
        chain["transformer"]["single_phase"]["T3"] = merge(_ut_unit(chain), Dict{String,Any}(
            "bus_from" => "b2", "bus_to" => "c1", "v_nom_from" => 240.0))
        out, entries = _ut_fix(chain)
        @test [(e.component_id, startswith(e.note, "skipped:")) for e in entries] == [("T2", false), ("T3", true)]
        # With a fixed tap on T3, T2 answers for the limit behind it.
        for (bounds, limit, held) in (((nothing, nothing), 260.0, false), ((nothing, nothing), 270.0, true),
                                      ((1.0, 1.0), 255.0, true), ((1.0, 1.0), 250.0, false))
            behind = deepcopy(chain); behind["bus"]["c1"]["vpn_max"] = [limit]
            t3 = _ut_unit(behind, "T3")
            for (key, v) in zip(("tap_min", "tap_max"), bounds)
                v === nothing ? delete!(t3, key) : (t3[key] = v)
            end
            out, entries = _ut_fix(behind)
            @test only(entries).component_id == "T2"
            @test (_ut_unit(out)["tap_min"] == 0.95) == held
        end
    end

    @testset "the optimum" begin
        solve(n) = solve_opf(n; optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT)
        volts(r) = hypot(r["bus"]["b2"]["1"]["vr"], r["bus"]["b2"]["1"]["vi"])
        # The tap does not matter for the objective: held at 0.9, 1.0 and 1.02 the
        # empty side has 266.7, 240 and 235.3 V at one objective, which the free
        # tap cannot improve. Where a solver leaves the free tap is not tested.
        net = _ut_net(); _ut_unit(net)["tap_max"] = 1.02
        free = solve(net)
        @test free["termination_status"] in SOLVED_STATUSES
        for tap in (0.9, 1.0, 1.02)
            _ut_unit(net)["tap"] = tap
            held = solve(first(_ut_fix(net)))
            @test held["termination_status"] in SOLVED_STATUSES
            @test isapprox(free["objective"], held["objective"]; rtol=_UT_SOLVED_RTOL)
            @test isapprox(volts(held), 240 / tap; rtol=_UT_SOLVED_RTOL)
        end
        # With a core shunt the free tap picks the lowest voltage, 240/1.1. Holding
        # it costs G·(240² − (240/1.1)²) watts, up to the drop in the leakage. The
        # source cost is per kW.
        g = 2e-3; net = _ut_net(core=g)
        extra = solve(first(_ut_fix(net)))["objective"] - solve(net)["objective"]
        @test isapprox(1000 * extra, g * 240^2 * (1 - 1 / 1.1^2); rtol=_UT_LEAKAGE_RTOL)
    end
end

# `s_max` entries that mean "no limit" (#897): `Inf` in memory, `null` in a file,
# and the very large number a case may use instead.
#
# Every expected dispatch is closed form. The unit is cheaper than the grid and
# the grid can absorb nothing for a profit, so the optimum is min(p_max, load).

using Test, BMOPFTools, JuMP, Ipopt, JSON3

const _SMU_PMAX_W = 4000.0
const _SMU_LOAD_W = 12000.0
# The documented bound of `_power_row_scale`: Ipopt's bound relaxation of 1e-8
# times a row scale of at most 100 times the largest P or Q limit.
const _SMU_BOX_RTOL = 1e-6
# Storage and ramp optima compare objectives and powers of a solve at Ipopt's
# default tolerance (1e-8, relative to scaled residuals).
const _SMU_MP_RTOL = 1e-5
const _SMU_LARGE = (1e5, 1e6, 1e9, 1e12, 1e15)

function _smu_net(kind; s_max=nothing, tm=["a", "n"], p_max=[_SMU_PMAX_W])
    net = parse_bmopf("""
    {"bus":{"src":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"grid":{"bus":"src","terminal_map":["a","b","c"],
       "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0943951,2.0943951],
       "cost":[0.2,0.2,0.2]}},
     "load":{"ld":{"bus":"src","terminal_map":["a","b","c","n"],"configuration":"WYE",
       "p_nom":[$_SMU_LOAD_W,$_SMU_LOAD_W,$_SMU_LOAD_W],"q_nom":[0.0,0.0,0.0]}}}
    """; from_string=true)
    n = length(p_max)
    d = Dict{String,Any}("bus" => "src", "terminal_map" => tm, "p_min" => zeros(n),
        "p_max" => p_max, "q_min" => zeros(n), "q_max" => zeros(n), "cost" => fill(0.1, n))
    kind == "ibr" ? (d["topology"] = n == 1 ? "SINGLE_PHASE" : "FOUR_LEG"; d["prime_mover"] = "PV") :
        (d["configuration"] = "WYE")
    s_max === nothing || (d["s_max"] = s_max)
    net[kind] = Dict{String,Any}("d" => d)
    net
end
_smu_pg(res, kind, t="a") = res[kind]["d"][t]["pg"]
_smu_hits(net) = (f = Finding[]; integrity_check(net, f);
    [x for x in f if x.code == "W.INT.DIM_MISMATCH" && get(x.detail, "field", "") == "s_max"])
_smu_text(net) = sprint(io -> write_bmopf(net, io))
_smu_sizes(net) = (m = build_opf_model(net).model;
    (num_variables(m), num_constraints(m; count_variable_in_set_constraints=true)))

@testset "Unlimited and very large s_max (#897)" begin
    @testset "$kind keeps its P limit, per_unit=$pu" for kind in ("generator", "ibr"),
            pu in (true, false)
        for s in (nothing, [Inf], ([x] for x in _SMU_LARGE)...)
            res = solve_opf(_smu_net(kind; s_max=s); per_unit=pu)
            @test res["termination_status"] in SOLVED_STATUSES
            @test isapprox(_smu_pg(res, kind), _SMU_PMAX_W; rtol=_SMU_BOX_RTOL)
        end
        # A large number on one coil does not loosen the coils that have a rating.
        net = _smu_net(kind; tm=["a", "b", "c", "n"], p_max=fill(_SMU_PMAX_W, 3),
                       s_max=[3000.0, 3000.0, 1e12])
        res = solve_opf(net; per_unit=pu)
        for (t, p) in (("a", 3000.0), ("b", 3000.0), ("c", _SMU_PMAX_W))
            @test isapprox(_smu_pg(res, kind, t), p; rtol=_SMU_BOX_RTOL)
        end
    end

    @testset "one-sided zero P limit" begin
        # The rating is the only scale here; its cap allows 1e-8 · 1 MVA = 0.01 W.
        atol_w = 0.011
        for pu in (true, false)
            # Costly to generate and free to absorb down to nothing: P sits at p_min.
            net = _smu_net("generator"; s_max=[1e12])
            d = net["generator"]["d"]; delete!(d, "p_max"); d["cost"] = [1.0]
            res = solve_opf(net; per_unit=pu)
            @test res["termination_status"] in SOLVED_STATUSES
            @test abs(_smu_pg(res, "generator")) <= atol_w
        end
    end

    @testset "Volt-watt on a very large s_max base" begin
        # At 230 V the curve allows the full base, so p_max binds on every coil.
        net = _smu_net("ibr"; tm=["a", "b", "c", "n"], p_max=fill(2000.0, 3),
                       s_max=[3000.0, 3000.0, 1e12])
        net["control_profile"] = Dict{String,Any}("v" => Dict{String,Any}("volt_watt" =>
            Dict{String,Any}("breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0],
                             "p_ref" => "S_MAX")))
        net["ibr"]["d"]["control_profile"] = "v"
        res = solve_opf(net)
        @test res["termination_status"] in SOLVED_STATUSES
        for t in ("a", "b", "c")
            @test isapprox(_smu_pg(res, "ibr", t), 2000.0; rtol=_SMU_BOX_RTOL)
        end
    end

    @testset "ramp and storage with s_max=$s" for s in ([Inf], [1e9], [1e12], [1e15])
        series = Dict{String,Any}(
            "avail" => Dict{String,Any}("values" => [0.25, 1.0]),
            "price" => Dict{String,Any}("values" => [0.1, 0.3]))
        # 1000 W are available first; the up-ramp of 1500 W/h then allows 2500 W.
        for kind in ("generator", "ibr")
            net = _smu_net(kind; s_max=s)
            net["time_series"] = series
            net[kind]["d"]["time_series"] = Dict{String,Any}("p_max" => "avail")
            r = solve_multiperiod_opf(net; duration_hours=1.0,
                ramps=[MultiperiodRamp(device="d", kind=Symbol(kind), up_w_per_h=1500.0)])
            @test r["termination_status"] in SOLVED_STATUSES
            @test isapprox([p[kind]["d"]["a"]["pg"] for p in r["periods"]], [1000.0, 2500.0];
                           rtol=_SMU_MP_RTOL)
        end
        # A 3 kWh store, 90 % each way, empty at the start: charge 3/0.9 kWh at
        # the low price and discharge 2.7 kWh at the high one. The load costs the same
        # in every schedule. With no P limits the energy capacity alone binds.
        for boxed in (true, false)
            net = _smu_net("ibr"; s_max=s, p_max=[5000.0])
            net["time_series"] = series
            net["voltage_source"]["grid"]["cost"] = fill(1.0, 3)
            net["voltage_source"]["grid"]["time_series"] = Dict{String,Any}("cost" => "price")
            d = net["ibr"]["d"]; d["cost"] = [0.0]; d["prime_mover"] = "BATTERY"
            boxed ? (d["p_min"] = [-5000.0]) : (delete!(d, "p_min"); delete!(d, "p_max"))
            r = solve_multiperiod_opf(net; duration_hours=1.0, storage=[MultiperiodStorage(
                ibr="d", energy_capacity_wh=3000, initial_energy_wh=0,
                charge_efficiency=0.9, discharge_efficiency=0.9)])
            @test r["termination_status"] in SOLVED_STATUSES
            load_kw = 3 * _SMU_LOAD_W / 1000
            @test isapprox(r["objective"], 0.1 * (load_kw + 3 / 0.9) + 0.3 * (load_kw - 2.7);
                           rtol=_SMU_MP_RTOL)
        end
    end

    @testset "storage with limits that vary over time, s_max=$s" for s in
            ([5000.0], [Inf], [1e12])
        # 25 W are available first and 5 kW then. A full 6 kWh store can deliver
        # 0.9 · 6000 = 5400 Wh, more than the 5025 Wh the P limits let through, so
        # both hours run at their limit.
        net = _smu_net("ibr"; s_max=s, p_max=[5000.0])
        net["time_series"] = Dict{String,Any}(
            "avail" => Dict{String,Any}("values" => [0.005, 1.0]),
            "price" => Dict{String,Any}("values" => [0.1, 0.3]))
        grid = net["voltage_source"]["grid"]
        grid["cost"] = fill(1.0, 3); grid["time_series"] = Dict{String,Any}("cost" => "price")
        d = net["ibr"]["d"]; d["cost"] = [0.0]; d["prime_mover"] = "BATTERY"; d["p_min"] = [-5000.0]
        d["time_series"] = Dict{String,Any}("p_max" => "avail", "p_min" => "avail")
        r = solve_multiperiod_opf(net; duration_hours=1.0, storage=[MultiperiodStorage(
            ibr="d", energy_capacity_wh=6000, initial_energy_wh=6000, final_energy_wh=0.0,
            charge_efficiency=0.9, discharge_efficiency=0.9)])
        @test r["termination_status"] in SOLVED_STATUSES
        @test isapprox(r["storage"]["d"]["power_w"], [25.0, 5000.0]; rtol=_SMU_MP_RTOL)
    end

    @testset "a profile on s_max keeps an unlimited entry" begin
        for x in (Inf, nothing)
            net = _smu_net("generator"; tm=["a", "b", "c", "n"], p_max=fill(_SMU_PMAX_W, 3),
                           s_max=Any[3000.0, 3000.0, x])
            net["time_series"] = Dict{String,Any}("f" => Dict{String,Any}("values" => [0.0, 0.5]))
            net["generator"]["d"]["time_series"] = Dict{String,Any}("s_max" => "f")
            @test get_snapshot(net, 1)["generator"]["d"]["s_max"] == [0.0, 0.0, Inf]
            @test get_snapshot(net, 2)["generator"]["d"]["s_max"] == [1500.0, 1500.0, Inf]
            res = solve_opf(net; t_index=2)
            @test isapprox(_smu_pg(res, "generator", "c"), _SMU_PMAX_W; rtol=_SMU_BOX_RTOL)
        end
    end

    @testset "augment_case derives nothing from an unlimited entry: $mover, coupled=$link" for
            mover in ("PV", "BATTERY", "STATCOM"), link in (false, true)
        net = _smu_net("ibr"; tm=["a", "b", "c", "n"], p_max=fill(_SMU_PMAX_W, 3),
                       s_max=[3000.0, 3000.0, Inf])
        # Dearer than the grid, so the unlimited coil has a finite optimum.
        d = net["ibr"]["d"]; d["prime_mover"] = mover; d["cost"] = fill(1.0, 3)
        foreach(k -> delete!(d, k), ("p_min", "p_max", "q_min", "q_max"))
        link && (d["dc_link_coupled"] = true)
        out = first(augment_case(net))
        @test all(isfinite, Iterators.flatten(get(out["ibr"]["d"], k, Float64[])
                  for k in ("p_min", "p_max", "q_min", "q_max")))
        @test parse_bmopf(_smu_text(out); from_string=true)["ibr"]["d"]["s_max"] == [3000.0, 3000.0, Inf]
        link || mover == "BATTERY" ||
            @test solve_opf(out)["termination_status"] in SOLVED_STATUSES
    end

    @testset "null entries in a case built in memory" begin
        net = _smu_net("generator"; tm=["a", "b", "c", "n"], p_max=fill(_SMU_PMAX_W, 3),
                       s_max=Any[3000.0, 3000.0, nothing])
        res = solve_opf(net)
        f = Finding[]; solution_check(net, res, f)
        @test !any(x -> x.code == "E.SOL.GEN_VIOLATION", f)
        @test profile_solution(net, res) isa BMOPFTools.SolutionReport
        kept = first(fix_case(net; recipe=FixRecipe(apply_generator_s_max=true)))
        @test kept["generator"]["d"]["s_max"] == [3000.0, 3000.0, Inf]
        @test first(augment_case(net))["generator"]["d"]["s_max"] == [3000.0, 3000.0, Inf]
    end

    @testset "DC droop without a finite limit is reported" begin
        net = _smu_net("ibr"; s_max=[Inf])
        d = net["ibr"]["d"]; delete!(d, "p_min"); delete!(d, "p_max")
        net["dc_bus"] = Dict{String,Any}("dc" => Dict{String,Any}("terminal_names" => ["p", "m"],
            "v_dc_nom" => [700.0, 0.0], "perfectly_grounded_terminals" => ["m"]))
        merge!(d, Dict{String,Any}("dc_bus" => "dc", "dc_terminal_map" => ["p", "m"],
            "dc_control" => "droop", "dc_droop" => 10.0, "dc_v_set" => 700.0))
        hits(n) = (f = Finding[]; domain_rules_check(n, f);
            count(x -> x.code == "W.DOM.DC_DROOP_BOUNDS", f))
        @test hits(net) == 1
        @test_throws ArgumentError build_opf_model(net)
        d["s_max"] = [5000.0]
        @test hits(net) == 0
    end

    @testset "an unlimited $kind is the model without s_max" for kind in ("generator", "ibr")
        for (tm, p) in ((["a", "n"], [_SMU_PMAX_W]), (["a", "b", "c", "n"], fill(_SMU_PMAX_W, 3)))
            absent = _smu_net(kind; tm, p_max=p)
            unlimited = _smu_net(kind; tm, p_max=p, s_max=fill(Inf, length(p)))
            @test _smu_sizes(unlimited) == _smu_sizes(absent)
        end
        bound(s) = solve_opf(_smu_net(kind; s_max=s); global_bound=true)["global_bound"]["lower_bound"]
        # 4 kW at 0.1 and the other 32 kW at 0.2 per kWh.
        optimum = 0.1 * 4 + 0.2 * 32
        @test isapprox(bound([Inf]), bound(nothing); rtol=_SMU_MP_RTOL)
        # The generator's bound closes on the optimum; an infinite entry used to
        # leave an auxiliary pair without a limit, and the bound open. An IBR
        # keeps such a pair in every case, so its bound needs a finite rating.
        kind == "generator" && @test isapprox(bound([Inf]), optimum; rtol=_SMU_MP_RTOL)
    end

    @testset "save and reload" begin
        # Every collection whose s_max is an array.
        function full_net(x)
            case = _smu_net("generator"; s_max=[x])
            case["ibr"] = _smu_net("ibr"; s_max=[x])["ibr"]
            case["bus"]["far"] = Dict{String,Any}("terminal_names" => ["a", "n"])
            case["bus"]["end"] = Dict{String,Any}("terminal_names" => ["a", "n"])
            lc = Dict{String,Any}("s_max" => [5e4, x], "i_max" => [100.0, 100.0])
            for i in 1:2
                lc["R_series_$(i)_$(i)"] = 1e-4; lc["X_series_$(i)_$(i)"] = 1e-4
            end
            case["linecode"] = Dict{String,Any}("lc" => lc)
            branch(f, t) = Dict{String,Any}("bus_from" => f, "bus_to" => t,
                "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"], "s_max" => [5e4, x])
            case["line"] = Dict{String,Any}("l" => merge(branch("src", "far"),
                Dict{String,Any}("linecode" => "lc", "length" => 10.0)))
            case["switch"] = Dict{String,Any}("sw" => merge(branch("far", "end"),
                Dict{String,Any}("open_switch" => false)))
            case
        end
        records = (("generator", "d"), ("ibr", "d"), ("line", "l"), ("linecode", "lc"), ("switch", "sw"))
        net = full_net(Inf)
        before = deepcopy(net)
        text = _smu_text(net)
        @test isequal(net, before)                       # the caller's case is untouched
        raw = JSON3.read(text, Dict{String,Any})
        back = parse_bmopf(text; from_string=true)
        for (coll, id) in records
            @test last(raw[coll][id]["s_max"]) === nothing
            @test back[coll][id]["s_max"] == net[coll][id]["s_max"]
        end
        @test BMOPFTools.case_sha256(back) == BMOPFTools.case_sha256(net)
        @test BMOPFTools.case_sha256(net) != BMOPFTools.case_sha256(full_net(1e9))
        # 1e999 overflows to Inf when read, and is stored as null afterwards.
        over = parse_bmopf(replace(text, "null" => "1e999"); from_string=true)
        @test over["generator"]["d"]["s_max"] == [Inf]
        @test occursin("null", _smu_text(over))

        # The integrity check accepts the unlimited entry, from text and from a file.
        shape_hits(n) = [f for f in analyze(n).findings if f.code == "W.INT.DIM_MISMATCH"]
        @test isempty(shape_hits(back))
        path = tempname() * ".json"; write(path, text)
        @test isempty(shape_hits(parse_bmopf(path)))
        # A case built in memory with nulls, without parse_bmopf, is the same case.
        nulls = JSON3.read(text, Dict{String,Any})
        @test isempty(_smu_hits(nulls)) && isempty(shape_hits(nulls))
        for n in (net, back, nulls), pu in (true, false)
            res = solve_opf(n; per_unit=pu)
            @test res["termination_status"] in SOLVED_STATUSES
            # Generator and IBR share phase a; both cost less than the grid.
            @test isapprox(_smu_pg(res, "generator") + _smu_pg(res, "ibr"), 2 * _SMU_PMAX_W;
                           rtol=_SMU_BOX_RTOL)
        end
        @test JSON3.read(sprint(io -> BMOPFTools.render_json(analyze(net), io))) isa JSON3.Object

        # The other writers and transformations that store the case.
        dss, _ = to_dss(net; allow_unverified_ratings=true)
        @test occursin("new generator.d ", lowercase(dss))
        for out in (first(fix_case(net)), simplify_network(net))
            @test parse_bmopf(_smu_text(out); from_string=true)["generator"]["d"]["s_max"] == [Inf]
        end
        # Collapsing a switch loses a finite rating, not one that limits nothing.
        dropped(n) = count(e -> e["code"] == "SWITCH_LIMIT_DROPPED",
                           get(simplify_network(n), "_simplification_log", []))
        @test dropped(net) == 1
        net["switch"]["sw"]["s_max"] = [Inf, Inf]
        @test dropped(net) == 0
        # Kron reduction keeps the entry of the phase that has no limit.
        star = _smu_net("generator"; tm=["a", "b", "c", "n"], p_max=fill(_SMU_PMAX_W, 3),
                        s_max=[3000.0, 3000.0, Inf])
        reduced = parse_bmopf(kron_reduce_neutrals(star; as_json=true); from_string=true)
        @test reduced["generator"]["d"]["s_max"] == [3000.0, 3000.0, Inf]
    end

    @testset "bundled schema: $coll s_max" for coll in ("line", "linecode", "generator", "ibr")
        # The JSON as stored: `analyze` and `parse_bmopf` turn null into Inf first.
        # The validator reports one issue per case, so the case has no other one
        # (the schema has no `cost` on a source). It has no `s_max` on a switch either.
        function validate(s_max)
            net = _smu_net("generator"; s_max=[5e4])
            net["ibr"] = _smu_net("ibr"; s_max=[5e4])["ibr"]
            delete!(net["voltage_source"]["grid"], "cost")
            net["bus"]["far"] = Dict{String,Any}("terminal_names" => ["a"])
            net["linecode"] = Dict{String,Any}("d" => Dict{String,Any}("R_series_1_1" => 1e-4,
                "X_series_1_1" => 1e-4, "s_max" => [5e4]))
            net["line"] = Dict{String,Any}("d" => Dict{String,Any}("bus_from" => "src",
                "bus_to" => "far", "length" => 10.0, "linecode" => "d", "s_max" => [5e4],
                "terminal_map_from" => ["a"], "terminal_map_to" => ["a"]))
            # The written file names its schema version; without one nothing is validated.
            raw = JSON3.read(_smu_text(net), Dict{String,Any})
            raw[coll]["d"]["s_max"] = s_max
            findings = Finding[]
            result = schema_check(raw, findings)
            (result["jsonschema_valid"], [f.code for f in findings if startswith(f.code, "E.SCHEMA.")])
        end
        @test validate([5e4]) == (true, String[])
        @test validate([nothing]) == (true, String[])
        @test validate([-5.0]) == (false, ["E.SCHEMA.RANGE"])
        @test validate(nothing) == (false, ["E.SCHEMA.TYPE"])
        @test validate(["big"]) == (false, ["E.SCHEMA.TYPE"])
    end

    @testset "one shape rule for the builder and the integrity check" begin
        for kind in ("generator", "ibr"), s in (3000.0, Inf)
            net = _smu_net(kind; s_max=s)
            @test length(_smu_hits(net)) == 1
            @test_throws ArgumentError solve_opf(net)
        end
        for kind in ("generator", "ibr"), pu in (true, false)
            net = _smu_net(kind); net[kind]["d"]["s_max"] = nothing
            @test only(_smu_hits(net)).component_id == "d"
            @test analyze(net) isa SummaryReport
            @test_throws ArgumentError solve_opf(net; per_unit=pu)
        end
        one = Dict{String,Any}("bus_from" => "src", "bus_to" => "far", "length" => 10.0,
            "linecode" => "lc", "terminal_map_from" => ["a"], "terminal_map_to" => ["a"])
        for (kind, rec) in (("line", one), ("switch", merge(delete!(delete!(copy(one),
                "linecode"), "length"), Dict{String,Any}("open_switch" => false)))),
                s in (5e4, nothing),
                pu in (true, false)
            net = _smu_net("generator")
            net["bus"]["far"] = Dict{String,Any}("terminal_names" => ["a"])
            # The linecode has a rating: a null on the line must not quietly take it.
            net["linecode"] = Dict{String,Any}("lc" => Dict{String,Any}("R_series_1_1" => 1e-4,
                "X_series_1_1" => 1e-4, "s_max" => [5e4]))
            net[kind] = Dict{String,Any}("x" => merge(rec, Dict{String,Any}("s_max" => s)))
            @test only(_smu_hits(net)).component_id == "x"
            @test analyze(net) isa SummaryReport
            @test_throws ArgumentError solve_opf(net; per_unit=pu)
        end
        # A generator's limits are not used by a power flow, malformed or not.
        net = _smu_net("generator"); net["generator"]["d"]["s_max"] = nothing
        net["generator"]["d"]["p_min"] = [_SMU_PMAX_W]
        @test solve_pf(net)["termination_status"] in SOLVED_STATUSES
        # A text entry is refused as an argument, not a MethodError.
        for pu in (true, false)
            @test_throws ArgumentError solve_opf(_smu_net("generator"; s_max=Any["big"]); per_unit=pu)
        end
    end
end

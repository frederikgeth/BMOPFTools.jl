# The solves refuse a load or a fixed injection whose current has no way back, such as a
# single-phase load on a neutral that nothing ties to earth (issue #991), and still solve
# an unearthed neutral that has an operating point.
#
# Expected values: the nullspace of the incidence matrix decides which coil currents
# Kirchhoff's current law sets to zero, and the voltage of an unearthed star point
# between two phases has a closed form.
#

using LinearAlgebra: nullspace

const _SC_V = 240.0
_sc_bus(; earthed=false) = Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
    "neutral_terminal" => "n", "perfectly_grounded_terminals" => earthed ? ["n"] : String[])
_sc_branch(from, to, map) = Dict{String,Any}("bus_from" => from, "bus_to" => to,
    "terminal_map_from" => map, "terminal_map_to" => map)
_sc_line(from, to, map; r=0.1) = merge!(_sc_branch(from, to, map),
    Dict{String,Any}("$(p)_series_$(k)_$(k)" => r for p in ("R", "X") for k in eachindex(map)))
_sc_load(bus, map, p, q=p ./ 3; kw...) = Dict{String,Any}("bus" => bus, "terminal_map" => map,
    "configuration" => length(map) == 2 ? "SINGLE_PHASE" : "WYE",
    "p_nom" => collect(Float64, p), "q_nom" => collect(Float64, q), (string(k) => v for (k, v) in kw)...)

# Source s, whose neutral is earthed, with a line of three phases to x and a line of
# four wires from x to y. Nothing ties the neutral of x and y to earth.
function _sc_net(loads...; r=0.1)
    return Dict{String,Any}(
        "bus" => Dict{String,Any}("s" => _sc_bus(earthed=true), "x" => _sc_bus(), "y" => _sc_bus()),
        "voltage_source" => Dict{String,Any}("v" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(_SC_V, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => ones(3))),
        "line" => Dict{String,Any}("a" => _sc_line("s", "x", ["1", "2", "3"]; r),
                                   "b" => _sc_line("x", "y", ["1", "2", "3", "n"]; r)),
        "load" => Dict{String,Any}("l$k" => l for (k, l) in enumerate(loads)))
end
_sc_limit(net, field, value) = (foreach(b -> net["bus"][b][field] = value, ("x", "y")); net)
_sc_generator(net, p, p_max=p) = (net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "x",
    "terminal_map" => ["1", "n"], "configuration" => "SINGLE_PHASE", "p_min" => [p], "p_max" => [p_max],
    "q_min" => [0.0], "q_max" => [p_max - p], "cost" => [1.0])); net)
# Loads behind a transformer whose primary returns to the neutral of x.
function _sc_transformer(; primary=["1", "n"])
    net = _sc_net(_sc_load("lv", ["1", "n"], [3e3]))
    net["bus"]["lv"] = _sc_bus(earthed=true)
    net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}("T" => merge!(
        _sc_branch("x", "lv", ["1", "n"]), Dict{String,Any}("terminal_map_from" => primary,
        "v_nom_from" => _SC_V, "v_nom_to" => _SC_V / 2, "s_rating" => 50e3,
        "r_series_from" => 0.01, "x_series_from" => 0.02))))
    return net
end
_sc_codes(net) = Set(f.code for f in analyze(net).findings)
# Above this no voltage of these cases is an answer; the unrefused solves gave 1e7 to 1e15 V.
const _SC_V_LIMIT = 10 * _SC_V
_sc_largest(r) = maximum(hypot(v["vr"], v["vi"]) for b in values(r["bus"]) for v in values(b) if v isa AbstractDict)

@testset "Stranded coils" begin
    one = _sc_load("x", ["1", "n"], [3e3])
    @testset "no way back: $name" for (name, net, device) in (
            ("one load", _sc_net(one), "load 'l1' (x.1–n)"),
            ("two loads on one bus", _sc_net(one, _sc_load("x", ["1", "n"], [2e3])), "load 'l1', load 'l2'"),
            ("two buses, same phase", _sc_net(one, _sc_load("y", ["1", "n"], [2e3])), "load 'l1', load 'l2'"),
            ("a star with one active phase", _sc_net(_sc_load("x", ["1", "2", "3", "n"], [1e3, 0, 0])), "load 'l1' (x.1–n)"),
            ("fixed generator", _sc_generator(_sc_net(), 2e3), "generator 'g'"),
            ("fixed generator and a larger load", _sc_generator(_sc_net(one), 2e3), "load 'l1', generator 'g'"),
            ("transformer primary", _sc_transformer(), "'T' at bus 'x'"))
        for solver in (solve_pf, solve_opf, solve_feasibility_opf), per_unit in (true, false)
            err = try solver(net; optimizer=Ipopt.Optimizer, per_unit); nothing catch e; e end
            @test err isa ArgumentError && occursin(device, err.msg)
            @test err isa ArgumentError && startswith(err.msg, "$(nameof(solver)): ")
        end
        name == "one load" && @test "E.PROV.FLOATING_NEUTRAL" in _sc_codes(net)
    end

    @testset "an unearthed neutral with an operating point solves: $name" for (name, net) in (
            ("two phases", _sc_net(one, _sc_load("x", ["2", "n"], [3e3]))),
            ("two phases, unequal, two buses", _sc_net(one, _sc_load("y", ["2", "n"], [1e3]))),
            ("star", _sc_net(_sc_load("x", ["1", "2", "3", "n"], [1e3, 2e3, 3e3]))),
            ("constant impedance", _sc_net(_sc_load("x", ["1", "n"], [3e3]; model="constant_impedance", v_nom=[_SC_V]))),
            ("no demand", _sc_net(_sc_load("x", ["1", "n"], [0.0]))),
            ("transformer between phases", _sc_transformer(primary=["1", "2"])))
        for solver in (solve_pf, solve_opf, solve_feasibility_opf), per_unit in (true, false)
            r = solver(net; optimizer=Ipopt.Optimizer, per_unit)
            @test r["termination_status"] in SOLVED_STATUSES
            @test _sc_largest(r) < _SC_V_LIMIT
        end
    end

    @testset "the star point between two phases" begin
        # Equal currents: S1/(V1 − V) + S2/(V2 − V) = 0, so V = (S1·V2 + S2·V1)/(S1 + S2).
        # The lines have 1e-6 ohm, and 25 A through them drop less than 1e-4 V.
        S1, S2 = 3e3 + 1e3im, 1e3 + 0.5e3im
        net = _sc_net(_sc_load("x", ["1", "n"], [real(S1)], [imag(S1)]),
                      _sc_load("x", ["2", "n"], [real(S2)], [imag(S2)]); r=1e-6)
        r = solve_pf(net; optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT)
        expected = (S1 * _SC_V * cis(-2pi / 3) + S2 * _SC_V) / (S1 + S2)
        v = r["bus"]["x"]["n"]
        @test complex(v["vr"], v["vi"]) ≈ expected atol=ORACLE_PF_ATOL_V
    end

    @testset "a way back that the case allows" begin
        refused(net) = (s = BMOPFTools._stranded_coils(net); !isempty(s.coils) || !isempty(s.windings))
        @test refused(_sc_net(one))
        earthed = _sc_net(one); earthed["bus"]["y"] = _sc_bus(earthed=true)
        @test !refused(earthed)
        carried = _sc_net(one); carried["line"]["a"] = _sc_line("s", "x", ["1", "2", "3", "n"])
        @test !refused(carried)
        shunted = _sc_net(one)
        shunted["shunt"] = Dict{String,Any}("e" => Dict{String,Any}("bus" => "y",
            "terminal_map" => ["n"], "G_1_1" => 0.1, "B_1_1" => 0.0))
        @test !refused(shunted)
        # A generator whose power can move balances the load; a smaller fixed one that is
        # larger than the load leaves a balance that losses could close.
        @test !refused(_sc_generator(_sc_net(one), 0.0, 5e3))
        @test !refused(_sc_generator(_sc_net(one), 4e3))
        # An open switch carries nothing, a closed one does.
        switched(open) = (n = _sc_net(one); n["switch"] = Dict{String,Any}("k" =>
            merge!(_sc_branch("s", "x", ["n"]), Dict{String,Any}("open_switch" => open))); n)
        @test refused(switched(true)) && !refused(switched(false))
    end

    @testset "the feasibility OPF locates the shortfall where a limit holds the voltage" begin
        for (field, value) in (("vpn_max", fill(1.1 * _SC_V, 3)), ("vn_max", 20.0))
            net = _sc_limit(_sc_net(one), field, value)
            @test_throws "no way back" solve_opf(net; optimizer=Ipopt.Optimizer)
            r = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
            @test r["termination_status"] in SOLVED_STATUSES
            @test _sc_largest(r) < _SC_V_LIMIT
            # The load draws at least |S|/V_max, and two slacks share it: one at each end.
            @test r["total_slack_magnitude_A"] > hypot(3e3, 1e3) / (1.1 * _SC_V) / 2
        end
        # A limit to earth does not hold the neutral, and an infinite one holds nothing.
        for (field, value) in (("v_max", fill(1.1 * _SC_V, 3)), ("vpn_max", fill(Inf, 3)))
            @test_throws "no way back" solve_feasibility_opf(_sc_limit(_sc_net(one), field, value);
                                                             optimizer=Ipopt.Optimizer)
        end
    end

    @testset "a hook can add a return path" begin
        net = _sc_net(one)
        earth!(ctx) = begin         # 1 S from x.n to earth, in SI
            m = opf_model(ctx)
            v(part) = opf_object(ctx, OpfModelKey(:variable, part, ("x", "n")))
            add_terminal_injection!(ctx, "x", "n", JuMP.@expression(m, -1.0 * v(:vr)), JuMP.@expression(m, -1.0 * v(:vi)))
        end
        r = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit=false, model_hook! =earth!)
        @test r["termination_status"] in SOLVED_STATUSES
        @test _sc_largest(r) < _SC_V_LIMIT
    end

    @testset "against the nullspace of the incidence matrix" begin
        # A coil current is zero in every solution of KCL exactly where its row of the
        # nullspace vanishes. The entries are sums of ±1 over orthonormal vectors.
        zero_entry = 1e-9
        rng = Random.Xoshiro(991)
        n_zero = n_group = 0
        for _ in 1:400
            buses = ["s", "x", "y", "z"]
            net = _sc_net()
            net["bus"]["z"] = _sc_bus()
            rand(rng) < 0.2 && (net["bus"]["z"] = _sc_bus(earthed=true))
            pairs = [(a, b) for (i, a) in enumerate(buses) for b in buses[i+1:end]]
            net["line"] = Dict{String,Any}("l$k" => _sc_line(pairs[rand(rng, 1:6)]...,
                filter(t -> rand(rng) < (t == "n" ? 0.5 : 0.8), ["1", "2", "3", "n"])) for k in 1:3)
            filter!(kv -> !isempty(kv.second["terminal_map_from"]), net["line"])
            net["load"] = Dict{String,Any}("d$k" => _sc_load(rand(rng, buses[2:4]),
                [rand(rng, ["1", "2", "3"]), "n"], [1e3 * rand(rng, 1:3)]) for k in 1:rand(rng, 1:4))
            node = Dict{Tuple{String,String},Int}()
            at(b, t) = get!(() -> length(node) + 1, node, (b, t))
            edges = Tuple{Any,Int,Int}[]         # (load or nothing, from, to), 0 for earth
            foreach(t -> push!(edges, (nothing, at("s", t), 0)), ["1", "2", "3", "n"])
            net["bus"]["z"]["perfectly_grounded_terminals"] == ["n"] && push!(edges, (nothing, at("z", "n"), 0))
            for l in values(net["line"]), t in l["terminal_map_from"]
                push!(edges, (nothing, at(l["bus_from"], t), at(l["bus_to"], t)))
            end
            for (id, l) in net["load"]
                push!(edges, (id, at(l["bus"], l["terminal_map"][1]), at(l["bus"], "n")))
            end
            A = zeros(length(node), length(edges))
            for (j, (_, a, b)) in enumerate(edges)
                a == 0 || (A[a, j] += 1); b == 0 || (A[b, j] -= 1)
            end
            N = nullspace(A)
            row(id) = vec(N[findfirst(e -> e[1] == id, edges), :])
            vanishes(v) = all(x -> abs(x) < zero_entry, v)
            zero_coils = Set(id for id in keys(net["load"]) if vanishes(row(id)))
            listed = [Set(c.id for c in g.coils) for g in BMOPFTools._stranded_coils(net).coils]
            single = Set(only(g) for g in listed if length(g) == 1)
            @test single == zero_coils
            for g in listed
                length(g) == 1 && continue
                # A group only passes current round itself, along one phase.
                @test vanishes(sum(row(id) for id in g))
                @test allequal(net["load"][id]["terminal_map"][1] for id in g)
                n_group += 1
            end
            n_zero += length(zero_coils)
        end
        @test n_zero > 50 && n_group > 5
    end
end

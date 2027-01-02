using Test, BMOPFTools, JuMP, Ipopt, JSON3

# A grid-forming unit alone does not supply its part of the network: `solve_pf` and
# `solve_opf` refuse the load there, and `analyze` says that no voltage source is
# connected. Uses `_unused_net` of ibr_control_reporting_tests.jl.

@testset "A grid-forming unit is no supply of its part of the network (#885)" begin
    code = "W.INT.GRID_FORMING_NOT_MODELED"
    # Source bus s — switch — b — line — e with a load at e and the unit at b.
    function parts(; open_switch=true, source=true, neutral_only=false, device...)
        net = _unused_net(; p_min=[1000.0], p_max=[1000.0], q_min=[0.0], q_max=[0.0], device...)
        for b in ("s", "e")
            net["bus"][b] = deepcopy(net["bus"]["b"])
        end
        source ? (net["voltage_source"]["s"]["bus"] = "s") : delete!(net, "voltage_source")
        wire = neutral_only ? ["n"] : ["a"]
        net["switch"] = Dict{String,Any}("sw" => Dict{String,Any}("bus_from" => "s", "bus_to" => "b",
            "terminal_map_from" => wire, "terminal_map_to" => wire, "open_switch" => open_switch))
        net["linecode"] = Dict{String,Any}("lc" => Dict{String,Any}(
            "R_series_1_1" => 3e-4, "X_series_1_1" => 1e-4))
        net["line"] = Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "b", "bus_to" => "e",
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"], "linecode" => "lc", "length" => 100.0))
        net["load"] = Dict{String,Any}("ld" => Dict{String,Any}("bus" => "e", "terminal_map" => ["a", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [1500.0], "q_nom" => [100.0]))
        net
    end
    connected(net) = only(f for f in analyze(net).findings if f.code == code).detail["voltage_source_connected"]
    solve(net) = solve_pf(net; optimizer=Ipopt.Optimizer)["termination_status"]
    for flags in ((grid_forming=true,), (v_ref_internal=230.0,), (grid_forming=true, v_ref_internal=230.0))
        for alone in (parts(; flags...), parts(; source=false, open_switch=false, flags...),
                      parts(; open_switch=false, neutral_only=true, flags...))
            @test connected(alone) === false
            @test_throws ArgumentError solve(alone)
            @test_throws ArgumentError solve_opf(alone; optimizer=Ipopt.Optimizer)
        end
        fed = parts(; open_switch=false, flags...)
        @test connected(fed) === true
        @test solve(fed) in SOLVED_STATUSES
    end
    # A transformer joins its two sides.
    through = parts(grid_forming=true)
    through["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}("t" => Dict{String,Any}(
        "bus_from" => "s", "bus_to" => "b", "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
        "v_ref_from" => 230.0, "v_ref_to" => 230.0, "s_rating" => 5000.0, "r_series_from" => 0.01,
        "r_series_to" => 0.01, "x_series_from" => 0.02, "x_series_to" => 0.02)))
    @test connected(through) === true
    @test solve(through) in SOLVED_STATUSES

    # The solvers refuse a `null` with the code that reports it.
    for (field, null_code) in ((:grid_forming, "E.INT.NON_BOOLEAN_VALUE"), (:v_ref_internal, "E.SCHEMA.TYPE"))
        @test_throws null_code solve(parts(; open_switch=false, (field => nothing,)...))
    end

    # The case and the Finding survive a file.
    net = parts(grid_forming=true, v_ref_internal=230.0)
    mktempdir() do dir
        path = joinpath(dir, "case.json")
        write_bmopf(net, path)
        back = parse_bmopf(path)
        @test back["ibr"]["pv"]["grid_forming"] === true
        @test back["ibr"]["pv"]["v_ref_internal"] == 230.0
        hit(n) = only(f for f in analyze(n).findings if f.code == code)
        @test hit(back).detail == hit(net).detail
        stored = JSON3.read(JSON3.write(hit(back).detail), Dict{String,Any})
        @test stored == hit(net).detail
    end
end

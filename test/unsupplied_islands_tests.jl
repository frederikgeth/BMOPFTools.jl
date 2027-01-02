# solve_pf / solve_opf / solve_multiperiod_opf refuse a demand that nothing
# supplies, and still solve every disconnected part that has a solution.
#
# Expected values are closed form: a disconnected constant impedance has the
# single solution V = 0, and a load behind a series impedance satisfies the
# source equation V_s = V + Z·conj(S/V), with every quantity taken from the
# case data. One OpenDSS deck shows that the refused buses are the ones OpenDSS
# reports as dead.

const _UI_EXT = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
const _UI_VS = 230.0

# Source bus s — line — m — switch — d — line — e, single phase with an earthed
# neutral at every bus. The switch is open unless `closed`.
function _ui_net(; closed=false, load=(2000.0, 500.0), extra=Dict{String,Any}())
    bus() = Dict{String,Any}("terminal_names" => ["a", "n"],
        "perfectly_grounded_terminals" => ["n"], "vpn_min" => [200.0], "vpn_max" => [260.0])
    line(f, t) = Dict{String,Any}("bus_from" => f, "bus_to" => t,
        "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
        "linecode" => "lc", "length" => 100.0)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}(b => bus() for b in ("s", "m", "d", "e")),
        "voltage_source" => Dict{String,Any}("v" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["a", "n"], "v_magnitude" => [_UI_VS, 0.0], "v_angle" => [0.0, 0.0])),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
            "R_series_1_1" => 0.3e-3, "X_series_1_1" => 0.1e-3)),
        "line" => Dict{String,Any}("l1" => line("s", "m"), "l2" => line("d", "e")),
        "switch" => Dict{String,Any}("sw" => Dict{String,Any}("bus_from" => "m", "bus_to" => "d",
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"], "open_switch" => !closed)))
    load === nothing || (net["load"] = Dict{String,Any}("ld" => Dict{String,Any}("bus" => "e",
        "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
        "p_nom" => [load[1]], "q_nom" => [load[2]])))
    return merge!(net, deepcopy(extra))
end

_ui_device(; kw...) = merge!(Dict{String,Any}("bus" => "d", "terminal_map" => ["a", "n"]),
    Dict{String,Any}(string(k) => v for (k, v) in kw))
_ui_gen(p, q) = Dict{String,Any}("generator" => Dict{String,Any}("g" => _ui_device(
    configuration="SINGLE_PHASE", p_min=[p[1]], p_max=[p[2]], q_min=[q[1]], q_max=[q[2]], cost=[0.1])))
_ui_ibr(; kw...) = Dict{String,Any}("ibr" => Dict{String,Any}("pv" => _ui_device(;
    topology="SINGLE_PHASE", p_min=[1500.0], p_max=[1500.0], q_min=[0.0], q_max=[0.0],
    s_max=[5000.0], kw...)))
_ui_islands(net) = BMOPFTools._unsupplied_islands(net)
_ui_status(r) = r["termination_status"]

function _ui_message(f)
    err = try f(); nothing catch e; e end
    @test err isa ArgumentError
    return err isa ArgumentError ? err.msg : ""
end

@testset "Unsupplied islands" begin
    @testset "a load behind an open switch is refused ($solve, per_unit=$pu)" for
            solve in (solve_pf, solve_opf), pu in (true, false)
        msg = _ui_message(() -> solve(_ui_net(); per_unit=pu, optimizer=Ipopt.Optimizer))
        @test occursin("$(nameof(solve)): 1 part", msg)
        @test occursin("bus(es) d, e with load 'ld'", msg)
    end

    @testset "the same load with the switch closed solves" begin
        r = solve_pf(_ui_net(closed=true); optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT)
        @test _ui_status(r) in SOLVED_STATUSES
        V = r["bus"]["e"]["a"]["vr"] + im * r["bus"]["e"]["a"]["vi"]
        Z = 200.0 * (0.3e-3 + 0.1e-3im)
        @test V + Z * conj((2000.0 + 500.0im) / V) ≈ _UI_VS atol = ORACLE_PF_ATOL_V
    end

    @testset "disconnected parts that have a solution still solve" begin
        for net in (_ui_net(load=nothing), _ui_net(load=(0.0, 0.0)))
            @test isempty(_ui_islands(net))
            @test _ui_status(solve_pf(net; optimizer=Ipopt.Optimizer)) in SOLVED_STATUSES
            @test _ui_status(solve_opf(net; optimizer=Ipopt.Optimizer)) in SOLVED_STATUSES
        end
        impedance = _ui_net()
        merge!(impedance["load"]["ld"], Dict{String,Any}("model" => "constant_impedance", "v_nom" => [230.0]))
        r = solve_pf(impedance; optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT)
        @test _ui_status(r) in SOLVED_STATUSES
        @test abs(r["bus"]["e"]["a"]["vm"]) < ORACLE_PF_ATOL_V
    end

    @testset "which devices are a demand" begin
        demand(net) = [["$f '$id'" for (f, id) in i.devices] for i in _ui_islands(net)]
        model(; kw...) = (n = _ui_net(); merge!(n["load"]["ld"],
            Dict{String,Any}(string(k) => v for (k, v) in kw)); n)
        @test demand(model(model="constant_current", v_nom=[230.0])) == [["load 'ld'"]]
        z(share) = model(model="zip", v_nom=[230.0], alpha_z=[share], alpha_p=[1 - share],
            beta_z=[1.0], beta_p=[0.0])
        @test isempty(demand(z(1.0)))
        @test demand(z(0.5)) == [["load 'ld'"]]
        # A fixed injection has no operating point there either; at zero it has.
        @test demand(_ui_net(load=nothing, extra=_ui_gen((1500.0, 1500.0), (0.0, 0.0)))) == [["generator 'g'"]]
        @test isempty(demand(_ui_net(load=nothing, extra=_ui_gen((0.0, 0.0), (0.0, 0.0)))))
    end

    @testset "which devices are a supply" begin
        refused(extra) = !isempty(_ui_islands(_ui_net(; extra)))
        @test refused(_ui_gen((1500.0, 1500.0), (0.0, 0.0)))
        # solve_pf accepts this pair as a fixed setpoint, so it is one here too.
        @test refused(_ui_gen((1500.0, 1500.0 + 1e-7), (0.0, 0.0)))
        @test !refused(_ui_gen((0.0, 5000.0), (0.0, 0.0)))
        @test !refused(_ui_gen((1500.0, 1500.0), (-5000.0, 5000.0)))
        @test refused(_ui_ibr())
        @test refused(_ui_ibr(grid_forming=true))          # the model does not use the flag
        @test !refused(_ui_ibr(p_min=[0.0]))
        @test !refused(_ui_ibr(dc_bus="dc"))
        profile(p) = merge(_ui_ibr(control_profile="cp"),
            Dict{String,Any}("control_profile" => Dict{String,Any}("cp" => p)))
        @test !refused(profile(Dict{String,Any}("volt_var" => Dict{String,Any}())))
        pf = profile(Dict{String,Any}("power_factor" => Dict{String,Any}("pf" => 0.95)))
        delete!(pf["ibr"]["pv"], "q_min"); delete!(pf["ibr"]["pv"], "q_max")
        @test refused(pf)
    end

    @testset "a dispatchable generator carries an islanded load in the OPF" begin
        r = solve_opf(_ui_net(extra=_ui_gen((0.0, 5000.0), (-5000.0, 5000.0))); optimizer=Ipopt.Optimizer)
        @test _ui_status(r) in SOLVED_STATUSES
        @test 200.0 - ORACLE_PF_ATOL_V <= r["bus"]["e"]["a"]["vm"] <= 260.0 + ORACLE_PF_ATOL_V
    end

    @testset "connections" begin
        # A transformer supplies its far side although it separates it galvanically.
        xf = Dict{String,Any}("transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}(
            "t" => Dict{String,Any}("bus_from" => "m", "bus_to" => "d"))))
        @test isempty(_ui_islands(_ui_net(extra=xf)))
        nw = Dict{String,Any}("transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}(
            "t" => Dict{String,Any}("windings" => Any[Dict{String,Any}("bus" => b) for b in ("m", "x", "d")]))))
        @test isempty(_ui_islands(_ui_net(extra=nw)))
        # A neutral-only switch is not a supply.
        neutral = _ui_net()
        merge!(neutral["switch"]["sw"], Dict{String,Any}("open_switch" => false,
            "terminal_map_from" => ["n"], "terminal_map_to" => ["n"]))
        @test only(_ui_islands(neutral)).buses == ["d", "e"]
    end

    @testset "solves that can add a supply are not judged" begin
        injected = solve_pf(_ui_net(); optimizer=Ipopt.Optimizer, model_hook! = ctx -> begin
            m = opf_model(ctx)
            ir = JuMP.@variable(m); ii = JuMP.@variable(m)
            add_terminal_injection!(ctx, "d", "a", ir, ii)
            v = opf_bases(ctx) === nothing ? _UI_VS : 1.0
            JuMP.@constraint(m, opf_object(ctx, OpfModelKey(:variable, :vr, ("d", "a"))) == v)
            JuMP.@constraint(m, opf_object(ctx, OpfModelKey(:variable, :vi, ("d", "a"))) == 0)
        end)
        @test _ui_status(injected) in SOLVED_STATUSES
        r = solve_feasibility_opf(_ui_net(); optimizer=Ipopt.Optimizer)
        @test _ui_status(r) in SOLVED_STATUSES
    end

    @testset "multi-period names the period" begin
        nets = [_ui_net(closed=true), _ui_net()]
        msg = _ui_message(() -> solve_multiperiod_opf(nets; duration_hours=1.0, optimizer=Ipopt.Optimizer))
        @test occursin("period 2: 1 part", msg)
    end

    @testset "OpenDSS reports the refused buses as dead" begin
        mktempdir() do dir
            deck = joinpath(dir, "dead.dss")
            write(deck, """
                Clear
                New Circuit.c basekv=0.4 pu=1.0 phases=3 bus1=s
                New Line.l1 bus1=s bus2=m phases=3 r1=0.3 x1=0.1 r0=0.3 x0=0.1 c1=0 c0=0 length=0.1
                New Line.l2 bus1=m bus2=d phases=3 r1=0.3 x1=0.1 r0=0.3 x0=0.1 c1=0 c0=0 length=0.1 enabled=no
                New Line.l3 bus1=d bus2=e phases=3 r1=0.3 x1=0.1 r0=0.3 x0=0.1 c1=0 c0=0 length=0.1
                New Load.near bus1=m phases=3 kv=0.4 kw=6 kvar=1 model=1
                New Load.far bus1=e phases=3 kv=0.4 kw=6 kvar=1 model=1
                Set voltagebases=[0.4]
                Calcvoltagebases
                Solve
                """)
            OpenDSSDirect.dss("Redirect \"$deck\"")
            dead = sort([b for b in OpenDSSDirect.Circuit.AllBusNames() if begin
                OpenDSSDirect.Circuit.SetActiveBus(b)
                maximum(OpenDSSDirect.Bus.VMagAngle()[1:2:end]) < ORACLE_PF_ATOL_V
            end])
            @test dead == ["d", "e"]
            net = from_dss(deck)
            @test only(_ui_islands(net)).buses == dead
            @test occursin("load 'far'", _ui_message(() -> solve_pf(net; optimizer=Ipopt.Optimizer)))
        end
    end
end

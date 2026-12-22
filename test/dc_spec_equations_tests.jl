using Test, BMOPFTools, JuMP, Ipopt

# Checks the equations stated on the staged DC-network pages
# (docs/src/spec/dc/*.md) against solved points. Each case solves a small
# network with the engine, then evaluates the page's equations on the reported
# DC terminal voltages, conductor currents and converter port quantities. Port
# currents the engine does not report (loads, sources) are computed from the
# page's port equation and must then close the page's current balance.

const _DC_TOL = SOLVER_TIGHT
# A droop law carries a smooth hinge, whose rounding limits the convergence
# measure the solver can reach.
const _DC_TOL_LAW = SOLVER_TIGHT_HINGE
const _DC_SOLVED = SOLVED_STATUSES
# Watts. A loss is a voltage difference (solved to about 1e-8 of 800 V) times the
# 10 A conductor current.
const _DC_LOSS_ATOL = 1e-4

# `n` single-phase AC feeders f1..fn, each a 230 V source on a grounded neutral.
function _dc_net(n; cost=fill(1.0, n))
    net = Dict{String,Any}("bus" => Dict{String,Any}(),
        "voltage_source" => Dict{String,Any}(), "ibr" => Dict{String,Any}(),
        "dc_bus" => Dict{String,Any}(), "dc_branch" => Dict{String,Any}(),
        "dc_grounding" => Dict{String,Any}(), "dc_load" => Dict{String,Any}(),
        "dc_source" => Dict{String,Any}())
    for k in 1:n
        net["bus"]["f$k"] = Dict{String,Any}("terminal_names" => ["a", "n"],
            "perfectly_grounded_terminals" => ["n"])
        net["voltage_source"]["s$k"] = Dict{String,Any}("bus" => "f$k",
            "terminal_map" => ["a", "n"], "v_magnitude" => [230.0], "v_angle" => [0.0],
            "cost" => [cost[k]])
    end
    net
end

# A single-phase converter on feeder `k` with its DC port on `dc_bus`.
_dc_converter(k, dc_bus, port; kw...) = merge(
    Dict{String,Any}("bus" => "f$k", "terminal_map" => ["a", "n"],
        "topology" => "SINGLE_PHASE", "prime_mover" => "GENERIC", "s_max" => [20000.0],
        "q_min" => [0.0], "q_max" => [0.0], "dc_bus" => dc_bus, "dc_terminal_map" => port),
    Dict{String,Any}(string(key) => value for (key, value) in kw))

_dc_monopole(nom) = Dict{String,Any}("terminal_names" => ["p", "m"],
    "pole" => Dict{String,Any}("p" => "POSITIVE", "m" => "METALLIC_RETURN"),
    "v_dc_nom" => [nom, 0.0])
_dc_bipole(nom) = Dict{String,Any}("terminal_names" => ["p", "q", "m"],
    "pole" => Dict{String,Any}("p" => "POSITIVE", "q" => "NEGATIVE", "m" => "METALLIC_RETURN"),
    "v_dc_nom" => [nom, -nom, 0.0])
_dc_branch(from, to, terminals, r; kw...) = merge(
    Dict{String,Any}("dc_bus_from" => from, "dc_bus_to" => to,
        "terminal_map_from" => terminals, "terminal_map_to" => terminals, "r" => r),
    Dict{String,Any}(string(key) => value for (key, value) in kw))

_dc_u(r, bus, t) = r["dc_bus"][bus][t]["v_dc"]
_dc_i(r, branch, k) = r["dc_branch"][branch][string(k)]["i_dc"]
_dc_port(r, id) = r["ibr"][id]["dc_port"]
_dc_p_ac(r, id) = r["ibr"][id]["a"]["pg"]

_dc_has_law(net) = any(c -> get(c, "dc_control", "P") == "droop", values(net["ibr"]))
_dc_pf(net) = solve_pf(net; per_unit=false,
    solver_options=_dc_has_law(net) ? _DC_TOL_LAW : _DC_TOL)
_dc_opf(net) = solve_opf(net; per_unit=false,
    solver_options=_dc_has_law(net) ? _DC_TOL_LAW : _DC_TOL)

# The droop function as the page defines it: through (U^set, P^ref) with slope
# 1/k, flat inside the dead band, constant outside [U^lo, U^hi].
function _dc_droop(u, uset, k, pref, band, plo, phi)
    ulo = uset - band - k * (pref - plo)
    uhi = uset + band + k * (phi - pref)
    u <= ulo && return plo
    u <= uset - band && return pref + (u - (uset - band)) / k
    u <= uset + band && return pref
    u <= uhi && return pref + (u - (uset + band)) / k
    phi
end
# Its hinge form with the engine's default smooth hinge, eps = 2e-3 times the
# span of the breakpoints.
function _dc_droop_smooth(u, uset, k, pref, band, plo, phi)
    ulo = uset - band - k * (pref - plo)
    uhi = uset + band + k * (phi - pref)
    x = band > 0 ? [ulo, uset - band, uset + band, uhi] : [ulo, uset, uhi]
    y = band > 0 ? [plo, pref, pref, phi] : [plo, pref, phi]
    eps = 2e-3 * (x[end] - x[1])
    slopes = [0.0; [(y[j+1] - y[j]) / (x[j+1] - x[j]) for j in 1:length(x)-1]; 0.0]
    hinge(z) = max(z, 0.0) + eps * log1p(exp(-abs(z) / eps))
    y[1] + sum((slopes[j+1] - slopes[j]) * hinge(u - x[j]) for j in eachindex(x))
end

@testset "Staged DC spec: network and converter equations" begin
    @testset "monopole with metallic return: Ohm, ports, balance, coupling" begin
        net = _dc_net(2)
        net["dc_bus"]["A"] = _dc_monopole(800.0)
        net["dc_bus"]["B"] = _dc_monopole(800.0)
        net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
        net["dc_branch"]["ln"] = _dc_branch("A", "B", ["p", "m"], [0.4, 0.3])
        net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "B",
            "terminal_map" => ["p", "m"], "p" => 4000.0)
        net["dc_source"]["sc"] = Dict{String,Any}("dc_bus" => "B",
            "terminal_map" => ["p", "m"], "p" => 1500.0)
        net["ibr"]["c1"] = _dc_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=800.0)
        net["ibr"]["c2"] = _dc_converter(2, "B", ["p", "m"]; p_min=[1200.0], p_max=[1200.0])
        r = _dc_pf(net)
        @test r["termination_status"] in _DC_SOLVED

        # A perfectly grounded terminal is at zero; the master holds its port.
        @test _dc_u(r, "A", "m") == 0.0
        @test _dc_u(r, "A", "p") - _dc_u(r, "A", "m") ≈ 800.0
        # Ohm's law per conductor, current positive from `from` to `to`.
        i = [_dc_i(r, "ln", k) for k in 1:2]
        @test i[1] ≈ (_dc_u(r, "A", "p") - _dc_u(r, "B", "p")) / 0.4
        @test i[2] ≈ (_dc_u(r, "A", "m") - _dc_u(r, "B", "m")) / 0.3
        @test i[1] > 1.0 && _dc_u(r, "B", "m") > 0.1     # the return rises above earth
        # Port equations at B: one current per device, across its port voltage.
        UB = _dc_u(r, "B", "p") - _dc_u(r, "B", "m")
        I_load, I_source = 4000.0 / UB, 1500.0 / UB
        c2 = _dc_port(r, "c2")
        @test c2["v_dc"] ≈ UB
        @test c2["v_dc"] * c2["i_dc"] ≈ _dc_p_ac(r, "c2") ≈ 1200.0   # lossless coupling
        # Current balance at both terminals of B (injections minus draws).
        @test i[1] + I_source - I_load - c2["i_dc"] ≈ 0 atol=1e-8
        @test i[2] - I_source + I_load + c2["i_dc"] ≈ 0 atol=1e-8
        # Converter c1 feeds the DC side: it absorbs on the AC side, so its
        # port current (positive when drawn from the DC bus) is negative.
        c1 = _dc_port(r, "c1")
        @test c1["v_dc"] * c1["i_dc"] ≈ _dc_p_ac(r, "c1")
        @test -c1["i_dc"] - i[1] ≈ 0 atol=1e-8
        @test _dc_p_ac(r, "c1") < 0 && c1["i_dc"] < 0
        # One grounding point: no path closes through earth.
        @test i[1] + i[2] ≈ 0 atol=1e-8
        # Power balance of the DC network, and the reported loss.
        loss = 0.4 * i[1]^2 + 0.3 * i[2]^2
        @test -_dc_p_ac(r, "c1") + 1500.0 ≈ 4000.0 + 1200.0 + loss
        @test r["dc_branch"]["ln"]["loss"]["p_loss"] ≈ loss
    end

    @testset "bipole: signed voltages, three ports, resistive grounding" begin
        net = _dc_net(2)
        net["dc_bus"]["A"] = _dc_bipole(400.0)
        net["dc_bus"]["B"] = _dc_bipole(400.0)
        net["dc_grounding"]["gA"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
        net["dc_grounding"]["gB"] = Dict{String,Any}("dc_bus" => "B", "terminal" => "m",
            "r" => 5.0)
        net["dc_branch"]["ln"] = _dc_branch("A", "B", ["p", "q", "m"], [0.2, 0.2, 0.3])
        net["dc_load"]["lp"] = Dict{String,Any}("dc_bus" => "B",
            "terminal_map" => ["p", "m"], "p" => 3000.0)
        net["dc_load"]["lq"] = Dict{String,Any}("dc_bus" => "B",
            "terminal_map" => ["m", "q"], "p" => 1000.0)
        net["dc_load"]["ll"] = Dict{String,Any}("dc_bus" => "B",
            "terminal_map" => ["p", "q"], "p" => 2000.0)
        net["ibr"]["cp"] = _dc_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=400.0)
        net["ibr"]["cq"] = _dc_converter(2, "A", ["m", "q"]; dc_control="V", dc_v_set=400.0)
        r = _dc_pf(net)
        @test r["termination_status"] in _DC_SOLVED
        u(bus, t) = _dc_u(r, bus, t)
        @test u("A", "p") ≈ 400.0 && u("A", "q") ≈ -400.0 && u("A", "m") == 0.0
        @test u("B", "q") < 0 < u("B", "p")
        i = Dict(t => _dc_i(r, "ln", k) for (k, t) in enumerate(["p", "q", "m"]))
        for (t, res) in (("p", 0.2), ("q", 0.2), ("m", 0.3))
            @test i[t] ≈ (u("A", t) - u("B", t)) / res
        end
        # Each load draws at its first terminal and returns at its second.
        Ip = 3000.0 / (u("B", "p") - u("B", "m"))
        Iq = 1000.0 / (u("B", "m") - u("B", "q"))
        Il = 2000.0 / (u("B", "p") - u("B", "q"))
        @test Ip > 0 && Iq > 0 && Il > 0
        earth = u("B", "m") / 5.0              # leaves B.m through the resistance
        @test i["p"] - Ip - Il ≈ 0 atol=1e-8
        @test i["q"] + Iq + Il ≈ 0 atol=1e-8
        @test i["m"] + Ip - Iq - earth ≈ 0 atol=1e-8
        # The unbalance returns partly in the metallic conductor, partly in earth.
        @test abs(earth) > 0.01
        @test i["p"] + i["q"] + i["m"] ≈ earth atol=1e-8
        # Both converters feed the DC side; the lower one is drawn at m.
        cp, cq = _dc_port(r, "cp"), _dc_port(r, "cq")
        @test cp["v_dc"] ≈ 400.0 && cq["v_dc"] ≈ 400.0
        @test -cp["i_dc"] - i["p"] ≈ 0 atol=1e-8
        @test cq["i_dc"] - i["q"] ≈ 0 atol=1e-8
        for id in ("cp", "cq")
            @test _dc_port(r, id)["v_dc"] * _dc_port(r, id)["i_dc"] ≈ _dc_p_ac(r, id)
        end
        loss = 0.2 * i["p"]^2 + 0.2 * i["q"]^2 + 0.3 * i["m"]^2
        @test -_dc_p_ac(r, "cp") - _dc_p_ac(r, "cq") ≈ 6000.0 + loss + 5.0 * earth^2
    end

    @testset "monopole with earth return: one-terminal ports" begin
        net = _dc_net(1)
        single(nom) = Dict{String,Any}("terminal_names" => ["p"],
            "pole" => Dict{String,Any}("p" => "POSITIVE"), "v_dc_nom" => [nom])
        net["dc_bus"]["A"] = single(600.0)
        net["dc_bus"]["B"] = single(600.0)
        net["dc_branch"]["ln"] = _dc_branch("A", "B", ["p"], [1.0])
        net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "B", "terminal_map" => ["p"],
            "p" => 2000.0)
        net["ibr"]["c1"] = _dc_converter(1, "A", ["p"]; dc_control="V", dc_v_set=600.0)
        r = _dc_pf(net)
        @test r["termination_status"] in _DC_SOLVED
        @test _dc_u(r, "A", "p") ≈ 600.0
        i = _dc_i(r, "ln", 1)
        @test i ≈ (600.0 - _dc_u(r, "B", "p")) / 1.0
        @test i ≈ 2000.0 / _dc_u(r, "B", "p")           # the port voltage is to earth
        c1 = _dc_port(r, "c1")
        @test c1["v_dc"] ≈ 600.0 && -c1["i_dc"] ≈ i
        @test -_dc_p_ac(r, "c1") ≈ 2000.0 + i^2
    end

    @testset "DC-side control: voltage master, dispatch and droop" begin
        # Master cM holds the bus at `u`; cD follows the droop law.
        function solve(u; port=["p", "m"], master_port=["p", "m"], master_set=u, droop...)
            net = _dc_net(2)
            net["dc_bus"]["A"] = _dc_bipole(800.0)
            net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
            net["ibr"]["cM"] = _dc_converter(1, "A", master_port; dc_control="V",
                dc_v_set=master_set)
            net["ibr"]["cD"] = _dc_converter(2, "A", port; s_max=[8000.0],
                dc_control="droop", droop...)
            r = _dc_pf(net)
            @test r["termination_status"] in _DC_SOLVED
            r
        end
        k = 0.01
        for (band, pref) in ((0.0, 1000.0), (10.0, 1000.0), (10.0, -2000.0))
            for u in (700.0, 760.0, 795.0, 800.0, 806.0, 830.0, 880.0, 950.0)
                r = solve(u; dc_v_set=800.0, dc_droop=k, dc_p_ref=pref, dc_deadband=band)
                @test _dc_port(r, "cD")["v_dc"] ≈ u
                p = _dc_p_ac(r, "cD")
                @test p ≈ _dc_droop_smooth(u, 800.0, k, pref, band, -8000.0, 8000.0) atol=1e-3
                exact = _dc_droop(u, 800.0, k, pref, band, -8000.0, 8000.0)
                span = (2band + k * 16000.0)
                @test abs(p - exact) ≤ 2 * 2e-3 * span * log(2) / k + 1e-3
                # Lossless coupling, and the two converters balance.
                @test _dc_port(r, "cD")["v_dc"] * _dc_port(r, "cD")["i_dc"] ≈ p atol=1e-6
                @test p + _dc_p_ac(r, "cM") ≈ 0 atol=1e-6
            end
        end
        # Far outside the band the law saturates at the power limits.
        r = solve(990.0; dc_v_set=800.0, dc_droop=k, dc_p_ref=0.0)
        @test _dc_p_ac(r, "cD") ≈ 8000.0 atol=1e-2
        r = solve(610.0; dc_v_set=800.0, dc_droop=k, dc_p_ref=0.0)
        @test _dc_p_ac(r, "cD") ≈ -8000.0 atol=1e-2
        # The limits are the active-power bounds when the device declares them.
        r = solve(990.0; dc_v_set=800.0, dc_droop=k, dc_p_ref=0.0,
            p_min=[-3000.0], p_max=[5000.0])
        @test _dc_p_ac(r, "cD") ≈ 5000.0 atol=1e-2
        # A port on the negative pole, with a negative setpoint: the law reads
        # the port voltage in the direction of the setpoint, here its magnitude.
        r = solve(-830.0; port=["q", "m"], master_port=["q", "m"],
            dc_v_set=-800.0, dc_droop=k, dc_p_ref=1000.0)
        @test _dc_port(r, "cD")["v_dc"] ≈ -830.0
        @test _dc_p_ac(r, "cD") ≈ _dc_droop_smooth(830.0, 800.0, k, 1000.0, 0.0, -8000.0, 8000.0) atol=1e-3
        @test _dc_p_ac(r, "cD") > 3900

        # Dispatch (mode P): the DC side adds no law; the optimization chooses.
        net = _dc_net(2; cost=[1.0, 10.0])
        net["dc_bus"]["A"] = _dc_monopole(800.0)
        net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
        net["load"] = Dict{String,Any}("L" => Dict{String,Any}("bus" => "f2",
            "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
            "p_nom" => [5000.0], "q_nom" => [0.0]))
        net["ibr"]["c1"] = _dc_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=800.0)
        net["ibr"]["c2"] = _dc_converter(2, "A", ["p", "m"]; s_max=[3000.0])
        r = _dc_opf(net)
        @test r["termination_status"] in _DC_SOLVED
        @test _dc_p_ac(r, "c2") ≈ 3000.0 atol=1e-3     # as much cheap energy as it can carry
        @test _dc_p_ac(r, "c1") + _dc_p_ac(r, "c2") ≈ 0 atol=1e-6
    end

    @testset "limits" begin
        # A converter exports cheap energy from feeder 1 to a load on feeder 2
        # over a DC line; one limit at a time restricts the transfer.
        function solve(; branch=(;), busA=(;), busB=(;))
            net = _dc_net(2; cost=[1.0, 10.0])
            for (name, extra) in (("A", busA), ("B", busB))
                net["dc_bus"][name] = merge(_dc_monopole(800.0),
                    Dict{String,Any}(string(key) => value for (key, value) in pairs(extra)))
            end
            net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
            net["dc_branch"]["ln"] = _dc_branch("A", "B", ["p", "m"], [2.0, 2.0]; branch...)
            net["load"] = Dict{String,Any}("L" => Dict{String,Any}("bus" => "f2",
                "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
                "p_nom" => [9000.0], "q_nom" => [0.0]))
            net["ibr"]["c1"] = _dc_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=800.0)
            # Capped at the load, so it cannot sell into the dearer feeder.
            net["ibr"]["c2"] = _dc_converter(2, "B", ["p", "m"]; p_min=[0.0], p_max=[9000.0])
            r = _dc_opf(net)
            @test r["termination_status"] in _DC_SOLVED
            r
        end
        free = solve()
        @test _dc_p_ac(free, "c2") ≈ 9000.0 atol=1e-3
        @test _dc_i(free, "ln", 1) > 11.0
        # Conductor current limit, on the magnitude.
        r = solve(; branch=(; i_max=[6.0, 20.0]))
        @test _dc_i(r, "ln", 1) ≈ 6.0 atol=1e-6
        r = solve(; branch=(; i_max=[20.0, 4.0]))
        @test _dc_i(r, "ln", 2) ≈ -4.0 atol=1e-6
        # Branch power limit: first conductor, from-end voltage to earth.
        r = solve(; branch=(; p_max=4000.0))
        @test _dc_u(r, "A", "p") * _dc_i(r, "ln", 1) ≈ 4000.0 atol=1e-4
        # Signed terminal bounds.
        r = solve(; busB=(; v_dc_min=[790.0, -5.0], v_dc_max=[900.0, 5.0]))
        @test _dc_u(r, "B", "m") ≈ 5.0 atol=1e-6
        # Pole-to-return bound, on the difference.
        r = solve(; busB=(; vdc_ln_min=785.0, vdc_ln_max=900.0))
        @test _dc_u(r, "B", "p") - _dc_u(r, "B", "m") ≈ 785.0 atol=1e-6

        # Pole-to-pole bound on a bipole, and a dispatchable DC source.
        net = _dc_net(1)
        net["dc_bus"]["A"] = merge(_dc_bipole(400.0),
            Dict{String,Any}("vdc_ll_min" => 700.0, "vdc_ll_max" => 790.0))
        net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
        net["dc_source"]["pv"] = Dict{String,Any}("dc_bus" => "A",
            "terminal_map" => ["p", "q"], "p_min" => 0.0, "p_max" => 2500.0)
        net["load"] = Dict{String,Any}("L" => Dict{String,Any}("bus" => "f1",
            "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
            "p_nom" => [6000.0], "q_nom" => [0.0]))
        net["ibr"]["cp"] = _dc_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=400.0)
        net["ibr"]["c2"] = _dc_converter(1, "A", ["p", "q"])
        r = _dc_opf(net)
        @test r["termination_status"] in _DC_SOLVED
        @test 700.0 - 1e-6 ≤ _dc_u(r, "A", "p") - _dc_u(r, "A", "q") ≤ 790.0 + 1e-6
        # The free source runs at its upper bound; lossless, it all reaches AC.
        @test _dc_p_ac(r, "cp") + _dc_p_ac(r, "c2") ≈ 2500.0 atol=1e-3
    end

    @testset "a multi-coil converter couples its phases through the DC side" begin
        # A four-leg converter on a three-phase feeder with a load on one
        # phase, fed from a single-phase converter over a DC bus.
        net = _dc_net(1)
        net["bus"]["g"] = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
            "perfectly_grounded_terminals" => ["n"])
        net["voltage_source"]["sg"] = Dict{String,Any}("bus" => "g",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(230.0, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => fill(5.0, 3))
        net["dc_bus"]["A"] = _dc_monopole(800.0)
        net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
        net["ibr"]["c1"] = _dc_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=800.0)
        net["ibr"]["c3"] = Dict{String,Any}("bus" => "g", "terminal_map" => ["a", "b", "c", "n"],
            "topology" => "FOUR_LEG", "prime_mover" => "GENERIC", "s_max" => fill(6000.0, 3),
            "p_min" => [2000.0, -500.0, 1000.0], "p_max" => [2000.0, -500.0, 1000.0],
            "q_min" => zeros(3), "q_max" => zeros(3),
            "dc_bus" => "A", "dc_terminal_map" => ["p", "m"])
        r = _dc_pf(net)
        @test r["termination_status"] in _DC_SOLVED
        P = [r["ibr"]["c3"][t]["pg"] for t in ["a", "b", "c"]]
        @test P ≈ [2000.0, -500.0, 1000.0]
        port = _dc_port(r, "c3")
        @test port["v_dc"] * port["i_dc"] ≈ sum(P)        # only the sum is coupled
        @test _dc_p_ac(r, "c1") ≈ -sum(P)
    end

    @testset "droop converters share in proportion to 1/k" begin
        # Two droop converters on one bus supply a DC load; with equal
        # setpoints and zero reference power, each takes a share 1/k.
        net = _dc_net(2)
        net["dc_bus"]["A"] = _dc_monopole(800.0)
        net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
        net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "A",
            "terminal_map" => ["p", "m"], "p" => 6000.0)
        for (id, feeder, k) in (("c1", 1, 0.005), ("c2", 2, 0.010))
            net["ibr"][id] = _dc_converter(feeder, "A", ["p", "m"]; dc_control="droop",
                dc_v_set=800.0, dc_droop=k)
        end
        r = _dc_pf(net)
        @test r["termination_status"] in _DC_SOLVED
        u = _dc_u(r, "A", "p")
        @test u < 800.0                                    # the loaded bus sags
        p1, p2 = _dc_p_ac(r, "c1"), _dc_p_ac(r, "c2")
        @test p1 + p2 ≈ -6000.0
        @test p1 ≈ (u - 800.0) / 0.005 atol=1e-3
        @test p1 / p2 ≈ 2.0 atol=1e-6
    end

    @testset "an operating point without a regulating converter" begin
        # Every device at constant power: 1100 W injected, 1000 W drawn, through
        # a 1 ohm loop. The 100 W of loss fixes the current and the voltages.
        function fed(; branch=(;))
            net = _dc_net(1)
            net["dc_bus"]["A"] = _dc_monopole(110.0)
            net["dc_bus"]["B"] = _dc_monopole(100.0)
            net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
            net["dc_branch"]["ln"] = _dc_branch("A", "B", ["p", "m"], [0.5, 0.5]; branch...)
            net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "B",
                "terminal_map" => ["p", "m"], "p" => 1000.0)
            net["ibr"]["c1"] = _dc_converter(1, "A", ["p", "m"];
                p_min=[-1100.0], p_max=[-1100.0])
            net
        end
        # Without a held voltage the problem is poorly scaled in volts and
        # amperes; it is solved in per unit, at the default tolerances.
        pf(net) = solve_pf(net; solver_options=("print_level" => 0,))
        net = fed()
        r = pf(net)
        @test r["termination_status"] in _DC_SOLVED
        @test _dc_i(r, "ln", 1) ≈ 10.0 rtol=1e-6
        @test _dc_u(r, "A", "p") ≈ 110.0 rtol=1e-6
        @test _dc_u(r, "B", "p") - _dc_u(r, "B", "m") ≈ 100.0 rtol=1e-6

        @testset "the solution check assesses what a power flow omits" begin
            check(net, r) = (f = Finding[]; BMOPFTools.solution_check(net, r, f); f)
            codes(f) = [x.code for x in f]
            @test "E.SOL.DC_THERMAL_VIOLATION" ∉ codes(check(net, r))
            @test "E.SOL.DC_CONVERTER_BALANCE" ∉ codes(check(net, r))
            # Branch power: first conductor, 10 A at 110 V to earth = 1100 W.
            limited = fed(; branch=(; p_max=800.0))
            f = check(limited, pf(limited))
            hit = only(x for x in f if x.code == "E.SOL.DC_THERMAL_VIOLATION")
            @test hit.detail["field"] == "p_max"
            @test hit.detail["p"] ≈ 1100.0 rtol=1e-6
            roomy = fed(; branch=(; p_max=1101.0))
            @test "E.SOL.DC_THERMAL_VIOLATION" ∉ codes(check(roomy, pf(roomy)))
            # Lossless coupling: reversing the reported DC current and power
            # together keeps p_dc = v_dc * i_dc and breaks the balance by 2200 W.
            bad = deepcopy(r)
            bad["ibr"]["c1"]["dc_port"]["i_dc"] *= -1
            bad["ibr"]["c1"]["dc_port"]["p_dc"] *= -1
            hit = only(x for x in check(net, bad) if x.code == "E.SOL.DC_CONVERTER_BALANCE")
            @test hit.detail["residual"] ≈ 2200.0 rtol=1e-6
            @test BMOPFTools.solution_check(net, bad, Finding[])["verification_status"] == "failed"
        end
    end

    @testset "droop is oriented by its setpoint" begin
        # A port held at -830 V under a +800 V setpoint: the law reads -830,
        # below its lower breakpoint, not the magnitude 830.
        net = _dc_net(2)
        net["dc_bus"]["A"] = _dc_bipole(800.0)
        net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
        net["ibr"]["cM"] = _dc_converter(1, "A", ["q", "m"]; dc_control="V", dc_v_set=-830.0)
        net["ibr"]["cD"] = _dc_converter(2, "A", ["q", "m"]; s_max=[8000.0],
            dc_control="droop", dc_v_set=800.0, dc_droop=0.01)
        r = _dc_pf(net)
        @test r["termination_status"] in _DC_SOLVED
        @test _dc_port(r, "cD")["v_dc"] ≈ -830.0
        @test _dc_p_ac(r, "cD") ≈ _dc_droop(-830.0, 800.0, 0.01, 0.0, 0.0, -8000.0, 8000.0) atol=1e-2
        @test _dc_p_ac(r, "cD") ≈ -8000.0 atol=1e-2
    end

    @testset "a grounded terminal cannot declare bounds that exclude zero" begin
        function grounded(lo, hi)
            net = _dc_net(1)
            net["dc_bus"]["A"] = merge(_dc_monopole(800.0),
                Dict{String,Any}("v_dc_min" => [700.0, lo], "v_dc_max" => [900.0, hi]))
            net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
            net["ibr"]["c1"] = _dc_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=800.0)
            net
        end
        invalid(net) = (f = Finding[]; BMOPFTools.domain_rules_check(net, f);
            [x for x in f if x.code == "E.DOM.DC_VBOUND_INVALID"])
        for (lo, hi) in ((5.0, 10.0), (-10.0, -5.0))
            net = grounded(lo, hi)
            hit = only(invalid(net))
            @test hit.detail["grounded"] === true && hit.detail["terminal"] == "m"
            @test_throws ArgumentError _dc_opf(net)
        end
        # An interval that contains zero is redundant, not an error.
        for (lo, hi) in ((-5.0, 5.0), (0.0, 0.0), (0.0, 10.0))
            net = grounded(lo, hi)
            @test isempty(invalid(net))
            r = _dc_opf(net)
            @test r["termination_status"] in _DC_SOLVED
            @test _dc_u(r, "A", "m") == 0.0
        end
    end

    @testset "conductor and grounding resistance: every finite value, nothing else" begin
        # An 800 V master at A feeds a constant-power load at B through one
        # conductor, with earth return. The load voltage solves
        # U² − E·U + R·P = 0; the root near E is the operating point.
        E, P = 800.0, 8000.0
        closed(R) = (E + sqrt(E^2 - 4 * R * P)) / 2
        single() = Dict{String,Any}("terminal_names" => ["p"],
            "pole" => Dict{String,Any}("p" => "POSITIVE"), "v_dc_nom" => [E])
        function feeder(r)
            net = _dc_net(1)
            net["dc_bus"]["A"] = single(); net["dc_bus"]["B"] = single()
            net["dc_branch"]["ln"] = _dc_branch("A", "B", ["p"], r)
            net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "B",
                "terminal_map" => ["p"], "p" => P)
            net["ibr"]["c1"] = _dc_converter(1, "A", ["p"]; dc_control="V", dc_v_set=E)
            net
        end
        solve(net, per_unit) = solve_opf(net; per_unit, solver_options=_DC_TOL)
        codes(net, r) = Set(f.code for f in profile_solution(net, r).findings)
        for R in (0.5, 0.0, -0.5), per_unit in (false, true)
            net = feeder([R])
            r = solve(net, per_unit)
            @test r["termination_status"] in _DC_SOLVED
            U = closed(R)
            @test _dc_u(r, "B", "p") ≈ U
            @test _dc_i(r, "ln", 1) ≈ P / U
            # A negative resistance generates: its loss is negative.
            loss = R * (P / U)^2
            @test r["losses"]["p_loss_dc"] ≈ loss atol=_DC_LOSS_ATOL
            @test isdisjoint(codes(net, r), ("E.SOL.DC_OHM_RESIDUAL",
                "E.SOL.DC_LOSS_SHARE_MISMATCH", "E.SOL.POWER_BALANCE"))
        end

        # No value, no conductor model: refused in both unit modes.
        missing_r = feeder([0.5]); delete!(missing_r["dc_branch"]["ln"], "r")
        for net in (missing_r, feeder(Float64[]), feeder([0.5, 0.5]), feeder([NaN]),
                    feeder([Inf]), feeder(Any[nothing])), per_unit in (false, true)
            @test_throws ArgumentError solve(net, per_unit)
        end
        # Two conductors with one unresolved resistance are not a loop of ideal
        # conductors: the case is refused for the missing value.
        @test isempty(BMOPFTools._dc_ideal_loops(missing_r))

        # A negative conductor is not ideal, so two in parallel are no loop.
        parallel = feeder([-0.5])
        parallel["dc_branch"]["ln2"] = _dc_branch("A", "B", ["p"], [-0.5])
        @test isempty(BMOPFTools._dc_ideal_loops(parallel))
        @test _dc_u(solve(parallel, true), "B", "p") ≈ closed(-0.25)

        # A negative grounding resistance is Ohm's law too, not a perfect ground:
        # it adds U/R to the current balance at B, which gives
        # U²(1 + R/Rg) − E·U + R·P = 0.
        R, Rg = 0.5, -100.0
        a = 1 + R / Rg
        for per_unit in (false, true)
            net = feeder([R])
            net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "B",
                "terminal" => "p", "r" => Rg)
            @test _dc_u(solve(net, per_unit), "B", "p") ≈
                (E + sqrt(E^2 - 4 * a * R * P)) / (2a)
        end
    end

    @testset "staged pages carve out cleanly (staging.md)" begin
        # Same rule as the other staged groups: local content lives only in
        # staging.md, the final "Implementation in BMOPFTools" section of a
        # page, and admonitions titled "Staging note".
        dir = joinpath(@__DIR__, "..", "docs", "src", "spec", "dc")
        pages = filter(f -> endswith(f, ".md") && f != "staging.md", readdir(dir))
        @test sort(pages) == ["converter.md", "dc_network.md"]
        @test isfile(joinpath(dir, "staging.md"))
        local_marker = r"BMOPFTools|staging\.md|\b[EWI]\.[A-Z]+\.[A-Z_]+\b|\bengine\b|0\.2\.0|\.jl\b|\btest/|_add_[a-z_]+!|Task Force|\bbuilder\b|solve_pf|solve_opf"
        for page in pages
            lines = readlines(joinpath(dir, page))
            kept = String[]; in_impl = false; in_note = false
            for line in lines
                if startswith(line, "## ")
                    in_impl = line == "## Implementation in BMOPFTools"
                end
                if startswith(line, "!!! note \"Staging note\"")
                    in_note = true; continue
                elseif in_note && (startswith(line, "    ") || isempty(strip(line)))
                    continue
                else
                    in_note = false
                end
                in_impl || push!(kept, line)
            end
            @test count(==("## Implementation in BMOPFTools"), lines) == 1
            @test findlast(l -> startswith(l, "## "), lines) ==
                  findfirst(==("## Implementation in BMOPFTools"), lines)
            offending = filter(l -> occursin(local_marker, l), kept)
            @test isempty(offending)
            # Every figure the page shows exists.
            for m in eachmatch(r"\]\((assets/[^)]+\.svg)\)", join(lines, "\n"))
                @test isfile(joinpath(dir, m.captures[1]))
            end
        end
    end
end

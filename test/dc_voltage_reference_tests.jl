using Test, BMOPFTools, JuMP, Ipopt

# Issue #521: the DC reference, multipoint-grounding and voltage-master checks
# must agree with what the OPF builder stamps. The staged DC pages
# (docs/src/spec/dc/dc_network.md, section 6) state the rules: a connected DC
# network needs an earth connection (a grounding in either encoding, or a
# one-terminal port); two or more earth connections make earth carry current;
# voltage masters whose references depend on one another leave their power
# split open.
#
# Expected voltages come from the closed form for a constant-power load fed
# from a held voltage E through a loop resistance R (dc_network.md, section 6):
# U = (E + sqrt(E^2 - 4RP)) / 2 on the high-voltage branch.

const _DCR_SOLVED = SOLVED_STATUSES
const _DCR_OPTS = SOLVER_TIGHT
# Relative tolerance on a solved voltage against its closed form: the solve
# stops at SOLVER_TIGHT (1e-11 on the scaled residuals); 1e-9 relative leaves
# two orders of margin on these 800 V cases.
const _DCR_RTOL_V = 1e-9

_dcr_high_root(E, R, P) = (E + sqrt(E^2 - 4R * P)) / 2

function _dcr_findings(net)
    f = Finding[]
    integrity_check(net, f)
    domain_rules_check(net, f)
    f
end
_dcr_hits(f, code) = [x for x in f if x.code == code]
_dcr_has(f, code) = any(x -> x.code == code, f)

# One single-phase AC feeder on a grounded neutral with a 230 V source.
function _dcr_net(nfeeders=1)
    net = Dict{String,Any}("bus" => Dict{String,Any}(),
        "voltage_source" => Dict{String,Any}(), "ibr" => Dict{String,Any}(),
        "dc_bus" => Dict{String,Any}(), "dc_branch" => Dict{String,Any}(),
        "dc_grounding" => Dict{String,Any}(), "dc_load" => Dict{String,Any}())
    for k in 1:nfeeders
        net["bus"]["f$k"] = Dict{String,Any}("terminal_names" => ["a", "n"],
            "perfectly_grounded_terminals" => ["n"])
        net["voltage_source"]["s$k"] = Dict{String,Any}("bus" => "f$k",
            "terminal_map" => ["a", "n"], "v_magnitude" => [230.0], "v_angle" => [0.0],
            "cost" => [1.0])
    end
    net
end

_dcr_converter(k, dc_bus, port; kw...) = merge(
    Dict{String,Any}("bus" => "f$k", "terminal_map" => ["a", "n"],
        "topology" => "SINGLE_PHASE", "prime_mover" => "GENERIC", "s_max" => [20000.0],
        "q_min" => [0.0], "q_max" => [0.0], "dc_bus" => dc_bus, "dc_terminal_map" => port),
    Dict{String,Any}(string(key) => value for (key, value) in kw))

_dcr_monopole() = Dict{String,Any}("terminal_names" => ["p", "m"],
    "pole" => Dict{String,Any}("p" => "POSITIVE", "m" => "METALLIC_RETURN"),
    "v_dc_nom" => [800.0, 0.0])
_dcr_single() = Dict{String,Any}("terminal_names" => ["p"],
    "pole" => Dict{String,Any}("p" => "POSITIVE"), "v_dc_nom" => [800.0])
_dcr_bipole() = Dict{String,Any}("terminal_names" => ["p", "q", "m"],
    "pole" => Dict{String,Any}("p" => "POSITIVE", "q" => "NEGATIVE", "m" => "METALLIC_RETURN"),
    "v_dc_nom" => [400.0, -400.0, 0.0])

# A V converter on A holding 800 V, feeding a 8 kW load on B through a
# two-conductor branch of 0.5 ohm per conductor. `reference!` decides how the
# network is connected to earth.
function _dcr_fed(reference!)
    net = _dcr_net()
    net["dc_bus"]["A"] = _dcr_monopole()
    net["dc_bus"]["B"] = _dcr_monopole()
    net["dc_branch"]["ln"] = Dict{String,Any}("dc_bus_from" => "A", "dc_bus_to" => "B",
        "terminal_map_from" => ["p", "m"], "terminal_map_to" => ["p", "m"], "r" => [0.5, 0.5])
    net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "B", "terminal_map" => ["p", "m"],
        "p" => 8000.0)
    net["ibr"]["c1"] = _dcr_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=800.0)
    reference!(net)
    net
end

@testset "DC voltage reference, earth connections and voltage masters (#521)" begin
    @testset "E.INT.NO_DC_VOLTAGE_REFERENCE counts what the builder stamps" begin
        # The three references of the issue's reproduction table.
        by_bus_field = _dcr_fed(n -> n["dc_bus"]["A"]["perfectly_grounded_terminals"] = ["m"])
        by_object = _dcr_fed(n -> n["dc_grounding"]["g"] =
            Dict{String,Any}("dc_bus" => "A", "terminal" => "m"))
        by_resistance = _dcr_fed(n -> n["dc_grounding"]["g"] =
            Dict{String,Any}("dc_bus" => "B", "terminal" => "m", "r" => 2.0))
        for net in (by_bus_field, by_object, by_resistance)
            @test !_dcr_has(_dcr_findings(net), "E.INT.NO_DC_VOLTAGE_REFERENCE")
        end

        # Positive: grounded only through perfectly_grounded_terminals, and it
        # solves at the closed-form load voltage.
        r = solve_pf(by_bus_field; per_unit=false, solver_options=_DCR_OPTS)
        @test r["termination_status"] in _DCR_SOLVED
        @test r["dc_bus"]["A"]["m"]["v_dc"] == 0.0           # fixed by the grounding
        @test r["dc_bus"]["A"]["p"]["v_dc"] ≈ 800.0 rtol=_DCR_RTOL_V
        U = r["dc_bus"]["B"]["p"]["v_dc"] - r["dc_bus"]["B"]["m"]["v_dc"]
        @test U ≈ _dcr_high_root(800.0, 1.0, 8000.0) rtol=_DCR_RTOL_V

        # Negative: the same network with no earth connection at all.
        floating = _dcr_fed(n -> nothing)
        h = only(_dcr_hits(_dcr_findings(floating), "E.INT.NO_DC_VOLTAGE_REFERENCE"))
        @test h.severity == ERROR
        @test h.detail["dc_buses"] == ["A", "B"]

        # Boundary: a reference anywhere in a connected network references all
        # of it; a separate network without one is reported on its own.
        two = _dcr_fed(n -> n["dc_bus"]["B"]["perfectly_grounded_terminals"] = ["m"])
        two["dc_bus"]["C"] = _dcr_monopole()
        h = only(_dcr_hits(_dcr_findings(two), "E.INT.NO_DC_VOLTAGE_REFERENCE"))
        @test h.detail["dc_buses"] == ["C"]
    end

    @testset "a one-terminal earth-return port references its network" begin
        # The issue's second row: one terminal, a V converter on port ["p"].
        net = _dcr_net()
        net["dc_bus"]["A"] = _dcr_single()
        net["ibr"]["c1"] = _dcr_converter(1, "A", ["p"]; dc_control="V", dc_v_set=800.0)
        @test !_dcr_has(_dcr_findings(net), "E.INT.NO_DC_VOLTAGE_REFERENCE")

        # With a branch and a one-terminal load it solves; the load voltage is
        # to earth.
        net["dc_bus"]["B"] = _dcr_single()
        net["dc_branch"]["ln"] = Dict{String,Any}("dc_bus_from" => "A", "dc_bus_to" => "B",
            "terminal_map_from" => ["p"], "terminal_map_to" => ["p"], "r" => [1.0])
        net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "B", "terminal_map" => ["p"],
            "p" => 8000.0)
        f = _dcr_findings(net)
        @test !_dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
        r = solve_pf(net; per_unit=false, solver_options=_DCR_OPTS)
        @test r["termination_status"] in _DCR_SOLVED
        @test r["dc_bus"]["B"]["p"]["v_dc"] ≈ _dcr_high_root(800.0, 1.0, 8000.0) rtol=_DCR_RTOL_V

        # A one-terminal port of a load alone is an earth connection too: the
        # converter now holds a pole-to-return difference, not a voltage to
        # earth, and the load's earth return is what references the network.
        net["dc_bus"]["A"] = _dcr_monopole()
        net["ibr"]["c1"]["dc_terminal_map"] = ["p", "m"]
        net["dc_branch"]["ln"]["terminal_map_from"] = ["p"]
        @test !_dcr_has(_dcr_findings(net), "E.INT.NO_DC_VOLTAGE_REFERENCE")
        # Removing the load's earth return leaves a floating network.
        delete!(net["dc_load"], "ld")
        @test _dcr_has(_dcr_findings(net), "E.INT.NO_DC_VOLTAGE_REFERENCE")
    end

    @testset "I.DOM.DC_MULTIPOINT_GROUNDING on a valid two-grounding bipole" begin
        # The bipole of dc_spec_equations_tests.jl: a perfect grounding at A, a
        # 5 ohm grounding at B.
        net = _dcr_net(2)
        net["dc_bus"]["A"] = _dcr_bipole()
        net["dc_bus"]["B"] = _dcr_bipole()
        net["dc_grounding"]["gA"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
        net["dc_grounding"]["gB"] = Dict{String,Any}("dc_bus" => "B", "terminal" => "m",
            "r" => 5.0)
        net["dc_branch"]["ln"] = Dict{String,Any}("dc_bus_from" => "A", "dc_bus_to" => "B",
            "terminal_map_from" => ["p", "q", "m"], "terminal_map_to" => ["p", "q", "m"],
            "r" => [0.2, 0.2, 0.3])
        net["dc_load"]["lp"] = Dict{String,Any}("dc_bus" => "B",
            "terminal_map" => ["p", "m"], "p" => 3000.0)
        net["ibr"]["cp"] = _dcr_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=400.0)
        net["ibr"]["cq"] = _dcr_converter(2, "A", ["m", "q"]; dc_control="V", dc_v_set=400.0)
        f = _dcr_findings(net)
        @test !_dcr_has(f, "W.DOM.DC_MULTIPOINT_GROUNDING")
        @test !_dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
        h = only(_dcr_hits(f, "I.DOM.DC_MULTIPOINT_GROUNDING"))
        @test h.severity == INFO
        @test h.detail["n_earth_terminals"] == 2
        @test Set(c["owner"] for c in h.detail["earth_connections"]) == Set(["A.m", "gB"])
        r = solve_pf(net; per_unit=false, solver_options=_DCR_OPTS)
        @test r["termination_status"] in _DCR_SOLVED

        # Boundary: one grounding, no earth current, no finding.
        delete!(net["dc_grounding"], "gB")
        @test !_dcr_has(_dcr_findings(net), "I.DOM.DC_MULTIPOINT_GROUNDING")
    end

    @testset "I.INT.DC_DEPENDENT_VOLTAGE_MASTER" begin
        function masters(ports...; second=(;))
            net = _dcr_net(2)
            net["dc_bus"]["A"] = _dcr_bipole()
            net["dc_bus"]["A"]["perfectly_grounded_terminals"] = ["m"]
            net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "A",
                "terminal_map" => ["p", "q"], "p" => 4000.0)
            net["ibr"]["c1"] = _dcr_converter(1, "A", ports[1]; dc_control="V", dc_v_set=400.0)
            net["ibr"]["c2"] = _dcr_converter(2, "A", ports[2]; dc_control="V", dc_v_set=400.0,
                second...)
            net
        end
        code = "I.INT.DC_DEPENDENT_VOLTAGE_MASTER"

        # Positive: two masters on one port with one setpoint.
        shared = masters(["p", "m"], ["p", "m"])
        h = only(_dcr_hits(_dcr_findings(shared), code))
        @test h.severity == INFO
        @test h.component_id == "c2"                 # closes the loop in sorted order
        @test h.detail["dc_bus_from"] == "A" && h.detail["terminal_from"] == "p"
        @test !_dcr_has(_dcr_findings(shared), "E.INT.DC_REFERENCE_CONFLICT")
        # The OPF accepts it and lets the objective choose; the power flow asks
        # for a fixed power.
        # The split is a free direction of the problem, so it is solved at
        # the default tolerances: the tight ones stop at ALMOST_LOCALLY_SOLVED.
        r = solve_opf(shared; per_unit=false, solver_options=("print_level" => 0,))
        @test r["termination_status"] in _DCR_SOLVED
        @test_throws ArgumentError solve_pf(shared; per_unit=false, solver_options=_DCR_OPTS)

        # Positive through earth: a one-terminal master on p beside a master
        # across p and the perfectly grounded return.
        @test _dcr_has(_dcr_findings(masters(["p"], ["p", "m"])), code)

        # Negative: the two poles of a bipole are independent references.
        independent = masters(["p", "m"], ["m", "q"])
        @test !_dcr_has(_dcr_findings(independent), code)

        # Boundary: a fixed active power on one master determines the split.
        fixed = masters(["p", "m"], ["p", "m"]; second=(p_min=[-1000.0], p_max=[-1000.0]))
        @test !_dcr_has(_dcr_findings(fixed), code)
        r = solve_pf(fixed; per_unit=false, solver_options=_DCR_OPTS)
        @test r["termination_status"] in _DCR_SOLVED

        # Contradictory masters are a conflict, not a dependent pair.
        conflict = masters(["p", "m"], ["p", "m"]; second=(dc_v_set=390.0,))
        f = _dcr_findings(conflict)
        @test _dcr_has(f, "E.INT.DC_REFERENCE_CONFLICT")
        @test !_dcr_has(f, code)
    end
end

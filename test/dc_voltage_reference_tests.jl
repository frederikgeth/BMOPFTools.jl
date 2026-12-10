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
        two["dc_load"]["lc"] = Dict{String,Any}("dc_bus" => "C", "terminal_map" => ["p", "m"],
            "p" => 100.0)
        h = only(_dcr_hits(_dcr_findings(two), "E.INT.NO_DC_VOLTAGE_REFERENCE"))
        @test h.detail["dc_buses"] == ["C"]
        @test h.detail["terminals"] == ["C.m", "C.p"]
        # A declared terminal that nothing touches is not a network.
        two["dc_bus"]["D"] = _dcr_monopole()
        @test length(_dcr_hits(_dcr_findings(two), "E.INT.NO_DC_VOLTAGE_REFERENCE")) == 1
    end

    @testset "the reference is assessed per group of tied terminals" begin
        # Negative: a third conductor joined end to end and to nothing else.
        # The grounded return does not reference it: its two terminals are
        # tied only to each other, so their common voltage is free.
        net = _dcr_fed(n -> n["dc_bus"]["A"]["perfectly_grounded_terminals"] = ["m"])
        for b in ("A", "B")
            net["dc_bus"][b]["terminal_names"] = ["p", "m", "x"]
            net["dc_bus"][b]["v_dc_nom"] = [800.0, 0.0, -400.0]
        end
        net["dc_branch"]["ln"]["terminal_map_from"] = ["p", "m", "x"]
        net["dc_branch"]["ln"]["terminal_map_to"] = ["p", "m", "x"]
        net["dc_branch"]["ln"]["r"] = [0.5, 0.5, 0.5]
        h = only(_dcr_hits(_dcr_findings(net), "E.INT.NO_DC_VOLTAGE_REFERENCE"))
        @test h.detail["terminals"] == ["A.x", "B.x"]
        @test h.detail["dc_buses"] == ["A", "B"]

        # Positive: no earth connection, but the return pinned at 0 V by equal
        # bounds. The builder fixes that terminal, so the case is referenced
        # and solves at the closed-form load voltage.
        pinned = _dcr_fed(n -> begin
            n["dc_bus"]["A"]["v_dc_min"] = [0.0, 0.0]
            n["dc_bus"]["A"]["v_dc_max"] = [1000.0, 0.0]
        end)
        f = _dcr_findings(pinned)
        @test !_dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
        @test !_dcr_has(f, "I.DOM.DC_MULTIPOINT_GROUNDING")   # a pin is not an earth path
        r = solve_pf(pinned; per_unit=false, solver_options=_DCR_OPTS)
        @test r["termination_status"] in _DCR_SOLVED
        U = r["dc_bus"]["B"]["p"]["v_dc"] - r["dc_bus"]["B"]["m"]["v_dc"]
        @test U ≈ _dcr_high_root(800.0, 1.0, 8000.0) rtol=_DCR_RTOL_V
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

        # A droop converter on a one-terminal port may reference the network,
        # depending on its slope at the operating point: indeterminate.
        net["ibr"]["c1"]["dc_control"] = "droop"
        net["ibr"]["c1"]["dc_droop"] = 0.01
        f = _dcr_findings(net)
        @test !_dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
        @test _dcr_has(f, "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE")
    end

    @testset "a constant-power earth-return port is not a voltage anchor" begin
        floating = "E.INT.NO_DC_VOLTAGE_REFERENCE"
        maybe = "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE"
        # An otherwise floating two-wire feeder (V converter across p-m) with
        # a 0 W one-terminal load on B.p: U*I = 0 with I = 0 leaves the
        # common-mode voltage free, so the group floats.
        zero = _dcr_fed(n -> n["dc_load"]["le"] = Dict{String,Any}("dc_bus" => "B",
            "terminal_map" => ["p"], "p" => 0.0))
        f = _dcr_findings(zero)
        h = only(_dcr_hits(f, floating))
        @test h.detail["terminals"] == ["A.m", "A.p", "B.m", "B.p"]
        @test !_dcr_has(f, maybe)
        # At nonzero power the load could fix the voltage while it carries
        # current, which depends on the operating point: indeterminate.
        zero["dc_load"]["le"]["p"] = 500.0
        f = _dcr_findings(zero)
        @test !_dcr_has(f, floating)
        h = only(_dcr_hits(f, maybe))
        @test h.severity == WARNING
        @test h.detail["depends_on"] == ["dc_load 'le'"]
        # A P-mode converter on a one-terminal port, power not fixed at zero.
        pmode = _dcr_fed(n -> nothing)
        pmode["ibr"]["c1"]["dc_terminal_map"] = ["p"]
        pmode["ibr"]["c1"]["dc_control"] = "P"
        @test _dcr_has(_dcr_findings(pmode), maybe)
        pmode["ibr"]["c1"]["p_min"] = [0.0]; pmode["ibr"]["c1"]["p_max"] = [0.0]
        @test _dcr_has(_dcr_findings(pmode), floating)
    end

    @testset "a two-terminal power device does not tie a floating conductor" begin
        floating = "E.INT.NO_DC_VOLTAGE_REFERENCE"
        maybe = "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE"
        # The grounded feeder with a third conductor x, tied to the rest only
        # by a 0 W load between B.p and B.x: it carries no current, so x floats.
        net = _dcr_fed(n -> n["dc_bus"]["A"]["perfectly_grounded_terminals"] = ["m"])
        for b in ("A", "B")
            net["dc_bus"][b]["terminal_names"] = ["p", "m", "x"]
            net["dc_bus"][b]["v_dc_nom"] = [800.0, 0.0, -400.0]
        end
        net["dc_branch"]["ln"]["terminal_map_from"] = ["p", "m", "x"]
        net["dc_branch"]["ln"]["terminal_map_to"] = ["p", "m", "x"]
        net["dc_branch"]["ln"]["r"] = [0.5, 0.5, 0.5]
        net["dc_load"]["lx"] = Dict{String,Any}("dc_bus" => "B", "terminal_map" => ["p", "x"],
            "p" => 0.0)
        h = only(_dcr_hits(_dcr_findings(net), floating))
        @test h.detail["terminals"] == ["A.x", "B.x"]
        # At nonzero power the load relates x to a referenced pole only through
        # its current: indeterminate.
        net["dc_load"]["lx"]["p"] = 500.0
        f = _dcr_findings(net)
        @test !_dcr_has(f, floating)
        h = only(_dcr_hits(f, maybe))
        @test h.detail["terminals"] == ["A.x", "B.x"]
        @test h.detail["depends_on"] == ["dc_load 'lx'"]
    end

    @testset "a droop converter is never an unconditional anchor" begin
        maybe = "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE"
        # The law is flat at its power limits: with p_min = 0 it has a plateau
        # at 0 W below the voltage where the slope reaches it, on which the
        # voltage is free. No dead band, positive slope, still conditional.
        net = _dcr_net()
        net["dc_bus"]["A"] = _dcr_single()
        net["ibr"]["c1"] = _dcr_converter(1, "A", ["p"]; dc_control="droop",
            dc_v_set=800.0, dc_droop=0.01, p_min=[0.0], p_max=[8000.0])
        f = _dcr_findings(net)
        @test !_dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
        h = only(_dcr_hits(f, maybe))
        @test h.detail["depends_on"] == ["ibr 'c1'"]
        # With a dead band the law is also flat around its reference.
        net["ibr"]["c1"]["dc_deadband"] = 10.0
        @test only(_dcr_hits(_dcr_findings(net), maybe)).detail["depends_on"] == ["ibr 'c1'"]
    end

    @testset "zero-power ports: a forced current makes them conditional" begin
        # A V converter holds 120 V across A.p-A.m; a 2 ohm pole conductor
        # feeds a 1 kW load across B.p-B.m; the returns A.m and B.m are not
        # joined by a conductor but each has a 0 W earth-return load. KCL
        # forces the return current through both, so U*I = 0 holds them at
        # 0 V: I = 10 A, U_B = 120 - 2*10 = 100 V, and 100 V * 10 A = 1 kW.
        net = _dcr_net()
        net["dc_bus"]["A"] = merge(_dcr_monopole(), Dict{String,Any}("v_dc_nom" => [120.0, 0.0]))
        net["dc_bus"]["B"] = merge(_dcr_monopole(), Dict{String,Any}("v_dc_nom" => [100.0, 0.0]))
        net["dc_branch"]["ln"] = Dict{String,Any}("dc_bus_from" => "A", "dc_bus_to" => "B",
            "terminal_map_from" => ["p"], "terminal_map_to" => ["p"], "r" => [2.0])
        net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "B", "terminal_map" => ["p", "m"],
            "p" => 1000.0)
        for b in ("A", "B")
            net["dc_load"]["z$b"] = Dict{String,Any}("dc_bus" => b, "terminal_map" => ["m"],
                "p" => 0.0)
        end
        net["ibr"]["c1"] = _dcr_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=120.0)
        f = _dcr_findings(net)
        @test !_dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
        h = only(_dcr_hits(f, "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE"))
        @test h.detail["depends_on"] == ["dc_load 'ld'", "dc_load 'zA'", "dc_load 'zB'"]
        r = solve_pf(net; solver_options=("print_level" => 0,))
        @test r["termination_status"] in _DCR_SOLVED
        # Ipopt's default tol (1e-8 on scaled residuals) bounds the agreement.
        rtol_default = 1e-6
        @test r["dc_branch"]["ln"]["1"]["i_dc"] ≈ 10.0 rtol=rtol_default
        @test r["dc_bus"]["A"]["p"]["v_dc"] ≈ 120.0 rtol=rtol_default
        @test r["dc_bus"]["B"]["p"]["v_dc"] - r["dc_bus"]["B"]["m"]["v_dc"] ≈ 100.0 rtol=rtol_default
        # Boundary: with one return port only, nothing else joins earth, so
        # KCL forces its current to zero and it relates nothing: floating.
        delete!(net["dc_load"], "zB")
        @test BMOPFTools._dc_current_forced_zero(net, "dc_load 'zA'")
        @test _dcr_has(_dcr_findings(net), "E.INT.NO_DC_VOLTAGE_REFERENCE")
    end

    @testset "power exchanged through earth: indeterminate, not floating" begin
        # A 1200 W source and a 1000 W load on one-terminal ports, joined by a
        # 2 ohm conductor and returning through earth. The 200 W loss fixes
        # I = sqrt(200 W / 2 ohm) = 10 A, hence 1200 W / 10 A = 120 V at the
        # source and 1000 W / 10 A = 100 V at the load (positive branch).
        net = _dcr_net()
        net["dc_bus"]["A"] = merge(_dcr_single(), Dict{String,Any}("v_dc_nom" => [120.0]))
        net["dc_bus"]["B"] = merge(_dcr_single(), Dict{String,Any}("v_dc_nom" => [100.0]))
        net["dc_branch"]["ln"] = Dict{String,Any}("dc_bus_from" => "A", "dc_bus_to" => "B",
            "terminal_map_from" => ["p"], "terminal_map_to" => ["p"], "r" => [2.0])
        net["dc_source"] = Dict{String,Any}("s" => Dict{String,Any}("dc_bus" => "A",
            "terminal_map" => ["p"], "p" => 1200.0))
        net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "B", "terminal_map" => ["p"],
            "p" => 1000.0)
        f = _dcr_findings(net)
        @test !_dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
        h = only(_dcr_hits(f, "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE"))
        @test h.detail["depends_on"] == ["dc_load 'ld'", "dc_source 's'"]
        r = solve_pf(net; solver_options=("print_level" => 0,))
        @test r["termination_status"] in _DCR_SOLVED
        # Ipopt's default tol (1e-8 on scaled residuals) bounds the agreement.
        rtol_default = 1e-6
        @test r["dc_branch"]["ln"]["1"]["i_dc"] ≈ 10.0 rtol=rtol_default
        @test r["dc_bus"]["A"]["p"]["v_dc"] ≈ 120.0 rtol=rtol_default
        @test r["dc_bus"]["B"]["p"]["v_dc"] ≈ 100.0 rtol=rtol_default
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
            # The load sits across the masters' port, so their currents feed it.
            net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "A",
                "terminal_map" => ["p", "m"], "p" => 4000.0)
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
        @test h.detail["configuration"] == "parallel"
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

        # A ring through different nodes: p-m and m-q masters plus a p-q
        # master that agrees with them (400 + 400 = 800 V).
        ring = masters(["p", "m"], ["m", "q"])
        merge!(ring["bus"], _dcr_net(3)["bus"]); merge!(ring["voltage_source"], _dcr_net(3)["voltage_source"])
        ring["ibr"]["c3"] = _dcr_converter(3, "A", ["p", "q"]; dc_control="V", dc_v_set=800.0)
        h = only(_dcr_hits(_dcr_findings(ring), code))
        @test h.component_id == "c3"
        @test h.detail["configuration"] == "ring"

        # Negative: the two poles of a bipole are independent references.
        independent = masters(["p", "m"], ["m", "q"])
        @test !_dcr_has(_dcr_findings(independent), code)

        # Boundary: a fixed active power on one master determines the split.
        fixed = masters(["p", "m"], ["p", "m"]; second=(p_min=[-1000.0], p_max=[-1000.0]))
        @test !_dcr_has(_dcr_findings(fixed), code)
        r = solve_pf(fixed; per_unit=false, solver_options=_DCR_OPTS)
        @test r["termination_status"] in _DCR_SOLVED
        # The port holds 400 V; the lossless masters supply the 4 kW load, c2
        # its fixed 1 kW (AC power negative: drawn from the AC side) and c1
        # the remaining 3 kW.
        @test r["dc_bus"]["A"]["p"]["v_dc"] - r["dc_bus"]["A"]["m"]["v_dc"] ≈ 400.0 rtol=_DCR_RTOL_V
        @test r["ibr"]["c2"]["a"]["pg"] ≈ -1000.0 rtol=_DCR_RTOL_V
        @test r["ibr"]["c1"]["a"]["pg"] ≈ -3000.0 rtol=_DCR_RTOL_V

        # Contradictory masters are a conflict, not a dependent pair.
        conflict = masters(["p", "m"], ["p", "m"]; second=(dc_v_set=390.0,))
        f = _dcr_findings(conflict)
        @test _dcr_has(f, "E.INT.DC_REFERENCE_CONFLICT")
        @test !_dcr_has(f, code)
    end

    @testset "W.INT.DC_NO_VOLTAGE_REGULATION replaces an error" begin
        # The issue comment's reproduction (the case of "an operating point
        # without a regulating converter" in dc_spec_equations_tests.jl): every
        # device at constant power, 1100 W injected and 1000 W drawn through a
        # 1 ohm loop. The 100 W loss fixes I = sqrt(100 W / 1 ohm) = 10 A, and
        # with it 1100 W / 10 A = 110 V and 1000 W / 10 A = 100 V.
        net = _dcr_net()
        # Nominal voltages near the solution, as in the spec test: they set the
        # start point and the per-unit base of an otherwise unanchored problem.
        net["dc_bus"]["A"] = merge(_dcr_monopole(), Dict{String,Any}("v_dc_nom" => [110.0, 0.0]))
        net["dc_bus"]["B"] = merge(_dcr_monopole(), Dict{String,Any}("v_dc_nom" => [100.0, 0.0]))
        net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "A", "terminal" => "m")
        net["dc_branch"]["ln"] = Dict{String,Any}("dc_bus_from" => "A", "dc_bus_to" => "B",
            "terminal_map_from" => ["p", "m"], "terminal_map_to" => ["p", "m"], "r" => [0.5, 0.5])
        net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "B", "terminal_map" => ["p", "m"],
            "p" => 1000.0)
        net["ibr"]["c1"] = _dcr_converter(1, "A", ["p", "m"]; p_min=[-1100.0], p_max=[-1100.0])
        f = _dcr_findings(net)
        h = only(_dcr_hits(f, "W.INT.DC_NO_VOLTAGE_REGULATION"))
        @test h.severity == WARNING
        @test h.detail["dc_buses"] == ["A", "B"]
        @test !_dcr_has(f, "E.INT.DC_NO_VOLTAGE_CONTROL")
        @test !any(x -> x.severity == ERROR, f)
        # It solves (in per unit at the default tolerances: without a held
        # voltage the problem is poorly scaled in volts and amperes).
        r = solve_pf(net; solver_options=("print_level" => 0,))
        @test r["termination_status"] in _DCR_SOLVED
        # Ipopt's default tol (1e-8 on scaled residuals) bounds the agreement.
        rtol_default = 1e-6
        @test r["dc_branch"]["ln"]["1"]["i_dc"] ≈ 10.0 rtol=rtol_default
        @test r["dc_bus"]["A"]["p"]["v_dc"] ≈ 110.0 rtol=rtol_default
        @test r["dc_bus"]["B"]["p"]["v_dc"] - r["dc_bus"]["B"]["m"]["v_dc"] ≈ 100.0 rtol=rtol_default

        # Boundary: a voltage master or a droop converter silences it. (The
        # droop converter silences it even when it would sit in its dead
        # band: a documented limitation, the check reads modes only.)
        for mode in ("V", "droop")
            regulated = deepcopy(net)
            regulated["ibr"]["c2"] = _dcr_converter(1, "A", ["p", "m"]; dc_control=mode,
                dc_v_set=110.0, dc_droop=0.01, dc_deadband=50.0)
            @test !_dcr_has(_dcr_findings(regulated), "W.INT.DC_NO_VOLTAGE_REGULATION")
        end
    end

    @testset "finite voltage bounds: indeterminate, not floating" begin
        # A floating two-wire feeder whose bounds force the reference: the
        # converter holds V_p - V_m = 800 V, and 790 <= V_p <= 800 with
        # 0 <= V_m <= 10 leave only V_p = 800, V_m = 0.
        net = _dcr_fed(n -> begin
            n["dc_bus"]["A"]["v_dc_min"] = [790.0, 0.0]
            n["dc_bus"]["A"]["v_dc_max"] = [800.0, 10.0]
        end)
        f = _dcr_findings(net)
        @test !_dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
        h = only(_dcr_hits(f, "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE"))
        @test h.detail["depends_on"] == ["dc_bus 'A' voltage bounds"]
        r = solve_opf(net; per_unit=false, solver_options=("print_level" => 0,))
        @test r["termination_status"] in _DCR_SOLVED
        # Ipopt's default tol (1e-8 on scaled residuals) bounds the agreement.
        atol_v = 1e-3
        @test r["dc_bus"]["A"]["p"]["v_dc"] ≈ 800.0 atol=atol_v
        @test r["dc_bus"]["A"]["m"]["v_dc"] ≈ 0.0 atol=atol_v
    end

    @testset "zero-power ports: one bridge pass scales linearly" begin
        # A 1000-bus two-wire feeder, grounded at its head, with a 0 W
        # one-terminal load on every bus. The previous check rebuilt the
        # current graph once per zero-power port; one bridge pass is linear.
        n = 1000
        net = _dcr_net()
        net["dc_grounding"]["g"] = Dict{String,Any}("dc_bus" => "b1", "terminal" => "m")
        for k in 1:n
            net["dc_bus"]["b$k"] = _dcr_monopole()
            net["dc_load"]["z$k"] = Dict{String,Any}("dc_bus" => "b$k",
                "terminal_map" => ["p"], "p" => 0.0)
            k > 1 && (net["dc_branch"]["l$k"] = Dict{String,Any}("dc_bus_from" => "b$(k-1)",
                "dc_bus_to" => "b$k", "terminal_map_from" => ["p", "m"],
                "terminal_map_to" => ["p", "m"], "r" => [0.1, 0.1]))
        end
        net["ibr"]["c1"] = _dcr_converter(1, "b1", ["p", "m"]; dc_control="V", dc_v_set=800.0)
        BMOPFTools._dc_reference_groups(net)                    # compile
        t = @elapsed groups = BMOPFTools._dc_reference_groups(net)
        @test all(g -> g.status == :anchored, groups)
        # Measured 14 ms at 1000 buses and 67 ms at 4000 on an Apple M-series
        # laptop (December 2026); the per-port rebuild took 6 s at 1000. One second
        # leaves a wide margin for slower CI machines while catching a return
        # to quadratic cost.
        @test t < 1.0
        # Bridges, checked against the definition on small graphs: a path's
        # edges are bridges, a parallel pair is not, a self-loop is not.
        @test BMOPFTools._dc_bridges(3, [(1, 2), (2, 3)]) == [true, true]
        @test BMOPFTools._dc_bridges(2, [(1, 2), (1, 2)]) == [false, false]
        @test BMOPFTools._dc_bridges(2, [(1, 1), (1, 2)]) == [false, true]
        @test BMOPFTools._dc_bridges(3, [(1, 2), (2, 3), (3, 1)]) == [false, false, false]
    end

    @testset "a branch power limit is a conditional reference (#522)" begin
        # No earth connection. A V converter holds 120 V across A.p-A.m; ideal
        # conductors carry it to a 1200 W load at C, so 1200 W / 120 V = 10 A
        # flows out on p and back on m. ln1 lists p first, ln2 lists m first:
        # their p_max bounds |V_A.p * 10 A| <= 660 W and |V_B.m * 10 A| <= 660
        # W, with V_B.m = V_A.m, hold V_A.p in [54, 66] V and V_A.m in
        # [-66, -54] V. The window must have an interior: at 600 W it shrinks
        # to the single point (60, -60), where no Lagrange multipliers exist.
        # Ipopt then has no optimum to converge to, and whether it stops at
        # LOCALLY_SOLVED depends on the starting point.
        net = _dcr_net()
        for b in ("A", "B", "C")
            net["dc_bus"][b] = merge(_dcr_monopole(), Dict{String,Any}("v_dc_nom" => [60.0, -60.0]))
        end
        net["dc_branch"]["ln1"] = Dict{String,Any}("dc_bus_from" => "A", "dc_bus_to" => "B",
            "terminal_map_from" => ["p", "m"], "terminal_map_to" => ["p", "m"],
            "r" => [0.0, 0.0], "p_max" => 660.0)
        net["dc_branch"]["ln2"] = Dict{String,Any}("dc_bus_from" => "B", "dc_bus_to" => "C",
            "terminal_map_from" => ["m", "p"], "terminal_map_to" => ["m", "p"],
            "r" => [0.0, 0.0], "p_max" => 660.0)
        net["dc_load"]["ld"] = Dict{String,Any}("dc_bus" => "C", "terminal_map" => ["p", "m"],
            "p" => 1200.0)
        net["ibr"]["c1"] = _dcr_converter(1, "A", ["p", "m"]; dc_control="V", dc_v_set=120.0)
        f = _dcr_findings(net)
        @test !_dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
        h = only(_dcr_hits(f, "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE"))
        @test h.detail["depends_on"] == ["dc_branch 'ln1' p_max", "dc_branch 'ln2' p_max"]
        r = solve_opf(net; per_unit=false, solver_options=("print_level" => 0,))
        @test r["termination_status"] in _DCR_SOLVED
        # Ipopt's default tol (1e-8 on scaled residuals) bounds the agreement.
        atol_v = 1e-3
        vp, vm = r["dc_bus"]["A"]["p"]["v_dc"], r["dc_bus"]["A"]["m"]["v_dc"]
        @test vp - vm ≈ 120.0 atol=atol_v
        @test 54.0 - atol_v <= vp <= 66.0 + atol_v
        @test -66.0 - atol_v <= vm <= -54.0 + atol_v
        # Without the limits nothing relates the group to earth: floating.
        # An infinite limit is not stamped (the builder's _magnitude_limit
        # treats +Inf as no cap), so it gives the same Finding as an omitted one.
        omitted = deepcopy(net)
        for id in ("ln1", "ln2"); delete!(omitted["dc_branch"][id], "p_max"); end
        infinite = deepcopy(net)
        for id in ("ln1", "ln2"); infinite["dc_branch"][id]["p_max"] = Inf; end
        for case in (omitted, infinite)
            f = _dcr_findings(case)
            @test _dcr_has(f, "E.INT.NO_DC_VOLTAGE_REFERENCE")
            @test !_dcr_has(f, "W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE")
        end
        @test !BMOPFTools._magnitude_cap_is_finite(Inf)
        @test !BMOPFTools._magnitude_cap_is_finite(nothing)
        @test BMOPFTools._magnitude_cap_is_finite(0.0)
        @test BMOPFTools._magnitude_cap_is_finite(600.0)
    end
end

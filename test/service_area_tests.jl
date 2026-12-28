# Buses without equipment, dead-end branches, areas and transformer sides
# (src/analysis/service_areas.jl). Every expected set is read off the drawing
# of a hand-built network.
using Test, BMOPFTools, JSON3, Random
using BMOPFTools: render_markdown

module ServiceAreaFixtures
using BMOPFTools

const PHASES = ["1", "2", "3"]

wires(n) = n == 4 ? [PHASES; "4"] : PHASES

"An empty four-wire (or three-wire) case with a 1 Ω/km line code."
function case(; n_wires=4, conventions=true)
    code = Dict{String,Any}()
    for k in 1:n_wires
        code["R_series_$(k)_$(k)"] = 1e-3; code["X_series_$(k)_$(k)"] = 1e-3
    end
    net = Dict{String,Any}("bus" => Dict{String,Any}(), "line" => Dict{String,Any}(),
        "switch" => Dict{String,Any}(), "load" => Dict{String,Any}(),
        "shunt" => Dict{String,Any}(), "voltage_source" => Dict{String,Any}(),
        "transformer" => Dict{String,Any}("delta_wye" => Dict{String,Any}()),
        "linecode" => Dict{String,Any}("lc" => code))
    conventions && (net["terminal_conventions"] =
        Dict{String,Any}("phase" => copy(PHASES), "neutral" => n_wires == 4 ? ["4"] : String[]))
    net
end
n_wires(net) = haskey(net["linecode"]["lc"], "R_series_4_4") ? 4 : 3

bus!(net, b; terminals=wires(n_wires(net))) =
    get!(() -> Dict{String,Any}("terminal_names" => copy(terminals)), net["bus"], b)
function join!(net, kind, a, b; map=wires(n_wires(net)), id="$kind:$a-$b", kw...)
    bus!(net, a); bus!(net, b)
    net[kind][id] = Dict{String,Any}("bus_from" => a, "bus_to" => b,
        "terminal_map_from" => copy(map), "terminal_map_to" => copy(map),
        (string(k) => v for (k, v) in kw)...)
end
line!(net, a, b, len; kw...) = join!(net, "line", a, b; length=float(len), linecode="lc", kw...)
switch!(net, a, b; open=false, kw...) = join!(net, "switch", a, b; open_switch=open, kw...)
function load!(net, b; id="load:$b")
    bus!(net, b)
    net["load"][id] = Dict{String,Any}("bus" => b, "terminal_map" => copy(wires(n_wires(net))),
        "configuration" => "WYE", "p_nom" => [1e3, 1e3, 1e3], "q_nom" => [0.0, 0.0, 0.0])
end
shunt!(net, b, map; id="shunt:$b", kw...) = (bus!(net, b);
    net["shunt"][id] = Dict{String,Any}("bus" => b, "terminal_map" => map, (string(k) => v for (k, v) in kw)...))
earth!(net, b) = shunt!(net, b, ["4"]; G_1_1=0.1, B_1_1=0.0)
source!(net, b; volts=11e3 / sqrt(3)) = (bus!(net, b); net["voltage_source"]["source:$b"] = Dict{String,Any}("bus" => b,
    "terminal_map" => copy(PHASES), "v_magnitude" => fill(volts, 3), "v_angle" => [0.0, -2pi/3, 2pi/3]))
function transformer!(net, id, a, b; v_nom_to=400.0)
    bus!(net, a; terminals=PHASES); bus!(net, b)
    net["transformer"]["delta_wye"][id] = Dict{String,Any}("bus_from" => a, "bus_to" => b,
        "terminal_map_from" => copy(PHASES), "terminal_map_to" => copy(wires(n_wires(net))),
        "v_nom_from" => 11e3, "v_nom_to" => v_nom_to, "s_rating" => 1e5)
end

analysis(net) = service_area_analysis(net, Finding[]; voltage_levels=voltage_level_analysis(net, Finding[]))

"Bus ids by role."
function roles(net)
    ix = BMOPFTools._service_area_index(net)
    Dict(r => Set(ix.buses[ix.role .== r]) for r in (:equipped, :dead_end, :pass_through, :junction))
end
"Bus sets of the areas."
function areas(net)
    ix = BMOPFTools._service_area_index(net)
    Set(Set(ix.buses[i] for k in nodes for i in ix.node_buses[k]) for nodes in ix.area_nodes)
end
"The side record of transformer `id`."
unit(result, id) = only(u for u in result["transformers"] if u["id"] == id)
side(result, id, name) = only(s for s in unit(result, id)["sides"] if s["side"] == name)

#  mv ─ T1 ─ bb ─10─ j ─20─ h (load)
#                    ├─30─ c1 ─40─ c2           an empty two-line chain
#                    ├─50─ x                    an empty end with a neutral earth
#                    ├─60─ r (reactor)
#                    └─70─ p ─80─ q (load)      a pass-through bus
#            bb ─/ ─ o ─90─ o2                  behind an open switch
function feeder(; kw...)
    net = case(; kw...)
    source!(net, "mv"); transformer!(net, "T1", "mv", "bb")
    line!(net, "bb", "j", 10); line!(net, "j", "h", 20); load!(net, "h")
    line!(net, "j", "c1", 30); line!(net, "c1", "c2", 40)
    line!(net, "j", "x", 50)
    line!(net, "j", "r", 60); shunt!(net, "r", copy(PHASES); B_1_1=-1e-3, B_2_2=-1e-3, B_3_3=-1e-3)
    line!(net, "j", "p", 70); line!(net, "p", "q", 80); load!(net, "q")
    switch!(net, "bb", "o"; open=true); line!(net, "o", "o2", 90)
    n_wires(net) == 4 && earth!(net, "x")
    net
end
end

using .ServiceAreaFixtures: ServiceAreaFixtures
const SAF = ServiceAreaFixtures

@testset "Service areas" begin
    @testset "Radial feeder" begin
        # The neutral earth at x does not make x equipment; the reactor at r does.
        # A three-wire case differs only in having no earth at x.
        for (n_wires, conventions) in ((4, true), (3, true), (3, false))
            net = SAF.feeder(; n_wires, conventions)
            @test SAF.roles(net) == Dict(:equipped => Set(["mv", "bb", "h", "r", "q"]),
                :dead_end => Set(["c1", "c2", "x", "o", "o2"]), :pass_through => Set(["p"]),
                :junction => Set(["j"]))
            result = SAF.analysis(net)
            empty = result["equipment_free_buses"]
            @test (empty["n"], empty["n_dead_end"], empty["n_pass_through"], empty["n_junction"]) == (7, 5, 1, 1)
            @test empty["share_of_buses"] == 7 / 12
            dead = result["dead_end_branches"]
            @test [b["buses"] for b in dead["branches"]] == [["o", "o2"], ["c1", "c2"], ["x"]]
            @test [b["line_length_m"] for b in dead["branches"]] == [90.0, 70.0, 50.0]
            @test [b["n_ends"] for b in dead["branches"]] == [2, 1, 1]
            @test [b["attached_to"] for b in dead["branches"]] == [String[], ["j"], ["j"]]
            @test [b["n_neutral_earths"] for b in dead["branches"]] == [0, 0, n_wires == 4 ? 1 : 0]
            @test dead["line_length_m"] == 210.0
            @test result["line_length_m"] == 450.0
            @test dead["share_of_line_length"] == 210 / 450
        end
        # The Kron-reduced four-wire case: the reduction removes the earth at x,
        # and the sets stay the same.
        reduced = kron_reduce_neutrals(SAF.feeder())
        @test isempty(filter(p -> p.second["terminal_map"] == ["4"], reduced["shunt"]))
        @test SAF.roles(reduced) == SAF.roles(SAF.feeder())
    end

    @testset "A neutral that is not declared for the case" begin
        # Without conventions nothing says that "4" is the neutral. The shunt at x
        # then counts as equipment, and the result names the bus.
        net = SAF.feeder(conventions=false)
        @test "x" in SAF.roles(net)[:equipped]
        @test SAF.analysis(net)["undetermined_shunt_buses"] == ["x"]
        # The neutral that the bus names settles it.
        for (_, bus) in net["bus"]
            "4" in bus["terminal_names"] && (bus["neutral_terminal"] = "4")
        end
        @test SAF.roles(net) == SAF.roles(SAF.feeder())
        @test isempty(SAF.analysis(net)["undetermined_shunt_buses"])
        # Declared conventions win over the field of the bus.
        net = SAF.feeder(); net["bus"]["x"]["neutral_terminal"] = "1"
        @test SAF.roles(net) == SAF.roles(SAF.feeder())
        # The reactor at r is never in doubt.
        @test isempty(SAF.analysis(SAF.feeder())["undetermined_shunt_buses"])
    end

    @testset "What counts as a neutral earth" begin
        roles = BMOPFTools.TerminalRoles(Set(["1", "2", "3"]), Set(["4"]), Set(["pe"]), false)
        kind(tm, roles, bus=nothing; kw...) = BMOPFTools._shunt_kind(
            Dict{String,Any}("terminal_map" => tm, (string(k) => v for (k, v) in kw)...), roles, bus)
        earth(tm; kw...) = kind(tm, roles; kw...) === :neutral_earth
        @test earth(["4"]; G_1_1=0.1, B_1_1=0)
        @test earth(["4"]; G_1_1=0.1)
        @test earth(["4", "pe"]; G_1_1=0.1, G_1_2=-0.1, G_2_1=-0.1, G_2_2=0.1)
        # Mapped to phases, but acting on the neutral alone.
        @test earth(["1", "4"]; G_1_1=0.0, G_2_2=0.1)
        # A neutral reactor and an arc-suppression coil are equipment.
        @test !earth(["4"]; G_1_1=0.0, B_1_1=-0.1)
        @test !earth(["4", "pe"]; B_1_1=-0.1, B_1_2=0.1, B_2_1=0.1, B_2_2=-0.1)
        # Anything on a phase is equipment, also with all entries zero.
        @test !earth(["1"]; G_1_1=0.1)
        @test !earth(["1", "4"]; G_1_1=0.1, G_1_2=-0.1, G_2_1=-0.1, G_2_2=0.1)
        @test !earth(["1", "2", "3"]; B_1_1=1e-4, B_2_2=1e-4, B_3_3=1e-4)
        @test !earth(["1", "2", "3"]; G_1_1=0.0, B_1_1=0.0)
        # A label without a role, and records that cannot be read.
        @test !earth(["9"]; G_1_1=0.1)
        @test !earth(String[]; G_1_1=0.1)
        @test !earth(["4"]; G_1_1="0.1")
        @test !earth(["4"]; G_1_1=NaN)
        # A resistive neutral earth of any size is an earth: an 8 Ω resistor, and
        # an impedance of 5 + j2 Ω.
        y = inv(5 + 2im)
        @test earth(["4"]; G_1_1=1 / 8) && earth(["4"]; G_1_1=real(y), B_1_1=imag(y))
        # Undetermined: malformed conventions, a label they leave out, and a
        # single terminal of a case that names no neutral.
        g = (; G_1_1=0.1)
        @test kind(["4"], nothing; g...) === :undetermined
        @test kind(["9"], roles; g...) === :undetermined
        @test kind(["1"], roles; g...) === :equipment
        inferred = BMOPFTools.TerminalRoles(Set(["1", "2", "3", "4"]), Set(["n"]), Set{String}(), true)
        bus(; kw...) = Dict{String,Any}("terminal_names" => ["1", "2", "3", "4"], (string(k) => v for (k, v) in kw)...)
        @test kind(["4"], inferred, bus(); g...) === :undetermined
        @test kind(["4"], inferred, bus(neutral_terminal="4"); g...) === :neutral_earth
        @test kind(["1"], inferred, bus(neutral_terminal="4"); g...) === :equipment
        @test kind(["4"], inferred, bus(); B_1_1=0.1) === :equipment
        @test kind(["n"], inferred, bus(); g...) === :neutral_earth
    end

    @testset "Closed and open switches" begin
        # bb ─s1─ a (load) and bb ─s2─ e: the empty far side of a closed switch
        # is a dead end although its node holds a transformer.
        net = SAF.case()
        SAF.source!(net, "mv"); SAF.transformer!(net, "T1", "mv", "bb")
        SAF.switch!(net, "bb", "a"); SAF.load!(net, "a"); SAF.switch!(net, "bb", "e")
        @test SAF.roles(net)[:dead_end] == Set(["e"])
        ix = BMOPFTools._service_area_index(net)
        @test length(ix.node_buses) == 2            # mv, and one low-voltage node
        # A zero-impedance line is a tie as a closed switch is.
        SAF.line!(net, "a", "z", 0.0); SAF.load!(net, "z")
        @test length(BMOPFTools._service_area_index(net).node_buses) == 2
        # Two switches in parallel, and two lines in parallel, end as one does.
        SAF.switch!(net, "bb", "e"; id="twin")
        SAF.line!(net, "z", "y", 5); SAF.line!(net, "z", "y", 6; id="twin")
        @test SAF.roles(net)[:dead_end] == Set(["e", "y"])
        @test SAF.analysis(net)["dead_end_branches"]["line_length_m"] == 11.0
        # A switch state that is not Boolean is refused by name, not read as closed.
        net["switch"]["switch:bb-a"]["open_switch"] = "false"
        @test_throws "switch:bb-a" BMOPFTools._service_area_index(net)
        @test_throws ArgumentError BMOPFTools._service_area_index(net)
        net["switch"]["switch:bb-a"]["open_switch"] = false
        # A ring without equipment is not removed, which the docstring states.
        SAF.line!(net, "z", "w1", 1); SAF.line!(net, "w1", "w2", 1); SAF.line!(net, "w2", "z", 1)
        @test SAF.roles(net)[:pass_through] == Set(["w1", "w2"])
    end

    @testset "Branches that carry only the neutral" begin
        # A neutral conductor from the load bus to an earthing bus joins no
        # area and keeps both its ends.
        net = SAF.case()
        SAF.source!(net, "mv"); SAF.transformer!(net, "T1", "mv", "bb")
        SAF.line!(net, "bb", "h", 10); SAF.load!(net, "h")
        SAF.bus!(net, "rod"; terminals=["4"]); SAF.earth!(net, "rod")
        SAF.line!(net, "h", "rod", 3; map=["4"])
        @test isempty(SAF.roles(net)[:dead_end])
        @test SAF.areas(net) == Set([Set(["mv"]), Set(["bb", "h"]), Set(["rod"])])
        # A rod earths the bus it hangs from, as a shunt there would: an end with
        # nothing else is empty. The rod is where it belongs and is no dead end.
        SAF.line!(net, "h", "e", 5); SAF.bus!(net, "rod2"; terminals=["4"]); SAF.earth!(net, "rod2")
        SAF.line!(net, "e", "rod2", 3; map=["4"])
        @test SAF.roles(net)[:dead_end] == Set(["e"])
        @test only(SAF.analysis(net)["dead_end_branches"]["branches"])["n_neutral_earths"] == 1
        # Two parallel neutral lines join it as one does, and a neutral that only
        # the buses name is followed the same way.
        SAF.line!(net, "e", "rod2", 3; id="twin", map=["4"])
        undeclared = deepcopy(net); delete!(undeclared, "terminal_conventions")
        for (_, bus) in undeclared["bus"]
            "4" in bus["terminal_names"] && (bus["neutral_terminal"] = "4")
        end
        for n in (net, undeclared)
            @test SAF.roles(n)[:dead_end] == Set(["e"])
            dead = SAF.analysis(n)["dead_end_branches"]
            @test dead["line_length_m"] == 5.0
            @test only(dead["branches"])["n_neutral_earths"] == 1
        end
        # Earthed without a shunt it is a rod only when the earth is on the terminal
        # that the neutral reaches, and the bus has no phase terminal.
        for (terminals, solid, is_rod) in ((["4"], ["4"], true), (["4", "g"], ["g"], false),
                                           (["4"], ["zz"], false), ([SAF.PHASES; "4"], ["4"], false))
            n = deepcopy(net); empty!(n["shunt"])
            n["terminal_conventions"]["earth"] = ["g"]
            n["bus"]["rod2"]["terminal_names"] = terminals
            n["bus"]["rod2"]["perfectly_grounded_terminals"] = solid
            @test ("rod2" in BMOPFTools._earth_rods(n, BMOPFTools._index_roles(n)).rods) == is_rod
            @test ("e" in SAF.roles(n)[:dead_end]) == is_rod
        end
        # A neutral that goes on to a second bus is no rod, and holds its ends.
        SAF.bus!(net, "rod3"; terminals=["4"]); SAF.line!(net, "rod2", "rod3", 3; map=["4"])
        @test isempty(SAF.roles(net)[:dead_end])
    end

    @testset "A neutral conductor past a transformer" begin
        # The areas and the transformer records follow the same branches, whether the
        # case or only the buses name the neutral.
        function both(net)
            named = deepcopy(net); delete!(named, "terminal_conventions")
            for (_, bus) in named["bus"]
                "4" in bus["terminal_names"] && (bus["neutral_terminal"] = "4")
            end
            (net, named)
        end
        # A bond between the neutrals of the two sides of T1.
        bonded = SAF.case(); SAF.bus!(bonded, "mv"); SAF.source!(bonded, "mv")
        SAF.transformer!(bonded, "T1", "mv", "l1"); SAF.load!(bonded, "l1")
        SAF.line!(bonded, "mv", "l1", 1; map=["4"])
        # Two substations: the phases are open between them, the neutral is not.
        ring = SAF.case()
        for k in 1:2
            SAF.source!(ring, "s$k"); SAF.transformer!(ring, "T$k", "s$k", "l$k"); SAF.load!(ring, "l$k")
        end
        SAF.switch!(ring, "l1", "l2"; open=true, map=SAF.PHASES); SAF.line!(ring, "l1", "l2", 10; map=["4"])
        # The neutral goes on to an island that nothing supplies.
        island = SAF.case(); SAF.source!(island, "mv")
        SAF.transformer!(island, "T1", "mv", "l1"); SAF.load!(island, "l1")
        SAF.load!(island, "far"); SAF.line!(island, "l1", "far", 10; map=["4"])
        for (net, n_areas) in ((bonded, 2), (ring, 4), (island, 3)), n in both(net)
            r = SAF.analysis(n)
            @test length(r["areas"]) == n_areas
            for u in r["transformers"]
                @test (u["status"], u["n_customers_downstream"]) == ("determined", 1)
                @test !SAF.side(r, u["id"], "to")["shares_area_with_other_side"]
            end
            # The Findings that existed before read the declared labels only.
            ix = BMOPFTools._transformer_downstream_index(n)
            named = !haskey(n, "terminal_conventions")
            down = BMOPFTools._transformer_downstream(ix, "delta_wye", "T1")
            @test down.n_customers == (!named ? 1 : net === island ? 2 : nothing)
        end
    end

    @testset "What each transformer side reaches" begin
        # Two transformers on one medium-voltage bus; T2 feeds nobody.
        function pair()
            net = SAF.case()
            SAF.source!(net, "mv")
            SAF.transformer!(net, "T1", "mv", "l1"); SAF.line!(net, "l1", "h", 10); SAF.load!(net, "h")
            SAF.transformer!(net, "T2", "mv", "l2"); SAF.line!(net, "l2", "e", 10); SAF.earth!(net, "e")
            net
        end
        net = pair(); r = SAF.analysis(net)
        @test SAF.areas(net) == Set([Set(["mv"]), Set(["l1", "h"]), Set(["l2", "e"])])
        @test SAF.side(r, "T1", "from")["reaches"] == ["voltage_source", "transformer"]
        @test SAF.side(r, "T1", "to")["reaches"] == ["load"]
        @test isempty(SAF.side(r, "T2", "to")["reaches"])
        @test [SAF.side(r, "T2", s)["downstream"] for s in ("from", "to")] == [false, true]
        @test [SAF.unit(r, t)["n_customers_downstream"] for t in ("T1", "T2")] == [1, 0]

        # An open tie changes nothing. A closed one joins the two secondaries:
        # neither unit separates anything, so no side is downstream.
        SAF.switch!(net, "h", "e"; open=true)
        @test SAF.unit(SAF.analysis(net), "T2")["n_customers_downstream"] == 0
        net["switch"]["switch:h-e"]["open_switch"] = false
        r = SAF.analysis(net)
        for t in ("T1", "T2")
            u = SAF.unit(r, t)
            @test (u["status"], u["reason"], u["n_customers_downstream"]) == ("undetermined", "parallel_path", nothing)
            @test SAF.side(r, t, "to")["reaches"] == ["load", "transformer"]
            @test SAF.side(r, t, "to")["downstream"] === nothing
        end

        # A second source behind T2.
        net = pair(); SAF.source!(net, "e")
        u = SAF.unit(SAF.analysis(net), "T2")
        @test (u["status"], u["reason"]) == ("undetermined", "multiple_sources")

        # A line around T1 puts both its sides in one area.
        net = pair(); SAF.line!(net, "mv", "l1", 1; map=SAF.PHASES)
        r = SAF.analysis(net)
        @test SAF.side(r, "T1", "to")["shares_area_with_other_side"]
        @test SAF.unit(r, "T1")["reason"] == "parallel_path"

        # A further transformer beyond T2, first without and then with a load.
        net = pair(); SAF.transformer!(net, "T3", "e", "l3")
        r = SAF.analysis(net)
        @test SAF.side(r, "T2", "to")["reaches"] == ["transformer"]
        @test [SAF.unit(r, t)["n_customers_downstream"] for t in ("T2", "T3")] == [0, 0]
        SAF.load!(net, "l3")
        @test SAF.unit(SAF.analysis(net), "T2")["n_customers_downstream"] == 1

        # An in-line unit: `reaches` stops there, the customer count does not.
        @test SAF.side(SAF.analysis(net), "T2", "to")["reaches"] == ["transformer"]

        # Listed low-voltage side first: the supply side is still found.
        net = pair(); t = net["transformer"]["delta_wye"]["T2"]
        t["bus_from"], t["bus_to"] = t["bus_to"], t["bus_from"]
        @test SAF.side(SAF.analysis(net), "T2", "from")["downstream"] === true

        # No source at all.
        net = pair(); empty!(net["voltage_source"])
        @test SAF.unit(SAF.analysis(net), "T2")["reason"] == "no_source"
    end

    @testset "A bank of single-phase units is one transformer" begin
        # Three units on one pair of buses, each on its own phase.
        function bank(; phases=SAF.PHASES)
            net = SAF.case(); SAF.source!(net, "mv"); SAF.bus!(net, "lv")
            net["transformer"]["single_phase"] = Dict{String,Any}("U$k" => Dict{String,Any}(
                "bus_from" => "mv", "bus_to" => "lv", "terminal_map_from" => [p, p == "3" ? "1" : string(parse(Int, p) + 1)],
                "terminal_map_to" => [p, "4"], "v_nom_from" => 11e3, "v_nom_to" => 240.0, "s_rating" => 1e4)
                for (k, p) in enumerate(phases))
            SAF.line!(net, "lv", "h", 10)
            net
        end
        for loaded in (false, true)
            net = bank(); loaded && SAF.load!(net, "h")
            r = SAF.analysis(net)
            for id in ("U1", "U2", "U3")
                u = SAF.unit(r, id)
                @test (u["status"], u["n_customers_downstream"], u["bank"]) == ("determined", Int(loaded), ["U1", "U2", "U3"])
                @test SAF.side(r, id, "to")["reaches"] == (loaded ? ["load"] : String[])
                @test SAF.side(r, id, "to")["downstream"]
            end
        end
        # Regulators, one per phase and with a neutral jumper around them, form a
        # bank in the same way, and so do two of them on a two-phase lateral.
        function regulators(phases)
            net = bank(; phases); units = pop!(net["transformer"], "single_phase")
            foreach(t -> t["terminal_map_from"] = copy(t["terminal_map_to"]), values(units))
            net["transformer"]["single_phase_autotransformer"] = units
            SAF.bus!(net, "mv")["terminal_names"] = [SAF.PHASES; "4"]
            SAF.line!(net, "mv", "lv", 1; id="jumper", map=["4"])
            net
        end
        for phases in (SAF.PHASES, ["1", "3"]), loaded in (false, true)
            net = regulators(phases); loaded && SAF.load!(net, "h")
            r = SAF.analysis(net); ids = ["U$k" for k in eachindex(phases)]
            for id in ids
                u = SAF.unit(r, id)
                @test (u["status"], u["n_customers_downstream"], u["bank"]) == ("determined", Int(loaded), ids)
            end
            # The bank records of the connectivity section leave regulators out.
            @test isempty(connectivity_analysis(net, Finding[])["transformer_bank_groups"])
        end
        # A phase that passes beside the two regulators is a second path.
        net = regulators(["1", "3"]); SAF.line!(net, "mv", "lv", 1; id="through", map=["2"])
        @test SAF.unit(SAF.analysis(net), "U1")["reason"] == "parallel_path"
        @test SAF.unit(SAF.analysis(regulators(["1", "2", "2"])), "U1")["bank"] == String[]
        # A regulator bank and a transformer bank between the same two buses are two
        # banks, so each is a second path beside the other. So are regulators on two
        # phases and transformers on two, which never make one bank of four.
        for (first_phases, second_phases) in ((SAF.PHASES, SAF.PHASES), (["1", "2"], ["3", "1"]))
            units = bank(; phases=second_phases)["transformer"]["single_phase"]
            both = regulators(first_phases)
            both["transformer"]["single_phase"] = Dict{String,Any}("S$(id[2:end])" => t for (id, t) in units)
            r = SAF.analysis(both)
            for (letter, n) in (("U", length(first_phases)), ("S", length(second_phases))), k in 1:n
                u = SAF.unit(r, "$letter$k")
                @test (u["reason"], u["bank"]) == ("parallel_path", ["$letter$j" for j in 1:n])
            end
        end
        # Fed through a closed switch, unit U1 is still in the bank.
        net = bank(); SAF.switch!(net, "mv", "mv2"; map=SAF.PHASES)
        net["transformer"]["single_phase"]["U1"]["bus_from"] = "mv2"
        @test SAF.unit(SAF.analysis(net), "U1")["status"] == "determined"
        # Two units on the same phase are parallel, and each stands alone.
        r = SAF.analysis(bank(phases=["1", "2", "2"]))
        @test (SAF.unit(r, "U1")["reason"], SAF.unit(r, "U1")["bank"]) == ("parallel_path", String[])
        # Units that share the secondary bus are one bank, also when each feeds a
        # circuit of its own: with a load on phase 1 alone, the idle units report it
        # too. The docs state this limit.
        net = bank(); empty!(net["line"])
        for p in SAF.PHASES; SAF.line!(net, "lv", "own$p", 10; map=[p, "4"]); end
        SAF.load!(net, "own1")
        @test [SAF.unit(SAF.analysis(net), "U$k")["n_customers_downstream"] for k in 1:3] == [1, 1, 1]
        # A tie from the bank to another supply is found for every unit.
        net = bank(); SAF.source!(net, "h")
        @test SAF.unit(SAF.analysis(net), "U2")["reason"] == "multiple_sources"
    end

    @testset "A meshed network" begin
        # A ring a-b-c-d with a load at c and an empty lateral at d.
        net = SAF.case()
        SAF.source!(net, "mv"); SAF.transformer!(net, "T1", "mv", "a")
        for (x, y) in (("a", "b"), ("b", "c"), ("c", "d"), ("d", "a"), ("d", "e"), ("e", "f"))
            SAF.line!(net, x, y, 10)
        end
        SAF.load!(net, "c")
        @test SAF.roles(net) == Dict(:equipped => Set(["mv", "a", "c"]), :dead_end => Set(["e", "f"]),
            :pass_through => Set(["b", "d"]), :junction => Set{String}())
        @test SAF.unit(SAF.analysis(net), "T1")["n_customers_downstream"] == 1
    end

    @testset "Voltage of an area" begin
        net = SAF.feeder(); r = SAF.analysis(net)
        area(r, anchor) = only(a for a in r["areas"] if a["anchor"] == anchor)
        levels = voltage_level_analysis(net, Finding[])["bus_voltage_map"]
        @test area(r, "bb")["nominal_v"] == levels["bb"]
        # Behind the open switch no source gives a level.
        @test (area(r, "o")["nominal_v"], area(r, "o")["nominal_v_reason"]) == (nothing, "no_voltage_level")
        # Two transformers of different ratio on one low-voltage area.
        SAF.transformer!(net, "T2", "mv", "q"; v_nom_to=690.0); r = SAF.analysis(net)
        @test (area(r, "bb")["nominal_v"], area(r, "bb")["nominal_v_reason"]) == (nothing, "conflicting_voltage_levels")
        @test area(service_area_analysis(net, Finding[]), "bb")["nominal_v_reason"] == "voltage_levels_not_supplied"
        # Levels within 5 % are one: the middle of their range, however many buses
        # have each value.
        level(volts) = BMOPFTools._area_nominal(collect(keys(volts)), volts)
        @test level(Dict("a" => 240.0, "b" => 252.0)) == level(Dict("a" => 240.0, "b" => 252.0, "c" => 252.0)) == (246.0, nothing)
    end

    @testset "Positions and service ends" begin
        net = SAF.feeder()
        SAF.load!(net, "h"; id="second"); SAF.load!(net, "p")
        ix = BMOPFTools._service_area_index(net;
            bus_voltage_map=voltage_level_analysis(net, Finding[])["bus_voltage_map"])
        nodes = Dict(only(m.buses) => m for a in eachindex(ix.area_nodes)
                     for m in BMOPFTools._service_area_nodes(ix, a))
        positions = Dict(b => m.position for (b, m) in nodes)
        @test positions == Dict("mv" => :busbar, "bb" => :busbar, "j" => :junction, "p" => :pass_through,
            "c1" => :pass_through, "h" => :end, "c2" => :end, "x" => :end, "r" => :end, "q" => :end,
            "o" => :end, "o2" => :end)
        # Not r, which has a reactor, nor o and o2, which no transformer feeds.
        @test Set(b for (b, m) in nodes if m.service_end) == Set(["h", "c2", "x", "q"])
        @test nodes["h"].equipment["load"] == 2 && nodes["h"].load_ids == ["load:h", "second"]
        area = only(a for a in SAF.analysis(net)["areas"] if a["anchor"] == "bb")
        @test (area["n_service_ends"], area["n_service_ends_without_customer"]) == (4, 2)
        @test area["equipment"]["load"] == 4

        # A low-voltage feeder with the source on its busbar and no transformer.
        fed = SAF.case(); SAF.source!(fed, "bb"; volts=230.0)
        for b in ("h", "x"); SAF.line!(fed, "bb", b, 10); end
        SAF.load!(fed, "h"); SAF.earth!(fed, "x")
        area = only(SAF.analysis(fed)["areas"])
        @test (area["n_service_ends"], area["n_service_ends_without_customer"]) == (2, 1)
    end

    @testset "The answer does not depend on representation" begin
        # Per dead-end branch: length and the loads-bearing buses are unaffected
        # by where buses are inserted.
        lengths(net) = sort([b["line_length_m"] for b in SAF.analysis(net)["dead_end_branches"]["branches"]])
        reaches(net) = sort([(u["id"], s["side"], s["reaches"], s["downstream"], u["n_customers_downstream"])
                             for u in SAF.analysis(net)["transformers"] for s in u["sides"]])
        base = SAF.feeder()

        # Split every line in two at a new bus.
        split = SAF.feeder()
        for (id, l) in collect(split["line"])
            delete!(split["line"], id)
            SAF.line!(split, l["bus_from"], "mid:$id", l["length"] / 4)
            SAF.line!(split, "mid:$id", l["bus_to"], 3 * l["length"] / 4)
        end
        @test lengths(split) == lengths(base)
        @test reaches(split) == reaches(base)
        @test SAF.roles(split)[:junction] == SAF.roles(base)[:junction]
        @test issubset(SAF.roles(base)[:dead_end], SAF.roles(split)[:dead_end])

        # Put a closed switch at the head of every line.
        switched = SAF.feeder()
        for (id, l) in collect(switched["line"])
            SAF.switch!(switched, l["bus_from"], "sw:$id")
            l["bus_from"] = "sw:$id"
        end
        @test lengths(switched) == lengths(base)
        @test reaches(switched) == reaches(base)
        n_nodes(net) = length(BMOPFTools._service_area_index(net).node_buses)
        @test n_nodes(switched) == n_nodes(base)

        # Rename every bus in reverse order and reverse every branch.
        names = sort!(collect(keys(base["bus"])))
        new = Dict(b => "n$(length(names) - i)" for (i, b) in enumerate(names))
        renamed = SAF.feeder()
        renamed["bus"] = Dict{String,Any}(new[b] => v for (b, v) in renamed["bus"])
        for kind in ("load", "shunt", "voltage_source"), (_, d) in renamed[kind]
            d["bus"] = new[d["bus"]]
        end
        for kind in ("line", "switch"), (_, d) in renamed[kind]
            d["bus_from"], d["bus_to"] = new[d["bus_to"]], new[d["bus_from"]]
        end
        t = renamed["transformer"]["delta_wye"]["T1"]
        t["bus_from"] = new[t["bus_from"]]; t["bus_to"] = new[t["bus_to"]]
        @test SAF.roles(renamed) == Dict(r => Set(new[b] for b in s) for (r, s) in SAF.roles(base))
        @test lengths(renamed) == lengths(base) && reaches(renamed) == reaches(base)
    end

    @testset "Random trees against the separation property" begin
        # In a tree, a bus without equipment is a dead end exactly when its
        # removal leaves equipment in at most one part. The parts are found by
        # search from scratch, without removing ends.
        rng = Random.Xoshiro(972)
        for _ in 1:30
            n = 12; net = SAF.case(); parent = [i == 1 ? 0 : rand(rng, 1:i-1) for i in 1:n]
            SAF.bus!(net, "b1")
            for i in 2:n
                rand(rng) < 0.3 ? SAF.switch!(net, "b$(parent[i])", "b$i") : SAF.line!(net, "b$(parent[i])", "b$i", 1)
            end
            loaded = Set(i for i in 1:n if rand(rng) < 0.25)
            foreach(i -> SAF.load!(net, "b$i"), loaded)
            joined(i, j) = parent[i] == j || parent[j] == i
            function parts_with_load(v)
                seen = Set([v]); found = 0
                for s in 1:n
                    s in seen && continue
                    part = [s]; push!(seen, s)
                    for x in part, y in 1:n
                        y in seen || !joined(x, y) || (push!(seen, y); push!(part, y))
                    end
                    found += any(in(loaded), part)
                end
                found
            end
            expected = Set("b$v" for v in 1:n if !(v in loaded) && parts_with_load(v) <= 1)
            @test SAF.roles(net)[:dead_end] == expected
        end
    end

    @testset "Inside analyze" begin
        net = SAF.feeder()
        report = analyze(net)
        @test report.results[:service_areas] == SAF.analysis(BMOPFTools._with_materialized_roles(net))
        r = SAF.analysis(Dict{String,Any}())
        @test r["n_buses"] == 0 && r["equipment_free_buses"]["share_of_buses"] === nothing
        # Records that name no bus, or a missing one, are left to the other checks.
        net["line"]["bad"] = Dict{String,Any}("bus_from" => "j")
        net["line"]["lost"] = Dict{String,Any}("bus_from" => "j", "bus_to" => "nowhere")
        net["load"]["bad"] = Dict{String,Any}("bus" => nothing)
        @test SAF.roles(net) == SAF.roles(SAF.feeder())
        # A line without a length is counted, not measured.
        delete!(net["line"]["line:j-x"], "length")
        dead = SAF.analysis(net)["dead_end_branches"]
        @test (dead["line_length_m"], dead["n_lines_without_length"]) == (160.0, 1)
    end
end

@testset "Findings on customer-free branches" begin
    raised(net) = Dict(f.code => f for f in analyze(net).findings
        if f.code in ("W.CONN.DANGLING", "W.CONN.DANGLING_EARTHED", "I.CONN.DEAD_END_BRANCHES"))
    # j feeds a load at h and one more branch.
    function base(; kw...)
        net = SAF.case(; kw...); SAF.source!(net, "mv"); SAF.transformer!(net, "T1", "mv", "bb")
        SAF.line!(net, "bb", "j", 100); SAF.line!(net, "j", "h", 100); SAF.load!(net, "h")
        net
    end
    @test isempty(raised(base()))

    @testset "an earthed empty end" begin
        net = base(); SAF.line!(net, "j", "x", 50); SAF.earth!(net, "x")
        found = raised(net)
        @test collect(keys(found)) == ["W.CONN.DANGLING_EARTHED"]
        @test found["W.CONN.DANGLING_EARTHED"].severity == BMOPFTools.WARNING
        @test found["W.CONN.DANGLING_EARTHED"].detail["buses"] == ["x"]
        # Without the earth the bus belongs to the existing Finding.
        delete!(net["shunt"], "shunt:x")
        @test collect(keys(raised(net))) == ["W.CONN.DANGLING"]
        # With a customer it belongs to neither.
        SAF.earth!(net, "x"); SAF.load!(net, "x")
        @test isempty(raised(net))
    end

    @testset "an empty two-line chain" begin
        for earthed in (true, false)
            net = base(); SAF.line!(net, "j", "c1", 30); SAF.line!(net, "c1", "c2", 40)
            earthed && SAF.earth!(net, "c2")
            found = raised(net)
            @test Set(keys(found)) == Set([earthed ? "W.CONN.DANGLING_EARTHED" : "W.CONN.DANGLING",
                                          "I.CONN.DEAD_END_BRANCHES"])
            f = found["I.CONN.DEAD_END_BRANCHES"]
            @test f.severity == BMOPFTools.INFO
            @test (f.detail["n_branches"], f.detail["n_buses"], f.detail["line_length_m"]) == (1, 2, 70.0)
            @test f.detail["share_of_buses"] == 2 / 6
            @test f.detail["share_of_line_length"] == 70 / 270
            @test f.detail["n_neutral_earths"] == earthed
            branch = only(f.detail["largest_branches"])
            @test (branch["buses"], branch["attached_to"], branch["buses_truncated"]) == (["c1", "c2"], ["j"], false)
        end
    end

    @testset "a reactor or a capacitor-like shunt at the end" begin
        for b in (-1e-3, 1e-3)
            net = base(); SAF.line!(net, "j", "c1", 30); SAF.line!(net, "c1", "r", 40)
            SAF.shunt!(net, "r", copy(SAF.PHASES); B_1_1=b, B_2_2=b, B_3_3=b)
            @test isempty(raised(net))
            # Also beside a neutral earth.
            SAF.shunt!(net, "r", ["4"]; id="earth", G_1_1=0.1, B_1_1=0.0)
            @test isempty(raised(net))
        end
        # A neutral reactor is equipment as well.
        net = base(); SAF.line!(net, "j", "x", 50); SAF.shunt!(net, "x", ["4"]; G_1_1=0.0, B_1_1=-0.1)
        @test isempty(raised(net))
    end

    @testset "three wires" begin
        net = base(; n_wires=3); SAF.line!(net, "j", "c1", 30); SAF.line!(net, "c1", "c2", 40)
        @test Set(keys(raised(net))) == Set(["W.CONN.DANGLING", "I.CONN.DEAD_END_BRANCHES"])
        # A shunt to earth on a phase is not a neutral earth.
        SAF.shunt!(net, "c2", ["1"]; G_1_1=0.1)
        @test isempty(raised(net))
    end

    @testset "earths that belong where they are" begin
        # The electrode at the end of a neutral conductor.
        net = base(); SAF.bus!(net, "rod"; terminals=["4"]); SAF.earth!(net, "rod")
        SAF.line!(net, "h", "rod", 3; map=["4"])
        @test isempty(raised(net))
        # At an end without a customer, the electrode earths that end.
        SAF.line!(net, "h", "e", 5); SAF.bus!(net, "rod2"; terminals=["4"]); SAF.earth!(net, "rod2")
        SAF.line!(net, "e", "rod2", 3; map=["4"])
        @test raised(net)["W.CONN.DANGLING_EARTHED"].detail["buses"] == ["e"]
        # A rod that is earthed without a shunt is one construction and one warning.
        delete!(net["shunt"], "shunt:rod2"); net["bus"]["rod2"]["perfectly_grounded_terminals"] = ["4"]
        found = raised(net)
        @test collect(keys(found)) == ["W.CONN.DANGLING_EARTHED"]
        @test found["W.CONN.DANGLING_EARTHED"].detail["buses"] == ["e"]
        # The earth must be on the terminal that the neutral reaches, and a bus with
        # phase terminals is a lateral that lacks its phases.
        for (terminals, solid) in ((["4", "g"], ["g"]), (["4"], ["zz"]), ([SAF.PHASES; "4"], ["4"]))
            n = deepcopy(net); n["terminal_conventions"]["earth"] = ["g"]
            n["bus"]["rod2"]["terminal_names"] = terminals
            n["bus"]["rod2"]["perfectly_grounded_terminals"] = solid
            found_n = raised(n)
            @test collect(keys(found_n)) == ["W.CONN.DANGLING"]
            @test found_n["W.CONN.DANGLING"].detail["buses"] == ["rod2"]
        end
        # A bus at the end of a neutral conductor that earths nothing is still spare.
        delete!(net["bus"]["rod2"], "perfectly_grounded_terminals")
        @test "rod2" in raised(net)["W.CONN.DANGLING"].detail["buses"]
        # The earthed star point of an unloaded transformer.
        net = base(); SAF.transformer!(net, "T2", "mv", "l2"); SAF.earth!(net, "l2")
        @test isempty(raised(net))
    end

    @testset "a neutral that is not declared for the case" begin
        net = base(; conventions=false); SAF.line!(net, "j", "x", 50); SAF.earth!(net, "x")
        # Not assessed, and a Finding and the reports say so.
        @test isempty(raised(net))
        report = analyze(net)
        open_ends(r) = [(f.severity, f.detail["trigger"], f.detail["n_buses"], f.detail["buses"], f.detail["buses_truncated"])
                        for f in r.findings if f.code == "W.CONN.EARTHED_END_UNDETERMINED"]
        @test open_ends(report) == [(BMOPFTools.WARNING, "neutral_not_declared", 1, ["x"], false)]
        # A block that leaves the label out, or cannot be read, overrules the buses:
        # their `neutral_terminal` settles nothing, the label in the block does.
        for (block, trigger) in ((Dict{String,Any}("phase" => copy(SAF.PHASES)), "label_not_in_conventions"),
                                 (Dict{String,Any}(), "label_not_in_conventions"),
                                 (Dict{String,Any}("phase" => String[], "neutral" => String[]), "label_not_in_conventions"),
                                 (Dict{String,Any}("neutral" => "4"), "conventions_malformed"))
            declared = deepcopy(net); declared["terminal_conventions"] = block
            foreach(b -> "4" in b["terminal_names"] && (b["neutral_terminal"] = "4"), values(declared["bus"]))
            @test only(open_ends(analyze(declared)))[2] == trigger
            block["neutral"] = ["4"]; block["phase"] = copy(SAF.PHASES)
            settled = analyze(declared)
            @test isempty(open_ends(settled)) && any(f -> f.code == "W.CONN.DANGLING_EARTHED", settled.findings)
        end
        # Three wires: the shunt earths the corner of a delta. Declaring the phases
        # settles it, and the end is then not an earthed end.
        corner = base(; n_wires=3, conventions=false); SAF.line!(corner, "j", "x", 50)
        SAF.shunt!(corner, "x", ["2"]; G_1_1=10.0, B_1_1=0.0)
        @test only(open_ends(analyze(corner)))[2:4] == ("neutral_not_declared", 1, ["x"])
        corner["terminal_conventions"] = Dict{String,Any}("phase" => copy(SAF.PHASES))
        @test isempty(open_ends(analyze(corner))) && isempty(raised(corner))
        # More ends than the detail lists.
        many = base(; conventions=false)
        for k in 1:12; SAF.line!(many, "j", "x$k", 5); SAF.earth!(many, "x$k"); end
        (_, _, n, listed, truncated) = only(open_ends(analyze(many)))
        @test (n, length(listed), truncated) == (12, 10, true)
        # A shunt at a bus with a customer is no open question about an end.
        served = deepcopy(net); SAF.load!(served, "x")
        @test isempty(open_ends(analyze(served)))
        @test report.results[:service_areas]["undetermined_shunt_buses"] == ["x"]
        @test occursin("1 more with a shunt that may be a neutral earth", sprint(io -> render(report, io)))
        # The neutral that the buses name is honored.
        for (_, bus) in net["bus"]
            "4" in bus["terminal_names"] && (bus["neutral_terminal"] = "4")
        end
        @test raised(net)["W.CONN.DANGLING_EARTHED"].detail["buses"] == ["x"]
        @test isempty(open_ends(analyze(net)))
        # A rod on a neutral that only the buses name earths its end.
        SAF.line!(net, "j", "e", 5); SAF.bus!(net, "rod"; terminals=["4"]); SAF.earth!(net, "rod")
        SAF.line!(net, "e", "rod", 3; map=["4"]); net["bus"]["rod"]["neutral_terminal"] = net["bus"]["e"]["neutral_terminal"] = "4"
        @test raised(net)["W.CONN.DANGLING_EARTHED"].detail["buses"] == ["e", "x"]
    end

    @testset "lines in parallel and lines without a length" begin
        net = base(); SAF.line!(net, "j", "c1", 30); SAF.line!(net, "j", "c1", 30; id="twin")
        SAF.line!(net, "c1", "c2", 40); SAF.earth!(net, "c2")
        SAF.line!(net, "j", "x", 5); SAF.line!(net, "j", "x", 5; id="twin2"); SAF.earth!(net, "x")
        @test raised(net)["W.CONN.DANGLING_EARTHED"].detail["buses"] == ["c2", "x"]
        f = raised(net)["I.CONN.DEAD_END_BRANCHES"]
        @test (f.detail["line_length_m"], f.detail["n_lines_without_length"]) == (110.0, 0)
        @test f.detail["n_lines_without_length_in_network"] == 0
        delete!(net["line"]["line:c1-c2"], "length")
        f = raised(net)["I.CONN.DEAD_END_BRANCHES"]
        @test (f.detail["line_length_m"], f.detail["n_lines_without_length"]) == (70.0, 1)
        @test f.detail["n_lines_without_length_in_network"] == 1
        # Without any length there is no share, and the count remains.
        foreach(l -> delete!(l, "length"), values(net["line"]))
        f = raised(net)["I.CONN.DEAD_END_BRANCHES"]
        @test f.detail["share_of_line_length"] === nothing
        @test f.detail["n_lines_without_length_in_network"] == length(net["line"])
    end

    @testset "bounded evidence" begin
        net = base()
        for k in 1:12, j in 1:(k == 1 ? 12 : 2)
            SAF.line!(net, j == 1 ? "j" : "e$k.$(j-1)", "e$k.$j", 1)
        end
        report = analyze(net)
        f = only(f for f in report.findings if f.code == "I.CONN.DEAD_END_BRANCHES")
        @test (f.detail["n_branches"], f.detail["n_buses"]) == (12, 34)
        @test length(f.detail["largest_branches"]) == f.detail["largest_branches_limit"] == 10
        first_branch = first(f.detail["largest_branches"])
        @test (first_branch["n_buses"], length(first_branch["buses"]), first_branch["buses_truncated"]) == (12, 10, true)
        # Twelve earthed ends: the Finding names ten of them, the result all.
        foreach(k -> SAF.earth!(net, "e$k.$(k == 1 ? 12 : 2)"), 1:12)
        earthed = analyze(net); d = raised(net)["W.CONN.DANGLING_EARTHED"].detail
        @test (d["n_buses"], length(d["buses"]), d["buses_truncated"]) == (12, 10, true)
        @test length(earthed.results[:connectivity]["dangling_earthed_buses"]) == 12
        # The result keeps the whole branch.
        @test length(first(report.results[:service_areas]["dead_end_branches"]["branches"])["buses"]) == 12
        # The summary line of both reports, and the JSON report.
        # 38 buses. Once the ends are gone, j keeps two neighbors, bb and h.
        expected = "35 (92.1 %): 34 dead ends, 1 pass-through bus, 0 junctions"
        @test any(l -> startswith(l, "    Buses without equipment ") && endswith(l, " $expected"),
                  split(sprint(io -> render(report, io)), "\n"))
        @test occursin("| Buses without equipment | $expected |", sprint(io -> render_markdown(report, io)))
        mktempdir() do dir
            path = joinpath(dir, "report.json"); render(report, path)
            json = JSON3.read(read(path, String))
            @test json.results.service_areas.equipment_free_buses.n == 35
            @test any(x -> x.code == "I.CONN.DEAD_END_BRANCHES" && x.detail.n_buses == 34, json.findings)
        end
    end
end

# Memory for eight times the network: 8 times as much when it is linear, 64 times
# when it is quadratic. The bound leaves room for tables that grow in steps.
const SERVICE_AREA_OCTUPLING_BOUND = 16.0
# The far end of the long chain has one neighbor where its other buses have two. That
# end occurs once in each network, so the visits exceed a factor of 8 by a few.
const SERVICE_AREA_END_VISITS = 100

@testset "Service areas scale with the network" begin
    # Feeders of one transformer, one load and an empty chain of 20 buses, so
    # that ends are removed one after another, and one empty chain that grows with the
    # network, which removal by repeated sweeps would visit quadratically often;
    # 4 051 and 32 401 buses.
    function chains(m)
        net = SAF.case(); SAF.source!(net, "mv")
        for k in 1:m
            SAF.transformer!(net, "T$k", "mv", "l$k"); SAF.line!(net, "l$k", "h$k", 10); SAF.load!(net, "h$k")
            for j in 1:20
                SAF.line!(net, j == 1 ? "l$k" : "e$k.$(j-1)", "e$k.$j", 5)
            end
        end
        for j in 1:5m; SAF.line!(net, j == 1 ? "l1" : "long$(j-1)", "long$j", 5); end
        net
    end
    small = chains(150); large = chains(1200)
    # No clock: the neighbors that the traversals look at, and the memory of the
    # whole pass, do not depend on the load of the machine. The feeders touch only
    # at the bus "mv", which transformers join and lines do not, so eight times
    # the feeders is eight times the traversal.
    visits(net) = BMOPFTools._service_area_index(net).work[]
    @test 0 < visits(large) <= 8 * visits(small) + SERVICE_AREA_END_VISITS
    bytes(net) = @allocated service_area_analysis(net, Finding[])
    @test service_area_analysis(large, Finding[])["dead_end_branches"]["n_buses"] == 24_000 + 6_000
    bytes(small)
    @test bytes(large) / bytes(small) <= SERVICE_AREA_OCTUPLING_BOUND
end

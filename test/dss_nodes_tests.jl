# The OpenDSS node number that to_dss gives to each terminal (src/io/dss_nodes.jl), on
# cases that an OpenDSS deck cannot state: conductors without a node of their own, and
# names that do not show a phase. to_dss_nodes_opendss_tests.jl compares the exported
# decks with OpenDSS. Uses `_quiet` of dss_line_ratings_tests.jl.

const _DN_DECK = """
    Clear
    New Circuit.c basekv=12.47 pu=1 phases=3 bus1=src
    New Line.main bus1=src bus2=m phases=3 r1=0.3 x1=0.1 r0=0.6 x0=0.3 c1=0 c0=0 length=1 units=km normamps=200
    New Transformer.t phases=1 windings=2 buses=[m.3.0 s.3.4] conns=[wye wye] kvs=[7.2 0.24] kvas=[25 25] xhl=2
    New Line.s bus1=s.3.4 bus2=e.3.4 phases=2 r1=0.3 x1=0.1 r0=0.6 x0=0.3 c1=0 c0=0 length=0.1 units=km normamps=100
    New Load.l bus1=e.3.4 phases=1 kv=0.24 kw=5 kvar=1
    Solve
    """
_dn_net() = mktempdir() do dir
    path = joinpath(dir, "deck.dss")
    write(path, _DN_DECK)
    _quiet(() -> from_dss(path))
end

# Rename terminals bus by bus, and state the roles of the new names.
function _dn_rename!(net, names, roles)
    BMOPFTools._remap_terminal_maps!(net, names)
    for (id, bus) in net["bus"]
        delete!(bus, "neutral_terminal")
        haskey(names, id) && (bus["terminal_names"] = [get(names[id], t, t) for t in bus["terminal_names"]])
    end
    for (role, labels) in roles
        append!(net["terminal_conventions"][role], labels)
    end
    return net
end
_dn_reasons(map) = Dict((a.bus, a.terminal) => (a.node, a.reason) for a in map.assigned)

@testset "OpenDSS node numbers of terminals" begin
    @testset "phases, neutral and ground of an imported deck" begin
        net = _dn_net()
        map = BMOPFTools._dss_node_map(net)
        @test map.nodes["m"] == Dict("a" => 1, "b" => 2, "c" => 3, "n_ref" => 4)
        @test map.nodes["s"] == map.nodes["e"] == Dict("c" => 3, "n" => 4)
        @test map.grounded["m"] == Set(["n_ref"])
        @test isempty(map.assigned)
        text, warnings = to_dss(net)
        @test occursin("buses=(m.3.0, s.3.4)", text)
        @test occursin(r"Load\.l bus1=e\.3\.4 phases=1 conn=wye ", text)
        @test !any(contains("DSS_NODE_ASSIGNED"), warnings)
    end

    @testset "a phase behind a transformer that nothing names" begin
        # Lines carry a phase from bus to bus; a transformer does not show it.
        net = _dn_rename!(_dn_net(), Dict("s" => Dict("c" => "x1"), "e" => Dict("c" => "x1")), ("phase" => ["x1"],))
        map = BMOPFTools._dss_node_map(net)
        @test _dn_reasons(map) == Dict(("s", "x1") => (1, "phase_not_shown"), ("e", "x1") => (1, "phase_not_shown"))
        findings, before = Finding[], deepcopy(net)
        text, warnings = to_dss(net; findings)      # the rating check still passes
        @test net == before
        @test occursin("s.1.4", text)
        finding = only(filter(f -> f.code == "W.EXPORT.DSS_NODE_ASSIGNED", findings))
        @test finding.severity == WARNING
        @test count(startswith("W.EXPORT.DSS_NODE_ASSIGNED: "), warnings) == 1
        record = BMOPFTools.JSON3.read(BMOPFTools.JSON3.write(BMOPFTools._finding_to_json(finding)), Dict{String,Any})
        @test record["detail"]["assigned"] == [
            Dict("bus" => b, "terminal" => "x1", "node" => 1, "reason" => "phase_not_shown") for b in ("e", "s")]

        # Named at one end, the phase is known at both.
        net = _dn_rename!(_dn_net(), Dict("e" => Dict("c" => "x1")), ("phase" => ["x1"],))
        map = BMOPFTools._dss_node_map(net)
        @test map.nodes["e"]["x1"] == 3
        @test isempty(map.assigned)
    end

    @testset "conductors that have no node of their own" begin
        # A second neutral and an earth conductor beside the neutral.
        for (label, role, reason) in (("n2", "neutral", "node_taken"), ("pe", "earth", "earth_conductor"))
            net = _dn_net()
            push!(net["terminal_conventions"][role], label)
            push!(net["bus"]["e"]["terminal_names"], label)
            get!(net, "shunt", Dict{String,Any}())["rod"] = Dict{String,Any}("bus" => "e", "terminal_map" => [label], "G_1_1" => 0.1, "B_1_1" => 0.0)
            map = BMOPFTools._dss_node_map(net)
            @test map.nodes["e"] == Dict("c" => 3, "n" => 4, label => 5)
            @test _dn_reasons(map) == Dict(("e", label) => (5, reason))
            text, warnings = to_dss(net; allow_unverified_ratings=true)
            @test occursin(r"bus1=e\.5\b", text)
            @test any(startswith("W.EXPORT.DSS_NODE_ASSIGNED: "), warnings)
        end
    end

    @testset "two names of one phase on a bus" begin
        net = _dn_net()
        push!(net["terminal_conventions"]["phase"], "3")
        push!(net["bus"]["e"]["terminal_names"], "3")
        map = BMOPFTools._dss_node_map(net)
        @test map.nodes["e"] == Dict("c" => 3, "n" => 4, "3" => 5)
        @test _dn_reasons(map) == Dict(("e", "3") => (5, "node_taken"))
    end

    @testset "a terminal called 0 is not earth" begin
        # OpenDSS node 0 is earth, which this terminal is not.
        net = _dn_rename!(_dn_net(), Dict("s" => Dict("n" => "0"), "e" => Dict("n" => "0")), ("neutral" => ["0"],))
        @test BMOPFTools._dss_node_map(net).nodes["e"] == Dict("c" => 3, "0" => 4)
        @test occursin("bus1=e.3.4 ", first(to_dss(net)))
    end

    @testset "the listed order of a bus does not count, its limits do" begin
        reversed = _dn_net()
        for bus in values(reversed["bus"])
            reverse!(bus["terminal_names"])
        end
        findings = Finding[]
        @test !isempty(first(to_dss(reversed; findings)))       # no override
        @test !any(f -> f.code == "W.EXPORT.DSS_RATING_UNVERIFIED", findings)
        # The phase order of a line's map is no such listing.
        crossed = _dn_net()
        reverse!(crossed["line"]["main"]["terminal_map_to"])
        @test "line.main.terminal_map_to" in
            [c["path"] for c in BMOPFTools._dss_rating_changes(_dn_net(), crossed)]

        # An OpenDSS deck has no bus limits, so two cases are compared directly. `n_ref`
        # has no entry. The pairs of a, b, c are ab, ac, bc, and of c, b, a: cb, ca, ba.
        limits = Dict("v_min" => [1.0, 2.0, 3.0], "v_max" => [4.0, 5.0, 6.0], "vpn_min" => [1.5, 2.5, 3.5],
            "vpn_max" => [4.5, 5.5, 6.5], "vpp_min" => [12.0, 13.0, 23.0], "vpp_max" => [112.0, 113.0, 123.0])
        limited = _dn_net()
        merge!(limited["bus"]["m"], deepcopy(limits))
        @test limited["bus"]["m"]["terminal_names"] == ["a", "b", "c", "n_ref"]
        paths(other) = [c["path"] for c in BMOPFTools._dss_rating_changes(limited, other)]
        other = deepcopy(limited)
        other["bus"]["m"]["terminal_names"] = ["n_ref", "c", "b", "a"]
        foreach(reverse!, (other["bus"]["m"][field] for field in keys(limits)))
        @test isempty(paths(other))

        for (field, values) in limits
            # Two limits exchanged, under either listing.
            for base in (limited, other)
                swapped = deepcopy(base)
                entries = swapped["bus"]["m"][field]
                entries[1], entries[2] = entries[2], entries[1]
                @test length(paths(swapped)) == 2
                @test all(startswith("bus.m.$field."), paths(swapped))
            end
            # The listing reversed, but not the limit.
            kept = deepcopy(other)
            kept["bus"]["m"][field] = values
            @test length(paths(kept)) == 2
            # An entry without a limit is not the same as one with a limit.
            open_entry = deepcopy(other)
            open_entry["bus"]["m"][field] = Any[open_entry["bus"]["m"][field]...]
            open_entry["bus"]["m"][field][1] = nothing
            @test length(paths(open_entry)) == 1
            # An array of another length is not by terminal: its listing still counts.
            short, moved = deepcopy(limited), deepcopy(other)
            short["bus"]["m"][field] = moved["bus"]["m"][field] = [1.0, 2.0]
            @test "bus.m.$field.terminal_names" in
                [c["path"] for c in BMOPFTools._dss_rating_changes(short, moved)]
        end
    end

    @testset "the rating check still refuses a lost limit" begin
        names = Dict("s" => Dict("c" => "x1"), "e" => Dict("c" => "x1"))
        for (kind, id, field, value) in (("bus", "e", "v_min", [220.0]), ("line", "s", "s_max", [1e4, 1e4]))
            net = _dn_rename!(_dn_net(), names, ("phase" => ["x1"],))
            net[kind][id][field] = value
            findings = Finding[]
            @test_throws ArgumentError to_dss(net; findings)
            refused = only(filter(f -> f.code == "W.EXPORT.DSS_RATING_UNVERIFIED", findings))
            @test [c["path"] for c in refused.detail["changes"]] == ["$kind.$id.$field"]
        end
        # A shunt with an admittance is a component; one without is not.
        net = _dn_net()
        get!(net, "shunt", Dict{String,Any}())["empty"] = Dict{String,Any}("bus" => "e", "terminal_map" => ["c"], "G_1_1" => 0.0, "B_1_1" => 0.0)
        @test !isempty(first(to_dss(net)))
        net["bus"]["e"]["perfectly_grounded_terminals"] = ["n"]
        @test occursin("bus1=e.3.0 ", first(to_dss(net; allow_unverified_ratings=true)))
    end
end

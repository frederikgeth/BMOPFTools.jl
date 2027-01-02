# The OpenDSS nodes that to_dss gives to the terminals of a case (issue #899).
#
# OpenDSS reads the original deck and the deck that to_dss writes after from_dss. Every
# node must come back under its own number, with the same system admittance matrix and
# the same voltage: a lateral on phase c stays on node 3 and a neutral on node 4. No node
# map is applied, so an exchange of two nodes fails.
# Runs inside the OpenDSS block of runtests.jl, after opendss_oracle_helpers.jl.

"""
Largest difference between entries of the two system admittance matrices, over the
largest entry. Both are assembled by OpenDSS. The exported deck states impedances that
were converted from percent or per length to ohms and back in double precision. Measured:
at most 3.7e-10 on the decks below (January 2027), a margin of 27. Moving the lateral of
the first deck to another phase changes entries by more than 1e3 times this bound, which
a test below checks.
"""
const TO_DSS_YBUS_RTOL = 1e-8

# A source of finite strength, so that the admittance of the network is not lost beside it.
_tn_deck(body; head="New Circuit.c basekv=0.4 pu=1 phases=3 bus1=src mvasc3=20 mvasc1=21", bases="0.4") = """
    Clear
    Set DefaultBaseFrequency=50
    $head
    $body
    Set voltagebases=[$bases]
    Calcvoltagebases
    Set tolerance=1e-10 maxiterations=200
    Solve
    """
_tn_load(name, bus, phases, kv, kw, kvar) =
    "New Load.$name bus1=$bus phases=$phases kv=$kv kw=$kw kvar=$kvar vminpu=0 vmaxpu=2"
const _TN_MAIN = """
    New Linecode.main nphases=4 units=km rmatrix=(0.4|0.05 0.42|0.05 0.06 0.44|0.05 0.07 0.05 0.5) xmatrix=(0.3|0.1 0.31|0.12 0.1 0.32|0.1 0.11 0.1 0.35) cmatrix=(0|0 0|0 0 0|0 0 0 0) normamps=200
    New Linecode.pair nphases=2 units=km rmatrix=(0.6|0.05 0.7) xmatrix=(0.3|0.1 0.33) cmatrix=(0|0 0) normamps=100
    New Line.main bus1=src.1.2.3.0 bus2=m.1.2.3.4 linecode=main length=0.2 units=km
    New Reactor.earth bus1=m.4 bus2=m.0 phases=1 R=2 X=0"""

const _TN_DECKS = [
    "phase-to-neutral lateral on c" => _tn_deck("""
        $_TN_MAIN
        New Line.lat bus1=m.3.4 bus2=e.3.4 linecode=pair length=0.1 units=km
        $(_tn_load("l", "e.3.4", 1, 0.23, 5, 1))"""),
    "two-phase lateral on b and c" => _tn_deck("""
        $_TN_MAIN
        New Line.lat bus1=m.2.3 bus2=e.2.3 linecode=pair length=0.1 units=km
        $(_tn_load("l", "e.2.3", 1, 0.4, 5, 1))
        $(_tn_load("k", "e.3.2", 1, 0.4, 2, 1))"""),
    "one-wire lateral with earth return" => _tn_deck("""
        $_TN_MAIN
        New Line.lat bus1=m.2 bus2=e.2 phases=1 r1=0.6 x1=0.3 r0=0.6 x0=0.3 c1=0 c0=0 length=0.1 units=km normamps=80
        $(_tn_load("l", "e.2", 1, 0.23, 5, 1))"""),
    "permuted nodes" => _tn_deck("""
        $_TN_MAIN
        New Line.p bus1=m.2.3.1.4 bus2=e.2.3.1.4 linecode=main length=0.1 units=km
        New Line.q bus1=e.4.3 bus2=f.4.3 linecode=pair length=0.1 units=km
        $(_tn_load("u", "e.3.1.2.4", 3, 0.4, 9, 3))
        $(_tn_load("v", "e.4.1", 1, 0.23, 4, 1))
        $(_tn_load("w", "f.3.4", 1, 0.23, 3, 1))"""),
    "a conductor that changes its node" => _tn_deck("""
        $_TN_MAIN
        New Line.p bus1=m.1.2.3.4 bus2=e.3.1.2.4 linecode=main length=0.1 units=km
        New Line.q bus1=e.3.4 bus2=f.2.4 linecode=pair length=0.1 units=km
        $(_tn_load("w", "f.2.4", 1, 0.23, 3, 1))"""),
    "every one-phase element on b or c" => _tn_deck("""
        $_TN_MAIN
        New Line.lat bus1=m.3.4 bus2=e.3.4 linecode=pair length=0.1 units=km
        New Line.two bus1=m.2.4 bus2=f.2.4 linecode=pair length=0.1 units=km
        New Line.sw bus1=f.2.4 bus2=g.2.4 phases=2 switch=yes r1=1e-4 x1=0 r0=1e-4 x0=0 c1=0 c0=0 length=1 units=m
        New Capacitor.q bus1=e.3.4 phases=1 kv=0.23 kvar=2
        New Generator.g bus1=g.2.4 phases=1 kv=$(0.4 / sqrt(3)) kw=2 kvar=0.5 model=1 vminpu=0 vmaxpu=2
        $(_tn_load("l", "e.3.4", 1, 0.23, 5, 1))"""),
    "three-wire delta with a two-phase delta load" => _tn_deck("""
        New Line.main bus1=src bus2=m phases=3 r1=0.4 x1=0.3 r0=0.8 x0=0.9 c1=0 c0=0 length=0.2 units=km normamps=200
        $(_tn_load("d", "m.3.1.2", 3, 0.4, 9, 3)) conn=delta
        $(_tn_load("o", "m.2.3.1", 2, 0.4, 4, 1)) conn=delta"""),
    "split-phase unit on phase c" => _tn_deck("""
        New Line.mv bus1=src bus2=m phases=3 r1=0.4 x1=0.3 r0=0.8 x0=0.9 c1=0 c0=0 length=2 units=km normamps=200
        New Line.tap bus1=m.3 bus2=h.3 phases=1 r1=0.6 x1=0.4 r0=0.6 x0=0.4 c1=0 c0=0 length=1 units=km normamps=60
        New Transformer.t phases=1 windings=3 buses=[h.3.0 s.1.0 s.0.2] conns=[wye wye wye] kvs=[7.2 0.12 0.12] kvas=[25 25 25] xhl=2.04 xht=2.04 xlt=1.36 %rs=[0.6 1.2 1.2] %imag=0 %noloadloss=0
        New Line.sv bus1=s.1.2 bus2=c.1.2 phases=2 rmatrix=(0.3|0.02 0.32) xmatrix=(0.1|0.03 0.11) cmatrix=(0|0 0) length=0.05 units=km normamps=150
        $(_tn_load("a", "c.1", 1, 0.12, 4, 1))
        $(_tn_load("b", "c.2", 1, 0.12, 1, 0.2))
        $(_tn_load("ab", "c.1.2", 1, 0.24, 3, 0.5))""";
        head="New Circuit.c basekv=12.47 pu=1 phases=3 bus1=src mvasc3=50 mvasc1=52", bases="12.47 0.208"),
    "single-phase unit on phase b with a neutral conductor" => _tn_deck("""
        New Line.mv bus1=src.1.2.3.0 bus2=m.1.2.3.4 phases=4 r1=0.4 x1=0.3 r0=0.8 x0=0.9 c1=0 c0=0 length=2 units=km normamps=200
        New Reactor.hg bus1=m.4 bus2=m.0 phases=1 R=5 X=0
        New Transformer.t phases=1 windings=2 buses=[m.2.4 s.2.4] conns=[wye wye] kvs=[7.2 0.24] kvas=[25 25] xhl=2 %rs=[0.6 0.6] %imag=0 %noloadloss=0
        New Reactor.lg bus1=s.4 bus2=s.0 phases=1 R=5 X=0
        $(_tn_load("a", "s.2.4", 1, 0.24, 4, 1))""";
        head="New Circuit.c basekv=12.47 pu=1 phases=3 bus1=src mvasc3=50 mvasc1=52", bases="12.47 0.415"),
]

function _tn_state(path)
    volts = _ods_volts(path)
    order = lowercase.(OpenDSSDirect.Circuit.YNodeOrder())
    return (; volts, order, Y=Matrix(OpenDSSDirect.YMatrix.getYsparse(false)))
end

# Largest entry difference over the largest entry, or Inf for other nodes.
function _tn_ybus_error(a, b)
    at = indexin(a.order, b.order)
    (length(a.order) == length(b.order) && !any(isnothing, at)) || return Inf
    return maximum(abs, a.Y - b.Y[at, at]) / maximum(abs, a.Y)
end

function _tn_check(dir, net, original)
    path = joinpath(dir, "exported.dss")
    findings = Finding[]
    to_dss(net, path; findings)         # refuses unless the re-import has the same terminals
    @test !any(f -> startswith(f.code, "W.EXPORT."), findings)
    exported = _tn_state(path)
    @test _tn_ybus_error(original, exported) <= TO_DSS_YBUS_RTOL
    comparison = compare_node_voltages(original.volts, exported.volts;
        atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL, extra=String[])
    @test voltage_comparison_ok(comparison)
    return read(path, String)
end

# `net` with terminals renamed by `rename(bus, label)`, and roles for the new labels.
function _tn_renamed(net, rename; neutral)
    out = deepcopy(net)
    names = Dict(id => Dict(t => rename(id, t) for t in bus["terminal_names"]) for (id, bus) in net["bus"])
    BMOPFTools._remap_terminal_maps!(out, names)
    for (id, bus) in out["bus"], field in ("terminal_names", "perfectly_grounded_terminals")
        haskey(bus, field) && (bus[field] = [names[id][t] for t in bus[field]])
        delete!(bus, "neutral_terminal")
    end
    used = unique(t for bus in values(out["bus"]) for t in bus["terminal_names"])
    out["terminal_conventions"] = Dict{String,Any}("phase" => sort!(setdiff(used, neutral)),
        "neutral" => sort!(intersect(used, neutral)), "earth" => String[])
    return out
end

@testset "to_dss nodes against OpenDSS" begin
    @testset "$label" for (label, deck) in _TN_DECKS
        mktempdir() do dir
            path = joinpath(dir, "original.dss")
            write(path, deck)
            original = _tn_state(path)
            net = _quiet(() -> from_dss(path))
            _tn_check(dir, net, original)

            # The order in which a bus lists its terminals has no meaning.
            reversed = deepcopy(net)
            foreach(bus -> reverse!(bus["terminal_names"]), values(reversed["bus"]))
            _tn_check(dir, reversed, original)

            @testset "other terminal names" begin
                # Names that say nothing: the source lists its phases in the order a, b, c.
                plain = Dict("a" => "red", "b" => "white", "c" => "blue", "n" => "mid", "n_ref" => "n_ref")
                _tn_check(dir, _tn_renamed(net, (_, t) -> plain[t]; neutral=["mid", "n_ref"]), original)
                iec = Dict("a" => "L1", "b" => "L2", "c" => "L3", "n" => "N", "n_ref" => "n_ref")
                _tn_check(dir, _tn_renamed(net, (_, t) -> iec[t]; neutral=["N", "n_ref"]), original)
                digits = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4", "n_ref" => "n_ref")
                _tn_check(dir, _tn_renamed(net, (_, t) -> digits[t]; neutral=["4", "n_ref"]), original)
            end
        end
    end

    @testset "numbering by position fails the comparison" begin
        # What PowerIO wrote before: the lateral [c, n] on nodes 1 and 2.
        mktempdir() do dir
            path = joinpath(dir, "original.dss")
            write(path, last(first(_TN_DECKS)))
            original = _tn_state(path)
            net = _quiet(() -> from_dss(path))
            text, _ = to_dss(net)
            @test occursin(r"bus1=e\.3\.4 phases=1 conn=wye", text)
            write(path, replace(text, "e.3.4" => "e.1.2"))
            @test _tn_ybus_error(original, _tn_state(path)) == Inf
            # The nodes of the wrong phase, under the right names.
            write(path, replace(text, "bus1=m.3.4" => "bus1=m.1.4"))
            @test _tn_ybus_error(original, _tn_state(path)) > 1e3 * TO_DSS_YBUS_RTOL
        end
    end

    @testset "the neutral may stand anywhere in a terminal map" begin
        # OpenDSS takes the last node as the neutral; BMOPF goes by the role. Unequal
        # phase powers show which phase has which.
        mktempdir() do dir
            path = joinpath(dir, "original.dss")
            write(path, _tn_deck("""
                $_TN_MAIN
                $(_tn_load("u_1", "m.1.4", 1, 0.23, 2, 0.5))
                $(_tn_load("u_2", "m.2.4", 1, 0.23, 4, 1))
                $(_tn_load("u_3", "m.3.4", 1, 0.23, 6, 2))
                $(_tn_load("s", "m.3.4", 1, 0.23, 3, 1))"""))
            original = _tn_state(path)
            net = _quiet(() -> from_dss(path))
            for k in 1:3
                delete!(net["load"], "u_$k")
            end
            net["load"]["u"] = Dict{String,Any}("bus" => "m", "configuration" => "WYE",
                "terminal_map" => ["n", "a", "b", "c"], "v_nom" => [230.0, 230.0, 230.0],
                "p_nom" => [2e3, 4e3, 6e3], "q_nom" => [0.5e3, 1e3, 2e3], "model" => "constant_power")
            net["load"]["s"]["terminal_map"] = ["n", "c"]
            net["bus"]["m"]["terminal_names"] = ["n", "c", "a", "b"]
            before = deepcopy(net)
            text, _ = to_dss(net; allow_unverified_ratings=true)
            @test net == before
            write(path, text)
            exported = _tn_state(path)
            @test _tn_ybus_error(original, exported) <= TO_DSS_YBUS_RTOL
            @test voltage_comparison_ok(compare_node_voltages(original.volts, exported.volts;
                atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL, extra=String[]))
        end
    end

    @testset "a name traced through the network" begin
        # Only the far end of the lateral has a name that says nothing.
        mktempdir() do dir
            path = joinpath(dir, "original.dss")
            write(path, last(first(_TN_DECKS)))
            original = _tn_state(path)
            net = _quiet(() -> from_dss(path))
            _tn_check(dir, _tn_renamed(net, (bus, t) -> bus == "e" && t == "c" ? "hot" : t;
                neutral=["n", "n_ref"]), original)
        end
    end

    @testset "inverters" begin
        # A PVSystem draws nothing in the system admittance matrix that the two decks share,
        # so the voltages and the nodes are compared. The control of the unit keeps the
        # export outside the domain of the rating check.
        for (nodes, kv) in (("2.4", 0.23), ("3.0", 0.23), ("3.1", 0.4))
            mktempdir() do dir
                path = joinpath(dir, "original.dss")
                write(path, _tn_deck("""
                    $_TN_MAIN
                    New PVSystem.pv bus1=m.$nodes phases=1 kv=$kv kVA=5 Pmpp=4 irradiance=1 pf=1 vminpu=0 vmaxpu=2
                    $(_tn_load("l", "m.3.4", 1, 0.23, 5, 1))"""))
                original = _ods_volts(path)
                text, _ = _quiet(() -> to_dss(from_dss(path); allow_unverified_ratings=true))
                @test occursin(Regex("bus1=m\\.$(replace(nodes, "." => "\\."))(?=\\s)"),
                    only(filter(contains(r"^New (PVSystem|Generator)\."), split(text, '\n'))))
                write(path, text)
                @test voltage_comparison_ok(compare_node_voltages(original, _ods_volts(path);
                    atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL, extra=String[]))
            end
        end
    end
end

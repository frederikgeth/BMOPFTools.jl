# Disabled OpenDSS equipment is left out by `from_dss`.
#
# OpenDSS is the reference: it solves a deck with a disabled element exactly as
# the deck without it. Each class is therefore checked twice. The import of the
# disabled deck must equal the import of the deck without the element, and
# `solve_pf` on it must give the voltages, and have the buses, OpenDSS reports
# for the disabled deck. The states expected for command and property
# combinations are OpenDSS's own `CktElement.Enabled()`.
#
# From 0.12.8 PowerIO resolves the state in deck order, and the import has to agree
# with OpenDSS on every deck here. Earlier releases leave some decks ambiguous;
# the sets below that depend on this say so with `_DE_RESOLVED`.
#
# Two things crash or stop OpenDSS and are avoided here: reading the currents of
# a disabled Vsource, and `Disable` on a class PowerIO cannot parse.

const _DE_FEEDER = """
    Clear
    Set DefaultBaseFrequency=50
    New Circuit.c basekv=0.4 pu=1 phases=3 bus1=src.1.2.3 mvasc3=20 mvasc1=20
    New Reactor.gnd phases=1 bus1=src.4 bus2=src.0 r=0.01 x=0
    New Linecode.lc nphases=4 basefreq=50 units=km rmatrix=(0.4|0.05 0.4|0.05 0.05 0.4|0.05 0.05 0.05 0.4) xmatrix=(0.3|0.1 0.3|0.1 0.1 0.3|0.1 0.1 0.1 0.3) cmatrix=(0|0 0|0 0 0|0 0 0 0)
    New Line.main bus1=src.1.2.3.4 bus2=lb.1.2.3.4 linecode=lc length=0.3 units=km
    New Load.l1 phases=1 bus1=lb.1.4 kv=0.23 kw=3 pf=0.95 vminpu=0.5 vmaxpu=1.5
    """
const _DE_SOLVE = """
    Set voltagebases=[0.4]
    Calcvoltagebases
    Set tolerance=1e-10 maxiterations=200
    """

_de_file(f, body, tail="") = mktempdir() do dir
    path = joinpath(dir, "deck.dss")
    write(path, _DE_FEEDER * body * "\n" * _DE_SOLVE * tail * "\nSolve\n")
    f(path)
end
_de_import(body, tail=""; findings=nothing) = _de_file(body, tail) do path
    Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
        from_dss(path; name="deck", findings)
    end
end
const _DE_RESOLVED = pkgversion(PowerIO) >= v"0.12.8"

# The network without the import's own record of what it did.
_de_model(net) = Dict(k => v for (k, v) in net if k != "_meta" && k != "meta")
_de_state(net) = get(net["_meta"], "opendss_equipment_state", nothing)
_de_names(net, key) = Set("$(e["class"]).$(e["name"])" for e in _de_state(net)[key])

function _de_opendss(body, tail="")
    _de_file(path -> OpenDSSDirect.dss("Redirect \"$path\""), body, tail)
    @test OpenDSSDirect.Solution.Converged()
    return Dict(zip(lowercase.(OpenDSSDirect.Circuit.AllNodeNames()),
                    OpenDSSDirect.Circuit.AllBusVolts()))
end
_de_enabled(element) = (OpenDSSDirect.Circuit.SetActiveElement(element);
                        OpenDSSDirect.CktElement.Enabled())

const _DE_NODE = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4")
_de_is_source_bus(id) = !startswith(id, "_pio_")

# Every class whose state `from_dss` works out, with a unit that moves the
# voltages by more than the tolerance when it is on.
const _DE_ELEMENTS = [
    "load" => "New Load.x phases=1 bus1=lb.2.4 kv=0.23 kw=6 pf=0.9 vminpu=0.5 vmaxpu=1.5",
    "load" => "New Load.x phases=1 bus1=lb.2.4 kv=0.23 kw=6 model=4 cvrwatts=1 cvrvars=2 vminpu=0.5 vmaxpu=1.5",
    "load" => "New Load.x phases=3 bus1=far kv=0.4 kw=6",
    "generator" => "New Generator.x phases=1 bus1=lb.2.4 kv=0.23 kw=4 pf=1 vminpu=0.5 vmaxpu=1.5",
    "pvsystem" => "New PVSystem.x phases=1 bus1=lb.2.4 kv=0.23 kva=5 pmpp=4 pf=1",
    "pvsystem" => "New PVSystem.x phases=3 bus1=lb kv=0.4 kva=5 pmpp=4 pf=1",
    "capacitor" => "New Capacitor.x phases=3 bus1=lb kv=0.4 kvar=5",
    "reactor" => "New Reactor.x phases=1 bus1=lb.4 bus2=lb.0 r=0.5 x=0",
    "reactor" => "New Reactor.x phases=3 bus1=lb kv=0.4 kvar=5",
    # Split into three single-phase records by PowerIO.
    "transformer" => "New Transformer.x phases=3 windings=2 buses=(lb.1.2.3.4 far.1.2.3.4) conns=(wye wye) kvs=(0.4 0.4) kvas=(50 50) xhl=4 %noloadloss=1 %imag=2",
    # A core loss makes a shunt record of its own on the far bus.
    "transformer" => "New Transformer.x phases=3 windings=2 buses=(lb.1.2.3 far.1.2.3.4) conns=(delta wye) kvs=(0.4 0.4) kvas=(50 50) xhl=4 %noloadloss=1 %imag=2",
    "transformer" => "New Transformer.x phases=1 windings=3 buses=(lb.1.4 far.1.0 far.0.2) conns=(wye wye wye) kvs=(0.23 0.12 0.12) kvas=(25 25 25) xhl=2 xht=3 xlt=2 %noloadloss=1",
    "transformer" => "New Transformer.x phases=3 windings=3 buses=(lb.1.2.3 far.1.2.3.4 far2.1.2.3.4) conns=(delta wye wye) kvs=(0.4 0.4 0.4) kvas=(50 50 50) xhl=4 xht=4 xlt=4 %noloadloss=1",
    "transformer" => "New Transformer.x phases=1 windings=2 buses=(lb.1.4 far.1.4) conns=(wye wye) kvs=(0.23 0.23) kvas=(50 50) xhl=1 %noloadloss=2 wdg=2 tap=1.05",
]

@testset "Disabled OpenDSS equipment" begin
    without = _de_import("")
    @test _de_state(without) === nothing

    @testset "$class $form: $(join(split(text, " ")[3:4], " "))" for (class, text) in _DE_ELEMENTS,
            (form, body, tail) in (("inline", "$text enabled=no", ""),
                                   ("Disable", text, "Disable $class.x"))
        findings = Finding[]
        net = _de_import(body, tail; findings)
        @test _de_model(net) == _de_model(without)
        @test _de_names(net, "excluded") == Set(["$class.x"])
        @test !isempty(only(_de_state(net)["excluded"])["records"])
        @test isempty(_de_state(net)["uncertain"])
        @test count(f -> f.code == "W.PROV.DSS_DISABLED_EXCLUDED", findings) == 1
        @test !any(f -> f.code == "W.PROV.DSS_STATE_UNCERTAIN", findings)

        V = _de_opendss(body, tail)
        @test Set(first.(split.(keys(V), "."))) == Set(filter(_de_is_source_bus, keys(net["bus"])))
    end

    @testset "voltages against OpenDSS, per_unit=$per_unit" for per_unit in (true, false)
        # All classes at once, half of them disabled by property and half by
        # command. With any one still active, a voltage is off by more than
        # the tolerance (checked below).
        rename(text, k) = replace(text, ".x " => ".x$k "; count=1)
        body = join((rename(t, k) * (isodd(k) ? " enabled=no" : "")
                     for (k, (_, t)) in enumerate(_DE_ELEMENTS)), "\n")
        tail = join(("Disable $c.x$k" for (k, (c, _)) in enumerate(_DE_ELEMENTS) if iseven(k)), "\n")
        V = _de_opendss(body, tail)
        r = solve_pf(_de_import(body, tail); per_unit, optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT)
        @test r["termination_status"] in SOLVED_STATUSES
        worst(U) = maximum(abs(complex(v["vr"], v["vi"]) - U["$b.$(_DE_NODE[t])"])
            for (b, ts) in r["bus"] if _de_is_source_bus(b) for (t, v) in ts if haskey(_DE_NODE, t))
        @test worst(V) < ORACLE_PF_ATOL_V
        # The same solution against OpenDSS with one unit left on.
        for k in (1, 4, 5, 7, 8)
            @test worst(_de_opendss(rename(_DE_ELEMENTS[k].second, k))) > ORACLE_PF_ATOL_V
        end
    end

    @testset "a bus that enabled equipment reaches stays" begin
        body = last(_DE_ELEMENTS[11]) * " enabled=no\nNew Load.far phases=1 bus1=far.1.4 kv=0.23 kw=2"
        net = _de_import(body)
        @test !haskey(net, "transformer")
        @test haskey(net["load"], "far")
        # The load uses nodes 1 and 4; nodes 2 and 3 existed only on the transformer.
        @test net["bus"]["far"]["terminal_names"] == ["a", "n"]
        @test _de_state(net)["removed_terminals"] == ["far.2", "far.3"]
        V = _de_opendss(body)
        @test Set(k for k in keys(V) if startswith(k, "far.")) == Set(["far.1", "far.4"])
        @test maximum(abs, (V["far.1"], V["far.4"])) < ORACLE_PF_ATOL_V
    end

    @testset "states as OpenDSS reads them" begin
        load = "New Load.x phases=1 bus1=lb.2.4 kv=0.23 kw=6"
        on(net) = haskey(net["load"], "x")
        for (body, tail) in (
                ("$load enabled=y", ""), ("$load enabled=True", ""), ("$load enabled=n", ""),
                ("$load enabled=False", ""), ("$load enabled=0", ""), ("$load enabled=1", ""),
                ("$load enabled=garbage", ""), (load, "DISABLE LOAD.X"), (load, "disable \"load.x\""),
                (load, "disable [load.x]"), (load, "disable object=load.x"), (load, "disable load.x load.l1"),
                (load, "disable load.x*"), (load, "disable x"), (load, "disable load.x\nenable load.x"),
                (load, "disable load.x\nenable load.*"), ("$load enabled=no", "disable load.x"),
                (replace(load, "kw=6" => "kw=0"), ""))
            net = _de_import(body, tail)
            _de_opendss(body, tail)
            @test on(net) == _de_enabled("Load.x")
            @test _de_state(net) === nothing || isempty(_de_state(net)["uncertain"])
        end
    end

    @testset "the import warns" begin
        _de_file("New Load.x phases=1 bus1=lb.2.4 kv=0.23 kw=6 enabled=yes", "disable load.x") do path
            excluded = (:warn, r"DSS_DISABLED_EXCLUDED.*load\.x")
            uncertain = (:warn, r"DSS_STATE_UNCERTAIN.*load\.x \(taken as disabled")
            if _DE_RESOLVED
                @test_logs excluded match_mode = :any from_dss(path)
            else
                @test_logs excluded uncertain match_mode = :any from_dss(path)
            end
        end
    end

    @testset "deck order: OpenDSS's state, or an assumed one with a warning" begin
        load = "New Load.x phases=1 bus1=lb.2.4 kv=0.23 kw=6"
        # Pairs of decks PowerIO before 0.12.8 describes identically. The assumption
        # matches OpenDSS for the first of each pair and not for the second.
        for (body, tail, matches) in (
                ("$load enabled=yes", "disable load.x", true),
                (load, "disable load.x\nedit load.x enabled=yes", false),
                ("$load enabled=no", "enable load.x", true),
                (load, "enable load.x\nedit load.x enabled=no", false),
                (load, "disable load.*", true),
                ("disable load.*\n$load", "", false))
            findings = Finding[]
            net = _de_import(body, tail; findings)
            _de_opendss(body, tail)
            agrees = haskey(get(net, "load", Dict()), "x") == _de_enabled("Load.x")
            if _DE_RESOLVED
                @test agrees
                # A wildcard reaches the feeder's own load as well.
                off = Set(filter(!_de_enabled, ["load.x", "load.l1"]))
                @test (_de_state(net) === nothing ? Set{String}() : _de_names(net, "excluded")) == off
                @test count(f -> f.code == "W.PROV.DSS_DISABLED_EXCLUDED", findings) == !isempty(off)
                @test !any(f -> f.code == "W.PROV.DSS_STATE_UNCERTAIN", findings)
                continue
            end
            @test agrees == matches
            @test "load.x" in _de_names(net, "uncertain")
            f = only(filter(f -> f.code == "W.PROV.DSS_STATE_UNCERTAIN", findings))
            @test any(e -> e["name"] == "x", f.detail["uncertain"])
        end
    end

    @testset "`like=` a disabled element" begin
        # OpenDSS does not copy the state. The output of PowerIO before 0.12.8 does
        # not say that the property came from the other element, so there the copy
        # is left out too.
        load = "New Load.x phases=1 bus1=lb.2.4 kv=0.23 kw=6 enabled=no"
        net = _de_import("$load\nNew Load.y like=x")
        _de_opendss("$load\nNew Load.y like=x")
        @test _de_enabled("Load.y")
        @test _de_names(net, "excluded") == Set(_DE_RESOLVED ? ["load.x"] : ["load.x", "load.y"])
        @test haskey(net["load"], "y") == _DE_RESOLVED
        stated = _de_import("$load\nNew Load.y like=x enabled=yes")
        @test _de_names(stated, "excluded") == Set(["load.x"])
        @test haskey(stated["load"], "y")
    end

    @testset "a unit between two buses, and a restated bus" begin
        # The import reports a disabled series unit of these classes from PowerIO
        # 0.12.8 on. It is no shunt, so it has no record name.
        if _DE_RESOLVED
            for (class, props, buses) in (("reactor", "phases=3 bus1=lb bus2=far r=0.1 x=0.1", ["far"]),
                                          ("reactor", "phases=1 bus1=lb.1 bus2=lb.2 r=1 x=1", String[]),
                                          ("capacitor", "phases=1 bus1=lb.1 bus2=lb.2 kv=0.4 kvar=1", String[]))
                net = _de_import("New $class.x $props enabled=no")
                @test _de_model(net) == _de_model(without)
                @test _de_names(net, "excluded") == Set(["$class.x"])
                @test isempty(only(_de_state(net)["excluded"])["records"])
                @test _de_state(net)["removed_buses"] == buses
            end
            # The nodes OpenDSS has only while the unit is enabled are the ones the
            # import lists as removed, for each way to write a bus.
            far = "New Load.far phases=1 bus1=far.1.4 kv=0.23 kw=2\n"
            for unit in ("Transformer.x phases=3 windings=2 wdg=1 bus=lb.1.2.3 conn=delta kv=0.4 kva=50 wdg=2 bus=far.1.2.3.4 conn=wye kv=0.4 kva=50 xhl=4",
                         "Load.x phases=3 bus1=far kv=0.4 kw=6", "Load.x bus1=far.02 phases=1 kv=0.23 kw=6",
                         "Load.x phases=1 bus1=q.2.0 kv=0.23 kw=6")
                net = _de_import(far * "New $unit enabled=no")
                state = _de_state(net)
                gone = setdiff(keys(_de_opendss(far * "New $unit")), keys(_de_opendss(far * "New $unit enabled=no")))
                @test Set(state["removed_terminals"]) == Set(filter(startswith("far."), gone))
                @test Set(state["removed_buses"]) == Set(first(split(n, ".")) for n in gone if !startswith(n, "far."))
            end
            # `like=` does not copy the bus, so the copy states none.
            net = _de_import("New Load.s phases=1 bus1=lb.2.4 kv=0.23 kw=6\nNew Load.x like=s\nDisable Load.x")
            @test isempty(_de_state(net)["removed_buses"])
        end
        # The bus stated last is the one the unit had; unwritten nodes are 1 to `phases`.
        body = "New Load.x phases=3 bus1=near kv=0.4 kw=6 enabled=no\nEdit Load.x bus1=far\n" *
            "New Load.far phases=1 bus1=far.1.4 kv=0.23 kw=2"
        net = _de_import(body)
        @test isempty(_de_state(net)["removed_buses"])
        @test issubset(["far.2", "far.3"], _de_state(net)["removed_terminals"])
        @test net["bus"]["far"]["terminal_names"] == ["a", "n"]
    end

    @testset "elements that share a record name" begin
        capacitor = "New Capacitor.x phases=3 bus1=lb kv=0.4 kvar=5"
        reactor = "New Reactor.x phases=1 bus1=lb.4 bus2=lb.0 r=0.5 x=0"
        shunt(net) = get(net["shunt"], "x", nothing)
        # PowerIO keeps one of the two; whichever it is, a disabled one is never
        # left in the network and a lost enabled one is reported.
        for (off, other) in (("capacitor", "reactor"), ("reactor", "capacitor"))
            net = _de_import("$capacitor\n$reactor", "Disable $off.x")
            @test _de_names(net, "excluded") == Set(["$off.x"])
            alone = _de_import(other == "reactor" ? reactor : capacitor)
            @test shunt(net) == shunt(alone) ||
                (shunt(net) === nothing && "$other.x" in _de_names(net, "uncertain"))
        end
        # A split unit `x` also writes `x_1`, the name of another unit.
        split_unit(e="") = "New Transformer.x phases=3 windings=2 buses=(lb.1.2.3.4 far.1.2.3.4) conns=(wye wye) kvs=(0.4 0.4) kvas=(50 50) xhl=4 $e"
        unit(bus, e="") = "New Transformer.x_1 phases=1 windings=2 buses=(lb.1.4 $bus.1.4) conns=(wye wye) kvs=(0.23 0.23) kvas=(50 50) xhl=4 $e"
        records(net) = get(get(net, "transformer", Dict()), "single_phase", Dict())
        net = _de_import(split_unit("enabled=no") * "\n" * unit("near"))
        @test all(r -> r["bus_to"] == "near", values(records(net)))
        @test haskey(records(net), "x_1") || "transformer.x_1" in _de_names(net, "uncertain")
        same_bus = _de_import(split_unit("enabled=no") * "\n" * unit("far"))
        @test collect(keys(records(same_bus))) == ["x_1"]
        @test _de_names(same_bus, "excluded") == Set(["transformer.x"])
        # Both units reach one bus, so before 0.12.8 the record `x_1` can be either's.
        @test _de_names(same_bus, "uncertain") == Set(_DE_RESOLVED ? [] : ["transformer.x"])
    end

    @testset "the record of the exclusion survives" begin
        body = "New Load.x phases=1 bus1=far.2.4 kv=0.23 kw=6 enabled=no"
        net = _de_import(body)
        mktempdir() do dir
            path = joinpath(dir, "net.json")
            write_bmopf(net, path)
            again = parse_bmopf(path)
            f = only(filter(f -> f.code == "W.PROV.DSS_DISABLED_EXCLUDED", analyze(again).findings))
            @test only(f.detail["excluded"])["name"] == "x"
            @test f.detail["removed_buses"] == ["far"]
        end
        # `enabled` is accounted for, and a field of an excluded element is no gap.
        mapping = net["_meta"]["powerio_source_mapping"]
        @test mapping["by_field"]["enabled"]["status"] == "mapped"
        @test mapping["blocking_unmapped_fields"] ==
            without["_meta"]["powerio_source_mapping"]["blocking_unmapped_fields"]
    end
end

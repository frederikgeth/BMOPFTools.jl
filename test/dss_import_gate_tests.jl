# The elements of an OpenDSS deck that from_dss cannot import, and the field
# classes of the source ledger (issue #899). No OpenDSS run is needed here;
# dss_import_gate_opendss_tests.jl has the comparisons.

@testset "Dropped OpenDSS elements block the import gate" begin
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    import_deck(body; findings=nothing) = mktempdir() do dir
        path = joinpath(dir, "deck.dss")
        write(path, """
            Clear
            New Circuit.c basekv=12.47 pu=1 phases=3 bus1=src
            New Linecode.lc nphases=4 units=km rmatrix=(0.4|0 0.4|0 0 0.4|0 0 0 0.4) xmatrix=(0.3|0 0.3|0 0 0.3|0 0 0 0.3) cmatrix=(0|0 0|0 0 0|0 0 0 0)
            New Line.l1 bus1=src.1.2.3.4 bus2=b1.1.2.3.4 linecode=lc length=1 units=km
            New Load.a bus1=b1.1.2.3 phases=3 kv=12.47 kw=100 kvar=20
            $body
            Solve
            """)
        quiet(() -> from_dss(path; name="deck", findings))
    end
    code = "E.PROV.DSS_ELEMENT_DROPPED"
    dropped(net) = net["_meta"]["powerio_source_mapping"]["blocking_dropped_elements"]
    records(net) = get(net["_meta"], "opendss_dropped_elements", [])

    @testset "each dropped element is named" begin
        for (body, name, buses) in (
                ("New Capacitor.ser bus1=b1 bus2=b2 phases=3 kvar=600 kv=12.47", "capacitor.ser", ["b1", "b2"]),
                ("New Capacitor.onenode bus1=b1.3 phases=1 kvar=50 kv=12.47 conn=delta", "capacitor.onenode", ["b1"]),
                ("New Isource.Inj bus1=B1 phases=3 amps=5", "isource.inj", ["b1"]),
                ("New Fault.f bus1=b1.1 phases=1 r=100", "fault.f", ["b1"]),
                ("New Reactor.rated bus1=b1 bus2=b3 kvar=30 kv=12.47", "reactor.rated", ["b1", "b3"]),
                ("New Transformer.twophase phases=2 windings=2 buses=(b1.1.2 b4.1.2) conns=(wye wye) kvs=(12.47 0.4) kvas=(100 100)",
                    "transformer.twophase", ["b1", "b4"]))
            @testset "$name" begin
                findings = Finding[]
                net = import_deck(body; findings)
                @test dropped(net) == [name]
                record = only(records(net))
                @test "$(record["class"]).$(record["name"])" == name
                @test record["buses"] == buses
                @test !isempty(record["reason"])
                finding = only(filter(f -> f.code == code, findings))
                @test finding.severity == ERROR
                @test occursin(name, finding.message)
                @test finding.detail["dropped"] == records(net)
            end
        end
    end

    @testset "a reactor that is no impedance to earth keeps its reason" begin
        for (body, part) in (
                ("New Reactor.x bus1=b1.4 phases=1 R=5", "`X`"),
                ("New Reactor.x bus1=b1.4 phases=1 R=5 X=1 Rp=10", "`rp`"),
                ("New Reactor.x bus1=b1.4 phases=1 R=5 X=1 normamps=10", "`normamps`"),
                ("New Reactor.x bus1=b1.4 phases=1 R=0 X=0", "zero"),
                ("New Reactor.x bus1=b1.1.2.3 phases=3 R=5 X=1 conn=delta", "conn=delta"),
                ("New Reactor.x bus1=b1.1.1 phases=2 R=5 X=1", "different nodes"),
                ("New Reactor.x bus1=b1.0 phases=1 R=5 X=1", "different nodes"),
                ("New Reactor.x bus1=b1.7 phases=1 R=5 X=1", "node 7"),
                ("New Reactor.x bus1=nowhere phases=1 R=5 X=1", "its bus"),
                ("New Capacitor.x bus1=b1.1.2.3 phases=3 kvar=60 kv=12.47\nNew Reactor.x bus1=b1.4 phases=1 R=5 X=1",
                    "shunt.x"))
            net = import_deck(body)
            @test dropped(net) == ["reactor.x"]
            @test occursin(part, only(records(net))["reason"])
        end
        # Node 5 of a bus with a wye load to node 0 is PowerIO's name for that
        # node 0 unless another element uses node 5.
        net = import_deck("New Load.w bus1=b1.1.2.3.0 phases=3 kv=12.47 kw=10\nNew Reactor.x bus1=b1.5 phases=1 R=5 X=1")
        @test dropped(net) == ["reactor.x"]
    end

    @testset "an element the deck may disable is reported" begin
        # The command comes first here, so OpenDSS has the source in service, but
        # PowerIO does not report the order.
        net = import_deck("New Isource.x bus1=b1 amps=5\nDisable Isource.x\nEdit Isource.x enabled=yes")
        @test dropped(net) == ["isource.x"]
    end

    @testset "data, meters and controls are not elements" begin
        findings = Finding[]
        net = import_deck("""
            New Loadshape.s npts=2 interval=1 mult=(1 0.5)
            New Monitor.m element=line.l1
            New EnergyMeter.e element=line.l1
            New Relay.r monitoredobj=line.l1
            New TCC_Curve.t npts=2 c_array=(1 2) t_array=(2 1)"""; findings)
        @test dropped(net) == String[]
        @test !haskey(net["_meta"], "opendss_dropped_elements")
        @test !any(f -> f.code == code, findings)
        # A class this package does not know counts as an element.
        @test !("newclass" in BMOPFTools._DSS_CLASSES_WITHOUT_CURRENT)
        untyped = [(; class="NewClass", name="x", props=[])]
        raw = Dict{String,Any}()
        BMOPFTools._import_dss_untyped_elements!(raw,
            (; data=(; untyped, commands=[], transformers=[])), [])
        @test only(raw["_meta"]["opendss_dropped_elements"])["class"] == "newclass"
    end

    @testset "a storage unit arrives as a fixed load and blocks" begin
        net = import_deck("New Storage.st bus1=b1 phases=3 kv=12.47 kwrated=10 kwhrated=20")
        mapping = net["_meta"]["powerio_source_mapping"]
        @test haskey(net["load"], "st")
        @test "dss_original_element" in mapping["blocking_unmapped_fields"]
        @test mapping["by_field"]["dss_original_element"]["unmapped_scopes"] == ["load:st"]
        @test dropped(net) == String[]
    end

    @testset "the record survives a saved case" begin
        net = import_deck("New Isource.x bus1=b1 amps=5\nNew Reactor.y bus1=b1.4 phases=1 R=5 X=1")
        again = mktempdir() do dir
            path = joinpath(dir, "net.json")
            write_bmopf(net, path)
            parse_bmopf(path)
        end
        @test records(again) == records(net)
        @test dropped(again) == ["isource.x"]
        @test again["shunt"] == net["shunt"]
        finding = only(filter(f -> f.code == code, analyze(again).findings))
        @test only(finding.detail["dropped"])["name"] == "x"
    end

    @testset "field classes" begin
        blocks(field, scopes...) = BMOPFTools._powerio_mapping_policy(field, collect(scopes)).blocking
        # An unknown field blocks, also one that resembles a known one.
        @test blocks("new_field", "line:l1")
        @test blocks("dss_new_field", "line:l1")
        # A field is classified for the element kind it was checked on.
        @test !blocks("dss_original_element", "line:_pio_reactor_x")
        @test blocks("dss_original_element", "load:st")
        @test blocks("dss_original_element", "line:_pio_reactor_x", "load:st")
        @test !blocks("class", "load:a") && blocks("class", "generator:g")
        # PowerIO names 100 elements per field. Its own bookkeeping fields stay
        # non-blocking beyond that, and fields that depend on the kind do not.
        @test !blocks("dss_source_length", "line:l1", "unknown:unattributed")
        @test blocks("class", "load:a", "unknown:unattributed")
        for field in ("enabled", "cuf", "numsteps", "states", "xfkva", "allocationfactor")
            policy = BMOPFTools._powerio_mapping_policy(field, ["load:a"])
            @test policy.blocking && policy.impact == "physical_or_operating_point"
        end
    end
end

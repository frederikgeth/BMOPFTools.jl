# The import gate of from_dss: which losses block, and which elements of a deck
# do not reach the network (issue #899).
#
# OpenDSS is the reference for both halves. A field may be non-blocking only if
# the OpenDSS voltages do not depend on it, or if the imported network, solved
# by solve_pf, gives the OpenDSS voltages of a deck that sets it. A reactor
# without bus2 is checked against the admittance OpenDSS builds for it.
# Runs inside the OpenDSS block of runtests.jl, after opendss_oracle_helpers.jl.

# A four-wire LV feeder behind a delta-wye unit. The keywords add properties to one
# of its elements, and `body` adds elements.
_ig_deck(body=""; source="", transformer="", load="", frequency=60) = """
    Clear
    Set DefaultBaseFrequency=$frequency
    New Circuit.c basekv=12.47 pu=1 phases=3 bus1=src puZ1=[0.01 0.05] puZ0=[0.01 0.05] $source
    New Transformer.t phases=3 windings=2 buses=[src lv.1.2.3.4] conns=[delta wye] kvs=[12.47 0.4] kvas=[500 500] xhl=5 %rs=[0.5 0.5] ppm_antifloat=0 $transformer
    New Linecode.lc nphases=4 units=km rmatrix=(0.4|0.05 0.4|0.05 0.05 0.4|0.05 0.05 0.05 0.4) xmatrix=(0.3|0.1 0.3|0.1 0.1 0.3|0.1 0.1 0.1 0.3) cmatrix=(0|0 0|0 0 0|0 0 0 0)
    New Reactor.star phases=1 bus1=lv.4 bus2=lv.0 R=0.1 X=0
    New Line.main bus1=lv.1.2.3.4 bus2=lb.1.2.3.4 linecode=lc length=0.3 units=km
    New Load.l1 phases=1 bus1=lb.1.4 kv=0.23 kw=6 kvar=2 vminpu=0 vmaxpu=2 $load
    New Load.l2 phases=3 bus1=lb.1.2.3.4 kv=0.4 kw=9 kvar=3 vminpu=0 vmaxpu=2
    $body
    Set voltagebases=[12.47 0.4]
    Calcvoltagebases
    Set tolerance=1e-10 maxiterations=200
    Solve
    """

const _IG_NODE = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4")

_ig_file(f, deck) = mktempdir() do dir
    path = joinpath(dir, "deck.dss")
    write(path, deck)
    f(path)
end
_ig_import(deck; findings=nothing) = _ig_file(deck) do path
    Base.CoreLogging.with_logger(() -> from_dss(path; name="deck", findings),
                                 Base.CoreLogging.NullLogger())
end
_ig_opendss(deck) = _ig_file(_ods_volts, deck)
_ig_mapping(net) = net["_meta"]["powerio_source_mapping"]
_ig_dropped(net) = _ig_mapping(net)["blocking_dropped_elements"]

# The solved import has every node of OpenDSS, at the same voltage.
function _ig_matches_opendss(net, volts)
    res = solve_pf(net; optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT)
    solved = Dict{String,ComplexF64}(
        "$bus.$(get(_IG_NODE, t, t))" => complex(v["vr"], v["vi"])
        for (bus, terminals) in res["bus"] for (t, v) in terminals)
    return res["termination_status"] in SOLVED_STATUSES && voltage_comparison_ok(
        compare_node_voltages(volts, solved; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL))
end

@testset "Import gate against OpenDSS" begin
    plain = _ig_opendss(_ig_deck())

    @testset "a clean deck has an empty gate" begin
        for name in ("pf_1ph_line", "pf_3ph_line", "pf_cap_wye", "pf_cap_delta", "pf_dy_xfmr")
            net = Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
                from_dss(joinpath(_PF_CMP_DIR, "$name.dss"))
            end
            @test _ig_mapping(net)["blocking_unmapped_fields"] == String[]
            @test _ig_dropped(net) == String[]
            @test !haskey(net["_meta"], "opendss_dropped_elements")
        end
    end

    @testset "fields OpenDSS does not read in a snapshot do not block" begin
        # Values far from the defaults, so that a field that did act would show.
        load = "class=3 numcust=7 relweight=5 spectrum=default %seriesrl=10 puxharm=0.4 xrharm=2"
        transformer = "sub=y subname=s bank=bk faultrate=0.5"
        bank = "New Capacitor.bank bus1=lb.1.2.3 phases=3 kv=0.4 kvar=6"
        reliability = "faultrate=0.9 pctperm=80 repair=9"
        deck = _ig_deck("$bank $reliability"; load, transformer)
        volts = _ig_opendss(deck)
        reference = _ig_opendss(_ig_deck(bank))
        @test maximum(abs(volts[k] - reference[k]) for k in keys(reference)) == 0
        net = _ig_import(deck)
        mapping = _ig_mapping(net)
        @test mapping["blocking_unmapped_fields"] == String[]
        for field in ("class", "numcust", "relweight", "spectrum", "%seriesrl", "puxharm", "xrharm",
                      "sub", "subname", "bank", "faultrate", "pctperm", "repair")
            @test field in mapping["unmapped_fields"]
            @test mapping["by_field"][field]["reason"] != "source_field_has_no_classified_BMOPF_mapping"
        end
        @test _ig_matches_opendss(net, volts)
    end

    @testset "fields whose effect the network holds do not block" begin
        # Lengths with and without units, a switch flag, a series reactor and a
        # per-unit source impedance on a stated base.
        body = """
            New Line.miles bus1=lb.1.2.3.4 bus2=m.1.2.3.4 linecode=lc length=0.1 units=mi
            New Line.nounits bus1=m.1.2.3 bus2=u.1.2.3 r1=0.02 x1=0.01 r0=0.05 x0=0.03 c1=0 c0=0 length=3
            New Line.flag bus1=u.1.2.3 bus2=w.1.2.3 switch=yes
            New Reactor.ser bus1=w.1.2.3 bus2=s.1.2.3 phases=3 R=0.05 X=0.1
            New Load.far phases=3 bus1=s.1.2.3 conn=delta kv=0.4 kw=9 kvar=3 vminpu=0 vmaxpu=2
            """
        deck = _ig_deck(body; source="basemva=20")
        net = _ig_import(deck)
        mapping = _ig_mapping(net)
        @test mapping["blocking_unmapped_fields"] == String[]
        for field in ("basemva", "nominal_phase_kv", "dss_flattened_properties", "dss_source_length",
                      "dss_source_units", "dss_switch", "dss_original_element")
            @test field in mapping["unmapped_fields"]
            @test mapping["by_field"][field]["impact"] == "representational"
        end
        volts = _ig_opendss(deck)
        @test _ig_matches_opendss(net, volts)
        # The source base acts in OpenDSS, so agreement above is informative.
        @test !_ig_matches_opendss(net, _ig_opendss(_ig_deck(body; source="basemva=1")))
    end

    @testset "losses that change the circuit block" begin
        cases = (
            ("cuf", "New Capacitor.x bus1=lb.1.2.3 phases=3 kv=0.4 cuf=500", ("cuf",)),
            ("steps", "New Capacitor.x bus1=lb.1.2.3 phases=3 kv=0.4 kvar=[6 6] numsteps=2 states=[1 0]",
                ("numsteps", "states", "kvar")),
            ("xfkva", "New Load.x bus1=lb.1.2.3 phases=3 kv=0.4 xfkva=50 allocationfactor=0.5 pf=0.9 vminpu=0 vmaxpu=2",
                ("xfkva", "allocationfactor")))
        for (label, body, fields) in cases
            @testset "$label" begin
                deck = _ig_deck(body)
                net = _ig_import(deck)
                @test issubset(fields, _ig_mapping(net)["blocking_unmapped_fields"])
                @test _ig_dropped(net) == String[]
                # The import does solve another circuit than the deck.
                @test !_ig_matches_opendss(net, _ig_opendss(deck))
            end
        end
    end

    @testset "the rating of a shunt is checked against its susceptance" begin
        for body in ("New Capacitor.x bus1=lb.1.2.3 phases=3 kv=0.4 kvar=6",
                     "New Capacitor.x bus1=lb.1.2.3 phases=3 kv=0.4 kvar=6 conn=delta",
                     "New Capacitor.x bus1=lb.1.2 phases=2 kv=0.4 kvar=6",
                     "New Capacitor.x bus1=lb.2 phases=1 kv=0.23 kvar=6",
                     "New Capacitor.x bus1=lb.1.2.3 bus2=lb.4.4.4 phases=3 kv=0.4 kvar=6",
                     "New Reactor.x bus1=lb.1.2.3 phases=3 kv=0.4 kvar=6")
            deck = _ig_deck(body)
            net = _ig_import(deck)
            @test _ig_mapping(net)["blocking_unmapped_fields"] == String[]
            @test _ig_matches_opendss(net, _ig_opendss(deck))
        end
        # A susceptance that is not the one of the rating is no mapping.
        item = (; name="x", b=[[1.0]], extras=Dict("kv" => "0.2", "kvar" => 4, "phases" => "1"))
        rated(b) = BMOPFTools._dss_shunt_has_rated_admittance(item,
            Dict{String,Any}("terminal_map" => ["a"], "B_1_1" => b))
        @test rated(0.1) && rated(-0.1)          # 4 kvar at 200 V, capacitor or reactor
        @test !rated(0.3) && !rated(0.0)
        @test !BMOPFTools._dss_shunt_has_rated_admittance(item, nothing)
        @test !BMOPFTools._dss_shunt_has_rated_admittance(item, Dict{String,Any}("terminal_map" => ["a"]))
    end

    @testset "a reactor without bus2 is an impedance to earth" begin
        for (label, body, frequency, nodes) in (
                ("neutral", "New Reactor.x bus1=lb.4 phases=1 R=5 X=1", 60, ["4"]),
                ("50 Hz", "New Reactor.x bus1=lb.4 phases=1 R=5 X=1", 50, ["4"]),
                ("X alone", "New Reactor.x bus1=lb.2 phases=1 X=4", 60, ["2"]),
                ("X = 0", "New Reactor.x bus1=lb.2 phases=1 R=4 X=0", 60, ["2"]),
                ("bare bus", "New Reactor.x bus1=lb phases=3 R=4 X=3", 60, ["1", "2", "3"]),
                ("default phases", "New Reactor.x bus1=LB R=4 X=3", 60, ["1", "2", "3"]),
                ("some nodes stated", "New Reactor.x bus1=lb.2.1 phases=3 R=4 X=3", 60, ["2", "1", "3"]),
                ("more nodes than phases", "New Reactor.x bus1=lb.3.1 phases=1 R=4 X=3", 60, ["3"]),
                ("edited", "New Reactor.x bus1=lb.1 phases=1 R=9 X=9\nEdit Reactor.x R=4 X=3", 60, ["1"]),
                ("empty bus2", "New Reactor.x bus1=lb.3 phases=1 R=4 X=3 bus2=", 60, ["3"]))
            @testset "$label" begin
                deck = _ig_deck(body; frequency)
                volts = _ig_opendss(deck)
                OpenDSSDirect.Circuit.SetActiveElement("Reactor.x")
                element = OpenDSSDirect.CktElement
                @test string.(element.NodeOrder()) == [nodes; fill("0", length(nodes))]
                Y = element.YPrim()
                net = _ig_import(deck)
                record = net["shunt"]["x"]
                @test record["bus"] == "lb"
                @test [_IG_NODE[t] for t in record["terminal_map"]] == nodes
                n = length(nodes)
                @test [complex(record["G_$(i)_$j"], record["B_$(i)_$j"]) for i in 1:n, j in 1:n] ≈
                      Y[1:n, 1:n] rtol=RTOL_IDENTITY
                @test _ig_matches_opendss(net, volts)
                @test _ig_dropped(net) == String[]
                @test _ig_mapping(net)["blocking_unmapped_fields"] == String[]
                repair = only(r for r in net["_meta"]["powerio_intake_repairs"]
                              if r["rule"] == "dss_reactor_without_bus2_is_an_impedance_to_earth")
                @test repair["component"] == "shunt.x" && repair["source"] == "reactor.x"
            end
        end
        # The reactor changes the neutral voltage, so the comparison sees it.
        earthed = _ig_deck("New Reactor.x bus1=lb.4 phases=1 R=0.1 X=0")
        @test !_ig_matches_opendss(_ig_import(_ig_deck()), _ig_opendss(earthed))
        # Without X, OpenDSS derives it from its default kvar: 12.47² kV² / 100 kvar.
        _ig_opendss(_ig_deck("New Reactor.x bus1=lb.4 phases=1 R=5"))
        OpenDSSDirect.Circuit.SetActiveElement("Reactor.x")
        @test inv(OpenDSSDirect.CktElement.YPrim()[1, 1]) ≈ complex(5, 1555.009) rtol=RTOL_IDENTITY
    end

    @testset "a disabled element is no loss" begin
        # OpenDSS solves each deck as the plain one.
        for body in ("New Isource.x bus1=lb.1.2.3 phases=3 amps=5 enabled=no",
                     "New Isource.x bus1=lb.1.2.3 phases=3 amps=5\nDisable Isource.x",
                     "New Reactor.x bus1=lb.4 phases=1 R=5 X=1 enabled=no",
                     "New Reactor.x bus1=lb.4 phases=1 R=5 X=1\nDisable Reactor.x",
                     "New Capacitor.x bus1=lb.1.2.3 bus2=lb.2.3.1 phases=3 kv=0.4 kvar=6 enabled=no")
            deck = _ig_deck(body)
            volts = _ig_opendss(deck)
            @test all(isapprox(volts[k], plain[k]; atol=ORACLE_PF_ATOL_V, rtol=RTOL_IDENTITY) for k in keys(plain))
            net = _ig_import(deck)
            @test _ig_dropped(net) == String[]
            @test !haskey(get(net, "shunt", Dict()), "x")
        end
    end
end

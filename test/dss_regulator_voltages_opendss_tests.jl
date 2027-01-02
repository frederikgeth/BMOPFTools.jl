# The rated voltage that to_dss gives a regulator, which has none in the case.
#
# OpenDSS adds to each winding an admittance to earth in proportion to kVA/kV²
# (`ppm_antifloat`). PowerIO writes a regulator without a known voltage at 1 V, where that
# admittance is a large load. OpenDSS reads the original deck and the deck that to_dss
# writes after from_dss, and the ratings are compared with those of the original deck.
# Runs inside the OpenDSS block of runtests.jl, after to_dss_nodes_opendss_tests.jl.

"""
Written rating of a regulator against the one in the original deck, relative. The export
writes the nominal voltage of the case, 4.16 kV/√3 = 2.4018 kV or 7.2/12.47 of a source
voltage, where a deck says 2.4 kV. That rounding is at most 7.4e-4 in the decks below, so
the bound is twice as wide. The factor √3 between a coil to neutral and one between two
phases is far outside it.
"""
const DSS_REGULATOR_KV_RTOL = 1.5e-3

# A source of finite strength: from_dss puts the ideal source on a bus of its own.
const _DR_MV = "New Circuit.c basekv=4.16 pu=1.02 phases=3 bus1=src mvasc3=200 mvasc1=210"
const _DR_HV = "New Circuit.c basekv=12.47 pu=1 phases=3 bus1=hv mvasc3=200 mvasc1=210"
_dr_regulator(name, from, to; kv=2.4, tap=1.05) = """
    New Transformer.$name phases=1 windings=2 buses=[$from $to] conns=[wye wye] kvs=[$kv $kv] kvas=[500 500] xhl=1 %rs=[0.5 0.5] taps=[1 $tap] %imag=0 %noloadloss=0
    New RegControl.$(name)_control transformer=$name winding=2 vreg=120 band=2 ptratio=20 maxtapchange=0"""
_dr_unit(buses, conns, kvs; phases=1) =
    "New Transformer.t phases=$phases windings=2 buses=[$buses] conns=[$conns] kvs=[$kvs] kvas=[2000 2000] xhl=5 %imag=0 %noloadloss=0"
_dr_line(name, from, to, phases) =
    "New Line.$name bus1=$from bus2=$to phases=$phases r1=0.3 x1=0.2 r0=0.5 x0=0.6 c1=0 c0=0 length=0.5 units=km"
_dr_deck(head, body...) = _tn_deck(join(body, "\n"); head, bases="12.47 4.16 0.208")

# Each deck with the rated kV of its regulators.
const _DR_DECKS = [
    ("behind the source impedance", Dict("g" => 2.4), _dr_deck(_DR_MV,
        _dr_regulator("g", "src.1.0", "b.1.0"), _tn_load("l", "b.1.0", 1, 2.4, 300, 75))),
    ("with a generator beside it", Dict("g" => 2.4), _dr_deck(_DR_MV,
        _dr_regulator("g", "src.1.0", "b.1.0"), _tn_load("l", "b.1.0", 1, 2.4, 300, 75),
        "New Generator.x bus1=b.1.0 phases=1 kv=2.4 kw=100 kvar=10 model=1 vminpu=0 vmaxpu=2")),
    ("two in series", Dict("g" => 2.4, "h" => 2.4), _dr_deck(_DR_MV,
        _dr_regulator("g", "src.2.0", "b.2.0"), _dr_line("z", "b.2", "c.2", 1),
        _dr_regulator("h", "c.2.0", "d.2.0"; tap=0.98), _tn_load("l", "d.2.0", 1, 2.4, 300, 75))),
    ("two between phases, in open delta", Dict("g" => 4.16, "h" => 4.16), _dr_deck(_DR_MV,
        _dr_regulator("g", "src.1.2", "b.1.2"; kv=4.16), _dr_regulator("h", "src.3.2", "b.3.2"; kv=4.16),
        "New Line.s bus1=src.2 bus2=b.2 phases=1 r1=1e-3 x1=0 r0=1e-3 x0=0 c1=0 c0=0 length=1",
        _tn_load("l", "b.1.2", 1, 4.16, 300, 75), _tn_load("m", "b.3.2", 1, 4.16, 200, 50))),
    ("behind a delta-wye transformer", Dict("g" => 2.4), _dr_deck(_DR_HV,
        _dr_unit("hv s", "delta wye", "12.47 4.16"; phases=3),
        _dr_regulator("g", "s.3.0", "b.3.0"), _tn_load("l", "b.3.0", 1, 2.4, 300, 75))),
    ("behind a single-phase transformer", Dict("g" => 2.4), _dr_deck(_DR_HV,
        _dr_unit("hv.2.0 s.2.0", "wye wye", "7.2 2.4"),
        _dr_regulator("g", "s.2.0", "b.2.0"), _tn_load("l", "b.2.0", 1, 2.4, 300, 75))),
    ("behind an isolating SWER transformer", Dict("g" => 12.7), _dr_deck(_DR_HV,
        _dr_unit("hv.1.2 s.1.0", "wye wye", "12.47 12.7"),
        _dr_regulator("g", "s.1.0", "b.1.0"; kv=12.7), _tn_load("l", "b.1.0", 1, 12.7, 100, 25))),
    ("on one leg of a split-phase service", Dict("g" => 0.12), _dr_deck(_DR_HV,
        "New Transformer.t phases=1 windings=3 buses=[hv.1.0 s.1.0 s.0.2] conns=[wye wye wye] kvs=[7.2 0.12 0.12] kvas=[50 50 50] xhl=2.04 xht=2.04 xlt=1.36 %rs=[0.6 1.2 1.2] %imag=0 %noloadloss=0",
        _dr_regulator("g", "s.1.0", "b.1.0"; kv=0.12), _tn_load("l", "b.1.0", 1, 0.12, 5, 1))),
]

# The two rated kV of every regulator in `names`, as OpenDSS reads the active circuit.
function _dr_ratings(names)
    map(collect(names)) do name
        OpenDSSDirect.Transformers.Name(name)
        name => map((1.0, 2.0)) do w
            OpenDSSDirect.Transformers.Wdg(w)
            OpenDSSDirect.Transformers.kV()
        end
    end |> Dict
end

_dr_same_volts(a, b) = voltage_comparison_ok(compare_node_voltages(a, b;
    atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL, extra=String[]))

# `text` with the regulator `name` rated at 1 V: what PowerIO writes without a voltage.
# The impedances in ohms stay as they are.
function _dr_rated_one_volt(text, name)
    pattern = Regex("(New Transformer\\.$name .*)kvs=\\((\\S+), \\S+\\)(.*)%Rs=\\((\\S+), (\\S+)\\)(.*)xhl=(\\S+)")
    m = match(pattern, text)
    k = (1000 * parse(Float64, m[2]))^2
    scaled(i) = k * parse(Float64, m[i])
    return replace(text, pattern => "$(m[1])kvs=(0.001, 0.001)$(m[3])%Rs=($(scaled(4)), $(scaled(5)))$(m[6])xhl=$(scaled(7))")
end

_dr_refused(findings) = only(filter(f -> f.code == "W.EXPORT.DSS_VOLTAGE_UNDETERMINED", findings)).detail["units"]

@testset "Regulator rated voltage against OpenDSS through to_dss" begin
    @testset "$label" for (label, rated, deck) in _DR_DECKS
        mktempdir() do dir
            path, exported = joinpath(dir, "original.dss"), joinpath(dir, "exported.dss")
            write(path, deck)
            original = _ods_volts(path)
            net = _quiet(() -> from_dss(path))
            @test Set(keys(net["transformer"]["single_phase_autotransformer"])) == Set(keys(rated))
            before = deepcopy(net)
            findings = Finding[]
            text, warnings = to_dss(net; allow_unverified_ratings=true, findings)
            @test net == before
            # Nothing was defaulted, and the voltage that the package stated is not reported
            # as a bound that got lost.
            @test !any(f -> f.code in ("READ.BMOPF.VALUE_DEFAULTED", "READ.BMOPF.SEMANTIC_INVALID",
                "W.EXPORT.DSS_VOLTAGE_UNDETERMINED"), findings)
            @test !any(startswith("EMIT.DSS.FIELD_DROPPED: bus "), warnings)
            write(exported, text)
            @test _dr_same_volts(original, _ods_volts(exported))
            for (name, kvs) in _dr_ratings(keys(rated)), kv in kvs
                @test kv ≈ rated[name] rtol=DSS_REGULATOR_KV_RTOL
            end
            # At 1 V the comparison fails.
            write(exported, _dr_rated_one_volt(text, "g"))
            @test !_dr_same_volts(original, _ods_volts(exported))
        end
    end

    @testset "the lone regulator fixture" begin
        path = joinpath(@__DIR__, "data", "regulator_bonds", "lone_regulator.dss")
        original = _ods_volts(path)
        net = _quiet(() -> from_dss(path))
        mktempdir() do dir
            exported = joinpath(dir, "exported.dss")
            to_dss(net, exported; allow_unverified_ratings=true)
            volts = _ods_volts(exported)
            @test _dr_ratings(["reg"])["reg"] == (2.4, 2.4)
            shared = filter(p -> haskey(original, first(p)), volts)     # without the nodes of the source equivalent
            @test _dr_same_volts(original, shared)
            native = _bmopf_volts_pf(net)
            @test _dr_same_volts(original, Dict(k => native[replace(k, r"\.1$" => ".a")] for k in keys(original)))
        end
    end
end

@testset "A regulator without a determined voltage is not exported" begin
    refused = [
        # One phase of an unearthed delta to earth: nothing sets that voltage.
        "floating_service" => _dr_deck(_DR_HV, _dr_unit("hv s", "wye delta", "12.47 4.16"; phases=3),
            _dr_regulator("g", "s.1.0", "b.1.0"), _tn_load("l", "b.1.0", 1, 2.4, 300, 75)),
        "conflicting_levels" => _dr_deck(_DR_MV, _dr_line("y", "src", "e", 3),
            "New Vsource.z bus1=e basekv=12.47 pu=1 phases=3 mvasc3=200 mvasc1=210",
            _dr_regulator("g", "src.1.0", "b.1.0"), _tn_load("l", "b.1.0", 1, 2.4, 300, 75)),
    ]
    @testset "$reason" for (reason, deck) in refused
        mktempdir() do dir
            path, exported = joinpath(dir, "original.dss"), joinpath(dir, "new", "exported.dss")
            write(path, deck)
            _ods_volts(path)            # OpenDSS solves the deck, so the refusal is not for a bad one
            net = _quiet(() -> from_dss(path))
            for allow_unverified_ratings in (false, true)
                findings = Finding[]
                @test_throws "W.EXPORT.DSS_VOLTAGE_UNDETERMINED" to_dss(net, exported; allow_unverified_ratings, findings)
                @test _dr_refused(findings) == [Dict("subtype" => "single_phase_autotransformer", "id" => "g", "reason" => reason)]
            end
            @test !ispath(dirname(exported))
        end
    end

    @testset "a unit that nothing feeds is reported" begin
        # It is at 0 V whatever its rating, so the rest of the deck is right.
        mktempdir() do dir
            path, exported = joinpath(dir, "original.dss"), joinpath(dir, "exported.dss")
            write(path, _dr_deck(_DR_MV, _dr_line("y", "src", "e", 3), _tn_load("k", "e", 3, 4.16, 300, 75),
                _dr_regulator("g", "q.1.0", "b.1.0"), _tn_load("l", "b.1.0", 1, 2.4, 300, 75)))
            original = _ods_volts(path)
            findings = Finding[]
            warnings = to_dss(_quiet(() -> from_dss(path)), exported; allow_unverified_ratings=true, findings)
            @test only(_dr_refused(findings))["reason"] == "no_supply"
            @test count(startswith("W.EXPORT.DSS_VOLTAGE_UNDETERMINED: "), warnings) == 1
            @test _dr_same_volts(original, _ods_volts(exported))
        end
    end
end

# OpenDSS properties whose effect depends on the order in which the deck states them, or
# that PowerIO carries over with another value: capacitor steps and capacitance, the
# allocated power and neutral impedance of a load, the reactive limits of a generator,
# and the voltage band of a load (issue #899).
#
# OpenDSS is the reference: the primitive admittance of the element, the power it gives a
# load, and the node voltages of the feeder. Runs after dss_import_gate_opendss_tests.jl,
# whose feeder and helpers it uses.

_op_repairs(net, rule) =
    filter(r -> r["rule"] == rule, get(net["_meta"], "powerio_intake_repairs", []))
_op_blocking(net) = _ig_mapping(net)["blocking_unmapped_fields"]

# PowerIO keeps the order of a load's properties from 0.12.8.
const _OP_LOAD_ORDER = pkgversion(PowerIO) >= v"0.12.8"

"""
Relative agreement of an active or reactive load power with the value OpenDSS reports. It
stores the power factor, from which both tools derive the reactive power, in double
precision, so only rounding in `tan(acos(pf))` separates them.
"""
const _OP_LOAD_POWER_RTOL = 1e-9

"""
Relative agreement of the neutral admittance read as the difference of two primitive
matrices. Each entry holds the load admittance as well, which leaves about ten digits.
"""
const _OP_NEUTRAL_RTOL = 1e-6

function _op_capacitor_admittance()
    OpenDSSDirect.Circuit.SetActiveElement("Capacitor.x")
    return Matrix(OpenDSSDirect.CktElement.YPrim())
end

_op_shunt_admittance(record, n) =
    [complex(record["G_$(i)_$j"], record["B_$(i)_$j"]) for i in 1:n, j in 1:n]

@testset "Capacitor steps and capacitance against OpenDSS" begin
    wye = "New Capacitor.x bus1=lb.1.2.3 phases=3 kv=0.4"
    delta = "$wye conn=delta"
    # `changed`: PowerIO's own susceptance is not the one OpenDSS uses.
    for (body, terminals, changed) in (
            ("$wye cuf=300", 3, true),
            ("$delta cuf=300", 3, true),
            ("New Capacitor.x bus1=lb.2 phases=1 kv=0.23 cuf=300", 1, true),
            ("New Capacitor.x bus1=lb.1.2 phases=2 kv=0.4 cuf=300", 2, true),
            ("New Capacitor.x bus1=lb.1.3 phases=1 conn=delta kv=0.4 cuf=300", 2, true),
            # The last of the two counts.
            ("$wye kvar=6 cuf=300", 3, true),
            ("$wye cuf=300 kvar=6", 3, false),
            # `numsteps` divides a `kvar` before it and not one after it.
            ("$wye kvar=12 numsteps=3 states=[1 0 0]", 3, true),
            ("$wye numsteps=3 kvar=12 states=[1 0 0]", 3, false),
            ("$wye kvar=12 numsteps=2", 3, false),
            ("$wye numsteps=2 kvar=12", 3, true),
            # It also switches every step on.
            ("$wye states=[1 0] numsteps=2 kvar=[6 3]", 3, true),
            ("$wye states=0 numsteps=1 kvar=6", 3, false),
            # Each step has the first entry of `kvar`, and its own of `cuf`.
            ("$wye numsteps=2 kvar=[6 3] states=[0 1]", 3, false),
            ("$wye numsteps=3 cuf=[100 200 400] states=[1 0 1]", 3, true),
            ("$wye numsteps=3 cuf=[100 200] states=[0 1 1]", 3, true),
            ("$wye cuf=[100 200] numsteps=2", 3, true),
            # Steps that are off.
            ("$wye kvar=6 states=[0]", 3, true),
            ("$wye numsteps=2 kvar=6 states=[0 0]", 3, true),
            ("$delta numsteps=2 kvar=[6 3] states=[0 1]", 3, false),
            ("$wye kvar=12 numsteps=2 states=1", 3, false),
            # Later commands.
            ("$wye kvar=12 numsteps=2\nEdit Capacitor.x states=[0 1]", 3, true),
            ("$wye kvar=12\nCapacitor.x.numsteps=3", 3, false),
            ("New Capacitor.y bus1=lb.1.2.3 phases=3 kv=0.4 kvar=12 numsteps=2 states=[1 0]\nNew Capacitor.x like=y bus1=lb.1.2.3", 3, true),
            ("New Capacitor.x lb.1.2.3 numst=2 kvar=(6, 6) stat=(1, 0) kv=0.4", 3, false))
        @testset "$(replace(body, '\n' => "; "))" begin
            deck = _ig_deck(body)
            volts = _ig_opendss(deck)
            Y = _op_capacitor_admittance()
            net = _ig_import(deck)
            @test _op_shunt_admittance(net["shunt"]["x"], terminals) ≈
                  Y[1:terminals, 1:terminals] rtol=RTOL_IDENTITY
            @test _op_blocking(net) == String[]
            @test _ig_matches_opendss(net, volts)
            repairs = filter(r -> r["component"] == "shunt.x", _op_repairs(net, "dss_capacitor_steps_that_are_on"))
            if changed
                repair = only(repairs)
                @test !isapprox(repair["emitted_coil_susceptance_S"], repair["restored_coil_susceptance_S"];
                                rtol=RTOL_IDENTITY)
            end
        end
    end

    @testset "the frequency of the deck sets the susceptance of cuf" begin
        deck = _ig_deck("$wye cuf=300"; frequency=50)
        _ig_opendss(deck)
        Y = _op_capacitor_admittance()
        net = _ig_import(deck)
        @test _op_shunt_admittance(net["shunt"]["x"], 3) ≈ Y[1:3, 1:3] rtol=RTOL_IDENTITY
        @test net["shunt"]["x"]["B_1_1"] ≈ 2pi * 50 * 300e-6 rtol=RTOL_IDENTITY
    end

    @testset "the value PowerIO wrote fails the comparison" begin
        deck = _ig_deck("$wye cuf=300")
        volts = _ig_opendss(deck)
        net = _ig_import(deck)
        repair = only(_op_repairs(net, "dss_capacitor_steps_that_are_on"))
        for i in 1:3
            net["shunt"]["x"]["B_$(i)_$i"] = repair["emitted_coil_susceptance_S"]
        end
        @test !_ig_matches_opendss(net, volts)
    end

    @testset "a form that is not read stays in the gate: $label" for (label, body, field) in (
            ("matrix", "$wye cuf=300 cmatrix=(1 | 0 1 | 0 0 1)", "cmatrix"),
            ("series resistance", "$wye cuf=300 R=0.1", "cuf"),
            ("expression", "$wye cuf=(100 3 *)", "cuf"),
            ("steps changed twice", "$wye kvar=12 numsteps=2 numsteps=3", "numsteps"),
            ("base frequency", "$wye cuf=300 basefreq=50", "cuf"),
            ("solution frequency", "$wye cuf=300\nSet frequency=50", "cuf"),
            ("control", "$wye kvar=12 numsteps=2 states=[1 0]\nNew CapControl.cc capacitor=x element=line.main " *
                "terminal=1 type=kvar ptratio=1 ctratio=1 onsetting=1 offsetting=-1", "states"),
            ("delta bank with two steps on", "$delta kvar=12 numsteps=2", "numsteps"))
        net = _ig_import(_ig_deck(body))
        @test field in _op_blocking(net)
        @test isempty(_op_repairs(net, "dss_capacitor_steps_that_are_on"))
    end

    @testset "OpenDSS does not add up the steps of a delta bank" begin
        admittance(body) = (_ig_opendss(_ig_deck(body)); _op_capacitor_admittance())
        one = admittance("$delta numsteps=2 kvar=6 states=[1 0]")
        two = admittance("$delta numsteps=2 kvar=6")
        @test two ≈ 3 * one rtol=RTOL_IDENTITY
    end

    # The order comes from PowerIO reading the same files again, in memory.
    @testset "a deck in several files" begin
        mktempdir() do dir
            mkpath(joinpath(dir, "parts", "more"))
            path = joinpath(dir, "my deck.dss")
            write(path, _ig_deck("Redirect parts/caps.dss"))
            write(joinpath(dir, "parts", "caps.dss"), "Redirect more/inner.dss\n")
            write(joinpath(dir, "parts", "more", "inner.dss"), "$wye kvar=12 numsteps=3 states=[1 0 0]")
            before = read(path, String)
            _ods_volts(path)
            Y = _op_capacitor_admittance()
            net = Base.CoreLogging.with_logger(() -> from_dss(path), Base.CoreLogging.NullLogger())
            @test _op_shunt_admittance(net["shunt"]["x"], 3) ≈ Y[1:3, 1:3] rtol=RTOL_IDENTITY
            @test _op_blocking(net) == String[]
            @test read(path, String) == before
        end
    end
end

@testset "Allocated load power against OpenDSS" begin
    wye = "New Load.x bus1=lb.1.2.3.4 phases=3 kv=0.4 vminpu=0 vmaxpu=2"
    for body in ("$wye xfkva=50",
                 "$wye xfkva=50 allocationfactor=0.3 pf=0.9",
                 "$wye pf=0.9 xfkva=50 allocationfactor=0.3",
                 "$wye pf=-0.9 xfkva=50",
                 "$wye kw=3 xfkva=20",
                 "$wye xfkva=50 kw=3",
                 "$wye xfkva=20 kvar=2",
                 "$wye pf=0.9 xfkva=20\nEdit Load.x pf=0.8",
                 "$wye model=2 xfkva=20",
                 "New Load.x bus1=lb.1.2.3 phases=2 conn=delta kv=0.4 xfkva=20 vminpu=0 vmaxpu=2")
        @testset "$(replace(body, '\n' => "; "))" begin
            deck = _ig_deck(body)
            volts = _ig_opendss(deck)
            OpenDSSDirect.Loads.Name("x")
            kw, kvar = OpenDSSDirect.Loads.kW(), OpenDSSDirect.Loads.kvar()
            net = _ig_import(deck)
            total(field) = sum(sum(load[field]) for (id, load) in net["load"] if first(split(id, "__")) == "x") / 1e3
            if _OP_LOAD_ORDER
                @test total("p_nom") ≈ kw rtol=_OP_LOAD_POWER_RTOL
                @test total("q_nom") ≈ kvar rtol=_OP_LOAD_POWER_RTOL
                @test _op_blocking(net) == String[]
                @test _ig_matches_opendss(net, volts)
                for repair in _op_repairs(net, "dss_load_allocated_from_transformer_rating")
                    net["load"][last(split(repair["component"], "."; limit=2))]["p_nom"] = repair["emitted_p_nom"]
                end
                # Except where a later `kw` decides, PowerIO's power is another load.
                @test _ig_matches_opendss(net, volts) == endswith(body, "kw=3")
            else
                @test "xfkva" in _op_blocking(net)
            end
        end
    end
    @testset "a form that is not read stays in the gate: $body" for body in (
            "$wye kvar=2 xfkva=20", "$wye xfkva=20 kwh=300", "$wye kva=5 xfkva=20", "$wye xfkva=0",
            "$wye xfkva=20 pf=0", "$wye xfkva=20\nSet allocationfactors=0.3")
        net = _ig_import(_ig_deck(body))
        @test "xfkva" in _op_blocking(net)
        @test isempty(_op_repairs(net, "dss_load_allocated_from_transformer_rating"))
    end
end

@testset "Load neutral impedance against OpenDSS" begin
    wye = "New Load.x bus1=lb.1.2.3.4 phases=3 kv=0.4 kw=9 kvar=3 vminpu=0 vmaxpu=2"
    single(nodes, kv) = "New Load.x bus1=lb.$nodes phases=1 kv=$kv kw=3 kvar=1 vminpu=0 vmaxpu=2"
    primitive(deck) = begin
        _ig_opendss(deck)
        OpenDSSDirect.Circuit.SetActiveElement("Load.x")
        Matrix(OpenDSSDirect.CktElement.YPrim())
    end
    # A delta or a grounded return, a negative `rneut` and `xneut` alone have no effect.
    for body in ("$wye rneut=-1", "$wye xneut=3", "$wye conn=delta rneut=0.5", "$(single("1", 0.23)) rneut=0.5",
                 "$(single("1.0", 0.23)) rneut=0.5")
        @testset "no effect: $body" begin
            deck = _ig_deck(body)
            net = _ig_import(deck)
            @test _op_blocking(net) == String[]
            @test _ig_matches_opendss(net, _ig_opendss(deck))
        end
    end
    # OpenDSS has the impedance in the primitive, and cancels it in the iterated
    # solution. The import follows the solution and keeps the field in the gate.
    for (body, field, y) in (("$wye rneut=5", "rneut", 1 / 5), ("$wye rneut=0.5 xneut=0.2", "xneut", 1 / (0.5 + 0.2im)),
                             ("$(single("1.4", 0.23)) rneut=0.5", "rneut", 1 / 0.5),
                             ("$(single("1.2", 0.4)) rneut=5 xneut=1", "rneut", 1 / (5 + 1im)))
        @testset "blocking: $body" begin
            deck = _ig_deck(body)
            added = primitive(deck) - primitive(_ig_deck(first(split(body, " rneut"))))
            @test added[end, end] ≈ y rtol=_OP_NEUTRAL_RTOL
            net = _ig_import(deck)
            @test field in _op_blocking(net)
            @test _ig_matches_opendss(net, _ig_opendss(deck))
        end
    end
    @test "rneut" in _op_blocking(_ig_import(_ig_deck("$wye rneut=0")))
end

@testset "Reactive power of a model-1 generator against OpenDSS" begin
    generator = "New Generator.x bus1=lb.1.2.3.4 phases=3 kv=0.4 kw=6 vminpu=0.1 vmaxpu=2"
    for (limits, fixed) in (("pf=0.9 maxkvar=5 minkvar=-5", true), ("pf=0.9 maxkvar=1 minkvar=-1", true),
                            ("maxkvar=1 kvar=2", true), ("pf=-0.9 minkvar=-1", true),
                            ("model=1 pf=0.9 maxkvar=5", true), ("pf=0.9", false))
        @testset "$limits" begin
            deck = _ig_deck("$generator $limits")
            volts = _ig_opendss(deck)
            OpenDSSDirect.Generators.Name("x")
            kvar = OpenDSSDirect.Generators.kvar()
            net = _ig_import(deck)
            record = net["generator"]["x"]
            @test record["q_min"] == record["q_max"]
            @test sum(record["q_min"]) / 1e3 ≈ kvar rtol=_OP_LOAD_POWER_RTOL
            @test _ig_matches_opendss(net, volts)
            @test length(_op_repairs(net, "dss_generator_model_1_has_fixed_reactive_power")) == fixed
        end
    end
    # A voltage-controlled generator does use its limits.
    net = _ig_import(_ig_deck("$generator model=3 maxkvar=5 minkvar=-5"))
    @test sum(net["generator"]["x"]["q_max"]) ≈ 5e3 && sum(net["generator"]["x"]["q_min"]) ≈ -5e3
    @test isempty(_op_repairs(net, "dss_generator_model_1_has_fixed_reactive_power"))
end

@testset "Loads outside their OpenDSS voltage band" begin
    code = "I.SOL.DSS_LOAD_OUTSIDE_BAND"
    solve(net) = solve_pf(net; optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT)
    outside(net, result=solve(net)) = filter(f -> f.code == code, profile_solution(net, result).findings)
    load(rest) = "New Load.x phases=1 bus1=lb.1.4 kv=0.23 kw=6 kvar=2 $rest"
    # OpenDSS leaves the law exactly where the Finding says so, for every model but 2.
    for model in (1, 2, 3, 4, 5, 6, 7), (band, inside) in (("vminpu=0.5 vmaxpu=1.5", true), ("vminpu=0.99 vmaxpu=1.05", false))
        extra = model == 4 ? "cvrwatts=0.8 cvrvars=2.5" : ""
        deck = _ig_deck(load("model=$model $band $extra"))
        volts = _ig_opendss(deck)
        net = _ig_import(deck)
        @test isempty(outside(net)) == (inside || model == 2)
        @test _ig_matches_opendss(net, volts) == (inside || model == 2)
    end
    net = _ig_import(_ig_deck(load("vminpu=0.99 vmaxpu=1.05")))
    result = solve(net)
    finding = only(outside(net, result))
    @test finding.severity == INFO
    coil = only(finding.detail["coils"])
    a, n = (result["bus"]["lb"][t] for t in ("a", "n"))
    @test coil["load"] == "x" && coil["coil"] == "a"
    @test coil["v_pu"] ≈ hypot(a["vr"] - n["vr"], a["vi"] - n["vi"]) / 230 rtol=RTOL_IDENTITY
    @test (coil["vminpu"], coil["vmaxpu"]) == (0.99, 1.05)
    @test (finding.detail["n_loads"], finding.detail["n_coils_outside"]) == (1, 1)
    @test finding.detail["n_coils"] == 5 && finding.detail["n_unassessed_coils"] == 0
    # The band survives a file, and a case without the record raises nothing.
    stored = JSON3.read(JSON3.write(net), Dict{String,Any})
    @test only(outside(stored, result)).detail["n_loads"] == 1
    # The edges belong to the band, and `vlowpu` (0.5) limits a lower `vminpu`.
    at(v, record) = begin
        found = Finding[]
        case = deepcopy(net); case["load"] = Dict("x" => net["load"]["x"])
        case["_meta"]["powerio_source_semantics"]["load_voltage_thresholds"] = [merge(Dict{String,Any}("scope" => "load:x"), record)]
        BMOPFTools._check_dss_load_band!(found, case, Dict("lb" => Dict(
            "a" => Dict("vr" => 230v, "vi" => 0.0), "n" => Dict("vr" => 0.0, "vi" => 0.0))))
        length(found)
    end
    band = Dict{String,Any}("vminpu" => 0.75, "vmaxpu" => 1.25)
    @test at(0.75, band) == 0 && at(1.25, band) == 0 && at(0.74, band) == 1 && at(1.26, band) == 1
    low = Dict{String,Any}("vminpu" => 0.25, "vmaxpu" => 1.25)
    @test at(0.45, low) == 1 && at(0.5, low) == 0
    @test at(0.45, merge(low, Dict("typed_voltage_model" => Dict("v_low_pu" => 0.25)))) == 0
    @test at(NaN, band) == 0
    delete!(net["_meta"], "powerio_source_semantics")
    @test isempty(outside(net, result))
end

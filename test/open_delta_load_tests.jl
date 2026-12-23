# How `from_dss` represents a two-phase delta (open-delta) OpenDSS load: two
# single-phase loads, `x` and `x__coil2` (issue #896). Structure and ledger
# only; open_delta_load_opendss_tests.jl compares the physics with OpenDSS.

using Test, BMOPFTools, PowerIO

const _OPEN_DELTA_DECK =
    joinpath(@__DIR__, "data", "opendss_load_models", "open_delta.dss")

function _import_open_delta(edits::Pair...; append="", findings=nothing)
    mktempdir() do dir
        path = joinpath(dir, "case.dss")
        write(path, replace(read(_OPEN_DELTA_DECK, String), edits...,
            "Set Tolerance" => append * "\nSet Tolerance"))
        Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
            from_dss(path; findings)
        end
    end
end

@testset "Open-delta loads import as two single-phase loads" begin
    net = _import_open_delta()
    loads = net["load"]
    # Coil terminals as OpenDSS connects a two-phase delta: conductors 1-2 and 2-3.
    @test Dict(id => l["terminal_map"] for (id, l) in loads) == Dict(
        "abc" => ["a", "b"], "abc__coil2" => ["b", "c"],
        "cab" => ["c", "a"], "cab__coil2" => ["a", "b"],
        "ab0" => ["a", "b"], "ab0__coil2" => ["b", "n_ref"])
    @test all(l -> l["configuration"] == "SINGLE_PHASE" && l["bus"] == "lb", values(loads))
    # OpenDSS divides kW and kvar equally over the coils; kV is the coil voltage.
    for (id, p, q) in (("abc", 7000, 3000), ("cab", 2500, 2500 * 0.75), ("ab0", 1000, 500)),
            coil in (id, id * "__coil2")
        @test loads[coil]["p_nom"] ≈ [p] rtol=RTOL_IDENTITY
        @test loads[coil]["q_nom"] ≈ [q] rtol=RTOL_IDENTITY
        @test loads[coil]["v_nom"] ≈ [400] rtol=RTOL_IDENTITY
    end
    # Accepted as a circuit: three source nodes and four at the load bus.
    @test length(ybus_linearized(net).nodes) == 7

    mktempdir() do dir
        path = joinpath(dir, "case.json")
        write_bmopf(net, path)
        @test parse_bmopf(path)["load"] == loads
        # Every export record PowerIO classes as an invalid load is gone.
        _, warnings = to_dss(net; allow_unverified_ratings=true)
        @test !any(w -> occursin("SEMANTIC_INVALID", w), warnings)
    end
end

@testset "Repairs and ledger cover both coils of an open-delta load" begin
    scopes = ["load:ab0", "load:abc", "load:cab"]
    mapped(net, field) = net["_meta"]["powerio_source_mapping"]["by_field"][field]
    laws = ("model=2" => "constant_impedance", "model=3" => "exponential",
        "model=4 CVRwatts=0.8 CVRvars=3" => "exponential", "model=5" => "constant_current",
        "model=6" => "constant_power", "model=7" => "zip",
        "model=8 ZIPV=(0.2 0.3 0.5 0.6 0.1 0.3 0)" => "zip")
    for (spelling, model) in laws
        net = _import_open_delta("model=1" => spelling)
        @test all(l -> l["model"] == model, values(net["load"]))
        for id in ("abc", "cab", "ab0"), (field, value) in net["load"][id]
            field == "terminal_map" || @test net["load"][id * "__coil2"][field] == value
        end
        fields = startswith(spelling, "model=8") ? ("model", "zipv") : ("model",)
        for field in ("kv", "phases", fields...)
            entry = mapped(net, field)
            @test entry["status"] == "mapped"
            @test entry["mapped_scopes"] == scopes && isempty(entry["unmapped_scopes"])
        end
        @test mapped(net, "pf")["mapped_scopes"] == ["load:cab"]
        @test isempty(mapped(net, "pf")["unmapped_scopes"])
    end
    # The threshold contract finds the record of each coil.
    net = _import_open_delta()
    behavior = powerio_source_behavior_contract(net; plan_auxiliary_constraints=true)
    @test Set(b["load"] for b in behavior["load_voltage_behavior"]) == Set(keys(net["load"]))
    @test all(c -> c["status"] == "candidate", behavior["auxiliary_constraint_candidates"])

    # A cutoff voltage has no BMOPF counterpart on either coil.
    net = _import_open_delta("model=1" => "model=8 ZIPV=(0.2 0.3 0.5 0.6 0.1 0.3 0.8)")
    @test mapped(net, "model")["unmapped_scopes"] == scopes
    @test mapped(net, "zipv")["unmapped_scopes"] == scopes

    # Models 6 and 7 keep Q fixed under a shape; model 1 does not.
    shape = "Line.l bus1" => "LoadShape.s npts=2 interval=1 mult=(0.5 0.7)\nNew Line.l bus1"
    for (model, series) in (1 => ["p_nom", "q_nom"], 6 => ["p_nom"], 7 => ["p_nom"])
        net = _import_open_delta("model=1" => "model=$model daily=s", shape)
        @test all(l -> sort(collect(keys(l["time_series"]))) == series, values(net["load"]))
    end
end

@testset "Names and disabled state of open-delta loads" begin
    other = "New Load.ABC__coil2 bus1=lb.3.4 phases=1 kv=0.23 kw=1 kvar=0"
    net = _import_open_delta(; append=other)
    @test net["load"]["abc__coil2"]["terminal_map"] == ["c", "n"]
    @test net["load"]["abc__coil2_2"]["terminal_map"] == ["b", "c"]
    @test length(net["load"]) == 7

    # Two open deltas, one named like the other's second coil, both repaired.
    other = "New Load.abc__coil2 bus1=lb.3.1.2 phases=2 conn=delta kv=0.4 kw=1 kvar=1 model=7"
    net = _import_open_delta("model=1" => "model=7"; append=other)
    @test length(net["load"]) == 8
    @test all(l -> l["model"] == "zip", values(net["load"]))
    @test net["load"]["abc__coil2_2"]["p_nom"] == [7000]
    @test net["load"]["abc__coil2__coil2"]["p_nom"] == [500]

    for (edits, append) in ((("kw=14" => "enabled=no kw=14",), ""), ((), "Disable Load.abc"))
        net = _import_open_delta(edits...; append)
        @test Set(keys(net["load"])) == Set(["cab", "cab__coil2", "ab0", "ab0__coil2"])
        # Recorded once, under the name in the deck; the other loads keep its nodes.
        state = net["_meta"]["opendss_equipment_state"]
        entry = only(state["excluded"])
        @test (entry["class"], entry["name"]) == ("load", "abc")
        @test entry["records"] == ["load.abc"]
        @test isempty(state["uncertain"]) && isempty(state["removed_buses"])
        @test isempty(state["removed_terminals"])
        @test [s["load"] for s in net["_meta"]["opendss_open_delta"]["split_loads"]] == ["cab", "ab0"]
    end

    # A disabled load is left out before its shape matters: one that repeats a
    # node, and a model 8 load without coefficients. Its name is free again.
    for (edit, disable) in ((("lb.3.1.2 phases=2" => "lb.3.1.3 enabled=no phases=2"), ""),
            (("lb.3.1.2 phases=2" => "lb.3.1.3 phases=2"), "Disable Load.cab"),
            (("lb.3.1.2 phases=2" => "lb.3.1.2 enabled=no model=8 phases=2"), ""))
        net = _import_open_delta(edit; append=disable)
        @test Set(keys(net["load"])) == Set(["abc", "abc__coil2", "ab0", "ab0__coil2"])
    end
    net = _import_open_delta(; append="New Load.abc__coil2 bus1=lb.3.4 phases=1 kv=0.23 kw=1 enabled=no")
    @test net["load"]["abc__coil2"]["terminal_map"] == ["b", "c"]
    @test length(net["load"]) == 6
    # The ledger does not blame the enabled load for the property of the other.
    enabled = net["_meta"]["powerio_source_mapping"]["by_field"]["enabled"]
    @test enabled["scopes"] == ["load:abc__coil2"] && enabled["status"] == "mapped"

    # OpenDSS solves this deck with the load enabled. Before PowerIO 0.12.8 the
    # import cannot read the order, takes the command to come after the edit and
    # leaves the load out. The two coils must share one fate either way.
    net = _import_open_delta(; append="Disable Load.abc\nEdit Load.abc enabled=yes")
    @test haskey(net["load"], "abc") == haskey(net["load"], "abc__coil2")
    @test haskey(net["load"], "abc") broken = pkgversion(PowerIO) < v"0.12.8"

    # A repeated node, and model 8 without coefficients, are refused in one way,
    # by PowerIO or by this package.
    for edit in ("lb.3.1.2 phases=2" => "lb.3.1.3 phases=2",
                 "lb.3.1.2 phases=2" => "lb.3.1.2 model=8 phases=2")
        findings = Finding[]
        err = try
            _import_open_delta(edit, "pf=0.8 model=1" => "pf=0.8"; findings); nothing
        catch e
            e
        end
        @test err isa DSSConversionError && err.stage === :emit
        @test err.cause.code == "EMIT.BMOPF.OPEN_DELTA_INVALID"
        @test occursin("load cab", err.cause.message)
        @test count(f -> f.code == "EMIT.BMOPF.OPEN_DELTA_INVALID", findings) == 1
    end
end

@testset "Findings about two-phase delta elements" begin
    ours(findings) = [f for f in findings if startswith(f.code, r"[EWI]\.") &&
                                              occursin(r"OPEN_DELTA|VOLTAGE_BAND", f.code)]
    # The wide band of the fixture holds every coil.
    findings = Finding[]
    net = _import_open_delta(; findings)
    f = only(ours(findings))
    @test f.code == "I.PROV.DSS_OPEN_DELTA_SPLIT"
    @test f.detail["split_loads"] == [Dict("load" => id, "coils" => [id, id * "__coil2"])
                                      for id in ("abc", "cab", "ab0")]
    # It survives a saved case and reaches `analyze`.
    mktempdir() do dir
        path = joinpath(dir, "case.json")
        write_bmopf(net, path)
        @test [f.code for f in ours(analyze(parse_bmopf(path)).findings)] == [f.code]
    end
    # PowerIO 0.12.8 reports the split in a sentence that names the load.
    for f in filter(f -> f.code == "EMIT.BMOPF.OPEN_DELTA_LOAD", findings)
        @test f.detail["elements"] == ["load ab0", "load abc", "load cab"]
    end
    @test BMOPFTools._powerio_message_element(
        "load X has two adjacent coils. BMOPF single-phase loads X and X__coil2 preserve their order",
        true) == (:load, "x")

    # Generators and PVSystems are not split. Their single-phase and wye forms
    # are valid and raise nothing.
    append = """
        New Generator.G bus1=lb.1.2.3 phases=2 conn=delta kv=0.4 kw=5
        New PVSystem.pv bus1=lb.1.2 phases=2 conn=delta kv=0.4 kva=6 pmpp=5
        New Generator.g1 bus1=lb.1.2 phases=1 conn=delta kv=0.4 kw=5
        New Generator.g2 bus1=lb.1.2.4 phases=2 conn=wye kv=0.4 kw=5
        New PVSystem.pv2 bus1=lb.1.2.4 phases=2 conn=wye kv=0.4 kva=6 pmpp=5"""
    findings = Finding[]
    net = _import_open_delta(; append, findings)
    bad = filter(f -> f.code == "E.PROV.DSS_OPEN_DELTA_UNSUPPORTED", findings)
    @test [(f.component_type, f.component_id) for f in bad] == [(:generator, "g"), (:ibr, "pv")]
    @test all(f -> f.severity == ERROR, bad)

    # A deck without two-phase delta elements has no record.
    net = _import_open_delta((" phases=2 conn=delta" => " phases=1 conn=delta"),
        ("lb.1.2.3" => "lb.1.2"), ("lb.3.1.2" => "lb.3.1"))
    @test !haskey(net["_meta"], "opendss_open_delta")
    @test isempty(ours(analyze(net).findings))
end

# The form PowerIO up to 0.12.7 writes, whichever PowerIO is installed.
@testset "Splitting the three-terminal DELTA record of an open-delta load" begin
    source(name; terminals=["1", "2", "3"], n=2, configuration="delta") = (name=name,
        configuration=configuration, terminal_map=terminals, p_nom=zeros(n))
    record(; terminals=["1", "2", "3"], n=2, configuration="DELTA") = Dict{String,Any}(
        "bus" => "lb", "configuration" => configuration, "terminal_map" => terminals,
        "model" => "EXPONENTIAL", "p_nom" => collect(1.0:n), "q_nom" => collect(11.0:10+n),
        "v_nom" => fill(400.0, n), "gamma_p" => collect(21.0:20+n), "gamma_q" => zeros(n),
        "time_series" => Dict{String,Any}("p_nom" => "s"))
    function split!(net, items...)
        dn = (data=(loads=collect(items),),)
        BMOPFTools._split_dss_open_delta_loads!(net, dn)
    end

    net = Dict{String,Any}("load" => Dict{String,Any}("X" => record()))
    @test split!(net, source("X")) == Dict("x" => "x__coil2")
    first_coil, second_coil = net["load"]["X"], net["load"]["x__coil2"]
    @test first_coil["terminal_map"] == ["1", "2"] && second_coil["terminal_map"] == ["2", "3"]
    # Unequal values show that each coil keeps its own.
    @test (first_coil["p_nom"], second_coil["p_nom"]) == ([1.0], [2.0])
    @test (first_coil["q_nom"], second_coil["q_nom"]) == ([11.0], [12.0])
    @test (first_coil["gamma_p"], second_coil["gamma_p"]) == ([21.0], [22.0])
    @test first_coil["time_series"] == second_coil["time_series"]
    @test first_coil["time_series"] !== second_coil["time_series"]
    # A second pass finds the pair that is already there.
    before = deepcopy(net)
    @test split!(net, source("X")) == Dict("x" => "x__coil2")
    @test net == before

    # Neighboring connections stay one record.
    for (kwargs, item) in (
            ((n=3,), source("x"; n=3)),
            ((terminals=["1", "2"], n=1, configuration="SINGLE_PHASE"),
             source("x"; terminals=["1", "2"], n=1, configuration="single_phase")),
            ((terminals=["1", "2", "4"], configuration="WYE"),
             source("x"; terminals=["1", "2", "4"], configuration="wye")))
        net = Dict{String,Any}("load" => Dict{String,Any}("x" => record(; kwargs...)))
        before = deepcopy(net)
        @test isempty(split!(net, item))
        @test net == before
    end
    # PowerIO left the load out, or wrote one coil only.
    @test isempty(split!(Dict{String,Any}(), source("x")))
    net = Dict{String,Any}("load" => Dict{String,Any}("x" =>
        record(; terminals=["1", "2"], n=1, configuration="SINGLE_PHASE")))
    @test_throws ArgumentError split!(net, source("x"))
    net = Dict{String,Any}("load" => Dict{String,Any}("x" => merge(record(), Dict("gamma_p" => Any[]))))
    @test_throws PowerIO.PowerIOError split!(net, source("x"))
    net = Dict{String,Any}("load" => Dict{String,Any}("x" => record(; terminals=["1", "2", "1"])))
    @test_throws PowerIO.PowerIOError split!(net, source("x"; terminals=["1", "2", "1"]))
end

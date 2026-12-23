# Package intake witnesses for #163, #356, and the rejection part of #381.
# These are finite parser regressions, not extensions of a scientific contract.

@testset "PowerIO unequal winding kVA resistance bases (#356)" begin
    source = read(joinpath(@__DIR__, "data", "pf_comparison", "pf_3wdg_unequal_kva.dss"), String)
    # Smaller, equal, and larger than winding 1: equal ratings alone hide the bug.
    for third_kva in (5000, 20000, 40000)
        net = mktempdir() do dir
            path = joinpath(dir, "Master.dss")
            write(path, replace(source, "kvas=(20000, 20000, 5000)" =>
                "kvas=(20000, 20000, $third_kva)"))
            from_dss(path)
        end
        xf = net["transformer"]["n_winding"]["t1"]
        ratings = [20e6, 20e6, third_kva * 1000.0]
        expected_r = [0.004 * 3 * 33000^2 / ratings[1],
                      0.004 * 11000^2 / ratings[2],
                      0.008 * 400^2 / ratings[1]]
        @test getindex.(xf["windings"], "s_rating") == ratings
        @test getindex.(xf["windings"], "r_winding") ≈ expected_r
        @test all(!haskey(w, "s_max") for w in xf["windings"])
        for (pair, percent) in (("1_2", 10), ("1_3", 17), ("2_3", 6))
            @test xf["x_sc"][pair] ≈ percent / 100 * 3 * 33000^2 / ratings[1]
        end
        io = IOBuffer(); write_bmopf(net, io)
        restored = parse_bmopf(String(take!(io)); from_string=true)
        @test restored["transformer"]["n_winding"]["t1"] == xf
        @test BMOPFTools.nwinding_yprim(restored["transformer"]["n_winding"]["t1"])[2] ≈
              BMOPFTools.nwinding_yprim(xf)[2]
    end
end

@testset "Unresolved DSS geometry is rejected, never replaced (#381)" begin
    source = read(joinpath(@__DIR__, "data", "line_geometry", "synthetic_overhead.dss"), String)
    function check_incomplete(f; wrapped=false)
        err = try
            f()
            nothing
        catch e
            e
        end
        @test err isa (wrapped ? DSSConversionError : PowerIO.PowerIOError)
        if err isa DSSConversionError
            @test err.stage == :emit
            @test err.cause.code == "BUILD.DIST.ELECTRICAL_INCOMPLETE"
        elseif err isa PowerIO.PowerIOError
            @test err.code == "BUILD.DIST.ELECTRICAL_INCOMPLETE"
        end
    end
    # A missing geometry or conductor must not acquire default Z, in either unit.
    for line_definition in ("geometry=missing length=1 units=m", "geometry=missing length=0.001 units=km")
        mktempdir() do dir
            path = joinpath(dir, "Master.dss")
            write(path, replace(source, "geometry=overhead length=1 units=m" => line_definition))
            check_incomplete(() -> from_dss(path); wrapped=true)
            # Retaining the source IR does not make an unresolved line electrical.
            module_ = PowerIO.parse(path)
            restored = PowerIO.deserialize(IOBuffer(PowerIO.serialize(module_).text))
            check_incomplete(() -> PowerIO.emit(restored, "bmopf-json"))
        end
    end
    # Positive control: explicitly supplied four-conductor data are accepted.
    mktempdir() do dir
        path = joinpath(dir, "Master.dss")
        code = "new linecode.explicit nphases=4 units=m " *
            "rmatrix=[0.0002 | 0.00003 0.0002 | 0.00003 0.00003 0.0002 | 0.00003 0.00003 0.00003 0.0004] " *
            "xmatrix=[0.0003 | 0.00002 0.0003 | 0.00002 0.00002 0.0003 | 0.00002 0.00002 0.00002 0.0005]\n"
        explicit = replace(source, "new line.l1" => code * "new line.l1",
            "geometry=overhead" => "linecode=explicit phases=4")
        write(path, explicit)
        net = from_dss(path)
        @test net["linecode"][net["line"]["l1"]["linecode"]]["R_series_1_1"] ≈ 0.0002
        @test net["linecode"][net["line"]["l1"]["linecode"]]["R_series_4_4"] ≈ 0.0004
        @test net["line"]["l1"]["terminal_map_from"] == ["a", "b", "c", "n"]
        @test net["line"]["l1"]["terminal_map_to"] == ["a", "b", "c", "n"]
    end
end

@testset "Resolved overhead geometry matches independent OpenDSS matrices" begin
    path = joinpath(@__DIR__, "data", "line_geometry", "synthetic_overhead.dss")
    source = read(path, String)
    reference = JSON3.read(read(joinpath(dirname(path), "opendss_reference.json"), String))
    expected = reference.cases.synthetic_overhead
    for units in ("length=1 units=m", "length=0.001 units=km")
        mktempdir() do dir
            deck = joinpath(dir, "geometry.dss")
            write(deck, replace(source, "length=1 units=m" => units))
            net = from_dss(deck)
            line = net["line"]["l1"]
            code = net["linecode"][line["linecode"]]
            @test line["length"] ≈ 1.0
            @test line["terminal_map_from"] == line["terminal_map_to"] == ["a", "b", "c", "n"]
            for i in 1:4, j in 1:4
                @test code["R_series_$(i)_$(j)"] ≈ expected.R[i][j] rtol=1e-8
                @test code["X_series_$(i)_$(j)"] ≈ expected.X[i][j] rtol=1e-8
                for side in ("from", "to")
                    @test code["B_$(side)_$(i)_$(j)"] ≈ 2pi * 60 * 1e-9 * expected.C[i][j] / 2 rtol=1e-8
                end
            end
            buf = IOBuffer(); write_bmopf(net, buf)
            restored = parse_bmopf(String(take!(buf)); from_string=true)
            @test restored["linecode"][line["linecode"]] == code
            module_ = PowerIO.parse(deck)
            ir = PowerIO.deserialize(IOBuffer(PowerIO.serialize(module_).text))
            @test JSON3.read(PowerIO.emit(ir, "bmopf-json").text) ==
                  JSON3.read(PowerIO.emit(module_, "bmopf-json").text)
        end
    end
    mktempdir() do dir
        deck = joinpath(dir, "missing-wire.dss")
        write(deck, replace(source, "wire=neutral" => "wire=missing"))
        err = try from_dss(deck); nothing catch e; e end
        @test err isa DSSConversionError
        @test err.cause.code == "BUILD.DIST.ELECTRICAL_INCOMPLETE"
    end
end

@testset "DSS static CVR import (#333)" begin
    source=read(joinpath(@__DIR__,"data","pf_comparison","pf_exp_1ph.dss"),String)
    for (suffix,gp,gq) in (("CVRwatts=1.4 CVRvars=2.0",1.4,2.0),
                           ("",1.0,2.0),("CVRwatts=0 CVRvars=0",0.0,0.0),
                           ("CVRwatts=-0.5 CVRvars=3.1",-0.5,3.1))
        mktempdir() do dir
            path=joinpath(dir,"case.dss")
            write(path,replace(source,"CVRwatts=1.4 CVRvars=2.0"=>suffix))
            net=from_dss(path); load=net["load"]["ld1"]
            @test load["model"]=="exponential"
            @test load["gamma_p"]==[gp] && load["gamma_q"]==[gq]
            @test load["v_nom"]==[240.0]
            io=IOBuffer();write_bmopf(net,io)
            @test parse_bmopf(String(take!(io));from_string=true)["load"]==net["load"]
            @test !any(r -> r["rule"] == "dss_static_cvr_exponents",
                get(net["_meta"], "powerio_intake_repairs", []))
            threshold = only(net["_meta"]["powerio_source_semantics"]["load_voltage_thresholds"])
            @test threshold["origin"] == "powerio_typed_voltage_model"
            @test threshold["vminpu"] == 0.0 && threshold["vmaxpu"] == 2.0
            @test threshold["typed_voltage_model"]["v_low_pu"] == 0.5
            @test threshold["typed_voltage_model"]["gamma_p"] == [gp]
            io=IOBuffer();write_bmopf(net,io)
            restored=parse_bmopf(String(take!(io));from_string=true)
            @test restored["_meta"]["powerio_source_semantics"] == net["_meta"]["powerio_source_semantics"]
        end
    end
    # Verify the real reader retains a time-varying curve for our rejection
    # guard, not only the handcrafted IR witnesses below.
    mktempdir() do dir
        path = joinpath(dir, "curve.dss")
        deck = replace(source,
            "New Load.ld1" => "New LoadShape.daily npts=2 interval=1 mult=[0.8 1.2] qmult=[1.5 2.5]\nNew Load.ld1",
            "CVRvars=2.0" => "CVRvars=2.0 CVRcurve=daily")
        write(path, deck)
        @test_throws ArgumentError from_dss(path)
    end
    # Unsupported time-dependent exponents must not masquerade as static data.
    for extras in (Dict("model"=>4,"cvrcurve"=>"daily"),Dict("model"=>4,"cvrwatts"=>"NaN"))
        dn=(data=(loads=[(name="ld",extras=extras)],transformers=[]),)
        net=Dict{String,Any}("load"=>Dict("ld"=>Dict("p_nom"=>[1.],"q_nom"=>[1.],"v_nom"=>[1.])))
        @test_throws ArgumentError BMOPFTools._restore_dss_intake_fidelity!(net,dn)
    end
    for gamma in ([NaN], [Inf], Float64[], [1.0, 2.0], [2.0])
        law = Dict("model"=>"bounded_exponential", "gamma_p"=>gamma, "gamma_q"=>[2.0])
        dn = (data=(loads=[(name="ld", extras=Dict("model"=>4), voltage_model=law)], transformers=[]),)
        net = Dict{String,Any}("load"=>Dict("ld"=>Dict("model"=>"exponential",
            "p_nom"=>[1.], "q_nom"=>[1.], "v_nom"=>[240.], "gamma_p"=>[1.], "gamma_q"=>[2.])))
        @test_throws ArgumentError BMOPFTools._restore_dss_intake_fidelity!(net, dn)
    end
    # Existing non-CVR laws are not reinterpreted.
    dn=(data=(loads=[(name="ld",extras=Dict("model"=>1))],transformers=[]),)
    net=Dict{String,Any}("load"=>Dict("ld"=>Dict("model"=>"constant_power")))
    before=deepcopy(net);BMOPFTools._restore_dss_intake_fidelity!(net,dn)
    @test net==before
end

# The OpenDSS laws themselves are compared in dss_load_models_opendss_tests.jl.
@testset "DSS load model import and ledger per model number" begin
    deck = read(joinpath(@__DIR__, "data", "opendss_load_models", "load_models.dss"), String)
    scopes = sort(["load:wye", "load:delta", "load:ln", "load:ll"])
    function import_model(spelling)
        mktempdir() do dir
            path = joinpath(dir, "case.dss")
            write(path, replace(deck, "model=7 " => spelling * " "))
            from_dss(path)
        end
    end
    record(net, field) = get(net["_meta"]["powerio_source_mapping"]["by_field"], field, nothing)
    zipv = "ZIPV=(0.2, 0.3, 0.5, 0.6, 0.1, 0.3, 0)"
    for (spelling, model) in ("model=2" => "constant_impedance",
            "model=3" => "exponential", "model=4" => "exponential",
            "model=5" => "constant_current", "model=6" => "constant_power",
            "model=7" => "zip", "model=8 $zipv" => "zip")
        net = import_model(spelling)
        @test all(l -> l["model"] == model, values(net["load"]))
        entry = record(net, "model")
        @test entry["status"] == "mapped"
        @test entry["mapped_scopes"] == scopes && isempty(entry["unmapped_scopes"])
        @test !entry["physical_readiness_blocking"]
    end
    # PowerIO reports no `model` field for model 1, the OpenDSS default.
    net = import_model("model=1")
    @test all(l -> l["model"] == "constant_power", values(net["load"]))
    @test record(net, "model") === nothing

    @testset "model 7 is a ZIP load on the kV-derived coil voltage" begin
        net = import_model("model=7")
        nominal = Dict("wye" => fill(400 / sqrt(3), 3), "delta" => fill(400.0, 3),
                       "ln" => [230.0], "ll" => [400.0])
        for (id, load) in net["load"]
            n = length(nominal[id])
            @test load["v_nom"] ≈ nominal[id]
            @test (load["alpha_z"], load["alpha_i"], load["alpha_p"]) == (zeros(n), zeros(n), ones(n))
            @test (load["beta_z"], load["beta_i"], load["beta_p"]) == (ones(n), zeros(n), zeros(n))
        end
        # kw=4 pf=0.8 lagging is 3 kvar.
        @test net["load"]["ln"]["p_nom"] ≈ [4000.0]
        @test net["load"]["ln"]["q_nom"] ≈ [3000.0]
        repairs = net["_meta"]["powerio_intake_repairs"]
        @test sort([r["component"] for r in repairs]) == sort(["load." * id for id in keys(nominal)])
        @test all(r -> r["rule"] == "dss_load_model_7_constant_impedance_reactive_power", repairs)
        findings = Finding[]
        domain_rules_check(net, findings)
        @test !any(f -> occursin(".LOAD.", f.code) && f.severity == ERROR, findings)
        io = IOBuffer(); write_bmopf(net, io)
        @test parse_bmopf(String(take!(io)); from_string=true)["load"] == net["load"]
    end

    @testset "a ZIPV cutoff is not reproduced" begin
        net = import_model("model=8 ZIPV=(0.2 0.3 0.5 0.6 0.1 0.3 0.8)")
        for field in ("model", "zipv")
            @test record(net, field)["status"] == "unmapped"
            @test record(net, field)["unmapped_scopes"] == scopes
            @test field in net["_meta"]["powerio_source_mapping"]["blocking_unmapped_fields"]
        end
    end

    @testset "a load shape leaves the reactive power of models 6 and 7 alone" begin
        shape = "New LoadShape.s npts=2 interval=1 mult=(0.5 0.7)\nNew Line.l "
        for property in ("daily", "yearly", "duty"), model in (3, 6, 7)
            net = mktempdir() do dir
                path = joinpath(dir, "case.dss")
                write(path, replace(deck, "model=7 " => "model=$model $property=s ",
                                    "New Line.l " => shape))
                from_dss(path)
            end
            fixed = model != 3
            expected = fixed ? Dict("p_nom" => "s") : Dict("p_nom" => "s", "q_nom" => "s")
            @test all(l -> l["time_series"] == expected, values(net["load"]))
            repairs = filter(r -> r["rule"] == "dss_load_shape_leaves_fixed_reactive_power",
                get(net["_meta"], "powerio_intake_repairs", []))
            @test sort([r["component"] for r in repairs]) ==
                (fixed ? sort(["load.wye", "load.delta", "load.ln", "load.ll"]) : String[])
            @test all(r -> r["removed_q_nom_series"] == "s", repairs)
        end
    end

    @testset "ZIPV on a load that is not model 8 has no effect" begin
        for spelling in ("$zipv", "model=2 $zipv", "model=7 $zipv")
            net = import_model(spelling)
            @test record(net, "zipv")["mapped_scopes"] == scopes
            @test !("zipv" in net["_meta"]["powerio_source_mapping"]["unmapped_fields"])
        end
    end

    # Law comparison on hand-written records: (OpenDSS model, BMOPF load, same law?)
    nominal = Dict{String,Any}("p_nom" => [1.0], "q_nom" => [1.0], "v_nom" => [230.0])
    zip(a, b) = Dict("model" => "zip", "alpha_z" => [a[1]], "alpha_i" => [a[2]], "alpha_p" => [a[3]],
                     "beta_z" => [b[1]], "beta_i" => [b[2]], "beta_p" => [b[3]])
    expo(p, q) = Dict("model" => "exponential", "gamma_p" => [p], "gamma_q" => [q])
    item(model; extras...) = (name = "ld", extras = merge(Dict{String,Any}("model" => model),
        Dict{String,Any}(string(k) => v for (k, v) in extras)))
    P, Z, I = (0.0, 0.0, 1.0), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0)
    for (source, load, same) in (
            (item(7), zip(P, Z), true), (item(7), expo(0.0, 2.0), true),
            (item(7), Dict("model" => "constant_power"), false), (item(7), zip(Z, P), false),
            (item(3), zip(P, Z), true), (item(3), Dict("model" => "constant_power"), false),
            (item(1), zip(P, P), true), (item(2), zip(Z, Z), true), (item(5), zip(I, I), true),
            (item(6), Dict("model" => "constant_power"), true), (item(6), zip(P, Z), false),
            (item(8; zipv = "1 0 0 0 1 0 0"), zip(Z, I), true),
            (item(8; zipv = "1 0 0 0 1 0 0"), zip(I, Z), false),
            (item(8; zipv = "1 0 0 0 1 0"), zip(Z, I), true),
            (item(8; zipv = "1 0 0 0 1 0 0.8"), zip(Z, I), false),
            (item(8; zipv = "1 0 0"), zip(Z, I), false), (item(8), zip(Z, I), false),
            (item(9), Dict("model" => "constant_power"), false),
            (item(4), expo(1.0, 2.0), false))   # no typed exponents to compare with
        @test BMOPFTools._reproduces_dss_load_model(source, merge(nominal, load)) == same
    end

    # A load shape on the Q of a model-6 or model-7 load is not the source load.
    for (model, same) in (1 => true, 3 => true, 6 => false, 7 => false)
        law = model in (1, 6) ? zip(P, P) : zip(P, Z)
        shaped(params...) = merge(nominal, law,
            Dict("time_series" => Dict{String,Any}(p => "s" for p in params)))
        @test BMOPFTools._reproduces_dss_load_model(item(model), shaped("p_nom", "q_nom")) == same
        @test BMOPFTools._reproduces_dss_load_model(item(model), shaped("p_nom"))
    end

    # The repair leaves a load alone once PowerIO emits the law itself, and
    # refuses one whose law has no reference voltage.
    dn = (data = (loads = [item(7)], transformers = []),)
    for load in (zip(P, Z), expo(0.0, 2.0))
        net = Dict{String,Any}("load" => Dict{String,Any}("ld" => merge(nominal, load)))
        before = deepcopy(net)
        BMOPFTools._restore_dss_intake_fidelity!(net, dn)
        @test net == before
    end
    net = Dict{String,Any}("load" => Dict{String,Any}("ld" =>
        Dict{String,Any}("model" => "constant_power", "p_nom" => [1.0], "q_nom" => [1.0])))
    @test_throws ArgumentError BMOPFTools._restore_dss_intake_fidelity!(net, dn)
end

@testset "DSS export preserves repaired laws without mutating input" begin
    net=from_dss(joinpath(@__DIR__,"data","pf_comparison","pf_exp_1ph.dss"))
    before=deepcopy(net)
    text,_=to_dss(net; allow_unverified_ratings=true)
    @test net==before
    @test occursin("CVRwatts=1.4 CVRvars=2.0",text)
    load=net["load"]["ld1"]
    load["gamma_p"]=[1.,2.]
    @test_throws ArgumentError BMOPFTools._restore_dss_export_fidelity("Solve",net)
end

# PowerIO 0.12 writes the dsopt-schema BMOPF 0.2.0 names; from_dss reads them
# back into the draft dialect. Expected values come from the DSS decks.
@testset "PowerIO 0.12 BMOPF dialect translation" begin
    data = joinpath(@__DIR__, "data")
    @testset "two-winding tap_ratio becomes tap" begin
        net = from_dss(joinpath(data, "pf_comparison", "pf_dy_xfmr_tap.dss"))
        xf = net["transformer"]["delta_wye"]["t1"]
        @test xf["tap"] == 1.02              # deck: wdg=1 ... tap=1.02
        @test !haskey(xf, "tap_ratio")
        dialect = net["_meta"]["powerio_bmopf_dialect"]
        @test dialect["schema_version"] == "0.2.0"
        @test "transformer.delta_wye.t1.tap_ratio" in dialect["renamed_fields"]
        @test net["meta"]["\$schema"] == BMOPFTools._BMOPF_SCHEMA_URI
        @test !haskey(net["meta"], "schema_version")
        # Serialization: the draft name survives a write/read round trip.
        io = IOBuffer(); write_bmopf(net, io)
        restored = parse_bmopf(String(take!(io)); from_string=true)
        @test restored["transformer"]["delta_wye"]["t1"]["tap"] == 1.02
    end
    @testset "energy_cost_rate becomes cost" begin
        net = from_dss(joinpath(data, "issue190_generator.dss"))
        gen = net["generator"]["g1"]
        @test haskey(gen, "cost")
        @test !haskey(gen, "energy_cost_rate")
    end
    @testset "regulator voltage_ratio forms and conflicts" begin
        raw() = Dict{String,Any}("transformer" => Dict{String,Any}(
            "n_winding" => Dict{String,Any}("a" => Dict{String,Any}("tap_ratio" => 1.05)),
            "single_phase_autotransformer" => Dict{String,Any}("b" => Dict{String,Any}(
                "voltage_ratio" => 0.95, "voltage_ratio_min" => 0.9,
                "voltage_ratio_max" => 1.1)),
            "open_delta_regulator" => Dict{String,Any}("c" => Dict{String,Any}(
                "voltage_ratio" => [1.0, 1.0]))))
        net = BMOPFTools._powerio_bmopf_to_draft!(raw())
        @test net["transformer"]["n_winding"]["a"]["tap_ratio"] == 1.05
        auto = net["transformer"]["single_phase_autotransformer"]["b"]
        @test (auto["tap_ratio"], auto["tap_ratio_min"], auto["tap_ratio_max"]) == (0.95, 0.9, 1.1)
        @test !any(startswith(k, "voltage_ratio") for k in keys(auto))
        @test net["transformer"]["open_delta_regulator"]["c"]["tap_ratio"] == [1.0, 1.0]
        @test length(net["_meta"]["powerio_bmopf_dialect"]["renamed_fields"]) == 4
        both = Dict{String,Any}("transformer" => Dict{String,Any}("single_phase" =>
            Dict{String,Any}("t" => Dict{String,Any}("tap" => 1.0, "tap_ratio" => 1.0))))
        @test_throws ArgumentError BMOPFTools._powerio_bmopf_to_draft!(both)
        priced = Dict{String,Any}("ibr" => Dict{String,Any}("p" => Dict{String,Any}(
            "cost" => [1.0], "energy_cost_rate" => [1.0])))
        @test_throws ArgumentError BMOPFTools._powerio_bmopf_to_draft!(priced)
        # Boundary: an empty document only gains the draft stamp.
        empty_net = BMOPFTools._powerio_bmopf_to_draft!(Dict{String,Any}())
        @test empty_net["meta"]["\$schema"] == BMOPFTools._BMOPF_SCHEMA_URI
        @test empty_net["_meta"]["powerio_bmopf_dialect"]["schema_version"] === nothing
    end
end

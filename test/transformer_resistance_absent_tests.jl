# W.DOM.XFMR_RESISTANCE_ABSENT: a transformer that does not state its series
# resistance, which the OPF and the admittance export read as 0 Ω. An explicit
# zero is a lossless model and is not reported.

using Test, BMOPFTools

const _XRA = "W.DOM.XFMR_RESISTANCE_ABSENT"

_xra_findings(net) = (f = Finding[]; domain_rules_check(net, f); f)
_xra_hits(net) = filter(x -> x.code == _XRA, _xra_findings(net))
_xra_net(units...) = Dict{String,Any}("transformer" => Dict{String,Any}(
    subtype => Dict{String,Any}(records) for (subtype, records) in units))

# A complete two-bus record; `r` holds the resistance fields under test.
_xra_unit(; r...) = merge(Dict{String,Any}(
    "bus_from" => "a", "bus_to" => "b",
    "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
    "v_nom_from" => 11000.0, "v_nom_to" => 240.0, "s_rating" => 50000.0,
    "x_series_from" => 50.0, "x_series_to" => 0.0),
    Dict{String,Any}(String(k) => v for (k, v) in r))

_xra_nw(resistances...) = Dict{String,Any}("s_rating" => 50000.0,
    "x_sc" => Dict{String,Any}("$(i)_$(j)" => 50.0
        for i in eachindex(resistances) for j in i+1:length(resistances)),
    "windings" => Any[merge(
        Dict{String,Any}("bus" => "b$k", "terminal_map" => ["1", "n"],
                         "configuration" => "WYE", "v_nom" => 240.0),
        r === nothing ? Dict{String,Any}() : Dict{String,Any}("r_winding" => r))
        for (k, r) in enumerate(resistances)])

@testset "Transformer series resistance absent" begin
    @testset "two-winding: $subtype" for subtype in ("single_phase", "wye_delta", "delta_wye")
        hit = only(_xra_hits(_xra_net(subtype => ["t" => _xra_unit()])))
        @test hit.severity == WARNING
        @test hit.component_type == :transformer
        @test hit.component_id === nothing
        @test hit.detail["n_transformers"] == 1
        @test hit.detail["transformers"] == [Dict("id" => "t", "subtype" => subtype)]
        # Explicit zeros, a real value, and one stated side are all statements.
        for r in ((r_series_from=0.0, r_series_to=0.0), (r_series_from=1.0, r_series_to=0.01),
                  (r_series_from=1.0,), (r_series_to=0.0,))
            @test isempty(_xra_hits(_xra_net(subtype => ["t" => _xra_unit(; r...)])))
        end
    end

    @testset "fields that belong to one subtype" begin
        # The engine reads `r_series` on wye–delta units only, and leg 2 on
        # center-tap units only; elsewhere they leave the resistance unstated.
        for subtype in ("single_phase", "center_tap", "wye_delta", "delta_wye")
            legacy = _xra_net(subtype => ["t" => _xra_unit(r_series=0.0)])
            @test isempty(_xra_hits(legacy)) == (subtype in ("wye_delta", "delta_wye"))
        end
        for subtype in ("single_phase", "wye_delta", "delta_wye")
            leg2 = _xra_net(subtype => ["t" => _xra_unit(r_series_to_2=0.0)])
            @test length(_xra_hits(leg2)) == 1
        end
    end

    @testset "center_tap: every arm" begin
        # Windings 1 (HV), 2 (leg 1) and 3 (leg 2, which defaults to leg 1).
        absent(; r...) = (hits = _xra_hits(_xra_net("center_tap" => ["t" => _xra_unit(; r...)]));
            isempty(hits) ? nothing : only(only(hits).detail["transformers"])["windings"])
        for v in (0.0, 0.025)
            @test absent() == [1, 2, 3]
            @test absent(r_series_from=v) == [2, 3]
            @test absent(r_series_to=v) == [1]
            @test absent(r_series_to_2=v) == [1, 2]
            @test absent(r_series_from=v, r_series_to_2=v) == [2]
            @test absent(r_series_to=v, r_series_to_2=v) == [1]
            @test absent(r_series_from=v, r_series_to=v) === nothing
            @test absent(r_series_from=v, r_series_to=v, r_series_to_2=v) === nothing
        end
        # The fixture states the HV and leg-1 arms; with only leg 2 stated, the
        # engine reads the other two as 0 Ω.
        net = parse_bmopf(joinpath(@__DIR__, "data", "transformer_interoperability",
                                   "center_tap.json"))
        @test isempty(_xra_hits(net))
        tx = net["transformer"]["center_tap"]["tx"]
        delete!(tx, "r_series_from"); delete!(tx, "r_series_to")
        tx["r_series_to_2"] = 0.025
        @test only(_xra_hits(net)).detail["transformers"] ==
            [Dict("id" => "tx", "subtype" => "center_tap", "windings" => [1, 2])]
    end

    @testset "any dictionary type" begin
        # Units and windings are both read as AbstractDict.
        wrap(d) = Base.ImmutableDict(collect(d)...)
        for (subtype, unit) in ("single_phase" => _xra_unit(), "n_winding" => _xra_nw(0.0, nothing))
            hits = Finding[]
            BMOPFTools._check_transformer_resistance_absent(
                _xra_net(subtype => ["t" => wrap(unit)]), hits, Ref(0))
            @test only(only(hits).detail["transformers"])["id"] == "t"
        end
    end

    @testset "independent of the reactance finding" begin
        codes(t) = Set(x.code for x in _xra_findings(_xra_net("single_phase" => ["t" => t])))
        without_x(t) = (delete!(t, "x_series_from"); delete!(t, "x_series_to"); t)
        x_absent = "W.DOM.XFMR_LEAKAGE_ABSENT"
        @test _XRA in codes(_xra_unit()) && !(x_absent in codes(_xra_unit()))
        both = codes(without_x(_xra_unit()))
        @test _XRA in both && x_absent in both
        only_x = codes(without_x(_xra_unit(r_series_from=0.0)))
        @test !(_XRA in only_x) && x_absent in only_x
    end

    @testset "n_winding: every winding" begin
        hit = only(_xra_hits(_xra_net("n_winding" => ["t" => _xra_nw(1.0, nothing, 0.0)])))
        @test hit.detail["transformers"] ==
            [Dict("id" => "t", "subtype" => "n_winding", "windings" => [2])]
        hit = only(_xra_hits(_xra_net("n_winding" => ["t" => _xra_nw(nothing, nothing)])))
        @test only(hit.detail["transformers"])["windings"] == [1, 2]
        @test isempty(_xra_hits(_xra_net("n_winding" => ["t" => _xra_nw(0.0, 0.0, 0.0)])))
        # Without a winding list there is no winding to name.
        no_list = _xra_nw(0.0, 0.0); delete!(no_list, "windings")
        @test isempty(_xra_hits(_xra_net("n_winding" => ["t" => no_list])))
    end

    @testset "regulators are not checked: $subtype" for subtype in
            ("single_phase_autotransformer", "open_delta_regulator")
        @test isempty(_xra_hits(_xra_net(subtype => ["t" => _xra_unit()])))
    end

    @testset "one finding per case, and its JSON form" begin
        net = _xra_net("single_phase" => ["b" => _xra_unit(), "a" => _xra_unit(),
                                          "ok" => _xra_unit(r_series_from=0.0)],
                       "n_winding" => ["w" => _xra_nw(nothing, 0.0)])
        hit = only(_xra_hits(net))
        @test hit.detail["n_transformers"] == 3
        @test [t["id"] for t in hit.detail["transformers"]] == ["a", "b", "w"]
        text = BMOPFTools.JSON3.write(BMOPFTools._finding_to_json(hit))
        back = BMOPFTools.JSON3.read(text, Dict{String,Any})
        @test back["code"] == _XRA
        @test back["detail"]["n_transformers"] == 3
        @test back["detail"]["transformers"] == hit.detail["transformers"]
        # Through `analyze`, which domain_rules_check is a part of.
        @test count(x -> x.code == _XRA, analyze(net).findings) == 1
    end

    @testset "an OpenDSS import states every resistance" begin
        # OpenDSS always has a winding resistance: stated, zero, or its default.
        unit(phases, buses, conns, kvs, kvas) = "New Transformer.t phases=$phases " *
            "windings=$(length(split(kvs))) buses=($buses) conns=($conns) kvs=($kvs) kvas=($kvas) "
        shapes = [
            "single_phase" => (unit(1, "src.1.0 b.1.0", "wye wye", "6.35 0.24", "50 50"), "xhl=4"),
            "delta_wye" => (unit(3, "src b", "delta wye", "11 0.415", "50 50"), "xhl=4"),
            "wye_delta" => (unit(3, "src b", "wye delta", "11 0.415", "50 50"), "xhl=4"),
            "center_tap" => (unit(1, "src.1.0 b.1.0 b.0.2", "wye wye wye", "6.35 0.12 0.12",
                                  "25 25 25"), "xhl=2 xht=2 xlt=1"),
            "n_winding" => (unit(3, "src b d", "delta wye wye", "11 0.415 0.24", "50 25 25"),
                            "xhl=4 xht=4 xlt=3")]
        mktempdir() do dir
            for (subtype, (device, reactance)) in shapes, stated in ("", "%loadloss=0", "%Rs")
                zeros_per_winding = occursin("xht", reactance) ? "(0 0 0)" : "(0 0)"
                stated == "%Rs" && (stated = "%Rs=$zeros_per_winding")
                path = joinpath(dir, "deck.dss")
                write(path, """
                    Clear
                    New Circuit.c basekv=11 pu=1 phases=3 bus1=src
                    $device $reactance $stated
                    Set voltagebases=[11 0.415]
                    Calcvoltagebases
                    Solve
                    """)
                net = from_dss(path)
                @test haskey(net["transformer"], subtype)
                @test isempty(_xra_hits(net))
            end
            # A nonzero value, by hand: %loadloss=1.2 is 1.2 % of the unit's base,
            # 415²/100e3 = 1.72225 Ω per phase on the wye side and
            # 3·11000²/100e3 = 3630 Ω on the delta side, so 0.020667 Ω referred
            # to the wye side. How an import splits it is not asserted.
            path = joinpath(dir, "deck.dss")
            write(path, """
                Clear
                New Circuit.c basekv=11 pu=1 phases=3 bus1=src
                $(unit(3, "src b", "delta wye", "11 0.415", "100 100")) xhl=4 %loadloss=1.2
                Set voltagebases=[11 0.415]
                Calcvoltagebases
                Solve
                """)
            net = from_dss(path)
            t = only(values(net["transformer"]["delta_wye"]))
            @test t["r_series_to"] + t["r_series_from"] * 1.72225 / 3630 ≈ 0.020667 rtol=RTOL_IDENTITY
            @test isempty(_xra_hits(net))
        end
    end
end

@testset "Winding-limit coverage does not assume a winding voltage" begin
    terminals = Dict{String,Any}("terminal_names" => ["1", "n"])
    net = _xra_net("n_winding" => ["t" => _xra_nw(0.0, 0.0)])
    net["bus"] = Dict{String,Any}("b1" => terminals, "b2" => terminals)
    windings = net["transformer"]["n_winding"]["t"]["windings"]
    foreach(w -> w["i_max"] = 100.0, windings)
    row() = only(BMOPFTools._winding_limit_coverage(net, Finding[])["transformers"])
    @test row()["coverage"] == "present"
    delete!(windings[2], "v_nom")
    @test row()["coverage"] == "malformed"
    @test row()["status"] == "indeterminate"
    @test row()["reason"] == "invalid_nominal_voltage"
    # The absent field itself is a reported error.
    @test any(x -> x.code == "E.COMP.MISSING_REQUIRED" && "windings[2].v_nom" in x.detail["missing"],
              analyze(net).findings)
end

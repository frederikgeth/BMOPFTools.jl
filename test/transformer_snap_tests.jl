# Snapping transformers to reference units: transformer_unit_parameters and
# augment_case pass 7 ([augment.transformer_snap]).
#
# Expected values are independent of the code under test:
# - hand values from the unit's published numbers (Pk, P0, uk, i0) and the
#   data-model bases, worked in the comments;
# - the nameplate tests a manufacturer runs, simulated on the primitive
#   admittance the package builds for the snapped record: the short-circuit
#   test must return uk with resistance Pk/S, the open-circuit test P0 and
#   an apparent power I0·S, and for a center-tap unit the half-winding test the unit's stated
#   half-winding impedance;
# - OpenDSS's own Transformer YPrim for a deck written directly from the
#   published values (gated on OpenDSSDirect).

using Test
using JSON3
using LinearAlgebra
using BMOPFTools

const _TS = BMOPFTools
const _TS_HAS_SOLVER = isdefined(Main, :_HAS_JUMP_IPOPT) && Main._HAS_JUMP_IPOPT
_ts_schema_codes(net) = (f = _TS.Finding[]; schema_check(net, f); Set(x.code for x in f))
function _ts_unsnapped(net, cfg)
    c = deepcopy(cfg)
    c["augment"]["transformer_snap"]["enabled"] = false
    first(augment_case(net; config=c))
end

# Open- and short-circuit simulations solve the primitive with the series
# admittances (about 1e4 times the core shunt) and the shunt in one system;
# the measured relative error is at most 1.1e-12, so 1e-9 leaves a margin of
# about 1000 while staying ten thousand times below the smallest rule
# difference tested here (Kersting against the unit's own half winding: 2.7 %).
const TERMINAL_TEST_RTOL = 1e-9

# Current injected at each fixed node of a primitive (nodes, Y) when `fixed`
# pins node voltages; all other nodes float (zero injection).
function _ts_terminal(nodes, Y, fixed::Dict)
    fx = [findfirst(==(n), nodes) for n in keys(fixed)]
    vx = ComplexF64[fixed[n] for n in keys(fixed)]
    fr = setdiff(eachindex(nodes), fx)
    vf = -(Y[fr, fr] \ (Y[fr, fx] * vx))
    ix = Y[fx, fx] * vx + Y[fx, fr] * vf
    Dict(n => ix[k] for (k, n) in enumerate(keys(fixed)))
end
_ts_power(fixed, I) = sum(fixed[k] * conj(I[k]) for k in keys(fixed))
_ts_node(b, t) = (String(b), String(t))

_ts_dy(; S=400e3, vf=10000.0, vt=400.0, extra=Dict{String,Any}()) = merge(Dict{String,Any}(
    "bus_from" => "hv", "bus_to" => "lv",
    "terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3", "n"],
    "v_nom_from" => vf, "v_nom_to" => vt, "s_rating" => S), extra)
_ts_ct(; S=25e3, vf=7200.0, vt=120.0, extra=Dict{String,Any}()) = merge(Dict{String,Any}(
    "bus_from" => "hv", "bus_to" => "lv",
    "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n", "2"],
    "v_nom_from" => vf, "v_nom_to" => vt, "s_rating" => S), extra)
_ts_net(subtype, t; id="tx", meta=nothing) = begin
    net = Dict{String,Any}("transformer" => Dict{String,Any}(subtype => Dict{String,Any}(id => t)))
    meta === nothing || (net["meta"] = meta)
    net
end
function _ts_cfg(; kw...)
    cfg = deepcopy(_TS._DEFAULT_CONFIG)
    s = cfg["augment"]["transformer_snap"]
    s["enabled"] = true
    for (k, v) in kw
        s[String(k)] = v
    end
    cfg
end
function _ts_snap(net; kw...)
    entries = _TS.TransformEntry[]
    _TS._apply_transformer_snap!(net, entries, _ts_cfg(; kw...)["augment"]["transformer_snap"])
    entries
end

const EU400 = "EU-548-T1-3P-Dyn-400V-400kVA"      # uk 4 %, Pk 4600 W, P0 430 W, taps ±5 %
const QLD315 = "AU-QLD-3P-Dyn11-433V-315kVA"      # uk 4 %, Pk 3900 W, P0 360 W, i0 0.8 %
const NA25 = "NA-1P-CT-OH-120-240V-25kVA"         # uk 1.40 %, uk_half 1.92 %, Pk 227 W, P0 76 W

@testset "Reference unit parameters" begin
    @testset "delta_wye: hand values" begin
        p = transformer_unit_parameters(EU400, _ts_dy(), "delta_wye")
        f = p.fields
        @test p.rule === nothing && p.note === nothing
        # r = 4600/400e3 = 0.0115, x = √(0.04² − 0.0115²); half on each side.
        # HV base 10000²/400e3 = 250 Ω, LV base 400²/400e3 = 0.4 Ω.
        r, x = 0.0115, sqrt(0.04^2 - 0.0115^2)
        @test f["r_series_from"] ≈ 0.00575 * 250 rtol=RTOL_IDENTITY
        @test f["x_series_from"] ≈ x / 2 * 250 rtol=RTOL_IDENTITY
        @test f["r_series_to"] ≈ 0.00575 * 0.4 rtol=RTOL_IDENTITY
        @test f["x_series_to"] ≈ x / 2 * 0.4 rtol=RTOL_IDENTITY
        # Wye-side per-phase conductance: 430 W = 3·g·(400/√3)², g = 3·430/400².
        @test f["g_no_load"] ≈ 3 * 430 / 400^2 rtol=RTOL_IDENTITY
        @test !haskey(f, "b_no_load")          # EU 548/2014 states no magnetizing current
        @test f["tap_min"] ≈ 0.95 rtol=RTOL_IDENTITY
        @test f["tap_max"] ≈ 1.05 rtol=RTOL_IDENTITY
        # No-load current 0.8 % with a loss component 360/315e3 = 0.114 %: the
        # reactive part is √(0.008² − (360/315e3)²), and Q0 = 3·|b|·(433/√3)².
        q = transformer_unit_parameters(QLD315, _ts_dy(S=315e3, vf=11000.0, vt=433.0), "delta_wye").fields
        @test q["b_no_load"] ≈ -sqrt(0.008^2 - (360 / 315e3)^2) * 315e3 * 3 / 433^2 rtol=RTOL_IDENTITY
        # A record passed directly gives the same as its id.
        @test transformer_unit_parameters(transformer_unit(EU400), _ts_dy(), "delta_wye").fields == f
    end

    @testset "nameplate tests on the snapped primitive" begin
        a = cis(-2pi / 3)
        for (id, S, vf, vt, r, uk, p0, i0) in ((EU400, 400e3, 10000.0, 400.0, 4600 / 400e3, 0.04, 430.0, 0.0),
                                                (QLD315, 315e3, 11000.0, 433.0, 3900 / 315e3, 0.04, 360.0, 0.008))
            t = _ts_dy(S=S, vf=vf, vt=vt)
            merge!(t, transformer_unit_parameters(id, t, "delta_wye").fields)
            nodes, Y = _TS.transformer_yprim(t, "delta_wye")
            # Short-circuit: balanced HV voltages, LV terminals all at zero.
            sc = Dict{Tuple{String,String},ComplexF64}(_ts_node("hv", "1") => 1, _ts_node("hv", "2") => a,
                                                       _ts_node("hv", "3") => a^2)
            for k in ("1", "2", "3", "n")
                sc[_ts_node("lv", k)] = 0
            end
            z = 1 / _ts_terminal(nodes, Y, sc)[_ts_node("hv", "1")] / (vf^2 / S)
            @test z ≈ complex(r, sqrt(uk^2 - r^2)) rtol=TERMINAL_TEST_RTOL
            # Open-circuit: rated LV voltages, HV floating (one HV node fixes the
            # potential of the isolated winding).
            v = vt / sqrt(3)
            oc = Dict{Tuple{String,String},ComplexF64}(_ts_node("lv", "1") => v, _ts_node("lv", "2") => v * a,
                _ts_node("lv", "3") => v * a^2, _ts_node("lv", "n") => 0, _ts_node("hv", "1") => 0)
            s0 = _ts_power(oc, _ts_terminal(nodes, Y, oc))
            @test real(s0) ≈ p0 rtol=TERMINAL_TEST_RTOL
            # The no-load current times the rated voltage is the apparent
            # power of the test, |S0| = I0·S; with no stated current only the
            # loss flows.
            i0 == 0 ? (@test abs(imag(s0)) <= TERMINAL_TEST_RTOL * p0) :
                      (@test abs(s0) ≈ i0 * S rtol=TERMINAL_TEST_RTOL)
        end
    end

    @testset "center_tap: half-winding rules" begin
        # r = 227/25e3, x = √(0.014² − r²). Full-winding test: primary to both legs
        # in series (outer terminals shorted); half-winding test: primary to leg 1
        # (terminal 1 shorted to the center tap), leg 2 open.
        r = 227 / 25e3; x = sqrt(0.014^2 - r^2); zb = 7200^2 / 25e3
        expected_half = Dict("unit" => 0.0192,
                             "kersting_interlaced" => abs(complex(1.5r, 1.2x)),
                             "rh15_xh20" => abs(complex(1.5r, 2.0x)))
        for rule in ("unit", "kersting_interlaced", "rh15_xh20")
            t = _ts_ct()
            p = transformer_unit_parameters(NA25, t, "center_tap"; half_winding_rule=rule)
            @test p.rule == rule && p.note === nothing
            merge!(t, p.fields)
            # P0 = 76 W across leg 1 at its 120 V rating: g = 76/120².
            @test t["g_no_load"] ≈ 76 / 120^2 rtol=RTOL_IDENTITY
            # Resistance split 0.5r primary, r each leg, for every rule.
            @test t["r_series_from"] ≈ 0.5r * zb rtol=RTOL_IDENTITY
            @test t["r_series_to"] ≈ r * 120^2 / 25e3 rtol=RTOL_IDENTITY
            series = delete!(copy(t), "g_no_load")
            nodes, Y = _TS.transformer_yprim(series, "center_tap")
            hv = Dict{Tuple{String,String},ComplexF64}(_ts_node("hv", "1") => 1, _ts_node("hv", "n") => 0)
            full = merge(hv, Dict(_ts_node("lv", "1") => 0.0im, _ts_node("lv", "2") => 0.0im))
            half = merge(hv, Dict(_ts_node("lv", "1") => 0.0im, _ts_node("lv", "n") => 0.0im))
            zf = 1 / _ts_terminal(nodes, Y, full)[_ts_node("hv", "1")] / zb
            zh = 1 / _ts_terminal(nodes, Y, half)[_ts_node("hv", "1")] / zb
            @test zf ≈ complex(r, x) rtol=TERMINAL_TEST_RTOL     # every rule keeps uk
            @test abs(zh) ≈ expected_half[rule] rtol=TERMINAL_TEST_RTOL
            @test real(zh) ≈ 1.5r rtol=TERMINAL_TEST_RTOL
            # Open circuit at 120 V on each leg: only leg 1 carries the core.
            oc = Dict{Tuple{String,String},ComplexF64}(_ts_node("lv", "1") => 120, _ts_node("lv", "n") => 0,
                _ts_node("lv", "2") => -120, _ts_node("hv", "n") => 0)
            @test real(_ts_power(oc, _ts_terminal(nodes, _TS.transformer_yprim(t, "center_tap")[2], oc))) ≈
                  76 rtol=TERMINAL_TEST_RTOL
        end
        # The rules against the Snohomish half-winding value 1.92 %: Kersting
        # 1.5r + j1.2x = 1.87 % (2.7 % low), rh15_xh20 1.5r + j2x = 2.53 % (32 % high).
        @test 0.97 < expected_half["kersting_interlaced"] / 0.0192 < 0.98
        @test 1.31 < expected_half["rh15_xh20"] / 0.0192 < 1.33
    end

    @testset "center_tap: fallback to the interlaced split" begin
        u = transformer_unit(NA25)
        kers = transformer_unit_parameters(u, _ts_ct(), "center_tap"; half_winding_rule="kersting_interlaced").fields
        r, x = u.r_pu, u.x_pu
        # s = √(uk_half² − 2.25r²)/x must lie in [1, 2]: s = 1 needs
        # uk_half = |1.5r + jx|, s = 2 needs |1.5r + j2x|.
        for (uk_half, why) in ((nothing, "states no half-winding"),
                               (0.99 * abs(complex(1.5r, x)), "negative arm reactance"),
                               (1.01 * abs(complex(1.5r, 2x)), "negative arm reactance"),
                               (1.0r, "not above its half-winding resistance"))   # uk_half² < 2.25r²
            p = transformer_unit_parameters(merge(u, (uk_half_pu=uk_half,)), _ts_ct(), "center_tap")
            @test p.rule == "kersting_interlaced"
            @test occursin(why, p.note)
            @test p.fields == kers
        end
        # The interval ends themselves are reproduced (a zero arm reactance).
        for (s, uk_half) in ((1, abs(complex(1.5r, x))), (2, abs(complex(1.5r, 2x))))
            p = transformer_unit_parameters(merge(u, (uk_half_pu=uk_half * (1 + (s == 1 ? 1 : -1) * 1e-14),)),
                                            _ts_ct(), "center_tap")
            @test p.rule == "unit"
        end
    end

    @testset "per-unit transfer to another rating" begin
        # A 350 kVA record with the 400 kVA unit: the per-unit values are kept on
        # the record's own base, so the short-circuit test still returns uk.
        t = _ts_dy(S=350e3)
        merge!(t, transformer_unit_parameters(EU400, t, "delta_wye").fields)
        @test t["r_series_from"] ≈ 0.00575 * 10000^2 / 350e3 rtol=RTOL_IDENTITY
        @test t["g_no_load"] ≈ 430 / 400e3 * 350e3 * 3 / 400^2 rtol=RTOL_IDENTITY
    end

    @testset "wye_delta and single_phase conversions" begin
        a = cis(-2pi / 3)
        # No library unit is wye_delta or a loss-bearing single-phase unit; the
        # EU record relabeled exercises the conversion for those subtypes.
        u = transformer_unit(EU400)
        yd = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
            "terminal_map_from" => ["1", "2", "3", "n"], "terminal_map_to" => ["1", "2", "3"],
            "v_nom_from" => 10000.0, "v_nom_to" => 400.0, "s_rating" => 400e3)
        merge!(yd, transformer_unit_parameters(merge(u, (subtype="wye_delta",)), yd, "wye_delta").fields)
        # The data model holds the wye_delta core as its per-phase wye
        # equivalent: 430 W = 3·g·(400/√3)² = g·400². The open-circuit test
        # below confirms it on the primitive.
        @test yd["g_no_load"] ≈ 430 / 400^2 rtol=RTOL_IDENTITY
        nodes, Y = _TS.transformer_yprim(yd, "wye_delta")
        v = 400 / sqrt(3)
        oc = Dict{Tuple{String,String},ComplexF64}(_ts_node("lv", "1") => v, _ts_node("lv", "2") => v * a,
            _ts_node("lv", "3") => v * a^2, _ts_node("hv", "n") => 0)
        @test real(_ts_power(oc, _ts_terminal(nodes, Y, oc))) ≈ 430 rtol=TERMINAL_TEST_RTOL
        sc = Dict{Tuple{String,String},ComplexF64}(_ts_node("hv", "1") => 1, _ts_node("hv", "2") => a,
            _ts_node("hv", "3") => a^2, _ts_node("hv", "n") => 0, _ts_node("lv", "1") => 0,
            _ts_node("lv", "2") => 0, _ts_node("lv", "3") => 0)
        @test 1 / _ts_terminal(nodes, Y, sc)[_ts_node("hv", "1")] / 250 ≈
              complex(0.0115, sqrt(0.04^2 - 0.0115^2)) rtol=TERMINAL_TEST_RTOL

        sp = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
            "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
            "v_nom_from" => 10000.0, "v_nom_to" => 400.0, "s_rating" => 400e3)
        merge!(sp, transformer_unit_parameters(merge(u, (subtype="single_phase",)), sp, "single_phase").fields)
        # One coil: base V²/S on each side, g = P0/V².
        @test sp["r_series_to"] ≈ 0.00575 * 0.4 rtol=RTOL_IDENTITY
        @test sp["g_no_load"] ≈ 430 / 400^2 rtol=RTOL_IDENTITY
        nodes, Y = _TS.transformer_yprim(sp, "single_phase")
        sc = Dict{Tuple{String,String},ComplexF64}(_ts_node("hv", "1") => 1, _ts_node("hv", "n") => 0,
            _ts_node("lv", "1") => 0, _ts_node("lv", "n") => 0)
        @test 1 / _ts_terminal(nodes, Y, sc)[_ts_node("hv", "1")] / 250 ≈
              complex(0.0115, sqrt(0.04^2 - 0.0115^2)) rtol=TERMINAL_TEST_RTOL
    end

    @testset "units without losses and argument errors" begin
        # The SWER isolating unit states uk only: no leakage, no no-load.
        swer = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
            "terminal_map_from" => ["1", "2"], "terminal_map_to" => ["1", "n"],
            "v_nom_from" => 22000.0, "v_nom_to" => 12700.0, "s_rating" => 63e3)
        f = transformer_unit_parameters("AU-WA-HP-1P-SWER-ISO-63kVA", swer, "single_phase").fields
        @test !any(haskey(f, k) for k in ("r_series_from", "x_series_to", "g_no_load", "b_no_load"))
        @test haskey(f, "tap_min")
        @test_throws ArgumentError transformer_unit_parameters(EU400, _ts_dy(), "wye_delta")   # subtype differs
        @test_throws ArgumentError transformer_unit_parameters(EU400, _ts_dy(), "n_winding")
        @test_throws ArgumentError transformer_unit_parameters(EU400, delete!(_ts_dy(), "s_rating"), "delta_wye")
        @test_throws ArgumentError transformer_unit_parameters(EU400, _ts_dy(vt=0.0), "delta_wye")
        @test_throws ArgumentError transformer_unit_parameters(NA25, _ts_ct(), "center_tap"; half_winding_rule="other")
        @test_throws ArgumentError transformer_unit_parameters("no-such-unit", _ts_dy(), "delta_wye")
        bank = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
            "terminal_map_from" => ["1", "2", "3", "n"], "terminal_map_to" => ["1", "2", "3", "n"],
            "v_nom_from" => 10000.0, "v_nom_to" => 400.0, "s_rating" => 400e3)
        @test_throws ArgumentError transformer_unit_parameters(merge(transformer_unit(EU400), (subtype="single_phase",)),
                                                               bank, "single_phase")
    end
end

@testset "augment_case transformer snap pass" begin
    @testset "off by default; option errors" begin
        net = _ts_net("delta_wye", _ts_dy())
        net′, m = augment_case(net)
        @test !any(e -> startswith(e.rule, "transformer_snap"), m.entries)
        @test net′["transformer"]["delta_wye"]["tx"] == net["transformer"]["delta_wye"]["tx"]
        @test !haskey(get(net′, "meta", Dict()), "provenance") ||
              !haskey(net′["meta"]["provenance"], "transformer_snap")
        @test_throws ArgumentError _ts_snap(_ts_net("delta_wye", _ts_dy()))               # no region
        @test_throws ArgumentError _ts_snap(_ts_net("delta_wye", _ts_dy()); region="XX")
        @test_throws ArgumentError _ts_snap(_ts_net("delta_wye", _ts_dy()); region="EU", mode="overwrite")
        @test_throws ArgumentError _ts_snap(_ts_net("delta_wye", _ts_dy()); region="EU", rating_mismatch="nearest")
        @test_throws ArgumentError _ts_snap(_ts_net("delta_wye", _ts_dy()); region="EU", fields=["shunt"])
        @test_throws ArgumentError _ts_snap(_ts_net("delta_wye", _ts_dy()); region="EU", half_winding_rule="x")
        @test_throws ArgumentError _ts_snap(_ts_net("delta_wye", _ts_dy()); region="EU", voltage_rtol=0.0)
        @test_throws ArgumentError _ts_snap(_ts_net("delta_wye", _ts_dy()); region="EU", voltage_rtol=1.0)
        # Disabled: options are not validated and nothing happens.
        net = _ts_net("delta_wye", _ts_dy())
        e = _TS.TransformEntry[]
        _TS._apply_transformer_snap!(net, e, Dict{String,Any}("enabled" => false, "region" => "XX"))
        @test isempty(e) && !haskey(net, "meta")
    end

    @testset "fill_missing writes absent fields and records them" begin
        net = _ts_net("delta_wye", _ts_dy(); id="t1")
        cfg = _ts_cfg(region="EU", series=["EU-548-T1"])
        net′, m = augment_case(net; config=cfg)
        t = net′["transformer"]["delta_wye"]["t1"]
        snaps = filter(e -> startswith(e.rule, "transformer_snap"), m.entries)
        @test sort!([e.field for e in snaps]) ==
              sort!(["r_series_from", "r_series_to", "x_series_from", "x_series_to", "g_no_load"])
        @test all(e -> e.rule == "transformer_snap:$EU400" && e.confidence === :heuristic &&
                       e.component_type === :transformer && e.component_id == "delta_wye/t1" &&
                       e.old_value === nothing && e.new_value == t[e.field], snaps)
        @test all(e -> occursin("not the installed one", e.note) && occursin("eu_548_2014", e.note), snaps)
        @test t["r_series_from"] ≈ 0.00575 * 250 rtol=RTOL_IDENTITY
        @test !haskey(t, "tap_min") && !haskey(t, "b_no_load")
        @test !haskey(net["transformer"]["delta_wye"]["t1"], "r_series_from")   # input untouched
        rec = net′["meta"]["provenance"]["transformer_snap"]["delta_wye/t1"]
        @test rec["status"] == "snapped" && rec["unit"] == EU400 && rec["region"] == "EU"
        @test rec["mode"] == "fill_missing" && rec["rating_transfer"] === false
        @test rec["half_winding_rule"] === nothing
        @test rec["fields_kept"] == Dict("b_no_load" => "the unit states no magnetizing current")
        @test rec["basis"]["pk_W"] == "source:eu_548_2014"
        @test rec["basis"]["uk_percent"] == "assumption:eu_customary_uk"
        # The manifest serializes.
        js = JSON3.read(JSON3.write(manifest_to_dict(m)))
        @test any(e -> e["rule"] == "transformer_snap:$EU400", js["entries"])
        # Round trip through the file format keeps the values and the record.
        rt = parse_bmopf(sprint(io -> write_bmopf(net′, io)); from_string=true)
        @test rt["transformer"]["delta_wye"]["t1"]["x_series_to"] ≈ t["x_series_to"] rtol=RTOL_IDENTITY
        @test rt["meta"]["provenance"]["transformer_snap"]["delta_wye/t1"]["unit"] == EU400
        # Snapping again changes nothing: every field is now supplied.
        _, m2 = augment_case(net′; config=cfg)
        @test !any(e -> startswith(e.rule, "transformer_snap:"), m2.entries)
    end

    @testset "fill_missing respects what is supplied" begin
        r_only = _ts_dy(extra=Dict{String,Any}("r_series_from" => 1.0, "r_series_to" => 0.001))
        net = _ts_net("delta_wye", r_only)
        e = _ts_snap(net; region="EU", series=["EU-548-T1"])
        t = net["transformer"]["delta_wye"]["tx"]
        @test t["r_series_from"] == 1.0 && t["r_series_to"] == 0.001          # kept
        @test sort!([x.field for x in e]) == ["g_no_load", "x_series_from", "x_series_to"]
        # One winding of a pair supplied: the pair is left alone, with the reason.
        half = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("x_series_from" => 5.0)))
        _ts_snap(half; region="EU", series=["EU-548-T1"])
        th = half["transformer"]["delta_wye"]["tx"]
        @test !haskey(th, "x_series_to") && haskey(th, "r_series_to")
        @test half["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]["fields_kept"]["x_series_from/x_series_to"] ==
              "only one winding's value is supplied"
        # The legacy lumped field counts as supplied.
        lumped = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("r_series" => 0.002, "x_series" => 0.007)))
        _ts_snap(lumped; region="EU", series=["EU-548-T1"])
        tl = lumped["transformer"]["delta_wye"]["tx"]
        @test !haskey(tl, "r_series_from") && !haskey(tl, "x_series_from") && haskey(tl, "g_no_load")
        @test lumped["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]["fields_kept"]["r_series_from/r_series_to"] ==
              "supplied as r_series"
        # An explicit zero means an ideal winding and is kept, unless zeros are missing.
        zero = _ts_dy(extra=Dict{String,Any}("r_series_from" => 0.0, "r_series_to" => 0.0,
                                              "g_no_load" => 0.0))
        nz = _ts_net("delta_wye", deepcopy(zero))
        _ts_snap(nz; region="EU", series=["EU-548-T1"])
        @test nz["transformer"]["delta_wye"]["tx"]["r_series_from"] == 0.0
        @test nz["transformer"]["delta_wye"]["tx"]["g_no_load"] == 0.0
        nz2 = _ts_net("delta_wye", deepcopy(zero))
        e2 = _ts_snap(nz2; region="EU", series=["EU-548-T1"], treat_zero_as_missing=true)
        @test nz2["transformer"]["delta_wye"]["tx"]["r_series_from"] ≈ 0.00575 * 250 rtol=RTOL_IDENTITY
        @test only(filter(x -> x.field == "g_no_load", e2)).old_value == 0.0
        # An explicit no_load_shunt is kept whole.
        nls = Dict{String,Any}("G" => [0.0], "B" => [0.0])
        ns = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("no_load_shunt" => nls)))
        _ts_snap(ns; region="EU", series=["EU-548-T1"])
        @test !haskey(ns["transformer"]["delta_wye"]["tx"], "g_no_load")
        @test ns["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]["fields_kept"]["no_load"] ==
              "an explicit no_load_shunt is supplied"
    end

    @testset "replace mode and field groups" begin
        old = _ts_dy(extra=Dict{String,Any}("r_series" => 0.002, "x_series" => 0.007,
            "r_series_from" => 9.0, "g_no_load" => 1.0))
        net = _ts_net("delta_wye", old)
        e = _ts_snap(net; region="EU", series=["EU-548-T1"], mode="replace")
        t = net["transformer"]["delta_wye"]["tx"]
        @test t["r_series_from"] ≈ 0.00575 * 250 rtol=RTOL_IDENTITY
        @test t["g_no_load"] ≈ 3 * 430 / 400^2 rtol=RTOL_IDENTITY
        @test !haskey(t, "r_series") && !haskey(t, "x_series") && !haskey(t, "no_load_shunt")
        byfield = Dict(x.field => x for x in e)
        @test byfield["r_series_from"].old_value == 9.0
        @test byfield["r_series"].old_value == 0.002 && byfield["r_series"].new_value === nothing
        @test byfield["g_no_load"].old_value == 1.0
        # Field groups: taps only when asked; no_load alone leaves leakage absent.
        n1 = _ts_net("delta_wye", _ts_dy())
        _ts_snap(n1; region="EU", series=["EU-548-T1"], fields=["taps"])
        t1 = n1["transformer"]["delta_wye"]["tx"]
        @test t1["tap_min"] ≈ 0.95 rtol=RTOL_IDENTITY
        @test t1["tap_max"] ≈ 1.05 rtol=RTOL_IDENTITY
        @test !haskey(t1, "r_series_from") && !haskey(t1, "g_no_load")
        n2 = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("tap_min" => 0.9)))
        _ts_snap(n2; region="EU", series=["EU-548-T1"], fields=["taps"])
        @test n2["transformer"]["delta_wye"]["tx"]["tap_min"] == 0.9 &&
              !haskey(n2["transformer"]["delta_wye"]["tx"], "tap_max")
        n3 = _ts_net("delta_wye", _ts_dy())
        _ts_snap(n3; region="EU", series=["EU-548-T1"], fields=["no_load"])
        @test haskey(n3["transformer"]["delta_wye"]["tx"], "g_no_load") &&
              !haskey(n3["transformer"]["delta_wye"]["tx"], "r_series_from")
        # A unit without losses gives no leakage and says why.
        sw = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
            "terminal_map_from" => ["1", "2"], "terminal_map_to" => ["1", "n"],
            "v_nom_from" => 22000.0, "v_nom_to" => 12700.0, "s_rating" => 63e3)
        n4 = _ts_net("single_phase", sw)
        e4 = _ts_snap(n4; region="AU-WA")
        @test isempty(e4)
        kept = n4["meta"]["provenance"]["transformer_snap"]["single_phase/tx"]["fields_kept"]
        @test kept["leakage"] == "the unit states no load loss, so its X/R is unknown"
        @test kept["g_no_load"] == "the unit states no no-load loss"
    end

    @testset "zero placeholders, kept shunts, reruns and tap ranges" begin
        # Zero placeholders read as missing are removed with the fill: a zero
        # second leg would leave one leg ideal, and a lumped field beside the
        # split ones is refused by the parser.
        z = Dict{String,Any}(k => 0.0 for k in ("r_series_from", "x_series_from", "r_series_to",
                                                "x_series_to", "r_series_to_2", "x_series_to_2"))
        ct = _ts_net("center_tap", _ts_ct(extra=z))
        _ts_snap(ct; region="US", mounting="pad", treat_zero_as_missing=true)
        t = ct["transformer"]["center_tap"]["tx"]
        @test !haskey(t, "r_series_to_2") && !haskey(t, "x_series_to_2")
        @test t["r_series_to"] > 0 && t["x_series_to"] > 0
        lz = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("r_series" => 0.0, "x_series" => 0.0)))
        _ts_snap(lz; region="EU", series=["EU-548-T1"], treat_zero_as_missing=true)
        t = lz["transformer"]["delta_wye"]["tx"]
        @test !haskey(t, "r_series") && !haskey(t, "x_series")
        @test t["r_series_from"] ≈ 0.00575 * 250 rtol=RTOL_IDENTITY
        # Without treat_zero_as_missing the zeros are data and nothing moves.
        lz2 = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("r_series" => 0.0, "x_series" => 0.0)))
        _ts_snap(lz2; region="EU", series=["EU-548-T1"])
        @test lz2["transformer"]["delta_wye"]["tx"]["r_series"] == 0.0 &&
              !haskey(lz2["transformer"]["delta_wye"]["tx"], "r_series_from")

        # replace keeps an explicit no_load_shunt when the unit states only one
        # of its components (EU units state no magnetizing current) ...
        shunt = Dict{String,Any}("winding" => 2, "g" => 1e-3, "b" => -5e-3)
        sh = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("no_load_shunt" => deepcopy(shunt))))
        _ts_snap(sh; region="EU", series=["EU-548-T2"], mode="replace")
        t = sh["transformer"]["delta_wye"]["tx"]
        @test t["no_load_shunt"] == shunt && !haskey(t, "g_no_load") && !haskey(t, "b_no_load")
        @test occursin("no_load_shunt is kept",
                       sh["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]["fields_kept"]["no_load"])
        # ... and replaces it when the unit states both (QLD 315 kVA: P0 and i0).
        sq = _ts_net("delta_wye", _ts_dy(S=315e3, vf=11000.0, vt=433.0,
                                         extra=Dict{String,Any}("no_load_shunt" => deepcopy(shunt))))
        _ts_snap(sq; region="AU-QLD", mode="replace")
        t = sq["transformer"]["delta_wye"]["tx"]
        @test !haskey(t, "no_load_shunt") && haskey(t, "g_no_load") && haskey(t, "b_no_load")

        # A second run that writes nothing, or a run with another region, keeps
        # the record of the unit whose values the case carries.
        rr = _ts_net("delta_wye", _ts_dy(S=315e3, vf=11000.0, vt=433.0))
        _ts_snap(rr; region="AU-QLD")
        first_rec = deepcopy(rr["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"])
        @test length(first_rec["fields_written"]) == 6
        e2 = _ts_snap(rr; region="AU-QLD")
        @test isempty(filter(e -> e.field != "(transformer_snap_skipped)", e2))
        @test rr["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"] == first_rec
        _ts_snap(rr; region="EU")
        @test rr["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"] == first_rec

        # Taps: a stored tap outside the unit's range keeps the range out; one
        # supplied bound is kept with its reason. EU range: ±5 % → 0.95–1.05.
        tp = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("tap" => 1.1)))
        _ts_snap(tp; region="EU", series=["EU-548-T1"], fields=["taps"])
        t = tp["transformer"]["delta_wye"]["tx"]
        @test !haskey(t, "tap_min") && !haskey(t, "tap_max")
        @test occursin("outside the unit's range",
                       tp["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]["fields_kept"]["taps"])
        tin = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("tap" => 1.02)))
        _ts_snap(tin; region="EU", series=["EU-548-T1"], fields=["taps"])
        @test tin["transformer"]["delta_wye"]["tx"]["tap_min"] ≈ 0.95 rtol=RTOL_IDENTITY
        one = _ts_net("delta_wye", _ts_dy(extra=Dict{String,Any}("tap_min" => 0.9)))
        _ts_snap(one; region="EU", series=["EU-548-T1"], fields=["taps"])
        @test one["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]["fields_kept"]["taps"] ==
              "only one of tap_min and tap_max is supplied"
        # Entries name the transformer with its subtype.
        e = _ts_snap(_ts_net("delta_wye", _ts_dy()); region="EU", series=["EU-548-T1"])
        @test all(x -> x.component_id == "delta_wye/tx", e)
        # An empty field list is an option error.
        @test_throws ArgumentError _ts_snap(_ts_net("delta_wye", _ts_dy()); region="EU", fields=String[])
    end

    @testset "unmatched transformers are recorded, not guessed" begin
        # EU Tier 1 and Tier 2 both have a 400 kVA unit: ambiguous without a series.
        net = _ts_net("delta_wye", _ts_dy())
        e = _ts_snap(net; region="EU")
        @test only(e).field == "(transformer_snap_skipped)" && only(e).new_value === nothing
        @test occursin("ambiguous", only(e).note)
        @test net["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]["status"] == "ambiguous"
        @test !haskey(net["transformer"]["delta_wye"]["tx"], "r_series_from")
        # 350 kVA is not an EU rating: skipped by default, transferred with per_unit.
        off = _ts_net("delta_wye", _ts_dy(S=350e3))
        @test only(_ts_snap(off; region="EU", series=["EU-548-T1"])).field == "(transformer_snap_skipped)"
        @test off["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]["status"] == "off_series"
        # The nearest rating by ratio: 350/315 = 1.11 against 400/350 = 1.14, so
        # the 315 kVA unit (Pk 3900 W) on the record's 350 kVA base.
        pu = _ts_net("delta_wye", _ts_dy(S=350e3))
        e = _ts_snap(pu; region="EU", series=["EU-548-T1"], rating_mismatch="per_unit")
        rec = pu["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]
        @test rec["status"] == "snapped" && rec["rating_transfer"] === true
        @test rec["unit"] == "EU-548-T1-3P-Dyn-400V-315kVA" && rec["unit_s_rating_VA"] == 315e3
        @test all(x -> occursin("no longer the reference unit itself", x.note), e)
        @test pu["transformer"]["delta_wye"]["tx"]["r_series_from"] ≈ 3900 / 315e3 / 2 * 10000^2 / 350e3 rtol=RTOL_IDENTITY
        # 11 kV is not an EU primary; n_winding is not applicable; both recorded.
        nv = _ts_net("delta_wye", _ts_dy(vf=11000.0))
        _ts_snap(nv; region="EU", series=["EU-548-T1"])
        @test nv["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]["status"] == "no_match"
        nw = Dict{String,Any}("transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}("x" => Dict{String,Any}())))
        @test isempty(_ts_snap(nw; region="EU"))     # n_winding is not a snap subtype
        @test !haskey(nw, "meta")
    end

    @testset "center_tap through the pass" begin
        # Pole- and pad-mounted 25 kVA units differ: ambiguous unless a mounting is given.
        net = _ts_net("center_tap", _ts_ct())
        _ts_snap(net; region="US")
        @test net["meta"]["provenance"]["transformer_snap"]["center_tap/tx"]["status"] == "ambiguous"
        net = _ts_net("center_tap", _ts_ct())
        e = _ts_snap(net; region="US", mounting="pole")
        rec = net["meta"]["provenance"]["transformer_snap"]["center_tap/tx"]
        @test rec["unit"] == NA25 && rec["half_winding_rule"] == "unit"
        @test all(x -> occursin("half-winding rule unit", x.note), e)
        kers = _ts_net("center_tap", _ts_ct())
        _ts_snap(kers; region="US", mounting="pole", half_winding_rule="kersting_interlaced")
        @test kers["meta"]["provenance"]["transformer_snap"]["center_tap/tx"]["half_winding_rule"] == "kersting_interlaced"
        # A separately supplied second leg counts as supplied (fill_missing) and
        # is removed by a replacement.
        leg2 = _ts_net("center_tap", _ts_ct(extra=Dict{String,Any}("r_series_to_2" => 0.01)))
        _ts_snap(leg2; region="US", mounting="pole")
        @test !haskey(leg2["transformer"]["center_tap"]["tx"], "r_series_to")
        rep = _ts_net("center_tap", _ts_ct(extra=Dict{String,Any}("r_series_to_2" => 0.01)))
        _ts_snap(rep; region="US", mounting="pole", mode="replace")
        @test !haskey(rep["transformer"]["center_tap"]["tx"], "r_series_to_2")
        # A case at 50 Hz does not take the 60 Hz units.
        hz = _ts_net("center_tap", _ts_ct(); meta=Dict{String,Any}("frequency" => 50.0))
        _ts_snap(hz; region="US", mounting="pole")
        @test hz["meta"]["provenance"]["transformer_snap"]["center_tap/tx"]["status"] == "no_match"
        @test hz["meta"]["frequency"] == 50.0       # existing meta kept
    end

    @testset "teaching fixtures: snapped units pass the reference check and solve" begin
        ours = ("W.PROV.XFMR_Z_ATYPICAL", "W.PROV.XFMR_XR_ATYPICAL", "W.PROV.XFMR_LOSS_ATYPICAL")
        # EU fixture with its leakage removed, snapped to Tier 1.
        eu = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json"))
        sub = eu["transformer"]["delta_wye"]["sub"]
        for k in ("r_series_from", "x_series_from", "r_series_to", "x_series_to")
            delete!(sub, k)
        end
        cfg = _ts_cfg(region="EU", series=["EU-548-T1"])
        cfg["provenance"]["transformer_reference"]["region"] = "EU"
        cfg["provenance"]["transformer_reference"]["series"] = ["EU-548-T1"]
        eu′, _ = augment_case(eu; config=cfg)
        rep = analyze(eu′; config=cfg)
        @test !any(x -> x.code in ours, rep.findings)
        # The snap adds no schema finding to what the other passes give.
        @test _ts_schema_codes(eu′) == _ts_schema_codes(_ts_unsnapped(eu, cfg))
        # The split-phase fixture is flagged on its impedance and X/R (see the
        # reference-check tests); replacing it with the pole unit clears them.
        na = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "na_mgn_split_phase.json"))
        cfg = _ts_cfg(region="US", mounting="pole", mode="replace")
        cfg["provenance"]["transformer_reference"]["region"] = "US"
        @test any(x -> x.code in ours, analyze(na; config=cfg).findings)
        na′, m = augment_case(na; config=cfg)
        @test !any(x -> x.code in ours, analyze(na′; config=cfg).findings)
        @test _ts_schema_codes(na′) == _ts_schema_codes(_ts_unsnapped(na, cfg))
        if _TS_HAS_SOLVER
            res = solve_pf(eu′; optimizer=Main.Ipopt.Optimizer)
            @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
            res = solve_pf(na′; optimizer=Main.Ipopt.Optimizer)
            @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        else
            @test_skip "Requires JuMP and Ipopt"
        end
    end
end

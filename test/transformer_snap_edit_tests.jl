# TransformerSnapEdit: a scenario edit that replaces transformer data with a
# reference unit's, for sweeps over plausible units.
#
# Expected values are independent of the code under test:
# - hand values from the units' published numbers: the resistance split
#   r_from = ½·(Pk/S)·V_from²/S (and the same on the secondary), the
#   full-winding impedance of a center-tapped unit zh + zl/2 = uk in per unit;
# - which unit is lowest or highest is read from the published values (EU
#   548/2014 Tier 1 and Tier 2 load losses at 400 kVA, 4600 W and 3250 W; the
#   US 25 kVA pole- and pad-mounted impedances, 1.40 % and 1.30 %);
# - the sweep compares losses through physics: at equal impedance, the unit
#   with the larger load loss must give the larger network loss.

using Test
using JSON3
using BMOPFTools

const _TE = BMOPFTools
const _TE_HAS_SOLVER = isdefined(Main, :_HAS_JUMP_IPOPT) && Main._HAS_JUMP_IPOPT
const _TE_EU = joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json")
const _TE_NA = joinpath(@__DIR__, "data", "profiler_systems", "na_mgn_split_phase.json")
const _TE_EU_T1 = "EU-548-T1-3P-Dyn-400V-400kVA"    # uk 4 %, Pk 4600 W
const _TE_EU_T2 = "EU-548-T2-3P-Dyn-400V-400kVA"    # uk 4 %, Pk 3250 W
const _TE_QLD315 = "AU-QLD-3P-Dyn11-433V-315kVA"    # uk 4 %, Pk 3900 W
const _TE_NA25_OH = "NA-1P-CT-OH-120-240V-25kVA"    # uk 1.40 %, Pk 227 W
const _TE_NA25_PAD = "NA-1P-CT-PAD-120-240V-25kVA"  # uk 1.30 %, Pk 227 W

_te_dy(; S=400e3, vf=10000.0, vt=400.0, extra=Dict{String,Any}()) = merge(Dict{String,Any}(
    "bus_from" => "hv", "bus_to" => "lv",
    "terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3", "n"],
    "v_nom_from" => vf, "v_nom_to" => vt, "s_rating" => S), extra)
_te_ct(; S=25e3, extra=Dict{String,Any}()) = merge(Dict{String,Any}(
    "bus_from" => "hv", "bus_to" => "lv",
    "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n", "2"],
    "v_nom_from" => 7200.0, "v_nom_to" => 120.0, "s_rating" => S), extra)
_te_net(pairs...) = begin
    xs = Dict{String,Any}()
    for (st, id, t) in pairs
        get!(xs, st, Dict{String,Any}())[id] = t
    end
    Dict{String,Any}("transformer" => xs)
end
_te_err(f) = try
    f(); nothing
catch err
    err
end
_te_choice(p) = Dict(c["transformer"] => c["unit"] for c in p.selections[1]["choices"])
# Entries name the transformer "<subtype>/<id>"; keyed here by the bare id.
_te_id(e) = String(last(split(e.component_id, '/')))
_te_fields(p) = Dict((_te_id(e), e.field) => e.new_value for e in p.entries
                     if e.component_type === :transformer)

@testset "TransformerSnapEdit" begin
    @testset "keywords are validated" begin
        net = _te_net(("delta_wye", "tx", _te_dy()))
        bad(; kw...) = _te_err(() -> preview_scenario(net, [TransformerSnapEdit(; kw...)]))
        for (kw, msg) in (((region="EU", pick=:median), "pick must be one of"),
                          ((region="EU", unit=_TE_EU_T1, pick=:lowest_uk), "a unit or a pick"),
                          ((unit="no-such-unit",), "unknown reference transformer unit"),
                          ((region="Atlantis",), "region"),
                          ((), "region"),
                          ((region="EU", fields=String[]), "fields must not be empty"),
                          ((region="EU", fields=["impedance"]), "fields must be among"),
                          ((region="EU", half_winding_rule="guess"), "half_winding_rule"),
                          ((region="EU", rating_mismatch=:nearest), "rating_mismatch"),
                          ((region="EU", voltage_rtol=1.5), "voltage_rtol"),
                          ((region="EU", transformer_ids=String[]), "must not be empty"),
                          ((region="EU", transformer_ids=["tx", "tx"]), "duplicates"),
                          ((region="EU", transformer_ids=:some), ":all or a vector"),
                          ((transformer_ids=["tx"], unit=Dict("other" => _TE_EU_T1)),
                           "no single_phase"))
            err = bad(; kw...)
            @test err isa ArgumentError && occursin(msg, err.msg)
        end
        @test_throws ArgumentError TransformerSnapEdit(region=1)
        @test_throws ArgumentError TransformerSnapEdit(voltage_rtol=true)
        # Accepted spellings normalize to the stored types.
        e = TransformerSnapEdit(transformer_ids=:tx_rule, region=:EU, series="EU-548-T1", fields="taps")
        # A Symbol is a selection rule (only :all is valid), not an id.
        @test e.transformer_ids === :tx_rule && e.region == "EU" && e.series == ["EU-548-T1"]
        @test e.fields == ["taps"]
    end

    @testset "selection: unknown, ambiguous and qualified ids" begin
        net = _te_net(("delta_wye", "tx", _te_dy()), ("wye_delta", "tx", _te_dy()),
                      ("delta_wye", "sub", _te_dy()))
        e(ids) = TransformerSnapEdit(transformer_ids=ids, region="EU", series="EU-548-T1")
        err = _te_err(() -> preview_scenario(net, [e(["nope"])]))
        @test err isa ArgumentError && occursin("no single_phase", err.msg)
        err = _te_err(() -> preview_scenario(net, [e(["tx"])]))
        @test err isa ArgumentError && occursin("\"delta_wye/tx\"", err.msg) &&
              occursin("\"wye_delta/tx\"", err.msg)
        err = _te_err(() -> preview_scenario(net, [e(["n_winding/tx"])]))
        @test err isa ArgumentError && occursin("no n_winding transformer", err.msg)
        err = _te_err(() -> preview_scenario(net, [e(["sub", "delta_wye/sub"])]))
        @test err isa ArgumentError && occursin("selects a transformer twice", err.msg)
        p = preview_scenario(net, [e(["delta_wye/tx", "sub"])])
        @test p.selections[1]["selected"] == ["delta_wye/tx", "delta_wye/sub"]
        @test p.selections[1]["explicit"] === true
        # An n_winding unit is outside the edit, even under :all.
        nw = deepcopy(net)
        nw["transformer"]["n_winding"] = Dict{String,Any}("big" => Dict{String,Any}("windings" => []))
        p = preview_scenario(nw, [TransformerSnapEdit(region="EU", series="EU-548-T1")])
        @test !any(occursin("n_winding", s) for s in p.selections[1]["selected"])
        # The wye_delta record is a 10 kV/400 V Yd unit: the library has none, so
        # under :all it is excluded with a reason, not an error.
        @test any(f -> f.code == "I.SCENARIO.EXCLUDED" && f.component_id == "wye_delta/tx" &&
                       f.detail["reason"] == "no_match", p.findings)
    end

    @testset "pick = :match follows match_transformer_unit" begin
        net = _te_net(("delta_wye", "tx", _te_dy()))
        # Tier 1 and Tier 2 differ at 400 kVA: ambiguous without a series.
        p = preview_scenario(net, [TransformerSnapEdit(region="EU")])
        @test isempty(p.selections[1]["selected"]) && isempty(p.entries)
        ex = only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED")
        @test ex.detail["reason"] == "ambiguous" && ex.component_id == "delta_wye/tx"
        @test any(f -> f.code == "W.SCENARIO.EMPTY_SELECTION", p.findings)
        # The same transformer named explicitly is an error with a remedy.
        err = _te_err(() -> preview_scenario(net, [TransformerSnapEdit(transformer_ids="tx", region="EU")]))
        @test err isa ArgumentError && occursin("ambiguous", err.msg) && occursin("series", err.msg)
        p = preview_scenario(net, [TransformerSnapEdit(region="EU", series="EU-548-T1")])
        @test _te_choice(p) == Dict("delta_wye/tx" => _TE_EU_T1)
        # Hand value: r_from = ½·(4600/400e3)·10000²/400e3 = 1.4375 Ω.
        @test _te_fields(p)[("tx", "r_series_from")] ≈ 1.4375 rtol = RTOL_IDENTITY
        # Off the series' ratings: :skip excludes, :per_unit transfers.
        off = _te_net(("delta_wye", "tx", _te_dy(S=350e3, vt=433.0, vf=11000.0)))
        p = preview_scenario(off, [TransformerSnapEdit(region="AU-QLD")])
        @test only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] == "off_series"
        p = preview_scenario(off, [TransformerSnapEdit(region="AU-QLD", rating_mismatch=:per_unit)])
        @test _te_choice(p) == Dict("delta_wye/tx" => _TE_QLD315)
        @test p.selections[1]["choices"][1]["rating_transfer"] === true
        # Per-unit transfer: r_from = ½·(3900/315e3)·11000²/350e3.
        @test _te_fields(p)[("tx", "r_series_from")] ≈ 0.5 * (3900 / 315e3) * 11000^2 / 350e3 rtol = RTOL_IDENTITY
        @test all(e -> occursin("per-unit values of the 315.0 kVA unit", e.note),
                  filter(e -> e.component_type === :transformer, p.entries))
    end

    @testset "lowest_uk and highest_uk bracket the candidates" begin
        # Equal impedance (4 %): the tie is broken by the load loss.
        net = _te_net(("delta_wye", "tx", _te_dy()))
        lo = preview_scenario(net, [TransformerSnapEdit(region="EU", pick=:lowest_uk)])
        hi = preview_scenario(net, [TransformerSnapEdit(region="EU", pick=:highest_uk)])
        @test _te_choice(lo) == Dict("delta_wye/tx" => _TE_EU_T2)
        @test _te_choice(hi) == Dict("delta_wye/tx" => _TE_EU_T1)
        @test _te_fields(lo)[("tx", "r_series_from")] ≈ 0.5 * (3250 / 400e3) * 1e8 / 400e3 rtol = RTOL_IDENTITY
        @test _te_fields(hi)[("tx", "r_series_from")] ≈ 0.5 * (4600 / 400e3) * 1e8 / 400e3 rtol = RTOL_IDENTITY
        # Different impedance: US 25 kVA split-phase units, pad 1.30 %, pole 1.40 %;
        # the mounting ambiguity of pick = :match does not apply.
        ct = _te_net(("center_tap", "tx", _te_ct()))
        lo = preview_scenario(ct, [TransformerSnapEdit(region="US", pick=:lowest_uk)])
        hi = preview_scenario(ct, [TransformerSnapEdit(region="US", pick=:highest_uk)])
        @test _te_choice(lo) == Dict("center_tap/tx" => _TE_NA25_PAD)
        @test _te_choice(hi) == Dict("center_tap/tx" => _TE_NA25_OH)
        # The full-winding short-circuit impedance zh + zl/2, in per unit, is the
        # unit's uk (zh on 7200²/S, zl on the per-leg 120²/S).
        for (p, uk) in ((lo, 0.013), (hi, 0.014))
            f = _te_fields(p)
            zh = complex(f[("tx", "r_series_from")], f[("tx", "x_series_from")]) / (7200.0^2 / 25e3)
            zl = complex(f[("tx", "r_series_to")], f[("tx", "x_series_to")]) / (120.0^2 / 25e3)
            @test abs(zh + zl / 2) ≈ uk rtol = RTOL_IDENTITY
            @test real(zh + zl / 2) ≈ 227 / 25e3 rtol = RTOL_IDENTITY
        end
        # A pick still needs a compatible unit: 50 Hz split-phase has none.
        hz = deepcopy(ct); hz["meta"] = Dict{String,Any}("frequency" => 50.0)
        p = preview_scenario(hz, [TransformerSnapEdit(region="US", pick=:highest_uk)])
        @test only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] == "no_match"
        # Bracketing off the series' ratings needs rating_mismatch = :per_unit.
        off = _te_net(("center_tap", "tx", _te_ct(S=30e3)))
        p = preview_scenario(off, [TransformerSnapEdit(region="US", pick=:lowest_uk)])
        @test only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] == "off_series"
        p = preview_scenario(off, [TransformerSnapEdit(region="US", pick=:lowest_uk, rating_mismatch=:per_unit)])
        @test _te_choice(p) == Dict("center_tap/tx" => _TE_NA25_PAD)     # 25 kVA is nearer 30 than 37.5
        @test p.selections[1]["choices"][1]["rating_transfer"] === true
        # √(25·37.5) kVA is equally far from both ratings by ratio: no transfer.
        mid = _te_net(("center_tap", "tx", _te_ct(S=sqrt(25e3 * 37.5e3))))
        p = preview_scenario(mid, [TransformerSnapEdit(region="US", pick=:highest_uk, rating_mismatch=:per_unit)])
        @test only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] == "ambiguous"
    end

    @testset "mounting and series narrow pick = :match" begin
        # US 25 kVA: the pad-mounted unit is 1.30 %, the overhead one 1.40 %.
        net = _te_net(("center_tap", "ct", _te_ct()))
        net["meta"] = Dict{String,Any}("frequency" => 60.0)
        p = preview_scenario(net, [TransformerSnapEdit(region="US", mounting="pad")])
        @test _te_choice(p) == Dict("center_tap/ct" => _TE_NA25_PAD)
        p = preview_scenario(net, [TransformerSnapEdit(region="US", mounting="pole")])
        @test _te_choice(p) == Dict("center_tap/ct" => _TE_NA25_OH)
        # Without it the two units are ambiguous, and the transformer is excluded.
        p = preview_scenario(net, [TransformerSnapEdit(region="US")])
        @test only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] == "ambiguous"
        # A mounting no unit of the region has is an error, not an empty match.
        @test_throws ArgumentError preview_scenario(net, [TransformerSnapEdit(region="US", mounting="vault")])
        # A wider voltage tolerance lets a 415 V record take the 400 V unit.
        v415 = _te_net(("delta_wye", "tx", _te_dy(vt=415.0)))
        p = preview_scenario(v415, [TransformerSnapEdit(region="EU", series="EU-548-T1")])
        @test only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] == "no_match"
        p = preview_scenario(v415, [TransformerSnapEdit(region="EU", series="EU-548-T1", voltage_rtol=0.05)])
        @test _te_choice(p) == Dict("delta_wye/tx" => _TE_EU_T1)
    end

    @testset "an explicit unit is checked against the transformer" begin
        net = _te_net(("delta_wye", "tx", _te_dy()), ("delta_wye", "qld", _te_dy(S=315e3, vf=11000.0, vt=433.0)))
        p = preview_scenario(net, [TransformerSnapEdit(transformer_ids="tx", unit=_TE_EU_T2)])
        @test _te_choice(p) == Dict("delta_wye/tx" => _TE_EU_T2)
        p = preview_scenario(net, [TransformerSnapEdit(unit=Dict("tx" => _TE_EU_T1, "qld" => _TE_QLD315))])
        @test _te_choice(p) == Dict("delta_wye/tx" => _TE_EU_T1, "delta_wye/qld" => _TE_QLD315)
        @test p.selections[1]["explicit"] === true
        # Wrong voltages: explicit → error; under :all → excluded.
        err = _te_err(() -> preview_scenario(net, [TransformerSnapEdit(transformer_ids="qld", unit=_TE_EU_T1)]))
        @test err isa ArgumentError && occursin("unit_incompatible", err.msg)
        p = preview_scenario(net, [TransformerSnapEdit(unit=_TE_EU_T1)])
        @test _te_choice(p) == Dict("delta_wye/tx" => _TE_EU_T1)
        @test only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] == "unit_incompatible"
        # Wrong rating: an error unless the transfer is asked for.
        r = _te_net(("delta_wye", "tx", _te_dy(S=500e3)))
        err = _te_err(() -> preview_scenario(r, [TransformerSnapEdit(transformer_ids="tx", unit=_TE_EU_T1)]))
        @test err isa ArgumentError && occursin("unit_off_rating", err.msg) && occursin("per_unit", err.msg)
        p = preview_scenario(r, [TransformerSnapEdit(transformer_ids="tx", unit=_TE_EU_T1, rating_mismatch=:per_unit)])
        @test _te_fields(p)[("tx", "r_series_from")] ≈ 0.5 * (4600 / 400e3) * 1e8 / 500e3 rtol = RTOL_IDENTITY
        # Wrong frequency: a 50 Hz unit on a case that states 60 Hz.
        hz = _te_net(("delta_wye", "tx", _te_dy()))
        hz["meta"] = Dict{String,Any}("frequency" => 60.0)
        err = _te_err(() -> preview_scenario(hz, [TransformerSnapEdit(transformer_ids="tx", unit=_TE_EU_T1)]))
        @test err isa ArgumentError && occursin("unit_incompatible", err.msg)
        # A transformer with no rating cannot be compared with any unit.
        nr = _te_dy(); delete!(nr, "s_rating")
        na = _te_net(("delta_wye", "tx", nr))
        err = _te_err(() -> preview_scenario(na, [TransformerSnapEdit(transformer_ids="tx", unit=_TE_EU_T1)]))
        @test err isa ArgumentError && occursin("not_applicable", err.msg)
        p = preview_scenario(na, [TransformerSnapEdit(region="EU", pick=:lowest_uk)])
        @test only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] == "not_applicable"
    end

    @testset "the unit's set replaces the transformer data" begin
        t = _te_dy(extra=Dict{String,Any}("r_series" => 0.1, "x_series" => 0.4,
                                          "no_load_shunt" => Dict{String,Any}("g" => 1e-6),
                                          "tap_min" => 0.9, "tap_max" => 1.1, "x_series_from" => 9.0))
        net = _te_net(("delta_wye", "tx", t))
        p = preview_scenario(net, [TransformerSnapEdit(unit=_TE_EU_T1)])
        f = _te_fields(p)
        for k in ("r_series_from", "r_series_to", "x_series_from", "x_series_to")
            @test f[("tx", k)] isa Real
        end
        # The EU unit states no magnetizing current, so replacing the explicit
        # no_load_shunt would drop its susceptance: the shunt is kept whole.
        @test !haskey(f, ("tx", "no_load_shunt")) && !haskey(f, ("tx", "g_no_load"))
        for k in ("r_series", "x_series")
            @test haskey(f, ("tx", k)) && f[("tx", k)] === nothing    # removed, old value in the entry
        end
        old = Dict((_te_id(e), e.field) => e.old_value for e in p.entries)
        @test old[("tx", "x_series_from")] == 9.0 && old[("tx", "r_series")] == 0.1
        # Taps are outside the default fields.
        @test !haskey(f, ("tx", "tap_min"))
        out, _ = apply_scenario(net, [TransformerSnapEdit(unit=_TE_EU_T1)])
        tx = out["transformer"]["delta_wye"]["tx"]
        @test !haskey(tx, "r_series") && haskey(tx, "no_load_shunt") && tx["tap_min"] == 0.9
        rec = out["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]
        @test rec["unit"] == _TE_EU_T1 && rec["mode"] == "scenario" && rec["pick"] == "unit"
        @test occursin("no_load_shunt is kept", rec["fields_kept"]["no_load"])
        # Without a shunt, the unit's no-load loss is written and the missing
        # magnetizing current is recorded.
        ns = deepcopy(net); delete!(ns["transformer"]["delta_wye"]["tx"], "no_load_shunt")
        out, _ = apply_scenario(ns, [TransformerSnapEdit(unit=_TE_EU_T1)])
        rec = out["meta"]["provenance"]["transformer_snap"]["delta_wye/tx"]
        @test haskey(out["transformer"]["delta_wye"]["tx"], "g_no_load") && haskey(rec["fields_kept"], "b_no_load")
        @test net["transformer"]["delta_wye"]["tx"]["r_series"] == 0.1   # input untouched
        # fields = ["taps"]: only the tap range (EU unit: ±5 % → 0.95/1.05).
        out, _ = apply_scenario(net, [TransformerSnapEdit(unit=_TE_EU_T1, fields=["taps"])])
        tx = out["transformer"]["delta_wye"]["tx"]
        @test tx["tap_min"] ≈ 0.95 rtol = RTOL_IDENTITY
        @test tx["tap_max"] ≈ 1.05 rtol = RTOL_IDENTITY
        @test tx["r_series"] == 0.1 && tx["x_series_from"] == 9.0
        # Every change is a :heuristic entry naming the unit; the note warns
        # that the unit is plausible, not installed.
        _, m = apply_scenario(net, [TransformerSnapEdit(unit=_TE_EU_T1)]; name="eu-t1")
        @test all(e -> e.confidence === :heuristic && e.rule == "scenario_transformer_snap:$_TE_EU_T1", m.entries)
        @test all(e -> occursin("eu-t1", e.note), m.entries)
        @test all(e -> occursin("not the installed one", e.note),
                  filter(e -> e.component_type === :transformer, m.entries))
    end

    @testset "a unit with no values is excluded; unit keys resolve; ids may contain a slash" begin
        # A unit that states none of the selected values changes nothing: the
        # AU-WA split-phase units state an impedance but no losses.
        wa = _te_net(("center_tap", "t1", Dict{String,Any}("bus_from" => "a", "bus_to" => "b",
            "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n", "2"],
            "v_nom_from" => 12700.0, "v_nom_to" => 240.0, "s_rating" => 25e3,
            "r_series_from" => 1.0, "x_series_from" => 2.0, "r_series_to" => 0.01, "x_series_to" => 0.02)))
        for pk in (:lowest_uk, :highest_uk)
            p = preview_scenario(wa, [TransformerSnapEdit(region="AU-WA", pick=pk)])
            @test isempty(p.entries) && isempty(p.selections[1]["choices"])
            @test only(f for f in p.findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] ==
                  "unit_states_no_values"
        end
        # series as a Symbol is an argument error, not a MethodError.
        @test_throws ArgumentError TransformerSnapEdit(region="EU", series=:x)
        # Per-transformer unit keys are compared after resolution.
        net = _te_net(("delta_wye", "tx", _te_dy()))
        p = preview_scenario(net, [TransformerSnapEdit(transformer_ids=["delta_wye/tx"], unit=Dict("tx" => _TE_EU_T2))])
        @test _te_choice(p) == Dict("delta_wye/tx" => _TE_EU_T2)
        err = _te_err(() -> preview_scenario(net, [TransformerSnapEdit(unit=Dict("tx" => _TE_EU_T1, "delta_wye/tx" => _TE_EU_T2))]))
        @test err isa ArgumentError && occursin("twice", err.msg)
        # An id that itself contains "/" is an id.
        sl = _te_net(("delta_wye", "feeder/tx", _te_dy()))
        p = preview_scenario(sl, [TransformerSnapEdit(transformer_ids="feeder/tx", unit=_TE_EU_T1)])
        @test _te_choice(p) == Dict("delta_wye/feeder/tx" => _TE_EU_T1)
        # Entries name the transformer with its subtype.
        @test all(e -> startswith(e.component_id, "delta_wye/") || e.component_type === :meta, p.entries)
    end

    @testset "center_tap half-winding rule is recorded" begin
        ct = _te_net(("center_tap", "tx", _te_ct(extra=Dict{String,Any}("r_series_to_2" => 0.01))))
        out, m = apply_scenario(ct, [TransformerSnapEdit(unit=_TE_NA25_OH, half_winding_rule="kersting_interlaced")])
        tx = out["transformer"]["center_tap"]["tx"]
        @test !haskey(tx, "r_series_to_2")
        # Kersting's interlaced split: zh = 0.5r + j0.8x, zl = r + j0.4x on the
        # unit's own r and x (per unit), so x_from/x_to = 0.8/0.4 · (vf²/vt²).
        @test tx["x_series_from"] / tx["x_series_to"] ≈ 2 * 7200.0^2 / 120.0^2 rtol = RTOL_IDENTITY
        rec = out["meta"]["provenance"]["transformer_snap"]["center_tap/tx"]
        @test rec["half_winding_rule"] == "kersting_interlaced"
        @test all(e -> occursin("half-winding rule kersting_interlaced", e.note),
                  filter(e -> e.component_type === :transformer, m.entries))
    end

    @testset "preview equals apply; idempotent; serializable" begin
        eu = parse_bmopf(_TE_EU)
        e = TransformerSnapEdit(region="EU", pick=:highest_uk)
        p = preview_scenario(eu, [e]; name="hi")
        @test !haskey(get(eu, "meta", Dict()), "provenance") ||
              !haskey(eu["meta"]["provenance"], "transformer_snap")      # preview writes nothing
        out, m = apply_scenario(eu, [e]; name="hi")
        @test [(x.component_id, x.field, x.new_value) for x in p.entries] ==
              [(x.component_id, x.field, x.new_value) for x in m.entries]
        @test m.edit_selections[1]["choices"] == p.selections[1]["choices"]
        out2, m2 = apply_scenario(out, [e]; name="hi")
        @test _TE._case_hash(out2) == _TE._case_hash(out)
        @test all(x -> x.old_value == x.new_value, filter(x -> x.component_type === :transformer, m2.entries))
        # Manifest, recipe and edited case survive JSON.
        d = JSON3.read(JSON3.write(manifest_to_dict(m)), Dict{String,Any})
        ed = only(d["recipe"]["parameters"]["edits"])
        @test ed["type"] == "TransformerSnapEdit" && ed["parameters"]["pick"] == "highest_uk"
        @test d["edit_selections"][1]["choices"][1]["unit"] == _TE_EU_T1
        rt = parse_bmopf(sprint(io -> write_bmopf(out, io)); from_string=true)
        @test rt["meta"]["provenance"]["transformer_snap"]["delta_wye/sub"]["unit"] == _TE_EU_T1
        cs = CaseScenario(name="hi", edits=[TransformerSnapEdit(unit=Dict("sub" => _TE_EU_T2))])
        js = JSON3.read(JSON3.write(_TE._recipe_to_dict(cs)), Dict{String,Any})
        @test only(js["parameters"]["edits"])["parameters"]["unit"] == Dict("sub" => _TE_EU_T2)
        # The summary names the edit and its selection.
        s = sprint(io -> render_scenario(p; io))
        @test occursin("TransformerSnapEdit", s) && occursin("selected 1", s)
    end

    @testset "every exclusion reason is documented" begin
        doc = read(joinpath(@__DIR__, "..", "docs", "src", "findings.md"), String)
        row = match(r"\| \[`TransformerSnapEdit`\]\(@ref\)(.*?)\n\n"s, doc)
        @test row !== nothing
        for r in ("not_applicable", "no_match", "ambiguous", "off_series",
                  "unit_incompatible", "unit_off_rating", "unit_states_no_values")
            @test row !== nothing && occursin("`$r`", row.captures[1])
            @test !isempty(_TE._reason_hint(TransformerSnapEdit(region="EU"), r))
        end
    end

    @testset "run_case_sweep over the bracketing units" begin
        if _TE_HAS_SOLVER
            eu = parse_bmopf(_TE_EU)
            low = CaseScenario(name="lowest", edits=[TransformerSnapEdit(region="EU", pick=:lowest_uk)])
            high = CaseScenario(name="highest", edits=[TransformerSnapEdit(region="EU", pick=:highest_uk)])
            rows = run_case_sweep(eu, [low, high]; solve=n -> solve_pf(n; optimizer=Main.Ipopt.Optimizer))
            @test all(r -> r["status"] == "completed", rows)
            @test rows[1]["case_sha256"] != rows[2]["case_sha256"]
            units = [r["manifest"]["edit_selections"][1]["choices"][1]["unit"] for r in rows]
            @test units == [_TE_EU_T2, _TE_EU_T1]
            # Equal impedance, larger load loss: the network loss must be larger.
            @test rows[2]["metrics"]["p_loss"] > rows[1]["metrics"]["p_loss"]
        else
            @test_skip "Requires JuMP and Ipopt"
        end
    end
end

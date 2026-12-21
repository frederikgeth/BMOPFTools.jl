# Matching transformers to reference units, and the reference-unit check of
# `analyze` (provenance.transformer_reference).
#
# Expected bands and values are computed by hand in the comments from the
# source values of data/transformer_types.toml (the Energex impedance ladder,
# the EU 548/2014 tables, the AS 2374.1.2 MEPS efficiencies, the Snohomish PUD
# impedances) and the IEC 60076-1
# tolerances, not read back from the code under test.

using Test
using JSON3
using BMOPFTools

const _TM = BMOPFTools

# A delta_wye unit whose leakage is `uk` with resistance `r` (per unit of S),
# split equally between the windings on their own bases.
function _tm_dy(; S=315e3, vf=11000.0, vt=433.0, r=4460 / 315e3, uk=0.04, x=nothing,
                extra=Dict{String,Any}())
    x === nothing && (x = sqrt(uk^2 - r^2))
    zbf, zbt = vf^2 / S, vt^2 / S
    t = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
        "terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3", "n"],
        "v_nom_from" => vf, "v_nom_to" => vt, "s_rating" => S,
        "r_series_from" => r / 2 * zbf, "x_series_from" => x / 2 * zbf,
        "r_series_to" => r / 2 * zbt, "x_series_to" => x / 2 * zbt)
    merge!(t, extra)
end

_tm_net(subtype, t; id="tx", meta=nothing) = begin
    net = Dict{String,Any}("transformer" => Dict{String,Any}(subtype => Dict{String,Any}(id => t)))
    meta === nothing || (net["meta"] = meta)
    net
end

# A center_tap unit from per-unit star arms on the bases of the check:
# zh on v_nom_from²/S, zl on v_nom_to²/S (each leg).
function _tm_ct(zh, zl; S=25e3, vf=7200.0, vt=120.0)
    Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
        "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n", "2"],
        "v_nom_from" => vf, "v_nom_to" => vt, "s_rating" => S,
        "r_series_from" => real(zh) * vf^2 / S, "x_series_from" => imag(zh) * vf^2 / S,
        "r_series_to" => real(zl) * vt^2 / S, "x_series_to" => imag(zl) * vt^2 / S)
end

_tm_cfg(; kw...) = begin
    c = deepcopy(_TM._DEFAULT_CONFIG["provenance"]["transformer_reference"])
    for (k, v) in kw
        c[String(k)] = v
    end
    c
end

function _tm_check(net; kw...)
    f = _TM.Finding[]
    res = _TM._check_transformer_reference(net, f; cfg=_tm_cfg(; kw...))
    f, res
end

_tm_codes(f) = sort!([x.code for x in f])

# Hand-computed values below are written to six significant figures.
const HAND_SIXFIG_RTOL = 1e-5

@testset "Reference transformer unit matching" begin
    @testset "exact match" begin
        net = _tm_net("delta_wye", _tm_dy())
        m = match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD")
        @test m.status === :matched
        @test m.unit == "AU-QLD-3P-Dyn11-433V-315kVA"
        @test !m.rating_transfer && isempty(m.reason)
        c = only(filter(c -> c.unit == m.unit, m.candidates))
        @test c.compatible
        @test c.evidence["voltage"].unit == (11000.0, 433.0)
        @test c.evidence["voltage"].deviation == 0.0
        @test c.evidence["rating"].ok && c.evidence["subtype"].ok
        @test c.evidence["frequency"].ok && c.evidence["frequency"].case === nothing
        # Every other QLD rating is a candidate that fails only the rating.
        others = filter(c -> c.unit != m.unit, m.candidates)
        @test length(others) == 8
        @test all(c -> c.compatible && !c.evidence["rating"].ok, others)
        # 22 kV and 33 kV primaries carry the same parameters.
        for vf in (22000.0, 33000.0)
            n2 = _tm_net("delta_wye", _tm_dy(; vf))
            @test match_transformer_unit(n2, "delta_wye", "tx"; region = "AU-QLD").unit == m.unit
        end
    end

    @testset "voltage tolerance" begin
        # 433/415 - 1 = 4.3 %, outside the default 3 % and inside 5 %.
        net = _tm_net("delta_wye", _tm_dy(; vt=415.0))
        m = match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD")
        @test m.status === :no_match
        @test occursin("11000/433", m.reason) && occursin("3.0 %", m.reason)
        @test all(c -> !c.compatible, m.candidates)
        @test match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD",
                                     voltage_rtol = 0.05).status === :matched
        # The same 415 V unit is a Horizon Power rating in AU-WA.
        @test match_transformer_unit(net, "delta_wye", "tx"; region = "AU-WA").unit ==
              "AU-WA-HP-3P-Dyn1-415V-315kVA"
    end

    @testset "frequency" begin
        net = _tm_net("delta_wye", _tm_dy(); meta = Dict{String,Any}("frequency" => 60))
        m = match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD")
        @test m.status === :no_match && occursin("60.0 Hz", m.reason)
        net["meta"]["frequency"] = 50
        @test match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD").status === :matched
        # A frequency from_dss took from PowerIO is OpenDSS's default for a
        # deck that states none, not a statement: it is ignored. An override is
        # a statement.
        net["meta"]["frequency"] = 60
        net["_meta"] = Dict{String,Any}("frequency_source" => "powerio")
        @test match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD").status === :matched
        net["_meta"]["frequency_source"] = "override"
        @test match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD").status === :no_match
        delete!(net, "_meta")
        # A malformed frequency is ignored rather than trusted.
        net["meta"]["frequency"] = "fifty"
        @test match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD").status === :matched
    end

    @testset "ambiguity and preference" begin
        eu = _tm_net("delta_wye", _tm_dy(; S=400e3, vf=20000.0, vt=400.0))
        m = match_transformer_unit(eu, "delta_wye", "tx"; region = "EU")
        @test m.status === :ambiguous && m.unit === nothing
        @test occursin("EU-548-T1-3P-Dyn-400V-400kVA", m.reason) &&
              occursin("EU-548-T2-3P-Dyn-400V-400kVA", m.reason)
        m = match_transformer_unit(eu, "delta_wye", "tx"; region = "EU",
                                   series = ["EU-548-T2", "EU-548-T1"])
        @test m.unit == "EU-548-T2-3P-Dyn-400V-400kVA"
        @test match_transformer_unit(eu, "delta_wye", "tx"; region = "EU",
                                     series = "EU-548-T1").unit == "EU-548-T1-3P-Dyn-400V-400kVA"
        # A series that does not exist is an error, not an empty filter.
        @test_throws ArgumentError match_transformer_unit(eu, "delta_wye", "tx"; region = "EU",
                                                          series = "EU-548-T9")
        # A caller-supplied pool replaces the library.
        pool = [transformer_unit("EU-548-T1-3P-Dyn-400V-400kVA")]
        @test match_transformer_unit(eu, "delta_wye", "tx"; region = "EU", units = pool).unit ==
              "EU-548-T1-3P-Dyn-400V-400kVA"

        # Split-phase: pad-mounted and overhead units of one rating differ.
        ct = _tm_net("center_tap", _tm_ct(0.005 + 0.005im, 0.01 + 0.01im))
        m = match_transformer_unit(ct, "center_tap", "tx"; region = "US")
        @test m.status === :ambiguous
        @test match_transformer_unit(ct, "center_tap", "tx"; region = "US",
                                     mounting = "pad").unit == "NA-1P-CT-PAD-120-240V-25kVA"
        @test match_transformer_unit(ct, "center_tap", "tx"; region = "US",
                                     mounting = "pole").unit == "NA-1P-CT-OH-120-240V-25kVA"
        # The per-leg v_nom_to is compared with half the unit's 240 V winding.
        c = first(m.candidates)
        @test c.evidence["voltage"].case == (7200.0, 240.0)
    end

    @testset "rating off the series" begin
        net = _tm_net("delta_wye", _tm_dy(; S=400e3))
        m = match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD")
        @test m.status === :off_series && m.unit === nothing
        @test occursin("315 kVA and 500 kVA", m.reason)
        # |log(400/315)| = 0.239 > |log(500/400)| = 0.223: 500 kVA is nearer.
        m = match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD",
                                   rating_mismatch = :per_unit)
        @test m.status === :matched && m.rating_transfer
        @test m.unit == "AU-QLD-3P-Dyn11-433V-500kVA"
        # At the geometric mean of 100 and 200 kVA neither is nearer.
        net = _tm_net("delta_wye", _tm_dy(; S=sqrt(100e3 * 200e3)))
        m = match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD",
                                   rating_mismatch = :per_unit)
        @test m.status === :ambiguous && m.rating_transfer
        # Below the smallest and above the largest rating there is one neighbor.
        for (S, unit) in ((10e3, "AU-QLD-3P-Dyn11-433V-25kVA"), (3000e3, "AU-QLD-3P-Dyn11-433V-1500kVA"))
            net = _tm_net("delta_wye", _tm_dy(; S))
            m = match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD")
            @test m.status === :off_series
            @test match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD",
                                         rating_mismatch = :per_unit).unit == unit
        end
    end

    @testset "single-phase SWER isolating unit" begin
        t = Dict{String,Any}("bus_from" => "mv", "bus_to" => "swer",
            "terminal_map_from" => ["1", "2"], "terminal_map_to" => ["1"],
            "v_nom_from" => 22000.0, "v_nom_to" => 12700.0, "s_rating" => 200e3)
        m = match_transformer_unit(_tm_net("single_phase", t), "single_phase", "tx"; region = "AU-WA")
        @test m.unit == "AU-WA-HP-1P-SWER-ISO-200kVA"
        # A three-coil bank is not one unit.
        bank = merge(copy(t), Dict{String,Any}("terminal_map_from" => ["1", "2", "3", "n"],
                                               "terminal_map_to" => ["1", "2", "3", "n"]))
        m = match_transformer_unit(_tm_net("single_phase", bank), "single_phase", "tx"; region = "AU-WA")
        @test m.status === :not_applicable && occursin("bank", m.reason)
    end

    @testset "not applicable and no unit" begin
        nw = _tm_net("n_winding", Dict{String,Any}("windings" => Any[]))
        m = match_transformer_unit(nw, "n_winding", "tx"; region = "EU")
        @test m.status === :not_applicable && isempty(m.candidates)
        t = _tm_dy(); delete!(t, "v_nom_to")
        @test match_transformer_unit(_tm_net("delta_wye", t), "delta_wye", "tx";
                                     region = "AU-QLD").status === :not_applicable
        t = _tm_dy(); t["s_rating"] = 0.0
        @test match_transformer_unit(_tm_net("delta_wye", t), "delta_wye", "tx";
                                     region = "AU-QLD").status === :not_applicable
        t = _tm_dy(); t["s_rating"] = true
        @test match_transformer_unit(_tm_net("delta_wye", t), "delta_wye", "tx";
                                     region = "AU-QLD").status === :not_applicable
        m = match_transformer_unit(_tm_net("wye_delta", _tm_dy()), "wye_delta", "tx"; region = "AU-QLD")
        @test m.status === :no_match && occursin("no wye_delta unit", m.reason)
    end

    @testset "argument errors" begin
        net = _tm_net("delta_wye", _tm_dy())
        @test_throws ArgumentError match_transformer_unit(net, "delta_wye", "tx"; region = "")
        @test_throws ArgumentError match_transformer_unit(net, "delta_wye", "tx"; region = "Mars")
        @test_throws ArgumentError match_transformer_unit(net, "delta_wye", "nope"; region = "AU-QLD")
        @test_throws ArgumentError match_transformer_unit(net, "single_phase", "tx"; region = "AU-QLD")
        @test_throws ArgumentError match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD",
                                                          rating_mismatch = :nearest)
        @test_throws ArgumentError match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD",
                                                          voltage_rtol = 0)
        @test_throws ArgumentError match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD",
                                                          voltage_rtol = 1.5)
        # A series or mounting no unit of the region has is a typo, not a filter.
        err = try match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD", series = "EU-548-T1") catch e; e end
        @test err isa ArgumentError && occursin("unknown series", err.msg)
        err = try match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD", mounting = "podmount") catch e; e end
        @test err isa ArgumentError && occursin("mounting", err.msg)
        # Mounting words are matched without regard to case.
        ct = _tm_net("center_tap", _tm_ct(0.005 + 0.008im, 0.01 + 0.006im))
        @test match_transformer_unit(ct, "center_tap", "tx"; region = "US", mounting = "Pad").unit ==
              "NA-1P-CT-PAD-120-240V-25kVA"
    end
end

@testset "Reference transformer unit matching: tolerance boundary and shared pool" begin
    # 433 V against a 420 V record deviates by 433/420 − 1 = 3.095 %.
    net = _tm_net("delta_wye", _tm_dy(; vt=420.0))
    @test match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD", voltage_rtol = 0.031).status == :matched
    @test match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD", voltage_rtol = 0.0309).status == :no_match
    # A pool built once for a loop gives the answer of a fresh match, and the
    # same record for a second transformer with the same rating and voltages.
    net = _tm_net("delta_wye", _tm_dy())
    t = net["transformer"]["delta_wye"]["tx"]
    pool = _TM._unit_pool(; region = "AU-QLD")
    a = _TM._match_unit(net, "delta_wye", "tx", t; pool)
    fresh = match_transformer_unit(net, "delta_wye", "tx"; region = "AU-QLD")
    @test (a.status, a.unit, a.rating_transfer) == (fresh.status, fresh.unit, fresh.rating_transfer)
    @test a.unit == "AU-QLD-3P-Dyn11-433V-315kVA"
    @test _TM._match_unit(net, "delta_wye", "other", copy(t); pool) === a
    # A different rating is not served from the first one's record.
    t2 = copy(t); t2["s_rating"] = 500e3
    @test _TM._match_unit(net, "delta_wye", "big", t2; pool).unit == "AU-QLD-3P-Dyn11-433V-500kVA"
    @test_throws ArgumentError _TM._unit_pool(; region = "Mars")
end

@testset "Reference transformer unit check (analyze)" begin
    @testset "skipped without a region" begin
        f, res = _tm_check(_tm_net("delta_wye", _tm_dy(; x=0.5)))
        @test res["status"] == "skipped" && isempty(f)
        @test_throws ArgumentError _tm_check(_tm_net("delta_wye", _tm_dy()); region = "Mars")
    end

    @testset "impedance band" begin
        # AU-QLD 315 kVA: uk 4.00 %, so the band is 4.00 % ± 10 % = 3.60–4.40 %.
        f, res = _tm_check(_tm_net("delta_wye", _tm_dy()); region = "AU-QLD")
        rec = res["by_transformer"]["delta_wye/tx"]
        @test isempty(f) && res["n_checked"] == 1
        @test rec["z_full_band_pu"] ≈ [0.036, 0.044] rtol=RTOL_IDENTITY
        @test rec["band_units"] == ["AU-QLD-3P-Dyn11-433V-315kVA"]
        r = 4460 / 315e3
        # Outside the band a value is listed (INFO); the warning starts a factor
        # of 1.5 further out: above 4.40 % × 1.5 = 6.60 % and below
        # 3.60 % / 1.5 = 2.40 %.
        for (uk, code) in ((0.0439, nothing), (0.0441, "I.PROV.XFMR_Z_OFF_REFERENCE"),
                           (0.0361, nothing), (0.0359, "I.PROV.XFMR_Z_OFF_REFERENCE"),
                           (0.0659, "I.PROV.XFMR_Z_OFF_REFERENCE"), (0.0661, "W.PROV.XFMR_Z_ATYPICAL"),
                           (0.0241, "I.PROV.XFMR_Z_OFF_REFERENCE"), (0.0239, "W.PROV.XFMR_Z_ATYPICAL"))
            f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; uk)); region = "AU-QLD")
            z = filter(c -> occursin("XFMR_Z_", c), _tm_codes(f))
            @test z == (code === nothing ? String[] : [code])
        end
        # The wrong-base errors the warning is for: 4 % entered on a base that
        # is off by √3 either way.
        for uk in (0.04 * sqrt(3), 0.04 / sqrt(3))
            f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; uk)); region = "AU-QLD")
            @test "W.PROV.XFMR_Z_ATYPICAL" in _tm_codes(f)
        end
        # The listing is one INFO with the value and the band of each transformer.
        f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; uk=0.05)); region = "AU-QLD")
        info = only(filter(x -> x.code == "I.PROV.XFMR_Z_OFF_REFERENCE", f))
        @test info.severity == _TM.INFO && info.component_id === nothing
        row = only(info.detail["transformers"])
        @test row["transformer"] == "delta_wye/tx" && row["winding"] == "full"
        @test row["value_pu"] ≈ 0.05 rtol=RTOL_IDENTITY
        @test row["band_pu"] ≈ [0.036, 0.044] rtol=RTOL_IDENTITY
        # The factor is configurable; 1 restores a warning at the band itself.
        f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; uk=0.05)); region = "AU-QLD", z_band_factor = 1.0)
        @test "W.PROV.XFMR_Z_ATYPICAL" in _tm_codes(f)
        @test !("I.PROV.XFMR_Z_OFF_REFERENCE" in _tm_codes(f))
        @test_throws ArgumentError _tm_check(_tm_net("delta_wye", _tm_dy()); region = "AU-QLD",
                                             z_band_factor = 0.9)
        f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; uk=0.07)); region = "AU-QLD")
        w = only(filter(x -> x.code == "W.PROV.XFMR_Z_ATYPICAL", f))
        @test w.severity == _TM.WARNING && w.component_id == "tx"
        @test w.detail["value_pu"] ≈ 0.07 rtol=RTOL_IDENTITY
        @test w.detail["nearest_unit"] == "AU-QLD-3P-Dyn11-433V-315kVA"
        @test w.detail["winding"] == "full"
        # At 10 % and above the IEC tolerance is ±7.5 % (IEC 60076-1 Table 1).
        @test _TM._unit_z_tolerance(0.0999) == 0.10 && _TM._unit_z_tolerance(0.10) == 0.075
        # No reactance field at all is left to W.DOM.XFMR_LEAKAGE_ABSENT.
        t = _tm_dy(); delete!(t, "x_series_from"); delete!(t, "x_series_to")
        f, res = _tm_check(_tm_net("delta_wye", t); region = "AU-QLD")
        @test isempty(f) && !haskey(res["by_transformer"]["delta_wye/tx"], "z_full_pu")
        # One winding's fields alone are read as the OPF reads them, the other
        # side at 0 Ω: r = 1.4159 %/2 and x = 3.7410 %/2 here, |z| = 2.00 %.
        t = _tm_dy(); delete!(t, "x_series_to"); delete!(t, "r_series_to")
        f, res = _tm_check(_tm_net("delta_wye", t); region = "AU-QLD")
        @test res["by_transformer"]["delta_wye/tx"]["z_full_pu"] ≈ 0.02 rtol=RTOL_IDENTITY
        @test "W.PROV.XFMR_Z_ATYPICAL" in _tm_codes(f)
        # Only one side's resistance: X/R uses the resistance that is there,
        # x/r = 3.7410/(1.4159/2), where reading r as absent left it unchecked.
        t = _tm_dy(); delete!(t, "r_series_to")
        f, res = _tm_check(_tm_net("delta_wye", t); region = "AU-QLD")
        @test res["by_transformer"]["delta_wye/tx"]["xr"] ≈ 2 * 3.74103 / 1.41587 rtol=HAND_SIXFIG_RTOL
        # The legacy lumped wye-side form is read on the wye base (433²/315e3 Ω).
        t = _tm_dy(); foreach(k -> delete!(t, k), ("r_series_from", "x_series_from", "r_series_to", "x_series_to"))
        t["r_series"] = r * 433^2 / 315e3; t["x_series"] = sqrt(0.04^2 - r^2) * 433^2 / 315e3
        f, res = _tm_check(_tm_net("delta_wye", t); region = "AU-QLD")
        @test isempty(f)
        @test res["by_transformer"]["delta_wye/tx"]["z_full_pu"] ≈ 0.04 rtol=RTOL_IDENTITY
    end

    @testset "X/R band" begin
        # AU-QLD 315 kVA: r = 4460/315000 = 1.4159 %, x = √(4² − 1.4159²) = 3.7410 %,
        # X/R = 2.6422; band 2.6422/2 to 2.6422·2, 1.3211 to 5.2844.
        f, res = _tm_check(_tm_net("delta_wye", _tm_dy()); region = "AU-QLD")
        @test res["by_transformer"]["delta_wye/tx"]["xr_band"] ≈ [1.32110, 5.28441] rtol=HAND_SIXFIG_RTOL
        for (r, flagged) in ((0.04 / sqrt(1 + 5.2^2), false), (0.04 / sqrt(1 + 5.4^2), true),
                             (0.04 / sqrt(1 + 1.35^2), false), (0.04 / sqrt(1 + 1.3^2), true))
            f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; r)); region = "AU-QLD")
            @test ("W.PROV.XFMR_XR_ATYPICAL" in _tm_codes(f)) == flagged
        end
        # A lossless unit (r = 0) has no X/R to check.
        f, res = _tm_check(_tm_net("delta_wye", _tm_dy(; r=0.0)); region = "AU-QLD")
        @test !("W.PROV.XFMR_XR_ATYPICAL" in _tm_codes(f))
        @test !haskey(res["by_transformer"]["delta_wye/tx"], "xr")
        # The factor is configurable: X/R 5.2 is above 2.6422 · 1.5 = 3.9633.
        f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; r=0.04 / sqrt(1 + 5.2^2))); region = "AU-QLD",
                         xr_band_factor = 1.5)
        @test "W.PROV.XFMR_XR_ATYPICAL" in _tm_codes(f)
    end

    @testset "loss limits" begin
        # Load loss: 4460 W · 1.15 = 5129 W.
        for (pk, flagged) in ((5120.0, false), (5140.0, true))
            f, res = _tm_check(_tm_net("delta_wye", _tm_dy(; r=pk / 315e3)); region = "AU-QLD")
            @test ("W.PROV.XFMR_LOSS_ATYPICAL" in _tm_codes(f)) == flagged
            @test res["by_transformer"]["delta_wye/tx"]["load_loss_limit_W"] ≈ 5129 rtol=RTOL_IDENTITY
        end
        # No-load: 412 W at 315 kVA, so 412 W · 1.15 = 473.8 W. A
        # delta_wye g_no_load is the sum over the wye coils at phase-to-neutral
        # voltage: P0 = g · 433²/3.
        for (p0, flagged) in ((470.0, false), (480.0, true))
            t = _tm_dy(; extra=Dict{String,Any}("g_no_load" => 3p0 / 433^2))
            f, _ = _tm_check(_tm_net("delta_wye", t); region = "AU-QLD")
            hit = filter(x -> x.code == "W.PROV.XFMR_LOSS_ATYPICAL", f)
            @test !isempty(hit) == flagged
            flagged && @test only(hit).detail["loss"] == "no_load"
        end
        # An explicit no_load_shunt is not compared (only g_no_load is).
        t = _tm_dy(; extra=Dict{String,Any}("no_load_shunt" => Dict{String,Any}("g" => 1.0, "b" => 0.0)))
        f, res = _tm_check(_tm_net("delta_wye", t); region = "AU-QLD")
        @test !("W.PROV.XFMR_LOSS_ATYPICAL" in _tm_codes(f))
        # Option ranges.
        @test_throws ArgumentError _tm_check(_tm_net("delta_wye", _tm_dy()); region = "AU-QLD", xr_band_factor = 0.5)
        @test_throws ArgumentError _tm_check(_tm_net("delta_wye", _tm_dy()); region = "AU-QLD", loss_tolerance = 1.0)
        f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; r=5140 / 315e3)); region = "AU-QLD",
                         loss_tolerance = 0.2)
        @test !("W.PROV.XFMR_LOSS_ATYPICAL" in _tm_codes(f))
        # The evidence names what the limit rests on: an assumption for the
        # Queensland units (the MEPS total and its split), the regulation for EU ones.
        f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; r=5140 / 315e3)); region = "AU-QLD")
        @test only(x for x in f if x.code == "W.PROV.XFMR_LOSS_ATYPICAL").detail["basis"] ==
              ["assumption:au_losses_meps_half_load"]
        f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; S=400e3, vf=20000.0, vt=400.0, r=0.0135));
                         region = "EU")
        @test only(x for x in f if x.code == "W.PROV.XFMR_LOSS_ATYPICAL").detail["basis"] ==
              ["source:eu_548_2014"]
        # A unit better than every reference unit is not reported.
        f, _ = _tm_check(_tm_net("delta_wye", _tm_dy(; r=1000 / 315e3)); region = "AU-QLD")
        @test !("W.PROV.XFMR_LOSS_ATYPICAL" in _tm_codes(f))
    end

    @testset "rating off the series and unmatched" begin
        # 400 kVA is judged against 315 and 500 kVA: band 4.00 % ± 10 % again.
        f, res = _tm_check(_tm_net("delta_wye", _tm_dy(; S=400e3)); region = "AU-QLD")
        rec = res["by_transformer"]["delta_wye/tx"]
        @test rec["status"] == "off_series"
        @test rec["band_units"] == ["AU-QLD-3P-Dyn11-433V-315kVA", "AU-QLD-3P-Dyn11-433V-500kVA"]
        info = only(filter(x -> x.code == "I.PROV.XFMR_RATING_OFF_SERIES", f))
        @test info.severity == _TM.INFO && info.detail["transformers"] == ["delta_wye/tx"]
        # 650 kVA sits between 500 kVA (4.00 %) and 750 kVA (5.00 %): 3.60–5.50 %.
        _, res = _tm_check(_tm_net("delta_wye", _tm_dy(; S=650e3)); region = "AU-QLD")
        @test res["by_transformer"]["delta_wye/tx"]["z_full_band_pu"] ≈ [0.036, 0.055] rtol=RTOL_IDENTITY

        f, res = _tm_check(_tm_net("delta_wye", _tm_dy(; vt=415.0)); region = "AU-QLD")
        info = only(f)
        @test info.code == "I.PROV.XFMR_REFERENCE_UNMATCHED"
        @test info.detail["transformers"] == ["delta_wye/tx"]
        @test occursin("11000/433", info.detail["reasons"]["delta_wye/tx"])
        @test res["n_checked"] == 0
        # A series restriction applies to the check too.
        f, res = _tm_check(_tm_net("delta_wye", _tm_dy(; S=400e3, vf=20000.0, vt=400.0, uk=0.0435,
                                                   r=3250 / 400e3)); region = "EU", series = ["EU-548-T2"])
        @test res["by_transformer"]["delta_wye/tx"]["band_units"] == ["EU-548-T2-3P-Dyn-400V-400kVA"]
        @test isempty(f)
    end

    @testset "split-phase full and half winding" begin
        # US 25 kVA, pad and overhead units: full-winding uk 1.30 and 1.40 %,
        # band 1.17–1.54 %; half-winding 1.78 and 1.92 %, band 1.602–2.112 %.
        # Star arms zh = 0.4 + 0.6j %, zl = 0.9 + 1.0j %: full = zh + zl/2 =
        # 0.85 + 1.1j % (|·| = 1.390 %), half = zh + zl = 1.3 + 1.6j % (2.062 %).
        zh, zl = 0.004 + 0.006im, 0.009 + 0.010im
        f, res = _tm_check(_tm_net("center_tap", _tm_ct(zh, zl)); region = "US")
        rec = res["by_transformer"]["center_tap/tx"]
        @test rec["status"] == "ambiguous"
        @test rec["z_full_pu"] ≈ abs(0.0085 + 0.011im) rtol=RTOL_IDENTITY
        @test rec["z_half_pu"] ≈ abs(0.013 + 0.016im) rtol=RTOL_IDENTITY
        @test rec["z_full_band_pu"] ≈ [0.0117, 0.0154] rtol=RTOL_IDENTITY
        @test rec["z_half_band_pu"] ≈ [0.01602, 0.02112] rtol=RTOL_IDENTITY
        @test !any(x -> x.code == "W.PROV.XFMR_Z_ATYPICAL", f)
        # Putting the whole leakage on the legs keeps the full winding at
        # 1.39 % but raises the half winding to 2·(0.85 + 1.1j) % = 2.780 %:
        # outside the band, inside 2.112 % × 1.5 = 3.168 %, so it is listed.
        f, _ = _tm_check(_tm_net("center_tap", _tm_ct(0im, 2(0.0085 + 0.011im))); region = "US")
        @test !("W.PROV.XFMR_Z_ATYPICAL" in _tm_codes(f))
        row = only(only(filter(x -> x.code == "I.PROV.XFMR_Z_OFF_REFERENCE", f)).detail["transformers"])
        @test row["winding"] == "half"
        # Three times the leakage on the legs (half winding 4.17 %) is a warning.
        f, _ = _tm_check(_tm_net("center_tap", _tm_ct(0im, 3(0.0085 + 0.011im))); region = "US")
        @test any(x -> x.code == "W.PROV.XFMR_Z_ATYPICAL" && x.detail["winding"] == "half", f)
        # Unequal legs: the full winding averages them.
        t = _tm_ct(zh, zl); t["x_series_to_2"] = 3 * t["x_series_to"]
        _, res = _tm_check(_tm_net("center_tap", t); region = "US")
        @test res["by_transformer"]["center_tap/tx"]["z_full_pu"] ≈
              abs(zh + (zl + complex(real(zl), 3imag(zl))) / 4) rtol=RTOL_IDENTITY
        # OpenDSS defaults on a 25 kVA split-phase unit (xhl = 7 %, %r = 0.2 per
        # winding) lie far outside the US units.
        f, _ = _tm_check(_tm_net("center_tap", _tm_ct(0.002 + 0.035im, 0.004 + 0.07im)); region = "US")
        @test "W.PROV.XFMR_Z_ATYPICAL" in _tm_codes(f) && "W.PROV.XFMR_XR_ATYPICAL" in _tm_codes(f)
        # No-load: both 25 kVA units have P0 = 76 W, limit 87.4 W; a center_tap
        # g_no_load sits across leg 1 at the per-leg voltage, P0 = g · 120².
        for (p0, flagged) in ((85.0, false), (90.0, true))
            t = _tm_ct(zh, zl); t["g_no_load"] = p0 / 120^2
            f, _ = _tm_check(_tm_net("center_tap", t); region = "US")
            @test ("W.PROV.XFMR_LOSS_ATYPICAL" in _tm_codes(f)) == flagged
        end
        # Australian split-phase units state no losses: no X/R or loss check.
        t = _tm_ct(zh, zl; S=25e3, vf=22000.0, vt=240.0)
        f, res = _tm_check(_tm_net("center_tap", t); region = "AU-WA")
        @test res["by_transformer"]["center_tap/tx"]["unit"] == "AU-WA-HP-1P-CT-480-240V-25kVA"
        @test !haskey(res["by_transformer"]["center_tap/tx"], "xr")
    end

    @testset "analyze integration and serialization" begin
        eu = BMOPFTools.parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json"))
        # Default configuration: skipped, no Finding of this check.
        rep = analyze(eu)
        @test rep.results[:provenance]["transformer_reference"]["status"] == "skipped"
        ours = ("W.PROV.XFMR_Z_ATYPICAL", "I.PROV.XFMR_Z_OFF_REFERENCE",
                "W.PROV.XFMR_XR_ATYPICAL", "W.PROV.XFMR_LOSS_ATYPICAL",
                "I.PROV.XFMR_RATING_OFF_SERIES", "I.PROV.XFMR_REFERENCE_UNMATCHED")
        @test !any(x -> x.code in ours, rep.findings)
        # The fixture's 400 kVA Dyn unit: r = 1.25/250 + 0.002/0.4 = 1 %,
        # x = 5/250 + 0.008/0.4 = 4 %; inside the EU 400 kVA bands.
        cfg = load_config(); cfg["provenance"]["transformer_reference"]["region"] = "EU"
        rep = analyze(eu; config = cfg)
        tr = rep.results[:provenance]["transformer_reference"]
        @test tr["status"] == "checked" && tr["n_checked"] == 1
        rec = only(values(tr["by_transformer"]))
        @test rec["z_full_pu"] ≈ abs(0.01 + 0.04im) rtol=RTOL_IDENTITY
        @test !any(x -> x.code in ours, rep.findings)

        # The split-phase teaching fixture: zh = 10.368/2073.6 + j31.104/2073.6
        # = 0.5 + 1.5j %, zl = 0.00288/0.576 + j0.00864/0.576 = 0.5 + 1.5j %;
        # full 0.75 + 2.25j % (2.372 %), half 1 + 3j % (3.162 %), X/R 3. The
        # full winding is beyond 1.54 % × 1.5 = 2.31 % (a warning); the half
        # winding is just inside 2.112 % × 1.5 = 3.168 % (listed).
        na = BMOPFTools.parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "na_mgn_split_phase.json"))
        cfg["provenance"]["transformer_reference"]["region"] = "US"
        rep = analyze(na; config = cfg)
        hits = filter(x -> x.code in ours, rep.findings)
        @test sort!([(x.code, get(x.detail, "winding", "")) for x in hits]) ==
              [("I.PROV.XFMR_Z_OFF_REFERENCE", ""), ("W.PROV.XFMR_XR_ATYPICAL", ""),
               ("W.PROV.XFMR_Z_ATYPICAL", "full")]
        @test only(only(x for x in hits if x.code == "I.PROV.XFMR_Z_OFF_REFERENCE").detail["transformers"])["winding"] == "half"
        for h in hits
            js = JSON3.read(JSON3.write(BMOPFTools._finding_to_json(h)))
            @test js["code"] == h.code && js["component_id"] == h.component_id
        end
        @test JSON3.read(JSON3.write(rep.results[:provenance]["transformer_reference"]))["status"] == "checked"

        # A series list given through the configuration is accepted (an empty
        # default array otherwise holds numbers) and restricts the comparison:
        # against Tier 2 alone the fixture's r = 1 % (4000 W) exceeds the
        # 400 kVA Tier 2 load loss with its tolerance, 3250 × 1.15 = 3737.5 W.
        cfg = load_config()
        cfg["provenance"]["transformer_reference"]["region"] = "EU"
        cfg["provenance"]["transformer_reference"]["series"] = ["EU-548-T2"]
        rep = analyze(eu; config = cfg)
        rec = only(values(rep.results[:provenance]["transformer_reference"]["by_transformer"]))
        @test rec["band_units"] == ["EU-548-T2-3P-Dyn-400V-400kVA"]
        @test rec["load_loss_limit_W"] ≈ 3250 * 1.15 rtol=RTOL_IDENTITY
        @test [x.code for x in rep.findings if x.code in ours] == ["W.PROV.XFMR_LOSS_ATYPICAL"]
    end
end

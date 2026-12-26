# UpstreamSupplyEdit. Expected transformer data come from an authored fixture
# (the 10 kV / 400 V unit of eu_tn_four_wire.json, rebuilt from its nameplate)
# and from hand-computed per-unit relations; expected taps follow from the
# no-load ratio tap = v_setpoint_pu · v_secondary / (√3 · V_phase).
using Test, BMOPFTools, JSON3

# The authored unit of eu_tn_four_wire.json: r = 1.25/250 + 0.002/0.4 = 0.01 pu,
# x = 5/250 + 0.008/0.4 = 0.04 pu on 400 kVA, split equally between windings.
const _UPS_FIXTURE_PARAMS = Dict("s_rating" => 400e3, "v_secondary" => 400.0,
                                 "uk" => sqrt(0.01^2 + 0.04^2), "pk" => 4000.0)

_ups_lv_only() = _srcz_lv_only()
_ups_changes(mf) = [e for e in mf.entries if e.component_type != :extras]
_ups_excluded(mf) = [f.detail["reason"] for f in mf.edit_findings if f.code == "I.SCENARIO.EXCLUDED"]
_ups_xfmr(out) = only(values(out["transformer"]["delta_wye"]))

@testset "Scenario edits: upstream supply" begin
    @testset "nameplate parameters rebuild the authored unit" begin
        net = _ups_lv_only()
        hash0 = BMOPFTools._case_hash(net)
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0,
            parameters=_UPS_FIXTURE_PARAMS, tap=:nominal, preserve_angles=false)])
        @test BMOPFTools._case_hash(net) == hash0
        orig = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json"))
        ref = orig["transformer"]["delta_wye"]["sub"]
        t = out["transformer"]["delta_wye"]["upstream_grid"]
        for k in ("v_nom_from", "v_nom_to", "s_rating", "r_series_from", "x_series_from",
                  "r_series_to", "x_series_to")
            @test t[k] ≈ ref[k] rtol=RTOL_IDENTITY
        end
        @test (t["bus_from"], t["bus_to"], t["tap"]) == ("upstream_grid", "lv0", 1.0)
        @test t["terminal_map_from"] == ["a", "b", "c"] && t["terminal_map_to"] == ["a", "b", "c", "n"]
        @test (t["r_neutral_to"], t["x_neutral_to"]) == (0.0, 0.0)     # solid star point
        @test !haskey(t, "tap_min") && !haskey(t, "g_no_load")
        # The source drives the 10 kV bus, phase entries only, angles unchanged.
        vs = out["voltage_source"]["grid"]
        @test vs["bus"] == "upstream_grid" && vs["terminal_map"] == ["a", "b", "c"]
        @test vs["v_magnitude"] ≈ fill(10_000 / sqrt(3), 3) rtol=RTOL_IDENTITY
        @test vs["v_angle"] == [0.0, -2π/3, 2π/3]
        @test out["bus"]["upstream_grid"]["terminal_names"] == ["a", "b", "c"]
        # The old bus's neutral is grounded by the transformer, not ideally.
        @test !haskey(out["bus"]["lv0"], "perfectly_grounded_terminals")
        ch = _ups_changes(mf)
        @test sort!([string(e.component_type) for e in ch if e.field == "*"]) == ["bus", "transformer"]
        prov = out["extras"]["scenario_provenance"]
        @test prov["voltage_source/grid/upstream_supply"]["transformer"] == "delta_wye/upstream_grid"
        @test prov["voltage_source/grid/upstream_supply"]["baseline"]["bus"] == "lv0"
        @test haskey(prov, "transformer/upstream_grid/owner") && haskey(prov, "bus/upstream_grid/owner")
        choice = only(mf.edit_selections[1]["choices"])
        @test choice["unit"] == "parameters" && choice["tap_policy"] == "nominal"
        fs = Finding[]
        r = schema_check(out, fs)
        @test isempty(get(r, "unknown_fields_by_type", Dict()))
        @test !any(f -> f.severity == ERROR, fs)
    end

    @testset "angles and calibrated tap" begin
        net = _ups_lv_only()
        # Default: +30° compensates the delta-wye lag; a 400 V secondary at
        # 1.0 pu needs tap 1.
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=_UPS_FIXTURE_PARAMS)])
        @test out["voltage_source"]["grid"]["v_angle"] ≈ [π/6, -2π/3 + π/6, 2π/3 + π/6] rtol=RTOL_IDENTITY
        @test _ups_xfmr(out)["tap"] ≈ 1.0 rtol=RTOL_IDENTITY
        f = only(f for f in mf.edit_findings if f.code == "I.SCENARIO.SUPPLY_TAP_CALIBRATED")
        @test f.detail["snapped"] == false
        @test f.detail["v_target"] ≈ 400 / sqrt(3) rtol=RTOL_IDENTITY
        # A 433 V unit on the 400 V bus at 1.02 pu: tap = 1.02 · 433 / 400.
        p433 = merge(_UPS_FIXTURE_PARAMS, Dict("v_secondary" => 433.0))
        out, _ = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, v_setpoint_pu=1.02, parameters=p433)])
        @test _ups_xfmr(out)["tap"] ≈ 1.02 * 433 / 400 rtol=RTOL_IDENTITY
        @test out["voltage_source"]["grid"]["v_magnitude"] ≈ fill(1.02 * 10_000 / sqrt(3), 3) rtol=RTOL_IDENTITY
        # A fixed tap is written as given.
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=p433, tap=1.05)])
        @test _ups_xfmr(out)["tap"] == 1.05
        @test !("I.SCENARIO.SUPPLY_TAP_CALIBRATED" in [f.code for f in mf.edit_findings])
    end

    @testset "angle shift follows the phase sequence" begin
        # Hand calculation. In the delta_wye model the coil of wye phase k sees
        # U_k − U_(k−1), so with unit phasors phase a sees 1 − U_c:
        #   positive sequence (U_c = 1∠+120°): 1 − 1∠120°  = √3∠−30°, a 30° lag;
        #   negative sequence (U_c = 1∠−120°): 1 − 1∠−120° = √3∠+30°, a 30° lead.
        # The source is moved by the opposite angle, +30° or −30°.
        function moved_deg(angles_deg; tm=["a", "b", "c", "n"], kw...)
            net = _ups_lv_only()
            vs = net["voltage_source"]["grid"]
            vs["terminal_map"] = tm
            vs["v_angle"] = [deg2rad.(angles_deg); 0.0]
            out, _ = apply_scenario(net, [UpstreamSupplyEdit(; v_upstream=10_000.0,
                parameters=_UPS_FIXTURE_PARAMS, kw...)])
            rad2deg.(out["voltage_source"]["grid"]["v_angle"])
        end
        @test moved_deg([0, -120, 120]) ≈ [30, -90, 150] rtol=RTOL_IDENTITY
        @test moved_deg([0, 120, -120]) ≈ [-30, 90, -150] rtol=RTOL_IDENTITY
        # The reference angle does not matter, and neither does writing −120° as 240°.
        @test moved_deg([170, 290, 50]) ≈ [140, 260, 20] rtol=RTOL_IDENTITY
        # The transformer copies the map order, so the order decides, not the labels.
        @test moved_deg([0, 120, -120]; tm=["a", "c", "b", "n"]) ≈ [-30, 90, -150] rtol=RTOL_IDENTITY
        # Slightly unbalanced angles follow the larger component.
        @test moved_deg([0, 118, -121]) ≈ [-30, 88, -151] rtol=RTOL_IDENTITY
        @test moved_deg([0, 120, -120]; preserve_angles=false) ≈ [0, 120, -120] rtol=RTOL_IDENTITY
    end

    @testset "sources a delta winding cannot return" begin
        V = 400 / sqrt(3)
        function moved(angles_deg; source_ids=:all, kw...)
            net = _ups_lv_only()
            net["voltage_source"]["grid"]["v_angle"] = [deg2rad.(angles_deg); 0.0]
            apply_scenario(net, [UpstreamSupplyEdit(; source_ids, v_upstream=10_000.0,
                                                    parameters=_UPS_FIXTURE_PARAMS, kw...)])
        end
        calibrated(mf) = [f for f in mf.edit_findings if f.code == "I.SCENARIO.SUPPLY_TAP_CALIBRATED"]
        refusal(mf) = only(f for f in mf.edit_findings if f.code == "I.SCENARIO.EXCLUDED")

        # Balanced sources of either sequence: every phase at the target.
        for angles in ([0, -120, 120], [0, 120, -120], [170, 290, 50])
            f = only(calibrated(last(moved(angles))))
            @test f.detail["v_target"] ≈ V rtol=RTOL_IDENTITY
            @test f.detail["v_no_load"] ≈ fill(V, 3) rtol=RTOL_IDENTITY
        end

        # Equal angles are pure zero sequence: the delta would leave the bus at 0 V.
        out, mf = moved([10, 10, 10])
        @test !haskey(out, "transformer") && out["voltage_source"]["grid"]["bus"] == "lv0"
        @test isempty(calibrated(mf))
        @test refusal(mf).detail["reason"] == "source_angles_unbalanced"
        # Unit phasors: |V0| = 1 and no other component, up to rounding (1e-12).
        @test refusal(mf).detail["sequence_pu"] ≈ [1, 0, 0] rtol=RTOL_IDENTITY

        # Turning phase b of a balanced set by δ adds the phasor d = e^{jδ} − 1
        # to it, so |V0| = |minor| = |d|/3 = 2 sin(δ/2)/3 and the dominant
        # component is |1 + d/3|. The accepted unbalance ends at the limit, 0.05, which
        # these give for δ between 4.29° and 4.30°.
        unbalance(δ) = 2 * (2 * sind(δ / 2) / 3) / abs(1 + (cis(deg2rad(δ)) - 1) / 3)
        limit = BMOPFTools._UPSTREAM_UNBALANCE_MAX
        @test unbalance(4.29) < limit < unbalance(4.30)
        for s in (1, -1)     # positive and negative sequence
            _, mf = moved([0, s * (-120 + 4.29), s * 120])
            f = only(calibrated(mf))
            @test f.detail["angle_unbalance"] ≈ unbalance(4.29) rtol=RTOL_IDENTITY
            # The coil of wye phase k sees the chord between phases k−1 and k:
            # 2 sin(Δ/2) for unit phasors Δ apart, and √3 when balanced.
            chord(Δ) = V * 2 * sind(Δ / 2) / sqrt(3)
            @test f.detail["v_no_load"] ≈ chord.([120, 120 - 4.29, 120 + 4.29]) rtol=RTOL_IDENTITY
            # The message states the range, not only the target.
            @test all(v -> occursin(string(round(v; sigdigits=6)), f.message), extrema(f.detail["v_no_load"]))
            _, mf = moved([0, s * (-120 + 4.30), s * 120])
            @test isempty(calibrated(mf))
            @test _ups_excluded(mf) == ["source_angles_unbalanced"]
        end

        # The rule does not depend on the tap or on preserve_angles.
        for kw in ((tap=:nominal,), (tap=1.0,), (preserve_angles=false,))
            @test _ups_excluded(last(moved([0, 0, 0]; kw...))) == ["source_angles_unbalanced"]
        end
        # An explicitly named source raises instead.
        err = try moved([0, 0, 0]; source_ids="grid"); "" catch e
            e isa ArgumentError ? sprint(showerror, e) : rethrow() end
        @test occursin("source_angles_unbalanced", err)

        # The message carries the numbers: equal angles are pure zero sequence.
        @test occursin("|V0| = 1.0", err) && occursin("limit $limit", err)
        # Their ratio is a division by rounding error, which is not printed.
        @test occursin("unbalance above 1000", err)

        # A source with one or two phases has no delta connection to consider.
        for n in 1:2
            net = _ups_lv_only()
            merge!(net["voltage_source"]["grid"], Dict("terminal_map" => [["a", "b"][1:n]; "n"],
                "v_magnitude" => [fill(V, n); 0.0], "v_angle" => [[0.0, -2π/3][1:n]; 0.0]))
            _, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=_UPS_FIXTURE_PARAMS)])
            @test _ups_excluded(mf) == ["not_three_phase"] && isempty(calibrated(mf))
        end

        # The evidence survives JSON.
        json(mf) = only(JSON3.read(JSON3.write(manifest_to_dict(mf)))["edit_findings"][1:1])
        d = json(last(moved([0, 0, 0])))
        @test (d.code, d.severity, d.detail.reason) == ("I.SCENARIO.EXCLUDED", "INFO", "source_angles_unbalanced")
        @test d.detail.tolerance == limit && length(d.detail.sequence_pu) == 3
        _, mf = moved([0, -118, 121])
        d = json(mf)
        @test d.code == "I.SCENARIO.SUPPLY_TAP_CALIBRATED"
        @test collect(d.detail.v_no_load) == only(calibrated(mf)).detail["v_no_load"]
    end

    @testset "sources with unbalanced magnitudes" begin
        V = 400 / sqrt(3)
        limit = BMOPFTools._UPSTREAM_UNBALANCE_MAX
        function moved(mags, angles_deg=[0, -120, 120]; source_ids=:all, params=_UPS_FIXTURE_PARAMS, kw...)
            net = _ups_lv_only()
            merge!(net["voltage_source"]["grid"], Dict("v_magnitude" => [V .* mags; 0.0],
                                                       "v_angle" => [deg2rad.(angles_deg); 0.0]))
            apply_scenario(net, [UpstreamSupplyEdit(; source_ids, v_upstream=10_000.0, parameters=params, kw...)])
        end
        found(mf, code) = [f for f in mf.edit_findings if f.code == code]
        cal, unb = "I.SCENARIO.SUPPLY_TAP_CALIBRATED", "I.SCENARIO.SUPPLY_SOURCE_UNBALANCED"

        # Balanced angles and magnitudes 1, 1, m: the deviation m − 1 of one phase
        # splits equally over the three sequences, so |V0| = |V2| = |1 − m|/3,
        # V1 = (2 + m)/3 and the unbalance is 2|1 − m|/(2 + m). It reaches 0.05 at
        # m = 1.9/2.05 = 0.9268 and m = 2.1/1.95 = 1.0769.
        unbalance(m) = 2 * abs(1 - m) / (2 + m)
        @test unbalance(0.8) ≈ 1 / 7 rtol=RTOL_IDENTITY          # 0.143
        for (inside, outside) in ((0.927, 0.926), (1.076, 1.077)), s in (1, -1), phase in 1:3
            mags(m) = [k == phase ? m : 1.0 for k in 1:3]
            angles = s .* [0, -120, 120]
            @test unbalance(inside) < limit < unbalance(outside)
            out, mf = moved(mags(inside), angles)
            f = only(found(mf, cal))
            mean_V = V * (2 + inside) / 3
            @test f.detail["unbalance"] ≈ unbalance(inside) rtol=RTOL_IDENTITY
            @test f.detail["v_source"] ≈ V .* mags(inside) rtol=RTOL_IDENTITY
            # The upstream magnitudes are equal, so the phases are too.
            @test f.detail["v_no_load"] ≈ fill(mean_V, 3) rtol=RTOL_IDENTITY
            @test f.detail["v_target"] ≈ mean_V rtol=RTOL_IDENTITY
            @test allequal(out["voltage_source"]["grid"]["v_magnitude"])
            # The message states the old range and the new voltage.
            @test all(v -> occursin(string(round(v; sigdigits=6)), f.message), (V, V * inside, mean_V))
            _, mf = moved(mags(outside), angles)
            @test isempty(found(mf, cal)) && _ups_excluded(mf) == ["source_magnitudes_unbalanced"]
        end

        # 1, 1, 0.8 pu: the evidence is per unit of the mean, 2.8/3.
        d = only(found(last(moved([1, 1, 0.8])), "I.SCENARIO.EXCLUDED")).detail
        @test d["sequence_pu"] ≈ [0.2 / 2.8, 1, 0.2 / 2.8] rtol=RTOL_IDENTITY
        @test d["unbalance"] ≈ 1 / 7 rtol=RTOL_IDENTITY
        @test d["tolerance"] == limit
        d = JSON3.read(JSON3.write(manifest_to_dict(last(moved([1, 1, 0.8])))))["edit_findings"][1]
        @test (d.code, d.detail.reason) == ("I.SCENARIO.EXCLUDED", "source_magnitudes_unbalanced")
        # The error for a named source states the ratio and the limit.
        err = try moved([1, 1, 0.8]; source_ids="grid"); "" catch e
            e isa ArgumentError ? sprint(showerror, e) : rethrow() end
        @test all(s -> occursin(s, err), ("source_magnitudes_unbalanced", "'grid'", "0.0714", "0.143", "limit $limit"))
        # Without any voltage there is no unbalance to judge; no secondary fits.
        for kw in ((;), (tap=:nominal,))
            @test _ups_excluded(last(moved([0, 0, 0]; kw...))) == ["voltage_base_mismatch"]
        end
        @test _ups_excluded(last(moved([0, 0, 0], [0, 0, 0]))) == ["source_angles_unbalanced"]
        # Angles within their own limit can be most of the excess. Turning phase b by
        # 4° and raising it by 4 % adds d = 1.04 e^{j4°} − 1 to it, an unbalance of
        # 2|d|/3 / |1 + d/3| = 0.0537; the angle alone gives 0.0466 and the magnitude
        # alone 0.0263, so neither is refused by itself. The hint names both fields.
        d = 1.04 * cis(deg2rad(4)) - 1
        turned = [0, -116, 120]
        @test _ups_excluded(last(moved([1, 1, 1], turned))) == String[]
        @test _ups_excluded(last(moved([1, 1.04, 1]))) == String[]
        @test _ups_excluded(last(moved([1, 1.04, 1], turned))) == ["source_magnitudes_unbalanced"]
        detail = only(found(last(moved([1, 1.04, 1], turned)), "I.SCENARIO.EXCLUDED")).detail
        @test detail["unbalance"] ≈ 2 * abs(d) / 3 / abs(1 + d / 3) rtol=RTOL_IDENTITY
        err = try moved([1, 1.04, 1], turned; source_ids="grid"); "" catch e
            e isa ArgumentError ? sprint(showerror, e) : rethrow() end
        @test occursin("correct v_magnitude or v_angle", err)
        # Bad angles keep their own reason whatever the magnitudes are, and the
        # rule does not depend on the tap.
        @test _ups_excluded(last(moved([1, 1, 0.8], [0, 0, 0]))) == ["source_angles_unbalanced"]
        for kw in ((tap=:nominal,), (tap=1.0,), (preserve_angles=false,))
            @test _ups_excluded(last(moved([1, 1, 0.8]; kw...))) == ["source_magnitudes_unbalanced"]
        end

        # Without a calibrated tap the per-phase voltages have their own Finding:
        # the no-load ratio 400 V / (10 kV · tap) of 10 kV/√3, by the chord rule.
        chord(Δ) = 2 * sind(Δ / 2) / sqrt(3)
        ranged = merge(_UPS_FIXTURE_PARAMS, Dict("tap_range" => (0.95, 1.05)))
        for (tap, value) in ((:nominal, 1.0), (1.04, 1.04), (:free, 2.98 / 3))
            # Mean magnitude 2.98/3 pu, so the calibrated tap is 3/2.98.
            _, mf = moved([1, 0.98, 1], [0, -118, 121]; tap, params=ranged)
            f = only(found(mf, unb))
            t = tap === :free ? 1 / value : value
            @test isempty(found(mf, cal))
            @test f.severity == INFO
            @test f.detail["tap"] ≈ t rtol=RTOL_IDENTITY
            @test f.detail["v_source"] ≈ V .* [1, 0.98, 1] rtol=RTOL_IDENTITY
            @test f.detail["v_no_load"] ≈ V / t .* chord.([121, 118, 121]) rtol=RTOL_IDENTITY
            @test all(v -> occursin(string(round(v; sigdigits=6)), f.message), extrema(f.detail["v_no_load"]))
        end
        # A difference the message cannot show is not reported; the unbalance is
        # 2|1 − m|/(2 + m), so 1e-7 gives 7e-8 and 1e-4 gives 7e-5.
        for (m, reported) in ((1 + 1e-7, false), (1 + 1e-4, true))
            @test (unbalance(m) > BMOPFTools._UPSTREAM_BALANCED_TOL) == reported
            _, mf = moved([1, 1, m]; tap=:nominal)
            @test length(found(mf, unb)) == reported
            _, mf = moved([1, 1, m])
            @test occursin("not balanced", only(found(mf, cal)).message) == reported
        end
        # Nothing to report for a balanced source.
        for tap in (:nominal, 1.04, :free)
            _, mf = moved([1, 1, 1]; tap, params=ranged)
            @test isempty(found(mf, unb)) && isempty(found(mf, cal))
        end
        _, mf = moved([1, 1, 1])
        @test isempty(found(mf, unb)) && !occursin("not balanced", only(found(mf, cal)).message)
    end

    @testset "reference units: by id, by region, snapping, ranges" begin
        net = _ups_lv_only()
        # AU 433 V unit: calibrated tap 433/400 = 1.0825, inside 0.95–1.10.
        id = "AU-QLD-3P-Dyn11-433V-100kVA"
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=11_000.0, unit=id)])
        t = _ups_xfmr(out)
        @test t["tap"] ≈ 433 / 400 rtol=RTOL_IDENTITY
        @test (t["v_nom_from"], t["v_nom_to"], t["s_rating"]) == (11_000.0, 433.0, 100e3)
        @test haskey(t, "g_no_load") && haskey(t, "b_no_load") && !haskey(t, "tap_min")
        choice = only(mf.edit_selections[1]["choices"])
        @test choice["unit"] == id && choice["vector_group"] == "Dyn11"
        # Snapped to the 2.5 % step from 0.95: 0.95 + 5·0.025 = 1.075.
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=11_000.0, unit=id, snap_tap=true)])
        @test _ups_xfmr(out)["tap"] ≈ 1.075 rtol=RTOL_IDENTITY
        f = only(f for f in mf.edit_findings if f.code == "I.SCENARIO.SUPPLY_TAP_CALIBRATED")
        @test f.detail["residual"] ≈ (433 / 400) / 1.075 - 1 rtol=RTOL_IDENTITY
        # The snapped tap puts the bus at 11 kV/√3 · 433/(11 kV · 1.075).
        @test f.detail["v_no_load"] ≈ fill(433 / 1.075 / sqrt(3), 3) rtol=RTOL_IDENTITY
        # Free tap: the unit's range, starting from the calibrated value.
        out, _ = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=11_000.0, unit=id, tap=:free)])
        t = _ups_xfmr(out)
        @test (t["tap_min"], t["tap_max"]) == (0.95, 1.1)
        @test t["tap"] ≈ 433 / 400 rtol=RTOL_IDENTITY
        # A UK 433 V unit tops out at 1.05: refused.
        uk = UpstreamSupplyEdit(v_upstream=11_000.0, unit="UK-ENWL-3P-Dyn11-433V-500kVA")
        _, mf = apply_scenario(net, [uk])
        @test _ups_excluded(mf) == ["tap_out_of_range"]
        err = try apply_scenario(net, [UpstreamSupplyEdit(source_ids="grid", v_upstream=11_000.0,
            unit="UK-ENWL-3P-Dyn11-433V-500kVA")]); "" catch e; sprint(showerror, e) end
        @test occursin("tap_out_of_range", err) && occursin("v_setpoint_pu", err)
        # The same unit with a free tap starts at its upper end, 1.05: the OPF
        # may still choose any position in range.
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=11_000.0,
            unit="UK-ENWL-3P-Dyn11-433V-500kVA", tap=:free)])
        @test isempty(_ups_excluded(mf))
        @test _ups_xfmr(out)["tap"] ≈ 1.05 rtol=RTOL_IDENTITY
        # Snapping stays inside the range: positions 0.95, 0.99, 1.03, 1.07 for a
        # 0.04 step up to 1.10; a calibrated 433·1.04/400 = 1.1258 would round
        # to 1.11 unclamped, so it snaps to 1.07, then lies in range.
        Psnap = merge(_UPS_FIXTURE_PARAMS, Dict("v_secondary" => 433.0, "tap_range" => (0.95, 1.10),
                                                "tap_step" => 0.04))
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=Psnap,
            v_setpoint_pu=1.04, snap_tap=true)])
        @test isempty(_ups_excluded(mf))
        @test _ups_xfmr(out)["tap"] ≈ 1.07 rtol=RTOL_IDENTITY
        # No step: snap_tap is ignored and the Finding says so.
        Pnostep = merge(_UPS_FIXTURE_PARAMS, Dict("v_secondary" => 433.0, "tap_range" => (0.95, 1.10)))
        _, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=Pnostep, snap_tap=true)])
        f = only(f for f in mf.edit_findings if f.code == "I.SCENARIO.SUPPLY_TAP_CALIBRATED")
        @test f.detail["snapped"] == false && occursin("no tap step", f.message)
        # A unit that does not offer the primary voltage.
        _, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=33_000.0, unit="UK-ENWL-3P-Dyn11-433V-500kVA")])
        @test _ups_excluded(mf) == ["no_matching_unit"]
        # Region pick: the smallest unit at or above the floor; EU needs a series.
        _, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, region="EU", s_rating=300e3)])
        @test _ups_excluded(mf) == ["ambiguous_unit"]
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, region="EU",
            series="EU-548-T2", s_rating=300e3)])
        @test only(mf.edit_selections[1]["choices"])["unit"] == "EU-548-T2-3P-Dyn-400V-315kVA"
        # Without s_rating the floor is the summed nominal load: |Σp + jΣq| per load.
        loads = net["load"]
        s_load = sum(abs(complex(sum(l["p_nom"]), sum(l["q_nom"]))) for l in values(loads))
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, region="EU", series="EU-548-T1")])
        u = transformer_unit(only(mf.edit_selections[1]["choices"])["unit"])
        smaller = [transformer_unit(i).s_rating_VA for i in transformer_units(series="EU-548-T1", subtype="delta_wye")
                   if transformer_unit(i).s_rating_VA < u.s_rating_VA]
        @test u.s_rating_VA >= s_load && all(<(s_load), smaller)
        # A voltage far from the bus is refused.
        p690 = merge(_UPS_FIXTURE_PARAMS, Dict("v_secondary" => 690.0))
        _, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=p690)])
        @test _ups_excluded(mf) == ["voltage_base_mismatch"]
        # :free without a range.
        _, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=_UPS_FIXTURE_PARAMS, tap=:free)])
        @test _ups_excluded(mf) == ["no_tap_range"]
    end

    @testset "neutral grounding of the old bus" begin
        net = _ups_lv_only()
        e(g) = UpstreamSupplyEdit(v_upstream=10_000.0, parameters=_UPS_FIXTURE_PARAMS, lv_neutral_grounding=g)
        out, _ = apply_scenario(net, [e(5.0 + 1.0im)])
        @test (_ups_xfmr(out)["r_neutral_to"], _ups_xfmr(out)["x_neutral_to"]) == (5.0, 1.0)
        out, _ = apply_scenario(net, [e(:none)])
        @test !haskey(_ups_xfmr(out), "r_neutral_to")
        # Already ideally grounded: nothing to add, and an impedance is refused.
        g = deepcopy(net); g["bus"]["lv0"]["perfectly_grounded_terminals"] = ["n"]
        out, _ = apply_scenario(g, [e(:solid)])
        @test !haskey(_ups_xfmr(out), "r_neutral_to")
        @test out["bus"]["lv0"]["perfectly_grounded_terminals"] == ["n"]
        _, mf = apply_scenario(g, [e(2.0)])
        @test _ups_excluded(mf) == ["neutral_ideally_grounded"]
        # A three-wire secondary bus: the wye map has no neutral.
        w = deepcopy(net)
        for b in values(w["bus"]); b["terminal_names"] = ["a", "b", "c"]; end
        w["voltage_source"]["grid"]["terminal_map"] = ["a", "b", "c"]
        w["voltage_source"]["grid"]["v_magnitude"] = fill(400 / sqrt(3), 3)
        w["voltage_source"]["grid"]["v_angle"] = [0.0, -2π/3, 2π/3]
        delete!(w, "load"); delete!(w, "line")
        out, _ = apply_scenario(w, [e(:solid)])
        @test _ups_xfmr(out)["terminal_map_to"] == ["a", "b", "c"]
        @test !haskey(_ups_xfmr(out), "r_neutral_to")
    end

    @testset "upstream Thevenin impedance, findings and selection" begin
        net = _ups_lv_only()
        net["voltage_source"]["grid"]["cost"] = 1.0
        out, mf = apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10_000.0,
            parameters=merge(_UPS_FIXTURE_PARAMS, Dict("s_rating" => 10e3, "pk" => 100.0)), s_sc=100e6)])
        vs = out["voltage_source"]["grid"]
        @test vs["bus"] == "srcz_grid"
        ln = out["line"]["srcz_grid"]
        @test (ln["bus_from"], ln["bus_to"]) == ("srcz_grid", "upstream_grid")
        # |Z1| = 10 kV² / 100 MVA = 1 Ω, X/R = 10.
        lc = out["linecode"]["srcz_grid"]
        @test lc["derivation"]["v_base_V"] == 10_000.0
        z1 = complex(lc["R_series_1_1"] - lc["R_series_1_2"], lc["X_series_1_1"] - lc["X_series_1_2"])
        @test abs(z1) ≈ 1.0 rtol=RTOL_IDENTITY
        codes = [f.code for f in mf.edit_findings]
        @test "W.SCENARIO.SOURCE_BOUNDS_REFERRED" in codes
        @test occursin("transformer", only(f for f in mf.edit_findings if f.code == "W.SCENARIO.SOURCE_BOUNDS_REFERRED").message)
        @test "W.SCENARIO.SUPPLY_UNIT_UNDERSIZED" in codes
        # Applying again, or a source-impedance edit afterwards, is refused.
        once = out
        _, mf2 = apply_scenario(once, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=_UPS_FIXTURE_PARAMS)])
        @test _ups_excluded(mf2) == ["already_has_source_impedance"]
        _, mf3 = apply_scenario(once, [SourceImpedanceEdit(s_sc=1e6)])
        @test _ups_excluded(mf3) == ["already_has_source_impedance"]
        # Preview equals apply; JSON round trip keeps the record.
        e = UpstreamSupplyEdit(v_upstream=10_000.0, region="EU", series="EU-548-T1", s_sc=250e6)
        p = preview_scenario(_ups_lv_only(), [e])
        out, mf = apply_scenario(_ups_lv_only(), [e])
        @test [(x.component_id, x.field) for x in p.entries] == [(x.component_id, x.field) for x in mf.entries]
        path = tempname() * ".json"
        write_bmopf(out, path)
        back = parse_bmopf(path)
        @test _ups_xfmr(back)["tap"] == _ups_xfmr(out)["tap"]
        @test _ups_excluded(last(apply_scenario(back, [e]))) == ["already_has_source_impedance"]
        rm(path; force=true)
    end

    @testset "malformed edits" begin
        net = _ups_lv_only()
        P = _UPS_FIXTURE_PARAMS
        for kw in ((v_upstream=10e3,), (v_upstream=10e3, unit="X", region="EU"),
                   (v_upstream=-1.0, parameters=P), (v_upstream=10e3, parameters=P, tap=:auto),
                   (v_upstream=10e3, parameters=P, tap=-1.0), (v_upstream=10e3, parameters=P, snap_tap=true, tap=:nominal),
                   (v_upstream=10e3, parameters=P, lv_neutral_grounding=:floating),
                   (v_upstream=10e3, parameters=P, lv_neutral_grounding=0.0),
                   (v_upstream=10e3, parameters=P, series="EU-548-T1"),
                   (v_upstream=10e3, parameters=P, s_rating=1e5),
                   (v_upstream=10e3, parameters=merge(P, Dict("bogus" => 1))),
                   (v_upstream=10e3, parameters=Dict("s_rating" => 1e5)),
                   (v_upstream=10e3, parameters=merge(P, Dict("pk" => 1e5))),
                   (v_upstream=10e3, parameters=merge(P, Dict("tap_range" => (1.1, 0.9)))),
                   (v_upstream=10e3, parameters=P, s_sc=-1.0))
            @test_throws ArgumentError apply_scenario(net, [UpstreamSupplyEdit(; kw...)])
        end
        @test_throws ArgumentError apply_scenario(net, [UpstreamSupplyEdit(v_upstream=10e3,
            unit="NA-1P-CT-OH-120-240V-15kVA")])
    end
end

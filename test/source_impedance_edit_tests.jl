# SourceImpedanceEdit. Expected impedances are hand-computed from the IEC
# 60909-0 network-feeder formula |Z1| = c·U²/S″k and the sequence-to-phase
# identities Z1 = Zs − Zm, Z0 = Zs + 2Zm; expected selections follow from the
# rule definitions on the fixture topology.
using Test, BMOPFTools

# The four-wire teaching feeder with its 10 kV source and transformer removed:
# an ideal 400 V source pinned on the LV busbar lv0.
function _srcz_lv_only()
    net = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json"))
    delete!(net, "transformer"); delete!(net["bus"], "mv")
    delete!(net["bus"]["lv0"], "perfectly_grounded_terminals")
    v = 400 / sqrt(3)
    # The loads are rated 230 V, which would otherwise give U = √3 · 230 V.
    net["bus"]["lv0"]["v_declared"] = v
    net["voltage_source"]["grid"] = Dict{String,Any}("bus" => "lv0",
        "terminal_map" => ["a", "b", "c", "n"], "v_magnitude" => [v, v, v, 0.0],
        "v_angle" => [0.0, -2π/3, 2π/3, 0.0])
    net
end
_srcz_changes(mf) = [e for e in mf.entries if e.component_type != :extras]
_srcz_codes(mf) = [f.code for f in mf.edit_findings]

# Sequence impedances recovered from the written 3×3 linecode.
function _srcz_recover(lc)
    zs = complex(lc["R_series_1_1"], lc["X_series_1_1"])
    zm = complex(lc["R_series_1_2"], lc["X_series_1_2"])
    (zs - zm, zs + 2zm)
end

@testset "Scenario edits: source impedance" begin
    @testset "fault level: IEC 60909 network feeder" begin
        net = _srcz_lv_only()
        hash0 = BMOPFTools._case_hash(net)
        out, mf = apply_scenario(net, [SourceImpedanceEdit(s_sc=10e6, x_over_r=10.0, z0_over_z1=2.0)])
        @test BMOPFTools._case_hash(net) == hash0
        # U = √3 · 230.94 V = 400 V; |Z1| = 400²/10e6 = 0.016 Ω, split X/R = 10.
        z1mag = 400.0^2 / 10e6
        r1 = z1mag / sqrt(101)
        z1, z0 = _srcz_recover(out["linecode"]["srcz_grid"])
        @test z1 ≈ complex(r1, 10r1) rtol=RTOL_IDENTITY
        @test abs(z0) ≈ 2z1mag rtol=RTOL_IDENTITY
        @test imag(z0) / real(z0) ≈ 10.0 rtol=RTOL_IDENTITY
        # The matrix is symmetric with equal self and equal mutual terms.
        lc = out["linecode"]["srcz_grid"]
        @test all(lc["R_series_$(i)_$(j)"] == lc["R_series_$(j)_$(i)"] for i in 1:3, j in 1:3)
        @test lc["R_series_2_2"] == lc["R_series_1_1"] && lc["X_series_3_1"] == lc["X_series_1_2"]
        @test occursin("Thevenin", lc["source"])
        @test lc["derivation"]["method"] == "iec60909_network_feeder"
        @test lc["derivation"]["v_base_V"] ≈ 400.0 rtol=RTOL_IDENTITY
        @test BMOPFTools._is_source_equivalent_linecode(lc)
        # Topology: a new phase-only bus and a 1 m line to the old bus.
        @test out["bus"]["srcz_grid"]["terminal_names"] == ["a", "b", "c"]
        ln = out["line"]["srcz_grid"]
        @test (ln["bus_from"], ln["bus_to"], ln["length"], ln["linecode"]) ==
              ("srcz_grid", "lv0", 1.0, "srcz_grid")
        @test ln["terminal_map_from"] == ln["terminal_map_to"] == ["a", "b", "c"]
        # The source moved with its phase entries only; magnitudes and angles kept.
        vs = out["voltage_source"]["grid"]
        @test vs["bus"] == "srcz_grid" && vs["terminal_map"] == ["a", "b", "c"]
        @test vs["v_magnitude"] == fill(400 / sqrt(3), 3)
        @test vs["v_angle"] == [0.0, -2π/3, 2π/3]
        # The neutral the source held at 0 V is now an ideal ground.
        @test out["bus"]["lv0"]["perfectly_grounded_terminals"] == ["n"]
        # Manifest: three objects added, four source fields, one bus field.
        ch = _srcz_changes(mf)
        @test count(e -> e.field == "*", ch) == 3
        @test sort!([e.field for e in ch if e.component_type == :voltage_source]) ==
              ["bus", "terminal_map", "v_angle", "v_magnitude"]
        @test only(e for e in ch if e.component_type == :bus && e.field != "*").old_value == String[]   # absent: the empty list, as in the baseline
        prov = out["extras"]["scenario_provenance"]
        @test prov["voltage_source/grid/source_impedance"]["baseline"]["bus"] == "lv0"
        @test all(haskey(prov, "$f/srcz_grid/owner") for f in ("bus", "line", "linecode"))
        @test isempty(mf.edit_findings)
        # The edited case passes the schema check: no unknown fields.
        fs = Finding[]
        r = schema_check(out, fs)
        @test isempty(get(r, "unknown_fields_by_type", Dict()))
        @test !any(f -> f.severity == ERROR, fs)
    end

    @testset "explicit sequence impedances and defaults" begin
        out, _ = apply_scenario(_srcz_lv_only(), [SourceImpedanceEdit(z1=0.02 + 0.08im, z0=0.05 + 0.2im)])
        z1, z0 = _srcz_recover(out["linecode"]["srcz_grid"])
        @test z1 ≈ 0.02 + 0.08im rtol=RTOL_IDENTITY
        @test z0 ≈ 0.05 + 0.2im rtol=RTOL_IDENTITY
        @test out["linecode"]["srcz_grid"]["derivation"]["method"] == "sequence_impedance"
        # z0 defaults to z1: no mutual coupling.
        out1, _ = apply_scenario(_srcz_lv_only(), [SourceImpedanceEdit(z1=0.02 + 0.08im)])
        @test out1["linecode"]["srcz_grid"]["R_series_1_2"] == 0.0
        # Pure reactance, explicit base and voltage factor.
        out2, _ = apply_scenario(_srcz_lv_only(),
            [SourceImpedanceEdit(s_sc=8e6, x_over_r=Inf, v_base=420.0, c_factor=1.1)])
        z1, _ = _srcz_recover(out2["linecode"]["srcz_grid"])
        @test z1 ≈ complex(0.0, 1.1 * 420.0^2 / 8e6) rtol=RTOL_IDENTITY
    end

    @testset "selection, idempotence and id clashes" begin
        net = _srcz_lv_only()
        once, _ = apply_scenario(net, [SourceImpedanceEdit(s_sc=10e6)])
        # A second application is refused for an explicit id, skipped under :all.
        @test_throws ArgumentError apply_scenario(once, [SourceImpedanceEdit(source_ids="grid", s_sc=10e6)])
        twice, mf2 = apply_scenario(once, [SourceImpedanceEdit(s_sc=10e6)])
        @test twice["line"] == once["line"] && isempty(_srcz_changes(mf2))
        ex = only(f for f in mf2.edit_findings if f.code == "I.SCENARIO.EXCLUDED")
        @test ex.detail["reason"] == "already_has_source_impedance"
        @test "W.SCENARIO.EMPTY_SELECTION" in _srcz_codes(mf2)
        @test_throws ArgumentError apply_scenario(net, [SourceImpedanceEdit(source_ids="nope", s_sc=1e6)])
        # Clashing ids get a suffix.
        net["bus"]["srcz_grid"] = Dict{String,Any}("terminal_names" => ["a"])
        out, _ = apply_scenario(net, [SourceImpedanceEdit(s_sc=10e6)])
        @test out["voltage_source"]["grid"]["bus"] == "srcz_grid_2"
        @test out["line"]["srcz_grid"]["bus_from"] == "srcz_grid_2"
        # A single-phase source is not eligible.
        sp = _srcz_lv_only()
        sp["voltage_source"]["grid"]["terminal_map"] = ["a", "n"]
        sp["voltage_source"]["grid"]["v_magnitude"] = [230.0, 0.0]
        sp["voltage_source"]["grid"]["v_angle"] = [0.0, 0.0]
        _, mfs = apply_scenario(sp, [SourceImpedanceEdit(s_sc=1e6)])
        @test only(f for f in mfs.edit_findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] ==
              "not_three_phase"
        err = try apply_scenario(sp, [SourceImpedanceEdit(source_ids=["grid"], s_sc=1e6)]); "" catch e; sprint(showerror, e) end
        @test occursin("not_three_phase", err)
        # Two sources on one bus would get parallel impedances.
        two = _srcz_lv_only()
        two["voltage_source"]["grid2"] = deepcopy(two["voltage_source"]["grid"])
        _, mft2 = apply_scenario(two, [SourceImpedanceEdit(s_sc=1e6)])
        @test sort([f.detail["reason"] for f in mft2.edit_findings if f.code == "I.SCENARIO.EXCLUDED"]) ==
              ["shared_bus", "shared_bus"]
        # A source already behind a tagged Thevenin line (as from_dss imports a
        # Vsource) is not given a second impedance in series.
        th = _srcz_lv_only()
        th["bus"]["emf"] = Dict{String,Any}("terminal_names" => ["a", "b", "c"])
        th["linecode"]["vs_z"] = Dict{String,Any}("source" => "OpenDSS Vsource.grid Thevenin impedance",
            (k => 0.0 for i in 1:3, j in 1:3 for k in ("R_series_$(i)_$(j)", "X_series_$(i)_$(j)"))...)
        th["line"]["vs_z"] = Dict{String,Any}("bus_from" => "emf", "bus_to" => "lv0", "linecode" => "vs_z",
            "length" => 1.0, "terminal_map_from" => ["a", "b", "c"], "terminal_map_to" => ["a", "b", "c"])
        th["voltage_source"]["grid"]["bus"] = "emf"
        th["voltage_source"]["grid"]["terminal_map"] = ["a", "b", "c"]
        th["voltage_source"]["grid"]["v_magnitude"] = fill(400 / sqrt(3), 3)
        th["voltage_source"]["grid"]["v_angle"] = [0.0, -2π/3, 2π/3]
        _, mft = apply_scenario(th, [SourceImpedanceEdit(s_sc=1e6)])
        @test only(f for f in mft.edit_findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] ==
              "already_has_source_impedance"
    end

    @testset "source bounds are referred upstream" begin
        net = _srcz_lv_only()
        net["voltage_source"]["grid"]["p_max"] = [5e4, 5e4, 5e4]
        net["voltage_source"]["grid"]["cost"] = 1.0
        out, mf = apply_scenario(net, [SourceImpedanceEdit(s_sc=10e6)])
        f = only(f for f in mf.edit_findings if f.code == "W.SCENARIO.SOURCE_BOUNDS_REFERRED")
        @test f.detail["fields"] == ["p_max", "cost"] && f.detail["new_bus"] == "srcz_grid"
        @test out["voltage_source"]["grid"]["p_max"] == [5e4, 5e4, 5e4]
    end

    @testset "malformed edits" begin
        net = _srcz_lv_only()
        for kw in ((;), (s_sc=1e6, z1=0.1im), (s_sc=-1.0,), (s_sc=1e6, x_over_r=-1.0),
                   (s_sc=1e6, z0=0.1im), (z1=-0.1 + 0.1im,), (z1=0.1im, v_base=400.0),
                   (s_sc=1e6, z0_over_z1=0.0), (s_sc=1e6, id_prefix=" "))
            @test_throws ArgumentError apply_scenario(net, [SourceImpedanceEdit(; kw...)])
        end
        @test_throws ArgumentError SourceImpedanceEdit(z1="0.1")
    end

    @testset "preview equals apply; JSON round trip" begin
        net = _srcz_lv_only()
        e = SourceImpedanceEdit(s_sc=10e6)
        p = preview_scenario(net, [e])
        out, mf = apply_scenario(net, [e])
        @test length(p.entries) == length(mf.entries)
        @test all(a.field == b.field && a.component_id == b.component_id for (a, b) in zip(p.entries, mf.entries))
        path = tempname() * ".json"
        write_bmopf(out, path)
        back = parse_bmopf(path)
        @test back["linecode"]["srcz_grid"]["R_series_1_1"] == out["linecode"]["srcz_grid"]["R_series_1_1"]
        _, mfb = apply_scenario(back, [e])
        @test only(f for f in mfb.edit_findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] ==
              "already_has_source_impedance"
        rm(path; force=true)
    end
end

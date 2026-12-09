# LoadLawEdit (#416) and mix_zip. Expected values follow from the law's
# definition (ZIP polynomial / power law at r = V/V₀), never from the code under test.
using Test, BMOPFTools, JSON3

const _LL_FIXTURE = joinpath(@__DIR__, "data", "case_development", "feeder.json")
_ll_net() = parse_bmopf(_LL_FIXTURE)

# Extra loads on the feeder: a delta bank and phase-to-phase / phase-to-neutral
# single-phase loads on the 3-phase-plus-neutral bus "far".
function _ll_net_mixed()
    net = _ll_net()
    net["load"]["delta"] = Dict{String,Any}("bus" => "far", "terminal_map" => ["1", "2", "3"],
        "configuration" => "DELTA", "model" => "constant_power",
        "p_nom" => [500.0, 600.0, 700.0], "q_nom" => [50.0, 60.0, 70.0])
    net["load"]["pp"] = Dict{String,Any}("bus" => "far", "terminal_map" => ["1", "2"],
        "configuration" => "SINGLE_PHASE", "model" => "constant_power",
        "p_nom" => [300.0], "q_nom" => [30.0])
    net["load"]["pn"] = Dict{String,Any}("bus" => "far", "terminal_map" => ["3", "n"],
        "configuration" => "SINGLE_PHASE", "model" => "constant_power",
        "p_nom" => [200.0], "q_nom" => [20.0])
    net
end

_zip_factor(t, r) = t[1] * r^2 + t[2] * r + t[3]

@testset "Scenario edits: load laws" begin
    @testset "ZIP assignment at the existing reference" begin
        net = _ll_net()
        hash0 = BMOPFTools._case_hash(net)
        out, mf = apply_scenario(net, [LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3),
                                                   beta=(0.6, 0.2, 0.2))])
        @test BMOPFTools._case_hash(net) == hash0
        for lid in ("near", "far")
            l = out["load"][lid]
            @test l["model"] == "zip"
            @test l["alpha_z"] == [0.4, 0.4, 0.4] && l["alpha_i"] == [0.3, 0.3, 0.3]
            @test l["alpha_p"] == [0.3, 0.3, 0.3]
            @test l["beta_z"] == [0.6, 0.6, 0.6] && l["beta_p"] == [0.2, 0.2, 0.2]
            @test l["p_nom"] == net["load"][lid]["p_nom"]     # power at the reference is kept
            @test l["v_nom"] == net["load"][lid]["v_nom"]
        end
        @test all(e -> e.rule == "scenario_load_law", mf.entries)
        @test isempty(mf.edit_findings)       # the PSK-000004 contract passes
        # Idempotent.
        again, mf2 = apply_scenario(out, [LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3),
                                                      beta=(0.6, 0.2, 0.2))])
        @test again["load"] == out["load"]
        @test isempty(mf2.entries)
    end

    @testset "per-sub-load coefficients and exponents" begin
        net = _ll_net()
        alpha = [(1.0, 0.0, 0.0), (0.2, 0.5, 0.3), (-0.3, 0.9, 0.4)]   # negative entries allowed
        beta = [(0.0, 0.0, 1.0), (0.5, 0.5, 0.0), (1.2, -0.4, 0.2)]
        out, _ = apply_scenario(net, [LoadLawEdit(; load_ids=["near"], law=:zip, alpha, beta)])
        l = out["load"]["near"]
        @test l["alpha_z"] == [1.0, 0.2, -0.3] && l["beta_i"] == [0.0, 0.5, -0.4]
        @test out["load"]["far"] == net["load"]["far"]           # unselected load untouched
        ex, _ = apply_scenario(net, [LoadLawEdit(load_ids=["near", "far"], law=:exponential,
                                                 gamma_p=[0.7, 1.3, 1.8], gamma_q=2.5)])
        @test ex["load"]["far"]["gamma_p"] == [0.7, 1.3, 1.8]
        @test ex["load"]["far"]["gamma_q"] == [2.5, 2.5, 2.5]
        @test ex["load"]["far"]["model"] == "exponential"
    end

    @testset "obsolete fields are removed with an audit entry" begin
        net = _ll_net()
        zipped, _ = apply_scenario(net, [LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3),
                                                     beta=(0.6, 0.2, 0.2))])
        ex, mf = apply_scenario(zipped, [LoadLawEdit(law=:exponential, gamma_p=1.0, gamma_q=2.0)])
        l = ex["load"]["near"]
        @test !any(k -> haskey(l, k), ("alpha_z", "alpha_i", "alpha_p", "beta_z", "beta_i", "beta_p"))
        removed = [e for e in mf.entries if e.rule == "scenario_load_law_obsolete_field"]
        @test length(removed) == 2 * 6
        @test all(e -> e.new_value === nothing, removed)
        cp, _ = apply_scenario(ex, [LoadLawEdit(law=:constant_power)])
        @test !haskey(cp["load"]["near"], "gamma_p")
        @test cp["load"]["near"]["model"] == "constant_power"
    end

    @testset "normalization of rounded coefficients" begin
        net = _ll_net()
        @test_throws ArgumentError apply_scenario(net, [LoadLawEdit(law=:zip,
            alpha=(0.33, 0.33, 0.33), beta=(0.6, 0.2, 0.2))])
        out, mf = apply_scenario(net, [LoadLawEdit(law=:zip, alpha=(0.33, 0.33, 0.33),
            beta=(0.6, 0.2, 0.2), normalize=true)])
        l = out["load"]["near"]
        @test l["alpha_z"][1] + l["alpha_i"][1] + l["alpha_p"][1] ≈ 1 rtol=RTOL_IDENTITY
        @test l["alpha_z"][1] == 0.33 / 0.99
        @test any(e -> occursin("normalized", e.note), mf.entries)
    end

    @testset "reference resolution" begin
        net = _ll_net_mixed()
        out, mf = apply_scenario(net, [LoadLawEdit(law=:constant_impedance,
                                                   reference=:connection_nominal)])
        @test out["load"]["near"]["v_nom"] == fill(230.0, 3)            # phase to neutral
        @test out["load"]["delta"]["v_nom"] == fill(sqrt(3) * 230.0, 3)  # line to line, balanced
        @test out["load"]["pp"]["v_nom"] == [sqrt(3) * 230.0]
        @test out["load"]["pn"]["v_nom"] == [230.0]
        @test any(e -> occursin("connection_nominal_pair_from_arrangement", e.note), mf.entries)
        # A one-terminal SINGLE_PHASE load is phase to reference, like WYE.
        one = deepcopy(net)
        one["load"]["p1"] = Dict{String,Any}("bus" => "far", "terminal_map" => ["2"],
            "configuration" => "SINGLE_PHASE", "model" => "constant_power",
            "p_nom" => [100.0], "q_nom" => [10.0])
        o1, _ = apply_scenario(one, [LoadLawEdit(load_ids=["p1"], law=:constant_current,
                                                 reference=:connection_nominal)])
        @test o1["load"]["p1"]["v_nom"] == [230.0] && o1["load"]["p1"]["model"] == "constant_current"
        # The derived reference is the nominal, not an edited operating setpoint.
        both, _ = apply_scenario(net, [SourceVoltageEdit(factor=1.1),
            LoadLawEdit(law=:constant_impedance, reference=:connection_nominal)])
        @test both["load"]["near"]["v_nom"] == fill(230.0, 3)
        @test both["load"]["delta"]["v_nom"] == fill(sqrt(3) * 230.0, 3)
        # Explicit reference, per sub-load.
        ex, _ = apply_scenario(net, [LoadLawEdit(load_ids=["near"], law=:constant_current,
            reference=:explicit, v_ref=[231.0, 232.0, 233.0])])
        @test ex["load"]["near"]["v_nom"] == [231.0, 232.0, 233.0]
        # :existing needs a v_nom: the extra loads have none.
        @test_throws ArgumentError apply_scenario(net, [LoadLawEdit(load_ids=["delta"],
            law=:constant_impedance)])
        _, mfx = apply_scenario(net, [LoadLawEdit(law=:constant_impedance)])
        excluded = Dict(f.component_id => f.detail["reason"] for f in mfx.edit_findings
                        if f.code == "I.SCENARIO.EXCLUDED")
        @test excluded == Dict("delta" => "unresolved_reference", "pp" => "unresolved_reference",
                               "pn" => "unresolved_reference")
    end

    @testset "line-to-line derived reference needs three phases" begin
        net = _ll_net()
        # A split, two-phase bus: no balanced three-phase arrangement to rely on.
        net["bus"]["two"] = Dict{String,Any}("terminal_names" => ["1", "2", "n"])
        net["line"]["l4"] = Dict{String,Any}("bus_from" => "far", "bus_to" => "two",
            "terminal_map_from" => ["1", "2", "n"], "terminal_map_to" => ["1", "2", "n"],
            "linecode" => "cable", "length" => 10.0)
        net["load"]["pp2"] = Dict{String,Any}("bus" => "two", "terminal_map" => ["1", "2"],
            "configuration" => "SINGLE_PHASE", "model" => "constant_power",
            "p_nom" => [300.0], "q_nom" => [30.0])
        @test_throws ArgumentError apply_scenario(net, [LoadLawEdit(load_ids=["pp2"],
            law=:constant_impedance, reference=:connection_nominal)])
    end

    @testset "re-anchoring an existing voltage-dependent law" begin
        net = _ll_net()
        zipped, _ = apply_scenario(net, [LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3),
                                                     beta=(0.6, 0.2, 0.2))])
        moved = LoadLawEdit(load_ids=["near"], law=:exponential, gamma_p=0.8, gamma_q=2.5,
                            reference=:explicit, v_ref=240.0)
        @test_throws ArgumentError apply_scenario(zipped, [moved])
        _, mfr = apply_scenario(zipped, [LoadLawEdit(load_ids=:all, law=:exponential,
            gamma_p=0.8, gamma_q=2.5, reference=:explicit, v_ref=240.0)])
        @test all(f -> f.detail["reason"] == "reanchor_required",
                  filter(f -> f.code == "I.SCENARIO.EXCLUDED", mfr.edit_findings))
        @test "W.SCENARIO.EMPTY_SELECTION" in [f.code for f in mfr.edit_findings]
        out, mf = apply_scenario(zipped, [LoadLawEdit(law=:exponential, gamma_p=0.8,
            gamma_q=2.5, reference=:explicit, v_ref=240.0, reanchor=:preserve_reference_power)])
        r = 240.0 / 230.0
        p0 = Float64.(net["load"]["near"]["p_nom"]); q0 = Float64.(net["load"]["near"]["q_nom"])
        @test out["load"]["near"]["p_nom"] ≈ p0 .* _zip_factor((0.4, 0.3, 0.3), r) rtol=RTOL_IDENTITY
        @test out["load"]["near"]["q_nom"] ≈ q0 .* _zip_factor((0.6, 0.2, 0.2), r) rtol=RTOL_IDENTITY
        @test count(e -> e.rule == "scenario_load_law_reanchor", mf.entries) == 4
        # A constant-power load has no anchor to move: no re-anchoring needed.
        cp, mfc = apply_scenario(net, [LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3),
            beta=(0.6, 0.2, 0.2), reference=:explicit, v_ref=240.0)])
        @test cp["load"]["near"]["p_nom"] == net["load"]["near"]["p_nom"]
        @test !any(e -> e.rule == "scenario_load_law_reanchor", mfc.entries)
        # Same reference, different law: the reference power is already right.
        same, mfs = apply_scenario(zipped, [LoadLawEdit(law=:constant_current)])
        @test same["load"]["near"]["p_nom"] == net["load"]["near"]["p_nom"]
    end

    @testset "voltage-base contract (PSK-000004)" begin
        net = _ll_net()
        bad = LoadLawEdit(law=:constant_impedance, reference=:explicit, v_ref=400.0)
        @test_throws ArgumentError apply_scenario(net, [bad])
        out, mf = apply_scenario(net, [LoadLawEdit(law=:constant_impedance, reference=:explicit,
            v_ref=400.0, allow_base_mismatch=true)])
        @test out["load"]["near"]["v_nom"] == fill(400.0, 3)
        @test "E.SCENARIO.LOAD_REFERENCE_MISMATCH" in [f.code for f in mf.edit_findings]
    end

    @testset "malformed edits and ineligible loads" begin
        net = _ll_net()
        for e in (LoadLawEdit(law=:quadratic), LoadLawEdit(law=:zip),
                  LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3)),
                  LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3), beta=(NaN, 0.5, 0.5)),
                  LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3), beta=(0.6, 0.2, 0.2), gamma_p=1.0),
                  LoadLawEdit(law=:exponential, gamma_p=1.0),
                  LoadLawEdit(law=:exponential, gamma_p=Inf, gamma_q=1.0),
                  LoadLawEdit(law=:exponential, gamma_p=1.0, gamma_q=1.0, alpha=(1.0, 0.0, 0.0)),
                  LoadLawEdit(law=:constant_impedance, alpha=(1.0, 0.0, 0.0)),
                  LoadLawEdit(law=:constant_impedance, normalize=true),
                  LoadLawEdit(law=:constant_impedance, reference=:explicit),
                  LoadLawEdit(law=:constant_impedance, reference=:explicit, v_ref=-1.0),
                  LoadLawEdit(law=:constant_impedance, v_ref=230.0),
                  LoadLawEdit(law=:constant_impedance, reference=:declared),
                  LoadLawEdit(law=:constant_impedance, reanchor=:always),
                  LoadLawEdit(law=:constant_impedance, load_ids=String[]),
                  LoadLawEdit(law=:constant_impedance, load_ids=["near", "near"]),
                  LoadLawEdit(law=:constant_impedance, load_ids=["nope"]),
                  LoadLawEdit(law=:zip, alpha=[(1.0, 0.0, 0.0)], beta=(1.0, 0.0, 0.0), load_ids=["near"]),
                  LoadLawEdit(law=:zip, alpha=(0.0, 0.0, 0.0), beta=(1.0, 0.0, 0.0), normalize=true))
            @test_throws ArgumentError apply_scenario(net, [e])
        end
        ts = deepcopy(net)
        ts["load"]["far"]["time_series"] = Dict{String,Any}("p_nom" => "profile")
        _, mf = apply_scenario(ts, [LoadLawEdit(law=:constant_impedance)])
        @test only(mf.edit_findings).detail["reason"] == "time_varying_load"
        @test_throws ArgumentError apply_scenario(ts, [LoadLawEdit(load_ids=["far"],
            law=:constant_impedance)])
        # Per-sub-load vectors need explicit ids; a wrong length is then an error.
        @test_throws ArgumentError LoadLawEdit(law=:exponential, gamma_p=[1.0, 1.0], gamma_q=2.0) |>
            e -> apply_scenario(net, [e])
        @test_throws ArgumentError apply_scenario(net, [LoadLawEdit(load_ids=["near"],
            law=:exponential, gamma_p=[1.0, 1.0], gamma_q=2.0)])
    end

    @testset "preview, round trip, CaseScenario" begin
        net = _ll_net()
        edits = [LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3), beta=(0.6, 0.2, 0.2))]
        p = preview_scenario(net, edits)
        out, mf = apply_scenario(net, edits; name="zip")
        key(e) = (e.component_id, e.field, e.old_value, e.new_value)
        @test key.(p.entries) == key.(mf.entries)
        path = tempname() * ".json"
        write_bmopf(out, path)
        back = parse_bmopf(path)
        @test back["load"]["near"]["alpha_z"] == out["load"]["near"]["alpha_z"]
        @test back["load"]["near"]["model"] == "zip"
        rm(path)
        d = JSON3.read(JSON3.write(manifest_to_dict(mf)))
        edit = only(d["recipe"]["parameters"]["edits"])
        @test edit["type"] == "LoadLawEdit" && edit["parameters"]["law"] == "zip"
        @test edit["parameters"]["alpha"] == [0.4, 0.3, 0.3]
        c, _ = materialize_scenario(net, CaseScenario(name="cvr", edits=edits))
        @test c["load"]["far"]["model"] == "zip"
    end

    @testset "mix_zip" begin
        # Closure: the aggregate law equals the sum of class laws at every voltage.
        classes = [(alpha=(1.0, 0.0, 0.0), beta=(0.2, 0.3, 0.5), p=600.0, q=100.0),
                   (alpha=(0.0, 0.0, 1.0), beta=(0.0, 1.0, 0.0), p=400.0, q=300.0),
                   (alpha=(-0.2, 0.8, 0.4), beta=(1.5, -0.7, 0.2), p=250.0, q=-50.0)]
        mix = mix_zip(classes)
        P = sum(c.p for c in classes); Q = sum(c.q for c in classes)
        for r in (0.85, 1.0, 1.12)
            @test P * _zip_factor(mix.alpha, r) ≈ sum(c.p * _zip_factor(c.alpha, r) for c in classes) rtol=RTOL_IDENTITY
            @test Q * _zip_factor(mix.beta, r) ≈ sum(c.q * _zip_factor(c.beta, r) for c in classes) rtol=RTOL_IDENTITY
        end
        @test sum(mix.alpha) ≈ 1 rtol=RTOL_IDENTITY
        @test sum(mix.beta) ≈ 1 rtol=RTOL_IDENTITY
        @test_throws ArgumentError mix_zip([])
        @test_throws ArgumentError mix_zip([(alpha=(0.5, 0.0, 0.0), beta=(1.0, 0.0, 0.0), p=1.0, q=1.0)])
        @test_throws ArgumentError mix_zip([(alpha=(1.0, 0.0, 0.0), beta=(1.0, 0.0, 0.0), p=1.0, q=1.0),
                                            (alpha=(1.0, 0.0, 0.0), beta=(1.0, 0.0, 0.0), p=1.0, q=-1.0)])
        @test_throws ArgumentError mix_zip([(alpha=(1.0, 0.0, 0.0), p=1.0, q=1.0)])
    end

    @testset "usability: inputs, errors, reference tolerance" begin
        net = _ll_net_mixed()
        # Vectors for triples, integers, a single id.
        a, _ = apply_scenario(net, LoadLawEdit(load_ids="near", law=:zip, alpha=[1, 0, 0],
                                               beta=(0, 0, 1)))
        @test a["load"]["near"]["alpha_z"] == [1.0, 1.0, 1.0]
        @test_throws ArgumentError LoadLawEdit(law=:zip, alpha=[0.5, 0.5], beta=(1, 0, 0))
        @test_throws ArgumentError LoadLawEdit(law=:exponential, gamma_p="1.4", gamma_q=2)
        # All ineligible explicit loads in one error, with remedies.
        err = try
            apply_scenario(net, [LoadLawEdit(load_ids=["delta", "pp", "near"],
                                             law=:constant_impedance)]); nothing
        catch ex
            ex
        end
        @test err isa ArgumentError
        @test occursin("'delta'", err.msg) && occursin("'pp'", err.msg) && !occursin("'near'", err.msg)
        @test occursin("reference = :explicit", err.msg)
        # A rule that reaches nothing eligible says so.
        _, mf = apply_scenario(net, [LoadLawEdit(law=:constant_impedance, reference=:existing)])
        @test !("W.SCENARIO.EMPTY_SELECTION" in [f.code for f in mf.edit_findings])  # near/far qualify
        bare = deepcopy(net); delete!(bare["load"], "near"); delete!(bare["load"], "far")
        _, mf = apply_scenario(bare, [LoadLawEdit(law=:constant_impedance)])
        @test "W.SCENARIO.EMPTY_SELECTION" in [f.code for f in mf.edit_findings]
        # A rounding-level difference between v_nom and the derived reference is the same anchor.
        z, _ = apply_scenario(_ll_net(), [LoadLawEdit(law=:constant_impedance)])
        z["load"]["near"]["v_nom"] = fill(230.0 * (1 + 1e-12), 3)
        moved, mfm = apply_scenario(z, [LoadLawEdit(load_ids=["near"], law=:zip,
            alpha=(0.4, 0.3, 0.3), beta=(0.6, 0.2, 0.2), reference=:connection_nominal)])
        @test !any(e -> e.rule == "scenario_load_law_reanchor", mfm.entries)
    end

    @testset "review: declared pair arrangement, per-load base check" begin
        # Two 230 V terminals declared 180° apart on a three-phase bus: the pair
        # nominal is |230∠0 − 230∠180°| = 460 V, not √3·230 V.
        net = _ll_net_mixed()
        net["bus"]["far"]["va_nom"] = [0.0, pi, 2pi / 3]
        out, _ = apply_scenario(net, LoadLawEdit(load_ids=["pp"], law=:constant_impedance,
                                                 reference=:connection_nominal))
        @test out["load"]["pp"]["v_nom"][1] ≈ 460.0 rtol=RTOL_IDENTITY
        # Delta coils follow the same declared arrangement, pair by pair.
        od, _ = apply_scenario(net, LoadLawEdit(load_ids=["delta"], law=:constant_impedance,
                                                reference=:connection_nominal))   # default keywords
        @test od["load"]["delta"]["v_nom"] ≈ [460.0, 230 * abs(cis(pi) - cis(2pi / 3)),
                                              230 * abs(cis(2pi / 3) - 1)] rtol=RTOL_IDENTITY
        # A load whose base cannot be resolved does not hide a known mismatch.
        two = _ll_net()
        two["bus"]["isl"] = Dict{String,Any}("terminal_names" => ["1", "n"])
        two["load"]["isl"] = Dict{String,Any}("bus" => "isl", "terminal_map" => ["1", "n"],
            "configuration" => "WYE", "model" => "constant_power", "p_nom" => [1.0], "q_nom" => [0.0],
            "v_nom" => [230.0])
        bad = LoadLawEdit(load_ids=["near", "isl"], law=:constant_impedance, reference=:explicit, v_ref=400.0)
        @test_throws ArgumentError apply_scenario(two, bad)
        ok, mfo = apply_scenario(two, LoadLawEdit(load_ids=["near", "isl"], law=:constant_impedance,
                                                  reference=:explicit, v_ref=400.0, allow_base_mismatch=true))
        codes = [f.code for f in mfo.edit_findings]
        @test "E.SCENARIO.LOAD_REFERENCE_MISMATCH" in codes
        @test "W.SCENARIO.LOAD_REFERENCE_UNCHECKED" in codes
    end

    @testset "review 3: declared geometry end to end, positive references" begin
        # On 230 V phases declared at [0, π, 2π/3] the 2-3 coil is 230 V; the
        # derived reference passes the post-edit check with default keywords.
        net = _ll_net_mixed()
        net["bus"]["far"]["va_nom"] = [0.0, pi, 2pi / 3]
        out, mf = apply_scenario(net, LoadLawEdit(load_ids=["delta", "pp"], law=:constant_impedance,
                                                  reference=:connection_nominal))
        @test out["load"]["delta"]["v_nom"][2] ≈ 230 * abs(cis(pi) - cis(2pi / 3)) rtol=RTOL_IDENTITY
        @test !any(f -> startswith(f.code, "E."), mf.edit_findings)
        # An explicit balanced-√3 reference disagrees with the declared 230 V of
        # the delta's 2-3 coil (ratio 1.73), so it is refused.
        @test_throws ArgumentError apply_scenario(net, LoadLawEdit(load_ids=["delta"], law=:constant_impedance,
                                                                   reference=:explicit, v_ref=sqrt(3) * 230))
        # Two phases declared in phase: no zero reference, the load is not eligible.
        co = _ll_net_mixed()
        co["bus"]["far"]["va_nom"] = [0.0, 0.0, 2pi / 3]
        @test_throws ArgumentError apply_scenario(co, LoadLawEdit(load_ids=["pp"], law=:constant_impedance,
                                                                  reference=:connection_nominal))
        _, mfc = apply_scenario(co, LoadLawEdit(law=:constant_impedance, reference=:connection_nominal))
        @test any(f -> f.component_id == "pp" && f.detail["reason"] == "unresolved_reference",
                  filter(f -> f.code == "I.SCENARIO.EXCLUDED", mfc.edit_findings))
        # A SINGLE_PHASE load is checked too.
        sp = _ll_net_mixed()
        @test_throws ArgumentError apply_scenario(sp, LoadLawEdit(load_ids=["pn"], law=:constant_impedance,
                                                                  reference=:explicit, v_ref=400.0))
    end

    @testset "review 3: preview cost grows linearly with the number of loads" begin
        function radial(n)
            net = _ll_net(); prev = "far"
            for k in 1:n
                b = "c$k"
                net["bus"][b] = Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"])
                net["line"]["x$k"] = Dict{String,Any}("bus_from" => prev, "bus_to" => b,
                    "terminal_map_from" => ["1", "2", "3", "n"], "terminal_map_to" => ["1", "2", "3", "n"],
                    "linecode" => "cable", "length" => 10.0)
                net["load"]["d$k"] = Dict{String,Any}("bus" => b, "terminal_map" => ["1", "2", "3"],
                    "configuration" => "DELTA", "p_nom" => [1.0, 1.0, 1.0], "q_nom" => [0.0, 0.0, 0.0])
                prev = b
            end
            net
        end
        e = LoadLawEdit(law=:constant_impedance, reference=:connection_nominal)
        preview_scenario(radial(10), e)                   # compile
        small, large = radial(100), radial(400)
        a100 = @allocated preview_scenario(small, e)
        a400 = @allocated preview_scenario(large, e)
        # Four times the loads: about 4x allocation when network quantities are
        # computed once per edit, 16x when they are recomputed per load.
        @test a400 < 8 * a100
    end
end

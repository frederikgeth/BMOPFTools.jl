using Test, BMOPFTools, JSON3

# Names each stable Finding code emitted by the scientific contracts and the
# post-solve solution profiler that no other test file names. Every testset
# asserts the code on a mutated input and its absence on the unmutated base.
# No solver is run: result dicts are built by hand.

const _FCCS_NEGATIVE = joinpath(@__DIR__, "fixtures", "negative")

_fccs_json(parts...) = JSON3.read(read(joinpath(_FCCS_NEGATIVE, parts...), String), Dict{String,Any})
_fccs_codes(findings) = Set(f.code for f in findings)
_fccs_has(findings, code) = any(f -> f.code == code, findings)
_fccs_only(findings, code) = only(filter(f -> f.code == code, findings))

# The hand-written results in this file exercise one check at a time and are
# not circuit solutions, so the recomputed circuit equations are switched off.
const _FCCS_SYNTHETIC_RESULT = let cfg = load_config()
    cfg["solution"]["equation_residuals"] = false
    cfg
end

function _fccs_profile(net, result)
    findings = Finding[]
    summary = BMOPFTools.solution_check(net, result, findings; config=_FCCS_SYNTHETIC_RESULT)
    findings, summary
end

# Clean three-phase four-wire single-line feeder (same shape as the builders in
# solution_profiling_tests.jl).
function _fccs_net()
    Dict{String,Any}(
        "name" => "finding_coverage_net",
        "bus" => Dict{String,Any}(
            "sourcebus" => Dict{String,Any}(
                "terminal_names" => ["a", "b", "c", "n"],
                "perfectly_grounded_terminals" => ["n"],
            ),
            "b1" => Dict{String,Any}(
                "terminal_names" => ["a", "b", "c", "n"],
                "v_min" => [200.0, 200.0, 200.0],
                "v_max" => [260.0, 260.0, 260.0],
            ),
        ),
        "voltage_source" => Dict{String,Any}(
            "src" => Dict{String,Any}(
                "bus" => "sourcebus",
                "terminal_map" => ["a", "b", "c", "n"],
                "v_magnitude" => [230.0, 230.0, 230.0, 0.0],
                "v_angle" => [0.0, -2π / 3, 2π / 3, 0.0],
            ),
        ),
        "linecode" => Dict{String,Any}(
            "lc1" => Dict{String,Any}(
                "R_series_1_1" => 0.02, "R_series_2_2" => 0.02,
                "R_series_3_3" => 0.02, "R_series_4_4" => 0.01,
                "i_max" => [200.0, 200.0, 200.0, 200.0],
            ),
        ),
        "line" => Dict{String,Any}(
            "l1" => Dict{String,Any}(
                "bus_from" => "sourcebus", "bus_to" => "b1",
                "length" => 100.0, "linecode" => "lc1",
                "terminal_map_from" => ["a", "b", "c", "n"],
                "terminal_map_to" => ["a", "b", "c", "n"],
            ),
        ),
        "load" => Dict{String,Any}(
            "ld1" => Dict{String,Any}(
                "bus" => "b1", "terminal_map" => ["a", "b", "c", "n"],
                "configuration" => "WYE",
                "p_nom" => [1000.0, 1000.0, 1000.0],
                "q_nom" => [100.0, 100.0, 100.0],
            ),
        ),
        "generator" => Dict{String,Any}(
            "g1" => Dict{String,Any}(
                "bus" => "sourcebus", "terminal_map" => ["a", "b", "c", "n"],
                "configuration" => "WYE",
                "p_min" => [0.0, 0.0, 0.0], "p_max" => [2000.0, 2000.0, 2000.0],
                "q_min" => [-500.0, -500.0, -500.0], "q_max" => [500.0, 500.0, 500.0],
            ),
        ),
    )
end

_fccs_phasor(vm, va) = Dict{String,Any}("vr" => vm * cos(va), "vi" => vm * sin(va), "vm" => vm, "va" => va)

function _fccs_bus_result(; vm=230.0, shift=0.0)
    Dict{String,Any}(
        "a" => _fccs_phasor(vm, 0.0 + shift),
        "b" => _fccs_phasor(vm, -2π / 3 + shift),
        "c" => _fccs_phasor(vm, 2π / 3 + shift),
        "n" => Dict{String,Any}("vr" => 0.0, "vi" => 0.0, "vm" => 0.0, "va" => 0.0),
    )
end

function _fccs_result()
    line_phase() = Dict{String,Any}("cr_fr" => 5.0, "ci_fr" => 0.0, "cr_to" => -5.0,
                                    "ci_to" => 0.0, "cm_fr" => 5.0, "cm_to" => 5.0)
    Dict{String,Any}(
        "termination_status" => "LOCALLY_SOLVED",
        "objective" => 0.0,
        "solve_time" => 0.1,
        "bus" => Dict{String,Any}("sourcebus" => _fccs_bus_result(), "b1" => _fccs_bus_result()),
        "line" => Dict{String,Any}("l1" => Dict{String,Any}(
            "a" => line_phase(), "b" => line_phase(), "c" => line_phase(),
            "n" => Dict{String,Any}("cr_fr" => 0.0, "ci_fr" => 0.0, "cr_to" => 0.0,
                                    "ci_to" => 0.0, "cm_fr" => 0.0, "cm_to" => 0.0))),
        "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
            t => Dict{String,Any}("ps" => 0.0, "qs" => 0.0) for t in ("a", "b", "c"))),
        "switch" => Dict{String,Any}(),
        "load" => Dict{String,Any}("ld1" => Dict{String,Any}(
            t => Dict{String,Any}("crd" => 4.35, "cid" => 0.0, "pd" => 1000.0, "qd" => 100.0)
            for t in ("a", "b", "c"))),
        "generator" => Dict{String,Any}("g1" => Dict{String,Any}(
            t => Dict{String,Any}("crg" => 5.0, "cig" => 0.0, "pg" => 1050.0, "qg" => 100.0)
            for t in ("a", "b", "c"))),
        "transformer" => Dict{String,Any}(),
        # 3 x 50 W line copper loss (5 % of load), below the loss-fraction threshold.
        "losses" => Dict{String,Any}("p_loss" => 150.0, "q_loss" => 0.0),
    )
end

# Single-phase IBR on a one-bus case (same shape as controller_compliance_tests.jl).
function _fccs_ibr_net(; volt_watt::Bool)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => Dict{String,Any}(
            "terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
            "bus" => "b", "terminal_map" => ["a"], "v_magnitude" => [250.0], "v_angle" => [0.0])),
        "ibr" => Dict{String,Any}("pv" => Dict{String,Any}(
            "bus" => "b", "terminal_map" => ["a", "n"], "topology" => "SINGLE_PHASE",
            "p_min" => [0.0], "p_max" => [5250.0], "q_min" => [0.0], "q_max" => [0.0],
            "s_max" => [5250.0])),
    )
    if volt_watt
        net["ibr"]["pv"]["control_profile"] = "vw"
        net["control_profile"] = Dict{String,Any}("vw" => Dict{String,Any}(
            "volt_watt" => Dict{String,Any}(
                "breakpoints" => [253.0, 260.0], "p_limits" => [0.0, 1.0],
                "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX",
                "voltage_reference" => "PN_PER_PHASE")))
    end
    net
end

function _fccs_ibr_result(pg)
    Dict{String,Any}(
        "termination_status" => "LOCALLY_SOLVED",
        "bus" => Dict{String,Any}("b" => Dict{String,Any}(
            "a" => _fccs_phasor(250.0, 0.0),
            "n" => Dict{String,Any}("vr" => 0.0, "vi" => 0.0, "vm" => 0.0, "va" => 0.0))),
        "ibr" => Dict{String,Any}("pv" => Dict{String,Any}(
            "a" => Dict{String,Any}("pg" => pg, "qg" => 0.0))),
    )
end

@testset "Finding coverage: scientific contracts and solution profiling" begin

    @testset "I.CONTRACT.SEQUENCE_NOT_APPLICABLE" begin
        code = "I.CONTRACT.SEQUENCE_NOT_APPLICABLE"
        dir = joinpath(_FCCS_NEGATIVE, "positive-sequence-collapse")
        source = parse_bmopf(joinpath(dir, "source.json"))
        target = parse_bmopf(joinpath(dir, "target.json"))
        declarations = Dict(
            "balanced_boundary_data" => true,
            "sequence_compatible_grounding" => true,
            "two_terminal_closure" => true,
            "phase_symmetric_decisions" => true,
            "positive_sequence_observations" => true,
        )
        check(src, dst; src_id="l3", dst_id="l1", kwargs...) =
            check_positive_sequence_collapse(src, dst; source_line_id=src_id,
                target_line_id=dst_id, declarations=declarations, kwargs...)

        base = check(source, target)
        @test base.status == :passed
        @test !_fccs_has(base.findings, code)

        # A single shunt entry yields a 1×1 shunt block on a 3×3 line.
        partial_shunt = deepcopy(source)
        partial_shunt["line"]["l3"]["G_from_1_1"] = 1e-6

        refusals = (
            # Fewer than three phase terminals.
            check(source, target; phase_terminals=["a", "b"]),
            # Three labels that are not distinct.
            check(source, target; phase_terminals=["a", "b", "b"]),
            # Source factor is not three-conductor.
            check(target, target; src_id="l1"),
            # Shunt block is not in the three declared phase coordinates.
            check(partial_shunt, target),
            # Target factor is not scalar.
            check(source, source; dst_id="l3"),
            # Declared phase order differs from the source terminal maps.
            check(source, target; phase_terminals=["b", "c", "a"]),
        )
        for result in refusals
            @test result.status == :inapplicable
            finding = _fccs_only(result.findings, code)
            @test finding.severity == INFO
            @test haskey(finding.detail, "reason")
            @test result.evidence["applicability"] == "inapplicable"
        end
    end

    @testset "State-dependent equivalent refusals and base alignment" begin
        source = _fccs_json("state-dependent-equivalent", "source.json")
        target = _fccs_json("state-dependent-equivalent", "exact-target.json")
        check(src, dst) = check_state_dependent_equivalent(src, dst;
            source_model_id="source-state-dependent",
            target_model_id="target-updating-equivalent")

        base = check(source, target)
        @test base.status == :passed
        @test isempty(base.findings)

        @testset "I.CONTRACT.STATE_EQUIVALENT_NOT_APPLICABLE" begin
            code = "I.CONTRACT.STATE_EQUIVALENT_NOT_APPLICABLE"
            reversed = deepcopy(source)
            reversed["state_dependent"]["domain"] = [1.2, 0.8]
            result = check(reversed, target)
            @test result.status == :inapplicable
            @test haskey(_fccs_only(result.findings, code).detail, "reason")
            # A singleton domain is not reversed.
            singleton = deepcopy(source)
            singleton["state_dependent"]["domain"] = [1.0, 1.0]
            @test !_fccs_has(check(singleton, target).findings, code)
        end

        @testset "E.CONTRACT.STATE_BASE_ALIGNMENT_MISMATCH" begin
            code = "E.CONTRACT.STATE_BASE_ALIGNMENT_MISMATCH"
            shifted = deepcopy(target)
            shifted["state_dependent"]["base_state"] = 1.1
            result = check(source, shifted)
            @test result.status == :failed
            finding = _fccs_only(result.findings, code)
            @test finding.severity == ERROR
            @test finding.detail["target_base_state"] == 1.1
            @test result.evidence["classification"] == "state_base_mismatch"
            # A non-numeric target base state takes the same branch.
            missing_base = deepcopy(target)
            delete!(missing_base["state_dependent"], "base_state")
            @test _fccs_has(check(source, missing_base).findings, code)
            # Boundary: a difference inside the 1e-12 alignment tolerance passes.
            aligned = deepcopy(target)
            aligned["state_dependent"]["base_state"] = 1.0 + 4e-13
            @test check(source, aligned).status == :passed
        end
    end

    @testset "W.CONTRACT.REFERENCE_SINGULARITY_INDETERMINATE" begin
        code = "W.CONTRACT.REFERENCE_SINGULARITY_INDETERMINATE"
        source = _fccs_json("reference-singularity", "source.json")
        target = _fccs_json("reference-singularity", "exact-target.json")
        check(src, dst; kwargs...) = check_reference_singularity(src, dst;
            source_model_id="referenced-source", target_model_id="referenced-target", kwargs...)

        base = check(source, target)
        @test base.status == :passed
        @test isempty(base.findings)

        no_analysis = deepcopy(target)
        delete!(no_analysis, "reference_analysis")
        no_islands = deepcopy(target)
        no_islands["reference_analysis"]["islands"] = "island-1"
        malformed = deepcopy(target)
        malformed["reference_analysis"]["islands"][1]["rank"] = 5
        refusals = (
            check(source, no_analysis),
            check(source, no_islands),
            check(source, malformed),
            # The mapped target island does not exist.
            check(source, target; island_mapping=Dict("island-1" => "island-2")),
        )
        for result in refusals
            @test result.status == :indeterminate
            finding = _fccs_only(result.findings, code)
            @test finding.severity == WARNING
            @test haskey(finding.detail, "reason")
            @test result.evidence["applicability"] == "indeterminate"
        end
    end

    @testset "W.CONTRACT.PERMUTATION_INDETERMINATE" begin
        code = "W.CONTRACT.PERMUTATION_INDETERMINATE"
        dir = joinpath(_FCCS_NEGATIVE, "terminal-permutation")
        source = parse_bmopf(joinpath(dir, "source.json"))
        target = parse_bmopf(joinpath(dir, "exact-target.json"))
        check(; src_id="l3", dst_id="l3") = check_terminal_permutation_invariance(
            source, target; source_line_id=src_id, target_line_id=dst_id,
            permutation=[2, 3, 1])

        base = check()
        @test base.status == :passed
        @test isempty(base.findings)

        # Unresolved source line, then unresolved target line.
        for result in (check(src_id="absent"), check(dst_id="absent"))
            @test result.status == :indeterminate
            finding = _fccs_only(result.findings, code)
            @test finding.severity == WARNING
            @test haskey(finding.detail, "reason")
            @test result.evidence["applicability"] == "indeterminate"
        end
    end

    @testset "W.CONTRACT.UNIT_BASE_SERIALIZATION_INDETERMINATE" begin
        code = "W.CONTRACT.UNIT_BASE_SERIALIZATION_INDETERMINATE"
        model() = Dict{String,Any}("serialization" => Dict{String,Any}(
            "unit_system" => "SI", "bases" => Dict{String,Any}("voltage_V" => 230.0),
            "semantic_hash" => "sha256:a"))
        check(src, dst) = check_unit_base_serialization_invariance(src, dst;
            source_model_id="source", target_model_id="target")

        base = check(model(), model())
        @test base.status == :passed
        @test isempty(base.findings)

        # Serialization metadata absent on the target.
        absent = check(model(), Dict{String,Any}())
        @test absent.status == :indeterminate
        @test haskey(_fccs_only(absent.findings, code).detail, "reason")
        @test absent.evidence["classification"] == "missing_serialization_metadata"

        # One required field absent on the source.
        incomplete_model = model()
        delete!(incomplete_model["serialization"], "semantic_hash")
        incomplete = check(incomplete_model, model())
        @test incomplete.status == :indeterminate
        @test _fccs_only(incomplete.findings, code).detail["missing_fields"] == ["semantic_hash"]
        @test incomplete.evidence["classification"] == "incomplete_serialization_metadata"
    end

    @testset "E.CONTRACT.FEASIBILITY_DEVICE_LIMIT_VIOLATION" begin
        code = "E.CONTRACT.FEASIBILITY_DEVICE_LIMIT_VIOLATION"
        witness = _fccs_json("solved-network-feasibility", "exact-target.json")

        base = check_solved_network_feasibility(witness)
        @test base.status == :passed
        @test isempty(base.findings)

        violated = deepcopy(witness)
        violated["feasibility_validation"]["device_limit_violations"] = 1
        result = check_solved_network_feasibility(violated)
        @test result.status == :failed
        finding = _fccs_only(result.findings, code)
        @test finding.severity == ERROR
        @test finding.detail["device_limit_violations"] == 1
        @test result.evidence["device_limit_violations"] == 1
    end

    @testset "Solution profiling base case" begin
        findings, _ = _fccs_profile(_fccs_net(), _fccs_result())
        for code in ("I.SOL.LOSS_FRACTION", "I.SOL.NEUTRAL_SHIFT", "W.SOL.NO_CANDIDATE",
                     "W.SOL.VUF_UNDEFINED", "I.SOL.ANGLE_ACTIVE",
                     "I.SOL.CONTROLLER_COMPLIANCE", "I.SOL.IBR_ACTIVE")
            @test !(code in _fccs_codes(findings))
        end
    end

    @testset "I.SOL.LOSS_FRACTION" begin
        code = "I.SOL.LOSS_FRACTION"
        # Total load is 3000 W, so the 20 % threshold is 600 W of losses.
        function profile_with_loss(p_loss)
            result = _fccs_result()
            result["losses"]["p_loss"] = p_loss
            _fccs_profile(_fccs_net(), result)
        end
        findings, summary = profile_with_loss(900.0)
        finding = _fccs_only(findings, code)
        @test finding.severity == INFO
        @test finding.detail["loss_fraction"] ≈ 0.3
        @test summary["loss_fraction"] ≈ 0.3
        # Boundary: the comparison is strict, so exactly 20 % is not reported.
        at_threshold, at_summary = profile_with_loss(600.0)
        @test at_summary["loss_fraction"] == 0.20
        @test !_fccs_has(at_threshold, code)
        @test _fccs_has(first(profile_with_loss(600.5)), code)
    end

    @testset "I.SOL.NEUTRAL_SHIFT" begin
        code = "I.SOL.NEUTRAL_SHIFT"
        result = _fccs_result()
        result["bus"]["b1"]["n"] = Dict{String,Any}("vr" => 2.0, "vi" => 0.0, "vm" => 2.0, "va" => 0.0)
        findings, summary = _fccs_profile(_fccs_net(), result)
        finding = _fccs_only(findings, code)
        @test finding.severity == INFO
        @test finding.detail["bus"] == "b1"
        @test finding.detail["max_neutral_vm"] == 2.0
        @test summary["max_neutral_shift_bus"] == "b1"
        # A neutral voltage on a source bus is excluded from the scan.
        at_source = _fccs_result()
        at_source["bus"]["sourcebus"]["n"] = Dict{String,Any}("vr" => 2.0, "vi" => 0.0, "vm" => 2.0, "va" => 0.0)
        @test !_fccs_has(first(_fccs_profile(_fccs_net(), at_source)), code)
    end

    @testset "W.SOL.NO_CANDIDATE" begin
        code = "W.SOL.NO_CANDIDATE"
        result = _fccs_result()
        result["termination_status"] = "ITERATION_LIMIT"
        findings, summary = _fccs_profile(_fccs_net(), result)
        finding = _fccs_only(findings, code)
        @test finding.severity == WARNING
        @test finding.detail["termination_status"] == "ITERATION_LIMIT"
        @test summary["feasible"] == false
        # A proven-infeasible status takes the ERROR code instead.
        infeasible = _fccs_result()
        infeasible["termination_status"] = "INFEASIBLE"
        infeasible_findings, _ = _fccs_profile(_fccs_net(), infeasible)
        @test !_fccs_has(infeasible_findings, code)
        @test _fccs_has(infeasible_findings, "E.SOL.INFEASIBLE")
        # A limit status that still carries a primal candidate is profiled.
        candidate = _fccs_result()
        candidate["termination_status"] = "ITERATION_LIMIT"
        candidate["primal_status"] = "FEASIBLE_POINT"
        @test !_fccs_has(first(_fccs_profile(_fccs_net(), candidate)), code)
    end

    @testset "W.SOL.VUF_UNDEFINED" begin
        code = "W.SOL.VUF_UNDEFINED"
        net = _fccs_net()
        net["bus"]["b1"]["vuf_max"] = 0.02
        # Balanced voltages have a well-defined unbalance ratio.
        balanced, balanced_summary = _fccs_profile(net, _fccs_result())
        @test !_fccs_has(balanced, code)
        @test balanced_summary["verification_status"] != "indeterminate"
        # Three identical phasors have a vanishing positive-sequence voltage.
        result = _fccs_result()
        for t in ("a", "b", "c")
            result["bus"]["b1"][t] = _fccs_phasor(230.0, 0.0)
        end
        findings, summary = _fccs_profile(net, result)
        finding = _fccs_only(findings, code)
        @test finding.severity == WARNING
        @test finding.component_id == "b1"
        @test finding.detail["voltage_floor_V"] == 1e-6
        @test summary["verification_status"] == "indeterminate"
        # Without vuf_max the same result is not assessed for unbalance.
        @test !_fccs_has(first(_fccs_profile(_fccs_net(), result)), code)
    end

    @testset "LVUR / PVUR ratios (E.SOL.VOLT_VIOLATION, W.SOL.LIMIT_UNASSESSED)" begin
        # Expected ratios from closed forms, not from the verifier.
        flav(findings, code, f) = [x for x in findings
                                   if x.code == code && get(x.detail, "flavour", "") == f]
        # Phase magnitudes 230, 230, 207 V: mean 667/3, largest deviation
        # 230·2 − 2·207 over 3 = 46/3, so PVUR = 46/667.
        net = _fccs_net()
        net["bus"]["b1"]["pvur_max"] = 0.05
        result = _fccs_result()
        result["bus"]["b1"]["c"] = _fccs_phasor(207.0, 2π / 3)
        findings, _ = _fccs_profile(net, result)
        v = only(flav(findings, "E.SOL.VOLT_VIOLATION", "pvur"))
        @test v.detail["value"] ≈ 46 / 667 rtol=RTOL_IDENTITY
        @test v.detail["bound_max"] == 0.05

        # Equal phase magnitudes 230 V at 0°, −110°, 120°: PVUR is zero, and
        # the line magnitudes are 2·230·sin(Δ/2) for Δ = 110°, 130°, 120°.
        net = _fccs_net()
        net["bus"]["b1"]["pvur_max"] = 0.01
        net["bus"]["b1"]["lvur_max"] = 0.01
        result = _fccs_result()
        result["bus"]["b1"]["b"] = _fccs_phasor(230.0, deg2rad(-110.0))
        findings, _ = _fccs_profile(net, result)
        @test isempty(flav(findings, "E.SOL.VOLT_VIOLATION", "pvur"))
        @test isempty(flav(findings, "I.SOL.VOLT_ACTIVE", "pvur"))
        ms = [460.0 * sind(d / 2) for d in (110.0, 130.0, 120.0)]
        m̄ = sum(ms) / 3
        v = only(flav(findings, "E.SOL.VOLT_VIOLATION", "lvur"))
        @test v.detail["value"] ≈ maximum(abs.(ms .- m̄)) / m̄ rtol=RTOL_IDENTITY

        # Three zero phasors: the ratio is undefined and the limit unassessed.
        # (Without magnitude bounds, which zero voltages would violate.)
        delete!(net["bus"]["b1"], "v_min"); delete!(net["bus"]["b1"], "v_max")
        result = _fccs_result()
        for t in ("a", "b", "c")
            result["bus"]["b1"][t] = _fccs_phasor(0.0, 0.0)
        end
        findings, summary = _fccs_profile(net, result)
        un = [x for x in findings if x.code == "W.SOL.LIMIT_UNASSESSED"]
        @test sort([x.detail["dimension"] for x in un]) == ["lvur", "pvur"]
        @test all(x -> x.detail["reason"] == "vanishing_mean_magnitude", un)
        @test summary["verification_status"] == "indeterminate"
    end

    @testset "I.SOL.ANGLE_ACTIVE" begin
        code = "I.SOL.ANGLE_ACTIVE"
        of_type(findings, type) = filter(f -> f.code == code && f.component_type == type, findings)

        @testset "bus phase-pair bounds" begin
            net = _fccs_net()
            net["bus"]["b1"]["va_nom"] = [0.0, -2π / 3, 2π / 3]
            net["bus"]["b1"]["va_diff_min"] = -0.1
            net["bus"]["b1"]["va_diff_max"] = 0.1
            function profile_with_rotation(rotation)
                result = _fccs_result()
                result["bus"]["b1"]["b"] = _fccs_phasor(230.0, -2π / 3 + rotation)
                first(_fccs_profile(net, result))
            end
            @test isempty(of_type(profile_with_rotation(0.0), :bus))
            active = of_type(profile_with_rotation(0.0995), :bus)
            @test !isempty(active)
            @test all(f -> f.severity == INFO && f.detail["flavour"] == "va_diff", active)
            @test "a-b" in Set(f.detail["pair"] for f in active)
            # Boundary: the near-active band is 1 % of the bound (0.001 rad).
            @test isempty(of_type(profile_with_rotation(0.098), :bus))
            # Beyond the bound the violation code replaces the near-active code.
            violated = profile_with_rotation(0.2)
            @test _fccs_has(violated, "E.SOL.ANGLE_VIOLATION")
        end

        @testset "line angle bounds" begin
            net = _fccs_net()
            net["line"]["l1"]["va_diff_min"] = -0.1
            net["line"]["l1"]["va_diff_max"] = 0.1
            function profile_with_shift(shift)
                result = _fccs_result()
                result["bus"]["b1"] = _fccs_bus_result(; shift=-shift)
                first(_fccs_profile(net, result))
            end
            @test isempty(of_type(profile_with_shift(0.0), :line))
            active = of_type(profile_with_shift(0.0995), :line)
            # One finding per phase conductor; the neutral is not bounded.
            @test length(active) == 3
            @test all(f -> f.severity == INFO && f.component_id == "l1", active)
            @test all(f -> f.detail["va_diff"] ≈ 0.0995, active)
            @test isempty(of_type(profile_with_shift(0.098), :line))
        end
    end

    @testset "I.SOL.CONTROLLER_COMPLIANCE" begin
        code = "I.SOL.CONTROLLER_COMPLIANCE"
        result = _fccs_ibr_result(2000.0)
        # Without a Volt-watt profile no controller compliance is assessed.
        plain, plain_summary = _fccs_profile(_fccs_ibr_net(volt_watt=false), result)
        @test !_fccs_has(plain, code)
        @test isempty(plain_summary["controller_compliance"])

        findings, summary = _fccs_profile(_fccs_ibr_net(volt_watt=true), result)
        finding = _fccs_only(findings, code)
        @test finding.severity == INFO
        @test finding.component_id == "pv"
        @test finding.detail["exact_profile_compliance"] == "passed"
        @test finding.detail["modeled_cap_feasibility"] == "indeterminate"
        @test length(summary["controller_compliance"]) == 1
    end

    @testset "I.SOL.IBR_ACTIVE" begin
        code = "I.SOL.IBR_ACTIVE"
        net = _fccs_ibr_net(volt_watt=false)
        profile_at(pg) = first(_fccs_profile(net, _fccs_ibr_result(pg)))
        @test !_fccs_has(profile_at(2000.0), code)
        # p_max is 5250 W, so the near-active band starts at 5197.5 W.
        finding = _fccs_only(profile_at(5240.0), code)
        @test finding.severity == INFO
        @test finding.detail["terminal"] == "a"
        @test finding.detail["hi"] == 5250.0
        # Boundary on both sides of the 1 % band.
        @test _fccs_has(profile_at(5198.0), code)
        @test !_fccs_has(profile_at(5197.0), code)
        # The lower bound p_min = 0 is active at zero output.
        @test _fccs_has(profile_at(0.0), code)
        # Beyond the bound the violation code replaces the near-active code.
        over = profile_at(5400.0)
        @test !_fccs_has(over, code)
        @test _fccs_has(over, "E.SOL.IBR_VIOLATION")
    end
end

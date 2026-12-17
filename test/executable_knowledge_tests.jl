using JSON3
using JSONSchema
using SHA
using TOML

@testset "Executable knowledge export" begin
    root = normpath(joinpath(@__DIR__, ".."))
    corpus_path = joinpath(root, "generated", "executable_knowledge.jsonl")
    manifest_path = joinpath(root, "generated", "executable-knowledge-manifest.json")
    schema_path = joinpath(root, "schemas", "executable-knowledge.schema.json")
    finding_registry_path = joinpath(root, "generated", "finding-registry.json")
    finding_registry_schema_path = joinpath(root, "schemas", "finding-registry.schema.json")

    @test isfile(corpus_path)
    @test isfile(manifest_path)
    @test isfile(schema_path)
    @test isfile(finding_registry_path)
    @test isfile(finding_registry_schema_path)

    finding_registry_schema = JSONSchema.Schema(
        JSON3.read(read(finding_registry_schema_path, String)))
    finding_registry = JSON3.read(read(finding_registry_path, String))
    @test JSONSchema.validate(finding_registry_schema, finding_registry) === nothing
    documented_codes = Set(m.captures[1] for m in eachmatch(
        r"(?m)^\| `([EWI]\.[A-Z0-9_.]+)` \|", read(joinpath(root, "docs", "src", "findings.md"), String)))
    exported_codes = [String(item.code) for item in finding_registry.findings]
    # The registry carries no count or source hash: either would change in
    # every pull request that adds a Finding. See "Parallel pull requests and
    # generated files" in docs/src/dev/contributing.md.
    @test !haskey(finding_registry, :finding_count)
    @test !haskey(finding_registry.source, :sha256)
    @test length(unique(exported_codes)) == length(exported_codes)
    @test Set(exported_codes) == documented_codes

    schema = JSONSchema.Schema(JSON3.read(read(schema_path, String)))
    lines = filter(!isempty, split(read(corpus_path, String), '\n'))
    records = JSON3.read.(lines)
    for record in records
        @test JSONSchema.validate(schema, record) === nothing
    end

    manifest = JSON3.read(read(manifest_path, String))
    # Expected record counts come from the hand-written sources, not from the
    # generator: one contract and one API record per contract, one record per
    # registered Finding and property suite, one per fixture and recipe folder.
    registry_toml = TOML.parsefile(joinpath(root, "knowledge", "executable.toml"))
    count_type(t) = count(record -> record.record_type == t, records)
    @test count_type("executable_contract") == length(registry_toml["contract"])
    @test count_type("api_operation") == length(registry_toml["contract"])
    @test count_type("finding") == length(registry_toml["finding"])
    @test count_type("property_suite") == length(registry_toml["property_suite"])
    @test count_type("fixture") ==
          length(filter(isdir, readdir(joinpath(root, "test", "fixtures", "negative"); join=true)))
    @test count_type("recipe") ==
          length(filter(isdir, readdir(joinpath(root, "recipes"); join=true)))
    # No aggregate digests or counts in the manifest; see
    # "Parallel pull requests and generated files" in
    # docs/src/dev/contributing.md.
    for volatile in (:corpus_sha256, :record_count, :record_counts, :source_files)
        @test !haskey(manifest, volatile)
    end
    @test all(path -> isfile(joinpath(root, String(path))), manifest.source_paths)
    @test manifest.knowledge_ids == [
        "PSK-000001", "PSK-000002", "PSK-000003", "PSK-000004",
        "PSK-000005", "PSK-000006", "PSK-000007", "PSK-000008", "PSK-000009",
        "PSK-000010", "PSK-000011", "PSK-000012", "PSK-000013", "PSK-000014",
        "PSK-000020", "PSK-000021"]
    @test manifest.contract_ids == [
        "claimed_solution_validity",
        "decision_preservation_manifest_completeness",
        "kron_boundary_recovery_preservation",
        "load_voltage_base_consistency",
        "neutral_ground_reference_preservation",
        "parallel_member_limit_preservation",
        "positive_sequence_collapse_applicability",
        "reference_singularity_validation",
        "solved_network_feasibility_validation",
        "solved_point_operability",
        "state_dependent_equivalent_provenance",
        "terminal_permutation_invariance",
        "transformer_tap_domain_preservation",
        "transformer_winding_convention_preservation",
        "unit_base_serialization_invariance",
    ]
    # source.sha256 is a per-record content digest (its exact bytes are
    # checked by the Python --check job); distinct records have distinct digests.
    @test allunique(String(record.source.sha256) for record in records)

    by_id = Dict(String(record.record_id) => record for record in records)
    contract = by_id["contract:parallel_member_limit_preservation"]
    fixture = by_id["fixture:parallel-rating-outer-relaxation-001"]
    api = by_id["api:check_parallel_member_limit_preservation"]
    @test contract.entrypoint == api.entrypoint == "check_parallel_member_limit_preservation"
    @test fixture.fixture_id in contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)), contract.finding_codes)

    property_suite = by_id["property_suite:terminal_permutation_seeded_properties"]
    @test property_suite.contract_id == "terminal_permutation_invariance"
    @test property_suite.knowledge_ids == ["PSK-000012"]
    @test property_suite.seed_algorithm == "splitmix64-v1"
    @test property_suite.seed == "0x6d5a56da4b9c2f17"
    @test property_suite.case_count == 64
    @test property_suite.failure_classification == "expected_contract_rejection"
    @test property_suite.expected_finding_codes ==
          ["E.CONTRACT.PERMUTATION_RELATION_MISMATCH"]
    @test all(file -> isfile(joinpath(root, String(file.path))), property_suite.files)

    property_spec = JSON3.read(read(
        joinpath(root, "test", "property", "terminal-permutation-seed.json"), String))
    @test property_suite.property_suite_id == property_spec.property_suite_id
    @test property_suite.contract_id == property_spec.contract_id
    @test property_suite.knowledge_ids == property_spec.knowledge_ids
    @test property_suite.seed_algorithm == property_spec.generator.algorithm
    @test property_suite.seed == property_spec.generator.seed
    @test property_suite.case_count == property_spec.generator.case_count
    @test property_suite.properties_checked == property_spec.properties
    @test property_suite.minimization_strategy == property_spec.minimization.strategy
    @test property_suite.failure_classification == property_spec.failure_classification
    @test property_suite.expected_finding_codes ==
          [property_spec.minimization.preserved_finding_code]
    @test property_suite.does_not_establish == property_spec.does_not_establish

    unit_property_suite = by_id["property_suite:unit_base_serialization_seeded_properties"]
    @test unit_property_suite.contract_id == "unit_base_serialization_invariance"
    @test unit_property_suite.knowledge_ids == ["PSK-000014"]
    @test unit_property_suite.seed_algorithm == "splitmix64-v1"
    @test unit_property_suite.seed == "0x4f1bbcdc6762c7a9"
    @test unit_property_suite.case_count == 64
    @test unit_property_suite.failure_classification == "expected_contract_rejection"
    @test Set(String.(unit_property_suite.expected_finding_codes)) == Set([
        "E.CONTRACT.UNIT_SYSTEM_MISMATCH",
        "E.CONTRACT.BASE_MAP_MISMATCH",
        "E.CONTRACT.SERIALIZED_PAYLOAD_MISMATCH",
    ])
    @test all(file -> isfile(joinpath(root, String(file.path))), unit_property_suite.files)

    unit_property_spec = JSON3.read(read(
        joinpath(root, "test", "property", "unit-base-serialization-seed.json"), String))
    @test unit_property_suite.property_suite_id == unit_property_spec.property_suite_id
    @test unit_property_suite.contract_id == unit_property_spec.contract_id
    @test unit_property_suite.knowledge_ids == unit_property_spec.knowledge_ids
    @test unit_property_suite.seed_algorithm == unit_property_spec.generator.algorithm
    @test unit_property_suite.seed == unit_property_spec.generator.seed
    @test unit_property_suite.case_count == unit_property_spec.generator.case_count
    @test unit_property_suite.properties_checked == unit_property_spec.properties
    @test unit_property_suite.minimization_strategy == unit_property_spec.minimization.strategy
    @test unit_property_suite.failure_classification == unit_property_spec.failure_classification
    @test unit_property_suite.expected_finding_codes ==
          unit_property_spec.minimization.preserved_finding_codes
    @test unit_property_suite.does_not_establish == unit_property_spec.does_not_establish

    recipe = by_id["recipe:parallel_member_limits"]
    @test recipe.contract_id == contract.contract_id
    @test recipe.knowledge_ids == ["PSK-000001"]
    @test recipe.fixture_ids == ["parallel-rating-outer-relaxation-001"]
    @test recipe.expected_status == "failed"
    @test recipe.expected_finding_codes == ["W.CONTRACT.PARALLEL_MEMBER_LIMIT_LOSS"]
    @test all(file -> isfile(joinpath(root, String(file.path))), recipe.files)

    neutral_recipe = by_id["recipe:neutral_ground_reference"]
    @test neutral_recipe.contract_id == "neutral_ground_reference_preservation"
    @test neutral_recipe.knowledge_ids == ["PSK-000002"]
    @test neutral_recipe.fixture_ids == ["neutral-ground-reference-conflation-001"]
    @test neutral_recipe.expected_status == "failed"
    @test Set(String.(neutral_recipe.expected_finding_codes)) == Set([
        "E.CONTRACT.NEUTRAL_CONTINUITY_MISMATCH",
        "E.CONTRACT.GROUND_REFERENCE_RELATION_MISMATCH",
    ])
    @test all(file -> isfile(joinpath(root, String(file.path))), neutral_recipe.files)

    analysis_recipe = by_id["recipe:analyze_case"]
    @test analysis_recipe.operation == "analyze_case"
    @test analysis_recipe.knowledge_ids == []
    @test analysis_recipe.fixture_ids == []
    @test !haskey(analysis_recipe, :contract_id)
    @test analysis_recipe.expected_status == "completed"
    @test Set(String.(analysis_recipe.expected_finding_codes)) == Set([
        "W.CONN.DANGLING",
        "I.PRE.NO_VOLT_BOUNDS",
        "W.CONV.TERMINAL_ROLES_INFERRED",
    ])
    @test all(file -> isfile(joinpath(root, String(file.path))), analysis_recipe.files)

    verification_recipe = by_id["recipe:verify_solution"]
    @test verification_recipe.operation == "verify_solution"
    @test verification_recipe.knowledge_ids == []
    @test verification_recipe.fixture_ids == []
    @test !haskey(verification_recipe, :contract_id)
    @test verification_recipe.expected_status == "completed"
    @test verification_recipe.expected_finding_codes == ["E.SOL.VOLT_VIOLATION"]
    @test all(file -> isfile(joinpath(root, String(file.path))), verification_recipe.files)

    operability_recipe = by_id["recipe:verify_operability"]
    @test operability_recipe.operation == "verify_solution"
    @test operability_recipe.knowledge_ids == []
    @test operability_recipe.fixture_ids == []
    @test !haskey(operability_recipe, :contract_id)
    @test operability_recipe.expected_status == "completed"
    @test operability_recipe.expected_finding_codes == ["W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION"]
    @test all(file -> isfile(joinpath(root, String(file.path))), operability_recipe.files)

    explanation_recipe = by_id["recipe:explain_finding"]
    @test explanation_recipe.operation == "explain_finding"
    @test explanation_recipe.knowledge_ids == []
    @test explanation_recipe.fixture_ids == []
    @test !haskey(explanation_recipe, :contract_id)
    @test explanation_recipe.expected_status == "completed"
    @test explanation_recipe.expected_finding_codes == ["E.SOL.VOLT_VIOLATION"]
    @test all(file -> isfile(joinpath(root, String(file.path))), explanation_recipe.files)

    parse_recipe = by_id["recipe:parse_case"]
    @test parse_recipe.operation == "parse_case"
    @test parse_recipe.knowledge_ids == []
    @test parse_recipe.fixture_ids == []
    @test !haskey(parse_recipe, :contract_id)
    @test parse_recipe.expected_status == "completed"
    @test parse_recipe.expected_finding_codes == ["E.SCHEMA.REQUIRED"]
    @test all(file -> isfile(joinpath(root, String(file.path))), parse_recipe.files)

    neutral_contract = by_id["contract:neutral_ground_reference_preservation"]
    neutral_fixture = by_id["fixture:neutral-ground-reference-conflation-001"]
    neutral_api = by_id["api:check_neutral_ground_reference_preservation"]
    @test neutral_contract.entrypoint == neutral_api.entrypoint ==
          "check_neutral_ground_reference_preservation"
    @test neutral_fixture.fixture_id in neutral_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              neutral_contract.finding_codes)

    solution_contract = by_id["contract:claimed_solution_validity"]
    solution_fixture = by_id["fixture:claimed-feasible-invalid-solution-001"]
    solution_api = by_id["api:check_claimed_solution_validity"]
    @test solution_contract.entrypoint == solution_api.entrypoint ==
          "check_claimed_solution_validity"
    @test solution_fixture.fixture_id in solution_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              solution_contract.finding_codes)

    load_base_contract = by_id["contract:load_voltage_base_consistency"]
    load_base_fixture = by_id["fixture:load-voltage-base-mismatch-001"]
    load_base_api = by_id["api:check_load_voltage_base_consistency"]
    @test load_base_contract.entrypoint == load_base_api.entrypoint ==
          "check_load_voltage_base_consistency"
    @test load_base_fixture.fixture_id in load_base_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              load_base_contract.finding_codes)

    tap_contract = by_id["contract:transformer_tap_domain_preservation"]
    tap_fixture = by_id["fixture:transformer-tap-domain-loss-001"]
    tap_api = by_id["api:check_transformer_tap_domain_preservation"]
    @test tap_contract.entrypoint == tap_api.entrypoint ==
          "check_transformer_tap_domain_preservation"
    @test tap_fixture.fixture_id in tap_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              tap_contract.finding_codes)

    winding_contract = by_id["contract:transformer_winding_convention_preservation"]
    winding_fixture = by_id["fixture:transformer-winding-role-swap-001"]
    winding_api = by_id["api:check_transformer_winding_convention_preservation"]
    @test winding_contract.entrypoint == winding_api.entrypoint ==
          "check_transformer_winding_convention_preservation"
    @test winding_fixture.fixture_id in winding_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              winding_contract.finding_codes)

    decision_contract = by_id["contract:decision_preservation_manifest_completeness"]
    decision_fixture = by_id["fixture:decision-manifest-terminal-only-001"]
    decision_api = by_id["api:check_decision_preservation_manifest"]
    @test decision_contract.entrypoint == decision_api.entrypoint ==
          "check_decision_preservation_manifest"
    @test decision_fixture.fixture_id in decision_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              decision_contract.finding_codes)

    kron_contract = by_id["contract:kron_boundary_recovery_preservation"]
    kron_fixture = by_id["fixture:kron-boundary-grounding-001"]
    kron_api = by_id["api:check_kron_boundary_recovery"]
    @test kron_contract.entrypoint == kron_api.entrypoint ==
          "check_kron_boundary_recovery"
    @test kron_fixture.fixture_id in kron_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              kron_contract.finding_codes)

    sequence_contract = by_id["contract:positive_sequence_collapse_applicability"]
    sequence_fixture = by_id["fixture:positive-sequence-collapse-001"]
    sequence_api = by_id["api:check_positive_sequence_collapse"]
    @test sequence_contract.entrypoint == sequence_api.entrypoint ==
          "check_positive_sequence_collapse"
    @test sequence_fixture.fixture_id in sequence_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              sequence_contract.finding_codes)

    state_contract = by_id["contract:state_dependent_equivalent_provenance"]
    state_fixture = by_id["fixture:state-dependent-equivalent-001"]
    state_api = by_id["api:check_state_dependent_equivalent"]
    @test state_contract.entrypoint == state_api.entrypoint ==
          "check_state_dependent_equivalent"
    @test state_fixture.fixture_id in state_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              state_contract.finding_codes)

    reference_contract = by_id["contract:reference_singularity_validation"]
    reference_fixture = by_id["fixture:reference-singularity-001"]
    reference_api = by_id["api:check_reference_singularity"]
    @test reference_contract.entrypoint == reference_api.entrypoint ==
          "check_reference_singularity"
    @test reference_fixture.fixture_id in reference_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              reference_contract.finding_codes)

    permutation_contract = by_id["contract:terminal_permutation_invariance"]
    permutation_fixture = by_id["fixture:terminal-permutation-001"]
    permutation_api = by_id["api:check_terminal_permutation_invariance"]
    @test permutation_contract.entrypoint == permutation_api.entrypoint ==
          "check_terminal_permutation_invariance"
    @test permutation_fixture.fixture_id in permutation_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              permutation_contract.finding_codes)

    feasibility_contract = by_id["contract:solved_network_feasibility_validation"]
    feasibility_fixture = by_id["fixture:solved-network-feasibility-001"]
    feasibility_api = by_id["api:check_solved_network_feasibility"]
    @test feasibility_contract.entrypoint == feasibility_api.entrypoint ==
          "check_solved_network_feasibility"
    @test feasibility_fixture.fixture_id in feasibility_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              feasibility_contract.finding_codes)

    operability_contract = by_id["contract:solved_point_operability"]
    operability_fixture = by_id["fixture:operability-low-voltage-root-001"]
    operability_api = by_id["api:check_operability"]
    @test operability_contract.entrypoint == operability_api.entrypoint == "check_operability"
    @test operability_contract.knowledge_ids == ["PSK-000020", "PSK-000021"]
    @test operability_fixture.fixture_id in operability_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)),
              operability_contract.finding_codes)

    unit_contract = by_id["contract:unit_base_serialization_invariance"]
    unit_fixture = by_id["fixture:unit-base-serialization-001"]
    unit_api = by_id["api:check_unit_base_serialization_invariance"]
    @test unit_contract.entrypoint == unit_api.entrypoint ==
          "check_unit_base_serialization_invariance"
    @test unit_fixture.fixture_id in unit_contract.fixture_ids
    @test all(code -> haskey(by_id, "finding:" * String(code)), unit_contract.finding_codes)

    for record in records
        for path in record.source.paths
            @test isfile(joinpath(root, String(path)))
        end
        if hasproperty(record, :files)
            for file in record.files
                path = joinpath(root, String(file.path))
                @test isfile(path)
                # Only frozen fixture files carry a content hash.
                @test hasproperty(file, :sha256) == (record.record_type == "fixture")
                hasproperty(file, :sha256) &&
                    @test bytes2hex(sha256(read(path))) == file.sha256
            end
        end
    end

    # Byte-for-byte regeneration is checked in the dedicated Python CI job.
    # Package tests validate the shipped schema, fixture hashes, and records above.
end

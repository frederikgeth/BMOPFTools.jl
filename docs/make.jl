using Documenter
using BMOPFTools

const REPOSITORY_ROOT = normpath(joinpath(@__DIR__, ".."))

# Plots.jl (used by howto_results.md) draws through GR, which needs a headless
# workstation type on CI.
ENV["GKSwstype"] = "100"

# The evidence records and the component pages are generated from
# knowledge/validation_matrix.toml (not committed): each record and component
# needs a heading with its own anchor, which an `@eval` block cannot produce.
include(joinpath(@__DIR__, "evidence_records.jl"))
write_evidence_records(REPOSITORY_ROOT, joinpath(@__DIR__, "src", "verification", "evidence_records.md"))
write_evidence_components(REPOSITORY_ROOT, joinpath(@__DIR__, "src", "verification"))

makedocs(
    sitename = "BMOPFTools.jl",
    modules  = [BMOPFTools],
    repo     = Documenter.Remotes.GitHub("frederikgeth", "BMOPFTools.jl"),
    format   = Documenter.HTML(
        prettyurls = get(ENV, "CI", nothing) == "true",  # pretty URLs on CI, plain files locally
        edit_link  = "main",                             # "Edit on GitHub" links point at main
        # assets/logo.svg and assets/logo-dark.svg are picked up automatically as the
        # sidebar logo; see scripts/logo/README.md for every logo variant.
        # figures.css gives content figures a white backing on the dark theme.
        assets     = ["assets/favicon.ico", "assets/figures.css"],
        # Exhaustive reference pages whose size is the point: findings.md is the
        # full finding catalog, api.md the full docstring index,
        # augmentation_reference.md every fix/augment pass with the docstrings
        # of its functions, and config_reference.md every configuration key
        # (generated). Splitting them would scatter the reference people search.
        size_threshold_ignore = ["findings.md", "api.md", "augmentation_reference.md",
                                 "config_reference.md"],
    ),
    pages = [
        "Home" => "index.md",
        "Getting started" => [
            "Installation & first steps" => "installation.md",
            "First case: inspect, solve & verify" => "first_case.md",
            "Choose your starting point" => "choose_tutorial.md",
        ],
        "Network models & data" => [
            # Ordered concept -> component guide -> reference -> conversion.
            "Concepts" => [
                "Buses & terminals primer" => "terminals_primer.md",
                "Anatomy of a case" => "case_anatomy.md",
                "Ground, neutral & earth return" => "tutorial_grounding.md",
                "Units, bases & economics" => "tutorial_units.md",
                "Object identity: why named assets" => "semantic_modeling.md",
            ],
            "Component guides" => [
                "Line geometry & impedances" => "tutorial_line_geometry.md",
                "Impedance models & OPF decisions" => "tutorial_impedance_models.md",
                "Choosing & identifying a load model" => "tutorial_load_models.md",
                "Transformer models" => "transformer_models.md",
            ],
            "Data model reference" => [
                "Data model conventions" => "conventions.md",
                "Device parameter indexing" => "device_indexing.md",
                "Branch and winding maps" => "connection_maps.md",
                "Transformer phase relations" => "transformer_phase.md",
                "Transformer modeling choices" => "transformer_modeling_reference.md",
            ],
            # BMOPFTools behavior per data-model element. The external Task Force
            # specification owns the foundational model for the elements it covers;
            # these pages record extensions and implementation, and are the only
            # reference for IBRs, control profiles, regulators, DC and time series.
            "Data model specification" => [
                "Overview" => "spec/index.md",
                "Background & scope" => "spec/scope.md",
                "Notation" => "spec/notation.md",
                "Data input formatting" => "spec/data-format.md",
                "Worked example" => "spec/example.md",
                "Document metadata" => "spec/metadata.md",
                "Buses" => "spec/bus.md",
                "Grounding" => "spec/grounding.md",
                "Voltage sources" => "spec/source.md",
                "Lines" => "spec/line.md",
                "Impedance derivation" => "spec/impedance.md",
                # Staged draft for the Task Force specification: linecode
                # matrices derived from conductor data and coordinates.
                "Line geometry (staged draft)" => [
                    "Wire data" => "spec/geometry/wire_data.md",
                    "Series impedance" => "spec/geometry/series_impedance.md",
                    "Capacitance" => "spec/geometry/capacitance.md",
                    "Staging notes & open points" => "spec/geometry/staging.md",
                ],
                "Switches" => "spec/switch.md",
                "Shunts" => "spec/shunt.md",
                "Capacitors" => "spec/capacitor.md",
                "Loads" => "spec/load.md",
                "Generators" => "spec/generator.md",
                "Inverter-based resources" => "spec/ibr.md",
                "Control profiles" => "spec/control-profile.md",
                # Staged draft for the Task Force specification: inverter-based
                # resources and their control laws in current-voltage form.
                "Inverter-based resources (staged draft)" => [
                    "Inverter-based resources" => "spec/ibr/ac_model.md",
                    "Control profiles" => "spec/ibr/control_profile.md",
                    "Staging notes & open points" => "spec/ibr/staging.md",
                ],
                "Transformers" => "spec/transformer.md",
                # Staged draft for the Task Force specification: every
                # transformer subtype in current-voltage form, one page each.
                "Transformer models (staged draft)" => [
                    "Foundations" => "spec/transformers/index.md",
                    "Single-phase" => "spec/transformers/single_phase.md",
                    "Center-tap" => "spec/transformers/center_tap.md",
                    "Wye–delta" => "spec/transformers/wye_delta.md",
                    "Delta–wye" => "spec/transformers/delta_wye.md",
                    "n-winding" => "spec/transformers/n_winding.md",
                    "Step-voltage regulator" => "spec/transformers/single_phase_autotransformer.md",
                    "Open-delta regulator" => "spec/transformers/open_delta_regulator.md",
                    "Banks & composed connections" => "spec/transformers/compositions.md",
                    "Lossless & degenerate cases" => "spec/transformers/edge_cases.md",
                    "Staging notes & open points" => "spec/transformers/staging.md",
                ],
                "Regulators" => "spec/regulator.md",
                "DC networks" => "spec/dc.md",
                # Staged draft for the Task Force specification: DC networks and
                # the DC side of an AC/DC converter.
                "DC networks (staged draft)" => [
                    "DC networks" => "spec/dc/dc_network.md",
                    "AC/DC converters" => "spec/dc/converter.md",
                    "Staging notes & open points" => "spec/dc/staging.md",
                ],
                "Time series" => "spec/timeseries.md",
                "Objective & feasibility" => "spec/objective.md",
                "Modeling notes & FAQ" => "spec/faq.md",
                "References" => "spec/references.md",
            ],
            "Import & export" => [
                "Conversion guide" => "conversion.md",
            ],
        ],
        "Inspect & prepare cases" => [
            "Overview" => "inspect_prepare.md",
            # Profiling, ordered tutorial -> how-to -> explanation -> reference.
            "Profile a case" => [
                "Tutorials" => [
                    "Profile your first messy case" => "tutorial_profile_messy_case.md",
                    "Porting an OpenDSS feeder" => "tutorial_opendss_port.md",
                    "Spatial cleanup" => "tutorial_spatial_cleanup.md",
                    "System types & regional practice" => "tutorial_system_types.md",
                    "Case study: findings triage at scale" => "tutorial_triage.md",
                ],
                "How-to" => [
                    "Configure thresholds (TOML)" => "howto_thresholds.md",
                    "Accept and track findings" => "howto_accept_findings.md",
                    "Read, copy and edit analysis results" => "howto_analysis_results.md",
                    "Check a case against your region" => "howto_regional_checks.md",
                    "Compare earthing with a design practice" => "howto_earthing_profiles.md",
                    "Visualizing a case with Tellegen" => "visualization.md",
                ],
                "Explanation" => [
                    "Analysis & reports" => "analysis.md",
                    "General and regional checks" => "general_regional_checks.md",
                    "How network diagnostics work" => "methodology.md",
                    "Grounding & neutral findings explained" => "grounding_findings.md",
                    "Spatial diagnostics & cleanup review" => "spatial_diagnostics.md",
                ],
                "Reference" => [
                    "Configuration reference" => "config_reference.md",
                    "Analysis result keys" => "analysis_results.md",
                    "Spatial analysis settings & result keys" => "spatial_reference.md",
                ],
            ],
            # Whole pipeline first, then focused tutorials, then guide and reference.
            "Prepare a case" => [
                "From OpenDSS to a solved OPF benchmark" => "tutorial_end_to_end.md",
                "Reading augmentation provenance" => "tutorial_nameplate.md",
                "Developing OPF case families" => "tutorial_case_development.md",
                "From test report to transformer model" => "tutorial_transformer_tests.md",
                "Placing DERs and reading the binding constraint" => "tutorial_ders.md",
                "Busbar, transformer or grid: where the source sits" => "tutorial_upstream_supply.md",
                "Phase-allocation Monte Carlo" => "tutorial_phase_allocation.md",
                "Case augmentation guide" => "augmentation.md",
                "Fill transformer data from reference units" => "howto_transformer_units.md",
                "Why distribution transformers differ" => "transformer_types_explained.md",
                "Rate lines from standard conductors" => "howto_conductor_types.md",
                "Why conductor data and impedances are kept apart" => "conductor_types_explained.md",
                "Scenario edits" => "scenario_edits.md",
                "Augmentation reference" => "augmentation_reference.md",
                "Reference transformer units" => "transformer_unit_reference.md",
                "Standard overhead conductors" => "conductor_type_reference.md",
                "Grid-code presets" => "grid_code_reference.md",
            ],
            # Decision guide, exact simplification, then Opti-KRON from the
            # six-bus tutorial to the four-wire walkthrough and the theory.
            "Reduce the network" => [
                "Network reduction: which tool?" => "network_reduction.md",
                "Simplifying a network" => "tutorial_simplify.md",
                "Reducing a feeder with a voltage guarantee" => "tutorial_opti_kron.md",
                "Reducing a four-wire feeder" => "tutorial_network_reduction.md",
                "Error-bounded bus reduction (Opti-KRON)" => "opti_kron.md",
            ],
        ],
        "Power flow & OPF studies" => [
            # Guides and reference first, then worked studies.
            "Guide & reference" => [
                "Run, control and extend a solve" => "howto_opf.md",
                "Tabulate, export and plot a result" => "howto_results.md",
                "Solver guide" => "solvers.md",
                "Choosing an objective" => "objectives.md",
                "OPF model" => "opf.md",
                "Transformer equations in the OPF" => "opf_transformers.md",
            ],
            "Prices" => [
                "Marginal prices at electrical ports" => "dlmp_explained.md",
                "Marginal prices reference" => "marginal_prices.md",
            ],
            "Studies" => [
                "Objectives tutorial" => "tutorial_objectives.md",
                "Time series: a day on an LV feeder" => "tutorial_timeseries.md",
                "Multiperiod OPF: a battery over a day" => "tutorial_multiperiod_storage.md",
                "PV volt-var / volt-watt study" => "tutorial_vvwo.md",
                "One curve, six encodings" => "tutorial_droop_encodings.md",
                "Transformer tap optimization" => "tutorial_tap.md",
                "D-STATCOM unbalance study" => "tutorial_statcom.md",
                "SWER case study" => "tutorial_swer.md",
                "MVDC/LVDC converter stations" => "tutorial_mvdc.md",
            ],
        ],
        # Tutorials first, then the how-to, the explanations, and the
        # result-dictionary reference last.
        "Verify & diagnose results" => [
            "Trust but verify: one solved case" => "tutorial_trust_but_verify.md",
            "Diagnosing infeasibility" => "tutorial_infeasibility.md",
            "Is the local optimum global?" => "tutorial_global_bounds.md",
            "Solution projection & power-flow comparison" => "solution_projection.md",
            "Check the operability of a solution" => "howto_operability.md",
            "Operability of a solved point" => "operability_explained.md",
            "Trusting the solver" => "bounds/solver_trust.md",
            "Diagnosing a formulation" => "bounds/diagnostics.md",
            "OPF result dictionary" => "results.md",
            "Operability report reference" => "operability_reference.md",
            "OPF solution exchange file" => "solution_file_reference.md",
        ],
        # How the engine itself is tested: methods, evidence and gaps. The
        # landing page keeps the published URL /validation/ and its anchors.
        "Verification methods & evidence" => [
            "Overview & evidence matrix" => "validation.md",
            "Evidence by component" => [
                page.title => "verification/$(page.file).md" for page in EVIDENCE_COMPONENT_PAGES
            ],
            "Evidence records" => "verification/evidence_records.md",
            "Verification design" => "verification/design.md",
            "Circuit equations & external comparisons" => "verification/circuit_equations.md",
            "Operating limits & dispatch" => "verification/limits_dispatch.md",
            "Coverage, discrepancies & reproduction" => "verification/coverage.md",
            "Fault-detection study" => "verification/fault_study.md",
        ],
        "Advanced formulations & numerics" => [
            "Choose an advanced route" => "advanced.md",
            # Build a different study: tutorial first, then the references.
            "Custom formulations: CVR, envelopes & hooks" => "tutorial_custom_formulations.md",
            "Extending the OPF model" => "differentiable_extensions.md",
            "Repeated solves, parameters & providers" => "repeated_solves.md",
            "Sensitivities with DiffOpt" => "diffopt_sensitivities.md",
            # How the equations are encoded.
            "Nodal admittance builders" => "spec/nodal-admittance.md",
            "Transformer primitive admittance" => "spec/transformer-admittance.md",
            "Exact substitutions & formulation boundaries" => "formulation_substitutions.md",
            "Droop curve encodings" => "relu_softplus_encoding.md",
            "Droop curves on the voltage window" => "droop_window.md",
            # Numerical behavior and bounds.
            "Solver coordinates explained" => "scaling_explained.md",
            "Scaling, initialization & diagnostics" => "numerical_workflows.md",
            "Global lower bounds" => "global_bounds.md",
            "Global lower bounds reference" => "global_bounds_reference.md",
            "Tech note: lower bounds from multipliers" => "global_bound_method.md",
            # Theory of bounds and solution branches. The practical pages
            # (solver_trust, diagnostics) sit under Verify & diagnose results.
            "Bounds & feasibility" => [
                "bounds/index.md",
                "bounds/decision_matrix.md",
                "bounds/known_traps.md",
                "bounds/references.md",
            ],
        ],
        "Automation & integration" => [
            "JSON execution & recipes" => "execution_interface.md",
            "Use with AI coding assistants" => "ai_assistants.md",
        ],
        # Background and motivation, not prerequisites for any workflow.
        "About BMOPFTools" => [
            "Design principles" => "design.md",
            "Positioning & ecosystem" => "positioning.md",
            "Why benchmarks matter" => "benchmarking_gap.md",
        ],
        "Reference & development" => [
            "API reference" => "api.md",
            "Finding-code reference" => "findings.md",
            "Scientific-contract reference" => "scientific_contracts.md",
            "Bibliography" => "references.md",
            "Developer guide" => [
                "Contributing & workflow" => "dev/contributing.md",
                "Style guide" => "dev/style_guide.md",
                "Writing guide" => "dev/writing_guide.md",
                "Mathematics & figures" => "dev/math_figures_guide.md",
                "Versioning & the data model" => "dev/versioning.md",
                "OPF engine: design & runtime contracts" => "dev/opf_engine.md",
                "Engine contract: tables & solution arrays" => "dev/engine_contract.md",
                "Profiling pipeline" => "dev/profiling.md",
            ],
        ],
    ],
    checkdocs = :public,    # every exported or public name must be in the manual (no suppression)
)

# @example writes reports at the build root. Keep raw download links relative to
# the first-case page in both flat local builds and CI's pretty-URL layout.
if get(ENV, "CI", nothing) == "true"
    for report in ("first-case-report.md", "first-case-solution.md")
        cp(joinpath(@__DIR__, "build", report),
            joinpath(@__DIR__, "build", "first_case", report); force=true)
    end
end

# Keep one canonical machine-discovery file at the repository root and publish
# that exact file with the Documenter site.
cp(
    joinpath(REPOSITORY_ROOT, "llms.txt"),
    joinpath(@__DIR__, "build", "llms.txt");
    force=true,
)

# Fail the build on Markdown rendered as visible text or left unresolved.
include(joinpath(@__DIR__, "rendered_markup.jl"))
check_rendered_markup(joinpath(@__DIR__, "build"))

deploydocs(
    repo = "github.com/frederikgeth/BMOPFTools.jl.git",
    devbranch = "main",
    dirname = "docs",   # Pages serves gh-pages:/docs; changing that needs repo admin
    push_preview = false,
)

# `augment_case` with the default recipe must not turn a case that solves into one
# that does not (issue #960). Every fixture under test/data that the package reads
# and `solve_opf` solves as it is must still solve after augmentation. The solver's
# verdict on the unmodified fixture is the evidence, not a stored result.

# Cases that solve only outside the voltage quality the default recipe asks for:
# their bounds are the right multiples of the right nominal voltages, and the case
# breaks them. Voltages are those of the unmodified case. The test fails when an
# entry is no longer needed.
const _VBF_OUTSIDE_LIMITS = Dict(
    "capacitor_star/floating_star.dss" => "a capacitor raises a phase pair to 13.78 kV on a 12.47 kV feeder, above +6 %",
    "capacitor_star/grounded_star.dss" => "a capacitor raises a phase pair to 13.78 kV on a 12.47 kV feeder, above +6 %",
    "opf_review_oracles/pf_open_delta_neutral.dss" => "regulators hold 2572 V on a 2400 V bus, above +6 %",
    "opf_review_oracles/pf_open_delta_neutral_jumper.dss" => "regulators hold 2564 V on a 2400 V bus, above +6 %",
    "pf_comparison/pf_1ph_freeneutral.dss" => "a single-phase load pulls its phase to 200 V of 239.6 V, below -10 %",
    "pf_comparison/pf_1ph_impedanceneutral.dss" => "a single-phase load pulls its phase to 212 V of 239.6 V, below -10 %",
    "pf_comparison/pf_1ph_perfectneutral.dss" => "a single-phase load causes 2.6 % voltage unbalance, above 2 %",
    "pf_comparison/pf_3ph_line.dss" => "an unbalanced load pulls phase c to 203 V of 239.6 V, below -10 %",
    "pf_comparison/pf_zip_3ph.dss" => "an unbalanced load pulls phase c to 211 V of 239.6 V, below -10 %",
    "pmd_bounds/F_vn_max.json" => "the case declares its own 190 V minimum and needs 191 V of 230 V, below -10 %",
    "scenario_edits/pf_3ph_line_men.dss" => "an unbalanced load pulls phase c to 204 V of 239.6 V, below -10 %",
    "scenario_edits/pf_3ph_line_mvasc.dss" => "an unbalanced load pulls phase c to 201 V of 239.6 V, below -10 %",
    "scenario_edits/pf_3ph_line_thevenin.dss" => "an unbalanced load pulls phase c to 198 V of 239.6 V, below -10 %",
    "scenario_edits/pf_3ph_line_upstream.dss" => "an unbalanced load pulls phase c to 202 V of 244.4 V, below -10 %")

# The cases of issue #960, and those with the same cause: they must be among the
# fixtures that solve, so that the gate cannot pass by skipping them.
const _VBF_WITNESSES = (
    "profiler_systems/na_high_leg_open_delta.json", "profiler_systems/jp_three_wire_v_connection.json",
    "pf_comparison/pf_yd_xfmr.dss", "transformer_interoperability/wye_delta.json",
    "ybus/passive_yd_xfmr.dss", "nwinding_bare_bus/wye_wye_delta.dss", "pf_comparison/pf_open_delta_reg.dss")

@testset "augment_case keeps solvable fixtures solvable" begin
    root = joinpath(@__DIR__, "data")
    optimizer = JuMP.optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "max_iter" => 1000)
    # Partial records and tool-specific decks among the fixtures do not read, build
    # or augment; that is what other tests use them for. Augmentation errors on a case
    # that solves are not caught.
    attempt(f) = try f() catch err; err isa InterruptException && rethrow(); nothing end
    solves(net) = solve_opf(net; optimizer)["termination_status"] in SOLVED_STATUSES
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    solved = String[]
    for (dir, _, files) in walkdir(root), file in files
        path = joinpath(dir, file)
        name = replace(relpath(path, root), '\\' => '/')
        json = endswith(file, ".json")
        json || endswith(lowercase(file), ".dss") || continue
        json && !occursin("\"bus\"", read(path, String)) && continue
        net = quiet(() -> attempt(() -> json ? parse_bmopf(path) : from_dss(path)))
        net === nothing && continue
        quiet(() -> attempt(() -> solves(net))) === true || continue
        push!(solved, name)
        augmented = quiet(() -> solves(first(augment_case(net))))
        @test augmented == !haskey(_VBF_OUTSIDE_LIMITS, name) || (name, augmented)
    end
    @test issubset(_VBF_WITNESSES, solved)
    @test issubset(keys(_VBF_OUTSIDE_LIMITS), solved)
end

# Tests for solution_check / profile_solution / render_solution.
#
# All tests build synthetic network + result dicts — no solver required.
# The helpers _net() and _result() return a minimal clean 3-phase 4-wire
# single-line feeder that produces zero findings beyond the INFO summaries.
# Individual testsets mutate copies to provoke specific findings.

# ── Minimal fixture helpers ───────────────────────────────────────────────────

function _base_net()
    Dict{String,Any}(
        "name" => "test_net",
        "bus" => Dict{String,Any}(
            "sourcebus" => Dict{String,Any}(
                "terminal_names" => ["a","b","c","n"],
                "perfectly_grounded_terminals" => ["n"],
            ),
            "b1" => Dict{String,Any}(
                "terminal_names" => ["a","b","c","n"],
                "v_min" => [200.0, 200.0, 200.0],
                "v_max" => [260.0, 260.0, 260.0],
            ),
        ),
        "voltage_source" => Dict{String,Any}(
            "src" => Dict{String,Any}(
                "bus" => "sourcebus",
                "terminal_map" => ["a","b","c","n"],
                "vm" => [230.0, 230.0, 230.0, 0.0],
                "va" => [0.0, -2.094, 2.094, 0.0],
            ),
        ),
        "linecode" => Dict{String,Any}(
            "lc1" => Dict{String,Any}(
                "R_series_1_1" => 0.1,
                "R_series_2_2" => 0.1,
                "R_series_3_3" => 0.1,
                "R_series_4_4" => 0.05,
                "i_max" => [200.0, 200.0, 200.0, 200.0],
            ),
        ),
        "line" => Dict{String,Any}(
            "l1" => Dict{String,Any}(
                "bus_from" => "sourcebus",
                "bus_to"   => "b1",
                "length"   => 100.0,
                "linecode" => "lc1",
                "terminal_map_from" => ["a","b","c","n"],
                "terminal_map_to"   => ["a","b","c","n"],
            ),
        ),
        "load" => Dict{String,Any}(
            "ld1" => Dict{String,Any}(
                "bus"           => "b1",
                "terminal_map"  => ["a","b","c","n"],
                "configuration" => "WYE",
                "p_nom"         => [1000.0, 1000.0, 1000.0],
                "q_nom"         => [100.0,  100.0,  100.0],
            ),
        ),
        "generator" => Dict{String,Any}(
            "g1" => Dict{String,Any}(
                "bus"           => "sourcebus",
                "terminal_map"  => ["a","b","c","n"],
                "configuration" => "WYE",
                "p_min"         => [0.0, 0.0, 0.0],
                "p_max"         => [2000.0, 2000.0, 2000.0],
                "q_min"         => [-500.0, -500.0, -500.0],
                "q_max"         => [500.0,  500.0,  500.0],
            ),
        ),
    )
end

function _base_result(; vm=230.0)
    vr = vm
    Dict{String,Any}(
        "termination_status" => "LOCALLY_SOLVED",
        "objective" => 0.0,
        "solve_time" => 0.1,
        "bus" => Dict{String,Any}(
            "sourcebus" => Dict{String,Any}(
                "a" => Dict("vr"=>vr,  "vi"=>0.0,   "vm"=>vm,  "va"=>0.0),
                "b" => Dict("vr"=>-vr/2, "vi"=>-vr*sqrt(3)/2, "vm"=>vm, "va"=>-2.094),
                "c" => Dict("vr"=>-vr/2, "vi"=> vr*sqrt(3)/2, "vm"=>vm, "va"=> 2.094),
                "n" => Dict("vr"=>0.0, "vi"=>0.0, "vm"=>0.0, "va"=>0.0),
            ),
            "b1" => Dict{String,Any}(
                "a" => Dict("vr"=>vr,  "vi"=>0.0,   "vm"=>vm,  "va"=>0.0),
                "b" => Dict("vr"=>-vr/2, "vi"=>-vr*sqrt(3)/2, "vm"=>vm, "va"=>-2.094),
                "c" => Dict("vr"=>-vr/2, "vi"=> vr*sqrt(3)/2, "vm"=>vm, "va"=> 2.094),
                "n" => Dict("vr"=>0.0, "vi"=>0.0, "vm"=>0.0, "va"=>0.0),
            ),
        ),
        "line" => Dict{String,Any}(
            "l1" => Dict{String,Any}(
                "a" => Dict("cr_fr"=>5.0,"ci_fr"=>0.0,"cr_to"=>-5.0,"ci_to"=>0.0,"cm_fr"=>5.0,"cm_to"=>5.0),
                "b" => Dict("cr_fr"=>5.0,"ci_fr"=>0.0,"cr_to"=>-5.0,"ci_to"=>0.0,"cm_fr"=>5.0,"cm_to"=>5.0),
                "c" => Dict("cr_fr"=>5.0,"ci_fr"=>0.0,"cr_to"=>-5.0,"ci_to"=>0.0,"cm_fr"=>5.0,"cm_to"=>5.0),
                "n" => Dict("cr_fr"=>0.0,"ci_fr"=>0.0,"cr_to"=>0.0, "ci_to"=>0.0,"cm_fr"=>0.0,"cm_to"=>0.0),
            ),
        ),
        "voltage_source" => Dict("src"=>Dict(t=>Dict("ps"=>0.0,"qs"=>0.0) for t in ["a","b","c"])),
        "switch"  => Dict{String,Any}(),
        "load" => Dict{String,Any}(
            "ld1" => Dict{String,Any}(
                "a" => Dict("crd"=>4.35,"cid"=>0.0,"pd"=>1000.0,"qd"=>100.0),
                "b" => Dict("crd"=>4.35,"cid"=>0.0,"pd"=>1000.0,"qd"=>100.0),
                "c" => Dict("crd"=>4.35,"cid"=>0.0,"pd"=>1000.0,"qd"=>100.0),
            ),
        ),
        "generator" => Dict{String,Any}(
            "g1" => Dict{String,Any}(
                # pd=1000 W + R*len*cm² = 0.1*100*5² = 250 W line loss per phase.
                # qg = qd (100 var/phase) so the reactive balance closes (q_loss=0).
                "a" => Dict("crg"=>5.0,"cig"=>0.0,"pg"=>1250.0,"qg"=>100.0),
                "b" => Dict("crg"=>5.0,"cig"=>0.0,"pg"=>1250.0,"qg"=>100.0),
                "c" => Dict("crg"=>5.0,"cig"=>0.0,"pg"=>1250.0,"qg"=>100.0),
            ),
        ),
        "transformer" => Dict{String,Any}(),
        # Exact element losses (terminal-power identity). The checker reads these
        # directly; here the 3×250 W line copper loss with no reactive component.
        "losses" => Dict{String,Any}("p_loss" => 750.0, "q_loss" => 0.0),
    )
end

# ── Helper: extract finding codes ────────────────────────────────────────────

codes(findings) = Set(f.code for f in findings)
function _set_test_vm!(vals, vm)
    angle = atan(vals["vi"], vals["vr"])
    vals["vr"] = vm * cos(angle)
    vals["vi"] = vm * sin(angle)
    vals["vm"] = vm
end

# ── T1: infeasible termination status ────────────────────────────────────────

@testset "SOL — infeasible status" begin
    net    = _base_net()
    result = _base_result()
    result["termination_status"] = "INFEASIBLE"

    findings = Finding[]
    out = solution_check(net, result, findings)

    @test "E.SOL.INFEASIBLE" in codes(findings)
    @test !any(f.code == "E.SOL.VOLT_VIOLATION" for f in findings)
    @test out["feasible"] == false
    @test out["n_volt_violations"] == 0
end

# ── T2: NaN in claimed-feasible result ───────────────────────────────────────

@testset "SOL — NaN in result" begin
    net    = _base_net()
    result = _base_result()
    result["bus"]["b1"]["a"]["vm"] = NaN

    findings = Finding[]
    solution_check(net, result, findings)

    @test "E.SOL.NAN_IN_RESULT" in codes(findings)
end

# ── T3: voltage violation (vm below v_min) ────────────────────────────────────

@testset "SOL — voltage magnitude violation" begin
    net    = _base_net()
    result = _base_result(vm=180.0)   # 180 V < v_min=200

    findings = Finding[]
    out = solution_check(net, result, findings)

    @test "E.SOL.VOLT_VIOLATION" in codes(findings)
    @test out["n_volt_violations"] > 0

    f = first(filter(f -> f.code == "E.SOL.VOLT_VIOLATION", findings))
    @test f.component_type == :bus
    @test f.detail["flavour"] == "vm"
    @test f.detail["vm"] ≈ 180.0
end

# ── T4: voltage near-active (within 1 % of v_max) ────────────────────────────

@testset "SOL — voltage near-active" begin
    net    = _base_net()
    # v_max = 260.0; put vm at 259.5 (within 1% of 260 = within 2.6 V)
    result = _base_result(vm=259.5)

    findings = Finding[]
    out = solution_check(net, result, findings)

    @test !("E.SOL.VOLT_VIOLATION" in codes(findings))
    @test "I.SOL.VOLT_ACTIVE" in codes(findings)
    @test out["n_volt_active"] > 0
end

# ── T5: thermal violation ─────────────────────────────────────────────────────

@testset "SOL — thermal violation" begin
    net    = _base_net()
    result = _base_result()
    # i_max on lc1 is 200 A; set the from-end current to 250 A on phase a.
    # The limit reads the magnitude of the rectangular current.
    result["line"]["l1"]["a"]["cr_fr"] = 250.0
    result["line"]["l1"]["a"]["cm_fr"] = 250.0

    findings = Finding[]
    out = solution_check(net, result, findings)

    @test "E.SOL.THERMAL_VIOLATION" in codes(findings)
    @test out["n_thermal_violations"] > 0

    f = first(filter(f -> f.code == "E.SOL.THERMAL_VIOLATION", findings))
    @test f.component_id == "l1"
    @test f.detail["terminal"] == "a"
    @test f.detail["cm_fr"] ≈ 250.0
    @test f.detail["i_max"]  ≈ 200.0
end

# ── T6: thermal near-active ───────────────────────────────────────────────────

@testset "SOL — thermal near-active" begin
    net    = _base_net()
    result = _base_result()
    # i_max = 200; set the from-end current to 199.5 A (within 1%)
    result["line"]["l1"]["a"]["cr_fr"] = 199.5
    result["line"]["l1"]["a"]["cm_fr"] = 199.5

    findings = Finding[]
    out = solution_check(net, result, findings)

    @test !("E.SOL.THERMAL_VIOLATION" in codes(findings))
    @test "I.SOL.THERMAL_ACTIVE" in codes(findings)
    @test out["n_thermal_active"] > 0
end

# ── T7: generator dispatch violation ─────────────────────────────────────────

@testset "SOL — generator violation" begin
    net    = _base_net()
    result = _base_result()
    # p_max = 2000; set pg to 2500 on phase a
    result["generator"]["g1"]["a"]["pg"] = 2500.0

    findings = Finding[]
    out = solution_check(net, result, findings)

    @test "E.SOL.GEN_VIOLATION" in codes(findings)
    @test out["n_gen_violations"] > 0

    f = first(filter(f -> f.code == "E.SOL.GEN_VIOLATION", findings))
    @test f.component_id == "g1"
    @test f.detail["field"] == "pg"
    @test f.detail["value"] ≈ 2500.0
end

# ── T8: generator near-active ─────────────────────────────────────────────────

@testset "SOL — generator near-active" begin
    net    = _base_net()
    result = _base_result()
    # p_max = 2000; set pg = 1998 (within 1% = within 20 W)
    result["generator"]["g1"]["a"]["pg"] = 1998.0

    findings = Finding[]
    out = solution_check(net, result, findings)

    @test !("E.SOL.GEN_VIOLATION" in codes(findings))
    @test "I.SOL.GEN_ACTIVE" in codes(findings)
    @test out["n_gen_active"] > 0
end

# ── T9: load residual ─────────────────────────────────────────────────────────

@testset "SOL — load residual" begin
    net    = _base_net()
    result = _base_result()
    # p_nom = 1000 W; set pd to 1500 W (residual = 500 W >> 1 W tolerance)
    result["load"]["ld1"]["a"]["pd"] = 1500.0

    findings = Finding[]
    solution_check(net, result, findings)

    @test "E.SOL.LOAD_RESIDUAL" in codes(findings)

    f = first(filter(f -> f.code == "E.SOL.LOAD_RESIDUAL", findings))
    @test f.component_id == "ld1"
    @test f.detail["terminal"] == "a"
    @test f.detail["p_err"] ≈ 500.0
end

# ── T10: clean solution — no errors or warnings ────────────────────────────────

# The hand-written results in this file exercise one check at a time and are
# not circuit solutions, so the recomputed circuit equations are switched off.
const SOL_SYNTHETIC_RESULT = let cfg = load_config()
    cfg["solution"]["equation_residuals"] = false
    cfg
end

@testset "SOL — clean solution" begin
    net    = _base_net()
    result = _base_result()

    findings = Finding[]
    out = solution_check(net, result, findings; config=SOL_SYNTHETIC_RESULT)

    @test isempty(errors(findings))
    @test isempty(warnings(findings))
    @test out["n_volt_violations"]    == 0
    @test out["n_thermal_violations"] == 0
    @test out["n_gen_violations"]     == 0
    @test out["n_load_residuals"]     == 0
    # INFO summaries are always emitted for feasible solutions
    @test "I.SOL.BINDING_SUMMARY" in codes(findings)
end

# ── T11: profile_solution entry point ────────────────────────────────────────

@testset "SOL — profile_solution entry point" begin
    net    = _base_net()
    result = _base_result()

    report = profile_solution(net, result; config=SOL_SYNTHETIC_RESULT)

    @test report isa SolutionReport
    @test report.network_name == "test_net"
    @test report.result_meta["termination_status"] == "LOCALLY_SOLVED"
    @test haskey(report.results, :solution)
    @test report.results[:solution]["feasible"] == true
    @test isempty(errors(report))
end

# ── Optimization summary: derivation of is_opf / degenerate from opt_profile ──
# Solver-free: profile_solution reads result["opt_profile"] (attached by the OPF
# extension) and derives the flags via _optimization_summary. Here we synthesize
# the profile directly.

@testset "SOL — optimization summary: binding, non-degenerate" begin
    net    = _base_net()
    result = _base_result()
    result["opt_profile"] = Dict{String,Any}(
        "n_variables" => 24, "n_eq_constraints" => 14, "n_ineq_constraints" => 16,
        "degrees_of_freedom" => 10, "barrier_iterations" => 12, "solve_time_s" => 0.03,
        "has_duals" => true, "n_active" => 5, "n_weakly_active" => 0,
        "strict_complementarity" => true, "units" => "per_unit",
    )
    o = profile_solution(net, result).results[:optimization]
    @test o["available"] == true
    @test o["is_opf"] == true
    @test o["degenerate"] == false
    @test o["degrees_of_freedom"] == 10
    @test o["n_active"] == 5
end

@testset "SOL — optimization summary: nothing binds → is_opf false" begin
    net    = _base_net()
    result = _base_result()
    result["opt_profile"] = Dict{String,Any}(
        "has_duals" => true, "n_active" => 0, "n_weakly_active" => 0,
        "strict_complementarity" => true,
    )
    o = profile_solution(net, result).results[:optimization]
    @test o["available"] == true
    @test o["is_opf"] == false
    @test o["degenerate"] == false
end

@testset "SOL — optimization summary: weakly-active → degenerate" begin
    net    = _base_net()
    result = _base_result()
    result["opt_profile"] = Dict{String,Any}(
        "has_duals" => true, "n_active" => 3, "n_weakly_active" => 1,
        "strict_complementarity" => false,
    )
    o = profile_solution(net, result).results[:optimization]
    @test o["is_opf"] == true
    @test o["degenerate"] == true
end

@testset "SOL — optimization summary: absent profile" begin
    net    = _base_net()
    result = _base_result()   # no opt_profile
    o = profile_solution(net, result).results[:optimization]
    @test o["available"] == false
    @test !haskey(o, "is_opf")
end

@testset "SOL — optimization profile renders / omits section" begin
    net = _base_net()
    # with a profile → section present
    r1 = _base_result()
    r1["opt_profile"] = Dict{String,Any}(
        "n_variables" => 24, "n_eq_constraints" => 14, "degrees_of_freedom" => 10,
        "n_active" => 5, "has_duals" => true, "strict_complementarity" => true,
        "n_ineq_constraints" => 16, "barrier_iterations" => 12,
    )
    io = IOBuffer(); render_solution(profile_solution(net, r1), io)
    @test occursin(r"^## \d+\. Optimization Profile$"m, String(take!(io)))

    # without a profile → section omitted
    io2 = IOBuffer(); render_solution(profile_solution(net, _base_result()), io2)
    @test !occursin("Optimization Profile", String(take!(io2)))
end

# ── T12: render_solution produces valid Markdown ───────────────────────────────

@testset "SOL — render_solution markdown" begin
    net    = _base_net()
    result = _base_result()
    result["line"]["l1"]["a"]["cr_fr"] = 250.0   # inject a thermal violation for coverage
    result["line"]["l1"]["a"]["cm_fr"] = 250.0

    report = profile_solution(net, result)
    io = IOBuffer()
    render_solution(report, io)
    md = String(take!(io))

    @test occursin("# BMOPF Solution Profile", md)
    @test occursin("## 1. Solution Summary", md)
    @test occursin(r"^## \d+\. Thermal Limits$"m, md)
    @test occursin(r"^## \d+\. All Findings$"m, md)
    @test occursin("LOCALLY_SOLVED", md)
    @test occursin("l1", md)
end

# ── T12a: thermal table rows (#826) ───────────────────────────────────────────

# Rows of the "Thermal Limits" table, and the thermal line of "Bound status" as
# (violated, active).
function _sol_md_thermal_rows(md)
    section = match(r"^## \d+\. Thermal Limits\n(.*?)(?=^## |\z)"ms, md)
    section === nothing && return String[]
    filter(l -> startswith(l, "| ") && !startswith(l, "| Sev"),
           String.(split(section.captures[1], '\n')))
end
_sol_md_thermal_counts(md) =
    Tuple(parse.(Int, match(r"^\| Thermal +\| (\d+) \| (\d+) \|$"m, md).captures))

@testset "SOL — thermal table rows (#826)" begin
    # The linecode rates every conductor of l1 at 200 A.
    function set_current!(result, side, amps)
        r = result["line"]["l1"]["a"]
        r["cr_$side"] = amps; r["ci_$side"] = 0.0; r["cm_$side"] = abs(amps)
    end
    render(net, result) = sprint(io -> render_solution(profile_solution(net, result), io))

    # Both ends near the limit: one row per end, each with its own current.
    net = _base_net(); result = _base_result()
    set_current!(result, "fr", 199.5); set_current!(result, "to", -199.0)
    md = render(net, result)
    @test _sol_md_thermal_rows(md) == [
        "| I | line | `l1` | `a` | from | I | 199.5 A | 200.0 A |",
        "| I | line | `l1` | `a` | to | I | 199.0 A | 200.0 A |"]
    @test _sol_md_thermal_counts(md) == (0, 2)

    # One end past the limit and the other near it: the severities differ.
    set_current!(result, "fr", 250.0)
    md = render(net, result)
    @test _sol_md_thermal_rows(md) == [
        "| **E** | line | `l1` | `a` | from | I | 250.0 A | 200.0 A |",
        "| I | line | `l1` | `a` | to | I | 199.0 A | 200.0 A |"]
    @test _sol_md_thermal_counts(md) == (1, 1)

    # Only the to end past the limit.
    result = _base_result(); set_current!(result, "to", -250.0)
    md = render(net, result)
    @test _sol_md_thermal_rows(md) ==
        ["| **E** | line | `l1` | `a` | to | I | 250.0 A | 200.0 A |"]
    @test _sol_md_thermal_counts(md) == (1, 0)

    # No limit reached: no table.
    @test isempty(_sol_md_thermal_rows(render(_base_net(), _base_result())))

    # The to end is named by its own terminal when the line relabels it.
    net = _base_net(); result = _base_result()
    net["bus"]["b1"]["terminal_names"] = ["x", "b", "c", "n"]
    net["line"]["l1"]["terminal_map_to"] = ["x", "b", "c", "n"]
    result["bus"]["b1"]["x"] = pop!(result["bus"]["b1"], "a")
    set_current!(result, "to", -250.0)
    @test _sol_md_thermal_rows(render(net, result)) ==
        ["| **E** | line | `l1` | `x` | to | I | 250.0 A | 200.0 A |"]

    # Line s_max: |S| = 230 V · 5 A = 1.15 kVA at both ends.
    net = _base_net()
    net["line"]["l1"]["s_max"] = [100.0, 1e9, 1e9, 1e9]
    md = render(net, _base_result())
    @test _sol_md_thermal_rows(md) == [
        "| **E** | line | `l1` | `a` | from | \\|S\\| | 1.15 kVA | 100.0 VA |",
        "| **E** | line | `l1` | `a` | to | \\|S\\| | 1.15 kVA | 100.0 VA |"]
    @test _sol_md_thermal_counts(md) == (2, 0)

    # A switch has one current, so no end. |S| = 230 V · 12 A = 2.76 kVA.
    net = _base_net(); result = _base_result()
    net["switch"] = Dict{String,Any}("sw1" => Dict{String,Any}(
        "bus_from" => "sourcebus", "bus_to" => "b1", "terminal_map_from" => ["a"],
        "terminal_map_to" => ["a"], "i_max" => [10.0], "s_max" => [1000.0]))
    result["switch"] = Dict{String,Any}("sw1" => Dict{String,Any}(
        "a" => Dict{String,Any}("cr" => 12.0, "ci" => 0.0, "cm" => 12.0)))
    md = render(net, result)
    @test _sol_md_thermal_rows(md) == [
        "| **E** | switch | `sw1` | `a` | — | I | 12.0 A | 10.0 A |",
        "| **E** | switch | `sw1` | `a` | — | \\|S\\| | 2.76 kVA | 1.0 kVA |"]
    @test _sol_md_thermal_counts(md) == (2, 0)

    # Transformer winding currents, with a coil |S| finding that the table
    # leaves to Transformer Coil Loading but the count includes. The resistance
    # is Ohm's law for 12 A at the reported voltages, and the turns ratio
    # 9.95:12 makes the to winding carry 9.95 A.
    net = _base_net(); result = _base_result()
    ratio = 9.95 / 12.0
    volt(bus) = complex(result["bus"][bus]["a"]["vr"], result["bus"][bus]["a"]["vi"]) -
                complex(result["bus"][bus]["n"]["vr"], result["bus"][bus]["n"]["vi"])
    ohms = abs(volt("sourcebus") - ratio * volt("b1")) / 12.0
    net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}(
        "t1" => Dict{String,Any}("bus_from" => "sourcebus", "bus_to" => "b1",
            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
            "v_nom_from" => 9.95, "v_nom_to" => 12.0, "r_series_from" => ohms,
            "i_max_from" => [10.0], "i_max_to" => [10.0])))
    winding(amps) = Dict{String,Any}("1" => Dict{String,Any}("cm" => amps))
    result["transformer"] = Dict{String,Any}("t1" => Dict{String,Any}(
        "fr" => winding(12.0), "to" => winding(9.95)))
    rows = ["| **E** | transformer | `t1` | winding 1 | from | I | 12.0 A | 10.0 A |",
            "| I | transformer | `t1` | winding 1 | to | I | 9.95 A | 10.0 A |"]
    md = render(net, result)
    @test _sol_md_thermal_rows(md) == rows
    @test _sol_md_thermal_counts(md) == (1, 1)
    @test !occursin("coil apparent-power finding(s)", md)

    # The coil power is 230 V · 12 A = 2.76 kVA.
    net["transformer"]["single_phase"]["t1"]["s_rating"] = 2000.0
    md = render(net, result)
    @test _sol_md_thermal_rows(md) == rows
    @test _sol_md_thermal_counts(md) == (2, 1)
    @test occursin("also include 1 transformer coil apparent-power finding(s)", md)
end

# ── T12b: units, numbering, severity labels and title (#827) ──────────────────

# Numbers of the numbered "## n. Title" headings, in document order.
_sol_md_section_numbers(md) =
    [parse(Int, m.captures[1]) for m in eachmatch(r"^## (\d+)\. "m, md)]

@testset "SOL — solution profile rendering (#827)" begin
    base = profile_solution(_base_net(), _base_result())

    # Hand-made findings, one per generator detail shape solution_check writes,
    # plus an info-level voltage finding.
    gen(sev, code, detail) = Finding(sev, code, :solution, :generator, "g1", "m",
                                     merge(Dict{String,Any}("terminal" => "a"), detail))
    findings = Finding[
        gen(INFO,  "I.SOL.GEN_ACTIVE",    Dict{String,Any}("field" => "qg", "value" => -1500.0,
                                                           "lo" => -1500.0, "hi" => 1500.0)),
        gen(ERROR, "E.SOL.GEN_VIOLATION", Dict{String,Any}("field" => "pg", "value" => 2500.0,
                                                           "lo" => 0.0, "hi" => 2000.0)),
        gen(ERROR, "E.SOL.GEN_VIOLATION", Dict{String,Any}("s" => 2600.0, "s_max" => 2500.0)),
        gen(ERROR, "E.SOL.GEN_VIOLATION", Dict{String,Any}("field" => "neutral_current",
                                                           "i_mag" => 12.0, "i_max" => 10.0)),
        gen(ERROR, "E.SOL.GEN_VIOLATION", Dict{String,Any}("field" => "x_unknown", "value" => 3.0,
                                                           "lo" => nothing, "hi" => 2.0)),
        Finding(INFO, "I.SOL.VOLT_ACTIVE", :solution, :bus, "b1", "m",
                Dict{String,Any}("bus" => "b1", "terminal" => "a", "vm" => 259.0,
                                 "v_min" => 200.0, "v_max" => 260.0)),
    ]
    results = Dict{Symbol,Dict{String,Any}}(
        :solution => Dict{String,Any}("termination_status" => "LOCALLY_SOLVED",
                                      "p_loss" => 9000.0, "q_loss" => 7655.0,
                                      "q_power_balance_err" => 0.0))
    report = SolutionReport(nothing, base.generated_at, base.result_meta, results, findings)
    md = sprint(io -> render_solution(report, io))

    # Reactive quantities are in var, never W or kW followed by "var".
    @test !occursin(r"W var", md)
    @test occursin("| Branch losses (Q) | 7.655 kvar |", md)
    @test occursin("| Reactive power balance error | 0.0 var |", md)
    @test occursin("| I | `g1` | `a` | qg | -1.5 kvar | [-1.5 kvar, 1.5 kvar] |", md)
    @test occursin("| **E** | `g1` | `a` | pg | 2.5 kW | [0.0 W, 2.0 kW] |", md)
    @test occursin("| **E** | `g1` | `a` | \\|S\\| | 2.6 kVA | ≤ 2.5 kVA |", md)
    @test occursin("| **E** | `g1` | `a` | neutral_current | 12.0 A | ≤ 10.0 A |", md)
    @test occursin("| **E** | `g1` | `a` | x_unknown | 3.0 | [−∞, 2.0] |", md)   # no unit guessed
    # Info-level rows are labeled I, not W.
    @test occursin("| I | `b1` | `a` |", md)
    @test !occursin(r"^\| W \|"m, md)

    # Numbered headings run 1..n in order: no gaps, no duplicates.
    nums = _sol_md_section_numbers(md)
    @test nums == collect(1:length(nums))
    @test occursin("## 1. Solution Summary", md)
    @test occursin(r"^## \d+\. Voltage Bounds$"m, md)
    @test occursin(r"^## \d+\. Generator Dispatch$"m, md)
    @test occursin(r"^## \d+\. All Findings$"m, md)
    @test !occursin(r"^## (?!\d+\. |Verdict$|Operability$)"m, md)  # every other section is numbered

    # A profile with more sections (verdict, zones, thermal) is numbered the same way.
    result = _base_result()
    result["line"]["l1"]["a"]["cr_fr"] = 250.0
    result["line"]["l1"]["a"]["cm_fr"] = 250.0
    md_full = sprint(io -> render_solution(profile_solution(_base_net(), result), io))
    nums_full = _sol_md_section_numbers(md_full)
    @test nums_full == collect(1:length(nums_full))
    @test !occursin(r"^## (?!\d+\. |Verdict$|Operability$)"m, md_full)

    # Title: top-level name first, then meta.title, then the placeholder.
    titled = _base_net()
    delete!(titled, "name")
    titled["meta"] = Dict{String,Any}("title" => "Titled feeder")
    r_title = profile_solution(titled, _base_result())
    @test r_title.network_name == "Titled feeder"
    @test startswith(sprint(io -> render_solution(r_title, io)),
                     "# BMOPF Solution Profile: Titled feeder\n")
    @test analyze(titled).network_name == "Titled feeder"
    @test execute_case_parse(titled)["result"]["network_name"] == "Titled feeder"
    named = deepcopy(titled); named["name"] = "named_net"
    @test profile_solution(named, _base_result()).network_name == "named_net"
    @test analyze(named).network_name == "named_net"
    untitled = deepcopy(titled); untitled["meta"] = Dict{String,Any}("title" => "")
    r_none = profile_solution(untitled, _base_result())
    @test r_none.network_name === nothing
    @test occursin("# BMOPF Solution Profile: Unnamed Network", sprint(io -> render_solution(r_none, io)))
end

# ── T12c: shunt dissipation in the summary (#825) ─────────────────────────────

@testset "SOL — summary reports shunt dissipation (#825)" begin
    render(report) = sprint(io -> render_solution(report, io))

    # 0.01 S from phase a (230 V) to earth dissipates 230²·0.01 = 529 W, which
    # the generator supplies: 4279 W − 3000 W load = 750 W branch loss + 529 W.
    net = _base_net(); result = _base_result()
    net["shunt"] = Dict{String,Any}("e1" => Dict{String,Any}(
        "bus" => "b1", "terminal_map" => ["a"], "G_1_1" => 0.01, "B_1_1" => 0.0))
    result["generator"]["g1"]["a"]["pg"] += 529.0
    report = profile_solution(net, result)
    summary = report.results[:solution]
    @test summary["p_shunt"] ≈ 529.0
    @test summary["p_loss"] ≈ 750.0      # branch losses only
    @test "E.SOL.POWER_BALANCE" ∉ codes(report.findings)
    md = render(report)
    @test occursin("| Total generation | 4.279 kW |", md)
    @test occursin("| Total load | 3.0 kW |", md)
    @test occursin("| Branch losses (P) | 750.0 W |", md)
    @test occursin("| Shunt dissipation (P) | 529.0 W |", md)
    @test occursin("| Total losses (P) | 1.279 kW |", md)
    @test occursin("| Branch losses / load | 25.0% |", md)
    @test occursin("| Active power balance error | 0.0 W |", md)
    @test occursin("generation − load − branch losses − shunt dissipation.", md)

    # A missing loss total is unknown, not zero, so no total is stated.
    partial = deepcopy(result); delete!(partial, "losses")
    md = render(profile_solution(net, partial))
    @test occursin("| Shunt dissipation (P) | 529.0 W |", md)
    @test !occursin("Total losses (P)", md)
    @test occursin("| Branch losses (P) | not supplied |", md)
    @test occursin("| Branch losses (Q) | not supplied |", md)
    @test !occursin("Branch losses / load", md)
    @test occursin("| Active power balance error | not assessed (evidence missing) |", md)
    @test !occursin("Branch losses cover", md)

    # Without shunts the branch losses are the whole loss.
    md = render(profile_solution(_base_net(), _base_result()))
    @test occursin("| Branch losses (P) | 750.0 W |", md)
    @test !occursin("Shunt dissipation", md) && !occursin("Total losses (P)", md)
    @test occursin("generation − load − branch losses.", md)

    # The DC share is listed apart, since the AC balance does not contain it.
    dc = SolutionReport(nothing, report.generated_at, report.result_meta,
        Dict{Symbol,Dict{String,Any}}(:solution => Dict{String,Any}(
            "termination_status" => "LOCALLY_SOLVED", "p_loss" => 750.0,
            "p_loss_dc" => 200.0, "p_shunt" => 0.0)), Finding[])
    md = render(dc)
    @test occursin("| Branch losses (P), DC share | 200.0 W |", md)
    @test occursin("branch losses + DC share, because converter", md)
end

# ── T13: render_solution to file ─────────────────────────────────────────────

@testset "SOL — render_solution to file" begin
    net    = _base_net()
    result = _base_result()
    report = profile_solution(net, result)

    path = tempname() * ".md"
    render_solution(report, path)

    @test isfile(path)
    content = read(path, String)
    @test occursin("# BMOPF Solution Profile", content)
    rm(path)
end

# ── T14: voltage_zone_summary aggregates per galvanic zone ────────────────────

@testset "SOL — voltage zone summary" begin
    net    = _base_net()
    result = _base_result()   # all phases at 230 V, source base 230 V

    vz = BMOPFTools.voltage_zone_summary(net, result)
    @test vz["n_zones"] == 1   # sourcebus—b1 joined by line l1: one galvanic zone
    z = vz["zones"][1]

    @test z["n_buses"] == 2
    @test z["v_base"] ≈ 230.0
    @test z["vm_min_pu"] ≈ 1.0 atol=1e-6
    @test z["vm_max_pu"] ≈ 1.0 atol=1e-6
    @test z["status"] == "ok"
    @test z["max_neutral_shift_v"] == 0.0          # neutral excluded from the band
    @test z["max_imbalance_pct"] ≈ 0.0 atol=1e-6   # balanced
end

# ── T15: zone band reflects violation + imbalance + neutral shift ─────────────

@testset "SOL — voltage zone band flags" begin
    net    = _base_net()
    result = _base_result()
    # Drop b1 phase a below v_min (200 V) and shift its neutral.
    _set_test_vm!(result["bus"]["b1"]["a"], 150.0)
    _set_test_vm!(result["bus"]["b1"]["n"], 5.0)

    vz = BMOPFTools.voltage_zone_summary(net, result)
    z  = vz["zones"][1]
    @test z["status"] == "violation"
    @test z["vm_min_bus"] == "b1"
    @test z["vm_min_pu"] ≈ 150.0/230.0 atol=1e-6
    @test z["max_imbalance_bus"] == "b1"           # a=150 vs b,c=230
    @test z["max_imbalance_pct"] ≈ 100*(230.0-150.0)/230.0 atol=1e-6
    @test z["max_neutral_shift_v"] ≈ 5.0
    @test z["max_neutral_shift_bus"] == "b1"

    # Renderer surfaces the zone section.
    report = profile_solution(net, result)
    io = IOBuffer(); render_solution(report, io)
    md = String(take!(io))
    @test occursin("## 2. Voltage by Galvanic Zone", md)
    @test occursin("❌", md)
end

# ── T16: verbose per-bus drill-down table ─────────────────────────────────────

# ── T-BND: bound overshoot within solver tolerance is active, not a violation ─
# A solved interior-point optimum (especially via the per-unit round-trip) lands
# a few parts in 1e-6 outside an active bound. That must read as active, not as a
# violation. Guards the viol_tol relaxation in _bound_status.
@testset "SOL — tiny bound overshoot is active not violation" begin
    net    = _base_net()
    result = _base_result()
    # p_max = 2000; overshoot by 2e-6 relative (4 mW) — solver-tolerance scale
    result["generator"]["g1"]["a"]["pg"] = 2000.0 * (1 + 2e-6)

    findings = Finding[]
    out = solution_check(net, result, findings)

    @test !("E.SOL.GEN_VIOLATION" in codes(findings))
    @test "I.SOL.GEN_ACTIVE" in codes(findings)
    @test out["n_gen_violations"] == 0

    # …but a genuine overshoot (relative 5e-3) is still flagged. (The threshold
    # sits above the per-unit convergence-slack tolerance viol_frac=2e-3, so this
    # exercises a real violation rather than solver noise.)
    result2 = _base_result()
    result2["generator"]["g1"]["a"]["pg"] = 2000.0 * (1 + 5e-3)
    f2 = Finding[]
    solution_check(net, result2, f2)
    @test "E.SOL.GEN_VIOLATION" in codes(f2)
end

# ── T-VW: IBR active power validated against min(p_max, volt-watt cap) ─────────
# An IBR under a volt_watt profile is bounded by BOTH the available-power box
# `p_max` and the curtailment cap `p_base·f^VW(|U|)` — the validator checks the
# tighter of the two, mirroring the OPF. Exercises both binding cases.
@testset "SOL — IBR volt-watt cap and p_max (min of both)" begin
    function _net_vw(; p_max)
        net = _base_net()
        net["control_profile"] = Dict{String,Any}(
            "vw" => Dict{String,Any}(
                "volt_watt" => Dict{String,Any}(
                    "breakpoints" => [253.0, 260.0],
                    "p_limits"    => [0.2, 1.0],   # [p_low, p_high]
                    "p_ref"       => "S_MAX",
                    "p_unit"      => "VA_FRACTION",
                    "voltage_reference" => "PG_PER_PHASE",
                )))
        net["ibr"] = Dict{String,Any}(
            "pv1" => Dict{String,Any}(
                "bus" => "b1", "topology" => "SINGLE_PHASE",
                "terminal_map" => ["a","n"],
                "p_min" => [0.0], "p_max" => [p_max],
                "s_max" => [5000.0], "control_profile" => "vw"))
        net
    end
    # Drive the IBR-bus phase 'a' into the droop region (256.5 V → f^VW = 0.6),
    # so the S_MAX-referenced cap = 5000·0.6 = 3000 W.
    function _res_vw(pg)
        result = _base_result()
        result["bus"]["b1"]["a"] = Dict("vr"=>256.5,"vi"=>0.0,"vm"=>256.5,"va"=>0.0)
        result["ibr"] = Dict{String,Any}(
            "pv1" => Dict{String,Any}(
                "a" => Dict("cri"=>0.0,"cii"=>0.0,"pg"=>pg,"qg"=>0.0)))
        result
    end

    # ── Cap binds (p_max = 6000 W > cap 3000 W) ──
    f_ok = Finding[]; solution_check(_net_vw(; p_max=6000.0), _res_vw(2500.0), f_ok)
    @test !("E.SOL.IBR_VIOLATION" in codes(f_ok))           # 2500 < cap 3000 → clean
    f_cap = Finding[]; solution_check(_net_vw(; p_max=6000.0), _res_vw(3500.0), f_cap)
    @test "E.SOL.IBR_VIOLATION" in codes(f_cap)             # 3500 > cap 3000 → flagged

    # ── p_max binds (p_max = 2000 W < cap 3000 W) ──
    f_pm = Finding[]; solution_check(_net_vw(; p_max=2000.0), _res_vw(2500.0), f_pm)
    @test "E.SOL.IBR_VIOLATION" in codes(f_pm)              # 2500 > available 2000 → flagged

    # ── available power = 0 (night): any dispatch is a violation ──
    f_night = Finding[]; solution_check(_net_vw(; p_max=0.0), _res_vw(1000.0), f_night)
    @test "E.SOL.IBR_VIOLATION" in codes(f_night)
end

# ── T-BAL: power balance counts ALL injection sources ─────────────────────────
# p_gen must include IBRs and the voltage source, not just generators —
# otherwise the balance check spuriously fails whenever a DER dispatches or the
# slack imports/exports.
@testset "SOL — power balance includes IBR + voltage source" begin
    # Drop the generator; cover the load (3000 W) + line loss (750 W) with an
    # IBR (1875 W) and slack import (1875 W) → balance should close.
    net = _base_net()
    delete!(net, "generator")
    net["ibr"] = Dict{String,Any}(
        "pv1" => Dict{String,Any}(
            "bus" => "b1", "terminal_map" => ["a","b","c","n"],
            "topology" => "FOUR_LEG", "prime_mover" => "PV",
            "s_max" => [3000.0,3000.0,3000.0],
            "p_min" => [0.0,0.0,0.0], "p_max" => [3000.0,3000.0,3000.0]))

    result = _base_result()
    delete!(result, "generator")
    result["ibr"] = Dict{String,Any}(
        "pv1" => Dict{String,Any}(
            "a" => Dict("cri"=>0.0,"cii"=>0.0,"pg"=>625.0,"qg"=>0.0),
            "b" => Dict("cri"=>0.0,"cii"=>0.0,"pg"=>625.0,"qg"=>0.0),
            "c" => Dict("cri"=>0.0,"cii"=>0.0,"pg"=>625.0,"qg"=>0.0)))
    # Slack also supplies the 300 var reactive load (q_loss=0) so Q balances too.
    result["voltage_source"] = Dict{String,Any}(
        "src" => Dict{String,Any}(
            "a" => Dict("ps"=>625.0,"qs"=>100.0),
            "b" => Dict("ps"=>625.0,"qs"=>100.0),
            "c" => Dict("ps"=>625.0,"qs"=>100.0)))

    findings = Finding[]
    out = solution_check(net, result, findings)

    # p_gen = IBR 1875 + slack 1875 = 3750 W; load 3000 + loss 750 = 3750 W.
    @test out["p_gen"] ≈ 3750.0  atol=1e-6
    @test !("E.SOL.POWER_BALANCE" in codes(findings))
end

@testset "SOL — E.SOL.NEG_LOSS negative active branch loss" begin
    # Clean baseline: no per-element "loss" dicts → check is inert, no flag.
    net = _base_net()
    base = _base_result()
    f0 = Finding[]; out0 = solution_check(net, base, f0)
    @test !("E.SOL.NEG_LOSS" in codes(f0))
    @test out0["n_negative_losses"] == 0

    # A line reporting negative active loss beyond the throughput-relative band.
    neg = _base_result()
    neg["line"]["l1"]["loss"] =
        Dict{String,Any}("p_loss" => -500.0, "q_loss" => 0.0, "s_through" => 1.0e5)
    f1 = Finding[]; out1 = solution_check(net, neg, f1)
    @test "E.SOL.NEG_LOSS" in codes(f1)
    @test out1["n_negative_losses"] == 1
    @test out1["worst_negative_loss_w"] ≈ -500.0
    @test out1["worst_negative_loss_id"] == "l1"
    nf = first(x for x in f1 if x.code == "E.SOL.NEG_LOSS")
    @test nf.severity == ERROR
    @test nf.component_type == :line

    # Reactive loss is allowed to be negative (capacitive) — must NOT flag.
    cap = _base_result()
    cap["line"]["l1"]["loss"] =
        Dict{String,Any}("p_loss" => 250.0, "q_loss" => -800.0, "s_through" => 1.0e5)
    f2 = Finding[]; solution_check(net, cap, f2)
    @test !("E.SOL.NEG_LOSS" in codes(f2))

    # Sub-tolerance negative (numerical noise) — must NOT flag. Throughput 1e5 VA
    # ⇒ relative floor 1e-4·1e5 = 10 W; a −5 W residual is below it.
    noise = _base_result()
    noise["line"]["l1"]["loss"] =
        Dict{String,Any}("p_loss" => -5.0, "q_loss" => 0.0, "s_through" => 1.0e5)
    f3 = Finding[]; solution_check(net, noise, f3)
    @test !("E.SOL.NEG_LOSS" in codes(f3))

    # Transformer path: same rule, component_type :transformer.
    xf = _base_result()
    xf["transformer"]["t1"] = Dict{String,Any}(
        "loss" => Dict{String,Any}("p_loss" => -2000.0, "q_loss" => 0.0,
                                   "s_through" => 1.0e6))
    f4 = Finding[]; out4 = solution_check(net, xf, f4)
    @test "E.SOL.NEG_LOSS" in codes(f4)
    @test out4["worst_negative_loss_id"] == "t1"
    @test first(x for x in f4 if x.code == "E.SOL.NEG_LOSS").component_type == :transformer
end

@testset "SOL — voltage zone per-bus drill-down" begin
    net    = _base_net()
    result = _base_result()
    _set_test_vm!(result["bus"]["b1"]["a"], 150.0)   # b1 below v_min, worst deviation

    vz = BMOPFTools.voltage_zone_summary(net, result)
    rows = vz["zones"][1]["bus_rows"]
    @test length(rows) == 2                  # sourcebus + b1
    @test rows[1]["bus"] == "b1"             # sorted worst-deviation-first
    @test rows[1]["status"] == "violation"

    report = profile_solution(net, result)

    # verbose=true → drill-down present
    io = IOBuffer(); render_solution(report, io; verbose=true)
    md_v = String(take!(io))
    @test occursin("### Per-bus detail", md_v)
    @test occursin("Zone `b1`", md_v)       # single galvanic zone, labeled by first bus
    @test occursin("`sourcebus`", md_v)      # both buses appear as rows

    # verbose=false → band only, no drill-down
    io = IOBuffer(); render_solution(report, io; verbose=false)
    md_q = String(take!(io))
    @test occursin("## 2. Voltage by Galvanic Zone", md_q)
    @test !occursin("### Per-bus detail", md_q)
end

# ── Phase-to-neutral voltage bounds (vpn_min / vpn_max) ───────────────────────
@testset "SOL — phase-to-neutral voltage bound (vpn)" begin
    # |Vpn| = |V_phase − V_neutral| = 230 V on every phase of b1.
    net = _base_net()
    net["bus"]["b1"]["vpn_max"] = [220.0, 220.0, 220.0]   # 230 > 220 → violation
    f = Finding[]; solution_check(net, _base_result(), f)
    vf = first(x for x in f if x.code == "E.SOL.VOLT_VIOLATION")
    @test vf.detail["flavour"] == "vpn"

    # Within 1 % of the bound → active warning, not a violation.
    net2 = _base_net()
    net2["bus"]["b1"]["vpn_max"] = [232.0, 232.0, 232.0]
    f2 = Finding[]; solution_check(net2, _base_result(), f2)
    @test !("E.SOL.VOLT_VIOLATION" in codes(f2))
    @test any(x.code == "I.SOL.VOLT_ACTIVE" && x.detail["flavour"] == "vpn" for x in f2)
end

# ── Phase-to-phase voltage bounds (vpp_min / vpp_max) ─────────────────────────
@testset "SOL — phase-to-phase voltage bound (vpp)" begin
    # |Vpp| = √3·230 ≈ 398 V for the balanced fixture; 3 pairs (a-b, a-c, b-c).
    net = _base_net()
    net["bus"]["b1"]["vpp_max"] = [380.0, 380.0, 380.0]   # 398 > 380 → violation
    f = Finding[]; solution_check(net, _base_result(), f)
    vf = first(x for x in f if x.code == "E.SOL.VOLT_VIOLATION")
    @test vf.detail["flavour"] == "vpp"
    @test occursin("-", vf.detail["pair"])               # "a-b" style label

    net2 = _base_net()
    net2["bus"]["b1"]["vpp_max"] = [400.0, 400.0, 400.0]  # 398 within 1 %
    f2 = Finding[]; solution_check(net2, _base_result(), f2)
    @test any(x.code == "I.SOL.VOLT_ACTIVE" && x.detail["flavour"] == "vpp" for x in f2)
end

# ── Sequence voltage bounds (vpos / vneg / vzero) ─────────────────────────────
@testset "SOL — sequence voltage bounds" begin
    # Balanced positive sequence ≈ 230 V; vpos_min above it → undervoltage.
    # Sequence bounds are scalars (unlike the per-phase vpn/vpp arrays).
    net = _base_net()
    net["bus"]["b1"]["vpos_min"] = 240.0
    f = Finding[]; solution_check(net, _base_result(), f)
    @test any(x.code == "E.SOL.VOLT_VIOLATION" && x.detail["flavour"] == "vpos" for x in f)

    # vpos just below the magnitude → active.
    net_a = _base_net()
    net_a["bus"]["b1"]["vpos_max"] = 231.0
    fa = Finding[]; solution_check(net_a, _base_result(), fa)
    @test any(x.code == "I.SOL.VOLT_ACTIVE" && x.detail["flavour"] == "vpos" for x in fa)

    # Unbalance phase a → non-zero negative & zero sequence; tight caps → violation.
    net2 = _base_net()
    net2["bus"]["b1"]["vneg_max"]  = 5.0
    net2["bus"]["b1"]["vzero_max"] = 5.0
    res2 = _base_result()
    res2["bus"]["b1"]["a"]["vr"] = 180.0   # drag phase a down (vi stays 0)
    res2["bus"]["b1"]["a"]["vm"] = 180.0
    f2 = Finding[]; solution_check(net2, res2, f2)
    flavors = Set(x.detail["flavour"] for x in f2 if x.code == "E.SOL.VOLT_VIOLATION")
    @test "vneg" in flavors
    @test "vzero" in flavors
end

# ── Intra-bus angle-difference bounds (va_diff_min / va_diff_max) ─────────────
@testset "SOL — angle-difference bound (va_diff)" begin
    # Balanced fixture: raw inter-phase diffs are ≈ ±120° (±2.094 rad).
    # A tight window WITHOUT centering (no va_nom) is violated by the raw angle.
    net = _base_net()
    net["bus"]["b1"]["va_diff_min"] = -0.1
    net["bus"]["b1"]["va_diff_max"] =  0.1
    f = Finding[]; solution_check(net, _base_result(), f)
    vf = first(x for x in f if x.code == "E.SOL.ANGLE_VIOLATION")
    @test vf.detail["flavour"] == "va_diff"
    @test occursin("-", vf.detail["pair"])               # "a-b" style label

    # Centering on the ±120° nominal collapses the deviation to ≈ 0 → no
    # violation under the same tight window. This is the whole point.
    net2 = _base_net()
    net2["bus"]["b1"]["va_nom"]      = [0.0, -2.094, 2.094]
    net2["bus"]["b1"]["va_diff_min"] = -0.1
    net2["bus"]["b1"]["va_diff_max"] =  0.1
    f2 = Finding[]; solution_check(net2, _base_result(), f2)
    @test !any(x.code == "E.SOL.ANGLE_VIOLATION" for x in f2)
end

# ── Thermal limits: line-level i_max precedence + switch thermal ──────────────
@testset "SOL — line-level i_max precedence and switch thermal" begin
    # A line-level i_max overrides the linecode i_max (cm_fr=5 A > 3 A → violation).
    net = _base_net()
    net["line"]["l1"]["i_max"] = [3.0, 3.0, 3.0, 3.0]
    f = Finding[]; solution_check(net, _base_result(), f)
    tf = first(x for x in f if x.code == "E.SOL.THERMAL_VIOLATION")
    @test tf.detail["i_max"] == 3.0          # the line value, not the 200 A linecode

    # A switch with its own i_max: violation then near-active.
    net2 = _base_net()
    net2["switch"] = Dict{String,Any}("sw1" => Dict{String,Any}(
        "bus_from" => "sourcebus", "bus_to" => "b1",
        "terminal_map_from" => ["a","b","c","n"], "i_max" => [100.0,100.0,100.0,100.0]))
    res2 = _base_result()
    res2["switch"] = Dict{String,Any}("sw1" => Dict{String,Any}(
        "a" => Dict("cm"=>150.0), "b" => Dict("cm"=>150.0), "c" => Dict("cm"=>150.0)))
    f2 = Finding[]; solution_check(net2, res2, f2)
    @test any(x.code == "E.SOL.THERMAL_VIOLATION" && x.component_type == :switch for x in f2)

    res3 = _base_result()
    res3["switch"] = Dict{String,Any}("sw1" => Dict{String,Any}(
        "a" => Dict("cm"=>99.5), "b" => Dict("cm"=>99.5), "c" => Dict("cm"=>99.5)))
    f3 = Finding[]; solution_check(net2, res3, f3)
    @test any(x.code == "I.SOL.THERMAL_ACTIVE" && x.component_type == :switch for x in f3)
end

# ── IBR dispatch bounds, apparent-power circle, PF residual ──────────────
@testset "SOL — IBR limits and PF deviation" begin
    net = _base_net()
    net["control_profile"] = Dict{String,Any}(
        "cp1" => Dict{String,Any}("power_factor" => Dict{String,Any}("pf" => 0.95)))
    net["ibr"] = Dict{String,Any}(
        "inv1" => Dict{String,Any}(   # FOUR_LEG: P-violation + s_max + PF deviation
            "bus" => "b1", "terminal_map" => ["a","b","c","n"], "topology" => "FOUR_LEG",
            "p_min" => [0.0,0.0,0.0], "p_max" => [1000.0,1000.0,1000.0],
            "s_max" => [1200.0,1200.0,1200.0], "control_profile" => "cp1"),
        "inv2" => Dict{String,Any}(   # SINGLE_PHASE topology branch (clean)
            "bus" => "b1", "terminal_map" => ["a","n"], "topology" => "SINGLE_PHASE",
            "p_min" => [0.0], "p_max" => [500.0], "s_max" => [600.0]))
    result = _base_result()
    result["ibr"] = Dict{String,Any}(
        "inv1" => Dict{String,Any}(
            "a" => Dict("pg"=>2000.0, "qg"=>1500.0),   # pg>1000, |S|=2500>1200
            "b" => Dict("pg"=>2000.0, "qg"=>1500.0),
            "c" => Dict("pg"=>2000.0, "qg"=>1500.0)),
        "inv2" => Dict{String,Any}("a" => Dict("pg"=>300.0, "qg"=>0.0)))

    f = Finding[]; out = solution_check(net, result, f)
    @test out["n_inv_violations"] > 0
    @test "E.SOL.IBR_VIOLATION" in codes(f)                     # P bound + s_max circle
    @test "E.SOL.IBR_PF_DEVIATION" in codes(f)                  # constant-PF residual
    # both the P-bound and the apparent-power-circle messages are present
    msgs = join((x.message for x in f if x.code == "E.SOL.IBR_VIOLATION"), " ")
    @test occursin("violates", msgs)
    @test occursin("s_max", msgs)
end

# ── Voltage-dependent load model residuals + VD summary ───────────────────────
@testset "SOL — voltage-dependent load model residuals" begin
    # Four single-phase VD loads on b1; the solved bus voltage is exactly Vnom so
    # each model predicts its nominal power, but the result reports 1500 W ≠ model
    # → E.SOL.LOAD_MODEL_RESIDUAL for each, exercising every _load_model_power arm.
    net = _base_net()
    mkload(model, extra) = merge!(Dict{String,Any}(
        "bus" => "b1", "terminal_map" => ["a","n"], "configuration" => "SINGLE_PHASE",
        "p_nom" => [1000.0], "q_nom" => [100.0], "model" => model,
        "v_nom" => [230.0]), extra)
    net["load"] = Dict{String,Any}(
        "ldz"   => mkload("constant_impedance", Dict{String,Any}()),
        "ldi"   => mkload("constant_current",   Dict{String,Any}()),
        "ldzip" => mkload("zip", Dict{String,Any}(
            "alpha_z"=>[1.0],"alpha_i"=>[0.0],"alpha_p"=>[0.0],
            "beta_z"=>[1.0],"beta_i"=>[0.0],"beta_p"=>[0.0])),
        "ldexp" => mkload("exponential", Dict{String,Any}(
            "gamma_p"=>[2.0],"gamma_q"=>[2.0])))
    result = _base_result()
    result["load"] = Dict{String,Any}(
        lid => Dict{String,Any}("a" => Dict("pd"=>1500.0, "qd"=>250.0))
        for lid in ("ldz","ldi","ldzip","ldexp"))

    f = Finding[]; out = solution_check(net, result, f)
    @test out["n_load_model_residuals"] == 4
    @test "E.SOL.LOAD_MODEL_RESIDUAL" in codes(f)
    @test "I.SOL.LOAD_VD_SUMMARY" in codes(f)                   # aggregate VD summary
    @test out["vd_p_real_total"] ≈ 6000.0                       # 4 × 1500 W
    @test out["vd_p_nom_total"]  ≈ 4000.0                       # 4 × 1000 W
end

@testset "SOL — unknown load model is skipped, not a crash" begin
    # Regression: the skip guard mis-parsed as `a || (b && continue)`, so an
    # unrecognized model string reached `abs(pd - nothing)` → MethodError.
    net = _base_net()
    net["load"]["ld1"]["model"] = "constant_mystery"
    net["load"]["ld1"]["v_nom"] = [230.0, 230.0, 230.0]
    result = _base_result()
    f = Finding[]
    out = solution_check(net, result, f)                        # must not throw
    @test out["n_load_model_residuals"] == 0
    @test !("E.SOL.LOAD_MODEL_RESIDUAL" in codes(f))
end

# ── Reactive-power balance ────────────────────────────────────────────────────
@testset "SOL — reactive power balance error" begin
    net = _base_net()
    result = _base_result()
    # Inflate generator reactive output so Σqg ≫ qd + q_loss (active stays balanced).
    for ph in ("a","b","c")
        result["generator"]["g1"][ph]["qg"] = 2000.0
    end
    f = Finding[]; out = solution_check(net, result, f)
    @test out["q_power_balance_err"] > 1.0
    @test any(x.code == "E.SOL.POWER_BALANCE" &&
              get(x.detail, "flavour", "") == "reactive" for x in f)
end

# ── Initialization quality: large error & non-zero neutral ────────────────────
@testset "SOL — initialization quality findings" begin
    net = _base_net()
    result = _base_result()
    # b1.a solved at 230 V; init it at 300 V (30 % off, but < 10×) → large error.
    # b1.n initialized non-zero → neutral-nonzero info.
    result["initialisation"] = Dict{String,Any}(
        "b1" => Dict{String,Any}(
            "a" => Dict{String,Any}("vm_init" => 300.0),
            "n" => Dict{String,Any}("vm_init" => 5.0)))
    f = Finding[]; out = solution_check(net, result, f)
    @test out["n_init_large_errors"] == 1
    @test out["n_init_neutral_nonzero"] == 1
    @test "W.SOL.INIT_LARGE_ERROR" in codes(f)
    @test "I.SOL.INIT_NEUTRAL_NONZERO" in codes(f)
end

# ── Findings report the thresholds in force, not the packaged defaults ────────
@testset "SOL — configured thresholds are in the evidence" begin
    net = _base_net()
    result = _base_result(vm=250.0)                      # 3.8 % below v_max = 260 V
    result["line"]["l1"]["a"]["cr_fr"] = 192.0           # 4 % below i_max = 200 A
    result["line"]["l1"]["a"]["cm_fr"] = 192.0
    result["generator"]["g1"]["a"]["pg"] = 1920.0        # 4 % below p_max = 2000 W
    result["initialisation"] = Dict{String,Any}("b1" => Dict{String,Any}(
        "a" => Dict{String,Any}("vm_init" => 1000.0),    # 4 times the solved 250 V
        "b" => Dict{String,Any}("vm_init" => 275.0)))    # 10 % above it
    function check(settings...)
        cfg = deepcopy(load_config())
        for (key, value) in settings
            cfg["solution"][key] = value
        end
        found = Finding[]
        solution_check(net, result, found; config=cfg)
        found
    end
    evidence(found, code) = [f.detail for f in found if f.code == code]
    active = ("I.SOL.VOLT_ACTIVE", "I.SOL.THERMAL_ACTIVE", "I.SOL.GEN_ACTIVE")

    # Defaults (1 %, a ratio of 10, 20 %): no bound is active, and 1000 V is a
    # large error but not another voltage level.
    found = check()
    @test all(code -> isempty(evidence(found, code)), active)
    @test isempty(evidence(found, "W.SOL.INIT_LEVEL_MISMATCH"))
    large = only(evidence(found, "W.SOL.INIT_LARGE_ERROR"))
    @test large["init_rel_error_max"] == 0.20 && length(large["terminals"]) == 1

    found = check("active_fraction" => 0.05, "init_ratio_max" => 3.0, "init_rel_error_max" => 0.05)
    for code in active
        details = evidence(found, code)
        @test !isempty(details) && all(d -> d["active_fraction"] == 0.05, details)
    end
    level = only(evidence(found, "W.SOL.INIT_LEVEL_MISMATCH"))
    @test level["init_ratio_max"] == 3.0 && length(level["terminals"]) == 1
    large = only(evidence(found, "W.SOL.INIT_LARGE_ERROR"))
    @test large["init_rel_error_max"] == 0.05 && length(large["terminals"]) == 1
end

@testset "SOL — thresholds as written in messages" begin
    num, margin = BMOPFTools._fmt_num, BMOPFTools._fmt_active_margin
    @test num.([10.0, 1e7, 2.5, 12345.0, 1e-6]) == ["10", "10000000", "2.5", "12345", "1e-6"]
    @test BMOPFTools._fmt_fraction(0.07) == "7 %"
    # 1 % of 200 A governs; 1 % of a zero bound is below the 1e-6 W floor.
    @test margin(199.0, nothing, 200.0, 0.01, "A") == "1 %"
    @test margin(0.0, 0.0, 2000.0, 0.01, "W") == "1e-6 W"
    @test margin(1999.0, 0.0, 2000.0, 0.01, "W") == "1 %"
    @test margin(0.0, nothing, 0.0, 0.01, "W") == "1e-6 W"
end

# ── voltage_zone_summary: declared-base median + active/violation per phase ────
@testset "SOL — zone summary declared base and per-phase status" begin
    net = _base_net()
    # Even number of declared voltages across the zone → median is their average.
    net["bus"]["sourcebus"]["v_declared"] = 230.0
    net["bus"]["b1"]["v_declared"]        = 240.0
    result = _base_result()
    # Drive the three phases of b1 to active-low, active-high, and violation-high.
    _set_test_vm!(result["bus"]["b1"]["a"], 201.0)   # within 1 % of v_min 200 → active
    _set_test_vm!(result["bus"]["b1"]["b"], 259.0)   # within 1 % of v_max 260 → active
    _set_test_vm!(result["bus"]["b1"]["c"], 261.0)   # above v_max 260       → violation

    vz = BMOPFTools.voltage_zone_summary(net, result)
    zone = vz["zones"][1]
    @test zone["v_base"] ≈ 235.0             # (230 + 240) / 2
    @test zone["status"] == "violation"      # the 261 V phase dominates
    b1row = first(r for r in zone["bus_rows"] if r["bus"] == "b1")
    @test b1row["status"] == "violation"
end

@testset "Optimization screen preserves unknowns" begin
    net = _base_net(); result = _base_result()
    result["opt_profile"] = Dict{String,Any}("n_active"=>nothing, "has_duals"=>false)
    o = profile_solution(net, result).results[:optimization]
    @test o["has_active_inequalities"] === nothing
    @test o["has_weakly_active_inequalities"] === nothing
    @test o["is_opf"] === nothing
    @test o["dimension_method"] == "variable_minus_equality_count"
    result["opt_profile"]["n_active"] = 0
    result["opt_profile"]["n_unassessed_inequalities"] = 1
    @test profile_solution(net, result).results[:optimization]["has_active_inequalities"] === nothing
    result["opt_profile"]["n_active"] = 1
    @test profile_solution(net, result).results[:optimization]["has_active_inequalities"] === true
end

@testset "Pilot regressions: zero ratings and switch result fields (PSK-000013)" begin
    witness = JSON3.read(read(joinpath(@__DIR__, "data", "scientific_review",
        "zero-rated-device-result.json"), String), Dict{String,Any})
    for (family, id, code) in (("ibr", "inv", "E.SOL.IBR_VIOLATION"),
                               ("generator", "inv", "E.SOL.GEN_VIOLATION"))
        net = deepcopy(witness["network"]); result = deepcopy(witness["result"])
        if family == "generator"
            net[family] = pop!(net, "ibr"); net[family][id]["configuration"] = "SINGLE_PHASE"
            result[family] = pop!(result, "ibr")
        end
        for (q, violates) in ((0.0,false),(1e-25,false),(1e-6,false),(2e-6,true))
            result[family][id]["a"]["qg"] = q
            fs = Finding[]; solution_check(net, result, fs)
            matches = filter(f -> f.code == code && haskey(f.detail, "s_max"), fs)
            @test !isempty(matches) == violates
            if violates
                @test only(matches).detail["tolerance_VA"] == 1e-6
                serialized = BMOPFTools._finding_to_json(only(matches))
                @test JSON3.read(JSON3.write(serialized)).detail.excess_VA == q
            end
        end
        net[family][id]["s_max"] = [100.0]
        result[family][id]["a"]["qg"] = 100.01
        fs = Finding[]; solution_check(net, result, fs)
        @test any(f -> f.code == code && haskey(f.detail, "s_max"), fs)
    end
    net = _base_net(); result = _base_result()
    net["switch"] = Dict{String,Any}("sw"=>Dict{String,Any}(
        "bus_from"=>"sourcebus", "bus_to"=>"b1", "terminal_map_from"=>["a"],
        "terminal_map_to"=>["a"], "open_switch"=>false, "i_max"=>[10.0]))
    result["switch"] = Dict{String,Any}("sw"=>Dict{String,Any}("a"=>Dict{String,Any}("cm"=>5.0)))
    fs = Finding[]; summary = solution_check(net,result,fs)
    @test !any(startswith("switch.sw"), get(summary,"missing_result_fields",String[]))
    result["switch"]["sw"]["a"]["cm"] = 11.0
    fs = Finding[]; solution_check(net,result,fs)
    @test any(f->f.code=="E.SOL.THERMAL_VIOLATION" && f.component_id=="sw",fs)
    delete!(result["switch"]["sw"]["a"],"cm")
    result["switch"]["sw"]["a"]["cm_fr"] = 5.0
    fs = Finding[]; summary = solution_check(net,result,fs)
    @test "switch.sw.a.cm" in summary["missing_result_fields"]
end

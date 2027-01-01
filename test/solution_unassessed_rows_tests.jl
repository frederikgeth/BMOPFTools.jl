# "Passed" means "checked": an applicable row that no solution check assessed
# makes the verdict indeterminate and raises `W.SOL.CHECK_UNASSESSED`, one per
# reason. No solver is used. The base case and its closed-form operating point
# are `sr_net` and `sr_result` of `solution_residual_tests.jl`; what a case adds
# to them carries no current at that point, or replaces a part with a closed
# form given beside it, so every result here is a true circuit solution until a
# test falsifies it.

using JSON3
using JSONSchema

# Each witness is (id, reason, checks left open, case and result). Before the
# rule, every one of them had the verdict `checks_passed`, except the line
# without reported currents, which was indeterminate without a Finding.
function _uar_witnesses()
    V = sr_root(); I = SR_P / V
    witnesses = Tuple{String,String,Vector{String},Any,Any}[]
    function witness!(build!, id, reason, checks; switch=false)
        net = sr_net(; switch); result = sr_result(net; switch)
        build!(net, result)
        delete!(result, "provenance")      # the case it names has changed
        push!(witnesses, (id, reason, checks, net, result))
    end
    phasor(v) = Dict{String,Any}("vr" => v, "vi" => 0.0)

    witness!("custom injection", "custom_injection_current_not_reported", ["terminal_kcl"]) do net, result
        result["custom_injection"] = Dict{String,Any}("p" => 0.0, "q" => 0.0)
    end
    # The capacitor has no susceptance the assembly can read, which raises.
    witness!("exception in the nodal balance", "evaluation_error", ["terminal_kcl"]) do net, result
        net["capacitor"] = Dict{String,Any}("c" => Dict{String,Any}("bus" => "load",
            "terminal_map" => ["1", "n"], "configuration" => "UNKNOWN", "q_nom" => [1.0], "v_nom" => 1.0))
    end
    # A 1:1 transformer without leakage, unloaded, on its own bus.
    transformer(; kw...) = merge(Dict{String,Any}("bus_from" => "load", "bus_to" => "sec",
        "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
        "v_nom_from" => 1000.0, "v_nom_to" => 1000.0, "r_series_from" => 0.0, "r_series_to" => 0.0,
        "x_series_from" => 0.0, "x_series_to" => 0.0), Dict{String,Any}(string(k) => v for (k, v) in kw))
    function add_transformer!(net, result, x)
        net["bus"]["sec"] = Dict{String,Any}("terminal_names" => ["1", "n"], "perfectly_grounded_terminals" => ["n"])
        net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}("tx" => x))
        result["bus"]["sec"] = Dict{String,Any}("1" => phasor(V), "n" => phasor(0.0))
        result["ground"]["sec"] = Dict{String,Any}("n" => Dict{String,Any}("cg_r" => 0.0, "cg_i" => 0.0))
        zero_current() = Dict{String,Any}("cr" => 0.0, "ci" => 0.0)
        result["transformer"] = Dict{String,Any}("tx" => Dict{String,Any}(
            "fr" => Dict{String,Any}("1" => zero_current()), "to" => Dict{String,Any}("1" => zero_current())))
    end
    witness!("transformer without leakage impedance", "transformer_needs_ideal_coupling",
             ["terminal_kcl", "transformer_winding_currents"]) do net, result
        add_transformer!(net, result, transformer())
    end
    # A line of zero impedance has no admittance; its end currents are the load current.
    witness!("line of zero impedance", "line_primitive_unavailable", ["line_end_currents"]) do net, result
        net["bus"]["mid"] = Dict{String,Any}("terminal_names" => ["1"])
        net["linecode"]["zero"] = Dict{String,Any}("R_series_1_1" => 0.0, "X_series_1_1" => 0.0)
        net["line"]["l1"]["bus_to"] = "mid"
        net["line"]["l2"] = merge(net["line"]["l1"], Dict{String,Any}("bus_from" => "mid",
            "bus_to" => "load", "linecode" => "zero"))
        result["bus"]["mid"] = Dict{String,Any}("1" => phasor(V))
        result["line"]["l2"] = Dict{String,Any}("1" => Dict{String,Any}(
            "cr_fr" => I, "ci_fr" => 0.0, "cr_to" => -I, "ci_to" => 0.0))
    end
    # Without the nominal voltage of one side there is no turns ratio.
    witness!("transformer record that cannot be read", "transformer_record_unreadable",
             ["terminal_kcl", "transformer_winding_currents"]) do net, result
        add_transformer!(net, result, delete!(transformer(x_series_from=0.1), "v_nom_from"))
    end
    # A value that is no number blocks the rows of its transformer, not every row.
    witness!("transformer with an impedance that is not a number", "transformer_record_unreadable",
             ["terminal_kcl", "transformer_winding_currents"]) do net, result
        add_transformer!(net, result, transformer(x_series_from="x"))
    end
    witness!("load of unknown connection", "unsupported_device_geometry",
             ["device_power", "terminal_kcl"]) do net, result
        net["load"]["ld"]["configuration"] = "ZIGZAG"
    end
    # An open switch without current, to a terminal the bus does not declare.
    witness!("undeclared terminal", "undeclared_terminal", ["terminal_kcl"]) do net, result
        net["switch"] = Dict{String,Any}("s" => Dict{String,Any}("bus_from" => "load", "bus_to" => "load",
            "terminal_map_from" => ["1"], "terminal_map_to" => ["x"], "open_switch" => true))
        result["switch"] = Dict{String,Any}("s" => Dict{String,Any}("1" => Dict{String,Any}("cr" => 0.0, "ci" => 0.0)))
    end
    witness!("switch conductor named on one side", "unpaired_switch_conductor", ["terminal_kcl"];
             switch=true) do net, result
        push!(net["switch"]["s1"]["terminal_map_to"], "n")
    end
    witness!("setpoint entry without a coil", "unmatched_load_setpoint", ["load_setpoints_and_models"]) do net, result
        push!(net["load"]["ld"]["p_nom"], 5e3)
    end
    witness!("unknown load model", "load_model_not_evaluated", ["load_setpoints_and_models"]) do net, result
        merge!(net["load"]["ld"], Dict{String,Any}("model" => "tabulated", "v_nom" => [V]))
    end
    witness!("load setpoint that is not a number", "load_model_not_evaluated", ["load_setpoints_and_models"]) do net, result
        net["load"]["ld"]["p_nom"] = [NaN]
    end
    witness!("voltage-dependent load without v_nom", "missing_load_nominal_voltage",
             ["load_setpoints_and_models"]) do net, result
        net["load"]["ld"]["model"] = "constant_impedance"
    end
    # An idle IBR at the load bus, with the control under test.
    function add_ibr!(net, result; kw...)
        net["ibr"] = Dict{String,Any}("pv" => merge(Dict{String,Any}("bus" => "load",
            "terminal_map" => ["1", "n"], "topology" => "SINGLE_PHASE", "p_min" => [0.0], "p_max" => [1e3],
            "s_max" => [1e3]), Dict{String,Any}(string(k) => v for (k, v) in kw)))
        result["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}("1" => Dict{String,Any}(
            "cri" => 0.0, "cii" => 0.0, "pg" => 0.0, "qg" => 0.0)))
    end
    witness!("invalid constant power factor", "invalid_power_factor", ["load_setpoints_and_models"]) do net, result
        add_ibr!(net, result; control_profile="cp")
        net["control_profile"] = Dict{String,Any}("cp" => Dict{String,Any}(
            "power_factor" => Dict{String,Any}("pf" => 2.0)))
    end
    witness!("invalid minimum power factor", "invalid_minimum_power_factor",
             ["declared_bounds_and_ratings"]) do net, result
        add_ibr!(net, result)
        merge!(net, Dict{String,Any}("extras" => Dict{String,Any}("bmopftools" => Dict{String,Any}(
            "minimum_power_factor" => Dict{String,Any}("schema" => "bmopftools.minimum_power_factor/v1",
                "ibr" => Dict{String,Any}("pv" => Dict{String,Any}("pf_min" => 2.0,
                    "direction" => "generation", "scope" => "per_coil")))))))
    end
    witness!("control profile that does not exist", "unresolved_control_profile",
             ["load_setpoints_and_models"]) do net, result
        add_ibr!(net, result; control_profile="cp")
    end
    witness!("Volt-watt law with three breakpoints", "volt_watt_cap_unavailable",
             ["declared_bounds_and_ratings"]) do net, result
        add_ibr!(net, result; control_profile="cp")
        net["control_profile"] = Dict{String,Any}("cp" => Dict{String,Any}("volt_watt" => Dict{String,Any}(
            "breakpoints" => [900.0, 950.0, 1000.0], "p_limits" => [1.0, 0.5, 0.0],
            "voltage_reference" => "PN_PER_PHASE")))
    end
    witness!("source without an angle", "incomplete_source_setpoint",
             ["source_and_ground_references"]) do net, result
        delete!(net["voltage_source"]["vs"], "v_angle")
    end
    witness!("source of unknown connection", "unsupported_source_configuration",
             ["source_and_ground_references"]) do net, result
        net["voltage_source"]["vs"]["configuration"] = "DELTA"
    end
    # The missing current is evidence of no other check: the line has no rating.
    witness!("line without reported currents", "missing_line_current", ["line_end_currents"]) do net, result
        empty!(result["line"]["l1"]["1"])
    end
    return witnesses
end

_uar_status(report) = report.results[:verdict]["status"]
# An invalid control setting is also an integrity error; the solution checks
# themselves raise none.
_uar_errors(report) = filter(f -> f.section == :solution, errors(report))
_uar_findings(report) = filter(f -> f.code == "W.SOL.CHECK_UNASSESSED", report.findings)

@testset "An unassessed applicable row makes the verdict indeterminate" begin
    @testset "$id" for (id, reason, checks, net, result) in _uar_witnesses()
        report = profile_solution(net, result)
        @test isempty(_uar_errors(report))
        @test _uar_status(report) == "indeterminate"
        @test report.results[:solution]["feasible"] === false
        f = only(_uar_findings(report))
        @test f.severity == WARNING && f.section == :solution
        @test f.detail["reason"] == reason
        @test sort!(collect(keys(f.detail["checks"]))) == checks
        @test f.detail["n_rows"] == sum(c["n_rows"] for c in values(f.detail["checks"]))
        @test report.results[:solution]["unassessed_rows"] == [f.detail]
        for check in checks
            record = sr_check(report, check)
            @test record["outcome"] == "indeterminate"
            @test "W.SOL.CHECK_UNASSESSED" in record["finding_codes"]
            @test check in report.results[:verdict]["coverage"]["partial"]
            @test !isempty(f.detail["checks"][check]["rows"])
        end
    end

    @testset "a line without an impedance" begin
        # Neither the line's own check nor the nodal balance can be evaluated.
        net = sr_net(); net["line"]["l1"]["linecode"] = "absent"
        report = profile_solution(net, sr_result(net))
        @test _uar_status(report) == "indeterminate"
        @test Set(f.detail["reason"] for f in _uar_findings(report)) ==
              Set(["evaluation_error", "line_primitive_unavailable"])
    end

    @testset "a shunt at a terminal its bus does not declare" begin
        net = sr_net()
        net["shunt"] = Dict{String,Any}("s" => Dict{String,Any}("bus" => "load",
            "terminal_map" => ["1", "x"], "G_1_1" => 0.0, "G_2_2" => 1.0, "B_1_1" => 0.0, "B_2_2" => 0.0))
        report = profile_solution(net, sr_result(net))
        @test _uar_status(report) == "indeterminate"
        @test "undeclared_terminal" in [f.detail["reason"] for f in _uar_findings(report)]
    end

    @testset "a line without a bus" begin
        net = sr_net(); delete!(net["line"]["l1"], "bus_to")
        report = profile_solution(net, sr_result(net))
        @test _uar_status(report) == "indeterminate"
        @test sr_check(report, "terminal_kcl")["outcome"] == "indeterminate"
    end

    @testset "a generation cost that cannot be recomputed" begin
        net = sr_net(); result = sr_result(net)
        net["voltage_source"]["vs"]["cost"] = Float64[]
        report = profile_solution(net, result)
        @test _uar_status(report) == "indeterminate"
        # The objective is decided apart from feasibility.
        @test report.results[:verdict]["feasibility"]["status"] == "checks_passed"
        @test only(_uar_findings(report)).detail["reason"] == "unmatched_cost"
        @test sr_check(report, "objective_value")["outcome"] == "indeterminate"
    end

    @testset "a reported objective that is not a number" begin
        net = sr_net(); result = sr_result(net)
        result["objective"] = "unknown"
        report = profile_solution(net, result)
        @test _uar_status(report) == "indeterminate"
        @test only(_uar_findings(report)).detail["reason"] == "unreadable_objective"
        @test sr_check(report, "objective_value")["outcome"] == "indeterminate"
    end

    @testset "a power balance with a term that is not a number" begin
        # The value itself fails the result; the balance is named as unassessed.
        net = sr_net(); result = sr_result(net)
        result["losses"]["p_loss"] = NaN
        report = profile_solution(net, result)
        @test _uar_status(report) == "failed"
        @test only(_uar_findings(report)).detail["reason"] == "undefined_power_balance"
        @test sr_check(report, "aggregate_power_balance")["outcome"] == "indeterminate"
    end

    @testset "the power balance needs the voltage of every shunt (#883)" begin
        # A shunt at the source terminal draws (G + jB) V_s from the source
        # alone, so the rest of the operating point is unchanged and its power is
        # P = G V_s^2 and Q = -B V_s^2.
        G, B = 0.01, -0.002
        P, Q = G * SR_VS^2, -B * SR_VS^2
        function shunted(build! = (net, result) -> nothing)
            net = sr_net(); result = sr_result(net)
            net["shunt"] = Dict{String,Any}("e" => Dict{String,Any}("bus" => "src",
                "terminal_map" => ["1", "n"], "G_1_1" => G, "B_1_1" => B))
            source = result["voltage_source"]["vs"]["1"]
            source["cr"] += G * SR_VS; source["ci"] += B * SR_VS
            source["cm"] = hypot(source["cr"], source["ci"])
            source["ps"] += P; source["qs"] += Q
            # The shunt current returns to the source through the earth of its neutral.
            earth = result["ground"]["src"]["n"]
            earth["cg_r"], earth["cg_i"], earth["cgm"] = source["cr"], source["ci"], source["cm"]
            # The generation cost prices the source's power, shunt included.
            result["objective"] = SR_COST * source["ps"] / 1000
            build!(net, result)
            delete!(result, "provenance")      # the case it names has changed
            return profile_solution(net, result)
        end
        balance(report) = sr_check(report, "aggregate_power_balance")
        # The rows the balance leaves open, by reason.
        open_rows(report) = Dict(f.detail["reason"] => f.detail["checks"]["aggregate_power_balance"]["rows"]
            for f in _uar_findings(report) if haskey(f.detail["checks"], "aggregate_power_balance"))
        function check_open(report, rows)
            s = report.results[:solution]
            @test "E.SOL.POWER_BALANCE" ∉ sr_codes(report)
            @test s["power_balance_assessed"] === false
            @test all(isnan, (s["p_shunt"], s["q_shunt"], s["power_balance_err"], s["q_power_balance_err"]))
            @test open_rows(report) == rows
            @test balance(report)["outcome"] == "indeterminate"
            @test _uar_status(report) == "indeterminate"
            @test occursin("| Shunt dissipation (P) | not assessed (voltage missing) |",
                           sprint(io -> render_solution(report, io)))
        end
        function check_assessed(report, p, q)
            s = report.results[:solution]
            @test s["power_balance_assessed"] === true
            @test s["p_shunt"] ≈ p rtol=RTOL_IDENTITY
            @test s["q_shunt"] ≈ q rtol=RTOL_IDENTITY
            @test balance(report)["outcome"] == "passed"
            @test isempty(open_rows(report))
        end

        # With every voltage the balance closes. The neutral is earthed and the
        # admittance does not reach it.
        report = shunted()
        check_assessed(report, P, Q)
        @test _uar_status(report) == "checks_passed"

        lost = Dict("missing_voltage" => ["shunt 'e' terminal '1'"])
        check_open(shunted((_, result) -> delete!(result["bus"]["src"], "1")), lost)
        check_open(shunted((_, result) -> delete!(result["bus"], "src")), lost)
        # One absent or null part leaves the phasor unknown too.
        check_open(shunted((_, result) -> delete!(result["bus"]["src"]["1"], "vi")), lost)
        check_open(shunted((_, result) -> result["bus"]["src"]["1"]["vr"] = nothing), lost)

        # A true imbalance is still found when the voltage is there.
        report = shunted((_, result) -> result["losses"]["p_loss"] += P)
        @test "E.SOL.POWER_BALANCE" in sr_codes(report)
        @test balance(report)["outcome"] == "failed"

        # No shunt at the bus: the balance does not read that voltage.
        report = shunted((_, result) -> delete!(result["bus"]["load"], "1"))
        check_assessed(report, P, Q)
        @test _uar_status(report) == "indeterminate"      # the voltage is missing for other checks

        # A terminal the admittance does not reach, here without an earth.
        report = shunted() do net, result
            net["bus"]["src"]["terminal_names"] = ["1", "n", "x"]
            net["shunt"]["e"]["terminal_map"] = ["1", "x"]
        end
        check_assessed(report, P, Q)

        # Phase to neutral, G and B between the two: an earthed neutral without a
        # voltage is at earth potential, the same neutral without the earth is not.
        function across!(net)
            merge!(net["shunt"]["e"], Dict{String,Any}("G_1_2" => -G, "G_2_2" => G,
                                                      "B_1_2" => -B, "B_2_2" => B))
        end
        report = shunted() do net, result
            across!(net); delete!(result["bus"]["src"], "n")
        end
        check_assessed(report, P, Q)
        report = shunted() do net, result
            across!(net); delete!(result["bus"]["src"], "n")
            delete!(net["bus"]["src"], "perfectly_grounded_terminals")
        end
        check_open(report, Dict("missing_voltage" => ["shunt 'e' terminal 'n'"]))

        # A terminal that the bus does not declare has no voltage either.
        report = shunted() do net, result
            across!(net); net["shunt"]["e"]["terminal_map"] = ["1", "x"]
        end
        check_open(report, Dict("undeclared_terminal" => ["shunt 'e' terminal 'x'"]))
    end

    @testset "a transformer's core shunt without its voltage" begin
        # The core loss belongs to the transformer, so the aggregate balance does
        # not read it; the transformer's own loss row is open instead of wrong.
        net = from_dss(joinpath(@__DIR__, "data", "pf_comparison", "pf_dy_xfmr.dss"))
        sid, owner = first(BMOPFTools._core_shunt_owners(net))
        shunt = net["shunt"][sid]; labels = string.(shunt["terminal_map"])
        phasor(v) = Dict{String,Any}("vr" => v, "vi" => 0.0)
        bus_res = Dict{String,Any}(t => phasor(SR_VS) for t in labels)
        p, _, unknown = BMOPFTools._shunt_power_into(shunt, bus_res)
        @test isfinite(p) && isempty(unknown)
        delete!(bus_res, labels[1])
        p, q, unknown = BMOPFTools._shunt_power_into(shunt, bus_res)
        @test isnan(p) && isnan(q) && unknown == [labels[1]]

        result = Dict{String,Any}("bus" => Dict{String,Any}(string(shunt["bus"]) => bus_res),
            "transformer" => Dict{String,Any}(owner => Dict{String,Any}(
                "loss" => Dict{String,Any}("p_loss" => 1.0, "q_loss" => 0.0))))
        report = profile_solution(net, result)
        powers = sr_residuals(report, "device_power")
        @test "E.SOL.DEVICE_POWER_RESIDUAL" ∉ sr_codes(report)
        @test any(contains("'$owner' loss"), get(powers["unassessed_rows"], "missing_voltage", String[]))
    end

    @testset "a converter without a reported DC port current" begin
        findings = Finding[]; skipped = Tuple{String,String,String}[]
        net = Dict{String,Any}("dc_bus" => Dict{String,Any}("d" => Dict{String,Any}("terminal_names" => ["p", "m"])),
            "ibr" => Dict{String,Any}("c" => Dict{String,Any}("dc_bus" => "d", "dc_terminal_map" => ["p", "m"])))
        volts(v) = Dict{String,Any}("v_dc" => v)
        result = Dict{String,Any}("dc_bus" => Dict{String,Any}("d" => Dict{String,Any}("p" => volts(800.0), "m" => volts(0.0))),
            "ibr" => Dict{String,Any}("c" => Dict{String,Any}("a" => Dict{String,Any}("pg" => 8e3),
                "dc_port" => Dict{String,Any}("i_dc" => 10.0))))
        skip(row...) = push!(skipped, row)
        BMOPFTools._check_dc_solution(net, result, findings; skip)
        @test isempty(skipped) && isempty(findings)      # 800 V · 10 A = 8 kW
        delete!(result["ibr"]["c"], "dc_port")
        BMOPFTools._check_dc_solution(net, result, findings; skip)
        @test only(skipped)[1:2] == ("dc_network", "missing_dc_port_current")
        # A voltage master whose setpoint is not a number.
        empty!(skipped)
        result["ibr"]["c"]["dc_port"] = Dict{String,Any}("i_dc" => 10.0)
        merge!(net["ibr"]["c"], Dict{String,Any}("dc_control" => "V", "dc_v_set" => 800.0))
        BMOPFTools._check_dc_solution(net, result, findings; skip)
        @test isempty(skipped) && isempty(findings)
        net["ibr"]["c"]["dc_v_set"] = NaN
        BMOPFTools._check_dc_solution(net, result, findings; skip)
        @test only(skipped)[1:2] == ("dc_network", "missing_dc_setpoint")
    end
end

@testset "A falsified current on an unassessed row does not pass" begin
    # The current from earth at the load neutral is falsified to 1 MA. Only the
    # nodal balance reads it: with the balance assessed the result fails, and
    # with the row unassessed no Finding can name the error, so the verdict must
    # not be a pass.
    falsify!(result) = (result["ground"]["load"]["n"] = Dict{String,Any}("cg_r" => 1e6, "cg_i" => 0.0); result)
    net = sr_net()
    @test "E.SOL.KCL_RESIDUAL" in sr_codes(profile_solution(net, falsify!(sr_result(net))))
    for (id, reason, checks, wnet, result) in _uar_witnesses()
        # An undeclared terminal leaves the balance at the load neutral assessed.
        "terminal_kcl" in checks && reason != "undeclared_terminal" || continue
        report = profile_solution(wnet, falsify!(deepcopy(result)))
        @test isempty(_uar_errors(report))
        @test _uar_status(report) == "indeterminate"
    end
    # The current reported through the zero-impedance line, which no row reads.
    _, _, _, wnet, result = only(filter(w -> w[1] == "line of zero impedance", _uar_witnesses()))
    result["line"]["l2"]["1"]["cr_fr"] = 1e6
    @test _uar_status(profile_solution(wnet, result)) == "indeterminate"
end

@testset "A row with nothing to compare leaves the verdict alone" begin
    passes(net, result; kw...) = (r = profile_solution(net, result; kw...);
        _uar_status(r) == "checks_passed" && isempty(_uar_findings(r)) &&
        isempty(r.results[:solution]["unassessed_rows"]))
    net = sr_net()
    @test passes(net, sr_result(net))
    # No custom device is recorded.
    for empty_record in (nothing, Dict{String,Any}())
        result = sr_result(net); result["custom_injection"] = empty_record
        @test passes(net, result)
    end
    # The powers and loss totals are not supplied: derived from the primal
    # point, they would be compared with themselves.
    result = sr_result(net)
    delete!(result, "losses")
    foreach(k -> delete!(result["load"]["ld"]["1"], k), ("pd", "qd"))
    @test passes(net, result)
    device = sr_residuals(profile_solution(net, result), "device_power")
    @test device["unassessed_by_reason"] == Dict("power_not_supplied" => 1)
    @test device["n_unassessed"] == 0
    # No objective value is reported.
    result = sr_result(net); delete!(result, "objective")
    @test passes(net, result)
    # The reader switched the equation checks off; the coverage says so.
    cfg = load_config(); cfg["solution"]["equation_residuals"] = false
    result = sr_result(net); result["custom_injection"] = Dict{String,Any}("p" => 0.0, "q" => 0.0)
    @test passes(net, result; config=cfg)
end

@testset "Unassessed rows: a failed check stays failed" begin
    net = sr_net(); result = sr_result(net; dv=0.5)
    result["custom_injection"] = Dict{String,Any}("p" => 0.0, "q" => 0.0)
    report = profile_solution(net, result)
    @test _uar_status(report) == "failed"
    @test only(_uar_findings(report)).detail["reason"] == "custom_injection_current_not_reported"
end

@testset "Unassessed rows: capped list and serialization" begin
    # Four terminals of the base case and one per added, unconnected bus.
    function islands(n)
        net = sr_net(); result = sr_result(net)
        for k in 1:n
            net["bus"]["b$k"] = Dict{String,Any}("terminal_names" => ["1"])
            result["bus"]["b$k"] = Dict{String,Any}("1" => Dict{String,Any}("vr" => 0.0, "vi" => 0.0))
        end
        result["custom_injection"] = Dict{String,Any}("p" => 0.0, "q" => 0.0)
        net, result
    end
    cap = BMOPFTools._RESIDUAL_WORST_ROWS
    for n in (cap - 4, cap - 3)          # at the cap, and one above it
        entry = only(_uar_findings(profile_solution(islands(n)...))).detail["checks"]["terminal_kcl"]
        @test entry["n_rows"] == n + 4
        @test length(entry["rows"]) == cap && issorted(entry["rows"])
    end

    schema = JSONSchema.Schema(JSON3.read(read(joinpath(@__DIR__, "..", "schemas",
        "execution-response.schema.json"), String), Dict{String,Any}))
    for (_, reason, checks, net, result) in _uar_witnesses()
        response = execute_solution_verification(net, result)
        encoded = JSON3.read(JSON3.write(response), Dict{String,Any})
        @test JSONSchema.validate(schema, encoded) === nothing
        body = encoded["result"]
        @test body["results"]["verdict"]["status"] == "indeterminate"
        f = only(filter(f -> f["code"] == "W.SOL.CHECK_UNASSESSED", body["findings"]))
        @test f["detail"]["reason"] == reason
        @test sort!(collect(keys(f["detail"]["checks"]))) == checks
        @test only(body["results"]["solution"]["unassessed_rows"]) == f["detail"]
    end
    # The exception itself is part of the evidence.
    _, _, _, net, result = only(filter(w -> w[2] == "evaluation_error", _uar_witnesses()))
    @test !isempty(only(_uar_findings(profile_solution(net, result))).detail["checks"]["terminal_kcl"]["error"])
end

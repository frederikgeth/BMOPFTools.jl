using Test, BMOPFTools, JuMP, Ipopt, JSON3

# A constant power factor beside a Volt-watt cap, the smoothing width of the
# power flow, and the solution checks of the Volt-var law and of the DC link
# (#525). Expected values are written out here from the laws: one coil on a
# stiff source, so the monitored voltage is the source magnitude.

const _PFW_S = 5000.0
# Solver residual on a kW-scale unit, as in the other droop tests [W, var].
const _PFW_ATOL = 1e-2

_pfw_soft(z, ε) = max(z, 0.0) + ε * log1p(exp(-abs(z) / ε))
# Cap with breakpoints 253 and 260 V, falling from 1 to 0.2 of the rating.
function _pfw_cap(U, rel)
    ε = rel * (253 + 260) / 2
    _PFW_S * (1 - 0.8 / 7 * (_pfw_soft(U - 253, ε) - _pfw_soft(U - 260, ε)))
end
# AS/NZS-shaped Volt-var curve on the rating.
function _pfw_var(U, rel)
    ε = rel * (207 + 220 + 240 + 258) / 4
    _PFW_S * (0.44 - 0.44 / 13 * (_pfw_soft(U - 207, ε) - _pfw_soft(U - 220, ε)) -
                     0.6 / 18 * (_pfw_soft(U - 240, ε) - _pfw_soft(U - 258, ε)))
end

_pfw_watt_law() = Dict{String,Any}("breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0])
_pfw_var_law() = Dict{String,Any}("breakpoints" => [207.0, 220.0, 240.0, 258.0],
                                  "q_limits" => [-0.6, 0.44])

function _pfw_net(U, profile; p=nothing)
    Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => Dict{String,Any}(
            "terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a"], "v_magnitude" => [U], "v_angle" => [0.0])),
        "ibr" => Dict{String,Any}("pv" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a", "n"], "topology" => "SINGLE_PHASE", "prime_mover" => "PV",
            "s_max" => [_PFW_S], "p_min" => [something(p, 0.0)],
            "p_max" => [something(p, _PFW_S)], "control_profile" => "c")),
        "control_profile" => Dict{String,Any}("c" => profile))
end

# At the source bus the current in phase with the voltage is the active power.
_pfw_max(net; kw...) = solve_opf(net; solver_options=SOLVER_TIGHT_HINGE,
    (model_hook!)=ctx -> @objective(ctx.model, Max, ctx.vars[:cri][("pv", 1)]), kw...)
_pfw_check(net, res) = (f = Finding[]; (solution_check(net, res, f), f))
_pfw_codes(findings) = Set(f.code for f in findings if f.severity == ERROR)
_pfw_copy(res) = JSON3.read(JSON3.write(res), Dict{String,Any})

@testset "Power factor with Volt-watt, and checks of the laws (#525)" begin
    @testset "maximum output on the cap and on the power-factor line" begin
        for pf in (0.9, -0.9), U in (240.0, 254.0, 256.5, 263.0), per_unit in (false, true)
            net = _pfw_net(U, Dict{String,Any}("power_factor" => Dict{String,Any}("pf" => pf),
                                               "volt_watt" => _pfw_watt_law()))
            findings = Finding[]
            BMOPFTools.integrity_check(net, findings)
            @test isempty(_pfw_codes(findings))
            res = _pfw_max(net; per_unit)
            @test res["termination_status"] in SOLVED_STATUSES
            # The rating leaves |pf|·S on the line; the cap may be tighter.
            expected = min(_pfw_cap(U, 2e-3), abs(pf) * _PFW_S)
            row = res["ibr"]["pv"]["a"]
            @test isapprox(row["pg"], expected; atol=_PFW_ATOL)
            @test isapprox(row["qg"], -expected * sqrt(1 - pf^2) / pf; atol=_PFW_ATOL)
            out, found = _pfw_check(net, res)
            @test isempty(_pfw_codes(found))
            # The cap is assessed although a power factor is present.
            @test only(out["controller_compliance"])["modeled_cap_feasibility"] == "passed"
        end
        # A result above the cap, still on the power-factor line, fails.
        net = _pfw_net(263.0, Dict{String,Any}("power_factor" => Dict{String,Any}("pf" => 1.0),
                                               "volt_watt" => _pfw_watt_law()))
        bad = _pfw_copy(_pfw_max(net))
        bad["ibr"]["pv"]["a"]["pg"] = 2000.0       # the cap is 1000 W
        _, found = _pfw_check(net, bad)
        @test any(f -> f.code == "E.SOL.IBR_VIOLATION", found)
        @test !any(f -> f.code == "E.SOL.IBR_PF_DEVIATION", found)
    end

    @testset "power flow: a setpoint below and above the cap" begin
        profile() = Dict{String,Any}("power_factor" => Dict{String,Any}("pf" => 0.95),
                                     "volt_watt" => _pfw_watt_law())
        res = solve_pf(_pfw_net(256.5, profile(); p=2500.0); solver_options=SOLVER_TIGHT_HINGE)
        @test res["termination_status"] in SOLVED_STATUSES
        @test isapprox(res["ibr"]["pv"]["a"]["qg"], -2500 * sqrt(1 - 0.95^2) / 0.95; atol=_PFW_ATOL)
        # The cap at 256.5 V is 3000 W.
        res = solve_pf(_pfw_net(256.5, profile(); p=3500.0))
        @test !(res["termination_status"] in SOLVED_STATUSES)
    end

    @testset "the smoothing width of the power flow" begin
        net = _pfw_net(240.0, Dict{String,Any}("volt_var" => _pfw_var_law()); p=1000.0)
        reactive(; kw...) = solve_pf(net; solver_options=SOLVER_TIGHT_HINGE,
                                     kw...)["ibr"]["pv"]["a"]["qg"]
        # 240 V is a breakpoint, where the curve gives 0 var and the smoothing
        # error is largest.
        default = reactive()
        @test isapprox(default, _pfw_var(240.0, 2e-3); atol=_PFW_ATOL)
        for rel in (2e-4, 1e-2), per_unit in (false, true)
            @test isapprox(reactive(; volt_var_watt_eps=rel, per_unit), _pfw_var(240.0, rel);
                           atol=_PFW_ATOL)
        end
        @test abs(reactive(volt_var_watt_eps=2e-4)) < abs(default) / 5
        @test_throws ArgumentError solve_pf(net; volt_var_watt_eps=0.0)
    end

    @testset "the Volt-var law is checked after the solve" begin
        net = _pfw_net(249.0, Dict{String,Any}("volt_var" => _pfw_var_law()); p=1000.0)
        res = solve_pf(net; solver_options=SOLVER_TIGHT_HINGE)
        out, found = _pfw_check(net, res)
        row = only(out["volt_var_compliance"])
        @test row["status"] == "passed" && row["law"] == "modeled"
        # Halfway between 240 and 258 V: -0.3 of the rating.
        @test isapprox(row["exact_q_var"], -0.3 * _PFW_S; rtol=RTOL_IDENTITY)
        @test isapprox(row["modeled_q_var"], _pfw_var(249.0, 2e-3); atol=_PFW_ATOL)
        @test isempty(_pfw_codes(found))
        @test only(_pfw_check(net, _pfw_copy(res))[1]["volt_var_compliance"]) == row

        # The tolerance is 1e-3 of the rating, 5 var, on either side.
        for (shift, fails) in ((4.9, false), (5.1, true), (-4.9, false), (-5.1, true))
            moved = _pfw_copy(res)
            moved["ibr"]["pv"]["a"]["qg"] += shift
            out, found = _pfw_check(net, moved)
            @test any(f -> f.code == "E.SOL.IBR_VOLT_VAR_DEVIATION", found) == fails
            @test only(out["volt_var_compliance"])["status"] == (fails ? "failed" : "passed")
        end

        # Without a record the result is held to the declared curve.
        bare = _pfw_copy(res)
        delete!(bare, "modeled_volt_var")
        bare["ibr"]["pv"]["a"]["qg"] = -0.3 * _PFW_S
        row = only(_pfw_check(net, bare)[1]["volt_var_compliance"])
        @test row["law"] == "declared" && row["status"] == "passed"
        @test row["modeled_q_var"] === nothing
        bare["ibr"]["pv"]["a"]["qg"] = 0.0
        @test "E.SOL.IBR_VOLT_VAR_DEVIATION" in _pfw_codes(_pfw_check(net, bare)[2])

        # A voltage that is missing leaves the law unassessed, not passed.
        blind = _pfw_copy(res)
        delete!(blind["bus"]["b"], "a")
        out, _ = _pfw_check(net, blind)
        @test isempty(out["volt_var_compliance"])
        @test any(e -> e["reason"] == "volt_var_law_unavailable", out["unassessed_rows"])

        # A relaxed law is reported as such.
        ranged = _pfw_net(249.0, Dict{String,Any}("volt_var" => _pfw_var_law()))
        merge!(ranged["bus"]["b"], Dict{String,Any}("vpn_min" => [207.0], "vpn_max" => [258.0]))
        res = solve_opf(ranged; droop_encoding=:convex_hull, solver_options=SOLVER_TIGHT)
        out, found = _pfw_check(ranged, res)
        @test only(out["volt_var_compliance"])["status"] == "relaxation"
        @test !("E.SOL.IBR_VOLT_VAR_DEVIATION" in _pfw_codes(found))
    end

    @testset "the DC-link range is checked after the solve" begin
        net = _pfw_net(240.0, Dict{String,Any}())
        delete!(net, "control_profile")
        delete!(net["ibr"]["pv"], "control_profile")
        merge!(net["ibr"]["pv"], Dict{String,Any}("dc_link_coupled" => true,
            "p_dc_min" => 0.0, "p_dc_max" => 3000.0, "q_min" => [0.0], "q_max" => [0.0]))
        res = _pfw_max(net)
        @test isapprox(res["ibr"]["pv"]["a"]["pg"], 3000.0; atol=_PFW_ATOL)
        link(net) = filter(f -> get(f.detail, "field", nothing) == "p_dc", _pfw_check(net, res)[2])
        @test isempty(link(net))
        net["ibr"]["pv"]["p_dc_max"] = 2900.0
        hit = only(link(net))
        @test hit.code == "E.SOL.IBR_VIOLATION" && hit.severity == ERROR
        @test isapprox(hit.detail["value"], 3000.0; atol=_PFW_ATOL) && hit.detail["hi"] == 2900.0
        net["ibr"]["pv"]["p_dc_min"] = 3100.0
        net["ibr"]["pv"]["p_dc_max"] = 4000.0
        @test only(link(net)).detail["lo"] == 3100.0
        # A DC bus sets the balance, and the range has no effect.
        net["ibr"]["pv"]["dc_bus"] = "d"
        @test isempty(link(net))
    end
end

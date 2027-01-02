using Test, BMOPFTools, JuMP, Ipopt

# What the solvers leave on the setpoint of a load does not grow with the load: on
# the default 1 MVA base, Ipopt's tolerance of 1e-8 is 0.01 W. Each case is solved
# with the default options, as an OPF and as a power flow, and then checked against
# a case whose setpoint is a few percent different.

@testset "solved setpoint of a $P W load" for (P, Vn) in ((5.0, 230.0), (5e3, 230.0), (5e6, 6350.0))
    R = 0.02 * Vn^2 / P           # a voltage drop of about 2 %
    case(p) = parse_bmopf("""
    {"bus":{
        "s":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"s","terminal_map":["1"],"v_magnitude":[$Vn],"v_angle":[0.0]}},
     "linecode":{"lc":{"R_series_1_1":$R,"X_series_1_1":0.0}},
     "line":{"l":{"bus_from":"s","bus_to":"b","terminal_map_from":["1"],"terminal_map_to":["1"],
         "linecode":"lc","length":1.0}},
     "load":{"ld":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
         "p_nom":[$p],"q_nom":[0.0]}}}"""; from_string=true)
    status(net, result) = profile_solution(net, result).results[:verdict]["status"]
    for solve in (solve_opf, solve_pf), per_unit in (true, false)
        result = solve(case(P); optimizer=optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0), per_unit)
        @test status(case(P), result) == "checks_passed"
        for factor in (0.97, 1.03)
            @test status(case(factor * P), result) == (P < 10 ? "indeterminate" : "failed")
        end
    end
end

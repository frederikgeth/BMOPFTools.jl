using Test, BMOPFTools, JuMP, Ipopt, JSON3

"""
Relative agreement of a reported coil apparent power with its closed form. The
solves use `SOLVER_TIGHT` (1e-11 constraint violation), and the closed forms
below are exact for the ideal or excitation-free coils they describe, so 1e-8
leaves room for the solver while catching any wrong voltage or current in the
reported product.
"""
const COIL_LOADING_RTOL = 1e-8

_solved(r) = r["termination_status"] in SOLVED_STATUSES

@testset "PF reports transformer loading instead of capping it" begin
    # One coil of an ideal 1:1 bank carries a 40 kW constant-impedance load at
    # exactly 230 V, so its apparent power is 40 kVA in closed form, above its
    # 100 kVA / 3 share of the nameplate.
    net=BMOPFTools._deep_convert(Dict{String,Any}(
        "bus"=>Dict(b=>Dict("terminal_names"=>["a","b","c","n"],"perfectly_grounded_terminals"=>["n"]) for b in ("f","t")),
        "voltage_source"=>Dict("s"=>Dict("bus"=>"f","terminal_map"=>["a","b","c"],"v_magnitude"=>fill(230.,3),"v_angle"=>[0.,-2pi/3,2pi/3])),
        "transformer"=>Dict("single_phase"=>Dict("tx"=>Dict("bus_from"=>"f","bus_to"=>"t",
            "terminal_map_from"=>["a","b","c","n"],"terminal_map_to"=>["a","b","c","n"],
            "v_nom_from"=>230.,"v_nom_to"=>230.,"s_rating"=>100000.))),
        "load"=>Dict("d"=>Dict("bus"=>"t","terminal_map"=>["a","n"],"configuration"=>"SINGLE_PHASE",
            "model"=>"constant_impedance","v_nom"=>[230.],"p_nom"=>[40000.],"q_nom"=>[0.]))))
    for per_unit in (false,true)
        result=solve_pf(net;optimizer=Ipopt.Optimizer,per_unit,solver_options=SOLVER_TIGHT)
        @test _solved(result)
        coil=result["transformer"]["tx"]["fr"]["1"]
        @test isapprox(coil["s"],40000.;rtol=COIL_LOADING_RTOL)
        @test isapprox(coil["s_max"],100000/3;rtol=RTOL_IDENTITY)
        @test net["transformer"]["single_phase"]["tx"]["s_rating"]==100000.
        findings=Finding[];solution_check(net,result,findings)
        overload=[f for f in findings if f.code=="E.SOL.THERMAL_VIOLATION"]
        @test length(overload)==1
        @test only(overload).detail["s_max"]≈100000/3
        # The OPF still imposes the nameplate: the same load cannot be served,
        # while one inside the share can.
        @test solve_opf(net;optimizer=Ipopt.Optimizer,per_unit,
            solver_options=SOLVER_TIGHT)["termination_status"]=="LOCALLY_INFEASIBLE"
        light=deepcopy(net);light["load"]["d"]["p_nom"]=[30000.]
        @test _solved(solve_opf(light;optimizer=Ipopt.Optimizer,per_unit,solver_options=SOLVER_TIGHT))
    end
end

@testset "PF drops n_winding current limits and reports winding loading" begin
    # A 1:1 single-phase two-winding unit with a 10 A winding limit carries a
    # 2.3 kW load at 230 V (10 A): solve_pf ignores i_max, and the OPF keeps it.
    net=BMOPFTools._deep_convert(Dict{String,Any}(
        "bus"=>Dict(b=>Dict("terminal_names"=>["a","n"],"perfectly_grounded_terminals"=>["n"]) for b in ("f","t")),
        "voltage_source"=>Dict("s"=>Dict("bus"=>"f","terminal_map"=>["a"],"v_magnitude"=>[230.],"v_angle"=>[0.])),
        "transformer"=>Dict("n_winding"=>Dict("tx"=>Dict(
            "windings"=>[Dict("bus"=>b,"configuration"=>"WYE","terminal_map"=>["a","n"],"v_nom"=>230.,
                "r_winding"=>0.0,"i_max"=>8.0,"s_max"=>2000.) for b in ("f","t")],
            "x_sc"=>Dict("1_2"=>1e-6)))),
        "load"=>Dict("d"=>Dict("bus"=>"t","terminal_map"=>["a","n"],"configuration"=>"SINGLE_PHASE",
            "model"=>"constant_impedance","v_nom"=>[230.],"p_nom"=>[2300.],"q_nom"=>[0.]))))
    for per_unit in (false,true)
        result=solve_pf(net;optimizer=Ipopt.Optimizer,per_unit,solver_options=SOLVER_TIGHT)
        @test _solved(result)
        w2=result["transformer"]["tx"]["w2"]["1"]
        @test w2["s_max"]≈2000.
        @test w2["s"]>2000.
        findings=Finding[];solution_check(net,result,findings)
        @test any(f->f.code=="E.SOL.THERMAL_VIOLATION",findings)
        @test !_solved(solve_opf(net;optimizer=Ipopt.Optimizer,per_unit,solver_options=SOLVER_TIGHT))
    end
end

@testset "center-tap half windings carry half the nameplate" begin
    ct=JSON3.read(read(joinpath(@__DIR__,"data","transformer_interoperability","center_tap.json"),String),Dict{String,Any})
    loads=ct["load"]
    for per_unit in (false,true)
        result=solve_pf(ct;optimizer=Ipopt.Optimizer,per_unit,solver_options=SOLVER_TIGHT)
        @test _solved(result)
        t=result["transformer"]["tx"]
        # With no excitation branch, each leg coil carries exactly its load,
        # so its coil power is the load's apparent power.
        for (leg,id) in (("1","l1"),("3","l2"))
            expected=hypot(loads[id]["p_nom"][1],loads[id]["q_nom"][1])
            @test isapprox(t["to"][leg]["s"],expected;rtol=COIL_LOADING_RTOL)
            @test isapprox(t["to"][leg]["s_max"],ct["transformer"]["center_tap"]["tx"]["s_rating"]/2;rtol=RTOL_IDENTITY)
        end
        @test isapprox(t["fr"]["1"]["s_max"],ct["transformer"]["center_tap"]["tx"]["s_rating"];rtol=RTOL_IDENTITY)
    end
    # Binding bracket: one leg loaded to 45 % of the nameplate is served, to
    # 55 % is not, although the HV coil (about 55 % plus losses) stays inside
    # its whole-nameplate cap.
    S=ct["transformer"]["center_tap"]["tx"]["s_rating"]
    for (share,ok) in ((0.45,true),(0.55,false)), per_unit in (false,true)
        case=deepcopy(ct)
        delete!(case["load"],"l2")
        case["load"]["l1"]["p_nom"]=[share*S];case["load"]["l1"]["q_nom"]=[0.0]
        r=solve_opf(case;optimizer=Ipopt.Optimizer,per_unit,solver_options=SOLVER_TIGHT)
        @test _solved(r)==ok
        ok && @test r["transformer"]["tx"]["fr"]["1"]["s"]<S
    end
end

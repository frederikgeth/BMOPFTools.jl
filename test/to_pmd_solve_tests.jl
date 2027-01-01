# Power flow of a `to_pmd` export in PowerModelsDistribution (PMD).
#
# PMD reads only the exported dictionary, so these tests fail when a field
# means something else in PMD than in BMOPF. The delta-wye case is compared with
# OpenDSS, on a deck written from the same nameplate. The other connections are
# compared with `solve_pf`, which has its own OpenDSS comparisons.
# Requires opendss_oracle_helpers.jl (included by runtests.jl before this file).

# `import`, not `using`: PMD exports hundreds of names.
import PowerModelsDistribution as PMD
using Ipopt, JuMP

"""
Complete a `to_pmd` export for PMD's `transform_data_model`: its enums, and the
fields it requires that the export leaves out. Every value added here is the
neutral one (no grounding, no loss, unit tap), so a wrong exported value is not hidden.
"""
function _pmd_native(exported)
    enums = Dict(string(e) => e for T in (PMD.ConnConfig, PMD.LoadModel, PMD.Status, PMD.Dispatchable)
                 for e in instances(T))
    native(x) = x
    native(x::String) = get(enums, x, x)
    native(x::Vector) = map(native, x)
    native(x::Dict) = Dict{String,Any}(k => native(v) for (k, v) in x)
    eng = native(exported)
    eng["data_model"] = PMD.ENGINEERING
    for bus in values(eng["bus"]), key in ("grounded", "rg", "xg")
        get!(bus, key, key == "grounded" ? Int[] : Float64[])
    end
    for source in values(eng["voltage_source"])   # PMD reads a source as wye, neutral last
        push!(source["connections"], 4)
    end
    for (id, t) in eng["transformer"]
        coils = [c == PMD.DELTA ? length(m) : length(m) - 1
                 for (c, m) in zip(t["configuration"], t["connections"])]
        get!(t, "source_id", "transformer.$id")
        get!(t, "noloadloss", 0.0); get!(t, "cmag", 0.0)
        get!(t, "tm_set", ones.(coils)); get!(t, "tm_fix", fill.(true, coils))
    end
    for (id, l) in eng["load"]
        get!(l, "source_id", "load.$id")
        # Read by the transform, without effect, for a constant-power load.
        l["model"] == PMD.POWER && get!(l, "vm_nom", 1.0)
    end
    return eng
end

"""
Ipopt options for PMD's per-unit model. 1e-8 per unit is far below the relative
voltage tolerance of the comparison, `ORACLE_PF_RTOL`.
"""
const PMD_IPOPT_OPTIONS = ("tol" => 1e-8, "constr_viol_tol" => 1e-8, "print_level" => 0)

"""
Fix at zero the series-current variables that PMD 0.16 creates and then loses. It makes
`csr` and `csi` once per direction of a branch but stores them per branch, so half
of them are in no constraint. Nothing determines their value, which makes Ipopt's
linear system singular: depending on rounding, a solve could then stop at
`ALMOST_LOCALLY_SOLVED`. The variables that PMD uses stay free.
"""
function _fix_unused_series_currents!(pm)
    for key in (:csr, :csi)
        used = Set(Iterators.flatten(values(PMD.var(pm, key))))
        created = filter(v -> startswith(JuMP.name(v), "0_$(key)_"), JuMP.all_variables(pm.model))
        foreach(v -> JuMP.fix(v, 0.0; force=true), filter(!in(used), created))
    end
end

"""
Node voltages `"bus.terminal" => V` (phases a, b, c as 1, 2, 3) of PMD's
four-wire model. Without generators, limits or costs the OPF has one operating
point, the power flow. PMD's native power-flow solver is not used: it has no delta
winding next to an explicit neutral.
"""
function _pmd_volts(net; modify! = identity)
    eng = _pmd_native(to_pmd(net))
    modify!(eng)
    math = PMD.transform_data_model(eng; kron_reduce=false, phase_project=false,
        eng2math_passthrough=Dict("load" => ["alpha", "beta"]))
    # PMD's own start-voltage routine fails on a three-terminal delta bus.
    for bus in values(math["bus"])
        start = [grounded || t == 4 ? 0.0im : cis(-2pi / 3 * (t - 1))
                 for (t, grounded) in zip(bus["terminals"], bus["grounded"])]
        bus["vr_start"], bus["vi_start"] = real.(start), imag.(start)
    end
    for gen in values(math["gen"])
        gen["cost"] = [0.0, 0.0]
    end
    model = PMD.instantiate_mc_model(math, PMD.IVRENPowerModel, PMD.build_mc_opf)
    _fix_unused_series_currents!(model)
    result = PMD.optimize_model!(model;
        optimizer=JuMP.optimizer_with_attributes(Ipopt.Optimizer, PMD_IPOPT_OPTIONS...))
    @test string(result["termination_status"]) in SOLVED_STATUSES
    bus = PMD.transform_solution(result["solution"], math; make_si=true)["bus"]
    return Dict{String,ComplexF64}("$id.$t" => complex(b["vr"][k], b["vi"][k])
        for (id, b) in bus for (k, t) in enumerate(eng["bus"][id]["terminals"]) if t != 4)
end

# `solve_pf` voltages under the same names.
function _pf_volts_numbered(net)
    res = solve_pf(net)
    @test string(res["termination_status"]) in SOLVED_STATUSES
    number = Dict("a" => 1, "b" => 2, "c" => 3)
    return Dict{String,ComplexF64}("$id.$(number[t])" => complex(v["vr"], v["vi"])
        for (id, b) in res["bus"] for (t, v) in b if haskey(number, t))
end

_same_volts(V, W) = keys(V) == keys(W) &&
    all(isapprox(V[k], W[k]; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL) for k in keys(V))

function _pmd_case(kind, unit, loads; lv=["a", "b", "c", "n"], lv_grounded="n", v_source=11e3 / sqrt(3))
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "hv" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                                     "perfectly_grounded_terminals" => ["n"]),
            "lv" => Dict{String,Any}("terminal_names" => lv,
                                     "perfectly_grounded_terminals" => [lv_grounded])),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "hv",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(v_source, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "transformer" => Dict{String,Any}(kind => Dict{String,Any}("t" => merge(
            Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv", "s_rating" => 5e5), unit))),
        "load" => loads)
end

@testset "delta-wye export solved by PMD, against OpenDSS" begin
    # Unbalanced loads at a source voltage of 0.9 pu, so that the load models
    # draw different power. Nameplate: 1 % resistance per winding, 4 %
    # reactance, 0.3 % core loss, 1.5 % magnetizing current.
    S, v_to, pu, kw = 5e5, 415.0, 0.9, [140.0, 60.0, 100.0]
    deck(spelling) = """
        Clear
        Set DefaultBaseFreq=50
        New Circuit.dy basekv=11 pu=$pu phases=3 bus1=hv.1.2.3 model=ideal
        New Transformer.t phases=3 windings=2
        ~ wdg=1 bus=hv.1.2.3 conn=delta kv=11 kva=500 %r=1
        ~ wdg=2 bus=lv.1.2.3.0 conn=wye kv=0.415 kva=500 %r=1
        ~ xhl=4 %noloadloss=0.3 %imag=1.5
        """ * join("New Load.l$k bus1=lv.$k.0 phases=1 kv=0.24 kw=$(kw[k]) kvar=$(kw[k] / 2) " *
                   "$spelling Vminpu=0 Vmaxpu=2\n" for k in 1:3) * """
        Set VoltageBases=[11, 0.415]
        CalcVoltageBases
        Set Tolerance=1e-8
        Set MaxIterations=100
        Solve
        """
    unit = Dict{String,Any}("terminal_map_from" => ["a", "b", "c"],
        "terminal_map_to" => ["a", "b", "c", "n"], "v_nom_from" => 11e3, "v_nom_to" => v_to,
        "r_series_to" => 0.02 * v_to^2 / S, "x_series_to" => 0.04 * v_to^2 / S,
        "g_no_load" => 0.003 * 3S / v_to^2, "b_no_load" => -0.015 * 3S / v_to^2)
    case(law) = _pmd_case("delta_wye", unit, Dict{String,Any}("l$k" => merge(Dict{String,Any}(
        "bus" => "lv", "terminal_map" => [("a", "b", "c")[k], "n"], "configuration" => "SINGLE_PHASE",
        "p_nom" => [1e3 * kw[k]], "q_nom" => [500 * kw[k]], "v_nom" => 240.0), law) for k in 1:3);
        v_source=pu * 11e3 / sqrt(3))

    laws = ["model=1" => Dict{String,Any}("model" => "constant_power"),
        "model=2" => Dict{String,Any}("model" => "constant_impedance"),
        "model=5" => Dict{String,Any}("model" => "constant_current"),
        "model=8 ZIPV=(0.2 0.3 0.5 0.6 0.1 0.3 0)" => Dict{String,Any}("model" => "zip",
            "alpha_z" => 0.2, "alpha_i" => 0.3, "alpha_p" => 0.5,
            "beta_z" => 0.6, "beta_i" => 0.1, "beta_p" => 0.3),
        "model=4 CVRwatts=0.8 CVRvars=3" => Dict{String,Any}("model" => "exponential",
            "gamma_p" => 0.8, "gamma_q" => 3.0)]
    reference = mktempdir() do dir
        map(laws) do (spelling, _)
            path = joinpath(dir, "dy.dss")
            write(path, deck(spelling))
            _ods_volts(path)
        end
    end
    for (k, (spelling, law)) in enumerate(laws)
        @testset "$(law["model"])" begin
            volts = _pmd_volts(case(law))
            @test _same_volts(volts, reference[k])
            # The comparison separates the load models from constant power.
            k == 1 || @test !_same_volts(volts, reference[1])
        end
    end

    # The comparison rejects the line-to-neutral reading of a wye `vm_nom`, and
    # the vector group that PMD gives to phases listed in their natural order.
    wye_ln!(eng) = eng["transformer"]["t"]["vm_nom"][2] /= sqrt(3)
    natural!(eng) = (t = eng["transformer"]["t"]; t["connections"][2] = [1, 2, 3, 4]; t["polarity"] = [1, 1])
    for modify! in (wye_ln!, natural!)
        @test !_same_volts(_pmd_volts(case(laws[1][2]); modify!), reference[1])
    end
end

@testset "other winding connections solved by PMD, against solve_pf" begin
    phases, wye = ["a", "b", "c"], ["a", "b", "c", "n"]
    load(tm, configuration, n) = Dict{String,Any}("l" => Dict{String,Any}("bus" => "lv",
        "terminal_map" => tm, "configuration" => configuration,
        "p_nom" => [1e5, 4e4, 7e4][1:n], "q_nom" => [3e4, 2e4, 1e4][1:n]))
    # Impedance on both windings and a core branch that moves the voltage.
    unit(from, to, v_from, v_to) = Dict{String,Any}("terminal_map_from" => from, "terminal_map_to" => to,
        "v_nom_from" => v_from, "v_nom_to" => v_to, "r_series_from" => 2.0, "x_series_from" => 5.0,
        "r_series_to" => 0.003, "x_series_to" => 0.008, "g_no_load" => 0.05, "b_no_load" => -0.2)
    cases = (
        "wye-delta" => _pmd_case("wye_delta", unit(wye, phases, 11e3, 400.0),
            load(phases, "DELTA", 3); lv=phases, lv_grounded="c"),
        "delta-wye, both windings" => _pmd_case("delta_wye", unit(phases, wye, 11e3, 400.0),
            load(wye, "WYE", 3)),
        "delta-wye, tap" => _pmd_case("delta_wye",
            merge(unit(phases, wye, 11e3, 400.0), Dict{String,Any}("tap" => 1.05)), load(wye, "WYE", 3)),
        "one coil, phase to neutral" => _pmd_case("single_phase",
            unit(["a", "n"], ["a", "n"], 6350.0, 230.0), load(["a", "n"], "SINGLE_PHASE", 1);
            lv=["a", "n"]),
        "one coil, phase to phase" => _pmd_case("single_phase",
            unit(["a", "b"], ["a", "n"], 11e3, 230.0), load(["a", "n"], "SINGLE_PHASE", 1);
            lv=["a", "n"]),
        "two coils" => _pmd_case("single_phase", unit(["a", "b", "n"], ["a", "b", "n"], 11e3, 400.0),
            load(["a", "b", "n"], "WYE", 2); lv=["a", "b", "n"]),
        "three coils" => _pmd_case("single_phase", unit(wye, wye, 11e3, 400.0), load(wye, "WYE", 3)))
    for (name, net) in cases
        @testset "$name" begin
            @test _same_volts(_pmd_volts(net), _pf_volts_numbered(net))
        end
    end
end

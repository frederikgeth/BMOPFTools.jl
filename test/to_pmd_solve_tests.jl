# Power flow of a `to_pmd` export in PowerModelsDistribution (PMD).
#
# PMD reads only the exported dictionary, so these tests fail when a field
# means something else in PMD than in BMOPF. The delta-wye case is compared with
# OpenDSS, on a deck written from the same nameplate, and so are the decks of
# data/pf_comparison that PMD can solve. Most other connections are
# compared with `solve_pf`, which has its own OpenDSS comparisons.
# Requires opendss_oracle_helpers.jl (included by runtests.jl before this file).

# `import`, not `using`: PMD exports hundreds of names.
import PowerModelsDistribution as PMD
using Ipopt, JuMP

"""
Replace the enumeration strings of a `to_pmd` export with PMD's enums. Nothing else
is added, so these tests also show that the export has every field PMD requires.
"""
function _pmd_native(exported)
    enums = Dict(string(e) => e for T in (PMD.ConnConfig, PMD.LoadModel, PMD.Status, PMD.Dispatchable)
                 for e in instances(T))
    native(x) = x
    native(x::String) = get(enums, x, x)
    native(x::Vector) = map(native, x)
    native(x::Dict) = Dict{String,Any}(k => native(v) for (k, v) in x)
    return merge(native(exported), Dict{String,Any}("data_model" => PMD.ENGINEERING))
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
Node voltages `"bus.terminal" => V` (phases a, b, c as 1, 2, 3, and a neutral that
is not grounded as 4) of PMD's four-wire model. Without generators, limits or costs the OPF has one operating
point, the power flow. PMD's native power-flow solver is not used: it has no delta
winding next to an explicit neutral. With `kron_reduce`, the default of PMD's
transform, PMD eliminates the neutral and the three-phase model is solved.
"""
function _pmd_volts(net; kw...)
    eng, solution, _ = _pmd_solve(net; kw...)
    return _pmd_bus_volts(eng, solution)
end

_pmd_bus_volts(eng, solution) = Dict{String,ComplexF64}("$id.$t" => complex(b["vr"][k], b["vi"][k])
    for (id, b) in solution["bus"]
    for (k, t) in enumerate(filter(in(eng["bus"][id]["terminals"]), _solved_terminals(eng, id, b)))
    if t < 4 || !(t in eng["bus"][id]["grounded"]))

# The terminals of a solved bus: after Kron reduction the neutral is gone.
_solved_terminals(eng, id, b) = (ts = eng["bus"][id]["terminals"]; length(b["vr"]) < length(ts) ? filter(!=(4), ts) : ts)

"""
The export of `net` after `modify!`, PMD's optimal operating point in SI units, and
PMD's own model. `costs` gives the cost per unit of power of a voltage source and of a
generator.
"""
function _pmd_solve(net; modify! = identity, kron_reduce=false, costs=(0.0, 0.0),
                    formulation=kron_reduce ? PMD.IVRUPowerModel : PMD.IVRENPowerModel)
    eng = _pmd_native(to_pmd(net))
    modify!(eng)
    math = PMD.transform_data_model(eng; kron_reduce, phase_project=false,
        eng2math_passthrough=Dict("load" => ["alpha", "beta"]))
    # PMD's own start-voltage routine fails on a three-terminal delta bus.
    for bus in values(math["bus"])
        start = [grounded || t >= 4 ? 0.0im : cis(-2pi / 3 * (t - 1))
                 for (t, grounded) in zip(bus["terminals"], bus["grounded"])]
        bus["vr_start"], bus["vi_start"] = real.(start), imag.(start)
    end
    for gen in values(math["gen"])
        gen["cost"] = [startswith(gen["source_id"], "voltage_source") ? costs[1] : costs[2], 0.0]
    end
    model = PMD.instantiate_mc_model(math, formulation, PMD.build_mc_opf)
    _fix_unused_series_currents!(model)
    result = PMD.optimize_model!(model;
        optimizer=JuMP.optimizer_with_attributes(Ipopt.Optimizer, PMD_IPOPT_OPTIONS...))
    @test string(result["termination_status"]) in SOLVED_STATUSES
    return eng, PMD.transform_solution(result["solution"], math; make_si=true), math
end

# `solve_pf` voltages under the same names.
function _pf_volts_numbered(net)
    res = solve_pf(net)
    @test string(res["termination_status"]) in SOLVED_STATUSES
    number = Dict("a" => 1, "b" => 2, "c" => 3, "n" => 4)
    sources = Set(vs["bus"] for vs in values(net["voltage_source"]))   # their neutral is grounded
    grounded(id) = id in sources || "n" in get(net["bus"][id], "perfectly_grounded_terminals", [])
    return Dict{String,ComplexF64}("$id.$(number[t])" => complex(v["vr"], v["vi"])
        for (id, b) in res["bus"] for (t, v) in b if haskey(number, t) && (t != "n" || !grounded(id)))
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

# A cable long enough for its charging current to move the voltages by far more than
# the comparison tolerance. Per meter: ohm, ohm at 50 Hz, and nF between the conductors.
const _CABLE_R = [3.2e-4 5e-5 5e-5 5e-5; 5e-5 3.2e-4 5e-5 5e-5; 5e-5 5e-5 3.2e-4 5e-5; 5e-5 5e-5 5e-5 5e-4]
const _CABLE_X = [3.5e-4 2e-4 1.8e-4 1.7e-4; 2e-4 3.6e-4 2e-4 1.8e-4; 1.8e-4 2e-4 3.5e-4 2e-4; 1.7e-4 1.8e-4 2e-4 4e-4]
const _CABLE_C = [0.40 -0.05 -0.04 -0.03; -0.05 0.42 -0.05 -0.04; -0.04 -0.05 0.40 -0.05; -0.03 -0.04 -0.05 0.30]
const _CABLE_M = 30e3

_pattern(pairs...) = Dict{String,Any}("$(prefix)_$(i)_$(j)" => M[i, j]
    for (prefix, M) in pairs for i in axes(M, 1), j in axes(M, 2))

# An 11 kV source, one line to bus "r", and a wye load there; `n` conductors.
function _pmd_line_case(line, n; frequency, extra=Dict{String,Any}(), kw=[300.0, 100.0, 200.0])
    terminals = ["a", "b", "c", "n"][1:n]
    load = n == 4 ? Dict{String,Any}("configuration" => "WYE") : Dict{String,Any}("configuration" => "DELTA")
    merge(Dict{String,Any}(
        "meta" => Dict{String,Any}("frequency" => frequency),
        "bus" => Dict{String,Any}(id => Dict{String,Any}("terminal_names" => terminals) for id in ("s", "r")),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(11e3 / sqrt(3), 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "line" => Dict{String,Any}("l" => merge(Dict{String,Any}("bus_from" => "s", "bus_to" => "r",
            "terminal_map_from" => terminals, "terminal_map_to" => terminals), line)),
        "load" => Dict{String,Any}("d" => merge(load, Dict{String,Any}("bus" => "r",
            "terminal_map" => terminals, "p_nom" => 1e3 .* kw, "q_nom" => 300 .* kw)))), extra)
end

@testset "line charging in an export solved by PMD, against OpenDSS" begin
    kw = [300.0, 100.0, 200.0]
    dss(M) = join((join(M[i, 1:i], " ") for i in 1:4), " | ")
    for f in (50, 60)
        # The same cable at both frequencies: the capacitance stays, B and X follow f.
        X, B = _CABLE_X .* (f / 50), 2pi * f * 1e-9 .* _CABLE_C
        deck = """
            Clear
            Set DefaultBaseFreq=$f
            New Circuit.c basekv=11 pu=1 phases=3 bus1=s.1.2.3 model=ideal
            New Linecode.cable nphases=4 basefreq=$f units=m rmatrix=($(dss(_CABLE_R))) xmatrix=($(dss(X))) cmatrix=($(dss(_CABLE_C)))
            New Line.l bus1=s.1.2.3.0 bus2=r.1.2.3.4 phases=4 linecode=cable length=$_CABLE_M units=m
            """ * join("New Load.d$k bus1=r.$k.4 phases=1 kv=6.35 kw=$(kw[k]) kvar=$(0.3kw[k]) model=1 Vminpu=0 Vmaxpu=2\n" for k in 1:3) * """
            Set VoltageBases=[11]
            CalcVoltageBases
            Set Tolerance=1e-8
            Set MaxIterations=100
            Solve
            """
        reference = mktempdir() do dir
            path = joinpath(dir, "cable.dss")
            write(path, deck)
            _ods_volts(path)
        end
        net = _pmd_line_case(Dict{String,Any}("linecode" => "cable", "length" => _CABLE_M), 4; frequency=f, kw,
            extra=Dict{String,Any}("linecode" => Dict{String,Any}("cable" => _pattern("R_series" => _CABLE_R,
                "X_series" => X, "B_from" => B ./ 2, "B_to" => B ./ 2))))
        @testset "$f Hz" begin
            @test _same_volts(_pmd_volts(net), reference)
            # Negative controls: susceptance left in siemens, the other frequency, and
            # the two frequencies against each other.
            siemens!(eng) = foreach(k -> eng["linecode"]["cable"][k] = B ./ 2, ("b_fr", "b_to"))
            other!(eng) = eng["settings"]["base_frequency"] = 110.0 - f
            for modify! in (siemens!, other!)
                @test !_same_volts(_pmd_volts(net; modify!), reference)
            end
        end
    end
end

@testset "line shunts and fields PMD requires, against solve_pf" begin
    f = 60
    B = 2pi * f * 1e-9 .* _CABLE_C
    G = 0.2 .* B                     # a dielectric loss large enough to see
    R, X = _CABLE_R, _CABLE_X .* (f / 50)
    # The shunt sits mostly at one end, so that exchanging the ends would show.
    code = _pattern("R_series" => R, "X_series" => X, "G_from" => 0.2G, "G_to" => 0.8G,
        "B_from" => 0.3B, "B_to" => 0.7B)
    total = Dict{String,Any}(k => v * _CABLE_M for (k, v) in code)
    coded(extra=Dict{String,Any}()) = _pmd_line_case(Dict{String,Any}("linecode" => "cable", "length" => _CABLE_M), 4;
        frequency=f, extra=merge(Dict{String,Any}("linecode" => Dict{String,Any}("cable" => code)), extra))
    inline = _pmd_line_case(total, 4; frequency=f)
    wire3 = _pmd_line_case(_pattern("R_series" => R[1:3, 1:3] .* _CABLE_M, "X_series" => X[1:3, 1:3] .* _CABLE_M,
        "B_to" => B[1:3, 1:3] .* _CABLE_M), 3; frequency=f)
    reordered = coded()
    reordered["bus"]["s"]["terminal_names"] = ["n", "c", "a", "b"]
    ideal_unit = _pmd_case("single_phase", Dict{String,Any}("terminal_map_from" => ["a", "n"],
            "terminal_map_to" => ["a", "n"], "v_nom_from" => 6350.0, "v_nom_to" => 230.0),
        Dict{String,Any}("l" => Dict{String,Any}("bus" => "lv", "terminal_map" => ["a", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [1e5], "q_nom" => [3e4])); lv=["a", "n"])
    cases = (
        "linecode, unequal ends, with conductance" => coded(),
        "inline totals" => inline,
        "three wires, source without a neutral" => wire3,
        "source bus listing its terminals in another order" => reordered,
        "shunt with a conductance only" => coded(Dict{String,Any}("shunt" => Dict{String,Any}("g" =>
            Dict{String,Any}("bus" => "r", "terminal_map" => ["n"], "G_1_1" => 0.05)))),
        "transformer without impedance" => ideal_unit)
    for (name, net) in cases
        @testset "$name" begin
            @test _same_volts(_pmd_volts(net), _pf_volts_numbered(net))
        end
    end
    # PMD's default transform eliminates the neutral, as if every bus grounded it. It
    # reduces resistance and reactance separately, which is exact only without series
    # coupling to the neutral, so this line has none.
    grounded = coded()
    for (key, _) in code
        startswith(key, r"[RX]_series") && endswith(key, r"4_[123]|[123]_4") &&
            (grounded["linecode"]["cable"] = merge(grounded["linecode"]["cable"], Dict{String,Any}(key => 0.0)))
    end
    grounded["bus"]["r"]["perfectly_grounded_terminals"] = ["n"]
    @test _same_volts(_pmd_volts(grounded; kron_reduce=true), _pf_volts_numbered(grounded))
    reference = _pf_volts_numbered(inline)
    swap!(eng) = (l = eng["line"]["l"]; (l["b_fr"], l["b_to"]) = (l["b_to"], l["b_fr"]))
    lossless!(eng) = foreach(k -> eng["line"]["l"][k] .= 0, ("g_fr", "g_to"))
    for modify! in (swap!, lossless!)
        @test !_same_volts(_pmd_volts(inline; modify!), reference)
    end
end

# Every node of the OpenDSS reference, except that `volts` may leave out a neutral at 0 V.
_matches_opendss(volts, reference) = all(reference) do (node, v)
    haskey(volts, node) ? isapprox(volts[node], v; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL) :
        isapprox(v, 0; atol=ORACLE_PF_ATOL_V)
end

# Negative control: join the grounded return, terminal 5, to the neutral of its bus.
function _merge_returns!(eng)
    joined(t::Int) = t == 5 ? 4 : t
    joined(t::Vector) = map(joined, t)
    for table in values(eng), element in (table isa Dict ? values(table) : ())
        element isa Dict || continue
        for key in ("connections", "f_connections", "t_connections")
            haskey(element, key) && (element[key] = joined(element[key]))
        end
    end
    for bus in values(eng["bus"])
        5 in bus["terminals"] || continue
        filter!(!=(5), bus["terminals"])
        bus["grounded"], bus["rg"], bus["xg"] = [4], [0.0], [0.0]
    end
end

# Decks of data/pf_comparison whose PMD solution is not compared, and why.
const _PMD_DECKS_NOT_COMPARED = merge(
    Dict("pf_$name.dss" => "ibr" for name in ("pv_1ph", "pv_4leg")),
    # The common-mode voltage behind the two regulators is set by equal
    # constant-power loads alone. Their currents sum to zero at two finite voltages and
    # again as the voltage grows without limit, so the deck has no unique solution, and
    # OpenDSS does not converge on it. The next test set gives it impedance loads.
    Dict("pf_open_delta_reg.dss" => "several solutions"))

@testset "imported decks solved by PMD, against OpenDSS" begin
    decks = filter(endswith(".dss"), readdir(joinpath(@__DIR__, "data", "pf_comparison"); join=true))
    @test issubset(keys(_PMD_DECKS_NOT_COMPARED), basename.(decks))
    @testset "$(basename(deck))" for deck in decks
        net = from_dss(deck)
        reason = get(_PMD_DECKS_NOT_COMPARED, basename(deck), nothing)
        if reason === nothing
            @test _matches_opendss(_pmd_volts(net), _ods_volts(deck))
        elseif reason == "ibr"
            @test !isempty(net["ibr"])
            exported = @test_logs (:warn, r"skipping 1 element\(s\) of table 'ibr' \(pv\)") match_mode = :any to_pmd(net)
            @test !haskey(exported, "ibr")
        else
            @test Set(keys(to_pmd(net)["transformer"])) == Set(["reg1", "reg2"])
        end
    end
end

@testset "grounded return, neutral grounding and open delta, against OpenDSS" begin
    solve_deck(text) = mktempdir() do dir
        path = joinpath(dir, "deck.dss")
        write(path, text)
        (from_dss(path), _ods_volts(path))
    end
    # Load e returns through earth, so the neutral n carries its current through the
    # internal grounding of the transformer and is at about 17 V, next to n_ref at 0 V.
    net, reference = solve_deck("""
        Clear
        Set DefaultBaseFreq=50
        New Circuit.c basekv=11 pu=1 phases=3 bus1=hv.1.2.3 model=ideal
        New Transformer.t phases=3 windings=2
        ~ wdg=1 bus=hv.1.2.3 conn=delta kv=11 kva=500 %r=1
        ~ wdg=2 bus=lv.1.2.3.4 conn=wye kv=0.415 kva=500 %r=1 rneut=0.05 xneut=0.03
        ~ xhl=4 %noloadloss=0 %imag=0
        New Load.e bus1=lv.1.0 phases=1 kv=0.24 kw=60 kvar=20 model=1 Vminpu=0 Vmaxpu=2
        New Load.f bus1=lv.2.4 phases=1 kv=0.24 kw=40 kvar=10 model=1 Vminpu=0 Vmaxpu=2
        Set VoltageBases=[11, 0.415]
        CalcVoltageBases
        Set Tolerance=1e-8
        Set MaxIterations=100
        Solve
        """)
    @test net["bus"]["lv"]["terminal_names"] == ["a", "b", "c", "n", "n_ref"]
    @test _matches_opendss(_pmd_volts(net), reference)
    @test !_matches_opendss(_pmd_volts(net; modify! = _merge_returns!), reference)
    other_impedance!(eng) = eng["shunt"]["t_neutral_to"]["gs"] .*= 2
    @test !_matches_opendss(_pmd_volts(net; modify! = other_impedance!), reference)
    # PMD's default Kron reduction knows terminals 1 to 4 only.
    @test_throws AssertionError PMD.transform_data_model(_pmd_native(to_pmd(net)))

    # The open-delta deck with loads that leave one solution.
    deck = read(joinpath(@__DIR__, "data", "pf_comparison", "pf_open_delta_reg.dss"), String)
    net, reference = solve_deck(replace(deck, "model=1" => "model=2"))
    @test all(l -> l["model"] == "constant_impedance", values(net["load"]))
    @test _matches_opendss(_pmd_volts(net), reference)
end

# A 50 kVA split-phase unit at a 6.35 kV phase, with a different reactance for each pair
# of windings, unequal resistances, a tap on winding 1 and a core branch, and an earthed
# center. `winding2` and `winding1` add to a line of the deck.
_split_phase_deck(; winding1="", winding2="", earth="New Reactor.g bus1=lv.4 bus2=lv.0 R=0.1 X=0 phases=1") = """
    Clear
    Set DefaultBaseFreq=50
    New Circuit.c basekv=11 pu=1 phases=3 bus1=hv.1.2.3 model=ideal
    New Transformer.t phases=1 windings=3
    ~ wdg=1 bus=hv.2.0 conn=wye kv=6.35 kva=50 %r=0.6 $winding1
    ~ wdg=2 bus=lv.1.4 conn=wye kv=0.12 kva=50 %r=1.2 $winding2
    ~ wdg=3 bus=lv.4.2 conn=wye kv=0.12 kva=50 %r=0.9
    ~ XHL=2 XHT=3 XLT=1.5 %noloadloss=4 %imag=2.5
    New Load.a bus1=lv.1.4 phases=1 kv=0.12 kw=15 kvar=4 model=1 Vminpu=0 Vmaxpu=2
    New Load.b bus1=lv.2.4 phases=1 kv=0.12 kw=5 kvar=3 model=1 Vminpu=0 Vmaxpu=2
    New Load.ab bus1=lv.1.2 phases=1 kv=0.24 kw=10 kvar=3 model=1 Vminpu=0 Vmaxpu=2
    $earth
    Set VoltageBases=[11, 0.24]
    CalcVoltageBases
    Set Tolerance=1e-9
    Set MaxIterations=100
    Solve
    """

_imported(text) = mktempdir() do dir
    path = joinpath(dir, "deck.dss")
    write(path, text)
    (from_dss(path), _ods_volts(path))
end

@testset "split-phase unit in both spellings, against OpenDSS" begin
    net, reference = _imported(_split_phase_deck(; winding1="tap=1.05"))
    # The same unit written from the nameplate, so that `from_dss` is not part of the
    # test and the core branch is a field of the unit. Ohms on 6350 V and on 120 V.
    zh, zl = 6350.0^2 / 50e3, 120.0^2 / 50e3
    core = Dict{String,Any}("s_rating" => 50e3, "g_no_load" => 0.04 / zl, "b_no_load" => -0.025 / zl)
    center_tap = merge(core, Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
        "terminal_map_from" => ["b", "n_ref"], "terminal_map_to" => ["a", "n", "b"],
        "v_nom_from" => 6350.0, "v_nom_to" => 120.0, "tap" => 1.05,
        "r_series_from" => 0.006zh, "r_series_to" => 0.012zl, "r_series_to_2" => 0.009zl,
        # The star of 2, 3 and 1.5 %.
        "x_series_from" => 0.0175zh, "x_series_to" => 0.0025zl, "x_series_to_2" => 0.0125zl))
    winding(bus, map, v, r, extra...) = Dict{String,Any}("bus" => bus, "terminal_map" => map,
        "configuration" => "WYE", "v_nom" => v, "r_winding" => r, extra...)
    windings = merge(core, Dict{String,Any}(
        "windings" => [winding("hv", ["b", "n_ref"], 6350.0, 0.006zh, "tap_ratio" => 1.05),
            winding("lv", ["a", "n"], 120.0, 0.012zl), winding("lv", ["n", "b"], 120.0, 0.009zl)],
        "x_sc" => Dict{String,Any}("1_2" => 0.02zh, "1_3" => 0.03zh, "2_3" => 0.015zh)))
    bare = merge(net, Dict{String,Any}("shunt" => filter(!startswith("powerio_core") ∘ first, net["shunt"])))
    @test length(bare["shunt"]) == length(net["shunt"]) - 1
    spelled(subtype, unit) = merge(bare, Dict{String,Any}("transformer" => Dict{String,Any}(subtype => Dict{String,Any}("t" => unit))))
    @test _matches_opendss(_pmd_volts(net), reference)
    for (subtype, unit) in ("center_tap" => center_tap, "n_winding" => windings)
        @test _matches_opendss(_pmd_volts(spelled(subtype, unit)), reference)
    end

    # Negative controls: each changes one field of the export.
    unit!(f!) = eng -> f!(eng["transformer"]["t"])
    controls = (
        "two reactances exchanged" => t -> t["xsc"] = t["xsc"][[1, 3, 2]],
        "resistances of the halves exchanged" => t -> t["rw"] = t["rw"][[1, 3, 2]],
        "no tap" => t -> t["tm_set"][1] = [1.0],
        "no core loss" => t -> t["noloadloss"] = 0.0,
        "no magnetizing current" => t -> t["cmag"] = 0.0)
    for (name, change!) in controls
        @testset "$name" begin
            @test !_matches_opendss(_pmd_volts(spelled("center_tap", center_tap); modify! = unit!(change!)), reference)
        end
    end

    # The center grounded inside the unit only, with a load to earth.
    net, reference = _imported(_split_phase_deck(; winding2="rneut=0.2 xneut=0.1",
        earth="New Load.e bus1=lv.1.0 phases=1 kv=0.12 kw=3 kvar=0 model=1 Vminpu=0 Vmaxpu=2"))
    @test _matches_opendss(_pmd_volts(net), reference)
    double!(eng) = eng["shunt"]["t_neutral_to"]["gs"] .*= 2
    @test !_matches_opendss(_pmd_volts(net; modify! = double!), reference)

    # PMD's default transform eliminates the neutral, which is solidly grounded here.
    solid = replace(_split_phase_deck(; earth=""), "lv.1.4" => "lv.1.0", "lv.4.2" => "lv.0.2", "lv.2.4" => "lv.2.0",
        r"New Load\.ab.*" => "")
    net, reference = _imported(solid)
    @test _matches_opendss(_pmd_volts(net; kron_reduce=true), reference)
    unreversed!(eng) = eng["transformer"]["t"]["polarity"][3] *= -1
    for kron_reduce in (true, false)
        @test !_matches_opendss(_pmd_volts(net; kron_reduce, modify! = unreversed!), reference)
    end
end

@testset "three-winding connections, against OpenDSS" begin
    # Unbalanced loads on windings 2 and 3, a reactance per pair, and a core branch. A wye
    # winding is earthed through 0.5 ohm, and a delta one has a weak path to earth.
    deck(connections; xht=7, tap=1.0) = """
        Clear
        Set DefaultBaseFreq=50
        New Circuit.c basekv=11 pu=1 phases=3 bus1=hv.1.2.3 model=ideal
        New Transformer.t phases=3 windings=3
        """ * join(map(zip(1:3, ("hv", "mv", "lv"), connections, (11, 0.415, 0.24), (500, 500, 300), (0.5, 0.7, 1.1))) do (w, bus, c, kv, kva, r)
            "~ wdg=$w bus=$bus.1.2.3$(c == "delta" ? "" : w == 1 ? ".0" : ".4") conn=$c kv=$kv kva=$kva %r=$r tap=$(w == 2 ? tap : 1)\n"
        end) * "~ XHL=4 XHT=$xht XLT=2 %noloadloss=0.6 %imag=2.5\n" *
        join(map(zip(("mv", "lv"), connections[2:3], (0.415, 0.24))) do (bus, c, kv)
            join("New Load.$bus$k bus1=$bus.$k.$(c == "delta" ? k % 3 + 1 : 4) phases=1 kv=$(c == "delta" ? kv : kv / sqrt(3)) " *
                 "kw=$((60, 20, 40)[k]) kvar=$((20, 10, 5)[k]) model=1 Vminpu=0 Vmaxpu=2\n" for k in 1:3) *
            (c == "delta" ? "New Reactor.g$bus bus1=$bus.1.2.3 bus2=$bus.0.0.0 R=1000 X=0 phases=3\n" :
                            "New Reactor.g$bus bus1=$bus.4 bus2=$bus.0 R=0.5 X=0 phases=1\n")
        end) * """
        Set VoltageBases=[11, 0.415, 0.24]
        CalcVoltageBases
        Set Tolerance=1e-9
        Set MaxIterations=100
        Solve
        """
    # Both delta rotations, a delta in every position, a tap, and reactances whose
    # star has an arm of zero (XHT = XHL + XLT) or a negative one.
    rolls = Set{Int}()
    for (name, text) in ("delta-wye-delta" => deck(("delta", "wye", "delta")),
            "wye-delta-wye" => deck(("wye", "delta", "wye")),
            "delta-delta-wye, tap on winding 2" => deck(("delta", "delta", "wye"); tap=1.05),
            "wye-wye-wye, zero star arm" => deck(("wye", "wye", "wye"); xht=6),
            "wye-wye-delta, negative star arm" => deck(("wye", "wye", "delta"); xht=8))
        @testset "$name" begin
            net, reference = _imported(text)
            union!(rolls, [w["delta_roll"] for w in net["transformer"]["n_winding"]["t"]["windings"] if haskey(w, "delta_roll")])
            @test _matches_opendss(_pmd_volts(net), reference)
        end
    end

    @test rolls == Set([-1, 1])

    net, reference = _imported(deck(("delta", "wye", "delta")))
    unit = net["transformer"]["n_winding"]["t"]
    # The core branch as a field of the unit: per cent of 500 kVA over three coils of 415/√3 V.
    filter!(!startswith("powerio_core") ∘ first, net["shunt"])
    unit["g_no_load"], unit["b_no_load"] = (0.006, -0.025) .* 500e3 ./ 415.0^2
    @test _matches_opendss(_pmd_volts(net), reference)
    controls = (
        "natural order of winding 1" => t -> (t["connections"][1] = [1, 2, 3]; t["polarity"][1] *= -1),
        "natural order of winding 1, polarity kept" => t -> t["connections"][1] = [1, 2, 3],
        "winding 3 reversed" => t -> t["polarity"][3] *= -1,
        "two reactances exchanged" => t -> t["xsc"] = t["xsc"][[2, 1, 3]],
        "line-to-neutral voltage of winding 2" => t -> t["vm_nom"][2] /= sqrt(3),
        "core branch per coil" => t -> (t["noloadloss"] *= 3; t["cmag"] *= 3))
    for (name, change!) in controls
        @testset "$name" begin
            @test !_matches_opendss(_pmd_volts(net; modify! = eng -> change!(eng["transformer"]["t"])), reference)
        end
    end
end

"""
A unit behind a line, as a BMOPF network and as an OpenDSS deck. The voltage drop of the
line makes the current of the core branch visible at both buses, also for an ideal unit.
`dss` lists the OpenDSS transformers, `coils` the nodes of each core coil with its
voltage, and `loads` the nodes, terminals and voltage of each load at bus "lv".
`core` is the power of the branch of one coil at that voltage. OpenDSS gets it as a
constant-impedance load, which states the sign and the position independently of both programs'
transformer models.
"""
function _core_branch_case(subtype, unit, dss; coils, loads, core, lv, lv_grounded)
    R, X, kw = 5.0, 10.0, [60.0, 25.0, 40.0]
    abc = ["a", "b", "c"]
    line = Dict{String,Any}("bus_from" => "s", "bus_to" => "hv", "terminal_map_from" => abc, "terminal_map_to" => abc)
    merge!(line, _pattern("R_series" => R * (1:3 .== (1:3)'), "X_series" => X * (1:3 .== (1:3)')))
    net = _pmd_case(subtype, unit, Dict{String,Any}("l$k" => Dict{String,Any}("bus" => "lv",
            "terminal_map" => map, "configuration" => "SINGLE_PHASE", "p_nom" => [1e3 * kw[k]],
            "q_nom" => [300 * kw[k]]) for (k, (_, map, _)) in enumerate(loads)); lv, lv_grounded)
    net["bus"]["s"] = deepcopy(net["bus"]["hv"])
    net["voltage_source"]["vs"]["bus"] = "s"
    net["line"] = Dict{String,Any}("f" => line)
    net["meta"] = Dict{String,Any}("frequency" => 50.0)
    fixed(name, nodes, v, p, q, model) = "New Load.$name bus1=$nodes phases=1 kv=$(v / 1e3) " *
        "kw=$(p / 1e3) kvar=$(q / 1e3) model=$model Vminpu=0 Vmaxpu=2"
    reference = mktempdir() do dir
        path = joinpath(dir, "core.dss")
        write(path, """
            Clear
            Set DefaultBaseFreq=50
            New Circuit.c basekv=11 pu=1 phases=3 bus1=s.1.2.3 model=ideal
            New Line.f bus1=s.1.2.3 bus2=hv.1.2.3 phases=3 r1=$R r0=$R x1=$X x0=$X c1=0 c0=0 length=1
            $(join(dss, "\n"))
            $(join((fixed("core$k", nodes, v, core..., 2) for (k, (nodes, v)) in enumerate(coils)), "\n"))
            $(join((fixed("l$k", nodes, v, 1e3 * kw[k], 300 * kw[k], 1) for (k, (nodes, _, v)) in enumerate(loads)), "\n"))
            Set VoltageBases=[11, 0.4]
            CalcVoltageBases
            Set Tolerance=1e-9
            Set MaxIterations=100
            Solve
            """)
        _ods_volts(path)
    end
    return net, reference
end

@testset "sign, side and presence of the core branch, against OpenDSS" begin
    S, H, L = 5e5, 11e3, 400.0
    h, l = H / sqrt(3), L / sqrt(3)
    abc, abcn = ["a", "b", "c"], ["a", "b", "c", "n"]
    # OpenDSS has no transformer without impedance. This one's voltage drop is below the
    # tolerance of the comparison by a factor of a hundred.
    nearly_ideal = 1e-4
    windings(list) = join(("~ wdg=$w bus=$bus conn=$conn kv=$(v / 1e3) kva=$(kva / 1e3) %r=$r"
        for (w, (bus, conn, v, kva, r)) in enumerate(list)), "\n")
    # Two windings with 1 % resistance each and 4 % reactance, which all sits at the to side.
    function two(name, phases, from, to; kva=S, ideal)
        r, x = ideal ? (nearly_ideal, nearly_ideal) : (1.0, 4.0)
        "New Transformer.$name phases=$phases windings=2\n" *
            windings([(from..., kva, r), (to..., kva, r)]) * "\n~ xhl=$x %noloadloss=0 %imag=0"
    end
    # `zf` and `zt` are the impedance bases of the two sides, as BMOPF states the impedance.
    unit(from, to, vf, vt, zf, zt; ideal, extra...) = merge(Dict{String,Any}("terminal_map_from" => from,
            "terminal_map_to" => to, "v_nom_from" => vf, "v_nom_to" => vt),
        ideal ? Dict{String,Any}() : Dict{String,Any}("r_series_from" => 0.01zf, "r_series_to" => 0.01zt, "x_series_to" => 0.04zt),
        Dict{String,Any}(String(k) => v for (k, v) in extra))
    wye_loads = [("lv.$k.0", [abc[k], "n"], l) for k in 1:3]
    one_load = [("lv.1.0", ["a", "n"], 230.0)]
    # Each case: subtype, unit, OpenDSS units, core coils, loads, terminals of "lv", the
    # grounded one, and the number of coils whose sum the unit's core branch states.
    cases = (
        "wye-delta" => ideal -> ("wye_delta", unit(abcn, abc, H, L, H^2 / S, L^2 / S; ideal),
            [two("t", 3, ("hv.1.2.3.0", "wye", H), ("lv.1.2.0", "delta", L); ideal)],
            [("lv.1.2", L), ("lv.2.0", L), ("lv.0.1", L)],
            [("lv.1.2", ["a", "b"], L), ("lv.2.0", ["b", "c"], L), ("lv.0.1", ["c", "a"], L)], abc, "c", 3),
        "delta-wye" => ideal -> ("delta_wye", unit(abc, abcn, H, L, H^2 / S, L^2 / S; ideal),
            [two("t", 3, ("hv.1.2.3", "delta", H), ("lv.1.2.3.0", "wye", L); ideal)],
            [("lv.$k.0", l) for k in 1:3], wye_loads, abcn, "n", 3),
        "one coil, phase to neutral" => ideal -> ("single_phase",
            unit(["a", "n"], ["a", "n"], h, 230.0, h^2 / S, 230.0^2 / S; ideal),
            [two("t", 1, ("hv.1.0", "wye", h), ("lv.1.0", "wye", 230.0); ideal)],
            [("lv.1.0", 230.0)], one_load, ["a", "n"], "n", 1),
        "one coil, phase to phase, tap" => ideal -> ("single_phase",
            unit(["a", "b"], ["a", "n"], H, 230.0, H^2 / S, 230.0^2 / S; ideal, tap=1.05),
            [replace(two("t", 1, ("hv.1.2", "wye", H), ("lv.1.0", "wye", 230.0); ideal), "wdg=1" => "wdg=1 tap=1.05")],
            [("lv.1.0", 230.0)], one_load, ["a", "n"], "n", 1),
        "two coils" => ideal -> ("single_phase",
            # Half the rating at 1/√3 of the voltage per coil.
            unit(["a", "b", "n"], ["a", "b", "n"], H, L, 2h^2 / S, 2l^2 / S; ideal),
            [two("t$k", 1, ("hv.$k.0", "wye", h), ("lv.$k.0", "wye", l); kva=S / 2, ideal) for k in 1:2],
            [("lv.$k.0", l) for k in 1:2], wye_loads[1:2], ["a", "b", "n"], "n", 2),
        "three coils" => ideal -> ("single_phase", unit(abcn, abcn, H, L, H^2 / S, L^2 / S; ideal),
            [two("t", 3, ("hv.1.2.3.0", "wye", H), ("lv.1.2.3.0", "wye", L); ideal)],
            [("lv.$k.0", l) for k in 1:3], wye_loads, abcn, "n", 3),
        # A regulator states its core branch at the from side.
        "regulator" => ideal -> ("single_phase_autotransformer",
            unit(["a", "n"], ["a", "n"], h, h, h^2 / S, h^2 / S; ideal),
            [two("t", 1, ("hv.1.0", "wye", h), ("lv.1.0", "wye", h); ideal)],
            [("hv.1.0", h)], [("lv.1.0", ["a", "n"], h)], ["a", "n"], "n", 1))
    for (name, spec) in cases, ideal in (false, true), capacitive in (false, true)
        subtype, unit_data, dss, coils, loads, lv, lv_grounded, summed = spec(ideal)
        @testset "$name, $(ideal ? "ideal" : "with impedance"), $(capacitive ? "capacitive" : "inductive")" begin
            p, q = 15e3, capacitive ? -60e3 : 60e3
            v = last(first(coils))
            unit_data["g_no_load"], unit_data["b_no_load"] = summed * p / v^2, -summed * q / v^2
            net, reference = _core_branch_case(subtype, unit_data, dss; coils, loads, core=(p, q), lv, lv_grounded)
            @test _matches_opendss(_pmd_volts(net), reference)
            # The comparison sees the sign: the reactive power at the opposite sign is far off.
            net["transformer"][subtype]["t"]["b_no_load"] *= -1
            @test !_matches_opendss(_pmd_volts(net), reference)
        end
    end
end

# The coils of a wye side without a neutral in its map return to earth, which is node 0 in
# the deck. PMD takes the last connection of a wye as the return.
@testset "wye side without a neutral terminal, or with the neutral not last, against OpenDSS" begin
    S, H, L = 5e5, 11e3, 400.0
    h, l = H / sqrt(3), L / sqrt(3)
    abc, abcn, nabc = ["a", "b", "c"], ["a", "b", "c", "n"], ["n", "a", "b", "c"]
    # 1 % resistance in each winding, and 4 % reactance stated at the to side.
    unit(from, to, vf, vt; extra...) = merge(Dict{String,Any}("terminal_map_from" => from, "terminal_map_to" => to,
            "v_nom_from" => vf, "v_nom_to" => vt, "r_series_from" => 0.01vf^2 / S,
            "r_series_to" => 0.01vt^2 / S, "x_series_to" => 0.04vt^2 / S),
        Dict{String,Any}(String(k) => v for (k, v) in extra))
    deck(phases, (from, vf), (to, vt); tap=1) = ["New Transformer.t phases=$phases windings=2",
        "~ wdg=1 bus=$from kv=$(vf / 1e3) kva=$(S / 1e3) %r=1 tap=$tap",
        "~ wdg=2 bus=$to kv=$(vt / 1e3) kva=$(S / 1e3) %r=1", "~ xhl=4 %noloadloss=0 %imag=0"]
    wye, earth = "hv.1.2.3.0 conn=wye", "lv.1.2.3.0 conn=wye"
    yy, yd = deck(3, (wye, H), (earth, L)), deck(3, (wye, H), ("lv.1.2.0 conn=delta", L))
    dy = deck(3, ("hv.1.2.3 conn=delta", H), (earth, L); tap=1.05)
    to_neutral = [("lv.$k.0", [abc[k], "n"], l) for k in 1:3]
    to_phase = [("lv.1.2", ["a", "b"], L), ("lv.2.0", ["b", "c"], L), ("lv.0.1", ["c", "a"], L)]
    wye_coils, delta_coils = [(nodes, l) for (nodes, _, _) in to_neutral], [(nodes, L) for (nodes, _, _) in to_phase]
    winding(bus, v) = Dict{String,Any}("bus" => bus, "terminal_map" => abc, "configuration" => "WYE",
        "v_nom" => v, "r_winding" => 0.03v^2 / S)
    listed = Dict{String,Any}("windings" => [winding("hv", h), winding("lv", l)], "x_sc" => Dict{String,Any}("1_2" => 0.12h^2 / S))
    one_coil(v, vt) = (deck(1, ("hv.1.0", v), ("lv.1.0", vt)), [("lv.1.0", ["a", "n"], vt)], ["a", "n"], "n")
    # Each case: subtype, unit, deck, loads, terminals of "lv" and the grounded one.
    cases = (
        "three coils, neither side" => ("single_phase", unit(abc, abc, H, L), yy, to_neutral, abcn, "n"),
        "three coils, from side only" => ("single_phase", unit(abc, abcn, H, L), yy, to_neutral, abcn, "n"),
        "three coils, to side only" => ("single_phase", unit(abcn, abc, H, L), yy, to_neutral, abcn, "n"),
        "three coils, neutral first" => ("single_phase", unit(nabc, abcn, H, L), yy, to_neutral, abcn, "n"),
        "one coil, neither side" => ("single_phase", unit(["a"], ["a"], h, 230.0), one_coil(h, 230.0)...),
        "one coil, from side only" => ("single_phase", unit(["a"], ["a", "n"], h, 230.0), one_coil(h, 230.0)...),
        "wye-delta" => ("wye_delta", unit(abc, abc, H, L), yd, to_phase, abc, "c"),
        "wye-delta, neutral first" => ("wye_delta", unit(nabc, abc, H, L), yd, to_phase, abc, "c"),
        "delta-wye, tap" => ("delta_wye", unit(abc, abc, H, L; tap=1.05), dy, to_neutral, abcn, "n"),
        "delta-wye, neutral first, tap" => ("delta_wye", unit(abc, nabc, H, L; tap=1.05), dy, to_neutral, abcn, "n"),
        "list of windings" => ("n_winding", listed, yy, to_neutral, abcn, "n"),
        # The core branch of a regulator is a shunt at its from side.
        "regulator" => ("single_phase_autotransformer", unit(["a"], ["a"], h, h), one_coil(h, h)...))
    p, q = 15e3, 60e3
    for (name, (subtype, unit_data, dss, loads, lv, lv_grounded)) in cases
        @testset "$name" begin
            v = last(first(loads))
            coils = subtype == "wye_delta" ? delta_coils : subtype == "single_phase_autotransformer" ? [("hv.1.0", v)] :
                length(loads) == 1 ? [("lv.1.0", v)] : wye_coils
            total = subtype == "n_winding" ? 1 : length(coils)
            unit_data["g_no_load"], unit_data["b_no_load"] = total * p / v^2, -total * q / v^2
            net, reference = _core_branch_case(subtype, unit_data, dss; coils, loads, core=(p, q), lv, lv_grounded)
            @test _matches_opendss(_pmd_volts(net), reference)
        end
    end

    # The neutral of "lv" is earthed through 50 mΩ and carries the return current of the
    # loads. The unit returns to earth next to it, not through it.
    loads = [("lv.1.2", ["a", "b"], L), ("lv.2.4", ["b", "n"], l), ("lv.1.4", ["a", "n"], l)]
    resistor = "New Reactor.g bus1=lv.4 bus2=lv.0 phases=1 R=0.05 X=0"
    net, reference = _core_branch_case("single_phase", unit(abcn, abc, H, L; g_no_load=3p / l^2, b_no_load=-3q / l^2), [yy; resistor];
        coils=wye_coils, loads, core=(p, q), lv=abcn, lv_grounded="n")
    delete!(net["bus"]["lv"], "perfectly_grounded_terminals")
    net["shunt"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "lv", "terminal_map" => ["n"], "G_1_1" => 20.0))
    @test abs(reference["lv.4"]) > 1
    @test _matches_opendss(_pmd_volts(net), reference)
    @test !_matches_opendss(_pmd_volts(net; modify! = _merge_returns!), reference)
end

@testset "core branch of a unit with a list of windings, against solve_pf" begin
    # One coil per winding behind a line, and a branch that takes 2 S at the terminals of winding 2.
    diagonal(z) = z .* ((1:4) .== (1:4)')
    function case(windings, x; g=2.0)
        net = _pmd_line_case(_pattern("R_series" => diagonal(5.0), "X_series" => diagonal(10.0)), 4; frequency=50)
        net["bus"]["r"]["perfectly_grounded_terminals"] = ["n"]
        net["bus"]["lv"] = Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])
        delete!(net, "load")
        net["transformer"] = Dict{String,Any}("n_winding" => Dict{String,Any}("t" => Dict{String,Any}("s_rating" => 5e5,
            "g_no_load" => g, "windings" => windings, "x_sc" => Dict{String,Any}("1_2" => x))))
        return net
    end
    winding(bus, v; kw...) = merge(Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "n"], "configuration" => "WYE",
        "v_nom" => v, "r_winding" => 0.0), Dict{String,Any}(String(k) => v for (k, v) in kw))
    hv = winding("r", 6350.0)
    ideal = case([hv, winding("lv", 230.0)], 0.0)
    @test _same_volts(_pmd_volts(ideal), _pf_volts_numbered(ideal))
    @test !_same_volts(_pmd_volts(ideal), _pmd_volts(case([hv, winding("lv", 230.0)], 0.0; g=0.0)))
    # Without resistance a tap on winding 2 is another nominal voltage there.
    # `solve_pf` takes no tap of an n_winding unit.
    tapped, same = case([hv, winding("lv", 230.0; tap_ratio=1.2)], 3.0), case([hv, winding("lv", 1.2 * 230.0)], 3.0)
    @test _same_volts(_pmd_volts(tapped), _pf_volts_numbered(same))
end

# --- Limits --------------------------------------------------------------------

"""
How far a limit that binds may be from its value, relative. Ipopt may exceed PMD's
constraints, which are on squares in per unit, by 1e-8. That is most for the neutral, where
it is 2e-5 of the limit of 100 V on a base of 6.35 kV. The cases below move the limited
quantity by more than ten times this tolerance.
"""
const PMD_LIMIT_RTOL = 1e-4

# Bus "s" with the source, a line to "r" with a load and a generator that is cheaper
# than the source. Without limits the generator runs at its maximum of 2 MW per phase.
function _pmd_limit_case(; bus=(), line=(), linecode=(), source=(), p_max=fill(2e6, 3), extra=())
    dict(pairs) = Dict{String,Any}(pairs...)
    code = merge(_pattern("R_series" => _CABLE_R .* 1000, "X_series" => _CABLE_X .* 1000), dict(linecode))
    net = _pmd_line_case(merge(dict(("linecode" => "cable", "length" => 1.0)), dict(line)), 4; frequency=50,
        extra=Dict{String,Any}("linecode" => Dict{String,Any}("cable" => code),
            "generator" => Dict{String,Any}("g" => Dict{String,Any}("bus" => "r", "terminal_map" => ["a", "b", "c", "n"],
                "configuration" => "WYE", "p_min" => zeros(3), "p_max" => p_max,
                "q_min" => fill(-1e6, 3), "q_max" => fill(1e6, 3)))))
    merge!(net["bus"]["r"], dict(bus))
    merge!(net["voltage_source"]["vs"], dict(source))
    return merge(net, dict(extra))
end

@testset "limits of an export bind in PMD's optimization" begin
    opf(net; kw...) = (x = _pmd_solve(net; costs=(2.0, 1.0), kw...); (_pmd_bus_volts(x[1], x[2]), x[2]))
    line_current(solution, k) = abs(complex(solution["line"]["l"]["cr_fr"][k], solution["line"]["l"]["ci_fr"][k]))
    line_power(solution, k) = maximum(hypot(solution["line"]["l"]["p$e"][k], solution["line"]["l"]["q$e"][k]) for e in "ft")
    vn(V, _) = abs(V["r.4"])
    vpn(V, _) = abs(V["r.1"] - get(V, "r.4", 0.0))
    vpp(i, j) = (V, _) -> abs(V["r.$i"] - V["r.$j"])

    # (limit, its value, the quantity it limits, +1 for a maximum and -1 for a minimum).
    # Every entry of the other phases and pairs is unlimited, so a limit written to the
    # wrong terminal or pair would leave this quantity free.
    cases = (
        ("vpn_max", 6400.0, vpn, 1, (; bus=("vpn_max" => [6400.0, Inf, Inf],))),
        ("vpn_min", 6450.0, vpn, -1, (; bus=("vpn_min" => [6450.0, -Inf, -Inf],))),
        ("vpp_max", 11100.0, vpp(1, 3), 1, (; bus=("vpp_max" => [Inf, 11100.0, Inf],))),
        ("vpp_min", 11160.0, vpp(2, 3), -1, (; bus=("vpp_min" => [-Inf, -Inf, 11160.0],))),
        # The line's own rating wins over the smaller one of its linecode.
        ("i_max", 20.0, (_, s) -> line_current(s, 1), 1,
            (; line=("i_max" => [20.0, Inf, Inf, Inf],), linecode=("i_max" => fill(5.0, 4),))),
        ("source p_min", -1e6, (_, s) -> s["voltage_source"]["vs"]["pg"][2], -1,
            (; source=("p_min" => [-Inf, -1e6, -Inf],))))
    free = opf(_pmd_limit_case())
    for (name, limit, quantity, side, change) in cases
        @testset "$name" begin
            @test side * (quantity(free...) - limit) > 10 * PMD_LIMIT_RTOL * abs(limit)
            @test quantity(opf(_pmd_limit_case(; change...))...) ≈ limit rtol = PMD_LIMIT_RTOL
        end
    end

    # A generator on one phase sends its current back through the neutral.
    one_phase = (; p_max=[2e6, 0.0, 0.0], line=("length" => 3.0,))
    @test vn(opf(_pmd_limit_case(; one_phase...))...) > 110.0
    @test vn(opf(_pmd_limit_case(; one_phase..., bus=("vn_max" => 100.0,)))...) ≈ 100.0 rtol = PMD_LIMIT_RTOL

    # A power limit and an angle limit of a line, in the formulation without an explicit
    # neutral. It needs the neutral grounded and uncoupled, as its elimination assumes.
    uncoupled = Dict{String,Any}("$(M)_series_$(i)_$(j)" => 0.0 for M in "RX" for (i, j) in
        ((1, 4), (2, 4), (3, 4), (4, 1), (4, 2), (4, 3)))
    grounded(; line=(), linecode=()) = _pmd_limit_case(; bus=("perfectly_grounded_terminals" => ["n"],), line,
        linecode=(pairs(uncoupled)..., linecode...))
    angle_of(V, _) = angle(V["s.3"] / V["r.3"])
    power_of(_, s) = line_power(s, 1)
    free = opf(grounded(); kron_reduce=true)
    for (name, limit, quantity, side, change) in (
            ("s_max", 1e5, power_of, 1, (; line=("s_max" => [1e5, Inf, Inf, Inf],), linecode=("s_max" => fill(3e4, 4),))),
            ("va_diff_min", -0.004, angle_of, -1, (; line=("va_diff_min" => -0.004, "va_diff_max" => 0.5))))
        @testset "$name" begin
            @test side * (quantity(free...) - limit) > 10 * PMD_LIMIT_RTOL * abs(limit)
            @test quantity(opf(grounded(; change...); kron_reduce=true)...) ≈ limit rtol = PMD_LIMIT_RTOL
        end
    end

    # A switch between the line and the load.
    switched = _pmd_limit_case(; line=("bus_to" => "m",), extra=("switch" => Dict{String,Any}("w" => Dict{String,Any}(
        "bus_from" => "m", "bus_to" => "r", "terminal_map_from" => ["a", "b", "c", "n"],
        "terminal_map_to" => ["a", "b", "c", "n"], "s_max" => [Inf, 1e5, Inf, Inf])),))
    switched["bus"]["m"] = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])
    V, solution = opf(switched)
    w = solution["switch"]["w"]
    power(k) = abs(V["m.$k"] * complex(w["cr_fr"][k], w["ci_fr"][k]))
    @test power(2) ≈ 1e5 rtol = PMD_LIMIT_RTOL
    @test power(1) > 10 * 1e5
end

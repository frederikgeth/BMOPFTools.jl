# The frozen-dispatch equations against OpenDSS's own power-flow solutions.
#
# check_operability does not solve a power flow: it tests the reported voltages
# against the frozen-dispatch circuit equations (`frozen_dispatch_equilibrium`).
# The evidence that those equations are the network's comes from outside the
# package: every deck in test/data/pf_comparison/ is solved by OpenDSS, and
# OpenDSS's node voltages must solve the equations BMOPFTools builds from the
# same deck (`from_dss`).
#
# The measure is the Newton step from OpenDSS's voltages, δV = J⁻¹F, at each
# node over the largest phase voltage OpenDSS reports at that node's bus: the
# distance, in voltage, from OpenDSS's solution to the solution of BMOPFTools'
# equations, relative to the local voltage level, so a 400 V bus behind a 33 kV
# transformer is held to the same relative bound as the 33 kV side. A current residual alone is the wrong
# measure next to a near-ideal source, where a 1e7 S grounding branch turns
# picovolts of rounding into amperes. The threshold is in test/tolerances.jl,
# with the measurements that set it; each deck also checks that a 1 % error in
# its loads, and in its PV injections, moves the step well past it, so the
# bound can see a model error.
#
# PVSystem decks are pinned at OpenDSS's own coil injections,
# −(V_k − V_return)·conj(I_k). pf_open_delta_reg.dss is left out: OpenDSS stops
# at its iteration limit there, so it is not a valid oracle (see
# powerflow_comparison_tests.jl).
using BMOPFTools: frozen_dispatch_equilibrium, equilibrium_residual, equilibrium_voltages,
                  equilibrium_jacobian

const _ODS_RES_DIR = joinpath(@__DIR__, "data", "pf_comparison")
const _ODS_RES_NOT_ORACLE = Set(["pf_open_delta_reg.dss"])
const _ODS_RES_LABEL = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4")

# Pin every PVSystem's IBR at the coil injections OpenDSS solved.
function _ods_res_pin_pv!(net, Vo)
    for (id, dev) in get(net, "ibr", Dict())
        OpenDSSDirect.Circuit.SetActiveElement("PVSystem.$id")
        I = OpenDSSDirect.CktElement.Currents()
        bus = String(dev["bus"]); tm = String.(dev["terminal_map"])
        v(t) = t == "n_ref" ? 0.0im : Vo[lowercase("$bus.$(get(_ODS_RES_LABEL, t, t))")]
        phases = dev["topology"] == "SINGLE_PHASE" ? [1] : collect(1:length(tm) - 1)
        S = [-(v(tm[k]) - v(tm[end])) * conj(I[k]) for k in phases]
        dev["p_min"] = real.(S); dev["p_max"] = real.(S)
        dev["q_min"] = imag.(S); dev["q_max"] = imag.(S)
    end
    net
end

# OpenDSS's voltages on the equations' nodes, and the Newton step from them.
# The equations check_operability builds: only exactly-zero impedances merge,
# so the source's own small impedance stays a branch.
function _ods_res_step(net, Vo)
    eq = frozen_dispatch_equilibrium(net; cutoffs=BMOPFTools._OPERABILITY_CUTOFFS)
    V = equilibrium_voltages(eq, Dict{Tuple{String,String},ComplexF64}())
    for i in eq.free
        (b, t) = eq.nodes[i]
        V[i] = Vo[lowercase("$b.$(get(_ODS_RES_LABEL, t, t))")]
    end
    F = equilibrium_residual(eq, V)
    d = equilibrium_jacobian(eq, V) \ [real(F); imag(F)]
    m = length(eq.free)
    # Each bus's voltage level: its largest phase voltage (nodes 1–3) in
    # OpenDSS's solution; a bus with none, such as a neutral-only one, takes
    # the largest node voltage of the deck.
    vmax = maximum(abs, values(Vo))
    level = Dict{String,Float64}()
    for (node, v) in Vo
        b, k = rsplit(node, '.'; limit=2)
        k in ("1", "2", "3") && (level[b] = max(get(level, b, 0.0), abs(v)))
    end
    scale(i) = (l = get(level, lowercase(eq.nodes[eq.free[i]][1]), 0.0); l > 1e-3vmax ? l : vmax)
    maximum(abs(complex(d[i], d[m+i])) / scale(i) for i in 1:m), eq, V
end

# A result with every terminal of every bus: OpenDSS's node voltages, zero on
# the perfectly grounded terminals, and the source's internal node (which
# OpenDSS does not report) at its fixed value.
function _ods_res_result(net, eq, V)
    bus = Dict{String,Any}()
    for (b, d) in net["bus"], t in d["terminal_names"]
        i = get(eq.index, (b, t), 0)
        v = i == 0 ? 0.0im : V[i]
        get!(bus, b, Dict{String,Any}())[t] = Dict{String,Any}("vr" => real(v), "vi" => imag(v))
    end
    Dict{String,Any}("termination_status" => "LOCALLY_SOLVED", "bus" => bus)
end

@testset "operability: the frozen-dispatch equations solve at OpenDSS's voltages" begin
    decks = sort(filter(endswith(".dss"), readdir(_ODS_RES_DIR)))
    checked = String[]
    for f in decks
        f in _ODS_RES_NOT_ORACLE && continue
        @testset "$f" begin
            path = joinpath(_ODS_RES_DIR, f)
            net = from_dss(path)
            Vo = _ods_volts(path)
            haskey(net, "ibr") && _ods_res_pin_pv!(net, Vo)
            @test isempty(BMOPFTools.frozen_dispatch_scope(net))
            step, eq, V = _ods_res_step(net, Vo)
            @test step <= OPERABILITY_OPENDSS_STEP_RTOL
            # The bound is tight enough to see a 1 % error in the loads, and in
            # the PV injections, of this deck.
            if !isempty(get(net, "load", Dict()))
                worse = deepcopy(net)
                for ld in values(worse["load"])
                    ld["p_nom"] = 1.01 .* ld["p_nom"]; ld["q_nom"] = 1.01 .* ld["q_nom"]
                end
                ws = _ods_res_step(worse, Vo)[1]
                @test ws > 5 * OPERABILITY_OPENDSS_STEP_RTOL
            end
            if !isempty(get(net, "ibr", Dict()))
                worse = deepcopy(net)
                for d in values(worse["ibr"]), k in ("p_min", "p_max", "q_min", "q_max")
                    d[k] = 1.01 .* d[k]
                end
                ws = _ods_res_step(worse, Vo)[1]
                @test ws > 5 * OPERABILITY_OPENDSS_STEP_RTOL
            end
            # check_operability accepts OpenDSS's voltages as a solution.
            res = _ods_res_result(net, eq, V)
            haskey(net, "ibr") && (res["ibr"] = Dict{String,Any}(id =>
                Dict{String,Any}(t => Dict{String,Any}("pg" => d["p_min"][k], "qg" => d["q_min"][k])
                                 for (k, t) in enumerate(d["terminal_map"][1:length(d["p_min"])]))
                for (id, d) in net["ibr"]))
            op = check_operability(net, res)
            @test op["residual"]["passed"]
            push!(checked, f)
        end
    end
    # Every deck but the non-oracle one is checked: a new deck is not skipped silently.
    @test Set(checked) == setdiff(Set(decks), _ODS_RES_NOT_ORACLE)
end

# Shared helpers for the PMD reproduction scripts in this directory.
# See README.md for the environment and conventions. Not run in CI.

import PowerModelsDistribution as PMD
import Ipopt
import JuMP
using BMOPFTools

const IPOPT = JuMP.optimizer_with_attributes(
    Ipopt.Optimizer, "print_level" => 0, "tol" => 1e-10, "acceptable_tol" => 1e-10)

const FIXTURE_DIR = joinpath(@__DIR__, "..", "..", "data", "pmd_bounds")

load_fixture(case::AbstractString) =
    parse_bmopf(joinpath(FIXTURE_DIR, case * ".json"))

"""
    gen_costs_from_fixture(net) -> Dict{String,Float64}

Per-generator linear cost coefficients read from the fixture itself, so the
scripts cannot drift from the `cost` fields the testset solves with. Each
generator's per-phase cost vector must be uniform (PMD's gen cost is per
generator, not per phase).
"""
function gen_costs_from_fixture(net::Dict)
    out = Dict{String,Float64}()
    for (id, g) in get(net, "generator", Dict())
        haskey(g, "cost") || continue
        u = unique(Float64.(g["cost"]))
        length(u) == 1 ||
            error("generator '$id': non-uniform per-phase cost cannot map to PMD")
        out[id] = u[1]
    end
    out
end

"""
    inject_pmd_bounds!(net) -> net

Translate the BMOPF bus voltage bounds that `to_pmd` did not map when these cases
were recorded (it does now, to the same `vm_pair_*` values) — `vn_max`,
`vpn_min`/`vpn_max`, `vpp_min`/`vpp_max` — into the PMD eng fields (`vm_ng_ub`,
`vm_pn_lb/ub`, `vm_pp_lb/ub`) via the `"_pmd"` passthrough, together with the
eng `neutral` index required for the `vm_ng_ub` fold. Values are divided by the
eng `voltage_scale_factor` at export time inside `solve_pmd_en` (PMD eng
voltages are `voltage_scale_factor`-scaled; `to_pmd` defaults to settings with
that factor). Mutates and returns `net`.
"""
function inject_pmd_bounds!(net::Dict; vscale::Real=1.0)
    for (_, bus) in get(net, "bus", Dict())
        extra = Dict{String,Any}()
        tnames = get(bus, "terminal_names", String[])
        n_idx = findfirst(==("n"), tnames)
        if n_idx !== nothing
            extra["neutral"] = n_idx
            # eng `phases` is required by PMD's pairwise-bound compilation
            extra["phases"] = [i for i in eachindex(tnames) if i != n_idx]
        end
        # BMOPF's vpn/vpp bounds are per-phase/per-pair arrays; PMD's scalar
        # vm_pn_*/vm_pp_* fields cannot express that, so emit the explicit
        # per-pair tuple lists (vm_pair_lb/ub) that PMD compiles them into.
        # BMOPF pair order (bus.jl): (1,2), (1,3), (2,3) — i<j over phases.
        haskey(bus, "vn_max") && (extra["vm_ng_ub"] = Float64(bus["vn_max"]) / vscale)
        pair_lb = Tuple{Any,Any,Real}[]
        pair_ub = Tuple{Any,Any,Real}[]
        pn_pairs = [(k, 4) for k in 1:3]
        pp_pairs = [(1, 2), (1, 3), (2, 3)]
        for (bk, pairs, dest) in (("vpn_min", pn_pairs, pair_lb),
                                  ("vpn_max", pn_pairs, pair_ub),
                                  ("vpp_min", pp_pairs, pair_lb),
                                  ("vpp_max", pp_pairs, pair_ub))
            haskey(bus, bk) || continue
            vals = Float64.(bus[bk]) ./ vscale
            append!(dest, [(a, b, vals[i]) for (i, (a, b)) in enumerate(pairs)])
        end
        isempty(pair_lb) || (extra["vm_pair_lb"] = pair_lb)
        isempty(pair_ub) || (extra["vm_pair_ub"] = pair_ub)
        isempty(extra) || (bus["_pmd"] = merge(get(bus, "_pmd", Dict{String,Any}()), extra))
    end
    # Branch angle-difference bounds: BMOPF va_diff_min/max are per-line
    # RADIANS; PMD's eng line vad_lb/ub are per-conductor DEGREES.
    for (_, line) in get(net, "line", Dict())
        extra = Dict{String,Any}()
        nph = count(!=("n"), get(line, "terminal_map_from", String[]))
        haskey(line, "va_diff_min") &&
            (extra["vad_lb"] = fill(rad2deg(Float64(line["va_diff_min"])), nph))
        haskey(line, "va_diff_max") &&
            (extra["vad_ub"] = fill(rad2deg(Float64(line["va_diff_max"])), nph))
        isempty(extra) || (line["_pmd"] = merge(get(line, "_pmd", Dict{String,Any}()), extra))
    end
    net
end

"""
    solve_pmd_en(net; gen_costs, source_costs, eng_mod!, math_mod!, form, build)

Export the BMOPF `net` with `to_pmd`, transform to the four-wire math model
(`kron_reduce=false, phase_project=false`), set per-generator linear costs, and
solve. `gen_costs` maps BMOPF generator/source ids to the linear coefficient
`c₁` (`cost = [c₁, 0]`); every gen not listed — including the PMD slack gen for
the voltage source — gets zero cost. Returns `(result, sol_si, math)`;
`sol_si` is in PMD SI units (kW, V).
"""
function solve_pmd_en(net::Dict;
                      gen_costs::Dict{String,<:Real}=Dict{String,Float64}(),
                      eng_mod!::Function=identity,
                      math_mod!::Function=identity,
                      form=PMD.IVRENPowerModel,
                      build=PMD.build_mc_opf,
                      kron::Bool=false)
    vscale_probe = BMOPFTools.to_pmd(net)["settings"]["voltage_scale_factor"]
    inject_pmd_bounds!(net; vscale=vscale_probe)
    eng = BMOPFTools.to_pmd(net)
    # The export holds enumerations as strings. PMD's `correct_json_import!` is not
    # used: it turns the per-winding lists of a transformer into matrices.
    enums = Dict(string(e) => e for T in (PMD.ConnConfig, PMD.LoadModel, PMD.Status, PMD.Dispatchable)
                 for e in instances(T))
    native(x) = x
    native(x::String) = get(enums, x, x)
    native(x::Vector) = map(native, x)
    native(x::Dict) = Dict{String,Any}(k => native(v) for (k, v) in x)
    eng = native(eng)
    eng["data_model"] = PMD.ENGINEERING
    # Transformers: BMOPF's s_rating is ALWAYS enforced; to_pmd exports it
    # only as the nominal sm_nom, so mirror it into PMD's thermal cap sm_ub
    # (enforced by the custom builder that restores the commented-out
    # constraint_mc_transformer_thermal_limit call). BMOPF's single_phase
    # subtype uses 1-terminal ground-referenced winding maps; PMD wye
    # windings want phase+neutral, so append the (grounded) neutral.
    for (_, tr) in get(eng, "transformer", Dict())
        haskey(tr, "sm_nom") && !haskey(tr, "sm_ub") && (tr["sm_ub"] = tr["sm_nom"][1])
        if haskey(tr, "connections")
            tr["connections"] = [length(c) == 1 ? vcat(c, 4) : c for c in tr["connections"]]
        end
    end
    eng_mod!(eng)
    # kron=true targets the three-wire Kron-reduced formulations (e.g. IVRU
    # for the angle-difference case, whose constraint has no EN counterpart)
    # phase_project stays off: it would rebuild partial-phase units as rotated
    # three-phase ones, changing the feasible set for single-phase DERs
    math = PMD.transform_data_model(eng; multinetwork=false,
                                    kron_reduce=kron, phase_project=false)
    kron || PMD.add_start_vrvi!(math)
    for (_, gen) in math["gen"]
        c = Float64(get(gen_costs, get(gen, "name", ""), 0.0))
        gen["cost"] = [c, 0.0]
    end
    math_mod!(math)
    pm  = PMD.instantiate_mc_model(math, form, build)
    res = PMD.optimize_model!(pm; optimizer=IPOPT)
    sol = PMD.transform_solution(res["solution"], math; make_si=true)
    return res, sol, math
end

"""
Per-generator dispatch from a reproduction solution (eng-keyed by
`transform_solution`; power in W because `to_pmd` exports
`power_scale_factor = 1`): id ⇒ (pg = Σ kW, qg = Σ kvar).
"""
function pmd_dispatch(sol)
    Dict{String,NamedTuple}(
        id => (pg = sum(g["pg"]) / 1000.0, qg = sum(g["qg"]) / 1000.0)
        for (id, g) in get(sol, "generator", Dict()))
end

"Voltage magnitudes (V) at an eng bus of a reproduction solution."
pmd_vm(sol, bus::AbstractString) =
    abs.(sol["bus"][bus]["vr"] .+ im .* sol["bus"][bus]["vi"])

"Per-generator dispatch from a BMOPF result: id ⇒ (pg = Σ kW, qg = Σ kvar)."
function bmopf_dispatch(res)
    out = Dict{String,NamedTuple}()
    for (gid, g) in get(res, "generator", Dict())
        out[gid] = (pg = sum(g[ph]["pg"] for ph in keys(g)) / 1000.0,
                    qg = sum(g[ph]["qg"] for ph in keys(g)) / 1000.0)
    end
    out
end

# The cost-ratio check lives in a file of its own, free of PMD, so CI can test it.
include(joinpath(@__DIR__, "perturbation.jl"))

"Print a paste-ready block of locked targets."
function print_targets(case::AbstractString, disp::Dict, extras::Pair...)
    println("── locked targets — ", case, " ──")
    for (id, d) in sort(collect(disp); by=first)
        println("  ", id, ": Σpg = ", round(d.pg; digits=4), " kW, Σqg = ",
                round(d.qg; digits=4), " kvar")
    end
    for (k, v) in extras
        println("  ", k, " = ", v)
    end
end

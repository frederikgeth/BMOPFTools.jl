# ENWL benchmark for the OPF global lower bound (issue #590). Not run in CI.
#
#   ENWL_DIR=~/path/to/ENWLbenchmark/reduced \
#   julia --project=scripts --startup-file=no scripts/global_bound/benchmark_enwl.jl \
#         [--scenario base|der2|all] [--objective import|cost] [--dense-limit N]
#         [--ipopt-tol T] [--method estimate|verified] [feeder ...]
#
# Data: the ENWL reduced feeders of the BMOPF draft benchmark (one JSON per
# feeder, `<feeder>.json` in ENWL_DIR). Feeder names default to the twelve
# base feeders of the FormulationLab study (findings 42–44).
#
# Scenario settings, declared here because they change the feasible set:
# - DER reactive capability: every generator other than "grid" gets
#   |q| ≤ p_max·tan(acos 0.9) per phase (the modeled power-factor 0.9
#   capability of the prototype study). Without it the DER reactive power is
#   unlimited.
# - The "grid" generator in parallel with the voltage source gets
#   |q| ≤ p_max per phase. Without a reactive limit the source and the grid
#   generator can exchange unlimited reactive current at no cost, and no
#   finite lower-bound radius exists (W.GLOBAL.UNBOXED_COORDINATE).
# - `der2`: DER p_max (and so its q capability) doubled: the stressed export
#   case.
# - Objective (`--objective import`, default): minimize the active power
#   imported at the source bus, i.e. the voltage source plus the "grid"
#   generator in parallel with it, as in the prototype study
#   (objective = :source_import). The data's own generation cost
#   (`--objective cost`) is ill-posed for this purpose: the voltage source has
#   no cost, so the optimum makes the paid "grid" generator absorb as much
#   power as it can while the free source supplies it.
#
# Solver: Ipopt (MUMPS) in per unit, tol = constr_viol_tol = 1e-10 (or
# --ipopt-tol T, e.g. 1e-6 to exercise the witness repair),
# bound_relax_factor = 0, acceptable_iter = 0. Arithmetic: Float64 with
# rounding and underflow allowances (rigor = :estimate).
#
# Output: a Markdown table on stdout. Times separate the NLP solve, the
# snapshot + box, and the bound; "rss" is the process's peak resident memory
# after the case (cumulative over the run).

using BMOPFTools, JuMP, Ipopt, Printf

const DEFAULT_FEEDERS = ["Network_23_Feeder_3", "Network_9_Feeder_4", "Network_5_Feeder_6",
    "Network_18_Feeder_6", "Network_22_Feeder_4", "Network_13_Feeder_1",
    "Network_18_Feeder_9", "Network_19_Feeder_4", "Network_3_Feeder_2",
    "Network_13_Feeder_4", "Network_2_Feeder_4", "Network_8_Feeder_2"]
const PF_TAN = tan(acos(0.9))
const IPOPT_OPTIONS = ("tol" => 1e-10, "constr_viol_tol" => 1e-10,
    "bound_relax_factor" => 0.0, "acceptable_iter" => 0, "print_level" => 0)

function scenario!(net, scenario)
    for (id, g) in net["generator"]
        pmax = Float64.(g["p_max"])
        if id == "grid"
            g["q_max"] = pmax
            g["q_min"] = -pmax
        else
            scenario == "der2" && (pmax .*= 2; g["p_max"] = pmax)
            g["q_max"] = pmax .* PF_TAN
            g["q_min"] = -pmax .* PF_TAN
        end
    end
    return net
end

# Active power imported at the source bus (model units): voltage source plus
# the "grid" generator, Σ_k Re(V_k conj(I_k)) over the source phases. Both
# currents enter KCL with the same sign as a generator injection.
function import_objective!(ctx)
    net = opf_network(ctx)
    src = only(values(net["voltage_source"]))
    sid = only(keys(net["voltage_source"]))
    bus = src["bus"]
    expr = JuMP.QuadExpr()
    for (k, t) in enumerate(src["terminal_map"])
        vr = opf_object(ctx, OpfModelKey(:variable, :vr, (bus, t)))
        vi = opf_object(ctx, OpfModelKey(:variable, :vi, (bus, t)))
        cr = opf_object(ctx, OpfModelKey(:variable, :cr_src, (sid, k)))
        ci = opf_object(ctx, OpfModelKey(:variable, :ci_src, (sid, k)))
        JuMP.add_to_expression!(expr, vr, cr)
        JuMP.add_to_expression!(expr, vi, ci)
    end
    if haskey(net["generator"], "grid")
        g = net["generator"]["grid"]
        for (k, t) in enumerate(g["terminal_map"][1:end-1])
            vr = opf_object(ctx, OpfModelKey(:variable, :vr, (bus, t)))
            vi = opf_object(ctx, OpfModelKey(:variable, :vi, (bus, t)))
            cr = opf_object(ctx, OpfModelKey(:variable, :crg, ("grid", k)))
            ci = opf_object(ctx, OpfModelKey(:variable, :cig, ("grid", k)))
            JuMP.add_to_expression!(expr, vr, cr)
            JuMP.add_to_expression!(expr, vi, ci)
        end
    end
    JuMP.@objective(opf_model(ctx), Min, expr)
end

function run_case(path, scenario; dense_limit, objective="import", ipopt_tol=1e-10,
                  method=:estimate)
    net = scenario!(parse_bmopf(path), scenario)
    t_nlp = @elapsed begin
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer,
            model_hook! = objective == "import" ? import_objective! : nothing)
        for (k, v) in IPOPT_OPTIONS
            set_attribute(opf_model(ctx), k, k in ("tol", "constr_viol_tol") ? ipopt_tol : v)
        end
        optimize_opf!(ctx)
    end
    br = BMOPFTools.assess_opf_global_optimality(ctx; dense_limit=dense_limit, method=method,
                                                  repair=true)
    b = br.bound
    return (; b, br, t_nlp, status=string(termination_status(opf_model(ctx))),
            nvar=num_variables(opf_model(ctx)))
end

fmt(x) = x === nothing ? "—" : x isa AbstractFloat ? @sprintf("%.3g", x) : string(x)

function main(args)
    scen = "all"
    objective = "import"
    dense_limit = 4000
    ipopt_tol = 1e-10
    method = :estimate
    feeders = String[]
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "--scenario"
            scen = args[i += 1]
        elseif a == "--objective"
            objective = args[i += 1]
        elseif a == "--method"
            method = Symbol(args[i += 1])
        elseif a == "--ipopt-tol"
            ipopt_tol = parse(Float64, args[i += 1])
        elseif a == "--dense-limit"
            dense_limit = parse(Int, args[i += 1])
        else
            push!(feeders, a)
        end
        i += 1
    end
    isempty(feeders) && (feeders = DEFAULT_FEEDERS)
    dir = get(ENV, "ENWL_DIR", joinpath(homedir(),
        "Documents/GitHub/BMOPFDraftData/benchmarks/ENWLbenchmark/reduced"))
    scenarios = scen == "all" ? ["base", "der2"] : [scen]
    println("| feeder | scenario | NLP | n | r | k | status | LB | candidate | gap rel | λ_min | R_w | gradient+curvature | anchor rounding | elimination | gap abs | t NLP | t snap+box | t bound | rss MB | bracket | witness viol | note |")
    println("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for f in feeders, s in scenarios
        path = isfile(f) ? f : joinpath(dir, f * ".json")
        r = try
            run_case(path, s; dense_limit, objective, ipopt_tol, method)
        catch err
            println("| ", f, " | ", s, " | error: ", sprint(showerror, err)[1:min(end, 120)], " |")
            continue
        end
        b = r.b
        d = b.diagnostics
        t = b.terms
        note = isempty(r.br.findings) ? "" : join(unique(x.code for x in r.br.findings), ", ")
        b.status == :bounded || (note = string(note, " ", b.reason))
        println("| ", join([basename(f), s, r.status, r.nvar,
            get(d, "rank", "—"), get(d, "nullity", "—"), b.status,
            fmt(b.lower_bound), fmt(b.candidate_objective),
            fmt(b.candidate_gap_relative), fmt(b.min_reduced_eigenvalue),
            fmt(get(d, "radius", nothing)),
            fmt(get(t, "reduced_gradient_and_curvature", nothing)),
            fmt(get(t, "anchor_rounding", nothing)),
            fmt(get(t, "affine_elimination", nothing)), fmt(b.candidate_gap),
            fmt(r.t_nlp), fmt(b.runtime["snapshot"] + b.runtime["box"]),
            fmt(b.runtime["bound"]), fmt(Sys.maxrss() / 2^20), r.br.status,
            string(fmt(r.br.witness["max_normalized_violation"]), " (", r.br.witness["kind"], ")"),
            note], " | "), " |")
        flush(stdout)
    end
end

main(ARGS)

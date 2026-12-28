# Large-model benchmark for the stages of the OPF global lower bound. Not run
# in CI.
#
#   julia --project=test --startup-file=no scripts/global_bound/benchmark_scaling.jl \
#         [--full-space auto,never,always] [--repeats N] case.json ...
#
# Data: any BMOPF case files. The measurements on the docs page used the SAPN
# zones of the BMOPF draft benchmark `benchmarks/ScalingOPF` (decompressed
# `<network>__<scenario>.json`); that data is not part of this repository.
#
# Solve: `OpfScaling(:zonal_ampacity)`, Ipopt (MUMPS) at tol = constr_viol_tol
# = 1e-10, bound_relax_factor = 0, acceptable_iter = 0, as the ScalingOPF
# benchmark solves these zones. The bound is then called on the same solved
# model once per `--full-space` mode (and `--repeats` times each, after the
# first call has compiled the code).
#
# Output: one Markdown row per case, mode and repeat on stdout. Times are the
# bound alone (`runtime["bound"]`, without the snapshot and the box), the
# full-space stage, each sparse QR of the basis partition, the row selection
# QR, and the snapshot and box; the gap is relative to the larger
# magnitude of the candidate's objective and the bound; "refusal" is why the Lagrangian bound refused, if it did.

using BMOPFTools, JuMP, Ipopt, Printf

const IPOPT_OPTIONS = ("tol" => 1e-10, "constr_viol_tol" => 1e-10,
    "bound_relax_factor" => 0.0, "acceptable_iter" => 0, "print_level" => 0,
    "max_iter" => 3000)

function parse_args(args)
    modes = [:auto, :never]; repeats = 1; files = String[]
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "--full-space"
            modes = Symbol.(split(args[i + 1], ",")); i += 2
        elseif a == "--repeats"
            repeats = parse(Int, args[i + 1]); i += 2
        else
            push!(files, a); i += 1
        end
    end
    return modes, repeats, files
end

fmt(x) = x === nothing ? "—" : x isa AbstractFloat ? @sprintf("%.3g", x) : string(x)

function qr_summary(d)
    fs = get(d, "partition_factorizations", nothing)
    fs === nothing && return "—"
    join([@sprintf("%s%s %.1fs", f["ordering"], f["tolerance"] === nothing ? "" : "*",
                   f["seconds"]) for f in fs], ", ")
end

function main(args)
    modes, repeats, files = parse_args(args)
    println("| case | variables | solve s | status | mode | elimination | gap (rel) | bound s | full-space s | partition QRs | row QR s | snapshot+box s | refusal |")
    println("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for file in files
        net = parse_bmopf(file)
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer,
                              scaling_policy=BMOPFTools.OpfScaling(:zonal_ampacity))
        for (k, v) in IPOPT_OPTIONS
            set_attribute(opf_model(ctx), k, v)
        end
        t = @elapsed optimize_opf!(ctx)
        st = string(termination_status(opf_model(ctx)))
        name = replace(basename(file), ".json" => "")
        for mode in modes, rep in 1:repeats
            b = BMOPFTools.bound_opf_global_optimum(ctx; full_space=mode)
            d = b.diagnostics
            fs = get(d, "full_space", nothing)
            println("| ", join([name, num_variables(opf_model(ctx)),
                fmt(t), st, mode, get(d, "elimination", "—"),
                fmt(b.candidate_gap_relative), fmt(b.runtime["bound"]),
                fs === nothing ? "—" : fmt(fs["seconds"]), qr_summary(d),
                fmt(get(d, "row_selection_seconds", nothing)),
                fmt(b.runtime["snapshot"] + b.runtime["box"]),
                first(string(get(d, "lagrangian_refusal", b.reason)), 90)], " | "), " |")
            flush(stdout)
        end
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)

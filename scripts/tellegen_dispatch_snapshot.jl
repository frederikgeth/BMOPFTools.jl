"""
    tellegen_dispatch_snapshot.jl CASE OUT

Write the case behind the solved screenshots on the docs page
`docs/src/visualization.md`: solve the OPF of a ScalingOPF case, pin the
optimal dispatch as fixed loads, and write a BMOPF case that Tellegen's
multiconductor power flow accepts.

Steps:

1. `solve_opf` with Ipopt and `OpfScaling(:zonal_ampacity)`, as the ScalingOPF
   benchmark runs do.
2. `project_solution` pins every generator and IBR to its solved setpoint;
   `dispatch_as_loads` turns each pinned device into a negative constant-power
   load. Tellegen's power flow does not accept generator or IBR injections.
3. Delete `v_nom` from the constant-power loads. Tellegen reads a load's
   `v_nom` as a nominal-voltage anchor and refuses a component whose loads say
   230 V while its transformer secondary says 425 V / sqrt(3)
   (`BUILD.INSTANCE.NOMINAL_VOLTAGE_UNRESOLVED`). A constant-power load's
   current does not depend on `v_nom`.
4. Check that `solve_pf` on the written case reproduces the OPF voltages, and
   print the SHA-256 of the input and the output.

`CASE` is a decompressed ScalingOPF case from BMOPFDraftData
(`benchmarks/ScalingOPF/<network>/<case>.json.gz`). Run from an environment
that provides BMOPFTools, JuMP and Ipopt:

    julia --project=<env> scripts/tellegen_dispatch_snapshot.jl \\
        sapn_harrow__evening_peak_ev70.json harrow_ev70_dispatch.bmopf.json
"""

using BMOPFTools, Ipopt, JuMP, SHA

function main(case::AbstractString, out::AbstractString)
    println("input  sha256 ", bytes2hex(open(sha256, case)))
    net = parse_bmopf(case)
    opt = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "max_iter" => 3000)
    t = @elapsed res = solve_opf(net; optimizer=opt,
                                 scaling_policy=BMOPFTools.OpfScaling(:zonal_ampacity))
    println("OPF ", res["termination_status"], ", objective ", res["objective"],
            ", ", round(t; digits=1), " s")

    snap = dispatch_as_loads(project_solution(net, res))
    meta = snap["_meta"]["dispatch_as_loads"]
    println("pinned as loads: ", length(meta["converted"]), "; skipped: ", length(meta["skipped"]))
    isempty(meta["skipped"]) || error("devices left unpinned: ", join(meta["skipped"], ", "))
    delete!(snap, "_meta")
    for comp in ("generator", "ibr")
        isempty(get(snap, comp, Dict())) && delete!(snap, comp)
    end
    n_vnom = 0
    for ld in values(snap["load"])
        if get(ld, "model", "constant_power") == "constant_power" && haskey(ld, "v_nom")
            delete!(ld, "v_nom"); n_vnom += 1
        end
    end
    println("v_nom removed from ", n_vnom, " constant-power loads")
    write_bmopf(snap, out)
    println("output sha256 ", bytes2hex(open(sha256, out)))

    pf = solve_pf(parse_bmopf(out); optimizer=opt)
    dv = 0.0
    for (b, rb) in res["bus"], (term, x) in rb
        x isa AbstractDict && haskey(x, "vm") || continue
        y = get(get(pf["bus"], b, Dict()), term, nothing)
        y isa AbstractDict && haskey(y, "vm") || continue
        dv = max(dv, abs(x["vm"] - y["vm"]))
    end
    println("solve_pf ", pf["termination_status"], "; max |vm_OPF - vm_PF| = ", dv, " V")
end

if abspath(PROGRAM_FILE) == @__FILE__
    length(ARGS) == 2 || error("usage: tellegen_dispatch_snapshot.jl CASE OUT")
    main(ARGS[1], ARGS[2])
end

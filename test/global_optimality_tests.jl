# The engine's OPF optimum against a global lower bound computed
# independently of it (issue #574).
#
# The bounds below come from scripts/global_optimality/certify_global_optimality.jl,
# which writes the rectangular current-voltage OPF of each case by hand in plain
# JuMP from the raw JSON (not through this package's parser or model builders)
# and solves it to global optimality with Gurobi's nonconvex QCQP branch-and-
# bound. Gurobi cannot run in CI, so the bound is stored here. The script also
# re-solves the hand-written power flow at the engine's dispatch to check the
# point; this test checks only the engine's objective against the bound.
#
# A local solve of a nonconvex OPF can stop at a local optimum that is not
# global. Its objective would then lie above the global lower bound by more
# than the tolerance, and the test would fail. A zero gap, to tolerance,
# certifies the local optimum as global on these cases. The comparison is on
# the objective, so it holds whether or not the optimal dispatch is unique.
#
# Both cases put a cheap generator behind a phase-to-ground voltage cap, so the
# cap binds at the optimum and the dispatch is not at its box.

# Gurobi 13.0.3, MIPGap 1e-7, December 2026 ($/h).
const GO_LOWER_BOUND = Dict(
    "radial3_vmax.json" => -6.766187230199,
    "fourwire2_vmax.json" => -1.914907280752,
)

@testset "Global optimality: engine objective against an independent Gurobi lower bound" begin
    dir = joinpath(@__DIR__, "data", "global_optimality")
    for file in ("radial3_vmax.json", "fourwire2_vmax.json")
        @testset "$file" begin
            net = parse_bmopf(joinpath(dir, file))
            res = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit=false,
                            solver_options=SOLVER_TIGHT)
            @test res["termination_status"] in SOLVED_STATUSES

            # The objective, recomputed from the reported injections in
            # physical units: cost ($/kWh) times power (W) / 1000.
            recomputed = 0.0
            for kind in ("generator", "voltage_source"), (id, el) in net[kind]
                tm = el["terminal_map"]
                n = kind == "generator" ? length(tm) - 1 : length(tm)
                key = kind == "generator" ? "pg" : "ps"
                for k in 1:n
                    recomputed += el["cost"][k] * res[kind][id][tm[k]][key] / 1000
                end
            end
            lower = GO_LOWER_BOUND[file]
            tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(lower))
            @test recomputed ≈ res["objective"] atol=tol
            # The certificate: the engine's objective is at the global lower
            # bound, within the tolerance on both sides.
            @test abs(recomputed - lower) <= tol
        end
    end
end

# Control: a feasible point that is not the global optimum must fail the
# certificate. The cheapest generator is forced GO_CONTROL_STEP_W below its
# optimal output (which lowers the voltage rise, so the point stays feasible).
# Its objective lies about 4e-2 $/h above the bound, far outside the
# tolerance: this is what a local optimum that is not global would look like.
const GO_CONTROL_STEP_W = 1000.0

@testset "Global optimality control: a feasible non-optimal point fails the certificate" begin
    dir = joinpath(@__DIR__, "data", "global_optimality")
    for file in ("radial3_vmax.json", "fourwire2_vmax.json")
        @testset "$file" begin
            net = parse_bmopf(joinpath(dir, file))
            res = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit=false,
                            solver_options=SOLVER_TIGHT)
            @test res["termination_status"] in SOLVED_STATUSES
            gid = argmin(g -> net["generator"][g]["cost"][1], collect(keys(net["generator"])))
            gen = net["generator"][gid]
            p = res["generator"][gid][gen["terminal_map"][1]]["pg"] - GO_CONTROL_STEP_W
            gen["p_min"] = [p]; gen["p_max"] = [p]
            forced = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit=false,
                               solver_options=SOLVER_TIGHT)
            @test forced["termination_status"] in SOLVED_STATUSES
            lower = GO_LOWER_BOUND[file]
            tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(lower))
            @test forced["objective"] - lower > tol
        end
    end
end

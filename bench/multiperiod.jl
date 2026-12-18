"""
Multiperiod OPF scaling benchmark. Run with --help for usage.
Repository-local measurement; it changes no package default.
"""
module MultiperiodBenchmark

using BMOPFTools, Ipopt, JuMP, Printf, Dates

isdefined(Main, :BenchmarkCases) ||
    Base.include(Main, joinpath(@__DIR__, "..", "benchmark", "cases.jl"))
const BC = Main.BenchmarkCases

const HELP = """
Usage: julia --project=test --startup-file=no bench/multiperiod.jl [options]
  --sizes CSV       feeder sizes in buses besides the source (default 30,120)
  --horizons CSV    periods per day: 24 (1 h) or 96 (15 min) (default 24,96)
  --repeats N       timed runs per configuration after one warm-up (default 1)
Prints a Markdown table to stdout. See bench/multiperiod.md.
"""

# Illustrative daily shapes (hourly), the same as the time-series tutorial.
const RESIDENTIAL = [0.30, 0.27, 0.26, 0.25, 0.26, 0.30, 0.45, 0.60, 0.55, 0.45, 0.40, 0.40,
                     0.40, 0.40, 0.42, 0.48, 0.60, 0.80, 1.00, 0.95, 0.85, 0.70, 0.50, 0.38]
const SOLAR = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.05, 0.20, 0.40, 0.60, 0.78, 0.92,
               1.0, 0.95, 0.82, 0.62, 0.40, 0.18, 0.03, 0.0, 0.0, 0.0, 0.0, 0.0]
const PRICE = [fill(0.6, 7); fill(1.0, 9); fill(1.8, 5); fill(1.0, 3)]

"""
    case(n_buses, steps_per_hour) -> (net, storage)

`BenchmarkCases.synthetic_feeder(n_buses)` with a day attached: every load
follows the residential shape, every generator's `p_max` the solar shape (they
act as PV), the source price the three-level tariff. Every 8th bus gets a
single-phase 5 kVA battery inverter with 10 kWh. Hourly shapes are held
constant within the hour for sub-hourly steps.
"""
function case(n_buses::Int, steps_per_hour::Int)
    net = BC.synthetic_feeder(n_buses)
    rep(v) = repeat(v; inner=steps_per_hour)
    net["time_series"] = Dict{String,Any}(
        "residential" => Dict{String,Any}("values" => rep(RESIDENTIAL)),
        "solar" => Dict{String,Any}("values" => rep(SOLAR)),
        "price" => Dict{String,Any}("values" => rep(PRICE)))
    for l in values(net["load"])
        l["time_series"] = Dict{String,Any}("p_nom" => "residential", "q_nom" => "residential")
    end
    for g in values(net["generator"])
        g["time_series"] = Dict{String,Any}("p_max" => "solar")
    end
    net["voltage_source"]["grid"]["time_series"] = Dict{String,Any}("cost" => "price")
    net["ibr"] = Dict{String,Any}()
    storage = MultiperiodStorage[]
    phases = ("a", "b", "c")
    for k in 8:8:n_buses
        id = "bess" * lpad(k, 4, '0')
        net["ibr"][id] = Dict{String,Any}(
            "bus" => "b" * lpad(k, 4, '0'), "terminal_map" => [phases[mod1(k, 3)], "n"],
            "topology" => "SINGLE_PHASE", "prime_mover" => "BESS",
            "s_max" => [5000.0], "p_min" => [-5000.0], "p_max" => [5000.0], "cost" => [0.0])
        push!(storage, MultiperiodStorage(ibr=id, energy_capacity_wh=10_000,
            initial_energy_wh=5_000, charge_efficiency=0.95, discharge_efficiency=0.95))
    end
    return net, storage
end

function run_one(net, storage, dt)
    opt = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0,
                                    "max_iter" => 3000, "max_wall_time" => 600.0)
    t0 = time()
    r = solve_multiperiod_opf(net; duration_hours=dt, storage, optimizer=opt)
    wall = time() - t0
    prof = r["periods"][1]["opt_profile"]
    return (status=r["termination_status"], objective=r["objective"],
            iterations=get(prof, "barrier_iterations", missing),
            variables=get(prof, "n_variables", missing),
            solve_s=r["solve_time"], wall_s=wall)
end

function main(args)
    "--help" in args && (print(HELP); return)
    opt(name, default) = (i = findfirst(==(name), args); i === nothing ? default : args[i+1])
    sizes = parse.(Int, split(opt("--sizes", "30,120"), ","))
    horizons = parse.(Int, split(opt("--horizons", "24,96"), ","))
    repeats = parse(Int, opt("--repeats", "1"))
    all(h -> h % 24 == 0, horizons) || throw(ArgumentError("horizons must be multiples of 24"))

    println("Recorded ", Dates.today(), " with Julia ", VERSION, ", Ipopt ",
            pkgversion(Ipopt), ", ", Sys.CPU_NAME, ", threads ", Threads.nthreads(), ".")
    println()
    println("| buses | batteries | periods | status | iterations | variables | Ipopt s | total s | objective |")
    println("|---:|---:|---:|---|---:|---:|---:|---:|---:|")
    # Warm-up on a small case, so compilation is not timed.
    small, small_storage = case(8, 1)
    run_one(small, small_storage, 1.0)
    for n in sizes, T in horizons
        net, storage = case(n, T ÷ 24)
        dt = 24 / T
        for _ in 1:repeats
            m = run_one(net, storage, dt)
            @printf("| %d | %d | %d | %s | %s | %s | %.1f | %.1f | %.4f |\n",
                    n + 1, length(storage), T, m.status, string(m.iterations),
                    string(m.variables), m.solve_s, m.wall_s, m.objective)
        end
    end
end

end # module

abspath(PROGRAM_FILE) == (@__FILE__) && MultiperiodBenchmark.main(ARGS)

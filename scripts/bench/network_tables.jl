# Scaling of `NetworkTables`: memory, growth of the conversion, and row order.
#
#   julia --project=test --startup-file=no scripts/bench/network_tables.jl [case.json]
#
# Without a case it uses the synthetic feeder of the tests. The limits printed
# with each result are those of plans/network_tables/PLAN.md (tests T1 to T5; T4
# compares with a time recorded there).

using BMOPFTools
using Random: MersenneTwister

const ROOT = pkgdir(BMOPFTools)
include(joinpath(ROOT, "test", "synthetic_feeder.jl"))
include(joinpath(ROOT, "test", "network_tables_tiling.jl"))

const MILLION = 1_000_000
const MB = 1e6

best_time(f; n=5) = minimum(@elapsed(f()) for _ in 1:n)

# Two passes over the network, as an engine would make: the load of each bus, and
# the terminal voltages of each line with its impedance.
function bus_loads!(p, t)
    fill!(p, 0.0)
    for i in eachindex(t.load.p_nom), value in t.load.p_nom[i]
        p[t.load.bus[i]] += value
    end
    return p
end

function line_drops!(out, v, t)
    for i in eachindex(out)
        from, to = t.line.terminal_map_from[i], t.line.terminal_map_to[i]
        total = 0.0
        for k in eachindex(from, to)
            total += abs(v[from[k]] - v[to[k]])
        end
        row = t.line.linecode[i]
        out[i] = row == 0 ? total : total * t.impedance.R_series[row][1, 1]
    end
    return out
end

function report_large(base)
    copies = cld(MILLION, length(base.bus.id))
    seconds = @elapsed t = tile(base, copies; ties=1)
    n = length(t.bus.id)
    println("\nT1  one connected network: ", n, " buses, ", length(t.line.id), " lines, ",
            length(t.load.id), " loads, ", count_components(t), " component(s); tiled in ",
            round(seconds; digits=2), " s")
    bytes = Base.summarysize(t)
    println("    memory ", round(Int, bytes / MB), " MB, ", round(Int, bytes / n), " bytes per bus  (limit 1000)")
    parts = sort!([Base.summarysize(getfield(t, f)) => f for f in fieldnames(typeof(t))]; rev=true)
    println("    largest: ", join(("$f $(round(Int, b / MB)) MB" for (b, f) in first(parts, 5)), ", "))
    ids = sum(Base.summarysize(getfield(t, f).id) for f in fieldnames(typeof(t)) if hasproperty(getfield(t, f), :id))
    println("    of which id strings ", round(Int, ids / MB), " MB")

    mixed = shuffled(t, MersenneTwister(1))
    println("T3  seconds per pass, feeder order and random order  (limit: 3 times slower)")
    p = zeros(n)
    v = collect(1.0:length(t.node.bus))
    out = zeros(length(t.line.id))
    for (name, pass) in ("bus loads" => (x -> bus_loads!(p, x)), "line drops" => (x -> line_drops!(out, v, x)),
                         "components" => count_components)
        pass(t)         # compile
        ordered, random = best_time(() -> pass(t)), best_time(() -> pass(mixed))
        println("    ", rpad(name, 11), round(ordered; sigdigits=3), "  ", round(random; sigdigits=3),
                "  ratio ", round(random / ordered; digits=2))
    end
end

function report_growth(base)
    println("\nT2  conversion of dictionaries  (limit: 2.2 times the allocations for twice the network)")
    previous = 0
    for buses in (125_000, 250_000)
        t = tile(base, cld(buses, length(base.bus.id)); ties=1)
        net = BMOPFTools.to_dict(t)
        GC.gc()
        copied = @timed BMOPFTools._normalized_copy(net, 1)
        read = @timed BMOPFTools._read_network(copied.value)
        write = @timed BMOPFTools.to_dict(read.value)
        total = copied.bytes + read.bytes
        println("    ", length(t.bus.id), " buses: normalized copy ", round(copied.time; digits=2),
                " s, read ", round(read.time; digits=2), " s, write ", round(write.time; digits=2),
                " s, allocated ", round(Int, total / MB), " MB",
                previous == 0 ? "" : ", ratio $(round(total / previous; digits=2))")
        previous = total
    end
end

function report_admittance(net, base)
    println("\nT4  ybus_passive, base case")
    t = BMOPFTools.NetworkTables(net)
    println("    from tables ", round(best_time(() -> ybus_passive(t)); sigdigits=3), " s, ",
            round(Int, @allocated(ybus_passive(t)) / MB), " MB; from the dictionary ",
            round(best_time(() -> ybus_passive(net); n=3); sigdigits=3), " s")
    copies = cld(MILLION, length(base.bus.id))
    joined = tile(base, copies; ties=1)
    cases = ("unconnected" => tile(base, copies; ties=0), "connected" => joined,
             "connected, random order" => shuffled(joined, MersenneTwister(1)))
    println("T5  a million buses  (limit: connected 1.5 times unconnected)")
    first_time = 0.0
    for (name, case) in cases
        GC.gc()
        seconds = best_time(() -> ybus_passive(case); n=3)
        first_time == 0 && (first_time = seconds)
        Y, _ = ybus_passive(case)
        println("    ", rpad(name, 24), round(seconds; digits=2), " s, ratio ", round(seconds / first_time; digits=2),
                ", ", size(Y, 1), " rows, ", length(Y.nzval), " entries, ",
                round(Int, Base.summarysize(Y) / MB), " MB")
    end
end

function main(args)
    net = isempty(args) ? synthetic_feeder(200) : parse_bmopf(only(args))
    base = BMOPFTools.NetworkTables(net)
    BMOPFTools.to_dict(tile(base, 2))       # compile
    println("base case: ", length(base.bus.id), " buses; load average ", round.(Sys.loadavg(); digits=1))
    report_large(base)
    report_growth(base)
    report_admittance(net, base)
end

main(ARGS)

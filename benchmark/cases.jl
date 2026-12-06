# Deterministic synthetic cases for benchmarks.
#
# The networks bundled with the package are a handful of buses each, which is
# too small to show a performance regression. These generators build radial
# four-wire low-voltage feeders of any size, with no randomness, so a case is
# identified by its arguments alone.

module BenchmarkCases

export synthetic_feeder, CASE_SIZES

"Bus counts of the standard benchmark cases, by name."
const CASE_SIZES = (small = 20, medium = 100, large = 400)

const _PHASES = ("a", "b", "c")

"""
    synthetic_feeder(n_buses; branching=3, der_every=4, segment_m=40.0)

A radial four-wire feeder with `n_buses` buses besides the source bus.

The buses form a tree: bus `k` hangs off bus `(k - 1) ÷ branching`, so the
depth grows with the logarithm of the size and the feeder stays electrically
plausible at every size. Every bus carries one single-phase constant-power
load, on phase a, b, c in turn, so the feeder is unbalanced. Every
`der_every`-th bus also carries a three-phase generator that is cheaper than
the source, which gives an optimal power flow something to decide;
`der_every=0` adds none, as a power flow requires. The neutral is earthed at
the source only.
"""
function synthetic_feeder(n_buses::Integer; branching::Integer=3,
                          der_every::Integer=4, segment_m::Real=40.0)
    n_buses >= 1 || throw(ArgumentError("n_buses must be at least 1"))
    branching >= 1 || throw(ArgumentError("branching must be at least 1"))
    terminals = ["a", "b", "c", "n"]
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("b0000" => Dict{String,Any}(
            "terminal_names" => terminals, "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}(
            "bus" => "b0000", "terminal_map" => ["a", "b", "c"],
            "v_magnitude" => fill(240.0, 3), "v_angle" => [0.0, -2pi / 3, 2pi / 3],
            "cost" => fill(0.25, 3))),
        "linecode" => Dict{String,Any}("feeder" => Dict{String,Any}(
            ("$(q)_series_$(k)_$(k)" => (q == "R" ? 2.5e-4 : 0.8e-4)
                for q in ("R", "X"), k in 1:4)...,
            "i_max" => fill(800.0, 4))),
        "line" => Dict{String,Any}(), "load" => Dict{String,Any}(),
        "generator" => Dict{String,Any}())
    name(k) = "b" * lpad(k, 4, '0')
    for k in 1:n_buses
        parent = (k - 1) ÷ branching
        net["bus"][name(k)] = Dict{String,Any}("terminal_names" => terminals)
        net["line"]["l" * lpad(k, 4, '0')] = Dict{String,Any}(
            "bus_from" => name(parent), "bus_to" => name(k), "linecode" => "feeder",
            "length" => Float64(segment_m),
            "terminal_map_from" => terminals, "terminal_map_to" => terminals)
        phase = _PHASES[mod1(k, 3)]
        net["load"]["d" * lpad(k, 4, '0')] = Dict{String,Any}(
            "bus" => name(k), "terminal_map" => [phase, "n"],
            "configuration" => "SINGLE_PHASE",
            "p_nom" => [600.0 + 40.0 * mod(k, 7)], "q_nom" => [120.0 + 10.0 * mod(k, 5)])
        if der_every > 0 && k % der_every == 0
            net["generator"]["g" * lpad(k, 4, '0')] = Dict{String,Any}(
                "bus" => name(k), "terminal_map" => terminals, "configuration" => "WYE",
                "p_min" => zeros(3), "p_max" => fill(1500.0, 3),
                "q_min" => fill(-500.0, 3), "q_max" => fill(500.0, 3),
                "cost" => fill(0.10, 3))
        end
    end
    net
end

end # module
